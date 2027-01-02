defmodule Tuist.TestsTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  import Ecto.Query

  alias Ecto.Association.NotLoaded
  alias Tuist.Automations
  alias Tuist.Automations.ActionExecutor
  alias Tuist.ClickHouseRepo
  alias Tuist.GitHistory
  alias Tuist.IngestRepo
  alias Tuist.MCP.Events.Subscription
  alias Tuist.MCP.Events.Workers.FanoutWorker
  alias Tuist.Repo
  alias Tuist.Shards.ShardRun
  alias Tuist.Tests
  alias Tuist.Tests.Analytics
  alias Tuist.Tests.Test
  alias Tuist.Tests.TestCase
  alias Tuist.Tests.TestCaseCurrentState
  alias Tuist.Tests.TestCaseEvent
  alias Tuist.Tests.TestCaseFailure
  alias Tuist.Tests.TestCaseRun
  alias Tuist.Tests.TestCaseRunByCommit
  alias Tuist.Tests.TestCaseRunByTestRun
  alias Tuist.Tests.TestCaseRunFlakyCorrection
  alias Tuist.Tests.TestCaseRunRepetition
  alias Tuist.Tests.TestCaseState
  alias Tuist.Tests.TestRunDestination
  alias Tuist.Tests.Workers.CorrectTestCaseRunFlakyStateWorker
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.AutomationsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistTestSupport.Fixtures.RunsFixtures
  alias TuistTestSupport.Fixtures.ShardsFixtures

  describe "get_test_case_run_by_id/2" do
    test "returns test case run when it exists" do
      # Given
      test_case_run = RunsFixtures.test_case_run_fixture()

      # When
      result = Tests.get_test_case_run_by_id(test_case_run.id)

      # Then
      assert {:ok, run} = result
      assert run.id == test_case_run.id
    end

    test "same-month UUIDv7 lookups keep the partition-pruned single query" do
      row = RunsFixtures.test_case_run_fixture()

      expect(ClickHouseRepo, :one, fn query ->
        assert Enum.any?(query.wheres, &(inspect(&1.expr) =~ "toYYYYMM"))
        Mimic.call_original(ClickHouseRepo, :one, [query])
      end)

      assert {:ok, %{id: id}} = Tests.get_test_case_run_by_id(row.id, project_id: row.project_id)
      assert id == row.id
    end

    test "a stable UUIDv7 from another month falls back without losing the project scope" do
      timestamp = NaiveDateTime.add(NaiveDateTime.utc_now(), -40, :day)
      id = Tuist.UUIDv7.deterministic(timestamp, Ecto.UUID.generate())
      row = RunsFixtures.test_case_run_fixture(id: id)
      assert {:error, :not_found} = Tests.get_test_case_run_by_id(id, project_id: row.project_id + 1)

      expect(ClickHouseRepo, :one, fn query ->
        assert Enum.any?(query.wheres, &(inspect(&1.expr) =~ "toYYYYMM"))
        assert is_nil(Mimic.call_original(ClickHouseRepo, :one, [query]))
        nil
      end)

      expect(ClickHouseRepo, :one, fn query ->
        refute Enum.any?(query.wheres, &(inspect(&1.expr) =~ "toYYYYMM"))
        assert Enum.any?(query.wheres, &(inspect(&1.expr) =~ "project_id"))
        Mimic.call_original(ClickHouseRepo, :one, [query])
      end)

      assert {:ok, %{id: ^id}} = Tests.get_test_case_run_by_id(id, project_id: row.project_id)
    end

    test "historical UUIDv8 facts retain their unpruned lookup" do
      <<prefix::binary-size(14), _::binary-size(1), rest::binary>> = Ecto.UUID.generate()
      row = RunsFixtures.test_case_run_fixture(id: prefix <> "8" <> rest)

      expect(ClickHouseRepo, :one, fn query ->
        refute Enum.any?(query.wheres, &(inspect(&1.expr) =~ "toYYYYMM"))
        Mimic.call_original(ClickHouseRepo, :one, [query])
      end)

      assert {:ok, %{id: id}} = Tests.get_test_case_run_by_id(row.id, project_id: row.project_id)
      assert id == row.id
    end

    test "returns error when test case run does not exist" do
      expect(ClickHouseRepo, :one, 2, fn query ->
        Mimic.call_original(ClickHouseRepo, :one, [query])
      end)

      # When
      result = Tests.get_test_case_run_by_id(UUIDv7.generate())

      # Then
      assert result == {:error, :not_found}
    end

    test "preloads failures when requested" do
      # Given
      test_case_run = RunsFixtures.test_case_run_fixture()

      failure =
        RunsFixtures.test_case_failure_fixture(
          test_case_run_id: test_case_run.id,
          message: "Expected true, got false",
          path: "Tests/MyTests.swift",
          line_number: 42,
          issue_type: "assertion_failure"
        )

      # When
      {:ok, run} = Tests.get_test_case_run_by_id(test_case_run.id, preload: [:failures])

      # Then
      assert length(run.failures) == 1
      assert hd(run.failures).id == failure.id
      assert hd(run.failures).message == "Expected true, got false"
    end

    test "preloads repetitions when requested" do
      # Given
      test_case_run = RunsFixtures.test_case_run_fixture()

      repetition =
        RunsFixtures.test_case_run_repetition_fixture(
          test_case_run_id: test_case_run.id,
          repetition_number: 1,
          name: "testExample",
          status: "success",
          duration: 100
        )

      # When
      {:ok, run} = Tests.get_test_case_run_by_id(test_case_run.id, preload: [:repetitions])

      # Then
      assert length(run.repetitions) == 1
      assert hd(run.repetitions).id == repetition.id
      assert hd(run.repetitions).repetition_number == 1
    end

    test "preloads both failures and repetitions when requested" do
      # Given
      test_case_run = RunsFixtures.test_case_run_fixture()
      RunsFixtures.test_case_failure_fixture(test_case_run_id: test_case_run.id)
      RunsFixtures.test_case_run_repetition_fixture(test_case_run_id: test_case_run.id)

      # When
      {:ok, run} = Tests.get_test_case_run_by_id(test_case_run.id, preload: [:failures, :repetitions])

      # Then
      assert length(run.failures) == 1
      assert length(run.repetitions) == 1
    end

    test "preloads crash report with attachment when requested" do
      # Given
      test_case_run = RunsFixtures.test_case_run_fixture()

      attachment =
        RunsFixtures.test_case_run_attachment_fixture(
          test_case_run_id: test_case_run.id,
          file_name: "crash-report.ips"
        )

      crash_report =
        RunsFixtures.crash_report_fixture(
          test_case_run_id: test_case_run.id,
          test_case_run_attachment_id: attachment.id,
          exception_type: "EXC_CRASH",
          signal: "SIGABRT"
        )

      # When
      {:ok, run} =
        Tests.get_test_case_run_by_id(test_case_run.id,
          preload: [crash_report: :test_case_run_attachment]
        )

      # Then
      assert run.crash_report.id == crash_report.id
      assert run.crash_report.exception_type == "EXC_CRASH"
      assert run.crash_report.signal == "SIGABRT"
      assert run.crash_report.test_case_run_attachment.id == attachment.id
      assert run.crash_report.test_case_run_attachment.file_name == "crash-report.ips"
    end

    test "returns nil crash report when none exists and preload requested" do
      # Given
      test_case_run = RunsFixtures.test_case_run_fixture()

      # When
      {:ok, run} =
        Tests.get_test_case_run_by_id(test_case_run.id,
          preload: [crash_report: :test_case_run_attachment]
        )

      # Then
      assert run.crash_report == nil
    end

    test "preloads arguments with nested associations when requested" do
      # Given
      {:ok, test_run} =
        RunsFixtures.test_fixture(
          test_modules: [
            %{
              name: "MyTests",
              status: "failure",
              duration: 1000,
              test_cases: [
                %{
                  name: "parameterized test",
                  test_suite_name: "MySuite",
                  status: "failure",
                  duration: 500,
                  arguments: [
                    %{
                      name: ".variant1",
                      status: "failure",
                      duration: 200,
                      failures: [
                        %{message: "Failed", path: "Test.swift", line_number: 10, issue_type: "assertion_failure"}
                      ],
                      repetitions: [
                        %{repetition_number: 1, name: "First Run", status: "success", duration: 100},
                        %{repetition_number: 2, name: "Retry 1", status: "failure", duration: 100}
                      ]
                    },
                    %{
                      name: ".variant2",
                      status: "success",
                      duration: 300
                    }
                  ]
                }
              ]
            }
          ]
        )

      [test_case_run] = test_run.test_case_runs

      # When
      {:ok, run} =
        Tests.get_test_case_run_by_id(test_case_run.id,
          preload: [arguments: [:failures, :repetitions, :attachments]]
        )

      # Then
      assert length(run.arguments) == 2
      arg1 = Enum.find(run.arguments, &(&1.name == ".variant1"))
      arg2 = Enum.find(run.arguments, &(&1.name == ".variant2"))

      assert arg1.status == "failure"
      assert length(arg1.failures) == 1
      assert hd(arg1.failures).message == "Failed"
      assert length(arg1.repetitions) == 2

      assert arg2.status == "success"
      assert arg2.failures == []
      assert arg2.repetitions == []
    end

    test "argument failures are not correlated with repetitions by index" do
      # This test verifies that when an argument has repetitions [success, failure, success],
      # the single failure record is at index 0 in the failures list, NOT at index 1
      # (which is where the failed repetition sits). Templates must not use rep_index
      # to look up failures.

      # Given
      {:ok, test_run} =
        RunsFixtures.test_fixture(
          test_modules: [
            %{
              name: "MyTests",
              status: "failure",
              duration: 1000,
              test_cases: [
                %{
                  name: "parameterized test",
                  test_suite_name: "MySuite",
                  status: "failure",
                  duration: 500,
                  arguments: [
                    %{
                      name: ".variant1",
                      status: "failure",
                      duration: 300,
                      failures: [
                        %{
                          message: "Expected true",
                          path: "Test.swift",
                          line_number: 42,
                          issue_type: "assertion_failure"
                        }
                      ],
                      repetitions: [
                        %{repetition_number: 1, name: "Run 1", status: "success", duration: 100},
                        %{repetition_number: 2, name: "Run 2", status: "failure", duration: 100},
                        %{repetition_number: 3, name: "Run 3", status: "success", duration: 100}
                      ]
                    }
                  ]
                }
              ]
            }
          ]
        )

      [test_case_run] = test_run.test_case_runs

      # When
      {:ok, run} =
        Tests.get_test_case_run_by_id(test_case_run.id,
          preload: [arguments: [:failures, :repetitions, :attachments]]
        )

      # Then
      arg = Enum.find(run.arguments, &(&1.name == ".variant1"))
      sorted_reps = Enum.sort_by(arg.repetitions, & &1.repetition_number)

      assert length(sorted_reps) == 3
      assert length(arg.failures) == 1

      # The failed repetition is at index 1 (rep_index=1 in 0-based enumeration)
      failed_rep = Enum.at(sorted_reps, 1)
      assert failed_rep.status == "failure"

      # But the failure is at index 0 in arg.failures, NOT at index 1.
      # Using Enum.at(arg.failures, rep_index) would return nil for the failed rep.
      assert Enum.at(arg.failures, 1) == nil
      assert Enum.at(arg.failures, 0)
      assert Enum.at(arg.failures, 0).message == "Expected true"
    end

    test "does not preload associations when not requested" do
      # Given
      test_case_run = RunsFixtures.test_case_run_fixture()
      RunsFixtures.test_case_failure_fixture(test_case_run_id: test_case_run.id)

      # When
      {:ok, run} = Tests.get_test_case_run_by_id(test_case_run.id)

      # Then
      assert %NotLoaded{} = run.failures
    end
  end

  describe "get_test/1" do
    test "returns test when it exists" do
      # Given
      {:ok, test} = RunsFixtures.test_fixture()
      test_id = test.id

      # When
      result = Tests.get_test(test_id)

      # Then
      assert {:ok, found_test} = result
      assert found_test.id == test_id
    end

    test "returns error when test does not exist" do
      # Given
      non_existent_test_id = UUIDv7.generate()

      # When
      result = Tests.get_test(non_existent_test_id)

      # Then
      assert result == {:error, :not_found}
    end

    test "returns error when id is not a valid UUID" do
      # Given
      invalid_id = "6989eac446aa801e3f38a6e7"

      # When
      result = Tests.get_test(invalid_id)

      # Then
      assert result == {:error, :not_found}
    end

    test "preloads run_destinations when requested" do
      # Given
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account

      {:ok, test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 1500,
          status: "success",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: false,
          run_destinations: [
            %{name: "iPhone 17", platform: "ios_simulator", os_version: "26.4"}
          ]
        })

      # When
      {:ok, loaded} = Tests.get_test(test.id, preload: [:run_destinations])

      # Then
      assert [%TestRunDestination{name: "iPhone 17"}] = loaded.run_destinations
    end

    test "returns an empty run_destinations list when none were recorded" do
      # Given
      {:ok, test} = RunsFixtures.test_fixture()

      # When
      {:ok, loaded} = Tests.get_test(test.id, preload: [:run_destinations])

      # Then
      assert loaded.run_destinations == []
    end
  end

  describe "get_latest_test_by_build_run_id/2" do
    test "returns test when it exists for build" do
      # Given
      {:ok, build} = RunsFixtures.build_fixture()

      {:ok, test} =
        RunsFixtures.test_fixture(
          build_run_id: build.id,
          ran_at: ~N[2024-03-04 01:00:00]
        )

      # When
      result = Tests.get_latest_test_by_build_run_id(build.id, test.project_id)

      # Then
      assert {:ok, found_test} = result
      assert found_test.id == test.id
      assert found_test.build_run_id == build.id
    end

    test "returns the latest test when multiple tests exist for build" do
      # Given
      {:ok, build} = RunsFixtures.build_fixture()

      {:ok, _older_test} =
        RunsFixtures.test_fixture(
          build_run_id: build.id,
          ran_at: ~N[2024-03-04 01:00:00]
        )

      {:ok, latest_test} =
        RunsFixtures.test_fixture(
          build_run_id: build.id,
          ran_at: ~N[2024-03-04 02:00:00]
        )

      # When
      result = Tests.get_latest_test_by_build_run_id(build.id, latest_test.project_id)

      # Then
      assert {:ok, found_test} = result
      assert found_test.id == latest_test.id
    end

    test "returns error when no test exists for build" do
      # Given
      {:ok, build} = RunsFixtures.build_fixture()

      # When
      result = Tests.get_latest_test_by_build_run_id(build.id, build.project_id)

      # Then
      assert result == {:error, :not_found}
    end
  end

  describe "get_latest_test_by_gradle_build_id/2" do
    test "returns test when it exists for gradle build" do
      # Given
      gradle_build_id = UUIDv7.generate()

      {:ok, test} =
        RunsFixtures.test_fixture(
          gradle_build_id: gradle_build_id,
          build_system: "gradle",
          ran_at: ~N[2024-03-04 01:00:00]
        )

      # When
      result = Tests.get_latest_test_by_gradle_build_id(gradle_build_id, test.project_id)

      # Then
      assert {:ok, found_test} = result
      assert found_test.id == test.id
      assert found_test.gradle_build_id == gradle_build_id
    end

    test "returns the latest test when multiple tests exist for gradle build" do
      # Given
      gradle_build_id = UUIDv7.generate()

      {:ok, _older_test} =
        RunsFixtures.test_fixture(
          gradle_build_id: gradle_build_id,
          build_system: "gradle",
          ran_at: ~N[2024-03-04 01:00:00]
        )

      {:ok, latest_test} =
        RunsFixtures.test_fixture(
          gradle_build_id: gradle_build_id,
          build_system: "gradle",
          ran_at: ~N[2024-03-04 02:00:00]
        )

      # When
      result = Tests.get_latest_test_by_gradle_build_id(gradle_build_id, latest_test.project_id)

      # Then
      assert {:ok, found_test} = result
      assert found_test.id == latest_test.id
    end

    test "returns error when no test exists for gradle build" do
      # When
      result = Tests.get_latest_test_by_gradle_build_id(UUIDv7.generate(), -1)

      # Then
      assert result == {:error, :not_found}
    end
  end

  describe "list_test_runs/1" do
    test "lists test runs with pagination" do
      # Given
      project = ProjectsFixtures.project_fixture()
      project_two = ProjectsFixtures.project_fixture()

      {:ok, test_one} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          duration: 1000,
          ran_at: ~N[2024-03-04 01:00:00]
        )

      RunsFixtures.test_fixture(project_id: project_two.id)

      {:ok, test_two} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          duration: 2000,
          ran_at: ~N[2024-03-04 02:00:00]
        )

      # When
      {got_tests_first_page, got_meta_first_page} =
        Tests.list_test_runs(%{
          page_size: 1,
          filters: [%{field: :project_id, op: :==, value: project.id}],
          order_by: [:ran_at],
          order_directions: [:desc]
        })

      {got_tests_second_page, _meta} =
        Tests.list_test_runs(Flop.to_next_page(got_meta_first_page.flop))

      # Then
      assert length(got_tests_first_page) == 1
      assert length(got_tests_second_page) == 1
      assert hd(got_tests_first_page).id == test_two.id
      assert hd(got_tests_second_page).id == test_one.id
    end

    test "filters by status" do
      # Given
      project = ProjectsFixtures.project_fixture()

      {:ok, _success_test} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          status: "success"
        )

      {:ok, failure_test} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          status: "failure"
        )

      # When
      {tests, _meta} =
        Tests.list_test_runs(%{
          filters: [
            %{field: :project_id, op: :==, value: project.id},
            %{field: :status, op: :==, value: "failure"}
          ]
        })

      # Then
      assert length(tests) == 1
      assert hd(tests).id == failure_test.id
    end

    test "filters by git branch not containing a substring" do
      project = ProjectsFixtures.project_fixture()

      {:ok, queue_test} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          git_branch: "feature/GH-READONLY-QUEUE/main"
        )

      {:ok, non_queue_test} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          git_branch: "feature/main"
        )

      {tests, _meta} =
        Tests.list_test_runs(%{
          filters: [
            %{field: :project_id, op: :==, value: project.id},
            %{field: :git_branch, op: :not_ilike, value: "gh-readonly-queue"}
          ]
        })

      assert length(tests) == 1
      assert hd(tests).id == non_queue_test.id
      refute Enum.any?(tests, &(&1.id == queue_test.id))
    end

    test "returns empty list when no tests exist for project" do
      # Given
      project = ProjectsFixtures.project_fixture()

      # When
      {tests, meta} =
        Tests.list_test_runs(%{
          filters: [%{field: :project_id, op: :==, value: project.id}]
        })

      # Then
      assert tests == []
      assert meta.total_count == 0
    end
  end

  describe "list_sharded_test_runs/1" do
    test "lists only sharded test runs" do
      project = ProjectsFixtures.project_fixture()
      plan = ShardsFixtures.shard_plan_fixture(project_id: project.id)

      {:ok, _non_sharded} =
        RunsFixtures.test_fixture(project_id: project.id)

      {:ok, sharded} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          shard_plan_id: plan.id,
          shard_index: 0
        )

      {tests, _meta} =
        Tests.list_sharded_test_runs(%{
          filters: [
            %{field: :project_id, op: :==, value: project.id}
          ]
        })

      assert length(tests) == 1
      assert hd(tests).id == sharded.id
    end

    test "filters sharded test runs by status" do
      project = ProjectsFixtures.project_fixture()
      plan1 = ShardsFixtures.shard_plan_fixture(project_id: project.id)
      plan2 = ShardsFixtures.shard_plan_fixture(project_id: project.id)

      {:ok, _success} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          shard_plan_id: plan1.id,
          shard_index: 0,
          status: "success"
        )

      {:ok, in_progress} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          shard_plan_id: plan2.id,
          shard_index: 0,
          status: "in_progress"
        )

      {tests, _meta} =
        Tests.list_sharded_test_runs(%{
          filters: [
            %{field: :project_id, op: :==, value: project.id},
            %{field: :status, op: :==, value: "in_progress"}
          ]
        })

      assert Enum.any?(tests, fn t -> t.id == in_progress.id end)
      refute Enum.any?(tests, fn t -> t.status == "success" end)
    end

    test "searches sharded test runs by scheme" do
      project = ProjectsFixtures.project_fixture()
      plan1 = ShardsFixtures.shard_plan_fixture(project_id: project.id)
      plan2 = ShardsFixtures.shard_plan_fixture(project_id: project.id)

      {:ok, app_test} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          shard_plan_id: plan1.id,
          shard_index: 0,
          scheme: "AppScheme"
        )

      {:ok, _other} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          shard_plan_id: plan2.id,
          shard_index: 0,
          scheme: "OtherScheme"
        )

      {tests, _meta} =
        Tests.list_sharded_test_runs(%{
          filters: [
            %{field: :project_id, op: :==, value: project.id},
            %{field: :scheme, op: :ilike_and, value: "App"}
          ]
        })

      assert length(tests) == 1
      assert hd(tests).id == app_test.id
    end
  end

  describe "list_test_case_runs/1" do
    test "the actor filter bounds both historical membership sets by project" do
      project = ProjectsFixtures.project_fixture()

      queries =
        capture_clickhouse_queries(fn ->
          Tests.list_test_case_runs(%{
            filters: [
              %{field: :project_id, op: :==, value: project.id},
              %{field: :verified_user, op: :==, value: 123}
            ]
          })
        end)

      # The outer project predicate alone gives correct rows but builds global sets.
      for table <- ["test_runs", "shard_test_reports"] do
        assert Enum.any?(queries, &Regex.match?(~r/FROM "#{table}"[^)]*WHERE[^)]*"project_id" =/, &1))
      end
    end

    test "lists test case runs with pagination" do
      # Given
      {:ok, test} =
        RunsFixtures.test_fixture(
          test_modules: [
            %{
              name: "TestModule",
              status: "success",
              duration: 1000,
              test_cases: [
                %{name: "testCase1", status: "success", duration: 100},
                %{name: "testCase2", status: "failure", duration: 200},
                %{name: "testCase3", status: "success", duration: 300}
              ]
            }
          ]
        )

      # When
      {test_cases_first_page, meta_first_page} =
        Tests.list_test_case_runs(%{
          page_size: 2,
          filters: [%{field: :test_run_id, op: :==, value: test.id}],
          order_by: [:name],
          order_directions: [:asc]
        })

      {test_cases_second_page, _meta} =
        Tests.list_test_case_runs(Flop.to_next_page(meta_first_page.flop))

      # Then
      assert length(test_cases_first_page) == 2
      assert length(test_cases_second_page) == 1
      assert meta_first_page.total_count == 3
    end

    test "filters by status" do
      # Given
      {:ok, test} =
        RunsFixtures.test_fixture(
          test_modules: [
            %{
              name: "TestModule",
              status: "success",
              duration: 1000,
              test_cases: [
                %{name: "successTest", status: "success", duration: 100},
                %{name: "failureTest", status: "failure", duration: 200},
                %{name: "skippedTest", status: "skipped", duration: 0}
              ]
            }
          ]
        )

      # When
      {test_cases, _meta} =
        Tests.list_test_case_runs(%{
          filters: [
            %{field: :test_run_id, op: :==, value: test.id},
            %{field: :status, op: :==, value: "failure"}
          ]
        })

      # Then
      assert length(test_cases) == 1
      assert hd(test_cases).name == "failureTest"
    end

    test "returns empty list when no test cases exist for test run" do
      # Given
      {:ok, test} =
        RunsFixtures.test_fixture(
          test_modules: [
            %{
              name: "EmptyModule",
              status: "success",
              duration: 0,
              test_cases: []
            }
          ]
        )

      # When
      {test_cases, meta} =
        Tests.list_test_case_runs(%{
          filters: [%{field: :test_run_id, op: :==, value: test.id}]
        })

      # Then
      assert test_cases == []
      assert meta.total_count == 0
    end

    test "lists test case runs scoped to a project across multiple test runs" do
      # Given
      project = ProjectsFixtures.project_fixture()

      {:ok, _first_test} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          test_modules: [
            %{
              name: "ModuleA",
              status: "success",
              duration: 1000,
              test_cases: [
                %{name: "testAlpha", status: "success", duration: 100},
                %{name: "testBeta", status: "failure", duration: 200}
              ]
            }
          ]
        )

      {:ok, _second_test} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          test_modules: [
            %{
              name: "ModuleB",
              status: "success",
              duration: 500,
              test_cases: [
                %{name: "testGamma", status: "success", duration: 50}
              ]
            }
          ]
        )

      # Different project — must not show up.
      {:ok, _other_project_test} =
        RunsFixtures.test_fixture(
          test_modules: [
            %{
              name: "ModuleC",
              status: "success",
              duration: 100,
              test_cases: [
                %{name: "testDelta", status: "success", duration: 25}
              ]
            }
          ]
        )

      # When
      {runs, meta} =
        Tests.list_test_case_runs(%{
          filters: [%{field: :project_id, op: :==, value: project.id}],
          order_by: [:ran_at],
          order_directions: [:desc]
        })

      # Then
      assert meta.total_count == 3
      names = runs |> Enum.map(& &1.name) |> Enum.sort()
      assert names == ["testAlpha", "testBeta", "testGamma"]
    end

    test "pages project test case runs by their latest version when older versions match the filters" do
      # Given
      project = ProjectsFixtures.project_fixture()
      no_longer_flaky_id = UUIDv7.generate()
      no_longer_flaky_test_case_id = UUIDv7.generate()

      for {is_flaky, inserted_at} <- [{true, ~N[2026-07-21 10:00:00.000000]}, {false, ~N[2026-07-21 11:00:00.000000]}] do
        RunsFixtures.test_case_run_fixture(
          id: no_longer_flaky_id,
          test_case_id: no_longer_flaky_test_case_id,
          project_id: project.id,
          name: "testNoLongerFlaky",
          is_flaky: is_flaky,
          ran_at: ~N[2026-07-21 09:03:00.000000],
          inserted_at: inserted_at
        )
      end

      RunsFixtures.test_case_run_fixture(
        project_id: project.id,
        name: "testFlaky",
        is_flaky: true,
        ran_at: ~N[2026-07-21 09:02:00.123456],
        inserted_at: ~N[2026-07-21 09:04:00.000000]
      )

      older =
        RunsFixtures.test_case_run_fixture(
          project_id: project.id,
          name: "testOlderFlaky",
          is_flaky: true,
          ran_at: ~N[2026-07-21 09:01:00.000000],
          inserted_at: ~N[2026-07-21 09:05:00.000000]
        )

      IngestRepo.insert_all(TestCaseRun, [%{older | inserted_at: ~N[2026-07-21 09:06:00.000000]}])

      params = %{
        filters: [
          %{field: :project_id, op: :==, value: project.id},
          %{field: :is_flaky, op: :==, value: true}
        ],
        order_by: [:ran_at, :id],
        order_directions: [:desc, :asc],
        page: 1,
        page_size: 1
      }

      assert {[%{name: "testFlaky"}], _} = Tests.list_test_case_runs(params)

      mcp = %{params | order_by: [:inserted_at], order_directions: [:desc]}

      assert {[%{name: "testOlderFlaky", inserted_at: ~N[2026-07-21 09:06:00.000000]}], _} =
               Tests.list_test_case_runs(mcp)

      assert {[%{name: "testFlaky"}], _} = Tests.list_test_case_runs(%{mcp | page: 2})
      assert {[], _} = Tests.list_test_case_runs(%{mcp | page: 3})
    end

    test "hydrates the replacement version selected by the test-run materialized view" do
      project = ProjectsFixtures.project_fixture()
      inserted_at = ~N[2026-07-21 10:00:00.000000]

      attrs = [
        id: UUIDv7.generate(),
        test_run_id: UUIDv7.generate(),
        test_module_run_id: UUIDv7.generate(),
        test_case_id: UUIDv7.generate(),
        project_id: project.id,
        ran_at: ~N[2026-07-21 09:00:00.000000]
      ]

      RunsFixtures.test_case_run_fixture(
        Keyword.merge(attrs, status: 0, inserted_at: NaiveDateTime.add(inserted_at, -60))
      )

      latest =
        RunsFixtures.test_case_run_fixture(Keyword.merge(attrs, status: 1, inserted_at: inserted_at))

      {[run], _meta} =
        Tests.list_test_case_runs(%{
          filters: [%{field: :test_run_id, op: :==, value: latest.test_run_id}]
        })

      assert run.status == "failure"
      assert run.inserted_at == inserted_at
    end

    test "retries without the version filter when a materialized-view version is not visible in the main table" do
      inserted_at = ~N[2026-07-21 10:00:00.000000]

      main_row =
        RunsFixtures.test_case_run_fixture(
          status: 0,
          ran_at: ~N[2026-07-21 09:00:00.000000],
          inserted_at: inserted_at
        )

      latest_main_row =
        RunsFixtures.test_case_run_fixture(
          id: main_row.id,
          test_run_id: main_row.test_run_id,
          test_module_run_id: main_row.test_module_run_id,
          test_case_id: main_row.test_case_id,
          project_id: main_row.project_id,
          status: 0,
          ran_at: main_row.ran_at,
          inserted_at: NaiveDateTime.add(inserted_at, 30)
        )

      other_row =
        RunsFixtures.test_case_run_fixture(
          test_run_id: main_row.test_run_id,
          ran_at: main_row.ran_at,
          inserted_at: inserted_at
        )

      IngestRepo.insert_all(TestCaseRunByTestRun, [
        %{
          id: main_row.id,
          test_run_id: main_row.test_run_id,
          status: 1,
          is_flaky: false,
          is_new: false,
          duration: main_row.duration,
          inserted_at: NaiveDateTime.add(inserted_at, 60),
          ran_at: main_row.ran_at,
          name: main_row.name,
          project_id: main_row.project_id,
          test_case_id: main_row.test_case_id
        }
      ])

      {runs, _meta} =
        Tests.list_test_case_runs(%{
          filters: [%{field: :test_run_id, op: :==, value: main_row.test_run_id}]
        })

      run = Enum.find(runs, &(&1.id == main_row.id))
      other_run = Enum.find(runs, &(&1.id == other_row.id))

      assert run.status == "success"
      assert run.inserted_at == latest_main_row.inserted_at
      assert other_run.inserted_at == inserted_at
    end
  end

  describe "get_test_run_failures_count/1" do
    test "returns count of failed test case runs" do
      # Given
      {:ok, test} =
        RunsFixtures.test_fixture(
          test_modules: [
            %{
              name: "TestModule",
              status: "failure",
              duration: 1000,
              test_cases: [
                %{
                  name: "testWithFailure",
                  status: "failure",
                  duration: 200,
                  failures: [
                    %{
                      message: "Assertion failed",
                      path: "/path/to/test.swift",
                      line_number: 42,
                      issue_type: "assertion"
                    },
                    %{
                      message: "Another failure",
                      path: "/path/to/test.swift",
                      line_number: 50,
                      issue_type: "assertion"
                    }
                  ]
                },
                %{
                  name: "testWithSingleFailure",
                  status: "failure",
                  duration: 100,
                  failures: [
                    %{
                      message: "Test failed",
                      path: "/path/to/test.swift",
                      line_number: 30,
                      issue_type: "error"
                    }
                  ]
                }
              ]
            }
          ]
        )

      # When
      count = Tests.get_test_run_failures_count(test.id)

      # Then — counts failed test case runs, not individual failure records
      assert count == 2
    end

    test "returns 0 when no failures exist for test run" do
      # Given
      {:ok, test} =
        RunsFixtures.test_fixture(
          test_modules: [
            %{
              name: "TestModule",
              status: "success",
              duration: 1000,
              test_cases: [
                %{name: "successTest", status: "success", duration: 100}
              ]
            }
          ]
        )

      # When
      count = Tests.get_test_run_failures_count(test.id)

      # Then
      assert count == 0
    end

    test "does not count retried test cases that ultimately passed" do
      # Given
      {:ok, test} =
        RunsFixtures.test_fixture(
          test_modules: [
            %{
              name: "TestModule",
              status: "success",
              duration: 1000,
              test_cases: [
                %{
                  name: "testFlaky",
                  status: "success",
                  duration: 300,
                  failures: [
                    %{
                      message: "Flaky failure",
                      path: "/path/to/test.swift",
                      line_number: 10,
                      issue_type: "assertion"
                    }
                  ],
                  repetitions: [
                    %{repetition_number: 1, name: "Run 1", status: "failure", duration: 100},
                    %{repetition_number: 2, name: "Retry 1", status: "success", duration: 200}
                  ]
                }
              ]
            }
          ]
        )

      # When
      count = Tests.get_test_run_failures_count(test.id)

      # Then — test case run status is "success", so not counted
      assert count == 0
    end
  end

  describe "list_test_case_runs/2 with failure filter and preloads" do
    test "lists failed test case runs with preloaded failures and crash reports" do
      # Given
      {:ok, test} =
        RunsFixtures.test_fixture(
          test_modules: [
            %{
              name: "TestModule",
              status: "failure",
              duration: 1000,
              test_cases: [
                %{
                  name: "testCase1",
                  status: "failure",
                  duration: 200,
                  failures: [
                    %{
                      message: "Failure 1",
                      path: "/path/to/test.swift",
                      line_number: 10,
                      issue_type: "assertion"
                    }
                  ]
                },
                %{
                  name: "testCase2",
                  status: "failure",
                  duration: 300,
                  failures: [
                    %{
                      message: "Failure 2",
                      path: "/path/to/test.swift",
                      line_number: 20,
                      issue_type: "error"
                    },
                    %{
                      message: "Failure 3",
                      path: "/path/to/test.swift",
                      line_number: 30,
                      issue_type: "assertion"
                    }
                  ]
                }
              ]
            }
          ]
        )

      # When
      {failed_runs, meta} =
        Tests.list_test_case_runs(
          %{filters: [%{field: :test_run_id, op: :==, value: test.id}, %{field: :status, op: :==, value: "failure"}]},
          preload: [:failures, crash_report: :test_case_run_attachment]
        )

      # Then
      assert length(failed_runs) == 2
      assert meta.total_count == 2

      run1 = Enum.find(failed_runs, &(&1.name == "testCase1"))
      run2 = Enum.find(failed_runs, &(&1.name == "testCase2"))

      assert length(run1.failures) == 1
      assert length(run2.failures) == 2
    end

    test "preloads crash reports with attachments for failed runs" do
      # Given
      {:ok, test} =
        RunsFixtures.test_fixture(
          test_modules: [
            %{
              name: "TestModule",
              status: "failure",
              duration: 1000,
              test_cases: [
                %{
                  name: "testCrash",
                  status: "failure",
                  duration: 200,
                  failures: [
                    %{
                      message: "Crash",
                      path: "/path/to/test.swift",
                      line_number: 10,
                      issue_type: "assertion"
                    }
                  ]
                }
              ]
            }
          ]
        )

      {runs, _meta} =
        Tests.list_test_case_runs(%{
          filters: [%{field: :test_run_id, op: :==, value: test.id}]
        })

      run = hd(runs)

      attachment =
        RunsFixtures.test_case_run_attachment_fixture(
          test_case_run_id: run.id,
          file_name: "crash-report.ips"
        )

      crash_report =
        RunsFixtures.crash_report_fixture(
          test_case_run_id: run.id,
          test_case_run_attachment_id: attachment.id,
          exception_type: "EXC_CRASH",
          signal: "SIGABRT"
        )

      # When
      {failed_runs, _meta} =
        Tests.list_test_case_runs(
          %{
            filters: [
              %{field: :test_run_id, op: :==, value: test.id},
              %{field: :status, op: :==, value: "failure"}
            ]
          },
          preload: [:failures, crash_report: :test_case_run_attachment]
        )

      # Then
      assert length(failed_runs) == 1
      failed_run = hd(failed_runs)
      assert failed_run.crash_report.id == crash_report.id
      assert failed_run.crash_report.exception_type == "EXC_CRASH"
      assert failed_run.crash_report.test_case_run_attachment.id == attachment.id
      assert failed_run.crash_report.test_case_run_attachment.file_name == "crash-report.ips"
    end

    test "returns empty list when no failures exist for test run" do
      # Given
      {:ok, test} =
        RunsFixtures.test_fixture(
          test_modules: [
            %{
              name: "TestModule",
              status: "success",
              duration: 1000,
              test_cases: [
                %{name: "successTest", status: "success", duration: 100}
              ]
            }
          ]
        )

      # When
      {failed_runs, meta} =
        Tests.list_test_case_runs(
          %{filters: [%{field: :test_run_id, op: :==, value: test.id}, %{field: :status, op: :==, value: "failure"}]},
          preload: [:failures, crash_report: :test_case_run_attachment]
        )

      # Then
      assert failed_runs == []
      assert meta.total_count == 0
    end
  end

  describe "list_test_suite_runs/1" do
    test "lists test suite runs with pagination" do
      # Given
      {:ok, test} =
        RunsFixtures.test_fixture(
          test_modules: [
            %{
              name: "TestModule",
              status: "success",
              duration: 1000,
              test_suites: [
                %{name: "Suite1", status: "success", duration: 300},
                %{name: "Suite2", status: "failure", duration: 400},
                %{name: "Suite3", status: "success", duration: 300}
              ],
              test_cases: []
            }
          ]
        )

      # When
      {suites_page1, meta_page1} =
        Tests.list_test_suite_runs(%{
          page_size: 2,
          filters: [%{field: :test_run_id, op: :==, value: test.id}],
          order_by: [:name],
          order_directions: [:asc]
        })

      {suites_page2, _meta} =
        Tests.list_test_suite_runs(Flop.to_next_page(meta_page1.flop))

      # Then
      assert length(suites_page1) == 2
      assert length(suites_page2) == 1
      assert meta_page1.total_count == 3
    end

    test "filters by status" do
      # Given
      {:ok, test} =
        RunsFixtures.test_fixture(
          test_modules: [
            %{
              name: "TestModule",
              status: "success",
              duration: 1000,
              test_suites: [
                %{name: "SuccessSuite", status: "success", duration: 200},
                %{name: "FailureSuite", status: "failure", duration: 300}
              ],
              test_cases: []
            }
          ]
        )

      # When
      {suites, _meta} =
        Tests.list_test_suite_runs(%{
          filters: [
            %{field: :test_run_id, op: :==, value: test.id},
            %{field: :status, op: :==, value: "failure"}
          ]
        })

      # Then
      assert length(suites) == 1
      assert hd(suites).name == "FailureSuite"
      assert hd(suites).status == "failure"
    end

    test "returns empty list when no test suites exist for test run" do
      # Given
      {:ok, test} =
        RunsFixtures.test_fixture(
          test_modules: [
            %{
              name: "TestModule",
              status: "success",
              duration: 1000,
              test_cases: []
            }
          ]
        )

      # When
      {suites, meta} =
        Tests.list_test_suite_runs(%{
          filters: [%{field: :test_run_id, op: :==, value: test.id}]
        })

      # Then
      assert suites == []
      assert meta.total_count == 0
    end
  end

  describe "create_test/1" do
    test "sets the version a created run is kept by instead of leaving it to the server" do
      # `inserted_at` is the version test_runs keeps the latest row by. Left to
      # the column default, each ClickHouse server stamps its own clock, so two
      # servers holding the same writes can keep different versions of a run.

      # When
      {:ok, test_run} = RunsFixtures.test_fixture()

      # Then
      assert %NaiveDateTime{} = test_run.inserted_at

      %{rows: [[stored]]} =
        IngestRepo.query!("SELECT inserted_at FROM test_runs FINAL WHERE id = {id:UUID}", %{"id" => test_run.id})

      assert NaiveDateTime.compare(stored, test_run.inserted_at) == :eq
    end

    test "persists test case runs and their arguments without relying on the asynchronous batch" do
      # Given
      # The client uploads attachments and crash reports as soon as it gets these
      # IDs back, and those endpoints authorize the upload by looking the run up.
      # Dropping the asynchronous batch stands in for the buffer not having been
      # flushed yet: the runs and arguments must be readable regardless.
      stub(Tuist.Tasks, :run_async, fn _fun -> {:ok, self()} end)

      # When
      {:ok, test_run} =
        RunsFixtures.test_fixture(
          test_modules: [
            %{
              name: "MyTests",
              status: "success",
              duration: 1000,
              test_cases: [
                %{
                  name: "parameterized test",
                  test_suite_name: "MySuite",
                  status: "success",
                  duration: 500,
                  arguments: [%{name: ".variant1", status: "success", duration: 200}]
                }
              ]
            }
          ]
        )

      [test_case_run] = test_run.test_case_runs

      # Then
      assert {:ok, run} =
               Tests.get_test_case_run_by_id(test_case_run.id,
                 project_id: test_run.project_id,
                 preload: [:arguments]
               )

      assert [%{name: ".variant1"}] = run.arguments
    end

    test "creates a test with basic attributes" do
      # Given
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account

      test_attrs = %{
        id: UUIDv7.generate(),
        project_id: project.id,
        account_id: account.id,
        duration: 1500,
        status: "success",
        model_identifier: "Mac15,6",
        macos_version: "14.0",
        xcode_version: "15.0",
        git_branch: "main",
        git_commit_sha: "abc123def456",
        ran_at: NaiveDateTime.utc_now(),
        is_ci: true
      }

      # When
      {:ok, test} = Tests.create_test(test_attrs)

      # Then
      assert test.id == test_attrs.id
      assert test.project_id == project.id
      assert test.account_id == account.id
      assert test.duration == 1500
      assert test.status == "success"
      assert test.model_identifier == "Mac15,6"
      assert test.macos_version == "14.0"
      assert test.xcode_version == "15.0"
      assert test.git_branch == "main"
      assert test.git_commit_sha == "abc123def456"
      assert test.is_ci == true
    end

    test "does not fail when the project is deleted before broadcasting test creation" do
      # Given
      project = ProjectsFixtures.project_fixture()
      parent = self()

      stub(Tuist.Tasks, :run_async, fn fun ->
        send(parent, {:task, fun})
        {:ok, self()}
      end)

      # When
      assert {:ok, _test} =
               Tests.create_test(%{
                 id: UUIDv7.generate(),
                 project_id: project.id,
                 account_id: project.account_id,
                 duration: 1500,
                 status: "success",
                 ran_at: NaiveDateTime.utc_now(),
                 is_ci: false
               })

      assert_receive {:task, task}
      assert {:ok, _} = Tuist.Projects.delete_project(project)

      # Then
      task.()
    end

    test "looks up existing test cases by binding the IDs as a single array parameter" do
      # Given
      project = ProjectsFixtures.project_fixture()

      test_cases =
        for index <- 1..3 do
          %{name: "test_#{index}", status: "success", duration: 10, test_suite_name: "Suite"}
        end

      parent = self()

      # Only the existing-test-case lookup passes `multipart: true`, so capturing
      # it at the repo boundary targets that query precisely.
      stub(ClickHouseRepo, :all, fn query, opts ->
        if Keyword.get(opts, :multipart), do: send(parent, {:lookup, query})
        []
      end)

      # When
      assert {:ok, _test} = Tests.create_test(test_report(project, test_cases))

      # Then: the IDs are bound as one Array(UUID) parameter (alongside
      # project_id), so the parameter count stays constant. An `id in ^ids`
      # clause binds one parameter per ID, and in multipart mode each parameter
      # becomes its own form field, overflowing ClickHouse's form-field limit on
      # large reports (`HTML Form Exception: Too many form fields`).
      assert_received {:lookup, query}
      {sql, params} = Ecto.Adapters.ClickHouse.to_sql(:all, query)
      assert sql =~ "Array(UUID)"
      assert length(params) == 2
    end

    test "ingests a large test report end to end without exceeding ClickHouse multipart limits" do
      # Given
      project = ProjectsFixtures.project_fixture()

      test_cases =
        for index <- 1..5_001 do
          %{name: "test_#{index}", status: "success", duration: 10, test_suite_name: "Suite"}
        end

      # When/Then: the existing-test-case lookup runs against the real
      # ClickHouse here (not a mock), so this fails if the IDs are sent in a way
      # that trips either the form-field count or the per-field value-length
      # limit (e.g. batching too aggressively).
      assert {:ok, _test} = Tests.create_test(test_report(project, test_cases))
    end

    test "persists run_destinations as separate rows linked to the test run" do
      # Given
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account

      test_attrs = %{
        id: UUIDv7.generate(),
        project_id: project.id,
        account_id: account.id,
        duration: 1500,
        status: "success",
        ran_at: NaiveDateTime.utc_now(),
        is_ci: false,
        run_destinations: [
          %{name: "iPhone 17", platform: "ios_simulator", os_version: "26.4"},
          %{name: "iPhone 17 Pro", platform: "ios_simulator", os_version: "26.4"}
        ]
      }

      # When
      {:ok, test} = Tests.create_test(test_attrs)

      # Then
      destinations =
        ClickHouseRepo.all(from(d in TestRunDestination, where: d.test_run_id == ^test.id, order_by: d.name))

      assert length(destinations) == 2
      [iphone_17, iphone_17_pro] = destinations
      assert iphone_17.name == "iPhone 17"
      assert iphone_17.platform == "ios_simulator"
      assert iphone_17.os_version == "26.4"
      assert iphone_17_pro.name == "iPhone 17 Pro"
      assert iphone_17_pro.platform == "ios_simulator"
    end

    test "accepts run_destinations with string keys from the worker payload" do
      # Given
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account

      test_attrs = %{
        id: UUIDv7.generate(),
        project_id: project.id,
        account_id: account.id,
        duration: 1500,
        status: "success",
        ran_at: NaiveDateTime.utc_now(),
        is_ci: false,
        run_destinations: [
          %{"name" => "iPhone Air", "platform" => "ios_simulator", "os_version" => "26.4"}
        ]
      }

      # When
      {:ok, test} = Tests.create_test(test_attrs)

      # Then
      [destination] =
        ClickHouseRepo.all(from(d in TestRunDestination, where: d.test_run_id == ^test.id))

      assert destination.name == "iPhone Air"
      assert destination.platform == "ios_simulator"
      assert destination.os_version == "26.4"
    end

    test "skips run_destinations that are missing any of name/platform/os_version" do
      # Given
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account

      test_attrs = %{
        id: UUIDv7.generate(),
        project_id: project.id,
        account_id: account.id,
        duration: 1500,
        status: "success",
        ran_at: NaiveDateTime.utc_now(),
        is_ci: false,
        run_destinations: [
          %{name: "iPhone 17", platform: "ios_simulator", os_version: "26.4"},
          %{name: "iPhone 17 Pro", platform: nil, os_version: "26.4"},
          %{name: nil, platform: "ios_simulator", os_version: "26.4"}
        ]
      }

      # When
      {:ok, test} = Tests.create_test(test_attrs)

      # Then
      destinations =
        ClickHouseRepo.all(from(d in TestRunDestination, where: d.test_run_id == ^test.id))

      assert length(destinations) == 1
      assert hd(destinations).name == "iPhone 17"
    end

    test "inserts no destination rows when run_destinations is missing or empty" do
      # Given
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account

      test_attrs = %{
        id: UUIDv7.generate(),
        project_id: project.id,
        account_id: account.id,
        duration: 1500,
        status: "success",
        ran_at: NaiveDateTime.utc_now(),
        is_ci: false
      }

      # When
      {:ok, test} = Tests.create_test(test_attrs)

      # Then
      assert ClickHouseRepo.all(from(d in TestRunDestination, where: d.test_run_id == ^test.id)) ==
               []
    end

    test "creates a test with test modules and test cases" do
      # Given
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account

      test_attrs = %{
        id: UUIDv7.generate(),
        project_id: project.id,
        account_id: account.id,
        duration: 2000,
        status: "success",
        model_identifier: "Mac15,6",
        macos_version: "14.0",
        xcode_version: "15.0",
        git_branch: "develop",
        git_commit_sha: "xyz789",
        ran_at: NaiveDateTime.utc_now(),
        is_ci: false,
        test_modules: [
          %{
            name: "MyTestModule",
            status: "success",
            duration: 1000,
            test_cases: [
              %{name: "testExample1", status: "success", duration: 300},
              %{name: "testExample2", status: "success", duration: 700}
            ]
          }
        ]
      }

      # When
      {:ok, test} = Tests.create_test(test_attrs)

      # Then
      assert test.id == test_attrs.id

      # Verify test module was created
      {modules, _meta} =
        Tests.list_test_module_runs(%{
          filters: [%{field: :test_run_id, op: :==, value: test.id}]
        })

      assert length(modules) == 1
      module = hd(modules)
      assert module.name == "MyTestModule"
      assert module.status == "success"
      assert module.test_case_count == 2

      {test_cases, _meta} =
        Tests.list_test_case_runs(%{
          filters: [%{field: :test_run_id, op: :==, value: test.id}]
        })

      assert length(test_cases) == 2
      case_names = Enum.map(test_cases, & &1.name)
      assert "testExample1" in case_names
      assert "testExample2" in case_names
    end

    test "enqueues test_case.created webhook deliveries for first-run cases on subscribed endpoints" do
      # Given — an endpoint in the project's account subscribed to test_case.created.
      project = ProjectsFixtures.project_fixture()
      account_id = project.account_id

      {:ok, subscribed, _} =
        Tuist.Webhooks.create_endpoint(account_id, %{
          "name" => "Subscribed",
          "url" => "https://example.com/hook",
          "event_types" => ["test_case.created"]
        })

      # A second endpoint on the same account that subscribes to a
      # different event — it must NOT receive a delivery for this write.
      {:ok, _other, _} =
        Tuist.Webhooks.create_endpoint(account_id, %{
          "name" => "Other",
          "url" => "https://example.com/other",
          "event_types" => ["test_case.updated"]
        })

      runner_account = AccountsFixtures.user_fixture(preload: [:account]).account

      test_attrs = %{
        id: UUIDv7.generate(),
        project_id: project.id,
        account_id: runner_account.id,
        duration: 1000,
        status: "success",
        ran_at: NaiveDateTime.utc_now(),
        is_ci: true,
        test_modules: [
          %{
            name: "MyTestModule",
            status: "success",
            duration: 500,
            test_cases: [
              %{name: "testNew1", status: "success", duration: 200},
              %{name: "testNew2", status: "success", duration: 300}
            ]
          }
        ]
      }

      # When — Tests.create_test is the public entry point that drives
      # the create-test-cases pipeline; webhook fan-out is a side effect
      # of seeing previously-unobserved test cases on a CI run.
      assert {:ok, _test} = Tests.create_test(test_attrs)

      # Then — one Oban job per (subscribed endpoint, new test case).
      jobs = Repo.all(Oban.Job)
      assert length(jobs) == 2
      assert Enum.all?(jobs, &(&1.args["webhook_endpoint_id"] == subscribed.id))
      assert Enum.all?(jobs, &(&1.args["event_type"] == "test_case.created"))

      delivered_names =
        jobs
        |> Enum.map(& &1.meta["payload"]["object"]["name"])
        |> Enum.sort()

      assert delivered_names == ["testNew1", "testNew2"]
    end

    test "creates a test with test suites" do
      # Given
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account

      test_attrs = %{
        id: UUIDv7.generate(),
        project_id: project.id,
        account_id: account.id,
        duration: 3000,
        status: "success",
        model_identifier: "Mac15,6",
        macos_version: "14.0",
        xcode_version: "15.0",
        git_branch: "feature",
        git_commit_sha: "feature123",
        ran_at: NaiveDateTime.utc_now(),
        is_ci: true,
        test_modules: [
          %{
            name: "TestModuleWithSuites",
            status: "success",
            duration: 2000,
            test_suites: [
              %{name: "UnitTests", status: "success", duration: 1000},
              %{name: "IntegrationTests", status: "success", duration: 1000}
            ],
            test_cases: [
              %{
                name: "testUnit1",
                test_suite_name: "UnitTests",
                status: "success",
                duration: 500
              },
              %{
                name: "testIntegration1",
                test_suite_name: "IntegrationTests",
                status: "success",
                duration: 800
              }
            ]
          }
        ]
      }

      # When
      {:ok, test} = Tests.create_test(test_attrs)

      # Then
      # Verify test suites were created
      {suites, _meta} =
        Tests.list_test_suite_runs(%{
          filters: [%{field: :test_run_id, op: :==, value: test.id}]
        })

      assert length(suites) == 2
      suite_names = Enum.map(suites, & &1.name)
      assert "UnitTests" in suite_names
      assert "IntegrationTests" in suite_names

      # Verify test cases are linked to suites
      {test_cases, _meta} =
        Tests.list_test_case_runs(%{
          filters: [%{field: :test_run_id, op: :==, value: test.id}]
        })

      assert length(test_cases) == 2

      unit_test_case = Enum.find(test_cases, &(&1.name == "testUnit1"))
      assert unit_test_case.suite_name == "UnitTests"
      assert unit_test_case.test_suite_run_id

      integration_test_case = Enum.find(test_cases, &(&1.name == "testIntegration1"))
      assert integration_test_case.suite_name == "IntegrationTests"
      assert integration_test_case.test_suite_run_id
    end

    test "creates a CI test with empty test cases" do
      # Given
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account

      test_attrs = %{
        id: UUIDv7.generate(),
        project_id: project.id,
        account_id: account.id,
        duration: 1000,
        status: "success",
        model_identifier: "Mac15,6",
        macos_version: "14.0",
        xcode_version: "15.0",
        git_branch: "main",
        git_commit_sha: "abc123def456",
        ran_at: NaiveDateTime.utc_now(),
        is_ci: true,
        test_modules: [
          %{
            name: "EmptyModule",
            status: "success",
            duration: 0,
            test_cases: []
          }
        ]
      }

      # When / Then
      {:ok, test} = Tests.create_test(test_attrs)
      assert test.id == test_attrs.id
    end

    test "creates a CI test with a very large number of test cases" do
      # Given
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account

      test_cases =
        for i <- 1..50_000 do
          %{
            name: "testCase#{i}",
            status: "success",
            duration: 100
          }
        end

      test_attrs = %{
        id: UUIDv7.generate(),
        project_id: project.id,
        account_id: account.id,
        duration: 5_000_000,
        status: "success",
        model_identifier: "Mac15,6",
        macos_version: "14.0",
        xcode_version: "15.0",
        git_branch: "main",
        git_commit_sha: "abc123def456",
        ran_at: NaiveDateTime.utc_now(),
        is_ci: true,
        test_modules: [
          %{
            name: "LargeTestModule",
            status: "success",
            duration: 5_000_000,
            test_cases: test_cases
          }
        ]
      }

      # When / Then
      {:ok, test} = Tests.create_test(test_attrs)
      assert test.id == test_attrs.id
    end

    test "creates a test with failures" do
      # Given
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account

      test_attrs = %{
        id: UUIDv7.generate(),
        project_id: project.id,
        account_id: account.id,
        duration: 1000,
        status: "failure",
        model_identifier: "Mac15,6",
        macos_version: "14.0",
        xcode_version: "15.0",
        git_branch: "bugfix",
        git_commit_sha: "bugfix456",
        ran_at: NaiveDateTime.utc_now(),
        is_ci: true,
        test_modules: [
          %{
            name: "FailingTestModule",
            status: "failure",
            duration: 1000,
            test_cases: [
              %{
                name: "testThatFails",
                status: "failure",
                duration: 500,
                failures: [
                  %{
                    message: "Expected true but was false",
                    path: "/path/to/test.swift",
                    line_number: 42,
                    issue_type: "assertion"
                  }
                ]
              }
            ]
          }
        ]
      }

      # When
      {:ok, test} = Tests.create_test(test_attrs)

      # Then
      # Verify test was created with failure status
      assert test.status == "failure"

      # Verify failure was recorded
      count = Tests.get_test_run_failures_count(test.id)
      assert count == 1

      {failed_runs, _meta} =
        Tests.list_test_case_runs(
          %{filters: [%{field: :test_run_id, op: :==, value: test.id}, %{field: :status, op: :==, value: "failure"}]},
          preload: [:failures]
        )

      assert length(failed_runs) == 1

      failed_run = hd(failed_runs)
      assert failed_run.name == "testThatFails"
      assert failed_run.module_name == "FailingTestModule"
      assert length(failed_run.failures) == 1

      failure = hd(failed_run.failures)
      assert failure.message == "Expected true but was false"
      assert failure.path == "/path/to/test.swift"
      assert failure.line_number == 42
      assert failure.issue_type == "assertion"
    end

    test "creates a test with attachments" do
      # Given
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      attachment_id = UUIDv7.generate()

      test_attrs = %{
        id: UUIDv7.generate(),
        project_id: project.id,
        account_id: account.id,
        duration: 1000,
        status: "success",
        model_identifier: "Mac15,6",
        macos_version: "14.0",
        xcode_version: "15.0",
        git_branch: "main",
        git_commit_sha: "abc123",
        ran_at: NaiveDateTime.utc_now(),
        is_ci: true,
        test_modules: [
          %{
            name: "AttachmentsTestModule",
            status: "success",
            duration: 1000,
            test_cases: [
              %{
                name: "testWithAttachment",
                status: "success",
                duration: 500,
                attachments: [
                  %{
                    attachment_id: attachment_id,
                    file_name: "screenshot.png",
                    repetition_number: nil
                  }
                ]
              }
            ]
          }
        ]
      }

      # When
      {:ok, _test} = Tests.create_test(test_attrs)

      # Then
      {:ok, attachment} = Tests.get_attachment_by_id(attachment_id)
      assert attachment.file_name == "screenshot.png"
    end
  end

  describe "create_test/1 with sharding" do
    test "first shard creates test with in_progress status" do
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      plan = ShardsFixtures.shard_plan_fixture(project_id: project.id, shard_count: 2)

      {:ok, test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 500,
          status: "success",
          model_identifier: "Mac15,6",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: "abc123",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 0
        })

      assert test.status == "in_progress"
      assert test.shard_plan_id == plan.id
    end

    test "second shard updates existing test and sets final status" do
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      plan = ShardsFixtures.shard_plan_fixture(project_id: project.id, shard_count: 2)

      {:ok, first_test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 500,
          status: "success",
          model_identifier: "Mac15,6",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: "abc123",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 0,
          test_modules: [
            %{
              name: "ModuleA",
              status: "success",
              duration: 500,
              test_cases: [
                %{name: "testA", status: "success", duration: 500}
              ]
            }
          ]
        })

      assert first_test.status == "in_progress"

      {:ok, updated_test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 800,
          status: "success",
          model_identifier: "Mac15,6",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: "abc123",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 1,
          test_modules: [
            %{
              name: "ModuleB",
              status: "success",
              duration: 800,
              test_cases: [
                %{name: "testB", status: "success", duration: 800}
              ]
            }
          ]
        })

      assert updated_test.id == first_test.id
      assert updated_test.status == "success"
      assert updated_test.duration == 800
    end

    test "records the ID each shard report was sent under, where its result bundle is stored" do
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      plan = ShardsFixtures.shard_plan_fixture(project_id: project.id, shard_count: 2)

      report = fn attrs ->
        Map.merge(
          %{
            project_id: project.id,
            account_id: account.id,
            duration: 500,
            status: "success",
            git_branch: "main",
            git_commit_sha: "abc123",
            ran_at: NaiveDateTime.utc_now(),
            is_ci: true,
            shard_plan_id: plan.id
          },
          attrs
        )
      end

      first_upload = UUIDv7.generate()
      failed_upload = UUIDv7.generate()
      retried_upload = UUIDv7.generate()

      {:ok, run} = Tests.create_test(report.(%{id: first_upload, shard_index: 0}))
      {:ok, _} = Tests.create_test(report.(%{id: failed_upload, shard_index: 1, status: "processing"}))

      # The xcresult worker reports under the merged run's ID and names the upload.
      {:ok, _} =
        Tests.create_test(report.(%{id: run.id, source_test_run_id: failed_upload, shard_index: 1, status: "failure"}))

      {:ok, _} = Tests.create_test(report.(%{id: retried_upload, shard_index: 1, status: "failure"}))

      assert run.id == first_upload

      assert [
               %{shard_index: 0, source_test_run_id: ^first_upload, status: "success"},
               %{shard_index: 1, source_test_run_id: ^failed_upload, status: "failure"},
               %{shard_index: 1, source_test_run_id: ^retried_upload, status: "failure"}
             ] = Tests.shard_reports(run)
    end

    test "keeps run errors reported by a shard other than the first" do
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      plan = ShardsFixtures.shard_plan_fixture(project_id: project.id, shard_count: 2)

      shard_attrs = fn shard_index, extra ->
        Map.merge(
          %{
            id: UUIDv7.generate(),
            project_id: project.id,
            account_id: account.id,
            duration: 500,
            status: "success",
            model_identifier: "Mac15,6",
            macos_version: "14.0",
            xcode_version: "15.0",
            git_branch: "main",
            git_commit_sha: "abc123",
            ran_at: NaiveDateTime.utc_now(),
            is_ci: true,
            shard_plan_id: plan.id,
            shard_index: shard_index
          },
          extra
        )
      end

      {:ok, first_test} = Tests.create_test(shard_attrs.(0, %{}))

      {:ok, updated_test} =
        Tests.create_test(
          shard_attrs.(1, %{
            run_errors: [
              %{target: "ChatTests", message: "Issue recorded without an associated test: ChatTests.swift:107: failed"}
            ]
          })
        )

      assert updated_test.id == first_test.id

      # Unattributed issues leave the shard's status alone, so this is the only
      # surviving trace of them.
      assert updated_test.status == "success"

      assert [error] = Tests.list_run_errors(first_test.id)
      assert error.module_name == "ChatTests"
      assert error.message =~ "ChatTests.swift:107"
    end

    test "collapses a run error reported by every shard into one" do
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      plan = ShardsFixtures.shard_plan_fixture(project_id: project.id, shard_count: 2)

      run_errors = [%{target: "AboutUserTests", message: "Failed to create a bundle instance."}]

      shard_attrs = fn shard_index ->
        %{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 500,
          status: "failure",
          model_identifier: "Mac15,6",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: "abc123",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: shard_index,
          run_errors: run_errors
        }
      end

      {:ok, first_test} = Tests.create_test(shard_attrs.(0))
      {:ok, _} = Tests.create_test(shard_attrs.(1))

      assert [error] = Tests.list_run_errors(first_test.id)
      assert error.module_name == "AboutUserTests"
    end

    test "persists run destinations reported by a shard that merges into an existing run" do
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      plan = ShardsFixtures.shard_plan_fixture(project_id: project.id, shard_count: 2)

      shard_attrs = fn shard_index, extra ->
        Map.merge(
          %{
            id: UUIDv7.generate(),
            project_id: project.id,
            account_id: account.id,
            duration: 500,
            status: "success",
            model_identifier: "Mac15,6",
            macos_version: "14.0",
            xcode_version: "15.0",
            git_branch: "main",
            git_commit_sha: "abc123",
            ran_at: NaiveDateTime.utc_now(),
            is_ci: true,
            shard_plan_id: plan.id,
            shard_index: shard_index
          },
          extra
        )
      end

      # The placeholder row the CLI uploads lands before the xcresult worker
      # parses anything, so the merge branch is the one every sharded run takes
      # by the time destinations are known.
      {:ok, first_test} = Tests.create_test(shard_attrs.(0, %{status: "processing"}))

      {:ok, _} =
        Tests.create_test(
          shard_attrs.(1, %{
            run_destinations: [%{name: "iPhone SE Test", platform: "ios_simulator", os_version: "26.1"}]
          })
        )

      assert [destination] =
               ClickHouseRepo.all(from(d in TestRunDestination, where: d.test_run_id == ^first_test.id))

      assert destination.name == "iPhone SE Test"
      assert destination.platform == "ios_simulator"
      assert destination.os_version == "26.1"
    end

    test "collapses a run destination reported by every shard into one" do
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      plan = ShardsFixtures.shard_plan_fixture(project_id: project.id, shard_count: 2)

      run_destinations = [%{name: "iPhone SE Test", platform: "ios_simulator", os_version: "26.1"}]

      shard_attrs = fn shard_index ->
        %{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 500,
          status: "success",
          model_identifier: "Mac15,6",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: "abc123",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: shard_index,
          run_destinations: run_destinations
        }
      end

      {:ok, first_test} = Tests.create_test(shard_attrs.(0))
      {:ok, _} = Tests.create_test(shard_attrs.(1))

      {:ok, run} = Tests.get_test(first_test.id, preload: [:run_destinations])

      assert [%TestRunDestination{name: "iPhone SE Test", platform: "ios_simulator", os_version: "26.1"}] =
               run.run_destinations
    end

    test "uses the shard-run mapping instead of scanning test runs for later shards" do
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      plan = ShardsFixtures.shard_plan_fixture(project_id: project.id, shard_count: 2)

      {:ok, first_test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 500,
          status: "success",
          model_identifier: "Mac15,6",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: "abc123",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 0
        })

      conflicting_test_id = UUIDv7.generate()

      conflicting_test =
        first_test
        |> Map.from_struct()
        |> Map.drop([
          :__meta__,
          :actor_account,
          :ran_by_account,
          :build_run,
          :gradle_build,
          :test_case_runs,
          :shard_plan,
          :run_destinations
        ])
        |> Map.merge(%{
          id: conflicting_test_id,
          inserted_at: NaiveDateTime.add(NaiveDateTime.utc_now(), 1, :second)
        })

      IngestRepo.insert_all(Test, [conflicting_test])

      {:ok, updated_test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 800,
          status: "success",
          model_identifier: "Mac15,6",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: "abc123",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 1
        })

      assert updated_test.id == first_test.id
      refute updated_test.id == conflicting_test_id
    end

    test "rebuilds the merged run under the mapped id when its run row is missing" do
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      plan = ShardsFixtures.shard_plan_fixture(project_id: project.id, shard_count: 2)
      mapped_id = UUIDv7.generate()

      # A report that claimed the mapping and then died before its run row
      # landed. The mapping is what later shards converge on, so the run has to
      # be rebuilt under it rather than started again under a fresh id.
      IngestRepo.insert_all(ShardRun, [
        %{
          shard_plan_id: plan.id,
          project_id: project.id,
          test_run_id: mapped_id,
          shard_index: 0,
          status: "processing",
          duration: 0,
          ran_at: NaiveDateTime.utc_now(),
          inserted_at: NaiveDateTime.utc_now()
        }
      ])

      {:ok, rebuilt_test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 800,
          status: "success",
          model_identifier: "Mac15,6",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: "abc123",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 1
        })

      assert rebuilt_test.id == mapped_id
    end

    test "claims the shard mapping before writing the run row" do
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      plan = ShardsFixtures.shard_plan_fixture(project_id: project.id, shard_count: 2)

      queries =
        capture_clickhouse_queries(fn ->
          {:ok, _test} =
            Tests.create_test(%{
              id: UUIDv7.generate(),
              project_id: project.id,
              account_id: account.id,
              duration: 500,
              status: "success",
              model_identifier: "Mac15,6",
              macos_version: "14.0",
              xcode_version: "15.0",
              git_branch: "main",
              git_commit_sha: "abc123",
              ran_at: NaiveDateTime.utc_now(),
              is_ci: true,
              shard_plan_id: plan.id,
              shard_index: 0
            })
        end)

      # Anything written between the run row and its mapping is unrecoverable:
      # later shards resolve the run through the mapping alone, so a run row
      # without one splits the report in two.
      mapping_insert = Enum.find_index(queries, &(&1 =~ ~s(INSERT INTO "shard_runs")))
      run_insert = Enum.find_index(queries, &(&1 =~ ~s(INSERT INTO "test_runs")))

      assert mapping_insert
      assert run_insert
      assert mapping_insert < run_insert
    end

    test "never resolves a merged run by scanning test runs for a shard plan" do
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      plan = ShardsFixtures.shard_plan_fixture(project_id: project.id, shard_count: 2)

      shard = fn index ->
        %{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 500,
          status: "success",
          model_identifier: "Mac15,6",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: "abc123",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: index
        }
      end

      queries =
        capture_clickhouse_queries(fn ->
          {:ok, _} = Tests.create_test(shard.(0))
          {:ok, _} = Tests.create_test(shard.(1))
        end)

      # `shard_plan_id` is not in `test_runs`' sorting key, so this lookup reads
      # every granule the project prefix leaves, and the read buffer it
      # allocates per column stream is what blew the shard report's memory cap.
      # The mapping in `shard_runs` is keyed for exactly this question.
      refute Enum.any?(queries, &(&1 =~ ~s(FROM "test_runs") and &1 =~ ~s|"shard_plan_id" = |))
    end

    test "single shard plan sets status directly (not in_progress)" do
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      plan = ShardsFixtures.shard_plan_fixture(project_id: project.id, shard_count: 1)

      {:ok, test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 500,
          status: "success",
          model_identifier: "Mac15,6",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: "abc123",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 0,
          test_modules: [
            %{
              name: "ModuleA",
              status: "success",
              duration: 500,
              test_cases: [
                %{name: "testA", status: "success", duration: 500}
              ]
            }
          ]
        })

      assert test.status == "success"
      assert test.shard_plan_id == plan.id
    end

    test "failure in first shard propagates to final status" do
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      plan = ShardsFixtures.shard_plan_fixture(project_id: project.id, shard_count: 2)

      {:ok, _first_test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 500,
          status: "failure",
          model_identifier: "Mac15,6",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: "abc123",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 0,
          test_modules: [
            %{
              name: "ModuleA",
              status: "failure",
              duration: 500,
              test_cases: [
                %{name: "testA", status: "failure", duration: 500}
              ]
            }
          ]
        })

      {:ok, updated_test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 800,
          status: "success",
          model_identifier: "Mac15,6",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: "abc123",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 1,
          test_modules: [
            %{
              name: "ModuleB",
              status: "success",
              duration: 800,
              test_cases: [
                %{name: "testB", status: "success", duration: 800}
              ]
            }
          ]
        })

      assert updated_test.status == "failure"
    end

    test "failure in second shard propagates to final status" do
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      plan = ShardsFixtures.shard_plan_fixture(project_id: project.id, shard_count: 2)

      {:ok, _first_test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 500,
          status: "success",
          model_identifier: "Mac15,6",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: "abc123",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 0,
          test_modules: [
            %{
              name: "ModuleA",
              status: "success",
              duration: 500,
              test_cases: [
                %{name: "testA", status: "success", duration: 500}
              ]
            }
          ]
        })

      {:ok, updated_test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 800,
          status: "failure",
          model_identifier: "Mac15,6",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: "abc123",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 1,
          test_modules: [
            %{
              name: "ModuleB",
              status: "failure",
              duration: 800,
              test_cases: [
                %{name: "testB", status: "failure", duration: 800}
              ]
            }
          ]
        })

      assert updated_test.status == "failure"
    end

    test "processing failure in the final shard propagates to final status" do
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      plan = ShardsFixtures.shard_plan_fixture(project_id: project.id, shard_count: 2)

      {:ok, _first_test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 500,
          status: "success",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 0
        })

      {:ok, updated_test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 0,
          status: "failed_processing",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 1
        })

      assert updated_test.status == "failed_processing"
    end

    test "processing failure in an earlier shard propagates to final status" do
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      plan = ShardsFixtures.shard_plan_fixture(project_id: project.id, shard_count: 2)

      {:ok, _first_test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 0,
          status: "failed_processing",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 0
        })

      {:ok, updated_test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 500,
          status: "success",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 1
        })

      assert updated_test.status == "failed_processing"
    end

    test "a successful retry replaces an earlier processing failure for the same shard" do
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      plan = ShardsFixtures.shard_plan_fixture(project_id: project.id, shard_count: 2)

      shard_0_id = UUIDv7.generate()

      {:ok, _failed_test} =
        Tests.create_test(%{
          id: shard_0_id,
          project_id: project.id,
          account_id: account.id,
          duration: 0,
          status: "failed_processing",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 0
        })

      {:ok, retried_test} =
        Tests.create_test(%{
          id: shard_0_id,
          project_id: project.id,
          account_id: account.id,
          duration: 500,
          status: "success",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 0
        })

      assert retried_test.status == "in_progress"

      {:ok, completed_test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 600,
          status: "success",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 1
        })

      assert completed_test.status == "success"
    end

    test "a retried shard remains incomplete while its latest status is processing" do
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      plan = ShardsFixtures.shard_plan_fixture(project_id: project.id, shard_count: 2)

      shard_0_id = UUIDv7.generate()

      {:ok, _failed_test} =
        Tests.create_test(%{
          id: shard_0_id,
          project_id: project.id,
          account_id: account.id,
          duration: 0,
          status: "failed_processing",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 0
        })

      {:ok, _processing_test} =
        Tests.create_test(%{
          id: shard_0_id,
          project_id: project.id,
          account_id: account.id,
          duration: 0,
          status: "processing",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 0
        })

      {:ok, merged_test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 600,
          status: "success",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 1
        })

      assert merged_test.status == "in_progress"
    end

    test "the last shard completes the run even with uppercase client UUIDs and without reading its own row" do
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      plan = ShardsFixtures.shard_plan_fixture(project_id: project.id, shard_count: 2)
      client_id = String.upcase(UUIDv7.generate())

      {:ok, first_test} =
        Tests.create_test(%{
          id: client_id,
          project_id: project.id,
          account_id: account.id,
          duration: 300,
          status: "success",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 0
        })

      assert first_test.status == "in_progress"

      assert first_test.id == String.downcase(client_id)

      # The row a shard writes for itself is not reliably observable by the
      # read that immediately follows it, so the last shard to report has to
      # count itself from memory rather than from `shard_runs`.
      stub(IngestRepo, :insert_all, fn _schema, _rows -> {0, nil} end)

      {:ok, merged_test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 600,
          status: "success",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 1
        })

      assert merged_test.status == "success"
    end

    test "completes runs whose historical shard rows contain uppercase UUID strings" do
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      plan = ShardsFixtures.shard_plan_fixture(project_id: project.id, shard_count: 2)

      stub(IngestRepo, :insert_all, fn schema, rows ->
        rows =
          if schema == ShardRun do
            Enum.map(rows, &Map.update!(&1, :test_run_id, fn id -> String.upcase(id) end))
          else
            rows
          end

        Mimic.call_original(IngestRepo, :insert_all, [schema, rows])
      end)

      attrs = %{
        project_id: project.id,
        account_id: account.id,
        duration: 100,
        status: "success",
        ran_at: NaiveDateTime.utc_now(),
        is_ci: true,
        shard_plan_id: plan.id
      }

      {:ok, first} = Tests.create_test(Map.merge(attrs, %{id: UUIDv7.generate(), shard_index: 0}))
      assert first.status == "in_progress"
      {:ok, last} = Tests.create_test(Map.merge(attrs, %{id: UUIDv7.generate(), shard_index: 1}))
      assert last.id == first.id
      assert last.status == "success"
    end

    test "a failing shard fails the run before the remaining shards report" do
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      plan = ShardsFixtures.shard_plan_fixture(project_id: project.id, shard_count: 2)

      shard_1_id = UUIDv7.generate()

      {:ok, processing_test} =
        Tests.create_test(%{
          id: shard_1_id,
          project_id: project.id,
          account_id: account.id,
          duration: 0,
          status: "processing",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 1
        })

      assert processing_test.status == "in_progress"

      {:ok, failed_test} =
        Tests.create_test(%{
          id: shard_1_id,
          project_id: project.id,
          account_id: account.id,
          duration: 600,
          status: "failure",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 1
        })

      assert failed_test.status == "failure"
    end

    test "a shard that failed processing fails the run before the remaining shards report" do
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      plan = ShardsFixtures.shard_plan_fixture(project_id: project.id, shard_count: 3)

      shard_0_id = UUIDv7.generate()

      {:ok, _processing_test} =
        Tests.create_test(%{
          id: shard_0_id,
          project_id: project.id,
          account_id: account.id,
          duration: 0,
          status: "processing",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 0
        })

      {:ok, merged_test} =
        Tests.create_test(%{
          id: shard_0_id,
          project_id: project.id,
          account_id: account.id,
          duration: 0,
          status: "failed_processing",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 0
        })

      assert merged_test.status == "failed_processing"
    end

    test "a shard succeeding after a failing shard leaves the run failed" do
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      plan = ShardsFixtures.shard_plan_fixture(project_id: project.id, shard_count: 2)

      shard_0_id = UUIDv7.generate()

      {:ok, _processing_test} =
        Tests.create_test(%{
          id: shard_0_id,
          project_id: project.id,
          account_id: account.id,
          duration: 0,
          status: "processing",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 0
        })

      {:ok, failed_test} =
        Tests.create_test(%{
          id: shard_0_id,
          project_id: project.id,
          account_id: account.id,
          duration: 300,
          status: "failure",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 0
        })

      assert failed_test.status == "failure"

      {:ok, merged_test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 600,
          status: "success",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 1
        })

      assert merged_test.status == "failure"
    end

    test "the first shard to report a failure creates the run as failed" do
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      plan = ShardsFixtures.shard_plan_fixture(project_id: project.id, shard_count: 2)

      {:ok, test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 300,
          status: "failure",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 0
        })

      assert test.status == "failure"
    end

    test "three shards all success" do
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      plan = ShardsFixtures.shard_plan_fixture(project_id: project.id, shard_count: 3)

      {:ok, first_test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 300,
          status: "success",
          model_identifier: "Mac15,6",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: "abc123",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 0,
          test_modules: [
            %{
              name: "ModuleA",
              status: "success",
              duration: 300,
              test_cases: [
                %{name: "testA", status: "success", duration: 300}
              ]
            }
          ]
        })

      assert first_test.status == "in_progress"

      {:ok, second_test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 400,
          status: "success",
          model_identifier: "Mac15,6",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: "abc123",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 1,
          test_modules: [
            %{
              name: "ModuleB",
              status: "success",
              duration: 400,
              test_cases: [
                %{name: "testB", status: "success", duration: 400}
              ]
            }
          ]
        })

      assert second_test.status == "in_progress"

      {:ok, third_test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 500,
          status: "success",
          model_identifier: "Mac15,6",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: "abc123",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 2,
          test_modules: [
            %{
              name: "ModuleC",
              status: "success",
              duration: 500,
              test_cases: [
                %{name: "testC", status: "success", duration: 500}
              ]
            }
          ]
        })

      assert third_test.status == "success"
    end

    test "duration is max across shards" do
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      plan = ShardsFixtures.shard_plan_fixture(project_id: project.id, shard_count: 2)

      {:ok, _first_test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 500,
          status: "success",
          model_identifier: "Mac15,6",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: "abc123",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 0,
          test_modules: [
            %{
              name: "ModuleA",
              status: "success",
              duration: 500,
              test_cases: [
                %{name: "testA", status: "success", duration: 500}
              ]
            }
          ]
        })

      {:ok, updated_test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 1000,
          status: "success",
          model_identifier: "Mac15,6",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: "abc123",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 1,
          test_modules: [
            %{
              name: "ModuleB",
              status: "success",
              duration: 1000,
              test_cases: [
                %{name: "testB", status: "success", duration: 1000}
              ]
            }
          ]
        })

      assert updated_test.duration == 1000
    end

    test "shard run is created for each shard" do
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      plan = ShardsFixtures.shard_plan_fixture(project_id: project.id, shard_count: 2)

      {:ok, test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 500,
          status: "success",
          model_identifier: "Mac15,6",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: "abc123",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 0,
          test_modules: [
            %{
              name: "ModuleA",
              status: "success",
              duration: 500,
              test_cases: [
                %{name: "testA", status: "success", duration: 500}
              ]
            }
          ]
        })

      shard_runs =
        ClickHouseRepo.all(
          from(sr in ShardRun,
            where: sr.test_run_id == ^test.id
          )
        )

      assert length(shard_runs) == 1
      shard_run = hd(shard_runs)
      assert shard_run.shard_index == 0
      assert shard_run.status == "success"
      assert shard_run.shard_plan_id == plan.id
    end

    test "first shard inherits build_run_id from shard plan" do
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      {:ok, build} = RunsFixtures.build_fixture(project_id: project.id, user_id: account.id)

      plan =
        ShardsFixtures.shard_plan_fixture(
          project_id: project.id,
          shard_count: 2,
          build_run_id: build.id
        )

      {:ok, test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 500,
          status: "success",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 0
        })

      assert test.build_run_id == build.id
    end

    test "first shard inherits gradle_build_id from shard plan" do
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      gradle_build_id = Ecto.UUID.generate()

      plan =
        ShardsFixtures.shard_plan_fixture(
          project_id: project.id,
          shard_count: 2,
          gradle_build_id: gradle_build_id
        )

      {:ok, test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 500,
          status: "success",
          build_system: "gradle",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 0
        })

      assert test.gradle_build_id == gradle_build_id
    end

    test "shard plan without build IDs creates test with nil build IDs" do
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      plan = ShardsFixtures.shard_plan_fixture(project_id: project.id, shard_count: 2)

      {:ok, test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 500,
          status: "success",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 0
        })

      assert is_nil(test.build_run_id)
      assert is_nil(test.gradle_build_id)
    end

    test "second shard fills in scheme when first shard left it empty" do
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      plan = ShardsFixtures.shard_plan_fixture(project_id: project.id, shard_count: 2)

      {:ok, first_test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 0,
          status: "processing",
          scheme: nil,
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 0
        })

      assert first_test.scheme in [nil, ""]

      {:ok, updated_test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 800,
          status: "success",
          scheme: "TuistAcceptanceTests",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 1
        })

      assert updated_test.id == first_test.id
      assert updated_test.scheme == "TuistAcceptanceTests"
    end

    test "stamps the merged scheme on the test case runs of the shard that supplies it" do
      # The first shard's controller upload creates the run with
      # status=processing and no scheme; the scheme only appears once a
      # worker has parsed an xcresult. The shard whose worker finishes
      # first both supplies the scheme and writes test case runs, so those
      # runs must carry it rather than the placeholder row's empty value.
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      plan = ShardsFixtures.shard_plan_fixture(project_id: project.id, shard_count: 2)

      {:ok, _processing_test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 0,
          status: "processing",
          scheme: nil,
          git_branch: "main",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 0
        })

      {:ok, parsed_test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 800,
          status: "success",
          scheme: "TuistAcceptanceTests",
          git_branch: "main",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 1,
          test_modules: [
            %{
              name: "ModuleA",
              status: "success",
              duration: 800,
              test_cases: [%{name: "testA", status: "success", duration: 400}]
            }
          ]
        })

      assert parsed_test.scheme == "TuistAcceptanceTests"
      assert Enum.map(parsed_test.test_case_runs, & &1.scheme) == ["TuistAcceptanceTests"]
    end

    test "preserves scheme when a later shard reports without one" do
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      plan = ShardsFixtures.shard_plan_fixture(project_id: project.id, shard_count: 2)

      {:ok, first_test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 500,
          status: "success",
          scheme: "TuistAcceptanceTests",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 0
        })

      assert first_test.scheme == "TuistAcceptanceTests"

      {:ok, updated_test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 800,
          status: "success",
          scheme: nil,
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 1
        })

      assert updated_test.scheme == "TuistAcceptanceTests"
    end

    test "stays in_progress while every shard is still processing its xcresult" do
      # When the CLI uploads xcresults for parsing, each shard's controller
      # call lands with status="processing" before the worker has parsed
      # anything. The merged Test row must not flip to a final status just
      # because the controller has heard from every shard — otherwise the
      # dashboard reports "Passed" with zero test cases and zero duration.
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      plan = ShardsFixtures.shard_plan_fixture(project_id: project.id, shard_count: 2)

      {:ok, _first_test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 0,
          status: "processing",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 0
        })

      {:ok, second_test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 0,
          status: "processing",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 1
        })

      assert second_test.status == "in_progress"
    end

    test "counts each shard once even when the controller and worker both record it" do
      # ShardRun is a MergeTree — both the controller's status=processing
      # upload and the worker's parsed status="success" row coexist for
      # the same shard_index. The completion check must not treat those
      # as two separate shards, otherwise a 2-shard plan can finalize
      # after a single shard's full lifecycle.
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      plan = ShardsFixtures.shard_plan_fixture(project_id: project.id, shard_count: 2)

      shard_0_id = UUIDv7.generate()

      {:ok, _processing_test} =
        Tests.create_test(%{
          id: shard_0_id,
          project_id: project.id,
          account_id: account.id,
          duration: 0,
          status: "processing",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 0
        })

      {:ok, parsed_test} =
        Tests.create_test(%{
          id: shard_0_id,
          project_id: project.id,
          account_id: account.id,
          duration: 1000,
          status: "success",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 0,
          test_modules: [
            %{
              name: "ModuleA",
              status: "success",
              duration: 1000,
              test_cases: [%{name: "testA", status: "success", duration: 500}]
            }
          ]
        })

      assert parsed_test.status == "in_progress"
    end

    test "fills in macos_version, xcode_version and model_identifier from later shards" do
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      plan = ShardsFixtures.shard_plan_fixture(project_id: project.id, shard_count: 2)

      {:ok, _first_test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 0,
          status: "processing",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 0
        })

      {:ok, updated_test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 800,
          status: "success",
          scheme: "TuistAcceptanceTests",
          macos_version: "26.4.1",
          xcode_version: "26.4",
          model_identifier: "VirtualMac2,1",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 1
        })

      assert updated_test.macos_version == "26.4.1"
      assert updated_test.xcode_version == "26.4"
      assert updated_test.model_identifier == "VirtualMac2,1"
    end
  end

  describe "upload_crash_report/1" do
    test "uploads a crash report successfully" do
      # Given
      crash_report_id = UUIDv7.generate()
      test_case_run_id = UUIDv7.generate()

      attrs = %{
        id: crash_report_id,
        exception_type: "EXC_CRASH",
        signal: "SIGABRT",
        exception_subtype: "KERN_INVALID_ADDRESS",
        triggered_thread_frames: "0  libswiftCore.dylib  _assertionFailure + 156",
        test_case_run_id: test_case_run_id,
        test_case_run_attachment_id: UUIDv7.generate(),
        inserted_at: NaiveDateTime.utc_now()
      }

      # When
      {:ok, crash_report} = Tests.upload_crash_report(attrs)

      # Then
      assert crash_report.id == crash_report_id
      assert crash_report.test_case_run_id == test_case_run_id
    end

    test "returns error for missing required fields" do
      # Given
      attrs = %{
        id: UUIDv7.generate()
      }

      # When
      result = Tests.upload_crash_report(attrs)

      # Then
      assert {:error, _changeset} = result
    end
  end

  describe "list_test_module_runs/1" do
    test "lists test module runs with pagination" do
      # Given
      {:ok, test} =
        RunsFixtures.test_fixture(
          test_modules: [
            %{name: "ModuleA", status: "success", duration: 300, test_cases: []},
            %{name: "ModuleB", status: "failure", duration: 400, test_cases: []},
            %{name: "ModuleC", status: "success", duration: 500, test_cases: []}
          ]
        )

      # When
      {modules_page1, meta_page1} =
        Tests.list_test_module_runs(%{
          page_size: 2,
          filters: [%{field: :test_run_id, op: :==, value: test.id}],
          order_by: [:name],
          order_directions: [:asc]
        })

      {modules_page2, _meta} =
        Tests.list_test_module_runs(Flop.to_next_page(meta_page1.flop))

      # Then
      assert length(modules_page1) == 2
      assert length(modules_page2) == 1
      assert meta_page1.total_count == 3
    end

    test "filters by status" do
      # Given
      {:ok, test} =
        RunsFixtures.test_fixture(
          test_modules: [
            %{name: "SuccessModule", status: "success", duration: 200, test_cases: []},
            %{name: "FailureModule", status: "failure", duration: 300, test_cases: []}
          ]
        )

      # When
      {modules, _meta} =
        Tests.list_test_module_runs(%{
          filters: [
            %{field: :test_run_id, op: :==, value: test.id},
            %{field: :status, op: :==, value: "failure"}
          ]
        })

      # Then
      assert length(modules) == 1
      assert hd(modules).name == "FailureModule"
      assert hd(modules).status == "failure"
    end

    test "returns empty list when no test modules exist for test run" do
      # Given
      non_existent_test_id = UUIDv7.generate()

      # When
      {modules, meta} =
        Tests.list_test_module_runs(%{
          filters: [%{field: :test_run_id, op: :==, value: non_existent_test_id}]
        })

      # Then
      assert modules == []
      assert meta.total_count == 0
    end
  end

  describe "test_ci_run_url/1" do
    test "returns GitHub Actions URL for GitHub provider" do
      # Given
      {:ok, test} =
        RunsFixtures.test_fixture(
          ci_provider: "github",
          ci_run_id: "123456789",
          ci_project_handle: "owner/repo"
        )

      # When
      url = Tests.test_ci_run_url(test)

      # Then
      assert url == "https://github.com/owner/repo/actions/runs/123456789"
    end

    test "returns GitLab CI URL for GitLab provider with default host" do
      # Given
      {:ok, test} =
        RunsFixtures.test_fixture(
          ci_provider: "gitlab",
          ci_run_id: "987654321",
          ci_project_handle: "namespace/project",
          ci_host: nil
        )

      # When
      url = Tests.test_ci_run_url(test)

      # Then
      assert url == "https://gitlab.com/namespace/project/-/pipelines/987654321"
    end

    test "returns GitLab CI URL for GitLab provider with custom host" do
      # Given
      {:ok, test} =
        RunsFixtures.test_fixture(
          ci_provider: "gitlab",
          ci_run_id: "987654321",
          ci_project_handle: "namespace/project",
          ci_host: "gitlab.example.com"
        )

      # When
      url = Tests.test_ci_run_url(test)

      # Then
      assert url == "https://gitlab.example.com/namespace/project/-/pipelines/987654321"
    end

    test "returns Bitrise URL for Bitrise provider" do
      # Given
      {:ok, test} =
        RunsFixtures.test_fixture(
          ci_provider: "bitrise",
          ci_run_id: "build-slug-123",
          ci_project_handle: "app-slug-456"
        )

      # When
      url = Tests.test_ci_run_url(test)

      # Then
      assert url == "https://app.bitrise.io/build/build-slug-123"
    end

    test "returns CircleCI URL for CircleCI provider" do
      # Given
      {:ok, test} =
        RunsFixtures.test_fixture(
          ci_provider: "circleci",
          ci_run_id: "42",
          ci_project_handle: "owner/project"
        )

      # When
      url = Tests.test_ci_run_url(test)

      # Then
      assert url == "https://app.circleci.com/jobs/github/owner/project/42"
    end

    test "returns Buildkite URL for Buildkite provider" do
      # Given
      {:ok, test} =
        RunsFixtures.test_fixture(
          ci_provider: "buildkite",
          ci_run_id: "1234",
          ci_project_handle: "org/pipeline"
        )

      # When
      url = Tests.test_ci_run_url(test)

      # Then
      assert url == "https://buildkite.com/org/pipeline/builds/1234"
    end

    test "returns Codemagic URL for Codemagic provider" do
      # Given
      {:ok, test} =
        RunsFixtures.test_fixture(
          ci_provider: "codemagic",
          ci_run_id: "build-id-123",
          ci_project_handle: "project-id-456"
        )

      # When
      url = Tests.test_ci_run_url(test)

      # Then
      assert url == "https://codemagic.io/app/project-id-456/build/build-id-123"
    end

    test "returns nil when ci_run_id is empty" do
      # Given
      {:ok, test} =
        RunsFixtures.test_fixture(
          ci_provider: "github",
          ci_run_id: "",
          ci_project_handle: "owner/repo"
        )

      # When
      url = Tests.test_ci_run_url(test)

      # Then
      assert url == nil
    end
  end

  describe "list_test_cases/2 durations" do
    test "reports a median a single outlier cannot move, beside the mean it moves" do
      # Given
      project = ProjectsFixtures.project_fixture()
      run_test_case(project, "testOutlier", [100, 100, 100, 100, 100, 100, 100, 1_000_000])

      # When
      {[test_case], _meta} =
        Tests.list_test_cases(project.id, %{}, preload: [:duration_p50_ms, :duration_avg_ms])

      # Then
      assert test_case.duration_p50_ms == 100.0
      assert test_case.duration_avg_ms == 125_088.0
      assert test_case.duration_sample_count == 8
    end

    test "reports the distribution of a test case with a heavy tail" do
      # Given
      project = ProjectsFixtures.project_fixture()
      run_test_case(project, "testHeavyTail", [500, 500, 500, 500, 500, 500, 500, 500, 9000, 9000])

      # When
      {[test_case], _meta} =
        Tests.list_test_cases(project.id, %{}, preload: [:duration_p50_ms, :duration_p90_ms, :duration_p99_ms])

      # Then - the tail is what the percentiles are for
      assert test_case.duration_p50_ms == 500.0
      assert test_case.duration_p99_ms > test_case.duration_p50_ms
      assert test_case.duration_p99_ms >= test_case.duration_p90_ms
    end

    test "counts a run once when its flaky state was corrected" do
      # Given - four runs, one of which is re-inserted by a flaky-state
      # correction. `test_case_runs` is a ReplacingMergeTree and the correction
      # writes a whole new version of the row, so the aggregate sees five
      # inserts for four runs.
      project = ProjectsFixtures.project_fixture()
      run_test_case(project, "testCorrected", [100, 100, 100, 100])

      [%{id: run_id} | _] =
        ClickHouseRepo.all(
          from(run in TestCaseRun,
            where: run.project_id == ^project.id,
            select: %{id: run.id},
            limit: 1
          )
        )

      IngestRepo.query!("""
      INSERT INTO test_case_duration_daily_stats_per_case
        (project_id, date, test_case_id, is_ci, run_count, avg_duration,
         p50_duration, p90_duration, p99_duration)
      SELECT
        project_id,
        toDate(ran_at) AS date,
        assumeNotNull(test_case_id) AS test_case_id,
        is_ci,
        uniqExactState(id) AS run_count,
        avgState(duration) AS avg_duration,
        quantileState(0.5)(duration) AS p50_duration,
        quantileState(0.9)(duration) AS p90_duration,
        quantileState(0.99)(duration) AS p99_duration
      FROM test_case_runs
      WHERE id = '#{run_id}'
      GROUP BY project_id, date, test_case_id, is_ci
      """)

      # When
      {[test_case], _meta} =
        Tests.list_test_cases(project.id, %{}, preload: [:duration_p50_ms])

      # Then - the duplicate version does not inflate the count past the floor
      assert test_case.duration_sample_count == 4
      assert is_nil(test_case.duration_p50_ms)
    end

    test "reports no durations for a test case below the sample floor" do
      # Given
      project = ProjectsFixtures.project_fixture()
      run_test_case(project, "testRare", [100, 200, 300])

      # When
      {[test_case], _meta} =
        Tests.list_test_cases(project.id, %{},
          preload: [:duration_p50_ms, :duration_p90_ms, :duration_p99_ms, :duration_avg_ms]
        )

      # Then
      assert is_nil(test_case.duration_p50_ms)
      assert is_nil(test_case.duration_p90_ms)
      assert is_nil(test_case.duration_p99_ms)
      assert is_nil(test_case.duration_avg_ms)
      assert test_case.duration_sample_count == 3
    end

    test "scopes the durations to the selected environment" do
      # Given
      project = ProjectsFixtures.project_fixture()
      run_test_case(project, "testBoth", [1000, 1000, 1000, 1000, 1000], is_ci: true)
      run_test_case(project, "testBoth", [50, 50, 50, 50, 50], is_ci: false)

      # When
      {[on_ci], _meta} =
        Tests.list_test_cases(project.id, %{}, is_ci: true, preload: [:duration_p50_ms])

      {[locally], _meta} =
        Tests.list_test_cases(project.id, %{}, is_ci: false, preload: [:duration_p50_ms])

      # Then
      assert on_ci.duration_p50_ms == 1000.0
      assert on_ci.duration_sample_count == 5
      assert locally.duration_p50_ms == 50.0
      assert locally.duration_sample_count == 5
    end

    test "computes only the statistics the caller preloads" do
      # Given
      project = ProjectsFixtures.project_fixture()
      run_test_case(project, "testOne", [100, 100, 100, 100, 100, 100, 100, 1_000_000])

      # When
      {[test_case], _meta} = Tests.list_test_cases(project.id, %{}, preload: [:duration_p99_ms])

      # Then
      assert test_case.duration_p99_ms > 0
      assert test_case.duration_sample_count == 8
      assert is_nil(test_case.duration_p50_ms)
      assert is_nil(test_case.duration_p90_ms)
      assert is_nil(test_case.duration_avg_ms)
    end

    test "computes no durations for callers that ask for none" do
      # Given
      project = ProjectsFixtures.project_fixture()
      run_test_case(project, "testPlain", [100, 100, 100, 100, 100])

      # When
      {[test_case], _meta} = Tests.list_test_cases(project.id, %{})

      # Then
      assert is_nil(test_case.duration_p50_ms)
      assert is_nil(test_case.duration_sample_count)
    end

    test "computes durations for a caller that only orders by one" do
      # Given
      project = ProjectsFixtures.project_fixture()
      run_test_case(project, "testOutlier", [100, 100, 100, 100, 100, 100, 100, 1_000_000])

      # When
      {[test_case], _meta} =
        Tests.list_test_cases(project.id, %{
          order_by: [:duration_p50, :id],
          order_directions: [:desc_nulls_last, :asc]
        })

      # Then
      assert test_case.duration_p50_ms == 100.0
    end

    test "sorts unranked test cases last whichever way a column is sorted" do
      # Given
      project = ProjectsFixtures.project_fixture()
      run_test_case(project, "testFast", [100, 100, 100, 100, 100])
      run_test_case(project, "testSlow", [5000, 5000, 5000, 5000, 5000])
      run_test_case(project, "testUnranked", [9_999_999, 9_999_999])

      # When
      {slowest_first, _meta} =
        Tests.list_test_cases(project.id, %{
          order_by: [:duration_p50, :id],
          order_directions: [:desc_nulls_last, :asc]
        })

      {fastest_first, _meta} =
        Tests.list_test_cases(project.id, %{
          order_by: [:duration_p50, :id],
          order_directions: [:asc_nulls_last, :asc]
        })

      # Then
      assert Enum.map(slowest_first, & &1.name) == ["testSlow", "testFast", "testUnranked"]
      assert Enum.map(fastest_first, & &1.name) == ["testFast", "testSlow", "testUnranked"]
    end

    test "each duration column sorts on its own statistic" do
      # Given
      project = ProjectsFixtures.project_fixture()
      run_test_case(project, "testSteady", [900, 900, 900, 900, 900, 900, 900, 900])
      run_test_case(project, "testSpiky", [10, 10, 10, 10, 10, 10, 10, 100_000])

      order = fn field ->
        %{order_by: [field, :id], order_directions: [:desc_nulls_last, :asc]}
      end

      # When
      {by_median, _meta} = Tests.list_test_cases(project.id, order.(:duration_p50))
      {by_avg, _meta} = Tests.list_test_cases(project.id, order.(:duration_avg))
      {by_p99, _meta} = Tests.list_test_cases(project.id, order.(:duration_p99))

      # Then - the steady test is slower by median, the spiky one by mean and tail
      assert Enum.map(by_median, & &1.name) == ["testSteady", "testSpiky"]
      assert Enum.map(by_avg, & &1.name) == ["testSpiky", "testSteady"]
      assert Enum.map(by_p99, & &1.name) == ["testSpiky", "testSteady"]
    end

    defp run_test_case(project, name, durations, opts \\ []) do
      for duration <- durations do
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          is_ci: Keyword.get(opts, :is_ci, false),
          test_modules: [
            %{
              name: "DurationModule",
              status: "success",
              duration: duration,
              test_cases: [%{name: name, status: "success", duration: duration}]
            }
          ]
        )
      end
    end
  end

  describe "list_test_cases/2" do
    test "returns empty list when no test cases exist" do
      # Given
      project = ProjectsFixtures.project_fixture()

      # When
      {test_cases, meta} = Tests.list_test_cases(project.id, %{})

      # Then
      assert test_cases == []
      assert meta.total_count == 0
    end

    test "supports pagination" do
      # Given
      project = ProjectsFixtures.project_fixture()

      {:ok, _test_run} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          test_modules: [
            %{
              name: "TestModule",
              status: "success",
              duration: 1000,
              test_cases: [
                %{name: "testA", status: "success", duration: 100},
                %{name: "testB", status: "success", duration: 200},
                %{name: "testC", status: "success", duration: 300}
              ]
            }
          ]
        )

      # When
      {page1, meta} = Tests.list_test_cases(project.id, %{page: 1, page_size: 2})
      {page2, _meta2} = Tests.list_test_cases(project.id, %{page: 2, page_size: 2})

      # Then
      assert length(page1) == 2
      assert length(page2) == 1
      assert meta.total_count == 3
      assert meta.total_pages == 2
    end

    test "reports skipped test case pagination metadata past the first page" do
      # Given
      project = ProjectsFixtures.project_fixture()
      ran_at = NaiveDateTime.utc_now()

      test_cases =
        for index <- 1..501 do
          RunsFixtures.test_case_fixture(
            project_id: project.id,
            name: "skippedTest#{index}",
            state: "skipped",
            last_ran_at: ran_at,
            inserted_at: ran_at
          )
        end

      IngestRepo.insert_all(
        TestCase,
        Enum.map(test_cases, &TuistTestSupport.Utilities.insertable_attrs(&1))
      )

      attrs = %{
        filters: [%{field: :state, op: :==, value: "skipped"}],
        order_by: [:last_ran_at, :id],
        order_directions: [:desc, :asc],
        page_size: 500
      }

      # When
      {page1, meta1} = Tests.list_test_cases(project.id, Map.put(attrs, :page, 1))
      {page2, meta2} = Tests.list_test_cases(project.id, Map.put(attrs, :page, 2))

      # Then
      assert length(page1) == 500
      assert length(page2) == 1
      assert meta1.total_count == 501
      assert meta1.total_pages == 2
      assert meta1.has_next_page?
      refute meta2.has_next_page?
      assert meta2.has_previous_page?
    end

    test "supports sorting by last_duration" do
      # Given
      project = ProjectsFixtures.project_fixture()

      {:ok, _test_run} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          test_modules: [
            %{
              name: "TestModule",
              status: "success",
              duration: 1000,
              test_cases: [
                %{name: "slowTest", status: "success", duration: 500},
                %{name: "fastTest", status: "success", duration: 100},
                %{name: "mediumTest", status: "success", duration: 300}
              ]
            }
          ]
        )

      # When - sort by last_duration ascending
      {test_cases_asc, _meta} =
        Tests.list_test_cases(project.id, %{order_by: [:last_duration], order_directions: [:asc]})

      # Then
      assert Enum.at(test_cases_asc, 0).name == "fastTest"
      assert Enum.at(test_cases_asc, 2).name == "slowTest"

      # When - sort by last_duration descending
      {test_cases_desc, _meta} =
        Tests.list_test_cases(project.id, %{order_by: [:last_duration], order_directions: [:desc]})

      # Then
      assert Enum.at(test_cases_desc, 0).name == "slowTest"
      assert Enum.at(test_cases_desc, 2).name == "fastTest"
    end

    test "paginates deterministically when callers append `:id` as a tiebreaker" do
      # An automation sweep typically mutes many test cases at the same
      # ran_at timestamp. Callers must pass `:id` as a secondary sort key
      # so ClickHouse can't reshuffle tied rows between LIMIT/OFFSET pages.
      # This test pins down the contract for them.
      project = ProjectsFixtures.project_fixture()
      ran_at = NaiveDateTime.utc_now()

      test_cases =
        for i <- 1..10 do
          RunsFixtures.test_case_fixture(
            project_id: project.id,
            name: "tiedTest_#{i}",
            state: "muted",
            last_ran_at: ran_at,
            inserted_at: ran_at
          )
        end

      IngestRepo.insert_all(
        TestCase,
        Enum.map(test_cases, &TuistTestSupport.Utilities.insertable_attrs(&1))
      )

      attrs_base = %{
        filters: [%{field: :state, op: :==, value: "muted"}],
        order_by: [:last_ran_at, :id],
        order_directions: [:desc, :asc],
        page_size: 3
      }

      for_result =
        for page <- 1..4 do
          {rows, _meta} = Tests.list_test_cases(project.id, Map.put(attrs_base, :page, page))
          Enum.map(rows, & &1.id)
        end

      collected = List.flatten(for_result)

      assert length(collected) == 10
      assert length(Enum.uniq(collected)) == 10

      expected_ids = MapSet.new(test_cases, & &1.id)
      assert MapSet.new(collected) == expected_ids
    end

    test "preserves state when a new test run is ingested" do
      # Given
      project = ProjectsFixtures.project_fixture()

      {:ok, _test_run} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          test_modules: [
            %{
              name: "TestModule",
              status: "success",
              duration: 1000,
              test_cases: [
                %{name: "testOne", status: "success", duration: 100}
              ]
            }
          ]
        )

      {[test_case], _meta} = Tests.list_test_cases(project.id, %{})

      # When - mute the test case, then ingest a new test run
      {:ok, _} = Tests.update_test_case(test_case.id, %{state: "muted"})

      {:ok, _test_run2} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          test_modules: [
            %{
              name: "TestModule",
              status: "success",
              duration: 1000,
              test_cases: [
                %{name: "testOne", status: "success", duration: 200}
              ]
            }
          ]
        )

      # Then - the test case should still be muted
      {[updated_test_case], _meta} = Tests.list_test_cases(project.id, %{})
      assert updated_test_case.state == "muted"
    end

    test "matches nothing rather than raising on an unsupported state filter operator" do
      # Noora's option filter decodes its operator from the query string against
      # a whitelist that isn't narrowed to the filter's type, so a hand-edited
      # URL can put a comparison operator on the trait filter, which the
      # LiveView then rewrites to a `:state` filter keeping that operator. The
      # listing runs inside `assign_async`, so raising there would surface as an
      # empty table with a crashed task behind it.
      # Given
      project = ProjectsFixtures.project_fixture()
      test_case = RunsFixtures.test_case_fixture(project_id: project.id, name: "mutedTest", state: "muted")
      IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])

      # When / Then
      for op <- [:<, :>, :<=, :>=, :=~, :not_ilike, :empty, :not_empty] do
        {rows, meta} =
          Tests.list_test_cases(project.id, %{filters: [%{field: :state, op: op, value: "muted"}]})

        assert rows == []
        assert meta.total_count == 0
      end
    end

    test "honours negated state and is_flaky filters" do
      # The dashboard's option filter offers "is not" as well as "is", so these
      # reach `list_test_cases/3` as `:!=`. Resolving them as equality would
      # invert what the user asked for.
      # Given
      project = ProjectsFixtures.project_fixture()

      muted = RunsFixtures.test_case_fixture(project_id: project.id, name: "mutedTest", state: "muted")
      flaky = RunsFixtures.test_case_fixture(project_id: project.id, name: "flakyTest", is_flaky: true)
      plain = RunsFixtures.test_case_fixture(project_id: project.id, name: "plainTest")

      IngestRepo.insert_all(
        TestCase,
        Enum.map([muted, flaky, plain], &TuistTestSupport.Utilities.insertable_attrs(&1))
      )

      # When
      {not_muted, _meta} =
        Tests.list_test_cases(project.id, %{filters: [%{field: :state, op: :!=, value: "muted"}]})

      {not_flaky, _meta} =
        Tests.list_test_cases(project.id, %{filters: [%{field: :is_flaky, op: :!=, value: true}]})

      # Then
      assert not_muted |> Enum.map(& &1.name) |> Enum.sort() == ["flakyTest", "plainTest"]
      assert not_flaky |> Enum.map(& &1.name) |> Enum.sort() == ["mutedTest", "plainTest"]
    end

    test "preserves default state semantics for every supported control-plane filter" do
      project = ProjectsFixtures.project_fixture()

      plain = RunsFixtures.test_case_fixture(project_id: project.id, name: "plain")
      enabled = RunsFixtures.test_case_fixture(project_id: project.id, name: "enabled", state: "enabled")
      muted = RunsFixtures.test_case_fixture(project_id: project.id, name: "muted", state: "muted")
      skipped = RunsFixtures.test_case_fixture(project_id: project.id, name: "skipped", state: "skipped")
      flaky = RunsFixtures.test_case_fixture(project_id: project.id, name: "flaky", is_flaky: true)

      muted_flaky =
        RunsFixtures.test_case_fixture(
          project_id: project.id,
          name: "muted_flaky",
          state: "muted",
          is_flaky: true
        )

      IngestRepo.insert_all(
        TestCase,
        Enum.map(
          [plain, enabled, muted, skipped, flaky, muted_flaky],
          &TuistTestSupport.Utilities.insertable_attrs(&1)
        )
      )

      assert listed_test_case_names(project.id, [%{field: :state, op: :==, value: "enabled"}]) ==
               ~w(enabled flaky plain)

      assert listed_test_case_names(project.id, [%{field: :state, op: :!=, value: "enabled"}]) ==
               ~w(muted muted_flaky skipped)

      assert listed_test_case_names(project.id, [
               %{field: :state, op: :in, value: ["enabled", "muted"]}
             ]) ==
               ~w(enabled flaky muted muted_flaky plain)

      assert listed_test_case_names(project.id, [
               %{field: :state, op: :not_in, value: ["enabled", "muted"]}
             ]) == ["skipped"]

      assert listed_test_case_names(project.id, [%{field: :is_flaky, op: :==, value: true}]) ==
               ~w(flaky muted_flaky)

      assert listed_test_case_names(project.id, [%{field: :is_flaky, op: :==, value: false}]) ==
               ~w(enabled muted plain skipped)

      assert listed_test_case_names(project.id, [
               %{field: :state, op: :==, value: "muted"},
               %{field: :is_flaky, op: :==, value: true}
             ]) == ["muted_flaky"]
    end

    test "bounds the state preload probe before using the joined filter path" do
      project = ProjectsFixtures.project_fixture()
      inserted_at = NaiveDateTime.utc_now()

      state_rows =
        Enum.map(1..10_001, fn _index ->
          %{
            project_id: project.id,
            test_case_id: UUIDv7.generate(),
            state: "enabled",
            is_flaky: false,
            inserted_at: inserted_at
          }
        end)

      IngestRepo.insert_all(TestCaseState, state_rows)

      muted =
        RunsFixtures.test_case_fixture(
          project_id: project.id,
          name: "muted",
          state: "muted",
          inserted_at: NaiveDateTime.add(inserted_at, 1, :microsecond)
        )

      IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(muted)])

      assert listed_test_case_names(project.id, [%{field: :state, op: :==, value: "muted"}]) == ["muted"]
    end

    test "filters by the preloaded states of more test cases than ClickHouse accepts as separate HTTP fields" do
      project = ProjectsFixtures.project_fixture()
      inserted_at = NaiveDateTime.utc_now()

      state_rows =
        Enum.map(1..4_500, fn _index ->
          %{
            project_id: project.id,
            test_case_id: UUIDv7.generate(),
            state: "muted",
            is_flaky: false,
            inserted_at: inserted_at
          }
        end)

      IngestRepo.insert_all(TestCaseState, state_rows)

      muted =
        RunsFixtures.test_case_fixture(
          project_id: project.id,
          name: "muted",
          state: "muted",
          inserted_at: NaiveDateTime.add(inserted_at, 1, :microsecond)
        )

      IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(muted)])

      assert listed_test_case_names(project.id, [%{field: :state, op: :==, value: "muted"}]) == ["muted"]
      assert listed_test_case_names(project.id, [%{field: :state, op: :!=, value: "muted"}]) == []
    end

    test "lists only the latest version of each test case a state filter selects" do
      # Given
      project = ProjectsFixtures.project_fixture()
      inserted_at = NaiveDateTime.utc_now()

      versions =
        for {name, durations} <- [{"mutedA", [100, 300]}, {"mutedB", [700, 200]}],
            id = UUIDv7.generate(),
            {duration, offset} <- Enum.with_index(durations) do
          RunsFixtures.test_case_fixture(
            id: id,
            project_id: project.id,
            name: name,
            state: "muted",
            last_duration: duration,
            inserted_at: NaiveDateTime.add(inserted_at, offset, :microsecond)
          )
        end

      plain = RunsFixtures.test_case_fixture(project_id: project.id, name: "plain")

      # Separate inserts keep the versions in separate parts until a merge.
      for test_case <- [plain | versions] do
        IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])
      end

      attrs = %{
        filters: [%{field: :state, op: :==, value: "muted"}],
        order_by: [:name],
        order_directions: [:asc]
      }

      # When
      {rows, meta} = Tests.list_test_cases(project.id, attrs)
      {first_page, first_page_meta} = Tests.list_test_cases(project.id, Map.merge(attrs, %{page: 1, page_size: 1}))

      # Then
      assert Enum.map(rows, &{&1.name, &1.last_duration}) == [{"mutedA", 300}, {"mutedB", 200}]
      assert meta.total_count == 2
      assert Enum.map(first_page, & &1.name) == ["mutedA"]
      assert first_page_meta.total_count == 2
      assert first_page_meta.has_next_page?
    end

    test "plain Cargo outcomes preserve measured timing history, including real zero durations and timed Cargo cases" do
      project = ProjectsFixtures.project_fixture()

      for {scheme, duration, status} <- [
            {"test", 100, "success"},
            {"cargo test", 0, "failure"},
            {"cargo test · local", 0, "success"},
            {"test", 0, "success"},
            {"cargo nextest run · cargo test", 20, "success"},
            {"cargo test · ci", 60, "success"}
          ] do
        {:ok, _} =
          RunsFixtures.test_fixture(
            project_id: project.id,
            build_system: "cargo",
            scheme: scheme,
            status: status,
            test_modules: [
              %{
                name: "app::api",
                status: status,
                duration: 100,
                test_cases: [%{name: "integration", suite_name: "tests", status: status, duration: duration}]
              }
            ]
          )
      end

      {[test_case], _meta} = Tests.list_test_cases(project.id, %{})
      assert test_case.recent_durations == [60, 20, 0, 100]
      assert test_case.avg_duration == 45

      summary = Analytics.test_case_analytics_by_id(project.id, test_case.id)
      assert summary.total_count == 6
      assert summary.failed_count == 1
      assert summary.avg_duration == 45
      assert summary.p50_duration == 40

      duration = Analytics.test_case_run_duration_analytics(project.id)
      assert duration.total_average_duration == 45
    end

    test "Cargo duration migration keeps unsigned reports out of authoritative case history" do
      project = ProjectsFixtures.project_fixture()

      for {scheme, duration, submission_auth} <- [
            {"nextest", 100, "token"},
            {"nextest", 0, "token"},
            {"cargo test", 0, "token"},
            {"cargo test · local", 0, "token"},
            {"cargo test", 80, "token"},
            {"nextest", 999_999, "network_trusted"}
          ] do
        {:ok, _} =
          RunsFixtures.test_fixture(
            project_id: project.id,
            build_system: "cargo",
            scheme: scheme,
            submission_auth: submission_auth,
            test_modules: [
              %{
                name: "app::api",
                status: "success",
                duration: duration,
                test_cases: [%{name: "integration", suite_name: "tests", status: "success", duration: duration}]
              }
            ]
          )
      end

      assert %{rows: [[3, 60.0]]} =
               IngestRepo.query!(
                 """
                 SELECT uniqExactMerge(run_count), avgMerge(avg_duration)
                 FROM test_case_duration_daily_stats_per_case
                 WHERE project_id = {project_id:Int64}
                 """,
                 %{project_id: project.id}
               )
    end

    test "preserves state when an in-flight ingestion read the row before the mute" do
      # Ingestion snapshots the existing test case rows once per report and only
      # stamps `inserted_at` later, per module. A mute landing inside that window
      # used to be written with a lower version than the ingestion row carrying
      # the pre-mute value forward, so ReplacingMergeTree silently reverted it.
      # Given
      project = ProjectsFixtures.project_fixture()

      {:ok, _test_run} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          test_modules: [
            %{
              name: "TestModule",
              status: "success",
              duration: 1000,
              test_cases: [%{name: "testOne", status: "success", duration: 100}]
            }
          ]
        )

      TestCase.Buffer.flush()

      {[test_case], _meta} = Tests.list_test_cases(project.id, %{})

      stale_snapshot = %{
        test_case.id => %{
          id: test_case.id,
          recent_durations: test_case.recent_durations,
          is_flaky: test_case.is_flaky,
          last_ran_at_ci: test_case.last_ran_at_ci,
          last_ran_at_local: test_case.last_ran_at_local,
          inserted_at: test_case.inserted_at
        }
      }

      # When - an automation mutes the test case, and only then does the
      # in-flight report write the rows it built from the older snapshot
      {:ok, _} = Tests.update_test_case(test_case.id, %{state: "muted"})

      Tests.create_test_cases(
        project.id,
        [
          %{
            name: "testOne",
            module_name: "TestModule",
            suite_name: "",
            status: "success",
            duration: 200,
            ran_at: NaiveDateTime.utc_now(),
            is_flaky: false
          }
        ],
        stale_snapshot,
        is_ci: true
      )

      TestCase.Buffer.flush()

      # Then
      {[after_ingestion], _meta} = Tests.list_test_cases(project.id, %{})
      assert after_ingestion.state == "muted"
    end

    test "skipped/muted state filters bypass the 14-day active window" do
      # Skipped tests intentionally never run, so their `last_ran_at` doesn't
      # refresh. Without bypassing the active-window filter for state-based
      # quarantine queries, those tests would age out of the listing after 14
      # days and the CLI/Gradle plugin would silently start running them again.
      project = ProjectsFixtures.project_fixture()

      stale_ran_at =
        NaiveDateTime.utc_now() |> NaiveDateTime.add(-30, :day) |> NaiveDateTime.truncate(:microsecond)

      {:ok, _test_run} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          ran_at: stale_ran_at,
          test_modules: [
            %{
              name: "TestModule",
              status: "success",
              duration: 1000,
              test_cases: [
                %{name: "stale_skipped", status: "success", duration: 100},
                %{name: "stale_muted", status: "success", duration: 100}
              ]
            }
          ]
        )

      RunsFixtures.optimize_test_case_runs()

      # Resolve the seeded test_case rows by name (the test name search bypasses
      # the active window in `list_test_cases/3`, so this works even with stale
      # `last_ran_at`), then mark each one with the corresponding state.
      {seeded_cases, _} =
        Tests.list_test_cases(project.id, %{
          filters: [%{field: :name, op: :ilike_and, value: "stale_"}]
        })

      Enum.each(seeded_cases, fn tc ->
        new_state = if tc.name == "stale_skipped", do: "skipped", else: "muted"
        {:ok, _} = Tests.update_test_case(tc.id, %{state: new_state})
      end)

      RunsFixtures.optimize_test_case_runs()

      # Sanity check: with no quarantine filter, the stale rows are filtered out
      # by the default 14-day active window.
      {default_results, _} = Tests.list_test_cases(project.id, %{})
      assert default_results == []

      # state="skipped" must surface stale-skipped despite stale last_ran_at.
      {skipped_results, _} =
        Tests.list_test_cases(project.id, %{
          filters: [%{field: :state, op: :==, value: "skipped"}]
        })

      assert Enum.map(skipped_results, & &1.name) == ["stale_skipped"]

      # state="muted" must surface stale-muted despite stale last_ran_at.
      {muted_results, _} =
        Tests.list_test_cases(project.id, %{
          filters: [%{field: :state, op: :==, value: "muted"}]
        })

      assert Enum.map(muted_results, & &1.name) == ["stale_muted"]

      # The legacy `quarantined=true` shortcut (`state IN ["muted", "skipped"]`)
      # also bypasses the window.
      {quarantined_results, _} =
        Tests.list_test_cases(project.id, %{
          filters: [%{field: :state, op: :in, value: ["muted", "skipped"]}]
        })

      assert quarantined_results |> Enum.map(& &1.name) |> Enum.sort() == [
               "stale_muted",
               "stale_skipped"
             ]
    end

    test "is_ci scopes the trailing active window via denormalized last_ran_at_ci/local" do
      # Locks down the CI/Local active-window path that reads the denormalized
      # columns on test_cases instead of joining test_case_runs. A test that
      # only ever ran locally must be excluded when is_ci=true and vice versa,
      # even though both share the same `last_ran_at`.
      project = ProjectsFixtures.project_fixture()
      ran_at = NaiveDateTime.utc_now()

      {:ok, _ci_run} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          is_ci: true,
          ran_at: ran_at,
          test_modules: [
            %{
              name: "M",
              status: "success",
              duration: 100,
              test_cases: [%{name: "ran_in_ci", status: "success", duration: 100}]
            }
          ]
        )

      {:ok, _local_run} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          is_ci: false,
          ran_at: ran_at,
          test_modules: [
            %{
              name: "M",
              status: "success",
              duration: 100,
              test_cases: [%{name: "ran_locally", status: "success", duration: 100}]
            }
          ]
        )

      RunsFixtures.optimize_test_case_runs()

      {ci_results, _} = Tests.list_test_cases(project.id, %{}, is_ci: true)
      {local_results, _} = Tests.list_test_cases(project.id, %{}, is_ci: false)
      {any_results, _} = Tests.list_test_cases(project.id, %{}, is_ci: nil)

      assert Enum.map(ci_results, & &1.name) == ["ran_in_ci"]
      assert Enum.map(local_results, & &1.name) == ["ran_locally"]
      assert any_results |> Enum.map(& &1.name) |> Enum.sort() == ["ran_in_ci", "ran_locally"]
    end
  end

  describe "get_test_case_by_id/1" do
    test "returns {:ok, test_case} when test case exists" do
      # Given
      project = ProjectsFixtures.project_fixture()

      {:ok, _test_run} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          test_modules: [
            %{
              name: "TestModule",
              status: "success",
              duration: 1000,
              test_suites: [
                %{name: "TestSuite", status: "success", duration: 500}
              ],
              test_cases: [
                %{name: "testOne", test_suite_name: "TestSuite", status: "success", duration: 100}
              ]
            }
          ]
        )

      {[test_case], _meta} = Tests.list_test_cases(project.id, %{})

      # When
      result = Tests.get_test_case_by_id(test_case.id)

      # Then
      assert {:ok, found_test_case} = result
      assert found_test_case.id == test_case.id
      assert found_test_case.name == "testOne"
      assert found_test_case.module_name == "TestModule"
      assert found_test_case.suite_name == "TestSuite"
    end

    test "returns {:error, :not_found} when test case does not exist" do
      # Given
      non_existent_id = UUIDv7.generate()

      # When
      result = Tests.get_test_case_by_id(non_existent_id)

      # Then
      assert result == {:error, :not_found}
    end
  end

  describe "list_test_case_run_arguments/1" do
    test "preloads the arguments of more test case runs than fit in one ClickHouse parameter" do
      # Given
      test_case_run = RunsFixtures.test_case_run_fixture()
      argument_id = UUIDv7.generate()

      IngestRepo.insert_all(Tuist.Tests.TestCaseRunArgument, [
        %{
          id: argument_id,
          test_case_run_id: test_case_run.id,
          name: "iPhone",
          status: "success",
          duration: 100,
          inserted_at: NaiveDateTime.utc_now()
        }
      ])

      test_case_runs = [
        %TestCaseRun{id: test_case_run.id} | Enum.map(1..4_000, fn _ -> %TestCaseRun{id: UUIDv7.generate()} end)
      ]

      # When
      [preloaded | others] =
        ClickHouseRepo.preload(test_case_runs, arguments: &Tests.list_test_case_run_arguments/1)

      # Then
      assert [%{id: ^argument_id, name: "iPhone"}] = preloaded.arguments
      assert Enum.all?(others, &(&1.arguments == []))
    end
  end

  describe "create_test/1 with parameterized test arguments" do
    test "creates argument records with failures and repetitions" do
      # Given
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account

      test_attrs = %{
        id: UUIDv7.generate(),
        project_id: project.id,
        account_id: account.id,
        duration: 3000,
        status: "failure",
        model_identifier: "Mac15,6",
        macos_version: "14.0",
        xcode_version: "15.0",
        git_branch: "main",
        git_commit_sha: "abc123",
        ran_at: NaiveDateTime.utc_now(),
        is_ci: false,
        test_modules: [
          %{
            name: "ParameterizedModule",
            status: "failure",
            duration: 3000,
            test_cases: [
              %{
                name: "parameterized(value:)",
                test_suite_name: "MySuite",
                status: "failure",
                duration: 1500,
                arguments: [
                  %{
                    name: ".hello",
                    status: "success",
                    duration: 400
                  },
                  %{
                    name: ".failing",
                    status: "failure",
                    duration: 600,
                    failures: [
                      %{
                        message: "Expected true but got false",
                        path: "Tests/ParamTests.swift",
                        line_number: 25,
                        issue_type: "assertion_failure"
                      }
                    ],
                    repetitions: [
                      %{repetition_number: 1, name: "First Run", status: "failure", duration: 300},
                      %{repetition_number: 2, name: "Retry 1", status: "failure", duration: 300}
                    ]
                  },
                  %{
                    name: ".world",
                    status: "success",
                    duration: 500
                  }
                ]
              }
            ]
          }
        ]
      }

      # When
      {:ok, test} = Tests.create_test(test_attrs)

      # Then
      assert test.status == "failure"

      {test_cases, _meta} =
        Tests.list_test_case_runs(
          %{filters: [%{field: :test_run_id, op: :==, value: test.id}]},
          preload: [arguments: [:failures, :repetitions]]
        )

      assert length(test_cases) == 1
      test_case_run = hd(test_cases)
      assert test_case_run.name == "parameterized(value:)"
      assert length(test_case_run.arguments) == 3

      hello_arg = Enum.find(test_case_run.arguments, &(&1.name == ".hello"))
      assert hello_arg.status == "success"
      assert hello_arg.failures == []
      assert hello_arg.repetitions == []

      failing_arg = Enum.find(test_case_run.arguments, &(&1.name == ".failing"))
      assert failing_arg.status == "failure"
      assert length(failing_arg.failures) == 1
      assert hd(failing_arg.failures).message == "Expected true but got false"
      assert hd(failing_arg.failures).path == "Tests/ParamTests.swift"
      assert hd(failing_arg.failures).line_number == 25
      assert length(failing_arg.repetitions) == 2

      world_arg = Enum.find(test_case_run.arguments, &(&1.name == ".world"))
      assert world_arg.status == "success"
    end

    test "creates test without arguments when none provided" do
      # Given
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account

      test_attrs = %{
        id: UUIDv7.generate(),
        project_id: project.id,
        account_id: account.id,
        duration: 1000,
        status: "success",
        model_identifier: "Mac15,6",
        macos_version: "14.0",
        xcode_version: "15.0",
        git_branch: "main",
        git_commit_sha: "abc123",
        ran_at: NaiveDateTime.utc_now(),
        is_ci: false,
        test_modules: [
          %{
            name: "RegularModule",
            status: "success",
            duration: 1000,
            test_cases: [
              %{
                name: "testRegular",
                status: "success",
                duration: 500
              }
            ]
          }
        ]
      }

      # When
      {:ok, test} = Tests.create_test(test_attrs)

      # Then
      {test_cases, _meta} =
        Tests.list_test_case_runs(
          %{filters: [%{field: :test_run_id, op: :==, value: test.id}]},
          preload: [arguments: [:failures, :repetitions]]
        )

      assert length(test_cases) == 1
      assert hd(test_cases).arguments == []
    end

    test "persists failures across multiple arguments" do
      # Given
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account

      test_attrs = %{
        id: UUIDv7.generate(),
        project_id: project.id,
        account_id: account.id,
        duration: 2000,
        status: "failure",
        model_identifier: "Mac15,6",
        macos_version: "14.0",
        xcode_version: "15.0",
        git_branch: "main",
        git_commit_sha: "abc123",
        ran_at: NaiveDateTime.utc_now(),
        is_ci: false,
        test_modules: [
          %{
            name: "ParamModule",
            status: "failure",
            duration: 2000,
            test_cases: [
              %{
                name: "paramTest(input:)",
                test_suite_name: "Suite",
                status: "failure",
                duration: 1000,
                arguments: [
                  %{
                    name: ".case1",
                    status: "failure",
                    duration: 500,
                    failures: [
                      %{message: "Failure 1", path: "Test.swift", line_number: 10, issue_type: "assertion_failure"},
                      %{message: "Failure 2", path: "Test.swift", line_number: 15, issue_type: "assertion_failure"}
                    ]
                  },
                  %{
                    name: ".case2",
                    status: "failure",
                    duration: 500,
                    failures: [
                      %{message: "Failure 3", path: "Test.swift", line_number: 20, issue_type: "assertion_failure"}
                    ]
                  }
                ]
              }
            ]
          }
        ]
      }

      # When
      {:ok, test} = Tests.create_test(test_attrs)

      # Then
      {test_cases, _meta} =
        Tests.list_test_case_runs(
          %{filters: [%{field: :test_run_id, op: :==, value: test.id}]},
          preload: [arguments: [:failures]]
        )

      assert length(test_cases) == 1
      test_case_run = hd(test_cases)
      assert length(test_case_run.arguments) == 2

      case1 = Enum.find(test_case_run.arguments, &(&1.name == ".case1"))
      assert length(case1.failures) == 2
      failure_messages = case1.failures |> Enum.map(& &1.message) |> Enum.sort()
      assert failure_messages == ["Failure 1", "Failure 2"]

      case2 = Enum.find(test_case_run.arguments, &(&1.name == ".case2"))
      assert length(case2.failures) == 1
      assert hd(case2.failures).message == "Failure 3"
    end
  end

  describe "create_test/1 with repetitions (flaky tests)" do
    test "marks test case as flaky when repetitions have mixed results but final success" do
      # Given
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account

      test_attrs = %{
        id: UUIDv7.generate(),
        project_id: project.id,
        account_id: account.id,
        duration: 2000,
        status: "success",
        model_identifier: "Mac15,6",
        macos_version: "14.0",
        xcode_version: "15.0",
        git_branch: "main",
        git_commit_sha: "abc123",
        ran_at: NaiveDateTime.utc_now(),
        is_ci: true,
        test_modules: [
          %{
            name: "FlakyTestModule",
            status: "success",
            duration: 2000,
            test_cases: [
              %{
                name: "testFlakyExample",
                status: "success",
                duration: 1000,
                repetitions: [
                  %{
                    repetition_number: 1,
                    name: "First Run",
                    status: "failure",
                    duration: 400
                  },
                  %{
                    repetition_number: 2,
                    name: "Retry 1",
                    status: "success",
                    duration: 600
                  }
                ],
                failures: [
                  %{
                    message: "Flaky assertion failed",
                    path: "/path/to/test.swift",
                    line_number: 10,
                    issue_type: "assertion"
                  }
                ]
              }
            ]
          }
        ]
      }

      # When
      {:ok, test} = Tests.create_test(test_attrs)

      # Then - test run should be marked as flaky with original status preserved
      assert test.status == "success"
      assert test.is_flaky == true

      {test_cases, _meta} =
        Tests.list_test_case_runs(%{
          filters: [%{field: :test_run_id, op: :==, value: test.id}]
        })

      assert length(test_cases) == 1
      flaky_case = hd(test_cases)
      assert flaky_case.name == "testFlakyExample"
      assert flaky_case.status == "success"
      assert flaky_case.is_flaky == true
    end

    test "ingests a flaky run for a muted test case" do
      # A muted test case has only state rows in the projection, so `is_flaky`
      # is null on every one of them. Ingestion reads that flag back to decide
      # whether this run is the one that newly flags the test, and a null there
      # used to reach `not existing_is_flaky` and raise, failing the whole
      # report. Muting a flaky test and having it run flaky again is the most
      # ordinary sequence there is, so this has to survive it.
      # Given
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account

      report = fn ->
        %{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 2000,
          status: "success",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          test_modules: [
            %{
              name: "FlakyTestModule",
              status: "success",
              duration: 2000,
              test_cases: [
                %{
                  name: "testFlakyExample",
                  status: "success",
                  duration: 1000,
                  repetitions: [
                    %{repetition_number: 1, name: "First Run", status: "failure", duration: 400},
                    %{repetition_number: 2, name: "Retry 1", status: "success", duration: 600}
                  ]
                }
              ]
            }
          ]
        }
      end

      {:ok, _} = Tests.create_test(report.())

      {[test_case], _meta} =
        Tests.list_test_cases(project.id, %{filters: [%{field: :name, op: :==, value: "testFlakyExample"}]})

      {:ok, _} = Tests.update_test_case(test_case.id, %{state: "muted"})

      # When / Then
      assert {:ok, _} = Tests.create_test(report.())

      {:ok, reloaded} = Tests.get_test_case_by_id(test_case.id)
      assert reloaded.state == "muted"
    end

    test "marks test_case_run as flaky but not test_case for non-CI runs with repetitions" do
      # Given
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account

      test_attrs = %{
        id: UUIDv7.generate(),
        project_id: project.id,
        account_id: account.id,
        duration: 2000,
        status: "success",
        model_identifier: "Mac15,6",
        macos_version: "14.0",
        xcode_version: "15.0",
        git_branch: "main",
        git_commit_sha: "abc123",
        ran_at: NaiveDateTime.utc_now(),
        is_ci: false,
        test_modules: [
          %{
            name: "FlakyTestModule",
            status: "success",
            duration: 2000,
            test_cases: [
              %{
                name: "testFlakyNonCI",
                status: "success",
                duration: 1000,
                repetitions: [
                  %{
                    repetition_number: 1,
                    name: "First Run",
                    status: "failure",
                    duration: 400
                  },
                  %{
                    repetition_number: 2,
                    name: "Retry 1",
                    status: "success",
                    duration: 600
                  }
                ]
              }
            ]
          }
        ]
      }

      # When
      {:ok, test} = Tests.create_test(test_attrs)

      # Then - test run should NOT be marked as flaky for non-CI
      assert test.status == "success"
      assert test.is_flaky == false

      {test_case_runs, _meta} =
        Tests.list_test_case_runs(%{
          filters: [%{field: :test_run_id, op: :==, value: test.id}]
        })

      assert length(test_case_runs) == 1
      flaky_run = hd(test_case_runs)
      assert flaky_run.name == "testFlakyNonCI"
      assert flaky_run.status == "success"
      # TestCaseRun should still be marked as flaky based on repetitions
      assert flaky_run.is_flaky == true

      # But TestCase should NOT be marked as flaky (non-CI run)
      {:ok, test_case} = Tests.get_test_case_by_id(flaky_run.test_case_id)
      assert test_case.is_flaky == false
    end

    test "non-CI run does not clear existing flaky flag set by CI run" do
      # Given - first a CI run marks a test case as flaky
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account

      ci_test_attrs = %{
        id: UUIDv7.generate(),
        project_id: project.id,
        account_id: account.id,
        duration: 2000,
        status: "success",
        model_identifier: "Mac15,6",
        macos_version: "14.0",
        xcode_version: "15.0",
        git_branch: "main",
        git_commit_sha: "abc123",
        ran_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -3600),
        is_ci: true,
        test_modules: [
          %{
            name: "FlakyTestModule",
            status: "success",
            duration: 2000,
            test_cases: [
              %{
                name: "testFlakyPreserved",
                status: "success",
                duration: 1000,
                repetitions: [
                  %{repetition_number: 1, name: "First Run", status: "failure", duration: 400},
                  %{repetition_number: 2, name: "Retry 1", status: "success", duration: 600}
                ]
              }
            ]
          }
        ]
      }

      {:ok, ci_test} = Tests.create_test(ci_test_attrs)

      # Get the test case ID from the CI run
      {ci_test_case_runs, _meta} =
        Tests.list_test_case_runs(%{
          filters: [%{field: :test_run_id, op: :==, value: ci_test.id}]
        })

      ci_run = hd(ci_test_case_runs)
      test_case_id = ci_run.test_case_id

      # Manually mark the test case as flaky (simulating what the FlakyThresholdCheckWorker would do)
      {:ok, _} = Tests.update_test_case(test_case_id, %{is_flaky: true})

      # Verify TestCase is marked as flaky
      {:ok, test_case_after_ci} = Tests.get_test_case_by_id(test_case_id)
      assert test_case_after_ci.is_flaky == true

      # Now a non-CI run for the same test case (not flaky this time)
      non_ci_test_attrs = %{
        id: UUIDv7.generate(),
        project_id: project.id,
        account_id: account.id,
        duration: 1000,
        status: "success",
        model_identifier: "Mac15,6",
        macos_version: "14.0",
        xcode_version: "15.0",
        git_branch: "main",
        git_commit_sha: "def456",
        ran_at: NaiveDateTime.utc_now(),
        is_ci: false,
        test_modules: [
          %{
            name: "FlakyTestModule",
            status: "success",
            duration: 1000,
            test_cases: [
              %{
                name: "testFlakyPreserved",
                status: "success",
                duration: 500
              }
            ]
          }
        ]
      }

      {:ok, _non_ci_test} = Tests.create_test(non_ci_test_attrs)

      # TestCase should STILL be marked as flaky (non-CI run should not clear it)
      {:ok, test_case_after_non_ci} = Tests.get_test_case_by_id(test_case_id)
      assert test_case_after_non_ci.is_flaky == true
    end

    test "keeps test case as success when all repetitions pass" do
      # Given
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account

      test_attrs = %{
        id: UUIDv7.generate(),
        project_id: project.id,
        account_id: account.id,
        duration: 2000,
        status: "success",
        model_identifier: "Mac15,6",
        macos_version: "14.0",
        xcode_version: "15.0",
        git_branch: "main",
        git_commit_sha: "abc123",
        ran_at: NaiveDateTime.utc_now(),
        is_ci: true,
        test_modules: [
          %{
            name: "StableTestModule",
            status: "success",
            duration: 2000,
            test_cases: [
              %{
                name: "testStableExample",
                status: "success",
                duration: 1000,
                repetitions: [
                  %{
                    repetition_number: 1,
                    name: "First Run",
                    status: "success",
                    duration: 500
                  },
                  %{
                    repetition_number: 2,
                    name: "Retry 1",
                    status: "success",
                    duration: 500
                  }
                ]
              }
            ]
          }
        ]
      }

      # When
      {:ok, test} = Tests.create_test(test_attrs)

      # Then
      {test_cases, _meta} =
        Tests.list_test_case_runs(%{
          filters: [%{field: :test_run_id, op: :==, value: test.id}]
        })

      assert length(test_cases) == 1
      stable_case = hd(test_cases)
      assert stable_case.name == "testStableExample"
      assert stable_case.status == "success"
    end

    test "keeps test case as failure when final result is failure" do
      # Given
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account

      test_attrs = %{
        id: UUIDv7.generate(),
        project_id: project.id,
        account_id: account.id,
        duration: 2000,
        status: "failure",
        model_identifier: "Mac15,6",
        macos_version: "14.0",
        xcode_version: "15.0",
        git_branch: "main",
        git_commit_sha: "abc123",
        ran_at: NaiveDateTime.utc_now(),
        is_ci: true,
        test_modules: [
          %{
            name: "FailingTestModule",
            status: "failure",
            duration: 2000,
            test_cases: [
              %{
                name: "testAlwaysFails",
                status: "failure",
                duration: 1000,
                repetitions: [
                  %{
                    repetition_number: 1,
                    name: "First Run",
                    status: "failure",
                    duration: 500
                  },
                  %{
                    repetition_number: 2,
                    name: "Retry 1",
                    status: "failure",
                    duration: 500
                  }
                ],
                failures: [
                  %{
                    message: "Always fails",
                    path: "/path/to/test.swift",
                    line_number: 20,
                    issue_type: "assertion"
                  }
                ]
              }
            ]
          }
        ]
      }

      # When
      {:ok, test} = Tests.create_test(test_attrs)

      # Then
      {test_cases, _meta} =
        Tests.list_test_case_runs(%{
          filters: [%{field: :test_run_id, op: :==, value: test.id}]
        })

      assert length(test_cases) == 1
      failed_case = hd(test_cases)
      assert failed_case.name == "testAlwaysFails"
      assert failed_case.status == "failure"
    end

    test "creates test without repetitions and keeps original status" do
      # Given
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account

      test_attrs = %{
        id: UUIDv7.generate(),
        project_id: project.id,
        account_id: account.id,
        duration: 1000,
        status: "success",
        model_identifier: "Mac15,6",
        macos_version: "14.0",
        xcode_version: "15.0",
        git_branch: "main",
        git_commit_sha: "abc123",
        ran_at: NaiveDateTime.utc_now(),
        is_ci: true,
        test_modules: [
          %{
            name: "NormalTestModule",
            status: "success",
            duration: 1000,
            test_cases: [
              %{
                name: "testNormal",
                status: "success",
                duration: 500
              }
            ]
          }
        ]
      }

      # When
      {:ok, test} = Tests.create_test(test_attrs)

      # Then
      {test_cases, _meta} =
        Tests.list_test_case_runs(%{
          filters: [%{field: :test_run_id, op: :==, value: test.id}]
        })

      assert length(test_cases) == 1
      normal_case = hd(test_cases)
      assert normal_case.name == "testNormal"
      assert normal_case.status == "success"
    end
  end

  describe "list_test_case_runs/1 with flaky filter" do
    test "filters by is_flaky" do
      # Given
      {:ok, test} =
        RunsFixtures.test_fixture(
          test_modules: [
            %{
              name: "TestModule",
              status: "success",
              duration: 1000,
              test_cases: [
                %{name: "successTest", status: "success", duration: 100},
                %{name: "failureTest", status: "failure", duration: 200},
                %{
                  name: "flakyTest",
                  status: "success",
                  duration: 300,
                  repetitions: [
                    %{repetition_number: 1, name: "First Run", status: "failure", duration: 150},
                    %{repetition_number: 2, name: "Retry 1", status: "success", duration: 150}
                  ]
                }
              ]
            }
          ]
        )

      # When
      {test_cases, _meta} =
        Tests.list_test_case_runs(%{
          filters: [
            %{field: :test_run_id, op: :==, value: test.id},
            %{field: :is_flaky, op: :==, value: true}
          ]
        })

      # Then
      assert length(test_cases) == 1
      assert hd(test_cases).name == "flakyTest"
      assert hd(test_cases).is_flaky == true
    end
  end

  describe "default branch classification" do
    test "records whether each run happened on the project's default branch" do
      # Given
      project = ProjectsFixtures.project_fixture()

      # When
      {:ok, on_default} = run_on_branch(project, project.default_branch)
      {:ok, on_feature} = run_on_branch(project, "omarb/fix-collisions")

      # Then
      assert classification_for(on_default) == true
      assert classification_for(on_feature) == false
    end

    test "follows the project's own default branch rather than assuming main" do
      # Given
      {:ok, project} = Tuist.Projects.update_project(ProjectsFixtures.project_fixture(), %{default_branch: "master"})

      # When
      {:ok, on_master} = run_on_branch(project, "master")
      {:ok, on_main} = run_on_branch(project, "main")

      # Then
      assert classification_for(on_master) == true
      assert classification_for(on_main) == false
    end

    test "keeps the classification when a run is corrected as flaky" do
      # Given - the correction reinserts the whole row, so a column it forgot to
      # carry would come back as the `false` default and move the run off the
      # default branch after the fact.
      project = ProjectsFixtures.project_fixture()
      commit_sha = "flaky_default_branch_#{System.unique_integer([:positive])}"

      test_modules = fn status ->
        [
          %{
            name: "TestModule",
            status: status,
            duration: 500,
            test_cases: [%{name: "testSomething", status: status, duration: 250}]
          }
        ]
      end

      {:ok, failed_test} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_commit_sha: commit_sha,
          git_branch: project.default_branch,
          actor_account_id: project.account_id,
          claimed_actor_id: "developer-123",
          submission_auth: "token",
          scheme: "App",
          is_ci: true,
          status: "failure",
          test_modules: test_modules.("failure")
        )

      assert classification_for(failed_test) == true

      {:ok, _successful_test} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_commit_sha: commit_sha,
          git_branch: project.default_branch,
          scheme: "App",
          is_ci: true,
          status: "success",
          test_modules: test_modules.("success")
        )

      assert [correction_job] = all_enqueued(worker: CorrectTestCaseRunFlakyStateWorker)

      # When
      assert :ok = perform_job(CorrectTestCaseRunFlakyStateWorker, correction_job.args, meta: correction_job.meta)

      # The original and corrected versions can still be in separate parts.
      assert {[%{is_flaky: true}], %{total_count: 1}} =
               Tests.list_test_case_runs(%{
                 filters: [
                   %{field: :project_id, op: :==, value: project.id},
                   %{field: :claimed_actor_id, op: :==, value: "developer-123"}
                 ]
               })

      RunsFixtures.optimize_test_case_runs()

      # Then
      {[corrected_run], _meta} =
        Tests.list_test_case_runs(%{
          filters: [%{field: :test_run_id, op: :==, value: failed_test.id}]
        })

      assert corrected_run.is_flaky
      assert corrected_run.is_default_branch == true
      assert corrected_run.actor_account_id == project.account_id
      assert corrected_run.claimed_actor_id == "developer-123"
      assert corrected_run.submission_auth == "token"
    end

    test "a correction reclassifies a run the column predates instead of copying its stale value" do
      # A run written before `is_default_branch` existed carries the column's
      # `false` default even though its branch is the default one. The aggregates
      # seeded such rows by comparing `git_branch`, so if a correction copied the
      # stale column forward the branch-filtered views would discard it and the
      # run would never be seen to become flaky.
      project = ProjectsFixtures.project_fixture()
      commit_sha = "#{System.unique_integer([:positive])}"
      test_case_id = UUIDv7.generate()
      run_id = UUIDv7.generate()

      RunsFixtures.test_case_fixture(project_id: project.id, id: test_case_id, name: "legacy")

      RunsFixtures.test_case_run_fixture(
        id: run_id,
        project_id: project.id,
        test_case_id: test_case_id,
        git_branch: project.default_branch,
        git_commit_sha: commit_sha,
        is_ci: true,
        status: "failure",
        is_flaky: false,
        is_default_branch: false
      )

      Repo.insert!(%TestCaseRunFlakyCorrection{
        test_case_run_id: run_id,
        project_id: project.id,
        test_case_id: test_case_id,
        git_commit_sha: commit_sha,
        state: "pending",
        inserted_at: DateTime.truncate(DateTime.utc_now(), :second),
        updated_at: DateTime.truncate(DateTime.utc_now(), :second)
      })

      # When
      assert :ok = Tests.apply_test_case_run_flaky_corrections([run_id])
      RunsFixtures.optimize_test_case_runs()

      # Then
      # The correction is a second physical row for the same logical run, which is
      # what `report_test_case_run_multiplicity/3` bounds at two; the later one is
      # the correction.
      {runs, _meta} =
        Tests.list_test_case_runs(%{filters: [%{field: :test_case_id, op: :==, value: test_case_id}]})

      corrected_run = Enum.max_by(runs, & &1.inserted_at, NaiveDateTime)

      assert corrected_run.is_flaky
      assert corrected_run.is_default_branch == true

      # The row being reclassified is only half of it: the point is that the
      # branch-filtered aggregate now sees the correction rather than sitting on
      # its pre-correction state.
      %{rows: [[flaky_run_count]]} =
        IngestRepo.query!(
          """
          SELECT sumMerge(flaky_run_count)
          FROM test_case_run_daily_stats_per_case_default_branch
          WHERE project_id = {project_id:Int64} AND test_case_id = {test_case_id:UUID}
          """,
          %{project_id: project.id, test_case_id: test_case_id}
        )

      assert flaky_run_count >= 1
    end

    defp run_on_branch(project, git_branch) do
      RunsFixtures.test_fixture(
        project_id: project.id,
        account_id: project.account_id,
        git_branch: git_branch,
        test_modules: [
          %{
            name: "TestModule",
            status: "success",
            duration: 500,
            test_cases: [%{name: "testSomething", status: "success", duration: 250}]
          }
        ]
      )
    end

    defp classification_for(test_run) do
      {[run], _meta} =
        Tests.list_test_case_runs(%{
          filters: [%{field: :test_run_id, op: :==, value: test_run.id}]
        })

      run.is_default_branch
    end
  end

  describe "cross-run flaky detection" do
    test "does not mark a failure as flaky when the test only failed before on the commit" do
      project = ProjectsFixtures.project_fixture()
      commit_sha = "repeated_failure_#{System.unique_integer([:positive])}"

      failing_run = fn ->
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_commit_sha: commit_sha,
          scheme: "App",
          is_ci: true,
          status: "failure",
          test_modules: [
            %{
              name: "TestModule",
              status: "failure",
              duration: 500,
              test_cases: [%{name: "testBroken", status: "failure", duration: 250}]
            }
          ]
        )
      end

      {:ok, _first_test} = failing_run.()
      {:ok, second_test} = failing_run.()

      {[second_run], _meta} =
        Tests.list_test_case_runs(%{
          filters: [%{field: :test_run_id, op: :==, value: second_test.id}]
        })

      refute second_run.is_flaky
      refute second_test.is_flaky
    end

    test "flags every failure of a run with more failures than fit in one lookup" do
      project = ProjectsFixtures.project_fixture()
      commit_sha = "many_failures_#{System.unique_integer([:positive])}"
      test_case_count = 5_000

      run_with_status = fn status ->
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_commit_sha: commit_sha,
          scheme: "App",
          is_ci: true,
          status: status,
          test_modules: [
            %{
              name: "TestModule",
              status: status,
              duration: 500,
              test_cases: for(i <- 1..test_case_count, do: %{name: "test#{i}", status: status, duration: 1})
            }
          ]
        )
      end

      {:ok, _passing_test} = run_with_status.("success")
      {:ok, failing_test} = run_with_status.("failure")

      assert {:ok, %{is_flaky: true}} = Tests.get_test(failing_test.id)

      assert ClickHouseRepo.aggregate(
               from(tcr in TestCaseRun,
                 where: tcr.test_run_id == ^failing_test.id and tcr.is_flaky == true
               ),
               :count
             ) == test_case_count
    end

    test "corrects every matching case when a passing cohort exceeds one historical lookup" do
      project = ProjectsFixtures.project_fixture()
      commit_sha = "many_passing_cases_#{System.unique_integer([:positive])}"

      run_with_status = fn status, count ->
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_commit_sha: commit_sha,
          scheme: "App",
          is_ci: true,
          status: status,
          test_modules: [
            %{
              name: "Tests",
              status: status,
              duration: 500,
              test_cases: for(index <- 1..count, do: %{name: "test#{index}", status: status, duration: 1})
            }
          ]
        )
      end

      {:ok, failed_test} = run_with_status.("failure", 5_002)
      {:ok, _successful_test} = run_with_status.("success", 5_001)

      expected_ids =
        ClickHouseRepo.all(
          from(tcr in TestCaseRun, where: tcr.test_run_id == ^failed_test.id and tcr.name != "test5002", select: tcr.id)
        )

      corrections = Repo.all(TestCaseRunFlakyCorrection)
      assert length(corrections) == 5_001
      assert MapSet.new(corrections, & &1.test_case_run_id) == MapSet.new(expected_ids)

      jobs = all_enqueued(worker: CorrectTestCaseRunFlakyStateWorker)
      enqueued_ids = Enum.flat_map(jobs, & &1.meta["test_case_run_ids"])
      assert length(enqueued_ids) == 5_001
      assert MapSet.new(enqueued_ids) == MapSet.new(expected_ids)
    end

    test "enqueues every historical failure when corrections exceed PostgreSQL's parameter limit" do
      project = ProjectsFixtures.project_fixture()
      commit_sha = "many_corrections_#{System.unique_integer([:positive])}"

      run_with_status = fn status ->
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_commit_sha: commit_sha,
          scheme: "App",
          is_ci: true,
          status: status,
          test_modules: [
            %{
              name: "TestModule",
              status: status,
              duration: 500,
              test_cases: [%{name: "testSomething", status: status, duration: 250}]
            }
          ]
        )
      end

      {:ok, failed_test} = run_with_status.("failure")

      failed_run =
        ClickHouseRepo.one!(from(tcr in TestCaseRun, where: tcr.test_run_id == ^failed_test.id))

      historical_runs =
        for _ <- 1..11_489 do
          failed_run
          |> Map.take(TestCaseRun.__schema__(:fields))
          |> Map.merge(%{id: UUIDv7.generate(), test_run_id: UUIDv7.generate(), test_module_run_id: UUIDv7.generate()})
        end

      TestCaseRun.Buffer.insert_all(historical_runs)
      expected_run_ids = MapSet.new([failed_run.id | Enum.map(historical_runs, & &1.id)])

      assert {:ok, _successful_test} = run_with_status.("success")

      corrections = Repo.all(TestCaseRunFlakyCorrection)
      assert MapSet.new(corrections, & &1.test_case_run_id) == expected_run_ids

      assert Enum.all?(corrections, fn correction ->
               correction.project_id == project.id and correction.test_case_id == failed_run.test_case_id and
                 correction.git_commit_sha == commit_sha and correction.state == "pending"
             end)

      jobs = all_enqueued(worker: CorrectTestCaseRunFlakyStateWorker)
      enqueued_run_ids = Enum.flat_map(jobs, & &1.meta["test_case_run_ids"])
      assert length(enqueued_run_ids) == MapSet.size(expected_run_ids)
      assert MapSet.new(enqueued_run_ids) == expected_run_ids

      assert {:ok, _another_successful_test} = run_with_status.("success")
      assert Repo.aggregate(TestCaseRunFlakyCorrection, :count) == MapSet.size(expected_run_ids)
      assert all_enqueued(worker: CorrectTestCaseRunFlakyStateWorker) == jobs
    end

    test "does not compare unrelated Bazel runs without commit metadata" do
      project = ProjectsFixtures.project_fixture(build_system: :bazel)

      for status <- ["success", "failure"] do
        {:ok, run} =
          RunsFixtures.test_fixture(
            project_id: project.id,
            account_id: project.account_id,
            git_commit_sha: "",
            scheme: "//...",
            is_ci: true,
            status: status,
            test_modules: [
              %{
                name: "//app:tests",
                status: status,
                duration: 10,
                test_cases: [%{name: "test", status: status, duration: 10}]
              }
            ]
          )

        {[test_case_run], _} =
          Tests.list_test_case_runs(%{
            filters: [%{field: :test_run_id, op: :==, value: run.id}]
          })

        refute test_case_run.is_flaky
      end
    end

    test "durably corrects an earlier failure only once after a later success" do
      project = ProjectsFixtures.project_fixture()
      commit_sha = "historical_flaky_#{System.unique_integer([:positive])}"

      test_modules = fn status ->
        [
          %{
            name: "TestModule",
            status: status,
            duration: 500,
            test_cases: [%{name: "testSomething", status: status, duration: 250}]
          }
        ]
      end

      {:ok, failed_test} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_commit_sha: commit_sha,
          scheme: "App",
          is_ci: true,
          status: "failure",
          test_modules: test_modules.("failure")
        )

      {[failed_run], _meta} =
        Tests.list_test_case_runs(%{
          filters: [%{field: :test_run_id, op: :==, value: failed_test.id}]
        })

      {:ok, _successful_test} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_commit_sha: commit_sha,
          scheme: "App",
          is_ci: true,
          status: "success",
          test_modules: test_modules.("success")
        )

      assert [correction_job] =
               all_enqueued(worker: CorrectTestCaseRunFlakyStateWorker)

      assert correction_job.meta["test_case_run_ids"] == [failed_run.id]

      assert :ok = perform_job(CorrectTestCaseRunFlakyStateWorker, correction_job.args, meta: correction_job.meta)

      RunsFixtures.optimize_test_case_runs()
      Tuist.Tests.Test.Buffer.flush()

      {[corrected_run], _meta} =
        Tests.list_test_case_runs(%{
          filters: [%{field: :test_run_id, op: :==, value: failed_test.id}]
        })

      assert corrected_run.is_flaky
      assert {:ok, corrected_test} = Tests.get_test(failed_test.id)
      assert corrected_test.is_flaky

      Repo.delete!(correction_job)

      {:ok, _another_successful_test} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_commit_sha: commit_sha,
          scheme: "App",
          is_ci: true,
          status: "success",
          test_modules: test_modules.("success")
        )

      refute_enqueued(
        worker: CorrectTestCaseRunFlakyStateWorker,
        args: %{test_case_run_ids: [failed_run.id]}
      )
    end

    test "marks only the failing run as flaky when same test case on same commit has different results" do
      # Given
      project = ProjectsFixtures.project_fixture()
      account_id = project.account_id
      commit_sha = "abc123def456"
      test_case_id = Ecto.UUID.generate()

      # First CI run: test case passes
      {:ok, first_test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account_id,
          duration: 1000,
          status: "success",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: commit_sha,
          ran_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -3600),
          is_ci: true,
          test_modules: [
            %{
              name: "TestModule",
              status: "success",
              duration: 500,
              test_cases: [
                %{
                  name: "testSomething",
                  status: "success",
                  duration: 250,
                  test_case_id: test_case_id
                }
              ]
            }
          ]
        })

      # Get the first test case run
      {first_test_case_runs, _} =
        Tests.list_test_case_runs(%{
          filters: [%{field: :test_run_id, op: :==, value: first_test.id}]
        })

      first_test_case_run = hd(first_test_case_runs)

      # First run should not be flaky initially
      assert first_test_case_run.is_flaky == false
      assert first_test_case_run.status == "success"

      # Second CI run: same test case on same commit fails (developer re-runs CI)
      {:ok, second_test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account_id,
          duration: 1000,
          status: "failure",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: commit_sha,
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          test_modules: [
            %{
              name: "TestModule",
              status: "failure",
              duration: 500,
              test_cases: [
                %{
                  name: "testSomething",
                  status: "failure",
                  duration: 250,
                  test_case_id: test_case_id
                }
              ]
            }
          ]
        })

      # Force ClickHouse to merge and deduplicate rows
      RunsFixtures.optimize_test_case_runs()

      # Get the second test case run
      {second_test_case_runs, _} =
        Tests.list_test_case_runs(%{
          filters: [%{field: :test_run_id, op: :==, value: second_test.id}]
        })

      second_test_case_run = hd(second_test_case_runs)

      # Second run is the flake: it failed on a commit the test also passed on
      assert second_test_case_run.is_flaky == true
      assert second_test_case_run.status == "failure"

      # First run passed, so it stays clean even though the test flaked here
      {updated_first_runs, _} =
        Tests.list_test_case_runs(%{
          filters: [%{field: :test_run_id, op: :==, value: first_test.id}]
        })

      updated_first_run = hd(updated_first_runs)
      assert updated_first_run.is_flaky == false
      assert updated_first_run.status == "success"
    end

    test "uses an already-flaky success as proof when a later run fails" do
      project = ProjectsFixtures.project_fixture()
      commit_sha = "existing_flaky_success_#{System.unique_integer([:positive])}"
      test_case_id = Ecto.UUID.generate()

      {:ok, successful_test} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_commit_sha: commit_sha,
          scheme: "App",
          is_ci: true,
          status: "success",
          test_modules: [
            %{
              name: "TestModule",
              status: "success",
              duration: 500,
              test_cases: [
                %{
                  name: "testSomething",
                  status: "success",
                  duration: 250,
                  test_case_id: test_case_id,
                  repetitions: [
                    %{repetition_number: 1, name: "First run", status: "failure", duration: 100},
                    %{repetition_number: 2, name: "Retry", status: "success", duration: 150}
                  ]
                }
              ]
            }
          ]
        )

      {[successful_run], _meta} =
        Tests.list_test_case_runs(%{
          filters: [%{field: :test_run_id, op: :==, value: successful_test.id}]
        })

      assert successful_run.is_flaky

      {:ok, failed_test} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_commit_sha: commit_sha,
          scheme: "App",
          is_ci: true,
          status: "failure",
          test_modules: [
            %{
              name: "TestModule",
              status: "failure",
              duration: 500,
              test_cases: [
                %{
                  name: "testSomething",
                  status: "failure",
                  duration: 250,
                  test_case_id: test_case_id
                }
              ]
            }
          ]
        )

      {[failed_run], _meta} =
        Tests.list_test_case_runs(%{
          filters: [%{field: :test_run_id, op: :==, value: failed_test.id}]
        })

      assert failed_run.is_flaky
    end

    test "uses only the latest status when the same logical run has replacement rows" do
      project = ProjectsFixtures.project_fixture()
      commit_sha = "replacement-status-#{System.unique_integer([:positive])}"
      test_case_id = Ecto.UUID.generate()
      logical_run_id = UUIDv7.generate()
      inserted_at = NaiveDateTime.utc_now()

      IngestRepo.insert_all(TestCaseRunByCommit, [
        %{
          id: logical_run_id,
          project_id: project.id,
          test_case_id: test_case_id,
          git_commit_sha: commit_sha,
          scheme: "App",
          is_ci: true,
          status: 0,
          is_flaky: false,
          inserted_at: NaiveDateTime.add(inserted_at, -1, :second)
        },
        %{
          id: logical_run_id,
          project_id: project.id,
          test_case_id: test_case_id,
          git_commit_sha: commit_sha,
          scheme: "App",
          is_ci: true,
          status: 1,
          is_flaky: false,
          inserted_at: inserted_at
        }
      ])

      {:ok, failed_test} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_commit_sha: commit_sha,
          scheme: "App",
          is_ci: true,
          status: "failure",
          test_modules: [
            %{
              name: "TestModule",
              status: "failure",
              duration: 500,
              test_cases: [
                %{
                  name: "testSomething",
                  status: "failure",
                  duration: 250,
                  test_case_id: test_case_id
                }
              ]
            }
          ]
        )

      {[failed_run], _meta} =
        Tests.list_test_case_runs(%{
          filters: [%{field: :test_run_id, op: :==, value: failed_test.id}]
        })

      refute failed_run.is_flaky
    end

    test "marks only the failing run as flaky when multiple passing runs precede it" do
      # Scenario: Run A passes, Run B passes, Run C fails
      # Only the failing run is the flake; the passing runs stay clean
      project = ProjectsFixtures.project_fixture()
      commit_sha = "abc123def456"
      test_case_id = Ecto.UUID.generate()

      test_modules = fn status ->
        [
          %{
            name: "TestModule",
            status: status,
            duration: 500,
            test_cases: [%{name: "testSomething", status: status, duration: 250, test_case_id: test_case_id}]
          }
        ]
      end

      {:ok, first_test} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_commit_sha: commit_sha,
          is_ci: true,
          status: "success",
          ran_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -7200),
          test_modules: test_modules.("success")
        )

      {:ok, second_test} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_commit_sha: commit_sha,
          is_ci: true,
          status: "success",
          ran_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -3600),
          test_modules: test_modules.("success")
        )

      {:ok, third_test} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_commit_sha: commit_sha,
          is_ci: true,
          status: "failure",
          ran_at: NaiveDateTime.utc_now(),
          test_modules: test_modules.("failure")
        )

      # Force ClickHouse to merge and deduplicate rows
      RunsFixtures.optimize_test_case_runs()

      # Only the failing run is flagged; the two passing runs stay clean
      {third_runs, _} = Tests.list_test_case_runs(%{filters: [%{field: :test_run_id, op: :==, value: third_test.id}]})
      assert hd(third_runs).is_flaky == true

      {first_runs, _} = Tests.list_test_case_runs(%{filters: [%{field: :test_run_id, op: :==, value: first_test.id}]})
      assert hd(first_runs).is_flaky == false

      {second_runs, _} = Tests.list_test_case_runs(%{filters: [%{field: :test_run_id, op: :==, value: second_test.id}]})
      assert hd(second_runs).is_flaky == false
    end

    test "does not mark as flaky when same test case on different commits has different results" do
      # Given
      project = ProjectsFixtures.project_fixture()
      account_id = project.account_id
      test_case_id = Ecto.UUID.generate()

      # First CI run: test case passes on commit A
      {:ok, first_test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account_id,
          duration: 1000,
          status: "success",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: "commit_a_123",
          ran_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -3600),
          is_ci: true,
          test_modules: [
            %{
              name: "TestModule",
              status: "success",
              duration: 500,
              test_cases: [
                %{
                  name: "testSomething",
                  status: "success",
                  duration: 250,
                  test_case_id: test_case_id
                }
              ]
            }
          ]
        })

      # Second CI run: same test case fails on different commit B
      {:ok, second_test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account_id,
          duration: 1000,
          status: "failure",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: "commit_b_456",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          test_modules: [
            %{
              name: "TestModule",
              status: "failure",
              duration: 500,
              test_cases: [
                %{
                  name: "testSomething",
                  status: "failure",
                  duration: 250,
                  test_case_id: test_case_id
                }
              ]
            }
          ]
        })

      # Get both test case runs
      {first_test_case_runs, _} =
        Tests.list_test_case_runs(%{
          filters: [%{field: :test_run_id, op: :==, value: first_test.id}]
        })

      {second_test_case_runs, _} =
        Tests.list_test_case_runs(%{
          filters: [%{field: :test_run_id, op: :==, value: second_test.id}]
        })

      # Neither should be marked as flaky (different commits)
      assert hd(first_test_case_runs).is_flaky == false
      assert hd(second_test_case_runs).is_flaky == false
    end

    test "does not mark as flaky for non-CI runs" do
      # Given
      project = ProjectsFixtures.project_fixture()
      account_id = project.account_id
      commit_sha = "same_commit_123"
      test_case_id = Ecto.UUID.generate()

      # First local run: test case passes
      {:ok, first_test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account_id,
          duration: 1000,
          status: "success",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: commit_sha,
          ran_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -3600),
          is_ci: false,
          test_modules: [
            %{
              name: "TestModule",
              status: "success",
              duration: 500,
              test_cases: [
                %{
                  name: "testSomething",
                  status: "success",
                  duration: 250,
                  test_case_id: test_case_id
                }
              ]
            }
          ]
        })

      # Second local run: same test case fails on same commit
      {:ok, second_test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account_id,
          duration: 1000,
          status: "failure",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: commit_sha,
          ran_at: NaiveDateTime.utc_now(),
          is_ci: false,
          test_modules: [
            %{
              name: "TestModule",
              status: "failure",
              duration: 500,
              test_cases: [
                %{
                  name: "testSomething",
                  status: "failure",
                  duration: 250,
                  test_case_id: test_case_id
                }
              ]
            }
          ]
        })

      # Get both test case runs
      {first_test_case_runs, _} =
        Tests.list_test_case_runs(%{
          filters: [%{field: :test_run_id, op: :==, value: first_test.id}]
        })

      {second_test_case_runs, _} =
        Tests.list_test_case_runs(%{
          filters: [%{field: :test_run_id, op: :==, value: second_test.id}]
        })

      # Neither should be marked as flaky (not CI runs)
      assert hd(first_test_case_runs).is_flaky == false
      assert hd(second_test_case_runs).is_flaky == false
    end

    test "does not mark as flaky when same test case on same commit runs on different schemes" do
      project = ProjectsFixtures.project_fixture()
      account_id = project.account_id
      commit_sha = "scheme_partition_#{System.unique_integer([:positive])}"
      test_case_id = Ecto.UUID.generate()

      # First CI run on scheme "AllModules": test case fails (e.g. wrong simulator)
      {:ok, first_test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account_id,
          duration: 1000,
          status: "failure",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: commit_sha,
          scheme: "AllModules",
          ran_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -3600),
          is_ci: true,
          test_modules: [
            %{
              name: "TestModule",
              status: "failure",
              duration: 500,
              test_cases: [
                %{
                  name: "testSomething",
                  status: "failure",
                  duration: 250,
                  test_case_id: test_case_id
                }
              ]
            }
          ]
        })

      # Second CI run on scheme "AppWorkspace": same test case passes on same commit
      {:ok, second_test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account_id,
          duration: 1000,
          status: "success",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: commit_sha,
          scheme: "AppWorkspace",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          test_modules: [
            %{
              name: "TestModule",
              status: "success",
              duration: 500,
              test_cases: [
                %{
                  name: "testSomething",
                  status: "success",
                  duration: 250,
                  test_case_id: test_case_id
                }
              ]
            }
          ]
        })

      RunsFixtures.optimize_test_case_runs()

      {first_test_case_runs, _} =
        Tests.list_test_case_runs(%{
          filters: [%{field: :test_run_id, op: :==, value: first_test.id}]
        })

      {second_test_case_runs, _} =
        Tests.list_test_case_runs(%{
          filters: [%{field: :test_run_id, op: :==, value: second_test.id}]
        })

      assert hd(first_test_case_runs).is_flaky == false
      assert hd(second_test_case_runs).is_flaky == false
    end

    test "marks as flaky when same test case on same commit and same scheme has different results" do
      project = ProjectsFixtures.project_fixture()
      account_id = project.account_id
      commit_sha = "same_scheme_flake_#{System.unique_integer([:positive])}"
      test_case_id = Ecto.UUID.generate()

      {:ok, first_test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account_id,
          duration: 1000,
          status: "success",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: commit_sha,
          scheme: "AppScheme",
          ran_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -3600),
          is_ci: true,
          test_modules: [
            %{
              name: "TestModule",
              status: "success",
              duration: 500,
              test_cases: [
                %{
                  name: "testSomething",
                  status: "success",
                  duration: 250,
                  test_case_id: test_case_id
                }
              ]
            }
          ]
        })

      {:ok, second_test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account_id,
          duration: 1000,
          status: "failure",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: commit_sha,
          scheme: "AppScheme",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          test_modules: [
            %{
              name: "TestModule",
              status: "failure",
              duration: 500,
              test_cases: [
                %{
                  name: "testSomething",
                  status: "failure",
                  duration: 250,
                  test_case_id: test_case_id
                }
              ]
            }
          ]
        })

      RunsFixtures.optimize_test_case_runs()

      {first_test_case_runs, _} =
        Tests.list_test_case_runs(%{
          filters: [%{field: :test_run_id, op: :==, value: first_test.id}]
        })

      {second_test_case_runs, _} =
        Tests.list_test_case_runs(%{
          filters: [%{field: :test_run_id, op: :==, value: second_test.id}]
        })

      assert hd(first_test_case_runs).is_flaky == false
      assert hd(second_test_case_runs).is_flaky == true
    end

    test "propagates cross-run flakiness to the test_run record" do
      project = ProjectsFixtures.project_fixture()
      account_id = project.account_id
      commit_sha = "cross_run_propagate_#{System.unique_integer([:positive])}"
      test_case_id = Ecto.UUID.generate()

      # First CI run: test case passes
      {:ok, first_test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account_id,
          duration: 1000,
          status: "success",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: commit_sha,
          ran_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -3600),
          is_ci: true,
          test_modules: [
            %{
              name: "TestModule",
              status: "success",
              duration: 500,
              test_cases: [
                %{
                  name: "testCrossRunFlaky",
                  status: "success",
                  duration: 250,
                  test_case_id: test_case_id
                }
              ]
            }
          ]
        })

      # First test run should not be flaky (no conflicting results yet)
      assert first_test.is_flaky == false

      # Second CI run: same test case fails on same commit (cross-run flakiness)
      {:ok, second_test} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account_id,
          duration: 1000,
          status: "failure",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: commit_sha,
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          test_modules: [
            %{
              name: "TestModule",
              status: "failure",
              duration: 500,
              test_cases: [
                %{
                  name: "testCrossRunFlaky",
                  status: "failure",
                  duration: 250,
                  test_case_id: test_case_id
                }
              ]
            }
          ]
        })

      RunsFixtures.optimize_test_runs()
      {:ok, refetched_second_test} = Tests.get_test(second_test.id)
      assert refetched_second_test.is_flaky == true
    end
  end

  describe "update_test_case/3" do
    test "marks a test case as flaky" do
      # Given
      project = ProjectsFixtures.project_fixture()

      {:ok, _test_run} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          test_modules: [
            %{
              name: "TestModule",
              status: "success",
              duration: 1000,
              test_cases: [
                %{name: "testOne", status: "success", duration: 100}
              ]
            }
          ]
        )

      {[test_case], _meta} = Tests.list_test_cases(project.id, %{})
      assert test_case.is_flaky == false

      # When
      result = Tests.update_test_case(test_case.id, %{is_flaky: true})

      # Then
      assert {:ok, updated_test_case} = result
      assert updated_test_case.is_flaky == true
      assert updated_test_case.id == test_case.id

      # Verify it persisted
      {:ok, fetched_test_case} = Tests.get_test_case_by_id(test_case.id)
      assert fetched_test_case.is_flaky == true
    end

    test "returns error when test case does not exist" do
      # Given
      non_existent_id = UUIDv7.generate()

      # When
      result = Tests.update_test_case(non_existent_id, %{is_flaky: true})

      # Then
      assert result == {:error, :not_found}
    end

    test "keeps test case flaky if already flaky" do
      # Given
      project = ProjectsFixtures.project_fixture()

      {:ok, _test_run} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          test_modules: [
            %{
              name: "TestModule",
              status: "success",
              duration: 1000,
              test_cases: [
                %{name: "testOne", status: "success", duration: 100}
              ]
            }
          ]
        )

      {[test_case], _meta} = Tests.list_test_cases(project.id, %{})

      # Mark as flaky first
      {:ok, _} = Tests.update_test_case(test_case.id, %{is_flaky: true})

      # When - mark as flaky again
      result = Tests.update_test_case(test_case.id, %{is_flaky: true})

      # Then
      assert {:ok, updated_test_case} = result
      assert updated_test_case.is_flaky == true
    end

    test "unmarks a test case as flaky" do
      # Given
      project = ProjectsFixtures.project_fixture()

      {:ok, _test_run} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          test_modules: [
            %{
              name: "TestModule",
              status: "success",
              duration: 1000,
              test_cases: [
                %{name: "testOne", status: "success", duration: 100}
              ]
            }
          ]
        )

      {[test_case], _meta} = Tests.list_test_cases(project.id, %{})

      # Mark as flaky first
      {:ok, _} = Tests.update_test_case(test_case.id, %{is_flaky: true})
      {:ok, flaky_test_case} = Tests.get_test_case_by_id(test_case.id)
      assert flaky_test_case.is_flaky == true

      # When
      result = Tests.update_test_case(test_case.id, %{is_flaky: false})

      # Then
      assert {:ok, updated_test_case} = result
      assert updated_test_case.is_flaky == false
      assert updated_test_case.id == test_case.id

      # Verify it persisted
      {:ok, fetched_test_case} = Tests.get_test_case_by_id(test_case.id)
      assert fetched_test_case.is_flaky == false
    end

    test "returns error when unmarking test case that does not exist" do
      # Given
      non_existent_id = UUIDv7.generate()

      # When
      result = Tests.update_test_case(non_existent_id, %{is_flaky: false})

      # Then
      assert result == {:error, :not_found}
    end

    test "keeps test case not flaky if already not flaky" do
      # Given
      project = ProjectsFixtures.project_fixture()

      {:ok, _test_run} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          test_modules: [
            %{
              name: "TestModule",
              status: "success",
              duration: 1000,
              test_cases: [
                %{name: "testOne", status: "success", duration: 100}
              ]
            }
          ]
        )

      {[test_case], _meta} = Tests.list_test_cases(project.id, %{})
      assert test_case.is_flaky == false

      # When - unmark when already not flaky
      result = Tests.update_test_case(test_case.id, %{is_flaky: false})

      # Then
      assert {:ok, updated_test_case} = result
      assert updated_test_case.is_flaky == false
    end
  end

  describe "create_test/1 with Git history" do
    test "stores the run's place in history" do
      project = ProjectsFixtures.project_fixture()

      {:ok, test_run} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          git_branch: "feature",
          git_commit_sha: "head",
          base_branch: "main",
          merge_base_sha: "base",
          is_pull_request: true,
          pull_request_number: 42,
          git_object_format: "sha1",
          history_source: "client"
        )

      {:ok, stored} = Tests.get_test(test_run.id)

      assert {stored.base_branch, stored.merge_base_sha, stored.is_pull_request, stored.pull_request_number} ==
               {"main", "base", true, 42}

      assert {stored.git_object_format, stored.history_source, stored.history_fallback_reason} == {"sha1", "client", ""}
    end

    test "defaults to no history when the client sent none" do
      project = ProjectsFixtures.project_fixture()
      {:ok, test_run} = RunsFixtures.test_fixture(project_id: project.id)
      {:ok, stored} = Tests.get_test(test_run.id)

      assert {stored.base_branch, stored.merge_base_sha, stored.is_pull_request, stored.history_source} ==
               {"", "", false, ""}
    end
  end

  describe "update_test_case/3 quarantine" do
    test "mutes a test case" do
      project = ProjectsFixtures.project_fixture()

      {:ok, _test_run} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          test_modules: [
            %{
              name: "TestModule",
              status: "success",
              duration: 1000,
              test_cases: [
                %{name: "testOne", status: "success", duration: 100}
              ]
            }
          ]
        )

      {[test_case], _meta} = Tests.list_test_cases(project.id, %{})

      result = Tests.update_test_case(test_case.id, %{state: "muted"})

      assert {:ok, updated_test_case} = result
      assert updated_test_case.state == "muted"
      assert updated_test_case.id == test_case.id

      {:ok, fetched_test_case} = Tests.get_test_case_by_id(test_case.id)
      assert fetched_test_case.state == "muted"
    end

    test "returns error when test case does not exist" do
      non_existent_id = UUIDv7.generate()

      result = Tests.update_test_case(non_existent_id, %{state: "muted"})

      assert result == {:error, :not_found}
    end

    test "unmutes a test case" do
      project = ProjectsFixtures.project_fixture()

      {:ok, _test_run} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          test_modules: [
            %{
              name: "TestModule",
              status: "success",
              duration: 1000,
              test_cases: [
                %{name: "testOne", status: "success", duration: 100}
              ]
            }
          ]
        )

      {[test_case], _meta} = Tests.list_test_cases(project.id, %{})

      {:ok, _} = Tests.update_test_case(test_case.id, %{state: "muted"})
      {:ok, muted_test_case} = Tests.get_test_case_by_id(test_case.id)
      assert muted_test_case.state == "muted"

      result = Tests.update_test_case(test_case.id, %{state: "enabled"})

      assert {:ok, updated_test_case} = result
      assert updated_test_case.state == "enabled"
      assert updated_test_case.id == test_case.id

      {:ok, fetched_test_case} = Tests.get_test_case_by_id(test_case.id)
      assert fetched_test_case.state == "enabled"
    end

    test "skips a test case" do
      project = ProjectsFixtures.project_fixture()

      {:ok, _test_run} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          test_modules: [
            %{
              name: "TestModule",
              status: "success",
              duration: 1000,
              test_cases: [
                %{name: "testOne", status: "success", duration: 100}
              ]
            }
          ]
        )

      {[test_case], _meta} = Tests.list_test_cases(project.id, %{})

      result = Tests.update_test_case(test_case.id, %{state: "skipped"})

      assert {:ok, updated_test_case} = result
      assert updated_test_case.state == "skipped"

      {:ok, fetched_test_case} = Tests.get_test_case_by_id(test_case.id)
      assert fetched_test_case.state == "skipped"
    end

    test "transitions directly from muted to skipped" do
      project = ProjectsFixtures.project_fixture()

      {:ok, _test_run} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          test_modules: [
            %{
              name: "TestModule",
              status: "success",
              duration: 1000,
              test_cases: [
                %{name: "testOne", status: "success", duration: 100}
              ]
            }
          ]
        )

      {[test_case], _meta} = Tests.list_test_cases(project.id, %{})
      {:ok, _} = Tests.update_test_case(test_case.id, %{state: "muted"})

      {:ok, updated_test_case} = Tests.update_test_case(test_case.id, %{state: "skipped"})
      assert updated_test_case.state == "skipped"

      {:ok, fetched_test_case} = Tests.get_test_case_by_id(test_case.id)
      assert fetched_test_case.state == "skipped"
    end
  end

  describe "list_flaky_test_cases/2" do
    test "combines identity filters and search before paginating and counting" do
      project = ProjectsFixtures.project_fixture()

      for {name, suite_name, module_name} <- [
            {"selectedFirst", "CoordinatorTests", "AppTests"},
            {"selectedSecond", "CoordinatorTests", "AppTests"},
            {"selectedOtherSuite", "OtherTests", "AppTests"},
            {"selectedOtherModule", "CoordinatorTests", "OtherModule"},
            {"excludedBySearch", "CoordinatorTests", "AppTests"}
          ] do
        test_case =
          RunsFixtures.test_case_fixture(
            project_id: project.id,
            name: name,
            suite_name: suite_name,
            module_name: module_name
          )

        IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])

        RunsFixtures.test_case_event_fixture(
          project_id: project.id,
          test_case_id: test_case.id,
          event_type: "marked_flaky",
          inserted_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -60)
        )
      end

      for {name, page} <- [{"selectedFirst", 1}, {"selectedSecond", 2}] do
        {results, meta} =
          Tests.list_flaky_test_cases(project.id, %{
            filters: [
              %{field: "suite_name", op: :==, value: "CoordinatorTests"},
              %{field: "module_name", op: :==, value: "AppTests"},
              %{field: :name, op: :ilike_and, value: "selected"}
            ],
            order_by: [:name],
            order_directions: [:asc],
            page_size: 1,
            page: page
          })

        assert Enum.map(results, & &1.name) == [name]
        assert meta.total_count == 2
        assert meta.total_pages == 2
      end
    end

    test "returns empty list when no flaky test cases exist" do
      project = ProjectsFixtures.project_fixture()

      {flaky_tests, meta} = Tests.list_flaky_test_cases(project.id, %{})

      assert flaky_tests == []
      assert meta.total_count == 0
      assert meta.total_pages == 0
    end

    test "returns flaky test cases for a project" do
      project = ProjectsFixtures.project_fixture()

      test_modules = fn status ->
        [
          %{
            name: "TestModule",
            status: status,
            duration: 500,
            test_cases: [%{name: "flakyTest", status: status, duration: 250}]
          }
        ]
      end

      {:ok, first_test} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_commit_sha: "abc123",
          is_ci: true,
          status: "success",
          ran_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -3600),
          test_modules: test_modules.("success")
        )

      {:ok, second_test} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_commit_sha: "abc123",
          is_ci: true,
          status: "failure",
          ran_at: NaiveDateTime.utc_now(),
          test_modules: test_modules.("failure")
        )

      # Get the actual test_case_id from the created test_case_run
      {[test_case_run | _], _} =
        Tests.list_test_case_runs(%{filters: [%{field: :test_run_id, op: :==, value: first_test.id}]})

      # Mark the test_case as flaky (simulating what the FlakyThresholdCheckWorker would do)
      {:ok, _} = Tests.update_test_case(test_case_run.test_case_id, %{is_flaky: true})

      RunsFixtures.optimize_test_case_runs()

      {flaky_tests, meta} = Tests.list_flaky_test_cases(project.id, %{})

      assert length(flaky_tests) == 1
      assert meta.total_count == 1

      flaky_test = hd(flaky_tests)
      assert flaky_test.name == "flakyTest"
      assert flaky_test.module_name == "TestModule"
      # Only the failing run is flaky; the passing run on the same commit stays clean
      assert flaky_test.flaky_runs_count == 1
      assert flaky_test.last_flaky_run_id == second_test.id
    end

    test "supports ordering by marked_flaky_at" do
      project = ProjectsFixtures.project_fixture()
      now = NaiveDateTime.utc_now()

      for {name, offset} <- [{"oldestFlaky", -3600}, {"middleFlaky", -1800}, {"newestFlaky", -60}] do
        test_case =
          RunsFixtures.test_case_fixture(
            project_id: project.id,
            name: name,
            is_flaky: true
          )

        IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])

        RunsFixtures.test_case_event_fixture(
          test_case_id: test_case.id,
          project_id: project.id,
          event_type: "marked_flaky",
          inserted_at: NaiveDateTime.add(now, offset)
        )
      end

      {asc_results, _} =
        Tests.list_flaky_test_cases(project.id, %{
          order_by: [:marked_flaky_at],
          order_directions: [:asc]
        })

      assert Enum.map(asc_results, & &1.name) == ["oldestFlaky", "middleFlaky", "newestFlaky"]

      {desc_results, _} =
        Tests.list_flaky_test_cases(project.id, %{
          order_by: [:marked_flaky_at],
          order_directions: [:desc]
        })

      assert Enum.map(desc_results, & &1.name) == ["newestFlaky", "middleFlaky", "oldestFlaky"]
      assert Enum.all?(desc_results, & &1.marked_flaky_at)
    end

    test "marked_flaky_at reflects the current flaky period after a re-mark" do
      project = ProjectsFixtures.project_fixture()
      now = NaiveDateTime.utc_now()

      test_case =
        RunsFixtures.test_case_fixture(
          project_id: project.id,
          name: "remarkedFlakyTest",
          is_flaky: true
        )

      IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])

      second_marked_at = NaiveDateTime.add(now, -1200)

      for {event_type, inserted_at} <- [
            {"marked_flaky", NaiveDateTime.add(now, -3600)},
            {"unmarked_flaky", NaiveDateTime.add(now, -2400)},
            {"marked_flaky", second_marked_at}
          ] do
        RunsFixtures.test_case_event_fixture(
          test_case_id: test_case.id,
          project_id: project.id,
          event_type: event_type,
          inserted_at: inserted_at
        )
      end

      {[flaky_test], _} = Tests.list_flaky_test_cases(project.id, %{})

      assert NaiveDateTime.compare(
               NaiveDateTime.truncate(flaky_test.marked_flaky_at, :second),
               NaiveDateTime.truncate(second_marked_at, :second)
             ) == :eq
    end

    test "supports pagination" do
      project = ProjectsFixtures.project_fixture()

      test_case_ids =
        for i <- 1..3 do
          test_modules = fn status ->
            [
              %{
                name: "TestModule",
                status: status,
                duration: 500,
                test_cases: [%{name: "flakyTest#{i}", status: status, duration: 250}]
              }
            ]
          end

          {:ok, first_test} =
            RunsFixtures.test_fixture(
              project_id: project.id,
              account_id: project.account_id,
              git_commit_sha: "commit#{i}",
              is_ci: true,
              status: "success",
              ran_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -3600),
              test_modules: test_modules.("success")
            )

          {:ok, _} =
            RunsFixtures.test_fixture(
              project_id: project.id,
              account_id: project.account_id,
              git_commit_sha: "commit#{i}",
              is_ci: true,
              status: "failure",
              ran_at: NaiveDateTime.utc_now(),
              test_modules: test_modules.("failure")
            )

          # Get the actual test_case_id from the created test_case_run
          {[test_case_run | _], _} =
            Tests.list_test_case_runs(%{filters: [%{field: :test_run_id, op: :==, value: first_test.id}]})

          test_case_run.test_case_id
        end

      # Mark all test_cases as flaky (simulating what the FlakyThresholdCheckWorker would do)
      for test_case_id <- test_case_ids do
        {:ok, _} = Tests.update_test_case(test_case_id, %{is_flaky: true})
      end

      RunsFixtures.optimize_test_case_runs()

      {page1, meta1} = Tests.list_flaky_test_cases(project.id, %{page: 1, page_size: 2})
      assert length(page1) == 2
      assert meta1.total_count == 3
      assert meta1.total_pages == 2
      assert meta1.current_page == 1

      {page2, meta2} = Tests.list_flaky_test_cases(project.id, %{page: 2, page_size: 2})
      assert length(page2) == 1
      assert meta2.current_page == 2
    end

    test "supports search filtering by name" do
      project = ProjectsFixtures.project_fixture()

      test_case_ids =
        for {name, i} <- [{"loginTest", 1}, {"logoutTest", 2}, {"profileTest", 3}] do
          test_modules = fn status ->
            [
              %{
                name: "TestModule",
                status: status,
                duration: 500,
                test_cases: [%{name: name, status: status, duration: 250}]
              }
            ]
          end

          {:ok, first_test} =
            RunsFixtures.test_fixture(
              project_id: project.id,
              account_id: project.account_id,
              git_commit_sha: "commit#{i}",
              is_ci: true,
              status: "success",
              ran_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -3600),
              test_modules: test_modules.("success")
            )

          {:ok, _} =
            RunsFixtures.test_fixture(
              project_id: project.id,
              account_id: project.account_id,
              git_commit_sha: "commit#{i}",
              is_ci: true,
              status: "failure",
              ran_at: NaiveDateTime.utc_now(),
              test_modules: test_modules.("failure")
            )

          # Get the actual test_case_id from the created test_case_run
          {[test_case_run | _], _} =
            Tests.list_test_case_runs(%{filters: [%{field: :test_run_id, op: :==, value: first_test.id}]})

          test_case_run.test_case_id
        end

      # Mark all test_cases as flaky (simulating what the FlakyThresholdCheckWorker would do)
      for test_case_id <- test_case_ids do
        {:ok, _} = Tests.update_test_case(test_case_id, %{is_flaky: true})
      end

      RunsFixtures.optimize_test_case_runs()

      {results, meta} =
        Tests.list_flaky_test_cases(project.id, %{
          filters: [%{field: :name, op: :ilike_and, value: "log"}]
        })

      assert length(results) == 2
      assert meta.total_count == 2
      names = Enum.map(results, & &1.name)
      assert "loginTest" in names
      assert "logoutTest" in names
    end

    test "supports ordering by name" do
      project = ProjectsFixtures.project_fixture()

      test_case_ids =
        for {name, i} <- [{"zebra", 1}, {"alpha", 2}, {"beta", 3}] do
          test_modules = fn status ->
            [
              %{
                name: "TestModule",
                status: status,
                duration: 500,
                test_cases: [%{name: name, status: status, duration: 250}]
              }
            ]
          end

          {:ok, first_test} =
            RunsFixtures.test_fixture(
              project_id: project.id,
              account_id: project.account_id,
              git_commit_sha: "commit#{i}",
              is_ci: true,
              status: "success",
              ran_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -3600),
              test_modules: test_modules.("success")
            )

          {:ok, _} =
            RunsFixtures.test_fixture(
              project_id: project.id,
              account_id: project.account_id,
              git_commit_sha: "commit#{i}",
              is_ci: true,
              status: "failure",
              ran_at: NaiveDateTime.utc_now(),
              test_modules: test_modules.("failure")
            )

          # Get the actual test_case_id from the created test_case_run
          {[test_case_run | _], _} =
            Tests.list_test_case_runs(%{filters: [%{field: :test_run_id, op: :==, value: first_test.id}]})

          test_case_run.test_case_id
        end

      # Mark all test_cases as flaky (simulating what the FlakyThresholdCheckWorker would do)
      for test_case_id <- test_case_ids do
        {:ok, _} = Tests.update_test_case(test_case_id, %{is_flaky: true})
      end

      RunsFixtures.optimize_test_case_runs()

      {asc_results, _} =
        Tests.list_flaky_test_cases(project.id, %{order_by: [:name], order_directions: [:asc]})

      assert Enum.map(asc_results, & &1.name) == ["alpha", "beta", "zebra"]

      {desc_results, _} =
        Tests.list_flaky_test_cases(project.id, %{order_by: [:name], order_directions: [:desc]})

      assert Enum.map(desc_results, & &1.name) == ["zebra", "beta", "alpha"]
    end

    test "does not return test cases from other projects" do
      project1 = ProjectsFixtures.project_fixture()
      project2 = ProjectsFixtures.project_fixture()

      test_modules = fn status ->
        [
          %{
            name: "TestModule",
            status: status,
            duration: 500,
            test_cases: [%{name: "flakyTest", status: status, duration: 250}]
          }
        ]
      end

      {:ok, first_test} =
        RunsFixtures.test_fixture(
          project_id: project1.id,
          account_id: project1.account_id,
          git_commit_sha: "abc123",
          is_ci: true,
          status: "success",
          ran_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -3600),
          test_modules: test_modules.("success")
        )

      {:ok, _} =
        RunsFixtures.test_fixture(
          project_id: project1.id,
          account_id: project1.account_id,
          git_commit_sha: "abc123",
          is_ci: true,
          status: "failure",
          ran_at: NaiveDateTime.utc_now(),
          test_modules: test_modules.("failure")
        )

      # Get the actual test_case_id from the created test_case_run
      {[test_case_run | _], _} =
        Tests.list_test_case_runs(%{filters: [%{field: :test_run_id, op: :==, value: first_test.id}]})

      # Mark the test_case as flaky (simulating what the FlakyThresholdCheckWorker would do)
      {:ok, _} = Tests.update_test_case(test_case_run.test_case_id, %{is_flaky: true})

      RunsFixtures.optimize_test_case_runs()

      {project1_results, _} = Tests.list_flaky_test_cases(project1.id, %{})
      assert length(project1_results) == 1

      {project2_results, _} = Tests.list_flaky_test_cases(project2.id, %{})
      assert project2_results == []
    end

    test "scopes flaky-run stats by time range without dropping currently-flagged tests" do
      # The page's date range scopes stats (flaky_runs_count, last_flaky_at)
      # but not list membership: a test that is currently flagged flaky still
      # appears even when its flaky runs sit outside the window. Otherwise
      # the list silently drops stale-flagged tests and the count diverges
      # from the analytics card, which counts purely off events.
      project = ProjectsFixtures.project_fixture()

      test_modules = fn status ->
        [
          %{
            name: "TestModule",
            status: status,
            duration: 500,
            test_cases: [%{name: "recentFlaky", status: status, duration: 250}]
          }
        ]
      end

      {:ok, recent_test} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_commit_sha: "recent1",
          is_ci: true,
          status: "success",
          ran_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -3600),
          test_modules: test_modules.("success")
        )

      {:ok, _} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_commit_sha: "recent1",
          is_ci: true,
          status: "failure",
          ran_at: NaiveDateTime.utc_now(),
          test_modules: test_modules.("failure")
        )

      {[recent_run | _], _} =
        Tests.list_test_case_runs(%{filters: [%{field: :test_run_id, op: :==, value: recent_test.id}]})

      {:ok, _} = Tests.update_test_case(recent_run.test_case_id, %{is_flaky: true})

      old_test_modules = fn status ->
        [
          %{
            name: "TestModule",
            status: status,
            duration: 500,
            test_cases: [%{name: "oldFlaky", status: status, duration: 250}]
          }
        ]
      end

      old_ran_at = NaiveDateTime.add(NaiveDateTime.utc_now(), -90 * 24 * 60 * 60)

      {:ok, old_test} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_commit_sha: "old1",
          is_ci: true,
          status: "success",
          ran_at: old_ran_at,
          test_modules: old_test_modules.("success")
        )

      {:ok, _} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_commit_sha: "old1",
          is_ci: true,
          status: "failure",
          ran_at: NaiveDateTime.add(old_ran_at, 60),
          test_modules: old_test_modules.("failure")
        )

      {[old_run | _], _} =
        Tests.list_test_case_runs(%{filters: [%{field: :test_run_id, op: :==, value: old_test.id}]})

      {:ok, _} = Tests.update_test_case(old_run.test_case_id, %{is_flaky: true})

      RunsFixtures.optimize_test_case_runs()

      now = DateTime.utc_now()
      thirty_days_ago = DateTime.add(now, -30, :day)

      {results, meta} =
        Tests.list_flaky_test_cases(project.id, %{}, start_datetime: thirty_days_ago, end_datetime: now)

      assert length(results) == 2
      assert meta.total_count == 2

      recent = Enum.find(results, &(&1.name == "recentFlaky"))
      old = Enum.find(results, &(&1.name == "oldFlaky"))

      assert recent.flaky_runs_count >= 1
      assert recent.last_flaky_at

      assert old.flaky_runs_count == 0
      refute old.last_flaky_at
      refute old.last_flaky_run_id

      {all_results, all_meta} = Tests.list_flaky_test_cases(project.id, %{})

      assert length(all_results) == 2
      assert all_meta.total_count == 2
    end

    test "scopes flaky-run stats by environment without dropping currently-flagged tests" do
      project = ProjectsFixtures.project_fixture()

      test_modules = fn status ->
        [
          %{
            name: "TestModule",
            status: status,
            duration: 500,
            test_cases: [%{name: "ciFlaky", status: status, duration: 250}]
          }
        ]
      end

      {:ok, ci_test} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_commit_sha: "ci1",
          is_ci: true,
          status: "success",
          ran_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -3600),
          test_modules: test_modules.("success")
        )

      {:ok, _} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_commit_sha: "ci1",
          is_ci: true,
          status: "failure",
          ran_at: NaiveDateTime.utc_now(),
          test_modules: test_modules.("failure")
        )

      {[ci_run | _], _} =
        Tests.list_test_case_runs(%{filters: [%{field: :test_run_id, op: :==, value: ci_test.id}]})

      {:ok, _} = Tests.update_test_case(ci_run.test_case_id, %{is_flaky: true})

      RunsFixtures.optimize_test_case_runs()

      {ci_results, ci_meta} = Tests.list_flaky_test_cases(project.id, %{}, is_ci: true)

      assert length(ci_results) == 1
      assert ci_meta.total_count == 1

      ci_only = hd(ci_results)
      assert ci_only.name == "ciFlaky"
      assert ci_only.flaky_runs_count >= 1

      # When the page filters by environment "local" (is_ci: false), the test
      # is still flagged so it appears, but its flaky-run stats are empty
      # because no flaky runs match the environment.
      {no_ci_results, _} = Tests.list_flaky_test_cases(project.id, %{}, is_ci: false)

      assert length(no_ci_results) == 1
      no_ci_only = hd(no_ci_results)
      assert no_ci_only.name == "ciFlaky"
      assert no_ci_only.flaky_runs_count == 0
      refute no_ci_only.last_flaky_at
      refute no_ci_only.last_flaky_run_id
    end

    test "scopes flaky-run stats by combined time range and environment filters" do
      project = ProjectsFixtures.project_fixture()

      test_modules = fn name, status ->
        [
          %{
            name: "TestModule",
            status: status,
            duration: 500,
            test_cases: [%{name: name, status: status, duration: 250}]
          }
        ]
      end

      create_flaky_ci_pair = fn name, commit, ran_at ->
        {:ok, test} =
          RunsFixtures.test_fixture(
            project_id: project.id,
            account_id: project.account_id,
            git_commit_sha: commit,
            is_ci: true,
            status: "success",
            ran_at: ran_at,
            test_modules: test_modules.(name, "success")
          )

        {:ok, _} =
          RunsFixtures.test_fixture(
            project_id: project.id,
            account_id: project.account_id,
            git_commit_sha: commit,
            is_ci: true,
            status: "failure",
            ran_at: NaiveDateTime.add(ran_at, 60),
            test_modules: test_modules.(name, "failure")
          )

        {[run | _], _} =
          Tests.list_test_case_runs(%{filters: [%{field: :test_run_id, op: :==, value: test.id}]})

        {:ok, _} = Tests.update_test_case(run.test_case_id, %{is_flaky: true})
      end

      recent = NaiveDateTime.add(NaiveDateTime.utc_now(), -3600)
      old = NaiveDateTime.add(NaiveDateTime.utc_now(), -90 * 24 * 60 * 60)

      create_flaky_ci_pair.("recentCI", "rc1", recent)
      create_flaky_ci_pair.("oldCI", "oc1", old)

      RunsFixtures.optimize_test_case_runs()

      now = DateTime.utc_now()
      thirty_days_ago = DateTime.add(now, -30, :day)

      {results, meta} =
        Tests.list_flaky_test_cases(project.id, %{},
          start_datetime: thirty_days_ago,
          end_datetime: now,
          is_ci: true
        )

      # Both currently-flagged tests appear; only their stats are scoped.
      assert length(results) == 2
      assert meta.total_count == 2

      recent_row = Enum.find(results, &(&1.name == "recentCI"))
      old_row = Enum.find(results, &(&1.name == "oldCI"))

      assert recent_row.flaky_runs_count >= 1
      assert old_row.flaky_runs_count == 0
    end

    test "list count matches the flaky-tests analytics count for the same window" do
      # Locks the invariant that prompted the join change: a stale-flagged
      # test (no flaky runs in the analytics window) must still appear in
      # the list, so the table count agrees with the *Flaky Tests* card.
      project = ProjectsFixtures.project_fixture()

      test_modules = fn name, status ->
        [
          %{
            name: "TestModule",
            status: status,
            duration: 500,
            test_cases: [%{name: name, status: status, duration: 250}]
          }
        ]
      end

      {:ok, recent} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_commit_sha: "rc",
          is_ci: true,
          status: "success",
          ran_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -3600),
          test_modules: test_modules.("recentFlaky", "success")
        )

      {:ok, _} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_commit_sha: "rc",
          is_ci: true,
          status: "failure",
          ran_at: NaiveDateTime.utc_now(),
          test_modules: test_modules.("recentFlaky", "failure")
        )

      {[recent_run | _], _} =
        Tests.list_test_case_runs(%{filters: [%{field: :test_run_id, op: :==, value: recent.id}]})

      {:ok, _} = Tests.update_test_case(recent_run.test_case_id, %{is_flaky: true})

      stale_test_case =
        RunsFixtures.test_case_fixture(
          project_id: project.id,
          name: "staleFlagged",
          module_name: "TestModule",
          suite_name: "",
          is_flaky: false
        )

      IngestRepo.insert_all(TestCase, [
        TuistTestSupport.Utilities.insertable_attrs(stale_test_case)
      ])

      {:ok, _} = Tests.update_test_case(stale_test_case.id, %{is_flaky: true})

      RunsFixtures.optimize_test_case_runs()

      now = DateTime.utc_now()
      thirty_days_ago = DateTime.add(now, -30, :day)
      opts = [start_datetime: thirty_days_ago, end_datetime: now]

      {_results, meta} = Tests.list_flaky_test_cases(project.id, %{}, opts)
      analytics = Analytics.flaky_tests_analytics(project.id, opts)

      assert meta.total_count == analytics.count
      assert meta.total_count == 2
    end
  end

  describe "get_flaky_runs_groups_count_for_test_case/2" do
    test "returns 0 when no flaky runs exist" do
      project = ProjectsFixtures.project_fixture()

      {:ok, _} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          status: "success",
          test_modules: [
            %{
              name: "TestModule",
              status: "success",
              duration: 500,
              test_cases: [%{name: "testSomething", status: "success", duration: 250}]
            }
          ]
        )

      {[test_case], _} = Tests.list_test_cases(project.id, %{})

      count = Tests.get_flaky_runs_groups_count_for_test_case(project.id, test_case.id)
      assert count == 0
    end

    test "returns count of unique scheme + commit_sha groups" do
      project = ProjectsFixtures.project_fixture()
      test_case_id = Ecto.UUID.generate()

      test_modules = fn status ->
        [
          %{
            name: "TestModule",
            status: status,
            duration: 500,
            test_cases: [%{name: "flakyTest", status: status, duration: 250, test_case_id: test_case_id}]
          }
        ]
      end

      # Create flaky runs on commit1
      {:ok, _} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_commit_sha: "commit1",
          is_ci: true,
          status: "success",
          ran_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -7200),
          test_modules: test_modules.("success")
        )

      {:ok, _} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_commit_sha: "commit1",
          is_ci: true,
          status: "failure",
          ran_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -3600),
          test_modules: test_modules.("failure")
        )

      # Create flaky runs on commit2
      {:ok, _} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_commit_sha: "commit2",
          is_ci: true,
          status: "success",
          ran_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -1800),
          test_modules: test_modules.("success")
        )

      {:ok, _} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_commit_sha: "commit2",
          is_ci: true,
          status: "failure",
          ran_at: NaiveDateTime.utc_now(),
          test_modules: test_modules.("failure")
        )

      RunsFixtures.optimize_test_case_runs()

      {[test_case], _} = Tests.list_test_cases(project.id, %{})
      count = Tests.get_flaky_runs_groups_count_for_test_case(project.id, test_case.id)

      # 2 groups: (default_scheme, commit1) and (default_scheme, commit2)
      assert count == 2
    end
  end

  describe "get_flaky_runs_groups_counts_for_test_cases/2" do
    test "returns empty map for empty list" do
      project = ProjectsFixtures.project_fixture()
      result = Tests.get_flaky_runs_groups_counts_for_test_cases(project.id, [])
      assert result == %{}
    end

    test "returns empty map when no flaky runs exist for given test_case_ids" do
      project = ProjectsFixtures.project_fixture()

      {:ok, test} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          status: "success",
          test_modules: [
            %{
              name: "TestModule",
              status: "success",
              duration: 500,
              test_cases: [%{name: "testSomething", status: "success", duration: 250}]
            }
          ]
        )

      {[test_case_run | _], _} =
        Tests.list_test_case_runs(%{filters: [%{field: :test_run_id, op: :==, value: test.id}]})

      result = Tests.get_flaky_runs_groups_counts_for_test_cases(project.id, [test_case_run.test_case_id])
      assert result == %{}
    end

    test "returns correct counts for multiple test cases" do
      project = ProjectsFixtures.project_fixture()

      # Create flaky runs for test_case_1 on 2 commits
      test_modules_1 = fn status ->
        [
          %{
            name: "TestModule",
            status: status,
            duration: 500,
            test_cases: [%{name: "flakyTest1", status: status, duration: 250}]
          }
        ]
      end

      {:ok, test1} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_commit_sha: "commit1",
          is_ci: true,
          status: "success",
          ran_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -7200),
          test_modules: test_modules_1.("success")
        )

      {:ok, _} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_commit_sha: "commit1",
          is_ci: true,
          status: "failure",
          ran_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -3600),
          test_modules: test_modules_1.("failure")
        )

      {:ok, _} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_commit_sha: "commit2",
          is_ci: true,
          status: "success",
          ran_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -1800),
          test_modules: test_modules_1.("success")
        )

      {:ok, _} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_commit_sha: "commit2",
          is_ci: true,
          status: "failure",
          ran_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -900),
          test_modules: test_modules_1.("failure")
        )

      # Create flaky runs for test_case_2 on 1 commit
      test_modules_2 = fn status ->
        [
          %{
            name: "TestModule",
            status: status,
            duration: 500,
            test_cases: [%{name: "flakyTest2", status: status, duration: 250}]
          }
        ]
      end

      {:ok, test2} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_commit_sha: "commit3",
          is_ci: true,
          status: "success",
          ran_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -600),
          test_modules: test_modules_2.("success")
        )

      {:ok, _} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_commit_sha: "commit3",
          is_ci: true,
          status: "failure",
          ran_at: NaiveDateTime.utc_now(),
          test_modules: test_modules_2.("failure")
        )

      RunsFixtures.optimize_test_case_runs()

      {[test_case_run_1 | _], _} =
        Tests.list_test_case_runs(%{filters: [%{field: :test_run_id, op: :==, value: test1.id}]})

      {[test_case_run_2 | _], _} =
        Tests.list_test_case_runs(%{filters: [%{field: :test_run_id, op: :==, value: test2.id}]})

      result =
        Tests.get_flaky_runs_groups_counts_for_test_cases(project.id, [
          test_case_run_1.test_case_id,
          test_case_run_2.test_case_id
        ])

      assert result[test_case_run_1.test_case_id] == 2
      assert result[test_case_run_2.test_case_id] == 1
    end

    test "only includes test_case_ids that have flaky runs" do
      project = ProjectsFixtures.project_fixture()

      # Create flaky test case
      test_modules_flaky = fn status ->
        [
          %{
            name: "TestModule",
            status: status,
            duration: 500,
            test_cases: [%{name: "flakyTest", status: status, duration: 250}]
          }
        ]
      end

      {:ok, flaky_test} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_commit_sha: "commit1",
          is_ci: true,
          status: "success",
          ran_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -3600),
          test_modules: test_modules_flaky.("success")
        )

      {:ok, _} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_commit_sha: "commit1",
          is_ci: true,
          status: "failure",
          ran_at: NaiveDateTime.utc_now(),
          test_modules: test_modules_flaky.("failure")
        )

      # Create non-flaky test case (all runs succeed)
      {:ok, non_flaky_test} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_commit_sha: "commit2",
          is_ci: true,
          status: "success",
          ran_at: NaiveDateTime.utc_now(),
          test_modules: [
            %{
              name: "TestModule",
              status: "success",
              duration: 500,
              test_cases: [%{name: "stableTest", status: "success", duration: 250}]
            }
          ]
        )

      RunsFixtures.optimize_test_case_runs()

      {[flaky_run | _], _} =
        Tests.list_test_case_runs(%{filters: [%{field: :test_run_id, op: :==, value: flaky_test.id}]})

      {[non_flaky_run | _], _} =
        Tests.list_test_case_runs(%{filters: [%{field: :test_run_id, op: :==, value: non_flaky_test.id}]})

      result =
        Tests.get_flaky_runs_groups_counts_for_test_cases(project.id, [
          flaky_run.test_case_id,
          non_flaky_run.test_case_id
        ])

      assert Map.has_key?(result, flaky_run.test_case_id)
      refute Map.has_key?(result, non_flaky_run.test_case_id)
      assert result[flaky_run.test_case_id] == 1
    end
  end

  describe "failure_onset/2" do
    setup do
      project = ProjectsFixtures.project_fixture()
      ios26 = %{name: "iPhone 17", platform: "ios_simulator", os_version: "26.0"}

      ingest = fn status, sha, minute, overrides ->
        {:ok, test} =
          RunsFixtures.test_fixture(
            Keyword.merge(
              [
                project_id: project.id,
                account_id: project.account_id,
                status: status,
                git_branch: "main",
                git_commit_sha: sha,
                scheme: "App",
                is_ci: true,
                ran_at: NaiveDateTime.add(~N[2026-12-01 12:00:00], minute, :minute),
                run_destinations: [ios26],
                test_modules: [
                  %{
                    name: "AppTests",
                    status: status,
                    duration: 100,
                    test_cases: [%{name: "testExample", status: status, duration: 100}]
                  }
                ]
              ],
              overrides
            )
          )

        test
      end

      test_case_id = Tests.generate_test_case_id(project.id, "testExample", "AppTests", "")
      %{project: project, ios26: ios26, ingest: ingest, test_case_id: test_case_id}
    end

    test "compares only default-branch CI runs with the latest failure's scheme and destination", ctx do
      %{project: project, ios26: ios26, ingest: ingest} = ctx

      ingest.("success", "c1", 0, [])
      first_failure = ingest.("failure", "c2", 10, [])
      # Passes on the latest failure's commit from other configurations and
      # branches. Any of them leaking into the comparison would make the failure
      # look flaky or recovered.
      ingest.("success", "c3", 20, run_destinations: [%{ios26 | os_version: "27.0"}])
      ingest.("success", "c3", 21, scheme: "Other")
      ingest.("success", "c3", 22, is_ci: false)
      ingest.("success", "c3", 23, git_branch: "feature")
      ingest.("failure", "c3", 30, [])

      assert %{outcome: :started, branch: "main", compared_runs: 3} =
               onset = Tests.failure_onset(project, ctx.test_case_id)

      assert onset.last_pass.git_commit_sha == "c1"
      assert onset.first_failure.test_run_id == first_failure.id
      assert onset.latest.git_commit_sha == "c3"
    end

    test "is nil once the default branch passes again, or when it only failed elsewhere", ctx do
      %{project: project, ingest: ingest} = ctx

      ingest.("failure", "f1", 0, git_branch: "feature")
      assert Tests.failure_onset(project, ctx.test_case_id) == nil

      ingest.("failure", "c1", 10, [])
      assert %{outcome: :no_earlier_pass} = Tests.failure_onset(project, ctx.test_case_id)

      ingest.("success", "c2", 20, [])
      assert Tests.failure_onset(project, ctx.test_case_id) == nil
    end
  end

  describe "list_flaky_runs_for_test_case/3" do
    test "returns empty list with meta when no flaky runs exist" do
      project = ProjectsFixtures.project_fixture()

      {:ok, _} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          status: "success",
          test_modules: [
            %{
              name: "TestModule",
              status: "success",
              duration: 500,
              test_cases: [%{name: "testSomething", status: "success", duration: 250}]
            }
          ]
        )

      {[test_case], _} = Tests.list_test_cases(project.id, %{})

      {groups, meta} = Tests.list_flaky_runs_for_test_case(project.id, test_case.id)

      assert groups == []
      assert meta.total_count == 0
      assert meta.total_pages == 0
    end

    test "returns flaky runs grouped by scheme and commit_sha" do
      project = ProjectsFixtures.project_fixture()
      test_case_id = Ecto.UUID.generate()

      test_modules = fn status ->
        [
          %{
            name: "TestModule",
            status: status,
            duration: 500,
            test_cases: [%{name: "flakyTest", status: status, duration: 250, test_case_id: test_case_id}]
          }
        ]
      end

      {:ok, _} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_commit_sha: "abc123",
          is_ci: true,
          status: "success",
          ran_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -3600),
          test_modules: test_modules.("success")
        )

      {:ok, _} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_commit_sha: "abc123",
          is_ci: true,
          status: "failure",
          ran_at: NaiveDateTime.utc_now(),
          test_modules: test_modules.("failure")
        )

      RunsFixtures.optimize_test_case_runs()

      {[test_case], _} = Tests.list_test_cases(project.id, %{})
      {groups, meta} = Tests.list_flaky_runs_for_test_case(project.id, test_case.id)

      assert length(groups) == 1
      assert meta.total_count == 1

      group = hd(groups)
      assert group.git_commit_sha == "abc123"
      assert length(group.runs) == 2
      assert group.passed_count == 1
      assert group.failed_count == 1
    end

    test "supports pagination on groups" do
      project = ProjectsFixtures.project_fixture()
      test_case_id = Ecto.UUID.generate()

      test_modules = fn status ->
        [
          %{
            name: "TestModule",
            status: status,
            duration: 500,
            test_cases: [%{name: "flakyTest", status: status, duration: 250, test_case_id: test_case_id}]
          }
        ]
      end

      # Create 3 groups (3 different commits)
      for i <- 1..3 do
        {:ok, _} =
          RunsFixtures.test_fixture(
            project_id: project.id,
            account_id: project.account_id,
            git_commit_sha: "commit#{i}",
            is_ci: true,
            status: "success",
            ran_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -3600 * i),
            test_modules: test_modules.("success")
          )

        {:ok, _} =
          RunsFixtures.test_fixture(
            project_id: project.id,
            account_id: project.account_id,
            git_commit_sha: "commit#{i}",
            is_ci: true,
            status: "failure",
            ran_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -3600 * i + 1800),
            test_modules: test_modules.("failure")
          )
      end

      RunsFixtures.optimize_test_case_runs()

      {[test_case], _} = Tests.list_test_cases(project.id, %{})

      {page1, meta1} = Tests.list_flaky_runs_for_test_case(project.id, test_case.id, %{page: 1, page_size: 2})
      assert length(page1) == 2
      assert meta1.total_count == 3
      assert meta1.total_pages == 2
      assert meta1.current_page == 1

      {page2, meta2} = Tests.list_flaky_runs_for_test_case(project.id, test_case.id, %{page: 2, page_size: 2})
      assert length(page2) == 1
      assert meta2.current_page == 2
    end

    test "orders groups by latest_ran_at descending" do
      project = ProjectsFixtures.project_fixture()
      test_case_id = Ecto.UUID.generate()

      test_modules = fn status ->
        [
          %{
            name: "TestModule",
            status: status,
            duration: 500,
            test_cases: [%{name: "flakyTest", status: status, duration: 250, test_case_id: test_case_id}]
          }
        ]
      end

      # Create older group first
      {:ok, _} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_commit_sha: "older_commit",
          is_ci: true,
          status: "success",
          ran_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -7200),
          test_modules: test_modules.("success")
        )

      {:ok, _} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_commit_sha: "older_commit",
          is_ci: true,
          status: "failure",
          ran_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -3600),
          test_modules: test_modules.("failure")
        )

      # Create newer group
      {:ok, _} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_commit_sha: "newer_commit",
          is_ci: true,
          status: "success",
          ran_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -1800),
          test_modules: test_modules.("success")
        )

      {:ok, _} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          git_commit_sha: "newer_commit",
          is_ci: true,
          status: "failure",
          ran_at: NaiveDateTime.utc_now(),
          test_modules: test_modules.("failure")
        )

      RunsFixtures.optimize_test_case_runs()

      {[test_case], _} = Tests.list_test_cases(project.id, %{})
      {groups, _} = Tests.list_flaky_runs_for_test_case(project.id, test_case.id)

      assert length(groups) == 2
      assert Enum.at(groups, 0).git_commit_sha == "newer_commit"
      assert Enum.at(groups, 1).git_commit_sha == "older_commit"
    end
  end

  describe "get_flaky_runs_for_test_run/1" do
    test "returns empty list when no flaky runs exist for the test run" do
      project = ProjectsFixtures.project_fixture()

      {:ok, test_run} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          status: "success",
          test_modules: [
            %{
              name: "TestModule",
              status: "success",
              duration: 500,
              test_cases: [%{name: "testSomething", status: "success", duration: 250}]
            }
          ]
        )

      result = Tests.get_flaky_runs_for_test_run(test_run.id)

      assert result == []
    end

    test "returns flaky runs grouped by test case" do
      project = ProjectsFixtures.project_fixture()

      {:ok, test_run} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: project.account_id,
          duration: 2000,
          status: "success",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: "abc123",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          test_modules: [
            %{
              name: "FlakyTestModule",
              status: "success",
              duration: 2000,
              test_cases: [
                %{
                  name: "testFlakyExample",
                  status: "success",
                  duration: 1000,
                  repetitions: [
                    %{repetition_number: 1, name: "First Run", status: "failure", duration: 400},
                    %{repetition_number: 2, name: "Retry 1", status: "success", duration: 600}
                  ]
                }
              ]
            }
          ]
        })

      RunsFixtures.optimize_test_case_runs()

      result = Tests.get_flaky_runs_for_test_run(test_run.id)

      assert length(result) == 1
      group = hd(result)
      assert is_binary(group.test_case_id)
      assert group.name == "testFlakyExample"
      assert group.module_name == "FlakyTestModule"
      assert length(group.runs) == 1
    end

    test "includes failures for each run" do
      project = ProjectsFixtures.project_fixture()

      {:ok, test_run} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: project.account_id,
          duration: 2000,
          status: "success",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: "abc123",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          test_modules: [
            %{
              name: "FlakyTestModule",
              status: "success",
              duration: 2000,
              test_cases: [
                %{
                  name: "testFlakyExample",
                  status: "success",
                  duration: 1000,
                  repetitions: [
                    %{repetition_number: 1, name: "First Run", status: "failure", duration: 400},
                    %{repetition_number: 2, name: "Retry 1", status: "success", duration: 600}
                  ],
                  failures: [
                    %{
                      message: "Assertion failed",
                      path: "/path/to/test.swift",
                      line_number: 42,
                      issue_type: "assertion_failure"
                    }
                  ]
                }
              ]
            }
          ]
        })

      RunsFixtures.optimize_test_case_runs()

      result = Tests.get_flaky_runs_for_test_run(test_run.id)

      assert length(result) == 1
      group = hd(result)
      run = hd(group.runs)
      assert length(run.failures) == 1
      failure = hd(run.failures)
      assert failure.message == "Assertion failed"
      assert failure.path == "/path/to/test.swift"
      assert failure.line_number == 42
    end

    test "includes repetitions for each run sorted by repetition_number" do
      project = ProjectsFixtures.project_fixture()

      {:ok, test_run} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: project.account_id,
          duration: 2000,
          status: "success",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: "abc123",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          test_modules: [
            %{
              name: "FlakyTestModule",
              status: "success",
              duration: 2000,
              test_cases: [
                %{
                  name: "testFlakyExample",
                  status: "success",
                  duration: 1000,
                  repetitions: [
                    %{repetition_number: 3, name: "Retry 2", status: "success", duration: 300},
                    %{repetition_number: 1, name: "First Run", status: "failure", duration: 400},
                    %{repetition_number: 2, name: "Retry 1", status: "failure", duration: 500}
                  ]
                }
              ]
            }
          ]
        })

      RunsFixtures.optimize_test_case_runs()

      result = Tests.get_flaky_runs_for_test_run(test_run.id)

      assert length(result) == 1
      group = hd(result)
      run = hd(group.runs)
      assert length(run.repetitions) == 3
      assert Enum.at(run.repetitions, 0).repetition_number == 1
      assert Enum.at(run.repetitions, 1).repetition_number == 2
      assert Enum.at(run.repetitions, 2).repetition_number == 3
    end

    test "calculates passed_count and failed_count from repetitions" do
      project = ProjectsFixtures.project_fixture()

      {:ok, test_run} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: project.account_id,
          duration: 2000,
          status: "success",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: "abc123",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          test_modules: [
            %{
              name: "FlakyTestModule",
              status: "success",
              duration: 2000,
              test_cases: [
                %{
                  name: "testFlakyExample",
                  status: "success",
                  duration: 1000,
                  repetitions: [
                    %{repetition_number: 1, name: "First Run", status: "failure", duration: 400},
                    %{repetition_number: 2, name: "Retry 1", status: "failure", duration: 500},
                    %{repetition_number: 3, name: "Retry 2", status: "success", duration: 300}
                  ]
                }
              ]
            }
          ]
        })

      RunsFixtures.optimize_test_case_runs()

      result = Tests.get_flaky_runs_for_test_run(test_run.id)

      assert length(result) == 1
      group = hd(result)
      assert group.passed_count == 1
      assert group.failed_count == 2
    end

    test "calculates passed_count and failed_count without repetitions" do
      project = ProjectsFixtures.project_fixture()

      # Create two test runs on the same commit to trigger cross-run flaky detection
      {:ok, _first_run} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: project.account_id,
          duration: 1000,
          status: "success",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: "abc123",
          ran_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -3600),
          is_ci: true,
          test_modules: [
            %{
              name: "TestModule",
              status: "success",
              duration: 500,
              test_cases: [
                %{name: "testFlaky", status: "success", duration: 250}
              ]
            }
          ]
        })

      {:ok, second_run} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: project.account_id,
          duration: 1000,
          status: "failure",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: "abc123",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          test_modules: [
            %{
              name: "TestModule",
              status: "failure",
              duration: 500,
              test_cases: [
                %{name: "testFlaky", status: "failure", duration: 250}
              ]
            }
          ]
        })

      RunsFixtures.optimize_test_case_runs()

      result = Tests.get_flaky_runs_for_test_run(second_run.id)

      assert length(result) == 1
      group = hd(result)
      assert group.passed_count == 1
      assert group.failed_count == 1
      assert length(group.runs) == 2
    end

    test "groups multiple test cases separately" do
      project = ProjectsFixtures.project_fixture()

      {:ok, test_run} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: project.account_id,
          duration: 2000,
          status: "success",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: "abc123",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          test_modules: [
            %{
              name: "FlakyTestModule",
              status: "success",
              duration: 2000,
              test_cases: [
                %{
                  name: "testFlakyOne",
                  status: "success",
                  duration: 1000,
                  repetitions: [
                    %{repetition_number: 1, name: "First Run", status: "failure", duration: 400},
                    %{repetition_number: 2, name: "Retry 1", status: "success", duration: 600}
                  ]
                },
                %{
                  name: "testFlakyTwo",
                  status: "success",
                  duration: 800,
                  repetitions: [
                    %{repetition_number: 1, name: "First Run", status: "failure", duration: 300},
                    %{repetition_number: 2, name: "Retry 1", status: "success", duration: 500}
                  ]
                }
              ]
            }
          ]
        })

      RunsFixtures.optimize_test_case_runs()

      result = Tests.get_flaky_runs_for_test_run(test_run.id)

      assert length(result) == 2
      names = Enum.map(result, & &1.name)
      assert "testFlakyOne" in names
      assert "testFlakyTwo" in names
    end

    test "sorts groups by latest_ran_at descending" do
      project = ProjectsFixtures.project_fixture()

      # Create a single test run with two flaky test cases
      {:ok, test_run} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: project.account_id,
          duration: 2000,
          status: "success",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: "abc123",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          test_modules: [
            %{
              name: "TestModule",
              status: "success",
              duration: 1000,
              test_cases: [
                %{
                  name: "testEarlier",
                  status: "success",
                  duration: 250,
                  repetitions: [
                    %{repetition_number: 1, name: "First Run", status: "failure", duration: 100},
                    %{repetition_number: 2, name: "Retry", status: "success", duration: 150}
                  ]
                },
                %{
                  name: "testLater",
                  status: "success",
                  duration: 250,
                  repetitions: [
                    %{repetition_number: 1, name: "First Run", status: "failure", duration: 100},
                    %{repetition_number: 2, name: "Retry", status: "success", duration: 150}
                  ]
                }
              ]
            }
          ]
        })

      RunsFixtures.optimize_test_case_runs()

      result = Tests.get_flaky_runs_for_test_run(test_run.id)

      # Both test cases should be returned
      assert length(result) == 2
      names = Enum.map(result, & &1.name)
      assert "testEarlier" in names
      assert "testLater" in names
    end

    test "only returns flaky runs from the specified test run" do
      project = ProjectsFixtures.project_fixture()

      # Create first test run with flaky test
      {:ok, first_run} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: project.account_id,
          duration: 1000,
          status: "success",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: "abc123",
          ran_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -3600),
          is_ci: true,
          test_modules: [
            %{
              name: "TestModule",
              status: "success",
              duration: 500,
              test_cases: [
                %{
                  name: "testFlaky",
                  status: "success",
                  duration: 250,
                  repetitions: [
                    %{repetition_number: 1, name: "First Run", status: "failure", duration: 100},
                    %{repetition_number: 2, name: "Retry", status: "success", duration: 150}
                  ]
                }
              ]
            }
          ]
        })

      # Create second test run with flaky test
      {:ok, second_run} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: project.account_id,
          duration: 1000,
          status: "success",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: "def456",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          test_modules: [
            %{
              name: "TestModule",
              status: "success",
              duration: 500,
              test_cases: [
                %{
                  name: "testFlaky",
                  status: "success",
                  duration: 250,
                  repetitions: [
                    %{repetition_number: 1, name: "First Run", status: "failure", duration: 100},
                    %{repetition_number: 2, name: "Retry", status: "success", duration: 150}
                  ]
                }
              ]
            }
          ]
        })

      RunsFixtures.optimize_test_case_runs()

      # Query for first run - should only get flaky runs from first run
      result_first = Tests.get_flaky_runs_for_test_run(first_run.id)
      assert length(result_first) == 1
      assert length(hd(result_first).runs) == 1

      # Query for second run - should only get flaky runs from second run
      result_second = Tests.get_flaky_runs_for_test_run(second_run.id)
      assert length(result_second) == 1
      assert length(hd(result_second).runs) == 1
    end

    # Regression: when batching the cross-run lookup, each test_run's
    # slice must be re-filtered against its OWN per-axis IN sets — not
    # against the union of every test_run's keys. Otherwise A flaky on
    # (Foo, sha1) would see B's flaky `(Bar, sha2)` row appear in its
    # group, inflating the per-run flaky count in PR comments.
    test "batched form does not cross-contaminate flaky keys across test_runs" do
      project = ProjectsFixtures.project_fixture()

      {:ok, run_a} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: project.account_id,
          duration: 1000,
          status: "success",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
          ran_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -3600),
          is_ci: true,
          test_modules: [
            %{
              name: "ModA",
              status: "success",
              duration: 500,
              test_cases: [
                %{
                  name: "testFooFlaky",
                  status: "success",
                  duration: 250,
                  repetitions: [
                    %{repetition_number: 1, name: "First Run", status: "failure", duration: 100},
                    %{repetition_number: 2, name: "Retry", status: "success", duration: 150}
                  ]
                }
              ]
            }
          ]
        })

      {:ok, run_b} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: project.account_id,
          duration: 1000,
          status: "success",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          test_modules: [
            %{
              name: "ModB",
              status: "success",
              duration: 500,
              test_cases: [
                %{
                  name: "testBarFlaky",
                  status: "success",
                  duration: 250,
                  repetitions: [
                    %{repetition_number: 1, name: "First Run", status: "failure", duration: 100},
                    %{repetition_number: 2, name: "Retry", status: "success", duration: 150}
                  ]
                }
              ]
            }
          ]
        })

      RunsFixtures.optimize_test_case_runs()

      result = Tests.get_flaky_runs_for_test_runs([run_a.id, run_b.id])

      group_a = Map.fetch!(result, run_a.id)
      group_b = Map.fetch!(result, run_b.id)

      assert [%{name: "testFooFlaky"} = group] = group_a
      assert length(group.runs) == 1

      assert [%{name: "testBarFlaky"} = group] = group_b
      assert length(group.runs) == 1
    end

    test "resolves failures and repetitions for thousands of cross-run matches" do
      # More run IDs than ClickHouse's `http_max_fields` (1,000) allows as
      # individual query parameters.
      project = ProjectsFixtures.project_fixture()
      commit_sha = "regression-large-cross-run-set"

      {:ok, test_run} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: project.account_id,
          duration: 2000,
          status: "success",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: commit_sha,
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          test_modules: [
            %{
              name: "FlakyTestModule",
              status: "success",
              duration: 2000,
              test_cases: [
                %{
                  name: "testFlakyExample",
                  status: "success",
                  duration: 1000,
                  repetitions: [
                    %{repetition_number: 1, name: "First Run", status: "failure", duration: 400},
                    %{repetition_number: 2, name: "Retry 1", status: "success", duration: 600}
                  ],
                  failures: [
                    %{
                      message: "Assertion failed",
                      path: "/path/to/test.swift",
                      line_number: 42,
                      issue_type: "assertion_failure"
                    }
                  ]
                }
              ]
            }
          ]
        })

      RunsFixtures.optimize_test_case_runs()

      [%{id: current_run_id, test_case_id: test_case_id}] =
        ClickHouseRepo.all(
          from(tcr in TestCaseRun,
            where: tcr.test_run_id == ^test_run.id,
            select: %{id: tcr.id, test_case_id: tcr.test_case_id}
          )
        )

      cross_run_count = 2_500
      base_time = NaiveDateTime.utc_now()
      newest_run_id = UUIDv7.generate()
      oldest_run_id = UUIDv7.generate()

      cross_runs =
        for i <- 1..cross_run_count do
          id =
            case i do
              1 -> newest_run_id
              ^cross_run_count -> oldest_run_id
              _ -> UUIDv7.generate()
            end

          %{
            id: id,
            name: "testFlakyExample",
            test_run_id: UUIDv7.generate(),
            test_module_run_id: UUIDv7.generate(),
            test_suite_run_id: nil,
            test_case_id: test_case_id,
            project_id: project.id,
            is_ci: true,
            scheme: "",
            account_id: project.account_id,
            actor_account_id: 0,
            claimed_actor_id: "",
            submission_auth: "",
            ran_at: NaiveDateTime.add(base_time, -i, :second),
            git_branch: "main",
            is_default_branch: false,
            git_commit_sha: commit_sha,
            status: if(rem(i, 2) == 0, do: "success", else: "failure"),
            is_flaky: true,
            is_flakiness_excluded: false,
            test_run_destination_id: nil,
            is_new: false,
            is_quarantined: false,
            coverage_evidence: "none",
            duration: 100,
            inserted_at: NaiveDateTime.utc_now(),
            module_name: "FlakyTestModule",
            suite_name: "",
            shard_id: nil,
            shard_index: nil
          }
        end

      TestCaseRun.Buffer.insert_all(cross_runs)

      detailed_runs = [{newest_run_id, "Newest"}, {oldest_run_id, "Oldest"}]

      TestCaseFailure.Buffer.insert_all(
        for {run_id, label} <- detailed_runs do
          %{
            id: UUIDv7.generate(),
            test_case_run_id: run_id,
            test_case_run_argument_id: nil,
            message: "#{label} failure",
            path: "/path/to/other_test.swift",
            line_number: 7,
            issue_type: "assertion_failure",
            inserted_at: NaiveDateTime.utc_now()
          }
        end
      )

      TestCaseRunRepetition.Buffer.insert_all(
        for {run_id, label} <- detailed_runs do
          %{
            id: UUIDv7.generate(),
            test_case_run_id: run_id,
            test_case_run_argument_id: nil,
            repetition_number: 1,
            name: "#{label} run",
            status: "failure",
            duration: 250,
            source: "run",
            inserted_at: NaiveDateTime.utc_now()
          }
        end
      )

      RunsFixtures.optimize_test_case_runs()

      assert [group] = Tests.get_flaky_runs_for_test_run(test_run.id)
      assert group.name == "testFlakyExample"
      assert length(group.runs) == cross_run_count + 1

      runs_by_id = Map.new(group.runs, &{&1.id, &1})

      assert [%{message: "Assertion failed"}] = runs_by_id[current_run_id].failures
      assert ["First Run", "Retry 1"] = Enum.map(runs_by_id[current_run_id].repetitions, & &1.name)

      for {run_id, label} <- detailed_runs do
        failure_message = "#{label} failure"
        repetition_name = "#{label} run"
        assert [%{message: ^failure_message}] = runs_by_id[run_id].failures
        assert [%{name: ^repetition_name}] = runs_by_id[run_id].repetitions
      end
    end

    test "returns every group when a test run has more flaky test cases than ClickHouse's form field limit" do
      project = ProjectsFixtures.project_fixture()
      flaky_test_case_count = 1_100

      {:ok, test_run} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: project.account_id,
          duration: 2000,
          status: "success",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: "many-flaky-test-cases",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          test_modules: [
            %{
              name: "FlakyTestModule",
              status: "success",
              duration: 2000,
              test_cases:
                for i <- 1..flaky_test_case_count do
                  %{
                    name: "testFlaky#{i}",
                    status: "success",
                    duration: 10,
                    repetitions: [
                      %{repetition_number: 1, name: "First Run", status: "failure", duration: 4},
                      %{repetition_number: 2, name: "Retry 1", status: "success", duration: 6}
                    ]
                  }
                end
            }
          ]
        })

      RunsFixtures.optimize_test_case_runs()

      result = Tests.get_flaky_runs_for_test_run(test_run.id)

      assert length(result) == flaky_test_case_count
      assert Enum.all?(result, fn group -> match?([%{repetitions: [_, _]}], group.runs) end)
    end

    test "loads failures and repetitions only through put_flaky_run_details/1 when details are skipped" do
      project = ProjectsFixtures.project_fixture()

      {:ok, test_run} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: project.account_id,
          duration: 2000,
          status: "success",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: "deferred-flaky-details",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          test_modules: [
            %{
              name: "FlakyTestModule",
              status: "success",
              duration: 2000,
              test_cases: [
                %{
                  name: "testFlakyExample",
                  status: "success",
                  duration: 1000,
                  repetitions: [
                    %{repetition_number: 1, name: "First Run", status: "failure", duration: 400},
                    %{repetition_number: 2, name: "Retry 1", status: "success", duration: 600}
                  ],
                  failures: [
                    %{
                      message: "Assertion failed",
                      path: "/path/to/test.swift",
                      line_number: 42,
                      issue_type: "assertion_failure"
                    }
                  ]
                }
              ]
            }
          ]
        })

      RunsFixtures.optimize_test_case_runs()

      assert [group] = Tests.get_flaky_runs_for_test_run(test_run.id, details: false)
      assert [%{failures: %NotLoaded{}, repetitions: %NotLoaded{}}] = group.runs
      refute Map.has_key?(group, :passed_count)

      assert Tests.put_flaky_run_details([group]) == Tests.get_flaky_runs_for_test_run(test_run.id)
    end
  end

  describe "get_flaky_run_group_for_test_case_run/1" do
    test "returns nil when no flaky runs exist for the test case run" do
      project = ProjectsFixtures.project_fixture()

      {:ok, test_run} =
        RunsFixtures.test_fixture(
          project_id: project.id,
          account_id: project.account_id,
          status: "success",
          test_modules: [
            %{
              name: "TestModule",
              status: "success",
              duration: 500,
              test_cases: [%{name: "testSomething", status: "success", duration: 250}]
            }
          ]
        )

      RunsFixtures.optimize_test_case_runs()

      test_case_run =
        ClickHouseRepo.one!(from(tcr in TestCaseRun, where: tcr.test_run_id == ^test_run.id))

      result = Tests.get_flaky_run_group_for_test_case_run(test_case_run)

      assert result == nil
    end

    test "returns flaky run group with runs" do
      project = ProjectsFixtures.project_fixture()

      {:ok, test_run} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: project.account_id,
          duration: 2000,
          status: "success",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: "abc123",
          scheme: "MyScheme",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          test_modules: [
            %{
              name: "FlakyTestModule",
              status: "success",
              duration: 2000,
              test_cases: [
                %{
                  name: "testFlakyExample",
                  status: "success",
                  duration: 1000,
                  repetitions: [
                    %{repetition_number: 1, name: "First Run", status: "failure", duration: 400},
                    %{repetition_number: 2, name: "Retry 1", status: "success", duration: 600}
                  ]
                }
              ]
            }
          ]
        })

      RunsFixtures.optimize_test_case_runs()

      test_case_run =
        ClickHouseRepo.one!(from(tcr in TestCaseRun, where: tcr.test_run_id == ^test_run.id))

      result = Tests.get_flaky_run_group_for_test_case_run(test_case_run)

      assert result
      assert result.scheme == "MyScheme"
      assert result.git_commit_sha == "abc123"
      assert length(result.runs) == 1
    end

    test "includes failures for each run" do
      project = ProjectsFixtures.project_fixture()

      {:ok, test_run} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: project.account_id,
          duration: 2000,
          status: "success",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: "abc123",
          scheme: "MyScheme",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          test_modules: [
            %{
              name: "FlakyTestModule",
              status: "success",
              duration: 2000,
              test_cases: [
                %{
                  name: "testFlakyExample",
                  status: "success",
                  duration: 1000,
                  repetitions: [
                    %{repetition_number: 1, name: "First Run", status: "failure", duration: 400},
                    %{repetition_number: 2, name: "Retry 1", status: "success", duration: 600}
                  ],
                  failures: [
                    %{
                      message: "Assertion failed",
                      path: "/path/to/test.swift",
                      line_number: 42,
                      issue_type: "assertion_failure"
                    }
                  ]
                }
              ]
            }
          ]
        })

      RunsFixtures.optimize_test_case_runs()

      test_case_run =
        ClickHouseRepo.one!(from(tcr in TestCaseRun, where: tcr.test_run_id == ^test_run.id))

      result = Tests.get_flaky_run_group_for_test_case_run(test_case_run)

      assert result
      run = hd(result.runs)
      assert length(run.failures) == 1
      failure = hd(run.failures)
      assert failure.message == "Assertion failed"
      assert failure.path == "/path/to/test.swift"
      assert failure.line_number == 42
    end

    test "includes repetitions sorted by repetition_number" do
      project = ProjectsFixtures.project_fixture()

      {:ok, test_run} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: project.account_id,
          duration: 2000,
          status: "success",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: "abc123",
          scheme: "MyScheme",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          test_modules: [
            %{
              name: "FlakyTestModule",
              status: "success",
              duration: 2000,
              test_cases: [
                %{
                  name: "testFlakyExample",
                  status: "success",
                  duration: 1000,
                  repetitions: [
                    %{repetition_number: 3, name: "Retry 2", status: "success", duration: 300},
                    %{repetition_number: 1, name: "First Run", status: "failure", duration: 400},
                    %{repetition_number: 2, name: "Retry 1", status: "failure", duration: 500}
                  ]
                }
              ]
            }
          ]
        })

      RunsFixtures.optimize_test_case_runs()

      test_case_run =
        ClickHouseRepo.one!(from(tcr in TestCaseRun, where: tcr.test_run_id == ^test_run.id))

      result = Tests.get_flaky_run_group_for_test_case_run(test_case_run)

      assert result
      run = hd(result.runs)
      assert length(run.repetitions) == 3
      assert Enum.at(run.repetitions, 0).repetition_number == 1
      assert Enum.at(run.repetitions, 1).repetition_number == 2
      assert Enum.at(run.repetitions, 2).repetition_number == 3
    end

    test "calculates passed_count and failed_count from repetitions" do
      project = ProjectsFixtures.project_fixture()

      {:ok, test_run} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: project.account_id,
          duration: 2000,
          status: "success",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: "abc123",
          scheme: "MyScheme",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          test_modules: [
            %{
              name: "FlakyTestModule",
              status: "success",
              duration: 2000,
              test_cases: [
                %{
                  name: "testFlakyExample",
                  status: "success",
                  duration: 1000,
                  repetitions: [
                    %{repetition_number: 1, name: "First Run", status: "failure", duration: 400},
                    %{repetition_number: 2, name: "Retry 1", status: "failure", duration: 500},
                    %{repetition_number: 3, name: "Retry 2", status: "success", duration: 300}
                  ]
                }
              ]
            }
          ]
        })

      RunsFixtures.optimize_test_case_runs()

      test_case_run =
        ClickHouseRepo.one!(from(tcr in TestCaseRun, where: tcr.test_run_id == ^test_run.id))

      result = Tests.get_flaky_run_group_for_test_case_run(test_case_run)

      assert result
      assert result.passed_count == 1
      assert result.failed_count == 2
    end

    test "only includes runs matching same test_case_id, commit, and scheme" do
      project = ProjectsFixtures.project_fixture()
      unique_commit = "commit_filter_test_#{UUIDv7.generate()}"

      {:ok, matching_run} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: project.account_id,
          duration: 1000,
          status: "success",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: unique_commit,
          scheme: "MyScheme",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          test_modules: [
            %{
              name: "TestModule",
              status: "success",
              duration: 500,
              test_cases: [
                %{
                  name: "testFlaky",
                  status: "success",
                  duration: 250,
                  repetitions: [
                    %{repetition_number: 1, name: "First Run", status: "failure", duration: 100},
                    %{repetition_number: 2, name: "Retry", status: "success", duration: 150}
                  ]
                }
              ]
            }
          ]
        })

      # Different commit - should not be included
      {:ok, _different_commit_run} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: project.account_id,
          duration: 1000,
          status: "success",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: "different_commit_#{UUIDv7.generate()}",
          scheme: "MyScheme",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          test_modules: [
            %{
              name: "TestModule",
              status: "success",
              duration: 500,
              test_cases: [
                %{
                  name: "testFlaky",
                  status: "success",
                  duration: 250,
                  repetitions: [
                    %{repetition_number: 1, name: "First Run", status: "failure", duration: 100},
                    %{repetition_number: 2, name: "Retry", status: "success", duration: 150}
                  ]
                }
              ]
            }
          ]
        })

      RunsFixtures.optimize_test_case_runs()

      matching_tcr =
        ClickHouseRepo.one!(
          from(tcr in TestCaseRun,
            where: tcr.test_run_id == ^matching_run.id and tcr.is_flaky == true,
            limit: 1
          )
        )

      result = Tests.get_flaky_run_group_for_test_case_run(matching_tcr)

      assert result
      assert result.git_commit_sha == unique_commit
      assert length(result.runs) == 1
    end

    test "groups multiple flaky runs from different test runs on same commit" do
      project = ProjectsFixtures.project_fixture()

      {:ok, _first_run} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: project.account_id,
          duration: 1000,
          status: "success",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: "abc123",
          scheme: "MyScheme",
          ran_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -3600),
          is_ci: true,
          test_modules: [
            %{
              name: "TestModule",
              status: "success",
              duration: 500,
              test_cases: [
                %{
                  name: "testFlaky",
                  status: "success",
                  duration: 250,
                  repetitions: [
                    %{repetition_number: 1, name: "First Run", status: "failure", duration: 100},
                    %{repetition_number: 2, name: "Retry", status: "success", duration: 150}
                  ]
                }
              ]
            }
          ]
        })

      {:ok, _second_run} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: project.account_id,
          duration: 1000,
          status: "success",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: "abc123",
          scheme: "MyScheme",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          test_modules: [
            %{
              name: "TestModule",
              status: "success",
              duration: 500,
              test_cases: [
                %{
                  name: "testFlaky",
                  status: "success",
                  duration: 250,
                  repetitions: [
                    %{repetition_number: 1, name: "First Run", status: "failure", duration: 100},
                    %{repetition_number: 2, name: "Retry", status: "success", duration: 150}
                  ]
                }
              ]
            }
          ]
        })

      RunsFixtures.optimize_test_case_runs()

      test_case_run =
        ClickHouseRepo.one!(
          from(tcr in TestCaseRun,
            where: tcr.git_commit_sha == "abc123" and tcr.is_flaky == true,
            order_by: [desc: tcr.ran_at],
            limit: 1
          )
        )

      result = Tests.get_flaky_run_group_for_test_case_run(test_case_run)

      assert result
      assert length(result.runs) == 2
      assert result.passed_count == 2
      assert result.failed_count == 2
    end
  end

  describe "is_new detection for test case runs" do
    test "marks test_case_run as new when no prior CI run exists on default branch" do
      # Given - a project with default_branch "main"
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account

      # When - create a test run on a feature branch
      test_attrs = %{
        id: UUIDv7.generate(),
        project_id: project.id,
        account_id: account.id,
        duration: 1000,
        status: "success",
        model_identifier: "Mac15,6",
        macos_version: "14.0",
        xcode_version: "15.0",
        git_branch: "feature-branch",
        git_commit_sha: "abc123",
        ran_at: NaiveDateTime.utc_now(),
        is_ci: true,
        test_modules: [
          %{
            name: "NewTestModule",
            status: "success",
            duration: 1000,
            test_cases: [
              %{
                name: "testNewFeature",
                status: "success",
                duration: 500
              }
            ]
          }
        ]
      }

      {:ok, test} = Tests.create_test(test_attrs)

      # Then - the test case run should be marked as new
      {test_case_runs, _meta} =
        Tests.list_test_case_runs(%{
          filters: [%{field: :test_run_id, op: :==, value: test.id}]
        })

      assert length(test_case_runs) == 1
      test_case_run = hd(test_case_runs)
      assert test_case_run.is_new == true
    end

    test "marks test_case_run as not new when prior CI run exists on default branch" do
      # Given - a project with a test case that has been run on main
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account

      # First, create a CI test run on main (default branch)
      main_test_attrs = %{
        id: UUIDv7.generate(),
        project_id: project.id,
        account_id: account.id,
        duration: 1000,
        status: "success",
        model_identifier: "Mac15,6",
        macos_version: "14.0",
        xcode_version: "15.0",
        git_branch: "main",
        git_commit_sha: "main123",
        ran_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -3600),
        is_ci: true,
        test_modules: [
          %{
            name: "ExistingTestModule",
            status: "success",
            duration: 1000,
            test_cases: [
              %{
                name: "testExistingFeature",
                status: "success",
                duration: 500
              }
            ]
          }
        ]
      }

      {:ok, _main_test} = Tests.create_test(main_test_attrs)

      # When - create another test run on a feature branch with the same test case
      feature_test_attrs = %{
        id: UUIDv7.generate(),
        project_id: project.id,
        account_id: account.id,
        duration: 1000,
        status: "success",
        model_identifier: "Mac15,6",
        macos_version: "14.0",
        xcode_version: "15.0",
        git_branch: "feature-branch",
        git_commit_sha: "feature123",
        ran_at: NaiveDateTime.utc_now(),
        is_ci: true,
        test_modules: [
          %{
            name: "ExistingTestModule",
            status: "success",
            duration: 1000,
            test_cases: [
              %{
                name: "testExistingFeature",
                status: "success",
                duration: 500
              }
            ]
          }
        ]
      }

      {:ok, feature_test} = Tests.create_test(feature_test_attrs)

      # Then - the test case run should NOT be marked as new
      {test_case_runs, _meta} =
        Tests.list_test_case_runs(%{
          filters: [%{field: :test_run_id, op: :==, value: feature_test.id}]
        })

      assert length(test_case_runs) == 1
      test_case_run = hd(test_case_runs)
      assert test_case_run.is_new == false
    end

    test "marks test_case_run as not new once the default branch reaches the commit a merge queue ran it on" do
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      repository = GitHistory.repository_id(project.account_id, "git@github.com:acme/app.git")

      GitHistory.record_commits(repository, "sha1", [
        %{sha: "main1", parents: [], committed_at: ~U[2026-09-01 00:00:00Z]},
        %{sha: "queued", parents: ["main1"], committed_at: ~U[2026-09-01 00:01:00Z]},
        %{sha: "dropped", parents: ["main1"], committed_at: ~U[2026-09-01 00:02:00Z]}
      ])

      GitHistory.record_branch_head(repository, "main", "queued", "main")

      run = fn git_branch, git_commit_sha, name ->
        {:ok, test} =
          Tests.create_test(%{
            id: UUIDv7.generate(),
            project_id: project.id,
            account_id: account.id,
            duration: 1000,
            status: "success",
            model_identifier: "Mac15,6",
            macos_version: "14.0",
            xcode_version: "15.0",
            git_branch: git_branch,
            git_commit_sha: git_commit_sha,
            ran_at: NaiveDateTime.utc_now(),
            is_ci: true,
            test_modules: [
              %{
                name: "QueueModule",
                status: "success",
                duration: 1000,
                test_cases: [%{name: name, status: "success", duration: 500}]
              }
            ]
          })

        {[test_case_run], _meta} =
          Tests.list_test_case_runs(%{filters: [%{field: :test_run_id, op: :==, value: test.id}]})

        test_case_run
      end

      run.("gh-readonly-queue/main/pr-1-queued", "queued", "testMerged")
      run.("gh-readonly-queue/main/pr-2-dropped", "dropped", "testDropped")

      assert run.("feature", "feature1", "testMerged").is_new == false
      assert run.("feature", "feature1", "testDropped").is_new == true
    end

    test "non-CI runs on default branch do not affect is_new detection" do
      # Given - a project with a non-CI test run on main
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account

      # Create a non-CI test run on main
      non_ci_main_attrs = %{
        id: UUIDv7.generate(),
        project_id: project.id,
        account_id: account.id,
        duration: 1000,
        status: "success",
        model_identifier: "Mac15,6",
        macos_version: "14.0",
        xcode_version: "15.0",
        git_branch: "main",
        git_commit_sha: "main123",
        ran_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -3600),
        is_ci: false,
        test_modules: [
          %{
            name: "LocalTestModule",
            status: "success",
            duration: 1000,
            test_cases: [
              %{
                name: "testLocalOnly",
                status: "success",
                duration: 500
              }
            ]
          }
        ]
      }

      {:ok, _non_ci_test} = Tests.create_test(non_ci_main_attrs)

      # When - create a CI test run on feature branch with the same test case
      ci_feature_attrs = %{
        id: UUIDv7.generate(),
        project_id: project.id,
        account_id: account.id,
        duration: 1000,
        status: "success",
        model_identifier: "Mac15,6",
        macos_version: "14.0",
        xcode_version: "15.0",
        git_branch: "feature-branch",
        git_commit_sha: "feature123",
        ran_at: NaiveDateTime.utc_now(),
        is_ci: true,
        test_modules: [
          %{
            name: "LocalTestModule",
            status: "success",
            duration: 1000,
            test_cases: [
              %{
                name: "testLocalOnly",
                status: "success",
                duration: 500
              }
            ]
          }
        ]
      }

      {:ok, ci_test} = Tests.create_test(ci_feature_attrs)

      # Then - the test case run should still be marked as new (non-CI runs don't count)
      {test_case_runs, _meta} =
        Tests.list_test_case_runs(%{
          filters: [%{field: :test_run_id, op: :==, value: ci_test.id}]
        })

      assert length(test_case_runs) == 1
      test_case_run = hd(test_case_runs)
      assert test_case_run.is_new == true
    end

    test "mixed new and existing test cases in same run" do
      # Given - a project with one test case already on main
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account

      # Create a CI test run on main with one test case
      main_test_attrs = %{
        id: UUIDv7.generate(),
        project_id: project.id,
        account_id: account.id,
        duration: 1000,
        status: "success",
        model_identifier: "Mac15,6",
        macos_version: "14.0",
        xcode_version: "15.0",
        git_branch: "main",
        git_commit_sha: "main123",
        ran_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -3600),
        is_ci: true,
        test_modules: [
          %{
            name: "MixedTestModule",
            status: "success",
            duration: 1000,
            test_cases: [
              %{
                name: "testExisting",
                status: "success",
                duration: 500
              }
            ]
          }
        ]
      }

      {:ok, _main_test} = Tests.create_test(main_test_attrs)

      # When - create a test run on feature branch with both existing and new test cases
      feature_test_attrs = %{
        id: UUIDv7.generate(),
        project_id: project.id,
        account_id: account.id,
        duration: 2000,
        status: "success",
        model_identifier: "Mac15,6",
        macos_version: "14.0",
        xcode_version: "15.0",
        git_branch: "feature-branch",
        git_commit_sha: "feature123",
        ran_at: NaiveDateTime.utc_now(),
        is_ci: true,
        test_modules: [
          %{
            name: "MixedTestModule",
            status: "success",
            duration: 2000,
            test_cases: [
              %{
                name: "testExisting",
                status: "success",
                duration: 500
              },
              %{
                name: "testBrandNew",
                status: "success",
                duration: 500
              }
            ]
          }
        ]
      }

      {:ok, feature_test} = Tests.create_test(feature_test_attrs)

      # Then - one should be new, one should not
      {test_case_runs, _meta} =
        Tests.list_test_case_runs(%{
          filters: [%{field: :test_run_id, op: :==, value: feature_test.id}]
        })

      assert length(test_case_runs) == 2

      existing_run = Enum.find(test_case_runs, &(&1.name == "testExisting"))
      new_run = Enum.find(test_case_runs, &(&1.name == "testBrandNew"))

      assert existing_run.is_new == false
      assert new_run.is_new == true
    end

    test "creates only one first_run event even when test case is run multiple times" do
      # Given - a project with default_branch "main"
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account

      test_module = %{
        name: "RepeatedNewModule",
        status: "success",
        duration: 1000,
        test_cases: [
          %{
            name: "testRepeatedNew",
            status: "success",
            duration: 500
          }
        ]
      }

      # When - run the same new test case twice on a feature branch
      {:ok, test1} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 1000,
          status: "success",
          model_identifier: "Mac15,6",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "feature-branch",
          git_commit_sha: "abc123",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          test_modules: [test_module]
        })

      {:ok, _test2} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 1000,
          status: "success",
          model_identifier: "Mac15,6",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "feature-branch",
          git_commit_sha: "def456",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          test_modules: [test_module]
        })

      # Then - there should be exactly one first_run event
      {test_case_runs, _meta} =
        Tests.list_test_case_runs(%{
          filters: [%{field: :test_run_id, op: :==, value: test1.id}]
        })

      test_case_id = hd(test_case_runs).test_case_id

      {events, _meta} = Tests.list_test_case_events(test_case_id)
      first_run_events = Enum.filter(events, &(&1.event_type == "first_run"))
      assert length(first_run_events) == 1
    end
  end

  describe "list_test_case_events/2" do
    test "lists events for a test case ordered by inserted_at desc" do
      # Given
      user = AccountsFixtures.user_fixture(preload: [:account])
      test_case_id = Ecto.UUID.generate()
      event1_id = Ecto.UUID.generate()
      event2_id = Ecto.UUID.generate()
      now = NaiveDateTime.utc_now()

      IngestRepo.insert_all(TestCaseEvent, [
        %{
          id: event1_id,
          test_case_id: test_case_id,
          event_type: "marked_flaky",
          actor_id: user.account.id,
          inserted_at: now
        },
        %{
          id: event2_id,
          test_case_id: test_case_id,
          event_type: "muted",
          actor_id: nil,
          inserted_at: now
        }
      ])

      # When
      {events, meta} = Tests.list_test_case_events(test_case_id)

      # Then
      assert length(events) == 2
      assert meta.total_count == 2
      event_ids = Enum.map(events, & &1.id)
      assert event1_id in event_ids
      assert event2_id in event_ids
    end

    test "paginates events correctly" do
      # Given
      test_case_id = Ecto.UUID.generate()
      now = NaiveDateTime.utc_now()

      events =
        for _ <- 1..5 do
          %{
            id: Ecto.UUID.generate(),
            test_case_id: test_case_id,
            event_type: "marked_flaky",
            actor_id: nil,
            inserted_at: now
          }
        end

      IngestRepo.insert_all(TestCaseEvent, events)

      # When
      {events, meta} = Tests.list_test_case_events(test_case_id, %{page: 1, page_size: 2})

      # Then
      assert length(events) == 2
      assert meta.total_count == 5
      assert meta.total_pages == 3
      assert meta.current_page == 1
    end

    test "loads actor" do
      # Given
      user = AccountsFixtures.user_fixture(preload: [:account])
      test_case_id = Ecto.UUID.generate()
      now = NaiveDateTime.utc_now()

      IngestRepo.insert_all(TestCaseEvent, [
        %{
          id: Ecto.UUID.generate(),
          test_case_id: test_case_id,
          event_type: "marked_flaky",
          actor_id: user.account.id,
          inserted_at: now
        }
      ])

      # When
      {[event], _meta} = Tests.list_test_case_events(test_case_id)

      # Then
      assert event.actor.id == user.account.id
      assert event.actor.name == user.account.name
    end
  end

  describe "test_case_states materialized view" do
    test "projects control-plane events into test_case_states" do
      # Given
      project = ProjectsFixtures.project_fixture()
      test_case = RunsFixtures.test_case_fixture(project_id: project.id)
      IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])

      # When
      {:ok, _} = Tests.update_test_case(test_case.id, %{state: "muted"})

      # Then
      assert %{state: "muted"} = projected_test_case_state(project.id, test_case.id)
    end

    test "a flaky event does not clobber the state set by an earlier mute" do
      # This is the bug the whole move exists to fix, in its final form. Both
      # columns used to share a row, so writing one carried the other along and
      # a concurrent change to it was lost. Each event now sets only the column
      # it is about and leaves the other NULL, so resolving them independently
      # is the thing that has to hold.
      # Given
      project = ProjectsFixtures.project_fixture()
      test_case = RunsFixtures.test_case_fixture(project_id: project.id)
      IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])

      # When
      {:ok, _} = Tests.update_test_case(test_case.id, %{state: "muted"})
      {:ok, _} = Tests.update_test_case(test_case.id, %{is_flaky: true})

      # Then
      assert %{state: "muted", is_flaky: true} = projected_test_case_state(project.id, test_case.id)
    end

    test "an unmute after a mute resolves back to enabled" do
      # Given
      project = ProjectsFixtures.project_fixture()
      test_case = RunsFixtures.test_case_fixture(project_id: project.id)
      IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])

      # When
      {:ok, _} = Tests.update_test_case(test_case.id, %{state: "muted"})
      {:ok, _} = Tests.update_test_case(test_case.id, %{state: "enabled"})

      # Then
      assert %{state: "enabled"} = projected_test_case_state(project.id, test_case.id)
    end
  end

  # Resolves the projection the same way `Tuist.Tests` does: each column from
  # its own event stream, ignoring the rows that left it NULL.
  defp projected_test_case_state(project_id, test_case_id) do
    ClickHouseRepo.one(
      from(s in TestCaseState,
        where: s.project_id == ^project_id and s.test_case_id == ^test_case_id,
        group_by: s.test_case_id,
        select: %{
          state: fragment("argMaxIf(?, ?, isNotNull(?))", s.state, s.inserted_at, s.state),
          is_flaky: fragment("argMaxIf(?, ?, isNotNull(?))", s.is_flaky, s.inserted_at, s.is_flaky)
        }
      )
    )
  end

  describe "test_case_current_states materialized view" do
    # `test_case_current_states` is the pre-aggregated read counterpart of the
    # `test_case_states` ledger: the ledger MV cascades into it, and readers
    # finalize with `argMaxIfMerge`. These mirror the ledger-MV tests above so
    # the aggregate is proven to resolve state the same way, since PR2 points the
    # `Tuist.Tests` readers at this table.

    test "cascades control-plane events into the aggregate current state" do
      # Given
      project = ProjectsFixtures.project_fixture()
      test_case = RunsFixtures.test_case_fixture(project_id: project.id)
      IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])

      # When
      {:ok, _} = Tests.update_test_case(test_case.id, %{state: "muted"})

      # Then
      assert %{state: "muted"} = current_test_case_state(project.id, test_case.id)
    end

    test "a flaky event does not clobber the state set by an earlier mute" do
      # The core invariant, carried through the aggregate: each column is folded
      # from its own non-null event stream via `argMaxIf`, so a later
      # `marked_flaky` (state NULL) cannot revert the mute.
      # Given
      project = ProjectsFixtures.project_fixture()
      test_case = RunsFixtures.test_case_fixture(project_id: project.id)
      IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])

      # When
      {:ok, _} = Tests.update_test_case(test_case.id, %{state: "muted"})
      {:ok, _} = Tests.update_test_case(test_case.id, %{is_flaky: true})

      # Then
      assert %{state: "muted", is_flaky: true} = current_test_case_state(project.id, test_case.id)
    end

    test "an unmute after a mute resolves back to enabled" do
      # Given
      project = ProjectsFixtures.project_fixture()
      test_case = RunsFixtures.test_case_fixture(project_id: project.id)
      IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])

      # When
      {:ok, _} = Tests.update_test_case(test_case.id, %{state: "muted"})
      {:ok, _} = Tests.update_test_case(test_case.id, %{state: "enabled"})

      # Then
      assert %{state: "enabled"} = current_test_case_state(project.id, test_case.id)
    end

    test "a never-touched test case has no aggregate row" do
      # Given
      project = ProjectsFixtures.project_fixture()
      test_case = RunsFixtures.test_case_fixture(project_id: project.id)
      IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])

      # Then — no control-plane event ever fired, so nothing projects here and
      # the reader falls back to defaults on its own.
      assert current_test_case_state(project.id, test_case.id) == nil
    end

    test "is_flaky resolves back to a real false (not 0) after unmark" do
      # Guards the Nullable(Bool)-inside-AggregateFunction round-trip: the merge
      # must yield a boolean `false`, not the integer `0`, and unmarking flaky
      # must not disturb the mute set on its own column.
      # Given
      project = ProjectsFixtures.project_fixture()
      test_case = RunsFixtures.test_case_fixture(project_id: project.id)
      IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])

      # When
      {:ok, _} = Tests.update_test_case(test_case.id, %{state: "muted"})
      {:ok, _} = Tests.update_test_case(test_case.id, %{is_flaky: true})
      {:ok, _} = Tests.update_test_case(test_case.id, %{is_flaky: false})

      # Then
      assert %{state: "muted", is_flaky: false} = current_test_case_state(project.id, test_case.id)
    end

    test "a flaky-only test case resolves to the enabled default through the reader" do
      # The aggregate stores a null state for a test case that only ever had a
      # flaky event; the reader's normalization must turn that null into the
      # `enabled` default while keeping is_flaky true. Exercised end-to-end via
      # `get_test_case_by_id/1`, which reads `resolve_test_case_state/2`.
      # Given
      project = ProjectsFixtures.project_fixture()
      test_case = RunsFixtures.test_case_fixture(project_id: project.id)
      IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])

      # When
      {:ok, _} = Tests.update_test_case(test_case.id, %{is_flaky: true})

      # Then
      assert {:ok, %{state: "enabled", is_flaky: true}} = Tests.get_test_case_by_id(test_case.id)
    end
  end

  # Resolves the current state from the aggregate table the way the PR2 readers
  # will: finalize each column's `argMaxIf` state with `argMaxIfMerge`, grouped
  # by the key (partial states are not merged synchronously).
  defp current_test_case_state(project_id, test_case_id) do
    ClickHouseRepo.one(
      from(s in TestCaseCurrentState,
        where: s.project_id == ^project_id and s.test_case_id == ^test_case_id,
        group_by: [s.project_id, s.test_case_id],
        select: %{
          state: fragment("argMaxIfMerge(state)"),
          is_flaky: fragment("argMaxIfMerge(is_flaky)")
        }
      )
    )
  end

  describe "update_test_case/3 with event creation" do
    test "creates marked_flaky event when is_flaky changes from false to true" do
      # Given
      user = AccountsFixtures.user_fixture(preload: [:account])
      project = ProjectsFixtures.project_fixture(account: user.account)
      token = AccountsFixtures.account_token_fixture(account: user.account, scopes: ["mcp"])

      %Subscription{}
      |> Subscription.changeset(%{
        id: "sub_marked_flaky_#{Ecto.UUID.generate()}",
        user_id: user.id,
        account_token_id: token.id,
        account_id: user.account.id,
        project_id: project.id,
        event_name: "test_case.marked_flaky",
        callback_url: "https://example.com/events",
        signing_secret: "whsec_" <> Base.encode64(:crypto.strong_rand_bytes(32)),
        refresh_before: DateTime.utc_now() |> DateTime.add(3600, :second) |> DateTime.truncate(:second)
      })
      |> Repo.insert!()

      test_case = RunsFixtures.test_case_fixture(project_id: project.id, is_flaky: false)
      IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])

      # When
      {:ok, _updated} =
        Tests.update_test_case(
          test_case.id,
          %{is_flaky: true},
          actor_id: user.account.id
        )

      # Then
      {events, _meta} = Tests.list_test_case_events(test_case.id)
      assert length(events) == 1
      assert hd(events).event_type == "marked_flaky"
      assert hd(events).actor_id == user.account.id
      assert_enqueued(worker: FanoutWorker, args: %{"project_id" => project.id, "test_case_id" => test_case.id})
    end

    test "creates unmarked_flaky event when is_flaky changes from true to false" do
      # Given
      project = ProjectsFixtures.project_fixture()
      user = AccountsFixtures.user_fixture(preload: [:account])
      test_case = RunsFixtures.test_case_fixture(project_id: project.id, is_flaky: true)
      IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])

      # When
      {:ok, _updated} =
        Tests.update_test_case(
          test_case.id,
          %{is_flaky: false},
          actor_id: user.account.id
        )

      # Then
      {events, _meta} = Tests.list_test_case_events(test_case.id)
      assert length(events) == 1
      assert hd(events).event_type == "unmarked_flaky"
    end

    test "creates muted event when is_quarantined changes from false to true (derived state change)" do
      # Given
      project = ProjectsFixtures.project_fixture()
      test_case = RunsFixtures.test_case_fixture(project_id: project.id, is_quarantined: false)
      IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])

      # When
      {:ok, _updated} = Tests.update_test_case(test_case.id, %{state: "muted"})

      # Then
      {events, _meta} = Tests.list_test_case_events(test_case.id)
      assert length(events) == 1
      assert hd(events).event_type == "muted"
      assert is_nil(hd(events).actor)
    end

    test "creates skipped event when state transitions from enabled to skipped" do
      project = ProjectsFixtures.project_fixture()
      test_case = RunsFixtures.test_case_fixture(project_id: project.id, state: "enabled")
      IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])

      {:ok, _updated} = Tests.update_test_case(test_case.id, %{state: "skipped"})

      {events, _meta} = Tests.list_test_case_events(test_case.id)
      assert length(events) == 1
      assert hd(events).event_type == "skipped"
    end

    test "creates unskipped event when a skipped test case goes back to enabled" do
      project = ProjectsFixtures.project_fixture()
      test_case = RunsFixtures.test_case_fixture(project_id: project.id, state: "skipped")
      IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])

      {:ok, _updated} = Tests.update_test_case(test_case.id, %{state: "enabled"})

      {events, _meta} = Tests.list_test_case_events(test_case.id)
      assert length(events) == 1
      assert hd(events).event_type == "unskipped"
    end

    test "creates skipped event when transitioning from muted to skipped" do
      project = ProjectsFixtures.project_fixture()
      test_case = RunsFixtures.test_case_fixture(project_id: project.id, state: "muted")
      IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])

      {:ok, _updated} = Tests.update_test_case(test_case.id, %{state: "skipped"})

      {events, _meta} = Tests.list_test_case_events(test_case.id)
      assert length(events) == 1
      assert hd(events).event_type == "skipped"
    end

    test "creates multiple events when both is_flaky and state change" do
      # Given
      project = ProjectsFixtures.project_fixture()
      user = AccountsFixtures.user_fixture(preload: [:account])
      test_case = RunsFixtures.test_case_fixture(project_id: project.id, is_flaky: false)
      IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])

      # When
      {:ok, _updated} =
        Tests.update_test_case(
          test_case.id,
          %{is_flaky: true, state: "muted"},
          actor_id: user.account.id
        )

      # Then
      {events, _meta} = Tests.list_test_case_events(test_case.id)
      assert length(events) == 2
      event_types = Enum.map(events, & &1.event_type)
      assert "marked_flaky" in event_types
      assert "muted" in event_types
    end

    test "dispatches :marked_flaky to Automations on user-driven updates" do
      # Given
      project = ProjectsFixtures.project_fixture()
      user = AccountsFixtures.user_fixture(preload: [:account])
      test_case = RunsFixtures.test_case_fixture(project_id: project.id, is_flaky: false)
      IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])

      expected_test_case_id = test_case.id
      expected_project_id = project.id

      expect(Automations, :dispatch_test_case_event, fn :marked_flaky,
                                                        %{id: ^expected_test_case_id, project_id: ^expected_project_id} ->
        :ok
      end)

      # When / Then
      {:ok, _updated} =
        Tests.update_test_case(test_case.id, %{is_flaky: true}, actor_id: user.account.id)
    end

    test "dispatches :unmarked_flaky to Automations on user-driven updates" do
      # Given
      project = ProjectsFixtures.project_fixture()
      user = AccountsFixtures.user_fixture(preload: [:account])
      test_case = RunsFixtures.test_case_fixture(project_id: project.id, is_flaky: true)
      IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])

      expected_test_case_id = test_case.id

      expect(Automations, :dispatch_test_case_event, fn :unmarked_flaky, %{id: ^expected_test_case_id} ->
        :ok
      end)

      # When / Then
      {:ok, _updated} =
        Tests.update_test_case(test_case.id, %{is_flaky: false}, actor_id: user.account.id)
    end

    test "dispatches automation events even when actor_id is nil so automation chains compose" do
      # Given an update with no actor_id (system / automation-driven), we
      # still fan out to event-driven automations: a `flaky_run_count`
      # alert that marks a test as flaky should be able to trigger a
      # downstream `test_updated` alert subscribed to `marked_flaky`.
      project = ProjectsFixtures.project_fixture()
      test_case = RunsFixtures.test_case_fixture(project_id: project.id, is_flaky: false)
      IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])

      expected_test_case_id = test_case.id

      expect(Automations, :dispatch_test_case_event, fn :marked_flaky, %{id: ^expected_test_case_id} ->
        :ok
      end)

      # When / Then
      {:ok, _updated} = Tests.update_test_case(test_case.id, %{is_flaky: true})
    end

    test "broadcasts {:test_case_updated, payload} on the test_case topic when state or is_flaky changes" do
      # Given
      project = ProjectsFixtures.project_fixture()
      test_case = RunsFixtures.test_case_fixture(project_id: project.id, is_flaky: false, state: "enabled")
      IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])

      :ok = Tuist.PubSub.subscribe(Tests.test_case_topic(test_case.id))
      test_case_id = test_case.id

      # When
      {:ok, _updated} = Tests.update_test_case(test_case.id, %{is_flaky: true, state: "muted"})

      # Then
      assert_receive {:test_case_updated,
                      %{
                        id: ^test_case_id,
                        is_flaky: true,
                        state: "muted",
                        event_types: event_types
                      }},
                     500

      assert :marked_flaky in event_types
      assert :muted in event_types
    end

    test "records alert_id on the event when :alert_id is passed in opts" do
      # Given
      project = ProjectsFixtures.project_fixture()
      test_case = RunsFixtures.test_case_fixture(project_id: project.id, state: "enabled")
      IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])

      alert =
        AutomationsFixtures.automation_alert_fixture(
          project: project,
          name: "Auto-quarantine"
        )

      # When — simulate the automation calling update_test_case (no actor, but
      # carrying alert_id for attribution).
      {:ok, _updated} =
        Tests.update_test_case(test_case.id, %{state: "muted"}, alert_id: alert.id)

      # Then
      {events, _meta} = Tests.list_test_case_events(test_case.id)
      muted_event = Enum.find(events, &(&1.event_type == "muted"))

      assert muted_event
      assert muted_event.alert_id == alert.id
      assert muted_event.actor_id == nil

      # The preloaded alert gives the UI the name to attribute.
      assert muted_event.alert.name == "Auto-quarantine"
    end

    test "user-then-automation chain: the LAST broadcast carries the automation-applied state" do
      # Regression: when a user action fires an automation that mutates the
      # test case (e.g. user marks → automation mutes), the nested call's
      # broadcast must arrive AFTER the outer call's broadcast so the
      # LiveView ends up reflecting the muted state — not the pre-automation
      # "enabled" snapshot captured by the outer call.
      project = ProjectsFixtures.project_fixture()
      user = AccountsFixtures.user_fixture(preload: [:account])
      test_case = RunsFixtures.test_case_fixture(project_id: project.id, is_flaky: false, state: "enabled")
      IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])

      AutomationsFixtures.automation_alert_fixture(
        project: project,
        monitor_type: "test_updated",
        trigger_config: %{"events" => ["marked_flaky"]},
        trigger_actions: [%{"type" => "change_state", "state" => "muted"}]
      )

      :ok = Tuist.PubSub.subscribe(Tests.test_case_topic(test_case.id))

      {:ok, _updated} = Tests.update_test_case(test_case.id, %{is_flaky: true}, actor_id: user.account.id)

      # First broadcast: the user's mark, with the pre-automation state.
      assert_receive {:test_case_updated, %{is_flaky: true, state: "enabled", event_types: [:marked_flaky]}}, 500
      # Second broadcast: the nested automation write, with state flipped.
      assert_receive {:test_case_updated, %{state: "muted", event_types: [:muted]}}, 500
    end

    test "does not broadcast when neither is_flaky nor state changed" do
      # Given
      project = ProjectsFixtures.project_fixture()
      test_case = RunsFixtures.test_case_fixture(project_id: project.id, is_flaky: false, state: "enabled")
      IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])

      :ok = Tuist.PubSub.subscribe(Tests.test_case_topic(test_case.id))

      # When — no-op update (same is_flaky, no state).
      {:ok, _updated} = Tests.update_test_case(test_case.id, %{is_flaky: false})

      # Then
      refute_receive {:test_case_updated, _}, 100
    end
  end

  describe "automation flow ↔ TestCase.state ⁄ test_case_events consistency invariant" do
    # The Apr 30 → May 5 drift on a customer project (PR #10601) was caused by
    # the pre-`a3e34233da` `ActionExecutor` dispatching each automation
    # attribute action through its own `update_test_case/3` call. Each call did
    # a read-modify-write against `test_cases`; the second call's read missed
    # the first call's just-written row, so the second write reverted `state`
    # while leaving the first call's `muted` event in place.
    #
    # `a3e34233da` coalesces all attribute-mutating actions into one
    # `update_test_case/3`. These tests guard that invariant at the integration
    # level: after a multi-action automation run, `TestCase.state` (used by the
    # quarantined-tests list) and the latest quarantine event in
    # `test_case_events` (used by analytics replay) must agree on whether the
    # test is currently quarantined. If a future refactor reintroduces
    # sequential dispatch, these tests fail.

    test "[change_state: muted, add_label: flaky] writes a single coalesced row whose state and event agree" do
      project = ProjectsFixtures.project_fixture()

      test_case =
        RunsFixtures.test_case_fixture(project_id: project.id, state: "enabled", is_flaky: false)

      IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])

      assert :ok =
               ActionExecutor.execute_actions(
                 [
                   %{"type" => "change_state", "state" => "muted"},
                   %{"type" => "add_label", "label" => "flaky"}
                 ],
                 %{name: "Auto", project_id: project.id},
                 %{type: :test_case, id: test_case.id}
               )

      assert {:ok, %{state: "muted", is_flaky: true}} = Tests.get_test_case_by_id(test_case.id)
      assert_state_event_agree(test_case.id)
    end

    test "[remove_label: flaky, change_state: enabled] (recovery) writes a single coalesced row whose state and event agree" do
      project = ProjectsFixtures.project_fixture()

      test_case =
        RunsFixtures.test_case_fixture(project_id: project.id, state: "muted", is_flaky: true)

      IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])

      assert :ok =
               ActionExecutor.execute_actions(
                 [
                   %{"type" => "remove_label", "label" => "flaky"},
                   %{"type" => "change_state", "state" => "enabled"}
                 ],
                 %{name: "Auto", project_id: project.id},
                 %{type: :test_case, id: test_case.id}
               )

      assert {:ok, %{state: "enabled", is_flaky: false}} = Tests.get_test_case_by_id(test_case.id)
      assert_state_event_agree(test_case.id)
    end

    test "ActionExecutor issues exactly one update_test_case call per automation, not one per action" do
      # Direct guard against the pre-coalesce dispatch shape — it's the
      # observable behaviour difference that made drift possible. Counting
      # update_test_case calls is the cheapest way to keep the coalescing
      # contract from regressing without depending on a ClickHouse
      # part-visibility race that's hard to reproduce in tests.
      project = ProjectsFixtures.project_fixture()

      test_case =
        RunsFixtures.test_case_fixture(project_id: project.id, state: "enabled", is_flaky: false)

      IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])

      expect(Tests, :update_test_case, 1, fn id, attrs, opts ->
        Mimic.call_original(Tests, :update_test_case, [id, attrs, opts])
      end)

      assert :ok =
               ActionExecutor.execute_actions(
                 [
                   %{"type" => "change_state", "state" => "muted"},
                   %{"type" => "add_label", "label" => "flaky"}
                 ],
                 %{name: "Auto", project_id: project.id},
                 %{type: :test_case, id: test_case.id}
               )
    end
  end

  defp assert_state_event_agree(test_case_id) do
    {:ok, %{state: state}} = Tests.get_test_case_by_id(test_case_id)

    last_quarantine_event_type =
      ClickHouseRepo.one(
        from(e in TestCaseEvent,
          where: e.test_case_id == ^test_case_id,
          where: e.event_type in ^Tests.quarantine_event_types(),
          order_by: [desc: e.inserted_at],
          limit: 1,
          select: e.event_type
        )
      )

    state_says_quarantined = state in Tests.active_quarantine_states()
    event_says_quarantined = last_quarantine_event_type in Tests.active_quarantine_event_types()

    assert state_says_quarantined == event_says_quarantined,
           "drift: state=#{inspect(state)} last_quarantine_event=#{inspect(last_quarantine_event_type)}"
  end

  describe "list_quarantined_test_cases/2" do
    test "returns empty list when no quarantined test cases exist" do
      project = ProjectsFixtures.project_fixture()

      {quarantined_tests, meta} = Tests.list_quarantined_test_cases(project.id, %{})

      assert quarantined_tests == []
      assert meta.total_count == 0
      assert meta.total_pages == 0
    end

    test "returns quarantined test cases for a project" do
      project = ProjectsFixtures.project_fixture()

      test_case =
        RunsFixtures.test_case_fixture(
          project_id: project.id,
          name: "quarantinedTest",
          module_name: "QuarantineModule",
          is_quarantined: true
        )

      IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])

      RunsFixtures.test_case_event_fixture(
        test_case_id: test_case.id,
        event_type: "muted"
      )

      {quarantined_tests, meta} = Tests.list_quarantined_test_cases(project.id, %{})

      assert length(quarantined_tests) == 1
      assert meta.total_count == 1

      quarantined_test = hd(quarantined_tests)
      assert quarantined_test.name == "quarantinedTest"
      assert quarantined_test.module_name == "QuarantineModule"
    end

    test "returns skipped test cases alongside muted ones" do
      project = ProjectsFixtures.project_fixture()

      muted_test_case =
        RunsFixtures.test_case_fixture(
          project_id: project.id,
          name: "mutedTest",
          state: "muted"
        )

      skipped_test_case =
        RunsFixtures.test_case_fixture(
          project_id: project.id,
          name: "skippedTest",
          state: "skipped"
        )

      IngestRepo.insert_all(TestCase, [
        TuistTestSupport.Utilities.insertable_attrs(muted_test_case),
        TuistTestSupport.Utilities.insertable_attrs(skipped_test_case)
      ])

      {results, meta} = Tests.list_quarantined_test_cases(project.id, %{})

      assert meta.total_count == 2
      names = Enum.map(results, & &1.name)
      assert "mutedTest" in names
      assert "skippedTest" in names

      states = Enum.map(results, & &1.state)
      assert "muted" in states
      assert "skipped" in states
    end

    test "supports filtering by state to show only skipped test cases" do
      project = ProjectsFixtures.project_fixture()

      muted_test_case =
        RunsFixtures.test_case_fixture(
          project_id: project.id,
          name: "mutedTest",
          state: "muted"
        )

      skipped_test_case =
        RunsFixtures.test_case_fixture(
          project_id: project.id,
          name: "skippedTest",
          state: "skipped"
        )

      IngestRepo.insert_all(TestCase, [
        TuistTestSupport.Utilities.insertable_attrs(muted_test_case),
        TuistTestSupport.Utilities.insertable_attrs(skipped_test_case)
      ])

      {results, meta} =
        Tests.list_quarantined_test_cases(project.id, %{
          filters: [%{field: :state, op: :==, value: "skipped"}]
        })

      assert meta.total_count == 1
      assert [%{name: "skippedTest", state: "skipped"}] = results
    end

    test "does not return duplicates when quarantined and marked_flaky events share the same timestamp" do
      # Given - simulate auto-quarantine which sets both is_flaky and is_quarantined
      # at the same time, creating two events with the same inserted_at
      project = ProjectsFixtures.project_fixture()

      test_case =
        RunsFixtures.test_case_fixture(
          project_id: project.id,
          name: "autoQuarantinedTest",
          module_name: "FlakyModule",
          is_quarantined: true,
          is_flaky: true
        )

      IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])

      # Create both events with the same timestamp (as update_test_case does)
      now = NaiveDateTime.utc_now()

      RunsFixtures.test_case_event_fixture(
        test_case_id: test_case.id,
        project_id: project.id,
        event_type: "muted",
        inserted_at: now
      )

      RunsFixtures.test_case_event_fixture(
        test_case_id: test_case.id,
        project_id: project.id,
        event_type: "marked_flaky",
        inserted_at: now
      )

      # When - filter by quarantined_by: :tuist to force the quarantine_info LEFT JOIN
      # to be evaluated (ClickHouse may optimize away unused joins otherwise)
      {quarantined_tests, meta} =
        Tests.list_quarantined_test_cases(project.id, %{
          filters: [%{field: :quarantined_by, op: :==, value: :tuist}]
        })

      # Then - should return exactly 1, not 2
      assert length(quarantined_tests) == 1
      assert meta.total_count == 1
      assert hd(quarantined_tests).name == "autoQuarantinedTest"
    end

    test "supports pagination" do
      project = ProjectsFixtures.project_fixture()

      for i <- 1..3 do
        test_case =
          RunsFixtures.test_case_fixture(
            project_id: project.id,
            name: "quarantinedTest#{i}",
            is_quarantined: true
          )

        IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])

        RunsFixtures.test_case_event_fixture(
          test_case_id: test_case.id,
          event_type: "muted"
        )
      end

      {page1, meta1} = Tests.list_quarantined_test_cases(project.id, %{page: 1, page_size: 2})
      assert length(page1) == 2
      assert meta1.total_count == 3
      assert meta1.total_pages == 2
      assert meta1.current_page == 1

      {page2, meta2} = Tests.list_quarantined_test_cases(project.id, %{page: 2, page_size: 2})
      assert length(page2) == 1
      assert meta2.current_page == 2
    end

    test "supports search filtering by name" do
      project = ProjectsFixtures.project_fixture()

      for name <- ["loginTest", "logoutTest", "profileTest"] do
        test_case =
          RunsFixtures.test_case_fixture(
            project_id: project.id,
            name: name,
            is_quarantined: true
          )

        IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])

        RunsFixtures.test_case_event_fixture(
          test_case_id: test_case.id,
          event_type: "muted"
        )
      end

      {results, meta} =
        Tests.list_quarantined_test_cases(project.id, %{
          filters: [%{field: :name, op: :ilike_and, value: "log"}]
        })

      assert length(results) == 2
      assert meta.total_count == 2
      names = Enum.map(results, & &1.name)
      assert "loginTest" in names
      assert "logoutTest" in names
    end

    test "supports ordering by name" do
      project = ProjectsFixtures.project_fixture()

      for name <- ["zebra", "alpha", "beta"] do
        test_case =
          RunsFixtures.test_case_fixture(
            project_id: project.id,
            name: name,
            is_quarantined: true
          )

        IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])

        RunsFixtures.test_case_event_fixture(
          test_case_id: test_case.id,
          event_type: "muted"
        )
      end

      {asc_results, _} =
        Tests.list_quarantined_test_cases(project.id, %{order_by: [:name], order_directions: [:asc]})

      assert Enum.map(asc_results, & &1.name) == ["alpha", "beta", "zebra"]

      {desc_results, _} =
        Tests.list_quarantined_test_cases(project.id, %{order_by: [:name], order_directions: [:desc]})

      assert Enum.map(desc_results, & &1.name) == ["zebra", "beta", "alpha"]
    end

    test "supports ordering by quarantined_at" do
      project = ProjectsFixtures.project_fixture()
      now = NaiveDateTime.utc_now()

      for {name, offset} <- [{"oldest", -3600}, {"middle", -1800}, {"newest", -60}] do
        test_case =
          RunsFixtures.test_case_fixture(
            project_id: project.id,
            name: name,
            is_quarantined: true
          )

        IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])

        RunsFixtures.test_case_event_fixture(
          test_case_id: test_case.id,
          project_id: project.id,
          event_type: "muted",
          inserted_at: NaiveDateTime.add(now, offset)
        )
      end

      {asc_results, _} =
        Tests.list_quarantined_test_cases(project.id, %{
          order_by: [:quarantined_at],
          order_directions: [:asc]
        })

      assert Enum.map(asc_results, & &1.name) == ["oldest", "middle", "newest"]

      {desc_results, _} =
        Tests.list_quarantined_test_cases(project.id, %{
          order_by: [:quarantined_at],
          order_directions: [:desc]
        })

      assert Enum.map(desc_results, & &1.name) == ["newest", "middle", "oldest"]
      assert Enum.all?(desc_results, & &1.quarantined_at)
    end

    test "quarantined_at reflects the current quarantine period after a re-quarantine" do
      project = ProjectsFixtures.project_fixture()
      now = NaiveDateTime.utc_now()

      test_case =
        RunsFixtures.test_case_fixture(
          project_id: project.id,
          name: "requarantinedTest",
          is_quarantined: true
        )

      IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])

      second_muted_at = NaiveDateTime.add(now, -1200)

      for {event_type, inserted_at} <- [
            {"muted", NaiveDateTime.add(now, -3600)},
            {"unmuted", NaiveDateTime.add(now, -2400)},
            {"muted", second_muted_at}
          ] do
        RunsFixtures.test_case_event_fixture(
          test_case_id: test_case.id,
          project_id: project.id,
          event_type: event_type,
          inserted_at: inserted_at
        )
      end

      {[quarantined_test], _} = Tests.list_quarantined_test_cases(project.id, %{})

      assert NaiveDateTime.compare(
               NaiveDateTime.truncate(quarantined_test.quarantined_at, :second),
               NaiveDateTime.truncate(second_muted_at, :second)
             ) == :eq
    end

    test "an automation re-quarantine is not attributed to an earlier manual actor" do
      project = ProjectsFixtures.project_fixture()
      user = AccountsFixtures.user_fixture(preload: [:account])
      now = NaiveDateTime.utc_now()

      test_case =
        RunsFixtures.test_case_fixture(
          project_id: project.id,
          name: "automationRequarantinedTest",
          is_quarantined: true
        )

      IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])

      automation_muted_at = NaiveDateTime.add(now, -1200)

      # A manual quarantine episode, reverted, then an automation (nil actor)
      # re-quarantines. ClickHouse aggregates skip NULLs, so a bare argMax
      # would resurrect the manual actor here.
      for {event_type, actor_id, inserted_at} <- [
            {"skipped", user.account.id, NaiveDateTime.add(now, -3600)},
            {"unskipped", user.account.id, NaiveDateTime.add(now, -2400)},
            {"muted", nil, automation_muted_at}
          ] do
        RunsFixtures.test_case_event_fixture(
          test_case_id: test_case.id,
          project_id: project.id,
          event_type: event_type,
          actor_id: actor_id,
          inserted_at: inserted_at
        )
      end

      {[quarantined_test], _} = Tests.list_quarantined_test_cases(project.id, %{})

      assert quarantined_test.quarantined_by_account_id == nil
      assert quarantined_test.quarantined_by_account_name == nil

      # A nil actor is also what an unmatched left join yields, so the
      # timestamp is what pins the aggregate to the automation event — and
      # proves attribution and `quarantined_at` describe the same one.
      assert NaiveDateTime.compare(
               NaiveDateTime.truncate(quarantined_test.quarantined_at, :second),
               NaiveDateTime.truncate(automation_muted_at, :second)
             ) == :eq
    end

    test "quarantined_at resets when the quarantine mode changes" do
      project = ProjectsFixtures.project_fixture()
      now = NaiveDateTime.utc_now()

      test_case =
        RunsFixtures.test_case_fixture(
          project_id: project.id,
          name: "modeChangedTest",
          state: "skipped"
        )

      IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])

      skipped_at = NaiveDateTime.add(now, -600)

      for {event_type, inserted_at} <- [
            {"muted", NaiveDateTime.add(now, -7200)},
            {"skipped", skipped_at}
          ] do
        RunsFixtures.test_case_event_fixture(
          test_case_id: test_case.id,
          project_id: project.id,
          event_type: event_type,
          inserted_at: inserted_at
        )
      end

      {[quarantined_test], _} = Tests.list_quarantined_test_cases(project.id, %{})

      assert quarantined_test.state == "skipped"

      assert NaiveDateTime.compare(
               NaiveDateTime.truncate(quarantined_test.quarantined_at, :second),
               NaiveDateTime.truncate(skipped_at, :second)
             ) == :eq
    end

    test "exposes when the latest quarantine event happened" do
      project = ProjectsFixtures.project_fixture()
      quarantined_at = NaiveDateTime.add(NaiveDateTime.utc_now(), -900)

      test_case =
        RunsFixtures.test_case_fixture(
          project_id: project.id,
          name: "quarantinedTest",
          is_quarantined: true
        )

      IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])

      RunsFixtures.test_case_event_fixture(
        test_case_id: test_case.id,
        project_id: project.id,
        event_type: "muted",
        inserted_at: quarantined_at
      )

      {[quarantined_test], _} = Tests.list_quarantined_test_cases(project.id, %{})

      assert NaiveDateTime.compare(
               NaiveDateTime.truncate(quarantined_test.quarantined_at, :second),
               NaiveDateTime.truncate(quarantined_at, :second)
             ) == :eq
    end

    test "does not return test cases from other projects" do
      project1 = ProjectsFixtures.project_fixture()
      project2 = ProjectsFixtures.project_fixture()

      test_case =
        RunsFixtures.test_case_fixture(
          project_id: project1.id,
          name: "quarantinedTest",
          is_quarantined: true
        )

      IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])

      RunsFixtures.test_case_event_fixture(
        test_case_id: test_case.id,
        event_type: "muted"
      )

      {project1_results, _} = Tests.list_quarantined_test_cases(project1.id, %{})
      assert length(project1_results) == 1

      {project2_results, _} = Tests.list_quarantined_test_cases(project2.id, %{})
      assert project2_results == []
    end

    test "filters by quarantined_by tuist (automatic quarantine)" do
      project = ProjectsFixtures.project_fixture()
      user = AccountsFixtures.user_fixture(preload: [:account])

      # Create a test case quarantined by Tuist (no actor_id)
      tuist_test_case =
        RunsFixtures.test_case_fixture(
          project_id: project.id,
          name: "tuistQuarantinedTest",
          is_quarantined: true
        )

      IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(tuist_test_case)])

      RunsFixtures.test_case_event_fixture(
        test_case_id: tuist_test_case.id,
        project_id: project.id,
        event_type: "muted",
        actor_id: nil
      )

      # Create a test case quarantined by a user
      user_test_case =
        RunsFixtures.test_case_fixture(
          project_id: project.id,
          name: "userQuarantinedTest",
          is_quarantined: true
        )

      IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(user_test_case)])

      RunsFixtures.test_case_event_fixture(
        test_case_id: user_test_case.id,
        project_id: project.id,
        event_type: "muted",
        actor_id: user.account.id
      )

      # Filter by Tuist
      {tuist_results, _} =
        Tests.list_quarantined_test_cases(project.id, %{
          filters: [%{field: :quarantined_by, op: :==, value: :tuist}]
        })

      assert length(tuist_results) == 1
      assert hd(tuist_results).name == "tuistQuarantinedTest"
    end

    test "filters by quarantined_by specific user" do
      project = ProjectsFixtures.project_fixture()
      user1 = AccountsFixtures.user_fixture(preload: [:account])
      user2 = AccountsFixtures.user_fixture(preload: [:account])

      # Create a test case quarantined by user1
      user1_test_case =
        RunsFixtures.test_case_fixture(
          project_id: project.id,
          name: "user1QuarantinedTest",
          is_quarantined: true
        )

      IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(user1_test_case)])

      RunsFixtures.test_case_event_fixture(
        test_case_id: user1_test_case.id,
        project_id: project.id,
        event_type: "muted",
        actor_id: user1.account.id
      )

      # Create a test case quarantined by user2
      user2_test_case =
        RunsFixtures.test_case_fixture(
          project_id: project.id,
          name: "user2QuarantinedTest",
          is_quarantined: true
        )

      IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(user2_test_case)])

      RunsFixtures.test_case_event_fixture(
        test_case_id: user2_test_case.id,
        project_id: project.id,
        event_type: "muted",
        actor_id: user2.account.id
      )

      # Filter by user1
      {user1_results, _} =
        Tests.list_quarantined_test_cases(project.id, %{
          filters: [%{field: :quarantined_by, op: :==, value: user1.account.id}]
        })

      assert length(user1_results) == 1
      assert hd(user1_results).name == "user1QuarantinedTest"
    end

    test "filters by module_name" do
      project = ProjectsFixtures.project_fixture()

      for {name, module_name} <- [
            {"test1", "AuthModule"},
            {"test2", "AuthModule"},
            {"test3", "PaymentModule"}
          ] do
        test_case =
          RunsFixtures.test_case_fixture(
            project_id: project.id,
            name: name,
            module_name: module_name,
            is_quarantined: true
          )

        IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])

        RunsFixtures.test_case_event_fixture(
          test_case_id: test_case.id,
          event_type: "muted"
        )
      end

      # Uses string field to match real URL-decoded filter format
      {results, meta} =
        Tests.list_quarantined_test_cases(project.id, %{
          filters: [%{field: "module_name", op: :=~, value: "Auth"}]
        })

      assert length(results) == 2
      assert meta.total_count == 2
      names = Enum.map(results, & &1.name)
      assert "test1" in names
      assert "test2" in names
    end

    test "filters by suite_name" do
      project = ProjectsFixtures.project_fixture()

      for {name, suite_name} <- [
            {"test1", "LoginSuite"},
            {"test2", "LoginSuite"},
            {"test3", "LogoutSuite"}
          ] do
        test_case =
          RunsFixtures.test_case_fixture(
            project_id: project.id,
            name: name,
            suite_name: suite_name,
            is_quarantined: true
          )

        IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])

        RunsFixtures.test_case_event_fixture(
          test_case_id: test_case.id,
          event_type: "muted"
        )
      end

      # Uses string field to match real URL-decoded filter format
      {results, meta} =
        Tests.list_quarantined_test_cases(project.id, %{
          filters: [%{field: "suite_name", op: :=~, value: "Login"}]
        })

      assert length(results) == 2
      assert meta.total_count == 2
      names = Enum.map(results, & &1.name)
      assert "test1" in names
      assert "test2" in names
    end

    test "excludes test cases whose latest version is no longer quarantined" do
      project = ProjectsFixtures.project_fixture()
      test_case_id = UUIDv7.generate()

      # Old version: quarantined
      old_version =
        RunsFixtures.test_case_fixture(
          id: test_case_id,
          project_id: project.id,
          name: "wasQuarantined",
          is_quarantined: true,
          inserted_at: ~N[2024-01-01 00:00:00.000000]
        )

      IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(old_version)])

      # Newer version: no longer quarantined (e.g. after unquarantine or re-ingestion)
      new_version =
        RunsFixtures.test_case_fixture(
          id: test_case_id,
          project_id: project.id,
          name: "wasQuarantined",
          is_quarantined: false,
          inserted_at: ~N[2024-01-02 00:00:00.000000]
        )

      IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(new_version)])

      RunsFixtures.test_case_event_fixture(
        test_case_id: test_case_id,
        event_type: "muted",
        inserted_at: ~N[2024-01-01 00:00:00.000000]
      )

      RunsFixtures.test_case_event_fixture(
        test_case_id: test_case_id,
        event_type: "unmuted",
        inserted_at: ~N[2024-01-02 00:00:00.000000]
      )

      {quarantined_tests, meta} = Tests.list_quarantined_test_cases(project.id, %{})

      assert quarantined_tests == []
      assert meta.total_count == 0
    end
  end

  describe "get_quarantine_actors/1" do
    test "returns empty list when no quarantined test cases exist" do
      project = ProjectsFixtures.project_fixture()

      actors = Tests.get_quarantine_actors(project.id)

      assert actors == []
    end

    test "returns empty list when all quarantined tests are automatic (no actor_id)" do
      project = ProjectsFixtures.project_fixture()

      test_case =
        RunsFixtures.test_case_fixture(
          project_id: project.id,
          name: "autoQuarantinedTest",
          is_quarantined: true
        )

      IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])

      RunsFixtures.test_case_event_fixture(
        test_case_id: test_case.id,
        project_id: project.id,
        event_type: "muted",
        actor_id: nil
      )

      actors = Tests.get_quarantine_actors(project.id)

      assert actors == []
    end

    test "excludes an actor whose manual quarantine an automation has superseded" do
      project = ProjectsFixtures.project_fixture()
      user = AccountsFixtures.user_fixture(preload: [:account])
      now = NaiveDateTime.utc_now()

      test_case =
        RunsFixtures.test_case_fixture(
          project_id: project.id,
          name: "automationRequarantinedTest",
          is_quarantined: true
        )

      IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])

      # The dropdown must not offer a user whose only attribution is a manual
      # episode they reverted themselves before an automation re-quarantined.
      # Every other test here has a single event per test case, which resolves
      # the same way with or without the NULL-aware aggregate.
      for {event_type, actor_id, inserted_at} <- [
            {"skipped", user.account.id, NaiveDateTime.add(now, -3600)},
            {"unskipped", user.account.id, NaiveDateTime.add(now, -2400)},
            {"muted", nil, NaiveDateTime.add(now, -1200)}
          ] do
        RunsFixtures.test_case_event_fixture(
          test_case_id: test_case.id,
          project_id: project.id,
          event_type: event_type,
          actor_id: actor_id,
          inserted_at: inserted_at
        )
      end

      assert Tests.get_quarantine_actors(project.id) == []
    end

    test "returns accounts that have quarantined test cases" do
      project = ProjectsFixtures.project_fixture()
      user = AccountsFixtures.user_fixture(preload: [:account])

      test_case =
        RunsFixtures.test_case_fixture(
          project_id: project.id,
          name: "userQuarantinedTest",
          is_quarantined: true
        )

      IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])

      RunsFixtures.test_case_event_fixture(
        test_case_id: test_case.id,
        project_id: project.id,
        event_type: "muted",
        actor_id: user.account.id
      )

      actors = Tests.get_quarantine_actors(project.id)

      assert length(actors) == 1
      assert hd(actors).id == user.account.id
    end

    test "returns unique accounts even if they quarantined multiple tests" do
      project = ProjectsFixtures.project_fixture()
      user = AccountsFixtures.user_fixture(preload: [:account])

      for i <- 1..3 do
        test_case =
          RunsFixtures.test_case_fixture(
            project_id: project.id,
            name: "quarantinedTest#{i}",
            is_quarantined: true
          )

        IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])

        RunsFixtures.test_case_event_fixture(
          test_case_id: test_case.id,
          project_id: project.id,
          event_type: "muted",
          actor_id: user.account.id
        )
      end

      actors = Tests.get_quarantine_actors(project.id)

      assert length(actors) == 1
      assert hd(actors).id == user.account.id
    end

    test "returns multiple accounts when different users quarantined tests" do
      project = ProjectsFixtures.project_fixture()
      user1 = AccountsFixtures.user_fixture(preload: [:account])
      user2 = AccountsFixtures.user_fixture(preload: [:account])

      # User1 quarantines a test
      test_case1 =
        RunsFixtures.test_case_fixture(
          project_id: project.id,
          name: "user1QuarantinedTest",
          is_quarantined: true
        )

      IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case1)])

      RunsFixtures.test_case_event_fixture(
        test_case_id: test_case1.id,
        project_id: project.id,
        event_type: "muted",
        actor_id: user1.account.id
      )

      # User2 quarantines a test
      test_case2 =
        RunsFixtures.test_case_fixture(
          project_id: project.id,
          name: "user2QuarantinedTest",
          is_quarantined: true
        )

      IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case2)])

      RunsFixtures.test_case_event_fixture(
        test_case_id: test_case2.id,
        project_id: project.id,
        event_type: "muted",
        actor_id: user2.account.id
      )

      actors = Tests.get_quarantine_actors(project.id)

      assert length(actors) == 2
      actor_ids = Enum.map(actors, & &1.id)
      assert user1.account.id in actor_ids
      assert user2.account.id in actor_ids
    end

    test "does not return actors from other projects" do
      project1 = ProjectsFixtures.project_fixture()
      project2 = ProjectsFixtures.project_fixture()
      user = AccountsFixtures.user_fixture(preload: [:account])

      test_case =
        RunsFixtures.test_case_fixture(
          project_id: project1.id,
          name: "quarantinedTest",
          is_quarantined: true
        )

      IngestRepo.insert_all(TestCase, [TuistTestSupport.Utilities.insertable_attrs(test_case)])

      RunsFixtures.test_case_event_fixture(
        test_case_id: test_case.id,
        project_id: project1.id,
        event_type: "muted",
        actor_id: user.account.id
      )

      actors1 = Tests.get_quarantine_actors(project1.id)
      assert length(actors1) == 1

      actors2 = Tests.get_quarantine_actors(project2.id)
      assert actors2 == []
    end
  end

  describe "create_test_case_run_attachment/1" do
    test "creates an attachment successfully" do
      # Given
      attachment_id = UUIDv7.generate()
      test_case_run_id = UUIDv7.generate()

      attrs = %{
        id: attachment_id,
        test_case_run_id: test_case_run_id,
        file_name: "crash-report.ips",
        content_type: "application/x-ips",
        inserted_at: NaiveDateTime.utc_now()
      }

      # When
      result = Tests.create_test_case_run_attachment(attrs)

      # Then
      assert {:ok, attachment} = result
      assert attachment.id == attachment_id
      assert attachment.test_case_run_id == test_case_run_id
      assert attachment.file_name == "crash-report.ips"
    end

    test "returns error for missing required fields" do
      # Given
      attrs = %{id: UUIDv7.generate()}

      # When
      result = Tests.create_test_case_run_attachment(attrs)

      # Then
      assert {:error, _changeset} = result
    end
  end

  describe "get_attachment_by_id/1" do
    test "returns attachment when it exists" do
      # Given
      test_case_run_id = UUIDv7.generate()

      attachment =
        RunsFixtures.test_case_run_attachment_fixture(
          test_case_run_id: test_case_run_id,
          file_name: "crash.ips"
        )

      # When
      result = Tests.get_attachment_by_id(attachment.id)

      # Then
      assert {:ok, a} = result
      assert a.id == attachment.id
      assert a.file_name == "crash.ips"
    end

    test "returns error when attachment does not exist" do
      # When
      result = Tests.get_attachment_by_id(UUIDv7.generate())

      # Then
      assert {:error, :not_found} = result
    end
  end

  describe "get_test_case_run_attachment/2" do
    test "returns the attachment for the given test case run" do
      test_case_run_id = UUIDv7.generate()

      attachment =
        RunsFixtures.test_case_run_attachment_fixture(test_case_run_id: test_case_run_id)

      assert {:ok, result} =
               Tests.get_test_case_run_attachment(test_case_run_id, attachment.id)

      assert result.id == attachment.id
    end

    test "uses a sequentially consistent read" do
      test_case_run_id = UUIDv7.generate()
      attachment_id = UUIDv7.generate()

      expect(ClickHouseRepo, :one, fn _query, opts ->
        assert opts == [settings: [select_sequential_consistency: 1]]
        nil
      end)

      assert {:error, :not_found} =
               Tests.get_test_case_run_attachment(test_case_run_id, attachment_id)
    end

    test "returns an error when the attachment belongs to another test case run" do
      attachment =
        RunsFixtures.test_case_run_attachment_fixture(test_case_run_id: UUIDv7.generate())

      assert {:error, :not_found} =
               Tests.get_test_case_run_attachment(UUIDv7.generate(), attachment.id)
    end
  end

  describe "get_attachment/2" do
    test "returns attachment matching test_case_run_id and file_name" do
      # Given
      run_id = UUIDv7.generate()

      attachment =
        RunsFixtures.test_case_run_attachment_fixture(
          test_case_run_id: run_id,
          file_name: "crash-report.ips"
        )

      # When
      result = Tests.get_attachment(run_id, "crash-report.ips")

      # Then
      assert {:ok, a} = result
      assert a.id == attachment.id
    end

    test "returns error when no matching attachment exists" do
      # When
      result = Tests.get_attachment(UUIDv7.generate(), "nonexistent.ips")

      # Then
      assert {:error, :not_found} = result
    end
  end

  describe "attachment_storage_key/1" do
    test "uses test_run_id path when test_run_id is present" do
      key =
        Tests.attachment_storage_key(%{
          account_handle: "MyOrg",
          project_handle: "MyProject",
          test_run_id: "run-789",
          test_case_run_id: "tcr-123",
          attachment_id: "att-456",
          file_name: "crash-report.ips"
        })

      assert key == "myorg/myproject/tests/runs/run-789/attachments/att-456/crash-report.ips"
    end

    test "falls back to test_case_run_id path when test_run_id is nil" do
      key =
        Tests.attachment_storage_key(%{
          account_handle: "MyOrg",
          project_handle: "MyProject",
          test_run_id: nil,
          test_case_run_id: "tcr-123",
          attachment_id: "att-456",
          file_name: "crash-report.ips"
        })

      assert key == "myorg/myproject/tests/test-case-runs/tcr-123/attachments/att-456/crash-report.ips"
    end

    test "falls back to test_case_run_id path when test_run_id is not provided" do
      key =
        Tests.attachment_storage_key(%{
          account_handle: "MyOrg",
          project_handle: "MyProject",
          test_case_run_id: "tcr-123",
          attachment_id: "att-456",
          file_name: "crash-report.ips"
        })

      assert key == "myorg/myproject/tests/test-case-runs/tcr-123/attachments/att-456/crash-report.ips"
    end
  end

  describe "project_test_schemes/1" do
    test "returns distinct schemes for the given project within the last 30 days" do
      # Given
      project = ProjectsFixtures.project_fixture()
      other_project = ProjectsFixtures.project_fixture()

      RunsFixtures.test_fixture(
        project_id: project.id,
        scheme: "App",
        ran_at: NaiveDateTime.utc_now()
      )

      RunsFixtures.test_fixture(
        project_id: project.id,
        scheme: "Framework",
        ran_at: NaiveDateTime.utc_now()
      )

      RunsFixtures.test_fixture(
        project_id: project.id,
        scheme: "App",
        ran_at: NaiveDateTime.utc_now()
      )

      RunsFixtures.test_fixture(
        project_id: project.id,
        scheme: nil,
        ran_at: NaiveDateTime.utc_now()
      )

      RunsFixtures.test_fixture(
        project_id: other_project.id,
        scheme: "OtherApp",
        ran_at: NaiveDateTime.utc_now()
      )

      old_date = NaiveDateTime.add(NaiveDateTime.utc_now(), -31, :day)

      RunsFixtures.test_fixture(
        project_id: project.id,
        scheme: "OldScheme",
        ran_at: old_date
      )

      # When
      schemes = Tests.project_test_schemes(project)

      # Then
      assert schemes == ["App", "Framework"]
    end

    test "returns an empty list when no tests exist for the project" do
      # Given
      project = ProjectsFixtures.project_fixture()

      # When
      schemes = Tests.project_test_schemes(project)

      # Then
      assert schemes == []
    end
  end

  describe "total_test_run_count/0" do
    test "returns the total number of test runs" do
      # Given
      before_count = Tests.total_test_run_count()
      {:ok, _} = RunsFixtures.test_fixture()
      {:ok, _} = RunsFixtures.test_fixture()

      # When
      count = Tests.total_test_run_count()

      # Then
      assert count == before_count + 2
    end
  end

  describe "total_test_case_run_count/0" do
    test "returns the total number of test case runs" do
      # Given
      before_count = Tests.total_test_case_run_count()
      RunsFixtures.test_case_run_fixture()
      RunsFixtures.test_case_run_fixture()
      RunsFixtures.test_case_run_fixture()

      # When
      count = Tests.total_test_case_run_count()

      # Then
      assert count == before_count + 3
    end
  end

  describe "flaky_test_case_run_count/0" do
    test "returns only the count of flaky test case runs" do
      # Given
      before_count = Tests.flaky_test_case_run_count()
      RunsFixtures.test_case_run_fixture(is_flaky: true)
      RunsFixtures.test_case_run_fixture(is_flaky: true)
      RunsFixtures.test_case_run_fixture(is_flaky: false)

      # When
      count = Tests.flaky_test_case_run_count()

      # Then
      assert count == before_count + 2
    end
  end

  describe "last_24h_test_run_count/0" do
    test "returns the number of test runs from the last 24 hours" do
      # Given
      before_count = Tests.last_24h_test_run_count()
      {:ok, _} = RunsFixtures.test_fixture()
      {:ok, _} = RunsFixtures.test_fixture()

      # When
      count = Tests.last_24h_test_run_count()

      # Then
      assert count == before_count + 2
    end
  end

  describe "last_24h_test_case_run_count/0" do
    test "returns the number of test case runs from the last 24 hours" do
      # Given
      before_count = Tests.last_24h_test_case_run_count()
      RunsFixtures.test_case_run_fixture()
      RunsFixtures.test_case_run_fixture()
      RunsFixtures.test_case_run_fixture()

      # When
      count = Tests.last_24h_test_case_run_count()

      # Then
      assert count == before_count + 3
    end
  end

  describe "last_24h_flaky_test_case_run_count/0" do
    test "returns only the count of flaky test case runs from the last 24 hours" do
      # Given
      before_count = Tests.last_24h_flaky_test_case_run_count()
      RunsFixtures.test_case_run_fixture(is_flaky: true)
      RunsFixtures.test_case_run_fixture(is_flaky: true)
      RunsFixtures.test_case_run_fixture(is_flaky: false)

      # When
      count = Tests.last_24h_flaky_test_case_run_count()

      # Then
      assert count == before_count + 2
    end
  end

  describe "expire_stale_in_progress_test_runs/0" do
    test "marks stale in_progress test runs as failure" do
      project = ProjectsFixtures.project_fixture()
      seven_hours_ago = NaiveDateTime.add(NaiveDateTime.utc_now(), -7, :hour)

      stale_id = UUIDv7.generate()

      IngestRepo.insert_all(Test, [
        %{
          id: stale_id,
          project_id: project.id,
          account_id: project.account.id,
          duration: 0,
          status: "in_progress",
          model_identifier: "",
          macos_version: "",
          xcode_version: "",
          git_branch: "main",
          git_commit_sha: "",
          git_ref: "",
          ran_at: seven_hours_ago,
          is_ci: true,
          is_flaky: false,
          shard_plan_id: Ecto.UUID.generate(),
          inserted_at: seven_hours_ago
        }
      ])

      :ok = Tests.expire_stale_in_progress_test_runs()

      [run] =
        ClickHouseRepo.all(from(t in Test, hints: ["FINAL"], where: t.id == ^stale_id))

      assert run.status == "failure"
    end

    test "fails shards stuck in processing so a late shard report cannot reopen the run" do
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      plan = ShardsFixtures.shard_plan_fixture(project_id: project.id, shard_count: 2)
      seven_hours_ago = NaiveDateTime.add(NaiveDateTime.utc_now(), -7, :hour)
      stale_id = UUIDv7.generate()

      IngestRepo.insert_all(Test, [
        %{
          id: stale_id,
          project_id: project.id,
          account_id: account.id,
          duration: 0,
          status: "in_progress",
          model_identifier: "",
          macos_version: "",
          xcode_version: "",
          git_branch: "main",
          git_commit_sha: "",
          git_ref: "",
          ran_at: seven_hours_ago,
          is_ci: true,
          is_flaky: false,
          shard_plan_id: plan.id,
          inserted_at: seven_hours_ago
        }
      ])

      # Shard 0 uploaded its result bundle but its processing never finished.
      IngestRepo.insert_all(
        ShardRun,
        for {index, status} <- [{0, "processing"}, {1, "success"}] do
          %{
            shard_plan_id: plan.id,
            project_id: project.id,
            test_run_id: stale_id,
            shard_index: index,
            status: status,
            duration: 0,
            ran_at: seven_hours_ago,
            inserted_at: seven_hours_ago
          }
        end
      )

      :ok = Tests.expire_stale_in_progress_test_runs()

      {:ok, retried} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 800,
          status: "success",
          model_identifier: "Mac15,6",
          macos_version: "14.0",
          xcode_version: "15.0",
          git_branch: "main",
          git_commit_sha: "abc123",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          shard_plan_id: plan.id,
          shard_index: 1
        })

      assert retried.id == stale_id
      assert retried.status == "failure"
    end

    test "does not affect recent in_progress test runs" do
      project = ProjectsFixtures.project_fixture()
      one_hour_ago = NaiveDateTime.add(NaiveDateTime.utc_now(), -1, :hour)

      recent_id = UUIDv7.generate()

      IngestRepo.insert_all(Test, [
        %{
          id: recent_id,
          project_id: project.id,
          account_id: project.account.id,
          duration: 0,
          status: "in_progress",
          model_identifier: "",
          macos_version: "",
          xcode_version: "",
          git_branch: "main",
          git_commit_sha: "",
          git_ref: "",
          ran_at: one_hour_ago,
          is_ci: true,
          is_flaky: false,
          shard_plan_id: Ecto.UUID.generate(),
          inserted_at: one_hour_ago
        }
      ])

      :ok = Tests.expire_stale_in_progress_test_runs()

      [run] =
        ClickHouseRepo.all(from(t in Test, hints: ["FINAL"], where: t.id == ^recent_id))

      assert run.status == "in_progress"
    end

    test "does not affect completed test runs" do
      project = ProjectsFixtures.project_fixture()
      seven_hours_ago = NaiveDateTime.add(NaiveDateTime.utc_now(), -7, :hour)

      completed_id = UUIDv7.generate()

      IngestRepo.insert_all(Test, [
        %{
          id: completed_id,
          project_id: project.id,
          account_id: project.account.id,
          duration: 5000,
          status: "success",
          model_identifier: "",
          macos_version: "",
          xcode_version: "",
          git_branch: "main",
          git_commit_sha: "",
          git_ref: "",
          ran_at: seven_hours_ago,
          is_ci: true,
          is_flaky: false,
          inserted_at: seven_hours_ago
        }
      ])

      :ok = Tests.expire_stale_in_progress_test_runs()

      [run] =
        ClickHouseRepo.all(from(t in Test, hints: ["FINAL"], where: t.id == ^completed_id))

      assert run.status == "success"
    end

    test "does not expire a run whose latest version completed" do
      project = ProjectsFixtures.project_fixture()
      seven_hours_ago = NaiveDateTime.add(NaiveDateTime.utc_now(), -7, :hour)
      one_hour_ago = NaiveDateTime.add(NaiveDateTime.utc_now(), -1, :hour)
      completed_id = UUIDv7.generate()

      common_attrs = %{
        id: completed_id,
        project_id: project.id,
        account_id: project.account.id,
        duration: 0,
        model_identifier: "",
        macos_version: "",
        xcode_version: "",
        git_branch: "main",
        git_commit_sha: "",
        git_ref: "",
        ran_at: seven_hours_ago,
        is_ci: true,
        is_flaky: false
      }

      IngestRepo.insert_all(Test, [
        Map.merge(common_attrs, %{status: "in_progress", inserted_at: seven_hours_ago}),
        Map.merge(common_attrs, %{status: "success", duration: 5000, inserted_at: one_hour_ago})
      ])

      :ok = Tests.expire_stale_in_progress_test_runs()

      latest =
        Test
        |> where([test], test.id == ^completed_id)
        |> order_by([test], desc: test.inserted_at)
        |> limit(1)
        |> ClickHouseRepo.one()

      assert latest.status == "success"
      assert latest.inserted_at == one_hour_ago
    end
  end

  defp listed_test_case_names(project_id, filters) do
    {test_cases, _meta} = Tests.list_test_cases(project_id, %{filters: filters})

    test_cases
    |> Enum.map(& &1.name)
    |> Enum.sort()
  end

  defp test_report(project, test_cases) do
    %{
      id: UUIDv7.generate(),
      project_id: project.id,
      account_id: project.account_id,
      duration: 1500,
      status: "success",
      ran_at: NaiveDateTime.utc_now(),
      is_ci: false,
      test_modules: [
        %{
          name: "Module",
          status: "success",
          duration: 1500,
          test_suites: [%{name: "Suite", status: "success", duration: 1500}],
          test_cases: test_cases
        }
      ]
    }
  end

  describe "test_case_ids_with_successful_default_branch_run/3" do
    test "returns only test cases with a successful, non-flaky run on the default branch" do
      # Given
      project = ProjectsFixtures.project_fixture(default_branch: "main")

      validated_id = UUIDv7.generate()
      pr_only_id = UUIDv7.generate()
      failing_on_main_id = UUIDv7.generate()
      flaky_success_on_main_id = UUIDv7.generate()

      run_id = UUIDv7.generate()
      module_run_id = UUIDv7.generate()

      row = fn attrs ->
        Map.merge(
          %{
            id: UUIDv7.generate(),
            test_run_id: run_id,
            test_module_run_id: module_run_id,
            project_id: project.id,
            module_name: "MyTests",
            suite_name: "TestSuite",
            name: "testExample",
            status: 0,
            is_flaky: false,
            duration: 100,
            inserted_at: ~N[2024-04-30 10:00:00.000000]
          },
          attrs
        )
      end

      IngestRepo.insert_all(TestCaseRun, [
        # Passing, non-flaky, on the default branch: validated.
        row.(%{test_case_id: validated_id, git_branch: "main", status: 0, is_flaky: false}),
        # Only ever ran (and passed) on a pull-request branch.
        row.(%{test_case_id: pr_only_id, git_branch: "feature-branch", status: 0, is_flaky: false}),
        # On the default branch but only fails (merged broken).
        row.(%{test_case_id: failing_on_main_id, git_branch: "main", status: 1, is_flaky: false}),
        # On the default branch and passing, but the pass is flaky.
        row.(%{test_case_id: flaky_success_on_main_id, git_branch: "main", status: 0, is_flaky: true})
      ])

      ids = [validated_id, pr_only_id, failing_on_main_id, flaky_success_on_main_id]

      # When
      got = Tests.test_case_ids_with_successful_default_branch_run(project.id, ids, "main")

      # Then
      assert MapSet.new(got) == MapSet.new([validated_id])
    end

    test "returns an empty list when given no test case ids" do
      project = ProjectsFixtures.project_fixture(default_branch: "main")

      assert Tests.test_case_ids_with_successful_default_branch_run(project.id, [], "main") == []
    end
  end

  defp capture_clickhouse_queries(fun) do
    test_pid = self()
    handler_id = "clickhouse-queries-#{System.unique_integer([:positive])}"

    # `:telemetry` handlers are global, so an async test running alongside this
    # one would otherwise land its queries in the captured list and shift the
    # positions the ordering assertions read.
    :telemetry.attach_many(
      handler_id,
      [[:tuist, :click_house_repo, :query], [:tuist, :ingest_repo, :query]],
      fn _event, _measurements, %{query: query}, _config ->
        if test_pid == self() or test_pid in Process.get(:"$callers", []) do
          send(test_pid, {:clickhouse_query, query})
        end
      end,
      nil
    )

    try do
      fun.()
    after
      :telemetry.detach(handler_id)
    end

    drain_clickhouse_queries([])
  end

  defp drain_clickhouse_queries(acc) do
    receive do
      {:clickhouse_query, query} -> drain_clickhouse_queries([query | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  describe "create_test/1 with the repository, dirty checkouts and execution mode" do
    test "records the run's repository from its remote, whether the checkout was dirty, and how the tests executed" do
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account

      {:ok, run} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 1000,
          status: "success",
          scheme: "App",
          git_branch: "main",
          git_commit_sha: "abc",
          git_remote_url_origin: "git@github.com:Acme/App.git",
          git_dirty: true,
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          execution_mode: "parallel",
          test_modules: [
            %{name: "AppTests", status: "success", duration: 100, execution_mode: "serial", test_cases: []},
            %{name: "CoreTests", status: "success", duration: 100, test_cases: []}
          ]
        })

      {:ok, stored} = Tests.get_test(run.id)
      assert {stored.execution_mode, stored.git_dirty} == {"parallel", true}
      assert stored.git_repository_id == GitHistory.repository_id(project.account_id, "https://github.com/acme/app")

      modes =
        ClickHouseRepo.all(
          from(m in Tuist.Tests.TestModuleRun,
            where: m.test_run_id == ^run.id,
            select: {m.name, m.execution_mode},
            order_by: m.name
          )
        )

      assert modes == [{"AppTests", "serial"}, {"CoreTests", ""}]
    end

    test "leaves a run without them at the defaults" do
      project = ProjectsFixtures.project_fixture()
      account = AccountsFixtures.user_fixture(preload: [:account]).account

      {:ok, run} =
        Tests.create_test(%{
          id: UUIDv7.generate(),
          project_id: project.id,
          account_id: account.id,
          duration: 1000,
          status: "success",
          scheme: "App",
          git_branch: "main",
          git_commit_sha: "abc",
          ran_at: NaiveDateTime.utc_now(),
          is_ci: true,
          test_modules: []
        })

      {:ok, stored} = Tests.get_test(run.id)
      assert {stored.execution_mode, stored.git_dirty, stored.git_repository_id} == {"", false, 0}
    end
  end
end
