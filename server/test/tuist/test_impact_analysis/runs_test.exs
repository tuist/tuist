defmodule Tuist.TestImpactAnalysis.RunsTest do
  use TuistTestSupport.Cases.DataCase, async: false
  use Mimic

  import Ecto.Query

  alias Tuist.Accounts.Account
  alias Tuist.GitHistory
  alias Tuist.GitHistory.CommitListing
  alias Tuist.GitHistory.FileChanges
  alias Tuist.Repo
  alias Tuist.Shards
  alias Tuist.TestImpactAnalysis.Baseline
  alias Tuist.TestImpactAnalysis.Decision
  alias Tuist.TestImpactAnalysis.DiffRecord
  alias Tuist.TestImpactAnalysis.RunPolicy
  alias Tuist.TestImpactAnalysis.Runs
  alias Tuist.TestImpactAnalysis.Storage
  alias Tuist.TestImpactAnalysis.TestEvidence
  alias Tuist.Tests.Selections
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.CoverageFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  @sources ~w(Sources/Math.swift Sources/Sub.swift Sources/Strings.swift Sources/Core.swift)

  # The baseline c1 ran AppTests (MathTests: testAdd() and testSub();
  # StringTests: testUpper(); SumTests: sum(), a Swift Testing test without
  # evidence) and CoreTests (CoreSuite: testCore()), each XCTest test over its
  # own source file. c2 is the commit checked out on top of it.
  setup do
    account = AccountsFixtures.user_fixture(preload: [:account]).account
    project = ProjectsFixtures.project_fixture(account_id: account.id)

    repository_id =
      CoverageFixtures.seed_history(account, [
        CoverageFixtures.commit("c1", [], 0),
        CoverageFixtures.commit("c2", ["c1"], 1)
      ])

    CoverageFixtures.seed_listing(account, "c1", @sources ++ ["Package.resolved"])

    run = c1_run(project, account)

    %{project: project, account: account, run: run, repository_id: repository_id}
  end

  # A full run of the baseline's tests at c1, `extra` merged into its attributes.
  defp c1_run(project, account, extra \\ %{}) do
    {evidence_status, extra} = Map.pop(extra, :evidence_status, "")

    test_case = fn name, suite, duration ->
      %{name: name, test_suite_name: suite, status: "success", duration: duration}
    end

    scope = fn module, suite, name, file ->
      %{kind: "test", module: module, suite: suite, name: name, files: [file], lines: [[1, 1]]}
    end

    CoverageFixtures.run_with_coverage(
      project,
      account,
      Enum.map(@sources, &CoverageFixtures.file(&1, [1])),
      Map.merge(
        %{
          git_commit_sha: "c1",
          test_modules: [
            %{
              name: "AppTests",
              status: "success",
              duration: 1,
              test_cases: [
                test_case.("testAdd()", "MathTests", 50),
                test_case.("testSub()", "MathTests", 50),
                test_case.("testUpper()", "StringTests", 50),
                test_case.("sum()", "SumTests", 10)
              ]
            },
            %{name: "CoreTests", status: "success", duration: 1, test_cases: [test_case.("testCore()", "CoreSuite", 50)]}
          ],
          coverage_evidence: %{
            status: evidence_status,
            paths: @sources,
            scopes: [
              scope.("AppTests", "MathTests", "testAdd()", 0),
              scope.("AppTests", "MathTests", "testSub()", 1),
              scope.("AppTests", "StringTests", "testUpper()", 2),
              scope.("CoreTests", "CoreSuite", "testCore()", 3)
            ]
          }
        },
        extra
      )
    )
  end

  # Another run of every test at c1 that recorded test-level evidence, which
  # the fold makes a newer baseline that recorded (`Baseline.evidence_collected`).
  defp record_evidence(project) do
    c1_run(project, Repo.get!(Account, project.account_id), %{evidence_status: "collected"})
  end

  # A change to a file the baseline's runs didn't measure.
  defp readme_change, do: %{path: "README.md", status: "M", blob: "new", affected_modules: []}

  # The run policy applies to Mix projects with its flag on.
  defp enable_policy(project) do
    FunWithFlags.enable(:test_selection_run_policy, for_actor: project)
    project |> Ecto.Changeset.change(build_system: :mix) |> Repo.update!()
  end

  defp params(attrs \\ %{}) do
    Map.merge(
      %{
        build_system: "xcode",
        head_sha: "c2",
        baseline_sha: "c1",
        git_branch: "feature",
        modules: [%{name: "AppTests", skipped: false}, %{name: "CoreTests", skipped: false}],
        changed_files: [%{path: "Sources/Math.swift", status: "M", blob: "new", affected_modules: ["AppTests"]}],
        xcode: %{scheme: "App"}
      },
      attrs
    )
  end

  # The tests the run's stored decision selected, with their reason and the
  # changed file that matched, named from `test_cases`.
  defp selected(project, run) do
    case Decision.stored(project.id, run.id) do
      nil -> []
      decision -> named_selected(project, decision)
    end
  end

  defp named_selected(_project, %{tests: tests}) do
    tests
    |> Enum.filter(&(&1.decision == :selected))
    |> Enum.map(&{&1.module_name, &1.suite_name, &1.name, to_string(&1.reason), &1.matched_path})
    |> Enum.sort()
  end

  describe "create/2" do
    test "selects the impacted tests and those without evidence, and skips the rest", %{project: project, run: baseline} do
      assert {:ok, %{run: run, skipped_tests: skip}} = Runs.create(project, params())

      assert run.outcome == "selected"
      assert run.commit_sha == "c2"
      assert run.baseline_run_ids == [baseline.id]
      assert {run.requested_count, run.selected_count, run.skipped_count} == {5, 2, 3}
      assert run.rules_version == "5"
      assert List.last(run.rule_trace).rule == "unaffected"
      assert run.build_context == %{"scheme" => "App"}

      assert selected(project, run) == [
               {"AppTests", "MathTests", "testAdd()", "impacted", "Sources/Math.swift"},
               {"AppTests", "SumTests", "sum()", "no_evidence", nil}
             ]

      assert skip == [
               %{module: "AppTests", suite: "MathTests", name: "testSub()"},
               %{module: "AppTests", suite: "StringTests", name: "testUpper()"},
               %{module: "CoreTests"}
             ]

      assert {:ok, %{changed_files_count: 1}} = Storage.get_diff(project.id, "c2", "c1")
    end

    test "selects every test of the modules left when the baseline's tests recorded no evidence" do
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      CoverageFixtures.seed_history(account, [
        CoverageFixtures.commit("c1", [], 0),
        CoverageFixtures.commit("c2", ["c1"], 1)
      ])

      CoverageFixtures.seed_listing(account, "c1", @sources)

      baseline =
        CoverageFixtures.run_with_coverage(project, account, Enum.map(@sources, &CoverageFixtures.file(&1, [1])), %{
          git_commit_sha: "c1",
          test_modules: [
            %{
              name: "AppTests",
              status: "success",
              duration: 1,
              test_cases: [
                %{name: "sum()", test_suite_name: "SumTests", status: "success", duration: 10},
                %{name: "upper()", test_suite_name: "StringTests", status: "success", duration: 10}
              ]
            }
          ]
        })

      assert {:ok, %{run: run, skipped_tests: []}} =
               Runs.create(project, params(%{modules: [%{name: "AppTests", skipped: false}]}))

      assert run.outcome == "selected"
      assert run.baseline_sha == "c1"
      assert run.baseline_run_ids == [baseline.id]
      assert {run.requested_count, run.selected_count, run.skipped_count} == {2, 2, 0}

      assert selected(project, run) == [
               {"AppTests", "StringTests", "upper()", "no_evidence", nil},
               {"AppTests", "SumTests", "sum()", "no_evidence", nil}
             ]
    end

    test "counts the tests of modules skipped by hash as requested and skipped", %{project: project} do
      modules = [
        %{name: "AppTests", skipped: false},
        %{name: "CoreTests", skipped: true},
        %{name: "NewTests", skipped: true}
      ]

      assert {:ok, %{run: run, skipped_tests: skip}} = Runs.create(project, params(%{modules: modules}))

      assert {run.outcome, run.requested_modules} == {"selected", ["AppTests"]}
      assert run.skipped_modules == %{"CoreTests" => 1, "NewTests" => 0}
      assert {run.requested_count, run.selected_count, run.skipped_count} == {5, 2, 3}
      refute Enum.any?(skip, &(&1.module == "CoreTests"))
    end

    test "counts every test of the modules left as selected on a fallback after the baseline", %{project: project} do
      modules = [%{name: "AppTests", skipped: false}, %{name: "CoreTests", skipped: true}]
      changed = [%{path: "Package.resolved", status: "M", blob: "new"}]

      assert {:ok, %{run: run}} = Runs.create(project, params(%{modules: modules, changed_files: changed}))

      assert {run.outcome, run.reason, run.skipped_modules} == {"fallback", "tracked_file_changed", %{"CoreTests" => 1}}
      assert {run.requested_count, run.selected_count, run.skipped_count} == {5, 4, 1}
    end

    test "records a selection of nothing when hashing skipped every module, whatever the diff", %{project: project} do
      modules = [%{name: "AppTests", skipped: true}, %{name: "CoreTests", skipped: true}]
      changed = [%{path: "Package.resolved", status: "M", blob: "new"}]

      assert {:ok, %{run: run, skipped_tests: []}} =
               Runs.create(project, params(%{modules: modules, changed_files: changed}))

      assert {run.outcome, run.reason, run.rule_trace, run.requested_modules} == {"selected", "", [], []}
      assert {run.requested_count, run.selected_count, run.skipped_count} == {5, 0, 5}
      assert run.skipped_modules == %{"AppTests" => 4, "CoreTests" => 1}
      assert Storage.get_diff(project.id, "c2", "c1") == {:error, :not_found}

      # Without a baseline the modules are kept, with no counts.
      assert {:ok, %{run: %{outcome: "selected", baseline_sha: nil, requested_count: 0, reason: "no_baseline"} = run}} =
               Runs.create(project, params(%{modules: modules, baseline_sha: nil, fallback_reason: "no_baseline"}))

      assert run.skipped_modules == %{"AppTests" => 0, "CoreTests" => 0}
    end

    test "reuses the stored diff when the client sends none", %{project: project} do
      {:ok, _} = Runs.create(project, params())

      assert {:ok, %{run: %{outcome: "selected", selected_count: 2}}} =
               Runs.create(project, Map.delete(params(), :changed_files))
    end

    test "selects on a dirty checkout as on a clean one, matching uncommitted files by their working-tree blob", %{
      project: project
    } do
      # Sources/Math.swift is committed; Sources/Strings.swift only changed in the working tree.
      changed_files = [
        %{path: "Sources/Math.swift", status: "M", blob: "committed", affected_modules: ["AppTests"]},
        %{path: "Sources/Strings.swift", status: "M", blob: "wip", affected_modules: ["AppTests"], dirty: true}
      ]

      assert {:ok, %{run: run, skipped_tests: skip}} =
               Runs.create(project, params(%{dirty: true, changed_files: changed_files}))

      assert {run.outcome, run.reason, run.dirty, run.baseline_sha} == {"selected", "", true, "c1"}

      assert {"AppTests", "StringTests", "testUpper()", "impacted", "Sources/Strings.swift"} in selected(project, run)
      assert {"AppTests", "MathTests", "testAdd()", "impacted", "Sources/Math.swift"} in selected(project, run)
      assert %{module: "CoreTests"} in skip

      # Its diff is its own: kept under the run, never as the commit's.
      assert Storage.get_diff(project.id, "c2", "c1") == {:error, :not_found}
      assert {:ok, %{changed_files_count: 2}} = Storage.get_diff(project.id, Runs.diff_sha(run), "c1")

      # The same commit from a clean checkout doesn't reuse it.
      assert {:ok, %{run: clean}} = Runs.create(project, params())
      refute {"AppTests", "StringTests", "testUpper()", "impacted", "Sources/Strings.swift"} in selected(project, clean)
    end

    test "falls back on a dirty checkout whose uncommitted change is a tracked file", %{project: project} do
      tracked = [%{path: "Package.resolved", status: "M", blob: "wip", dirty: true}]

      assert {:ok, %{run: %{outcome: "fallback", reason: "tracked_file_changed", matched_path: "Package.resolved"}}} =
               Runs.create(project, params(%{dirty: true, changed_files: tracked}))
    end

    test "keeps the changed files the client marked dirty, with the run", %{project: project} do
      changed_files = [
        %{path: "Sources/Math.swift", status: "M", blob: "committed", affected_modules: ["AppTests"]},
        %{path: "Sources/Cache.swift", status: "M", blob: "edited", dirty: true},
        %{path: "Sources/Gone.swift", status: "D", dirty: true},
        %{path: "Sources/Other.swift", status: "M", blob: "other", dirty: false}
      ]

      assert {:ok, %{run: run}} = Runs.create(project, params(%{dirty: true, changed_files: changed_files}))
      assert run.outcome == "selected"

      assert Storage.dirty_files(project.id, run.id) == [
               %{path: "Sources/Cache.swift", status: "M", blob: "edited"},
               %{path: "Sources/Gone.swift", status: "D", blob: ""}
             ]

      # Reading the run doesn't load them.
      assert {:ok, %{dirty_files: []}} = Storage.get_run(project.id, run.id)

      # A clean run never keeps any, even if a client marked some.
      assert {:ok, %{run: clean}} = Runs.create(project, params(%{changed_files: changed_files}))
      assert Storage.dirty_files(project.id, clean.id) == []
    end

    test "records the client's reason when there's no baseline", %{project: project} do
      assert {:ok, %{run: run, skipped_tests: nil}} =
               Runs.create(project, params(%{baseline_sha: nil, fallback_reason: "history_unavailable"}))

      assert {run.outcome, run.reason, run.baseline_sha} == {"fallback", "history_unavailable", nil}
      assert selected(project, run) == []
    end

    test "follows the run policy and keeps the rules and its answer on the run", %{project: project} do
      project = enable_policy(project)

      # Default rules: the default branch runs every test, and records since
      # no run of the scope reported test-level evidence. The change is to a
      # file the baseline didn't measure, so it didn't diverge.
      main = params(%{git_branch: project.default_branch, changed_files: [readme_change()]})
      assert {:ok, %{run: run, skipped_tests: nil}} = Runs.create(project, main)

      assert {run.outcome, run.reason} == {"fallback", "run_policy_all_tests"}

      assert %{
               "mode" => "all_record",
               "tests" => "all",
               "coverage" => "test",
               "reason" => "not_recorded_recently",
               "long_lived" => true,
               "position" => 1,
               "long_lived_branches" => ["{default_branch}"],
               "rules" => [
                 %{"branches" => ["{default_branch}"], "mode" => "all_record"},
                 %{"branches" => ["*"], "mode" => "select"}
               ]
             } = run.policy

      assert {:ok, %{policy: %{"coverage" => "test"}}} = Storage.get_run(project.id, run.id)

      # The answer alone isn't evidence: the client may have overridden it, so
      # until a baseline records evidence, the run keeps recording.
      assert {:ok, %{run: %{policy: %{"coverage" => "test"}}}} = Runs.create(project, main)

      record_evidence(project)

      assert {:ok, %{run: %{outcome: "fallback", policy: %{"coverage" => "run", "reason" => "evidence_recent"}}}} =
               Runs.create(project, main)

      # Any other branch selects at run level.
      assert {:ok, %{run: %{outcome: "selected", policy: %{"tests" => "select", "coverage" => "run"}}}} =
               Runs.create(project, params())
    end

    test "a later run that didn't record leaves the scope's recording as old as it is", %{project: project} do
      project = enable_policy(project)
      main = params(%{git_branch: project.default_branch, changed_files: [readme_change()]})
      account = Repo.get!(Account, project.account_id)

      c1_run(project, account, %{
        evidence_status: "collected",
        ran_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -25, :hour)
      })

      # A rerun of the same commit at run level, such as a retry: its baseline
      # holds both runs, but the recording is still 25 hours old.
      c1_run(project, account)

      assert {:ok, %{run: %{outcome: "fallback", policy: %{"coverage" => "test", "reason" => "not_recorded_recently"}}}} =
               Runs.create(project, main)
    end

    test "auto selects while evidence is fresh, and runs every test to record when it isn't", %{project: project} do
      project = enable_policy(project)

      {:ok, _policy} =
        RunPolicy.update(project, %{
          long_lived_branches: ["{default_branch}"],
          rules: [%{branches: ["{default_branch}"], mode: "auto"}, %{branches: ["*"], mode: "select"}]
        })

      main = params(%{git_branch: project.default_branch, changed_files: [readme_change()]})

      assert {:ok, %{run: run}} = Runs.create(project, main)
      assert {run.outcome, run.reason, run.policy["coverage"]} == {"fallback", "run_policy_all_tests", "test"}

      # It counts the baseline's tests as selected, those of the modules
      # hashing would have skipped included, since it runs them too.
      modules = [%{name: "AppTests", skipped: false}, %{name: "CoreTests", skipped: true}]
      assert {:ok, %{run: run}} = Runs.create(project, Map.put(main, :modules, modules))
      assert {run.reason, run.baseline_sha, run.skipped_modules} == {"run_policy_all_tests", "c1", %{}}
      assert {run.requested_count, run.selected_count, run.skipped_count} == {5, 5, 0}
      assert run.baseline_run_ids != []

      record_evidence(project)

      # The run keeps what the checks read: the fold stored the baseline's 4
      # measured files, and the diff's one path isn't among them nor executed
      # by any of the baseline's 4 tests with evidence.
      assert {:ok, %{run: %{outcome: "selected", policy: policy}}} = Runs.create(project, main)

      assert %{
               "coverage" => "run",
               "reason" => "evidence_recent",
               "measured_files" => 4,
               "diff_files" => 1,
               "changed_files" => 0,
               "recorded_at" => "" <> _,
               "reach_path" => nil,
               "reach_tests" => 0,
               "evidence_tests" => 4
             } = policy

      # One of the baseline's 4 measured files changed: more than 10%, so
      # every test runs and records.
      assert {:ok,
              %{
                run: %{
                  reason: "run_policy_all_tests",
                  policy: %{"coverage" => "test", "reason" => "baseline_diverged", "changed_files" => 1}
                }
              }} = Runs.create(project, params(%{git_branch: project.default_branch}))

      # A tracked file changed: rather than selection's own fallback, which
      # keeps module-hash skips, every test runs and records.
      tracked = %{path: "mix.lock", status: "M", blob: "new", affected_modules: []}

      assert {:ok, %{run: run}} =
               Runs.create(project, %{main | changed_files: main.changed_files ++ [tracked]})

      assert {run.outcome, run.reason} == {"fallback", "run_policy_all_tests"}
      assert %{"coverage" => "test", "reason" => "tracked_file_changed"} = run.policy

      # Without a baseline, too, with nothing to count its tests from.
      assert {:ok, %{run: %{reason: "run_policy_all_tests", policy: %{"reason" => "no_baseline"}, requested_count: 0}}} =
               Runs.create(project, %{main | baseline_sha: nil})
    end

    test "runs every test without recording on a branch whose rule says so", %{project: project} do
      project = enable_policy(project)

      {:ok, _policy} =
        RunPolicy.update(project, %{
          long_lived_branches: ["{default_branch}"],
          rules: [%{branches: ["gh-readonly-queue/**"], mode: "all"}, %{branches: ["*"], mode: "select"}]
        })

      # CoreTests was skipped by hash; the client runs it anyway on this reason.
      modules = [%{name: "AppTests", skipped: false}, %{name: "CoreTests", skipped: true}]

      assert {:ok, %{run: run}} =
               Runs.create(project, params(%{git_branch: "gh-readonly-queue/main/pr-1-abc", modules: modules}))

      assert {run.outcome, run.reason, run.policy["coverage"]} == {"fallback", "run_policy_all_tests", "run"}

      assert {:ok, %{requested_modules: ["AppTests", "CoreTests"], skipped_modules: skipped}} =
               Storage.get_run(project.id, run.id)

      assert skipped == %{}
    end

    test "follows the run policy only with its flag, and not for Bazel projects", %{
      project: project,
      account: account
    } do
      main = params(%{git_branch: project.default_branch})

      # A Bazel project with the flag selects on the default branch as
      # before, with no policy kept.
      FunWithFlags.enable(:test_selection_run_policy, for_actor: project)
      bazel = project |> Ecto.Changeset.change(build_system: :bazel) |> Repo.update!()
      assert {:ok, %{run: %{outcome: "selected", policy: nil}}} = Runs.create(bazel, main)

      # A Mix project without the flag, too.
      mix = project |> Ecto.Changeset.change(build_system: :mix) |> Repo.update!()
      FunWithFlags.disable(:test_selection_run_policy, for_actor: project)
      assert {:ok, %{run: %{outcome: "selected", policy: nil}}} = Runs.create(mix, main)

      # Enabled for its account, it follows the policy, and so do Gradle,
      # Cargo and struo projects.
      FunWithFlags.enable(:test_selection_run_policy, for_actor: account)

      for build_system <- [:mix, :gradle, :cargo, :once] do
        project = project |> Ecto.Changeset.change(build_system: build_system) |> Repo.update!()

        assert {:ok, %{run: %{reason: "run_policy_all_tests", policy: %{"mode" => "all_record"}}}} =
                 Runs.create(project, main)
      end

      # So does an Xcode project, which runs the targets its module hashes
      # would have skipped too.
      xcode = project |> Ecto.Changeset.change(build_system: :xcode) |> Repo.update!()
      modules = [%{name: "AppTests", skipped: false}, %{name: "CoreTests", skipped: true}]

      assert {:ok, %{run: run}} = Runs.create(xcode, %{main | modules: modules})
      assert {run.reason, run.policy["mode"]} == {"run_policy_all_tests", "all_record"}
      assert run.skipped_modules == %{}
    end

    test "selects on the default branch when a rule says so", %{project: project} do
      project = enable_policy(project)

      {:ok, _policy} =
        RunPolicy.update(project, %{
          long_lived_branches: ["{default_branch}"],
          rules: [%{branches: ["*"], mode: "select"}]
        })

      assert {:ok, %{run: %{outcome: "selected"}}} = Runs.create(project, params(%{git_branch: project.default_branch}))
    end

    test "falls back when the diff is over 5,000 files, counting the baseline's tests", %{project: project} do
      modules = [%{name: "AppTests", skipped: false}, %{name: "CoreTests", skipped: true}]

      assert {:ok, %{run: run, skipped_tests: nil}} =
               Runs.create(project, params(%{modules: modules, changed_files_count: 5_001}))

      assert {run.outcome, run.reason, run.baseline_sha} == {"fallback", "diff_too_large", "c1"}
      assert run.skipped_modules == %{"CoreTests" => 1}
      assert {run.requested_count, run.selected_count, run.skipped_count} == {5, 4, 1}

      # A baseline the server can't confirm isn't stored.
      assert {:ok, %{run: %{reason: "diff_too_large", baseline_sha: nil, requested_count: 0}}} =
               Runs.create(project, params(%{head_sha: "unknown", changed_files_count: 5_001}))
    end

    test "counts an inline diff's files whatever count the client claims", %{project: project} do
      changed_files = for index <- 1..5_001, do: %{path: "Docs/#{index}.md", status: "A", blob: "d#{index}"}

      assert {:ok, %{run: run, skipped_tests: nil}} =
               Runs.create(project, params(%{changed_files: changed_files, changed_files_count: 1}))

      assert {run.outcome, run.reason} == {"fallback", "diff_too_large"}
      assert {:ok, %{changed_files_count: 5_001}} = Storage.get_diff(project.id, "c2", "c1")
    end

    test "falls back when a tracked file changed, with the rule's trace", %{project: project} do
      changed_files = [%{path: "Package.resolved", status: "M", blob: "new"}]

      assert {:ok, %{run: run, skipped_tests: nil}} = Runs.create(project, params(%{changed_files: changed_files}))
      assert {run.outcome, run.reason, run.matched_path} == {"fallback", "tracked_file_changed", "Package.resolved"}
      assert [%{rule: "tracked_files", verdict: "abort"}] = run.rule_trace
      assert {run.requested_count, run.selected_count, run.skipped_count} == {5, 5, 0}
      assert run.matched_pattern == "**/Package.resolved"
    end

    test "falls back on the project's tracked files, and a ! pattern opts out of a default", %{project: project} do
      readme = %{path: "Docs/Setup.md", status: "M", blob: "new", affected_modules: []}
      pin = %{path: "Package.resolved", status: "M", blob: "new", affected_modules: []}

      # A file no evidence includes and no pattern tracks selects nothing.
      assert {:ok, %{run: %{outcome: "selected", tracked_files: []} = run}} =
               Runs.create(project, params(%{changed_files: [readme]}))

      assert selected(project, run) == [{"AppTests", "SumTests", "sum()", "no_evidence", nil}]

      tracked_files = ["Docs/**", "!**/Package.resolved"]

      assert {:ok, %{run: run}} =
               Runs.create(project, params(%{changed_files: [pin, readme], tracked_files: tracked_files}))

      assert {run.outcome, run.reason, run.matched_path, run.matched_pattern, run.tracked_files} ==
               {"fallback", "tracked_file_changed", "Docs/Setup.md", "Docs/**", tracked_files}

      # Excluded, the default pin no longer falls back.
      assert {:ok, %{run: %{outcome: "selected"}}} =
               Runs.create(project, params(%{changed_files: [pin], tracked_files: tracked_files}))

      # A ! pattern also wins over the project's own include.
      assert {:ok, %{run: %{outcome: "selected"}}} =
               Runs.create(project, params(%{changed_files: [readme], tracked_files: ["Docs/**", "!Docs/*.md"]}))
    end

    test "leaves changed files outside the coverage paths out, tracked or not", %{project: project} do
      pin = %{path: "Other/Package.resolved", status: "M", blob: "new", affected_modules: []}
      readme = %{path: "Docs/Setup.md", status: "M", blob: "new", affected_modules: []}
      paths = ["**", "!Other/**"]

      # Another product's pin matches a default tracked pattern, but it's
      # outside the project's paths: no fallback.
      assert {:ok, %{run: run}} = Runs.create(project, params(%{changed_files: [pin], paths: paths}))
      assert {run.outcome, run.reason, run.paths} == {"selected", "", paths}

      # The project's own tracked pattern matches only inside its paths too.
      assert {:ok, %{run: %{outcome: "selected"}}} =
               Runs.create(project, params(%{changed_files: [readme], tracked_files: ["Docs/**"], paths: ["Sources/**"]}))

      # Inside the paths a tracked file still falls back.
      assert {:ok, %{run: %{outcome: "fallback", reason: "tracked_file_changed", matched_path: "Docs/Setup.md"}}} =
               Runs.create(project, params(%{changed_files: [readme, pin], tracked_files: ["Docs/**"], paths: paths}))
    end

    test "never skips whole a module that gained a file, so a test the file adds runs", %{project: project} do
      new_file = %{path: "Tests/CoreTests/NewTests.swift", status: "A", blob: "new", affected_modules: ["CoreTests"]}

      assert {:ok, %{run: run, skipped_tests: skip}} =
               Runs.create(project, params(%{changed_files: [new_file | params().changed_files]}))

      # The added file selects nothing.
      assert {run.selected_count, run.skipped_count} == {2, 3}

      assert skip == [
               %{module: "AppTests", suite: "MathTests", name: "testSub()"},
               %{module: "AppTests", suite: "StringTests", name: "testUpper()"},
               %{module: "CoreTests", suite: "CoreSuite", name: "testCore()"}
             ]

      assert skip_list_of(project, run) == skip
    end

    test "falls back with history_unknown when the history doesn't have the checkout", %{project: project} do
      assert {:ok, %{run: %{outcome: "fallback", reason: "history_unknown", baseline_sha: nil}}} =
               Runs.create(project, params(%{head_sha: "unknown"}))

      modules = [%{name: "AppTests", skipped: true}, %{name: "CoreTests", skipped: true}]

      assert {:ok, %{run: %{outcome: "selected", reason: "history_unknown", baseline_sha: nil}}} =
               Runs.create(project, params(%{head_sha: "unknown", modules: modules}))
    end

    test "resolves the baseline from the ancestors sent when the history doesn't have the checkout", %{
      project: project
    } do
      params = params(%{head_sha: "x2", parent_shas: ["x1"], ancestor_shas: ["x1", "c2"]})

      assert {:ok, %{run: %{outcome: "selected", baseline_sha: "c1"}}} = Runs.create(project, params)
    end

    test "falls back when the baseline isn't in the checkout's window", %{project: project} do
      assert {:ok, %{run: %{outcome: "fallback", reason: "no_baseline"}}} =
               Runs.create(project, params(%{baseline_sha: "unknown"}))
    end

    test "walks a merge checkout's window from the parents", %{project: project} do
      assert {:ok, %{run: %{outcome: "selected"}}} =
               Runs.create(project, params(%{commit_sha: "merge", parent_shas: ["c2"]}))
    end

    test "keeps to the requested modules", %{project: project} do
      assert {:ok, %{run: run, skipped_tests: skip}} = Runs.create(project, params(%{modules: [%{name: "CoreTests"}]}))
      assert {run.requested_count, run.selected_count, run.requested_modules} == {1, 0, ["CoreTests"]}
      assert skip == [%{module: "CoreTests"}]
    end
  end

  describe "a baseline from a dirty checkout" do
    # c1's newest full run came from a CI checkout that regenerates
    # Package.resolved (committed "lock-c1") as "lock-ci", and whose client
    # sent its whole uncommitted list, so it is the baseline.
    setup %{project: project, account: account} do
      uncommitted = [%{path: "Package.resolved", status: "M", blob: "lock-ci", head_blob: "lock-c1"}]

      {:ok, %{run: impact_run}} =
        Runs.create(
          project,
          params(%{head_sha: "c1", baseline_sha: nil, changed_files: nil, dirty: true, uncommitted_files: uncommitted})
        )

      dirty = c1_run(project, account, %{git_dirty: true, test_impact_run_id: impact_run.id})
      %{dirty_run: dirty, impact_run: impact_run}
    end

    test "becomes the baseline, and a checkout that regenerated the same files selects", %{
      project: project,
      dirty_run: dirty_run,
      impact_run: impact_run
    } do
      assert [%{dirty_impact_run_id: dirty_id, test_run_ids: [run_id]} | _] =
               Repo.all(
                 from(b in Baseline,
                   where: b.project_id == ^project.id and not is_nil(b.dirty_impact_run_id)
                 )
               )

      assert {dirty_id, run_id} == {impact_run.id, dirty_run.id}

      changed_files = [
        %{path: "Package.resolved", status: "M", blob: "lock-ci", dirty: true},
        %{path: "Sources/Math.swift", status: "M", blob: "new", affected_modules: ["AppTests"]}
      ]

      assert {:ok, %{run: run, skipped_tests: skip}} =
               Runs.create(project, params(%{dirty: true, changed_files: changed_files}))

      assert {run.outcome, run.baseline_run_ids, run.baseline_dirty} == {"selected", [dirty_run.id], true}

      assert selected(project, run) == [
               {"AppTests", "MathTests", "testAdd()", "impacted", "Sources/Math.swift"},
               {"AppTests", "SumTests", "sum()", "no_evidence", nil}
             ]

      assert %{module: "CoreTests"} in skip

      # The lock file regenerated alike is no change; the diff isn't the commit's.
      assert {:ok, %{changed_files: [%{path: "Sources/Math.swift"}]}} =
               Storage.get_diff(project.id, Runs.diff_sha(run), "c1")

      assert Storage.get_diff(project.id, "c2", "c1") == {:error, :not_found}
    end

    test "a checkout that regenerated a tracked file otherwise falls back", %{project: project} do
      changed_files = [%{path: "Package.resolved", status: "M", blob: "lock-other", dirty: true}]

      assert {:ok, %{run: %{outcome: "fallback", reason: "tracked_file_changed", matched_path: "Package.resolved"}}} =
               Runs.create(project, params(%{dirty: true, changed_files: changed_files}))
    end

    test "a clean checkout, holding the committed tracked file, falls back", %{project: project} do
      assert {:ok, %{run: run}} = Runs.create(project, params())
      assert {run.outcome, run.reason, run.matched_path} == {"fallback", "tracked_file_changed", "Package.resolved"}

      # The run page lists the diff from the baseline's working tree.
      assert %{changed_files: files} = Selections.get_diff(run)
      assert Enum.map(files, &{&1.path, &1.blob}) == [{"Package.resolved", "lock-c1"}, {"Sources/Math.swift", "new"}]
    end

    test "an uncommitted tracked file outside the coverage paths neither falls back nor is laid over", %{
      project: project
    } do
      changed_files = [
        %{path: "Package.resolved", status: "M", blob: "lock-other", dirty: true},
        %{path: "Sources/Math.swift", status: "M", blob: "new", affected_modules: ["AppTests"]}
      ]

      assert {:ok, %{run: run}} =
               Runs.create(project, params(%{dirty: true, changed_files: changed_files, paths: ["Sources/**"]}))

      assert {run.outcome, run.baseline_dirty} == {"selected", true}
      assert {"AppTests", "MathTests", "testAdd()", "impacted", "Sources/Math.swift"} in selected(project, run)
    end

    test "a dirty run of an older client, which didn't send its whole list, makes no baseline", %{
      project: project,
      account: account
    } do
      {:ok, %{run: impact_run}} =
        Runs.create(
          project,
          params(%{
            head_sha: "c2",
            dirty: true,
            changed_files: [%{path: "Package.resolved", status: "M", blob: "lock-ci", dirty: true}]
          })
        )

      CoverageFixtures.seed_listing(account, "c2", @sources ++ ["Package.resolved"])
      c1_run(project, account, %{git_commit_sha: "c2", git_dirty: true, test_impact_run_id: impact_run.id})

      assert Repo.all(from(b in Baseline, where: b.project_id == ^project.id and b.commit_sha == "c2")) == []
    end

    test "a dirty run past 100 uncommitted files keeps the first 100 in path order and makes no baseline", %{
      project: project,
      account: account
    } do
      # Sent from Docs/101.md down: cutting in send order would drop Docs/1.md,
      # cutting in path order drops Docs/99.md, which sorts last.
      uncommitted =
        for index <- 101..1//-1, do: %{path: "Docs/#{index}.md", status: "M", blob: "w#{index}", head_blob: "h#{index}"}

      {:ok, %{run: impact_run}} =
        Runs.create(project, params(%{head_sha: "c2", baseline_sha: nil, dirty: true, uncommitted_files: uncommitted}))

      assert %{complete: false, files: files} = Storage.checkouts(project.id, [impact_run.id])[impact_run.id]
      assert length(files) == 100
      assert "Docs/1.md" in Enum.map(files, & &1.path)
      refute "Docs/99.md" in Enum.map(files, & &1.path)
      assert length(Storage.dirty_files(project.id, impact_run.id)) == 100

      CoverageFixtures.seed_listing(account, "c2", @sources ++ ["Package.resolved"])
      c1_run(project, account, %{git_commit_sha: "c2", git_dirty: true, test_impact_run_id: impact_run.id})

      assert Repo.all(from(b in Baseline, where: b.project_id == ^project.id and b.commit_sha == "c2")) == []
    end
  end

  describe "the checked-out commit's file changes" do
    # The baseline c1 on main, its file changes written.
    setup %{repository_id: repository_id} do
      GitHistory.record_branch_head(repository_id, "main", "c1", "main")
      Oban.drain_queue(queue: :coverage_deltas, with_recursion: true, with_safety: false)
      assert FileChanges.current(repository_id, "c1")
      :ok
    end

    defp tree(repository_id, sha), do: Map.new(GitHistory.commit_files(repository_id, sha), &{&1.path, &1.git_blob_id})

    test "are written from a clean checkout's diff, so its listing isn't asked for", %{
      project: project,
      repository_id: repository_id
    } do
      assert GitHistory.missing_listings(repository_id, ["c2"]) == ["c2"]

      assert {:ok, %{run: %{outcome: "selected"}}} = Runs.create(project, params())

      assert GitHistory.missing_listings(repository_id, ["c2"]) == []

      assert tree(repository_id, "c2") ==
               (@sources ++ ["Package.resolved"])
               |> Map.new(&{&1, "blob-" <> &1})
               |> Map.put("Sources/Math.swift", "new")
    end

    test "are not written from a dirty checkout's diff, nor from a capped one", %{
      project: project,
      repository_id: repository_id
    } do
      assert {:ok, _} = Runs.create(project, params(%{dirty: true}))
      assert {:ok, _} = Runs.create(project, params(%{changed_files_count: 2}))

      assert GitHistory.missing_listings(repository_id, ["c2"]) == ["c2"]
      assert CoverageFixtures.listing(repository_id, "c2") == nil
    end

    test "are written from the stored diff once the commit reaches the graph", %{
      project: project,
      repository_id: repository_id
    } do
      assert {:ok, %{run: %{outcome: "selected"}}} =
               Runs.create(project, params(%{head_sha: "c3", parent_shas: ["c1"]}))

      assert GitHistory.missing_listings(repository_id, ["c3"]) == ["c3"]

      GitHistory.record_commits(repository_id, "sha1", [CoverageFixtures.commit("c3", ["c1"], 2)])

      assert Runs.write_file_changes(project, repository_id, ["c3", "c4"]) == ["c3"]
      assert GitHistory.missing_listings(repository_id, ["c3"]) == []
      assert tree(repository_id, "c3")["Sources/Math.swift"] == "new"
    end

    test "a failed write doesn't fail the request", %{project: project, repository_id: repository_id} do
      stub(FileChanges, :write_from_diff, fn _repository_id, _sha, _base_sha, _diff, _limit -> raise "boom" end)

      assert {:ok, %{run: %{outcome: "selected"}}} = Runs.create(project, params())
      assert GitHistory.missing_listings(repository_id, ["c2"]) == ["c2"]
    end
  end

  describe "a baseline the server resolves" do
    # c1 on main with its file changes written; c2's files uploaded as a diff
    # from it, as a new client does before it asks for a selection.
    setup %{repository_id: repository_id} do
      GitHistory.record_branch_head(repository_id, "main", "c1", "main")
      Oban.drain_queue(queue: :coverage_deltas, with_recursion: true, with_safety: false)
      :ok
    end

    # The diff the run's page reads.
    defp read_diff(project, run) do
      {:ok, run} = Storage.get_run(project.id, run.id)
      Selections.get_diff(run)
    end

    defp upload_c2(repository_id, entries), do: GitHistory.record_upload(repository_id, "c2", entries, "c1")

    defp resolving(attrs \\ %{}),
      do: attrs |> params() |> Map.drop([:baseline_sha, :changed_files]) |> Map.put(:resolve_baseline, true)

    test "takes the diff from both commits' stored files", %{project: project, repository_id: repository_id} do
      assert upload_c2(repository_id, [%{path: "Sources/Math.swift", status: "M", git_blob_id: "new", mode: 0o100644}]) ==
               :written

      assert {:ok, %{run: run}} = Runs.create(project, resolving())

      assert run.outcome == "selected"
      assert run.baseline_sha == "c1"
      assert {run.requested_count, run.selected_count, run.skipped_count} == {5, 2, 3}
      assert {"AppTests", "MathTests", "testAdd()", "impacted", "Sources/Math.swift"} in selected(project, run)

      assert run.server_diff
      assert {:ok, %{changed_files_count: 1}} = Storage.get_diff(project.id, "c2", "c1")

      # Stored, so the run's page still reads it once the commit's file
      # changes are gone, as when a ref move retires them.
      Repo.update_all(from(l in CommitListing, where: l.repository_id == ^repository_id and l.sha == "c2"),
        set: [changes_ref_id: nil, changes_position: nil, changes_expires_at: nil]
      )

      assert GitHistory.changed_files(repository_id, "c1", "c2") == :unknown

      assert %{changed_files: [%{path: "Sources/Math.swift", status: "M", blob: "new"}], changed_files_count: 1} =
               read_diff(project, run)
    end

    # The server diff names no module for an added file, so a module none of
    # whose known tests is selected is listed test by test, unsharded and in
    # the catch-all shard: the tests the new file adds to it, which the server
    # has never seen, run.
    test "lists test by test a module with nothing selected, which may have gained a file", %{
      project: project,
      repository_id: repository_id
    } do
      stub(Tuist.Storage, :object_exists?, fn _key, _account -> false end)
      stub(Tuist.Storage, :generate_download_url, fn _key, _account -> "https://download.example.com" end)

      upload_c2(repository_id, [
        %{path: "Sources/Math.swift", status: "M", git_blob_id: "new", mode: 0o100644},
        %{path: "Tests/CoreTests/NewCoreTests.swift", status: "A", git_blob_id: "added", mode: 0o100644}
      ])

      assert {:ok, %{run: run, skipped_tests: skip}} = Runs.create(project, resolving())

      assert run.server_diff
      refute Enum.any?(selected(project, run), &(elem(&1, 0) == "CoreTests"))
      assert %{module: "CoreTests", suite: "CoreSuite", name: "testCore()"} in skip
      refute %{module: "CoreTests"} in skip

      Shards.create_shard_plan(project, %{
        reference: "server-diff",
        granularity: "module",
        modules: ["AppTests", "CoreTests"],
        shard_total: 2,
        test_impact_run_id: run.id
      })

      assert {:ok, catch_all} = Shards.get_shard(project, project.account, "server-diff", 1, suite_catch_all?: true)
      assert %{module: "CoreTests", suite: "CoreSuite", name: "testCore()"} in catch_all.skipped_tests
      refute %{module: "CoreTests"} in catch_all.skipped_tests
    end

    # Coverage carry reads the commit's blobs through the impact run: the
    # server diff it stored, then, for a run recorded before such diffs were
    # stored, Git file state, never the baseline runs' blobs alone.
    test "the checkout's blobs apply the server diff", %{project: project, repository_id: repository_id} do
      upload_c2(repository_id, [%{path: "Sources/Math.swift", status: "M", git_blob_id: "new", mode: 0o100644}])
      {:ok, %{run: run}} = Runs.create(project, resolving())
      {:ok, run} = Storage.get_run(project.id, run.id)

      blobs = TestEvidence.checkout_blobs(project.id, run, ["Sources/Math.swift", "Sources/Sub.swift"])

      assert blobs["Sources/Math.swift"] == "new"
      refute blobs["Sources/Sub.swift"] in [nil, "new"]

      # The stored diff outlives the commit's file changes.
      stub(GitHistory, :changed_files, fn _repository_id, _from, _to -> :unknown end)
      assert TestEvidence.checkout_blobs(project.id, run, ["Sources/Math.swift"]) == %{"Sources/Math.swift" => "new"}

      # Without either, nothing is returned.
      Repo.delete_all(from(d in DiffRecord, where: d.project_id == ^project.id))
      assert TestEvidence.checkout_blobs(project.id, run, ["Sources/Math.swift"]) == %{}
    end

    test "decides a diff past 5,000 files whole", %{project: project, repository_id: repository_id} do
      added =
        for index <- 1..5_001, do: %{path: "Docs/#{index}.md", status: "A", git_blob_id: "d#{index}", mode: 0o100644}

      assert upload_c2(repository_id, added) == :written

      assert {:ok, %{run: run}} = Runs.create(project, resolving())

      assert run.outcome == "selected"

      assert %{changed_files_count: 5_001, changed_files: files} =
               read_diff(project, run)

      assert length(files) == 5_001
    end

    test "falls back with the client's reason, counting the baseline's tests, while the checkout's files aren't stored",
         %{project: project} do
      assert {:ok, %{run: run, skipped_tests: nil}} = Runs.create(project, resolving())

      assert {run.outcome, run.reason, run.baseline_sha} == {"fallback", "diff_unavailable", "c1"}
      assert {run.requested_count, run.selected_count, run.skipped_count} == {5, 5, 0}

      assert {:ok, %{run: run}} =
               Runs.create(
                 project,
                 resolving(%{fallback_reason: "commit_files_pending"})
               )

      assert {run.outcome, run.reason, run.baseline_sha} == {"fallback", "commit_files_pending", "c1"}
      assert Storage.get_diff(project.id, "c2", "c1") == {:error, :not_found}
    end

    test "selects despite the client's reason once the checkout's files are stored", %{
      project: project,
      repository_id: repository_id
    } do
      upload_c2(repository_id, [%{path: "Sources/Math.swift", status: "M", git_blob_id: "new", mode: 0o100644}])

      assert {:ok, %{run: run}} =
               Runs.create(project, resolving(%{fallback_reason: "commit_files_pending"}))

      assert {run.outcome, run.reason} == {"selected", ""}
    end

    test "lays a dirty checkout's uncommitted changes over the stored diff", %{
      project: project,
      repository_id: repository_id
    } do
      assert upload_c2(repository_id, [%{path: "Sources/Math.swift", status: "M", git_blob_id: "new", mode: 0o100644}]) ==
               :written

      # Strings.swift changed in the working tree; Math.swift went back to the
      # baseline's content. A current client sends them as its whole
      # uncommitted list and no diff; an older one as changed files marked
      # `dirty`.
      uncommitted = [
        %{path: "Sources/Strings.swift", status: "M", blob: "wip", head_blob: "blob-Sources/Strings.swift"},
        %{path: "Sources/Math.swift", status: "M", blob: "blob-Sources/Math.swift", head_blob: "new"}
      ]

      older_client =
        Enum.map(uncommitted, &(&1 |> Map.delete(:head_blob) |> Map.merge(%{affected_modules: [], dirty: true})))

      for request <- [%{uncommitted_files: uncommitted}, %{changed_files: older_client}] do
        assert {:ok, %{run: run}} = Runs.create(project, %{dirty: true} |> resolving() |> Map.merge(request))

        assert {run.outcome, run.reason} == {"selected", ""}

        # Stored under the run either way; only a current client's request
        # holds its uncommitted list whole, so only its diff could be taken
        # again from the commits' files.
        assert run.server_diff == Map.has_key?(request, :uncommitted_files)
        assert {:ok, %{changed_files_count: 1}} = Storage.get_diff(project.id, Runs.diff_sha(run), "c1")

        assert %{changed_files: [%{path: "Sources/Strings.swift", blob: "wip", dirty: true}]} =
                 read_diff(project, run)

        assert {"AppTests", "StringTests", "testUpper()", "impacted", "Sources/Strings.swift"} in selected(project, run)
        refute Enum.any?(selected(project, run), &(elem(&1, 4) == "Sources/Math.swift"))
      end

      assert Storage.get_diff(project.id, "c2", "c1") == {:error, :not_found}
    end

    test "records the walk's reason when there's no baseline", %{project: project} do
      assert {:ok, %{run: run}} = Runs.create(project, resolving(%{head_sha: "unknown"}))
      assert {run.outcome, run.reason} == {"fallback", "history_unknown"}
    end
  end

  describe "shard plans" do
    setup do
      stub(Tuist.Storage, :object_exists?, fn _key, _account -> false end)
      stub(Tuist.Storage, :generate_download_url, fn _key, _account -> "https://download.example.com" end)
      :ok
    end

    test "distribute the suites with selected tests, and each shard skips what selection skipped", %{
      project: project
    } do
      {:ok, %{run: run}} = Runs.create(project, params())

      %{plan: plan, shard_count: 2} =
        Shards.create_shard_plan(project, %{
          reference: "ref",
          granularity: "module",
          modules: ["AppTests", "CoreTests"],
          shard_total: 2,
          test_impact_run_id: run.id
        })

      assert plan.granularity == "suite"
      assert plan.test_impact_run_id == run.id

      # MathTests' selected test takes longer, so it gets a shard of its own.
      opts = [suite_catch_all?: true]
      assert {:ok, first} = Shards.get_shard(project, project.account, "ref", 0, opts)
      assert first.suites == %{"AppTests" => ["MathTests"]}
      assert first.skipped_tests == [%{module: "AppTests", suite: "MathTests", name: "testSub()"}]

      assert {:ok, catch_all} = Shards.get_shard(project, project.account, "ref", 1, opts)

      assert catch_all.skipped_tests == [
               %{module: "AppTests", suite: "MathTests"},
               %{module: "AppTests", suite: "StringTests", name: "testUpper()"},
               %{module: "CoreTests"}
             ]
    end

    test "the catch-all shard names a module that gained a file test by test", %{project: project} do
      new_file = %{path: "Tests/CoreTests/NewTests.swift", status: "A", blob: "new", affected_modules: ["CoreTests"]}
      {:ok, %{run: run}} = Runs.create(project, params(%{changed_files: [new_file | params().changed_files]}))

      Shards.create_shard_plan(project, %{
        reference: "added",
        granularity: "module",
        modules: ["AppTests", "CoreTests"],
        shard_total: 2,
        test_impact_run_id: run.id
      })

      assert {:ok, catch_all} = Shards.get_shard(project, project.account, "added", 1, suite_catch_all?: true)

      assert catch_all.skipped_tests == [
               %{module: "AppTests", suite: "MathTests"},
               %{module: "AppTests", suite: "StringTests", name: "testUpper()"},
               %{module: "CoreTests", suite: "CoreSuite", name: "testCore()"}
             ]
    end

    test "plan as without a selection when the run fell back, keeping the run", %{project: project} do
      {:ok, %{run: run}} = Runs.create(project, params(%{baseline_sha: nil}))

      %{plan: plan} =
        Shards.create_shard_plan(project, %{
          reference: "ref",
          modules: ["AppTests"],
          shard_total: 1,
          test_impact_run_id: run.id
        })

      assert plan.granularity == "module"
      assert plan.test_impact_run_id == run.id
      assert {:ok, shard} = Shards.get_shard(project, project.account, "ref", 0)
      assert shard.test_impact_run_id == run.id
      refute Map.has_key?(shard, :skipped_tests)
    end
  end

  describe "Mix" do
    # The baseline c1 ran MyApp.MathTest (`adds` and `subtracts` outside any
    # describe, `upcase/1 upcases` in one, and `doubles`, which overlapped a
    # test of another module and has no evidence of its own) and
    # MyApp.CoreTest (`boots`), as `mix tuist.test --cover` reports them.
    @mix_sources ~w(lib/my_app/math.ex lib/my_app/strings.ex lib/my_app/core.ex)

    setup %{project: project} do
      account = Repo.preload(project, :account).account
      test_case = &%{name: &1, test_suite_name: &2, status: "success", duration: 20}
      scope = &%{kind: "test", module: &1, suite: &2, name: &3, files: [&4], lines: [[1, 1]]}

      CoverageFixtures.run_with_coverage(project, account, [], %{
        build_system: "mix",
        scheme: nil,
        git_commit_sha: "c1",
        xcode_coverage: nil,
        coverage: %{tool: "cover", partial: false, files: Enum.map(@mix_sources, &CoverageFixtures.file(&1, [1]))},
        test_modules: [
          %{
            name: "MyApp.MathTest",
            status: "success",
            duration: 1,
            test_cases: [
              test_case.("adds", nil),
              test_case.("subtracts", nil),
              test_case.("upcases", "upcase/1"),
              test_case.("doubles", nil)
            ]
          },
          %{name: "MyApp.CoreTest", status: "success", duration: 1, test_cases: [test_case.("boots", nil)]}
        ],
        coverage_evidence: %{
          paths: @mix_sources,
          scopes: [
            scope.("MyApp.MathTest", "", "adds", 0),
            scope.("MyApp.MathTest", "", "subtracts", 0),
            scope.("MyApp.MathTest", "upcase/1", "upcases", 1),
            scope.("MyApp.CoreTest", "", "boots", 2)
          ],
          overlapped_tests: [%{module: "MyApp.MathTest", suite: "", name: "doubles"}]
        }
      })

      :ok
    end

    defp mix_params(attrs \\ %{}) do
      Map.merge(
        %{
          build_system: "mix",
          head_sha: "c2",
          baseline_sha: "c1",
          git_branch: "feature",
          modules: [%{name: "MyApp.CoreTest"}, %{name: "MyApp.MathTest"}],
          changed_files: [
            %{path: "lib/my_app/strings.ex", status: "M", blob: "new", affected_modules: ["MyApp.MathTest"]}
          ],
          mix: %{app: "my_app"}
        },
        attrs
      )
    end

    test "selects from a Mix run's evidence and stores the mix block as the build context", %{project: project} do
      assert {:ok, %{run: run, skipped_tests: skip}} = Runs.create(project, mix_params())

      assert run.outcome == "selected"
      assert run.build_system == "mix"
      assert run.build_context == %{"app" => "my_app"}
      assert {run.requested_count, run.selected_count, run.skipped_count} == {5, 2, 3}

      assert selected(project, run) == [
               {"MyApp.MathTest", "", "doubles", "no_evidence", nil},
               {"MyApp.MathTest", "upcase/1", "upcases", "impacted", "lib/my_app/strings.ex"}
             ]

      assert skip == [
               %{module: "MyApp.CoreTest"},
               %{module: "MyApp.MathTest", suite: "", name: "adds"},
               %{module: "MyApp.MathTest", suite: "", name: "subtracts"}
             ]
    end

    # A migration changes the schema every test's database starts from, which
    # no test's evidence shows.
    test "falls back when a migration changed", %{project: project} do
      project = project |> Ecto.Changeset.change(build_system: :mix) |> Repo.update!()
      migration = "server/priv/repo/migrations/20261126000000_add_column.exs"
      changed_files = [%{path: migration, status: "A", blob: "new", affected_modules: ["MyApp.MathTest"]}]

      assert {:ok, %{run: run, skipped_tests: nil}} = Runs.create(project, mix_params(%{changed_files: changed_files}))
      assert {run.outcome, run.reason, run.matched_path} == {"fallback", "tracked_file_changed", migration}
    end

    test "scopes the baseline to the mix block's scheme", %{project: project} do
      assert {:ok, %{run: run, skipped_tests: nil}} =
               Runs.create(project, mix_params(%{mix: %{scheme: "postgres-16", app: "my_app"}}))

      assert {run.outcome, run.reason} == {"fallback", "no_baseline"}
      assert run.build_context == %{"scheme" => "postgres-16", "app" => "my_app"}
    end

    test "ignores another build system's block", %{project: project} do
      assert {:ok, %{run: run}} = Runs.create(project, mix_params(%{mix: nil, xcode: %{scheme: "postgres-16"}}))

      assert run.outcome == "selected"
      assert run.build_context == %{}
    end

    test "a shard plan balances the modules sent, and each shard reads the whole skip list and the run", %{
      project: project
    } do
      stub(Tuist.Storage, :object_exists?, fn _key, _account -> false end)
      {:ok, %{run: run}} = Runs.create(project, mix_params())

      %{plan: plan} =
        Shards.create_shard_plan(project, %{
          reference: "mix-ref",
          granularity: "module",
          modules: ["MyApp.MathTest"],
          shard_total: 1,
          test_impact_run_id: run.id
        })

      assert {plan.granularity, plan.test_impact_run_id} == {"module", run.id}
      assert {:ok, shard} = Shards.get_shard(project, project.account, "mix-ref", 0)
      assert shard.modules == ["MyApp.MathTest"]
      assert shard.test_impact_run_id == run.id
      assert shard.skipped_tests == skip_list_of(project, run)
      assert length(shard.skipped_tests) == 3
    end

    test "a shard plan keeps a run that fell back, whose shards read the run without a skip list", %{
      project: project
    } do
      stub(Tuist.Storage, :object_exists?, fn _key, _account -> false end)
      {:ok, %{run: run}} = Runs.create(project, mix_params(%{mix: %{scheme: "postgres-16", app: "my_app"}}))
      assert {run.outcome, run.reason} == {"fallback", "no_baseline"}

      %{plan: plan} =
        Shards.create_shard_plan(project, %{
          reference: "mix-fallback-ref",
          granularity: "module",
          modules: ["MyApp.CoreTest", "MyApp.MathTest"],
          shard_total: 1,
          test_impact_run_id: run.id
        })

      assert {plan.granularity, plan.test_impact_run_id} == {"module", run.id}
      assert {:ok, shard} = Shards.get_shard(project, project.account, "mix-fallback-ref", 0)
      assert Enum.sort(shard.modules) == ["MyApp.CoreTest", "MyApp.MathTest"]
      assert shard.test_impact_run_id == run.id
      refute Map.has_key?(shard, :skipped_tests)
    end
  end

  describe "Cargo" do
    # The baseline c1 ran `tuist cargo nextest run` on x86_64 Linux: the
    # binary calc (calc's library unit tests, `ops::tests::adds` and
    # `ops::tests::subtracts`, each over its own file) and calc::api (an
    # integration test, `api_works`, outside any module), with per-test
    # evidence, since nextest runs each test in its own process.
    @cargo_sources ~w(crates/calc/src/add.rs crates/calc/src/sub.rs crates/calc/src/lib.rs)
    @triple "x86_64-unknown-linux-gnu"

    setup %{project: project} do
      account = Repo.preload(project, :account).account
      test_case = &%{name: &1, test_suite_name: &2, status: "success", duration: 20}
      scope = &%{kind: "test", module: &1, suite: &2, name: &3, files: [&4], lines: [[1, 1]]}

      CoverageFixtures.run_with_coverage(project, account, [], %{
        build_system: "cargo",
        scheme: "nextest",
        git_commit_sha: "c1",
        xcode_coverage: nil,
        coverage: %{
          tool: "llvm-cov",
          partial: false,
          platform: @triple,
          files: Enum.map(@cargo_sources, &CoverageFixtures.file(&1, [1]))
        },
        test_modules: [
          %{
            name: "calc",
            status: "success",
            duration: 1,
            test_cases: [test_case.("adds", "ops::tests"), test_case.("subtracts", "ops::tests")]
          },
          %{name: "calc::api", status: "success", duration: 1, test_cases: [test_case.("api_works", "")]}
        ],
        coverage_evidence: %{
          paths: @cargo_sources,
          scopes: [
            scope.("calc", "ops::tests", "adds", 0),
            scope.("calc", "ops::tests", "subtracts", 1),
            scope.("calc::api", "", "api_works", 2)
          ]
        }
      })

      :ok
    end

    defp cargo_params(attrs \\ %{}) do
      Map.merge(
        %{
          build_system: "cargo",
          head_sha: "c2",
          baseline_sha: "c1",
          git_branch: "feature",
          platform: @triple,
          scope: "nextest",
          modules: [%{name: "calc"}, %{name: "calc::api"}],
          changed_files: [
            %{path: "crates/calc/src/sub.rs", status: "M", blob: "new", affected_modules: ["calc", "calc::api"]}
          ]
        },
        attrs
      )
    end

    test "selects from a nextest run's per-test evidence, scoped by its scheme and target", %{project: project} do
      assert {:ok, %{run: run, skipped_tests: skip}} = Runs.create(project, cargo_params())

      assert {run.outcome, run.build_system, run.platform} == {"selected", "cargo", @triple}
      assert run.build_context == %{"scheme" => "nextest"}
      assert {run.requested_count, run.selected_count, run.skipped_count} == {3, 1, 2}
      assert selected(project, run) == [{"calc", "ops::tests", "subtracts", "impacted", "crates/calc/src/sub.rs"}]
      assert skip == [%{module: "calc", suite: "ops::tests", name: "adds"}, %{module: "calc::api"}]
    end

    test "finds no baseline for plain cargo test's scheme or another target", %{project: project} do
      for attrs <- [%{scope: "cargo test"}, %{platform: "aarch64-apple-darwin"}] do
        assert {:ok, %{run: run, skipped_tests: nil}} = Runs.create(project, cargo_params(attrs))
        assert {run.outcome, run.reason} == {"fallback", "no_baseline"}
      end
    end

    test "falls back when Cargo.lock changed", %{project: project} do
      project = project |> Ecto.Changeset.change(build_system: :cargo) |> Repo.update!()
      changed_files = [%{path: "Cargo.lock", status: "M", blob: "new"}]

      assert {:ok, %{run: run, skipped_tests: nil}} = Runs.create(project, cargo_params(%{changed_files: changed_files}))
      assert {run.outcome, run.reason, run.matched_path} == {"fallback", "tracked_file_changed", "Cargo.lock"}
    end

    test "a shard plan balances the binaries sent, and each shard reads the whole skip list and the run", %{
      project: project
    } do
      stub(Tuist.Storage, :object_exists?, fn _key, _account -> false end)
      {:ok, %{run: run}} = Runs.create(project, cargo_params())

      %{plan: plan} =
        Shards.create_shard_plan(project, %{
          reference: "cargo-ref",
          granularity: "module",
          modules: ["calc"],
          shard_total: 1,
          test_impact_run_id: run.id
        })

      assert {plan.granularity, plan.test_impact_run_id} == {"module", run.id}
      assert {:ok, shard} = Shards.get_shard(project, project.account, "cargo-ref", 0)
      assert shard.modules == ["calc"]
      assert shard.test_impact_run_id == run.id
      assert shard.skipped_tests == [%{module: "calc", suite: "ops::tests", name: "adds"}, %{module: "calc::api"}]
    end
  end

  defp skip_list_of(project, run), do: Runs.skipped_tests(project.id, run.id)

  describe "whole_modules?/1" do
    test "skips a module whole unless the server took the diff, except on Mix" do
      assert Runs.whole_modules?(%{build_system: "xcode", server_diff: false})
      refute Runs.whole_modules?(%{build_system: "xcode", server_diff: true})
      refute Runs.whole_modules?(%{build_system: "gradle", server_diff: true})
      refute Runs.whole_modules?(%{build_system: "cargo", server_diff: true})
      assert Runs.whole_modules?(%{build_system: "mix", server_diff: true})
    end
  end

  describe "skip_entries/2" do
    test "skips a module whole only when none of its tests is selected" do
      tests = [
        %{test_case_id: "a", module_name: "A", suite_name: "S", name: "t1"},
        %{test_case_id: "b", module_name: "A", suite_name: "S", name: "t2"},
        %{test_case_id: "c", module_name: "B", suite_name: "S", name: "t1"},
        %{test_case_id: "d", module_name: "C", suite_name: "S", name: "t1"}
      ]

      assert Runs.skip_entries(tests, MapSet.new(["a", "d"])) == [
               %{module: "A", suite: "S", name: "t2"},
               %{module: "B"}
             ]

      assert Runs.skip_entries(tests, MapSet.new(["a", "d"]), false) == [
               %{module: "A", suite: "S", name: "t2"},
               %{module: "B", suite: "S", name: "t1"}
             ]
    end
  end
end
