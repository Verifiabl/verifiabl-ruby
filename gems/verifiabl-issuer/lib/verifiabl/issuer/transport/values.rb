# frozen_string_literal: true

# Generated from shared/transport/values.rb by script/sync_transport.rb. Do not edit.

module Verifiabl::Issuer::Transport
  # What an adapter returns. Adapters may return any object with these readers.
  Response = Data.define(:status, :headers, :body)

  CachedToken = Data.define(:value, :issued_at, :expires_at)

  # The error classes of the gem that builds this transport in. `transport`
  # failures are retried; `timeout` is a `transport` subclass that is not.
  # Errors of the `base` class raised by an adapter pass through unchanged.
  Errors = Data.define(:base, :transport, :timeout, :auth)

  # `api_base_url` is also the token audience. `token_store_label` names the
  # gem in shared token store keys, so each gem's tokens stay apart.
  Settings = Data.define(
    :client_id,
    :client_secret,
    :token_url,
    :api_base_url,
    :scope,
    :timeout,
    :max_retries,
    :user_agent,
    :token_store,
    :token_store_label,
    :on_request,
    :on_response,
    :on_error
  )

  # Time, sleep and randomness, replaceable in tests.
  Runtime = Data.define(:clock, :monotonic_clock, :sleeper, :random) do
    def self.system(**overrides)
      new(
        clock: -> { Time.now },
        monotonic_clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) },
        sleeper: ->(seconds) { sleep(seconds) },
        random: Random.new
      ).with(**overrides.compact)
    end
  end

  # A token request that may succeed if sent again. `retry_delay` is the
  # response's positive `Retry-After` in seconds, if it had one.
  TokenFailure = Data.define(:error, :cause, :retry_delay)

  # The retries one call has left. Token requests and API requests draw on
  # the same budget, so a token outage cannot multiply a call's attempts.
  class RetryBudget
    def initialize(max_retries)
      @max_retries = max_retries
      @used = 0
    end

    # The number of the next retry, counting from 1, for its backoff.
    def next_retry = @used + 1

    def left? = @used < @max_retries

    def spend!
      @used += 1
    end
  end

  REQUEST_ID_HEADER = "x-request-id"

  def self.header(headers, name)
    headers[name] || headers.find { |key, _| key.casecmp?(name) }&.last
  end

  def self.request_id(headers)
    value = header(headers, REQUEST_ID_HEADER)
    value if value.is_a?(String) && !value.empty?
  end
end
