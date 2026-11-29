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

  defp lock_session(session) do
    Repo.one!(from(s in RunnerSession, where: s.id == ^session.id, lock: "FOR UPDATE"))
  end
end
