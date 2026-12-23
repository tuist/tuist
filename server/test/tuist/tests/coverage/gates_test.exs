defmodule Tuist.Tests.Coverage.GatesTest do
  use TuistTestSupport.Cases.DataCase, async: false
  use Mimic

  alias Tuist.Tests.Coverage.Commits
  alias Tuist.Tests.Coverage.Comparison
  alias Tuist.Tests.Coverage.Gates
  alias Tuist.VCS
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.CommandEventsFixtures
  alias TuistTestSupport.Fixtures.CoverageFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistTestSupport.Fixtures.XcodeFixtures

  setup do
    account = AccountsFixtures.user_fixture(preload: [:account]).account

    project =
      ProjectsFixtures.project_fixture(
        account_id: account.id,
        default_branch: "main",
        vcs_connection: [repository_full_handle: "tuist/app"]
      )

    CoverageFixtures.seed_history(
      account,
      [CoverageFixtures.commit("m", [], 0), CoverageFixtures.commit("p", ["m"], 1)],
      branch_heads: [main: "m"]
    )

    %{account: account, project: project}
  end

  defp file(path, covered, total, target),
    do: CoverageFixtures.file(path, List.duplicate(1, covered) ++ List.duplicate(0, total - covered), targets: [target])

  defp base(project, account, files) do
    CoverageFixtures.run_with_coverage(project, account, files, %{git_commit_sha: "m"})
    Commits.signal_complete(project, "m")
  end

  defp head(project, account, files, attrs \\ %{}) do
    CoverageFixtures.run_with_coverage(
      project,
      account,
      files,
      Map.merge(
        %{
          git_commit_sha: "p",
          git_branch: "feature",
          git_ref: "refs/pull/7/merge",
          is_pull_request: true,
          pull_request_number: 7,
          base_branch: "main",
          merge_base_sha: "m"
        },
        attrs
      )
    )

    Commits.signal_complete(project, "p")
  end

  # `rules` maps each module, "" for the project, to its rule's values, and
  # `changed` each changed path to its changed lines, `:removed` for a deleted
  # file.
  defp evaluate(project, rules, changed) do
    {removed, present} = Enum.split_with(changed, fn {_path, lines} -> lines == :removed end)

    diff =
      {:ok,
       %{
         files: Enum.map(present, fn {path, lines} -> %{path: path, added_lines: Enum.to_list(lines)} end),
         removed_paths: Enum.map(removed, &elem(&1, 0)),
         truncated: false
       }}

    stub(VCS, :changed_lines, fn _project, "m", "p" -> diff end)
    comparison = Comparison.compare(project, "p", diff: fn "m", "p" -> diff end)

    project
    |> Gates.evaluate(set_rules(project, rules), comparison)
    |> Map.new(
      &{{&1.rule, &1.module}, if(&1.status in [:unknown, :skipped], do: {&1.status, &1.reason}, else: &1.status)}
    )
  end

  defp set_rules(project, rules) do
    project |> Gates.list_rules() |> Enum.each(&Gates.delete_rule/1)
    for {module, values} <- rules, do: {:ok, _} = Gates.create_rule(project, Map.put(values, :module, module))
    Gates.list_rules(project)
  end

  test "a total warns below one minimum and fails below another, and meets either exactly", %{
    project: project,
    account: account
  } do
    head(project, account, [file("Sources/Core.swift", 75, 100, "Core")])
    total = fn values -> project |> evaluate(%{"" => values}, %{}) |> Map.fetch!({:total_minimum, nil}) end

    assert total.(%{total_minimum_fail: 75.0, total_minimum_warn: 75.0}) == :pass
    assert total.(%{total_minimum_fail: 75.0, total_minimum_warn: 90.0}) == :warn
    assert total.(%{total_minimum_fail: 75.1, total_minimum_warn: 90.0}) == :fail
    assert total.(%{total_minimum_fail: nil, total_minimum_warn: 90.0}) == :warn
  end

  test "judges each rule on its own target, and a module only when it is touched", %{project: project, account: account} do
    base(project, account, [
      file("Sources/Core.swift", 9, 10, "Core"),
      file("Sources/UI.swift", 80, 80, "UI"),
      file("Sources/Old.swift", 1, 10, "Old")
    ])

    head(project, account, [
      file("Sources/Core.swift", 6, 10, "Core"),
      file("Sources/UI.swift", 80, 80, "UI"),
      file("Sources/Old.swift", 1, 10, "Old")
    ])

    changed = %{"Sources/Core.swift" => 1..2, "Sources/UI.swift" => 1..1}

    # UI is touched and Old is below the minimum, and only one of them has a rule.
    assert evaluate(
             project,
             %{
               "" => %{total_minimum_fail: 75.0, total_drop_fail: 5.0},
               "cORE" => %{total_minimum_fail: 50.0, total_minimum_warn: 70.0, total_drop_fail: 5.0},
               "Old" => %{total_minimum_fail: 75.0},
               "Cor" => %{total_minimum_fail: 75.0}
             },
             changed
           ) == %{
             {:total_minimum, nil} => :pass,
             {:total_drop, nil} => :pass,
             {:total_minimum, "Core"} => :warn,
             {:total_drop, "Core"} => :fail,
             {:module, "Old"} => {:skipped, :untouched},
             {:module, "Cor"} => {:skipped, :unknown_module}
           }

    # A drop of exactly the maximum is allowed, and a maximum of 0 catches any.
    assert evaluate(project, %{"Core" => %{total_drop_fail: 30.0}}, changed) == %{{:total_drop, "Core"} => :pass}

    assert evaluate(project, %{"" => %{total_drop_warn: 0.0, total_drop_fail: 30.0}}, changed) == %{
             {:total_drop, nil} => :warn
           }
  end

  test "a module's patch is over the lines changed in it", %{project: project, account: account} do
    head(project, account, [file("Sources/Core.swift", 5, 10, "Core"), file("Sources/UI.swift", 10, 10, "UI")])
    values = %{patch_minimum_fail: 60.0, patch_minimum_lines: 3}

    assert evaluate(
             project,
             %{"" => values, "Core" => values, "UI" => values},
             %{"Sources/Core.swift" => 5..8, "Sources/UI.swift" => 1..2}
           ) == %{
             # 3 of 6, 1 of 4, and 2 lines.
             {:patch_minimum, nil} => :fail,
             {:patch_minimum, "Core"} => :fail,
             {:patch_minimum, "UI"} => {:skipped, :small_change}
           }

    assert evaluate(
             project,
             %{"" => values, "UI" => values},
             %{"Sources/Core.swift" => 5..6, "Sources/UI.swift" => 1..3}
           ) == %{{:patch_minimum, nil} => :pass, {:patch_minimum, "UI"} => :pass}
  end

  test "a rule names an Xcode module without its product's extension", %{project: project, account: account} do
    head(project, account, [
      file("Sources/Core.swift", 5, 10, "Core.framework"),
      file("Sources/Kit.swift", 5, 10, "libKit.a"),
      file("Sources/Api.swift", 5, 10, "Core.Api")
    ])

    changed = %{"Sources/Core.swift" => 1..2, "Sources/Kit.swift" => 1..2, "Sources/Api.swift" => 1..2}
    values = %{total_minimum_fail: 60.0}

    assert evaluate(project, %{"core" => values, "Kit" => values, "Core.Api" => values}, changed) == %{
             {:total_minimum, "Core.framework"} => :fail,
             {:total_minimum, "libKit.a"} => :fail,
             {:total_minimum, "Core.Api"} => :fail
           }
  end

  test "a module new since the base can't have dropped", %{project: project, account: account} do
    base(project, account, [file("Sources/Core.swift", 9, 10, "Core")])
    head(project, account, [file("Sources/Core.swift", 9, 10, "Core"), file("Sources/New.swift", 1, 10, "New")])

    assert evaluate(
             project,
             %{"New" => %{total_drop_fail: 0.0, total_minimum_fail: 50.0}},
             %{"Sources/New.swift" => 1..10}
           ) == %{{:total_drop, "New"} => {:skipped, :new_module}, {:total_minimum, "New"} => :fail}
  end

  test "a pull request that only deletes tests touches the modules whose coverage moved", %{
    project: project,
    account: account
  } do
    base(project, account, [file("Sources/Core.swift", 9, 10, "Core"), file("Sources/UI.swift", 1, 10, "UI")])
    head(project, account, [file("Sources/Core.swift", 5, 10, "Core"), file("Sources/UI.swift", 1, 10, "UI")])

    values = %{total_minimum_fail: 60.0}

    assert evaluate(
             project,
             %{"" => values, "Core" => values, "UI" => values},
             %{"Tests/CoreTests.swift" => :removed}
           ) == %{
             {:total_minimum, nil} => :fail,
             {:total_minimum, "Core"} => :fail,
             {:module, "UI"} => {:skipped, :untouched}
           }
  end

  test "a deleted source file touches the module that compiled it at the base", %{project: project, account: account} do
    base(project, account, [file("Sources/Core.swift", 5, 10, "Core"), file("Sources/Gone.swift", 9, 10, "Core")])
    head(project, account, [file("Sources/Core.swift", 5, 10, "Core")])

    assert %{{:total_minimum, "Core"} => :fail} =
             evaluate(project, %{"Core" => %{total_minimum_fail: 60.0}}, %{"Sources/Gone.swift" => :removed})
  end

  test "the drop is undecided without a base, and the minimum isn't", %{project: project, account: account} do
    head(project, account, [file("Sources/Core.swift", 5, 10, "Core")])

    assert evaluate(project, %{"" => %{total_minimum_fail: 60.0, total_drop_fail: 0.0}}, %{"README.md" => 1..1}) == %{
             {:total_minimum, nil} => :fail,
             {:total_drop, nil} => {:unknown, :no_base}
           }
  end

  test "modules are undecided when the changed files can't be read, never silently passed", %{
    project: project,
    account: account
  } do
    head(project, account, [file("Sources/Core.swift", 1, 10, "Core"), file("Sources/UI.swift", 90, 90, "UI")])
    stub(VCS, :changed_lines, fn _project, _base, _head -> {:error, :unavailable} end)
    rules = set_rules(project, %{"" => %{total_minimum_fail: 60.0}, "Core" => %{total_minimum_fail: 60.0}})

    results = Gates.evaluate(project, rules, Comparison.compare(project, "p"))
    assert Enum.map(results, &{&1.rule, &1.status}) == [total_minimum: :pass, module: :unknown]
    assert Gates.status(results) == :unknown
  end

  test "the patch is skipped under the minimum size only", %{project: project, account: account} do
    head(project, account, [file("Sources/Core.swift", 5, 10, "Core")])

    patch = fn lines ->
      project
      |> evaluate(%{"" => %{patch_minimum_fail: 50.0, patch_minimum_lines: 3}}, %{"Sources/Core.swift" => lines})
      |> Map.fetch!({:patch_minimum, nil})
    end

    assert patch.(6..7) == {:skipped, :small_change}
    assert patch.(6..8) == :fail
    assert patch.(4..7) == :pass
    assert patch.(20..30) == {:skipped, :no_executable_lines}
  end

  describe "on an incomplete commit" do
    # Every run of the scheme ran only the tests its caller selected.
    setup %{project: project, account: account} do
      head(project, account, [file("Sources/Core.swift", 5, 10, "Core")], %{
        partial: true,
        only_test_identifiers: ["CoreTests/MathTests"]
      })

      assert Commits.status(Commits.summary(project.id, "p")) == :incomplete
      :ok
    end

    @rules %{"" => %{total_minimum_fail: 10.0, patch_minimum_fail: 50.0}}

    test "a patch that meets the minimum passes, and the total is undecided", %{project: project} do
      assert evaluate(project, @rules, %{"Sources/Core.swift" => 4..7}) == %{
               {:total_minimum, nil} => {:unknown, :incomplete},
               {:patch_minimum, nil} => :pass
             }
    end

    test "a module's rule finds the module in any case", %{project: project} do
      assert evaluate(project, %{"cORE" => %{patch_minimum_fail: 50.0}}, %{"Sources/Core.swift" => 4..7}) == %{
               {:patch_minimum, "Core"} => :pass
             }
    end

    test "a patch below the minimum is undecided while a missing test may cover it", %{project: project} do
      assert %{{:patch_minimum, nil} => {:unknown, :incomplete}} =
               evaluate(project, @rules, %{"Sources/Core.swift" => 6..9})
    end

    test "a patch is undecided when no run compiled a changed file", %{project: project} do
      assert %{{:patch_minimum, nil} => {:unknown, :unmeasured_files}} =
               evaluate(project, @rules, %{"Sources/Core.swift" => 1..4, "Sources/New.swift" => 1..9})
    end
  end

  # The pull request adds a file no test covers, so selective testing skips
  # every target and no run compiles it.
  test "a new file is never reported as harmless when every test was skipped", %{project: project, account: account} do
    CoverageFixtures.seed_listing(account, "m", ["Sources/Core.swift"])
    CoverageFixtures.seed_listing(account, "p", ["Sources/Core.swift", "Sources/New.swift"])

    tests = [
      %{
        name: "CoreTests",
        status: "success",
        duration: 1,
        test_cases: [%{name: "testCore()", status: "success", duration: 1}]
      }
    ]

    base =
      CoverageFixtures.run_with_coverage(project, account, [file("Sources/Core.swift", 9, 10, "Core")], %{
        git_commit_sha: "m",
        test_modules: tests,
        coverage_evidence: %{
          paths: ["Sources/Core.swift"],
          scopes: [%{kind: "test", module: "CoreTests", suite: "", name: "testCore()", files: [0], lines: [[1, 9]]}]
        }
      })

    selective_testing(project, base, :miss)
    Commits.signal_complete(project, "m")

    {:ok, head} =
      Tuist.Tests.create_test(%{
        id: UUIDv7.generate(),
        project_id: project.id,
        account_id: account.id,
        duration: 1,
        status: "success",
        scheme: "App",
        git_branch: "feature",
        git_ref: "refs/pull/7/merge",
        git_remote_url_origin: CoverageFixtures.remote_url(),
        git_commit_sha: "p",
        is_pull_request: true,
        pull_request_number: 7,
        base_branch: "main",
        merge_base_sha: "m",
        ran_at: NaiveDateTime.utc_now(),
        is_ci: true,
        coverage_enabled: true,
        test_modules: []
      })

    selective_testing(project, head, :local)
    Commits.signal_complete(project, "p")
    CoverageFixtures.settle_account_file_changes(account.id)
    assert %{reported_kind: "reported", carried_tests_count: 1} = Commits.summary(project.id, "p")

    results =
      evaluate(
        project,
        %{"" => %{total_minimum_fail: 80.0, patch_minimum_fail: 50.0}, "Core" => %{total_minimum_fail: 50.0}},
        %{"Sources/New.swift" => 1..9}
      )

    assert results[{:total_minimum, nil}] == :pass
    assert results[{:patch_minimum, nil}] == {:unknown, :unmeasured_files}
    assert results[{:module, "Core"}] == {:unknown, :unknown_changes}
  end

  defp selective_testing(project, run, hit) do
    event = CommandEventsFixtures.command_event_fixture(project_id: project.id, name: "test", test_run_id: run.id)

    XcodeFixtures.xcode_target_fixture(
      command_event_id: event.id,
      name: "CoreTests",
      selective_testing_hash: "core-hash",
      selective_testing_hit: hit
    )
  end

  # Prebuilt code without counters leaves a commit incomplete, but no test out.
  for {cached, expected} <- [{"UI", :fail}, {"Core", {:unknown, :incomplete}}] do
    test "a patch below the minimum is #{inspect(expected)} when #{cached} came from the cache uninstrumented", %{
      project: project,
      account: account
    } do
      head(project, account, [file("Sources/Core.swift", 5, 10, "Core")])
      %{test_run_ids: [run_id]} = Commits.summary(project.id, "p")
      event = CommandEventsFixtures.command_event_fixture(project_id: project.id, name: "test", test_run_id: run_id)
      XcodeFixtures.xcode_target_fixture(command_event_id: event.id, name: unquote(cached), binary_cache_hit: :local)
      Commits.recompute(project, "p")
      assert Commits.status(Commits.summary(project.id, "p")) == :incomplete

      assert %{{:patch_minimum, nil} => unquote(Macro.escape(expected))} =
               evaluate(project, %{"" => %{patch_minimum_fail: 50.0}}, %{"Sources/Core.swift" => 6..9})
    end
  end

  test "in production only an account with the feature flag has gates", %{project: project, account: account} do
    stub(Tuist.Environment, :env, fn -> :prod end)
    {:ok, _} = Gates.update_policy(project, %{enabled: true})
    {:ok, _} = Gates.create_rule(project, %{total_minimum_fail: 1.0})

    FunWithFlags.enable(:coverage_gates, for_actor: AccountsFixtures.user_fixture(preload: [:account]).account)
    refute Gates.enabled?(project)

    FunWithFlags.enable(:coverage_gates, for_actor: account)
    assert Gates.enabled?(project)
  end

  test "projects of one repository report under different names, the first keeping its own", %{
    project: project,
    account: account
  } do
    project = Tuist.Repo.preload(project, :vcs_connection)
    other = ProjectsFixtures.project_fixture(account_id: account.id, name: "other")

    Tuist.Repo.insert!(%Tuist.Projects.VCSConnection{
      project_id: other.id,
      provider: :github,
      repository_full_handle: "Tuist/App",
      github_app_installation_id: project.vcs_connection.github_app_installation_id
    })

    {:ok, _} = Gates.update_policy(project, %{enabled: true})
    {:ok, _} = Gates.update_policy(other, %{enabled: true})

    assert Gates.check_name(project) == "tuist/coverage"
    assert Gates.check_name(other) == "tuist/coverage (other)"
  end

  test "refuses a rule that could never show, and a second one for a target", %{project: project} do
    assert {:error, _} = Gates.create_rule(project, %{total_minimum_fail: 80.0, total_minimum_warn: 70.0})
    assert {:error, _} = Gates.create_rule(project, %{total_drop_fail: 1.0, total_drop_warn: 2.0})
    assert {:error, _} = Gates.create_rule(project, %{module: "Core", patch_minimum_lines: 5})

    for module <- ["", "Core"] do
      assert {:ok, _} = Gates.create_rule(project, %{module: module, total_minimum_fail: 80.0})
      assert {:error, _} = Gates.create_rule(project, %{module: " #{String.upcase(module)} ", total_minimum_fail: 70.0})
    end

    assert [%{module: ""}, %{module: "Core"}] = Gates.list_rules(project)
  end
end
