# frozen_string_literal: true

require "json"
require "minitest/autorun"
require_relative "../transport"

# The shared transport has no error classes of its own; these stand in for a
# gem's, as in ApiTransportTest.
class TransportFaultCasesTest < Minitest::Test
  class Error < StandardError; end

  class TransportError < Error; end

  class TimeoutError < TransportError
    def initialize(timeout)
      super("timed out after #{timeout}")
    end
  end

  class AuthError < Error
    attr_reader :status, :retry_after

    def initialize(message, status: nil, retry_after: nil)
      @status = status
      @retry_after = retry_after
      super(message)
    end
  end

  ERRORS = VerifiablTransport::Errors.new(base: Error, transport: TransportError, timeout: TimeoutError, auth: AuthError)
  EXPECTED_ERRORS = {"network" => TransportError, "malformedBody" => TransportError, "auth" => AuthError, "timeout" => TimeoutError}.freeze
  FIXTURE = JSON.parse(File.read(File.join(__dir__, "fixtures/transport-fault-cases-v1.json")))
  DEFAULTS = FIXTURE.fetch("defaults")
  ECOSYSTEM = "ruby"
  TOKEN_URL = "https://auth.sandbox.verifiabl.io/oauth/token"
  API_BASE_URL = "https://api.example.test"
  API_PATH = "/v1/example"
  IDEMPOTENCY_KEY_HEADER = "Idempotency-Key"

  class FaultServer
    attr_reader :token_requests, :api_requests

    def initialize(token_steps, api_steps, token_age_seconds)
      @token_steps = token_steps
      @api_steps = api_steps
      @token_age_seconds = token_age_seconds
      @clock_offset = 0
      @token_requests = []
      @api_requests = []
      @issued_tokens = 0
    end

    def call(url:, headers:, **)
      if url == TOKEN_URL
        @token_requests << headers
        token_answer
      else
        @api_requests << headers
        @clock_offset += @token_age_seconds
        answer(@api_steps.fetch(@api_requests.length - 1) { @api_steps.last || raise("the case has no API steps") })
      end
    end

    # The transport replaces a rejected token only once it is a minute old by
    # this wall clock, so each API request ages the token by tokenAgeSeconds.
    def now = Time.now + @clock_offset

    private

    def token_answer
      step = @token_steps[@token_requests.length - 1]
      return answer(step) if step

      @issued_tokens += 1
      body = JSON.generate(access_token: "token-#{@issued_tokens}", token_type: "Bearer", expires_in: 3600)
      VerifiablTransport::Response.new(status: 200, headers: {}, body: body)
    end

    def answer(step)
      case step["fault"]
      when nil then VerifiablTransport::Response.new(status: step.fetch("status"), headers: step.fetch("headers", {}), body: step.fetch("body", ""))
      when "network" then raise Errno::ECONNREFUSED
      when "bodyReset" then raise EOFError, "end of file reached"
      else raise ArgumentError, "unknown fault #{step["fault"]}"
      end
    end
  end

  FIXTURE.fetch("cases").each do |fault_case|
    define_method("test_#{fault_case.fetch("name")}") { run_case(fault_case) }
  end

  private

  def run_case(fault_case)
    reason = fault_case.dig("differences", ECOSYSTEM)
    skip(reason) if reason
    return assert_invalid_settings(fault_case) if fault_case.key?("construct")

    server = FaultServer.new(fault_case.fetch("token", []), fault_case.fetch("api", []), fault_case.fetch("tokenAgeSeconds", 0))
    delays = []
    transport = build_transport(fault_case, server, ->(seconds) { delays << seconds })
    outcome = call_transport(transport, fault_case)

    assert_outcome(outcome, fault_case.fetch("expect"))
    assert_retry_after(transport, outcome, fault_case.fetch("expect"))
    assert_counts(fault_case, server, delays)
  end

  def setting(fault_case, name)
    fault_case.fetch(name) { DEFAULTS.fetch(name) }
  end

  def build_transport(fault_case, server, sleeper)
    settings = transport_settings(timeout: setting(fault_case, "timeoutMs") / 1000.0, max_retries: setting(fault_case, "maxRetries"))
    runtime = VerifiablTransport::Runtime.system(sleeper: sleeper, clock: server.method(:now))
    VerifiablTransport::ApiTransport.new(settings, errors: ERRORS, adapter: server, runtime: runtime)
  end

  def transport_settings(timeout:, max_retries:, token_url: TOKEN_URL, api_base_url: API_BASE_URL)
    VerifiablTransport::Settings.new(
      client_id: "client",
      client_secret: "secret",
      token_url: token_url,
      api_base_url: api_base_url,
      scope: "verifiabl:example",
      timeout: timeout,
      max_retries: max_retries,
      user_agent: "example",
      token_store: nil,
      token_store_label: "verifiabl-example",
      on_request: nil,
      on_response: nil,
      on_error: nil
    )
  end

  def call_transport(transport, fault_case)
    headers = {IDEMPOTENCY_KEY_HEADER => setting(fault_case, "idempotencyKey")}
    idempotent = setting(fault_case, "retry") == "transient"
    response = transport.post(API_PATH, "{}", idempotent: idempotent, headers: headers)
    fault_case["parseBody"] ? transport.parse_success_body(response) : response
  rescue Error => error
    error
  end

  def assert_outcome(outcome, expect)
    case expect.fetch("outcome")
    when "response" then assert_response(outcome, expect.fetch("status"))
    when "unauthorized" then assert_equal 401, outcome.status, "expected the API's 401, got #{outcome.inspect}"
    when "error" then assert_error(outcome, expect)
    else flunk "unknown outcome #{expect.fetch("outcome")}"
    end
  end

  def assert_retry_after(transport, outcome, expect)
    return unless expect.key?("retryAfterMs")

    seconds = outcome.is_a?(Error) ? outcome.retry_after : transport.retry_after(outcome)
    actual = seconds && (seconds * 1000).round
    assert expect["retryAfterMs"] == actual, "expected retryAfterMs #{expect["retryAfterMs"].inspect}, got #{actual.inspect}"
  end

  def assert_response(outcome, status)
    assert_instance_of VerifiablTransport::Response, outcome
    assert_equal status, outcome.status
  end

  def assert_error(outcome, expect)
    assert_instance_of EXPECTED_ERRORS.fetch(expect.fetch("error")), outcome
    assert_equal expect.fetch("errorStatus"), outcome.status if expect.key?("errorStatus")
    assert_absent(outcome, expect.fetch("absent", []))
  end

  def assert_invalid_settings(fault_case)
    construct = fault_case.fetch("construct")
    error = assert_raises(ArgumentError) { construct_transport(fault_case, construct) }
    assert_absent(error, fault_case.fetch("expect").fetch("absent", []))
  end

  def construct_transport(fault_case, construct)
    settings = transport_settings(
      timeout: construct.fetch("timeoutMs") { setting(fault_case, "timeoutMs") } / 1000.0,
      max_retries: construct.fetch("maxRetries") { setting(fault_case, "maxRetries") },
      token_url: VerifiablTransport::Urls.token_url(construct.fetch("tokenUrl", TOKEN_URL)),
      api_base_url: VerifiablTransport::Urls.api_origin(construct.fetch("baseUrl", API_BASE_URL), "api_base_url")
    )
    VerifiablTransport::ApiTransport.new(settings, errors: ERRORS)
  end

  def assert_absent(error, secrets)
    texts = error_texts(error)
    secrets.each do |secret|
      refute texts.any? { |text| text.include?(secret) }, "the error exposes #{secret.inspect}"
    end
  end

  def error_texts(error)
    texts = []
    while error
      texts.push(error.message, error.inspect, error.full_message(highlight: false))
      error = error.cause
    end
    texts
  end

  def assert_counts(fault_case, server, delays)
    expect = fault_case.fetch("expect")
    observed_counts(server, delays).each do |name, observe|
      assert_equal expect.fetch(name), observe.call, name if expect.key?(name)
    end
    assert_same_idempotency_key(fault_case, server) if expect["sameIdempotencyKey"]
  end

  def observed_counts(server, delays)
    {
      "apiRequests" => -> { server.api_requests.length },
      "tokenRequests" => -> { server.token_requests.length },
      "delays" => -> { delays.length },
      "delaysMs" => -> { delays.map { |seconds| (seconds * 1000).round } },
      "bearerTokens" => -> { bearer_tokens(server) }
    }
  end

  def bearer_tokens(server)
    server.api_requests.map { |headers| VerifiablTransport.header(headers, "authorization").delete_prefix("Bearer ") }
  end

  def assert_same_idempotency_key(fault_case, server)
    keys = server.api_requests.map { |headers| VerifiablTransport.header(headers, IDEMPOTENCY_KEY_HEADER) }
    assert_equal [setting(fault_case, "idempotencyKey")] * keys.length, keys
  end
end
