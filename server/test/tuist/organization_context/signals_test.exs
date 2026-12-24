defmodule Tuist.OrganizationContext.SignalsTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  alias Tuist.Builds.Build
  alias Tuist.ClickHouseRepo
  alias Tuist.Environment
  alias Tuist.IngestRepo
  alias Tuist.Oban.RuntimeConfig
  alias Tuist.OrganizationContext.Signals
  alias Tuist.OrganizationContext.Workers.RefreshSignalsWorker
  alias Tuist.Tests.Test
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistTestSupport.TelemetryCapture

  setup do
    stub(Environment, :tuist_hosted?, fn -> true end)
    :ok
  end

  test "counts latest trusted completed CI runs by project in one analytics query" do
    project = ProjectsFixtures.project_fixture()
    other = ProjectsFixtures.project_fixture(account: project.account)
    id = UUIDv7.generate()
    run(project, id: id, inserted_at: hours_from_now(-2), is_flaky: true)
    run(project, id: id, duration: 600_000, submission_auth: "token")
    run(project, duration: 599_999)
    run(project, status: "failure", duration: 700_000, is_flaky: true)
    run(project, duration: 700_000, shard_plan_id: UUIDv7.generate())
    run(project, shard_plan_id: UUIDv7.generate())
    run(project, ran_at: hours_from_now(-169), is_flaky: true)
    run(project, ran_at: hours_from_now(1), is_flaky: true)
    run(project, status: "in_progress", is_flaky: true)
    run(project, status: "failed_processing", is_flaky: true)
    run(project, is_ci: false, is_flaky: true)
    run(project, submission_auth: "network_trusted", is_flaky: true)
    run(other, id: id, is_flaky: true)
    build(other, duration: 120_000)

    expect(ClickHouseRepo, :query!, fn sql, params, opts ->
      Mimic.call_original(ClickHouseRepo, :query!, [sql, params, opts])
    end)

    assert :ok = perform_job(RefreshSignalsWorker, %{})
    assert %{ci_runs: 5, flaky: 1, slow: 1, sharded: 2, clean_builds: 0} = signals(project)
    assert %{ci_runs: 1, flaky: 1, slow: 0, sharded: 0, clean_builds: 1, uncached: 1} = signals(other)
  end

  test "counts clean builds with no reported cacheable tasks separately from builds with hits" do
    project = ProjectsFixtures.project_fixture()
    id = UUIDv7.generate()
    inserted_at = hours_from_now(-3)
    build(project, id: id, inserted_at: inserted_at, updated_at: hours_from_now(-2), duration: 120_000)
    build(project, id: id, inserted_at: inserted_at, cacheable_tasks_count: 4, cacheable_task_local_hits_count: 2)
    build(project, category: "incremental", cacheable_tasks_count: 1, cacheable_task_remote_hits_count: 1)
    build(project, duration: 120_000, submission_auth: "token")
    build(project, duration: 119_999)
    build(project, duration: 150_000, xcode_version: "16.4")
    build(project, duration: 150_000, xcode_version: "")
    build(project, duration: 150_000, cacheable_tasks_count: 3)
    build(project, submission_auth: "network_trusted")
    build(project, inserted_at: hours_from_now(-169))
    build(project, inserted_at: hours_from_now(1))
    build(project, started_at: hours_from_now(-169))
    build(project, started_at: hours_from_now(1))

    assert :ok = Signals.refresh()
    assert %{ci_runs: 0, clean_builds: 6, uncached: 1, cached: 2} = signals(project)
  end

  test "republishes with current organization ownership and removes transferred personal projects" do
    project = ProjectsFixtures.project_fixture()
    other = ProjectsFixtures.project_fixture()
    personal = AccountsFixtures.personal_user_fixture().account
    run(project, is_flaky: true)
    assert :ok = Signals.refresh()
    assert signals(project).account_id == project.account_id

    project = Repo.update!(change(project, account_id: other.account_id))
    assert :ok = Signals.refresh()
    assert signals(project).account_id == other.account_id

    Repo.update!(change(project, account_id: personal.id))
    assert :ok = Signals.refresh()
    refute signals(project)
  end

  test "both deployments schedule a daily job, but opted-out installations do no database work" do
    for hosted <- [true, false] do
      assert {"17 4 * * *", RefreshSignalsWorker} in RuntimeConfig.crontab(:web, :prod, hosted)
    end

    stub(Environment, :tuist_hosted?, fn -> false end)
    stub(Environment, :organization_context_opt_in?, fn -> false end)
    ref = TelemetryCapture.attach_event_handlers([[:tuist, :repo, :query], [:tuist, :click_house_repo, :query]])
    assert :ok = RefreshSignalsWorker.perform(%Oban.Job{})
    refute_received {_, ^ref, _, _}
  end

  defp signals(project) do
    Repo.one(
      from s in "organization_context_signals",
        where: s.project_id == ^project.id,
        select: map(s, [:account_id, :ci_runs, :flaky, :slow, :sharded, :clean_builds, :uncached, :cached])
    )
  end

  defp hours_from_now(hours), do: NaiveDateTime.add(NaiveDateTime.utc_now(), hours, :hour)

  defp run(project, attrs) do
    now = hours_from_now(-1)

    defaults = %{
      id: UUIDv7.generate(),
      project_id: project.id,
      account_id: project.account_id,
      duration: 100,
      status: "success",
      is_ci: true,
      is_flaky: false,
      ran_at: now,
      inserted_at: now,
      submission_auth: "",
      shard_plan_id: nil
    }

    IngestRepo.insert_all(Test, [Map.merge(defaults, Map.new(attrs))])
  end

  defp build(project, attrs) do
    now = hours_from_now(-1)

    defaults = %{
      id: UUIDv7.generate(),
      project_id: project.id,
      account_id: project.account_id,
      duration: 100,
      status: "success",
      category: "clean",
      xcode_version: "26.1",
      is_ci: false,
      inserted_at: now,
      updated_at: now,
      submission_auth: ""
    }

    IngestRepo.insert_all(Build, [Map.merge(defaults, Map.new(attrs))])
  end
end
