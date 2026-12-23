defmodule TuistWeb.API.ShardsControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: false
  use Mimic

  import Ecto.Query
  import OpenApiSpex.TestAssertions, only: [assert_schema: 3]

  alias Tuist.IngestRepo
  alias Tuist.Repo
  alias Tuist.Shards
  alias Tuist.Shards.RecentShardPlan
  alias Tuist.Shards.ShardPlan
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistTestSupport.Fixtures.RunsFixtures
  alias TuistTestSupport.Fixtures.ShardsFixtures
  alias TuistTestSupport.Fixtures.TestSelectionFixtures
  alias TuistWeb.API.Spec
  alias TuistWeb.Authentication
  alias TuistWeb.Headers

  setup do
    user = AccountsFixtures.user_fixture(preload: [:account])
    project = ProjectsFixtures.project_fixture(preload: [:account], account_id: user.account.id)

    stub(Tuist.Storage, :multipart_start, fn _key, _account -> "upload-id-123" end)

    %{user: user, project: project}
  end

  describe "POST /api/projects/:account/:project/tests/shards" do
    for version <- [0, 1] do
      @tag reporting_version: version
      test "creates shard plan with reporting version #{version}", %{
        conn: conn,
        user: user,
        project: project,
        reporting_version: version
      } do
        stub(Tuist.FeatureFlags, :immutable_shard_reports_enabled?, fn _account -> version == 1 end)

        conn =
          conn
          |> Authentication.put_current_user(user)
          |> put_req_header("content-type", "application/json")
          |> post(
            ~p"/api/projects/#{project.account.name}/#{project.name}/tests/shards",
            %{
              reference: "github-123-1",
              modules: ["AppTests", "CoreTests"],
              shard_max: 2
            }
          )

        response = json_response(conn, :ok)
        assert response["reference"] == "github-123-1"
        assert response["shard_count"] == 2
        assert response["reporting_version"] == version
        assert {:ok, %{reporting_version: ^version}} = Shards.get_shard_plan(response["id"])
        assert response["upload_url"] =~ "/api/projects/#{project.account.name}/#{project.name}/tests/shards/upload/start"
        assert is_list(response["shards"])
      end
    end

    test "offers public shard storage only to Xcode CLIs that split uploads and download in parallel", %{
      conn: conn,
      user: user
    } do
      stub(Shards, :create_shard_plan, fn project, params, opts ->
        send(self(), {:public_storage, project.build_system, Keyword.fetch!(opts, :public_storage)})
        Mimic.call_original(Shards, :create_shard_plan, [project, params, opts])
      end)

      for {build_system, cli_version, expected} <- [
            {:xcode, nil, false},
            {:xcode, "4.219.0-canary.45", false},
            {:xcode, "4.219.0-rc.1", false},
            {:xcode, "4.219.0-rc.2", true},
            {:xcode, "4.219.0", true},
            {:xcode, "4.220.0", true},
            {:mix, nil, true}
          ] do
        project =
          ProjectsFixtures.project_fixture(preload: [:account], account_id: user.account.id, build_system: build_system)

        conn =
          conn
          |> Authentication.put_current_user(user)
          |> put_req_header("content-type", "application/json")

        conn = if cli_version, do: Headers.put_cli_version(conn, cli_version), else: conn

        conn
        |> post(~p"/api/projects/#{project.account.name}/#{project.name}/tests/shards", %{
          reference: "public-gate-#{build_system}-#{cli_version}",
          modules: ["AppTests"],
          shard_max: 1
        })
        |> json_response(:ok)

        assert_received {:public_storage, ^build_system, ^expected}
      end
    end

    test "plans the suites with selected tests of the impact run", %{conn: conn, user: user, project: project} do
      run =
        TestSelectionFixtures.run_fixture(
          project_id: project.id,
          requested_modules: ["AppTests", "CoreTests"],
          selected: [
            %{module_name: "AppTests", suite_name: "LoginTests", name: "testLogin", reason: "impacted"},
            %{module_name: "CoreTests", suite_name: "CoreSuite", name: "testCore", reason: "no_evidence"}
          ],
          skipped: [%{module_name: "AppTests", suite_name: "SignupTests", name: "testSignup"}]
        )

      response =
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> post(
          ~p"/api/projects/#{project.account.name}/#{project.name}/tests/shards",
          %{
            reference: "github-123-impact",
            modules: ["AppTests", "CoreTests"],
            shard_total: 2,
            test_impact_run_id: run.id
          }
        )
        |> json_response(:ok)

      assert response["reference"] == "github-123-impact"

      assert response["shards"] |> Enum.flat_map(& &1["test_targets"]) |> Enum.sort() == [
               "AppTests/LoginTests",
               "CoreTests/CoreSuite"
             ]

      assert {:ok, %{test_impact_run_id: test_impact_run_id}} = Shards.get_shard_plan(response["id"])
      assert test_impact_run_id == run.id

      # A suite shard names the run too: a Gradle shard has no test products
      # to restore it from, so its report reads it from here.
      shard = get_lagging_shard(conn, user, project, response["id"], 0, :reference, & &1, "github-123-impact")
      assert shard["test_impact_run_id"] == run.id
      refute Map.has_key?(shard, "test_impact_fallback_reason")
      refute Map.has_key?(shard, "coverage_scope")
    end

    test "answers a retryable 503 for an impact run it can't read, storing no plan", %{
      conn: conn,
      user: user,
      project: project
    } do
      conn =
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> post(
          ~p"/api/projects/#{project.account.name}/#{project.name}/tests/shards",
          %{reference: "github-123-impact", modules: ["AppTests"], test_impact_run_id: UUIDv7.generate()}
        )

      assert %{"message" => message} = json_response(conn, :service_unavailable)
      assert message =~ "can't be read yet"
      assert get_resp_header(conn, "retry-after") == ["2"]
      assert Repo.aggregate(from(r in RecentShardPlan, where: r.project_id == ^project.id), :count) == 0
    end

    test "plans as without a selection when the run fell back, keeping the run and its policy's answer", %{
      conn: conn,
      user: user,
      project: project
    } do
      # Shards never ask the server themselves: each learns from its read
      # that the run policy ran every test, and at which coverage scope.
      run =
        TestSelectionFixtures.run_fixture(
          project_id: project.id,
          outcome: "fallback",
          reason: "run_policy_all_tests",
          baseline_sha: nil,
          policy: %{"mode" => "all_record", "tests" => "all", "coverage" => "test"}
        )

      response =
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> post(
          ~p"/api/projects/#{project.account.name}/#{project.name}/tests/shards",
          %{reference: "github-123-impact", modules: ["AppTests"], granularity: "suite", test_impact_run_id: run.id}
        )
        |> json_response(:ok)

      assert {:ok, %{granularity: "suite", test_impact_run_id: test_impact_run_id}} =
               Shards.get_shard_plan(response["id"])

      assert test_impact_run_id == run.id

      shard = get_lagging_shard(conn, user, project, response["id"], 0, :reference, & &1, "github-123-impact")
      assert shard["test_impact_run_id"] == run.id
      assert {shard["test_impact_fallback_reason"], shard["coverage_scope"]} == {"run_policy_all_tests", "test"}
      refute Map.has_key?(shard, "skipped_tests")
    end

    test "creates suite-granularity shard plan when the client does not enumerate suites", %{
      conn: conn,
      user: user,
      project: project
    } do
      conn =
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> post(
          ~p"/api/projects/#{project.account.name}/#{project.name}/tests/shards",
          %{
            reference: "github-123-suite",
            modules: ["AppTests", "CoreTests"],
            granularity: "suite",
            shard_max: 2
          }
        )

      response = json_response(conn, :ok)
      assert response["reference"] == "github-123-suite"
      assert is_integer(response["shard_count"])
      assert is_list(response["shards"])
    end

    test "excludes the suites the client reports as skipped", %{conn: conn, user: user, project: project} do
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

      conn =
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> post(
          ~p"/api/projects/#{project.account.name}/#{project.name}/tests/shards",
          %{
            reference: "github-123-skipped",
            modules: ["AppUITests"],
            skipped_test_suites: ["AppUITests/OnboardingFlowTests"],
            granularity: "suite",
            shard_total: 2
          }
        )

      response = json_response(conn, :ok)
      planned = Enum.flat_map(response["shards"], & &1["test_targets"])

      assert planned == ["AppUITests/CheckoutFlowTests"]
    end

    test "returns upload start URL", %{conn: conn, user: user, project: project} do
      conn =
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> post(
          ~p"/api/projects/#{project.account.name}/#{project.name}/tests/shards",
          %{
            reference: "github-123-upload",
            modules: ["AppTests", "CoreTests"],
            shard_max: 2
          }
        )

      response = json_response(conn, :ok)
      assert response["reference"] == "github-123-upload"
      assert response["upload_url"] =~ "/api/projects/#{project.account.name}/#{project.name}/tests/shards/upload/start"
    end

    test "returns forbidden when user doesn't have access", %{conn: conn} do
      other_user = AccountsFixtures.user_fixture(preload: [:account])
      other_project = ProjectsFixtures.project_fixture(preload: [:account], account_id: other_user.account.id)

      conn =
        conn
        |> Authentication.put_current_user(AccountsFixtures.user_fixture(preload: [:account]))
        |> put_req_header("content-type", "application/json")
        |> post(
          ~p"/api/projects/#{other_project.account.name}/#{other_project.name}/tests/shards",
          %{
            reference: "session-1",
            modules: ["AppTests"]
          }
        )

      assert response(conn, :forbidden)
    end

    test "returns unauthorized when not authenticated", %{conn: conn, project: project} do
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(
          ~p"/api/projects/#{project.account.name}/#{project.name}/tests/shards",
          %{
            reference: "session-1",
            modules: ["AppTests"]
          }
        )

      assert response(conn, :unauthorized)
    end

    test "returns bad request when reference is missing", %{conn: conn, user: user, project: project} do
      conn =
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> post(
          ~p"/api/projects/#{project.account.name}/#{project.name}/tests/shards",
          %{
            modules: ["AppTests"]
          }
        )

      assert response(conn, 400)
    end

    test "creates plan with empty modules list", %{conn: conn, user: user, project: project} do
      plan_id = Ecto.UUID.generate()

      stub(Shards, :create_shard_plan, fn _project, _params, _opts ->
        %{
          plan: %{id: plan_id, reference: "empty-modules-ref", reporting_version: 0},
          shard_count: 1,
          shard_assignments: [%{"index" => 0, "test_targets" => [], "estimated_duration_ms" => 0}]
        }
      end)

      conn =
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> post(
          ~p"/api/projects/#{project.account.name}/#{project.name}/tests/shards",
          %{
            reference: "empty-modules-ref",
            modules: []
          }
        )

      response = json_response(conn, :ok)
      assert response["reference"] == "empty-modules-ref"
      assert is_integer(response["shard_count"])
    end

    test "forwards the git_branch parameter", %{conn: conn, user: user, project: project} do
      plan_id = Ecto.UUID.generate()

      expect(Shards, :create_shard_plan, fn _project, params, _opts ->
        assert params.git_branch == "feature/current"

        %{
          plan: %{id: plan_id, reference: "git-branch-ref", reporting_version: 0},
          shard_count: 1,
          shard_assignments: [%{"index" => 0, "test_targets" => [], "estimated_duration_ms" => 0}]
        }
      end)

      conn =
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> post(
          ~p"/api/projects/#{project.account.name}/#{project.name}/tests/shards",
          %{
            reference: "git-branch-ref",
            modules: ["AppTests"],
            git_branch: "feature/current"
          }
        )

      assert json_response(conn, :ok)
    end

    test "forwards the concurrent_modules parameter", %{conn: conn, user: user, project: project} do
      plan_id = Ecto.UUID.generate()

      expect(Shards, :create_shard_plan, fn _project, params, _opts ->
        assert params.concurrent_modules == ["AppTests"]

        %{
          plan: %{id: plan_id, reference: "concurrent-modules-ref", reporting_version: 0},
          shard_count: 1,
          shard_assignments: [%{"index" => 0, "test_targets" => [], "estimated_duration_ms" => 0}]
        }
      end)

      conn =
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> post(
          ~p"/api/projects/#{project.account.name}/#{project.name}/tests/shards",
          %{reference: "concurrent-modules-ref", modules: ["AppTests", "CoreTests"], concurrent_modules: ["AppTests"]}
        )

      assert json_response(conn, :ok)
    end

    test "accepts and stores build_run_id parameter", %{conn: conn, user: user, project: project} do
      build_run_id = Ecto.UUID.generate()

      conn =
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> post(
          ~p"/api/projects/#{project.account.name}/#{project.name}/tests/shards",
          %{
            reference: "build-id-ref",
            modules: ["AppTests"],
            build_run_id: build_run_id
          }
        )

      response = json_response(conn, :ok)
      {:ok, plan} = Shards.get_shard_plan(response["id"])
      assert plan.build_run_id == build_run_id
    end

    test "accepts and stores gradle_build_id parameter", %{conn: conn, user: user, project: project} do
      gradle_build_id = Ecto.UUID.generate()

      conn =
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> post(
          ~p"/api/projects/#{project.account.name}/#{project.name}/tests/shards",
          %{
            reference: "gradle-id-ref",
            modules: ["AppTests"],
            gradle_build_id: gradle_build_id
          }
        )

      response = json_response(conn, :ok)
      {:ok, plan} = Shards.get_shard_plan(response["id"])
      assert plan.gradle_build_id == gradle_build_id
    end

    test "response includes id field", %{conn: conn, user: user, project: project} do
      plan_id = Ecto.UUID.generate()

      stub(Shards, :create_shard_plan, fn _project, _params, _opts ->
        %{
          plan: %{id: plan_id, reference: "id-check-ref", reporting_version: 0},
          shard_count: 2,
          shard_assignments: [
            %{"index" => 0, "test_targets" => ["AppTests"], "estimated_duration_ms" => 1000},
            %{"index" => 1, "test_targets" => [], "estimated_duration_ms" => 0}
          ]
        }
      end)

      conn =
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> post(
          ~p"/api/projects/#{project.account.name}/#{project.name}/tests/shards",
          %{
            reference: "id-check-ref",
            modules: ["AppTests"]
          }
        )

      response = json_response(conn, :ok)
      assert is_binary(response["id"])
      assert {:ok, _} = Ecto.UUID.cast(response["id"])
    end
  end

  describe "POST /api/projects/:account/:project/tests/shards/upload/start" do
    test "starts upload for a shard plan id", %{conn: conn, user: user, project: project} do
      plan_id = Ecto.UUID.generate()

      stub(Shards, :start_upload_for_plan_id, fn _project, _account, ^plan_id, _artifact, _opts ->
        {:ok, "upload-id-123"}
      end)

      conn =
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> post(
          ~p"/api/projects/#{project.account.name}/#{project.name}/tests/shards/upload/start",
          %{shard_plan_id: plan_id}
        )

      response = json_response(conn, :ok)
      assert response["data"]["upload_id"] == "upload-id-123"
    end

    test "keeps reference-based upload start for older clients", %{conn: conn, user: user, project: project} do
      stub(Shards, :start_upload, fn _project, _account, "session-1", _artifact, _opts ->
        {:ok, "upload-id-123"}
      end)

      conn =
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> post(
          ~p"/api/projects/#{project.account.name}/#{project.name}/tests/shards/upload/start",
          %{reference: "session-1"}
        )

      response = json_response(conn, :ok)
      assert response["data"]["upload_id"] == "upload-id-123"
    end

    test "returns bad request when shard plan identifier is missing", %{conn: conn, user: user, project: project} do
      conn =
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> post(
          ~p"/api/projects/#{project.account.name}/#{project.name}/tests/shards/upload/start",
          %{}
        )

      response = json_response(conn, :bad_request)
      assert response["message"] =~ "shard_plan_id or reference"
    end
  end

  describe "GET /api/projects/:account/:project/tests/shards/:reference/:shard_index" do
    test "rejects a malformed shard plan id", %{conn: conn, user: user, project: project} do
      conn =
        conn
        |> Authentication.put_current_user(user)
        |> get(
          ~p"/api/projects/#{project.account.name}/#{project.name}/tests/shards/reused-reference/0?shard_plan_id=not-a-uuid"
        )

      assert response(conn, 400)
    end

    test "uses the exact shard plan id when provided", %{conn: conn, user: user, project: project} do
      plan_id = Ecto.UUID.generate()

      stub(Shards, :get_shard_for_plan_id, fn _project, _account, ^plan_id, 0, opts ->
        refute Keyword.fetch!(opts, :suite_catch_all?)

        {:ok,
         %{
           shard_plan_id: plan_id,
           modules: ["AppTests"],
           suites: %{},
           skip: [],
           download_url: "https://download.example.com",
           download_urls: ["https://download.example.com"]
         }}
      end)

      conn =
        conn
        |> Authentication.put_current_user(user)
        |> get(
          ~p"/api/projects/#{project.account.name}/#{project.name}/tests/shards/reused-reference/0?shard_plan_id=#{plan_id}"
        )

      response = json_response(conn, :ok)
      assert response["shard_plan_id"] == plan_id
      assert response["modules"] == ["AppTests"]
    end

    test "returns shard for valid params", %{conn: conn, user: user, project: project} do
      stub(Shards, :get_shard, fn _project, _account, _reference, _shard_index, opts ->
        refute Keyword.fetch!(opts, :suite_catch_all?)

        {:ok,
         %{
           shard_plan_id: Ecto.UUID.generate(),
           modules: ["AppTests"],
           suites: %{},
           skip: [],
           download_url: "https://download.example.com",
           download_urls: ["https://download.example.com"]
         }}
      end)

      conn =
        conn
        |> Authentication.put_current_user(user)
        |> get(~p"/api/projects/#{project.account.name}/#{project.name}/tests/shards/session-1/0")

      response = json_response(conn, :ok)
      assert response["modules"] == ["AppTests"]
      assert response["suites"] == %{}
      assert response["skip"] == []
      assert response["download_url"] == "https://download.example.com"
      refute Map.has_key?(response, "skipped_tests")
    end

    test "returns the tests coverage-based test selection skipped in the shard", %{
      conn: conn,
      user: user,
      project: project
    } do
      skipped_tests = [
        %{module: "AppTests", suite: "LoginTests", name: "testLogout"},
        %{module: "CoreTests"}
      ]

      stub(Shards, :get_shard, fn _project, _account, _reference, _shard_index, _opts ->
        {:ok,
         %{
           shard_plan_id: Ecto.UUID.generate(),
           modules: [],
           suites: %{"AppTests" => ["LoginTests"]},
           skip: [],
           skipped_tests: skipped_tests,
           download_url: "https://download.example.com",
           download_urls: ["https://download.example.com"]
         }}
      end)

      response =
        conn
        |> Authentication.put_current_user(user)
        |> get(~p"/api/projects/#{project.account.name}/#{project.name}/tests/shards/session-1/0")
        |> json_response(:ok)

      assert response["skipped_tests"] == [
               %{"module" => "AppTests", "suite" => "LoginTests", "name" => "testLogout"},
               %{"module" => "CoreTests"}
             ]

      assert_schema(response, "Shard", Spec.spec())
    end

    test "does not pass suite catch-all support for older CLI versions", %{conn: conn, user: user, project: project} do
      stub(Shards, :get_shard, fn _project, _account, _reference, _shard_index, opts ->
        refute Keyword.fetch!(opts, :suite_catch_all?)

        {:ok,
         %{
           shard_plan_id: Ecto.UUID.generate(),
           modules: ["AppTests"],
           suites: %{},
           skip: [],
           download_url: "https://download.example.com",
           download_urls: ["https://download.example.com"]
         }}
      end)

      conn =
        conn
        |> Authentication.put_current_user(user)
        |> Headers.put_cli_version("4.202.0-canary.20")
        |> get(~p"/api/projects/#{project.account.name}/#{project.name}/tests/shards/session-1/1")

      response = json_response(conn, :ok)
      assert response["modules"] == ["AppTests"]
      assert response["skip"] == []
    end

    test "passes suite catch-all support for supported CLI versions", %{conn: conn, user: user, project: project} do
      stub(Shards, :get_shard, fn _project, _account, _reference, _shard_index, opts ->
        assert Keyword.fetch!(opts, :suite_catch_all?)

        {:ok,
         %{
           shard_plan_id: Ecto.UUID.generate(),
           modules: [],
           suites: %{},
           skip: ["AppTests/LoginTests"],
           download_url: "https://download.example.com",
           download_urls: ["https://download.example.com"]
         }}
      end)

      conn =
        conn
        |> Authentication.put_current_user(user)
        |> Headers.put_cli_version("4.202.0-canary.21")
        |> get(~p"/api/projects/#{project.account.name}/#{project.name}/tests/shards/session-1/1")

      response = json_response(conn, :ok)
      assert response["modules"] == []
      assert response["suites"] == %{}
      assert response["skip"] == ["AppTests/LoginTests"]
    end

    test "passes suite catch-all support for supported Gradle plugin versions", %{
      conn: conn,
      user: user,
      project: project
    } do
      stub(Shards, :get_shard, fn _project, _account, _reference, _shard_index, opts ->
        assert Keyword.fetch!(opts, :suite_catch_all?)

        {:ok,
         %{
           shard_plan_id: Ecto.UUID.generate(),
           modules: [],
           suites: %{},
           skip: [":app/com.example.LoginTest"],
           download_url: "",
           download_urls: []
         }}
      end)

      conn =
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header(Headers.gradle_plugin_version_header(), "0.17.0")
        |> get(~p"/api/projects/#{project.account.name}/#{project.name}/tests/shards/session-1/1")

      response = json_response(conn, :ok)
      assert response["modules"] == []
      assert response["skip"] == [":app/com.example.LoginTest"]
    end

    test "does not pass suite catch-all support for older Gradle plugin versions", %{
      conn: conn,
      user: user,
      project: project
    } do
      stub(Shards, :get_shard, fn _project, _account, _reference, _shard_index, opts ->
        refute Keyword.fetch!(opts, :suite_catch_all?)

        {:ok,
         %{
           shard_plan_id: Ecto.UUID.generate(),
           modules: [":app"],
           suites: %{":app" => ["com.example.LoginTest"]},
           skip: [],
           download_url: "",
           download_urls: []
         }}
      end)

      conn =
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header(Headers.gradle_plugin_version_header(), "0.16.2")
        |> get(~p"/api/projects/#{project.account.name}/#{project.name}/tests/shards/session-1/1")

      assert json_response(conn, :ok)["modules"] == [":app"]
    end

    test "returns not found for nonexistent plan", %{conn: conn, user: user, project: project} do
      stub(Shards, :get_shard, fn _project, _account, _reference, _shard_index, _opts ->
        {:error, :not_found}
      end)

      conn =
        conn
        |> Authentication.put_current_user(user)
        |> get(~p"/api/projects/#{project.account.name}/#{project.name}/tests/shards/nonexistent/0")

      response = json_response(conn, :not_found)
      assert response["message"] =~ "not found"
    end

    test "returns not found for out-of-range shard index", %{conn: conn, user: user, project: project} do
      stub(Shards, :get_shard, fn _project, _account, _reference, _shard_index, _opts ->
        {:error, :invalid_shard_index}
      end)

      conn =
        conn
        |> Authentication.put_current_user(user)
        |> get(~p"/api/projects/#{project.account.name}/#{project.name}/tests/shards/session-1/99")

      response = json_response(conn, :not_found)
      assert response["message"] =~ "out of range"
    end
  end

  describe "POST /api/projects/:account/:project/tests/shards/upload/generate-url" do
    test "returns signed upload URL", %{conn: conn, user: user, project: project} do
      stub(Shards, :generate_upload_url, fn _project, _account, _reference, _upload_id, _part, _artifact, _opts ->
        {:ok, "https://upload.example.com/part"}
      end)

      conn =
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> post(
          ~p"/api/projects/#{project.account.name}/#{project.name}/tests/shards/upload/generate-url",
          %{reference: "session-1", upload_id: "upload-id", part_number: 1}
        )

      response = json_response(conn, :ok)
      assert response["data"]["url"] == "https://upload.example.com/part"
    end

    test "returns signed upload URL for a shard plan id", %{conn: conn, user: user, project: project} do
      plan_id = Ecto.UUID.generate()

      stub(Shards, :generate_upload_url_for_plan, fn _project, _account, ^plan_id, _upload_id, _part, _artifact, _ ->
        {:ok, "https://upload.example.com/part"}
      end)

      conn =
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> post(
          ~p"/api/projects/#{project.account.name}/#{project.name}/tests/shards/upload/generate-url",
          %{shard_plan_id: plan_id, upload_id: "upload-id", part_number: 1}
        )

      response = json_response(conn, :ok)
      assert response["data"]["url"] == "https://upload.example.com/part"
    end

    test "returns bad request when shard plan identifier is missing", %{conn: conn, user: user, project: project} do
      conn =
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> post(
          ~p"/api/projects/#{project.account.name}/#{project.name}/tests/shards/upload/generate-url",
          %{upload_id: "upload-id", part_number: 1}
        )

      response = json_response(conn, :bad_request)
      assert response["message"] =~ "shard_plan_id or reference"
    end
  end

  describe "POST /api/projects/:account/:project/tests/shards/upload/complete" do
    test "completes upload successfully", %{conn: conn, user: user, project: project} do
      stub(Shards, :complete_upload, fn _project, _account, _reference, _upload_id, _parts, _artifact, _opts ->
        :ok
      end)

      conn =
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> post(
          ~p"/api/projects/#{project.account.name}/#{project.name}/tests/shards/upload/complete",
          %{reference: "session-1", upload_id: "upload-id", parts: [%{part_number: 1, etag: "etag1"}]}
        )

      response = json_response(conn, :ok)
      assert response["status"] == "success"
    end

    test "completes upload successfully for a shard plan id", %{conn: conn, user: user, project: project} do
      plan_id = Ecto.UUID.generate()

      stub(Shards, :complete_upload_for_plan, fn _project, _account, ^plan_id, _upload_id, _parts, _artifact, _opts ->
        :ok
      end)

      conn =
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> post(
          ~p"/api/projects/#{project.account.name}/#{project.name}/tests/shards/upload/complete",
          %{shard_plan_id: plan_id, upload_id: "upload-id", parts: [%{part_number: 1, etag: "etag1"}]}
        )

      response = json_response(conn, :ok)
      assert response["status"] == "success"
    end

    test "returns bad request when shard plan identifier is missing", %{conn: conn, user: user, project: project} do
      conn =
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> post(
          ~p"/api/projects/#{project.account.name}/#{project.name}/tests/shards/upload/complete",
          %{upload_id: "upload-id", parts: [%{part_number: 1, etag: "etag1"}]}
        )

      response = json_response(conn, :bad_request)
      assert response["message"] =~ "shard_plan_id or reference"
    end
  end

  describe "Mix modules named by file path" do
    test "are planned and read with the plan's bundle", %{conn: conn, user: user} do
      project = ProjectsFixtures.project_fixture(preload: [:account], account_id: user.account.id, build_system: :mix)
      module_name = "test/app_web/live/page_live_test.exs"
      base_path = "/api/projects/#{project.account.name}/#{project.name}/tests/shards"

      stub(Tuist.Storage, :object_exists?, fn _key, _account -> false end)
      stub(Tuist.Storage, :generate_download_url, fn key, _account -> key end)

      conn = conn |> Authentication.put_current_user(user) |> put_req_header("content-type", "application/json")

      plan =
        conn
        |> post(base_path, %{reference: "mix-path", modules: [module_name], shard_total: 1})
        |> json_response(:ok)

      shard = conn |> get("#{base_path}/mix-path/0") |> json_response(:ok)

      assert shard["modules"] == [module_name]
      assert shard["download_urls"] == ["#{project.account.id}/#{project.id}/shards/#{plan["id"]}/bundle.zip"]
    end
  end

  describe "module artifact names in uploads" do
    setup %{conn: conn, user: user, project: project} do
      reference = "artifact-names"
      plan_id = Ecto.UUID.generate()
      ShardsFixtures.shard_plan_fixture(id: plan_id, project_id: project.id, reference: reference)
      test_pid = self()

      stub(Tuist.Storage, :multipart_start, fn key, _account ->
        send(test_pid, {:key, key})
        {:ok, "upload-id"}
      end)

      stub(Tuist.Storage, :multipart_generate_url, fn key, _upload_id, _part_number, _account ->
        send(test_pid, {:key, key})
        "https://upload.example.com/part"
      end)

      stub(Tuist.Storage, :multipart_complete_upload, fn key, _upload_id, _parts, _account ->
        send(test_pid, {:key, key})
        :ok
      end)

      upload = fn action, identifier, artifact ->
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> post(
          "/api/projects/#{project.account.name}/#{project.name}/tests/shards/upload/#{action}",
          Map.merge(identifier, %{
            artifact: artifact,
            upload_id: "upload-id",
            part_number: 1,
            parts: [%{part_number: 1, etag: "etag1"}]
          })
        )
      end

      %{upload: upload, plan_id: plan_id, identifiers: [%{shard_plan_id: plan_id}, %{reference: reference}]}
    end

    for action <- ["start", "generate-url", "complete"] do
      test "#{action} refuses names that are not a single key segment", %{upload: upload, identifiers: identifiers} do
        for identifier <- identifiers,
            name <- ["../../../../2/2/shards/victim/shared", "Nested/AppTests", "..\\AppTests", "..", ""] do
          conn = upload.(unquote(action), identifier, "module:" <> name)
          assert json_response(conn, :bad_request)["message"] =~ "single path segment"
        end

        refute_received {:key, _key}
      end

      test "#{action} accepts names with spaces, dots and non-ASCII characters", %{
        upload: upload,
        identifiers: identifiers,
        plan_id: plan_id,
        project: project
      } do
        for identifier <- identifiers, name <- ["AppTests", "App..Core Tests-1.0", "PrüfungTests"] do
          assert json_response(upload.(unquote(action), identifier, "module:" <> name), :ok)
          key = "#{project.account.id}/#{project.id}/shards/#{plan_id}/modules/#{name}.aar"
          assert_received {:key, ^key}
        end
      end
    end
  end

  # The build job uploads its artifacts within a second of creating the plan, and in production
  # those requests can read from a ClickHouse replica that has not fetched the plan yet. Deleting
  # the plan's rows reproduces that replica for every read path, not just the ones a stub covers.
  describe "uploads from the build job that created the plan" do
    for build_system <- [:xcode, :gradle, :bazel, :once, :mix, :cargo], identifier <- [:shard_plan_id, :reference] do
      @tag build_system: build_system, identifier: identifier
      test "succeed for a #{build_system} project by #{identifier} when no replica returns the plan yet", %{
        conn: conn,
        user: user,
        build_system: build_system,
        identifier: identifier
      } do
        project =
          ProjectsFixtures.project_fixture(preload: [:account], account_id: user.account.id, build_system: build_system)

        api = "/api/projects/#{project.account.name}/#{project.name}/tests/shards"

        post_json = fn path, body ->
          conn
          |> Authentication.put_current_user(user)
          |> put_req_header("content-type", "application/json")
          |> post(path, body)
        end

        plan_id = create_lagging_plan(conn, user, project, %{modules: ["AppTests", "CoreTests"], shard_total: 2})

        plan = if identifier == :reference, do: %{reference: "github-456-1"}, else: %{shard_plan_id: plan_id}
        key = "#{project.account.id}/#{project.id}/shards/#{plan_id}/shared.aar"

        stub(Tuist.Storage, :multipart_start, fn ^key, _actor -> {:ok, "upload-id"} end)
        stub(Tuist.Storage, :multipart_generate_url, fn ^key, "upload-id", 1, _actor -> "https://storage/part-1" end)
        stub(Tuist.Storage, :multipart_complete_upload, fn ^key, "upload-id", [{1, "etag1"}], _actor -> :ok end)

        assert %{"data" => %{"upload_id" => "upload-id"}} =
                 "#{api}/upload/start"
                 |> post_json.(Map.put(plan, :artifact, "shared"))
                 |> json_response(:ok)

        assert %{"data" => %{"url" => "https://storage/part-1"}} =
                 "#{api}/upload/generate-url"
                 |> post_json.(Map.merge(plan, %{upload_id: "upload-id", part_number: 1, artifact: "shared"}))
                 |> json_response(:ok)

        assert %{"status" => "success"} =
                 "#{api}/upload/complete"
                 |> post_json.(
                   Map.merge(plan, %{
                     upload_id: "upload-id",
                     parts: [%{part_number: 1, etag: "etag1"}],
                     artifact: "shared"
                   })
                 )
                 |> json_response(:ok)
      end
    end
  end

  # Shards start as soon as the build job finishes uploading and report right after they run,
  # often before a lagging ClickHouse replica has the plan (production replicas have fallen
  # minutes behind). Deleting the plan's rows reproduces such a replica for every read path.
  describe "shards started right after the plan was created" do
    # Only Xcode projects resolve shard artifacts differently.
    for build_system <- [:xcode, :gradle], identifier <- [:shard_plan_id, :reference] do
      @tag build_system: build_system, identifier: identifier
      test "download a #{build_system} module plan by #{identifier} when no replica returns the plan yet", %{
        conn: conn,
        user: user,
        build_system: build_system,
        identifier: identifier
      } do
        project =
          ProjectsFixtures.project_fixture(preload: [:account], account_id: user.account.id, build_system: build_system)

        plan_id = create_lagging_plan(conn, user, project, %{modules: ["AppTests", "CoreTests"], shard_total: 2})

        shards = for index <- 0..1, do: get_lagging_shard(conn, user, project, plan_id, index, identifier)

        assert Enum.all?(shards, &(&1["shard_plan_id"] == plan_id))
        assert shards |> Enum.flat_map(& &1["modules"]) |> Enum.sort() == ["AppTests", "CoreTests"]
      end
    end

    for identifier <- [:shard_plan_id, :reference] do
      @tag identifier: identifier
      test "download a suite plan by #{identifier}, catch-all shard included, when no replica returns the plan yet",
           %{conn: conn, user: user, project: project, identifier: identifier} do
        plan_id =
          create_lagging_plan(conn, user, project, %{
            granularity: "suite",
            modules: ["AppTests"],
            test_suites: ["AppTests/LoginTests", "AppTests/HomeTests", "AppTests/SettingsTests"],
            shard_total: 3
          })

        [first, second] = for index <- 0..1, do: get_lagging_shard(conn, user, project, plan_id, index, identifier)

        catch_all =
          get_lagging_shard(conn, user, project, plan_id, 2, identifier, &Headers.put_cli_version(&1, "4.202.0"))

        assert [first, second, catch_all] |> Enum.map(& &1["shard_plan_id"]) |> Enum.uniq() == [plan_id]
        assert catch_all["modules"] == []

        assert [first, second] |> Enum.flat_map(fn shard -> shard["suites"]["AppTests"] end) |> Enum.sort() ==
                 catch_all["skip"] |> Enum.map(&String.replace_prefix(&1, "AppTests/", "")) |> Enum.sort()
      end
    end

    test "download the newest plan when a rerun reuses the reference", %{conn: conn, user: user, project: project} do
      _first = create_lagging_plan(conn, user, project, %{modules: ["OldTests"], shard_total: 1})
      second = create_lagging_plan(conn, user, project, %{modules: ["NewTests"], shard_total: 1})

      shard = get_lagging_shard(conn, user, project, second, 0, :reference)

      assert shard["shard_plan_id"] == second
      assert shard["modules"] == ["NewTests"]
    end

    test "fall back to ClickHouse for a recent plan written before the copy carried assignments", %{
      conn: conn,
      user: user,
      project: project
    } do
      plan_id = create_plan(conn, user, project, %{modules: ["AppTests"], shard_total: 1})

      without_plan_fields(plan_id)

      stub(Tuist.Storage, :object_exists?, fn _key, _actor -> true end)
      stub(Tuist.Storage, :generate_download_url, fn key, _actor -> "https://storage/#{key}" end)

      for identifier <- [:shard_plan_id, :reference] do
        assert %{"shard_plan_id" => ^plan_id, "modules" => ["AppTests"]} =
                 get_lagging_shard(conn, user, project, plan_id, 0, identifier)
      end

      assert {:ok, %{id: ^plan_id, shard_count: 1}} = Shards.get_shard_plan(plan_id)
    end

    # During a rolling deploy the newest copy can come from a pod that did not store assignments
    # yet. A lagging replica still returns the previous plan for the reference, whose artifacts
    # belong to another build, so that plan must not be served.
    test "never serve the previous plan when the newest copy has no assignments", %{
      conn: conn,
      user: user,
      project: project
    } do
      _previous = create_plan(conn, user, project, %{modules: ["OldTests"], shard_total: 1})
      plan_id = create_lagging_plan(conn, user, project, %{modules: ["NewTests"], shard_total: 1})
      without_plan_fields(plan_id)

      assert conn
             |> Authentication.put_current_user(user)
             |> get("/api/projects/#{project.account.name}/#{project.name}/tests/shards/github-456-1/0")
             |> json_response(:not_found)
    end

    test "report a shard when no replica returns the plan yet", %{conn: conn, user: user, project: project} do
      stub(Tuist.Tasks, :run_async, fn _ -> :ok end)

      plan_id = create_lagging_plan(conn, user, project, %{modules: ["AppTests"], shard_total: 1})

      response =
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> post("/api/projects/#{project.account.name}/#{project.name}/tests", %{
          id: UUIDv7.generate(),
          duration: 100,
          is_ci: true,
          status: "success",
          test_modules: [],
          shard_plan_id: plan_id,
          shard_index: 0
        })

      assert %{"id" => _} = json_response(response, :ok)
    end

    test "refuse a report against another project's plan", %{conn: conn, user: user, project: project} do
      other = ProjectsFixtures.project_fixture(preload: [:account], account_id: user.account.id)
      plan_id = create_lagging_plan(conn, user, other, %{modules: ["AppTests"], shard_total: 1})

      response =
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> post("/api/projects/#{project.account.name}/#{project.name}/tests", %{
          id: UUIDv7.generate(),
          duration: 100,
          is_ci: true,
          status: "success",
          test_modules: [],
          shard_plan_id: plan_id,
          shard_index: 0
        })

      assert json_response(response, :bad_request)

      assert conn
             |> Authentication.put_current_user(user)
             |> get("/api/projects/#{project.account.name}/#{project.name}/tests/shards/x/0?shard_plan_id=#{plan_id}")
             |> json_response(:not_found)
    end
  end

  defp create_plan(conn, user, project, params) do
    conn
    |> Authentication.put_current_user(user)
    |> put_req_header("content-type", "application/json")
    |> post(
      "/api/projects/#{project.account.name}/#{project.name}/tests/shards",
      Map.put(params, :reference, "github-456-1")
    )
    |> json_response(:ok)
    |> Map.fetch!("id")
  end

  defp create_lagging_plan(conn, user, project, params) do
    plan_id = create_plan(conn, user, project, params)

    for table <- ["shard_plans", "shard_plan_modules", "shard_plan_test_suites"] do
      column = if table == "shard_plans", do: "id", else: "shard_plan_id"

      IngestRepo.query!(
        "ALTER TABLE #{table} DELETE WHERE #{column} = {$0:UUID} SETTINGS mutations_sync = 1",
        [plan_id]
      )
    end

    refute IngestRepo.one(from(s in ShardPlan, where: s.id == ^plan_id))
    plan_id
  end

  defp without_plan_fields(plan_id) do
    Repo.update_all(from(r in RecentShardPlan, where: r.plan_id == ^plan_id),
      set: [assignments: nil, shard_count: nil, granularity: nil, reporting_version: nil]
    )
  end

  defp get_lagging_shard(
         conn,
         user,
         project,
         plan_id,
         index,
         identifier,
         put_headers \\ & &1,
         reference \\ "github-456-1"
       ) do
    stub(Tuist.Storage, :object_exists?, fn _key, _actor -> true end)
    stub(Tuist.Storage, :generate_download_url, fn key, _actor -> "https://storage/#{key}" end)

    query = if identifier == :shard_plan_id, do: "?shard_plan_id=#{plan_id}", else: ""

    conn
    |> Authentication.put_current_user(user)
    |> put_headers.()
    |> get("/api/projects/#{project.account.name}/#{project.name}/tests/shards/#{reference}/#{index}#{query}")
    |> json_response(:ok)
  end
end
