defmodule TuistWeb.ChecksLiveTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use TuistTestSupport.Cases.LiveCase
  use Mimic

  import Phoenix.LiveViewTest

  alias Once.Events.V1.ActionAttemptStarted
  alias Once.Events.V1.GraphPlanned
  alias Once.Events.V1.LogChunk
  alias Once.Events.V1.LogScope
  alias Once.Events.V1.PlannedTarget
  alias Once.Events.V1.RunEvent
  alias Once.Events.V1.TargetCompleted
  alias Tuist.Checks
  alias Tuist.Checks.Job
  alias Tuist.Checks.Logs
  alias Tuist.Checks.Targets
  alias Tuist.Environment
  alias Tuist.GitHub.App
  alias Tuist.GitHub.Client
  alias Tuist.Repo
  alias Tuist.Runners.Allowance
  alias Tuist.Runners.APIJobs
  alias Tuist.Runners.Dispatch
  alias Tuist.Runners.Jobs
  alias Tuist.Sandboxes.RepositorySetups
  alias Tuist.Storage
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistWeb.Errors.NotFoundError

  @sha String.duplicate("b", 40)

  setup %{conn: conn} do
    stub(Tuist.VCS, :installation_repository, fn _, name -> {:ok, %{id: 1, full_name: name}} end)
    stub(Environment, :runners_available?, fn -> true end)
    stub(Allowance, :exhausted?, fn _ -> false end)

    stub(Client, :get_repository, fn _, _ ->
      {:ok, %{"private" => false, "full_name" => "acme/app", "default_branch" => "main"}}
    end)

    stub(RepositorySetups, :config, fn _, _, _ -> {:ok, nil} end)

    stub(Dispatch, :resolve_dispatch_target, fn _, [label] ->
      {:ok, %{pool_name: "pool", requested_dispatch_label: label, platform: :linux, vcpus: 4, memory_gb: 16}}
    end)

    user = AccountsFixtures.user_fixture(preload: [:account])
    account_id = user.account.id

    # The flag cache is VM-wide, so enabling :ci for real would race other async tests.
    stub(FunWithFlags, :enabled?, fn
      :ci, [for: actor] -> actor.id == account_id
      flag, opts -> call_original(FunWithFlags, :enabled?, [flag, opts])
    end)

    ProjectsFixtures.project_fixture(account_id: user.account.id, vcs_connection: [repository_full_handle: "acme/app"])

    %{conn: log_in_user(conn, user), account: user.account, url: "/#{user.account.name}/workflows"}
  end

  test "lists the account's runs", %{conn: conn, url: url, account: account} do
    {:ok, _view, html} = live(conn, url)
    assert html =~ "No runs yet"

    {:ok, _run} = Checks.start_requested_run(account, %{repository: "acme/app", revision: @sha})
    {:ok, _view, html} = live(conn, url)
    assert html =~ "Planning"
    assert html =~ "bbbbbbb"
  end

  test "a check keeps its starter after their account is detached", %{conn: conn, url: url, account: account} do
    creator = AccountsFixtures.user_fixture()

    {:ok, run} =
      Checks.start_requested_run(account, %{repository: "acme/app", revision: @sha, created_by_user_id: creator.id})

    AccountsFixtures.unlink_user(creator)

    {:ok, view, _html} = live(conn, "#{url}/run/#{run.id}")
    assert has_element?(view, "[data-part=metadata-row] [data-part=label]", "user:#{creator.id}")
  end

  test "an open run follows its machines before they report, and cancels", %{conn: conn, url: url, account: account} do
    {:ok, run} = Checks.start_requested_run(account, %{repository: "acme/app", revision: @sha})
    {:ok, view, html} = live(conn, "#{url}/run/#{run.id}")
    assert html =~ "Struo is finding what this event starts"

    Repo.insert!(%Job{
      run_id: run.id,
      trigger: "ci",
      position: 0,
      verb: "test",
      target: "app/tests",
      workflow_job_id: 4242,
      configuration: %{"os" => "macos", "arch" => "aarch64"}
    })

    send(view.pid, :refresh)
    node = "[data-part=node][data-target='app/tests']"
    assert has_element?(view, "#{node}[data-status=queued]", "Waiting for a Mac")

    # Without a connected project the job has no token, so nothing is reported.
    Checks.job_started(4242)
    send(view.pid, :refresh)
    assert has_element?(view, "#{node}[data-status=running]", "tests")
    view |> element("#{node} a") |> render_click()
    assert has_element?(view, "#check-log", "isn't connected to a Tuist project")
    assert has_element?(view, "#check-log [data-part=route]", "macOS · Started by ci")
    assert has_element?(view, "#check-log a[href$='/runners/runs/4242/jobs/4242']", "Full log")

    view |> element("#cancel-check-run") |> render_click()
    assert {:ok, %{status: "cancelled"}} = Checks.get_run(account, run.id)
    assert has_element?(view, "#rerun-check-run")

    # The runner reports the job's end after the run is already cancelled.
    Checks.job_completed(4242, "cancelled")
    Checks.advance(run.id)
    send(view.pid, :refresh)
    refute render(view) =~ "Running"
    assert has_element?(view, "#{node}[data-status=not_run]")
  end

  test "a run on two systems is one graph, which opens on what failed", %{conn: conn, url: url, account: account} do
    {:ok, run} = Checks.start_requested_run(account, %{repository: "acme/app", revision: @sha})

    [linux, mac, none] =
      for {{os, attrs}, position} <-
            Enum.with_index([
              {"linux", %{status: "running", token_id: UUIDv7.generate(), workflow_job_id: 4250}},
              {"macos", %{status: "running", token_id: UUIDv7.generate(), workflow_job_id: 4251}},
              {"windows", %{status: "failed", error: "Tuist has no runner for this operating system and architecture."}}
            ]) do
        Repo.insert!(
          struct!(
            %Job{
              run_id: run.id,
              trigger: "ci",
              position: position,
              verb: "build",
              target: "app",
              configuration: %{"os" => os}
            },
            attrs
          )
        )
      end

    {:ok, view, _html} = live(conn, "#{url}/run/#{run.id}")
    assert has_element?(view, "#check-log [data-part=heading]", "windows · Started by ci")
    assert has_element?(view, "#check-log", none.error)

    for job <- [linux, mac] do
      reporter = %{job_id: job.id, run_id: run.id, account_id: account.id, token_id: job.token_id}
      plan = [planned("app", ["core"]), planned("core", [])]
      log(reporter, 1, "core", "never stored\n")
      report(view, reporter, [{:graph_planned, %GraphPlanned{targets: plan}}])
      log(reporter, 2, "core", "from #{job.configuration["os"]}\n")

      report(view, reporter, [
        {:target_completed, %TargetCompleted{target_execution_id: "core", result: 1}},
        {:action_attempt_started, %ActionAttemptStarted{target_execution_id: "app"}}
      ])
    end

    for system <- ["Linux", "macOS"] do
      assert has_element?(view, "[data-part=node][data-target='app (#{system})'][data-status=running]", system)
      assert has_element?(view, "path[data-from='core (#{system})'][data-to='app (#{system})'][data-status=active]")
    end

    view |> element("[data-part=node][data-target='core (macOS)'] a") |> render_click()
    html = render_async(view, 5_000)
    assert html =~ "from macos"
    refute html =~ "from linux"
    assert has_element?(view, "#check-log a[href$='/runners/runs/4251/jobs/4251']")
  end

  test "an open run draws its targets as Struo reports them", %{conn: conn, url: url, account: account} do
    {:ok, run} = Checks.start_requested_run(account, %{repository: "acme/app", revision: @sha})

    job =
      Repo.insert!(%Job{
        run_id: run.id,
        trigger: "ci",
        position: 0,
        verb: "build",
        target: "app",
        status: "running",
        workflow_job_id: 4243,
        configuration: %{"os" => "linux", "arch" => "x86_64"}
      })

    {:ok, view, html} = live(conn, "#{url}/run/#{run.id}")
    # What the trigger asked for is drawn before Struo says what it needs.
    assert has_element?(view, "[data-target=app][data-status=running]")
    refute html =~ "lib/core"

    reporter = %{job_id: job.id, run_id: run.id, account_id: account.id, token_id: job.token_id}
    plan = for {id, deps} <- [{"app", ["lib/core"]}, {"lib/core", []}], do: planned(id, deps)

    report(view, reporter, [
      {:graph_planned, %GraphPlanned{targets: plan}},
      {:action_attempt_started, %ActionAttemptStarted{target_execution_id: "lib/core"}}
    ])

    assert has_element?(view, "[data-target='lib/core'][data-status=running]", "core")
    assert has_element?(view, "[data-target=app][data-status=queued]")
    assert has_element?(view, "path[data-from='lib/core'][data-to=app][data-status=waiting]")

    report(view, reporter, [
      {2_000, {:target_completed, %TargetCompleted{target_execution_id: "lib/core", result: 1}}},
      {:action_attempt_started, %ActionAttemptStarted{target_execution_id: "app"}}
    ])

    assert has_element?(view, "[data-target='lib/core'][data-status=passed]", "2.0s")
    assert has_element?(view, "path[data-status=active]")

    # The runner stopped, so nothing will finish what was running.
    Checks.job_completed(4243, "cancelled")
    {:ok, _run} = Checks.cancel_run(run)
    send(view.pid, :refresh)
    assert has_element?(view, "[data-target=app][data-status=not_run]")
  end

  test "the graph blames the target that broke, not what waited for it", %{conn: conn, url: url, account: account} do
    {:ok, run} = Checks.start_requested_run(account, %{repository: "acme/app", revision: @sha})

    job =
      Repo.insert!(%Job{
        run_id: run.id,
        trigger: "ci",
        position: 0,
        verb: "test",
        target: "app",
        status: "running",
        configuration: %{"os" => "linux"}
      })

    graph = [{"app", ["ui", "docs"]}, {"ui", ["core"]}, {"docs", []}, {"core", []}]
    completed = fn id, result -> {:target_completed, %TargetCompleted{target_execution_id: id, result: result}} end

    # Struo reports the requested target of a failed run as failed too.
    Targets.ingest(
      %{job_id: job.id, run_id: run.id, account_id: account.id},
      for payload <- [
            {:graph_planned, %GraphPlanned{targets: for({id, deps} <- graph, do: planned(id, deps))}},
            {:action_attempt_started, %ActionAttemptStarted{target_execution_id: "app"}},
            completed.("docs", 1),
            completed.("core", 2),
            completed.("app", 2)
          ] do
        %RunEvent{epoch_ms: 1_789_405_000_000, payload: payload}
      end
    )

    {:ok, view, _html} = live(conn, "#{url}/run/#{run.id}")
    assert has_element?(view, "[data-target=core][data-status=failed]")
    assert has_element?(view, "[data-target=app][data-status=not_run]")
    assert has_element?(view, "[data-target=docs][data-status=passed]")
  end

  test "a large graph groups generated targets, and the table reaches each of them", %{
    conn: conn,
    url: url,
    account: account
  } do
    {:ok, run} = Checks.start_requested_run(account, %{repository: "acme/app", revision: @sha})

    job =
      Repo.insert!(%Job{
        run_id: run.id,
        trigger: "ci",
        position: 0,
        verb: "build",
        target: "app",
        status: "running",
        configuration: %{"os" => "linux"}
      })

    crates =
      for n <- 10..59, do: %{planned("crate#{n}", if(n < 59, do: ["crate#{n + 1}"], else: [])) | generated_by: "cargo"}

    plan = [planned("app", ["lib/core"]), planned("lib/core", ["crate10"]) | crates]

    Targets.ingest(%{job_id: job.id, run_id: run.id, account_id: account.id}, [
      %RunEvent{epoch_ms: 1_789_405_000_000, payload: {:graph_planned, %GraphPlanned{targets: plan}}},
      %RunEvent{
        epoch_ms: 1_789_405_000_000,
        payload: {:target_completed, %TargetCompleted{target_execution_id: "crate33", result: 2}}
      }
    ])

    {:ok, view, html} = live(conn, "#{url}/run/#{run.id}")
    group = "[data-part=node][data-target='generated:cargo']"
    assert has_element?(view, "#{group}[data-status=failed]", "1 of 50 failed")
    refute has_element?(view, "[data-part=node][data-target=crate33]")
    # What failed is first.
    [first | _] = Regex.scan(~r/crate\d\d/, html |> String.split("check-targets-table") |> List.last())
    assert first == ["crate33"]

    view |> element("#{group} a") |> render_click()
    assert has_element?(view, "#{group}[data-selected]")
    refute has_element?(view, "#check-targets-table td", "lib")

    view |> element("#check-targets-search-form") |> render_change(%{"search" => "crate40"})
    view |> element("#check-targets-table tbody tr", "crate40") |> render_click()
    assert has_element?(view, "#check-log h3", "crate40")
    # The graph doesn't draw it, so its section says what needs it.
    assert view |> element("#check-log [data-part=route]") |> render() =~ ~r/app.*29 more.*crate39/s
    assert has_element?(view, "#{group}[data-selected]")

    # Choosing a target leaves the table and its filters as they are.
    view |> element("#check-targets-search-form") |> render_change(%{"search" => ""})
    assert has_element?(view, "#check-targets-table tbody tr", "crate33")
    view |> element("[data-part=node][data-target='lib/core'] a") |> render_click()
    assert has_element?(view, "#check-log h3", "lib/core")
    assert has_element?(view, "#group", "cargo")
    refute has_element?(view, "#check-targets-table td", "lib")

    change = &%{"type" => &1, "payload_filter_id" => &2, "value" => &3}
    render_click(view, "update_filter", change.("change_operator", "group", "!="))
    assert has_element?(view, "#check-targets-table td", "lib")
    refute has_element?(view, "#check-targets-table tbody tr", "crate33")

    view |> element("#group [data-part=delete-icon]") |> render_click()
    render_click(view, "add_filter", %{"value" => "status"})
    render_click(view, "update_filter", change.("change_value", "status", "failed"))
    assert has_element?(view, "#check-targets-table tbody tr", "crate33")
    refute has_element?(view, "#check-targets-table tbody tr", "crate34")
    assert has_element?(view, "#check-log h3", "lib/core")
  end

  test "a failed run opens the log of the target that broke, under the graph or the timeline", %{
    conn: conn,
    url: url,
    account: account
  } do
    {:ok, run} = Checks.start_requested_run(account, %{repository: "acme/app", revision: @sha})

    job =
      Repo.insert!(%Job{
        run_id: run.id,
        trigger: "ci",
        position: 0,
        verb: "test",
        target: "app",
        status: "running",
        workflow_job_id: 4244,
        token_id: UUIDv7.generate(),
        configuration: %{"os" => "linux"}
      })

    reporter = %{job_id: job.id, run_id: run.id, account_id: account.id, token_id: job.token_id}
    graph = [{"app", ["ui", "docs"]}, {"ui", ["core"]}, {"docs", []}, {"core", []}]
    completed = fn id, result -> {:target_completed, %TargetCompleted{target_execution_id: id, result: result}} end

    {:ok, view, _html} = live(conn, "#{url}/run/#{run.id}")

    report(view, reporter, [
      {:graph_planned, %GraphPlanned{targets: for({id, deps} <- graph, do: planned(id, deps))}},
      {:action_attempt_started, %ActionAttemptStarted{target_execution_id: "core"}}
    ])

    refute has_element?(view, "#check-log")

    log(reporter, 1, "docs", "all good\n")
    log(reporter, 2, "core", String.duplicate("compiling\n", 20) <> "<b>boom</b>\n")
    report(view, reporter, [completed.("docs", 1), {3_000, completed.("core", 2)}, completed.("app", 2)])

    html = render_async(view, 5_000)
    assert has_element?(view, "#check-log h3", "core")
    assert has_element?(view, "#check-log [aria-label=Failed]")
    assert html =~ "&lt;b&gt;boom&lt;/b&gt;"
    refute html =~ "all good"
    assert has_element?(view, "[data-part=node][data-target=core][data-selected]")
    # The table still lists every target.
    assert has_element?(view, "#check-targets-table", "docs")

    view |> element("#check-log-search-form") |> render_change(%{"search" => "BOOM"})
    html = render_async(view, 5_000)
    assert html =~ "<mark>boom</mark>"
    refute html =~ "compiling"
    assert has_element?(view, "#check-log", "1 of 21 lines")

    view |> element("[data-part=graph-view] a", "Timeline") |> render_click()
    assert has_element?(view, ".check-timeline [data-target=core][data-selected]", "3.0s")
    # Struo reports a result for the requested target, which never ran.
    refute has_element?(view, ".check-timeline [data-target=app]")
    refute has_element?(view, ".check-timeline [data-target=ui]")
    refute has_element?(view, ".check-graph")

    view |> element(".check-timeline [data-target=docs] a") |> render_click()
    html = render_async(view, 5_000)
    assert html =~ "all good"
    refute html =~ "boom"
    # A log this short needs no search.
    refute has_element?(view, "#check-log-search-form")

    view |> element("#check-log-close") |> render_click()
    # A closed log stays closed as the page updates.
    send(view.pid, :refresh)
    refute has_element?(view, "#check-log")
    assert has_element?(view, ".check-timeline")

    # Says why there is nothing to read.
    {:ok, view, _html} = live(conn, "#{url}/run/#{run.id}?target=app")
    assert has_element?(view, "#check-log", "It didn't run, because core failed.")

    # Older releases of Struo report what a dependency prints as the requested target's.
    log(reporter, 3, "app", "printed by ui\n")
    report(view, reporter, [{4_000, completed.("ui", 1)}])
    {:ok, view, _html} = live(conn, "#{url}/run/#{run.id}?target=ui")
    assert has_element?(view, "#check-log", "It may be in the log of app.")
  end

  test "an open log grows as its target prints", %{conn: conn, url: url, account: account} do
    {:ok, run} = Checks.start_requested_run(account, %{repository: "acme/app", revision: @sha})

    job =
      Repo.insert!(%Job{
        run_id: run.id,
        trigger: "ci",
        position: 0,
        verb: "build",
        target: "app",
        status: "running",
        token_id: UUIDv7.generate(),
        configuration: %{"os" => "linux"}
      })

    reporter = %{job_id: job.id, run_id: run.id, account_id: account.id, token_id: job.token_id}
    started = {:action_attempt_started, %ActionAttemptStarted{target_execution_id: "app"}}
    Targets.ingest(reporter, [%RunEvent{epoch_ms: 1_789_405_000_000, payload: started}])

    {:ok, view, _html} = live(conn, "#{url}/run/#{run.id}?target=app")
    assert has_element?(view, "#check-log", "No output yet.")

    log(reporter, 1, "app", "first\n")
    send(view.pid, :refresh)
    send(view.pid, :refresh_log)
    assert render_async(view, 5_000) =~ "first"

    log(reporter, 2, "app", "second\n")
    send(view.pid, :refresh)
    send(view.pid, :refresh_log)
    html = render_async(view, 5_000)
    assert html =~ "first"
    assert html =~ "second"
  end

  test "a public account hides private runs and repository filters from outsiders", %{
    conn: owner,
    url: url,
    account: account
  } do
    account = account |> Ecto.Changeset.change(visibility: :public) |> Repo.update!()

    stub(Client, :get_repository, fn _, name ->
      {:ok, %{"private" => true, "full_name" => name, "default_branch" => "main"}}
    end)

    stub(App, :create_scoped_installation_token, fn _, _, _ -> {:ok, "fixture"} end)
    {:ok, run} = Checks.start_requested_run(account, %{repository: "acme/app", revision: @sha})
    page = "#{url}/run/#{run.id}"

    for path <- [url, page] do
      assert {:error, {:redirect, _}} = live(build_conn(), path)
    end

    {:ok, _view, html} = live(owner, page)
    assert html =~ "acme/app"
    outsider = log_in_user(build_conn(), AccountsFixtures.user_fixture(preload: [:account]))
    {:ok, view, _} = live(outsider, url)
    html = render_async(view, 5_000)
    assert html =~ "No runs yet"
    refute html =~ "acme/app"
    assert_raise NotFoundError, fn -> live(outsider, page) end
  end

  test "a public account's runs can be read by any user, and their logs by its members", %{
    conn: conn,
    url: url,
    account: account
  } do
    account |> Ecto.Changeset.change(visibility: :public) |> Repo.update!()

    {:ok, run} = Checks.start_requested_run(account, %{repository: "acme/app", revision: @sha})
    planning = run.plan_workflow_job_id

    # A job of the runners stands in for the one a plan would have queued.
    {:ok, runner_job, :created} =
      APIJobs.create_job(account, %{
        name: "ci / build app",
        profile: "linux",
        repository_url: "https://github.com/acme/app.git",
        commit_sha: @sha,
        script: "true"
      })

    job =
      Repo.insert!(%Job{
        run_id: run.id,
        trigger: "ci",
        position: 0,
        verb: "build",
        target: "app",
        status: "failed",
        workflow_job_id: runner_job.workflow_job_id,
        token_id: UUIDv7.generate(),
        configuration: %{"os" => "linux"}
      })

    reporter = %{job_id: job.id, run_id: run.id, account_id: account.id, token_id: job.token_id}
    failed = {:target_completed, %TargetCompleted{target_execution_id: "app", result: 2}}
    Targets.ingest(reporter, [%RunEvent{epoch_ms: 1_789_405_000_000, payload: failed}])
    log(reporter, 1, "app", "the output\n")

    page = "#{url}/run/#{run.id}"
    log_pages = for id <- [planning, job.workflow_job_id], do: "/#{account.name}/runners/runs/#{id}/jobs/#{id}"

    {:ok, view, _html} = live(conn, page)
    html = render_async(view, 5_000)
    assert html =~ "the output"

    for log_page <- log_pages do
      assert html =~ log_page
      assert {:ok, _view, _html} = live(conn, log_page)
    end

    stub(Jobs, :archive_available?, fn _job -> true end)
    stub(Storage, :generate_download_url, fn _key, _account, _opts -> "https://storage.test/log.gz" end)

    outsider = log_in_user(build_conn(), AccountsFixtures.user_fixture(preload: [:account]))

    {:ok, view, _html} = live(outsider, page)
    html = render_async(view, 5_000)
    assert has_element?(view, "#check-log h3", "app")
    assert html =~ "Only members of the organization can read logs."
    refute has_element?(view, "#check-log-search-form")
    # Nor does the event the form would send.
    render_change(view, "search_log", %{"search" => "output"})
    refute render_async(view, 5_000) =~ "the output"

    # The runner pages are open to visitors without an account too.
    for log_page <- log_pages, reader <- [build_conn(), outsider] do
      refute html =~ log_page
      assert_raise NotFoundError, fn -> live(reader, log_page) end
      assert_raise NotFoundError, fn -> get(reader, log_page <> "/logs/download") end
    end

    assert conn |> get(hd(log_pages) <> "/logs/download") |> redirected_to(302) == "https://storage.test/log.gz"
  end

  defp log(reporter, seq, target, bytes) do
    chunk = %LogChunk{scope: %LogScope{scope: {:target_execution_id, target}}, stream: :STREAM_STDOUT, bytes: bytes}
    Logs.ingest(reporter, "run", [%RunEvent{seq: seq, epoch_ms: 1_789_405_000_000, payload: {:log_chunk, chunk}}])
  end

  defp planned(id, deps), do: %PlannedTarget{target_execution_id: id, kind: "genrule", dep_target_executions: deps}

  # The page redraws at most every 250 ms, on a timer this doesn't wait for.
  defp report(view, reporter, payloads) do
    events =
      Enum.map(payloads, fn
        {after_ms, payload} when is_integer(after_ms) ->
          %RunEvent{epoch_ms: 1_789_405_000_000 + after_ms, payload: payload}

        payload ->
          %RunEvent{epoch_ms: 1_789_405_000_000, payload: payload}
      end)

    Targets.ingest(reporter, events)
    send(view.pid, :refresh)
    render(view)
  end

  test "an account without the :ci flag has no page or sidebar link", %{conn: conn, url: url} do
    jobs = String.replace_suffix(url, "/workflows", "/runners/jobs")
    {:ok, view, _html} = live(conn, jobs)
    assert has_element?(view, ~s(a[href="#{url}"]))

    stub(FunWithFlags, :enabled?, fn
      :ci, _opts -> false
      flag, opts -> call_original(FunWithFlags, :enabled?, [flag, opts])
    end)

    {:ok, view, _html} = live(conn, jobs)
    refute has_element?(view, ~s(a[href="#{url}"]))
    assert_raise NotFoundError, fn -> live(conn, url) end
  end

  test "a reader without permission can't cancel a run", %{url: url, account: account} do
    account |> Ecto.Changeset.change(visibility: :public) |> Repo.update!()
    {:ok, run} = Checks.start_requested_run(account, %{repository: "acme/app", revision: @sha})
    conn = log_in_user(build_conn(), AccountsFixtures.user_fixture(preload: [:account]))

    {:ok, view, _html} = live(conn, "#{url}/run/#{run.id}")
    refute has_element?(view, "#cancel-check-run")
    render_click(view, "cancel")
    assert {:ok, %{status: "planning"}} = Checks.get_run(account, run.id)
  end

  test "a member removed while the page is open can no longer rerun or read logs", %{url: _url} do
    admin = AccountsFixtures.user_fixture(preload: [:account])
    %{account: account} = organization = AccountsFixtures.organization_fixture(creator: admin, preload: [:account])
    member = AccountsFixtures.user_fixture(preload: [:account])
    Tuist.Accounts.add_user_to_organization(member, organization, role: :admin)
    stub(FunWithFlags, :enabled?, fn _flag, _opts -> true end)
    ProjectsFixtures.project_fixture(account_id: account.id, vcs_connection: [repository_full_handle: "acme/app"])

    {:ok, run} = Checks.start_requested_run(account, %{repository: "acme/app", revision: @sha})
    {:ok, _run} = Checks.cancel_run(run)
    {:ok, view, _html} = build_conn() |> log_in_user(member) |> live("/#{account.name}/workflows/run/#{run.id}")
    assert has_element?(view, "#rerun-check-run")

    :ok = Tuist.Accounts.remove_user_from_organization(member, organization, may_change_admins: true)
    view |> element("#rerun-check-run") |> render_click()
    refute has_element?(view, "#rerun-check-run")
    assert {[%{id: id}], nil} = Checks.list_runs(account)
    assert id == run.id
  end

  test "searches, filters and sorts the runs", %{conn: conn, url: url, account: account} do
    {:ok, _run} =
      Checks.start_requested_run(account, %{repository: "acme/app", ref: "refs/heads/release", revision: @sha})

    {:ok, view, _html} = live(conn, url)

    view |> element("#checks-search-form") |> render_change(%{"search" => "rele"})
    assert_patch(view, "#{url}?search=rele")
    assert has_element?(view, "#checks-runs-table", "release")

    view |> element("#checks-search-form") |> render_change(%{"search" => "nothing"})
    assert has_element?(view, "#checks", "No runs match")

    {:ok, view, _html} = live(conn, "#{url}?filter_status_op=!%3D&filter_status_val=planning&sort_by=duration")
    assert has_element?(view, "#checks", "No runs match")

    # Values nobody can pick fall back to the whole list.
    {:ok, view, _html} = live(conn, "#{url}?filter_status_op===&filter_status_val=nope&sort_by=nope&page=-1")
    assert has_element?(view, "#checks-runs-table", "release")
  end

  test "widgets follow the repository and new runs", %{conn: conn, url: url, account: account} do
    {:ok, view, _html} = live(conn, url)
    render_async(view, 5_000)
    assert has_element?(view, "#widget-check-runs [data-part='value']", "0")

    {:ok, _run} = Checks.start_requested_run(account, %{repository: "acme/app", revision: @sha})
    send(view.pid, :refresh)
    render_async(view, 5_000)
    assert has_element?(view, "#widget-check-runs [data-part='value']", "1")

    view |> element("[phx-click=select_widget][phx-value-widget=failed]") |> render_click()
    assert has_element?(view, "#check-failed-runs-chart")
    refute has_element?(view, "#check-runs-chart")

    ProjectsFixtures.project_fixture(account_id: account.id, vcs_connection: [repository_full_handle: "acme/other"])
    {:ok, view, _html} = live(conn, "#{url}?repository=acme/other")
    render_async(view, 5_000)
    assert has_element?(view, "#widget-check-runs [data-part='value']", "0")
    assert has_element?(view, "#checks", "No runs match")
  end

  test "someone outside a private account finds no page", %{url: url} do
    conn = log_in_user(build_conn(), AccountsFixtures.user_fixture(preload: [:account]))
    assert_raise NotFoundError, fn -> live(conn, url) end
  end
end
