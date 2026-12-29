defmodule TuistWeb.TestSelectionsLiveTest do
  use TuistTestSupport.Cases.ConnCase, async: false
  use TuistTestSupport.Cases.LiveCase
  use TuistTestSupport.Cases.StubCase, dashboard_project: true
  use Mimic

  import Phoenix.LiveViewTest

  alias Tuist.Tests.RunSelections
  alias TuistTestSupport.Fixtures.CommandEventsFixtures
  alias TuistTestSupport.Fixtures.RunsFixtures
  alias TuistTestSupport.Fixtures.ShardsFixtures
  alias TuistTestSupport.Fixtures.TestSelectionFixtures
  alias TuistTestSupport.Fixtures.XcodeFixtures
  alias TuistWeb.Errors.NotFoundError

  @sha "a1b2c3d4e5f6a7b8"

  defp selection(project, attrs \\ []) do
    {coverage_evidence, attrs} = Keyword.pop(attrs, :coverage_evidence)
    {is_ci, attrs} = Keyword.pop(attrs, :is_ci, true)
    load = UUIDv7.generate()
    refresh = UUIDv7.generate()

    TestSelectionFixtures.baseline_fixture(
      project_id: project.id,
      tests: [
        %{test_case_id: load, module_name: "SearchTests", suite_name: "SearchViewModelTests", name: "test_load()"},
        %{test_case_id: refresh, module_name: "AuthTests", suite_name: "SessionTests", name: "test_refresh()"},
        %{test_case_id: UUIDv7.generate(), module_name: "BillingTests", suite_name: "InvoiceTests", name: "test_total()"}
      ]
    )

    run =
      TestSelectionFixtures.run_fixture(
        Keyword.merge(
          [
            project_id: project.id,
            commit_sha: @sha,
            requested_modules: ["SearchTests", "AuthTests"],
            skipped_modules: %{"BillingTests" => 2},
            rules_version: "2026-11-01",
            rule_trace: [
              %{rule: "tracked_files", selected: 0, skipped: 0, verdict: "continue"},
              %{rule: "impacted", selected: 1, skipped: 0, verdict: "continue"},
              %{rule: "unaffected", selected: 0, skipped: 1, verdict: "done"}
            ],
            selected: [
              %{
                test_case_id: load,
                module_name: "SearchTests",
                suite_name: "SearchViewModelTests",
                name: "test_load()",
                matched_path: "Sources/Search/SearchViewModel.swift",
                files: ["Sources/Networking/APIClient.swift", "Sources/Search/SearchViewModel.swift"]
              }
            ],
            skipped: [
              %{test_case_id: refresh, module_name: "AuthTests", suite_name: "SessionTests", name: "test_refresh()"}
            ]
          ],
          Keyword.delete(attrs, :load_status)
        )
      )

    {:ok, test_run} =
      RunsFixtures.test_fixture(
        project_id: project.id,
        git_commit_sha: @sha,
        scheme: "App",
        test_impact_run_id: run.id,
        coverage_evidence: coverage_evidence,
        is_ci: is_ci,
        test_modules: []
      )

    load_run =
      RunsFixtures.test_case_run_fixture(
        project_id: project.id,
        test_run_id: test_run.id,
        test_case_id: load,
        module_name: "SearchTests",
        suite_name: "SearchViewModelTests",
        name: "test_load()",
        status: Keyword.get(attrs, :load_status, 0)
      )

    TestSelectionFixtures.diff_fixture(
      project_id: project.id,
      commit_sha: @sha,
      changed_files: [
        %{path: "Sources/Search/SearchViewModel.swift"},
        %{path: "Sources/Search/SearchFilter.swift", status: "A"},
        %{path: "App/Project.swift"}
      ]
    )

    RunSelections.record(project.id, [test_run.id])

    %{run: run, test_run: test_run, load_run: load_run, refresh: refresh}
  end

  describe "the Test Selection page" do
    test "shows the period's figures and lists the selection runs", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      selection(project)

      {:ok, lv, _html} = live(conn, ~p"/#{organization.account.name}/#{project.name}/tests/test-selection")
      render_async(lv)

      refute has_element?(lv, "#widget-selected")
      refute has_element?(lv, "#widget-skipped")
      assert has_element?(lv, "#widget-skip-rate", "75.0%")
      # Hashing skipped modules too, so the description splits the rate.
      assert render(lv) =~ "Skipped by coverage: 25.0%. Skipped by module hash: 50.0%."
      assert has_element?(lv, "#test-selection-runs-table", "1 / 4")
      assert has_element?(lv, "#test-selection-runs-table", "a1b2c3d")
      assert has_element?(lv, "#test-selection-runs-table", "feature/search")
    end

    test "shows CI's runs by default, and local or any runs on choosing them", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      selection(project, git_branch: "ci-branch")
      selection(project, git_branch: "local-branch", is_ci: false)
      path = ~p"/#{organization.account.name}/#{project.name}/tests/test-selection"

      for {query, ci?, local?, runs} <- [
            {"", true, false, "1"},
            {"?analytics-environment=local", false, true, "1"},
            {"?analytics-environment=any", true, true, "2"}
          ] do
        {:ok, lv, _html} = live(conn, path <> query)
        render_async(lv)

        assert has_element?(lv, "#test-selection-runs-table", "ci-branch") == ci?
        assert has_element?(lv, "#test-selection-runs-table", "local-branch") == local?
        assert has_element?(lv, "#widget-runs", runs)
      end
    end

    test "shows a fallback that found a baseline like any selection", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      selection(project,
        outcome: "fallback",
        reason: "tracked_file_changed",
        requested_count: 4,
        selected_count: 2,
        skipped_count: 2
      )

      {:ok, lv, _html} = live(conn, ~p"/#{organization.account.name}/#{project.name}/tests/test-selection")

      assert has_element?(lv, "#test-selection-runs-table", "2 / 4")
      assert has_element?(lv, "#test-selection-runs-table", "50.0%")
      refute has_element?(lv, "#test-selection-runs-table", "Tracked file changed")
    end

    test "counts tests for a fallback with a baseline, even one that stored no counts", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      selection(project, outcome: "fallback", reason: "diff_too_large")

      {:ok, lv, _html} = live(conn, ~p"/#{organization.account.name}/#{project.name}/tests/test-selection")

      assert has_element?(lv, "#test-selection-runs-table", "0 / 0")
      assert has_element?(lv, "#test-selection-runs-table", "0.0%")
      refute has_element?(lv, "#test-selection-runs-table", "modules")
    end

    test "opens a run's test run on its Selective Testing tab", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      %{test_run: test_run} = selection(project)

      path = ~p"/#{organization.account.name}/#{project.name}/tests/test-selection"
      {:ok, lv, _html} = live(conn, path)

      # The test run's back button returns to this page.
      run_href =
        ~p"/#{organization.account.name}/#{project.name}/tests/test-runs/#{test_run.id}" <>
          "?tab=test-optimizations&from=" <> URI.encode_www_form(path)

      assert has_element?(lv, "#test-selection-runs-table a[href='#{run_href}']")
    end

    test "counts modules for a fallback to selective testing that found no baseline", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      selection(project, outcome: "fallback", reason: "history_unavailable", baseline_sha: nil)

      {:ok, lv, _html} =
        live(conn, ~p"/#{organization.account.name}/#{project.name}/tests/test-selection")

      refute has_element?(lv, "#test-selection-runs-fallback-dropdown")
      assert has_element?(lv, "#test-selection-runs-table", "History too shallow")
      assert has_element?(lv, "#test-selection-runs-table", "2 / 3 modules")
      assert has_element?(lv, "#test-selection-runs-table", "33.3%")

      {:ok, lv, _html} =
        live(conn, ~p"/#{organization.account.name}/#{project.name}/tests/test-selection?search=main")

      refute has_element?(lv, "#test-selection-runs-table")
      assert has_element?(lv, "[data-part='empty-runs']")
    end

    test "shows a Mix project's runs, named by their command as the Test Runs page names them", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      project |> Ecto.Changeset.change(build_system: :mix) |> Tuist.Repo.update!()

      %{test_run: test_run} =
        selection(project, build_system: "mix", build_context: %{"app" => "my_app", "scheme" => "postgres"})

      {:ok, lv, _html} = live(conn, ~p"/#{organization.account.name}/#{project.name}/tests/test-selection")

      assert has_element?(lv, "#test-selection-runs-table", "mix test · postgres")
      refute has_element?(lv, "#test-selection-runs-table", "my_app")

      assert has_element?(
               lv,
               "#test-selection-runs-table a[href*='/tests/test-runs/#{test_run.id}?tab=test-optimizations&from=']"
             )
    end

    test "shows a Gradle project's runs, named by their root project", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      project |> Ecto.Changeset.change(build_system: :gradle) |> Tuist.Repo.update!()

      %{test_run: test_run} = selection(project, build_system: "gradle", build_context: %{"scheme" => "jadx"})

      {:ok, lv, _html} = live(conn, ~p"/#{organization.account.name}/#{project.name}/tests/test-selection")

      assert has_element?(lv, "#test-selection-runs-table", "jadx")

      assert has_element?(
               lv,
               "#test-selection-runs-table a[href*='/tests/test-runs/#{test_run.id}?tab=test-optimizations&from=']"
             )
    end

    test "is not found for a project whose build system doesn't select", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      project |> Ecto.Changeset.change(build_system: :bazel) |> Tuist.Repo.update!()

      assert_raise NotFoundError, fn ->
        live(conn, ~p"/#{organization.account.name}/#{project.name}/tests/test-selection")
      end
    end
  end

  describe "a test run's selection tabs" do
    test "shows the selection's figures and tests", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      %{test_run: test_run, load_run: load_run, refresh: refresh} = selection(project)
      path = ~p"/#{organization.account.name}/#{project.name}/tests/test-runs/#{test_run.id}"

      {:ok, lv, _html} = live(conn, path <> "?tab=test-optimizations")

      assert has_element?(lv, "#widget-selection-selected", "1 / 4")
      assert has_element?(lv, "#widget-selection-skipped", "3")
      refute has_element?(lv, "#widget-selection-skipped", "3 / 4")
      assert has_element?(lv, "#widget-selection-skip-rate", "75.0%")
      assert has_element?(lv, "#widget-selection-skipped-modules", "1 / 3")
      refute has_element?(lv, "#widget-selection-not-affected")
      refute has_element?(lv, "#widget-selection-not-run")
      refute has_element?(lv, "#selection-flag-dropdown")
      assert has_element?(lv, "[data-part='coverage-selection']", "0f0f0f0")
      refute has_element?(lv, "[data-part='coverage-selection']", "Changed since the baseline")

      rows =
        lv
        |> element("#selection-tests-table")
        |> render()
        |> Floki.parse_fragment!()
        |> Floki.find("tbody tr")
        |> Enum.map(&(&1 |> Floki.text() |> String.replace(~r/\s+/, " ") |> String.trim()))

      assert [first, second, third] = rows
      assert first =~ "test_load()"
      assert first =~ "Selected"
      refute first =~ "Passed"
      refute first =~ "Skipped in code"
      assert second =~ "test_refresh()"
      assert second =~ "No executed file changed"
      assert third =~ "test_total()"
      assert third =~ "Module skipped"

      assert has_element?(
               lv,
               "#selection-tests-table a[href*='/tests/test-cases/runs/#{load_run.id}?tab=selective-testing&from=']"
             )

      # A skipped test never ran in the test run, and opens its part in it.
      assert has_element?(
               lv,
               "#selection-tests-table a[href*='/tests/test-runs/#{test_run.id}/test-cases/#{refresh}?from=']"
             )
    end

    test "badges a selected test the run reported skipped as skipped in code", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      # The decision selected test_load(); the run reported it skipped, so the
      # test skipped itself, and its reason stays the rule that selected it.
      %{test_run: test_run} = selection(project, load_status: 2)
      path = ~p"/#{organization.account.name}/#{project.name}/tests/test-runs/#{test_run.id}"

      {:ok, lv, _html} = live(conn, path <> "?tab=test-optimizations")

      badged =
        lv
        |> element("#selection-tests-table")
        |> render()
        |> Floki.parse_fragment!()
        |> Floki.find("tbody tr")
        |> Enum.map(&Floki.text/1)
        |> Enum.filter(&(&1 =~ "Skipped in code"))

      # Only the selected test is badged, not the one coverage skipped.
      assert [row] = badged
      assert row =~ "test_load()"
    end

    test "searches the selection's tests", %{conn: conn, organization: organization, project: project} do
      %{test_run: test_run} = selection(project)
      path = ~p"/#{organization.account.name}/#{project.name}/tests/test-runs/#{test_run.id}"
      {:ok, lv, _html} = live(conn, path <> "?tab=test-optimizations")

      lv |> form("#search-selection-tests-form", %{search: "test_load"}) |> render_change()

      assert assert_patch(lv) =~ path <> "?"
      assert has_element?(lv, "#selection-tests-table", "test_load()")
      refute has_element?(lv, "#selection-tests-table", "test_refresh()")
    end

    test "shows the modules, changed files, config and debug tabs", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      stub(Tuist.Accounts, :tuist_operator?, fn _user -> true end)
      %{run: run, test_run: test_run} = selection(project)
      plan = ShardsFixtures.shard_plan_fixture(project_id: project.id, granularity: "suite", test_impact_run_id: run.id)

      ShardsFixtures.shard_plan_test_suite_fixture(
        shard_plan_id: plan.id,
        project_id: project.id,
        module_name: "SearchTests",
        test_suite_name: "SearchViewModelTests"
      )

      path =
        ~p"/#{organization.account.name}/#{project.name}/tests/test-runs/#{test_run.id}?tab=test-optimizations"

      {:ok, lv, _html} = live(conn, path)

      tabs =
        lv
        |> element("[data-part='coverage-selection']")
        |> render()
        |> Floki.parse_fragment!()
        |> Floki.find("a")
        |> Enum.map(&Floki.text/1)
        |> Enum.map(&String.trim/1)
        |> Enum.filter(&(&1 =~ ~r/^(Tests|Modules|Changed files|Shards) \(|^(Config|Debug)$/))

      assert [tests, modules, files, config, debug] = tabs
      assert tests == "Tests (4)"
      assert modules =~ "Modules"
      assert files =~ "Changed files"
      assert config == "Config"
      assert debug == "Debug"

      {:ok, lv, _html} = live(conn, path <> "&selection-tab=files")
      assert has_element?(lv, "#selection-files-table", "SearchViewModel.swift")
      assert has_element?(lv, "#selection-files-table", "Tracked")
      # The diff stores the letter `git diff --raw` reports.
      assert has_element?(lv, "#selection-files-table tr", "SearchFilter.swift")
      assert lv |> element("#selection-files-table tr", "SearchFilter.swift") |> render() =~ "Added"
      assert lv |> element("#selection-files-table tr", "SearchViewModel.swift") |> render() =~ "Modified"

      {:ok, lv, _html} = live(conn, path <> "&selection-tab=config")
      assert has_element?(lv, "#selection-tracked-files-table tr", "**/Package.resolved")
      assert lv |> element("#selection-tracked-files-table tr", "**/Package.resolved") |> render() =~ "Tuist default"

      {:ok, lv, _html} = live(conn, path <> "&selection-tab=modules")
      assert has_element?(lv, "#selection-modules-table", "AuthTests")
      assert has_element?(lv, "#selection-skipped-modules-table", "BillingTests")
      assert render(lv) =~ "Modules (3)"

      {:ok, lv, _html} = live(conn, path <> "&selection-tab=debug")
      refute has_element?(lv, "[data-part='selection-debug-card']", "Rules version")
      assert has_element?(lv, "#selection-rule-trace-table", "unaffected")
      assert has_element?(lv, "#selection-rule-trace-table", "done")
      refute has_element?(lv, "#selection-reason")
    end

    test "shows a fallback's reason and matched path in Debug", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      stub(Tuist.Accounts, :tuist_operator?, fn _user -> true end)

      %{test_run: test_run} =
        selection(project,
          outcome: "fallback",
          reason: "tracked_file_changed",
          matched_path: "Package.resolved",
          rule_trace: [%{rule: "tracked_files", selected: 0, skipped: 0, verdict: "abort"}]
        )

      {:ok, lv, _html} =
        live(
          conn,
          ~p"/#{organization.account.name}/#{project.name}/tests/test-runs/#{test_run.id}?tab=test-optimizations&selection-tab=debug"
        )

      assert has_element?(lv, "#selection-reason", "Tracked file changed (tracked_file_changed)")
      assert has_element?(lv, "#selection-matched-path", "Package.resolved")
      assert has_element?(lv, "#selection-rule-trace-table", "abort")
    end

    test "shows the module-level selection's hits next to the selection's modules", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      %{test_run: test_run} = selection(project)

      command_event =
        CommandEventsFixtures.command_event_fixture(project_id: project.id, test_run_id: test_run.id, name: "test")

      graph = XcodeFixtures.xcode_graph_fixture(command_event_id: command_event.id)
      xcode_project = XcodeFixtures.xcode_project_fixture(xcode_graph_id: graph.id)

      for {name, hit} <- [{"AuthTests", :miss}, {"CoreTests", :remote}] do
        XcodeFixtures.xcode_target_fixture(
          xcode_project_id: xcode_project.id,
          name: name,
          selective_testing_hash: "#{name}-hash",
          selective_testing_hit: hit
        )
      end

      path = ~p"/#{organization.account.name}/#{project.name}/tests/test-runs/#{test_run.id}"

      {:ok, lv, _html} = live(conn, path <> "?tab=test-optimizations&selection-tab=modules")

      assert has_element?(lv, "[data-part='coverage-selection'] #selective-testing-table")
      refute has_element?(lv, "#selection-modules-table")
      refute has_element?(lv, "[data-part='optimization-summary']")

      [auth, core] =
        lv
        |> element("#selective-testing-table")
        |> render()
        |> Floki.parse_fragment!()
        |> Floki.find("tbody tr")
        |> Enum.map(&(&1 |> Floki.text() |> String.replace(~r/\s+/, " ")))
        |> Enum.filter(&(&1 =~ "-hash"))

      assert auth =~ "AuthTests"
      assert auth =~ "Missed"
      assert auth =~ "0 / 1"
      assert core =~ "CoreTests"
      assert core =~ "Remote"
      assert core =~ "–"
    end

    test "shows only module hashing's table for a run that counted no tests", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      %{test_run: test_run} =
        selection(project,
          requested_modules: [],
          skipped_modules: %{"AuthTests" => 0, "CoreTests" => 0},
          baseline_sha: nil,
          selected: [],
          rule_trace: [],
          requested_count: 0
        )

      command_event =
        CommandEventsFixtures.command_event_fixture(project_id: project.id, test_run_id: test_run.id, name: "test")

      graph = XcodeFixtures.xcode_graph_fixture(command_event_id: command_event.id)
      xcode_project = XcodeFixtures.xcode_project_fixture(xcode_graph_id: graph.id)

      for name <- ["AuthTests", "CoreTests"] do
        XcodeFixtures.xcode_target_fixture(
          xcode_project_id: xcode_project.id,
          name: name,
          selective_testing_hash: "#{name}-hash",
          selective_testing_hit: :local
        )
      end

      path = ~p"/#{organization.account.name}/#{project.name}/tests/test-runs/#{test_run.id}"

      {:ok, lv, _html} = live(conn, path <> "?tab=test-optimizations")

      assert has_element?(lv, "[data-part='selective-testing'] #selective-testing-table")
      refute has_element?(lv, "[data-part='coverage-selection']")
      assert has_element?(lv, "[data-part='optimization-summary']")
    end

    test "keeps the selection for a run that counted no tests and has no module hashes", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      %{test_run: test_run} =
        selection(project,
          requested_modules: [],
          skipped_modules: %{"AuthTests" => 0},
          baseline_sha: nil,
          selected: [],
          rule_trace: [],
          requested_count: 0
        )

      path = ~p"/#{organization.account.name}/#{project.name}/tests/test-runs/#{test_run.id}"

      {:ok, lv, _html} = live(conn, path <> "?tab=test-optimizations")

      assert has_element?(lv, "[data-part='coverage-selection']")
    end

    test "shows a fallback that found its baseline as a selection", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      %{test_run: test_run} =
        selection(project,
          outcome: "fallback",
          reason: "tracked_file_changed",
          matched_path: "App/Project.swift",
          selected: [],
          requested_count: 4,
          selected_count: 2,
          skipped_count: 2
        )

      {:ok, lv, _html} =
        live(
          conn,
          ~p"/#{organization.account.name}/#{project.name}/tests/test-runs/#{test_run.id}?tab=test-optimizations"
        )

      refute has_element?(lv, "#test-selection-fallback")
      assert has_element?(lv, "#widget-selection-selected", "2 / 4")
      assert has_element?(lv, "#selection-tests-table", "Tracked file changed")
      refute has_element?(lv, "#selection-tests-table", "Project.swift")
    end

    test "says what the run policy decided and why, with the rule that decided it", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      rules = [%{"branches" => ["{default_branch}"], "mode" => "auto"}, %{"branches" => ["*"], "mode" => "select"}]

      %{test_run: recorded} =
        selection(project,
          outcome: "fallback",
          reason: "run_policy_all_tests",
          selected: [],
          requested_count: 4,
          selected_count: 4,
          skipped_modules: %{},
          policy: %{
            "rules" => rules,
            "position" => 1,
            "mode" => "auto",
            "tests" => "all",
            "coverage" => "test",
            "reason" => "baseline_diverged",
            "measured_files" => 40,
            "changed_files" => 5
          }
        )

      {:ok, lv, _html} =
        live(
          conn,
          ~p"/#{organization.account.name}/#{project.name}/tests/test-runs/#{recorded.id}?tab=test-optimizations"
        )

      assert has_element?(lv, "#test-selection-policy", "Ran every test and recorded what each one executed")
      assert has_element?(lv, "#test-selection-policy", "5 of 40 (12.5%) of the files the baseline measured changed")
      refute has_element?(lv, "#test-selection-fallback")

      # The rule that decided it is in the Config tab, which the notice links to.
      lv |> element("#test-selection-policy a", "View branch rule") |> render_click()
      # Every rule the run was decided by, the matched one marked, with no way to edit a rule that may be gone.
      assert has_element?(lv, "#selection-branch-rules-table tr", "{default_branch}")
      assert has_element?(lv, "#selection-branch-rules-table tr", "All other branches")
      assert lv |> element("#selection-branch-rules-table tbody tr:first-child") |> render() =~ "Matched"
      refute lv |> element("#selection-branch-rules-table tbody tr:last-child") |> render() =~ "Matched"
      refute has_element?(lv, "[data-part='selection-config-card'] a[href$='/settings/test-selection']")

      # A CLI too old to undo its module-hash skips didn't run every test.
      %{test_run: kept_skips} =
        selection(project,
          outcome: "fallback",
          reason: "run_policy_all_tests",
          selected: [],
          skipped_modules: %{"CoreTests" => 2},
          policy: %{
            "rules" => rules,
            "position" => 1,
            "mode" => "auto",
            "tests" => "all",
            "coverage" => "test",
            "reason" => "baseline_diverged"
          }
        )

      {:ok, lv, _html} =
        live(
          conn,
          ~p"/#{organization.account.name}/#{project.name}/tests/test-runs/#{kept_skips.id}?tab=test-optimizations"
        )

      assert has_element?(lv, "#test-selection-policy", "Set to run every test, but skipped unchanged modules")
      refute has_element?(lv, "#test-selection-policy", "Ran every test")

      # A rule that selects, whose selection then fell back, says every test ran anyway.
      %{test_run: fell_back} =
        selection(project,
          outcome: "fallback",
          reason: "tracked_file_changed",
          selected: [],
          policy: %{
            "rules" => rules,
            "position" => 2,
            "mode" => "select",
            "tests" => "all",
            "coverage" => "run",
            "reason" => "rule"
          }
        )

      {:ok, lv, _html} =
        live(
          conn,
          ~p"/#{organization.account.name}/#{project.name}/tests/test-runs/#{fell_back.id}?tab=test-optimizations"
        )

      assert has_element?(
               lv,
               "#test-selection-policy",
               "Selection then fell back, so every test ran: Tracked file changed."
             )

      # A changed file most tests executed names the file and its share.
      %{test_run: wide} =
        selection(project,
          outcome: "fallback",
          reason: "run_policy_all_tests",
          selected: [],
          policy: %{
            "rules" => rules,
            "position" => 1,
            "mode" => "auto",
            "tests" => "all",
            "coverage" => "test",
            "reason" => "wide_reach",
            "reach_path" => "lib/env.ex",
            "reach_tests" => 139,
            "evidence_tests" => 180
          }
        )

      {:ok, lv, _html} =
        live(conn, ~p"/#{organization.account.name}/#{project.name}/tests/test-runs/#{wide.id}?tab=test-optimizations")

      assert has_element?(
               lv,
               "#test-selection-policy",
               "lib/env.ex changed, and 139 of 180 (77.2%) of the tests executed it."
             )
    end

    test "shows a dirty checkout's fallback, and why it has no changed files", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      %{test_run: test_run} =
        selection(project, outcome: "fallback", reason: "dirty_checkout", dirty: true, selected: [])

      path =
        ~p"/#{organization.account.name}/#{project.name}/tests/test-runs/#{test_run.id}?tab=test-optimizations"

      {:ok, lv, _html} = live(conn, path)
      assert has_element?(lv, "#selection-tests-table", "Uncommitted changes")
      assert has_element?(lv, "[data-part='coverage-selection'] a", ~r/^\s*Changed files\s*$/)

      {:ok, lv, _html} = live(conn, path <> "&selection-tab=files")
      assert has_element?(lv, "[data-part='empty-selection-files']", "Uncommitted changes")
      assert has_element?(lv, "[data-part='empty-selection-files']", "didn't mark which files they are")
      refute has_element?(lv, "[data-part='empty-selection-files']", "No baseline")

      # A newer client's uncommitted changes are listed, and said to be only those.
      %{test_run: test_run} =
        selection(project,
          commit_sha: "e0e0e0e0",
          outcome: "fallback",
          reason: "dirty_checkout",
          dirty: true,
          selected: [],
          dirty_files: [%{path: "Sources/Search/SearchCache.swift", status: "M", blob: "b1"}]
        )

      {:ok, lv, _html} =
        live(
          conn,
          ~p"/#{organization.account.name}/#{project.name}/tests/test-runs/#{test_run.id}?tab=test-optimizations&selection-tab=files"
        )

      assert has_element?(lv, "#selection-files-table", "SearchCache.swift")
      refute has_element?(lv, "#selection-files-table", "SearchViewModel.swift")

      assert lv |> element("#selection-files-table [data-part='selection-file-change']") |> render() =~
               "working-tree contents"

      assert has_element?(lv, "#selection-files-dirty", "Only the checkout's uncommitted changes are listed")
      assert has_element?(lv, "[data-part='coverage-selection'] a", "Changed files (1)")

      # A clean run whose diff is past retention says so instead.
      %{test_run: test_run} = selection(project, commit_sha: "f0f0f0f0", outcome: "fallback", reason: "diff_unavailable")

      {:ok, lv, _html} =
        live(
          conn,
          ~p"/#{organization.account.name}/#{project.name}/tests/test-runs/#{test_run.id}?tab=test-optimizations&selection-tab=files"
        )

      assert has_element?(lv, "[data-part='empty-selection-files']", "The changed files expired")
    end

    test "lists and counts only the changed files inside the run's coverage paths by default", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      # The exclude keeps one of the two files under Sources/ out too.
      %{test_run: test_run} = selection(project, paths: ["Sources/**", "!Sources/Search/SearchFilter.swift"])

      path =
        ~p"/#{organization.account.name}/#{project.name}/tests/test-runs/#{test_run.id}?tab=test-optimizations&selection-tab=files"

      {:ok, lv, _html} = live(conn, path)

      assert has_element?(lv, "[data-part='coverage-selection'] a", "Changed files (1)")
      assert has_element?(lv, "#selection-files-dropdown-label-portal", "In coverage paths")
      assert has_element?(lv, "#selection-files-table", "SearchViewModel.swift")
      refute has_element?(lv, "#selection-files-table", "SearchFilter.swift")
      refute has_element?(lv, "#selection-files-table", "Project.swift")

      {:ok, lv, _html} = live(conn, path <> "&selection-files=all")

      assert has_element?(lv, "[data-part='coverage-selection'] a", "Changed files (1)")
      assert has_element?(lv, "#selection-files-table", "SearchFilter.swift")
      assert has_element?(lv, "#selection-files-table", "Project.swift")
    end

    test "says how to list the changed files when none are inside the run's coverage paths", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      %{test_run: test_run} = selection(project, paths: ["docs/**"])

      {:ok, lv, _html} =
        live(
          conn,
          ~p"/#{organization.account.name}/#{project.name}/tests/test-runs/#{test_run.id}?tab=test-optimizations&selection-tab=files"
        )

      assert has_element?(lv, "[data-part='coverage-selection'] a", "Changed files (0)")
      assert has_element?(lv, "[data-part='empty-selection-files']", "None of the changed files are inside")
    end

    test "lists the tracked-file patterns in Config a page at a time, the matched one first", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      fixtures = for index <- 1..25, do: "Tests/Fixtures/#{index}/**"

      %{test_run: test_run} =
        selection(project,
          outcome: "fallback",
          reason: "tracked_file_changed",
          matched_path: "Tests/Fixtures/25/user.json",
          matched_pattern: "Tests/Fixtures/25/**",
          tracked_files: fixtures ++ ["!docs/**"],
          paths: ["app/**", "!app/generated/**"],
          selected: []
        )

      path =
        ~p"/#{organization.account.name}/#{project.name}/tests/test-runs/#{test_run.id}?tab=test-optimizations&selection-tab=config"

      {:ok, lv, _html} = live(conn, path)

      refute has_element?(lv, "#test-selection-fallback")

      assert lv |> element("#selection-coverage-paths-table tr", "app/**") |> render() =~ "Includes"
      assert lv |> element("#selection-coverage-paths-table tr", "!app/generated/**") |> render() =~ "Excludes"

      assert has_element?(
               lv,
               "[data-part='selection-config-card'] a[href='https://tuist.dev/en/docs/guides/features/selective-testing/generated-xcode-project#tracked-files']"
             )

      matched = lv |> element("#selection-tracked-files-table tr", "Tests/Fixtures/25/**") |> render()
      assert matched =~ "Tuist.swift"
      assert matched =~ "Matched Tests/Fixtures/25/user.json"
      assert lv |> element("#selection-tracked-files-table tr", "**/Project.swift") |> render() =~ "Tuist default"
      # 12 defaults, 25 project patterns and an exclude: 38 rows, 20 a page.
      assert has_element?(lv, ".noora-pagination-group")
      refute has_element?(lv, "#selection-tracked-files-table tr", "!docs/**")

      {:ok, lv, _html} = live(conn, path <> "&selection-page=2")
      assert lv |> element("#selection-tracked-files-table tr", "!docs/**") |> render() =~ "Tuist.swift"
      refute has_element?(lv, "#selection-tracked-files-table tr", "**/Project.swift")
    end

    test "warns in Config when a run sent as many patterns as a run takes", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      config = fn tracked, paths ->
        %{test_run: test_run} =
          selection(project, outcome: "fallback", reason: "no_baseline", tracked_files: tracked, paths: paths)

        {:ok, lv, _html} =
          live(
            conn,
            ~p"/#{organization.account.name}/#{project.name}/tests/test-runs/#{test_run.id}?tab=test-optimizations&selection-tab=config"
          )

        lv
      end

      patterns = fn prefix, count -> for index <- 1..count, do: "#{prefix}/#{index}.rs" end

      lv = config.(patterns.("inputs", 1000), patterns.("src", 999))
      assert has_element?(lv, "#selection-tracked-files-limit", "1,000 tracked-file patterns")
      refute has_element?(lv, "#selection-coverage-paths-limit")

      lv = config.(patterns.("inputs", 999), patterns.("src", 1000))
      refute has_element?(lv, "#selection-tracked-files-limit")
      assert has_element?(lv, "#selection-coverage-paths-limit", "1,000 coverage paths")
    end

    test "shows no Debug card for a fallback without a baseline", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      %{test_run: test_run} = selection(project, outcome: "fallback", reason: "no_baseline", baseline_sha: nil)

      {:ok, lv, _html} =
        live(
          conn,
          ~p"/#{organization.account.name}/#{project.name}/tests/test-runs/#{test_run.id}?tab=test-optimizations"
        )

      assert has_element?(lv, "#test-selection-fallback", "Coverage not applied: No baseline")
      refute has_element?(lv, "#selection-coverage-paths-table")
      assert render(lv) =~ "No coverage paths were configured"
      refute has_element?(lv, "[data-part='selection-debug-card']")
      refute has_element?(lv, "[data-part='selection-details-section']")
    end

    test "hides the Debug tab from users who aren't Tuist operators", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      stub(Tuist.Accounts, :tuist_operator?, fn _user -> false end)
      %{test_run: test_run} = selection(project)
      path = ~p"/#{organization.account.name}/#{project.name}/tests/test-runs/#{test_run.id}?tab=test-optimizations"

      {:ok, lv, _html} = live(conn, path)
      refute render(lv) =~ ">Debug<"

      {:ok, lv, _html} = live(conn, path <> "&selection-tab=debug")
      refute has_element?(lv, "[data-part='selection-debug-card']")
    end

    test "says when a run selected without recording evidence", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      path = fn test_run ->
        ~p"/#{organization.account.name}/#{project.name}/tests/test-runs/#{test_run.id}?tab=test-optimizations"
      end

      # Coverage off, or on with its evidence turned off: the run sent none.
      %{test_run: unrecorded} = selection(project)
      {:ok, lv, _html} = live(conn, path.(unrecorded))
      assert has_element?(lv, "#widget-selection-selected", "1 / 4")
      assert has_element?(lv, "#selection-evidence-not-recorded", "Not recorded")

      evidence = %{
        status: "collected",
        paths: ["Sources/App.swift"],
        scopes: [%{kind: "test", module: "AppTests", suite: "AppTests", name: "testApp", files: [0]}]
      }

      %{test_run: recorded} = selection(project, coverage_evidence: evidence)
      {:ok, lv, _html} = live(conn, path.(recorded))
      refute has_element?(lv, "#selection-evidence-not-recorded")
    end

    test "explains a run without a baseline", %{conn: conn, organization: organization, project: project} do
      %{test_run: test_run} = selection(project, outcome: "fallback", reason: "no_baseline", baseline_sha: nil)

      {:ok, lv, _html} =
        live(
          conn,
          ~p"/#{organization.account.name}/#{project.name}/tests/test-runs/#{test_run.id}?tab=test-optimizations"
        )

      assert has_element?(lv, "#test-selection-fallback", "No baseline")
      refute has_element?(lv, "#selection-tests-table")
    end

    test "says when the run's impact run expired", %{conn: conn, organization: organization, project: project} do
      {:ok, test_run} = RunsFixtures.test_fixture(project_id: project.id, test_impact_run_id: UUIDv7.generate())
      path = ~p"/#{organization.account.name}/#{project.name}/tests/test-runs/#{test_run.id}"

      {:ok, lv, _html} = live(conn, path)
      assert has_element?(lv, "a[href*='tab=test-optimizations']", "Selective Testing")

      {:ok, lv, _html} = live(conn, path <> "?tab=test-optimizations")
      assert has_element?(lv, "#test-selection-expired")
    end

    test "links the overview's card to the Selective Testing tab", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      %{test_run: test_run} = selection(project)

      {:ok, lv, _html} = live(conn, ~p"/#{organization.account.name}/#{project.name}/tests/test-runs/#{test_run.id}")

      assert has_element?(lv, "a[href*='tab=test-optimizations']", "Selective Testing")
      assert has_element?(lv, "[data-part='test-selection-card']", "Selective Testing")
      assert has_element?(lv, "[data-part='test-selection-card'] a[href*='tab=test-optimizations']")
      assert has_element?(lv, "[data-part='test-selection-card'] [data-part='metadata']", "Selected tests")
      assert has_element?(lv, "[data-part='test-selection-card']", "1 of 4 tests")
      assert has_element?(lv, "[data-part='test-selection-card'] [data-part='metadata']", ~r/Skipped tests\s*3/)
      assert has_element?(lv, "[data-part='test-selection-card']", "75.0%")
      assert has_element?(lv, "[data-part='test-selection-card']", "1 of 3 modules")
      refute has_element?(lv, "[data-part='test-selection-card']", "Baseline")
      refute has_element?(lv, "[data-part='test-selection-card']", "Not affected")
    end

    test "shows a run without a baseline on the overview's card by module, without its reason", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      %{test_run: test_run} = selection(project, outcome: "fallback", reason: "no_baseline", baseline_sha: nil)

      {:ok, lv, _html} = live(conn, ~p"/#{organization.account.name}/#{project.name}/tests/test-runs/#{test_run.id}")

      refute has_element?(lv, "[data-part='test-selection-card']", "Coverage not applied")
      refute has_element?(lv, "[data-part='test-selection-card']", "Run all")
      refute has_element?(lv, "[data-part='test-selection-card']", "0 of 0 tests")
      refute has_element?(lv, "[data-part='test-selection-card']", "Skipped tests")
      assert has_element?(lv, "[data-part='test-selection-card']", "1 of 3 modules")
      assert has_element?(lv, "[data-part='test-selection-card']", "33.3%")
    end
  end

  describe "a test case run's Selective Testing tab" do
    test "explains why a test was kept", %{conn: conn, organization: organization, project: project} do
      %{load_run: load_run} = selection(project)

      {:ok, lv, _html} =
        live(
          conn,
          ~p"/#{organization.account.name}/#{project.name}/tests/test-cases/runs/#{load_run.id}?tab=selective-testing"
        )

      assert has_element?(lv, "#test-selection-test-reason", "Selected: Executed a changed file")
      assert has_element?(lv, "#test-selection-test-reason", "SearchViewModel.swift")
      assert has_element?(lv, "#selection-executed-files-table", "SearchViewModel.swift")
      assert has_element?(lv, "#selection-executed-files-table", "APIClient.swift")
    end

    test "searches the files the test executed, on both of its pages", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      %{test_run: test_run, load_run: load_run, refresh: refresh} = selection(project)
      base = ~p"/#{organization.account.name}/#{project.name}/tests"

      search = fn path ->
        {:ok, lv, _html} = live(conn, path <> "?tab=selective-testing")
        lv |> form("#search-selection-files-form", %{search: "APIClient"}) |> render_change()
        assert assert_patch(lv) =~ path <> "?"
        lv
      end

      lv = search.("#{base}/test-cases/runs/#{load_run.id}")
      assert has_element?(lv, "#selection-executed-files-table", "APIClient.swift")
      refute has_element?(lv, "#selection-executed-files-table", "SearchViewModel.swift")

      # The skipped test executed no file here; its page only has to survive the search.
      search.("#{base}/test-runs/#{test_run.id}/test-cases/#{refresh}")
    end

    test "explains, scoped to the test run, why a test that never ran was skipped", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      %{test_run: test_run, load_run: load_run, refresh: refresh} = selection(project)
      base = ~p"/#{organization.account.name}/#{project.name}/tests/test-runs/#{test_run.id}"

      {:ok, lv, _html} = live(conn, "#{base}/test-cases/#{refresh}")

      assert has_element?(lv, "h1", "test_refresh()")
      assert has_element?(lv, "#test-selection-test-reason", "Skipped: No executed file changed")
      assert has_element?(lv, "[data-part='back-button'][href$='/tests/test-runs/#{test_run.id}?tab=test-optimizations']")

      # A test that ran has its test case run's page.
      assert {:error, {:redirect, %{to: to}}} = live(conn, "#{base}/test-cases/#{load_run.test_case_id}")
      assert to =~ "/tests/test-cases/runs/#{load_run.id}?tab=selective-testing"

      assert_raise NotFoundError, fn -> live(conn, "#{base}/test-cases/#{UUIDv7.generate()}") end
    end

    test "is absent for a test run without a selection", %{conn: conn, organization: organization, project: project} do
      {:ok, test_run} = RunsFixtures.test_fixture(project_id: project.id)

      test_case_run =
        RunsFixtures.test_case_run_fixture(
          project_id: project.id,
          test_run_id: test_run.id,
          test_case_id: UUIDv7.generate()
        )

      {:ok, lv, _html} =
        live(
          conn,
          ~p"/#{organization.account.name}/#{project.name}/tests/test-cases/runs/#{test_case_run.id}?tab=selective-testing"
        )

      refute has_element?(lv, "[data-part='test-selection']")
      refute render(lv) =~ "tab=selective-testing"
    end
  end
end
