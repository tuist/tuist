defmodule TuistWeb.LargeBodyLimiterTest do
  use ExUnit.Case, async: true

  alias TuistWeb.LargeBodyLimiter

  setup do
    name = :"large_body_limiter_#{System.unique_integer([:positive])}"

    start_supervised!(
      {LargeBodyLimiter,
       name: name, budget_bytes: 5_000_000, waiting_budget_bytes: 5_000_000, wait: to_timeout(second: 5)}
    )

    %{name: name}
  end

  # Admits `bytes` in a new process, which holds its share until told to release.
  defp holder(name, bytes) do
    test = self()

    pid =
      spawn(fn ->
        send(test, {:admitted, self(), LargeBodyLimiter.admit(name, bytes)})

        receive do
          :release -> send(test, {:released, self(), LargeBodyLimiter.release_held()})
        end
      end)

    pid
  end

  # The limiter learns of a death from its own monitor, after the test does.
  defp wait_until(condition, attempts \\ 100) do
    cond do
      condition.() ->
        :ok

      attempts > 0 ->
        Process.sleep(10)
        wait_until(condition, attempts - 1)

      true ->
        flunk("condition never held")
    end
  end

  test "small bodies never take a share", %{name: name} do
    for _ <- 1..10, do: assert(LargeBodyLimiter.admit(name, 1_000_000) == :ok)
    assert :sys.get_state(name).used == 0
  end

  test "a body waits until a released share leaves room, first in first served", %{name: name} do
    first = holder(name, 4_000_000)
    assert_receive {:admitted, ^first, :ok}

    big = holder(name, 3_000_000)
    wait_until(fn -> :sys.get_state(name).waiting_bytes == 3_000_000 end)
    # Fits the room left, but waits behind the larger body ahead of it.
    small = holder(name, 1_000_001)
    wait_until(fn -> :sys.get_state(name).waiting_bytes == 4_000_001 end)
    refute_received {:admitted, ^small, _}

    send(first, :release)
    assert_receive {:released, ^first, :ok}
    assert_receive {:admitted, ^big, :ok}
    assert_receive {:admitted, ^small, :ok}
    assert :sys.get_state(name).used == 4_000_001
  end

  test "a request whose holder dies gets the share back", %{name: name} do
    first = holder(name, 5_000_000)
    assert_receive {:admitted, ^first, :ok}
    waiting = holder(name, 2_000_000)
    wait_until(fn -> :sys.get_state(name).waiting_bytes == 2_000_000 end)

    Process.exit(first, :kill)

    assert_receive {:admitted, ^waiting, :ok}
    assert :sys.get_state(name).used == 2_000_000
  end

  test "a body the budget has no room for within the wait is refused" do
    name = :"large_body_limiter_#{System.unique_integer([:positive])}"
    start_supervised!({LargeBodyLimiter, name: name, budget_bytes: 5_000_000, wait: 50}, id: name)

    first = holder(name, 5_000_000)
    assert_receive {:admitted, ^first, :ok}

    assert LargeBodyLimiter.admit(name, 2_000_000) == {:error, :overloaded}
    assert %{waiting_bytes: 0} = :sys.get_state(name)
    assert :queue.is_empty(:sys.get_state(name).waiting)
  end

  test "refuses at once when the bodies already waiting fill the line", %{name: name} do
    first = holder(name, 5_000_000)
    assert_receive {:admitted, ^first, :ok}
    holder(name, 4_000_000)
    wait_until(fn -> :sys.get_state(name).waiting_bytes == 4_000_000 end)

    # The wait is 5 seconds; refusing sooner shows it never queued.
    {microseconds, result} = :timer.tc(fn -> LargeBodyLimiter.admit(name, 2_000_000) end)
    assert result == {:error, :overloaded}
    assert microseconds < 1_000_000
  end

  test "one owner cannot fill the line for others" do
    name = :"large_body_limiter_#{System.unique_integer([:positive])}"
    opts = [name: name, budget_bytes: 2_000_000, waiting_budget_bytes: 8_000_000]
    start_supervised!({LargeBodyLimiter, opts}, id: name)
    test = self()

    wait_in_line = fn owner ->
      spawn_link(fn ->
        send(test, {owner, LargeBodyLimiter.admit(name, 2_000_000, owner)})
        Process.sleep(:infinity)
      end)
    end

    first = holder(name, 2_000_000)
    assert_receive {:admitted, ^first, :ok}
    for _ <- 1..2, do: wait_in_line.("a")
    wait_until(fn -> :sys.get_state(name).waiting_bytes == 4_000_000 end)

    assert LargeBodyLimiter.admit(name, 2_000_000, "a") == {:error, :overloaded}
    wait_in_line.("b")
    wait_until(fn -> :sys.get_state(name).waiting_bytes == 6_000_000 end)
  end

  test "a waiter that dies leaves the line", %{name: name} do
    first = holder(name, 5_000_000)
    assert_receive {:admitted, ^first, :ok}
    dead = holder(name, 4_000_000)
    wait_until(fn -> :sys.get_state(name).waiting_bytes == 4_000_000 end)

    Process.exit(dead, :kill)
    wait_until(fn -> :sys.get_state(name).waiting_bytes == 0 end)
    # Its bytes no longer count against the line, so this one may wait.
    next = holder(name, 4_000_000)
    wait_until(fn -> :sys.get_state(name).waiting_bytes == 4_000_000 end)

    send(first, :release)
    assert_receive {:admitted, ^next, :ok}
    assert %{used: 4_000_000, waiting_bytes: 0} = :sys.get_state(name)
  end

  test "lets bodies through when the limiter is not running" do
    assert LargeBodyLimiter.admit(:no_such_large_body_limiter, 50_000_000) == :ok
  end
end
