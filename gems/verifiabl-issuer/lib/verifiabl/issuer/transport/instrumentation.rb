# frozen_string_literal: true

# Generated from shared/transport/instrumentation.rb by script/sync_transport.rb. Do not edit.

module Verifiabl::Issuer::Transport
  module Instrumentation
    module_function

    # @param hooks [#on_request, #on_response, #on_error] callables or nil
    def observe_request(payload, hooks, monotonic_clock)
      started_at = monotonic_clock.call
      emit(:request, payload, hooks.on_request)
      response = yield
      emit(
        :response,
        payload.merge(
          status: response.status,
          elapsed_ms: elapsed_ms(started_at, monotonic_clock),
          request_id: Verifiabl::Issuer::Transport.request_id(response.headers)
        ),
        hooks.on_response
      )
      response
    rescue => error
      emit(
        :error,
        payload.merge(elapsed_ms: elapsed_ms(started_at, monotonic_clock), error: error),
        hooks.on_error
      )
      raise
    end

    # Reports a failure that the SDK recovered from, such as a token store
    # outage, so it is visible without changing request behaviour.
    def emit_error(payload, on_error)
      emit(:error, payload, on_error)
    end

    def emit(type, payload, callback)
      event = payload.freeze
      begin
        callback&.call(event)
      rescue
        # Observability hooks must not change API request behaviour.
      end
    end
    private_class_method :emit

    def elapsed_ms(started_at, monotonic_clock)
      (monotonic_clock.call - started_at) * 1000
    end
    private_class_method :elapsed_ms
  end
end
