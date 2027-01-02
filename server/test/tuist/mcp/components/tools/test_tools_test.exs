defmodule Tuist.MCP.Components.Tools.TestToolsTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  import ExUnit.CaptureLog

  alias Tuist.Accounts.Account
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Accounts.User
  alias Tuist.CommandEvents
  alias Tuist.MCP.Components.Tools.GetTestCase
  alias Tuist.MCP.Components.Tools.GetTestCaseRun
  alias Tuist.MCP.Components.Tools.GetTestRun
  alias Tuist.MCP.Components.Tools.ListTestCaseEvents
  alias Tuist.MCP.Components.Tools.ListTestCaseRunAttachments
  alias Tuist.MCP.Components.Tools.ListTestCaseRuns
  alias Tuist.MCP.Components.Tools.ListTestCases
  alias Tuist.MCP.Components.Tools.ListTestModuleRuns
  alias Tuist.MCP.Components.Tools.ListTestRuns
  alias Tuist.MCP.Components.Tools.ListTestSuiteRuns
  alias Tuist.MCP.Components.Tools.ListXcodeTestTargets
  alias Tuist.MCP.Components.Tools.UpdateTestCase
  alias Tuist.MCP.Tool
  alias Tuist.Projects
  alias Tuist.Projects.Project
  alias Tuist.Storage
  alias Tuist.Tests
  alias Tuist.Tests.Analytics
  alias Tuist.Tests.Coverage.Query, as: CoverageQuery
  alias Tuist.Tests.Selections.Query, as: SelectionQuery
  alias Tuist.Tests.TestRunQuery
  alias Tuist.Xcode
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistTestSupport.Fixtures.RunsFixtures

  describe "list_test_runs" do
    test "query description lists supported fields and a complete negation example" do
      description = Tool.descriptor(ListTestRuns)["inputSchema"]["properties"]["query"]["description"]

      assert description =~ "Supported fields: `git_branch`, `scheme`, `status`, and `selective_testing`."
      assert description =~ "case-insensitive substring matches"
      assert description =~ "AND semantics"
      assert [_, example] = Regex.run(~r/for example `([^`]+)`/, description)
      assert example == ~s(-git_branch~"gh-readonly-queue")

      assert {:ok, [%{field: :git_branch, op: :not_ilike, value: "gh-readonly-queue"}]} =
               TestRunQuery.filters(example)

      for field <- ["git_branch", "scheme", "status", "selective_testing"] do
        assert {:ok, [_filter]} = TestRunQuery.filters(~s(#{field}:"value"))
      end
    end

    test "returns paginated test runs with metrics" do
      project = %{id: 1, name: "app"}
      stub(Projects, :get_project_by_account_and_project_handles, fn "acme", "app" -> project end)
      stub(Tuist.Authorization, :authorize, fn :test_read, :subject, ^project -> :ok end)

      stub(Tests, :list_test_runs, fn _attrs ->
        {[
           %{
             id: "run-1",
             duration: 10_000,
             status: "success",
             is_ci: true,
             is_flaky: false,
             scheme: "AppTests",
             git_branch: "main",
             git_commit_sha: "abc123",
             ran_at: ~N[2024-01-01 12:00:00]
           }
         ],
         %{
           has_next_page?: false,
           has_previous_page?: false,
           total_count: 1,
           total_pages: 1,
           current_page: 1,
           page_size: 20
         }}
      end)

      stub(Analytics, :test_runs_metrics, fn _project_id, _runs ->
        [%{test_run_id: "run-1", total_tests: 50, ran_tests: 45, skipped_tests: 5}]
      end)

      stub(SelectionQuery, :strategies, fn 1, [%{id: "run-1"}] -> %{"run-1" => "coverage"} end)

      conn = %Plug.Conn{assigns: %{current_subject: :subject}}

      assert %{"content" => [%{"type" => "text", "text" => text}]} =
               ListTestRuns.call(conn, %{"account_handle" => "acme", "project_handle" => "app"})

      result = JSON.decode!(text)
      assert length(result["test_runs"]) == 1
      assert hd(result["test_runs"])["total_test_count"] == 50
      assert hd(result["test_runs"])["selective_testing_strategy"] == "coverage"
    end

    test "filters test runs with a query expression" do
      project = %{id: 1, name: "app"}
      stub(Projects, :get_project_by_account_and_project_handles, fn "acme", "app" -> project end)
      stub(Tuist.Authorization, :authorize, fn :test_read, :subject, ^project -> :ok end)

      stub(Analytics, :test_runs_metrics, fn _project_id, _runs -> [] end)

      expect(Tests, :list_test_runs, fn attrs ->
        assert %{field: :git_branch, op: :==, value: "main"} in attrs.filters
        assert %{field: :selective_testing, op: :==, value: "coverage"} in attrs.filters
        assert %{field: :git_branch, op: :not_ilike, value: "gh-readonly-queue"} in attrs.filters

        {[],
         %{
           has_next_page?: false,
           has_previous_page?: false,
           total_count: 0,
           total_pages: 0,
           current_page: 1,
           page_size: 20
         }}
      end)

      conn = %Plug.Conn{assigns: %{current_subject: :subject}}

      assert %{"content" => [%{"type" => "text", "text" => text}]} =
               ListTestRuns.call(conn, %{
                 "account_handle" => "acme",
                 "project_handle" => "app",
                 "git_branch" => "main",
                 "selective_testing" => "coverage",
                 "query" => ~s(-git_branch~"gh-readonly-queue")
               })

      assert JSON.decode!(text)["test_runs"] == []
    end

    test "returns an error for invalid query expressions" do
      project = %{id: 1, name: "app"}
      stub(Projects, :get_project_by_account_and_project_handles, fn "acme", "app" -> project end)
      stub(Tuist.Authorization, :authorize, fn :test_read, :subject, ^project -> :ok end)

      conn = %Plug.Conn{assigns: %{current_subject: :subject}}

      assert %{"isError" => true} =
               ListTestRuns.call(conn, %{
                 "account_handle" => "acme",
                 "project_handle" => "app",
                 "query" => ~s(unknown~"value")
               })
    end
  end

  describe "list_test_module_runs" do
    test "returns module runs for a test run" do
      project = %{id: 1, name: "app"}

      stub(Tests, :get_test, fn "run-1" ->
        {:ok, %{id: "run-1", project_id: 1}}
      end)

      stub(Projects, :get_project_by_id, fn 1 -> project end)
      stub(Tuist.Authorization, :authorize, fn :test_read, :subject, ^project -> :ok end)

      stub(Tests, :list_test_module_runs, fn _attrs ->
        {[
           %{
             name: "AuthTests",
             status: "success",
             is_flaky: false,
             duration: 5000,
             test_suite_count: 3,
             test_case_count: 15,
             avg_test_case_duration: 333
           }
         ],
         %{
           has_next_page?: false,
           has_previous_page?: false,
           total_count: 1,
           total_pages: 1,
           current_page: 1,
           page_size: 20
         }}
      end)

      conn = %Plug.Conn{assigns: %{current_subject: :subject}}

      assert %{"content" => [%{"type" => "text", "text" => text}]} =
               ListTestModuleRuns.call(conn, %{"test_run_id" => "run-1"})

      result = JSON.decode!(text)
      assert length(result["modules"]) == 1
      assert hd(result["modules"])["name"] == "AuthTests"
    end

    test "filters by the ID extracted from a dashboard URL, not by the URL" do
      test_run_id = "38338b32-3437-42e4-bc01-f048d6d3368f"
      project = %{id: 1, name: "app"}

      stub(Tests, :get_test, fn ^test_run_id -> {:ok, %{id: test_run_id, project_id: 1}} end)
      stub(Projects, :get_project_by_id, fn 1 -> project end)
      stub(Tuist.Authorization, :authorize, fn :test_read, :subject, ^project -> :ok end)

      stub(Tests, :list_test_module_runs, fn %{filters: filters} ->
        assert %{field: :test_run_id, op: :==, value: test_run_id} in filters

        {[],
         %{
           has_next_page?: false,
           has_previous_page?: false,
           total_count: 0,
           total_pages: 0,
           current_page: 1,
           page_size: 20
         }}
      end)

      conn = %Plug.Conn{assigns: %{current_subject: :subject}}

      assert %{"content" => [%{"type" => "text"}]} =
               ListTestModuleRuns.call(conn, %{
                 "test_run_id" => "https://tuist.dev/acme/app/tests/test-runs/#{test_run_id}?tab=modules"
               })
    end
  end

  describe "list_test_suite_runs" do
    test "returns suite runs for a test run" do
      project = %{id: 1, name: "app"}

      stub(Tests, :get_test, fn "run-1" ->
        {:ok, %{id: "run-1", project_id: 1}}
      end)

      stub(Projects, :get_project_by_id, fn 1 -> project end)
      stub(Tuist.Authorization, :authorize, fn :test_read, :subject, ^project -> :ok end)

      stub(Tests, :list_test_suite_runs, fn _attrs ->
        {[
           %{
             name: "LoginSuite",
             status: "success",
             is_flaky: false,
             duration: 2000,
             test_case_count: 5,
             avg_test_case_duration: 400,
             test_module_run_id: "mod-1"
           }
         ],
         %{
           has_next_page?: false,
           has_previous_page?: false,
           total_count: 1,
           total_pages: 1,
           current_page: 1,
           page_size: 20
         }}
      end)

      conn = %Plug.Conn{assigns: %{current_subject: :subject}}

      assert %{"content" => [%{"type" => "text", "text" => text}]} =
               ListTestSuiteRuns.call(conn, %{"test_run_id" => "run-1"})

      result = JSON.decode!(text)
      assert length(result["suites"]) == 1
      assert hd(result["suites"])["name"] == "LoginSuite"
    end
  end

  describe "list_test_case_runs" do
    test "returns test case runs" do
      project = %{id: 1, name: "app"}
      stub(Projects, :get_project_by_account_and_project_handles, fn "acme", "app" -> project end)
      stub(Tuist.Authorization, :authorize, fn :test_read, :subject, ^project -> :ok end)

      stub(Tests, :list_test_case_runs, fn _attrs ->
        {[
           %{
             id: "tcr-1",
             test_case_id: "tc-1",
             test_run_id: "run-1",
             name: "testLogin",
             module_name: "AuthTests",
             suite_name: "LoginSuite",
             status: "success",
             duration: 200,
             is_ci: true,
             is_flaky: false,
             git_branch: "main",
             git_commit_sha: "abc123",
             ran_at: ~N[2024-01-01 12:00:00]
           }
         ],
         %{
           has_next_page?: false,
           has_previous_page?: false,
           total_count: 1,
           total_pages: 1,
           current_page: 1,
           page_size: 20
         }}
      end)

      conn = %Plug.Conn{assigns: %{current_subject: :subject}}

      assert %{"content" => [%{"type" => "text", "text" => text}]} =
               ListTestCaseRuns.call(conn, %{
                 "account_handle" => "acme",
                 "project_handle" => "app",
                 "test_case_id" => "tc-1"
               })

      result = JSON.decode!(text)
      assert length(result["test_case_runs"]) == 1
      assert hd(result["test_case_runs"])["name"] == "testLogin"
    end
  end

  describe "list_test_cases" do
    test "returns test cases" do
      project = %{id: 1, name: "app"}
      stub(Projects, :get_project_by_account_and_project_handles, fn "acme", "app" -> project end)
      stub(Tuist.Authorization, :authorize, fn :test_read, :subject, ^project -> :ok end)

      stub(Tests, :list_test_cases, fn 1, _attrs ->
        {[
           %{
             id: "tc-1",
             name: "testLogin",
             module_name: "AuthModule",
             suite_name: "AuthSuite",
             is_flaky: false,
             state: "enabled",
             last_status: :success,
             last_duration: 1500,
             last_ran_at: ~N[2024-01-01 12:00:00],
             avg_duration: 1400
           }
         ],
         %{
           has_next_page?: false,
           has_previous_page?: false,
           total_count: 1,
           total_pages: 1,
           current_page: 1,
           page_size: 20
         }}
      end)

      conn = %Plug.Conn{assigns: %{current_subject: :subject}}

      assert %{"content" => [%{"type" => "text", "text" => text}]} =
               ListTestCases.call(conn, %{"account_handle" => "acme", "project_handle" => "app"})

      result = JSON.decode!(text)
      assert length(result["test_cases"]) == 1
      assert hd(result["test_cases"])["name"] == "testLogin"
      assert hd(result["test_cases"])["module_name"] == "AuthModule"
    end

    test "requires :test_read authorization" do
      project = %{id: "project-id", name: "project-name"}
      stub(Projects, :get_project_by_account_and_project_handles, fn "acme", "app" -> project end)

      expect(Tuist.Authorization, :authorize, fn :test_read, :subject, ^project ->
        {:error, :forbidden}
      end)

      conn = %Plug.Conn{assigns: %{current_subject: :subject}}

      assert %{"content" => [%{"type" => "text", "text" => text}], "isError" => true} =
               ListTestCases.call(conn, %{"account_handle" => "acme", "project_handle" => "app"})

      assert text =~ "You do not have access to project: acme/app"
    end
  end

  describe "list_test_case_events" do
    test "returns events for a test case" do
      project = %{id: 1, name: "app"}

      stub(Tests, :get_test_case_by_id, fn "tc-1" ->
        {:ok, %{id: "tc-1", project_id: 1}}
      end)

      stub(Projects, :get_project_by_id, fn 1 -> project end)
      stub(Tuist.Authorization, :authorize, fn :test_read, :subject, ^project -> :ok end)

      stub(Tests, :list_test_case_events, fn "tc-1", _attrs ->
        {[
           %{
             event_type: "marked_flaky",
             inserted_at: ~N[2024-06-15 10:30:00],
             actor_user_id: 7,
             actor: %{id: 1, name: "alice"}
           },
           %{
             event_type: "muted",
             inserted_at: ~N[2024-06-10 09:00:00],
             actor_user_id: 1,
             actor: nil
           },
           %{
             event_type: "first_run",
             inserted_at: ~N[2024-06-01 08:00:00],
             actor_user_id: nil,
             actor: nil
           }
         ],
         %{
           has_next_page?: false,
           has_previous_page?: false,
           current_page: 1,
           page_size: 20,
           total_count: 3,
           total_pages: 1
         }}
      end)

      conn = %Plug.Conn{assigns: %{current_subject: :subject}}

      assert %{"content" => [%{"type" => "text", "text" => text}]} =
               ListTestCaseEvents.call(conn, %{"test_case_id" => "tc-1"})

      assert JSON.decode!(text) == %{
               "events" => [
                 %{
                   "event_type" => "marked_flaky",
                   "inserted_at" => "2024-06-15T10:30:00Z",
                   "actor_user_id" => 7,
                   "actor" => %{"id" => 1, "name" => "alice"}
                 },
                 %{
                   "event_type" => "muted",
                   "inserted_at" => "2024-06-10T09:00:00Z",
                   "actor_user_id" => 1,
                   "actor" => nil
                 },
                 %{
                   "event_type" => "first_run",
                   "inserted_at" => "2024-06-01T08:00:00Z",
                   "actor_user_id" => nil,
                   "actor" => nil
                 }
               ],
               "pagination_metadata" => %{
                 "has_next_page" => false,
                 "has_previous_page" => false,
                 "current_page" => 1,
                 "page_size" => 20,
                 "total_count" => 3,
                 "total_pages" => 1
               }
             }
    end

    test "returns error when test case not found" do
      stub(Tests, :get_test_case_by_id, fn "tc-404" -> {:error, :not_found} end)

      conn = %Plug.Conn{assigns: %{current_subject: :subject}}

      assert %{"content" => [%{"type" => "text", "text" => text}], "isError" => true} =
               ListTestCaseEvents.call(conn, %{"test_case_id" => "tc-404"})

      assert text =~ "Test case not found"
    end

    test "requires :test_read authorization" do
      project = %{id: 1, name: "app"}
      stub(Tests, :get_test_case_by_id, fn "tc-1" -> {:ok, %{id: "tc-1", project_id: 1}} end)
      stub(Projects, :get_project_by_id, fn 1 -> project end)

      expect(Tuist.Authorization, :authorize, fn :test_read, :subject, ^project ->
        {:error, :forbidden}
      end)

      conn = %Plug.Conn{assigns: %{current_subject: :subject}}

      assert %{"content" => [%{"type" => "text", "text" => text}], "isError" => true} =
               ListTestCaseEvents.call(conn, %{"test_case_id" => "tc-1"})

      assert text =~ "You do not have access to this resource."
    end

    test "accepts a dashboard URL in place of the test case ID" do
      test_case_id = "38338b32-3437-42e4-bc01-f048d6d3368f"
      project = %{id: 1, name: "app"}

      stub(Tests, :get_test_case_by_id, fn ^test_case_id ->
        {:ok, %{id: test_case_id, project_id: 1}}
      end)

      stub(Projects, :get_project_by_id, fn 1 -> project end)
      stub(Tuist.Authorization, :authorize, fn :test_read, :subject, ^project -> :ok end)

      stub(Tests, :list_test_case_events, fn ^test_case_id, _attrs ->
        {[],
         %{
           has_next_page?: false,
           has_previous_page?: false,
           current_page: 1,
           page_size: 20,
           total_count: 0,
           total_pages: 0
         }}
      end)

      conn = %Plug.Conn{assigns: %{current_subject: :subject}}

      assert %{"content" => [%{"type" => "text", "text" => text}]} =
               ListTestCaseEvents.call(conn, %{
                 "test_case_id" => "https://tuist.dev/acme/app/tests/test-cases/#{test_case_id}/"
               })

      assert JSON.decode!(text)["events"] == []
    end
  end

  describe "get_test_case" do
    test "requires :test_read to read by id" do
      project = %{id: "project-id", name: "project-name"}
      project_id = project.id
      stub(Tests, :get_test_case_by_id, fn "test-case-id" -> {:ok, %{project_id: project.id}} end)
      stub(Projects, :get_project_by_id, fn ^project_id -> project end)

      expect(Tuist.Authorization, :authorize, fn :test_read, :subject, ^project ->
        {:error, :forbidden}
      end)

      conn = %Plug.Conn{assigns: %{current_subject: :subject}}

      assert %{"content" => [%{"type" => "text", "text" => text}], "isError" => true} =
               GetTestCase.call(conn, %{"test_case_id" => "test-case-id"})

      assert text =~ "You do not have access to this resource."
    end

    test "requires :test_read to read by identifier" do
      project = %{id: "project-id", name: "project-name"}

      stub(Projects, :get_project_by_account_and_project_handles, fn "acme", "app" -> project end)

      expect(Tuist.Authorization, :authorize, fn :test_read, :subject, ^project ->
        {:error, :forbidden}
      end)

      conn = %Plug.Conn{assigns: %{current_subject: :subject}}

      assert %{"content" => [%{"type" => "text", "text" => text}], "isError" => true} =
               GetTestCase.call(conn, %{
                 "account_handle" => "acme",
                 "project_handle" => "app",
                 "identifier" => "AuthTests/LoginSuite/testLogin"
               })

      assert text =~ "You do not have access to project: acme/app"
    end

    test "reads a nested suite's whole path and percent-encoded parts from the identifier" do
      project = %{id: "project-id", name: "project-name"}
      stub(Projects, :get_project_by_account_and_project_handles, fn "acme", "app" -> project end)
      stub(Tuist.Authorization, :authorize, fn :test_read, :subject, ^project -> :ok end)

      stub(Tests, :list_test_cases, fn "project-id", %{filters: filters} ->
        send(self(), {:filters, Map.new(filters, &{&1.field, &1.value})})
        {[], %{}}
      end)

      conn = %Plug.Conn{assigns: %{current_subject: :subject}}

      for identifier <- ["LibTests/Outer/Inner/b()", "OrdersTest/create_order%2F2/creates 100%25"] do
        GetTestCase.call(conn, %{"account_handle" => "acme", "project_handle" => "app", "identifier" => identifier})
      end

      assert_received {:filters, %{module_name: "LibTests", suite_name: "Outer/Inner", name: "b()"}}
      assert_received {:filters, %{module_name: "OrdersTest", suite_name: "create_order/2", name: "creates 100%"}}
    end

    test "computes reliability on the project's default branch" do
      project = %{id: "project-id", name: "project-name", default_branch: "develop", account: %{name: "acme"}}
      project_id = project.id

      test_case = %{
        id: "test-case-id",
        project_id: project_id,
        name: "testLogin",
        module_name: "AuthTests",
        suite_name: "LoginSuite",
        is_flaky: false,
        state: "enabled",
        last_status: :success,
        last_duration: 10,
        avg_duration: 12
      }

      stub(Tests, :get_test_case_by_id, fn "test-case-id" -> {:ok, test_case} end)
      stub(Projects, :get_project_by_id, fn ^project_id -> project end)
      stub(Tuist.Authorization, :authorize, fn :test_read, :subject, ^project -> :ok end)

      stub(Analytics, :test_case_analytics_by_id, fn ^project_id, "test-case-id" -> %{total_count: 4, failed_count: 1} end)

      stub(Analytics, :test_case_reliability_by_id, fn ^project_id, "test-case-id", "develop" -> 75.0 end)
      stub(Analytics, :get_test_case_flakiness_rate, fn ^test_case -> 0.0 end)

      # The card's last 30 days: the previous window is the one with an upper bound.
      stub(Analytics, :test_case_analytics_by_id, fn ^project_id, "test-case-id", opts ->
        if opts[:end_datetime] do
          send(self(), {:previous_window, opts})

          %{
            total_count: 2,
            flaky_count: 0,
            outcome_counts: %{failed: 0, flaky: 0},
            avg_duration: 10,
            p50_duration: 10,
            p90_duration: 10,
            p99_duration: 10
          }
        else
          send(self(), {:current_window, opts})

          %{
            total_count: 4,
            flaky_count: 1,
            outcome_counts: %{failed: 1, flaky: 1},
            avg_duration: 15,
            p50_duration: 14,
            p90_duration: 20,
            p99_duration: 22
          }
        end
      end)

      stub(Analytics, :test_case_reliability_by_id, fn ^project_id, "test-case-id", "develop", opts ->
        if opts[:end_datetime], do: 50.0, else: 75.0
      end)

      stub(Analytics, :test_case_run_series_by_id, fn ^project_id, "test-case-id", _opts ->
        %{
          dates: [~D[2024-01-01]],
          successful_counts: [2],
          failed_counts: [1],
          flaky_counts: [1],
          quarantined_counts: [0],
          skipped_counts: [0],
          flakiness_rates: [25.0]
        }
      end)

      stub(Analytics, :test_case_duration_series_by_id, fn ^project_id, "test-case-id", _opts ->
        %{values: [15], p50_values: [14], p90_values: [20], p99_values: [22]}
      end)

      stub(Analytics, :test_case_reliability_series_by_id, fn ^project_id, "test-case-id", "develop", _opts ->
        %{values: [75.0]}
      end)

      # Newest first from storage; the card draws them oldest first.
      stub(Tests, :list_test_case_runs, fn %{filters: filters, order_by: [:ran_at], order_directions: [:desc]} ->
        assert %{field: :test_case_id, op: :==, value: "test-case-id"} in filters

        runs =
          for {id, status, ran_at} <- [
                {"run-2", :failure, ~N[2024-01-02 00:00:00]},
                {"run-1", :success, ~N[2024-01-01 00:00:00]}
              ] do
            %{id: id, status: status, is_flaky: false, is_ci: true, git_branch: "main", duration: 10, ran_at: ran_at}
          end

        {runs, %{}}
      end)

      conn = %Plug.Conn{assigns: %{current_subject: :subject}}

      assert %{"content" => [%{"type" => "text", "text" => text}]} =
               GetTestCase.call(conn, %{"test_case_id" => "test-case-id"})

      result = JSON.decode!(text)
      assert result["reliability_rate"] == 75.0
      assert Enum.map(result["recent_runs"], &{&1["id"], &1["status"]}) == [{"run-1", "success"}, {"run-2", "failure"}]

      # Each trend compares the last 30 days with the 30 before, which end before the current window opens.
      analytics = result["analytics"]
      assert analytics["runs"] == %{"total" => 4, "failed" => 1, "flaky" => 1, "trend" => 100.0}
      assert analytics["flakiness_rate"]["value"] == 25.0
      assert analytics["reliability"] == %{"value" => 75.0, "trend" => 50.0}
      assert analytics["duration"]["trend"] == 50.0
      assert analytics["series"]["dates"] == ["2024-01-01"]

      assert_received {:current_window, current}
      assert_received {:previous_window, previous}
      assert DateTime.before?(previous[:end_datetime], current[:start_datetime])
      assert DateTime.diff(current[:start_datetime], previous[:start_datetime], :day) == 30
    end

    test "returns error without test_case_id or identifier" do
      conn = %Plug.Conn{assigns: %{current_subject: :subject}}

      assert %{"content" => [%{"type" => "text", "text" => text}], "isError" => true} =
               GetTestCase.call(conn, %{})

      assert text =~
               "Provide either test_case_id, or identifier with account_handle and project_handle."
    end
  end

  describe "update_test_case" do
    test "requires :test_update authorization" do
      project = %{id: "project-id", name: "project-name"}
      project_id = project.id
      stub(Tests, :get_test_case_by_id, fn "test-case-id" -> {:ok, %{project_id: project.id}} end)
      stub(Projects, :get_project_by_id, fn ^project_id -> project end)

      expect(Tuist.Authorization, :authorize, fn :test_update, :subject, ^project ->
        {:error, :forbidden}
      end)

      conn = %Plug.Conn{assigns: %{current_subject: :subject}}

      assert %{"content" => [%{"type" => "text", "text" => text}], "isError" => true} =
               UpdateTestCase.call(conn, %{"test_case_id" => "test-case-id", "state" => "muted"})

      assert text =~ "You do not have access to this resource."
    end

    test "records the credential that made the change, and that the quarantine rule would refuse it" do
      project = %Project{id: 9, name: "project-name", account_id: 7}
      stub(Tests, :get_test_case_by_id, fn "test-case-id" -> {:ok, %{project_id: project.id}} end)
      stub(Projects, :get_project_by_id, fn _id -> project end)

      stub(Tuist.Authorization, :authorize, fn
        :test_update, _subject, ^project -> :ok
        :test_quarantine, _subject, ^project -> {:error, :forbidden}
      end)

      subject = %AuthenticatedAccount{
        account: %Account{id: 7},
        scopes: ["ci"],
        github_run: %{"repository" => "acme/app", "ref" => "refs/heads/x", "workflow_ref" => "ci.yml", "run_id" => "42"}
      }

      expect(Tests, :update_test_case, fn "test-case-id", %{state: "muted"}, opts ->
        assert opts[:actor_id] == 7
        assert opts[:credential] == "GitHub Actions run 42 of acme/app on refs/heads/x (ci.yml)"
        {:error, :not_found}
      end)

      conn = %Plug.Conn{assigns: %{current_subject: subject}}

      # The change went ahead, though the rule would refuse it.
      assert capture_log(fn ->
               UpdateTestCase.call(conn, %{"test_case_id" => "test-case-id", "state" => "muted"})
             end) =~ "test_quarantine would be refused: account_id=7 project_id=9 job_type=github_actions"
    end

    test "doesn't log a credential whose user may quarantine" do
      user = AccountsFixtures.user_fixture(preload: [:account])
      project = ProjectsFixtures.project_fixture(account_id: user.account.id, preload: [:account])
      test_case = RunsFixtures.test_case_fixture(project_id: project.id)
      stub(Tests, :get_test_case_by_id, fn _id -> {:ok, test_case} end)
      stub(Tests, :update_test_case, fn _id, attrs, _opts -> {:ok, Map.merge(test_case, attrs)} end)
      subject = %AuthenticatedAccount{account: user.account, scopes: ["mcp"], issued_by: user, all_projects: true}
      conn = %Plug.Conn{assigns: %{current_subject: subject, current_user: user}}

      log =
        capture_log(fn ->
          refute UpdateTestCase.call(conn, %{"test_case_id" => test_case.id, "state" => "muted"})["isError"]
        end)

      refute log =~ "test_quarantine would be refused: account_id=#{user.account.id} "
    end

    test "returns error without state or is_flaky" do
      conn = %Plug.Conn{assigns: %{current_subject: :subject}}

      assert %{"content" => [%{"type" => "text", "text" => text}], "isError" => true} =
               UpdateTestCase.call(conn, %{"test_case_id" => "test-case-id"})

      assert text =~ "Provide at least one of `state` or `is_flaky`."
    end

    test "returns error for invalid state value" do
      conn = %Plug.Conn{assigns: %{current_subject: :subject}}

      assert %{"content" => [%{"type" => "text", "text" => text}], "isError" => true} =
               UpdateTestCase.call(conn, %{
                 "test_case_id" => "test-case-id",
                 "state" => "invalid"
               })

      assert text =~ "`state` must be one of `enabled`, `muted`, or `skipped`."
    end

    test "returns error without test_case_id or identifier" do
      conn = %Plug.Conn{assigns: %{current_subject: :subject}}

      assert %{"content" => [%{"type" => "text", "text" => text}], "isError" => true} =
               UpdateTestCase.call(conn, %{"state" => "muted"})

      assert text =~
               "Provide either test_case_id, or identifier with account_handle and project_handle."
    end
  end

  describe "get_test_run" do
    test "returns test run with metrics and artifact download URLs" do
      project = %{id: 1, name: "app", account: %{name: "acme"}}

      stub(Tests, :get_test, fn "run-1" ->
        {:ok,
         %{
           id: "run-1",
           status: :success,
           duration: 10_000,
           is_ci: true,
           is_flaky: false,
           scheme: "AppTests",
           git_branch: "main",
           git_commit_sha: "abc123",
           ran_at: ~N[2024-01-01 12:00:00],
           project_id: 1
         }}
      end)

      stub(Projects, :get_project_by_id, fn 1 -> project end)

      stub(Tuist.Authorization, :authorize, fn action, %User{}, ^project
                                               when action in [:test_read, :run_read_session] ->
        :ok
      end)

      stub(Analytics, :get_test_run_metrics, fn %{id: "run-1"} ->
        %{total_count: 50, failed_count: 2, flaky_count: 1, avg_duration: 300}
      end)

      stub(CoverageQuery, :test_run, fn %{id: "run-1"} ->
        %{
          enabled: true,
          git_dirty: false,
          measured: true,
          partial: false,
          covered_lines: 3,
          executable_lines: 4,
          coverage: 75.0
        }
      end)

      stub(SelectionQuery, :test_run, fn %{id: "run-1"} ->
        %{strategy: "coverage", baseline_sha: "0f0f", requested: 10, selected: 1, skipped: 9, estimated: 0}
      end)

      # Signed rather than checked for existence, so the caller pays no storage
      # round trip for metrics they may only want the numbers from.
      stub(Storage, :generate_download_url, fn object_key, _actor, opts ->
        assert Keyword.fetch!(opts, :expires_in) == 900
        "https://storage.test/#{object_key}"
      end)

      reject(&Storage.get_object_size/2)

      # The CLI uploads the session under the command event's ID, not the run's.
      stub(CommandEvents, :get_command_event_by_test_run_id, fn "run-1", [project_id: 1] ->
        {:ok, %{id: "command-event-1"}}
      end)

      stub(Tests, :list_test_case_runs, fn %{filters: filters}, [test_run: %{id: "run-1"}, preload: [:failures]] ->
        assert %{field: :status, op: :==, value: "failure"} in filters

        {[
           %{
             id: "case-run-1",
             module_name: "AppTests",
             suite_name: "LoginTests",
             name: "testLogin",
             is_flaky: true,
             failures: [
               %{message: "XCTAssertEqual failed", path: "Tests/LoginTests.swift", line_number: 12},
               %{message: "second failure", path: "Tests/LoginTests.swift", line_number: 20}
             ]
           },
           %{id: "case-run-2", module_name: "AppTests", suite_name: "", name: "testLogout", is_flaky: false, failures: []}
         ], %{}}
      end)

      conn = %Plug.Conn{assigns: %{current_user: %User{id: 7}}}

      assert %{"content" => [%{"type" => "text", "text" => text}]} =
               GetTestRun.call(conn, %{"test_run_id" => "run-1"})

      result = JSON.decode!(text)
      assert result["id"] == "run-1"

      assert result["failures"] == [
               %{
                 "test_case_run_id" => "case-run-1",
                 "module_name" => "AppTests",
                 "suite_name" => "LoginTests",
                 "name" => "testLogin",
                 "is_flaky" => true,
                 "message" => "XCTAssertEqual failed",
                 "path" => "Tests/LoginTests.swift",
                 "line_number" => 12
               },
               %{
                 "test_case_run_id" => "case-run-2",
                 "module_name" => "AppTests",
                 "suite_name" => nil,
                 "name" => "testLogout",
                 "is_flaky" => false,
                 "message" => nil,
                 "path" => nil,
                 "line_number" => nil
               }
             ]

      assert result["total_test_count"] == 50
      assert result["failed_test_count"] == 2
      assert result["result_bundle_url"] == "https://storage.test/acme/app/runs/run-1/result_bundle.zip"
      assert result["session_url"] == "https://storage.test/acme/app/runs/command-event-1/session.zip"
      assert result["shard_result_bundles"] == []
      assert result["coverage"]["coverage"] == 75.0
      assert result["selective_testing"]["strategy"] == "coverage"
    end

    test "returns a null session URL to callers who can read the run but aren't project members" do
      project = %{id: 1, name: "app", account: %{name: "acme"}}

      stub(Tests, :get_test, fn "run-1" ->
        {:ok,
         %{
           id: "run-1",
           status: :success,
           duration: 10_000,
           is_ci: true,
           is_flaky: false,
           scheme: "AppTests",
           git_branch: "main",
           git_commit_sha: "abc123",
           ran_at: ~N[2024-01-01 12:00:00],
           project_id: 1
         }}
      end)

      stub(Projects, :get_project_by_id, fn 1 -> project end)

      stub(Tuist.Authorization, :authorize, fn
        :test_read, :subject, ^project -> :ok
        :run_read_session, :subject, ^project -> {:error, :forbidden}
      end)

      stub(Analytics, :get_test_run_metrics, fn _ ->
        %{total_count: 1, failed_count: 0, flaky_count: 0, avg_duration: 1}
      end)

      stub(CoverageQuery, :test_run, fn _ ->
        %{
          enabled: false,
          git_dirty: false,
          measured: false,
          partial: false,
          covered_lines: 0,
          executable_lines: 0,
          coverage: nil
        }
      end)

      stub(SelectionQuery, :test_run, fn _ ->
        %{strategy: "coverage", baseline_sha: "0f0f", requested: 1, selected: 1, skipped: 0, estimated: 0}
      end)

      stub(Storage, :generate_download_url, fn object_key, _actor, _opts -> "https://storage.test/#{object_key}" end)

      stub(CommandEvents, :get_command_event_by_test_run_id, fn "run-1", [project_id: 1] ->
        {:ok, %{id: "command-event-1"}}
      end)

      conn = %Plug.Conn{assigns: %{current_subject: :subject}}

      assert %{"content" => [%{"type" => "text", "text" => text}]} =
               GetTestRun.call(conn, %{"test_run_id" => "run-1"})

      result = JSON.decode!(text)
      assert result["result_bundle_url"] == "https://storage.test/acme/app/runs/run-1/result_bundle.zip"
      assert result["session_url"] == nil
    end

    test "returns a null session URL when no command event ran the test run" do
      project = %{id: 1, name: "app", account: %{name: "acme"}}

      stub(Tests, :get_test, fn "run-1" ->
        {:ok,
         %{
           id: "run-1",
           status: :success,
           duration: 10_000,
           is_ci: true,
           is_flaky: false,
           scheme: "AppTests",
           git_branch: "main",
           git_commit_sha: "abc123",
           ran_at: ~N[2024-01-01 12:00:00],
           project_id: 1
         }}
      end)

      stub(Projects, :get_project_by_id, fn 1 -> project end)

      stub(Tuist.Authorization, :authorize, fn action, :subject, ^project
                                               when action in [:test_read, :run_read_session] ->
        :ok
      end)

      stub(Analytics, :get_test_run_metrics, fn _ ->
        %{total_count: 1, failed_count: 0, flaky_count: 0, avg_duration: 1}
      end)

      stub(CoverageQuery, :test_run, fn _ ->
        %{
          enabled: false,
          git_dirty: false,
          measured: false,
          partial: false,
          covered_lines: 0,
          executable_lines: 0,
          coverage: nil
        }
      end)

      stub(SelectionQuery, :test_run, fn _ ->
        %{strategy: "coverage", baseline_sha: "0f0f", requested: 10, selected: 1, skipped: 9, estimated: 0}
      end)

      stub(Storage, :generate_download_url, fn object_key, _actor, _opts -> "https://storage.test/#{object_key}" end)
      stub(CommandEvents, :get_command_event_by_test_run_id, fn "run-1", _opts -> {:error, :not_found} end)

      conn = %Plug.Conn{assigns: %{current_subject: :subject}}

      assert %{"content" => [%{"type" => "text", "text" => text}]} =
               GetTestRun.call(conn, %{"test_run_id" => "run-1"})

      result = JSON.decode!(text)
      assert result["result_bundle_url"] == "https://storage.test/acme/app/runs/run-1/result_bundle.zip"
      assert result["session_url"] == nil
    end

    test "links each shard report's result bundle by the ID the shard uploaded it under" do
      project = %{id: 1, name: "app", account: %{name: "acme"}}

      run = %{
        id: "run-1",
        status: :failure,
        duration: 10_000,
        is_ci: true,
        is_flaky: false,
        scheme: "AppTests",
        git_branch: "main",
        git_commit_sha: "abc123",
        ran_at: ~N[2024-01-01 12:00:00],
        project_id: 1,
        shard_plan_id: "plan-1"
      }

      stub(Tests, :get_test, fn "run-1" -> {:ok, run} end)
      stub(Projects, :get_project_by_id, fn 1 -> project end)

      stub(Tuist.Authorization, :authorize, fn action, :subject, ^project
                                               when action in [:test_read, :run_read_session] ->
        :ok
      end)

      stub(Analytics, :get_test_run_metrics, fn _ ->
        %{total_count: 1, failed_count: 0, flaky_count: 0, avg_duration: 1}
      end)

      stub(CoverageQuery, :test_run, fn _ ->
        %{
          enabled: false,
          git_dirty: false,
          measured: false,
          partial: false,
          covered_lines: 0,
          executable_lines: 0,
          coverage: nil
        }
      end)

      stub(SelectionQuery, :test_run, fn _ ->
        %{strategy: "module_hash", baseline_sha: nil, requested: 1, selected: 1, skipped: 0, estimated: 0}
      end)

      stub(Tests, :shard_reports, fn ^run ->
        [
          %{shard_index: 0, source_test_run_id: "run-1", status: "success", reported_at: ~N[2024-01-01 12:05:00]},
          %{shard_index: 1, source_test_run_id: "upload-2", status: "failure", reported_at: ~N[2024-01-01 12:10:00]}
        ]
      end)

      stub(Storage, :generate_download_url, fn object_key, _actor, _opts -> "https://storage.test/#{object_key}" end)
      stub(CommandEvents, :get_command_event_by_test_run_id, fn "run-1", _opts -> {:error, :not_found} end)

      conn = %Plug.Conn{assigns: %{current_subject: :subject}}

      assert %{"content" => [%{"type" => "text", "text" => text}]} =
               GetTestRun.call(conn, %{"test_run_id" => "run-1"})

      assert JSON.decode!(text)["shard_result_bundles"] == [
               %{
                 "shard_index" => 0,
                 "status" => "success",
                 "reported_at" => "2024-01-01T12:05:00Z",
                 "result_bundle_url" => "https://storage.test/acme/app/runs/run-1/result_bundle.zip"
               },
               %{
                 "shard_index" => 1,
                 "status" => "failure",
                 "reported_at" => "2024-01-01T12:10:00Z",
                 "result_bundle_url" => "https://storage.test/acme/app/runs/upload-2/result_bundle.zip"
               }
             ]
    end

    test "requires :test_read authorization" do
      project = %{id: "project-id", name: "project-name"}
      project_id = project.id
      stub(Tests, :get_test, fn "test-run-id" -> {:ok, %{id: "test-run-id", project_id: project.id}} end)
      stub(Projects, :get_project_by_id, fn ^project_id -> project end)

      expect(Tuist.Authorization, :authorize, fn :test_read, :subject, ^project ->
        {:error, :forbidden}
      end)

      conn = %Plug.Conn{assigns: %{current_subject: :subject}}

      assert %{"content" => [%{"type" => "text", "text" => text}], "isError" => true} =
               GetTestRun.call(conn, %{"test_run_id" => "test-run-id"})

      assert text =~ "You do not have access to this resource."
    end
  end

  describe "get_test_case_run" do
    test "returns test case run with failures" do
      project = %{id: 1, name: "app"}

      stub(Tests, :get_test_case_run_by_id, fn "tcr-1", [preload: [:failures, :repetitions]] ->
        {:ok,
         %{
           id: "tcr-1",
           test_case_id: "tc-1",
           test_run_id: "run-1",
           name: "testLogin",
           module_name: "AuthModule",
           suite_name: "AuthSuite",
           status: :failure,
           duration: 500,
           is_ci: true,
           is_flaky: false,
           is_new: false,
           scheme: "AppTests",
           git_branch: "main",
           git_commit_sha: "abc123",
           ran_at: ~N[2024-01-01 12:00:00],
           project_id: 1,
           failures: [
             %{
               message: "XCTAssertEqual failed",
               path: "Tests/AuthTests.swift",
               line_number: 42,
               issue_type: "assertion_failure"
             }
           ],
           repetitions: [
             %{test_case_run_argument_id: "b", source: "run", repetition_number: 1, status: "success", duration: 30},
             %{test_case_run_argument_id: "a", source: "stress", repetition_number: 1, status: "success", duration: 40},
             %{test_case_run_argument_id: "a", source: "run", repetition_number: 2, status: "failure", duration: 50},
             %{test_case_run_argument_id: "a", source: "run", repetition_number: 1, status: "failure", duration: 60}
           ]
         }}
      end)

      stub(Projects, :get_project_by_id, fn 1 -> project end)
      stub(Tuist.Authorization, :authorize, fn :test_read, :subject, ^project -> :ok end)

      stub(SelectionQuery, :test_case_run, fn %{id: "tcr-1"} ->
        %{decision: "selected", reason: "impacted", matched_path: "Sources/Auth.swift", shard_index: nil}
      end)

      conn = %Plug.Conn{assigns: %{current_subject: :subject}}

      assert %{"content" => [%{"type" => "text", "text" => text}]} =
               GetTestCaseRun.call(conn, %{"test_case_run_id" => "tcr-1"})

      result = JSON.decode!(text)
      assert result["id"] == "tcr-1"
      assert result["name"] == "testLogin"
      assert result["status"] == "failure"
      assert length(result["failures"]) == 1
      assert hd(result["failures"])["message"] == "XCTAssertEqual failed"
      assert result["selective_testing"]["reason"] == "impacted"

      assert Enum.map(
               result["repetitions"],
               &{&1["test_case_run_argument_id"], &1["source"], &1["repetition_number"], &1["status"]}
             ) == [
               {"a", "run", 1, "failure"},
               {"a", "run", 2, "failure"},
               {"a", "stress", 1, "success"},
               {"b", "run", 1, "success"}
             ]
    end

    test "requires :test_read authorization" do
      project = %{id: "project-id", name: "project-name"}
      project_id = project.id

      stub(Tests, :get_test_case_run_by_id, fn "run-id", [preload: [:failures, :repetitions]] ->
        {:ok, %{project_id: project.id}}
      end)

      stub(Projects, :get_project_by_id, fn ^project_id -> project end)

      expect(Tuist.Authorization, :authorize, fn :test_read, :subject, ^project ->
        {:error, :forbidden}
      end)

      conn = %Plug.Conn{assigns: %{current_subject: :subject}}

      assert %{"content" => [%{"type" => "text", "text" => text}], "isError" => true} =
               GetTestCaseRun.call(conn, %{"test_case_run_id" => "run-id"})

      assert text =~ "You do not have access to this resource."
    end
  end

  describe "test case run attachments" do
    test "list_test_case_run_attachments returns attachments with download URLs" do
      stub(Tests, :get_test_case_run_by_id, fn "run-1", [preload: [:attachments]] ->
        {:ok,
         %{
           id: "run-1",
           project_id: 1,
           attachments: [
             %{id: "att-1", test_run_id: "run-0", file_name: "crash-report.ips"},
             %{id: "att-2", test_run_id: "run-0", file_name: "screenshot.png"}
           ]
         }}
      end)

      stub(Projects, :get_project_by_id, fn 1 ->
        %{id: 1, account: %{name: "acme"}, name: "app"}
      end)

      stub(Tuist.Authorization, :authorize, fn _action, _subject, _project -> :ok end)

      stub(Storage, :generate_download_url, fn _key, _account, _opts ->
        "https://s3.example.com/presigned-url"
      end)

      conn = %Plug.Conn{assigns: %{}}

      assert %{"content" => [%{"text" => json}]} =
               ListTestCaseRunAttachments.call(conn, %{"test_case_run_id" => "run-1"})

      data = JSON.decode!(json)
      assert data["test_case_run_id"] == "run-1"
      assert length(data["attachments"]) == 2

      att1 = Enum.find(data["attachments"], &(&1["id"] == "att-1"))
      assert att1["file_name"] == "crash-report.ips"
      assert att1["type"] == "crash_report"
      assert att1["download_url"] == "https://s3.example.com/presigned-url"

      att2 = Enum.find(data["attachments"], &(&1["id"] == "att-2"))
      assert att2["file_name"] == "screenshot.png"
      assert att2["type"] == "image"
      assert att2["download_url"] == "https://s3.example.com/presigned-url"
    end
  end

  describe "list_xcode_test_targets" do
    test "returns targets with selective testing status" do
      project = %{id: 1, name: "app"}
      command_event = %{id: "event-1", project_id: 1, created_at: ~N[2024-01-01 12:00:00]}

      stub(Tests, :get_test, fn "run-1" ->
        {:ok, %{id: "run-1", project_id: 1}}
      end)

      stub(CommandEvents, :get_command_event_by_test_run_id, fn "run-1", [project_id: 1] ->
        {:ok, command_event}
      end)

      stub(Projects, :get_project_by_id, fn 1 -> project end)
      stub(Tuist.Authorization, :authorize, fn :test_read, :subject, ^project -> :ok end)

      stub(Xcode, :selective_testing_analytics, fn ^command_event, _flop_params ->
        {%{
           test_modules: [
             %{name: "AuthTests", selective_testing_hit: :miss, selective_testing_hash: "abc123"},
             %{name: "CoreTests", selective_testing_hit: :local, selective_testing_hash: "def456"},
             %{name: "UITests", selective_testing_hit: :remote, selective_testing_hash: "ghi789"}
           ]
         },
         %{
           has_next_page?: false,
           has_previous_page?: false,
           total_count: 3,
           total_pages: 1,
           current_page: 1,
           page_size: 20
         }}
      end)

      conn = %Plug.Conn{assigns: %{current_subject: :subject}}

      assert %{"content" => [%{"type" => "text", "text" => text}]} =
               ListXcodeTestTargets.call(conn, %{"test_run_id" => "run-1"})

      result = JSON.decode!(text)
      assert length(result["targets"]) == 3

      auth = Enum.find(result["targets"], &(&1["name"] == "AuthTests"))
      assert auth["hit_status"] == "miss"
      assert auth["hash"] == "abc123"

      core = Enum.find(result["targets"], &(&1["name"] == "CoreTests"))
      assert core["hit_status"] == "local"

      ui = Enum.find(result["targets"], &(&1["name"] == "UITests"))
      assert ui["hit_status"] == "remote"
    end

    test "requires :test_read authorization" do
      project = %{id: "project-id", name: "project-name"}
      project_id = project.id
      stub(Tests, :get_test, fn "run-1" -> {:ok, %{id: "run-1", project_id: project.id}} end)
      stub(Projects, :get_project_by_id, fn ^project_id -> project end)

      expect(Tuist.Authorization, :authorize, fn :test_read, :subject, ^project ->
        {:error, :forbidden}
      end)

      conn = %Plug.Conn{assigns: %{current_subject: :subject}}

      assert %{"content" => [%{"type" => "text", "text" => text}], "isError" => true} =
               ListXcodeTestTargets.call(conn, %{"test_run_id" => "run-1"})

      assert text =~ "You do not have access to this resource."
    end

    test "returns an error when no command event is associated with the test run" do
      project = %{id: 1, name: "app"}

      stub(Tests, :get_test, fn "run-1" ->
        {:ok, %{id: "run-1", project_id: 1}}
      end)

      stub(CommandEvents, :get_command_event_by_test_run_id, fn "run-1", [project_id: 1] ->
        {:error, :not_found}
      end)

      stub(Projects, :get_project_by_id, fn 1 -> project end)
      stub(Tuist.Authorization, :authorize, fn :test_read, :subject, ^project -> :ok end)

      conn = %Plug.Conn{assigns: %{current_subject: :subject}}

      assert %{"content" => [%{"type" => "text", "text" => text}], "isError" => true} =
               ListXcodeTestTargets.call(conn, %{"test_run_id" => "run-1"})

      assert text =~ "Test run not found: run-1"
    end
  end
end
