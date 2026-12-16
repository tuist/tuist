defmodule LuftServer.Tuist.ScopeCacheTest do
  use ExUnit.Case, async: true

  alias LuftServer.Tuist.ScopeCache

  defp key, do: {Ecto.UUID.generate(), "team"}

  test "serves an entry until its time to live has passed, counted from when it was stored" do
    key = key()
    ScopeCache.put(key, :scope, 1_000)

    assert {:ok, :scope} = ScopeCache.fetch(key, 30_000, 1_000)
    assert {:ok, :scope} = ScopeCache.fetch(key, 30_000, 30_999)
    assert :error = ScopeCache.fetch(key, 30_000, 31_000)
  end

  test "a zero time to live never serves, and a deleted or unknown entry is a miss" do
    key = key()
    ScopeCache.put(key, :scope, 1_000)

    assert :error = ScopeCache.fetch(key, 0, 1_000)
    assert :error = ScopeCache.fetch(key(), 30_000, 1_000)

    ScopeCache.delete(key)
    assert :error = ScopeCache.fetch(key, 30_000, 1_000)
  end
end
