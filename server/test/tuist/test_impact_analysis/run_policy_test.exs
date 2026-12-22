defmodule Tuist.TestImpactAnalysis.RunPolicyTest do
  use TuistTestSupport.Cases.DataCase, async: true

  alias Tuist.Repo
  alias Tuist.TestImpactAnalysis.RunPolicy
  alias Tuist.TestImpactAnalysis.TestEvidence
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.CoverageFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistTestSupport.Fixtures.TestSelectionFixtures

  defp policy(rules, long_lived \\ ["{default_branch}"]) do
    %RunPolicy{
      long_lived_branches: long_lived,
      rules: Enum.map(rules, fn {branches, mode} -> %RunPolicy.Rule{branches: branches, mode: mode} end)
    }
  end

  describe "match/3" do
    test "the first matching rule wins and the catch-all answers every other branch" do
      policy =
        policy([
          {["gh-readonly-queue/**"], "all"},
          {["{default_branch}"], "all_record"},
          {["*"], "select"}
        ])

      assert %{position: 1} = RunPolicy.match(policy, "gh-readonly-queue/master/pr-12-abc", "master")
      assert %{position: 2, long_lived: true} = RunPolicy.match(policy, "master", "master")
      assert %{position: 3, long_lived: false} = RunPolicy.match(policy, "feature/login", "master")
    end

    test "a single star stays within one segment, a double star crosses slashes" do
      policy = policy([{["release/*"], "all_record"}, {["*"], "select"}])

      assert %{position: 1} = RunPolicy.match(policy, "release/1.2", "main")
      assert %{position: 2} = RunPolicy.match(policy, "release/1.2/hotfix", "main")
    end

    test "{long_lived_branches} matches any long-lived branch" do
      policy =
        policy([{["{long_lived_branches}"], "auto"}, {["*"], "select"}], ["{default_branch}", "release/*"])

      assert %{position: 1, long_lived: true} = RunPolicy.match(policy, "release/2.0", "main")
      assert %{position: 1} = RunPolicy.match(policy, "main", "main")
      assert %{position: 2} = RunPolicy.match(policy, "releases", "main")
    end
  end

  describe "long_lived_regex/2" do
    # PostgreSQL and Elixir run different regular expression engines, so every
    # pattern is matched against every branch in both.
    test "matches in PostgreSQL the branches long_lived?/3 does" do
      patterns = ["{default_branch}", "develop", "release/*", "hotfix/**", "v?.x", "a+b(c)|d$#-&!", "**-stable"]

      branches =
        ~w[main mainx xmain develop develop/x release release/ release/1.2 release/1.2/fix prerelease/1 hotfix/a hotfix/a/b
           v1.x v12.x v1ax v/.x vé.x a+b(c)|d$#-&! aab(c) d d$ 1.2-stable team/1.2-stable stable Release/1]

      for long_lived <- [[], patterns | Enum.map(patterns, &[&1])], default <- ["main", "release/1.2", "d$"] do
        policy = policy([{["*"], "select"}], long_lived)

        %{rows: rows} =
          Repo.query!("SELECT b FROM unnest($1::text[]) b WHERE b ~ $2", [
            branches,
            RunPolicy.long_lived_regex(policy, default)
          ])

        assert List.flatten(rows) == Enum.filter(branches, &RunPolicy.long_lived?(policy, &1, default))
      end

      assert RunPolicy.long_lived?(policy([], ["v?.x"]), "vé.x", "main")
    end
  end

  describe "evidence_needed/6" do
    test "needs evidence without a baseline, after a tracked change, when the baseline diverged, when none was recorded lately, or when a changed file reaches too many tests, asking the costly checks last" do
      baseline = %{run_ids: ["run"]}
      now = ~U[2026-12-18 12:00:00Z]
      share = %{measured_files: 100, diff_files: 3, changed_files: nil}
      kept = fn -> Map.put(share, :diverged, false) end
      diverged = fn -> Map.put(%{share | changed_files: 11}, :diverged, true) end
      at = fn seconds_ago -> fn -> DateTime.add(now, -seconds_ago, :second) end end
      reach = %{reach_path: "lib/env.ex", reach_tests: 30, evidence_tests: 100}
      narrow = fn -> Map.put(reach, :wide, false) end
      wide = fn -> Map.put(reach, :wide, true) end
      never = fn -> flunk("must not be asked") end

      assert RunPolicy.evidence_needed(nil, true, never, never, never, now) == {"no_baseline", %{}}
      assert RunPolicy.evidence_needed(baseline, true, never, never, never, now) == {"tracked_file_changed", %{}}

      assert RunPolicy.evidence_needed(baseline, false, diverged, never, never, now) ==
               {"baseline_diverged", %{share | changed_files: 11}}

      # 24 hours is the boundary: one second past it needs evidence.
      assert {"not_recorded_recently", %{recorded_at: nil}} =
               RunPolicy.evidence_needed(baseline, false, kept, fn -> nil end, never, now)

      assert {"not_recorded_recently", _facts} =
               RunPolicy.evidence_needed(baseline, false, kept, at.(86_401), never, now)

      recorded = %{recorded_at: DateTime.add(now, -86_400, :second)}

      assert RunPolicy.evidence_needed(baseline, false, kept, at.(86_400), wide, now) ==
               {"wide_reach", share |> Map.merge(recorded) |> Map.merge(reach)}

      assert RunPolicy.evidence_needed(baseline, false, kept, at.(86_400), narrow, now) ==
               {nil, share |> Map.merge(recorded) |> Map.merge(reach)}
    end
  end

  describe "widest_reach/3" do
    # Eight tests confirmed by the baseline run, in its scope: lib/env.ex is
    # in three of their versions, lib/b.ex in two and lib/a.ex in one. A test of another run, and
    # one of the same run in another scope, also executed lib/env.ex.
    setup do
      project = ProjectsFixtures.project_fixture()
      run_id = UUIDv7.generate()
      scope = TestEvidence.scope("App", "linux")

      evidence = fn index, files, attrs ->
        test = %{test_case_id: UUIDv7.generate(), module_name: "M", suite_name: "S#{index}"}

        TestSelectionFixtures.evidence_fixture(
          Keyword.merge([project_id: project.id, test: test, files: files, test_run_id: run_id, scope: scope], attrs)
        )
      end

      for index <- 1..3, do: evidence.(index, ["lib/env.ex", "lib/s#{index}.ex"], [])
      evidence.(4, ["lib/a.ex"], [])
      for index <- 5..6, do: evidence.(index, ["lib/b.ex", "lib/s#{index}.ex"], [])
      for index <- 7..8, do: evidence.(index, ["lib/s#{index}.ex"], [])
      evidence.(9, ["lib/env.ex"], test_run_id: UUIDv7.generate())
      evidence.(10, ["lib/env.ex"], scope: TestEvidence.scope("Other", "linux"))

      %{project: project, baseline: %{run_ids: [run_id], record: %{scheme: "App", platform: "linux"}}}
    end

    test "is the changed path the most of the baseline's tests executed, wide past 25% of them", %{
      project: project,
      baseline: baseline
    } do
      # 3 of 8 is 37.5%; lib/a.ex alone is 1 of 8, 12.5%.
      assert RunPolicy.widest_reach(project.id, baseline, ["lib/a.ex", "lib/env.ex", "README.md"]) ==
               %{wide: true, reach_path: "lib/env.ex", reach_tests: 3, evidence_tests: 8}

      assert RunPolicy.widest_reach(project.id, baseline, ["lib/a.ex"]) ==
               %{wide: false, reach_path: "lib/a.ex", reach_tests: 1, evidence_tests: 8}

      # 2 of 8 is 25%, not more.
      assert %{wide: false, reach_path: "lib/b.ex", reach_tests: 2} =
               RunPolicy.widest_reach(project.id, baseline, ["lib/a.ex", "lib/b.ex"])

      assert RunPolicy.widest_reach(project.id, baseline, ["README.md"]) ==
               %{wide: false, reach_path: nil, reach_tests: 0, evidence_tests: 8}

      assert RunPolicy.widest_reach(project.id, baseline, []) ==
               %{wide: false, reach_path: nil, reach_tests: 0, evidence_tests: 0}
    end
  end

  describe "changed_share/3" do
    # A baseline whose run measured 20 repository files, a test file among
    # them, and a path without a blob, which Git doesn't know.
    setup do
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      project = ProjectsFixtures.project_fixture(account_id: account.id)
      measured = for index <- 1..19, do: "lib/file_#{index}.ex"

      files =
        Enum.map(measured, &CoverageFixtures.file(&1, [1])) ++
          [
            CoverageFixtures.file("test/file_test.exs", [1], is_test: true),
            CoverageFixtures.file("/tmp/generated.ex", [1], git_blob_id: "")
          ]

      run = CoverageFixtures.run_with_coverage(project, account, files, %{recompute: false})
      %{project: project, run: run, measured: measured}
    end

    test "is more than 10% of the files the baseline measured changing, counting only those it measured", %{
      project: project,
      run: run,
      measured: measured
    } do
      baseline = %{run_ids: [run.id], record: %{measured_files: nil}}
      others = for index <- 1..50, do: "other_project/file_#{index}.ex"

      assert RunPolicy.measured_files(project.id, [run.id]) == 20

      # 2 of 20 is 10%, not more; a third file, the test file included, is.
      assert %{diverged: false, measured_files: 20, diff_files: 52, changed_files: 2} =
               RunPolicy.changed_share(project.id, baseline, Enum.take(measured, 2) ++ others)

      assert %{diverged: true, changed_files: 3} =
               RunPolicy.changed_share(project.id, baseline, Enum.take(measured, 2) ++ ["test/file_test.exs"])

      # Unknown to Git, or never measured: neither counts.
      assert %{diverged: false, changed_files: 2} =
               RunPolicy.changed_share(project.id, baseline, [
                 "/tmp/generated.ex",
                 "README.md" | Enum.take(measured, 2)
               ])

      assert %{diverged: false, measured_files: nil, diff_files: 0} = RunPolicy.changed_share(project.id, baseline, [])
    end

    test "uses the baseline's stored count, and reads no changed paths for a diff too small to cross the threshold", %{
      project: project,
      run: run,
      measured: measured
    } do
      # A stored count of 100 means 11 changed files to cross: three can't,
      # so they aren't counted, even though the runs measured all of them.
      stored = %{run_ids: [run.id], record: %{measured_files: 100}}

      assert RunPolicy.changed_share(project.id, stored, Enum.take(measured, 3)) ==
               %{diverged: false, measured_files: 100, diff_files: 3, changed_files: nil}

      # With a stored count of 20 the same diff is read, and crosses.
      assert %{diverged: true, measured_files: 20, changed_files: 3} =
               RunPolicy.changed_share(project.id, %{stored | record: %{measured_files: 20}}, Enum.take(measured, 3))
    end
  end

  describe "last_recorded_at/2" do
    test "is the newest recording baseline of the same repository, scheme and platform" do
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      project = ProjectsFixtures.project_fixture(account_id: account.id)
      now = DateTime.utc_now()
      at = fn hours -> DateTime.add(now, -hours * 3_600, :second) end

      baseline = fn attrs ->
        TestSelectionFixtures.baseline_record_fixture(Keyword.merge([project_id: project.id], attrs))
      end

      newest = baseline.(evidence_collected: true, ran_at: at.(30))
      baseline.(evidence_collected: true, ran_at: at.(40))
      # Newer, but each differs from the scope or didn't record.
      baseline.(evidence_collected: false, ran_at: at.(1))
      baseline.(evidence_collected: true, ran_at: at.(2), scheme: "Other")
      baseline.(evidence_collected: true, ran_at: at.(2), platform: "macos")
      baseline.(evidence_collected: true, ran_at: at.(2), repository_id: 2)

      scope = %{repository_id: newest.repository_id, record: newest}
      assert DateTime.compare(RunPolicy.last_recorded_at(project.id, scope), at.(30)) == :eq

      other_project = ProjectsFixtures.project_fixture(account_id: account.id)
      assert RunPolicy.last_recorded_at(other_project.id, scope) == nil
    end
  end

  describe "resolve/2" do
    test "auto records with every test when evidence is needed and selects otherwise; all_record always runs every test" do
      facts = %{measured_files: 10}
      needed = fn -> {"baseline_diverged", facts} end
      fresh = fn -> {nil, facts} end
      never = fn -> flunk("evidence_needed must not be asked") end

      assert RunPolicy.resolve("auto", needed) == {"all", "test", "baseline_diverged", facts}
      assert RunPolicy.resolve("auto", fresh) == {"select", "run", "evidence_recent", facts}
      assert RunPolicy.resolve("all_record", needed) == {"all", "test", "baseline_diverged", facts}
      assert RunPolicy.resolve("all_record", fresh) == {"all", "run", "evidence_recent", facts}
      assert RunPolicy.resolve("all", never) == {"all", "run", "rule", %{}}
      assert RunPolicy.resolve("select", never) == {"select", "run", "rule", %{}}
    end
  end

  describe "update/2" do
    test "stores a policy that ends with the catch-all and rejects one that doesn't" do
      project = ProjectsFixtures.project_fixture()
      assert RunPolicy.get(project).rules == RunPolicy.defaults(project.id).rules

      assert {:ok, _policy} =
               RunPolicy.update(project, %{
                 long_lived_branches: ["{default_branch}", "release/*"],
                 rules: [
                   %{branches: ["gh-readonly-queue/**"], mode: "all"},
                   %{branches: ["*"], mode: "select"}
                 ]
               })

      assert [%{branches: ["gh-readonly-queue/**"]}, %{branches: ["*"]}] = RunPolicy.get(project).rules

      assert {:error, changeset} =
               RunPolicy.update(project, %{rules: [%{branches: ["main"], mode: "all"}]})

      assert %{rules: ["must end with the catch-all rule"]} = errors_on(changeset)

      assert {:error, _changeset} =
               RunPolicy.update(project, %{rules: [%{branches: ["*"], mode: "none"}]})

      :ok = RunPolicy.reset(project)
      assert RunPolicy.get(project).rules == RunPolicy.defaults(project.id).rules
    end

    test "rejects patterns that aren't branch names, globs or tokens" do
      project = ProjectsFixtures.project_fixture()
      catch_all = %{branches: ["*"], mode: "select"}

      assert {:error, changeset} =
               RunPolicy.update(project, %{long_lived_branches: ["release branch"], rules: [catch_all]})

      assert %{long_lived_branches: [_]} = errors_on(changeset)

      assert {:error, changeset} =
               RunPolicy.update(project, %{
                 long_lived_branches: [],
                 rules: [%{branches: ["{default-branch}"], mode: "all_record"}, catch_all]
               })

      assert %{rules: [%{branches: [_]}, %{}]} = errors_on(changeset)
    end
  end

  describe "pattern_error/2" do
    test "accepts what Git accepts as a branch, with * and ? as wildcards" do
      for pattern <- ["main", "release/*", "gh-readonly-queue/**", "feature/v1.?", "{default_branch}"] do
        assert RunPolicy.pattern_error(pattern, :rule) == nil, pattern
        assert RunPolicy.pattern_error(pattern, :long_lived) == nil, pattern
      end

      assert RunPolicy.pattern_error("{long_lived_branches}", :rule) == nil
      assert RunPolicy.pattern_error("*", :rule) == nil
    end

    test "rejects what Git refuses, unknown tokens, and long-lived patterns that match every branch" do
      for pattern <- [
            "has space",
            "a..b",
            "a:b",
            "/main",
            "main/",
            "a//b",
            "-main",
            ".hidden",
            "x.lock",
            "main.",
            "a~b",
            "[a]"
          ] do
        assert RunPolicy.pattern_error(pattern, :rule) == :not_a_branch, pattern
      end

      assert RunPolicy.pattern_error("{default-branch}", :rule) == :unknown_token
      assert RunPolicy.pattern_error("{long_lived_branches}", :long_lived) == :unknown_token
      assert RunPolicy.pattern_error("*", :long_lived) == :too_broad
      assert RunPolicy.pattern_error("**", :long_lived) == :too_broad
      assert RunPolicy.pattern_error(String.duplicate("a", 256), :rule) == :too_long
    end
  end
end
