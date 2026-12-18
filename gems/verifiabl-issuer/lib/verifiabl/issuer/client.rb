# frozen_string_literal: true

require "json"

module Verifiabl
  module Issuer
    class Client
      Response = Transport::Response
      ISSUER_SCOPE = "verifiabl:issuer"
      TOKEN_STORE_LABEL = "verifiabl-issuer"
      ERRORS = Transport::Errors.new(base: Error, transport: TransportError, timeout: TimeoutError, auth: AuthError)
      private_constant :ERRORS

      def self.request_id(headers)
        Transport.request_id(headers)
      end

      # The optional transport is a supported integration seam for test doubles
      # and custom HTTP adapters. Timing and retry dependencies remain internal.
      #
      # @param configuration [Configuration] client credentials and request settings
      # @param transport [#call, nil] adapter called with `method:`, `url:`,
      #   `headers:`, `body:`, and `timeout:`. It must return an object with
      #   `status`, `headers`, and `body` readers. The adapter owns its own
      #   I/O timeouts and connection cleanup; it is not asynchronously interrupted.
      def initialize(configuration, transport: nil)
        @settings = build_settings(configuration)
        configure_runtime_dependencies(transport: transport)
      end

      # Registers non-PII data under an issuer-generated reference. When the
      # caller omits one, generate it once before the request loop so every
      # automatic retry uses the same idempotency key. Callers that need to
      # retry from another process or invocation should generate, persist, and
      # pass the reference explicitly.
      def register_non_pii(verifiabl_reference: nil, **registration)
        reference = verifiabl_reference || Payload.generate_reference
        Validation.reference!(reference)
        body = Serialization.registration_to_wire(**registration).merge("verifiabl_reference" => reference)
        parsed = post("/v1/registerNonPII", body, idempotent: true)
        Responses.registration(parsed, expected_reference: reference)
      end

      def register_non_pii_batch(records)
        body, indices, errors = Serialization.prepare_batch(records: records)
        results = local_batch_results(records, errors)
        merge_batch_results!(results, records, body, indices) unless indices.empty?
        Responses::BatchRegistration.new(results: results.freeze)
      end

      def register_and_build_barcode(encrypted_pii:, **registration)
        body = Serialization.register_and_build_barcode_to_wire(encrypted_pii: encrypted_pii, **registration)
        Responses.barcode_registration(post("/v1/registerAndBuildBarcode", body, idempotent: false))
      end

      private

      def local_batch_results(records, errors)
        results = Array.new(records.length)
        errors.each do |index, detail|
          record = records.fetch(index)
          results[index] = Responses::BatchRecord.new(
            status: "error", verifiabl_reference: record[:verifiabl_reference] || record["verifiabl_reference"],
            external_id: record[:external_id] || record["external_id"], code: "VALIDATION_FAILED", detail:
          )
        end
        results
      end

      def merge_batch_results!(results, records, body, indices)
        parsed = post("/v1/registerNonPIIBatch", body, idempotent: true)
        remote = Responses.batch_registration(parsed, expected_records: indices.map { |index| records.fetch(index) })
        indices.each_with_index { |index, position| results[index] = remote.results.fetch(position) }
      end

      def post(path, body, idempotent:)
        parse_response(@api_transport.post(path, JSON.generate(body), idempotent: idempotent))
      end

      def parse_response(response)
        return @api_transport.parse_success_body(response) if response.status.between?(200, 299)

        parsed = parse_json(response.body)
        error_class = (ApiError.valid_body?(parsed) && parsed["code"] == "IV_REUSED") ? IvReuseError : ApiError
        raise error_class.new(
          status: response.status,
          body: parsed,
          request_id: self.class.request_id(response.headers),
          retry_after: @api_transport.retry_after(response)
        )
      end

      def parse_json(value)
        JSON.parse(value)
      rescue JSON::ParserError
        nil
      end

      def build_settings(configuration)
        origins = Payload.resolve_environment(configuration.environment)
        token_url = Transport::Urls.token_url(configuration.token_url || origins.fetch(:token_url))
        issuer_base_url = Transport::Urls.api_origin(configuration.issuer_base_url || origins.fetch(:issuer_base_url), "issuer_base_url")
        Transport::Settings.new(
          client_id: frozen_copy(configuration.client_id),
          client_secret: frozen_copy(configuration.client_secret),
          token_url: token_url,
          api_base_url: issuer_base_url,
          scope: ISSUER_SCOPE,
          timeout: configuration.timeout,
          max_retries: configuration.max_retries,
          user_agent: "verifiabl-issuer-ruby/#{VERSION} (ruby #{RUBY_VERSION})",
          token_store: configuration.token_store,
          token_store_label: TOKEN_STORE_LABEL,
          on_request: configuration.on_request,
          on_response: configuration.on_response,
          on_error: configuration.on_error
        )
      end

      # The shared store's keys are derived once from these credentials, so the
      # caller must not be able to change them afterwards: a secret swapped
      # later would store another account's token under this account's entry.
      def frozen_copy(value)
        value.is_a?(String) ? value.dup.freeze : value
      end

      # Tests replace time, sleep and randomness through this seam.
      def configure_runtime_dependencies(transport: nil, **runtime)
        @api_transport = Transport::ApiTransport.new(
          @settings,
          errors: ERRORS,
          adapter: transport,
          runtime: Transport::Runtime.system(**runtime)
        )
      end
    end
  end
end
