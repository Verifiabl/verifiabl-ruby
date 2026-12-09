# frozen_string_literal: true

# Generated from shared/transport.rb by script/sync_transport.rb. Do not edit.

require_relative "transport/values"
require_relative "transport/instrumentation"
require_relative "transport/urls"
require_relative "transport/net_http_adapter"
require_relative "transport/shared_token_store"
require_relative "transport/api_transport"

# The OAuth, retry and deadline transport that every Verifiabl gem builds in.
# `script/sync_transport.rb` copies it into each gem under that gem's own
# namespace, so two gems at different versions never share a constant.
#
# @api private
module Verifiabl::Issuer::Transport
end
