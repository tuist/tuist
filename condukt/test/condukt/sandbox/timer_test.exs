defmodule Condukt.Sandbox.TimerTest do
  use ExUnit.Case, async: true

  alias Condukt.Sandbox
  alias Condukt.Sandbox.Lazy.Server
  alias Condukt.Sandbox.Lease

  def activity(_state, _activity), do: :ok

  # Run callbacks in the test process so we can hold a delivered timer
  # while the server processes the request ahead of it in the mailbox.
  test "a previous idle period cannot release a renewed lease" do
    {:ok, state} = Lease.init({%Sandbox{module: __MODULE__}, [idle_after: 0]})
    {:noreply, state} = Lease.handle_cast({:active, self()}, state)
    {:noreply, state} = Lease.handle_cast({:idle, self()}, state)
    assert_receive stale, 1_000

    {:noreply, state} = Lease.handle_cast({:active, self()}, state)
    {:noreply, state} = Lease.handle_cast({:idle, self()}, state)
    assert {:noreply, ^state} = Lease.handle_info(stale, state)
    assert_receive current, 1_000
    assert {:noreply, %{held: false, renew: nil, release: nil}} = Lease.handle_info(current, state)
  end

  test "an expired renewal cannot start a second renewal cycle" do
    {:ok, state} = Lease.init({%Sandbox{module: __MODULE__}, [lease_interval: 0, idle_after: 0]})
    {:noreply, state} = Lease.handle_cast({:active, self()}, state)
    assert_receive renewal, 1_000
    {:noreply, state} = Lease.handle_cast({:idle, self()}, state)
    assert_receive release, 1_000
    {:noreply, state} = Lease.handle_info(release, state)
    {:noreply, state} = Lease.handle_cast({:active, self()}, state)
    assert {:noreply, ^state} = Lease.handle_info(renewal, state)
    assert_receive current, 1_000
    assert {:noreply, %{renew: next}} = Lease.handle_info(current, state)
    assert next != state.renew
  end

  test "an old idle message cannot pause a reused lazy sandbox" do
    sandbox = %Sandbox{module: __MODULE__}
    {:ok, state} = Server.init(owner: nil, sandbox: sandbox, idle_after: 0)
    {:reply, ^sandbox, state} = Server.handle_call(:sandbox, nil, state)
    assert_receive stale, 1_000
    {:reply, ^sandbox, state} = Server.handle_call(:sandbox, nil, state)
    assert {:noreply, ^state} = Server.handle_info(stale, state)
    assert_receive current, 1_000
    assert {:noreply, %{idle: true, timer: nil}} = Server.handle_info(current, state)
  end
end
