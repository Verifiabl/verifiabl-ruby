# frozen_string_literal: true

# Generated from shared/transport/urls.rb by script/sync_transport.rb. Do not edit.

require "ipaddr"
require "uri"

module Verifiabl::Issuer::Transport
  # Validates configured endpoints. Messages name the setting, never the
  # value, because a URL can carry credentials.
  module Urls
    VERIFIABL_AUTH_HOSTS = %w[auth.verifiabl.io auth.sandbox.verifiabl.io auth.staging.verifiabl.io].freeze

    module_function

    # An https origin, or http on loopback for development.
    def api_origin(value, name)
      uri = parse_absolute_url(value, name)
      secure = uri.scheme == "https"
      local = uri.scheme == "http" && loopback_host?(uri.hostname)
      raise ArgumentError, "#{name} must use https, except for loopback development URLs" unless secure || local

      normalized_origin(uri)
    end

    def token_url(value)
      uri = parse_absolute_url(value, "token_url", allow_path: true)
      allowed_verifiabl = uri.scheme == "https" && VERIFIABL_AUTH_HOSTS.include?(uri.host.downcase)
      allowed_loopback = %w[http https].include?(uri.scheme) && loopback_host?(uri.hostname)
      raise ArgumentError, "token_url must use a Verifiabl auth host, or loopback for development" unless allowed_verifiabl || allowed_loopback

      uri.to_s
    end

    def parse_absolute_url(value, name, allow_path: false)
      raise ArgumentError, "#{name} must be a URL" unless value.is_a?(String)

      uri = URI.parse(value)
      requirement = allow_path ? "an absolute URL" : "an absolute origin without a path"
      raise ArgumentError, "#{name} must be #{requirement}" if invalid_absolute_url?(uri, allow_path)

      uri
    rescue URI::InvalidURIError
      raise ArgumentError, "#{name} is invalid", cause: nil
    end

    # Credentials in a URL would reach request lines and the token audience.
    def invalid_absolute_url?(uri, allow_path)
      invalid_path = !allow_path && !["", "/"].include?(uri.path)
      !uri.absolute? || uri.host.nil? || uri.userinfo || uri.query || uri.fragment || invalid_path
    end

    def normalized_origin(uri)
      port = (uri.port == uri.default_port) ? "" : ":#{uri.port}"
      hostname = uri.hostname
      host = hostname.include?(":") ? "[#{hostname}]" : hostname
      "#{uri.scheme}://#{host}#{port}"
    end

    # RFC 6761 reserves .localhost names for loopback, as local development proxies use them.
    def loopback_host?(host)
      name = host.downcase.delete_suffix(".")
      return true if name == "localhost" || name.end_with?(".localhost")

      IPAddr.new(host).loopback?
    rescue IPAddr::InvalidAddressError
      false
    end
  end
end
