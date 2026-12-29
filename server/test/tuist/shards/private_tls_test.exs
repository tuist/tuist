defmodule Tuist.Shards.PrivateTLSTest do
  # Reads TUIST_SHARD_STORAGE_PRIVATE_TLS and writes :persistent_term.
  use ExUnit.Case, async: false
  use Mimic

  import ExUnit.CaptureLog

  alias Tuist.Environment
  alias Tuist.Shards.PrivateTLS
  alias Tuist.Shards.Storage, as: ShardStorage
  alias Tuist.Storage
  alias Tuist.Storage.S3Target

  setup do
    id = "tls-#{System.unique_integer([:positive])}"

    config = %{
      "access" => "private",
      "enabled" => true,
      "endpoint" => "http://rustfs-s3.rustfs.svc.cluster.local:9000",
      "private_tls_endpoint" => "https://s3-gra-cluster.example.com:19443",
      "region" => "us-east-1",
      "bucket" => "shards",
      "access_key_id" => "test-key",
      "secret_access_key" => "test-secret"
    }

    stub(Environment, :shard_storage_targets, fn ->
      %{id => config, "plain-v1" => Map.delete(config, "private_tls_endpoint")}
    end)

    on_exit(fn ->
      :persistent_term.erase({PrivateTLS, id})
      System.delete_env("TUIST_SHARD_STORAGE_PRIVATE_TLS")
    end)

    %{id: id}
  end

  defp probe(state, answers) do
    stub(Storage, :probe, fn %S3Target{config: %{host: host, port: port, scheme: scheme}} ->
      assert {scheme, host, port} == {"https://", "s3-gra-cluster.example.com", 19_443}
      Agent.get_and_update(answers, fn [answer | rest] -> {answer, rest} end)
    end)

    {:noreply, state} = PrivateTLS.handle_info(:probe, state)
    state
  end

  test "turns healthy after two passing probes in a row", %{id: id} do
    {:ok, answers} = Agent.start_link(fn -> [:ok, {:error, %{reason: :econnrefused}}, :ok, :ok] end)

    state = probe(%{}, answers)
    refute PrivateTLS.healthy?(id)
    # A failure before the target turned healthy restarts the count.
    state = probe(state, answers)
    refute PrivateTLS.healthy?(id)
    state = probe(state, answers)
    refute PrivateTLS.healthy?(id)
    probe(state, answers)
    assert PrivateTLS.healthy?(id)

    # Targets without a TLS endpoint are never probed or healthy.
    refute PrivateTLS.healthy?("plain-v1")
  end

  test "the off switch keeps callers on plaintext while the endpoint answers", %{id: id} do
    {:ok, answers} = Agent.start_link(fn -> [:ok, :ok] end)
    then(answers, &probe(probe(%{}, &1), &1))
    assert PrivateTLS.healthy?(id)

    System.put_env("TUIST_SHARD_STORAGE_PRIVATE_TLS", "off")
    refute PrivateTLS.healthy?(id)
  end

  test "a certificate the client refused keeps callers on TLS and says so", %{id: id} do
    # The shape Req returns through ExAws for a handshake OTP's ssl refused.
    refused = {:error, %{reason: %Req.TransportError{reason: {:tls_alert, {:bad_certificate, ~c"hostname mismatch"}}}}}
    {:ok, answers} = Agent.start_link(fn -> [:ok, :ok, refused, refused, :ok] end)

    state = probe(probe(%{}, answers), answers)
    assert PrivateTLS.healthy?(id)

    log = capture_log(fn -> send(self(), {:state, probe(state, answers)}) end)
    assert_received {:state, state}
    assert log =~ "failed verification, keeping callers off plaintext"
    assert PrivateTLS.healthy?(id)

    state = probe(state, answers)
    assert PrivateTLS.healthy?(id)
    probe(state, answers)
    assert PrivateTLS.healthy?(id)
  end

  test "a certificate refused from boot keeps callers off plaintext", %{id: id} do
    # An interceptor already in place when the pod starts.
    refused = {:error, %{reason: %Req.TransportError{reason: {:tls_alert, {:unknown_ca, ~c"unknown ca"}}}}}
    {:ok, answers} = Agent.start_link(fn -> [refused] end)

    capture_log(fn -> probe(%{}, answers) end)

    assert {:ok, %S3Target{config: %{scheme: "https://", port: 19_443}}} =
             ShardStorage.in_cluster_target(id, Environment.shard_storage_targets()[id])
  end

  test "a TLS connection dropped after it verified keeps callers off plaintext", %{id: id} do
    # An on-path attacker resetting or blackholing 19443 once callers use it.
    {:ok, answers} =
      Agent.start_link(fn -> [:ok, :ok, {:error, %{reason: :timeout}}, {:error, %{reason: :econnreset}}] end)

    log = capture_log(fn -> then(answers, &probe(probe(probe(probe(%{}, &1), &1), &1), &1)) end)

    assert log =~ "shard storage #{id}: TLS endpoint https://s3-gra-cluster.example.com:19443 stopped answering"

    assert {:ok, %S3Target{config: %{scheme: "https://", port: 19_443}}} =
             ShardStorage.in_cluster_target(id, Environment.shard_storage_targets()[id])
  end
end
