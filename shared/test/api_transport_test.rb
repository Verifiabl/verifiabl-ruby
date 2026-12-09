# frozen_string_literal: true

require "json"
require "minitest/autorun"
require_relative "../transport"

# Runs the canonical shared transport with stand-in error classes, so it is
# tested without any gem's constants and the next gem can rely on it.
class ApiTransportTest < Minitest::Test
  class Error < StandardError; end

  class TransportError < Error; end

  class TimeoutError < TransportError
    def initialize(timeout)
      super("timed out after #{timeout}")
    end
  end

  class AuthError < Error
    attr_reader :status

    def initialize(message, status: nil)
      @status = status
      super(message)
    end
  end

  ERRORS = VerifiablTransport::Errors.new(base: Error, transport: TransportError, timeout: TimeoutError, auth: AuthError)

  def test_sends_extra_headers_with_every_attempt
    seen = []
    attempts = 0
    transport = build(lambda do |**request|
      next token_response if token_request?(request)

      seen << request.fetch(:headers).fetch("idempotency-key")
      attempts += 1
      response((attempts == 1) ? 503 : 200, {})
    end)

    result = transport.post("/v1/example", "{}", idempotent: true, headers: {"idempotency-key" => "key-1"})

    assert_equal 200, result.status
    assert_equal %w[key-1 key-1], seen
  end

  def test_returns_the_last_response_when_retries_run_out
    transport = build(->(**request) { token_request?(request) ? token_response : response(503, {}) }, max_retries: 1)

    assert_equal 503, transport.post("/v1/example", "{}", idempotent: true).status
  end

  def test_a_non_idempotent_call_retries_only_rate_limits
    statuses = [503]
    transport = build(->(**request) { token_request?(request) ? token_response : response(statuses.shift || 200, {}) })

    assert_equal 503, transport.post("/v1/example", "{}", idempotent: false).status
  end

  def test_maps_failures_to_the_callers_error_classes
    transport = build(->(**request) { token_request?(request) ? token_response : raise(Errno::ECONNREFUSED) }, max_retries: 0)
    assert_raises(TransportError) { transport.post("/v1/example", "{}", idempotent: true) }

    rejected = build(->(**_request) { response(401, {}) })
    error = assert_raises(AuthError) { rejected.post("/v1/example", "{}", idempotent: true) }
    assert_equal 401, error.status
  end

  def test_retries_a_503_from_the_token_endpoint
    tokens = token_sequence(response(503, {}))
    sleeps = []
    transport = build(api_ok(tokens), sleeper: sleeps.method(:<<))

    assert_equal 200, transport.post("/v1/example", "{}", idempotent: true).status
    assert_equal 2, tokens.calls
    assert_equal 1, sleeps.length
  end

  def test_honours_retry_after_on_a_429_from_the_token_endpoint
    tokens = token_sequence(response(429, {}, "Retry-After" => "3"))
    sleeps = []
    transport = build(api_ok(tokens), sleeper: sleeps.method(:<<))

    transport.post("/v1/example", "{}", idempotent: true)

    assert_equal [3], sleeps
  end

  def test_retries_a_network_fault_on_the_token_endpoint
    tokens = token_sequence(Errno::ECONNRESET)
    transport = build(api_ok(tokens))

    assert_equal 200, transport.post("/v1/example", "{}", idempotent: true).status
    assert_equal 2, tokens.calls
  end

  # The token request, retries included, has at most TOKEN_FETCH_TIMEOUT_SECONDS.
  def test_fails_at_once_with_the_token_error_when_retry_after_would_outlast_the_deadline
    [60, 15].each do |retry_after|
      tokens = token_sequence(*[response(503, {}, "retry-after" => retry_after.to_s)] * 3)
      sleeps = []
      transport = build(api_ok(tokens), sleeper: sleeps.method(:<<))

      error = assert_raises(AuthError) { transport.post("/v1/example", "{}", idempotent: true) }

      assert_equal 503, error.status
      assert_equal 1, tokens.calls
      assert_empty sleeps
    end
  end

  def test_does_not_retry_a_client_error_from_the_token_endpoint
    [400, 401, 403].each do |status|
      tokens = token_sequence(response(status, {}))
      transport = build(api_ok(tokens))

      error = assert_raises(AuthError) { transport.post("/v1/example", "{}", idempotent: true) }

      assert_equal status, error.status
      assert_equal 1, tokens.calls
    end
  end

  def test_does_not_retry_a_malformed_token_response
    tokens = token_sequence(VerifiablTransport::Response.new(status: 200, headers: {}, body: "not json"))
    transport = build(api_ok(tokens))

    assert_raises(AuthError) { transport.post("/v1/example", "{}", idempotent: true) }
    assert_equal 1, tokens.calls
  end

  def test_retries_token_failures_for_a_non_idempotent_call
    tokens = token_sequence(response(503, {}))
    transport = build(api_ok(tokens))

    assert_equal 200, transport.post("/v1/example", "{}", idempotent: false).status
    assert_equal 2, tokens.calls
  end

  def test_counts_token_retries_against_max_retries
    tokens = token_sequence(response(503, {}))
    api_calls = 0
    transport = build(lambda do |**request|
      next tokens.call if token_request?(request)

      api_calls += 1
      response(503, {})
    end, max_retries: 2)

    assert_equal 503, transport.post("/v1/example", "{}", idempotent: true).status
    assert_equal 2, tokens.calls
    assert_equal 2, api_calls
  end

  def test_ends_with_the_last_token_error_when_max_retries_is_spent
    tokens = token_sequence(*[response(503, {})] * 3)
    transport = build(api_ok(tokens), max_retries: 2)

    error = assert_raises(AuthError) { transport.post("/v1/example", "{}", idempotent: true) }

    assert_equal 503, error.status
    assert_equal 3, tokens.calls
  end

  def test_concurrent_calls_wait_on_one_retrying_token_request
    tokens, waiters_started = gated_token_sequence(response(503, {}))
    transport = build(api_ok(tokens), sleeper: ->(_seconds) { sleep(0.001) })

    threads = Array.new(3) { Thread.new { transport.post("/v1/example", "{}", idempotent: true) } }
    waiters_started << true

    assert_equal [200] * 3, threads.map { |thread| thread.value.status }
    assert_equal 2, tokens.calls
  end

  def test_concurrent_calls_share_the_retrying_token_requests_error
    tokens, waiters_started = gated_token_sequence(*[response(503, {})] * 10)
    transport = build(api_ok(tokens), max_retries: 1, sleeper: ->(_seconds) { sleep(0.001) })

    threads = Array.new(3) do
      Thread.new do
        transport.post("/v1/example", "{}", idempotent: true)
      rescue AuthError => error
        error
      end
    end
    waiters_started << true

    assert_equal [503] * 3, threads.map { |thread| thread.value.status }
    assert_equal 2, tokens.calls
  end

  def test_calls_with_staggered_deadlines_share_one_hung_token_request
    endpoint = HungTokenEndpoint.new(token_response)
    transport = build(hung_api(endpoint), timeout: 0.3)
    begin
      threads = Array.new(4) do |index|
        sleep(0.1) unless index.zero?
        Thread.new { post_or_error(transport) }
      end

      assert_equal [TimeoutError] * 4, threads.map { |thread| thread.value.class }
      assert_equal 1, endpoint.calls
    ensure
      endpoint.release
    end
  end

  def test_a_token_that_arrives_after_its_starter_timed_out_serves_the_calls_still_waiting
    endpoint = HungTokenEndpoint.new(token_response)
    transport = build(hung_api(endpoint), timeout: 0.5)

    starter = Thread.new { post_or_error(transport) }
    sleep(0.3)
    waiter = Thread.new { post_or_error(transport) }
    assert_instance_of TimeoutError, starter.value
    endpoint.release

    assert_equal 200, waiter.value.status
    assert_equal 1, endpoint.calls
  end

  def test_keeps_a_token_that_arrives_after_every_call_has_stopped_waiting
    endpoint = HungTokenEndpoint.new(token_response)
    transport = build(hung_api(endpoint), timeout: 0.2)

    assert_instance_of TimeoutError, post_or_error(transport)
    endpoint.release

    assert_equal 200, transport.post("/v1/example", "{}", idempotent: true).status
    assert_equal 1, endpoint.calls
  end

  def test_ends_a_hung_token_request_at_its_own_limit
    endpoint = HungTokenEndpoint.new(token_response)
    transport = build(hung_api(endpoint))
    transport.instance_variable_set(:@token_fetch_limit, 0.2)

    errors = Array.new(2) { Thread.new { post_or_error(transport) } }.map(&:value)

    assert_equal [AuthError] * 2, errors.map(&:class)
    assert_equal [nil] * 2, errors.map(&:status)
    refute_same errors.first, errors.last
    assert_equal 200, transport.post("/v1/example", "{}", idempotent: true).status
    assert_equal 2, endpoint.calls
  end

  def test_a_call_waiting_for_the_token_request_ends_at_its_deadline_while_another_holds_the_token_lock
    endpoint = HungTokenEndpoint.new(token_response)
    transport = build(hung_api(endpoint), timeout: 0.3)
    begin
      call = Thread.new { post_or_error(transport) }
      sleep(0.1)

      transport.instance_variable_get(:@token_mutex).synchronize do
        assert call.join(1), "the call waited for the token lock past its deadline"
      end
      assert_instance_of TimeoutError, call.value
    ensure
      endpoint.release
    end
  end

  def test_keeps_each_label_in_its_own_token_store_keys
    keys = %w[verifiabl-issuer verifiabl-verifier].map do |label|
      store = VerifiablTransport::SharedTokenStore.new(Object.new, client_secret: "secret", identity: ["a"], label: label)
      store.instance_variable_get(:@key)
    end

    assert keys.first.start_with?("verifiabl-issuer:token:v1:")
    assert keys.last.start_with?("verifiabl-verifier:token:v1:")
  end

  private

  def build(adapter, max_retries: 2, timeout: 30, sleeper: ->(_seconds) {})
    settings = VerifiablTransport::Settings.new(
      client_id: "client",
      client_secret: "secret",
      token_url: "https://auth.sandbox.verifiabl.io/oauth/token",
      api_base_url: "https://api.example.test",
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
    runtime = VerifiablTransport::Runtime.system(sleeper: sleeper)
    VerifiablTransport::ApiTransport.new(settings, errors: ERRORS, adapter: adapter, runtime: runtime)
  end

  def token_request?(request)
    request.fetch(:url).include?("/oauth/token")
  end

  def token_response
    response(200, access_token: "token", token_type: "Bearer", expires_in: 3600)
  end

  def response(status, body, headers = {})
    VerifiablTransport::Response.new(status: status, headers: headers, body: JSON.generate(body))
  end

  # Answers each token request with the next outcome, then with a token.
  # An exception class is raised as a network fault.
  class TokenSequence
    attr_reader :calls

    def initialize(outcomes, token, &before)
      @outcomes = outcomes
      @token = token
      @before = before
      @calls = 0
      @mutex = Mutex.new
    end

    def call
      index = @mutex.synchronize { (@calls += 1) - 1 }
      @before&.call(index)
      outcome = @outcomes.fetch(index, @token)
      raise outcome if outcome.is_a?(Class)

      outcome
    end
  end

  def token_sequence(*outcomes)
    TokenSequence.new(outcomes, token_response)
  end

  # The first token request waits until the test has started every caller,
  # so the others queue behind it.
  def gated_token_sequence(*outcomes)
    waiters_started = Queue.new
    tokens = TokenSequence.new(outcomes, token_response) do |index|
      next unless index.zero?

      waiters_started.pop
      sleep(0.05)
    end
    [tokens, waiters_started]
  end

  def api_ok(tokens)
    ->(**request) { token_request?(request) ? tokens.call : response(200, {}) }
  end

  def hung_api(endpoint)
    ->(**request) { token_request?(request) ? endpoint.call(request.fetch(:timeout)) : response(200, {}) }
  end

  def post_or_error(transport)
    transport.post("/v1/example", "{}", idempotent: true)
  rescue Error => error
    error
  end

  class HungTokenEndpoint
    attr_reader :calls

    def initialize(token)
      @token = token
      @calls = 0
      @mutex = Mutex.new
      @released = Queue.new
    end

    def call(timeout)
      first = @mutex.synchronize { (@calls += 1) == 1 }
      raise Timeout::Error if first && @released.pop(timeout: timeout).nil?

      @token
    end

    def release
      @released << true
    end
  end
end
