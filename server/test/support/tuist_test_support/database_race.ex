defmodule TuistTestSupport.DatabaseRace do
  @moduledoc false

  import ExUnit.Assertions

  alias Ecto.Adapters.SQL.Sandbox
  alias Tuist.Repo

  # Hold a real database lock until each competing operation is waiting on a
  # lock. With read-modify-write code both readers see the old row; with a
  # locked read the second reader instead sees the first committed write.
  def run(lock, operations) do
    parent = self()

    holder =
      database_task(fn ->
        Repo.transaction(fn ->
          lock.()
          send(parent, :race_lock_held)

          receive do
            :release -> :ok
          after
            10_000 -> Repo.rollback(:release_timeout)
          end
        end)
      end)

    try do
      assert_receive :race_lock_held, 5_000

      tasks =
        Enum.map(operations, fn operation ->
          task =
            database_task(fn ->
              %{rows: [[backend]]} = Repo.query!("SELECT pg_backend_pid()")
              send(parent, {:race_backend, backend})
              operation.()
            end)

          assert_receive {:race_backend, backend}, 5_000
          await_blocked(backend, 500)
          task
        end)

      send(holder.pid, :release)
      assert {:ok, :ok} = Task.await(holder, 5_000)
      Enum.map(tasks, &Task.await(&1, 5_000))
    after
      Task.shutdown(holder, :brutal_kill)
    end
  end

  defp database_task(operation) do
    Task.async(fn ->
      :ok = Sandbox.checkout(Repo, sandbox: false)

      try do
        operation.()
      after
        Sandbox.checkin(Repo)
      end
    end)
  end

  defp await_blocked(_backend, 0), do: flunk("competing operation never waited on a database lock")

  defp await_blocked(backend, attempts) do
    case Repo.query!("SELECT cardinality(pg_blocking_pids($1)) > 0", [backend]) do
      %{rows: [[true]]} ->
        :ok

      _ ->
        Process.sleep(10)
        await_blocked(backend, attempts - 1)
    end
  end
end
