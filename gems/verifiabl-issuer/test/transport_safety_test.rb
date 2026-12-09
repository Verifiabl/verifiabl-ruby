# frozen_string_literal: true

require "json"
require "net/http"
require_relative "test_helper"

class TransportSafetyTest < Minitest::Test
  REFERENCE = "AbCdEfGhIjKlMnOpQrStUv"
  EMPLOYEE_NAME = "Taylor Nguyen"

  def test_a_retry_after_beyond_the_deadline_raises_the_rate_limit_at_once
    sleeps = []
    api_calls = 0
    client = build_client(lambda do |**request|
      next token_response if token_request?(request)

      api_calls += 1
      response(429, {code: "RATE_LIMITED", error: "Slow down"}, headers: {"retry-after" => "60"})
    end, sleeper: ->(seconds) { sleeps << seconds })

    error = assert_raises(Verifiabl::Issuer::ApiError) { client.register_non_pii(verifiabl_reference: REFERENCE, **registration) }

    assert_equal 429, error.status
    assert_equal 1, api_calls
    assert_empty sleeps
  end

  def test_a_network_retry_beyond_the_deadline_raises_the_network_error
    elapsed = 0.0
    client = build_client(lambda do |**request|
      next token_response if token_request?(request)

      raise Errno::ECONNRESET
    end, timeout: 0.2, monotonic_clock: -> { elapsed }, sleeper: ->(seconds) { elapsed += seconds })

    error = assert_raises(Verifiabl::Issuer::TransportError) { client.register_non_pii(verifiabl_reference: REFERENCE, **registration) }

    refute_kind_of Verifiabl::Issuer::TimeoutError, error
    assert_match("Connection reset", error.message)
  end

  def test_a_zero_retry_after_waits_the_normal_backoff
    sleeps = []
    api_calls = 0
    client = build_client(lambda do |**request|
      next token_response if token_request?(request)

      api_calls += 1
      next response(503, {}, headers: {"Retry-After" => "0"}) if api_calls == 1

      response(200, {verifiabl_reference: REFERENCE})
    end, sleeper: ->(seconds) { sleeps << seconds })

    client.register_non_pii(verifiabl_reference: REFERENCE, **registration)

    assert_equal 1, sleeps.length
    assert_operator sleeps.first, :>=, 0.25
  end

  def test_reads_retry_after_whatever_its_case
    sleeps = []
    api_calls = 0
    client = build_client(lambda do |**request|
      next token_response if token_request?(request)

      api_calls += 1
      next response(503, {}, headers: {"Retry-After" => "2"}) if api_calls == 1

      response(200, {verifiabl_reference: REFERENCE})
    end, sleeper: ->(seconds) { sleeps << seconds })

    client.register_non_pii(verifiabl_reference: REFERENCE, **registration)

    assert_equal [2], sleeps
  end

  def test_rejects_a_token_that_is_unsafe_in_a_header
    ["secret-token\r\nX-Injected: 1", "secret token", "secret-tökën"].each do |token|
      client = build_client(lambda do |**request|
        next response(200, {access_token: token, token_type: "Bearer", expires_in: 3600}) if token_request?(request)

        flunk "must not send an unsafe token"
      end)

      error = assert_raises(Verifiabl::Issuer::AuthError) { client.register_non_pii(verifiabl_reference: REFERENCE, **registration) }

      assert_equal "OAuth token response is invalid", error.message
      assert_equal 200, error.status
      refute_includes full_report(error), "secret"
    end
  end

  def test_malformed_success_json_keeps_the_body_out_of_errors
    api_calls = 0
    body = %({"verifiabl_reference": "#{REFERENCE}", "employee_name": "#{EMPLOYEE_NAME}",)
    client = build_client(lambda do |**request|
      next token_response if token_request?(request)

      api_calls += 1
      Verifiabl::Issuer::Client::Response.new(status: 200, headers: {}, body: body)
    end)

    error = assert_raises(Verifiabl::Issuer::TransportError) { client.register_non_pii(verifiabl_reference: REFERENCE, **registration) }

    assert_equal 1, api_calls
    refute_includes full_report(error), EMPLOYEE_NAME
  end

  def test_protocol_errors_are_retried_without_quoting_the_response
    api_calls = 0
    client = build_client(lambda do |**request|
      next token_response if token_request?(request)

      api_calls += 1
      raise Net::HTTPBadResponse, "wrong status line: #{EMPLOYEE_NAME.inspect}"
    end, max_retries: 1, sleeper: ->(_seconds) {})

    error = assert_raises(Verifiabl::Issuer::TransportError) { client.register_non_pii(verifiabl_reference: REFERENCE, **registration) }

    assert_equal 2, api_calls
    assert_equal "Verifiabl request failed: Net::HTTPBadResponse", error.message
    refute_includes full_report(error), EMPLOYEE_NAME
  end

  def test_rejects_credentials_in_endpoint_urls_without_quoting_them
    {
      issuer_base_url: "https://user:hunter2@register.sandbox.verifiabl.io",
      token_url: "https://user:hunter2@auth.sandbox.verifiabl.io/oauth/token"
    }.each do |setting, url|
      configuration = Verifiabl::Issuer::Configuration.new(setting => url)

      error = assert_raises(ArgumentError) { Verifiabl::Issuer::Client.new(configuration) }

      refute_includes full_report(error), "hunter2"
    end
  end

  def test_accepts_the_staging_auth_host_and_localhost_names
    %w[
      https://auth.staging.verifiabl.io/oauth/token
      https://auth.agent1.vf.localhost/oauth/token
      http://auth.localhost/oauth/token
    ].each do |url|
      Verifiabl::Issuer::Client.new(Verifiabl::Issuer::Configuration.new(token_url: url))
    end
  end

  def test_rejects_lookalike_token_hosts
    %w[
      http://auth.staging.verifiabl.io/oauth/token
      https://auth.staging.verifiabl.io.example/oauth/token
      https://localhost.example/oauth/token
      https://evillocalhost/oauth/token
    ].each do |url|
      configuration = Verifiabl::Issuer::Configuration.new(token_url: url)

      assert_raises(ArgumentError) { Verifiabl::Issuer::Client.new(configuration) }
    end
  end

  def test_an_unparseable_url_is_not_quoted
    configuration = Verifiabl::Issuer::Configuration.new(issuer_base_url: "https://user:hunter2@exa mple.com")

    error = assert_raises(ArgumentError) { Verifiabl::Issuer::Client.new(configuration) }

    assert_equal "issuer_base_url is invalid", error.message
    assert_nil error.cause
  end

  private

  # The message, inspection and cause chain of an error, as a log would show them.
  def full_report(error)
    reports = []
    while error
      reports << error.message << error.inspect << error.full_message(highlight: false)
      error = error.cause
    end
    reports.join("\n")
  end

  def build_client(transport, max_retries: 2, timeout: 30, **runtime)
    configuration = Verifiabl::Issuer::Configuration.new(
      client_id: "client",
      client_secret: "secret",
      environment: :sandbox,
      max_retries: max_retries,
      timeout: timeout
    )
    client = Verifiabl::Issuer::Client.new(configuration, transport: transport)
    client.send(:configure_runtime_dependencies, transport: transport, **runtime) unless runtime.empty?
    client
  end

  def token_request?(request)
    request.fetch(:url).include?("/oauth/token")
  end

  def token_response
    response(200, {access_token: "token", token_type: "Bearer", expires_in: 3600})
  end

  def response(status, body, headers: {})
    Verifiabl::Issuer::Client::Response.new(status: status, headers: headers, body: JSON.generate(body))
  end

  def registration
    {
      schema: "au.payslip.v2",
      issued_at: "2026-06-11T00:00:00Z",
      payslip_non_pii: {period_start: "2026-06-01", period_end: "2026-06-15", payment_date: "2026-06-18",
                        currency: "AUD", gross: "1234.56", paygw: "234.56", net: "1000.00"},
      encryption_metadata: {iv: "\0".b * 12, tag: "\0".b * 16}
    }
  end
end
