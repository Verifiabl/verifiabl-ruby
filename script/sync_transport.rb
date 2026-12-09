# frozen_string_literal: true

# Copies shared/transport into each gem under the gem's own namespace.
# Each gem packages its own copy, so two gems at different versions never
# share a constant. `--check` fails when a copy differs from its source.

require "fileutils"

ROOT = File.expand_path("..", __dir__)
SOURCE_ROOT = File.join(ROOT, "shared")
SOURCE_NAMESPACE = "VerifiablTransport"
TARGETS = {
  "gems/verifiabl-issuer/lib/verifiabl/issuer" => "Verifiabl::Issuer::Transport"
}.freeze
FROZEN_STRING_LITERAL = "# frozen_string_literal: true\n"

module SyncTransport
  module_function

  def source_paths
    ["transport.rb", *Dir.children(File.join(SOURCE_ROOT, "transport")).sort.map { |name| "transport/#{name}" }]
  end

  def generated(relative_path, namespace)
    source = File.read(File.join(SOURCE_ROOT, relative_path))
    raise "shared/#{relative_path} must start with #{FROZEN_STRING_LITERAL.inspect}" unless source.start_with?(FROZEN_STRING_LITERAL)
    raise "shared/#{relative_path} must define module #{SOURCE_NAMESPACE}" unless source.include?("module #{SOURCE_NAMESPACE}\n")

    header = "# Generated from shared/#{relative_path} by script/sync_transport.rb. Do not edit.\n"
    body = source.delete_prefix(FROZEN_STRING_LITERAL).gsub(/\b#{SOURCE_NAMESPACE}\b/o, namespace)
    "#{FROZEN_STRING_LITERAL}\n#{header}#{body}"
  end

  def expected_files
    TARGETS.flat_map do |directory, namespace|
      source_paths.map { |path| [File.join(ROOT, directory, path), generated(path, namespace)] }
    end.to_h
  end

  def stale_files(expected)
    TARGETS.keys.flat_map { |directory| Dir[File.join(ROOT, directory, "transport/**/*")] }
      .select { |path| File.file?(path) && !expected.key?(path) }
  end

  def check
    expected = expected_files
    differing = expected.reject { |path, content| File.file?(path) && File.read(path) == content }.keys
    problems = differing + stale_files(expected)
    return true if problems.empty?

    warn "Shared transport copies are out of date; run `bundle exec ruby script/sync_transport.rb`:"
    problems.each { |path| warn "  #{path.delete_prefix("#{ROOT}/")}" }
    false
  end

  def write
    expected = expected_files
    stale_files(expected).each { |path| File.delete(path) }
    expected.each do |path, content|
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, content)
    end
  end
end

if ARGV == ["--check"]
  exit(1) unless SyncTransport.check
elsif ARGV.empty?
  SyncTransport.write
else
  warn "usage: ruby script/sync_transport.rb [--check]"
  exit(2)
end
