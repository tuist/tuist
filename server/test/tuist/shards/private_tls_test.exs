defmodule Tuist.Shards.PrivateTLSTest do
  # Reads TUIST_SHARD_STORAGE_PRIVATE_TLS and writes :persistent_term.
  use ExUnit.Case, async: false
  use Mimic

  alias Tuist.Environment
  alias Tuist.Shards.PrivateTLS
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
    stub(Storage, :available?, fn %S3Target{config: %{host: host, port: port, scheme: scheme}} ->
      assert {scheme, host, port} == {"https://", "s3-gra-cluster.example.com", 19_443}
      Agent.get_and_update(answers, fn [answer | rest] -> {answer, rest} end)
    end)

    {:noreply, state} = PrivateTLS.handle_info(:probe, state)
    state
  end

  test "turns healthy after two passing probes and back after one failure", %{id: id} do
    {:ok, answers} = Agent.start_link(fn -> [true, true, false, true] end)

    state = probe(%{}, answers)
    refute PrivateTLS.healthy?(id)
    state = probe(state, answers)
    assert PrivateTLS.healthy?(id)
    state = probe(state, answers)
    refute PrivateTLS.healthy?(id)
    probe(state, answers)
    refute PrivateTLS.healthy?(id)

    # Targets without a TLS endpoint are never probed or healthy.
    refute PrivateTLS.healthy?("plain-v1")
  end

  test "the off switch keeps callers on plaintext while the endpoint answers", %{id: id} do
    {:ok, answers} = Agent.start_link(fn -> [true, true] end)
    then(answers, &probe(probe(%{}, &1), &1))
    assert PrivateTLS.healthy?(id)

    System.put_env("TUIST_SHARD_STORAGE_PRIVATE_TLS", "off")
    refute PrivateTLS.healthy?(id)
  end
end
