defmodule Tuist.Tests.SelectionsTest do
  use TuistTestSupport.Cases.DataCase, async: false

  alias Tuist.Tests.Selections
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistTestSupport.Fixtures.RunsFixtures
  alias TuistTestSupport.Fixtures.ShardsFixtures
  alias TuistTestSupport.Fixtures.TestSelectionFixtures

  setup do
    %{project: ProjectsFixtures.project_fixture()}
  end

  # An impact run whose decision selected `test_load()` (impacted) and the
  # new `test_gone()` (no evidence) and skipped the baseline's
  # `test_refresh()` and `test_reset()` (unaffected). Its test run ran `test_load()` (passed) but never
  # reported `test_gone()`. A two-shard plan put each selected test's suite
  # on its own shard.
  defp run(project, attrs \\ []) do
    [load, refresh, reset, gone] = for _ <- 1..4, do: UUIDv7.generate()

    TestSelectionFixtures.baseline_fixture(
      project_id: project.id,
      tests: [
        %{
          test_case_id: load,
          module_name: "SearchTests",
          suite_name: "SearchViewModelTests",
          name: "test_load()",
          duration: 300
        },
        %{
          test_case_id: refresh,
          module_name: "AuthTests",
          suite_name: "SessionTests",
          name: "test_refresh()",
          duration: 500
        },
        %{test_case_id: reset, module_name: "AuthTests", suite_name: "SessionTests", name: "test_reset()", duration: 200},
        # Ran at the baseline without a duration.
        %{
          test_case_id: gone,
          module_name: "SearchTests",
          suite_name: "SearchGoneTests",
          name: "test_gone()",
          duration: 0
        },
        %{
          test_case_id: UUIDv7.generate(),
          module_name: "BillingTests",
          suite_name: "InvoiceTests",
          name: "test_total()",
          duration: 1000
        }
      ]
    )

    run =
      TestSelectionFixtures.run_fixture(
        Keyword.merge(
          [
            project_id: project.id,
            requested_modules: ["SearchTests", "AuthTests"],
            skipped_modules: %{"BillingTests" => 3, "ProfileTests" => 1},
            rule_trace: [%{rule: "unaffected", selected: 0, skipped: 2, verdict: "done"}],
            selected: [
              %{
                test_case_id: load,
                module_name: "SearchTests",
                suite_name: "SearchViewModelTests",
                name: "test_load()",
                matched_path: "Sources/Search/Search.swift"
              },
              %{
                test_case_id: gone,
                module_name: "SearchTests",
                suite_name: "SearchGoneTests",
                name: "test_gone()",
                reason: "no_evidence"
              }
            ],
            skipped: [
              %{test_case_id: refresh, module_name: "AuthTests", suite_name: "SessionTests", name: "test_refresh()"},
              %{test_case_id: reset, module_name: "AuthTests", suite_name: "SessionTests", name: "test_reset()"}
            ]
          ],
          attrs
        )
      )

    {:ok, test_run} = RunsFixtures.test_fixture(project_id: project.id, test_impact_run_id: run.id)

    RunsFixtures.test_case_run_fixture(
      project_id: project.id,
      test_run_id: test_run.id,
      test_case_id: load,
      module_name: "SearchTests",
      suite_name: "SearchViewModelTests",
      name: "test_load()",
      status: 0
    )

    plan = ShardsFixtures.shard_plan_fixture(project_id: project.id, granularity: "suite", test_impact_run_id: run.id)

    for {suite, index} <- [{"SearchViewModelTests", 0}, {"SearchGoneTests", 1}] do
      ShardsFixtures.shard_plan_test_suite_fixture(
        shard_plan_id: plan.id,
        project_id: project.id,
        shard_index: index,
        module_name: "SearchTests",
        test_suite_name: suite,
        estimated_duration_ms: 400
      )
    end

    %{run: run, test_run: test_run, plan: plan}
  end

  describe "list_runs/3" do
    test "lists the period's impact runs a test run reported, newest first, filtered, with that test run", %{
      project: project
    } do
      older =
        TestSelectionFixtures.run_fixture(
          project_id: project.id,
          commit_sha: "older",
          build_context: %{"scheme" => "Core"},
          outcome: "fallback",
          reason: "no_baseline",
          baseline_sha: nil,
          inserted_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -3600, :second)
        )

      newer = TestSelectionFixtures.run_fixture(project_id: project.id, commit_sha: "newer")
      TestSelectionFixtures.run_fixture(project_id: project.id, commit_sha: "orphan")

      before_period =
        TestSelectionFixtures.run_fixture(
          project_id: project.id,
          commit_sha: "before",
          inserted_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -3, :day)
        )

      {:ok, test_run} = RunsFixtures.test_fixture(project_id: project.id, test_impact_run_id: older.id)
      {:ok, newer_test_run} = RunsFixtures.test_fixture(project_id: project.id, test_impact_run_id: newer.id)
      {:ok, _test_run} = RunsFixtures.test_fixture(project_id: project.id, test_impact_run_id: before_period.id)
      period = {DateTime.add(DateTime.utc_now(), -1, :day), DateTime.add(DateTime.utc_now(), 60, :second)}

      {rows, meta} = Selections.list_runs(project.id, period)

      assert Enum.map(rows, &{&1.commit_sha, &1.test_run_id}) == [
               {"newer", newer_test_run.id},
               {"older", test_run.id}
             ]

      assert meta.total_count == 2
      assert {[%{commit_sha: "older"}], _meta} = Selections.list_runs(project.id, period, search: "core")
    end
  end

  describe "list_runs/3 and analytics/3 with :is_ci" do
    test "keep only the runs that test runs on CI, or off it, reported", %{project: project} do
      ci = TestSelectionFixtures.run_fixture(project_id: project.id, commit_sha: "ci")
      local = TestSelectionFixtures.run_fixture(project_id: project.id, commit_sha: "local")
      {:ok, _test_run} = RunsFixtures.test_fixture(project_id: project.id, test_impact_run_id: ci.id, is_ci: true)
      {:ok, _test_run} = RunsFixtures.test_fixture(project_id: project.id, test_impact_run_id: local.id, is_ci: false)
      period = {DateTime.add(DateTime.utc_now(), -1, :day), DateTime.add(DateTime.utc_now(), 60, :second)}

      commits = fn is_ci ->
        {rows, meta} = Selections.list_runs(project.id, period, is_ci: is_ci)
        {rows |> Enum.map(& &1.commit_sha) |> Enum.sort(), meta.total_count}
      end

      assert commits.(true) == {["ci"], 1}
      assert commits.(false) == {["local"], 1}
      assert commits.(nil) == {["ci", "local"], 2}
      assert Selections.analytics(project.id, period, is_ci: true).totals.runs == 1
      assert Selections.analytics(project.id, period, is_ci: false).totals.runs == 1
      assert Selections.analytics(project.id, period).totals.runs == 2
    end
  end

  describe "get_run/2 and run_for_test_run/2" do
    test "find an impact run by its id and by the test run that points to it", %{project: project} do
      run = TestSelectionFixtures.run_fixture(project_id: project.id)
      {:ok, test_run} = RunsFixtures.test_fixture(project_id: project.id, test_impact_run_id: run.id)
      id = run.id

      assert {:ok, %{id: ^id}} = Selections.get_run(project.id, id)
      assert {:error, :not_found} = Selections.get_run(project.id, UUIDv7.generate())
      assert {:error, :not_found} = Selections.get_run(project.id, "not-a-uuid")
      assert {:ok, %{id: ^id}} = Selections.run_for_test_run(project.id, test_run)
      assert {:error, :none} = Selections.run_for_test_run(project.id, %{test_impact_run_id: nil})
      assert {:error, :expired} = Selections.run_for_test_run(project.id, %{test_impact_run_id: UUIDv7.generate()})
    end
  end

  describe "run_summary/2" do
    test "adds up the run's tests, those hashing skipped and the skipped tests' baseline duration",
         %{project: project} do
      %{run: run, test_run: test_run} = run(project)
      summary = Selections.run_summary(run, test_run.id)

      assert summary.requested == 8
      assert summary.selected == 2
      assert summary.skipped == 6
      assert summary.unaffected == 2
      assert summary.module_skipped == 4
      assert summary.skipped_modules == 2
      assert summary.modules == 4
      assert summary.skip_rate == 75.0
      # The not-affected AuthTests and BillingTests, which hashing skipped.
      assert summary.skipped_duration == 1700
      assert summary.reported
    end
  end

  describe "skipped_durations/1" do
    test "times the tests hashing and coverage skipped apart, and derives coverage's once its decision expired",
         %{project: project} do
      %{run: run} = run(project)

      # BillingTests' test_total() (hashing), and AuthTests' test_refresh()
      # and test_reset() (coverage).
      assert Selections.skipped_durations(run) == %{"module_hash" => 1000, "coverage" => 700}

      # The baseline's requested tests the test run didn't execute: not
      # test_load(), which it ran.
      assert Selections.skipped_durations(%{run | decision: nil, selected_tests: nil}) ==
               %{"module_hash" => 1000, "coverage" => 700}
    end

    test "times nothing by coverage for a fallback, and nothing without a baseline", %{project: project} do
      %{run: run} = run(project, outcome: "fallback", reason: "diff_too_large", selected: [], rule_trace: [])

      assert Selections.skipped_durations(run) == %{"module_hash" => 1000, "coverage" => 0}
      assert Selections.skipped_durations(%{run | baseline_sha: nil}) == %{}
    end
  end

  describe "run_tests/3" do
    test "lists the selected tests, then the skipped ones derived from the baseline, those in modules hashing skipped included",
         %{project: project} do
      %{run: run, test_run: test_run} = run(project)
      {rows, meta} = Selections.run_tests(run, test_run.id)

      assert Enum.map(rows, &{&1.name, &1.decision, &1.outcome, &1.shard_index, &1.duration}) == [
               {"test_gone()", "selected", nil, 1, 0},
               {"test_load()", "selected", "success", 0, 300},
               {"test_refresh()", "skipped", nil, nil, 500},
               {"test_reset()", "skipped", nil, nil, 200},
               {"test_total()", "skipped", nil, nil, 1000}
             ]

      assert meta.total_count == 5
    end

    test "puts each selected test on its module's shard under a plan that distributes modules", %{project: project} do
      %{run: run, test_run: test_run} = run(project)
      plan = ShardsFixtures.shard_plan_fixture(project_id: project.id, granularity: "module", test_impact_run_id: run.id)

      ShardsFixtures.shard_plan_module_fixture(
        shard_plan_id: plan.id,
        project_id: project.id,
        module_name: "SearchTests",
        shard_index: 1
      )

      {rows, _meta} = Selections.run_tests(run, test_run.id, decision: "selected")
      assert Enum.map(rows, &{&1.name, &1.shard_index}) == [{"test_gone()", 1}, {"test_load()", 1}]
      assert {[_, _], _meta} = Selections.run_tests(run, test_run.id, shard: 1)
      assert {[], _meta} = Selections.run_tests(run, test_run.id, shard: 0)
    end

    test "filters by decision, reason, shard and search, and sorts by duration", %{project: project} do
      %{run: run, test_run: test_run} = run(project)

      assert {[%{name: "test_gone()"}], _meta} = Selections.run_tests(run, test_run.id, shard: 1)
      assert {[%{name: "test_gone()"}], _meta} = Selections.run_tests(run, test_run.id, reason: "no_evidence")
      assert {rows, _meta} = Selections.run_tests(run, test_run.id, decision: "skipped")
      assert Enum.map(rows, & &1.name) == ["test_refresh()", "test_reset()", "test_total()"]
      assert {[%{name: "test_total()"}], _meta} = Selections.run_tests(run, test_run.id, reason: "module_skipped")
      assert {[%{name: "test_load()"}], _meta} = Selections.run_tests(run, test_run.id, search: "load")

      assert {rows, _meta} = Selections.run_tests(run, test_run.id, sort_by: "duration", sort_order: "desc")
      assert Enum.map(rows, & &1.duration) == [1000, 500, 300, 200, 0]
    end

    test "lists no tests coverage decided while the run's decision is incomplete", %{project: project} do
      test = %{test_case_id: UUIDv7.generate(), module_name: "AppTests", suite_name: "AppTests", name: "test_a()"}
      # Its storing stopped after one of the two tests it selected.
      run =
        TestSelectionFixtures.run_fixture(
          project_id: project.id,
          requested_modules: ["AppTests"],
          selected: [Map.merge(test, %{reason: "impacted", matched_path: "Sources/A.swift"})],
          selected_count: 2
        )

      TestSelectionFixtures.diff_fixture(project_id: project.id, changed_files: [%{path: "Sources/A.swift"}])

      assert {[], %{total_count: 0}} = Selections.run_tests(run, UUIDv7.generate())
      assert {:error, :not_found} = Selections.get_run_test(run, UUIDv7.generate(), test.test_case_id)
      assert Selections.run_targets(run) == []

      assert {[%{path: "Sources/A.swift", selected_tests_count: 0}], _meta} =
               Selections.changed_files(project, run, Selections.get_diff(run))
    end

    test "lists no tests without a baseline", %{project: project} do
      run =
        TestSelectionFixtures.run_fixture(
          project_id: project.id,
          baseline_sha: nil,
          selected: [%{name: "test_a()", reason: "no_evidence"}]
        )

      assert {[], %{total_count: 0}} = Selections.run_tests(run, UUIDv7.generate())
    end

    test "lists only the tests of modules hashing skipped when it left no module to decide", %{project: project} do
      %{run: run, test_run: test_run} =
        run(project,
          requested_modules: [],
          selected: [],
          skipped: [],
          skipped_modules: %{"SearchTests" => 4},
          rule_trace: []
        )

      {tests, _meta} = Selections.run_tests(run, test_run.id)
      assert tests != []
      assert Enum.all?(tests, &(&1.module_name == "SearchTests" and &1.reason == "module_skipped"))
      assert {[], _meta} = Selections.run_tests(run, test_run.id, reason: "unaffected")

      assert %{requested: 4, module_skipped: 4, unaffected: 0, skip_rate: 100.0} =
               Selections.run_summary(run, test_run.id)
    end
  end

  describe "a fallback that found its baseline" do
    test "lists the requested modules' baseline tests as ran under its reason and saves the hash-skipped ones' time",
         %{project: project} do
      %{run: run, test_run: test_run} =
        run(project,
          outcome: "fallback",
          reason: "tracked_file_changed",
          matched_path: "Package.resolved",
          selected: [],
          rule_trace: [%{rule: "tracked_files", selected: 0, skipped: 0, verdict: "abort"}],
          requested_count: 8,
          selected_count: 4,
          skipped_count: 4
        )

      assert Selections.counted_fallback?(run)
      assert Selections.selection?(run)
      {rows, _meta} = Selections.run_tests(run, test_run.id)

      assert Enum.map(rows, &{&1.name, &1.decision, &1.reason, &1.matched_path}) == [
               {"test_refresh()", "selected", "tracked_file_changed", "Package.resolved"},
               {"test_reset()", "selected", "tracked_file_changed", "Package.resolved"},
               {"test_gone()", "selected", "tracked_file_changed", "Package.resolved"},
               {"test_load()", "selected", "tracked_file_changed", "Package.resolved"},
               {"test_total()", "skipped", "module_skipped", ""}
             ]

      assert {[_, _, _, _], _meta} = Selections.run_tests(run, test_run.id, reason: "tracked_file_changed")
      # Derived rows come first here, and their ids must still be UUID strings.
      assert Enum.all?(rows, &match?({:ok, _}, Ecto.UUID.cast(&1.test_case_id)))
      assert Enum.all?(rows, &(byte_size(&1.test_case_id) == 36))
      assert Selections.run_summary(run, test_run.id).skipped_duration == 1000
    end
  end

  describe "a fallback for a diff too large" do
    test "lists the baseline's tests under its reason, like any fallback with a baseline", %{project: project} do
      %{run: run, test_run: test_run} =
        run(project, outcome: "fallback", reason: "diff_too_large", selected: [], rule_trace: [])

      {rows, _meta} = Selections.run_tests(run, test_run.id)

      assert rows |> Enum.map(&{&1.name, &1.decision, &1.reason}) |> Enum.sort() == [
               {"test_gone()", "selected", "diff_too_large"},
               {"test_load()", "selected", "diff_too_large"},
               {"test_refresh()", "selected", "diff_too_large"},
               {"test_reset()", "selected", "diff_too_large"},
               {"test_total()", "skipped", "module_skipped"}
             ]

      assert Selections.run_summary(run, test_run.id).skipped_duration == 1000
    end
  end

  describe "get_run_test/3" do
    test "returns one of the run's tests with its outcome", %{project: project} do
      %{run: run, test_run: test_run} = run(project)
      {[test], _meta} = Selections.run_tests(run, test_run.id, search: "load")
      {[skipped | _], _meta} = Selections.run_tests(run, test_run.id, decision: "skipped")

      assert {:ok, %{name: "test_load()", outcome: "success"}} =
               Selections.get_run_test(run, test_run.id, test.test_case_id)

      assert {:ok, %{decision: "skipped", reason: "unaffected"}} =
               Selections.get_run_test(run, test_run.id, skipped.test_case_id)

      assert {:error, :not_found} = Selections.get_run_test(run, test_run.id, UUIDv7.generate())
    end
  end

  describe "baseline_covered_paths/2" do
    test "lists the files a test executed in the version its run's baseline runs confirmed", %{
      project: project
    } do
      test = %{
        test_case_id: UUIDv7.generate(),
        module_name: "SearchTests",
        suite_name: "SearchViewModelTests",
        name: "test_load()"
      }

      run =
        TestSelectionFixtures.run_fixture(
          project_id: project.id,
          requested_modules: ["SearchTests"],
          selected: [
            Map.merge(test, %{
              matched_path: "Sources/Search/Search.swift",
              files: ["Sources/Search/Search.swift", "Sources/Networking/API.swift"]
            })
          ]
        )

      # A newer version that the baseline runs didn't confirm.
      TestSelectionFixtures.evidence_fixture(
        project_id: project.id,
        test: test,
        files: ["Sources/Other.swift"],
        at: NaiveDateTime.add(NaiveDateTime.utc_now(), 60)
      )

      assert Selections.baseline_covered_paths(run, test) == [
               "Sources/Networking/API.swift",
               "Sources/Search/Search.swift"
             ]
    end

    test "reads the test's newest version for a run without baseline runs", %{project: project} do
      test = %{
        test_case_id: UUIDv7.generate(),
        module_name: "AuthTests",
        suite_name: "SessionTests",
        name: "test_refresh()"
      }

      TestSelectionFixtures.evidence_fixture(
        project_id: project.id,
        test: test,
        files: ["Sources/Other.swift"],
        at: NaiveDateTime.add(NaiveDateTime.utc_now(), -60)
      )

      TestSelectionFixtures.evidence_fixture(
        project_id: project.id,
        test: test,
        files: ["Sources/Session.swift", "Sources/Auth.swift"]
      )

      run = TestSelectionFixtures.run_fixture(project_id: project.id, outcome: "fallback", baseline_sha: "b1")

      assert Selections.baseline_covered_paths(run, test) == ["Sources/Auth.swift", "Sources/Session.swift"]
      assert Selections.baseline_covered_paths(%{run | baseline_sha: nil}, test) == []
    end
  end

  describe "run_targets/1" do
    test "add up the run's tests per module", %{project: project} do
      %{run: run, plan: plan} = run(project)

      assert Selections.shard_plan(run).id == plan.id

      assert [
               %{module_name: "SearchTests", requested: 2, selected: 2, skipped: 0},
               %{module_name: "AuthTests", requested: 2, selected: 0, skipped: 2, estimated_skipped_duration: 700}
             ] = Selections.run_targets(run)

      assert Selections.skipped_modules(run) == [
               %{module_name: "BillingTests", tests: 3},
               %{module_name: "ProfileTests", tests: 1}
             ]
    end
  end

  describe "changed files" do
    test "list a run's diff with tracked files and the tests each selected", %{project: project} do
      %{run: run} = run(project)

      TestSelectionFixtures.diff_fixture(
        project_id: project.id,
        changed_files_count: 4,
        changed_files: [
          %{path: "docs/README.md"},
          %{path: "Sources/Search/Search.swift"},
          %{path: "App/Project.swift"}
        ]
      )

      diff = Selections.get_diff(run)
      assert diff.changed_files_count == 4

      {rows, meta} = Selections.changed_files(project, run, diff)

      assert Enum.map(rows, &{&1.path, &1.tracked, &1.selected_tests_count}) == [
               {"Sources/Search/Search.swift", false, 1},
               {"App/Project.swift", true, 0},
               {"docs/README.md", false, 0}
             ]

      assert meta.total_count == 3
      assert {[%{path: "App/Project.swift"}], _meta} = Selections.changed_files(project, run, diff, tracked: true)
      assert {[%{path: "docs/README.md"}], _meta} = Selections.changed_files(project, run, diff, search: "readme")
      assert Selections.get_diff(%{run | baseline_sha: nil}) == nil
    end

    test "narrow the list and its count to the run's coverage paths", %{project: project} do
      %{run: run} = run(project, paths: ["Sources/**", "App/**", "!App/Generated/**"])

      TestSelectionFixtures.diff_fixture(
        project_id: project.id,
        changed_files_count: 6,
        changed_files: [
          %{path: "docs/README.md"},
          %{path: "Sources/Search/Search.swift"},
          %{path: "App/Project.swift"},
          %{path: "App/Generated/Assets.swift"},
          %{path: "Package.swift"}
        ]
      )

      diff = Selections.get_diff(run)

      {rows, meta} = Selections.changed_files(project, run, diff, in_paths: true)
      assert Enum.map(rows, & &1.path) == ["Sources/Search/Search.swift", "App/Project.swift"]
      assert meta.total_count == 2
      assert Selections.changed_files_count(run, diff) == 2

      # Without the option, and for a run without paths, every stored file is listed.
      assert {_rows, %{total_count: 5}} = Selections.changed_files(project, run, diff)
      assert Selections.changed_files_count(%{run | paths: []}, diff) == 6
    end

    test "credit a tracked-file fallback's tests to each tracked file, which stores no decision", %{
      project: project
    } do
      %{run: run} =
        run(project,
          outcome: "fallback",
          reason: "tracked_file_changed",
          matched_path: "App/Project.swift",
          selected: [],
          requested_count: 7,
          selected_count: 3,
          skipped_count: 4
        )

      TestSelectionFixtures.diff_fixture(
        project_id: project.id,
        changed_files: [
          %{path: "App/Project.swift"},
          %{path: "Sources/Search/Search.swift"},
          %{path: "Tuist/Package.swift"}
        ]
      )

      {rows, _meta} = Selections.changed_files(project, run, Selections.get_diff(run))

      assert Enum.map(rows, &{&1.path, &1.tracked, &1.selected_tests_count}) == [
               {"App/Project.swift", true, 3},
               {"Tuist/Package.swift", true, 3},
               {"Sources/Search/Search.swift", false, 0}
             ]
    end
  end

  describe "counted_by_module?/1 and module_counts/1" do
    test "count the modules of a run without a baseline, whatever its reason" do
      run = %Tuist.TestImpactAnalysis.Run{
        outcome: "fallback",
        reason: "tracked_file_changed",
        requested_modules: ["A", "B", "C"],
        skipped_modules: %{"D" => 0}
      }

      for reason <- ~w(tracked_file_changed no_baseline baseline_too_old diff_too_large) do
        run = %{run | reason: reason}

        assert Selections.counted_by_module?(run)
        refute Selections.counted_fallback?(run)
        refute Selections.selection?(run)
        assert Selections.skip_rate(run) == 25.0
      end

      with_baseline = %{run | baseline_sha: "c1"}
      refute Selections.counted_by_module?(with_baseline)
      assert Selections.counted_fallback?(with_baseline)
      assert Selections.selection?(with_baseline)
      assert Selections.skip_rate(with_baseline) == 0.0
      assert Selections.module_counts(run) == %{ran: 3, total: 4}
      assert Selections.module_skip_rate(run) == 25.0
    end
  end

  describe "analytics/2" do
    test "adds up the period's impact runs that a test run reported", %{project: project} do
      %{run: run, test_run: test_run} = run(project)

      fallback =
        TestSelectionFixtures.run_fixture(
          project_id: project.id,
          outcome: "fallback",
          reason: "no_baseline",
          baseline_sha: nil,
          requested_modules: ["A", "B", "C"],
          skipped_modules: %{"D" => 0}
        )

      {:ok, fallback_test_run} = RunsFixtures.test_fixture(project_id: project.id, test_impact_run_id: fallback.id)
      TestSelectionFixtures.run_fixture(project_id: project.id, skipped_count: 5, selected: [%{name: "test_orphan()"}])

      # What the test runs' selections recorded: 6 of 8 tests avoided (4 by
      # hash, 2 by coverage), and 1 of 20 by hash for the fallback.
      for {test_run, impact_run, avoided_by, scope} <- [
            {test_run, run, %{"module_hash" => 4, "coverage" => 2}, 8},
            {fallback_test_run, fallback, %{"module_hash" => 1}, 20}
          ] do
        RunsFixtures.run_selection_fixture(
          project_id: project.id,
          test_run_id: test_run.id,
          test_impact_run_id: impact_run.id,
          avoided_tests: avoided_by |> Map.values() |> Enum.sum(),
          avoided_by: avoided_by,
          scope_tests: scope,
          avoided_duration_by: if(impact_run == run, do: %{"module_hash" => 1000, "coverage" => 700}, else: %{})
        )
      end

      # A second shard of the same impact run: its avoided tests and their
      # time are the impact run's, counted once.
      RunsFixtures.run_selection_fixture(
        project_id: project.id,
        test_impact_run_id: run.id,
        avoided_tests: 6,
        avoided_by: %{"module_hash" => 4, "coverage" => 2},
        scope_tests: 6,
        avoided_duration_by: %{"module_hash" => 1000, "coverage" => 700}
      )

      now = DateTime.utc_now()
      analytics = Selections.analytics(project.id, {DateTime.add(now, -7, :day), DateTime.add(now, 60, :second)})

      assert analytics.totals.runs == 2
      assert analytics.totals.fallbacks == 1
      # The avoided tests over the tests in scope, pooled: 7 of 28, not the
      # 40% mean of the runs' rates; 5 of them by hash, 2 by coverage.
      assert analytics.totals.skip_rate == 25.0
      assert analytics.totals.module_hash_skip_rate == 17.9
      assert analytics.totals.coverage_skip_rate == 7.1
      assert Enum.max(analytics.skip_rate) == 25.0
      assert analytics.totals.time_saved == 1700
      assert analytics.totals.coverage_time_saved == 700
      assert Enum.sum(analytics.coverage_time_saved) == 700
      assert Enum.sum(analytics.module_hash_time_saved) == 1000
      assert analytics.split?
      assert length(analytics.dates) == 8
    end

    test "doesn't split runs that only coverage skipped, as other build systems' are", %{project: project} do
      %{run: run, test_run: test_run} = run(project, skipped_modules: %{})

      RunsFixtures.run_selection_fixture(
        project_id: project.id,
        test_run_id: test_run.id,
        test_impact_run_id: run.id,
        avoided_tests: 2,
        avoided_by: %{"coverage" => 2},
        scope_tests: 4,
        avoided_duration_by: %{"coverage" => 700}
      )

      now = DateTime.utc_now()
      analytics = Selections.analytics(project.id, {DateTime.add(now, -1, :day), DateTime.add(now, 60, :second)})

      assert analytics.totals.skip_rate == 50.0
      assert analytics.totals.coverage_skip_rate == 50.0
      assert analytics.totals.time_saved == 700
      refute analytics.split?
    end

    test "adds up thousands of runs, a point per day, week or month of the period", %{project: project} do
      now = DateTime.utc_now()
      count = 4_000

      # Spread over the last 300 days, each reported by a test run a minute
      # later whose selection avoided 1 of 4 tests by coverage, in 10 ms; a
      # tenth of them fell back.
      runs =
        for index <- 1..count do
          inserted_at = DateTime.add(now, -div(index * 300 * 86_400, count), :second)

          %{
            id: UUIDv7.generate(),
            inserted_at: inserted_at,
            outcome: if(rem(index, 10) == 0, do: "fallback", else: "selected")
          }
        end

      Tuist.Repo.insert_all(
        Tuist.TestImpactAnalysis.RunRecord,
        Enum.map(
          runs,
          &Map.merge(&1, %{project_id: project.id, head_sha: "a1", commit_sha: "a1", build_system: "xcode"})
        )
      )

      test_runs =
        Enum.map(runs, fn run ->
          at = run.inserted_at |> DateTime.add(60, :second) |> DateTime.to_naive()

          %{
            id: UUIDv7.generate(),
            project_id: project.id,
            test_impact_run_id: run.id,
            is_ci: true,
            ran_at: at,
            inserted_at: at
          }
        end)

      Tuist.IngestRepo.insert_all(Tuist.Tests.Test, test_runs)

      Tuist.IngestRepo.insert_all(
        Tuist.Tests.RunSelection,
        Enum.map(test_runs, fn test_run ->
          %{
            project_id: project.id,
            test_run_id: test_run.id,
            ran_at: test_run.ran_at,
            strategy: "coverage",
            test_impact_run_id: test_run.test_impact_run_id,
            scope_tests: 4,
            avoided_tests: 1,
            avoided_by: %{"coverage" => 1},
            avoided_duration_by: %{"coverage" => 10},
            inserted_at: test_run.inserted_at
          }
        end)
      )

      for {days, grouping, runs} <- [{365, :month, count}, {149, :week, 1_986}, {7, :day, 93}] do
        analytics =
          Selections.analytics(project.id, {DateTime.add(now, -days, :day), DateTime.add(now, 60, :second)}, is_ci: true)

        assert analytics.grouping == grouping
        assert length(analytics.dates) <= 40
        assert analytics.totals.runs == runs
        assert Enum.sum(analytics.runs) == runs
        assert analytics.totals.fallbacks == div(runs, 10)
        assert analytics.totals.skip_rate == 25.0
        assert analytics.totals.time_saved == runs * 10
      end
    end
  end
end
