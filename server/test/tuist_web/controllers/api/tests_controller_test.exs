defmodule TuistWeb.API.TestsControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: false
  use Mimic

  import Ecto.Query

  alias Tuist.Processor.XCResultProcessor
  alias Tuist.Shards
  alias Tuist.Tests
  alias Tuist.Tests.Analytics
  alias Tuist.Tests.Coverage
  alias Tuist.Tests.RunSelections
  alias Tuist.Tests.Test
  alias Tuist.Tests.Workers.ProcessXcresultWorker
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.CommandEventsFixtures
  alias TuistTestSupport.Fixtures.CoverageFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistTestSupport.Fixtures.RunsFixtures
  alias TuistTestSupport.Fixtures.ShardsFixtures
  alias TuistTestSupport.Fixtures.TestSelectionFixtures
  alias TuistTestSupport.Fixtures.XcodeFixtures
  alias TuistTestSupport.TestReports
  alias TuistWeb.Authentication

  describe "GET /api/projects/:account_handle/:project_handle/tests" do
    setup %{conn: conn} do
      user = AccountsFixtures.user_fixture(preload: [:account])
      project = ProjectsFixtures.project_fixture(account_id: user.account.id)

      conn = Authentication.put_current_user(conn, user)

      %{conn: conn, user: user, project: project}
    end

    test "returns test runs for a project", %{conn: conn, user: user, project: project} do
      # Given
      test_run_id = UUIDv7.generate()

      stub(Tests, :list_test_runs, fn _attrs ->
        {[
           %Test{
             id: test_run_id,
             duration: 5000,
             status: :success,
             is_ci: true,
             is_flaky: false,
             scheme: "App",
             git_branch: "main",
             git_commit_sha: "abc123",
             ran_at: ~N[2026-01-15 10:00:00]
           }
         ],
         %{
           has_next_page?: false,
           has_previous_page?: false,
           current_page: 1,
           page_size: 20,
           total_count: 1,
           total_pages: 1
         }}
      end)

      stub(Analytics, :test_runs_metrics, fn _project_id, _test_runs ->
        [%{test_run_id: test_run_id, total_tests: 42, ran_tests: 40, skipped_tests: 2}]
      end)

      # When
      conn = get(conn, "/api/projects/#{user.account.name}/#{project.name}/tests")

      # Then
      response = json_response(conn, :ok)
      assert length(response["test_runs"]) == 1

      run = hd(response["test_runs"])
      assert run["id"] == test_run_id
      assert run["duration"] == 5000
      assert run["status"] == "success"
      assert run["is_ci"] == true
      assert run["is_flaky"] == false
      assert run["scheme"] == "App"
      assert run["git_branch"] == "main"
      assert run["git_commit_sha"] == "abc123"
      assert run["total_test_count"] == 42
      assert run["ran_tests"] == 40
      assert run["skipped_tests"] == 2

      assert response["pagination_metadata"]["has_next_page"] == false
      assert response["pagination_metadata"]["current_page"] == 1
      assert response["pagination_metadata"]["total_count"] == 1
    end

    test "returns empty list when there are no test runs", %{conn: conn, user: user, project: project} do
      # Given
      stub(Tests, :list_test_runs, fn _attrs ->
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

      stub(Analytics, :test_runs_metrics, fn _project_id, _test_runs -> [] end)

      # When
      conn = get(conn, "/api/projects/#{user.account.name}/#{project.name}/tests")

      # Then
      response = json_response(conn, :ok)
      assert response["test_runs"] == []
      assert response["pagination_metadata"]["total_count"] == 0
    end

    test "filters test runs by git_branch", %{conn: conn, user: user, project: project} do
      # Given
      stub(Analytics, :test_runs_metrics, fn _project_id, _test_runs -> [] end)

      expect(Tests, :list_test_runs, fn attrs ->
        assert %{field: :git_branch, op: :==, value: "main"} in attrs.filters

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

      # When
      conn = get(conn, "/api/projects/#{user.account.name}/#{project.name}/tests?git_branch=main")

      # Then
      assert json_response(conn, :ok)
    end

    test "filters test runs with a query expression", %{conn: conn, user: user, project: project} do
      # Given
      stub(Analytics, :test_runs_metrics, fn _project_id, _test_runs -> [] end)

      expect(Tests, :list_test_runs, fn attrs ->
        assert %{field: :git_branch, op: :not_ilike, value: "gh-readonly-queue"} in attrs.filters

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

      # When
      query = URI.encode_query(%{query: ~s(-git_branch~"gh-readonly-queue")})

      conn =
        get(
          conn,
          "/api/projects/#{user.account.name}/#{project.name}/tests?#{query}"
        )

      # Then
      assert json_response(conn, :ok)
    end

    test "returns bad request for invalid query expressions", %{conn: conn, user: user, project: project} do
      # When
      query = URI.encode_query(%{query: ~s(unknown~"value")})
      conn = get(conn, "/api/projects/#{user.account.name}/#{project.name}/tests?#{query}")

      # Then
      assert json_response(conn, :bad_request)["message"] == "Invalid query parameter"
    end

    test "filters test runs by status", %{conn: conn, user: user, project: project} do
      # Given
      stub(Analytics, :test_runs_metrics, fn _project_id, _test_runs -> [] end)

      expect(Tests, :list_test_runs, fn attrs ->
        assert %{field: :status, op: :==, value: "failure"} in attrs.filters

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

      # When
      conn = get(conn, "/api/projects/#{user.account.name}/#{project.name}/tests?status=failure")

      # Then
      assert json_response(conn, :ok)
    end

    test "filters test runs by scheme", %{conn: conn, user: user, project: project} do
      # Given
      stub(Analytics, :test_runs_metrics, fn _project_id, _test_runs -> [] end)

      expect(Tests, :list_test_runs, fn attrs ->
        assert %{field: :scheme, op: :==, value: "MyApp"} in attrs.filters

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

      # When
      conn = get(conn, "/api/projects/#{user.account.name}/#{project.name}/tests?scheme=MyApp")

      # Then
      assert json_response(conn, :ok)
    end

    test "uses zero counts when metrics are not found for a run", %{conn: conn, user: user, project: project} do
      # Given
      test_run_id = UUIDv7.generate()

      stub(Tests, :list_test_runs, fn _attrs ->
        {[
           %Test{
             id: test_run_id,
             duration: 1000,
             status: :success,
             is_ci: false,
             is_flaky: false,
             scheme: nil,
             git_branch: nil,
             git_commit_sha: nil,
             ran_at: nil
           }
         ],
         %{
           has_next_page?: false,
           has_previous_page?: false,
           current_page: 1,
           page_size: 20,
           total_count: 1,
           total_pages: 1
         }}
      end)

      stub(Analytics, :test_runs_metrics, fn _project_id, _test_runs -> [] end)

      # When
      conn = get(conn, "/api/projects/#{user.account.name}/#{project.name}/tests")

      # Then
      response = json_response(conn, :ok)
      run = hd(response["test_runs"])
      assert run["total_test_count"] == 0
      assert run["ran_tests"] == 0
      assert run["skipped_tests"] == 0
    end

    test "returns 403 when user is not authorized", %{conn: conn, project: project} do
      # Given
      other_user = AccountsFixtures.user_fixture(preload: [:account])
      conn = Authentication.put_current_user(conn, other_user)

      # When
      conn = get(conn, "/api/projects/#{project.account.name}/#{project.name}/tests")

      # Then
      assert json_response(conn, :forbidden)
    end
  end

  describe "POST /api/:account_handle/:project_handle/tests" do
    setup %{conn: conn} do
      stub(Tuist.VCS, :enqueue_vcs_pull_request_comment, fn _ -> :ok end)
      user = AccountsFixtures.user_fixture(preload: [:account])
      project = ProjectsFixtures.project_fixture(account_id: user.account.id)

      conn = Authentication.put_current_user(conn, user)

      %{conn: conn, user: user, project: project}
    end

    test "creates a test run with xcode build system by default", %{conn: conn, user: user, project: project} do
      expect(Tests, :get_test, fn _id, _opts -> {:error, :not_found} end)

      expect(Tests, :create_test, fn attrs ->
        assert attrs.build_system == "xcode"
        assert attrs.macos_version == "15.0"
        assert attrs.xcode_version == "16.0"
        assert attrs.duration == 5000
        assert attrs.is_ci == false

        {:ok,
         %Test{
           id: attrs.id,
           duration: attrs.duration,
           project_id: project.id,
           build_system: "xcode",
           test_case_runs: []
         }}
      end)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(
          "/api/projects/#{user.account.name}/#{project.name}/tests",
          %{
            duration: 5000,
            macos_version: "15.0",
            xcode_version: "16.0",
            is_ci: false,
            status: "success",
            test_modules: [
              %{
                name: "MyTests",
                status: "success",
                duration: 5000,
                test_suites: [],
                test_cases: [
                  %{name: "test_example", status: "success", duration: 100}
                ]
              }
            ]
          }
        )

      assert %{"type" => "test", "id" => _id} = json_response(conn, 200)
    end

    test "accepts a consolidated Struo shard report with producer ordering", %{conn: conn, user: user, project: project} do
      plan_id = UUIDv7.generate()

      expect(Tests, :create_test, fn attrs ->
        assert attrs.build_system == "once"
        assert attrs.shard_plan_id == plan_id
        assert attrs.shard_index == 2
        assert attrs.shard_attempt == 3
        assert attrs.shard_report_revision == 0
        assert [%{name: "libs/widget/tests"}] = attrs.test_modules
        {:ok, %Test{id: attrs.id, duration: attrs.duration, project_id: project.id, test_case_runs: []}}
      end)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post("/api/projects/#{user.account.name}/#{project.name}/tests", %{
          build_system: "struo",
          scheme: "struo test",
          is_ci: true,
          duration: 30,
          status: "success",
          shard_plan_id: plan_id,
          shard_index: 2,
          shard_attempt: 3,
          shard_report_revision: 0,
          test_modules: [
            %{
              name: "libs/widget/tests",
              status: "success",
              duration: 25,
              test_suites: [],
              test_cases: [%{name: "works", test_suite_name: "WidgetSuite", status: "success", duration: 25}]
            }
          ]
        })

      assert %{"type" => "test", "id" => _id} = json_response(conn, :ok)
    end

    test "accepts the impact run of coverage-based test selection", %{conn: conn, user: user, project: project} do
      test_impact_run_id = UUIDv7.generate()

      expect(Tests, :create_test, fn attrs ->
        assert attrs.test_impact_run_id == test_impact_run_id
        {:ok, %Test{id: attrs.id, duration: attrs.duration, project_id: project.id, test_case_runs: []}}
      end)

      body = %{
        duration: 100,
        is_ci: true,
        status: "success",
        test_impact_run_id: test_impact_run_id,
        test_modules: [
          %{
            name: "AppTests",
            status: "success",
            duration: 100,
            test_suites: [],
            test_cases: [%{name: "testExample", status: "success", duration: 100}]
          }
        ]
      }

      response =
        conn
        |> put_req_header("content-type", "application/json")
        |> post("/api/projects/#{user.account.name}/#{project.name}/tests", body)

      assert %{"type" => "test"} = json_response(response, :ok)

      response =
        conn
        |> recycle()
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> post("/api/projects/#{user.account.name}/#{project.name}/tests", %{body | test_impact_run_id: "not-a-uuid"})

      assert json_response(response, :bad_request)
    end

    test "keeps a run's plausible date and replaces any other with the time it was received", %{
      conn: conn,
      user: user,
      project: project
    } do
      now = DateTime.utc_now(:second)

      report = fn ran_at, status ->
        id = UUIDv7.generate()

        conn
        |> recycle()
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> post("/api/projects/#{user.account.name}/#{project.name}/tests", %{
          id: id,
          duration: 100,
          is_ci: false,
          status: status,
          ran_at: DateTime.to_iso8601(ran_at),
          test_modules: []
        })
        |> json_response(:ok)

        {:ok, run} = Tests.get_test(id)
        {id, run.ran_at}
      end

      for status <- ["success", "processing"] do
        for offset_in_days <- [-364, -30, 0] do
          ran_at = DateTime.add(now, offset_in_days, :day)
          {_id, stored} = report.(ran_at, status)
          assert NaiveDateTime.diff(stored, DateTime.to_naive(ran_at)) == 0
        end

        for ran_at <- [DateTime.add(now, -366, :day), DateTime.add(now, 2, :day), ~U[1970-01-01 00:00:00Z]] do
          {_id, stored} = report.(ran_at, status)
          assert NaiveDateTime.diff(stored, DateTime.to_naive(now)) in 0..60
        end
      end

      # The job writes the run again once the bundle is parsed, with the date it carries.
      {id, stored} = report.(~U[1970-01-01 00:00:00Z], "processing")
      job = Enum.find(all_enqueued(worker: ProcessXcresultWorker), &(&1.args["test_run_id"] == id))
      {:ok, carried, 0} = DateTime.from_iso8601(job.meta["attrs"]["ran_at"])
      assert DateTime.to_naive(carried) == stored
    end

    test "persists shard execution timestamps with seconds or milliseconds", %{conn: conn, user: user, project: project} do
      yesterday = Date.add(Date.utc_today(), -1)

      for version <- [0, 1],
          {ran_at, expected} <- [
            {"#{yesterday}T12:34:56Z", NaiveDateTime.new!(yesterday, ~T[12:34:56.000000])},
            {"#{yesterday}T12:34:56.123Z", NaiveDateTime.new!(yesterday, ~T[12:34:56.123000])}
          ] do
        plan = ShardsFixtures.shard_plan_fixture(project_id: project.id, shard_count: 1, reporting_version: version)

        response =
          conn
          |> recycle()
          |> Authentication.put_current_user(user)
          |> put_req_header("content-type", "application/json")
          |> post("/api/projects/#{user.account.name}/#{project.name}/tests", %{
            build_system: "once",
            is_ci: true,
            duration: 25,
            status: "success",
            ran_at: ran_at,
            shard_plan_id: plan.id,
            shard_index: 0,
            shard_attempt: 0,
            shard_report_revision: 0,
            test_modules: [
              %{
                name: "libs/widget/tests",
                status: "success",
                duration: 25,
                test_suites: [],
                test_cases: [%{name: "works", status: "success", duration: 25}]
              }
            ]
          })
          |> json_response(:ok)

        assert %{"type" => "test", "id" => run_id} = response

        assert [%{ran_at: ^expected, status: "success", actual_duration_ms: 25}] =
                 Tuist.Shards.Analytics.shard_metrics(run_id)
      end
    end

    test "accepts the enumerated tests an older client still sends, and stores the run without them", %{
      conn: conn,
      user: user,
      project: project
    } do
      expect(Tests, :create_test, fn attrs ->
        refute Map.has_key?(attrs, :enumerated_tests)
        assert attrs.skip_test_identifiers == ["MyTests/MathTests/testTrim()"]
        {:ok, %Test{id: attrs.id, duration: attrs.duration, project_id: project.id, test_case_runs: []}}
      end)

      conn
      |> put_req_header("content-type", "application/json")
      |> post("/api/projects/#{user.account.name}/#{project.name}/tests", %{
        duration: 1000,
        macos_version: "15.0",
        xcode_version: "16.0",
        is_ci: true,
        status: "success",
        test_modules: [],
        skip_test_identifiers: ["MyTests/MathTests/testTrim()"],
        enumerated_tests: [%{module: "MyTests", suite: "MathTests", name: "testTrim()", enabled: true}]
      })
      |> json_response(:ok)
    end

    test "schedules the publication of uploaded coverage under the run's own key", %{
      conn: conn,
      user: user,
      project: project
    } do
      run_id = UUIDv7.generate()
      key = "#{user.account.name}/#{project.name}/runs/#{run_id}/coverage.ndjson.deflate"

      conn
      |> put_req_header("content-type", "application/json")
      |> post("/api/projects/#{user.account.name}/#{project.name}/tests", %{
        id: run_id,
        duration: 1000,
        macos_version: "14.0",
        xcode_version: "15.0",
        is_ci: false,
        test_modules: [],
        status: "success",
        xcode_coverage_storage_key: key,
        xcode_coverage_partial: true
      })
      |> json_response(:ok)

      assert_enqueued(
        worker: Tuist.Tests.Workers.PublishCoverageWorker,
        args: %{test_run_id: run_id, storage_key: key, partial: true}
      )
    end

    @tag :tmp_dir
    test "never reads a server-side file a client names in xcode_coverage", %{
      conn: conn,
      user: user,
      project: project,
      tmp_dir: tmp_dir
    } do
      path = Path.join(tmp_dir, "coverage.ndjson")

      File.write!(
        path,
        JSON.encode!(%{
          "path" => "Sources/Secret.swift",
          "git_blob_id" => "secret1",
          "targets" => ["App"],
          "covered_lines" => 1,
          "executable_lines" => 1,
          "line_numbers" => [1],
          "execution_counts" => [1],
          "functions" => []
        }) <> "\n"
      )

      run_id = UUIDv7.generate()

      conn
      |> put_req_header("content-type", "application/json")
      |> post("/api/projects/#{user.account.name}/#{project.name}/tests", %{
        id: run_id,
        duration: 1000,
        macos_version: "14.0",
        xcode_version: "15.0",
        is_ci: false,
        test_modules: [],
        status: "success",
        xcode_coverage: %{partial: false, files: [], path: path}
      })
      |> json_response(:ok)

      assert Tuist.ClickHouseRepo.all(
               from(f in Tuist.Tests.CoverageRunFile, where: f.test_run_id == ^run_id, select: f.path)
             ) == []
    end

    test "rejects coverage evidence past its size limits", %{conn: conn, user: user, project: project} do
      body = %{
        duration: 1000,
        is_ci: false,
        test_modules: [],
        status: "success",
        coverage_evidence: %{
          paths: ["Sources/A.swift"],
          scopes: [
            %{
              kind: "test",
              module: "AppTests",
              suite: "MathTests",
              name: "testAdd()",
              files: [0],
              lines: [List.duplicate(1, 200_002)]
            }
          ]
        }
      }

      assert conn
             |> put_req_header("content-type", "application/json")
             |> post("/api/projects/#{user.account.name}/#{project.name}/tests", body)
             |> json_response(:bad_request)
    end

    test "accepts and ignores the changed files older clients send", %{conn: conn, user: user, project: project} do
      body = %{
        duration: 1000,
        is_ci: false,
        test_modules: [],
        status: "success",
        changed_files: [%{path: "Sources/A.swift", status: "modified", hunks: [%{start: 1, end: 2}]}]
      }

      assert conn
             |> put_req_header("content-type", "application/json")
             |> post("/api/projects/#{user.account.name}/#{project.name}/tests", body)
             |> json_response(:ok)
    end

    test "rejects a coverage storage key that is not the run's", %{conn: conn, user: user, project: project} do
      response =
        conn
        |> put_req_header("content-type", "application/json")
        |> post("/api/projects/#{user.account.name}/#{project.name}/tests", %{
          id: UUIDv7.generate(),
          duration: 1000,
          macos_version: "14.0",
          xcode_version: "15.0",
          is_ci: false,
          test_modules: [],
          status: "success",
          xcode_coverage_storage_key: "#{user.account.name}/#{project.name}/runs/other/coverage.ndjson.deflate"
        })
        |> json_response(:bad_request)

      assert response["message"] =~ "coverage storage key"
    end

    test "rejects a coverage block whose storage key is not the run's", %{conn: conn, user: user, project: project} do
      response =
        conn
        |> put_req_header("content-type", "application/json")
        |> post("/api/projects/#{user.account.name}/#{project.name}/tests", %{
          id: UUIDv7.generate(),
          duration: 1000,
          is_ci: false,
          build_system: "mix",
          test_modules: [],
          status: "success",
          coverage: %{
            tool: "cover",
            partial: false,
            storage_key: "#{user.account.name}/#{project.name}/runs/other/coverage.ndjson.deflate"
          }
        })
        |> json_response(:bad_request)

      assert response["message"] =~ "coverage storage key"
    end

    test "rejects a coverage block storage key that is not the run's even beside a valid Xcode one", %{
      conn: conn,
      user: user,
      project: project
    } do
      id = UUIDv7.generate()

      response =
        conn
        |> put_req_header("content-type", "application/json")
        |> post("/api/projects/#{user.account.name}/#{project.name}/tests", %{
          id: id,
          duration: 1000,
          is_ci: false,
          test_modules: [],
          status: "success",
          xcode_coverage_storage_key: Coverage.storage_key(project, id),
          coverage: %{
            tool: "cover",
            partial: false,
            storage_key: "#{user.account.name}/#{project.name}/runs/other/coverage.ndjson.deflate"
          }
        })
        |> json_response(:bad_request)

      assert response["message"] =~ "coverage storage key"
    end

    test "rejects an evidence storage key that is not the run's evidence key", %{conn: conn, user: user, project: project} do
      id = UUIDv7.generate()

      response =
        conn
        |> put_req_header("content-type", "application/json")
        |> post("/api/projects/#{user.account.name}/#{project.name}/tests", %{
          id: id,
          duration: 1000,
          is_ci: false,
          build_system: "mix",
          test_modules: [],
          status: "success",
          coverage_evidence: %{storage_key: Coverage.storage_key(project, id)}
        })
        |> json_response(:bad_request)

      assert response["message"] =~ "coverage storage key"
    end

    test "a processing report's uploaded evidence goes to the processing job, not the placeholder", %{
      conn: conn,
      user: user,
      project: project
    } do
      id = UUIDv7.generate()
      key = Coverage.evidence_storage_key(project, id)

      expect(Tests, :create_test, fn attrs ->
        assert attrs.status == "processing"
        assert attrs.coverage_evidence == nil

        {:ok,
         %Test{
           id: attrs.id,
           duration: 0,
           project_id: project.id,
           account_id: attrs.account_id,
           build_system: "xcode",
           status: "processing",
           test_case_runs: []
         }}
      end)

      conn
      |> put_req_header("content-type", "application/json")
      |> post("/api/projects/#{user.account.name}/#{project.name}/tests", %{
        id: id,
        duration: 0,
        is_ci: false,
        status: "processing",
        test_modules: [],
        coverage_evidence: %{storage_key: key, status: "collected", overlapped_tests: []},
        coverage: %{tool: "llvm-cov", partial: false, files: [], paths: ["App/**", "!App/Generated/**"]}
      })
      |> json_response(:ok)

      # The coverage block is published with the placeholder; the evidence written once the
      # bundle is parsed is scoped by the paths the job carries.
      assert_enqueued(
        worker: ProcessXcresultWorker,
        args: %{"test_run_id" => id},
        meta: %{
          "attrs" => %{
            "coverage_evidence" => %{"storage_key" => key, "status" => "collected", "overlapped_tests" => []},
            "coverage_paths" => ["App/**", "!App/Generated/**"]
          }
        }
      )
    end

    test "rejects a processing report naming another run's evidence", %{conn: conn, user: user, project: project} do
      response =
        conn
        |> put_req_header("content-type", "application/json")
        |> post("/api/projects/#{user.account.name}/#{project.name}/tests", %{
          id: UUIDv7.generate(),
          duration: 0,
          is_ci: false,
          status: "processing",
          test_modules: [],
          coverage_evidence: %{storage_key: Coverage.evidence_storage_key(project, UUIDv7.generate())}
        })
        |> json_response(:bad_request)

      assert response["message"] =~ "coverage storage key"
      refute_enqueued(worker: ProcessXcresultWorker)
    end

    test "creates a test run with gradle build system", %{conn: conn, user: user, project: project} do
      expect(Tests, :get_test, fn _id, _opts -> {:error, :not_found} end)

      expect(Tests, :create_test, fn attrs ->
        assert attrs.build_system == "gradle"
        assert attrs.macos_version == ""
        assert attrs.xcode_version == ""
        assert attrs.scheme == "my-android-app"
        assert attrs.duration == 3000
        assert attrs.is_ci == true

        {:ok,
         %Test{
           id: attrs.id,
           duration: attrs.duration,
           project_id: project.id,
           build_system: "gradle",
           test_case_runs: []
         }}
      end)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(
          "/api/projects/#{user.account.name}/#{project.name}/tests",
          %{
            duration: 3000,
            macos_version: "",
            xcode_version: "",
            is_ci: true,
            build_system: "gradle",
            status: "failure",
            scheme: "my-android-app",
            git_branch: "main",
            git_commit_sha: "abc123",
            test_modules: [
              %{
                name: ":app",
                status: "failure",
                duration: 3000,
                test_suites: [
                  %{name: "com.example.LoginTest", status: "failure", duration: 2000}
                ],
                test_cases: [
                  %{
                    name: "testLogin",
                    test_suite_name: "com.example.LoginTest",
                    status: "failure",
                    duration: 1500,
                    failures: [
                      %{
                        message: "Expected true but was false",
                        path: "LoginTest.kt",
                        line_number: 42,
                        issue_type: "assertion_failure"
                      }
                    ]
                  },
                  %{
                    name: "testLogout",
                    test_suite_name: "com.example.LoginTest",
                    status: "success",
                    duration: 500
                  }
                ]
              }
            ]
          }
        )

      assert %{"type" => "test", "id" => _id} = json_response(conn, 200)
    end

    test "accepts a skipped repetition, which the Gradle plugin reports for an aborted rerun", %{
      conn: conn,
      user: user,
      project: project
    } do
      expect(Tests, :get_test, fn _id, _opts -> {:error, :not_found} end)

      expect(Tests, :create_test, fn attrs ->
        [module] = attrs.test_modules
        [test_case] = module.test_cases
        assert Enum.map(test_case.repetitions, & &1.status) == ["success", "skipped"]

        {:ok, %Test{id: attrs.id, duration: attrs.duration, project_id: project.id, test_case_runs: []}}
      end)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(
          "/api/projects/#{user.account.name}/#{project.name}/tests",
          %{
            duration: 3000,
            macos_version: "",
            xcode_version: "",
            is_ci: true,
            build_system: "gradle",
            status: "success",
            scheme: "my-android-app",
            test_modules: [
              %{
                name: ":app",
                status: "success",
                duration: 3000,
                test_suites: [%{name: "com.example.LoginTest", status: "success", duration: 2000}],
                test_cases: [
                  %{
                    name: "testLogin",
                    test_suite_name: "com.example.LoginTest",
                    status: "success",
                    duration: 1500,
                    repetitions: [
                      %{repetition_number: 1, name: "First Run", status: "success", duration: 700},
                      %{repetition_number: 2, name: "Stress 1", status: "skipped", duration: 800, source: "stress"}
                    ]
                  }
                ]
              }
            ]
          }
        )

      assert %{"type" => "test"} = json_response(conn, 200)
    end

    test "creates a test run without macos_version (not required)", %{conn: conn, user: user, project: project} do
      expect(Tests, :get_test, fn _id, _opts -> {:error, :not_found} end)

      expect(Tests, :create_test, fn attrs ->
        assert attrs.build_system == "gradle"
        assert is_nil(attrs.macos_version)

        {:ok,
         %Test{
           id: attrs.id,
           duration: attrs.duration,
           project_id: project.id,
           build_system: "gradle",
           test_case_runs: []
         }}
      end)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(
          "/api/projects/#{user.account.name}/#{project.name}/tests",
          %{
            duration: 1000,
            is_ci: false,
            build_system: "gradle",
            status: "success",
            test_modules: []
          }
        )

      assert %{"type" => "test", "id" => _id} = json_response(conn, 200)
    end

    test "creates a test run with parameterized test arguments", %{conn: conn, user: user, project: project} do
      expect(Tests, :get_test, fn _id, _opts -> {:error, :not_found} end)

      expect(Tests, :create_test, fn attrs ->
        [module] = attrs.test_modules
        [test_case] = module.test_cases
        arguments = test_case.arguments

        assert length(arguments) == 2

        [arg1, arg2] = arguments
        assert arg1.name == ".cardUser"
        assert arg1.status == "failure"
        assert arg1.duration == 500
        assert length(arg1.failures) == 1
        assert hd(arg1.failures).message == "Snapshot does not match"
        assert length(arg1.repetitions) == 2

        assert arg2.name == ".cardAdmin"
        assert arg2.status == "success"

        {:ok,
         %Test{
           id: attrs.id,
           duration: attrs.duration,
           project_id: project.id,
           build_system: "xcode",
           test_case_runs: [
             %{
               id: UUIDv7.generate(),
               name: "profile details",
               module_name: "MyTests",
               suite_name: "ProfileTests",
               arguments: [
                 %{id: UUIDv7.generate(), name: ".cardUser"},
                 %{id: UUIDv7.generate(), name: ".cardAdmin"}
               ]
             }
           ]
         }}
      end)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(
          "/api/projects/#{user.account.name}/#{project.name}/tests",
          %{
            duration: 5000,
            is_ci: false,
            status: "failure",
            test_modules: [
              %{
                name: "MyTests",
                status: "failure",
                duration: 5000,
                test_suites: [
                  %{name: "ProfileTests", status: "failure", duration: 5000}
                ],
                test_cases: [
                  %{
                    name: "profile details",
                    test_suite_name: "ProfileTests",
                    status: "failure",
                    duration: 1000,
                    arguments: [
                      %{
                        name: ".cardUser",
                        status: "failure",
                        duration: 500,
                        failures: [
                          %{
                            message: "Snapshot does not match",
                            path: "ProfileTests.swift",
                            line_number: 22,
                            issue_type: "issue_recorded"
                          }
                        ],
                        repetitions: [
                          %{repetition_number: 1, name: "First Run", status: "success", duration: 200},
                          %{repetition_number: 2, name: "Retry 1", status: "failure", duration: 300}
                        ]
                      },
                      %{
                        name: ".cardAdmin",
                        status: "success",
                        duration: 500
                      }
                    ]
                  }
                ]
              }
            ]
          }
        )

      response = json_response(conn, 200)
      assert %{"type" => "test"} = response
      [test_case_run] = response["test_case_runs"]
      assert test_case_run["name"] == "profile details"
      assert length(test_case_run["arguments"]) == 2
      [arg1, arg2] = test_case_run["arguments"]
      assert arg1["name"] == ".cardUser"
      assert arg2["name"] == ".cardAdmin"
    end

    test "returns preloaded test_case_runs when the test already exists", %{
      conn: conn,
      user: user,
      project: project
    } do
      existing_id = UUIDv7.generate()
      existing_run_id = UUIDv7.generate()

      # Regression test for the %Ecto.Association.NotLoaded{} crash: when
      # the test already exists, get_test must preload test_case_runs so
      # the response reflects what is actually stored, not an empty list.
      expect(Tests, :get_test, fn ^existing_id, opts ->
        assert opts[:preload] == [test_case_runs: [arguments: &Tests.list_test_case_run_arguments/1]]

        {:ok,
         %Test{
           id: existing_id,
           duration: 1000,
           project_id: project.id,
           build_system: "xcode",
           test_case_runs: [
             %Tuist.Tests.TestCaseRun{
               id: existing_run_id,
               name: "testExample",
               module_name: "MyModule",
               suite_name: "MyModuleTests",
               arguments: []
             }
           ]
         }}
      end)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(
          "/api/projects/#{user.account.name}/#{project.name}/tests",
          %{
            id: existing_id,
            duration: 1000,
            is_ci: false,
            status: "success",
            test_modules: []
          }
        )

      response = json_response(conn, 200)
      assert response["id"] == existing_id
      assert [run] = response["test_case_runs"]
      assert run["id"] == existing_run_id
      assert run["name"] == "testExample"
    end

    test "rejects an existing test run identifier from another project", %{
      conn: conn,
      user: user,
      project: project
    } do
      other_project = ProjectsFixtures.project_fixture()
      {:ok, other_test_run} = RunsFixtures.test_fixture(project_id: other_project.id)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(
          "/api/projects/#{user.account.name}/#{project.name}/tests",
          %{
            id: other_test_run.id,
            duration: 1000,
            is_ci: false,
            status: "success",
            test_modules: []
          }
        )

      assert json_response(conn, :bad_request) == %{
               "message" => "The request parameters are invalid"
             }
    end

    test "enqueues a VCS pull request comment", %{conn: conn, user: user, project: project} do
      test_pid = self()

      expect(Tests, :get_test, fn _id, _opts -> {:error, :not_found} end)

      expect(Tests, :create_test, fn attrs ->
        {:ok,
         %Test{
           id: attrs.id,
           duration: attrs.duration,
           project_id: project.id,
           build_system: "gradle",
           test_case_runs: []
         }}
      end)

      stub(Tuist.VCS, :enqueue_vcs_pull_request_comment, fn args ->
        send(test_pid, {:vcs_comment_enqueued, args})
        :ok
      end)

      conn
      |> put_req_header("content-type", "application/json")
      |> post(
        "/api/projects/#{user.account.name}/#{project.name}/tests",
        %{
          duration: 3000,
          is_ci: true,
          build_system: "gradle",
          status: "success",
          git_commit_sha: "abc123",
          git_ref: "refs/pull/42/merge",
          git_remote_url_origin: "https://x-access-token:fake-token@github.com/tuist/tuist.git",
          test_modules: []
        }
      )

      assert_received {:vcs_comment_enqueued, args}
      assert args.git_commit_sha == "abc123"
      assert args.git_ref == "refs/pull/42/merge"
      assert args.git_remote_url_origin == "https://github.com/tuist/tuist.git"
      assert args.project_id == project.id
    end

    test "embeds vcs_comment_params in ProcessXcresultWorker args when status is processing", %{
      conn: conn,
      user: user,
      project: project
    } do
      expect(Tests, :get_test, fn _id, _opts -> {:error, :not_found} end)

      expect(Tests, :create_test, fn attrs ->
        {:ok,
         %Test{
           id: attrs.id,
           duration: attrs.duration,
           project_id: project.id,
           account_id: attrs.account_id,
           is_ci: true,
           git_branch: attrs.git_branch,
           git_commit_sha: attrs.git_commit_sha,
           git_ref: attrs.git_ref,
           macos_version: attrs.macos_version,
           xcode_version: attrs.xcode_version,
           model_identifier: attrs.model_identifier,
           scheme: attrs.scheme,
           ci_run_id: attrs.ci_run_id,
           ci_project_handle: attrs.ci_project_handle,
           ci_host: attrs.ci_host,
           ci_provider: attrs.ci_provider,
           build_run_id: attrs.build_run_id,
           shard_plan_id: attrs.shard_plan_id,
           build_system: "xcode",
           status: "processing",
           test_case_runs: []
         }}
      end)

      reject(&Tuist.VCS.enqueue_vcs_pull_request_comment/1)

      conn
      |> put_req_header("content-type", "application/json")
      |> post(
        "/api/projects/#{user.account.name}/#{project.name}/tests",
        %{
          duration: 0,
          macos_version: "15.0",
          xcode_version: "16.0",
          is_ci: true,
          status: "processing",
          scheme: "TuistAcceptanceTests",
          git_commit_sha: "abc123",
          git_ref: "refs/pull/42/merge",
          git_remote_url_origin: "https://x-access-token:fake-token@github.com/tuist/tuist.git",
          shard_index: 1,
          test_modules: []
        }
      )

      assert_enqueued(
        worker: ProcessXcresultWorker,
        meta: %{
          "attrs" => %{
            "vcs_comment_params" => %{
              "git_commit_sha" => "abc123",
              "git_ref" => "refs/pull/42/merge",
              "git_remote_url_origin" => "https://github.com/tuist/tuist.git",
              "project_id" => project.id
            }
          }
        }
      )
    end

    test "returns service unavailable and marks the test run failed when processing cannot be scheduled", %{
      conn: conn,
      user: user,
      project: project
    } do
      test_pid = self()
      test_run_id = UUIDv7.generate()

      expect(Tests, :get_test, fn _id, _opts -> {:error, :not_found} end)

      expect(Tests, :create_test, 2, fn attrs ->
        send(test_pid, {:created_test_status, attrs.status})

        case attrs.status do
          "processing" ->
            {:ok,
             %Test{
               id: attrs.id,
               duration: attrs.duration,
               project_id: project.id,
               account_id: attrs.account_id,
               is_ci: false,
               build_system: "xcode",
               status: "processing",
               test_case_runs: []
             }}

          "failed_processing" ->
            {:ok, %{id: attrs.id}}
        end
      end)

      expect(Oban, :insert, fn %Ecto.Changeset{} -> {:error, :database_unavailable} end)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(
          "/api/projects/#{user.account.name}/#{project.name}/tests",
          %{
            id: test_run_id,
            duration: 0,
            is_ci: false,
            status: "processing",
            test_modules: []
          }
        )

      assert json_response(conn, :service_unavailable) == %{
               "message" => "The test run could not be scheduled for processing"
             }

      assert_received {:created_test_status, "processing"}
      assert_received {:created_test_status, "failed_processing"}
      refute_enqueued(worker: ProcessXcresultWorker, args: %{"test_run_id" => test_run_id})
    end

    test "attributes the run to the authenticated user while keeping storage under the project account", %{conn: conn} do
      user = AccountsFixtures.user_fixture(preload: [:account])
      organization = AccountsFixtures.organization_fixture(creator: user, preload: [:account])
      project = ProjectsFixtures.project_fixture(account_id: organization.account.id)
      conn = Authentication.put_current_user(conn, user)
      test_run_id = UUIDv7.generate()

      expect(Tests, :get_test, fn _id, _opts -> {:error, :not_found} end)

      expect(Tests, :create_test, fn attrs ->
        assert attrs.account_id == user.account.id

        {:ok,
         %Test{
           id: attrs.id,
           duration: attrs.duration,
           project_id: project.id,
           account_id: attrs.account_id,
           is_ci: false,
           build_system: "xcode",
           status: "processing",
           test_case_runs: []
         }}
      end)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(
          "/api/projects/#{organization.account.name}/#{project.name}/tests",
          %{
            id: test_run_id,
            duration: 0,
            is_ci: false,
            status: "processing",
            test_modules: []
          }
        )

      assert json_response(conn, 200)

      assert_enqueued(
        worker: ProcessXcresultWorker,
        args: %{
          "test_run_id" => test_run_id,
          "account_id" => user.account.id,
          "project_id" => project.id,
          "storage_key" => "#{organization.account.name}/#{project.name}/runs/#{test_run_id}/result_bundle.zip"
        }
      )
    end

    test "carries the stress gate's verdict and bundle key into the processing job", %{
      conn: conn,
      user: user,
      project: project
    } do
      conn = Authentication.put_current_user(conn, user)
      test_run_id = UUIDv7.generate()

      expect(Tests, :get_test, fn _id, _opts -> {:error, :not_found} end)

      # The worker rebuilds the run from the job's arguments once the bundle is
      # parsed, so a verdict that does not travel with the job is a verdict lost.
      expect(Tests, :create_test, fn attrs ->
        {:ok,
         %Test{
           id: attrs.id,
           duration: attrs.duration,
           project_id: project.id,
           account_id: attrs.account_id,
           is_ci: false,
           build_system: "xcode",
           status: "processing",
           stress_mode: "report",
           stress_outcome: "disagreed",
           stress_skip_reason: "",
           stress_new_count: 2,
           stress_stressed_count: 1,
           stress_excluded_count: 1,
           stress_known_count: 40,
           test_case_runs: []
         }}
      end)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(
          "/api/projects/#{user.account.name}/#{project.name}/tests",
          %{
            id: test_run_id,
            duration: 0,
            is_ci: false,
            status: "processing",
            test_modules: [],
            stress_new_tests: %{
              mode: "report",
              outcome: "disagreed",
              new_count: 2,
              stressed_count: 1,
              excluded_count: 1,
              known_count: 40,
              has_result_bundle: true,
              test_cases: []
            }
          }
        )

      assert json_response(conn, 200)

      assert_enqueued(
        worker: ProcessXcresultWorker,
        args: %{"test_run_id" => test_run_id},
        meta: %{
          "attrs" => %{
            "stress_storage_key" => "#{user.account.name}/#{project.name}/runs/#{test_run_id}/stress_result_bundle.zip",
            "stress_mode" => "report",
            "stress_outcome" => "disagreed",
            "stress_new_count" => 2,
            "stress_stressed_count" => 1,
            "stress_excluded_count" => 1,
            "stress_known_count" => 40
          }
        }
      )
    end

    test "async reports retain verified actors and child case attribution", %{conn: conn, user: user, project: project} do
      id = UUIDv7.generate()

      conn
      |> Authentication.put_current_user(user)
      |> put_req_header("content-type", "application/json")
      |> put_req_header("x-tuist-actor-id", "developer-123")
      |> post("/api/projects/#{user.account.name}/#{project.name}/tests", %{
        id: id,
        duration: 0,
        is_ci: false,
        status: "processing",
        test_modules: []
      })
      |> json_response(:ok)

      [job] = all_enqueued(worker: ProcessXcresultWorker)
      assert job.meta["attrs"]["actor_account_id"] == user.account.id
      assert job.meta["attrs"]["actor_user_id"] == user.id
      assert job.meta["attrs"]["claimed_actor_id"] == "developer-123"
      assert job.meta["attrs"]["submission_auth"] == "token"
      expect(Tuist.Storage, :download_to_file, fn _, _, _ -> {:ok, :done} end)

      expect(XCResultProcessor, :process_local, fn _, _ ->
        {:ok,
         %{
           "status" => "success",
           "duration" => 10,
           "test_modules" => [
             %{
               "name" => "ActorModule",
               "status" => "success",
               "duration" => 10,
               "test_suites" => [%{"name" => "ActorSuite", "status" => "success", "duration" => 10}],
               "test_cases" => [
                 %{
                   "name" => "test_actor",
                   "test_suite_name" => "ActorSuite",
                   "status" => "success",
                   "duration" => 10,
                   "failures" => [],
                   "repetitions" => [],
                   "attachments" => []
                 }
               ]
             }
           ]
         }}
      end)

      TestReports.stub_storage()
      assert :ok = perform_job(ProcessXcresultWorker, job.args, meta: job.meta)
      TestReports.write_all()
      {:ok, run} = Tests.get_test(id, preload: [:test_case_runs])
      assert run.actor_account_id == user.account.id
      assert run.actor_user_id == user.id
      assert run.claimed_actor_id == "developer-123"
      assert run.submission_auth == "token"

      assert [%{actor_account_id: actor_id, claimed_actor_id: "developer-123", submission_auth: "token"} = case_run] =
               run.test_case_runs

      assert actor_id == user.account.id
      assert Tuist.ReportActor.actor(case_run).source == :verified
    end

    test "keeps the run's Git history once the processor replaces a remotely processed run", %{
      conn: conn,
      user: user,
      project: project
    } do
      conn = Authentication.put_current_user(conn, user)
      test_run_id = UUIDv7.generate()

      conn
      |> put_req_header("content-type", "application/json")
      |> post("/api/projects/#{user.account.name}/#{project.name}/tests", %{
        id: test_run_id,
        duration: 0,
        is_ci: true,
        status: "processing",
        test_modules: [],
        git_branch: "feature",
        git_commit_sha: String.duplicate("a", 40),
        git_remote_url_origin: "https://github.com/tuist/app",
        base_branch: "main",
        merge_base_sha: String.duplicate("b", 40),
        is_pull_request: true,
        pull_request_number: 42,
        git_object_format: "sha1",
        history_source: "none",
        history_fallback_reason: "shallow clone",
        git_dirty: true,
        execution_mode: "serial",
        coverage_enabled: false
      })
      |> json_response(:ok)

      [job] = all_enqueued(worker: ProcessXcresultWorker)

      expect(Tuist.Storage, :download_to_file, fn _key, _path, _account -> {:ok, :done} end)

      expect(XCResultProcessor, :process_local, fn _path, _opts ->
        {:ok, %{"status" => "success", "duration" => 10, "test_modules" => []}}
      end)

      TestReports.stub_storage()
      assert :ok = perform_job(ProcessXcresultWorker, job.args, meta: job.meta)
      TestReports.write_all()

      {:ok, run} = Tests.get_test(test_run_id)

      assert %{
               status: "success",
               base_branch: "main",
               merge_base_sha: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
               is_pull_request: true,
               pull_request_number: 42,
               git_object_format: "sha1",
               history_source: "none",
               history_fallback_reason: "shallow clone",
               git_dirty: true,
               execution_mode: "serial",
               coverage_enabled: false
             } = run

      assert run.git_repository_id == Tuist.GitHistory.repository_id(user.account.id, "https://github.com/tuist/app")
      assert run.git_repository_id > 0
    end

    test "passes a locally processed run's coverage on", %{conn: conn, user: user, project: project} do
      conn = Authentication.put_current_user(conn, user)

      expect(Tests, :create_test, fn attrs ->
        assert %{
                 partial: true,
                 files: [%{path: "Sources/Add.swift", line_numbers: [1, 2]}]
               } =
                 attrs.xcode_coverage

        {:ok,
         %Test{
           id: attrs.id,
           duration: attrs.duration,
           project_id: project.id,
           account_id: attrs.account_id,
           is_ci: false,
           build_system: "xcode",
           status: "success",
           test_case_runs: []
         }}
      end)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(
          "/api/projects/#{user.account.name}/#{project.name}/tests",
          %{
            duration: 10,
            is_ci: false,
            status: "success",
            test_modules: [],
            xcode_coverage: %{
              partial: true,
              files: [
                %{
                  path: "Sources/Add.swift",
                  git_blob_id: "abc",
                  targets: ["Calculator"],
                  covered_lines: 1,
                  executable_lines: 2,
                  line_numbers: [1, 2],
                  execution_counts: [3, 0],
                  functions: []
                }
              ]
            }
          }
        )

      assert json_response(conn, 200)
    end

    test "passes a Mix run's coverage on", %{conn: conn, user: user, project: project} do
      conn = Authentication.put_current_user(conn, user)
      TestReports.stub_storage()

      expect(Tests, :create_test, fn attrs ->
        assert %{
                 tool: "cover",
                 tool_version: "OTP 28/Elixir 1.19.5",
                 partial: false,
                 files: [%{path: "lib/add.ex", targets: ["calculator"], line_numbers: [1, 2]}]
               } = attrs.coverage

        {:ok,
         %Test{
           id: attrs.id,
           duration: attrs.duration,
           project_id: project.id,
           account_id: attrs.account_id,
           is_ci: false,
           build_system: "mix",
           status: "success",
           test_case_runs: []
         }}
      end)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(
          "/api/projects/#{user.account.name}/#{project.name}/tests",
          %{
            duration: 10,
            is_ci: false,
            status: "success",
            build_system: "mix",
            test_modules: [],
            coverage: %{
              tool: "cover",
              tool_version: "OTP 28/Elixir 1.19.5",
              partial: false,
              files: [
                %{
                  path: "lib/add.ex",
                  git_blob_id: "abc",
                  targets: ["calculator"],
                  is_test: false,
                  covered_lines: 1,
                  executable_lines: 2,
                  line_numbers: [1, 2],
                  execution_counts: [3, 0],
                  functions: []
                }
              ]
            }
          }
        )

      assert json_response(conn, :ok)
      # The run is written by the report's job, which passes the coverage on.
      TestReports.write_all()
    end

    test "a temporarily invisible shard plan is retryable for legacy and immutable reports", %{
      conn: conn,
      user: user,
      project: project
    } do
      stub(Tuist.Tasks, :run_async, fn _ -> :ok end)

      for version <- [0, 1] do
        plan =
          ShardsFixtures.shard_plan_fixture(
            project_id: project.id,
            shard_count: 1,
            reporting_version: version,
            assignments: JSON.encode!(%{modules: [], test_suites: []})
          )

        expect(Shards, :get_shard_plan, fn id ->
          assert id == plan.id
          {:error, :not_found}
        end)

        expect(Shards, :get_shard_plan, fn id ->
          assert id == plan.id
          {:ok, plan}
        end)

        params = %{
          id: UUIDv7.generate(),
          duration: 100,
          is_ci: true,
          status: "success",
          test_modules: [],
          shard_plan_id: plan.id,
          shard_index: 0
        }

        path = "/api/projects/#{user.account.name}/#{project.name}/tests"
        response = conn |> put_req_header("content-type", "application/json") |> post(path, params)

        assert json_response(response, :service_unavailable) == %{
                 "message" => "The shard plan is not visible yet; retry this report"
               }

        assert get_resp_header(response, "retry-after") == ["1"]
        assert {:error, :not_found} = Tests.get_test(plan.id)
        assert {:error, :not_found} = Tests.get_test(params.id)

        response = conn |> put_req_header("content-type", "application/json") |> post(path, params)
        assert %{"id" => id} = json_response(response, :ok)
        assert {:ok, _} = Tests.get_test(id)
      end
    end

    test "a foreign shard plan remains a non-retryable client error", %{conn: conn, user: user, project: project} do
      plan = ShardsFixtures.shard_plan_fixture()

      response =
        conn
        |> put_req_header("content-type", "application/json")
        |> post("/api/projects/#{user.account.name}/#{project.name}/tests", %{
          id: UUIDv7.generate(),
          duration: 100,
          is_ci: true,
          status: "success",
          test_modules: [],
          shard_plan_id: plan.id,
          shard_index: 0
        })

      assert json_response(response, :bad_request) == %{"message" => "The request parameters are invalid"}
      assert get_resp_header(response, "retry-after") == []
      assert {:error, :not_found} = Tests.get_test(plan.id)
    end

    test "existing immutable IDs still accept each shard and keep processor jobs distinct", %{
      conn: conn,
      user: user,
      project: project
    } do
      plan =
        ShardsFixtures.shard_plan_fixture(
          project_id: project.id,
          shard_count: 2,
          reporting_version: 1,
          assignments: JSON.encode!(%{modules: [], test_suites: []})
        )

      stub(Tuist.Environment, :tuist_hosted?, fn -> true end)
      stub(Tuist.Tasks, :run_async, fn _ -> :ok end)
      requested_id = String.upcase(UUIDv7.generate())

      for {index, id} <- [{0, requested_id}, {1, plan.id}] do
        response =
          conn
          |> put_req_header("content-type", "application/json")
          |> post("/api/projects/#{user.account.name}/#{project.name}/tests", %{
            id: id,
            duration: 0,
            is_ci: true,
            status: "processing",
            test_modules: [],
            shard_plan_id: plan.id,
            shard_index: index,
            shard_attempt: 2,
            shard_report_revision: 3
          })

        assert %{"id" => returned_id} = json_response(response, 200)
        assert returned_id == plan.id

        assert_enqueued(
          worker: ProcessXcresultWorker,
          args: %{
            "test_run_id" => plan.id,
            "source_test_run_id" => id,
            "shard_index" => index,
            "shard_attempt" => 2,
            "shard_report_revision" => 3,
            "storage_key" => "#{user.account.name}/#{project.name}/runs/#{id}/result_bundle.zip"
          },
          meta: %{"attrs" => %{"reporting_version" => 1, "coverage_enabled" => false}}
        )
      end

      jobs = all_enqueued(worker: ProcessXcresultWorker)
      assert length(jobs) == 2

      source_ids =
        Tuist.IngestRepo.all(from(r in Tuist.Shards.TestReport, where: r.id == ^plan.id, select: r.source_test_run_id))

      assert Enum.sort(source_ids) == Enum.sort([requested_id, plan.id])
    end

    test "uses the request body id (not the merged run id) for storage_key on sharded runs", %{
      conn: conn,
      user: user,
      project: project
    } do
      # The CLI uploads each shard's xcresult to S3 keyed on the UUID
      # it generated locally; for sharded runs the merged test run id
      # belongs to the first shard, so the worker must read from the
      # request body's id key, not from the merged Test row's id.
      requested_id = UUIDv7.generate()
      existing_merged_id = UUIDv7.generate()
      shard_plan_id = UUIDv7.generate()

      stub(Tuist.Environment, :tuist_hosted?, fn -> true end)
      stub(Tests, :get_test, fn _id, _opts -> {:error, :not_found} end)

      stub(Tests, :create_test, fn attrs ->
        # Simulate the real sharded merge: create_or_update_sharded_test
        # rewrites status to "in_progress" while it waits for the other
        # shards, even though the CLI uploaded with status="processing".
        # The merged id is the first shard's, not this shard's body id.
        {:ok,
         %Test{
           id: existing_merged_id,
           duration: attrs.duration,
           project_id: project.id,
           account_id: attrs.account_id,
           is_ci: true,
           scheme: nil,
           shard_plan_id: shard_plan_id,
           build_system: "xcode",
           status: "in_progress",
           test_case_runs: []
         }}
      end)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(
          "/api/projects/#{user.account.name}/#{project.name}/tests",
          %{
            id: requested_id,
            duration: 0,
            is_ci: true,
            status: "processing",
            shard_plan_id: shard_plan_id,
            shard_index: 1,
            test_modules: []
          }
        )

      assert json_response(conn, 200)

      expected_key =
        "#{user.account.name}/#{project.name}/runs/#{requested_id}/result_bundle.zip"

      assert_enqueued(
        worker: ProcessXcresultWorker,
        args: %{
          "test_run_id" => existing_merged_id,
          "storage_key" => expected_key,
          "shard_index" => 1
        }
      )
    end
  end

  describe "GET /api/projects/:account_handle/:project_handle/tests/:test_run_id" do
    setup %{conn: conn} do
      user = AccountsFixtures.user_fixture(preload: [:account])
      project = ProjectsFixtures.project_fixture(account_id: user.account.id)

      conn = Authentication.put_current_user(conn, user)

      %{conn: conn, user: user, project: project}
    end

    test "returns test run details with metrics", %{conn: conn, user: user, project: project} do
      # Given
      test_run_id = UUIDv7.generate()

      test_run = %Test{
        id: test_run_id,
        project_id: project.id,
        status: "success",
        duration: 5000,
        is_ci: true,
        is_flaky: false,
        scheme: "App",
        macos_version: "14.0",
        xcode_version: "15.0",
        model_identifier: "Mac15,6",
        git_branch: "main",
        git_commit_sha: "abc123",
        ran_at: ~N[2026-01-15 10:00:00]
      }

      stub(Tests, :get_test, fn id ->
        assert id == test_run_id
        {:ok, test_run}
      end)

      stub(Analytics, :get_test_run_metrics, fn run ->
        assert run == test_run

        %{
          total_count: 42,
          failed_count: 3,
          flaky_count: 1,
          avg_duration: 120
        }
      end)

      # When
      conn =
        get(
          conn,
          "/api/projects/#{user.account.name}/#{project.name}/tests/#{test_run_id}"
        )

      # Then
      response = json_response(conn, :ok)
      assert response["id"] == test_run_id
      assert response["status"] == "success"
      assert response["duration"] == 5000
      assert response["is_ci"] == true
      assert response["is_flaky"] == false
      assert response["scheme"] == "App"
      assert response["macos_version"] == "14.0"
      assert response["xcode_version"] == "15.0"
      assert response["git_branch"] == "main"
      assert response["git_commit_sha"] == "abc123"
      assert response["total_test_count"] == 42
      assert response["failed_test_count"] == 3
      assert response["flaky_test_count"] == 1
      assert response["avg_test_duration"] == 120
    end

    test "returns 404 when test run does not exist", %{
      conn: conn,
      user: user,
      project: project
    } do
      # Given
      stub(Tests, :get_test, fn _id -> {:error, :not_found} end)

      # When
      conn =
        get(
          conn,
          "/api/projects/#{user.account.name}/#{project.name}/tests/#{UUIDv7.generate()}"
        )

      # Then
      response = json_response(conn, :not_found)
      assert response["message"] == "Test run not found."
    end

    test "returns 404 when test run belongs to a different project", %{
      conn: conn,
      user: user,
      project: project
    } do
      # Given
      other_project = ProjectsFixtures.project_fixture(account_id: user.account.id)
      test_run_id = UUIDv7.generate()

      stub(Tests, :get_test, fn _id ->
        {:ok, %Test{id: test_run_id, project_id: other_project.id}}
      end)

      # When
      conn =
        get(
          conn,
          "/api/projects/#{user.account.name}/#{project.name}/tests/#{test_run_id}"
        )

      # Then
      response = json_response(conn, :not_found)
      assert response["message"] == "Test run not found."
    end

    test "returns 403 when user is not authorized", %{conn: conn, project: project} do
      # Given
      other_user = AccountsFixtures.user_fixture(preload: [:account])
      conn = Authentication.put_current_user(conn, other_user)

      # When
      conn =
        get(
          conn,
          "/api/projects/#{project.account.name}/#{project.name}/tests/#{UUIDv7.generate()}"
        )

      # Then
      assert json_response(conn, :forbidden)
    end
  end

  describe "selective testing and coverage on test runs" do
    setup %{conn: conn} do
      user = AccountsFixtures.user_fixture(preload: [:account])
      project = ProjectsFixtures.project_fixture(account_id: user.account.id)

      %{conn: Authentication.put_current_user(conn, user), user: user, project: project}
    end

    # A run coverage-based selection decided, one module-hash selection
    # decided and one without selective testing, their selections recorded.
    defp selection_runs(project) do
      impact_run =
        TestSelectionFixtures.run_fixture(
          project_id: project.id,
          baseline_sha: "0f0f0f0f0f0f",
          baseline_run_ids: [UUIDv7.generate()],
          requested_count: 10,
          selected: [%{name: "test_a()"}],
          skipped_count: 9
        )

      {:ok, coverage} =
        RunsFixtures.test_fixture(project_id: project.id, test_impact_run_id: impact_run.id, scheme: "Coverage")

      {:ok, hashed} = RunsFixtures.test_fixture(project_id: project.id, scheme: "Hashed")

      event =
        CommandEventsFixtures.command_event_fixture(
          project_id: project.id,
          name: "test",
          test_run_id: hashed.id,
          ran_at: hashed.ran_at,
          created_at: hashed.ran_at,
          test_targets: ["CoreTests"]
        )

      XcodeFixtures.xcode_target_fixture(
        command_event_id: event.id,
        name: "CoreTests",
        selective_testing_hash: "c1",
        selective_testing_hit: :miss
      )

      {:ok, plain} = RunsFixtures.test_fixture(project_id: project.id, scheme: "Plain")

      RunSelections.record(project.id, [coverage.id, hashed.id, plain.id])

      %{coverage: coverage, hashed: hashed, plain: plain}
    end

    test "lists runs by selection strategy, each with its strategy", %{conn: conn, user: user, project: project} do
      %{coverage: coverage, hashed: hashed, plain: plain} = selection_runs(project)
      path = "/api/projects/#{user.account.name}/#{project.name}/tests"

      strategies = fn params ->
        conn
        |> get(path <> params)
        |> json_response(:ok)
        |> Map.fetch!("test_runs")
        |> Map.new(&{&1["id"], &1["selective_testing_strategy"]})
      end

      assert strategies.("") == %{coverage.id => "coverage", hashed.id => "module_hash", plain.id => nil}
      assert strategies.("?selective_testing=coverage") == %{coverage.id => "coverage"}
      assert strategies.("?selective_testing=module_hash") == %{hashed.id => "module_hash"}
      assert strategies.(~s(?query=selective_testing:"coverage")) == %{coverage.id => "coverage"}

      assert strategies.(~s(?query=-selective_testing:"coverage")) == %{
               hashed.id => "module_hash",
               plain.id => nil
             }

      assert conn |> get(path <> ~s(?query=selective_testing~"cov")) |> json_response(:bad_request)
    end

    test "shows a run's selection summary with the counts effectiveness uses", %{
      conn: conn,
      user: user,
      project: project
    } do
      %{coverage: coverage, hashed: hashed, plain: plain} = selection_runs(project)

      fallback_impact_run =
        TestSelectionFixtures.run_fixture(
          project_id: project.id,
          outcome: "fallback",
          reason: "no_baseline",
          baseline_sha: nil,
          requested_count: 0,
          skipped_count: 0
        )

      {:ok, fallback} = RunsFixtures.test_fixture(project_id: project.id, test_impact_run_id: fallback_impact_run.id)
      RunSelections.record(project.id, [fallback.id])

      unrecorded_impact_run =
        TestSelectionFixtures.run_fixture(
          project_id: project.id,
          baseline_sha: "0f0f0f0f0f0f",
          requested_count: 10,
          skipped_modules: %{"CoreTests" => 3},
          skipped_count: 7
        )

      {:ok, unrecorded} =
        RunsFixtures.test_fixture(project_id: project.id, test_impact_run_id: unrecorded_impact_run.id)

      path = "/api/projects/#{user.account.name}/#{project.name}/tests/"
      summary = fn run -> conn |> get(path <> run.id) |> json_response(:ok) |> Map.fetch!("selective_testing") end

      # The run executed its 2 test cases and coverage skipped 9: the impact
      # run's own requested count (10) isn't what effectiveness counts.
      assert summary.(coverage) == %{
               "strategy" => "coverage",
               "baseline_sha" => "0f0f0f0f0f0f",
               "requested" => 11,
               "selected" => 2,
               "skipped" => 9,
               "estimated" => 0
             }

      # A fallback without a baseline recorded zeros on its impact run, but ran its tests.
      assert summary.(fallback) == %{
               "strategy" => "coverage",
               "baseline_sha" => nil,
               "requested" => 2,
               "selected" => 2,
               "skipped" => 0,
               "estimated" => 0
             }

      assert summary.(hashed) == %{
               "strategy" => "module_hash",
               "baseline_sha" => nil,
               "requested" => 2,
               "selected" => 2,
               "skipped" => 0,
               "estimated" => 0
             }

      # Until its row is recorded, a run reads its impact run's counts.
      assert summary.(unrecorded) == %{
               "strategy" => "coverage",
               "baseline_sha" => "0f0f0f0f0f0f",
               "requested" => 10,
               "selected" => 3,
               "skipped" => 7,
               "estimated" => 3
             }

      assert summary.(plain) == nil
    end

    test "shows a run's own coverage", %{conn: conn, user: user, project: project} do
      measured =
        CoverageFixtures.run_with_coverage(
          project,
          user.account,
          [CoverageFixtures.file("Sources/A.swift", [1, 1, 1, 0])],
          %{
            partial: true
          }
        )

      {:ok, unmeasured} = RunsFixtures.test_fixture(project_id: project.id)
      path = "/api/projects/#{user.account.name}/#{project.name}/tests/"

      assert %{
               "measured" => true,
               "partial" => true,
               "covered_lines" => 3,
               "executable_lines" => 4,
               "coverage" => 75.0
             } = conn |> get(path <> measured.id) |> json_response(:ok) |> Map.fetch!("coverage")

      assert %{"measured" => false, "covered_lines" => nil, "coverage" => nil} =
               conn |> get(path <> unmeasured.id) |> json_response(:ok) |> Map.fetch!("coverage")
    end
  end
end
