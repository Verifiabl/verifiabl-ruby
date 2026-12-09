# frozen_string_literal: true

require "json"
require "minitest/autorun"
require "socket"
require_relative "../transport"

# Runs the default adapter against a local socket that writes raw HTTP, so a
# response can end before its declared body does.
class NetHttpAdapterTest < Minitest::Test
  class Error < StandardError; end

  class TransportError < Error; end

  class TimeoutError < TransportError
    def initialize(timeout)
      super("timed out after #{timeout}")
    end
  end

  class AuthError < Error
    def initialize(message, status: nil)
      super(message)
    end
  end

  ERRORS = VerifiablTransport::Errors.new(base: Error, transport: TransportError, timeout: TimeoutError, auth: AuthError)
  TOKEN_BODY = JSON.generate(access_token: "token", token_type: "Bearer", expires_in: 3600)
  API_BODY = JSON.generate(ok: true)

  def teardown
    @server&.close
  end

  def test_returns_a_complete_body
    serve(complete(API_BODY))

    response = adapter_call

    assert_equal 200, response.status
    assert_equal API_BODY, response.body
  end

  def test_a_body_shorter_than_its_content_length_is_a_network_fault
    serve(truncated(API_BODY))

    assert_raises(EOFError) { adapter_call }
  end

  def test_a_chunked_body_cut_off_mid_chunk_is_a_network_fault
    serve("HTTP/1.1 200 OK\r\ntransfer-encoding: chunked\r\nconnection: close\r\n\r\n20\r\n{\"ok\":")

    assert_raises(EOFError) { adapter_call }
  end

  def test_an_idempotent_call_retries_a_truncated_body
    serve(truncated(API_BODY), complete(API_BODY), token: complete(TOKEN_BODY))

    response = transport.post("/v1/example", "{}", idempotent: true)

    assert_equal API_BODY, response.body
    assert_equal 2, @api_requests
  end

  def test_a_non_idempotent_call_does_not_retry_a_truncated_body
    serve(truncated(API_BODY), complete(API_BODY), token: complete(TOKEN_BODY))

    assert_raises(TransportError) { transport.post("/v1/example", "{}", idempotent: false) }
    assert_equal 1, @api_requests
  end

  def test_a_truncated_token_response_is_a_network_fault
    serve(complete(API_BODY), token: truncated(TOKEN_BODY))

    error = assert_raises(AuthError) { transport.post("/v1/example", "{}", idempotent: true) }
    assert_match("Could not reach", error.message)
  end

  private

  def complete(body)
    "HTTP/1.1 200 OK\r\ncontent-type: application/json\r\ncontent-length: #{body.bytesize}\r\nconnection: close\r\n\r\n#{body}"
  end

  def truncated(body)
    "HTTP/1.1 200 OK\r\ncontent-type: application/json\r\ncontent-length: #{body.bytesize}\r\nconnection: close\r\n\r\n#{body[0, body.bytesize / 2]}"
  end

  # Answers token requests with `token` and every other request with the
  # next of `api_responses`, then closes the connection.
  def serve(*api_responses, token: nil)
    @server = TCPServer.new("127.0.0.1", 0)
    @api_requests = 0
    Thread.new do
      loop do
        client = @server.accept
        path = read_request(client)
        if path == "/oauth/token"
          client.write(token)
        else
          @api_requests += 1
          client.write(api_responses.shift)
        end
        client.close
      end
    rescue IOError
      # The server closed at teardown.
    end
  end

  # Reads the whole request so closing the socket sends FIN, not RST.
  def read_request(client)
    request_line = client.gets
    length = 0
    while (line = client.gets) && line != "\r\n"
      name, value = line.split(":", 2)
      length = value.to_i if name.casecmp?("content-length")
    end
    client.read(length)
    request_line.split[1]
  end

  def base_url
    "http://127.0.0.1:#{@server.addr[1]}"
  end

  def adapter_call
    VerifiablTransport::NetHttpAdapter.call(url: "#{base_url}/v1/example", headers: {}, body: "{}", timeout: 5)
  end

  def transport
    settings = VerifiablTransport::Settings.new(
      client_id: "client",
      client_secret: "secret",
      token_url: "#{base_url}/oauth/token",
      api_base_url: base_url,
      scope: "verifiabl:example",
      timeout: 5,
      max_retries: 2,
      user_agent: "example",
      token_store: nil,
      token_store_label: "verifiabl-example",
      on_request: nil,
      on_response: nil,
      on_error: nil
    )
    runtime = VerifiablTransport::Runtime.system(sleeper: ->(_seconds) {})
    VerifiablTransport::ApiTransport.new(settings, errors: ERRORS, adapter: nil, runtime: runtime)
  end
end
