defmodule Tuist.Repo.SessionLock do
  @moduledoc """
  Holds a session-level Postgres advisory lock while a function runs.

  Callers use a session lock, not a transaction-scoped one, when the guarded
  work makes external calls that must not keep a transaction open. A session
  lock needs every statement on one backend, which a transaction-mode pooler
  such as PgBouncer does not provide: the lock and its unlock can land on
  different backends and leak the lock. When the server reaches Postgres
  through such a pooler, runtime config sets `:tuist, :session_database` and
  this module takes the lock on its own small pool of direct connections
  instead. The guarded work keeps using `Tuist.Repo`; the lock is only a
  mutex, so it does not matter which connection runs that work.
  """

  alias Tuist.Repo

  @lock_sql "SELECT pg_try_advisory_lock(hashtextextended($1, 0))"
  @unlock_sql "SELECT pg_advisory_unlock(hashtextextended($1, 0))"

  def child_spec(_opts) do
    options =
      :tuist
      |> Application.fetch_env!(:session_database)
      |> Keyword.put(:name, __MODULE__)

    Postgrex.child_spec(options)
  end

  def configured?, do: Application.get_env(:tuist, :session_database) != nil

  @doc """
  Runs `fun` while holding the lock named `name`. Returns `{:ok, result}`, or
  `:locked` without running `fun` when another session holds the lock.
  """
  def with_lock(name, fun) when is_binary(name) and is_function(fun, 0) do
    if configured?() do
      DBConnection.run(
        __MODULE__,
        fn conn -> locked(fn sql -> Postgrex.query!(conn, sql, [name]) end, fun) end,
        timeout: :infinity
      )
    else
      Repo.checkout(fn -> locked(&Repo.query!(&1, [name]), fun) end, timeout: :infinity)
    end
  end

  defp locked(query, fun) do
    case query.(@lock_sql) do
      %{rows: [[true]]} ->
        try do
          {:ok, fun.()}
        after
          query.(@unlock_sql)
        end

      %{rows: [[false]]} ->
        :locked
    end
  end
end
