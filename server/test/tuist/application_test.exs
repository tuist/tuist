defmodule Tuist.ApplicationTest do
  use ExUnit.Case, async: true

  test "feature-flag notifications start under Tuist after PubSub is available" do
    included = Application.spec(:tuist, :included_applications)
    assert :fun_with_flags in included
    assert :fun_with_flags_ui in included

    children = Supervisor.which_children(Tuist.Supervisor)

    assert {FunWithFlags.Supervisor, Process.whereis(FunWithFlags.Supervisor), :supervisor, [FunWithFlags.Supervisor]} in children

    assert FunWithFlags.Notifications.PhoenixPubSub.subscribed?()
  end

  describe "redis_opts/0" do
    test "connects over TLS with the configured CA and credentials for a rediss URL" do
      Mimic.stub(Tuist.Environment, :redis_url, fn -> "rediss://default:s3cret@valkey:6380" end)
      Mimic.stub(Tuist.Environment, :redis_ca_cert_file, fn -> "/var/run/secrets/redis-ca/ca.crt" end)
      Mimic.stub(Tuist.Environment, :use_ipv6?, fn -> nil end)

      opts = Tuist.Application.redis_opts()

      assert opts[:ssl] == true
      assert opts[:host] == "valkey"
      assert opts[:port] == 6380
      assert opts[:username] == "default"
      assert opts[:password] == "s3cret"
      assert {:cacertfile, "/var/run/secrets/redis-ca/ca.crt"} in opts[:socket_opts]
    end

    test "stays plaintext and ignores a CA file for a redis URL" do
      Mimic.stub(Tuist.Environment, :redis_url, fn -> "redis://valkey:6379" end)
      Mimic.stub(Tuist.Environment, :redis_ca_cert_file, fn -> "/var/run/secrets/redis-ca/ca.crt" end)
      Mimic.stub(Tuist.Environment, :use_ipv6?, fn -> nil end)

      opts = Tuist.Application.redis_opts()

      assert opts[:ssl] == false
      refute Keyword.has_key?(opts[:socket_opts], :cacertfile)
    end
  end
end
