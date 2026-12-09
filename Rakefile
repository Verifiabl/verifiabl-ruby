# frozen_string_literal: true

require "rake/testtask"
require "rubocop/rake_task"
require "standard/rake"

GEM_ROOTS = Dir["gems/*"].select { |path| File.directory?(path) }.sort.freeze

namespace :rbs do
  desc "Validate RBS signatures"
  task :validate do
    signature_paths = GEM_ROOTS.map { |root| "-I #{root}/sig" }.join(" ")
    sh "rbs -r bigdecimal #{signature_paths} validate"
  end
end

RuboCop::RakeTask.new(:metrics) do |task|
  task.options = ["--config", ".rubocop-metrics.yml"]
end

Rake::TestTask.new do |task|
  GEM_ROOTS.each do |root|
    task.libs << "#{root}/lib"
    task.libs << "#{root}/test"
  end
  task.test_files = FileList["gems/*/test/**/*_test.rb", "shared/test/**/*_test.rb"]
end

desc "Check the gems' copies of the shared transport"
task :shared_transport do
  sh "ruby script/sync_transport.rb --check"
end

desc "Check the generated public API reference"
task :api_reference do
  sh "ruby script/api_reference.rb --check"
end

task default: %i[shared_transport standard metrics test rbs:validate api_reference]
