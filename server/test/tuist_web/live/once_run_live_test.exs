defmodule TuistWeb.OnceRunLiveTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use TuistTestSupport.Cases.LiveCase
  use TuistTestSupport.Cases.StubCase, dashboard_project: true
  use Mimic

  import Phoenix.LiveViewTest

  alias Once.Events.V1.ActionCompleted
  alias Once.Events.V1.DeclaredLicense
  alias Once.Events.V1.DependencyInventoryChunk
  alias Once.Events.V1.DependencyInventoryCompleted
  alias Once.Events.V1.DependencyInventoryCoverage
  alias Once.Events.V1.OsvCoordinate
  alias Once.Events.V1.ResolvedDependency
  alias Once.Events.V1.RunEvent
  alias Tuist.OnceEvents
  alias Tuist.OnceEvents.DependencyInventory
  alias Tuist.OnceEvents.Projector
  alias Tuist.Repo
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  setup %{project: project, organization: organization} do
    project = project |> Ecto.Changeset.change(build_system: :once) |> Repo.update!()

    {:ok, run} =
      OnceEvents.upsert_run(%{
        project_id: project.id,
        run_id: UUIDv7.generate(),
        kind: "build",
        command_display: "once -C ⟨opaque⟩ --format ⟨opaque⟩ build ⟨opaque⟩"
      })

    for index <- 0..59 do
      action(run, index)
    end

    %{run: run, path: "/#{organization.account.name}/#{project.name}/once/runs/#{run.run_id}"}
  end

  test "dependency tab distinguishes missing, empty and partial evidence and exposes retained advisories", %{
    conn: conn,
    path: path,
    run: run
  } do
    {:ok, view, _html} = live(conn, path)
    refute has_element?(view, "#dependency-summary")
    render_patch(view, path <> "/dependencies")
    assert has_element?(view, "#dependency-inventory", "No dependency inventory is available")

    dependencies =
      for {name, ecosystem} <- [
            {"private-widget", nil},
            {"unsupported-widget", "custom"},
            {"pending-widget", "npm"},
            {"affected-widget", "npm"},
            {"checked-widget", "npm"}
          ] do
        %ResolvedDependency{
          namespace: "resolver",
          name: name,
          version: "1.0.0",
          source_id: <<1::256>>,
          revision: if(name == "private-widget", do: "fixture-revision", else: ""),
          declared_license:
            if(name == "private-widget",
              do: %DeclaredLicense{
                declaration: "(MIT OR Apache-2.0) AND BSD-3-Clause",
                provenance: "package.json#license"
              }
            ),
          osv: if(ecosystem, do: %OsvCoordinate{ecosystem: ecosystem, name: name, version: "1.0.0"})
        }
      end

    coverage = [%DependencyInventoryCoverage{resolver_id: String.duplicate("a", 64), resolver_family: "javascript.v1"}]

    payloads = [
      {:dependency_inventory_chunk, %DependencyInventoryChunk{scope_id: "app", dependencies: dependencies}},
      {:dependency_inventory_completed,
       %DependencyInventoryCompleted{
         scope_id: "app",
         chunk_count: 2,
         dependency_count: 5,
         state: :INVENTORY_STATE_COMPLETE,
         coverage: coverage
       }}
    ]

    events = payloads |> Enum.with_index(1) |> Enum.map(fn {payload, seq} -> %RunEvent{payload: payload, seq: seq} end)
    Projector.project_all(events, run.project_id, run.run_id, nil)
    OnceEvents.observe_acked_seq(run.project_id, run.run_id, 2)
    OnceEvents.finalize_run(run, %{exit_status: 0})
    {[app], false} = DependencyInventory.list_scopes(run, 1)
    {rows, false} = DependencyInventory.list_dependencies(app, 1)

    save_scan(rows, "affected-widget", "failed", [
      %{"id" => "OSV-EXAMPLE-1", "summary" => "Example advisory", "fixed_versions" => ["2.0.0"]}
    ])

    save_scan(rows, "checked-widget", "succeeded", [])

    rows
    |> Enum.find(&(&1.name == "checked-widget"))
    |> Ecto.Changeset.change(
      update_kind: "minor",
      latest_version: "1.10.0",
      freshness_retry_at: DateTime.utc_now(:second)
    )
    |> Repo.update!()

    render_patch(view, path)
    assert has_element?(view, "#dependency-summary", "Outdated")
    refute has_element?(view, "#dependency-summary", "awaiting refresh")
    assert has_element?(view, "#dependency-summary", "1 affected dependency")
    view |> element("#dependency-summary a", "1 of 1") |> render_click()
    assert has_element?(view, "#dependency-inventory", "1.10.0")
    assert has_element?(view, "#dependency-inventory", "Minor update")
    refute has_element?(view, "#dependency-inventory", "private-widget")
    refute has_element?(view, "#dependency-inventory", "affected-widget")

    render_patch(view, path <> "/dependencies?scope_page=2")
    refute has_element?(view, "#build-dependency-scopes")
    refute has_element?(view, "#dependency-inventory > .noora-card__section p", "This build may have dependencies")
    assert has_element?(view, "#dependency-coverage-hint", "Incomplete dependency list")
    assert has_element?(view, "#dependency-coverage-hint", "Without a successful scan: 4")
    assert has_element?(view, "#dependency-coverage-hint", "Reported resolvers: javascript.v1")
    assert has_element?(view, "#build-dependencies-table", "(MIT OR Apache-2.0) AND BSD-3-Clause")
    assert has_element?(view, "#build-dependencies-table", "package.json#license")
    assert has_element?(view, "#build-dependencies-table", "Not reported")

    for label <- [
          "Unmapped",
          "Unsupported mapping",
          "Scan pending",
          "Lookup failed",
          "Known vulnerabilities",
          "No known matches"
        ] do
      assert has_element?(view, "#build-dependencies-table", label)
    end

    private = Enum.find(rows, &(&1.name == "private-widget"))
    assert has_element?(view, "#build-dependencies-table th", "Version")

    assert has_element?(
             view,
             ~s([id="#{private.id}"] button[aria-label="Toggle dependency details"][aria-expanded="false"])
           )

    refute has_element?(view, ~s([id="#{private.id}"]), "fixture-revision")
    assert has_element?(view, ~s([id="#{private.id}-expanded"] code), "fixture-revision")
    assert has_element?(view, ~s([id="#{private.id}-expanded"] code), Base.encode16(private.source_id, case: :lower))
    refute has_element?(view, ~s([id="#{private.id}-expanded"] a))
    assert has_element?(view, ~s(a[href="https://osv.dev/vulnerability/OSV-EXAMPLE-1"]), "View on OSV")
    assert has_element?(view, "#build-dependencies-table", "Fixed versions listed by OSV: 2.0.0")
    refute has_element?(view, "#build-dependencies-table th", "Scope")
    render_patch(view, path <> "/dependencies?filter_vulnerabilities_op=%3D%3D&filter_vulnerabilities_val=known")
    assert has_element?(view, "#build-dependencies-table", "affected-widget")
    refute has_element?(view, "#build-dependencies-table", "checked-widget")
    render_patch(view, path <> "/dependencies?filter_license_op=%3D~&filter_license_val=apache")
    assert has_element?(view, "#build-dependencies-table", "private-widget")
    refute has_element?(view, "#build-dependencies-table", "affected-widget")

    empty_event = %RunEvent{
      seq: 3,
      payload:
        {:dependency_inventory_completed,
         %DependencyInventoryCompleted{scope_id: "empty", state: :INVENTORY_STATE_COMPLETE, coverage: coverage}}
    }

    Projector.project_all([empty_event], run.project_id, run.run_id, nil)
    OnceEvents.observe_acked_seq(run.project_id, run.run_id, 3)
    assert {[_, empty], false} = DependencyInventory.list_scopes(run, 1)
    render_patch(view, path <> "/dependencies?scope=#{empty.id}")
    refute has_element?(view, "#build-dependency-scopes")
    assert has_element?(view, "[data-part=active-filters]", "empty")
    assert has_element?(view, "#dependency-inventory", "No dependencies match your search or filters")
    assert has_element?(view, "#dependency-coverage-hint", "Reported resolvers: javascript.v1")
    refute has_element?(view, "#build-dependencies-table")
  end

  test "dependency controls search and sort across scopes before paging and retain the tab", %{
    conn: conn,
    path: path,
    run: run
  } do
    events =
      for {scope, seq} <- [{"app", 1}, {"worker", 2}] do
        packages =
          for i <- 10..60 do
            %ResolvedDependency{name: "pkg-#{i}", version: "1.0", namespace: "npm", source_id: <<i::256>>}
          end

        chunk = %DependencyInventoryChunk{scope_id: scope, dependencies: packages}
        %RunEvent{seq: seq, payload: {:dependency_inventory_chunk, chunk}}
      end

    Projector.project_all(events, run.project_id, run.run_id, nil)
    path = path <> "/dependencies"
    {:ok, view, _} = live(conn, path)
    assert has_element?(view, "#build-dependencies-table th", "Scope")
    assert has_element?(view, "#build-dependencies-table tbody td:nth-child(2)", "app")
    assert has_element?(view, "#build-dependencies-table tbody td:nth-child(2)", "worker")
    view |> form("#once-dependencies-search-form", %{search: "PKG"}) |> render_change()
    render_click(view, "add_filter", %{"value" => "scope"})
    render_click(view, "update_filter", %{"type" => "change_value", "payload_filter_id" => "scope", "value" => "worker"})
    view |> element("#build-dependencies-table th a", "Dependency") |> render_click()
    assert has_element?(view, "#build-dependencies-table tbody tr:first-child", "pkg-60")
    refute has_element?(view, "#build-dependencies-table tbody td:nth-child(2)", "app")

    link =
      view
      |> render()
      |> Floki.parse_fragment!()
      |> Floki.find("#dependency-inventory .noora-pagination-group a")
      |> Floki.attribute("href")
      |> Enum.find(&String.contains?(&1, "page=2"))

    assert %{"filter_scope_val" => "worker", "search" => "PKG", "sort_order" => "desc"} =
             URI.decode_query(URI.parse(link).query)

    render_patch(view, path <> link)
    send(view.pid, :refresh)
    assert has_element?(view, "#build-dependencies-table tbody tr:first-child", "pkg-10")
    view |> form("#once-dependencies-search-form", %{search: "%"}) |> render_change()
    assert has_element?(view, "#once-dependencies-search")
    refute has_element?(view, "#build-dependencies-table")
  end

  defp save_scan(rows, name, status, advisories) do
    rows
    |> Enum.find(&(&1.name == name))
    |> Map.fetch!(:scan)
    |> Ecto.Changeset.change(
      status: status,
      advisories: advisories,
      scanned_at: DateTime.utc_now(:second),
      database: "https://api.osv.dev/v1/query"
    )
    |> Repo.update!()
  end

  @tag :build_environment
  test "existing Once version and host class belong to the build environment", %{conn: conn, path: path, run: run} do
    {:ok, _} =
      OnceEvents.upsert_run(%{
        project_id: run.project_id,
        run_id: run.run_id,
        once_version: "0.5.0",
        host_class: "linux-arm64"
      })

    {:ok, view, _} = live(conn, path)

    for label <- ["Struo version", "Host"] do
      assert has_element?(view, "#build-environment-content[hidden]", label)
      refute has_element?(view, "[data-part=build-details]", label)
    end

    assert has_element?(view, "#build-environment-content", "0.5.0")
    assert has_element?(view, "#build-environment-content", "linux-arm64")
    assert has_element?(view, "[data-part=build-details]", "Run identifier")
    refute has_element?(view, "[data-part=build-details] #build-environment")

    render_patch(view, path <> "/cache")
    refute has_element?(view, "#build-environment")
  end

  @tag :build_environment
  test "Once reports without environment fields do not acquire server host details", %{conn: conn, path: path} do
    {:ok, view, _} = live(conn, path)

    assert has_element?(view, "[data-part=build-details]", "Run identifier")
    refute has_element?(view, "#build-environment")
  end

  test "display names and source files appear in both action views with legacy fallbacks", %{
    conn: conn,
    path: path,
    run: run
  } do
    Projector.project(
      %RunEvent{
        epoch_ms: 1_789_405_000_000,
        payload:
          {:action_completed,
           %ActionCompleted{
             target_execution_id: "named-target",
             capability: "build",
             identifier: "diagnostic-identifier",
             display_name: "Compile main.c",
             source_files: ["src/main.c", "include/api.h"],
             result: :TARGET_RESULT_SUCCEEDED
           }}
      },
      run.project_id,
      run.run_id
    )

    {:ok, view, _} = live(conn, path)
    assert has_element?(view, "#once-actions-table", "Compile main.c")
    assert has_element?(view, "#once-actions-table", "compiler-0")
    assert has_element?(view, "#once-actions-table", "src/main.c")
    assert has_element?(view, "#once-actions-table", "include/api.h")

    {:ok, cache_view, _} = live(conn, path <> "/cache?cache_search=Compile+main.c")
    assert has_element?(cache_view, "#once-cache-table", "Compile main.c")
    assert has_element?(cache_view, "#once-cache-table", "src/main.c")
  end

  test "source links use the connected repository at the recorded revision", %{
    conn: conn,
    organization: organization
  } do
    project =
      ProjectsFixtures.project_fixture(
        account_id: organization.account.id,
        build_system: :once,
        vcs_connection: [repository_full_handle: "org/repository"]
      )

    {:ok, run} =
      OnceEvents.upsert_run(%{project_id: project.id, run_id: UUIDv7.generate(), git_rev: "abc123"})

    {:ok, _} =
      OnceEvents.ingest_action(run, %{
        target_execution_id: "app",
        capability: "build",
        action_index: 0,
        display_name: "Compile main.c",
        source_files: ["src/main.c", "../outside.c", "/tmp/host.c"],
        result: "succeeded",
        started_at: DateTime.utc_now(),
        finished_at: DateTime.utc_now()
      })

    conn = Plug.Conn.assign(conn, :selected_project, project)
    path = "/#{organization.account.name}/#{project.name}/once/runs/#{run.run_id}"
    {:ok, view, _} = live(conn, path)

    assert has_element?(view, ~s(#once-actions-table a[href="https://github.com/org/repository/blob/abc123/src/main.c"]))
    refute has_element?(view, ~s(#once-actions-table a[href*="outside.c"]))
    refute has_element?(view, ~s(#once-actions-table a[href*="/tmp/host.c"]))

    {:ok, cache_view, _} = live(conn, path <> "/cache")

    assert has_element?(
             cache_view,
             ~s(#once-cache-table a[href="https://github.com/org/repository/blob/abc123/src/main.c"])
           )

    run |> Ecto.Changeset.change(git_rev: nil) |> Repo.update!()
    {:ok, view, _} = live(conn, path)
    assert has_element?(view, "#once-actions-table", "src/main.c")
    refute has_element?(view, ~s(#once-actions-table a[href*="/blob/"]))
  end

  test "large source lists have a bounded preview and all recorded paths remain searchable", %{
    conn: conn,
    path: path,
    run: run
  } do
    files = Enum.map(1..3000, &"src/file-#{&1}.c")

    Projector.project(
      %RunEvent{
        epoch_ms: 1_789_405_000_000,
        payload:
          {:action_completed,
           %ActionCompleted{
             target_execution_id: "large-source-target",
             capability: "build",
             display_name: "Compile large module",
             source_files: files,
             result: :TARGET_RESULT_SUCCEEDED
           }}
      },
      run.project_id,
      run.run_id
    )

    assert [%{source_files: ^files}] = OnceEvents.list_actions(run, search: "src/file-3000.c")

    for suffix <- ["?search=src%2Ffile-3000.c", "/cache?cache_search=src%2Ffile-3000.c"] do
      {:ok, view, _} = live(conn, path <> suffix)
      assert has_element?(view, "[data-source-files]", "2,997 more files")
      assert has_element?(view, "[data-source-files]", "src/file-1.c")
      refute has_element?(view, "[data-source-files]", "src/file-3000.c")
      labels = view |> render() |> Floki.parse_fragment!() |> Floki.find("[data-source-files] [data-part=label]")
      assert Enum.count(labels, &(Floki.text(&1) != "—")) == 3
    end

    {:ok, _} =
      OnceEvents.ingest_action(run, %{
        target_execution_id: "small-source-target",
        capability: "build",
        source_files: Enum.take(files, 4),
        result: "succeeded",
        finished_at: DateTime.utc_now()
      })

    for suffix <- ["?search=small-source-target", "/cache?cache_search=small-source-target"] do
      {:ok, view, _} = live(conn, path <> suffix)
      assert has_element?(view, "[data-source-files]", "1 more file")
      refute has_element?(view, "[data-source-files]", "1 more files")
    end
  end

  test "actions without presentation metadata retain the original table", %{conn: conn, path: path} do
    {:ok, view, _} = live(conn, path)
    assert has_element?(view, "#once-actions-table", "compiler-0")
    refute has_element?(view, "#once-actions-table th", "Source files")

    {:ok, cache_view, _} = live(conn, path <> "/cache")
    assert has_element?(cache_view, "#once-cache-table", "Compiler")
    refute has_element?(cache_view, "#once-cache-table th", "Source files")
  end

  test "an expired run reads as interrupted rather than running", %{conn: conn, path: path, run: run} do
    run |> Ecto.Changeset.change(finalization: "lost") |> Repo.update!()

    {:ok, view, _} = live(conn, path)

    assert has_element?(view, "[data-part=badge-warning]")
    refute has_element?(view, "[data-part=badge-processing]")
    assert render(view) =~ "Interrupted"
    refute render(view) =~ "Running"
  end

  test "a cancelled run reads as cancelled rather than failed", %{conn: conn, path: path, run: run} do
    run
    |> Ecto.Changeset.change(finalization: "finalized", exit_status: 1, cancellation_reason: "SIGTERM")
    |> Repo.update!()

    {:ok, view, _} = live(conn, path)

    assert has_element?(view, "[data-part=badge-warning]")
    refute has_element?(view, "[data-part=badge-failure]")
    assert render(view) =~ "Cancelled"
  end

  test "a passed run that carries a cancellation reason still reads as passed", %{conn: conn, path: path, run: run} do
    run
    |> Ecto.Changeset.change(finalization: "finalized", exit_status: 0, cancellation_reason: "SIGTERM")
    |> Repo.update!()

    {:ok, view, _} = live(conn, path)

    assert has_element?(view, "[data-part=badge-success]")
    refute has_element?(view, "[data-part=badge-warning]")
    refute render(view) =~ "Cancelled"
  end

  test "search, filters and sorting preserve each other across pages and live updates", %{
    conn: conn,
    path: path,
    run: run
  } do
    {:ok, view, _} = live(conn, path <> "?page=2&sort_by=duration&sort_order=desc")
    assert has_element?(view, "h1", "Struo build")
    refute has_element?(view, "h1", "opaque")
    assert has_element?(view, "[data-part=command-note]", "redacted by Struo")
    assert row_count(view) == 10

    view |> form("#once-actions-search-form", %{search: "compiler"}) |> render_change()
    assert has_element?(view, "#once-actions-table tbody tr:first-child", "compiler-59")
    assert row_count(view) == 50

    view |> element("#once-actions-table th a", "Duration") |> render_click()
    assert has_element?(view, "#once-actions-table tbody tr:first-child", "compiler-0")

    render_click(view, "add_filter", %{"value" => "cache"})
    render_click(view, "update_filter", %{"type" => "change_value", "payload_filter_id" => "cache", "value" => "miss"})
    assert row_count(view) == 30
    assert has_element?(view, "#once-actions-table tbody tr:first-child", "compiler-1")

    action(run, 61)

    # Broadcasts coalesce to one refresh a second, so the update is driven
    # here rather than waiting on the timer.
    send(view.pid, :refresh)
    assert row_count(view) == 31

    # A cache search that matches nothing must keep the input on screen,
    # otherwise there is no way to clear the query that emptied the list.
    {:ok, cache_view, _} = live(conn, path <> "/cache")
    assert has_element?(cache_view, "#once-cache-search")

    {:ok, cache_view, _} = live(conn, path <> "/cache?cache_search=nothingmatchesthis")
    assert has_element?(cache_view, "#once-cache-search")
    refute has_element?(cache_view, "#once-cache-table")

    view |> form("#once-actions-search-form", %{search: "missing"}) |> render_change()
    assert has_element?(view, "#once-run", "No actions match your search or filters")
    assert has_element?(view, "#once-actions-search")
  end

  test "page links retain table settings and excessive pages clamp to the filtered count", %{conn: conn, path: path} do
    {:ok, view, _} =
      live(
        conn,
        path <> "?search=compiler&sort_by=duration&sort_order=desc&filter_result_op=%3D%3D&filter_result_val=succeeded"
      )

    link =
      view
      |> render()
      |> Floki.parse_fragment!()
      |> Floki.find("[data-part=once-actions-table] .noora-pagination-group a")
      |> Enum.map(&Floki.attribute(&1, "href"))
      |> List.flatten()
      |> Enum.find(&String.contains?(&1, "page=2"))

    assert link
    query = link |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()
    assert query["search"] == "compiler"
    assert query["sort_order"] == "desc"
    assert query["filter_result_val"] == "succeeded"
    render_patch(view, path <> link)
    assert row_count(view) == 10
    assert has_element?(view, "#once-actions-table tbody tr:first-child", "compiler-9")
    render_patch(view, path <> "?page=999&search=compiler-59")
    assert row_count(view) == 1
  end

  test "the Overview tab does not query the Cache tab", %{conn: conn, path: path} do
    reject(&OnceEvents.cache_detail_metrics/1)
    reject(&OnceEvents.count_cache_events/2)
    reject(&OnceEvents.list_cache_events/2)

    {:ok, view, _} = live(conn, path)
    assert row_count(view) == 50

    send(view.pid, :refresh)
    assert row_count(view) == 50
  end

  test "switching to the Cache tab loads it and stops querying the actions", %{conn: conn, path: path} do
    {:ok, view, _} = live(conn, path)
    assert row_count(view) == 50

    reject(&OnceEvents.count_actions/2)
    reject(&OnceEvents.list_actions/2)

    render_patch(view, path <> "/cache")
    assert has_element?(view, "#once-cache-search")
    assert has_element?(view, "#once-cache-table")

    send(view.pid, :refresh)
    assert has_element?(view, "#once-cache-table")
  end

  defp row_count(view),
    do: view |> render() |> Floki.parse_fragment!() |> Floki.find("#once-actions-table tbody tr") |> length()

  defp action(run, index) do
    Projector.project(
      %RunEvent{
        epoch_ms: 1_789_405_000_000,
        payload:
          {:action_completed,
           %ActionCompleted{
             target_execution_id: "target-#{index}",
             capability: "build",
             action_index: 0,
             identifier: "compiler-#{index}",
             result: :TARGET_RESULT_SUCCEEDED,
             duration_ms: index,
             was_cached: rem(index, 2) == 0
           }}
      },
      run.project_id,
      run.run_id
    )
  end
end
