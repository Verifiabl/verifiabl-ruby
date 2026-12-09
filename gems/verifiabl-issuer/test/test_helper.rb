# frozen_string_literal: true

require "minitest/autorun"
require "verifiabl-issuer"

module Minitest
  class Test
    private

    # The client's shared transport, for tests that reach its token cache.
    def api_transport(client)
      client.instance_variable_get(:@api_transport)
    end
  end
end
