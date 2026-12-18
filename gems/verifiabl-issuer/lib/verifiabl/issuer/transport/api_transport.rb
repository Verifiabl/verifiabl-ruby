# frozen_string_literal: true

# Generated from shared/transport/api_transport.rb by script/sync_transport.rb. Do not edit.

require "json"
require "net/http"
require "openssl"
require "time"
require "timeout"
require "zlib"

module Verifiabl::Issuer::Transport
  # Sends authenticated JSON requests to a Verifiabl API. It fetches, caches
  # and refreshes OAuth tokens, retries a 401 once with a fresh token,
  # retries transient failures and applies one deadline to the whole call.
  # It is thread-safe, and a forked child gets its own token cache.
  class ApiTransport
    RETRY_BASE_SECONDS = 0.5
    RETRY_MAX_SECONDS = 8.0
    SHARED_FETCH_POLL_SECONDS = 0.1
    SHARED_FETCH_MAX_POLL_SECONDS = 1.0
    REJECTED_TOKEN_MIN_AGE_SECONDS = 60
    TOKEN_FETCH_TIMEOUT_SECONDS = 10
    # Visible ASCII only, so a token can never split or corrupt the
    # Authorization header.
    HEADER_SAFE_TOKEN = /\A[\x21-\x7E]+\z/
    NETWORK_ERRORS = [SystemCallError, IOError, SocketError].freeze
    # Their messages can quote response bytes, so only the class is reported.
    PROTOCOL_ERRORS = [
      Net::HTTPBadResponse,
      Net::HTTPHeaderSyntaxError,
      Net::ProtocolError,
      OpenSSL::SSL::SSLError,
      Zlib::Error
    ].freeze

    # @param settings [Settings]
    # @param errors [Errors] the calling gem's error classes
    # @param adapter [#call, nil] see the gem's `transport:` option
    # @param runtime [Runtime]
    def initialize(settings, errors:, adapter: nil, runtime: Runtime.system)
      validate_settings!(settings)
      raise ArgumentError, "transport must respond to call" unless adapter.nil? || adapter.respond_to?(:call)

      @settings = settings
      @errors = errors
      @adapter = adapter || NetHttpAdapter
      @runtime = runtime
      @random = runtime.random
      @token_store = build_token_store(settings)
      @token_mutex = Mutex.new
      @token_fetch = nil
      @token_fetch_limit = TOKEN_FETCH_TIMEOUT_SECONDS
      @token_failures = 0
      @process_id = Process.pid
    end

    # POSTs a JSON body and returns the last response: a success, a response
    # that is not retried, or one whose retry would not finish before the
    # deadline. An idempotent call retries 408, 429, 5xx and network faults;
    # any other call retries only 429, which the API sends before processing.
    # Every call retries the OAuth token request on the same statuses and
    # network faults, within the same `max_retries`.
    #
    # @param headers [Hash{String => String}] sent with every attempt, such
    #   as an `Idempotency-Key`
    def post(path, body, idempotent:, headers: {})
      deadline = monotonic + @settings.timeout
      budget = RetryBudget.new(@settings.max_retries)
      loop do
        ensure_before_deadline!(deadline)
        response = send_with_auth(path, body, headers, deadline, budget)
        return response unless retried_response?(response, idempotent, budget, deadline)
      rescue @errors.timeout
        raise
      rescue @errors.transport
        raise unless idempotent && retry_after_wait?(budget, backoff(budget.next_retry), deadline)
      end
    end

    # The response's positive `Retry-After` in seconds, or nil.
    def retry_after(response)
      seconds = retry_after_seconds(Verifiabl::Issuer::Transport.header(response.headers, "retry-after"))
      seconds if seconds&.positive?
    end

    # The JSON object in a 2xx response. The error does not quote the body,
    # which can hold payslip values.
    def parse_success_body(response)
      parsed = parse_json(response.body)
      raise @errors.transport, "Verifiabl API returned an invalid JSON response" unless parsed.is_a?(Hash)

      parsed
    end

    private

    # Waits before retrying a response and returns true, or returns false
    # when the response is final.
    def retried_response?(response, idempotent, budget, deadline)
      retryable_status?(response.status, idempotent) &&
        retry_after_wait?(budget, retry_delay(response, budget.next_retry), deadline)
    end

    def retryable_status?(status, idempotent)
      status == 429 || (idempotent && (status == 408 || status.between?(500, 599)))
    end

    def send_with_auth(path, body, headers, deadline, budget)
      token = access_token(deadline, budget)
      response = api_request(path, body, headers, token.value, deadline)
      return response unless response.status == 401 && replaceable?(token)

      invalidate_token(token.value, deadline)
      api_request(path, body, headers, access_token(deadline, budget, rejected: token.value).value, deadline)
    end

    # A token the API rejects within a minute of its fetch is not replaced:
    # a replacement would be rejected too, once per request.
    def replaceable?(token)
      now - token.issued_at >= REJECTED_TOKEN_MIN_AGE_SECONDS
    end

    def api_request(path, body, headers, token, deadline)
      url = @settings.api_base_url + path
      Instrumentation.observe_request({method: "POST", url: url, path: path}, @settings, @runtime.monotonic_clock) do
        request(
          method: :post,
          url: url,
          headers: json_headers.merge(headers, {"authorization" => "Bearer #{token}"}),
          body: body,
          deadline: deadline
        )
      end
    end

    def json_headers
      {"content-type" => "application/json", "accept" => "application/json", "user-agent" => @settings.user_agent}
    end

    # A token the API just rejected is never reused, whichever layer still
    # holds it: the shared store keeps it until a replacement overwrites it.
    def access_token(deadline, budget, rejected: nil)
      reset_token_cache_after_fork!
      cached = @token
      return cached if usable_token?(cached, now, rejected)

      ensure_before_deadline!(deadline)
      failures_before_waiting = @token_failures
      found = with_token_lock(deadline) { token_or_fetch(deadline, budget, rejected, failures_before_waiting) }
      return found unless found.is_a?(TokenFetch)

      token = wait_for_fetch(found, deadline)
      ensure_before_deadline!(deadline)
      token
    end

    # Runs under the token lock.
    def token_or_fetch(deadline, budget, rejected, failures_before_waiting)
      return @token if usable_token?(@token, now, rejected)
      # The fetch this thread waited on has spent its retries, so share
      # its failure rather than retry again.
      raise @last_token_failure.dup if @token_failures != failures_before_waiting
      return @token_fetch if @token_fetch

      found = shared_token(rejected) || fetch_or_wait(deadline, rejected, budget)
      return found if found.is_a?(TokenFetch)

      @token = found
      # The store owns its timeouts, like a transport adapter, so a slow
      # store is only noticed afterwards. The token is kept either way: it
      # was paid for, and the next request can use it.
      ensure_before_deadline!(deadline)
      found
    end

    # Fresh enough to use without looking for a renewal.
    def usable_token?(token, time, rejected)
      token && token.value != rejected && token_fresh?(token, time)
    end

    # Due for renewal but still accepted by the API.
    def valid_token?(token, time, rejected)
      token && token.value != rejected && token.expires_at > time
    end

    def token_fresh?(token, time)
      ttl = token.expires_at - token.issued_at
      token.expires_at - time > [60, ttl / 2].min
    end

    # The store read takes time, so freshness is judged by the clock after
    # it returns, not before.
    def shared_token(rejected = nil)
      token = @token_store&.read(now)
      token if usable_token?(token, now, rejected)
    end

    # Workers that share a store find its token due, or missing after a
    # quiet period, at the same time. One claims the fetch. A worker with a
    # valid token keeps using it. A worker with none polls the store, and
    # claims the fetch itself if the claim expires. The poll interval
    # doubles up to one second, so a stalled claimant costs a large fleet
    # about one store read per worker each second.
    def fetch_or_wait(deadline, rejected, budget)
      poll_seconds = SHARED_FETCH_POLL_SECONDS
      loop do
        fetch_deadline = monotonic + @token_fetch_limit
        return start_token_fetch(fetch_deadline, deadline, budget) if fetch_claim_mine?(deadline, fetch_deadline, rejected)
        return @token if valid_token?(@token, now, rejected)

        ensure_before_deadline!(deadline)
        @runtime.sleeper.call([poll_seconds, remaining_time(deadline)].min)
        poll_seconds = [poll_seconds * 2, SHARED_FETCH_MAX_POLL_SECONDS].min
        ensure_before_deadline!(deadline)
        token = shared_token(rejected)
        return token if token
      end
    end

    # True when this process should fetch: there is no store, the API
    # rejected the stored token, or no process holds the claim. The claim
    # ends at the token request's deadline, so it covers the time the store
    # calls take as well. A refused claim is read back: a store that
    # swallows a backend error returns `false` for the write and `nil` for
    # the read.
    def fetch_claim_mine?(deadline, fetch_deadline, rejected)
      return true if @token_store.nil? || rejected

      ensure_before_deadline!(deadline)
      return false if @token_store.fetch_claim_held?

      ensure_before_deadline!(deadline)
      return true unless @token_store.claim_fetch(remaining_time(fetch_deadline).ceil) == false

      ensure_before_deadline!(deadline)
      !@token_store.fetch_claim_held?
    end

    # The request runs in its own thread to its own limit, so a call that
    # times out leaves it to the calls still waiting and a late token is
    # kept. The limit also bounds the fetch claim, and retries stay inside
    # it, so the claim outlasts them; a holder that fails leaves the claim
    # to lapse, and a waiting process then claims the next fetch.
    def start_token_fetch(fetch_deadline, call_deadline, budget)
      fetch = TokenFetch.new
      Thread.new { run_token_fetch(fetch, fetch_deadline, [call_deadline, fetch_deadline].min, budget) }
      # Published only once the thread exists, so a failed Thread.new leaves no
      # request for later calls to wait on. The thread cannot finish first: it
      # needs the token lock this call holds.
      @token_fetch = fetch
      fetch
    end

    def run_token_fetch(fetch, fetch_deadline, retry_deadline, budget)
      token = failure = nil
      begin
        token = fetch_and_share_token(fetch_deadline, budget, retry_deadline)
      rescue @errors.timeout
        failure = @errors.auth.new("The Verifiabl OAuth token request did not finish within #{@token_fetch_limit} seconds")
      rescue => error
        failure = error
      ensure
        finish_token_fetch(fetch, token, failure)
      end
    end

    # Caches the token and retires the request in one step, so a call that
    # rejects the new token with a 401 starts a new request instead of
    # joining this one.
    def finish_token_fetch(fetch, token, failure)
      @token_mutex.synchronize do
        if token
          @token = token
        else
          failure ||= @errors.auth.new("The Verifiabl OAuth token request was interrupted")
          record_token_failure(failure)
        end
        @token_fetch = nil if @token_fetch.equal?(fetch)
        fetch.finish(token, failure)
      end
    end

    # Waits without the token lock, which another call may hold past this
    # call's deadline.
    def wait_for_fetch(fetch, deadline)
      until fetch.wait(remaining_time(deadline).clamp(0..))
        ensure_before_deadline!(deadline)
      end
      raise fetch.failure.dup if fetch.failure

      fetch.token
    end

    def fetch_and_share_token(fetch_deadline, budget, retry_deadline = fetch_deadline)
      token = fetch_token(fetch_deadline, budget, retry_deadline)
      @token_store&.write(token, token.issued_at)
      token
    end

    def record_token_failure(failure)
      return unless failure.is_a?(@errors.auth)

      @last_token_failure = failure
      @token_failures += 1
    end

    def invalidate_token(rejected, deadline)
      reset_token_cache_after_fork!
      with_token_lock(deadline) { @token = nil if @token&.value == rejected }
    end

    def with_token_lock(deadline)
      until @token_mutex.try_lock
        ensure_before_deadline!(deadline)
        @runtime.sleeper.call([0.01, remaining_time(deadline)].min.clamp(0, 0.01))
      end
      begin
        ensure_before_deadline!(deadline)
        yield
      ensure
        @token_mutex.unlock
      end
    end

    # Forking while another thread refreshes a token leaves the child with a
    # permanently locked copy of the parent's mutex. A child has one thread
    # immediately after fork, so replacing this local state before locking is
    # safe and gives it an independent token cache.
    #
    # Each child also inherits the parent's random generator state. A fresh
    # generator stops children from retrying in lockstep.
    def reset_token_cache_after_fork!
      return if @process_id == Process.pid

      @token_mutex = Mutex.new
      @token_fetch = nil
      @token = nil
      @token_failures = 0
      @last_token_failure = nil
      @random = Random.new
      @process_id = Process.pid
    end

    # Retries 408, 429, 5xx and network faults within the retry budget,
    # honouring `Retry-After`. Requests end at `deadline`; a retry must
    # also fit before `retry_deadline`.
    def fetch_token(deadline, budget, retry_deadline = deadline)
      validate_credentials!
      loop do
        outcome = token_attempt(deadline)
        return outcome if outcome.is_a?(CachedToken)

        unless retry_after_wait?(budget, outcome.retry_delay || backoff(budget.next_retry), retry_deadline)
          raise outcome.error, cause: outcome.cause
        end
      end
    end

    # The clock is sampled when the request starts, after any store miss or
    # retry wait: a token dated from before them would look older than it is.
    def token_attempt(deadline)
      time = now
      response = request(method: :post, url: @settings.token_url, headers: json_headers, body: token_request_body, deadline: deadline)
      return retryable_token_failure(response) if retryable_status?(response.status, true)

      token_from(response, time)
    rescue @errors.timeout
      raise
    rescue @errors.transport => error
      unreachable_token_failure(error)
    end

    def token_from(response, time)
      parsed = parse_json(response.body)
      validate_token_response!(response, parsed)
      CachedToken.new(value: parsed["access_token"], issued_at: time, expires_at: time + parsed["expires_in"])
    end

    def unreachable_token_failure(error)
      TokenFailure.new(
        error: @errors.auth.new("Could not reach the Verifiabl OAuth token endpoint: #{error.message}"),
        cause: error,
        retry_delay: nil
      )
    end

    def retryable_token_failure(response)
      error = token_response_error("OAuth token request failed", response)
      TokenFailure.new(error: error, cause: nil, retry_delay: error.retry_after)
    end

    def token_response_error(message, response)
      @errors.auth.new(message, status: response.status, retry_after: retry_after(response))
    end

    def validate_credentials!
      valid_id = @settings.client_id.is_a?(String) && !@settings.client_id.strip.empty?
      valid_secret = @settings.client_secret.is_a?(String) && !@settings.client_secret.strip.empty?
      raise @errors.auth, "client_id and client_secret are required" unless valid_id && valid_secret
    end

    def token_request_body
      JSON.generate(
        grant_type: "client_credentials",
        client_id: @settings.client_id.strip,
        client_secret: @settings.client_secret.strip,
        audience: @settings.api_base_url,
        scope: @settings.scope
      )
    end

    def validate_token_response!(response, parsed)
      raise token_response_error("OAuth token request failed", response) unless response.status.between?(200, 299)

      valid = parsed.is_a?(Hash) && valid_access_token?(parsed) && valid_token_expiry?(parsed["expires_in"])
      raise token_response_error("OAuth token response is invalid", response) unless valid
    end

    def valid_access_token?(parsed)
      token_type = parsed["token_type"]
      parsed["access_token"].is_a?(String) && HEADER_SAFE_TOKEN.match?(parsed["access_token"]) &&
        token_type.is_a?(String) && token_type.casecmp?("Bearer")
    end

    def valid_token_expiry?(value)
      value.is_a?(Numeric) && value.finite? && value.positive?
    end

    # A missing, zero or past `Retry-After` waits the normal backoff, so a
    # retry never follows its failure immediately.
    def retry_delay(response, attempt)
      retry_after(response) || backoff(attempt)
    end

    def retry_after_seconds(value)
      return unless value.is_a?(String)

      Integer(value, exception: false) || (Time.httpdate(value) - now)
    rescue ArgumentError
      nil
    end

    def backoff(attempt)
      capped = [RETRY_MAX_SECONDS, RETRY_BASE_SECONDS * (2**(attempt - 1))].min
      (capped / 2) + ((capped / 2) * @random.rand)
    end

    # Spends a retry and waits. False when none is left or the wait would
    # not finish before the deadline, so the call ends with the failure it
    # has instead of a timeout.
    def retry_after_wait?(budget, seconds, deadline)
      return false unless budget.left? && seconds < remaining_time(deadline)

      budget.spend!
      @runtime.sleeper.call(seconds)
      ensure_before_deadline!(deadline)
      true
    end

    # Avoids Timeout.timeout: asynchronous interruption can corrupt adapter
    # socket state. Adapters enforce I/O timeouts; the deadline is checked
    # between operations.
    def request(deadline:, **options)
      ensure_before_deadline!(deadline)
      response = @adapter.call(**options, timeout: remaining_time(deadline))
      ensure_before_deadline!(deadline)
      response
    rescue @errors.base
      raise
    rescue Timeout::Error
      raise timeout_error
    rescue *PROTOCOL_ERRORS => error
      raise @errors.transport.new("Verifiabl request failed: #{error.class}"), cause: nil
    rescue *NETWORK_ERRORS => error
      raise @errors.transport, "Verifiabl request failed: #{error.message}"
    end

    def parse_json(value)
      JSON.parse(value)
    rescue JSON::ParserError
      nil
    end

    def validate_settings!(settings)
      timeout = settings.timeout
      max_retries = settings.max_retries
      raise ArgumentError, "timeout must be positive" unless timeout.is_a?(Numeric) && timeout.finite? && timeout.positive?
      raise ArgumentError, "max_retries must be a non-negative integer" unless max_retries.is_a?(Integer) && max_retries >= 0
    end

    def build_token_store(settings)
      backend = settings.token_store
      return if backend.nil?
      raise ArgumentError, "token_store must respond to read and write" unless SharedTokenStore.valid_backend?(backend)
      # Invalid credentials fail at the token fetch, as they do without a store.
      return unless settings.client_id.is_a?(String) && settings.client_secret.is_a?(String)

      SharedTokenStore.new(
        backend,
        client_secret: settings.client_secret.strip,
        identity: [settings.token_url, settings.client_id.strip, settings.api_base_url, settings.scope],
        label: settings.token_store_label,
        on_error: settings.on_error
      )
    end

    def timeout_error
      @errors.timeout.new(@settings.timeout)
    end

    def now
      @runtime.clock.call
    end

    def monotonic
      @runtime.monotonic_clock.call
    end

    def remaining_time(deadline)
      deadline - monotonic
    end

    def deadline_expired?(deadline)
      remaining_time(deadline) <= 0
    end

    def ensure_before_deadline!(deadline)
      raise timeout_error if deadline_expired?(deadline)
    end

    # This process's token request, which concurrent calls share. It has its
    # own lock, so a call waits for it without holding the token lock.
    class TokenFetch
      attr_reader :token, :failure

      def initialize
        @lock = Mutex.new
        @finished = ConditionVariable.new
        @done = false
      end

      def finish(token, failure)
        @lock.synchronize do
          @token = token
          @failure = failure
          @done = true
          @finished.broadcast
        end
      end

      def wait(timeout)
        @lock.synchronize do
          @finished.wait(@lock, timeout) unless @done
          @done
        end
      end
    end
  end
end
