# frozen_string_literal: true

# Generated from shared/transport/net_http_adapter.rb by script/sync_transport.rb. Do not edit.

require "net/http"
require "uri"

module Verifiabl::Issuer::Transport
  # The default adapter. It opens one connection for each request and bounds
  # each I/O step by the remaining time, not the whole request.
  module NetHttpAdapter
    module_function

    def call(url:, headers:, body:, timeout:, **)
      uri = URI.parse(url)
      request = post_request(uri, headers, body)
      response = Net::HTTP.start(uri.host, uri.port, **connection_options(uri, timeout)) do |http|
        # By default Net::HTTP returns a body cut short of its Content-Length
        # as if complete; raising EOFError makes it a retryable network fault.
        http.ignore_eof = false
        http.request(request)
      end
      Response.new(status: response.code.to_i, headers: response.each_header.to_h, body: response.body.to_s)
    end

    def post_request(uri, headers, body)
      request = Net::HTTP::Post.new(uri)
      headers.each { |key, value| request[key] = value }
      request.body = body
      request
    end

    def connection_options(uri, timeout)
      {use_ssl: uri.scheme == "https", open_timeout: timeout, read_timeout: timeout, write_timeout: timeout}
    end
  end
end
