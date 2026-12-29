defmodule Tuist.LeasesTest do
  use TuistTestSupport.Cases.DataCase, async: true

  alias Tuist.Leases

  defp key, do: "test:#{System.unique_integer([:positive])}"

  test "a held lease is refused to another claimant until it is released" do
    key = key()
    assert {:ok, first} = Leases.acquire(key)
    assert Leases.acquire(key) == :busy

    :ok = Leases.release(key, first)
    assert {:ok, second} = Leases.acquire(key)
    refute second == first
  end

  test "an expired lease is taken over, and its old holder can neither renew nor release the new one" do
    key = key()
    {:ok, stale} = Leases.acquire(key, 1)
    Process.sleep(5)

    assert {:ok, current} = Leases.acquire(key)
    assert Leases.renew(key, stale) == :lost
    :ok = Leases.release(key, stale)

    assert Leases.held?(key, current)
    refute Leases.held?(key, stale)
    assert Leases.acquire(key) == :busy
  end

  test "with_lease returns busy without waiting, waits when asked, and releases after the work raises" do
    key = key()
    {:ok, holder} = Leases.acquire(key, 300)

    assert Leases.with_lease(key, fn _ -> :ran end) == :busy
    assert Leases.with_lease(key, fn _ -> :ran end, wait: 2_000) == :ran
    refute Leases.held?(key, holder)

    assert_raise RuntimeError, fn -> Leases.with_lease(key, fn _ -> raise "boom" end) end
    assert {:ok, _} = Leases.acquire(key)
  end

  test "a holder killed mid-work frees the lease at once rather than after its TTL" do
    key = key()
    test = self()

    {:ok, holder} =
      Task.start(fn ->
        Leases.with_lease(key, fn _ ->
          send(test, :holding)
          Process.sleep(:infinity)
        end)
      end)

    assert_receive :holding
    assert Leases.acquire(key) == :busy
    Process.exit(holder, :kill)

    assert Leases.with_lease(key, fn _ -> :ran end, wait: 1_000) == :ran
  end

  test "a long holder keeps its lease by renewing it" do
    key = key()

    assert Leases.with_lease(
             key,
             fn holder ->
               Process.sleep(250)
               Leases.held?(key, holder)
             end,
             ttl: 90
           )
  end
end
