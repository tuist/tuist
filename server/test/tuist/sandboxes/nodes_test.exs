defmodule Tuist.Sandboxes.NodesTest do
  use ExUnit.Case, async: true

  alias Tuist.Sandboxes.NodePresence_shard0
  alias Tuist.Sandboxes.Nodes

  defp connect(name) do
    test = self()

    pid =
      spawn(fn ->
        :ok = Nodes.track(name, %{platform: "darwin"})
        send(test, :tracked)
        Process.sleep(:infinity)
      end)

    assert_receive :tracked
    pid
  end

  # A socket's presence outlives it for a moment; a create resent to it
  # fails at once, so the resend has to wait for the host's next connection.
  test "await_reconnect/3 skips the connection that dropped and answers the next one" do
    name = "mac-#{System.unique_integer([:positive])}"
    gone = connect(name)

    assert {:error, :not_connected} = Nodes.await_reconnect(name, gone, 200)

    next = connect(name)
    assert {:ok, ^next, _info} = Nodes.await_reconnect(name, gone, 1_000)
  end

  # Phoenix.Presence crashed the shard on the :DOWN of a diff task that
  # timed out its start handshake, dropping every node on the replica.
  test "a stray :DOWN leaves the presence shard and its nodes in place" do
    name = "mac-#{System.unique_integer([:positive])}"
    socket = connect(name)
    shard = Process.whereis(NodePresence_shard0)

    send(shard, {:DOWN, make_ref(), :process, spawn(fn -> :ok end), :timeout})

    assert {:ok, ^socket, _info} = Nodes.lookup(name)
    assert Process.whereis(NodePresence_shard0) == shard
  end
end
