defmodule Tuist.Runners.RunnerSessionsConcurrencyTest do
  use ExUnit.Case, async: false

  import Ecto.Query
  import TuistTestSupport.Fixtures.AccountsFixtures

  alias Ecto.Adapters.SQL.Sandbox
  alias Tuist.Repo
  alias Tuist.Runners.RunnerSession
  alias Tuist.Runners.RunnerSessions
  alias TuistTestSupport.DatabaseRace

  setup do
    :ok = Sandbox.checkout(Repo, sandbox: false)
    user = user_fixture(email: "session-#{String.slice(UUIDv7.generate(), -12, 12)}@example.com")
    now = DateTime.utc_now()

    on_exit(fn ->
      :ok = Sandbox.checkout(Repo, sandbox: false)
      Repo.delete!(user.account)
      Repo.delete!(user)
      Sandbox.checkin(Repo)
    end)

    {:ok, session} =
      RunnerSessions.open(%{
        account_id: user.account.id,
        workflow_job_id: System.unique_integer([:positive]),
        fleet_name: "fleet-session-race",
        platform: :linux,
        vcpus: 1,
        memory_gb: 1,
        pod_name: "pod-#{user.id}",
        runner_name: "runner-#{user.id}",
        started_at: DateTime.add(now, -600)
      })

    %{session: session, now: now}
  end

  test "concurrent stopped reports retain the earliest end", %{session: session, now: now} do
    early = DateTime.add(now, -60)

    results =
      DatabaseRace.run(fn -> lock_session(session) end, [
        fn -> RunnerSessions.close_by_pod_name(session.pod_name, early) end,
        fn -> RunnerSessions.close_by_pod_name(session.pod_name, now) end
      ])

    assert Enum.all?(results, &match?({:ok, %RunnerSession{}}, &1))
    assert Repo.reload!(session).ended_at == early
  end

  for offset <- [0, 1] do
    test "concurrent execution reports preserve the first binding with job offset #{offset}", %{
      session: session,
      now: now
    } do
      first_window = %{started_at: DateTime.add(now, -300), ended_at: DateTime.add(now, -100)}
      later_window = %{started_at: DateTime.add(now, -500), ended_at: now}

      DatabaseRace.run(fn -> lock_session(session) end, [
        fn ->
          RunnerSessions.record_execution(session.runner_name, session.workflow_job_id, session.account_id, first_window)
        end,
        fn ->
          RunnerSessions.record_execution(
            session.runner_name,
            session.workflow_job_id + unquote(offset),
            session.account_id,
            later_window
          )
        end
      ])

      stored = Repo.reload!(session)
      assert stored.executed_workflow_job_id == session.workflow_job_id
      assert stored.job_started_at == first_window.started_at
      assert stored.job_ended_at == first_window.ended_at
    end
  end

  defp lock_session(session) do
    Repo.one!(from(s in RunnerSession, where: s.id == ^session.id, lock: "FOR UPDATE"))
  end
end
