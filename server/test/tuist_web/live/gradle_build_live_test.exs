defmodule TuistWeb.GradleBuildLiveTest do
  use TuistTestSupport.Cases.ConnCase, async: false
  use TuistTestSupport.Cases.LiveCase
  use TuistTestSupport.Cases.StubCase, dashboard_project: true
  use Mimic

  import Phoenix.LiveViewTest

  alias Tuist.Gradle
  alias TuistTestSupport.Fixtures.GradleFixtures

  @now NaiveDateTime.truncate(NaiveDateTime.utc_now(), :second)

  setup %{project: project, conn: conn} do
    project =
      project
      |> Ecto.Changeset.change(build_system: :gradle)
      |> Tuist.Repo.update!()

    conn = Plug.Conn.assign(conn, :selected_project, project)
    %{project: project, conn: conn}
  end

  test "legacy task durations without timestamps do not expose an empty timeline", %{
    conn: conn,
    project: project,
    organization: organization
  } do
    id =
      GradleFixtures.build_fixture(
        project_id: project.id,
        tasks: [
          %{task_path: ":compile", outcome: "executed", duration_ms: 100, started_at: nil}
        ]
      )

    path = "/#{organization.account.name}/#{project.name}/builds/build-runs/#{id}"
    {:ok, lv, _} = live(conn, path <> "?tab=timeline")
    render_async(lv, 5_000)
    refute has_element?(lv, "a", "Timeline")
    refute has_element?(lv, "#build-timeline")
    assert has_element?(lv, "a[data-selected]", "Overview")
    render_patch(lv, path <> "?tab=machine-metrics")
    refute has_element?(lv, "#build-timeline")
    assert has_element?(lv, "a[data-selected]", "Overview")
  end

  test "legacy reports with timed operations keep their timeline without an internal clock banner", %{
    conn: conn,
    project: project,
    organization: organization
  } do
    id =
      GradleFixtures.build_fixture(
        project_id: project.id,
        started_at: nil,
        tasks: [
          %{task_path: ":compile", outcome: "executed", duration_ms: 100, started_at: ~U[2026-09-09 10:00:01Z]}
        ]
      )

    path = "/#{organization.account.name}/#{project.name}/builds/build-runs/#{id}"
    {:ok, lv, _} = live(conn, path <> "?tab=timeline")
    render_async(lv, 5_000)
    assert has_element?(lv, "#build-timeline[data-source=gradle]")
    refute has_element?(lv, "[data-part=timeline-coverage]")
    refute render(lv) =~ "no build start timestamp"

    {:ok, build} = Gradle.get_build(id)
    timeline = Gradle.Timeline.load(build)
    assert timeline.time_origin == "first_recorded_timestamp"
    assert [%{start_ms: start_ms, duration_ms: 100}] = timeline.events
    assert start_ms == 0
  end

  test "timeline loads lazily and reloads metadata after leaving the tab", %{
    conn: conn,
    project: project,
    organization: organization
  } do
    id =
      GradleFixtures.build_fixture(
        project_id: project.id,
        started_at: ~U[2026-09-09 10:00:00Z],
        tasks: [%{task_path: ":app:compile", outcome: "executed", duration_ms: 100, started_at: ~U[2026-09-09 10:00:01Z]}]
      )

    path = "/#{organization.account.name}/#{project.name}/builds/build-runs/#{id}"
    {:ok, lv, _} = live(conn, path)
    refute has_element?(lv, "#build-timeline")
    tabs = lv |> render() |> Floki.parse_document!() |> Floki.find("a[href^='?tab=']") |> Enum.map(&Floki.text/1)
    assert Enum.take(tabs, 2) == ["Overview", "Timeline"]
    refute "Machine Metrics" in tabs
    render_patch(lv, path <> "?tab=machine-metrics")
    render_async(lv, 5_000)
    assert has_element?(lv, "#build-timeline")
    assert has_element?(lv, "#build-timeline[data-source=gradle]")
    assert has_element?(lv, "#build-timeline[data-url='#{path}/timeline.json']")
    assert has_element?(lv, "[data-part=legend] button[data-kind=setup]", "Configuration")
    assert has_element?(lv, "[data-part=legend] button[data-kind=transform]", "Artifact transforms")
    assert has_element?(lv, "[data-part=legend] button[data-kind=package]", "Packaging")
    assert has_element?(lv, "[data-part=legend] button[data-kind=test]", "Testing")
    refute has_element?(lv, "[data-part=legend] button[data-kind=fetch]")
    [version] = lv |> render() |> Floki.parse_document!() |> Floki.attribute("#build-timeline", "data-version")
    render_hook(lv, "load-timeline", %{version: String.to_integer(version)})
    assert has_element?(lv, "#build-timeline")
    render_patch(lv, path <> "?tab=overview")
    render_patch(lv, path <> "?tab=timeline")
    render_async(lv, 5_000)
    [reopened] = lv |> render() |> Floki.parse_document!() |> Floki.attribute("#build-timeline", "data-version")
    assert String.to_integer(reopened) > String.to_integer(version)
    render_hook(lv, "load-timeline", %{version: String.to_integer(reopened)})
    assert has_element?(lv, "#build-timeline")
  end

  test "list_tasks with like filter works at the data layer", %{project: project} do
    build_id =
      GradleFixtures.build_fixture(
        project_id: project.id,
        inserted_at: @now,
        tasks: [
          %{task_path: ":app:compileKotlin", outcome: "executed", cacheable: true, duration_ms: 1000},
          %{task_path: ":app:compileJava", outcome: "executed", cacheable: true, duration_ms: 2000},
          %{task_path: ":lib:test", outcome: "executed", cacheable: false, duration_ms: 500}
        ]
      )

    # No filter — all 3 tasks
    {tasks, _meta} =
      Gradle.list_tasks(build_id, %{
        filters: [],
        page: 1,
        page_size: 25,
        order_by: [:started_at],
        order_directions: [:asc]
      })

    assert length(tasks) == 3

    # Filter with :like — should match 2
    {tasks, _meta} =
      Gradle.list_tasks(build_id, %{
        filters: [%{field: :task_path, op: :like, value: "compile"}],
        page: 1,
        page_size: 25,
        order_by: [:started_at],
        order_directions: [:asc]
      })

    assert length(tasks) == 2
    assert Enum.all?(tasks, fn t -> String.contains?(t.task_path, "compile") end)
  end

  test "lists at most 100 configuration operations", %{project: project} do
    build_id =
      GradleFixtures.build_fixture(
        project_id: project.id,
        inserted_at: @now,
        configuration_operations:
          Enum.map(1..101, fn duration_ms ->
            %{
              phase: "project",
              build_path: ":",
              project_path: ":app",
              duration_ms: duration_ms,
              started_at: @now
            }
          end)
      )

    operations = Gradle.list_configuration_operations(build_id)

    assert length(operations) == 100
    assert Enum.map(operations, & &1.duration_ms) == Enum.to_list(101..2//-1)
  end

  test "shows build details", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    build_id =
      GradleFixtures.build_fixture(
        project_id: project.id,
        inserted_at: @now,
        status: "success",
        root_project_name: "my-android-app",
        custom_tags: ["nightly"],
        custom_values: %{"team" => "android"},
        tasks: [
          %{task_path: ":app:compileKotlin", outcome: "local_hit", cacheable: true, duration_ms: 1000},
          %{task_path: ":app:assembleDebug", outcome: "executed", cacheable: true, duration_ms: 2000}
        ]
      )

    {:ok, lv, _html} =
      live(conn, ~p"/#{organization.account.name}/#{project.name}/builds/build-runs/#{build_id}")

    assert has_element?(lv, "h1", "my-android-app")
    assert has_element?(lv, "span", "nightly")
    assert has_element?(lv, "[data-part='build-details']", "Build Details")
    assert has_element?(lv, "[data-part='build-details-section']", "Passed")
    assert has_element?(lv, "[data-part='build-details-section']", "Built by")
    assert has_element?(lv, "[data-part='build-details-section']", "Build duration")
    assert has_element?(lv, "[data-part='build-details-section']", "Built at")
    assert has_element?(lv, "td", "team")
    assert has_element?(lv, "td", "android")
    assert has_element?(lv, "td", ":app:compileKotlin")
    assert has_element?(lv, "td", ":app:assembleDebug")
  end

  test "search filters tasks by task path via URL params", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    build_id =
      GradleFixtures.build_fixture(
        project_id: project.id,
        inserted_at: @now,
        tasks: [
          %{task_path: ":app:compileKotlin", outcome: "executed", cacheable: true, duration_ms: 1000},
          %{task_path: ":app:compileJava", outcome: "executed", cacheable: true, duration_ms: 2000},
          %{task_path: ":lib:test", outcome: "executed", cacheable: false, duration_ms: 500}
        ]
      )

    # Visit with search filter in URL
    {:ok, _lv, html} =
      live(
        conn,
        ~p"/#{organization.account.name}/#{project.name}/builds/build-runs/#{build_id}?tasks-filter=compileKotlin"
      )

    assert html =~ ":app:compileKotlin"
    refute html =~ ":app:compileJava"
  end

  test "search partial match filters tasks via URL params", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    build_id =
      GradleFixtures.build_fixture(
        project_id: project.id,
        inserted_at: @now,
        tasks: [
          %{task_path: ":app:compileKotlin", outcome: "executed", cacheable: true, duration_ms: 1000},
          %{task_path: ":app:compileJava", outcome: "executed", cacheable: true, duration_ms: 2000},
          %{task_path: ":lib:test", outcome: "executed", cacheable: false, duration_ms: 500}
        ]
      )

    # Visit with partial search filter — should match both compile tasks
    {:ok, _lv, html} =
      live(
        conn,
        ~p"/#{organization.account.name}/#{project.name}/builds/build-runs/#{build_id}?tasks-filter=compile"
      )

    assert html =~ ":app:compileKotlin"
    assert html =~ ":app:compileJava"
    refute html =~ ":lib:test"
  end

  test "search with colons in filter works", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    build_id =
      GradleFixtures.build_fixture(
        project_id: project.id,
        inserted_at: @now,
        tasks: [
          %{task_path: ":app:compileKotlin", outcome: "executed", cacheable: true, duration_ms: 1000},
          %{task_path: ":lib:test", outcome: "executed", cacheable: false, duration_ms: 500}
        ]
      )

    {:ok, _lv, html} =
      live(
        conn,
        ~p"/#{organization.account.name}/#{project.name}/builds/build-runs/#{build_id}?tasks-filter=:app:"
      )

    assert html =~ ":app:compileKotlin"
    refute html =~ ":lib:test"
  end

  test "gradle cache tab excludes up_to_date tasks", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    build_id =
      GradleFixtures.build_fixture(
        project_id: project.id,
        inserted_at: @now,
        tasks: [
          %{task_path: ":app:compileKotlin", outcome: "executed", cacheable: true, duration_ms: 1000},
          %{task_path: ":app:compileJava", outcome: "up_to_date", cacheable: true, duration_ms: 500},
          %{task_path: ":app:assembleDebug", outcome: "local_hit", cacheable: true, duration_ms: 200}
        ]
      )

    {:ok, _lv, html} =
      live(
        conn,
        ~p"/#{organization.account.name}/#{project.name}/builds/build-runs/#{build_id}?tab=gradle-cache"
      )

    assert html =~ ":app:compileKotlin"
    assert html =~ ":app:assembleDebug"
    refute html =~ ":app:compileJava"
    document = Floki.parse_fragment!(html)
    assert document |> Floki.find("#widget-download-throughput") |> Floki.text() =~ "No data"
    assert document |> Floki.find("#widget-upload-throughput") |> Floki.text() =~ "No data"

    refute html =~ ":lib:test"
  end

  test "cache throughput uses matching transfer bytes and timings rather than task duration", context do
    %{conn: conn, organization: organization, project: project} = context

    tasks =
      [
        %{outcome: "remote_hit", cache_artifact_size: 1_000_000, execution: %{remote_cache_download_duration_ms: 1000}},
        %{outcome: "remote_hit", cache_artifact_size: 2_000_000, execution: %{remote_cache_download_duration_ms: 500}},
        %{outcome: "remote_hit", cache_artifact_size: 9_000_000},
        %{outcome: "remote_hit", execution: %{remote_cache_download_duration_ms: 9000}},
        %{outcome: "remote_hit", cache_artifact_size: 9_000_000, execution: %{remote_cache_download_duration_ms: 0}},
        %{outcome: "local_hit", cache_artifact_size: 9_000_000, execution: %{remote_cache_download_duration_ms: 9000}},
        %{
          remote_cache_stored: true,
          cache_artifact_size: 500_000,
          execution: %{remote_cache_upload_duration_ms: 500}
        },
        %{remote_cache_stored: true, cache_artifact_size: 9_000_000},
        %{remote_cache_stored: true, execution: %{remote_cache_upload_duration_ms: 9000}},
        %{
          remote_cache_stored: true,
          cache_artifact_size: 9_000_000,
          execution: %{remote_cache_upload_duration_ms: 0}
        },
        %{
          remote_cache_stored: false,
          cache_artifact_size: 9_000_000,
          execution: %{remote_cache_upload_duration_ms: 9000}
        }
      ]
      |> Enum.with_index()
      |> Enum.map(fn {attrs, index} ->
        Map.merge(%{task_path: ":app:task#{index}", outcome: "executed", cacheable: true, duration_ms: 60_000}, attrs)
      end)

    build_id = GradleFixtures.build_fixture(project_id: project.id, inserted_at: @now, tasks: tasks)

    aggregates = Gradle.task_cache_aggregates(build_id)
    assert aggregates.timed_download_bytes == 3_000_000
    assert aggregates.download_duration_ms == 1500
    assert aggregates.timed_upload_bytes == 500_000
    assert aggregates.upload_duration_ms == 500

    {:ok, view, _html} =
      live(conn, ~p"/#{organization.account.name}/#{project.name}/builds/build-runs/#{build_id}?tab=gradle-cache")

    assert has_element?(view, "#widget-download-throughput", "16.0 Mbps")
    assert has_element?(view, "#widget-upload-throughput", "8.0 Mbps")
  end

  test "shows cache-miss diagnostics and setup telemetry", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    build_id =
      GradleFixtures.build_fixture(
        project_id: project.id,
        inserted_at: @now,
        configuration_cache: %{
          status: "invalid",
          invalidation_reasons: ["an environment variable changed"]
        },
        configuration_operations: [
          %{
            phase: "build",
            build_path: ":",
            project_path: "",
            duration_ms: 2_300,
            started_at: ~U[2026-08-31 12:00:00Z]
          },
          %{
            phase: "settings",
            build_path: ":",
            project_path: "",
            duration_ms: 640,
            started_at: ~U[2026-08-31 12:00:00Z]
          },
          %{
            phase: "project",
            build_path: ":",
            project_path: ":app",
            duration_ms: 910,
            started_at: ~U[2026-08-31 12:00:00.640Z]
          }
        ],
        artifact_transforms: [
          %{
            transformer_name: "JetifyTransform",
            transform_action_class: "com.example.JetifyTransform",
            subject_name: "example.jar",
            artifact_name: "example.jar",
            consumer_project_path: ":app",
            duration_ms: 200,
            started_at: ~U[2026-08-31 12:00:01Z]
          },
          %{
            transformer_name: "DexingTransform",
            transform_action_class: "com.example.DexingTransform",
            subject_name: "other.jar",
            artifact_name: "other.jar",
            consumer_project_path: ":app",
            duration_ms: 100,
            started_at: ~U[2026-08-31 12:00:02Z]
          }
        ],
        tasks: [
          %{
            task_path: ":app:compileKotlin",
            outcome: "executed",
            cacheable: true,
            duration_ms: 1_000,
            remote_cache_miss: true,
            remote_cache_stored: true
          }
        ]
      )

    {:ok, _lv, cache_html} =
      live(
        conn,
        ~p"/#{organization.account.name}/#{project.name}/builds/build-runs/#{build_id}?tab=gradle-cache"
      )

    assert cache_html =~ "No remote entry, then stored"
    refute cache_html =~ "Confirmed remote misses"
    refute cache_html =~ "Missed execution time"
    refute cache_html =~ "Remote entries stored"
    assert length(Floki.find(Floki.parse_fragment!(cache_html), "[data-part=cache-summary-card] .tuist-widget")) == 5

    {:ok, lv, setup_html} =
      live(
        conn,
        ~p"/#{organization.account.name}/#{project.name}/builds/build-runs/#{build_id}?tab=build-setup"
      )

    assert setup_html =~ "Configuration"
    assert setup_html =~ "Filter"
    assert setup_html =~ "Root build"
    assert setup_html =~ ":app"
    assert setup_html =~ "an environment variable changed"
    assert setup_html =~ "JetifyTransform"
    assert setup_html =~ "DexingTransform"

    lv
    |> element("[phx-change=\"search-configuration-operations\"]")
    |> render_change(%{search: ":app"})

    filtered_html = render(lv)
    assert filtered_html =~ ":app"
    refute filtered_html =~ "Root build"

    lv
    |> element("[phx-change=\"search-artifact-transforms\"]")
    |> render_change(%{search: "Dexing"})

    filtered_html = render(lv)
    assert filtered_html =~ "DexingTransform"
    refute filtered_html =~ "JetifyTransform"

    configuration_phase_filter =
      URI.encode_query(%{
        "tab" => "build-setup",
        "filter_configuration_operation_phase_op" => "==",
        "filter_configuration_operation_phase_val" => "settings"
      })

    {:ok, phase_filtered_lv, _phase_filtered_html} =
      live(
        conn,
        "/#{organization.account.name}/#{project.name}/builds/build-runs/#{build_id}?#{configuration_phase_filter}"
      )

    assert has_element?(phase_filtered_lv, "#gradle-configuration-operations-table td", "Settings")
    refute has_element?(phase_filtered_lv, "#gradle-configuration-operations-table td", "Project")

    # Clearing one table's filters leaves the other table's and resets only its page.
    both_tables_filtered =
      URI.encode_query(%{
        "tab" => "build-setup",
        "filter_configuration_operation_phase_op" => "==",
        "filter_configuration_operation_phase_val" => "settings",
        "filter_configuration_operation_duration_ms_op" => ">=",
        "filter_configuration_operation_duration_ms_val" => "0",
        "filter_artifact_transform_name_op" => "=~",
        "filter_artifact_transform_name_val" => "Dexing"
      })

    {:ok, both_filtered_lv, _html} =
      live(
        conn,
        "/#{organization.account.name}/#{project.name}/builds/build-runs/#{build_id}?#{both_tables_filtered}"
      )

    both_filtered_lv
    |> element("button[phx-value-payload_filter_ids^=configuration_operation]", "Clear filters")
    |> render_click()

    cleared_path = assert_patch(both_filtered_lv)
    refute cleared_path =~ "filter_configuration_operation"
    assert cleared_path =~ "filter_artifact_transform_name_val=Dexing"
    assert cleared_path =~ "configuration-operations-page=1"
  end

  test "search event triggers filtering via form change", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    build_id =
      GradleFixtures.build_fixture(
        project_id: project.id,
        inserted_at: @now,
        tasks: [
          %{task_path: ":app:compileKotlin", outcome: "executed", cacheable: true, duration_ms: 1000},
          %{task_path: ":app:compileJava", outcome: "executed", cacheable: true, duration_ms: 2000},
          %{task_path: ":lib:test", outcome: "executed", cacheable: false, duration_ms: 500}
        ]
      )

    {:ok, lv, _html} =
      live(conn, ~p"/#{organization.account.name}/#{project.name}/builds/build-runs/#{build_id}")

    # All three tasks should be visible initially
    assert has_element?(lv, "td", ":app:compileKotlin")
    assert has_element?(lv, "td", ":app:compileJava")
    assert has_element?(lv, "td", ":lib:test")

    # Trigger the search event via form change
    lv
    |> element("[phx-change=\"search-tasks\"]")
    |> render_change(%{search: "compileKotlin"})

    html = render(lv)

    assert html =~ ":app:compileKotlin"
    refute html =~ ":app:compileJava"
    refute html =~ ":lib:test"
  end

  test "lists requested tasks individually in invocation order", %{
    conn: conn,
    project: project,
    organization: organization
  } do
    requested_tasks = [":feature:assembleDebug", "clean", ":app:testDebugUnitTest", "clean"]
    id = GradleFixtures.build_fixture(project_id: project.id, requested_tasks: requested_tasks)

    {:ok, view, _} = live(conn, "/#{organization.account.name}/#{project.name}/builds/build-runs/#{id}")

    entries =
      view
      |> element("#requested-tasks[aria-labelledby=requested-tasks-label][role=list]")
      |> render()
      |> Floki.parse_fragment!()
      |> Floki.find("li code")
      |> Enum.map(&Floki.text/1)

    assert entries == requested_tasks
    assert has_element?(view, "#requested-tasks-label", "Requested tasks")
  end

  test "escapes requested task names", %{conn: conn, project: project, organization: organization} do
    task = ":app:<script>alert('task')</script>"
    id = GradleFixtures.build_fixture(project_id: project.id, requested_tasks: [task])

    {:ok, view, _} = live(conn, "/#{organization.account.name}/#{project.name}/builds/build-runs/#{id}")

    assert has_element?(view, "#requested-tasks li code", task)
    refute has_element?(view, "#requested-tasks script")
  end

  test "omits the requested tasks list when no tasks were requested", %{
    conn: conn,
    project: project,
    organization: organization
  } do
    id = GradleFixtures.build_fixture(project_id: project.id, requested_tasks: [])

    {:ok, view, _} = live(conn, "/#{organization.account.name}/#{project.name}/builds/build-runs/#{id}")

    refute has_element?(view, "[data-field=requested-tasks]")
    refute has_element?(view, "#requested-tasks")
  end

  @tag :build_environment
  test "build environment is collapsed below Build Details while custom metadata stays inside", %{
    conn: conn,
    project: project,
    organization: organization
  } do
    id =
      GradleFixtures.build_fixture(
        project_id: project.id,
        tuist_version: "0.13.0-canary.2",
        custom_values: %{"tuist.cpu.available_processors" => "28", "team" => "mobile"}
      )

    {:ok, view, _} = live(conn, "/#{organization.account.name}/#{project.name}/builds/build-runs/#{id}")

    assert has_element?(view, "#gradle-build > #build-environment", "Build environment")
    assert has_element?(view, "#build-environment-content[hidden]", "Gradle Version")
    assert has_element?(view, "#build-environment-content[hidden]", "Java Version")
    assert has_element?(view, "#build-environment-content[hidden]", "Tuist Gradle plugin version")
    assert has_element?(view, "#build-environment-content", "0.13.0-canary.2")
    refute has_element?(view, "[data-part=build-details]", "Gradle Version")
    refute has_element?(view, "[data-part=build-details]", "Java Version")
    assert has_element?(view, "#build-environment button[aria-expanded=false]")
    assert has_element?(view, "#build-environment-content[hidden]", "Available logical processors")
    assert has_element?(view, "[data-part=build-details] #custom-metadata-table", "mobile")
    refute has_element?(view, "[data-part=build-details] #build-environment")
    refute has_element?(view, "#build-environment #custom-metadata-table")
  end

  @tag :build_environment
  test "legacy toolchain versions show the environment without new observations", %{
    conn: conn,
    project: project,
    organization: organization
  } do
    id = GradleFixtures.build_fixture(project_id: project.id, custom_values: %{"team" => "mobile"})

    {:ok, view, _} = live(conn, "/#{organization.account.name}/#{project.name}/builds/build-runs/#{id}")

    assert has_element?(view, "#build-environment-content[hidden]", "8.5")
    assert has_element?(view, "#build-environment-content[hidden]", "17.0.1")
    refute has_element?(view, "#build-environment-content", "Tuist Gradle plugin version")
    refute has_element?(view, "[data-part=build-details]", "Gradle Version")
    assert has_element?(view, "[data-part=build-details] #custom-metadata-table", "mobile")
  end

  test "build details distinguish absent, zero and recorded cache savings", %{
    conn: conn,
    project: project,
    organization: organization
  } do
    for {metadata, label} <- [
          {%{}, "Not reported"},
          {%{"tuist.cache_work_avoided_ms" => "0"}, "0ms"},
          {%{"tuist.cache_work_avoided_ms" => "151"}, "151ms"}
        ] do
      id = GradleFixtures.build_fixture(project_id: project.id, custom_values: metadata)
      {:ok, view, _} = live(conn, "/#{organization.account.name}/#{project.name}/builds/build-runs/#{id}")
      assert has_element?(view, "#build-cache-work-avoided", label)
      assert render(view) =~ "not elapsed build time saved"
    end
  end
end
