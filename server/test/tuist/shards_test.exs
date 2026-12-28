defmodule Tuist.ShardsTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  import Ecto.Query

  alias Tuist.ClickHouseRepo
  alias Tuist.IngestRepo
  alias Tuist.Repo
  alias Tuist.Shards
  alias Tuist.Shards.RecentShardPlan
  alias Tuist.Shards.ShardPlan
  alias Tuist.Shards.ShardPlanTestSuite
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistTestSupport.Fixtures.RunsFixtures
  alias TuistTestSupport.Fixtures.ShardsFixtures

  defp planned_suite_durations(plan) do
    from(s in ShardPlanTestSuite,
      where: s.shard_plan_id == ^plan.id,
      select: {
        fragment("concat(?, '/', ?)", s.module_name, s.test_suite_name),
        s.estimated_duration_ms
      }
    )
    |> ClickHouseRepo.all()
    |> Map.new()
  end

  defp planned_targets(result) do
    result.shard_assignments
    |> Enum.flat_map(fn assignment -> assignment["test_targets"] end)
    |> MapSet.new()
  end

  defp module_run(name, duration, execution_mode) do
    %{name: name, status: "success", duration: duration, execution_mode: execution_mode, test_cases: []}
  end

  defp sharded_run_fixture(project, shards, build_system \\ "mix") do
    plan = ShardsFixtures.shard_plan_fixture(project_id: project.id, shard_count: length(shards))

    shards
    |> Enum.with_index()
    |> Enum.each(fn {{duration, test_modules}, index} ->
      RunsFixtures.test_fixture(
        project_id: project.id,
        is_ci: true,
        git_branch: project.default_branch,
        build_system: build_system,
        shard_plan_id: plan.id,
        shard_index: index,
        duration: duration,
        test_modules: test_modules
      )
    end)

    RunsFixtures.optimize_test_runs()
  end

  test "unsigned CI inventory and timings cannot change authenticated shard plans" do
    project = ProjectsFixtures.project_fixture()

    RunsFixtures.test_fixture(
      project_id: project.id,
      is_ci: true,
      git_branch: project.default_branch,
      test_modules: [
        %{
          name: "AppTests",
          status: "success",
          duration: 100,
          test_cases: [],
          test_suites: [%{name: "VerifiedSuite", duration: 100, status: "success"}]
        }
      ]
    )

    RunsFixtures.optimize_test_runs()
    params = %{reference: "before-network", modules: ["AppTests"], granularity: "suite", shard_max: 2}
    before = Shards.create_shard_plan(project, params)

    RunsFixtures.test_fixture(
      project_id: project.id,
      is_ci: true,
      git_branch: project.default_branch,
      submission_auth: "network_trusted",
      ran_at: NaiveDateTime.add(NaiveDateTime.utc_now(), 86_400),
      test_modules: [
        %{
          name: "AppTests",
          status: "success",
          duration: 999_999,
          test_cases: [],
          test_suites: [
            %{name: "ClaimedSuite", duration: 999_999, status: "success"},
            %{name: "VerifiedSuite", duration: 999_999, status: "success"}
          ]
        }
      ]
    )

    RunsFixtures.optimize_test_runs()
    after_network = Shards.create_shard_plan(project, %{params | reference: "after-network"})
    assert after_network.shard_assignments == before.shard_assignments
    assert planned_suite_durations(after_network.plan) == %{"AppTests/VerifiedSuite" => 100}
  end

  describe "create_shard_plan/2" do
    test "leaves no Postgres copy that shards could resolve when the ClickHouse insert fails" do
      project = ProjectsFixtures.project_fixture()
      previous = Shards.create_shard_plan(project, %{reference: "github-123-1", modules: ["AppTests"]})

      stub(IngestRepo, :insert_all, fn _schema, _rows -> raise DBConnection.ConnectionError, "closed" end)

      assert_raise DBConnection.ConnectionError, fn ->
        Shards.create_shard_plan(project, %{reference: "github-123-1", modules: ["CoreTests"]})
      end

      assert [previous.plan.id] ==
               Repo.all(from(r in RecentShardPlan, where: r.project_id == ^project.id, select: r.plan_id))
    end

    # Plans younger than a day are read from their Postgres copy, so a plan field the copy misses
    # would silently be lost for them. Every field gets a value here so a new one fails until it is
    # copied; `test_impact_run_id` is covered by the impact-run controller tests.
    test "copies every plan field to Postgres" do
      project = ProjectsFixtures.project_fixture()

      %{plan: %{id: plan_id}} =
        Shards.create_shard_plan(project, %{
          reference: "github-123-1",
          granularity: "suite",
          modules: ["AppTests"],
          test_suites: ["AppTests/LoginTests", "AppTests/HomeTests"],
          shard_total: 2,
          build_run_id: Ecto.UUID.generate(),
          gradle_build_id: Ecto.UUID.generate()
        })

      {:ok, copy} = Shards.get_shard_plan(plan_id)
      row = IngestRepo.one(from(s in ShardPlan, where: s.id == ^plan_id))

      assert [] ==
               for(
                 field <- ShardPlan.__schema__(:fields) -- [:test_impact_run_id],
                 is_nil(Map.get(row, field)),
                 do: field
               )

      assert copy.assignments != ""
      assert Map.delete(copy, :__meta__) == Map.delete(row, :__meta__)
    end

    test "creates a shard plan with module-level granularity" do
      project = ProjectsFixtures.project_fixture()

      params = %{
        reference: "github-123-1",
        modules: ["AppTests", "CoreTests", "NetworkTests"],
        shard_max: 2
      }

      result = Shards.create_shard_plan(project, params)
      assert result.shard_count == 2
      assert length(result.shard_assignments) == 2

      all_targets =
        result.shard_assignments
        |> Enum.flat_map(fn a -> a["test_targets"] end)
        |> MapSet.new()

      assert MapSet.equal?(all_targets, MapSet.new(["AppTests", "CoreTests", "NetworkTests"]))
    end

    test "uses historical timing data for bin-packing" do
      project = ProjectsFixtures.project_fixture()

      RunsFixtures.test_fixture(
        project_id: project.id,
        is_ci: true,
        git_branch: project.default_branch,
        test_modules: [
          %{name: "SlowTests", status: "success", duration: 100_000, test_cases: []},
          %{name: "FastTests", status: "success", duration: 10_000, test_cases: []}
        ]
      )

      RunsFixtures.optimize_test_runs()

      params = %{
        reference: "session-1",
        modules: ["SlowTests", "FastTests", "MediumTests"],
        shard_max: 2
      }

      result = Shards.create_shard_plan(project, params)
      assert result.shard_count == 2
    end

    test "uses timing data from non-default branches" do
      project = ProjectsFixtures.project_fixture()

      RunsFixtures.test_fixture(
        project_id: project.id,
        is_ci: true,
        git_branch: "feature/some-branch",
        test_modules: [
          %{name: "SlowTests", status: "success", duration: 100_000, test_cases: []}
        ]
      )

      RunsFixtures.optimize_test_runs()

      params = %{
        reference: "session-non-default",
        modules: ["SlowTests"],
        shard_total: 1
      }

      result = Shards.create_shard_plan(project, params)

      [assignment] = result.shard_assignments
      assert assignment["estimated_duration_ms"] == 100_000
    end

    test "creates a shard plan with suite-level granularity" do
      project = ProjectsFixtures.project_fixture()

      params = %{
        reference: "session-2",
        test_suites: ["LoginTest", "SignupTest", "ProfileTest"],
        granularity: "suite",
        shard_max: 2
      }

      result = Shards.create_shard_plan(project, params)
      assert result.shard_count == 2
    end

    test "uses the final suite shard as the catch-all" do
      project = ProjectsFixtures.project_fixture()
      account = project.account

      params = %{
        reference: "catch-all-1",
        test_suites: ["AppTests/LoginSuite", "AppTests/SignupSuite"],
        granularity: "suite",
        shard_max: 2
      }

      stub(Tuist.Storage, :object_exists?, fn _key, _account -> false end)
      stub(Tuist.Storage, :generate_download_url, fn _key, _account -> "https://download.example.com" end)

      result = Shards.create_shard_plan(project, params)
      assert result.shard_count == 2

      assert result.shard_assignments == [
               %{"index" => 0, "test_targets" => ["AppTests/LoginSuite"], "estimated_duration_ms" => 5000},
               %{"index" => 1, "test_targets" => ["AppTests/SignupSuite"], "estimated_duration_ms" => 5000}
             ]

      catch_all_index = result.shard_count - 1

      assert {:ok, legacy_shard} = Shards.get_shard(project, account, "catch-all-1", catch_all_index)
      assert legacy_shard.skip == []
      assert legacy_shard.suites == %{"AppTests" => ["SignupSuite"]}

      assert {:ok, shard} =
               Shards.get_shard(project, account, "catch-all-1", catch_all_index, suite_catch_all?: true)

      # The catch-all carries no -only-testing and skips suites assigned to earlier shards, so it runs
      # its own planned suite plus any newly added / un-enumerated suites instead of dropping them.
      assert shard.modules == []
      assert shard.suites == %{}
      assert shard.skip == ["AppTests/LoginSuite"]

      # A regular shard still selects via suites, with an empty skip list.
      assert {:ok, regular} = Shards.get_shard(project, account, "catch-all-1", 0)
      assert regular.skip == []
      assert regular.suites == %{"AppTests" => ["LoginSuite"]}
    end

    test "catch-all shard downloads products for every module, including un-enumerated ones" do
      project = ProjectsFixtures.project_fixture()
      account = project.account

      # Only "AppTests" has suite history. "NewTests" is built and uploaded but has no recorded
      # suites, so it never appears in the plan's per-suite assignments — yet the catch-all still has
      # to run it (that's its whole purpose), so it must download its products.
      RunsFixtures.test_fixture(
        project_id: project.id,
        is_ci: true,
        git_branch: project.default_branch,
        test_modules: [
          %{
            name: "AppTests",
            status: "success",
            duration: 10_000,
            test_cases: [],
            test_suites: [
              %{name: "LoginSuite", status: "success", duration: 6_000},
              %{name: "SignupSuite", status: "success", duration: 4_000}
            ]
          }
        ]
      )

      RunsFixtures.optimize_test_runs()

      params = %{
        reference: "catch-all-download-1",
        modules: ["AppTests", "NewTests"],
        granularity: "suite",
        shard_total: 2
      }

      # Split artifacts were uploaded (a shared bundle plus one per module). Echo the object key back
      # as the URL so we can assert which module products the shard is told to download.
      stub(Tuist.Storage, :object_exists?, fn _key, _account -> true end)
      stub(Tuist.Storage, :generate_download_url, fn key, _account -> key end)

      result = Shards.create_shard_plan(project, params)
      catch_all_index = result.shard_count - 1

      assert {:ok, shard} =
               Shards.get_shard(project, account, "catch-all-download-1", catch_all_index, suite_catch_all?: true)

      # The catch-all carries no -only-testing, but must still fetch every module's products so the
      # whole .xctestrun can load — including "NewTests", which has no planned suites.
      assert shard.modules == []
      assert Enum.any?(shard.download_urls, &String.ends_with?(&1, "/shared.aar"))
      assert Enum.any?(shard.download_urls, &String.ends_with?(&1, "/modules/AppTests.aar"))
      assert Enum.any?(shard.download_urls, &String.ends_with?(&1, "/modules/NewTests.aar"))

      # A regular shard downloads only its own suites' modules, not the un-enumerated ones.
      assert {:ok, regular} = Shards.get_shard(project, account, "catch-all-download-1", 0)
      assert Enum.any?(regular.download_urls, &String.ends_with?(&1, "/modules/AppTests.aar"))
      refute Enum.any?(regular.download_urls, &String.ends_with?(&1, "/modules/NewTests.aar"))
    end

    test "collapses to a single catch-all shard that discards its own suite assignment" do
      project = ProjectsFixtures.project_fixture()
      account = project.account

      # Only "AppTests" has suite history, and only one suite of it. "NewTests" is built and
      # uploaded but has never reported a module run, so it resolves no suites at all.
      RunsFixtures.test_fixture(
        project_id: project.id,
        is_ci: true,
        git_branch: project.default_branch,
        test_modules: [
          %{
            name: "AppTests",
            status: "success",
            duration: 10_000,
            test_cases: [],
            test_suites: [%{name: "LoginSuite", status: "success", duration: 10_000}]
          }
        ]
      )

      RunsFixtures.optimize_test_runs()

      params = %{
        reference: "single-shard-collapse",
        modules: ["AppTests", "NewTests"],
        granularity: "suite",
        shard_max: 4
      }

      stub(Tuist.Storage, :object_exists?, fn _key, _account -> false end)
      stub(Tuist.Storage, :generate_download_url, fn _key, _account -> "https://download.example.com" end)

      result = Shards.create_shard_plan(project, params)

      # A single resolvable unit caps the shard count at 1, even though 4 were allowed.
      assert result.shard_count == 1

      assert result.shard_assignments == [
               %{"index" => 0, "test_targets" => ["AppTests/LoginSuite"], "estimated_duration_ms" => 10_000}
             ]

      # The plan records the assignment...
      assert planned_suite_durations(result.plan) == %{"AppTests/LoginSuite" => 10_000}

      # ...but with one shard, index 0 is also the catch-all, so the shard endpoint hands back no
      # selection whatsoever: no -only-testing (suites/modules empty) and no -skip-testing (there
      # are no earlier shards whose suites it would exclude).
      assert {:ok, shard} =
               Shards.get_shard(project, account, "single-shard-collapse", 0, suite_catch_all?: true)

      assert shard.suites == %{}
      assert shard.modules == []
      assert shard.skip == []
    end

    test "emits an explicit selection for the same suite once a second unit exists" do
      project = ProjectsFixtures.project_fixture()
      account = project.account

      # Identical to the test above except that a second suite has history, so two units resolve.
      RunsFixtures.test_fixture(
        project_id: project.id,
        is_ci: true,
        git_branch: project.default_branch,
        test_modules: [
          %{
            name: "AppTests",
            status: "success",
            duration: 20_000,
            test_cases: [],
            test_suites: [
              %{name: "LoginSuite", status: "success", duration: 10_000},
              %{name: "SignupSuite", status: "success", duration: 10_000}
            ]
          }
        ]
      )

      RunsFixtures.optimize_test_runs()

      params = %{
        reference: "two-unit-plan",
        modules: ["AppTests", "NewTests"],
        granularity: "suite",
        shard_max: 4
      }

      stub(Tuist.Storage, :object_exists?, fn _key, _account -> false end)
      stub(Tuist.Storage, :generate_download_url, fn _key, _account -> "https://download.example.com" end)

      result = Shards.create_shard_plan(project, params)
      assert result.shard_count == 2

      # Shard 0 is now a regular shard, so it selects its assigned suite with -only-testing instead
      # of running unfiltered. Which of the two suites lands here is up to the bin packer.
      assert {:ok, shard} = Shards.get_shard(project, account, "two-unit-plan", 0, suite_catch_all?: true)
      assert %{"AppTests" => [selected]} = shard.suites
      assert selected in ["LoginSuite", "SignupSuite"]
    end

    test "does not plan a suite the built products skip, even when history still has it" do
      project = ProjectsFixtures.project_fixture()

      RunsFixtures.test_fixture(
        project_id: project.id,
        is_ci: true,
        git_branch: project.default_branch,
        test_modules: [
          %{
            name: "AppUITests",
            status: "success",
            duration: 10_000,
            test_cases: [],
            test_suites: [
              %{name: "OnboardingFlowTests", status: "success", duration: 6_000},
              %{name: "CheckoutFlowTests", status: "success", duration: 4_000}
            ]
          }
        ]
      )

      RunsFixtures.optimize_test_runs()

      params = %{
        reference: "skipped-history-1",
        modules: ["AppUITests"],
        skipped_test_suites: ["AppUITests/OnboardingFlowTests"],
        granularity: "suite",
        shard_total: 2
      }

      result = Shards.create_shard_plan(project, params)

      # The test plan disabled the suite, so the built products cannot run it. Resolving the module
      # from history would resurrect it and hand a shard work that executes nothing.
      assert planned_targets(result) == MapSet.new(["AppUITests/CheckoutFlowTests"])
    end

    test "does not plan a nested suite the built products skip by its innermost name" do
      project = ProjectsFixtures.project_fixture()

      RunsFixtures.test_fixture(
        project_id: project.id,
        is_ci: true,
        git_branch: project.default_branch,
        test_modules: [
          %{
            name: "AppUITests",
            status: "success",
            duration: 10_000,
            test_cases: [],
            test_suites: [
              %{name: "Onboarding/FlowTests", status: "success", duration: 6_000},
              %{name: "FlowTests/Checkout", status: "success", duration: 4_000}
            ]
          }
        ]
      )

      RunsFixtures.optimize_test_runs()

      params = %{
        reference: "skipped-nested-history-1",
        modules: ["AppUITests"],
        skipped_test_suites: ["AppUITests/FlowTests"],
        granularity: "suite",
        shard_total: 2
      }

      result = Shards.create_shard_plan(project, params)

      # The CLI sends the xctestrun's `Onboarding/FlowTests` skip as `FlowTests`; runs record the whole path.
      assert planned_targets(result) == MapSet.new(["AppUITests/FlowTests/Checkout"])
    end

    test "does not plan a suite the built products both select and skip" do
      project = ProjectsFixtures.project_fixture()

      params = %{
        reference: "skipped-selected-1",
        modules: ["AppUITests"],
        test_suites: ["AppUITests/OnboardingFlowTests", "AppUITests/CheckoutFlowTests"],
        skipped_test_suites: ["AppUITests/OnboardingFlowTests"],
        granularity: "suite",
        shard_total: 2
      }

      result = Shards.create_shard_plan(project, params)

      assert planned_targets(result) == MapSet.new(["AppUITests/CheckoutFlowTests"])
    end

    test "leaves a module whose every selected suite is skipped to the catch-all rather than history" do
      project = ProjectsFixtures.project_fixture()

      RunsFixtures.test_fixture(
        project_id: project.id,
        is_ci: true,
        git_branch: project.default_branch,
        test_modules: [
          %{
            name: "AppUITests",
            status: "success",
            duration: 10_000,
            test_cases: [],
            test_suites: [
              %{name: "OnboardingFlowTests", status: "success", duration: 6_000},
              %{name: "CheckoutFlowTests", status: "success", duration: 4_000}
            ]
          }
        ]
      )

      RunsFixtures.optimize_test_runs()

      params = %{
        reference: "skipped-selected-2",
        modules: ["AppUITests"],
        test_suites: ["AppUITests/OnboardingFlowTests"],
        skipped_test_suites: ["AppUITests/OnboardingFlowTests"],
        granularity: "suite",
        shard_total: 2
      }

      result = Shards.create_shard_plan(project, params)

      # The products limit the module to a suite that is then skipped, so it runs nothing. History
      # must not step in: CheckoutFlowTests is outside what the products would run.
      assert planned_targets(result) == MapSet.new([])
    end

    test "collapses to a single catch-all shard when every suite is skipped" do
      project = ProjectsFixtures.project_fixture()
      account = project.account

      RunsFixtures.test_fixture(
        project_id: project.id,
        is_ci: true,
        git_branch: project.default_branch,
        test_modules: [
          %{
            name: "AppUITests",
            status: "success",
            duration: 10_000,
            test_cases: [],
            test_suites: [
              %{name: "OnboardingFlowTests", status: "success", duration: 6_000},
              %{name: "CheckoutFlowTests", status: "success", duration: 4_000}
            ]
          }
        ]
      )

      RunsFixtures.optimize_test_runs()

      stub(Tuist.Storage, :object_exists?, fn _key, _account -> true end)
      stub(Tuist.Storage, :generate_download_url, fn key, _account -> key end)

      params = %{
        reference: "all-skipped-1",
        modules: ["AppUITests"],
        skipped_test_suites: ["AppUITests/OnboardingFlowTests", "AppUITests/CheckoutFlowTests"],
        granularity: "suite",
        shard_total: 4
      }

      result = Shards.create_shard_plan(project, params)

      # Nothing is left to distribute, so the requested shard count is ignored rather than spreading
      # an empty plan over four shards, three of which would resolve to nothing at all.
      assert result.shard_count == 1
      assert planned_targets(result) == MapSet.new([])

      # The one shard is the catch-all, and it still runs. An empty unit set means "nothing to
      # distribute", which is also what a project with no recorded suites produces, so it cannot be
      # read as "nothing to run". The shard carries no -only-testing and no skip list, which leaves
      # the decision to the bundle's own SkipTestIdentifiers.
      assert {:ok, shard} = Shards.get_shard(project, account, "all-skipped-1", 0, suite_catch_all?: true)
      assert shard.modules == []
      assert shard.suites == %{}
      assert shard.skip == []
      assert Enum.any?(shard.download_urls, &String.ends_with?(&1, "/modules/AppUITests.aar"))
    end

    test "plans a JVM class and its nested classes as one unit" do
      project = ProjectsFixtures.project_fixture()

      RunsFixtures.test_fixture(
        project_id: project.id,
        is_ci: true,
        git_branch: project.default_branch,
        test_modules: [
          %{
            name: ":app",
            status: "success",
            duration: 9_000,
            test_cases: [],
            test_suites: [
              %{name: "com.example.OuterTest", status: "success", duration: 3_000},
              %{name: "com.example.OuterTest$Inner", status: "success", duration: 2_000},
              %{name: "com.example.OuterTest$Inner$Deeper", status: "success", duration: 1_000},
              %{name: "com.example.FooTest", status: "success", duration: 2_000},
              %{name: "com.example.BarTest", status: "success", duration: 1_000}
            ]
          }
        ]
      )

      RunsFixtures.optimize_test_runs()

      result =
        Shards.create_shard_plan(project, %{
          reference: "nested-classes-1",
          modules: [":app"],
          granularity: "suite",
          shard_total: 3
        })

      # Selecting or excluding a class also selects or excludes its nested classes, so planning them
      # apart would run a nested class on two shards.
      assert planned_targets(result) ==
               MapSet.new([":app/com.example.OuterTest", ":app/com.example.FooTest", ":app/com.example.BarTest"])

      outer_shard = Enum.find(result.shard_assignments, &(":app/com.example.OuterTest" in &1["test_targets"]))
      assert outer_shard["test_targets"] == [":app/com.example.OuterTest"]
      assert outer_shard["estimated_duration_ms"] == 6_000
    end

    test "resolves the suites of a previous plan with more shards than the inventory reads runs" do
      project = ProjectsFixtures.project_fixture()
      suites = Enum.map(1..10, &"com.example.Suite#{&1}Test")
      previous_plan = ShardsFixtures.shard_plan_fixture(project_id: project.id, shard_count: 10, granularity: "suite")

      # Each shard uploads its own report, and the reports of a plan are merged into one test run.
      for {suite, shard_index} <- Enum.with_index(suites) do
        RunsFixtures.test_fixture(
          project_id: project.id,
          is_ci: true,
          git_branch: project.default_branch,
          shard_plan_id: previous_plan.id,
          shard_index: shard_index,
          test_modules: [
            %{
              name: ":app",
              status: "success",
              duration: 1_000,
              test_cases: [],
              test_suites: [%{name: suite, status: "success", duration: 1_000}]
            }
          ]
        )
      end

      RunsFixtures.optimize_test_runs()

      result =
        Shards.create_shard_plan(project, %{
          reference: "more-shards-than-inventory-runs",
          modules: [":app"],
          granularity: "suite",
          shard_max: 10
        })

      assert result.shard_count == 10
      assert planned_targets(result) == MapSet.new(suites, &":app/#{&1}")
    end

    test "keeps suite names that are not JVM class names as they are" do
      project = ProjectsFixtures.project_fixture()

      result =
        Shards.create_shard_plan(project, %{
          reference: "dollar-suite-1",
          test_suites: ["AppTests/Prices in $", "AppTests/Prices in $ and €"],
          granularity: "suite",
          shard_total: 2
        })

      assert planned_targets(result) == MapSet.new(["AppTests/Prices in $", "AppTests/Prices in $ and €"])
    end

    test "does not append a catch-all shard for module granularity" do
      project = ProjectsFixtures.project_fixture()

      params = %{
        reference: "no-catch-all-1",
        modules: ["AppTests", "CoreTests", "FeatureTests"],
        shard_max: 2
      }

      result = Shards.create_shard_plan(project, params)
      # No extra shard appended; the module universe is the deterministic .xctestrun.
      assert result.shard_count == 2
    end

    test "matches suite timing data by module-qualified name" do
      project = ProjectsFixtures.project_fixture()

      RunsFixtures.test_fixture(
        project_id: project.id,
        is_ci: true,
        git_branch: project.default_branch,
        test_modules: [
          %{
            name: "AppTests",
            status: "success",
            duration: 91_000,
            test_cases: [],
            test_suites: [
              %{name: "SlowSuite", status: "success", duration: 90_000},
              %{name: "FastSuite", status: "success", duration: 1_000}
            ]
          }
        ]
      )

      RunsFixtures.optimize_test_runs()

      params = %{
        reference: "suite-qualified-timing",
        test_suites: ["AppTests/SlowSuite", "AppTests/FastSuite"],
        granularity: "suite",
        shard_total: 2
      }

      result = Shards.create_shard_plan(project, params)

      durations =
        result.shard_assignments
        |> Enum.reject(fn a -> a["test_targets"] == [] end)
        |> Map.new(fn a -> {hd(a["test_targets"]), a["estimated_duration_ms"]} end)

      assert durations["AppTests/SlowSuite"] == 90_000
      assert durations["AppTests/FastSuite"] == 1_000
    end

    test "prices suites by the plan's branch history before history on other branches" do
      project = ProjectsFixtures.project_fixture(default_branch: "main")

      # Other branches still run ListSuite before the change that split it, so their history
      # outnumbers the branch's and would hold the pooled P90 at the old duration for weeks.
      for index <- 1..3 do
        RunsFixtures.test_fixture(
          project_id: project.id,
          is_ci: true,
          git_branch: "feature/other-#{index}",
          test_modules: [
            %{
              name: "AppTests",
              status: "success",
              duration: 105_000,
              test_cases: [],
              test_suites: [
                %{name: "ListSuite", status: "success", duration: 90_000},
                %{name: "OtherSuite", status: "success", duration: 10_000},
                %{name: "LegacySuite", status: "success", duration: 5_000}
              ]
            }
          ]
        )
      end

      RunsFixtures.test_fixture(
        project_id: project.id,
        is_ci: true,
        git_branch: "feature/split",
        test_modules: [
          %{
            name: "AppTests",
            status: "success",
            duration: 13_000,
            test_cases: [],
            test_suites: [
              %{name: "ListSuite", status: "success", duration: 1_000},
              %{name: "OtherSuite", status: "success", duration: 12_000}
            ]
          }
        ]
      )

      RunsFixtures.optimize_test_runs()

      params = %{
        reference: "branch-suite-timing",
        git_branch: "feature/split",
        test_suites: ["AppTests/ListSuite", "AppTests/OtherSuite", "AppTests/LegacySuite"],
        granularity: "suite",
        shard_total: 2
      }

      result = Shards.create_shard_plan(project, params)

      # LegacySuite has no run on the branch, so it keeps the history of the other branches.
      assert planned_suite_durations(result.plan) == %{
               "AppTests/ListSuite" => 1_000,
               "AppTests/OtherSuite" => 12_000,
               "AppTests/LegacySuite" => 5_000
             }
    end

    test "prices suites of a parallelizable module by the module's measured concurrency" do
      project = ProjectsFixtures.project_fixture()

      RunsFixtures.test_fixture(
        project_id: project.id,
        is_ci: true,
        git_branch: project.default_branch,
        test_modules: [
          %{
            name: "ParallelTests",
            status: "success",
            duration: 20_000,
            test_cases: [],
            test_suites:
              Enum.map(1..4, fn index ->
                %{name: "Suite#{index}", status: "success", duration: 20_000}
              end)
          },
          %{
            name: "SerialTests",
            status: "success",
            duration: 30_000,
            test_cases: [],
            test_suites: [
              %{name: "SlowSuite", status: "success", duration: 20_000},
              %{name: "FastSuite", status: "success", duration: 10_000}
            ]
          }
        ]
      )

      RunsFixtures.optimize_test_runs()

      params = %{
        reference: "suite-parallelism",
        test_suites: [
          "ParallelTests/Suite1",
          "ParallelTests/Suite2",
          "ParallelTests/Suite3",
          "ParallelTests/Suite4",
          "SerialTests/SlowSuite",
          "SerialTests/FastSuite"
        ],
        granularity: "suite",
        shard_total: 6
      }

      result = Shards.create_shard_plan(project, params)
      durations = planned_suite_durations(result.plan)

      # ParallelTests finishes in 20s while its suites report 80s, so each suite costs a quarter of
      # what it reports. SerialTests' suites already add up to its wall clock and stay as measured.
      assert durations["ParallelTests/Suite1"] == 5_000
      assert durations["ParallelTests/Suite4"] == 5_000
      assert durations["SerialTests/SlowSuite"] == 20_000
      assert durations["SerialTests/FastSuite"] == 10_000
    end

    test "packs a parallelizable module alongside other work instead of giving it a whole shard" do
      project = ProjectsFixtures.project_fixture()

      RunsFixtures.test_fixture(
        project_id: project.id,
        is_ci: true,
        git_branch: project.default_branch,
        test_modules: [
          %{
            name: "ParallelTests",
            status: "success",
            duration: 30_000,
            test_cases: [],
            test_suites:
              Enum.map(1..4, fn index ->
                %{name: "Suite#{index}", status: "success", duration: 30_000}
              end)
          },
          %{
            name: "SerialTests",
            status: "success",
            duration: 20_000,
            test_cases: [],
            test_suites: [
              %{name: "SlowSuite", status: "success", duration: 10_000},
              %{name: "FastSuite", status: "success", duration: 10_000}
            ]
          }
        ]
      )

      RunsFixtures.optimize_test_runs()

      params = %{
        reference: "suite-parallelism-packing",
        test_suites: [
          "ParallelTests/Suite1",
          "ParallelTests/Suite2",
          "ParallelTests/Suite3",
          "ParallelTests/Suite4",
          "SerialTests/SlowSuite",
          "SerialTests/FastSuite"
        ],
        granularity: "suite",
        shard_total: 2
      }

      result = Shards.create_shard_plan(project, params)

      totals = Enum.map(result.shard_assignments, fn a -> a["estimated_duration_ms"] end)

      # Unscaled, ParallelTests alone reports 120s against SerialTests' 20s and fills a shard by
      # itself. Scaled to its 30s wall clock the plan is 50s of work that splits evenly.
      assert Enum.sum(totals) == 50_000
      assert Enum.max(totals) == 25_000
    end

    test "prices every module by its measured concurrency, whether or not the client declares it" do
      project = ProjectsFixtures.project_fixture()

      RunsFixtures.test_fixture(
        project_id: project.id,
        is_ci: true,
        git_branch: project.default_branch,
        test_modules: [
          %{
            name: "ParallelTests",
            status: "success",
            duration: 20_000,
            test_cases: [],
            test_suites:
              Enum.map(1..4, fn index ->
                %{name: "Suite#{index}", status: "success", duration: 20_000}
              end)
          }
        ]
      )

      RunsFixtures.optimize_test_runs()

      # Swift Testing runs a module's suites concurrently even when the `.xctestrun` says the
      # module isn't parallelizable, so a client's declaration can't be what turns scaling on.
      result =
        Shards.create_shard_plan(project, %{
          reference: "undeclared",
          test_suites: Enum.map(1..4, fn index -> "ParallelTests/Suite#{index}" end),
          granularity: "suite",
          shard_total: 1
        })

      assert Map.values(planned_suite_durations(result.plan)) == List.duplicate(5_000, 4)
    end

    test "measures concurrency from a module's latest runs" do
      project = ProjectsFixtures.project_fixture()
      now = NaiveDateTime.utc_now()

      module_run = fn duration, ran_at ->
        RunsFixtures.test_fixture(
          project_id: project.id,
          is_ci: true,
          git_branch: project.default_branch,
          ran_at: ran_at,
          test_modules: [
            %{
              name: "AppTests",
              status: "success",
              duration: duration,
              test_cases: [],
              test_suites:
                Enum.map(1..4, fn index ->
                  %{name: "Suite#{index}", status: "success", duration: 20_000}
                end)
            }
          ]
        )
      end

      # Twelve older runs overlapped the four suites in 20s; the eleven since ran them one after
      # another. Across the whole window the median run is still a parallel one, but the module
      # has stopped running in parallel, and the latest twenty runs say so.
      for day <- 1..12, do: module_run.(20_000, NaiveDateTime.add(now, -day - 2, :day))
      for hour <- 1..11, do: module_run.(80_000, NaiveDateTime.add(now, -hour, :hour))

      RunsFixtures.optimize_test_runs()

      result =
        Shards.create_shard_plan(project, %{
          reference: "latest-runs",
          test_suites: Enum.map(1..4, fn index -> "AppTests/Suite#{index}" end),
          granularity: "suite",
          shard_total: 1
        })

      assert Map.values(planned_suite_durations(result.plan)) == List.duplicate(20_000, 4)
    end

    test "prices a module at its measured wall clock even when one suite reports longer" do
      project = ProjectsFixtures.project_fixture()

      RunsFixtures.test_fixture(
        project_id: project.id,
        is_ci: true,
        git_branch: project.default_branch,
        test_modules: [
          %{
            name: "ParallelTests",
            status: "success",
            duration: 10_000,
            test_cases: [],
            test_suites:
              Enum.map(1..4, fn index ->
                %{name: "Suite#{index}", status: "success", duration: 40_000}
              end)
          }
        ]
      )

      RunsFixtures.optimize_test_runs()

      # Swift Testing reports suite durations that are not spans of the module's wall clock: here each
      # suite reports 40s in a module that took 10s. The module costs its shard 10s, so its suites are
      # priced at a sixteenth, not floored at the longest suite's 40s.
      result =
        Shards.create_shard_plan(project, %{
          reference: "longer-than-module",
          test_suites: Enum.map(1..4, fn index -> "ParallelTests/Suite#{index}" end),
          granularity: "suite",
          shard_total: 1
        })

      assert Map.values(planned_suite_durations(result.plan)) == List.duplicate(2_500, 4)
    end

    test "measures concurrency from deduplicated rows" do
      project = ProjectsFixtures.project_fixture()

      RunsFixtures.test_fixture(
        project_id: project.id,
        is_ci: true,
        git_branch: project.default_branch,
        test_modules: [
          %{
            name: "AppTests",
            status: "success",
            duration: 20_000,
            test_cases: [],
            test_suites:
              Enum.map(1..4, fn index ->
                %{name: "Suite#{index}", status: "success", duration: 10_000}
              end)
          }
        ]
      )

      RunsFixtures.optimize_test_runs()

      # Both tables are ReplacingMergeTree keyed on the row id, so a rewritten row leaves a second
      # physical copy until the parts merge. A duplicated module row multiplies through the join
      # into every one of its suites on top of the duplicated suite rows themselves.
      IngestRepo.query!(
        "INSERT INTO test_module_runs SELECT * FROM test_module_runs WHERE project_id = {project_id:Int64}",
        %{project_id: project.id}
      )

      IngestRepo.query!(
        "INSERT INTO test_suite_runs SELECT * FROM test_suite_runs WHERE project_id = {project_id:Int64}",
        %{project_id: project.id}
      )

      result =
        Shards.create_shard_plan(project, %{
          reference: "deduplicated",
          test_suites: [
            "AppTests/Suite1",
            "AppTests/Suite2",
            "AppTests/Suite3",
            "AppTests/Suite4"
          ],
          granularity: "suite",
          shard_total: 1
        })

      # 40s of suites in a 20s module is a factor of 2. Counting the physical copies would read it
      # as 4 or 8 and halve every suite.
      assert planned_suite_durations(result.plan) == %{
               "AppTests/Suite1" => 5_000,
               "AppTests/Suite2" => 5_000,
               "AppTests/Suite3" => 5_000,
               "AppTests/Suite4" => 5_000
             }

      # A plan that names its branch classifies the run by the same totals, so a doubled total would
      # also measure it at 4.
      branch_result =
        Shards.create_shard_plan(project, %{
          reference: "deduplicated-branch",
          git_branch: project.default_branch,
          test_suites: ["AppTests/Suite1", "AppTests/Suite2", "AppTests/Suite3", "AppTests/Suite4"],
          granularity: "suite",
          shard_total: 1
        })

      assert Map.values(planned_suite_durations(branch_result.plan)) == List.duplicate(5_000, 4)
    end

    test "ignores concurrency measured from a module run with a single suite" do
      project = ProjectsFixtures.project_fixture()

      RunsFixtures.test_fixture(
        project_id: project.id,
        is_ci: true,
        git_branch: project.default_branch,
        test_modules: [
          %{
            name: "AppTests",
            status: "success",
            duration: 1_000,
            test_cases: [],
            test_suites: [%{name: "OnlySuite", status: "success", duration: 40_000}]
          }
        ]
      )

      RunsFixtures.optimize_test_runs()

      params = %{
        reference: "suite-single",
        test_suites: ["AppTests/OnlySuite"],
        granularity: "suite",
        shard_total: 1
      }

      result = Shards.create_shard_plan(project, params)

      [assignment] = result.shard_assignments
      assert assignment["estimated_duration_ms"] == 40_000
    end

    test "prices a module that runs serially on one branch and in parallel on another from runs in the plan's mode" do
      project = ProjectsFixtures.project_fixture()
      now = NaiveDateTime.utc_now()

      module_run = fn branch, module_duration, suite_duration, ran_at ->
        RunsFixtures.test_fixture(
          project_id: project.id,
          is_ci: true,
          git_branch: branch,
          ran_at: ran_at,
          test_modules: [
            %{
              name: "AppTests",
              status: "success",
              duration: module_duration,
              test_cases: [],
              test_suites:
                Enum.map(1..4, fn index ->
                  %{name: "Suite#{index}", status: "success", duration: suite_duration}
                end)
            }
          ]
        )
      end

      # The default branch ran the suites in parallel (each reporting 40s in a 10s module) until it
      # switched to running them one after another (5s each, 20s module). A feature branch still runs
      # them in parallel. No run records its mode, so it is told by measured concurrency.
      for day <- 1..10, do: module_run.(project.default_branch, 10_000, 40_000, NaiveDateTime.add(now, -day - 5, :day))
      for day <- 1..3, do: module_run.("feature", 10_000, 40_000, NaiveDateTime.add(now, -day - 1, :day))
      for hour <- 1..11, do: module_run.(project.default_branch, 20_000, 5_000, NaiveDateTime.add(now, -hour, :hour))

      RunsFixtures.optimize_test_runs()

      plan = fn reference, branch ->
        Shards.create_shard_plan(project, %{
          reference: reference,
          git_branch: branch,
          test_suites: Enum.map(1..4, fn index -> "AppTests/Suite#{index}" end),
          granularity: "suite",
          shard_total: 1
        })
      end

      # The default branch's serial runs price each suite at its own 5s. Pooled, its P90 came from the
      # older parallel runs' stretched 40s while the concurrency came from the latest, serial runs.
      assert Map.values(planned_suite_durations(plan.("serial-branch", project.default_branch).plan)) ==
               List.duplicate(5_000, 4)

      # The feature branch's parallel runs overlap 16 suites' worth of time, so its 40s suites cost
      # 2.5s each. Measured over the latest runs of any branch, the concurrency was the serial 1.
      assert Map.values(planned_suite_durations(plan.("parallel-branch", "feature").plan)) ==
               List.duplicate(2_500, 4)
    end

    test "clamps concurrency so an inconsistently recorded module wall clock cannot zero it out" do
      project = ProjectsFixtures.project_fixture()

      RunsFixtures.test_fixture(
        project_id: project.id,
        is_ci: true,
        git_branch: project.default_branch,
        test_modules: [
          %{
            name: "AppTests",
            status: "success",
            duration: 100,
            test_cases: [],
            test_suites:
              Enum.map(1..20, fn index ->
                %{name: "Suite#{index}", status: "success", duration: 40_000}
              end)
          }
        ]
      )

      RunsFixtures.optimize_test_runs()

      suites = Enum.map(1..20, fn index -> "AppTests/Suite#{index}" end)

      params = %{
        reference: "suite-clamped",
        test_suites: suites,
        granularity: "suite",
        shard_total: 1
      }

      result = Shards.create_shard_plan(project, params)
      durations = planned_suite_durations(result.plan)

      # The raw ratio is 8000x. The clamp holds the divisor at 256 rather than pricing the module at
      # nothing.
      assert Map.values(durations) == List.duplicate(156, 20)
    end

    test "leaves module granularity timing untouched" do
      project = ProjectsFixtures.project_fixture()

      RunsFixtures.test_fixture(
        project_id: project.id,
        is_ci: true,
        git_branch: project.default_branch,
        test_modules: [
          %{
            name: "ParallelTests",
            status: "success",
            duration: 10_000,
            test_cases: [],
            test_suites: [
              %{name: "LoginSuite", status: "success", duration: 20_000},
              %{name: "SignupSuite", status: "success", duration: 20_000}
            ]
          }
        ]
      )

      RunsFixtures.optimize_test_runs()

      params = %{
        reference: "module-untouched",
        modules: ["ParallelTests"],
        granularity: "module",
        shard_total: 1
      }

      result = Shards.create_shard_plan(project, params)

      [assignment] = result.shard_assignments
      assert assignment["estimated_duration_ms"] == 10_000
    end

    test "balances module shards by wall clock with the concurrency history shows" do
      project = ProjectsFixtures.project_fixture()

      # Four concurrent modules at a time: shard 0 spends 40s - 30s serial on
      # 40s of concurrent modules, shard 1 spends 22.5s - 20s on 10s.
      sharded_run_fixture(project, [
        {40_000,
         [
           module_run("SerialA", 30_000, "serial"),
           module_run("Parallel1", 20_000, "parallel"),
           module_run("Parallel2", 20_000, "parallel")
         ]},
        {22_500, [module_run("SerialB", 20_000, "serial"), module_run("Parallel3", 10_000, "parallel")]}
      ])

      modules = ["SerialA", "SerialB", "Parallel1", "Parallel2", "Parallel3"]

      concurrent =
        Shards.create_shard_plan(project, %{
          reference: "concurrent-modules",
          modules: modules,
          concurrent_modules: ["Parallel1", "Parallel2", "Parallel3"],
          shard_total: 2
        })

      assert Enum.map(concurrent.shard_assignments, & &1["estimated_duration_ms"]) == [40_000, 40_000]

      assert [["Parallel3", "SerialA"], ["Parallel1", "Parallel2", "SerialB"]] =
               Enum.map(concurrent.shard_assignments, &Enum.sort(&1["test_targets"]))

      summed =
        Shards.create_shard_plan(project, %{reference: "concurrent-modules-summed", modules: modules, shard_total: 2})

      assert Enum.map(summed.shard_assignments, & &1["estimated_duration_ms"]) == [50_000, 50_000]
    end

    test "Cargo binary plans account for measured overlap without summing their wall times" do
      project = ProjectsFixtures.project_fixture(build_system: :cargo)
      binaries = Enum.map(0..3, &"store::test/integration_#{&1}")

      sharded_run_fixture(project, [{20_000, Enum.map(binaries, &module_run(&1, 20_000, "parallel"))}], "cargo")

      result =
        Shards.create_shard_plan(project, %{
          reference: "cargo-measured-overlap",
          modules: binaries,
          concurrent_modules: binaries,
          shard_total: 2
        })

      assert result.shard_count == 2
      assert Enum.map(result.shard_assignments, & &1["estimated_duration_ms"]) == [20_000, 20_000]
      assert Enum.map(result.shard_assignments, &length(&1["test_targets"])) == [2, 2]
      assert planned_targets(result) == MapSet.new(binaries)

      unmeasured =
        Shards.create_shard_plan(project, %{
          reference: "cargo-summed-fallback",
          modules: binaries,
          shard_total: 2
        })

      assert Enum.map(unmeasured.shard_assignments, & &1["estimated_duration_ms"]) == [40_000, 40_000]
    end

    test "prices concurrent modules by the concurrency their shard runs achieved" do
      project = ProjectsFixtures.project_fixture()
      parallel = for index <- 1..8, do: "Parallel#{index}"

      # 80s of concurrent modules took 30s - 10s serial, four at a time, so the
      # plan holds 10s serial and 80s / 4 concurrent, where eight would be 10s.
      sharded_run_fixture(project, [
        {30_000, [module_run("Serial", 10_000, "serial") | Enum.map(parallel, &module_run(&1, 10_000, "parallel"))]}
      ])

      result =
        Shards.create_shard_plan(project, %{
          reference: "concurrent-modules-measured",
          modules: ["Serial" | parallel],
          concurrent_modules: parallel,
          shard_total: 1
        })

      assert [%{"estimated_duration_ms" => 30_000}] = result.shard_assignments
    end

    test "prices a concurrent plan at the mean, where a summed plan keeps the P90" do
      project = ProjectsFixtures.project_fixture()
      parallel = for index <- 1..8, do: "Parallel#{index}"

      # Every run took four concurrent modules at a time; the third ran its
      # concurrent modules four times slower, so their median is 10s, their
      # mean 20s and their P90 above both.
      for parallel_duration <- [10_000, 10_000, 40_000] do
        sharded_run_fixture(project, [
          {10_000 + div(8 * parallel_duration, 4),
           [
             module_run("Serial", 10_000, "serial")
             | Enum.map(parallel, &module_run(&1, parallel_duration, "parallel"))
           ]}
        ])
      end

      RunsFixtures.test_fixture(
        project_id: project.id,
        is_ci: true,
        build_system: "mix",
        submission_auth: "network_trusted",
        test_modules: [module_run("Serial", 999_999, "serial") | Enum.map(parallel, &module_run(&1, 999_999, "parallel"))]
      )

      RunsFixtures.optimize_test_runs()
      params = %{modules: ["Serial" | parallel], shard_total: 1}

      concurrent =
        Shards.create_shard_plan(
          project,
          Map.merge(params, %{reference: "concurrent-modules-mean", concurrent_modules: parallel})
        )

      summed = Shards.create_shard_plan(project, Map.put(params, :reference, "concurrent-modules-p90"))

      # 10s serial and 8 x 20s / 4 concurrent at the mean.
      assert [%{"estimated_duration_ms" => 50_000}] = concurrent.shard_assignments
      # 10s serial and 8 concurrent modules at their P90, summed.
      assert [%{"estimated_duration_ms" => summed_estimate}] = summed.shard_assignments
      assert summed_estimate > 10_000 + 8 * 20_000
    end

    test "leaves a rerun shard out of the concurrency it measures" do
      project = ProjectsFixtures.project_fixture()
      plan = ShardsFixtures.shard_plan_fixture(project_id: project.id, shard_count: 2)
      rerun = for index <- 1..8, do: "Rerun#{index}"
      single = for index <- 1..8, do: "Single#{index}"

      report = fn index, serial, parallel ->
        RunsFixtures.test_fixture(
          project_id: project.id,
          is_ci: true,
          git_branch: project.default_branch,
          build_system: "mix",
          shard_plan_id: plan.id,
          shard_index: index,
          duration: 30_000,
          test_modules: [
            module_run(serial, 10_000, "serial") | Enum.map(parallel, &module_run(&1, 10_000, "parallel"))
          ]
        )
      end

      # Both shards ran four at a time. Shard 0 reported twice, which adds a
      # second copy of its modules, but only one of its durations counts.
      report.(0, "RerunSerial", rerun)
      report.(0, "RerunSerial", rerun)
      report.(1, "SingleSerial", single)
      RunsFixtures.optimize_test_runs()

      result =
        Shards.create_shard_plan(project, %{
          reference: "concurrent-modules-rerun",
          modules: ["RerunSerial", "SingleSerial"] ++ rerun ++ single,
          concurrent_modules: rerun ++ single,
          shard_total: 1
        })

      # 20s serial and 160s / 4 concurrent; counting the rerun's modules twice
      # would measure 16 for shard 0 and plan 20s + 160s / 10.
      assert [%{"estimated_duration_ms" => 60_000}] = result.shard_assignments
    end

    test "sums module durations when no shard run of the plan's modules reported execution modes" do
      project = ProjectsFixtures.project_fixture()

      sharded_run_fixture(project, [
        {11_000, [module_run("ParallelA", 20_000, nil), module_run("ParallelB", 20_000, nil)]}
      ])

      # Another build system's shards: modes, but modules this plan does not hold.
      sharded_run_fixture(project, [{1_000, [module_run("OtherTests", 20_000, "parallel")]}])

      result =
        Shards.create_shard_plan(project, %{
          reference: "concurrent-modules-unmeasured",
          modules: ["ParallelA", "ParallelB"],
          concurrent_modules: ["ParallelA", "ParallelB"],
          shard_total: 1
        })

      assert [%{"estimated_duration_ms" => 40_000}] = result.shard_assignments
    end

    test "derives suite units from history when the client does not enumerate" do
      project = ProjectsFixtures.project_fixture()

      RunsFixtures.test_fixture(
        project_id: project.id,
        is_ci: true,
        git_branch: project.default_branch,
        test_modules: [
          %{
            name: "AppTests",
            status: "success",
            duration: 10_000,
            test_cases: [],
            test_suites: [
              %{name: "LoginSuite", status: "success", duration: 6_000},
              %{name: "SignupSuite", status: "success", duration: 4_000}
            ]
          }
        ]
      )

      RunsFixtures.optimize_test_runs()

      # No test_suites: the client did not enumerate. Units come from historical suite timings,
      # scoped to the modules in the build.
      params = %{
        reference: "history-derived-1",
        modules: ["AppTests"],
        granularity: "suite",
        shard_total: 2
      }

      result = Shards.create_shard_plan(project, params)
      assert result.shard_count == 2

      planned =
        result.shard_assignments
        |> Enum.flat_map(fn a -> a["test_targets"] end)
        |> MapSet.new()

      assert MapSet.equal?(planned, MapSet.new(["AppTests/LoginSuite", "AppTests/SignupSuite"]))
    end

    test "derives suite units from history when test_suites is present but nil" do
      project = ProjectsFixtures.project_fixture()

      RunsFixtures.test_fixture(
        project_id: project.id,
        is_ci: true,
        git_branch: project.default_branch,
        test_modules: [
          %{
            name: "AppTests",
            status: "success",
            duration: 10_000,
            test_cases: [],
            test_suites: [
              %{name: "LoginSuite", status: "success", duration: 6_000},
              %{name: "SignupSuite", status: "success", duration: 4_000}
            ]
          }
        ]
      )

      RunsFixtures.optimize_test_runs()

      # The controller always sets test_suites from the request body, so a client that no longer
      # enumerates suites yields test_suites: nil (key present, value nil) rather than an omitted key.
      params = %{
        reference: "history-derived-nil",
        modules: ["AppTests"],
        test_suites: nil,
        granularity: "suite",
        shard_total: 2
      }

      result = Shards.create_shard_plan(project, params)
      assert result.shard_count == 2

      planned =
        result.shard_assignments
        |> Enum.flat_map(fn a -> a["test_targets"] end)
        |> MapSet.new()

      assert MapSet.equal?(planned, MapSet.new(["AppTests/LoginSuite", "AppTests/SignupSuite"]))
    end

    test "derives suite units from history on other branches when no preferred branch has any" do
      project = ProjectsFixtures.project_fixture(default_branch: "main")

      # Tests only ever run on pull-request branches, so the default branch has no history. The
      # build run the current branch would be read from is unresolvable here (it is written through
      # an async ingestion buffer in production and is typically still unflushed at plan time), so
      # neither preferred branch resolves anything.
      RunsFixtures.test_fixture(
        project_id: project.id,
        is_ci: true,
        git_branch: "feature/only-branch-with-history",
        test_modules: [
          %{
            name: "AppTests",
            status: "success",
            duration: 10_000,
            test_cases: [],
            test_suites: [
              %{name: "LoginSuite", status: "success", duration: 6_000},
              %{name: "SignupSuite", status: "success", duration: 4_000}
            ]
          }
        ]
      )

      RunsFixtures.optimize_test_runs()

      params = %{
        reference: "history-derived-other-branch",
        modules: ["AppTests"],
        test_suites: nil,
        granularity: "suite",
        shard_total: 2
      }

      result = Shards.create_shard_plan(project, params)

      assert result.shard_count == 2

      planned =
        result.shard_assignments
        |> Enum.flat_map(fn a -> a["test_targets"] end)
        |> MapSet.new()

      assert MapSet.equal?(planned, MapSet.new(["AppTests/LoginSuite", "AppTests/SignupSuite"]))
    end

    test "prefers the linked build branch inventory over history on unrelated branches" do
      project = ProjectsFixtures.project_fixture(default_branch: "main")

      RunsFixtures.test_fixture(
        project_id: project.id,
        is_ci: true,
        git_branch: "feature/unrelated",
        ran_at: NaiveDateTime.utc_now(),
        test_modules: [
          %{
            name: "AppTests",
            status: "success",
            duration: 7_000,
            test_cases: [],
            test_suites: [
              %{name: "UnrelatedSuite", status: "success", duration: 7_000}
            ]
          }
        ]
      )

      RunsFixtures.test_fixture(
        project_id: project.id,
        is_ci: true,
        git_branch: "feature/some-branch",
        ran_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -1, :day),
        test_modules: [
          %{
            name: "AppTests",
            status: "success",
            duration: 3_000,
            test_cases: [],
            test_suites: [
              %{name: "BranchOnlySuite", status: "success", duration: 3_000}
            ]
          }
        ]
      )

      RunsFixtures.optimize_test_runs()

      {:ok, build} =
        RunsFixtures.build_fixture(
          project_id: project.id,
          is_ci: true,
          git_branch: "feature/some-branch"
        )

      params = %{
        reference: "linked-branch-beats-fallback",
        modules: ["AppTests"],
        test_suites: nil,
        granularity: "suite",
        shard_total: 2,
        build_run_id: build.id
      }

      result = Shards.create_shard_plan(project, params)

      planned =
        result.shard_assignments
        |> Enum.flat_map(fn a -> a["test_targets"] end)
        |> MapSet.new()

      # The fallback must not pull in the newer run from the unrelated branch when the build's own
      # branch has history.
      assert MapSet.equal?(planned, MapSet.new(["AppTests/BranchOnlySuite"]))
    end

    test "prefers suite inventory from the linked build branch" do
      project = ProjectsFixtures.project_fixture(default_branch: "main")
      older_ran_at = NaiveDateTime.add(NaiveDateTime.utc_now(), -2, :day)
      latest_ran_at = NaiveDateTime.add(NaiveDateTime.utc_now(), -1, :day)

      RunsFixtures.test_fixture(
        project_id: project.id,
        is_ci: true,
        git_branch: "main",
        ran_at: older_ran_at,
        test_modules: [
          %{
            name: "AppTests",
            status: "success",
            duration: 9_000,
            test_cases: [],
            test_suites: [
              %{name: "DeletedSuite", status: "success", duration: 9_000}
            ]
          }
        ]
      )

      RunsFixtures.test_fixture(
        project_id: project.id,
        is_ci: true,
        git_branch: "feature/some-branch",
        ran_at: NaiveDateTime.utc_now(),
        test_modules: [
          %{
            name: "AppTests",
            status: "success",
            duration: 7_000,
            test_cases: [],
            test_suites: [
              %{name: "BranchOnlySuite", status: "success", duration: 7_000}
            ]
          }
        ]
      )

      RunsFixtures.test_fixture(
        project_id: project.id,
        is_ci: true,
        git_branch: "main",
        ran_at: latest_ran_at,
        test_modules: [
          %{
            name: "AppTests",
            status: "success",
            duration: 3_000,
            test_cases: [],
            test_suites: [
              %{name: "LoginSuite", status: "success", duration: 3_000}
            ]
          }
        ]
      )

      RunsFixtures.optimize_test_runs()

      {:ok, build} =
        RunsFixtures.build_fixture(
          project_id: project.id,
          is_ci: true,
          git_branch: "feature/some-branch"
        )

      params = %{
        reference: "linked-build-branch-inventory",
        modules: ["AppTests"],
        granularity: "suite",
        shard_total: 3,
        build_run_id: build.id
      }

      result = Shards.create_shard_plan(project, params)

      planned =
        result.shard_assignments
        |> Enum.flat_map(fn a -> a["test_targets"] end)
        |> MapSet.new()

      assert MapSet.equal?(planned, MapSet.new(["AppTests/BranchOnlySuite"]))
    end

    test "uses the latest preferred branch suite inventory per module" do
      project = ProjectsFixtures.project_fixture(default_branch: "main")
      default_ran_at = NaiveDateTime.add(NaiveDateTime.utc_now(), -4, :day)
      branch_older_ran_at = NaiveDateTime.add(NaiveDateTime.utc_now(), -2, :day)
      branch_latest_ran_at = NaiveDateTime.add(NaiveDateTime.utc_now(), -1, :day)

      RunsFixtures.test_fixture(
        project_id: project.id,
        is_ci: true,
        git_branch: "main",
        ran_at: default_ran_at,
        test_modules: [
          %{
            name: "AppTests",
            status: "success",
            duration: 1_000,
            test_cases: [],
            test_suites: [
              %{name: "DefaultAppSuite", status: "success", duration: 1_000}
            ]
          },
          %{
            name: "CoreTests",
            status: "success",
            duration: 2_000,
            test_cases: [],
            test_suites: [
              %{name: "DefaultCoreSuite", status: "success", duration: 2_000}
            ]
          },
          %{
            name: "UITests",
            status: "success",
            duration: 3_000,
            test_cases: [],
            test_suites: [
              %{name: "DefaultUISuite", status: "success", duration: 3_000}
            ]
          }
        ]
      )

      RunsFixtures.test_fixture(
        project_id: project.id,
        is_ci: true,
        git_branch: "feature/selective",
        ran_at: branch_older_ran_at,
        test_modules: [
          %{
            name: "CoreTests",
            status: "success",
            duration: 2_500,
            test_cases: [],
            test_suites: [
              %{name: "BranchCoreSuite", status: "success", duration: 2_500}
            ]
          }
        ]
      )

      RunsFixtures.test_fixture(
        project_id: project.id,
        is_ci: true,
        git_branch: "feature/selective",
        ran_at: branch_latest_ran_at,
        test_modules: [
          %{
            name: "AppTests",
            status: "success",
            duration: 1_500,
            test_cases: [],
            test_suites: [
              %{name: "BranchAppSuite", status: "success", duration: 1_500}
            ]
          }
        ]
      )

      RunsFixtures.optimize_test_runs()

      {:ok, build} =
        RunsFixtures.build_fixture(
          project_id: project.id,
          is_ci: true,
          git_branch: "feature/selective"
        )

      params = %{
        reference: "per-module-branch-inventory",
        modules: ["AppTests", "CoreTests", "UITests"],
        granularity: "suite",
        shard_total: 3,
        build_run_id: build.id
      }

      result = Shards.create_shard_plan(project, params)

      planned =
        result.shard_assignments
        |> Enum.flat_map(fn a -> a["test_targets"] end)
        |> MapSet.new()

      assert MapSet.equal?(
               planned,
               MapSet.new([
                 "AppTests/BranchAppSuite",
                 "CoreTests/BranchCoreSuite",
                 "UITests/DefaultUISuite"
               ])
             )
    end

    test "falls back to default branch suite inventory when linked build branch has no suite history" do
      project = ProjectsFixtures.project_fixture(default_branch: "main")

      RunsFixtures.test_fixture(
        project_id: project.id,
        is_ci: true,
        git_branch: "main",
        test_modules: [
          %{
            name: "AppTests",
            status: "success",
            duration: 3_000,
            test_cases: [],
            test_suites: [
              %{name: "LoginSuite", status: "success", duration: 3_000}
            ]
          }
        ]
      )

      RunsFixtures.optimize_test_runs()

      {:ok, build} =
        RunsFixtures.build_fixture(
          project_id: project.id,
          is_ci: true,
          git_branch: "feature/no-suite-history"
        )

      params = %{
        reference: "default-branch-fallback-inventory",
        modules: ["AppTests"],
        granularity: "suite",
        shard_total: 3,
        build_run_id: build.id
      }

      result = Shards.create_shard_plan(project, params)

      planned =
        result.shard_assignments
        |> Enum.flat_map(fn a -> a["test_targets"] end)
        |> MapSet.new()

      assert MapSet.equal?(planned, MapSet.new(["AppTests/LoginSuite"]))
    end

    # A run the caller limited to a handful of a module's suites says nothing about what the module
    # contains, so it can't stand in for the module's inventory. The reported project's default
    # branch runs only such a job (an eight-suite smoke selection), which is what a branch with no
    # history of its own would otherwise inherit.
    test "ignores runs the caller limited to specific tests while fuller history exists" do
      project = ProjectsFixtures.project_fixture(default_branch: "main")
      smoke_suites = ["SmokeCartSuite", "SmokeHomeSuite"]
      full_suites = smoke_suites ++ ["CheckoutSuite", "OrderTrackingSuite", "SearchSuite"]

      for ran_at <- [-2, -1] do
        RunsFixtures.test_fixture(
          project_id: project.id,
          is_ci: true,
          git_branch: "main",
          only_test_identifiers: Enum.map(smoke_suites, &"AppTests/#{&1}"),
          ran_at: NaiveDateTime.add(NaiveDateTime.utc_now(), ran_at, :day),
          test_modules: [
            %{
              name: "AppTests",
              status: "success",
              duration: 4_000,
              test_cases: [],
              test_suites: Enum.map(smoke_suites, &%{name: &1, status: "success", duration: 2_000})
            }
          ]
        )
      end

      RunsFixtures.test_fixture(
        project_id: project.id,
        is_ci: true,
        git_branch: "feature/full",
        ran_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -3, :day),
        test_modules: [
          %{
            name: "AppTests",
            status: "success",
            duration: 20_000,
            test_cases: [],
            test_suites: Enum.map(full_suites, &%{name: &1, status: "success", duration: 4_000})
          }
        ]
      )

      RunsFixtures.optimize_test_runs()

      params = %{
        reference: "restricted-history",
        modules: ["AppTests"],
        granularity: "suite",
        shard_total: 2,
        git_branch: "feature/no-history-yet"
      }

      result = Shards.create_shard_plan(project, params)

      assert MapSet.equal?(
               planned_targets(result),
               MapSet.new(Enum.map(full_suites, &"AppTests/#{&1}"))
             )
    end

    # Excluding a few tests still leaves a run that executed everything else, so it remains evidence
    # of what the module holds. The union across runs covers whatever it was told to skip.
    test "keeps runs the caller only excluded tests from" do
      project = ProjectsFixtures.project_fixture(default_branch: "main")

      RunsFixtures.test_fixture(
        project_id: project.id,
        is_ci: true,
        git_branch: "main",
        skip_test_identifiers: ["AppTests/FlakySuite"],
        test_modules: [
          %{
            name: "AppTests",
            status: "success",
            duration: 6_000,
            test_cases: [],
            test_suites: [
              %{name: "CartSuite", status: "success", duration: 3_000},
              %{name: "CheckoutSuite", status: "success", duration: 3_000}
            ]
          }
        ]
      )

      RunsFixtures.optimize_test_runs()

      params = %{
        reference: "skip-only-history",
        modules: ["AppTests"],
        granularity: "suite",
        shard_total: 2,
        git_branch: "main"
      }

      result = Shards.create_shard_plan(project, params)

      assert MapSet.equal?(
               planned_targets(result),
               MapSet.new(["AppTests/CartSuite", "AppTests/CheckoutSuite"])
             )
    end

    # A module the built products limit to specific suites doesn't have to be guessed at: the client
    # knows the selection and sends it, and it is the only thing that will run for that module.
    # Modules the client selected nothing for still come from history.
    test "plans the suites the client selected and resolves the rest from history" do
      project = ProjectsFixtures.project_fixture(default_branch: "main")

      RunsFixtures.test_fixture(
        project_id: project.id,
        is_ci: true,
        git_branch: "main",
        test_modules: [
          %{
            name: "AppTests",
            status: "success",
            duration: 4_000,
            test_cases: [],
            test_suites: [
              %{name: "HistorySuite", status: "success", duration: 2_000},
              %{name: "AnotherHistorySuite", status: "success", duration: 2_000}
            ]
          },
          %{
            name: "CoreTests",
            status: "success",
            duration: 2_000,
            test_cases: [],
            test_suites: [%{name: "CoreSuite", status: "success", duration: 2_000}]
          }
        ]
      )

      RunsFixtures.optimize_test_runs()

      params = %{
        reference: "declared-suites",
        modules: ["AppTests", "CoreTests"],
        test_suites: ["AppTests/DeclaredSuite"],
        granularity: "suite",
        shard_total: 2,
        git_branch: "main"
      }

      result = Shards.create_shard_plan(project, params)

      assert MapSet.equal?(
               planned_targets(result),
               MapSet.new(["AppTests/DeclaredSuite", "CoreTests/CoreSuite"])
             )
    end

    # The reported failure: a UI test module whose suites are spread across the shards that ran
    # them. Every shard of a run reports under one test run, they upload as each shard finishes, and
    # the catch-all shard finishes last, so the newest run is a fraction of the module when the next
    # plan is created. Reading only that run planned the fraction and left the rest to the catch-all
    # shard, which then ran them all serially.
    test "plans every suite of a sharded module while the newest run is still being ingested" do
      project = ProjectsFixtures.project_fixture(default_branch: "main")
      branch = "feature/ui-tests"
      previous_run_id = UUIDv7.generate()
      previous_ran_at = NaiveDateTime.add(NaiveDateTime.utc_now(), -2, :hour)
      newest_ran_at = NaiveDateTime.add(NaiveDateTime.utc_now(), -30, :minute)

      previous_run_shards = [
        ["CoreFlowFoodStoreCSESuite"],
        ["CoreFlowFoodStoreSuite", "StoreWallA11ySuite"],
        ["CheckoutA11ySuite", "OrderTrackingA11ySuite"],
        ["CartA11ySuite", "StoreA11ySuite", "HomeA11ySuite", "MealVoucherSuite", "RatingsSuite"]
      ]

      for {suites, shard_index} <- Enum.with_index(previous_run_shards) do
        RunsFixtures.test_fixture(
          id: previous_run_id,
          project_id: project.id,
          is_ci: true,
          git_branch: branch,
          ran_at: previous_ran_at,
          shard_index: shard_index,
          test_modules: [
            %{
              name: "UITests",
              status: "success",
              duration: 60_000,
              test_cases: [],
              test_suites: Enum.map(suites, &%{name: &1, status: "success", duration: 20_000})
            }
          ]
        )
      end

      # The run in flight: shard 0 has uploaded, the shards holding everything else have not.
      RunsFixtures.test_fixture(
        project_id: project.id,
        is_ci: true,
        git_branch: branch,
        ran_at: newest_ran_at,
        shard_index: 0,
        test_modules: [
          %{
            name: "UITests",
            status: "success",
            duration: 20_000,
            test_cases: [],
            test_suites: [
              %{name: "CoreFlowFoodStoreCSESuite", status: "success", duration: 20_000}
            ]
          }
        ]
      )

      RunsFixtures.optimize_test_runs()

      params = %{
        reference: "sharded-partial-ingestion",
        modules: ["UITests"],
        granularity: "suite",
        shard_total: 4,
        git_branch: branch
      }

      result = Shards.create_shard_plan(project, params)

      assert MapSet.equal?(
               planned_targets(result),
               MapSet.new(Enum.map(List.flatten(previous_run_shards), &"UITests/#{&1}"))
             )

      # Nothing is left over for the catch-all shard to absorb, which is what made the last shard
      # run for 34 minutes while the others finished in three.
      catch_all = Enum.find(result.shard_assignments, &(&1["index"] == 3))
      assert length(catch_all["test_targets"]) < 5
    end

    # The other half of the reported failure: the branch under test runs the full UI suite while the
    # default branch runs a smaller nightly job. The plan links a build run that the async ingestion
    # buffer has not made readable yet, so the branch can only come from the parameter the CLI sends.
    # Without it the plan is the nightly's inventory and everything else falls to the catch-all shard.
    test "plans the branch's suites when the linked build run is not readable yet" do
      project = ProjectsFixtures.project_fixture(default_branch: "main")
      branch = "feature/ui-tests"
      nightly_suites = ["CoreFlowFoodStoreCSESuite", "CartA11ySuite"]
      branch_suites = nightly_suites ++ ["MealVoucherSuite", "RatingsSuite", "HomeAdsSuite"]

      RunsFixtures.test_fixture(
        project_id: project.id,
        is_ci: true,
        git_branch: "main",
        test_modules: [
          %{
            name: "UITests",
            status: "success",
            duration: 40_000,
            test_cases: [],
            test_suites: Enum.map(nightly_suites, &%{name: &1, status: "success", duration: 20_000})
          }
        ]
      )

      RunsFixtures.test_fixture(
        project_id: project.id,
        is_ci: true,
        git_branch: branch,
        test_modules: [
          %{
            name: "UITests",
            status: "success",
            duration: 100_000,
            test_cases: [],
            test_suites: Enum.map(branch_suites, &%{name: &1, status: "success", duration: 20_000})
          }
        ]
      )

      RunsFixtures.optimize_test_runs()

      base_params = %{
        modules: ["UITests"],
        granularity: "suite",
        shard_total: 3,
        build_run_id: Ecto.UUID.generate()
      }

      unreadable_build_run =
        Shards.create_shard_plan(project, Map.put(base_params, :reference, "unreadable-build-run"))

      assert MapSet.equal?(
               planned_targets(unreadable_build_run),
               MapSet.new(Enum.map(nightly_suites, &"UITests/#{&1}"))
             )

      with_git_branch =
        Shards.create_shard_plan(
          project,
          base_params |> Map.put(:reference, "git-branch-sent") |> Map.put(:git_branch, branch)
        )

      assert MapSet.equal?(
               planned_targets(with_git_branch),
               MapSet.new(Enum.map(branch_suites, &"UITests/#{&1}"))
             )
    end

    test "unions the branch suite inventory across recent runs" do
      project = ProjectsFixtures.project_fixture(default_branch: "main")
      older_ran_at = NaiveDateTime.add(NaiveDateTime.utc_now(), -2, :day)
      latest_ran_at = NaiveDateTime.add(NaiveDateTime.utc_now(), -1, :day)

      RunsFixtures.test_fixture(
        project_id: project.id,
        is_ci: true,
        git_branch: "feature/sharded",
        ran_at: older_ran_at,
        test_modules: [
          %{
            name: "AppTests",
            status: "success",
            duration: 3_000,
            test_cases: [],
            test_suites: [
              %{name: "CartSuite", status: "success", duration: 1_000},
              %{name: "CheckoutSuite", status: "success", duration: 1_000},
              %{name: "HomeSuite", status: "success", duration: 1_000}
            ]
          }
        ]
      )

      # A sharded execution uploads one test run per shard job, and the catch-all shard finishes
      # last, so moments after a build the newest run holds only a fraction of the module's suites.
      RunsFixtures.test_fixture(
        project_id: project.id,
        is_ci: true,
        git_branch: "feature/sharded",
        ran_at: latest_ran_at,
        test_modules: [
          %{
            name: "AppTests",
            status: "success",
            duration: 1_000,
            test_cases: [],
            test_suites: [
              %{name: "CartSuite", status: "success", duration: 1_000}
            ]
          }
        ]
      )

      RunsFixtures.optimize_test_runs()

      params = %{
        reference: "union-branch-inventory",
        modules: ["AppTests"],
        granularity: "suite",
        shard_total: 2,
        git_branch: "feature/sharded"
      }

      result = Shards.create_shard_plan(project, params)

      planned =
        result.shard_assignments
        |> Enum.flat_map(fn a -> a["test_targets"] end)
        |> MapSet.new()

      assert MapSet.equal?(
               planned,
               MapSet.new([
                 "AppTests/CartSuite",
                 "AppTests/CheckoutSuite",
                 "AppTests/HomeSuite"
               ])
             )
    end

    test "unions the any-branch fallback suite inventory across recent runs" do
      project = ProjectsFixtures.project_fixture(default_branch: "main")
      older_ran_at = NaiveDateTime.add(NaiveDateTime.utc_now(), -2, :day)
      latest_ran_at = NaiveDateTime.add(NaiveDateTime.utc_now(), -1, :day)

      RunsFixtures.test_fixture(
        project_id: project.id,
        is_ci: true,
        git_branch: "feature/elsewhere",
        ran_at: older_ran_at,
        test_modules: [
          %{
            name: "AppTests",
            status: "success",
            duration: 2_000,
            test_cases: [],
            test_suites: [
              %{name: "CartSuite", status: "success", duration: 1_000},
              %{name: "CheckoutSuite", status: "success", duration: 1_000}
            ]
          }
        ]
      )

      RunsFixtures.test_fixture(
        project_id: project.id,
        is_ci: true,
        git_branch: "feature/elsewhere",
        ran_at: latest_ran_at,
        test_modules: [
          %{
            name: "AppTests",
            status: "success",
            duration: 1_000,
            test_cases: [],
            test_suites: [
              %{name: "CartSuite", status: "success", duration: 1_000}
            ]
          }
        ]
      )

      RunsFixtures.optimize_test_runs()

      params = %{
        reference: "union-fallback-inventory",
        modules: ["AppTests"],
        granularity: "suite",
        shard_total: 2,
        git_branch: "feature/no-history"
      }

      result = Shards.create_shard_plan(project, params)

      planned =
        result.shard_assignments
        |> Enum.flat_map(fn a -> a["test_targets"] end)
        |> MapSet.new()

      assert MapSet.equal?(
               planned,
               MapSet.new(["AppTests/CartSuite", "AppTests/CheckoutSuite"])
             )
    end

    test "prefers the git_branch param over the linked build run's branch" do
      project = ProjectsFixtures.project_fixture(default_branch: "main")

      RunsFixtures.test_fixture(
        project_id: project.id,
        is_ci: true,
        git_branch: "main",
        test_modules: [
          %{
            name: "AppTests",
            status: "success",
            duration: 3_000,
            test_cases: [],
            test_suites: [
              %{name: "DefaultSuite", status: "success", duration: 3_000}
            ]
          }
        ]
      )

      RunsFixtures.test_fixture(
        project_id: project.id,
        is_ci: true,
        git_branch: "feature/current",
        test_modules: [
          %{
            name: "AppTests",
            status: "success",
            duration: 3_000,
            test_cases: [],
            test_suites: [
              %{name: "CurrentSuite", status: "success", duration: 3_000}
            ]
          }
        ]
      )

      RunsFixtures.optimize_test_runs()

      params = %{
        reference: "git-branch-param-inventory",
        modules: ["AppTests"],
        granularity: "suite",
        shard_total: 2,
        git_branch: "feature/current"
      }

      result = Shards.create_shard_plan(project, params)

      planned =
        result.shard_assignments
        |> Enum.flat_map(fn a -> a["test_targets"] end)
        |> MapSet.new()

      assert MapSet.equal?(planned, MapSet.new(["AppTests/CurrentSuite"]))
    end

    test "stores build_run_id on the shard plan" do
      project = ProjectsFixtures.project_fixture()
      build_run_id = Ecto.UUID.generate()

      params = %{
        reference: "build-link-1",
        modules: ["AppTests"],
        shard_max: 2,
        build_run_id: build_run_id
      }

      result = Shards.create_shard_plan(project, params)
      {:ok, plan} = Shards.get_shard_plan(result.plan.id)
      assert plan.build_run_id == build_run_id
    end

    test "stores gradle_build_id on the shard plan" do
      project = ProjectsFixtures.project_fixture()
      gradle_build_id = Ecto.UUID.generate()

      params = %{
        reference: "gradle-link-1",
        modules: ["AppTests"],
        shard_max: 2,
        gradle_build_id: gradle_build_id
      }

      result = Shards.create_shard_plan(project, params)
      {:ok, plan} = Shards.get_shard_plan(result.plan.id)
      assert plan.gradle_build_id == gradle_build_id
    end
  end

  describe "create_shard_plan/2 edge cases" do
    test "creates a plan with empty modules list" do
      project = ProjectsFixtures.project_fixture()

      params = %{
        reference: "empty-modules-1",
        modules: [],
        shard_min: 3,
        shard_max: 5
      }

      result = Shards.create_shard_plan(project, params)
      assert result.shard_count == 1
      assert result.shard_assignments == [%{"index" => 0, "test_targets" => [], "estimated_duration_ms" => 0}]
    end

    test "uses shard_total override regardless of module count" do
      project = ProjectsFixtures.project_fixture()

      params = %{
        reference: "total-override-1",
        modules: ["A", "B", "C", "D", "E", "F"],
        shard_total: 3
      }

      result = Shards.create_shard_plan(project, params)
      assert result.shard_count == 3
      assert length(result.shard_assignments) == 3

      all_targets =
        result.shard_assignments
        |> Enum.flat_map(fn a -> a["test_targets"] end)
        |> MapSet.new()

      assert MapSet.equal?(all_targets, MapSet.new(["A", "B", "C", "D", "E", "F"]))
    end

    test "suite granularity with Module/Suite format names" do
      project = ProjectsFixtures.project_fixture()

      params = %{
        reference: "suite-split-1",
        test_suites: ["AppTests/LoginSuite", "AppTests/SignupSuite", "CoreTests/UtilSuite"],
        granularity: "suite",
        shard_max: 2
      }

      result = Shards.create_shard_plan(project, params)
      assert result.shard_count == 2
      assert length(result.shard_assignments) == 2

      all_targets =
        result.shard_assignments
        |> Enum.flat_map(fn a -> a["test_targets"] end)
        |> MapSet.new()

      assert MapSet.equal?(
               all_targets,
               MapSet.new(["AppTests/LoginSuite", "AppTests/SignupSuite", "CoreTests/UtilSuite"])
             )
    end
  end

  describe "get_shard_plan/1" do
    test "returns the shard plan when it exists" do
      project = ProjectsFixtures.project_fixture()

      plan =
        ShardsFixtures.shard_plan_fixture(
          project_id: project.id,
          reference: "get-plan-1",
          shard_count: 3
        )

      assert {:ok, fetched_plan} = Shards.get_shard_plan(plan.id)
      assert fetched_plan.id == plan.id
      assert fetched_plan.shard_count == 3
      assert fetched_plan.reference == "get-plan-1"
    end

    test "returns error for non-existent id" do
      assert {:error, :not_found} = Shards.get_shard_plan(Ecto.UUID.generate())
    end
  end

  describe "start_upload/3" do
    test "starts a multipart upload and returns upload_id" do
      project = ProjectsFixtures.project_fixture()
      account = project.account

      ShardsFixtures.shard_plan_fixture(
        project_id: project.id,
        reference: "upload-ref-1"
      )

      stub(Tuist.Storage, :multipart_start, fn key, _account ->
        assert key =~ "shards/"
        assert key =~ "/bundle.zip"
        {:ok, "test-upload-id"}
      end)

      assert {:ok, "test-upload-id"} = Shards.start_upload(project, account, "upload-ref-1")
    end

    test "starts a multipart upload for an already-created shard plan" do
      project = ProjectsFixtures.project_fixture()
      account = project.account

      plan =
        ShardsFixtures.shard_plan_fixture(
          project_id: project.id,
          reference: "upload-ref-2"
        )

      stub(Tuist.Storage, :multipart_start, fn key, _account ->
        assert key == Shards.bundle_object_key(account, project, plan.id)
        {:ok, "test-upload-id"}
      end)

      assert {:ok, "test-upload-id"} = Shards.start_upload_for_plan(project, account, plan)
    end

    test "starts a multipart upload after resolving the project-scoped shard plan id" do
      project = ProjectsFixtures.project_fixture()
      account = project.account
      plan_id = ShardsFixtures.shard_plan_fixture(project_id: project.id).id

      stub(Tuist.Storage, :multipart_start, fn key, _account ->
        assert key == Shards.bundle_object_key(account, project, plan_id)
        {:ok, "test-upload-id"}
      end)

      assert {:ok, "test-upload-id"} = Shards.start_upload_for_plan_id(project, account, plan_id)
    end

    test "returns not_found when plan does not exist" do
      project = ProjectsFixtures.project_fixture()
      account = project.account

      assert {:error, :not_found} = Shards.start_upload(project, account, "nonexistent-ref")
    end

    test "reads a new legacy module plan when separate assignment rows are not visible" do
      project = ProjectsFixtures.project_fixture()
      account = project.account
      stub(Tuist.FeatureFlags, :immutable_shard_reports_enabled?, fn _account -> false end)

      %{plan: plan} =
        Shards.create_shard_plan(project, %{reference: "fresh-plan", modules: ["AppTests", "CoreTests"], shard_total: 1})

      assert plan.reporting_version == 0

      stub(ClickHouseRepo, :one, fn _queryable -> nil end)
      stub(ClickHouseRepo, :preload, fn struct, _preloads -> struct end)
      stub(IngestRepo, :preload, fn plan, _preloads -> %{plan | modules: [], test_suites: []} end)
      stub(Tuist.Storage, :multipart_start, fn _key, _account -> {:ok, "test-upload-id"} end)
      stub(Tuist.Storage, :object_exists?, fn _key, _account -> false end)
      stub(Tuist.Storage, :generate_download_url, fn _key, _account -> "https://download.example.com" end)

      assert {:ok, "test-upload-id"} = Shards.start_upload(project, account, "fresh-plan")
      assert {:ok, %{id: plan_id}} = Shards.get_shard_plan(plan.id)
      assert plan_id == plan.id
      assert {:ok, %{modules: ["AppTests", "CoreTests"]}} = Shards.get_shard(project, account, plan.reference, 0)
      assert {:ok, %{modules: ["AppTests", "CoreTests"]}} = Shards.get_shard_for_plan_id(project, account, plan.id, 0)

      for index <- [-1, 1] do
        assert {:error, :invalid_shard_index} = Shards.get_shard_for_plan_id(project, account, plan.id, index)
      end
    end

    test "uploads a just-created plan by id when no ClickHouse replica returns it yet" do
      project = ProjectsFixtures.project_fixture()
      account = project.account

      %{plan: plan} =
        Shards.create_shard_plan(project, %{reference: "unreplicated-plan", modules: ["AppTests"], shard_total: 1})

      key = Shards.artifact_object_key(account, project, plan.id, "shared")
      stub(IngestRepo, :one, fn _queryable -> nil end)
      stub(ClickHouseRepo, :one, fn _queryable -> nil end)
      expect(Tuist.Storage, :multipart_start, fn ^key, ^account -> {:ok, "upload"} end)
      expect(Tuist.Storage, :multipart_generate_url, fn ^key, "upload", 1, ^account -> "put-url" end)
      expect(Tuist.Storage, :multipart_complete_upload, fn ^key, "upload", [{1, "etag"}], ^account -> :ok end)

      assert {:ok, "upload"} = Shards.start_upload_for_plan_id(project, account, plan.id, "shared")
      assert {:ok, "put-url"} = Shards.generate_upload_url_for_plan(project, account, plan.id, "upload", 1, "shared")
      assert :ok = Shards.complete_upload_for_plan(project, account, plan.id, "upload", [{1, "etag"}], "shared")
    end

    test "reads a new legacy suite plan when separate assignment rows are only partially visible" do
      project = ProjectsFixtures.project_fixture()
      account = project.account
      stub(Tuist.FeatureFlags, :immutable_shard_reports_enabled?, fn _account -> false end)

      %{plan: plan} =
        Shards.create_shard_plan(project, %{
          reference: "fresh-suite-plan",
          modules: ["AppTests", "NewTests"],
          test_suites: ["AppTests/LoginTests", "AppTests/SignupTests"],
          granularity: "suite",
          shard_total: 2
        })

      assert plan.reporting_version == 0
      visible_modules = IngestRepo.preload(plan, :modules).modules
      assert visible_modules != []

      stub(ClickHouseRepo, :one, fn _queryable -> nil end)
      stub(ClickHouseRepo, :preload, fn struct, _preloads -> struct end)
      stub(IngestRepo, :preload, fn plan, _preloads -> %{plan | modules: visible_modules, test_suites: []} end)
      stub(Tuist.Storage, :object_exists?, fn _key, _account -> true end)
      stub(Tuist.Storage, :generate_download_url, fn key, _account -> key end)

      assert {:ok, %{modules: ["AppTests"], suites: %{"AppTests" => ["LoginTests"]}}} =
               Shards.get_shard(project, account, plan.reference, 0, suite_catch_all?: true)

      assert {:ok, catch_all} = Shards.get_shard_for_plan_id(project, account, plan.id, 1, suite_catch_all?: true)
      assert catch_all.modules == []
      assert catch_all.skip == ["AppTests/LoginTests"]

      prefix = "#{account.id}/#{project.id}/shards/#{plan.id}/"

      assert Enum.sort(catch_all.download_urls) == [
               prefix <> "modules/AppTests.aar",
               prefix <> "modules/NewTests.aar",
               prefix <> "shared.aar"
             ]
    end
  end

  describe "get_shard/4" do
    test "returns the requested plan when multiple plans share a reference" do
      project = ProjectsFixtures.project_fixture()
      account = project.account

      requested_plan =
        ShardsFixtures.shard_plan_fixture(project_id: project.id, reference: "reused-reference", granularity: "module")

      latest_plan =
        ShardsFixtures.shard_plan_fixture(project_id: project.id, reference: "reused-reference", granularity: "module")

      ShardsFixtures.shard_plan_module_fixture(
        shard_plan_id: requested_plan.id,
        project_id: project.id,
        shard_index: 0,
        module_name: "RequestedTests"
      )

      ShardsFixtures.shard_plan_module_fixture(
        shard_plan_id: latest_plan.id,
        project_id: project.id,
        shard_index: 0,
        module_name: "LatestTests"
      )

      stub(Tuist.Storage, :object_exists?, fn _key, _account -> false end)
      stub(Tuist.Storage, :generate_download_url, fn key, _account -> key end)

      assert {:ok, result} = Shards.get_shard_for_plan_id(project, account, requested_plan.id, 0)
      assert result.shard_plan_id == requested_plan.id
      assert result.modules == ["RequestedTests"]
      assert String.contains?(result.download_url, requested_plan.id)
    end

    test "does not return a plan from another project by id" do
      project = ProjectsFixtures.project_fixture()
      other_project = ProjectsFixtures.project_fixture()

      plan = ShardsFixtures.shard_plan_fixture(project_id: other_project.id, reference: "other-project")

      assert {:error, :not_found} =
               Shards.get_shard_for_plan_id(project, project.account, plan.id, 0)
    end

    test "returns modules for module granularity" do
      project = ProjectsFixtures.project_fixture()
      account = project.account

      plan = ShardsFixtures.shard_plan_fixture(project_id: project.id, reference: "plan-1", granularity: "module")

      ShardsFixtures.shard_plan_module_fixture(
        shard_plan_id: plan.id,
        project_id: project.id,
        shard_index: 0,
        module_name: "AppTests"
      )

      ShardsFixtures.shard_plan_module_fixture(
        shard_plan_id: plan.id,
        project_id: project.id,
        shard_index: 0,
        module_name: "CoreTests"
      )

      stub(Tuist.Storage, :object_exists?, fn _key, _account -> false end)

      stub(Tuist.Storage, :generate_download_url, fn _key, _account ->
        "https://download.example.com"
      end)

      assert {:ok, result} = Shards.get_shard(project, account, "plan-1", 0)
      assert Enum.sort(result.modules) == ["AppTests", "CoreTests"]
      assert result.suites == %{}
      assert result.download_url == "https://download.example.com"
      assert result.download_urls == ["https://download.example.com"]
    end

    test "returns suites grouped by module for suite granularity" do
      project = ProjectsFixtures.project_fixture()
      account = project.account

      plan =
        ShardsFixtures.shard_plan_fixture(project_id: project.id, reference: "plan-2", granularity: "suite")

      ShardsFixtures.shard_plan_test_suite_fixture(
        shard_plan_id: plan.id,
        project_id: project.id,
        shard_index: 0,
        module_name: "AppTests",
        test_suite_name: "LoginTests"
      )

      ShardsFixtures.shard_plan_test_suite_fixture(
        shard_plan_id: plan.id,
        project_id: project.id,
        shard_index: 0,
        module_name: "AppTests",
        test_suite_name: "SignupTests"
      )

      stub(Tuist.Storage, :object_exists?, fn _key, _account -> false end)

      stub(Tuist.Storage, :generate_download_url, fn _key, _account ->
        "https://download.example.com"
      end)

      assert {:ok, result} = Shards.get_shard(project, account, "plan-2", 0)
      assert result.modules == ["AppTests"]
      assert Enum.sort(result.suites["AppTests"]) == ["LoginTests", "SignupTests"]
      assert result.download_url == "https://download.example.com"
      assert result.download_urls == ["https://download.example.com"]
    end

    test "returns shared plus per-module download urls when split artifacts exist" do
      project = ProjectsFixtures.project_fixture()
      account = project.account

      plan =
        ShardsFixtures.shard_plan_fixture(project_id: project.id, reference: "plan-split", granularity: "module")

      ShardsFixtures.shard_plan_module_fixture(
        shard_plan_id: plan.id,
        project_id: project.id,
        shard_index: 0,
        module_name: "AppTests"
      )

      ShardsFixtures.shard_plan_module_fixture(
        shard_plan_id: plan.id,
        project_id: project.id,
        shard_index: 0,
        module_name: "CoreTests"
      )

      stub(Tuist.Storage, :object_exists?, fn _key, _account -> true end)
      stub(Tuist.Storage, :generate_download_url, fn key, _account -> key end)

      assert {:ok, result} = Shards.get_shard(project, account, "plan-split", 0)
      assert result.download_url == nil
      assert length(result.download_urls) == 3
      assert Enum.any?(result.download_urls, &String.ends_with?(&1, "/shared.aar"))

      assert "#{account.id}/#{project.id}/shards/#{plan.id}/modules/AppTests.aar" in result.download_urls

      assert "#{account.id}/#{project.id}/shards/#{plan.id}/modules/CoreTests.aar" in result.download_urls
    end

    test "signs no download url for a module name that would leave the plan's modules prefix" do
      project = ProjectsFixtures.project_fixture()
      account = project.account
      traversal = "../../../../../2/2/shards/victim/modules/AppTests"

      plan =
        ShardsFixtures.shard_plan_fixture(project_id: project.id, reference: "plan-traversal", granularity: "module")

      for module_name <- ["AppTests", traversal] do
        ShardsFixtures.shard_plan_module_fixture(
          shard_plan_id: plan.id,
          project_id: project.id,
          shard_index: 0,
          module_name: module_name
        )
      end

      stub(Tuist.Storage, :object_exists?, fn _key, _account -> true end)
      stub(Tuist.Storage, :generate_download_url, fn key, _account -> key end)

      assert {:ok, result} = Shards.get_shard(project, account, "plan-traversal", 0)
      prefix = "#{account.id}/#{project.id}/shards/#{plan.id}"
      assert result.download_urls == ["#{prefix}/shared.aar", "#{prefix}/modules/AppTests.aar"]
      assert Enum.sort(result.modules) == Enum.sort(["AppTests", traversal])
    end

    test "returns legacy final suite shard as assigned suites when no catch-all rows exist" do
      project = ProjectsFixtures.project_fixture()
      account = project.account

      plan =
        ShardsFixtures.shard_plan_fixture(
          project_id: project.id,
          reference: "legacy-suite-plan",
          granularity: "suite",
          shard_count: 2
        )

      ShardsFixtures.shard_plan_test_suite_fixture(
        shard_plan_id: plan.id,
        project_id: project.id,
        shard_index: 0,
        module_name: "AppTests",
        test_suite_name: "LoginTests"
      )

      ShardsFixtures.shard_plan_test_suite_fixture(
        shard_plan_id: plan.id,
        project_id: project.id,
        shard_index: 1,
        module_name: "AppTests",
        test_suite_name: "SignupTests"
      )

      stub(Tuist.Storage, :object_exists?, fn _key, _account -> false end)

      stub(Tuist.Storage, :generate_download_url, fn _key, _account ->
        "https://download.example.com"
      end)

      assert {:ok, result} = Shards.get_shard(project, account, "legacy-suite-plan", 1)
      assert result.modules == ["AppTests"]
      assert result.suites == %{"AppTests" => ["SignupTests"]}
      assert result.skip == []
    end

    test "returns error for nonexistent plan" do
      project = ProjectsFixtures.project_fixture()
      account = project.account

      assert {:error, :not_found} =
               Shards.get_shard(project, account, "nonexistent", 0)
    end

    test "returns error for out-of-range shard index" do
      project = ProjectsFixtures.project_fixture()
      account = project.account

      ShardsFixtures.shard_plan_fixture(project_id: project.id, reference: "plan-3", granularity: "module")

      assert {:error, :invalid_shard_index} =
               Shards.get_shard(project, account, "plan-3", 5)
    end
  end

  describe "generate_upload_url/5" do
    test "returns upload URL" do
      project = ProjectsFixtures.project_fixture()
      account = project.account
      ShardsFixtures.shard_plan_fixture(project_id: project.id, reference: "session-1")

      stub(Tuist.Storage, :multipart_generate_url, fn _key, _upload_id, _part_number, _account ->
        "https://upload.example.com/part"
      end)

      assert {:ok, url} = Shards.generate_upload_url(project, account, "session-1", "upload-id", 1)
      assert url == "https://upload.example.com/part"
    end

    test "returns upload URL for an already-created shard plan id" do
      project = ProjectsFixtures.project_fixture()
      account = project.account
      plan = ShardsFixtures.shard_plan_fixture(project_id: project.id, reference: "session-2")

      stub(Tuist.Storage, :multipart_generate_url, fn key, _upload_id, _part_number, _account ->
        assert key == Shards.bundle_object_key(account, project, plan.id)
        "https://upload.example.com/part"
      end)

      assert {:ok, url} = Shards.generate_upload_url_for_plan(project, account, plan.id, "upload-id", 1)
      assert url == "https://upload.example.com/part"
    end
  end

  describe "complete_upload/5" do
    test "completes the multipart upload" do
      project = ProjectsFixtures.project_fixture()
      account = project.account
      ShardsFixtures.shard_plan_fixture(project_id: project.id, reference: "session-1")

      stub(Tuist.Storage, :multipart_complete_upload, fn _key, _upload_id, _parts, _account ->
        :ok
      end)

      assert :ok =
               Shards.complete_upload(project, account, "session-1", "upload-id", [])
    end

    test "completes the multipart upload for an already-created shard plan id" do
      project = ProjectsFixtures.project_fixture()
      account = project.account
      plan = ShardsFixtures.shard_plan_fixture(project_id: project.id, reference: "session-2")

      stub(Tuist.Storage, :multipart_complete_upload, fn key, _upload_id, _parts, _account ->
        assert key == Shards.bundle_object_key(account, project, plan.id)
        :ok
      end)

      assert :ok =
               Shards.complete_upload_for_plan(project, account, plan.id, "upload-id", [])
    end

    test "succeeds when a replayed completion finds the upload gone and the object present" do
      project = ProjectsFixtures.project_fixture()
      account = project.account
      plan = ShardsFixtures.shard_plan_fixture(project_id: project.id, reference: "session-3")
      key = Shards.bundle_object_key(account, project, plan.id)

      stub(Tuist.Storage, :multipart_complete_upload, fn _key, _upload_id, _parts, _account ->
        {:error, :multipart_upload_not_found}
      end)

      expect(Tuist.Storage, :object_exists?, fn ^key, _account -> true end)

      assert :ok = Shards.complete_upload_for_plan(project, account, plan.id, "upload-id", [])
    end

    test "fails when the upload is gone and the object was never written" do
      project = ProjectsFixtures.project_fixture()
      account = project.account
      plan = ShardsFixtures.shard_plan_fixture(project_id: project.id, reference: "session-4")

      stub(Tuist.Storage, :multipart_complete_upload, fn _key, _upload_id, _parts, _account ->
        {:error, :multipart_upload_not_found}
      end)

      stub(Tuist.Storage, :object_exists?, fn _key, _account -> false end)

      assert {:error, :multipart_upload_not_found} =
               Shards.complete_upload_for_plan(project, account, plan.id, "upload-id", [])
    end
  end
end
