defmodule TuistWeb.BodyDiskLimiterTest do
  use ExUnit.Case, async: true

  alias TuistWeb.BodyDiskLimiter

  setup do
    name = :"body_disk_limiter_#{System.unique_integer([:positive])}"
    start_supervised!({BodyDiskLimiter, name: name, limit_bytes: 10})
    %{name: name}
  end

  defp holder(name, reservations) do
    test = self()

    pid =
      spawn(fn ->
        send(test, {self(), for({bytes, owner} <- reservations, do: BodyDiskLimiter.reserve(name, bytes, owner))})
        Process.sleep(:infinity)
      end)

    assert_receive {^pid, results}
    {pid, results}
  end

  test "caps the total, and one address at half of it", %{name: name} do
    assert {_pid, [:ok, :ok]} = holder(name, [{3, "a"}, {2, "a"}])
    assert BodyDiskLimiter.reserve(name, 1, "a") == {:error, :overloaded}
    assert BodyDiskLimiter.reserve(name, 4, "b") == :ok
    assert BodyDiskLimiter.reserve(name, 2, "c") == {:error, :overloaded}
    assert BodyDiskLimiter.reserve(name, 1, "c") == :ok
  end

  test "a refused caller frees what it held, so uploads that meet the cap together are not all refused", %{name: name} do
    assert {_pid, [:ok, {:error, :overloaded}]} = holder(name, [{4, "a"}, {2, "a"}])
    assert %{used: 0, holders: holders} = :sys.get_state(name)
    assert holders == %{}
    assert BodyDiskLimiter.reserve(name, 5, "a") == :ok
  end

  test "gives back everything a caller held when it releases or dies", %{name: name} do
    {pid, [:ok, :ok]} = holder(name, [{2, "a"}, {1, "a"}])
    assert BodyDiskLimiter.reserve(name, 2, "a") == :ok
    assert BodyDiskLimiter.release(name) == :ok
    assert BodyDiskLimiter.release(name) == :ok
    assert %{used: 3, owners: %{"a" => 3}} = :sys.get_state(name)

    ref = Process.monitor(pid)
    Process.exit(pid, :kill)
    assert_receive {:DOWN, ^ref, :process, ^pid, :killed}
    # The limiter may see the exit after this process does.
    assert Enum.any?(1..500, fn _ ->
             :sys.get_state(name) == %{limit: 10, used: 0, holders: %{}, owners: %{}} or
               Process.sleep(10) != :ok
           end)
  end

  test "writes without a cap when it is not running" do
    assert BodyDiskLimiter.reserve(:no_such_body_disk_limiter, 1_000, "a") == :ok
    assert BodyDiskLimiter.release(:no_such_body_disk_limiter) == :ok
  end
end
