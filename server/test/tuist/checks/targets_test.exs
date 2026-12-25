defmodule Tuist.Checks.TargetsTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  alias Once.Events.V1.ActionAttemptStarted
  alias Once.Events.V1.GraphPlanned
  alias Once.Events.V1.PlannedTarget
  alias Once.Events.V1.RunEvent
  alias Once.Events.V1.TargetCompleted
  alias Once.Events.V1.TargetQueued
  alias Once.Events.V1.TargetStarted
  alias Tuist.Accounts
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Checks
  alias Tuist.Checks.Job
  alias Tuist.Checks.Run
  alias Tuist.Checks.Target
  alias Tuist.Checks.Targets
  alias Tuist.Environment
  alias Tuist.Repo
  alias TuistTestSupport.Fixtures.AccountsFixtures

  @sha String.duplicate("b", 40)

  setup do
    account = AccountsFixtures.user_fixture(preload: [:account]).account
    account_id = account.id
    stub(Environment, :runners_available?, fn -> true end)

    stub(FunWithFlags, :enabled?, fn
      :ci, [for: actor] -> actor.id == account_id
      flag, opts -> call_original(FunWithFlags, :enabled?, [flag, opts])
    end)

    {:ok, {token, _value}} =
      Accounts.create_account_token(%{account: account, scopes: ["project:runs:write"], name: "checks"})

    run =
      Repo.insert!(%Run{
        account_id: account.id,
        repository: "acme/app",
        idempotency_key: "key",
        event: "manual",
        ref: "refs/heads/main",
        revision: @sha,
        definition_revision: @sha,
        status: "running"
      })

    job =
      Repo.insert!(%Job{
        run_id: run.id,
        trigger: "ci",
        position: 0,
        verb: "build",
        target: "app",
        status: "running",
        configuration: %{},
        token_id: token.id
      })

    subject = %AuthenticatedAccount{account: account, scopes: [], token_id: token.id}
    %{account: account, run: run, job: job, reporter: Targets.reporter(subject)}
  end

  defp event(payload, at \\ 1_789_405_000_000), do: %RunEvent{epoch_ms: at, payload: payload}

  defp plan(targets) do
    targets =
      for {id, deps} <- targets,
          do: %PlannedTarget{target_execution_id: id, kind: "rust_library", dep_target_executions: deps}

    event({:graph_planned, %GraphPlanned{targets: targets}})
  end

  defp started(id, at \\ 1_789_405_000_000),
    do: event({:action_attempt_started, %ActionAttemptStarted{target_execution_id: id}}, at)

  defp completed(id, result, opts \\ []) do
    event(
      {:target_completed,
       %TargetCompleted{
         target_execution_id: id,
         result: result,
         was_cached: Keyword.get(opts, :cached, false)
       }},
      Keyword.get(opts, :at, 1_789_405_000_000)
    )
  end

  defp statuses(job), do: Map.new(Targets.list(job.id), &{&1.target_id, &1.status})

  test "only a check job's own token reports for it", %{account: account, reporter: reporter, job: job, run: run} do
    assert reporter == %{job_id: job.id, run_id: run.id, account_id: account.id, token_id: job.token_id}
    assert Targets.reporter(%AuthenticatedAccount{account: account, scopes: [], token_id: UUIDv7.generate()}) == nil
    assert Targets.reporter(account) == nil
    assert Targets.ingest(nil, [started("app")]) == :ok
    assert Targets.list(job.id) == []
  end

  test "targets go from the plan to their result", %{account: account, reporter: reporter, job: job, run: run} do
    Tuist.PubSub.subscribe(Checks.topic(account.id))

    # Struo queues the requested target before it has loaded the graph.
    Targets.ingest(reporter, [event({:target_queued, %TargetQueued{target_execution_id: "app"}})])
    Targets.ingest(reporter, [plan([{"app", ["core", "net"]}, {"core", []}, {"net", []}]), started("core")])

    assert statuses(job) == %{"app" => :queued, "core" => :running, "net" => :queued}
    assert %{deps: ["core", "net"], kind: "rust_library"} = hd(Targets.list(job.id))
    expected = %{run_id: run.id, job_id: job.id}
    assert_received {:check_targets_updated, ^expected}

    Targets.ingest(reporter, [
      completed("core", :TARGET_RESULT_SUCCEEDED),
      completed("net", 1, cached: true),
      started("app"),
      completed("app", 2)
    ])

    assert statuses(job) == %{"app" => :failed, "core" => :passed, "net" => :cached}
    assert %{deps: ["core", "net"]} = hd(Targets.list(job.id))
  end

  test "a target runs from its first action, not while it waits for a CPU", %{reporter: reporter, job: job} do
    Targets.ingest(reporter, [event({:target_started, %TargetStarted{target_execution_id: "core"}}, 1_789_405_000_000)])
    assert [%{status: :queued, started_at: nil}] = Targets.list(job.id)

    Targets.ingest(reporter, [started("core", 1_789_405_060_000), started("core", 1_789_405_061_000)])
    assert [%{status: :running} = running] = Targets.list(job.id)
    assert Target.duration_ms(running) == nil

    Targets.ingest(reporter, [completed("core", 1, at: 1_789_405_062_500)])
    assert [%{status: :passed} = passed] = Targets.list(job.id)
    assert Target.duration_ms(passed) == 2_500
  end

  test "keeps which declared target generated one", %{reporter: reporter, job: job} do
    planned = %PlannedTarget{target_execution_id: "serde", kind: "rust_crate", generated_by: "cargo"}
    Targets.ingest(reporter, [event({:graph_planned, %GraphPlanned{targets: [planned]}})])
    Targets.ingest(reporter, [started("serde"), completed("serde", 1)])

    assert [%{target_id: "serde", generated_by: "cargo", status: :passed}] = Targets.list(job.id)
  end

  test "replays and a job's other Struo runs never undo a result", %{reporter: reporter, job: job} do
    first = [plan([{"core", []}]), started("core", 1_789_405_000_000), completed("core", 1, at: 1_789_405_000_900)]
    Targets.ingest(reporter, first)
    before = Targets.list(job.id)

    Targets.ingest(reporter, first)
    assert Targets.list(job.id) == before

    # A second `struo test` of the job finds the target in the cache.
    Targets.ingest(reporter, [
      plan([{"core", []}]),
      started("core", 1_789_405_009_000),
      completed("core", 1, cached: true, at: 1_789_405_009_002)
    ])

    assert Targets.list(job.id) == before
  end

  test "keeps a bounded number of targets, and still updates them", %{reporter: reporter, job: job} do
    max = Targets.max_targets()
    Targets.ingest(reporter, [plan(for n <- 1..(max - 1), do: {"t#{n}", []})])
    Targets.ingest(reporter, [plan([{"u1", []}, {"u2", []}]), completed("t1", 1)])

    statuses = statuses(job)
    assert map_size(statuses) == max
    assert statuses["t1"] == :passed
  end

  test "drops IDs the database can't hold instead of failing the stream", %{reporter: reporter, job: job} do
    Targets.ingest(reporter, [
      started(""),
      started(<<0>>),
      started(<<255>>),
      started(String.duplicate("a", 600)),
      started("ok")
    ])

    assert Map.keys(statuses(job)) == ["ok"]
  end
end
