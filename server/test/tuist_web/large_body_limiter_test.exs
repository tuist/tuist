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
  defp holder(name, bytes, owner \\ nil) do
    test = self()

    start_supervised!(
      {Task,
       fn ->
         send(test, {:admitted, self(), LargeBodyLimiter.admit(name, bytes, owner)})

         receive do
           :release -> send(test, {:released, self(), LargeBodyLimiter.release_held()})
         end
       end},
      id: make_ref()
    )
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

  test "a lone CI fleet can keep 40 MB active and 160 MB queued" do
    name = :"large_body_limiter_#{System.unique_integer([:positive])}"
    start_supervised!({LargeBodyLimiter, name: name}, id: name)

    active =
      for _ <- 1..4 do
        pid = holder(name, 10_000_000, :fleet)
        assert_receive {:admitted, ^pid, :ok}, 1_000
        pid
      end

    queued =
      for index <- 1..16 do
        pid = holder(name, 10_000_000, :fleet)
        wait_until(fn -> :sys.get_state(name).waiting_bytes == index * 10_000_000 end)
        pid
      end

    assert %{used: 40_000_000, waiting_bytes: 160_000_000} = :sys.get_state(name)

    for {current, next} <- Enum.zip(active ++ queued, queued) do
      send(current, :release)
      assert_receive {:admitted, ^next, :ok}, 1_000
    end

    assert %{used: 40_000_000, waiting_bytes: 0} = :sys.get_state(name)
  end

  test "a fleet borrowing the whole budget yields the next 10 MB to another address" do
    name = :"large_body_limiter_#{System.unique_integer([:positive])}"
    start_supervised!({LargeBodyLimiter, name: name}, id: name)

    [first, second | _] =
      for _ <- 1..8 do
        pid = holder(name, 5_000_000, :a)
        assert_receive {:admitted, ^pid, :ok}, 1_000
        pid
      end

    extra = holder(name, 5_000_000, :a)
    wait_until(fn -> :sys.get_state(name).waiting_bytes == 5_000_000 end)
    other = holder(name, 10_000_000, :b)
    wait_until(fn -> :sys.get_state(name).waiting_bytes == 15_000_000 end)

    Process.exit(first, :kill)
    wait_until(fn -> :sys.get_state(name).used == 35_000_000 end)
    send(second, :release)
    assert_receive {:admitted, ^other, :ok}, 1_000
    refute_received {:admitted, ^extra, _}
    assert :sys.get_state(name).used == 40_000_000

    # Even on A's turn it cannot borrow while B still needs its share.
    next = holder(name, 10_000_000, :b)
    wait_until(fn -> :sys.get_state(name).waiting_bytes == 15_000_000 end)
    send(other, :release)
    assert_receive {:admitted, ^next, :ok}, 1_000
    send(next, :release)
    assert_receive {:admitted, ^extra, :ok}, 1_000
  end

  test "when every address would exceed its share, one can borrow the free space" do
    name = :"large_body_limiter_#{System.unique_integer([:positive])}"
    start_supervised!({LargeBodyLimiter, name: name}, id: name)

    for owner <- [:a, :b] do
      pid = holder(name, 5_000_000, owner)
      assert_receive {:admitted, ^pid, :ok}, 1_000
    end

    third = holder(name, 30_000_000, :c)
    assert_receive {:admitted, ^third, :ok}, 1_000
    first = holder(name, 26_000_000, :a)
    wait_until(fn -> :sys.get_state(name).waiting_bytes == 26_000_000 end)
    second = holder(name, 26_000_000, :b)
    wait_until(fn -> :sys.get_state(name).waiting_bytes == 52_000_000 end)

    send(third, :release)
    assert_receive {:admitted, ^first, :ok}, 1_000
    assert %{used: 36_000_000, waiting_bytes: 26_000_000} = :sys.get_state(name)
    send(first, :release)
    assert_receive {:admitted, ^second, :ok}, 1_000
  end

  test "whole-budget reports take turns across addresses" do
    name = :"large_body_limiter_#{System.unique_integer([:positive])}"
    start_supervised!({LargeBodyLimiter, name: name, budget_bytes: 5_000_000}, id: name)
    active = holder(name, 6_000_000, :a)
    assert_receive {:admitted, ^active, :ok}

    [a1, a2, b1, b2, c] =
      for {owner, index} <- Enum.with_index([:a, :a, :b, :b, :c], 1) do
        pid = holder(name, 5_000_000, owner)
        wait_until(fn -> :sys.get_state(name).waiting_bytes == index * 5_000_000 end)
        pid
      end

    send(active, :release)

    for pid <- [b1, a1, c, b2, a2] do
      assert_receive {:admitted, ^pid, :ok}, 1_000
      send(pid, :release)
    end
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
