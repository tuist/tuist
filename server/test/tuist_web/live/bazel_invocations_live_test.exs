defmodule TuistWeb.BazelInvocationsLiveTest do
  use TuistTestSupport.Cases.ConnCase, async: false
  use TuistTestSupport.Cases.LiveCase
  use Mimic

  import Phoenix.LiveViewTest

  alias Tuist.Bazel
  alias Tuist.Bazel.Profile
  alias Tuist.IngestRepo
  alias Tuist.ReapiCache
  alias Tuist.ReapiCache.CacheEvent
  alias Tuist.RemoteExecution.Actions
  alias Tuist.RemoteExecution.Scheduler
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistTestSupport.Fixtures.RunsFixtures
  alias TuistWeb.Errors.NotFoundError

  @render_async_timeout 1_000

  setup %{conn: conn} do
    user = AccountsFixtures.user_fixture(handle: "bazeluser#{System.unique_integer([:positive])}")

    %{account: account} =
      organization =
      AccountsFixtures.organization_fixture(
        name: "bazel-org",
        creator: user,
        preload: [:account]
      )

    project =
      ProjectsFixtures.project_fixture(
        name: "bazel-project",
        account_id: account.id,
        build_system: :bazel,
        vcs_connection: [repository_full_handle: "tuist/bazel-telemetry-demo"]
      )

    conn =
      conn
      |> assign(:selected_project, project)
      |> assign(:selected_account, account)
      |> log_in_user(user)

    %{conn: conn, organization: organization, project: project}
  end

  @tag :build_environment
  test "Bazel version belongs to the environment without attributing Kura host observations", %{
    conn: conn,
    project: project,
    organization: organization
  } do
    attributes =
      invocation_attributes(
        project,
        "environment-build",
        "build",
        NaiveDateTime.truncate(NaiveDateTime.utc_now(), :second)
      )

    Bazel.create_invocations([Map.put(attributes, :custom_values, %{"team" => "mobile"})])
    path = "/#{organization.account.name}/#{project.name}/builds/invocations/environment-build"
    {:ok, view, _} = live(conn, path)

    assert has_element?(view, "#build-environment-content[hidden]", "Bazel version")
    assert has_element?(view, "#build-environment-content", "8.1.0")
    refute has_element?(view, "[data-part=build-details]", "Bazel version")
    assert has_element?(view, "[data-part=build-details]", "Targets")
    assert has_element?(view, "[data-part=build-details] #custom-metadata-table", "mobile")
    refute has_element?(view, "[data-part=build-details] #build-environment")
  end

  test "remote execution tab shows reported phases, missing values and both sort orders", %{
    conn: conn,
    project: project,
    organization: organization
  } do
    Bazel.create_invocations([
      invocation_attributes(project, "remote-ui", "build", NaiveDateTime.truncate(NaiveDateTime.utc_now(), :second))
    ])

    path = "/#{organization.account.name}/#{project.name}/builds/invocations/remote-ui"
    {:ok, view, _} = live(conn, path <> "?tab=remote-execution")
    render_async(view)
    assert has_element?(view, "#remote-actions-table", "No remote action timings")

    events = [
      %{
        ph: "X",
        pid: 1,
        tid: 2,
        cat: "action processing",
        name: "Compile App",
        ts: 0,
        dur: 100_000,
        args: %{target: "//:app", out: "bazel-out/k8/bin/app.o"}
      },
      %{ph: "X", pid: 1, tid: 2, cat: "Remote execution process wall time", name: "execute", ts: 1000, dur: 37_000}
    ]

    # A later-starting but longer action, so the two sorts disagree on the first row.
    events =
      events ++
        Enum.map(events, fn event ->
          event = %{event | tid: 3, ts: event.ts + 200_000}

          if event.cat == "action processing",
            do: %{event | name: "Link App", dur: 300_000, args: %{target: "//:app", out: "bazel-out/k8/bin/app"}},
            else: event
        end)

    assert :ok =
             Profile.ingest(
               project,
               "remote-ui",
               :zlib.gzip(JSON.encode!(%{otherData: %{build_id: "remote-ui"}, traceEvents: events}))
             )

    # The gateway recorded one execution for the compile output and two (a
    # retry under another digest) for the link output.
    record = fn hash, output ->
      %{
        "operation_id" => Ecto.UUID.generate(),
        "action_hash" => String.duplicate(hash, 64),
        "invocation_id" => "remote-ui",
        "output_paths" => [output]
      }
    end

    compile = record.("a", "bazel-out/k8/bin/app.o")

    {:ok, 3} =
      Actions.ingest(project, [
        compile,
        record.("b", "bazel-out/k8/bin/app"),
        record.("c", "bazel-out/k8/bin/app")
      ])

    render_patch(view, path <> "?tab=remote-execution")
    render_async(view, 5000)
    assert has_element?(view, "#remote-actions-table", "Compile App")
    assert has_element?(view, "#remote-actions-table", "37ms")
    # Only the unambiguous record is linked.
    assert has_element?(
             view,
             "#remote-actions-table a[data-part=row-link][href$=\"/remote-actions/#{compile["operation_id"]}\"]",
             "Compile App"
           )

    refute has_element?(view, "#remote-actions-table a[data-part=row-link]", "Link App")
    # The tooltip lists only the phases the profile recorded.
    assert has_element?(view, "#remote-actions-table [data-part=series-item][data-phase=execution]", "37ms")
    refute has_element?(view, "#remote-actions-table [data-part=series-item][data-phase=queue]")
    # 37ms of execution in a 100ms action fills 37% of the bar; unrecorded phases draw nothing.
    assert has_element?(view, "#remote-actions-table [data-phase=execution][style*=\"flex-basis: 37.0%\"]")
    refute has_element?(view, "#remote-actions-table [data-part=phase-bar] [data-phase=queue]")

    # Duration sort (default): the longer, later action comes first.
    assert remote_action_titles(view) == ["Link App", "Compile App"]
    assert has_element?(view, "#remote-actions-table tbody", "200ms")

    render_patch(view, path <> "?tab=remote-execution&remote-sort-by=started-at")
    render_async(view, 5000)
    assert has_element?(view, "#remote-actions-sort-by-label-portal", "Started at")
    assert remote_action_titles(view) == ["Compile App", "Link App"]

    # Each column's header reverses its default order.
    render_patch(view, path <> "?tab=remote-execution&remote-sort-by=started-at&remote-sort-order=desc")
    render_async(view, 5000)
    assert remote_action_titles(view) == ["Link App", "Compile App"]
    render_patch(view, path <> "?tab=remote-execution&remote-sort-by=duration&remote-sort-order=asc")
    render_async(view, 5000)
    assert remote_action_titles(view) == ["Compile App", "Link App"]
    assert has_element?(view, "#remote-actions-table thead a[href*=\"remote-sort-order=desc\"]", "Duration")

    render_patch(view, path <> "?tab=overview")
    refute has_element?(view, "#remote-actions-table")
    render_patch(view, path <> "?tab=remote-execution")
    render_async(view, 5000)
    assert has_element?(view, "#remote-actions-table", "Compile App")
  end

  test "a running invocation shows its live remote actions until its finished row replaces it", %{
    conn: conn,
    project: project,
    organization: organization
  } do
    path = "/#{organization.account.name}/#{project.name}/builds/invocations/running-ui"
    assert_raise NotFoundError, fn -> live(conn, path) end

    now = DateTime.utc_now()

    :ok =
      Bazel.create_invocation_starts([
        %{
          project_id: project.id,
          invocation_id: "running-ui",
          command: "test",
          target_patterns: ["//app/..."],
          git_branch: "main",
          is_ci: true,
          started_at: now |> DateTime.add(-60, :second) |> DateTime.to_naive()
        }
      ])

    action = fn state, invocation_id, mnemonic, memory_gb ->
      %{
        id: Ecto.UUID.generate(),
        state: state,
        action_digest: "0123456789abcdef/10",
        invocation_id: invocation_id,
        mnemonic: mnemonic,
        target: "//app:lib",
        memory_gb: memory_gb,
        since: DateTime.add(now, -5, :second)
      }
    end

    compile = action.("running", "running-ui", "CppCompile", 8)
    queued = action.("queued", "running-ui", nil, 16)
    other_build = action.("running", "another-build", "Javac", 8)
    stub(Scheduler, :activity, fn _account_id, _project_id -> {:ok, [compile, queued, other_build]} end)

    {:ok, view, _} = live(conn, path <> "?tab=remote-execution")
    assert has_element?(view, "#bazel-invocation [data-part=badge-processing]")
    assert has_element?(view, "#bazel-invocation-command", "bazel test //app/...")
    assert has_element?(view, "#running-remote-actions tbody tr:first-child", "Running")
    assert has_element?(view, "#running-remote-actions tbody tr:first-child", "CppCompile")
    # An action Bazel did not describe falls back to its digest.
    assert has_element?(view, "#running-remote-actions tbody tr:nth-child(2)", "Queued")
    assert has_element?(view, "#running-remote-actions tbody tr:nth-child(2)", "0123456789ab")
    assert has_element?(view, "#running-remote-actions", "8 vCPU · 16 GB")
    refute has_element?(view, "#running-remote-actions", "Javac")
    # Live rows open the action's page, which loads its record once it finishes.
    assert has_element?(view, ~s(#running-remote-actions a[href$="/running-ui/remote-actions/#{compile.id}"]))

    stub(Scheduler, :activity, fn _account_id, _project_id -> {:error, :unavailable} end)
    send(view.pid, :refresh_running)
    render_async(view)
    assert has_element?(view, "#running-remote-actions", "Running executions are unavailable")

    # The gateway's records arrive after the client has its result, while the
    # scheduler may still list the action: the record replaces the live row.
    failed = Ecto.UUID.generate()
    queued_at = DateTime.to_unix(now, :microsecond) - 10_000_000

    {:ok, 2} =
      Actions.ingest(project, [
        %{
          "operation_id" => compile.id,
          "action_hash" => String.duplicate("a", 64),
          "invocation_id" => "running-ui",
          "mnemonic" => "CppCompile",
          "target" => "//app:lib",
          "memory_gb" => 8,
          "exit_code" => 0,
          "timestamps" => %{"queued" => queued_at, "worker_completed" => queued_at + 4_000_000}
        },
        %{
          "operation_id" => failed,
          "action_hash" => String.duplicate("b", 64),
          "invocation_id" => "running-ui",
          "mnemonic" => "GoCompile",
          "target" => "//svc:server",
          "memory_gb" => 4,
          "exit_code" => 1,
          "timestamps" => %{"queued" => queued_at, "worker_completed" => queued_at + 2_000_000}
        }
      ])

    stub(Scheduler, :activity, fn _account_id, _project_id -> {:ok, [compile, queued]} end)
    send(view.pid, :refresh_running)
    render_async(view)
    assert has_element?(view, "#running-remote-actions tbody tr:first-child", "Queued")
    assert has_element?(view, "#running-remote-actions tbody tr:nth-child(2)", "Passed")
    assert has_element?(view, "#running-remote-actions tbody tr:nth-child(2)", "CppCompile")
    assert has_element?(view, "#running-remote-actions tbody tr:nth-child(3)", "Failed")
    assert has_element?(view, "#running-remote-actions tbody tr:nth-child(3)", "//svc:server")
    refute has_element?(view, "#running-remote-actions tbody tr:nth-child(4)")
    assert has_element?(view, ~s(#running-remote-actions a[href$="/running-ui/remote-actions/#{failed}"]))

    # An action that left the scheduler before its record arrived stays listed.
    stub(Scheduler, :activity, fn _account_id, _project_id -> {:ok, []} end)
    send(view.pid, :refresh_running)
    render_async(view)
    assert has_element?(view, "#running-remote-actions tbody tr:first-child", "Finishing")
    assert has_element?(view, "#running-remote-actions tbody tr:first-child", "0123456789ab")

    # Without the scheduler, the finished rows still show, with a notice.
    stub(Scheduler, :activity, fn _account_id, _project_id -> {:error, :unavailable} end)
    send(view.pid, :refresh_running)
    render_async(view)
    assert has_element?(view, "#running-remote-actions-unavailable", "Running executions are unavailable")
    assert has_element?(view, "#running-remote-actions", "Passed")

    Bazel.create_invocations([
      invocation_attributes(project, "running-ui", "test", NaiveDateTime.truncate(NaiveDateTime.utc_now(), :second))
    ])

    send(view.pid, :refresh_running)
    assert_redirect(view, path <> "?tab=remote-execution")
  end

  test "the build Status filter scopes the summary and analytics", %{
    conn: conn,
    project: project,
    organization: organization
  } do
    finished_at = NaiveDateTime.truncate(NaiveDateTime.utc_now(), :second)

    Bazel.create_invocations([
      invocation_attributes(project, "passed-build", "build", finished_at),
      project
      |> invocation_attributes("failed-build", "build", finished_at)
      |> Map.merge(%{status: "failure", exit_code: 1, duration_ms: 45_000})
    ])

    opts = [commands: ["build"]]
    assert Bazel.summary(project.id, Keyword.put(opts, :status, "success")).average_duration_ms == 15_000.0
    assert Bazel.summary(project.id, Keyword.put(opts, :status, "failure")).average_duration_ms == 45_000.0
    assert Bazel.summary(project.id, opts).total == 2
    assert Bazel.invocation_analytics(project.id, Keyword.put(opts, :status, "failure")).total == 1

    {:ok, view, _} = live(conn, "/#{organization.account.name}/#{project.name}/builds?analytics-build-status=failure")
    render_async(view, @render_async_timeout)
    assert has_element?(view, "#bazel-builds-status-dropdown")
  end

  test "build and invocation pages only load the trend-aware summary", %{
    conn: conn,
    project: project,
    organization: organization
  } do
    reject(&Bazel.summary/1)

    for resource <- ["builds", "builds/build-runs"] do
      {:ok, live_view, _html} = live(conn, "/#{organization.account.name}/#{project.name}/#{resource}")
      render_async(live_view, @render_async_timeout)
      assert render(live_view) =~ "bazel-invocations"
    end
  end

  test "empty invocations hide Timeline and direct links open Overview until a profile is published", %{
    conn: conn,
    project: project,
    organization: organization
  } do
    attributes =
      project
      |> invocation_attributes("no-timeline", "build", NaiveDateTime.truncate(NaiveDateTime.utc_now(), :second))
      |> Map.reject(fn {key, _} -> String.starts_with?(Atom.to_string(key), "build_timeline_") end)

    Bazel.create_invocations([attributes])
    path = "/#{organization.account.name}/#{project.name}/builds/invocations/no-timeline"

    {:ok, lv, _} = live(conn, path <> "?tab=timeline")
    render_async(lv)
    refute has_element?(lv, "[data-part=tabs] a", "Timeline")
    refute has_element?(lv, "#build-timeline")
    refute has_element?(lv, "[data-part=timeline-coverage]")
    assert has_element?(lv, "[data-part=tabs] a[data-selected]", "Overview")

    assert :ok = Bazel.ProfileUpload.stage(project, "no-timeline", "bad gzip")
    render_patch(lv, path <> "?tab=timeline")
    refute has_element?(lv, "#build-timeline")

    assert {:discard, :invalid_profile} =
             Bazel.Workers.ProcessProfileWorker.perform(%Oban.Job{
               args: %{"project_id" => project.id, "invocation_id" => "no-timeline"}
             })

    render_patch(lv, path <> "?tab=timeline")
    refute has_element?(lv, "[data-part=tabs] a", "Timeline")

    assert :ok =
             Profile.ingest(
               project,
               "no-timeline",
               :zlib.gzip(
                 JSON.encode!(%{
                   otherData: %{build_id: "no-timeline"},
                   traceEvents: [%{ph: "X", name: "Compile", ts: 0, dur: 1000}]
                 })
               )
             )

    render_patch(lv, path <> "?tab=timeline")
    render_async(lv)
    assert has_element?(lv, "#build-timeline")
    assert has_element?(lv, "[data-part=tabs] a", "Timeline")
    refute has_element?(lv, "[data-part=timeline-coverage]")
  end

  test "retained summary spans alone do not expose Timeline or a fallback notice", %{
    conn: conn,
    project: project,
    organization: organization
  } do
    Bazel.create_invocations([
      invocation_attributes(project, "summary-only", "build", NaiveDateTime.truncate(NaiveDateTime.utc_now(), :second))
    ])

    path = "/#{organization.account.name}/#{project.name}/builds/invocations/summary-only"
    {:ok, lv, _} = live(conn, path <> "?tab=timeline")
    render_async(lv)
    refute has_element?(lv, "[data-part=tabs] a", "Timeline")
    refute has_element?(lv, "#build-timeline")
    refute has_element?(lv, "[data-part=timeline-coverage]")
    assert has_element?(lv, "[data-part=tabs] a[data-selected]", "Overview")
  end

  test "profile timeline downloads metadata separately from the shared hook", %{
    conn: conn,
    project: project,
    organization: organization
  } do
    Bazel.create_invocations([
      invocation_attributes(project, "timeline", "build", NaiveDateTime.truncate(NaiveDateTime.utc_now(), :second))
    ])

    assert :ok =
             Profile.ingest(
               project,
               "timeline",
               :zlib.gzip(
                 JSON.encode!(%{
                   otherData: %{build_id: "timeline"},
                   traceEvents: [%{ph: "X", name: "Compile", ts: 0, dur: 1000}]
                 })
               )
             )

    path = "/#{organization.account.name}/#{project.name}/builds/invocations/timeline"
    {:ok, lv, _} = live(conn, path <> "?tab=timeline")
    render_async(lv)
    assert has_element?(lv, "#build-timeline[data-source=bazel]")
    assert has_element?(lv, "#build-timeline[data-url='#{path}/timeline.json']")
    assert has_element?(lv, "[data-part=legend] button[data-kind=resource][aria-pressed=false]", "File preparation")
    assert has_element?(lv, "[data-part=legend] button[data-kind=fetch]", "Fetching")
    assert has_element?(lv, "[data-part=legend] button[data-kind=setup]", "Analysis/setup")
    refute has_element?(lv, "[data-part=legend] button[data-kind=transform]")
    refute has_element?(lv, "[data-part=timeline-coverage]")
    tabs = lv |> render() |> Floki.parse_document!() |> Floki.find("[data-part=tabs] a") |> Enum.map(&Floki.text/1)
    assert tabs == ["Overview", "Timeline", "Bazel Cache", "Remote execution"]
    [version] = lv |> render() |> Floki.parse_document!() |> Floki.attribute("#build-timeline", "data-version")
    render_hook(lv, "load-timeline", %{version: String.to_integer(version)})
    assert has_element?(lv, "#build-timeline")
    render_patch(lv, path <> "?tab=overview")
    render_patch(lv, path <> "?tab=timeline")
    render_async(lv)
    assert has_element?(lv, "#build-timeline")
  end

  test "aligns the Bazel overview analytics, builds, and tests with the other build systems", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    finished_at = NaiveDateTime.truncate(NaiveDateTime.utc_now(), :second)
    Bazel.create_invocations([invocation_attributes(project, "overview-build", "build", finished_at)])
    ReapiCache.create_cache_events([cache_event_attributes(project, "overview-build")])

    {:ok, test_run} =
      RunsFixtures.test_fixture(
        project_id: project.id,
        account_id: project.account_id,
        build_system: "bazel",
        bazel_invocation_id: "overview-test",
        scheme: "//App:App",
        ran_at: finished_at
      )

    today = Date.utc_today()
    start_date = "#{Date.add(today, -30)}T00:00:00Z"
    end_date = "#{Date.add(today, 1)}T00:00:00Z"

    query =
      URI.encode_query(%{
        "analytics-date-range" => "custom",
        "analytics-start-date" => start_date,
        "analytics-end-date" => end_date,
        "builds-date-range" => "custom",
        "builds-start-date" => start_date,
        "builds-end-date" => end_date
      })

    path = ~p"/#{organization.account.name}/#{project.name}" <> "?" <> query

    {:ok, live_view, _html} = live(conn, path)
    render_async(live_view, @render_async_timeout)

    assert has_element?(live_view, "#bazel-action-cache-hit-rate", "Cache hit rate")
    assert has_element?(live_view, "#bazel-average-build-time", "Average build time")
    assert has_element?(live_view, "#bazel-average-test-run-duration", "Avg. test run duration")
    assert has_element?(live_view, "[data-part='builds-card']", "Builds")
    assert has_element?(live_view, "#bazel-recent-builds-chart")
    assert has_element?(live_view, "#bazel-overview-average-build-time-chart")
    assert has_element?(live_view, "[data-part='average-build-time-card-section']", "Average build time")
    assert has_element?(live_view, "[data-part='tests-card']", "Tests")
    assert has_element?(live_view, "#bazel-recent-test-runs-chart")

    assert render(live_view) =~
             "/#{organization.account.name}/#{project.name}/tests/test-runs/#{test_run.id}"
  end

  test "renders completed invocations and correlated cache totals", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    finished_at = NaiveDateTime.truncate(NaiveDateTime.utc_now(), :second)
    Bazel.create_invocations([invocation_attributes(project, "invocation-1", "build", finished_at)])
    create_cache_event(project)

    params = %{
      "analytics-date-range" => "custom",
      "analytics-start-date" => "2000-01-01T00:00:00Z",
      "analytics-end-date" => "2100-01-01T00:00:00Z"
    }

    path = ~p"/#{organization.account.name}/#{project.name}/builds" <> "?" <> URI.encode_query(params)
    {:ok, live_view, _html} = live(conn, path)
    render_async(live_view, @render_async_timeout)

    assert has_element?(live_view, "#bazel-invocations")
    assert has_element?(live_view, "#bazel-builds-environment-dropdown")
    assert has_element?(live_view, "#bazel-total-invocations", "1")
    assert has_element?(live_view, "#bazel-success-rate", "100.0%")
    assert has_element?(live_view, "#bazel-invocations-table", "Succeeded")
    assert has_element?(live_view, "#bazel-invocations-table", "Invocation")
    assert has_element?(live_view, "#bazel-invocations-table", "bazel build //App:App")
    assert has_element?(live_view, "#bazel-invocations-table", "100.0%")
    assert has_element?(live_view, "#bazel-invocations-table", "Downloaded")
    assert has_element?(live_view, "#bazel-invocations-table", "Uploaded")
    assert has_element?(live_view, "#bazel-invocations-table", "6.1 KB")
    refute has_element?(live_view, "#bazel-invocations-filter-dropdown", "Command")
    assert has_element?(live_view, "[data-part='configuration-insights-card']", "Bazel version")
    assert has_element?(live_view, "#bazel-configuration-insights-chart")
    assert render(live_view) =~ "8.1.0"

    assert has_element?(live_view, ".tuist-widget-link[data-selected] #bazel-invocation-duration")

    assert has_element?(
             live_view,
             "#bazel-invocation-duration [data-part='legend'][data-color='secondary']"
           )

    live_view
    |> element("[phx-value-widget='total-builds']")
    |> render_click()

    assert has_element?(live_view, ".tuist-widget-link[data-selected] #bazel-total-invocations")
    assert has_element?(live_view, "#bazel-builds-analytics-chart")

    render_patch(
      live_view,
      ~p"/#{organization.account.name}/#{project.name}/builds?analytics-date-range=custom&analytics-start-date=2000-01-01T00%3A00%3A00Z&analytics-end-date=2100-01-01T00%3A00%3A00Z&invocations-sort-by=status&invocations-sort-order=asc"
    )

    assert has_element?(live_view, "#bazel-invocations-table", "Succeeded")
  end

  test "filters Bazel build analytics and the build list by environment", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    finished_at = NaiveDateTime.truncate(NaiveDateTime.utc_now(), :second)

    local_build =
      project
      |> invocation_attributes("local-build", "build", finished_at)
      |> Map.put(:target_patterns, ["//App:Local"])

    ci_build =
      project
      |> invocation_attributes("ci-build", "build", finished_at)
      |> Map.merge(%{is_ci: true, target_patterns: ["//App:CI"]})

    Bazel.create_invocations([local_build, ci_build])

    path =
      ~p"/#{organization.account.name}/#{project.name}/builds?analytics-environment=ci&analytics-date-range=custom&analytics-start-date=2000-01-01T00%3A00%3A00Z&analytics-end-date=2100-01-01T00%3A00%3A00Z"

    {:ok, live_view, _html} = live(conn, path)
    render_async(live_view, @render_async_timeout)

    assert has_element?(live_view, "#bazel-total-invocations", "1")
    assert has_element?(live_view, "#bazel-invocations-table", "//App:CI")
    refute has_element?(live_view, "#bazel-invocations-table", "//App:Local")
  end

  test "renders Bazel build runs at the shared build runs path", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    finished_at =
      NaiveDateTime.utc_now()
      |> NaiveDateTime.add(-31, :day)
      |> NaiveDateTime.truncate(:second)

    Bazel.create_invocations([invocation_attributes(project, "build-run", "build", finished_at)])

    {:ok, live_view, _html} =
      live(conn, ~p"/#{organization.account.name}/#{project.name}/builds/build-runs")

    assert has_element?(live_view, "[data-part='bazel-invocations-card']", "Build Runs")
    assert has_element?(live_view, "#bazel-invocations-table", "bazel build //App:App")
    refute has_element?(live_view, "[data-part='bazel-invocation-analytics-card']")
    assert has_element?(live_view, "#bazel-invocations-sort-by")

    assert has_element?(
             live_view,
             "#bazel-invocations-sort-by-label-portal",
             "Ran at"
           )
  end

  test "shows only build invocations on the Bazel builds page", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    finished_at = NaiveDateTime.truncate(NaiveDateTime.utc_now(), :second)

    Bazel.create_invocations([
      invocation_attributes(project, "build-invocation", "build", finished_at),
      invocation_attributes(project, "test-invocation", "test", finished_at),
      invocation_attributes(project, "run-invocation", "run", finished_at)
    ])

    params = %{
      "analytics-date-range" => "custom",
      "analytics-start-date" => "2000-01-01T00:00:00Z",
      "analytics-end-date" => "2100-01-01T00:00:00Z"
    }

    path = ~p"/#{organization.account.name}/#{project.name}/builds" <> "?" <> URI.encode_query(params)
    {:ok, live_view, _html} = live(conn, path)
    render_async(live_view, @render_async_timeout)

    assert has_element?(live_view, "#bazel-invocations", "Builds")
    assert has_element?(live_view, "#bazel-total-invocations", "1")
    assert has_element?(live_view, "#bazel-invocations-table", "bazel build //App:App")
    refute has_element?(live_view, "#bazel-invocations-table", "test")
    refute has_element?(live_view, "#bazel-invocations-table", "run")
    assert has_element?(live_view, "#bazel-invocations-table", "Invocation")
    refute has_element?(live_view, "#bazel-invocations-sort-by")
  end

  test "sorts the build table by the selected column", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    finished_at = NaiveDateTime.truncate(NaiveDateTime.utc_now(), :second)

    succeeded =
      project
      |> invocation_attributes("succeeded-build", "build", finished_at)
      |> Map.merge(%{target_patterns: ["//App:Succeeded"], duration_ms: 100})

    failed =
      project
      |> invocation_attributes("failed-build", "build", NaiveDateTime.add(finished_at, -1, :second))
      |> Map.merge(%{target_patterns: ["//App:Failed"], status: "failure", exit_code: 1, duration_ms: 200})

    Bazel.create_invocations([succeeded, failed])

    path =
      ~p"/#{organization.account.name}/#{project.name}/builds?analytics-date-range=custom&analytics-start-date=2000-01-01T00%3A00%3A00Z&analytics-end-date=2100-01-01T00%3A00%3A00Z&invocations-sort-by=status&invocations-sort-order=desc"

    {:ok, live_view, _html} = live(conn, path)

    assert has_element?(live_view, "#bazel-invocations-table tbody tr:first-child", "//App:Failed")

    render_patch(
      live_view,
      ~p"/#{organization.account.name}/#{project.name}/builds?analytics-date-range=custom&analytics-start-date=2000-01-01T00%3A00%3A00Z&analytics-end-date=2100-01-01T00%3A00%3A00Z&invocations-sort-by=duration&invocations-sort-order=asc"
    )

    assert has_element?(live_view, "#bazel-invocations-table tbody tr:first-child", "//App:Succeeded")
  end

  test "bounds the build table to the selected analytics period", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    finished_at = NaiveDateTime.truncate(NaiveDateTime.utc_now(), :second)
    Bazel.create_invocations([invocation_attributes(project, "outside-period", "build", finished_at)])

    path =
      ~p"/#{organization.account.name}/#{project.name}/builds?analytics-date-range=custom&analytics-start-date=2000-01-01T00%3A00%3A00Z&analytics-end-date=2001-01-01T00%3A00%3A00Z"

    {:ok, live_view, _html} = live(conn, path)
    render_async(live_view, @render_async_timeout)

    refute has_element?(live_view, "#bazel-invocations-table", "//App:App")

    assert has_element?(
             live_view,
             "[data-part='empty-bazel-invocations-card-section']",
             "No Bazel builds in the selected period."
           )

    refute has_element?(live_view, "[data-part='empty-bazel-invocations-card-section']", "Get started")
    assert has_element?(live_view, "[data-part='analytics-card-chart-section']", "No Bazel invocations in this period")
  end

  test "renders zero-valued invocation analytics when builds exist", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    finished_at = NaiveDateTime.truncate(NaiveDateTime.utc_now(), :second)
    Bazel.create_invocations([invocation_attributes(project, "successful-build", "build", finished_at)])

    path =
      ~p"/#{organization.account.name}/#{project.name}/builds?analytics-date-range=custom&analytics-start-date=2000-01-01T00%3A00%3A00Z&analytics-end-date=2100-01-01T00%3A00%3A00Z&analytics-selected-widget=failed-builds"

    {:ok, live_view, _html} = live(conn, path)
    render_async(live_view, @render_async_timeout)

    assert has_element?(live_view, "#bazel-builds-analytics-chart")
    refute has_element?(live_view, "[data-part='analytics-card-chart-section']", "No Bazel invocations in this period")
  end

  test "redirects the legacy invocation list to builds", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    conn = get(conn, ~p"/#{organization.account.name}/#{project.name}/invocations")

    assert redirected_to(conn, :moved_permanently) ==
             ~p"/#{organization.account.name}/#{project.name}/builds"
  end

  test "renders an invocation from the legacy detail route", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    finished_at = NaiveDateTime.truncate(NaiveDateTime.utc_now(), :second)
    Bazel.create_invocations([invocation_attributes(project, "legacy-invocation", "build", finished_at)])

    {:ok, live_view, _html} =
      live(conn, ~p"/#{organization.account.name}/#{project.name}/invocations/legacy-invocation")

    assert has_element?(live_view, "#bazel-invocation", "legacy-invocation")
  end

  test "renders a build invocation detail from the builds page", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    finished_at = NaiveDateTime.truncate(NaiveDateTime.utc_now(), :second)

    Bazel.create_invocations([
      invocation_attributes(project, "BUILD-INVOCATION", "build", finished_at)
    ])

    {:ok, invocation} = Bazel.get_invocation(project.id, "BUILD-INVOCATION")
    assert invocation.critical_path_duration_ms == 8_000

    assert invocation.critical_path_action_descriptions == [
             "action 'Compiling Sources/App/main.swift'",
             "action 'Linking //App:App'"
           ]

    ReapiCache.create_cache_events([
      cache_event_attributes(project, "BUILD-INVOCATION"),
      content_cache_event_attributes(project, "BUILD-INVOCATION")
    ])

    cache_timeline =
      ReapiCache.invocation_cache_timeline(project.id, "BUILD-INVOCATION", limit: 1)

    assert length(cache_timeline.events) == 1
    assert cache_timeline.truncated?

    {:ok, live_view, _html} =
      live(conn, ~p"/#{organization.account.name}/#{project.name}/builds/invocations/BUILD-INVOCATION")

    assert has_element?(live_view, "#bazel-invocation", "build")
    assert has_element?(live_view, "[data-part='build-details']", "Build Details")
    assert has_element?(live_view, "[data-part='header'] [data-part='label']", "//App:App")
    assert has_element?(live_view, "[data-part='build-details-section']", "Passed")
    assert has_element?(live_view, "[data-part='build-details-section']", "Built by")
    assert has_element?(live_view, "[data-part='build-details-section']", "Build duration")
    assert has_element?(live_view, "[data-part='build-details-section']", "Built at")
    assert has_element?(live_view, "[data-part='custom-metadata-section']", "Custom metadata")
    assert has_element?(live_view, "#custom-metadata-table", "environment")
    assert has_element?(live_view, "#custom-metadata-table", "local")
    assert has_element?(live_view, "#custom-metadata-table", "runner")
    assert has_element?(live_view, "#custom-metadata-table", "linux-arm64")
    assert has_element?(live_view, "[data-part='build-details-section']", "Repository")
    assert has_element?(live_view, "[data-part='build-details-section']", "main")
    assert has_element?(live_view, "[data-part='build-details-section']", "1d7b1f4f6053")
    assert has_element?(live_view, "[data-part='tabs']", "Overview")
    assert has_element?(live_view, "[data-part='tabs']", "Bazel Cache")
    refute has_element?(live_view, "[data-part='tabs']", "Command")
    refute has_element?(live_view, "[data-part='tabs']", "Logs")
    refute has_element?(live_view, "#bazel-invocation", "Timeline")
    refute has_element?(live_view, "#bazel-invocation", "Critical path")
    refute has_element?(live_view, "[data-part='actions']", "Download logs")
    assert has_element?(live_view, "#bazel-invocation-command", "bazel build //App:App")
    refute has_element?(live_view, "#bazel-command-configuration")
    assert has_element?(live_view, "[data-part='back-button']", "Build Runs")

    render_patch(
      live_view,
      ~p"/#{organization.account.name}/#{project.name}/builds/invocations/BUILD-INVOCATION?tab=cache"
    )

    assert has_element?(live_view, "#bazel-invocation", "Cache Summary")
    assert has_element?(live_view, "#bazel-invocation-cache-action-hits", "1")
    assert has_element?(live_view, "#bazel-invocation-cache-action-misses", "0")
    assert has_element?(live_view, "#bazel-invocation-cache-hit-rate", "100.0%")
    # The fixture records a 2048-byte action-cache hit and a 4096-byte CAS hit.
    # Only the latter is a build output, so the tile reports 4.1 KB rather than
    # the 6.1 KB blended total, which counted ActionResult metadata as content.
    assert has_element?(live_view, "#bazel-invocation-cache-downloads", "4.1 KB")
    assert has_element?(live_view, "#bazel-invocation-cache-uploads", "0 B")
    assert has_element?(live_view, "[data-part='cache-views']", "Cacheable Actions")
    assert has_element?(live_view, "[data-part='cache-views']", "Content Objects")
    assert has_element?(live_view, "#bazel-invocation-cache-actions-breakdown")
    assert has_element?(live_view, "#bazel-invocation-cache-read-latency", "10ms")
    assert has_element?(live_view, "#bazel-invocation-cache-write-latency", "No data")
    assert has_element?(live_view, "#bazel-invocation-cache-events-table thead th:first-child", "Action")
    assert has_element?(live_view, "#bazel-invocation-cache-events-table", "SwiftCompile")
    assert has_element?(live_view, "#bazel-invocation-cache-events-table", "Remote")
    refute has_element?(live_view, "#bazel-invocation-cache-events-table", "cas-digest-1…")
    assert has_element?(live_view, "#bazel-invocation-cache-filter-dropdown")
    assert has_element?(live_view, "#bazel-invocation-cache-search")

    live_view
    |> element("#bazel-invocation-cache-search-form")
    |> render_change(%{"search" => "swiftcompile"})

    assert has_element?(live_view, "#bazel-invocation-cache-events-table", "SwiftCompile")

    live_view
    |> element("#bazel-invocation-cache-search-form")
    |> render_change(%{"search" => ""})

    render_patch(
      live_view,
      ~p"/#{organization.account.name}/#{project.name}/builds/invocations/BUILD-INVOCATION?tab=cache&cache-sort-by=outcome&cache-sort-order=asc"
    )

    assert has_element?(live_view, "#bazel-invocation-cache-events-table", "SwiftCompile")

    render_patch(
      live_view,
      ~p"/#{organization.account.name}/#{project.name}/builds/invocations/BUILD-INVOCATION?tab=cache&cache-view=content-objects"
    )

    assert has_element?(live_view, "#bazel-invocation-cache-content-breakdown")
    assert has_element?(live_view, "#bazel-invocation-cache-download-throughput", "2.3 Mbps")
    assert has_element?(live_view, "#bazel-invocation-cache-upload-throughput", "No data")
    assert has_element?(live_view, "#bazel-invocation-cache-events-table thead th:first-child", "Key")
    assert has_element?(live_view, "#bazel-invocation-cache-events-table", "Download")
    assert has_element?(live_view, "#bazel-invocation-cache-events-table", "cas-digest-1…")
    refute has_element?(live_view, "#bazel-invocation-cache-events-table", "SwiftCompile")

    render_click(live_view, "add_filter", %{"value" => "outcome"})

    assert has_element?(live_view, "#outcome", "Status")

    render_click(live_view, "update_filter", %{
      "type" => "change_value",
      "payload_filter_id" => "outcome",
      "value" => "miss"
    })

    assert has_element?(live_view, "#bazel-invocation-cache-events-table", "No matching cache requests")

    live_view
    |> element("#bazel-invocation-cache-search-form")
    |> render_change(%{"search" => "no-match"})

    assert has_element?(live_view, "#bazel-invocation-cache-events-table", "No matching cache requests")
  end

  test "cache actions prefer profile descriptions while retaining legacy mnemonic search", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    finished_at = NaiveDateTime.truncate(NaiveDateTime.utc_now(), :second)
    Bazel.create_invocations([invocation_attributes(project, "NAMED-CACHE", "build", finished_at)])
    event = project |> cache_event_attributes("NAMED-CACHE") |> Map.put(:output_path, "bazel-out/bin/App/main.o")
    ReapiCache.create_cache_events([event])

    :ok =
      Profile.ingest(
        project,
        "NAMED-CACHE",
        :zlib.gzip(
          JSON.encode!(%{
            otherData: %{build_id: "NAMED-CACHE"},
            traceEvents: [
              %{
                ph: "X",
                name: "Compile Sources/App.swift",
                ts: 0,
                dur: 1000,
                args: %{out: "bazel-out/bin/App/main.o", target: "//App:App", mnemonic: "SwiftCompile"}
              }
            ]
          })
        )
      )

    {:ok, view, _} =
      live(
        conn,
        ~p"/#{organization.account.name}/#{project.name}/builds/invocations/NAMED-CACHE?tab=cache&cache-sort-by=action&cache-sort-order=asc"
      )

    assert has_element?(view, "#bazel-invocation-cache-events-table", "Compile Sources/App.swift")
    refute has_element?(view, "#bazel-invocation-cache-events-table a[href*='/blob/']")

    for search <- ["Sources/App.swift", "SwiftCompile"] do
      view |> element("#bazel-invocation-cache-search-form") |> render_change(%{"search" => search})
      assert has_element?(view, "#bazel-invocation-cache-events-table", "Compile Sources/App.swift")
    end

    view |> element("#bazel-invocation-cache-search-form") |> render_change(%{"search" => "no-match"})
    assert has_element?(view, "#bazel-invocation-cache-events-table", "No matching cache requests")
  end

  test "uses the standard empty state when an invocation has no cache requests", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    finished_at = NaiveDateTime.truncate(NaiveDateTime.utc_now(), :second)

    Bazel.create_invocations([
      invocation_attributes(project, "NO-CACHE-INVOCATION", "build", finished_at)
    ])

    {:ok, live_view, _html} =
      live(
        conn,
        ~p"/#{organization.account.name}/#{project.name}/builds/invocations/NO-CACHE-INVOCATION?tab=cache"
      )

    assert has_element?(
             live_view,
             "[data-part='empty-cache-requests-card-section'][data-empty]",
             "This invocation did not use a remote cache."
           )

    refute has_element?(live_view, "#bazel-invocation-cache-search")
    refute has_element?(live_view, "#bazel-invocation-cache-filter-dropdown")
  end

  test "paginates invocation cache requests", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    finished_at = NaiveDateTime.truncate(NaiveDateTime.utc_now(), :second)

    Bazel.create_invocations([
      invocation_attributes(project, "LARGE-CACHE-INVOCATION", "build", finished_at)
    ])

    ReapiCache.create_cache_events(
      Enum.map(1..501, fn index ->
        project
        |> cache_event_attributes("LARGE-CACHE-INVOCATION")
        |> Map.put(:action_digest, "action-#{index}")
      end)
    )

    {:ok, live_view, _html} =
      live(
        conn,
        ~p"/#{organization.account.name}/#{project.name}/builds/invocations/LARGE-CACHE-INVOCATION?tab=cache"
      )

    assert has_element?(live_view, "#bazel-invocation-cache-events-table")
    assert has_element?(live_view, ".noora-pagination-group")
  end

  test "bounds invocation cache requests to their ingest window", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    finished_at = NaiveDateTime.truncate(NaiveDateTime.utc_now(), :second)

    Bazel.create_invocations([
      invocation_attributes(project, "BOUNDED-CACHE-INVOCATION", "build", finished_at)
    ])

    old_inserted_at = NaiveDateTime.add(finished_at, -2, :day)

    event =
      project
      |> cache_event_attributes("BOUNDED-CACHE-INVOCATION")
      |> Map.merge(%{
        id: UUIDv7.generate(),
        action_mnemonic: "OldAction",
        inserted_at: old_inserted_at,
        observed_at: %{DateTime.from_naive!(old_inserted_at, "Etc/UTC") | microsecond: {0, 6}}
      })

    IngestRepo.insert_all(CacheEvent, [event])

    {:ok, live_view, _html} =
      live(
        conn,
        ~p"/#{organization.account.name}/#{project.name}/builds/invocations/BOUNDED-CACHE-INVOCATION?tab=cache"
      )

    assert has_element?(live_view, "[data-part='empty-cache-requests-card-section']")
    refute has_element?(live_view, "#bazel-invocation", "OldAction")
  end

  test "uses the same bounded ingest window for invocation cache summaries and requests", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    finished_at = NaiveDateTime.truncate(NaiveDateTime.utc_now(), :second)

    Bazel.create_invocations([
      invocation_attributes(project, "DELAYED-CACHE-INVOCATION", "build", finished_at)
    ])

    delayed_inserted_at = NaiveDateTime.add(finished_at, 1, :hour)

    event =
      project
      |> cache_event_attributes("DELAYED-CACHE-INVOCATION")
      |> Map.merge(%{
        id: UUIDv7.generate(),
        action_mnemonic: "DelayedAction",
        inserted_at: delayed_inserted_at,
        observed_at: %{DateTime.from_naive!(delayed_inserted_at, "Etc/UTC") | microsecond: {0, 6}}
      })

    IngestRepo.insert_all(CacheEvent, [event])

    {:ok, live_view, _html} =
      live(
        conn,
        ~p"/#{organization.account.name}/#{project.name}/builds/invocations/DELAYED-CACHE-INVOCATION?tab=cache"
      )

    assert has_element?(live_view, "#bazel-invocation-cache-events-table", "DelayedAction")
  end

  test "renders Bazel cache analytics and recent invocations", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    finished_at = NaiveDateTime.truncate(NaiveDateTime.utc_now(), :second)

    Bazel.create_invocations([
      invocation_attributes(project, "cache-invocation", "build", finished_at)
    ])

    ReapiCache.create_cache_events([
      cache_event_attributes(project, "cache-invocation")
    ])

    params = %{
      "analytics-date-range" => "custom",
      "analytics-start-date" => "2000-01-01T00:00:00Z",
      "analytics-end-date" => "2100-01-01T00:00:00Z"
    }

    path = ~p"/#{organization.account.name}/#{project.name}/bazel-cache" <> "?" <> URI.encode_query(params)
    {:ok, live_view, _html} = live(conn, path)
    render_async(live_view, @render_async_timeout)

    assert has_element?(
             live_view,
             "a[data-part='item'][href='/#{organization.account.name}/#{project.name}/bazel-cache']",
             "Bazel Cache"
           )

    assert has_element?(live_view, "#bazel-cache")
    assert has_element?(live_view, "#bazel-cache-hit-rate", "100.0%")
    assert has_element?(live_view, "#bazel-cache-invocations-table", "build")
    assert has_element?(live_view, "#bazel-cache-invocations-table", "//App:App")
    assert has_element?(live_view, "[data-part='bazel-cache-invocations-card']", "Recent Invocations")
    assert has_element?(live_view, "#bazel-cache-invocations-table", "Ran by")
    assert has_element?(live_view, "#bazel-cache-invocations-table", "Ran at")
    assert has_element?(live_view, "#bazel-cache-invocations-hit-rate-chart")
    refute has_element?(live_view, "[data-part='bazel-cache-activity-card']")
    refute has_element?(live_view, "#bazel-cache-events-table")

    live_view
    |> element("[phx-value-widget='cache_transfer']")
    |> render_click()

    assert has_element?(live_view, ".tuist-widget-link[data-selected] #bazel-cache-transfer")
    assert has_element?(live_view, "#bazel-cache-analytics-chart")
  end

  test "renders filtered build empty states without onboarding copy", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    finished_at = NaiveDateTime.truncate(NaiveDateTime.utc_now(), :second)
    Bazel.create_invocations([invocation_attributes(project, "filtered-build", "build", finished_at)])
    ReapiCache.create_cache_events([cache_event_attributes(project, "filtered-build")])

    date_params = %{
      "analytics-date-range" => "custom",
      "analytics-start-date" => "2000-01-01T00:00:00Z",
      "analytics-end-date" => "2100-01-01T00:00:00Z"
    }

    builds_path = ~p"/#{organization.account.name}/#{project.name}/builds" <> "?" <> URI.encode_query(date_params)
    {:ok, builds_live, _html} = live(conn, builds_path)
    render_click(builds_live, "add_filter", %{"value" => "status"})

    render_click(builds_live, "update_filter", %{
      "type" => "change_value",
      "payload_filter_id" => "status",
      "value" => "failure"
    })

    assert has_element?(
             builds_live,
             "[data-part='empty-bazel-invocations-card-section']",
             "No Bazel builds match the current filters."
           )

    refute has_element?(builds_live, "[data-part='empty-bazel-invocations-card-section']", "Get started")
  end

  test "falls back to average for an invalid cache percentile", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    ReapiCache.create_cache_events([cache_event_attributes(project, "cache-percentile")])

    path =
      ~p"/#{organization.account.name}/#{project.name}/bazel-cache?analytics-date-range=custom&analytics-start-date=2000-01-01T00%3A00%3A00Z&analytics-end-date=2100-01-01T00%3A00%3A00Z&hit-rate-type=untrusted-value"

    {:ok, live_view, _html} = live(conn, path)
    render_async(live_view, @render_async_timeout)

    assert has_element?(live_view, "#bazel-cache-hit-rate", "Avg. cache hit rate")
    assert has_element?(live_view, "#bazel-cache-hit-rate", "100.0%")
  end

  test "renders a zero-percent cache hit-rate series when lookups exist", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    miss = project |> cache_event_attributes("all-misses") |> Map.put(:outcome, "miss")
    ReapiCache.create_cache_events([miss])

    path =
      ~p"/#{organization.account.name}/#{project.name}/bazel-cache?analytics-date-range=custom&analytics-start-date=2000-01-01T00%3A00%3A00Z&analytics-end-date=2100-01-01T00%3A00%3A00Z"

    {:ok, live_view, _html} = live(conn, path)
    render_async(live_view, @render_async_timeout)

    assert has_element?(live_view, "#bazel-cache-hit-rate", "0.0%")
    assert has_element?(live_view, "#bazel-cache-analytics-chart")
    refute has_element?(live_view, "[data-part='analytics-card-chart-section']", "No cache observations yet")
  end

  test "calculates remote-cache transfer, latency, and throughput from Kura observations", %{
    project: project
  } do
    ReapiCache.create_cache_events([
      cache_event_attributes(project, "cache-metrics"),
      project
      |> cache_event_attributes("cache-metrics")
      |> Map.merge(%{outcome: "miss", size: 0, duration_ms: 5}),
      project
      |> cache_event_attributes("cache-metrics")
      |> Map.merge(%{outcome: "write", size: 1024, duration_ms: 20}),
      content_cache_event_attributes(project, "cache-metrics")
    ])

    summary = ReapiCache.summary(project.id)

    assert summary.transfer_bytes == 7168
    assert_in_delta summary.read_latency_ms, 29 / 3, 0.001
    assert summary.write_latency_ms == 20.0
    assert summary.latency_ms == 12.25
    assert summary.download_throughput_bytes_per_second == 256_000.0
    assert summary.upload_throughput_bytes_per_second == 51_200.0
    assert_in_delta summary.throughput_bytes_per_second, 162_909.09, 0.01

    analytics = ReapiCache.analytics(project.id)
    bucket_index = Enum.find_index(analytics.observation_values, &(&1 > 0))

    assert_in_delta Enum.at(analytics.throughput_values, bucket_index), 162_909.09, 0.01
    assert_in_delta Enum.at(analytics.read_latency_values, bucket_index), 29 / 3, 0.001
    assert Enum.at(analytics.write_latency_values, bucket_index) == 20.0
    assert Enum.at(analytics.latency_values, bucket_index) == 12.25
    assert ReapiCache.observations_present?(project.id)
  end

  test "renders period-scoped cache empty states without onboarding copy", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    ReapiCache.create_cache_events([cache_event_attributes(project, "outside-cache-period")])

    path =
      ~p"/#{organization.account.name}/#{project.name}/bazel-cache?analytics-date-range=custom&analytics-start-date=2000-01-01T00%3A00%3A00Z&analytics-end-date=2001-01-01T00%3A00%3A00Z"

    {:ok, live_view, _html} = live(conn, path)
    render_async(live_view, @render_async_timeout)

    assert has_element?(
             live_view,
             "[data-part='analytics-card-chart-section']",
             "No cache observations in the selected period"
           )

    refute has_element?(live_view, "#bazel-cache", "Get started")
  end

  test "preserves observation-time analytics for delayed cache events", %{project: project} do
    observed_at = ~U[2026-09-01 12:00:00.000000Z]

    event =
      project
      |> cache_event_attributes("delayed-cache-event")
      |> Map.merge(%{
        id: UUIDv7.generate(),
        observed_at: observed_at,
        inserted_at: ~N[2026-09-02 12:00:00]
      })

    IngestRepo.insert_all(CacheEvent, [event])

    summary =
      ReapiCache.summary(project.id,
        start_datetime: ~U[2026-09-01 00:00:00Z],
        end_datetime: ~U[2026-09-02 00:00:00Z]
      )

    assert summary.hits == 1
  end

  test "renders an empty invocation state", %{conn: conn, organization: organization, project: project} do
    {:ok, live_view, _html} = live(conn, ~p"/#{organization.account.name}/#{project.name}/builds")
    render_async(live_view, @render_async_timeout)

    assert has_element?(live_view, "[data-part=empty-bazel-invocations-card-section]")
  end

  test "returns zero duration aggregates for an empty period", %{project: project} do
    summary =
      Bazel.summary(project.id,
        start_datetime: ~U[2000-01-01 00:00:00Z],
        end_datetime: ~U[2001-01-01 00:00:00Z]
      )

    assert summary.average_duration_ms == 0
    assert summary.median_duration_ms == 0
    assert summary.p90_duration_ms == 0
    assert summary.p99_duration_ms == 0
  end

  test "renders invocation logs from a Bazel test run", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    {:ok, test_run} =
      RunsFixtures.test_fixture(
        project_id: project.id,
        account_id: project.account_id,
        build_system: "bazel",
        bazel_invocation_id: "invocation-1",
        scheme: "//App:App",
        ran_at: NaiveDateTime.utc_now() |> NaiveDateTime.add(-1, :second) |> NaiveDateTime.truncate(:second)
      )

    Bazel.create_invocation_logs([
      %{
        id: UUIDv7.generate(),
        invocation_id: "invocation-1",
        sequence_number: 10,
        stream: "stdout",
        message: "Bazel test output",
        project_id: project.id,
        observed_at: ~N[2026-09-04 12:00:00]
      }
    ])

    finished_at = ~N[2026-09-04 12:00:01]
    Bazel.create_invocations([invocation_attributes(project, "invocation-1", "test", finished_at)])

    {:ok, test_runs_live_view, _html} =
      live(conn, ~p"/#{organization.account.name}/#{project.name}/tests/test-runs")

    assert has_element?(test_runs_live_view, "#test-runs-table", "Invocation")
    assert has_element?(test_runs_live_view, "#test-runs-table", "bazel test //App:App")

    {:ok, live_view, _html} =
      live(
        conn,
        ~p"/#{organization.account.name}/#{project.name}/tests/test-runs/#{test_run.id}?tab=logs"
      )

    assert has_element?(live_view, "[data-part=bazel-invocation-logs]", "Bazel test output")
    assert has_element?(live_view, "a", "Logs")

    assert has_element?(
             live_view,
             "a[href='/#{organization.account.name}/#{project.name}/builds/invocations/invocation-1']",
             "Build: bazel test //App:App"
           )

    refute has_element?(live_view, "[data-part=metadata]", "Mac device")
    refute has_element?(live_view, "[data-part=metadata]", "macOS version")
  end

  defp invocation_attributes(project, invocation_id, command, finished_at) do
    %{
      invocation_id: invocation_id,
      command: command,
      target_patterns: ["//App:App"],
      bazel_version: "8.1.0",
      git_branch: "main",
      git_commit_sha: "1d7b1f4f6053e2ebc5363f531f6c9f04ab860e6f",
      custom_values: %{"environment" => "local", "runner" => "linux-arm64"},
      cpu_time_ms: 15_503,
      actions_created: 481,
      actions_executed: 89,
      targets_configured: 3_964,
      packages_loaded: 160,
      build_timeline_duration_ms: 8_000,
      build_timeline_lanes: ["Critical path", "Main thread"],
      build_timeline_span_lanes: [0, 1],
      build_timeline_span_start_ms: [0, 1_000],
      build_timeline_span_durations_ms: [6_000, 2_000],
      build_timeline_span_categories: ["critical_path", "execution"],
      build_timeline_span_descriptions: ["action 'Compiling Sources/App/main.swift'", "Action cache check"],
      status: "success",
      exit_code: 0,
      started_at: NaiveDateTime.add(finished_at, -15, :second),
      finished_at: finished_at,
      duration_ms: 15_000,
      critical_path_duration_ms: 8_000,
      critical_path_action_descriptions: [
        "action 'Compiling Sources/App/main.swift'",
        "action 'Linking //App:App'"
      ],
      critical_path_action_durations_ms: [6_000, 2_000],
      project_id: project.id,
      account_handle: project.account.name,
      project_handle: project.name,
      cache_endpoint: "cache.tuist.dev"
    }
  end

  defp create_cache_event(project) do
    ReapiCache.create_cache_events([
      cache_event_attributes(project, "invocation-1"),
      content_cache_event_attributes(project, "invocation-1")
    ])
  end

  defp cache_event_attributes(project, invocation_id) do
    %{
      client_kind: "bazel",
      operation: "action_cache",
      outcome: "hit",
      action_digest: "action-hit",
      size: 2048,
      duration_ms: 10,
      invocation_id: invocation_id,
      action_mnemonic: "SwiftCompile",
      target_label: "//App:App",
      configuration_id: "config-1",
      project_id: project.id,
      account_handle: project.account.name,
      project_handle: project.name,
      cache_endpoint: "cache.tuist.dev"
    }
  end

  defp content_cache_event_attributes(project, invocation_id) do
    %{
      client_kind: "bazel",
      operation: "cas",
      outcome: "hit",
      action_digest: "cas-digest-1234567890",
      size: 4_096,
      duration_ms: 14,
      invocation_id: invocation_id,
      action_mnemonic: "",
      target_label: "",
      configuration_id: "",
      project_id: project.id,
      account_handle: project.account.name,
      project_handle: project.name,
      cache_endpoint: "cache.tuist.dev"
    }
  end

  defp remote_action_titles(view) do
    html = view |> element("#remote-actions-table tbody") |> render()
    titles = for [_, label] <- Regex.scan(~r/data-part="label">\s*([^<]+?)\s*</, html), do: label
    Enum.filter(titles, &String.ends_with?(&1, " App"))
  end
end
