# frozen_string_literal: true

require "json"
require "timeout"
require_relative "test_helper"

class ClientLifecycleTest < Minitest::Test
  def test_refreshes_tokens_after_fork_when_parent_mutex_was_locked
    skip "fork is unavailable" unless Process.respond_to?(:fork)

    client = client_with_successful_transport
    mutex = api_transport(client).instance_variable_get(:@token_mutex)
    locked = Queue.new
    release = Queue.new
    holder = Thread.new do
      mutex.synchronize do
        locked << true
        release.pop
      end
    end
    locked.pop

    reader, writer = IO.pipe
    child_pid = fork do
      reader.close
      begin
        Timeout.timeout(1) do
          client.register_non_pii(verifiabl_reference: "AbCdEfGhIjKlMnOpQrStUv", **registration)
        end
        writer.write("ok")
      rescue => error
        writer.write("#{error.class}: #{error.message}")
      ensure
        writer.close
      end
      exit! 0
    end
    writer.close
    result = Timeout.timeout(3) { reader.read }
    Process.wait(child_pid)

    assert_equal "ok", result
  ensure
    release&.push(true) if holder&.alive?
    holder&.join
    reader&.close
    writer&.close
  end

  # Children of a client warmed before the fork must not retry in lockstep.
  def test_forked_children_draw_their_own_retry_backoff
    skip "fork is unavailable" unless Process.respond_to?(:fork)

    client = client_with_successful_transport
    client.register_non_pii(verifiabl_reference: "AbCdEfGhIjKlMnOpQrStUv", **registration)

    delays = 2.times.map { backoff_in_forked_child(client) }

    refute_equal delays.first, delays.last
  end

  private

  def backoff_in_forked_child(client)
    reader, writer = IO.pipe
    child_pid = fork do
      reader.close
      client.register_non_pii(verifiabl_reference: "AbCdEfGhIjKlMnOpQrStUv", **registration)
      writer.write(api_transport(client).send(:backoff, 3).to_s)
      writer.close
      exit! 0
    end
    writer.close
    value = reader.read
    Process.wait(child_pid)
    Float(value)
  ensure
    reader&.close
  end

  def client_with_successful_transport
    configuration = Verifiabl::Issuer::Configuration.new(
      client_id: "client",
      client_secret: "secret",
      environment: :sandbox
    )
    transport = lambda do |**request|
      body = if request.fetch(:url).include?("/oauth/token")
        {access_token: "token", token_type: "Bearer", expires_in: 3600}
      else
        {verifiabl_reference: "AbCdEfGhIjKlMnOpQrStUv"}
      end
      Verifiabl::Issuer::Client::Response.new(status: 200, headers: {}, body: JSON.generate(body))
    end
    Verifiabl::Issuer::Client.new(configuration, transport: transport)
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
