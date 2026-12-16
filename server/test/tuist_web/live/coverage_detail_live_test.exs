defmodule TuistWeb.CoverageDetailLiveTest do
  use TuistTestSupport.Cases.ConnCase, async: false
  use TuistTestSupport.Cases.LiveCase
  use TuistTestSupport.Cases.StubCase, dashboard_project: true
  use Mimic

  import Ecto.Query
  import Phoenix.LiveViewTest

  alias Tuist.Tests.Coverage.Commits
  alias Tuist.Tests.Coverage.GapReasons
  alias Tuist.Tests.Coverage.History
  alias Tuist.Tests.CoverageCommit
  alias Tuist.Tests.Test
  alias TuistTestSupport.Fixtures.CommandEventsFixtures
  alias TuistTestSupport.Fixtures.CoverageFixtures
  alias TuistTestSupport.Fixtures.XcodeFixtures
  alias TuistWeb.Errors.NotFoundError

  defp file(path, counts), do: CoverageFixtures.file(path, counts, targets: ["Calculator"])

  setup %{organization: organization, project: project} do
    # The pages read the last 30 days by default, so the commits are recent.
    yesterday = DateTime.add(DateTime.utc_now(), -1, :day)

    CoverageFixtures.seed_history(organization.account, [
      CoverageFixtures.commit("a", [], 0, yesterday),
      CoverageFixtures.commit("b", ["a"], 1, yesterday)
    ])

    run =
      CoverageFixtures.run_with_coverage(
        project,
        organization.account,
        [file("Sources/A.swift", [1, 1, 0, 0]), file("Sources/B.swift", [1, 1])],
        %{git_commit_sha: "b"}
      )

    %{base: ~p"/#{organization.account.name}/#{project.name}/tests/coverage", run: run}
  end

  test "reads the commit on the connected render only", %{conn: conn, base: base} do
    html = conn |> get(base <> "/commits/b") |> html_response(200)
    assert html =~ ~s(data-part="loading")

    {:ok, lv, _html} = live(conn, base <> "/commits/b")
    refute has_element?(lv, "[data-part='loading']")
  end

  test "shows a commit's totals, complete once signalled", %{conn: conn, base: base, project: project} do
    {:ok, lv, _html} = live(conn, base <> "/commits/b")

    assert has_element?(lv, "h1[aria-label='Commit b']", "b")
    assert has_element?(lv, "#copy-commit-sha-button[data-clipboard-value='b']")
    assert has_element?(lv, "[data-part='kind'][data-kind='commit']")
    refute has_element?(lv, "#coverage-detail [data-part='badges'] .noora-badge", "b")

    assert has_element?(lv, "#widget-coverage", "66.7%")
    assert has_element?(lv, "#widget-covered-lines", "4")
    assert has_element?(lv, "#widget-executable-lines", "6")
    refute has_element?(lv, ".noora-alert")
    assert lv |> element("#coverage-detail [data-part='status']") |> render() =~ "In Progress"
    refute has_element?(lv, "[data-part='files-coverage']")

    Commits.signal_complete(project, "b")

    # A complete commit's page carries no status badge: only one still in
    # progress says so.
    {:ok, lv, _html} = live(conn, base <> "/commits/b")
    refute has_element?(lv, "#coverage-detail [data-part='status']")
  end

  test "says a figure is incomplete in the status once its pipeline finished, not in a banner", %{
    conn: conn,
    base: base,
    organization: organization,
    project: project
  } do
    CoverageFixtures.run_with_coverage(project, organization.account, [file("Sources/A.swift", [1, 0])], %{
      git_commit_sha: "a",
      partial: true
    })

    # More runs may still land, so it is in progress first.
    {:ok, lv, _html} = live(conn, base <> "/commits/a")
    assert lv |> element("#coverage-detail [data-part='status']") |> render() =~ "In Progress"

    for sha <- ~w(a b), do: Commits.signal_complete(project, sha)

    # A selective run whose skipped tests nothing listed: their coverage is unknown.
    {:ok, lv, _html} = live(conn, base <> "/commits/a")
    assert lv |> element("#coverage-detail [data-part='status']") |> render() =~ "Incomplete"
    refute has_element?(lv, ".noora-alert")

    {:ok, lv, _html} = live(conn, base <> "/commits/b")
    refute has_element?(lv, "#coverage-detail [data-part='status']")

    # Lists say it in the status, and have no change for it.
    {:ok, lv, _html} = live(conn, base <> "/branches/main?tab=commits")
    assert has_element?(lv, "#coverage-commit-status-a", "Incomplete")
    assert has_element?(lv, "#coverage-commit-status-b", "Complete")

    {:ok, lv, _html} = live(conn, base <> "/branches/main?tab=commits&commits-status=incomplete")
    assert has_element?(lv, "#coverage-commit-status-a")
    refute has_element?(lv, "#coverage-commit-status-b")
  end

  test "shows an incomplete commit's tests as a bar whose undetermined part leads to its Gaps tab", %{
    conn: conn,
    base: base,
    project: project
  } do
    Commits.signal_complete(project, "b")

    # A complete commit has no gaps to explain.
    {:ok, lv, _html} = live(conn, base <> "/commits/b")
    refute has_element?(lv, "#coverage-detail .noora-tab-menu-horizontal-item", "Gaps")
    refute has_element?(lv, "#widget-coverage", "≥")

    {:ok, _lv, html} = live(conn, base <> "/commits/b?tab=gaps")
    refute html =~ ~s(id="coverage-gaps")

    # 40 skipped tests, 30 of them carried from a, the rest unknown since the
    # files they ran changed.
    Tuist.Repo.update_all(
      from(c in CoverageCommit, where: c.project_id == ^project.id and c.git_commit_sha == "b"),
      set: [
        reported_kind: "partial",
        reported_covered_lines: 4,
        reported_executable_lines: 6,
        skipped_tests_count: 40,
        carried_tests_count: 30,
        carried_from: ["a"],
        gap_reasons: GapReasons.encode([:executed_file_changed, :not_linked])
      ]
    )

    {:ok, lv, _html} = live(conn, base <> "/commits/b")
    assert has_element?(lv, "#widget-coverage", "≥ 66.7%")
    assert has_element?(lv, "#coverage-detail .noora-tab-menu-horizontal-item", "Gaps")

    chart = lv |> element("#coverage-tests-breakdown-chart") |> render()
    assert chart =~ "Carried forward"
    assert chart =~ "Not determined"
    assert chart =~ "tab=gaps"

    notes = lv |> element("[data-part='tests-notes-section']") |> render()
    assert notes =~ "The coverage of 30 skipped tests was carried forward from:"
    assert notes =~ "The coverage of 10 skipped tests couldn&#39;t be determined."
    assert has_element?(lv, "[data-part='tests-notes-section'] a[href^='/'][href*='/commits/a?']", "a")
    refute notes =~ "no count above"

    lv |> element("[data-part='tests-notes-section'] a", "See why") |> render_click()
    assert_patch(lv, base <> "/commits/b?tab=gaps")

    # Each group says what it means and how to fix it, in the page's order.
    assert has_element?(lv, "#coverage-gaps-summary", "Coverage is at least 66.7%")
    assert has_element?(lv, "#coverage-gaps-summary", "The coverage of 10 skipped tests couldn't be determined")
    groups = lv |> element("#coverage-gaps") |> render()
    assert groups =~ "Skipped tests with no recorded coverage"
    assert groups =~ "Skipped tests whose recorded coverage is out of date"
    refute groups =~ "not_linked"
    assert :binary.match(groups, "no recorded coverage") < :binary.match(groups, "out of date")
  end

  test "lists a branch's measured commits by default, and every commit under any status", %{conn: conn, base: base} do
    {:ok, lv, _html} = live(conn, base <> "/branches/main?tab=commits")
    assert has_element?(lv, "#coverage-commits-status-dropdown-label-portal", "Measured")
    assert has_element?(lv, "#coverage-commit-status-b")
    refute has_element?(lv, "#coverage-commit-status-a")

    # Any is asked for explicitly; Measured, the default, leaves the query.
    html = render(lv)
    assert html =~ ~r/href="\?commits-status=any&amp;tab=commits"[^>]*data-value="any"/
    assert html =~ ~r/href="\?tab=commits"[^>]*data-value="measured"/

    {:ok, lv, _html} = live(conn, base <> "/branches/main?tab=commits&commits-status=any")
    assert has_element?(lv, "#coverage-commit-status-b")
    assert has_element?(lv, "#coverage-commit-status-a", "Not measured")

    {:ok, lv, _html} = live(conn, base <> "/branches/main?tab=commits&commits-status=not-measured")
    assert has_element?(lv, "#coverage-commit-status-a")
    refute has_element?(lv, "#coverage-commit-status-b")
  end

  test "lists the targets taken from the binary cache without counters as not measured, and says why the commit is incomplete",
       %{conn: conn, base: base, organization: organization, project: project, run: run} do
    # Calculator was measured; Net came plain from the cache in the only run that executed its tests.
    event = CommandEventsFixtures.command_event_fixture(project_id: project.id, name: "test", test_run_id: run.id)
    XcodeFixtures.xcode_target_fixture(command_event_id: event.id, name: "Net", binary_cache_hit: :local)
    Commits.signal_complete(project, "b")

    {:ok, lv, _html} = live(conn, base <> "/commits/b?tab=targets")
    assert has_element?(lv, "#coverage-targets-table #target-Calculator", "66.7%")
    assert has_element?(lv, "#coverage-targets-table #target-Net", "Not measured")
    assert lv |> element("#target-Net-unmeasured") |> render() =~ "without coverage counters"
    refute has_element?(lv, "[data-part='empty-targets']")

    assert lv |> element("#coverage-detail [data-part='status']") |> render() =~ "Incomplete"
    assert lv |> element("#coverage-status") |> render() =~ "binary cache"

    # The Gaps tab names the tab that lists them by the project's own word for targets.
    {:ok, lv, _html} = live(conn, base <> "/commits/b?tab=gaps")
    assert has_element?(lv, "#coverage-gap-uninstrumented", "The Targets tab lists them as Not measured.")

    # The search applies to them as to the measured ones.
    {:ok, lv, _html} = live(conn, base <> "/commits/b?tab=targets&targets-search=net")
    assert has_element?(lv, "#coverage-targets-table #target-Net")
    refute has_element?(lv, "#coverage-targets-table #target-Calculator")

    # A commit whose runs measured no product line lists only such targets, and no empty state.
    CoverageFixtures.seed_history(organization.account, [
      CoverageFixtures.commit("c", ["b"], 2, DateTime.add(DateTime.utc_now(), -1, :day))
    ])

    plain =
      CoverageFixtures.run_with_coverage(
        project,
        organization.account,
        [CoverageFixtures.file("Tests/ATests.swift", [1], is_test: true)],
        %{git_commit_sha: "c"}
      )

    event = CommandEventsFixtures.command_event_fixture(project_id: project.id, name: "test", test_run_id: plain.id)
    XcodeFixtures.xcode_target_fixture(command_event_id: event.id, name: "Calculator", binary_cache_hit: :local)
    Commits.signal_complete(project, "c")

    {:ok, lv, _html} = live(conn, base <> "/commits/c?tab=targets")
    assert has_element?(lv, "#coverage-targets-table #target-Calculator", "Not measured")
    refute has_element?(lv, "[data-part='empty-targets']")
  end

  test "counts a run from a dirty checkout like any run, labelled Uncommitted in the Test Runs tab", %{
    conn: conn,
    base: base,
    organization: organization,
    project: project
  } do
    dirty =
      CoverageFixtures.run_with_coverage(project, organization.account, [file("Sources/C.swift", [1, 1])], %{
        git_commit_sha: "b",
        scheme: "AppTests",
        git_dirty: true
      })

    Commits.signal_complete(project, "b")

    {:ok, lv, _html} = live(conn, base <> "/commits/b")
    refute lv |> element("#coverage-detail [data-part='badges']") |> render() =~ "Incomplete"
    assert has_element?(lv, "#widget-coverage", "75.0%")

    {:ok, lv, _html} = live(conn, base <> "/commits/b?tab=runs")
    assert has_element?(lv, "#coverage-run-kind-#{dirty.id}", "Full")
    assert has_element?(lv, "#coverage-run-kind-#{dirty.id}-uncommitted", "Uncommitted")
  end

  test "reloads for the commit's own runs only, and keeps the page when its coverage is gone", %{
    conn: conn,
    base: base,
    project: project
  } do
    {:ok, lv, _html} = live(conn, base <> "/commits/b")

    send(lv.pid, {:test_created, %Test{git_commit_sha: "a"}})
    refute :sys.get_state(lv.pid).socket.assigns.reload_scheduled

    send(lv.pid, {:test_created, %Test{git_commit_sha: "b"}})
    assert :sys.get_state(lv.pid).socket.assigns.reload_scheduled

    Tuist.Repo.delete_all(from(c in CoverageCommit, where: c.project_id == ^project.id))
    send(lv.pid, :reload)

    assert has_element?(lv, "#widget-coverage", "66.7%")
  end

  test "lists the commit's targets, files and runs in their own tabs", %{conn: conn, base: base, run: run} do
    {:ok, lv, _html} = live(conn, base <> "/commits/b?tab=targets")
    assert has_element?(lv, "#coverage-targets-table", "Calculator")

    {:ok, lv, _html} = live(conn, base <> "/commits/b?tab=files")
    assert has_element?(lv, "#coverage-files-table", "A.swift")
    assert has_element?(lv, "#coverage-files-table", "B.swift")

    {:ok, lv, _html} = live(conn, base <> "/commits/b?tab=runs")
    # A run opens with this tab as `from`, for its back button to return here.
    run_href =
      String.replace_suffix(base, "/coverage", "/test-runs/#{run.id}?") <>
        URI.encode_query(from: base <> "/commits/b?tab=runs")

    assert has_element?(lv, "#coverage-runs-table a[href='#{run_href}']")
    # One page still shows its buttons, disabled, as every list paged by cursor does.
    assert has_element?(lv, "[data-part='runs-table'] .tuist-pagination button[disabled]", "Next")
  end

  test "searches, filters, sorts and pages the commit's targets, least covered first by default", %{
    conn: conn,
    base: base,
    organization: organization,
    project: project
  } do
    files =
      [
        CoverageFixtures.file("Sources/Calculator.swift", [1, 0], targets: ["Calculator"]),
        CoverageFixtures.file("Sources/Networking.swift", [1, 1], targets: ["Networking"]),
        CoverageFixtures.file("Sources/Storage.swift", [0, 0], targets: ["Storage"])
      ] ++
        for index <- 1..20 do
          CoverageFixtures.file("Sources/Feature#{index}.swift", [1, 1, 1], targets: ["Feature#{index}"])
        end

    CoverageFixtures.run_with_coverage(project, organization.account, files, %{git_commit_sha: "a"})
    order = fn lv, names -> Enum.sort_by(names, &(lv |> render() |> :binary.match(&1) |> elem(0))) end

    {:ok, lv, _html} = live(conn, base <> "/commits/a?tab=targets")
    assert order.(lv, ["Feature1", "Calculator", "Storage"]) == ["Storage", "Calculator", "Feature1"]
    assert has_element?(lv, "#coverage-targets-sort-by-label-portal", "Coverage")
    assert has_element?(lv, "#coverage-targets-table", "Feature1")
    refute has_element?(lv, "#coverage-targets-table", "Networking")

    {:ok, lv, _html} = live(conn, base <> "/commits/a?tab=targets&page=2")
    assert has_element?(lv, "#coverage-targets-table", "Networking")

    lv |> form("#coverage-targets-search-form", %{search: "net"}) |> render_change()
    assert_patch(lv, base <> "/commits/a?tab=targets&targets-search=net")
    assert has_element?(lv, "#coverage-targets-table", "Networking")
    refute has_element?(lv, "#coverage-targets-table", "Calculator")

    not_features = "filter_target_name_op=!%3D~&filter_target_name_val=feature"
    {:ok, lv, _html} = live(conn, base <> "/commits/a?tab=targets&#{not_features}")
    assert has_element?(lv, "#target_name", "Target name")
    refute has_element?(lv, "#coverage-targets-table", "Feature1")

    {:ok, lv, _html} =
      live(conn, base <> "/commits/a?tab=targets&targets-sort-by=name&targets-sort-order=desc&#{not_features}")

    assert order.(lv, ["Calculator", "Storage", "Networking"]) == ["Storage", "Networking", "Calculator"]

    {:ok, lv, _html} = live(conn, base <> "/commits/a?tab=targets&targets-search=missing")
    assert has_element?(lv, "#coverage-targets-table", "No target matches these filters")
  end

  test "searches and sorts the commit's files, least covered first by default", %{conn: conn, base: base} do
    order = fn lv, names -> Enum.sort_by(names, &(lv |> render() |> :binary.match(&1) |> elem(0))) end

    {:ok, lv, _html} = live(conn, base <> "/commits/b?tab=files")
    assert order.(lv, ["B.swift", "A.swift"]) == ["A.swift", "B.swift"]
    assert has_element?(lv, "#coverage-files-sort-by-label-portal", "File coverage")

    {:ok, lv, _html} = live(conn, base <> "/commits/b?tab=files&files-sort-by=coverage&files-sort-order=desc")
    assert order.(lv, ["A.swift", "B.swift"]) == ["B.swift", "A.swift"]

    lv |> form("#coverage-files-search-form", %{search: "b.swift"}) |> render_change()
    assert_patch(lv, base <> "/commits/b?files-search=b.swift&files-sort-by=coverage&files-sort-order=desc&tab=files")
    assert has_element?(lv, "#coverage-files-table", "B.swift")
    refute has_element?(lv, "#coverage-files-table", "A.swift")

    {:ok, lv, _html} = live(conn, base <> "/commits/b?tab=files&files-search=missing")
    assert has_element?(lv, "#coverage-files-table", "No file matches this search")
    refute has_element?(lv, "[data-part='empty-files']")
  end

  test "searches, filters and pages the commit's runs by cursor, most recent first", %{
    conn: conn,
    base: base,
    organization: organization,
    project: project,
    run: run
  } do
    now = NaiveDateTime.utc_now()

    widgets =
      CoverageFixtures.run_with_coverage(project, organization.account, [file("Sources/W.swift", [1, 1])], %{
        git_commit_sha: "b",
        scheme: "Widgets",
        partial: true,
        ran_at: NaiveDateTime.add(now, -3600)
      })

    kits =
      for index <- 1..20 do
        CoverageFixtures.run_with_coverage(project, organization.account, [file("Sources/K#{index}.swift", [0, 1])], %{
          git_commit_sha: "b",
          scheme: "Kit#{index}",
          ran_at: NaiveDateTime.add(now, -7200 - index)
        })
      end

    href = fn run -> "#coverage-runs-table a[href*='/tests/test-runs/#{run.id}?from=']" end

    {:ok, lv, _html} = live(conn, base <> "/commits/b?tab=runs")
    rows = lv |> element("#coverage-runs-table") |> render()
    assert :binary.match(rows, "Widgets") < :binary.match(rows, "Kit1<")
    refute has_element?(lv, "#coverage-runs-sort-by")
    assert has_element?(lv, href.(widgets))
    refute has_element?(lv, href.(List.last(kits)))
    refute has_element?(lv, "#coverage-runs-table", "Kit20")

    lv |> element("[data-part='runs-table'] a", "Next") |> render_click()
    assert has_element?(lv, href.(List.last(kits)))
    refute has_element?(lv, href.(widgets))

    lv |> element("[data-part='runs-table'] a", "Prev") |> render_click()
    assert has_element?(lv, href.(widgets))

    lv |> form("#coverage-runs-search-form", %{search: "widg"}) |> render_change()
    assert has_element?(lv, href.(widgets))
    refute has_element?(lv, href.(run))

    {:ok, lv, _html} = live(conn, base <> "/commits/b?tab=runs&filter_run_kind_op=%3D%3D&filter_run_kind_val=partial")
    assert has_element?(lv, "#run_kind", "Run")
    assert has_element?(lv, href.(widgets))
    refute has_element?(lv, href.(run))

    {:ok, lv, _html} = live(conn, base <> "/commits/b?tab=runs&filter_run_kind_op=!%3D&filter_run_kind_val=partial")
    assert has_element?(lv, href.(run))
    refute has_element?(lv, href.(widgets))

    {:ok, lv, _html} = live(conn, base <> "/commits/b?tab=runs&filter_run_scheme_op=%3D%3D&filter_run_scheme_val=App")
    assert has_element?(lv, href.(run))
    refute has_element?(lv, href.(widgets))

    {:ok, lv, _html} = live(conn, base <> "/commits/b?tab=runs&runs-search=missing")
    assert has_element?(lv, "#coverage-runs-table", "No run matches these filters")
  end

  test "lists the runs selective testing skipped whole as Partial, on the commit and on its branch, and not those with coverage off",
       %{
         conn: conn,
         base: base,
         organization: organization,
         project: project,
         run: run
       } do
    # Selective testing hit every target, so the run measured nothing and has no coverage row.
    unmeasured = fn attrs ->
      CoverageFixtures.run_with_coverage(
        project,
        organization.account,
        [],
        Map.merge(%{git_commit_sha: "b", xcode_coverage: nil, recompute: false}, attrs)
      )
    end

    skipped = unmeasured.(%{scheme: "Acceptance", coverage_enabled: true})
    # Another pipeline's job, not set up to collect coverage, is not the coverage's.
    off = unmeasured.(%{scheme: "Deploy", coverage_enabled: false})
    href = fn run -> "#coverage-runs-table a[href*='/tests/test-runs/#{run.id}?from=']" end

    {:ok, lv, _html} = live(conn, base <> "/commits/b?tab=runs")
    assert has_element?(lv, "#coverage-run-kind-#{skipped.id}", "Partial")
    assert has_element?(lv, "#coverage-run-kind-#{run.id}", "Full")
    # The run's own coverage, not the commit's: it measured nothing.
    assert has_element?(lv, "#coverage-runs-table thead", "Run coverage")
    assert lv |> element("#coverage-runs-table tr", "Acceptance") |> render() =~ "0.0%"
    refute has_element?(lv, href.(off))

    {:ok, lv, _html} = live(conn, base <> "/commits/b?tab=runs&filter_run_kind_op=%3D%3D&filter_run_kind_val=partial")
    assert has_element?(lv, href.(skipped))
    refute has_element?(lv, href.(run))

    # The Scheme filter offers a skipped run's scheme.
    {:ok, lv, _html} =
      live(conn, base <> "/commits/b?tab=runs&filter_run_scheme_op=%3D%3D&filter_run_scheme_val=Acceptance")

    assert has_element?(lv, href.(skipped))
    refute has_element?(lv, href.(run))

    {:ok, lv, _html} = live(conn, base <> "/branches/main?tab=runs")
    assert has_element?(lv, "#coverage-run-kind-#{skipped.id}", "Partial")
    assert has_element?(lv, href.(run))
    refute has_element?(lv, href.(off))
  end

  test "names Mix runs and their Command filter options after the command", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    project = project |> Ecto.Changeset.change(build_system: :mix) |> Tuist.Repo.update!()
    now = NaiveDateTime.utc_now()

    for {scheme, offset} <- [{"", -600}, {"clickhouse-current", -300}] do
      CoverageFixtures.run_with_coverage(project, organization.account, [file("lib/a.ex", [1, 0])], %{
        git_commit_sha: "c",
        build_system: "mix",
        scheme: scheme,
        ran_at: NaiveDateTime.add(now, offset)
      })
    end

    path = ~p"/#{organization.account.name}/#{project.name}/tests/coverage/commits/c"

    labels = fn lv ->
      lv
      |> element("#coverage-runs-table")
      |> render()
      |> Floki.parse_fragment!()
      |> Floki.find("tbody tr td:first-child [data-part='label']")
      |> Enum.map(&(&1 |> Floki.text() |> String.trim()))
    end

    {:ok, lv, _html} = live(conn, path <> "?tab=runs")
    assert labels.(lv) == ["mix test · clickhouse-current", "mix test"]

    {:ok, lv, _html} =
      live(conn, path <> "?tab=runs&filter_run_scheme_op=%3D%3D&filter_run_scheme_val=clickhouse-current")

    assert has_element?(
             lv,
             "[data-part='item'][data-value='clickhouse-current'][data-label='mix test · clickhouse-current']"
           )

    assert labels.(lv) == ["mix test · clickhouse-current"]
  end

  test "opens a file of the commit on its own page, at that commit", %{conn: conn, base: base} do
    {:ok, lv, _html} = live(conn, base <> "/commits/b?tab=files")
    from = URI.encode_www_form("#{base}/commits/b?tab=files")
    assert has_element?(lv, "#coverage-files-table a[href='#{base}/files/Sources/A.swift?commit=b&from=#{from}']")

    {:ok, lv, _html} = live(conn, base <> "/files/Sources/A.swift?commit=b&from=#{from}")
    assert has_element?(lv, "[data-part='back-button'][href='#{base}/commits/b?tab=files']", "Commit b")
    assert has_element?(lv, "#coverage-file-page [data-part='badges'] [data-part='commit']", "b")
    assert has_element?(lv, "[data-part='file-summary-card']", "Analytics")
    assert has_element?(lv, "#widget-coverage-file-percentage", "50.0%")
    assert has_element?(lv, "#widget-coverage-file-lines", "2 / 4")
    refute has_element?(lv, "#coverage-chart")
    refute has_element?(lv, "#coverage-branch-dropdown")
    refute has_element?(lv, "#coverage-date-range-picker")

    # It links to the same file without a commit, on the default branch.
    assert has_element?(lv, "[data-part='file-link'][href='#{base}/files/Sources/A.swift']", "File: A.swift")

    # Without `from` it leads to the commit's files.
    {:ok, lv, _html} = live(conn, base <> "/files/Sources/A.swift?commit=b")
    assert has_element?(lv, "[data-part='back-button'][href='#{base}/commits/b?tab=files']", "Commit b")

    {:ok, lv, _html} = live(conn, base <> "/files/Sources/Missing.swift?commit=b")
    assert has_element?(lv, "[data-part='file-empty']", "Commit b has no coverage for this file")
  end

  test "is not found for a commit without coverage", %{conn: conn, base: base} do
    assert_raise NotFoundError, fn -> live(conn, base <> "/commits/nothing") end
  end

  describe "a branch" do
    test "reads as its head commit, with its trend over the period, its commits and its runs", %{
      conn: conn,
      base: base,
      run: run,
      project: project
    } do
      # Its chart reads complete commits only, as the Code Coverage page's does.
      {:ok, lv, _html} = live(conn, base <> "/branches/main")
      refute has_element?(lv, "#coverage-chart")

      Commits.signal_complete(project, "b")
      {:ok, lv, _html} = live(conn, base <> "/branches/main")
      chart = lv |> element("#coverage-chart") |> render()
      assert chart =~ "&quot;dateFormat&quot;:&quot;minute&quot;"
      # A point opens its commit, leading back to the branch.
      assert chart =~ "/tests/coverage/commits/b?from=#{URI.encode_www_form("#{base}/branches/main")}"

      assert has_element?(lv, "h1[aria-label='Branch main']", "main")
      assert has_element?(lv, "[data-part='kind'][data-kind='branch']")
      # Only a commit's page says whether its pipeline finished.
      refute has_element?(lv, "#coverage-detail [data-part='status']")
      assert has_element?(lv, "#widget-coverage", "66.7%")
      assert has_element?(lv, "#coverage-chart")
      assert has_element?(lv, "[data-part='analytics'] #coverage-analytics-date-range-picker")
      refute has_element?(lv, "[data-part='analytics']", "Default Branch Analytics: main")
      assert render(lv) =~ "?tab=commits"

      {:ok, lv, _html} = live(conn, base <> "/branches/main?tab=commits")
      assert has_element?(lv, "[data-part='commits-table'] .tuist-pagination button[disabled]", "Prev")
      assert has_element?(lv, "#coverage-commits-table thead", "Change")
      from = URI.encode_www_form("#{base}/branches/main?tab=commits")
      assert has_element?(lv, "#coverage-commits-table a[href$='/tests/coverage/commits/b?from=#{from}']")

      # The commit, and a file of it, lead back to the branch as it was.
      {:ok, lv, _html} = live(conn, base <> "/commits/b?from=#{from}")
      assert has_element?(lv, "[data-part='back-button'][href='#{base}/branches/main?tab=commits']", "Branch main")

      {:ok, lv, _html} = live(conn, base <> "/files/Sources/A.swift?commit=b&from=#{from}")
      assert has_element?(lv, "[data-part='back-button'][href='#{base}/branches/main?tab=commits']", "Branch main")

      # Anywhere else is not somewhere to lead back to.
      {:ok, lv, _html} = live(conn, base <> "/commits/b?from=" <> URI.encode_www_form("https://example.com/x"))
      assert has_element?(lv, "[data-part='back-button'][href='#{base}']", "Code Coverage")

      {:ok, lv, _html} = live(conn, base <> "/branches/main?tab=runs")
      assert has_element?(lv, "#coverage-runs-table a[href*='/tests/test-runs/#{run.id}?from=']")
    end

    test "opens its files on their own page, over the branch and the period shown", %{
      conn: conn,
      base: base,
      organization: organization,
      project: project
    } do
      CoverageFixtures.run_with_coverage(project, organization.account, [file("Sources/A.swift", [1, 0, 0, 0])], %{
        git_commit_sha: "a",
        ran_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -3600)
      })

      for sha <- ~w(a b), do: Commits.signal_complete(project, sha)
      %{points: points} = History.trend_points(project, "main")

      assert Enum.map(History.file_points(project, "Sources/A.swift", points), &{&1.git_commit_sha, &1.coverage}) ==
               [{"a", 25.0}, {"b", 50.0}]

      {:ok, lv, _html} = live(conn, base <> "/branches/main?tab=files&coverage-date-range=last-7-days")

      href =
        lv
        |> element("#coverage-files-table")
        |> render()
        |> Floki.parse_fragment!()
        |> Floki.attribute("a[href*='/files/Sources/A.swift']", "href")
        |> List.first()

      assert URI.decode_query(URI.parse(href).query) == %{
               "branch" => "main",
               "coverage-date-range" => "last-7-days",
               "from" => base <> "/branches/main?coverage-date-range=last-7-days&tab=files"
             }
    end

    test "is found by a name with slashes, encoded or not", %{
      conn: conn,
      base: base,
      organization: organization,
      project: project
    } do
      CoverageFixtures.run_with_coverage(project, organization.account, [file("Sources/A.swift", [1, 0])], %{
        git_commit_sha: "f",
        git_branch: "feature/widgets"
      })

      {:ok, lv, _html} = live(conn, base <> "/branches/feature/widgets")
      assert has_element?(lv, "h1[aria-label='Branch feature/widgets']", "feature/widgets")

      {:ok, lv, _html} = live(conn, base <> "/branches/feature%2Fwidgets")
      assert has_element?(lv, "h1[aria-label='Branch feature/widgets']", "feature/widgets")
    end
  end

  test "a commit has no commits tab of its own", %{conn: conn, base: base} do
    {:ok, lv, _html} = live(conn, base <> "/commits/b")
    refute render(lv) =~ "tab=commits"

    {:ok, lv, _html} = live(conn, base <> "/commits/b?tab=commits")
    assert has_element?(lv, "[data-part='summary-card']")
  end

  test "is not found for a branch without coverage", %{conn: conn, base: base} do
    assert_raise NotFoundError, fn -> live(conn, base <> "/branches/nothing") end
  end

  describe "a pull request" do
    setup %{organization: organization, project: project} do
      yesterday = DateTime.add(DateTime.utc_now(), -1, :day)

      CoverageFixtures.seed_history(organization.account, [
        CoverageFixtures.commit("p1", ["b"], 2, yesterday),
        CoverageFixtures.commit("p2", ["p1"], 3, yesterday)
      ])

      pull_request_run = fn sha, number, files, minutes_ago ->
        CoverageFixtures.run_with_coverage(project, organization.account, files, %{
          git_commit_sha: sha,
          git_branch: "feature",
          git_ref: "refs/pull/#{number}/merge",
          is_pull_request: true,
          pull_request_number: number,
          base_branch: "main",
          ran_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -60 * minutes_ago)
        })
      end

      %{pull_request_run: pull_request_run}
    end

    test "opens on its commits while its head commit is in progress, and on its overview once complete", %{
      conn: conn,
      base: base,
      project: project,
      run: run,
      pull_request_run: pull_request_run
    } do
      pull_request_run.("p1", 7, [file("Sources/A.swift", [1, 0, 0, 0])], 10)
      Commits.signal_complete(project, "p1")
      p2_run = pull_request_run.("p2", 7, [file("Sources/A.swift", [1, 1, 1, 0])], 5)

      {:ok, lv, _html} = live(conn, base <> "/pulls/7")
      assert has_element?(lv, "h1[aria-label='Pull request #7']", "#7")
      assert has_element?(lv, "[data-part='kind'][data-kind='pull_request']")
      refute has_element?(lv, "[data-part='analytics']")

      # Its commits are the pull request's own, not the base branch's.
      from = URI.encode_www_form("#{base}/pulls/7")
      assert has_element?(lv, "#coverage-commits-table a[href$='/tests/coverage/commits/p2?from=#{from}']")
      assert has_element?(lv, "#coverage-commits-table a[href$='/tests/coverage/commits/p1?from=#{from}']")
      refute has_element?(lv, "#coverage-commits-table a[href*='/tests/coverage/commits/b?']")
      # Read from its ref, in the repository's order.
      refute has_element?(lv, "#coverage-commits-time-order")

      # The commit leads back to the pull request.
      {:ok, commit_lv, _html} = live(conn, base <> "/commits/p2?from=#{from}")
      assert has_element?(commit_lv, "[data-part='back-button'][href='#{base}/pulls/7']", "Pull request #7")

      Commits.signal_complete(project, "p2")
      {:ok, lv, _html} = live(conn, base <> "/pulls/7")
      refute has_element?(lv, "#coverage-commits-table")
      assert has_element?(lv, "#widget-coverage", "75.0%")
      chart = lv |> element("#coverage-chart") |> render()
      assert chart =~ "/tests/coverage/commits/p2?from=#{from}"

      # An explicit tab is kept, and its runs are the pull request's only.
      {:ok, lv, _html} = live(conn, base <> "/pulls/7?tab=runs")
      assert has_element?(lv, "#coverage-runs-table a[href*='/tests/test-runs/#{p2_run.id}?from=']")
      refute has_element?(lv, "#coverage-runs-table a[href*='/tests/test-runs/#{run.id}?from=']")
    end

    test "falls back to the commits whose runs named it when its ref owns none", %{
      conn: conn,
      base: base,
      pull_request_run: pull_request_run
    } do
      # A commit outside the recorded history advances no ref.
      pull_request_run.("unknown", 8, [file("Sources/A.swift", [1, 1])], 5)

      {:ok, lv, _html} = live(conn, base <> "/pulls/8")
      assert has_element?(lv, "h1[aria-label='Pull request #8']")
      assert has_element?(lv, "#coverage-commits-table a[href*='/tests/coverage/commits/unknown?']")
      assert has_element?(lv, "#coverage-commits-time-order")
    end

    test "is not found without coverage or with a number that isn't one", %{conn: conn, base: base} do
      assert_raise NotFoundError, fn -> live(conn, base <> "/pulls/7") end
      assert_raise NotFoundError, fn -> live(conn, base <> "/pulls/seven") end
    end
  end
end
