defmodule TuistWeb.API.BuildsControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: false
  use Mimic

  import Ecto.Query

  alias Tuist.Builds
  alias Tuist.Builds.Build
  alias Tuist.Builds.BuildTarget
  alias Tuist.Builds.Workers.ProcessBuildWorker
  alias Tuist.ClickHouseRepo
  alias Tuist.Processor.BuildProcessor
  alias Tuist.Storage
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistTestSupport.Fixtures.RunsFixtures
  alias TuistWeb.Authentication

  describe "GET /api/projects/:account_handle/:project_handle/xcode/builds" do
    setup %{conn: conn} do
      user = AccountsFixtures.user_fixture(preload: [:account])
      project = ProjectsFixtures.project_fixture(account_id: user.account.id)

      conn = Authentication.put_current_user(conn, user)

      %{conn: conn, user: user, project: project}
    end

    test "returns an empty list when there are no builds", %{conn: conn, user: user, project: project} do
      stub(Builds, :list_build_runs, fn _attrs, _opts ->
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

      conn = get(conn, "/api/projects/#{user.account.name}/#{project.name}/xcode/builds")

      assert %{
               "builds" => [],
               "pagination_metadata" => %{
                 "has_next_page" => false,
                 "has_previous_page" => false,
                 "current_page" => 1,
                 "page_size" => 20,
                 "total_count" => 0,
                 "total_pages" => 0
               }
             } = json_response(conn, 200)
    end

    test "returns builds for the project", %{conn: conn, user: user, project: project} do
      {:ok, build} =
        RunsFixtures.build_fixture(
          project_id: project.id,
          user_id: user.account.id,
          status: "success",
          duration: 5000,
          scheme: "MyApp",
          configuration: "Debug",
          inserted_at: ~N[2026-10-14 09:30:15.123456]
        )

      stub(Builds, :list_build_runs, fn _attrs, _opts ->
        {[build],
         %{
           has_next_page?: false,
           has_previous_page?: false,
           current_page: 1,
           page_size: 20,
           total_count: 1,
           total_pages: 1
         }}
      end)

      conn = get(conn, "/api/projects/#{user.account.name}/#{project.name}/xcode/builds")

      response = json_response(conn, 200)
      assert length(response["builds"]) == 1

      first_build = hd(response["builds"])
      assert first_build["id"] == build.id
      assert first_build["status"] == "success"
      assert first_build["duration"] == 5000
      assert first_build["scheme"] == "MyApp"
      assert first_build["configuration"] == "Debug"
      assert first_build["cacheable_tasks_count"] == build.cacheable_tasks_count
      assert first_build["cacheable_task_local_hits_count"] == build.cacheable_task_local_hits_count
      assert first_build["cacheable_task_remote_hits_count"] == build.cacheable_task_remote_hits_count
      assert first_build["inserted_at"] == "2026-10-14T09:30:15Z"
    end

    test "filters builds by status", %{conn: conn, user: user, project: project} do
      {:ok, failure_build} =
        RunsFixtures.build_fixture(
          project_id: project.id,
          user_id: user.account.id,
          status: "failure",
          duration: 3000
        )

      expect(Builds, :list_build_runs, fn attrs, _opts ->
        assert %{field: :status, op: :==, value: "failure"} in attrs.filters

        {[failure_build],
         %{
           has_next_page?: false,
           has_previous_page?: false,
           current_page: 1,
           page_size: 20,
           total_count: 1,
           total_pages: 1
         }}
      end)

      conn = get(conn, "/api/projects/#{user.account.name}/#{project.name}/xcode/builds?status=failure")

      response = json_response(conn, 200)
      assert length(response["builds"]) == 1
      assert hd(response["builds"])["status"] == "failure"
    end

    test "supports pagination", %{conn: conn, user: user, project: project} do
      {:ok, build} =
        RunsFixtures.build_fixture(
          project_id: project.id,
          user_id: user.account.id
        )

      expect(Builds, :list_build_runs, fn attrs, _opts ->
        assert attrs.page == 2
        assert attrs.page_size == 10

        {[build],
         %{
           has_next_page?: false,
           has_previous_page?: true,
           current_page: 2,
           page_size: 10,
           total_count: 11,
           total_pages: 2
         }}
      end)

      conn = get(conn, "/api/projects/#{user.account.name}/#{project.name}/xcode/builds?page=2&page_size=10")

      response = json_response(conn, 200)
      assert length(response["builds"]) == 1
      assert response["pagination_metadata"]["current_page"] == 2
      assert response["pagination_metadata"]["page_size"] == 10
      assert response["pagination_metadata"]["total_count"] == 11
      assert response["pagination_metadata"]["total_pages"] == 2
    end

    test "returns 403 when user is not authorized", %{conn: conn, project: project} do
      other_user = AccountsFixtures.user_fixture(preload: [:account])
      conn = Authentication.put_current_user(conn, other_user)

      conn = get(conn, "/api/projects/#{project.account.name}/#{project.name}/xcode/builds")

      assert json_response(conn, :forbidden)
    end

    test "returns custom_metadata in response", %{conn: conn, user: user, project: project} do
      {:ok, build} =
        RunsFixtures.build_fixture(
          project_id: project.id,
          user_id: user.account.id,
          custom_tags: ["nightly", "release"],
          custom_values: %{"ticket" => "PROJ-1234"}
        )

      stub(Builds, :list_build_runs, fn _attrs, _opts ->
        {[build],
         %{
           has_next_page?: false,
           has_previous_page?: false,
           current_page: 1,
           page_size: 20,
           total_count: 1,
           total_pages: 1
         }}
      end)

      conn = get(conn, "/api/projects/#{user.account.name}/#{project.name}/xcode/builds")

      response = json_response(conn, 200)
      first_build = hd(response["builds"])
      assert first_build["custom_metadata"]["tags"] == ["nightly", "release"]
      assert first_build["custom_metadata"]["values"] == %{"ticket" => "PROJ-1234"}
    end

    test "filters builds by tags", %{conn: conn, user: user, project: project} do
      {:ok, tagged_build} =
        RunsFixtures.build_fixture(
          project_id: project.id,
          user_id: user.account.id,
          custom_tags: ["nightly", "release"]
        )

      expect(Builds, :list_build_runs, fn attrs, _opts ->
        assert %{field: :custom_tags, op: :contains, value: "nightly"} in attrs.filters

        {[tagged_build],
         %{
           has_next_page?: false,
           has_previous_page?: false,
           current_page: 1,
           page_size: 20,
           total_count: 1,
           total_pages: 1
         }}
      end)

      conn = get(conn, "/api/projects/#{user.account.name}/#{project.name}/xcode/builds?tags[]=nightly")

      response = json_response(conn, 200)
      assert length(response["builds"]) == 1
    end

    test "filters builds by multiple tags", %{conn: conn, user: user, project: project} do
      {:ok, tagged_build} =
        RunsFixtures.build_fixture(
          project_id: project.id,
          user_id: user.account.id,
          custom_tags: ["nightly", "release"]
        )

      expect(Builds, :list_build_runs, fn attrs, _opts ->
        assert %{field: :custom_tags, op: :contains, value: "nightly"} in attrs.filters
        assert %{field: :custom_tags, op: :contains, value: "release"} in attrs.filters

        {[tagged_build],
         %{
           has_next_page?: false,
           has_previous_page?: false,
           current_page: 1,
           page_size: 20,
           total_count: 1,
           total_pages: 1
         }}
      end)

      conn = get(conn, "/api/projects/#{user.account.name}/#{project.name}/xcode/builds?tags[]=nightly&tags[]=release")

      response = json_response(conn, 200)
      assert length(response["builds"]) == 1
    end

    test "filters builds by custom values", %{conn: conn, user: user, project: project} do
      {:ok, build_with_values} =
        RunsFixtures.build_fixture(
          project_id: project.id,
          user_id: user.account.id,
          custom_values: %{"ticket" => "PROJ-1234", "runner" => "macos-14"}
        )

      expect(Builds, :list_build_runs, fn _attrs, opts ->
        assert Keyword.get(opts, :custom_values) == %{"ticket" => "PROJ-1234"}

        {[build_with_values],
         %{
           has_next_page?: false,
           has_previous_page?: false,
           current_page: 1,
           page_size: 20,
           total_count: 1,
           total_pages: 1
         }}
      end)

      conn = get(conn, "/api/projects/#{user.account.name}/#{project.name}/xcode/builds?values[]=ticket:PROJ-1234")

      response = json_response(conn, 200)
      assert length(response["builds"]) == 1
    end

    test "filters builds by multiple custom values", %{conn: conn, user: user, project: project} do
      {:ok, build_with_values} =
        RunsFixtures.build_fixture(
          project_id: project.id,
          user_id: user.account.id,
          custom_values: %{"ticket" => "PROJ-1234", "runner" => "macos-14"}
        )

      expect(Builds, :list_build_runs, fn _attrs, opts ->
        assert Keyword.get(opts, :custom_values) == %{"ticket" => "PROJ-1234", "runner" => "macos-14"}

        {[build_with_values],
         %{
           has_next_page?: false,
           has_previous_page?: false,
           current_page: 1,
           page_size: 20,
           total_count: 1,
           total_pages: 1
         }}
      end)

      conn =
        get(
          conn,
          "/api/projects/#{user.account.name}/#{project.name}/xcode/builds?values[]=ticket:PROJ-1234&values[]=runner:macos-14"
        )

      response = json_response(conn, 200)
      assert length(response["builds"]) == 1
    end
  end

  describe "GET /api/projects/:account_handle/:project_handle/xcode/builds/:build_id" do
    setup %{conn: conn} do
      user = AccountsFixtures.user_fixture(preload: [:account])
      project = ProjectsFixtures.project_fixture(account_id: user.account.id)

      conn = Authentication.put_current_user(conn, user)

      %{conn: conn, user: user, project: project}
    end

    test "returns a build by ID", %{conn: conn, user: user, project: project} do
      {:ok, build} =
        RunsFixtures.build_fixture(
          project_id: project.id,
          user_id: user.account.id,
          status: "success",
          duration: 5000,
          scheme: "MyApp",
          configuration: "Release",
          xcode_version: "15.0",
          macos_version: "14.0",
          cacheable_tasks_count: 10,
          cacheable_task_local_hits_count: 3,
          cacheable_task_remote_hits_count: 5,
          inserted_at: ~N[2026-10-14 09:30:15.123456]
        )

      stub(Builds, :get_build, fn _id, _opts ->
        {:ok, build}
      end)

      stub(Builds, :cas_output_metrics, fn _build_run_id -> zero_cas_output_metrics() end)

      conn = get(conn, "/api/projects/#{user.account.name}/#{project.name}/xcode/builds/#{build.id}")

      response = json_response(conn, 200)
      assert response["id"] == build.id
      assert response["status"] == "success"
      assert response["duration"] == 5000
      assert response["scheme"] == "MyApp"
      assert response["configuration"] == "Release"
      assert response["xcode_version"] == "15.0"
      assert response["macos_version"] == "14.0"
      assert response["cacheable_tasks_count"] == 10
      assert response["cacheable_task_local_hits_count"] == 3
      assert response["cacheable_task_remote_hits_count"] == 5
      assert response["inserted_at"] == "2026-10-14T09:30:15Z"
    end

    test "returns the CAS transfer totals for the build", %{conn: conn, user: user, project: project} do
      {:ok, build} = RunsFixtures.build_fixture(project_id: project.id, user_id: user.account.id)

      stub(Builds, :get_build, fn _id, _opts -> {:ok, build} end)

      expect(Builds, :cas_output_metrics, fn build_run_id ->
        assert build_run_id == build.id

        %{
          download_count: 90,
          upload_count: 10,
          download_bytes: 9000,
          upload_bytes: 1000,
          time_weighted_avg_download_throughput: 0,
          time_weighted_avg_upload_throughput: 0
        }
      end)

      conn = get(conn, "/api/projects/#{user.account.name}/#{project.name}/xcode/builds/#{build.id}")

      assert %{
               "cas_output_download_count" => 90,
               "cas_output_upload_count" => 10,
               "cas_output_download_bytes" => 9000,
               "cas_output_upload_bytes" => 1000
             } = json_response(conn, 200)
    end

    test "returns zeroed CAS transfer totals for a build that transferred nothing", %{
      conn: conn,
      user: user,
      project: project
    } do
      {:ok, build} = RunsFixtures.build_fixture(project_id: project.id, user_id: user.account.id)

      stub(Builds, :get_build, fn _id, _opts -> {:ok, build} end)

      expect(Builds, :cas_output_metrics, fn _build_run_id ->
        %{
          download_count: 0,
          upload_count: 0,
          download_bytes: 0,
          upload_bytes: 0,
          time_weighted_avg_download_throughput: 0,
          time_weighted_avg_upload_throughput: 0
        }
      end)

      conn = get(conn, "/api/projects/#{user.account.name}/#{project.name}/xcode/builds/#{build.id}")

      assert %{
               "cas_output_download_count" => 0,
               "cas_output_upload_count" => 0,
               "cas_output_download_bytes" => 0,
               "cas_output_upload_bytes" => 0
             } = json_response(conn, 200)
    end

    test "returns 404 when build is not found", %{conn: conn, user: user, project: project} do
      stub(Builds, :get_build, fn _id, _opts ->
        {:error, :not_found}
      end)

      conn = get(conn, "/api/projects/#{user.account.name}/#{project.name}/xcode/builds/#{UUIDv7.generate()}")

      assert %{"message" => "Build not found."} = json_response(conn, 404)
    end

    test "returns 404 when build belongs to a different project", %{conn: conn, user: user, project: project} do
      other_project = ProjectsFixtures.project_fixture(account_id: user.account.id)

      {:ok, build} =
        RunsFixtures.build_fixture(
          project_id: other_project.id,
          user_id: user.account.id
        )

      stub(Builds, :get_build, fn _id, _opts ->
        {:ok, build}
      end)

      conn = get(conn, "/api/projects/#{user.account.name}/#{project.name}/xcode/builds/#{build.id}")

      assert %{"message" => "Build not found."} = json_response(conn, 404)
    end

    test "returns 403 when user is not authorized", %{conn: conn, project: project} do
      other_user = AccountsFixtures.user_fixture(preload: [:account])
      conn = Authentication.put_current_user(conn, other_user)

      conn = get(conn, "/api/projects/#{project.account.name}/#{project.name}/xcode/builds/#{UUIDv7.generate()}")

      assert json_response(conn, :forbidden)
    end

    test "returns custom_metadata in response", %{conn: conn, user: user, project: project} do
      {:ok, build} =
        RunsFixtures.build_fixture(
          project_id: project.id,
          user_id: user.account.id,
          custom_tags: ["nightly", "staging"],
          custom_values: %{"runner" => "macos-14", "jira" => "https://jira.example.com/PROJ-123"}
        )

      stub(Builds, :get_build, fn _id, _opts ->
        {:ok, build}
      end)

      conn = get(conn, "/api/projects/#{user.account.name}/#{project.name}/xcode/builds/#{build.id}")

      response = json_response(conn, 200)
      assert response["custom_metadata"]["tags"] == ["nightly", "staging"]

      assert response["custom_metadata"]["values"] == %{
               "runner" => "macos-14",
               "jira" => "https://jira.example.com/PROJ-123"
             }
    end
  end

  describe "GET /api/projects/:account_handle/:project_handle/builds (deprecated)" do
    setup %{conn: conn} do
      user = AccountsFixtures.user_fixture(preload: [:account])
      project = ProjectsFixtures.project_fixture(account_id: user.account.id)

      conn = Authentication.put_current_user(conn, user)

      %{conn: conn, user: user, project: project}
    end

    test "returns builds using the deprecated route", %{conn: conn, user: user, project: project} do
      stub(Builds, :list_build_runs, fn _attrs, _opts ->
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

      conn = get(conn, "/api/projects/#{user.account.name}/#{project.name}/builds")

      assert %{"builds" => []} = json_response(conn, 200)
    end
  end

  describe "GET /api/projects/:account_handle/:project_handle/builds/:build_id (deprecated)" do
    setup %{conn: conn} do
      user = AccountsFixtures.user_fixture(preload: [:account])
      project = ProjectsFixtures.project_fixture(account_id: user.account.id)

      conn = Authentication.put_current_user(conn, user)

      %{conn: conn, user: user, project: project}
    end

    test "returns a build by ID using the deprecated route", %{conn: conn, user: user, project: project} do
      {:ok, build} =
        RunsFixtures.build_fixture(
          project_id: project.id,
          user_id: user.account.id,
          status: "success",
          duration: 5000
        )

      stub(Builds, :get_build, fn _id, _opts ->
        {:ok, build}
      end)

      conn = get(conn, "/api/projects/#{user.account.name}/#{project.name}/builds/#{build.id}")

      response = json_response(conn, 200)
      assert response["id"] == build.id
    end
  end

  describe "POST /api/projects/:account_handle/:project_handle/builds (deprecated)" do
    setup %{conn: conn} do
      user = AccountsFixtures.user_fixture(preload: [:account])
      project = ProjectsFixtures.project_fixture(account_id: user.account.id)

      conn = Authentication.put_current_user(conn, user)

      %{conn: conn, user: user, project: project}
    end

    test "creates a build using the deprecated route", %{conn: conn, user: user, project: project} do
      build_id = UUIDv7.generate()

      stub(Builds, :get_build, fn _id, _opts -> {:error, :not_found} end)

      stub(Builds, :create_build, fn _attrs, _opts ->
        {:ok,
         %Build{
           id: build_id,
           status: "success",
           duration: 1000,
           project_id: project.id,
           project: %{project | account: user.account}
         }}
      end)

      stub(Tuist.VCS, :enqueue_vcs_pull_request_comment, fn _params -> :ok end)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post("/api/projects/#{user.account.name}/#{project.name}/builds", %{
          id: build_id,
          is_ci: false
        })

      response = json_response(conn, 200)
      assert response["id"] == build_id
    end

    test "does not return a build from another project after an identifier conflict", %{
      conn: conn,
      user: user,
      project: project
    } do
      build_id = UUIDv7.generate()

      expect(Builds, :get_build, 2, fn ^build_id, opts ->
        assert opts == [project_id: project.id]
        {:error, :not_found}
      end)

      stub(Builds, :create_build, fn _attrs, _opts ->
        {:error,
         %Ecto.Changeset{
           errors: [id: {"has already been taken", [constraint: :unique]}],
           valid?: false
         }}
      end)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post("/api/projects/#{user.account.name}/#{project.name}/builds", %{
          id: build_id,
          is_ci: false
        })

      assert json_response(conn, :bad_request) == %{
               "message" => "The request parameters are invalid"
             }
    end

    test "rejects an existing build identifier from another project, so its issues stay with that project", %{
      conn: conn,
      user: user,
      project: project
    } do
      other_project = ProjectsFixtures.project_fixture()

      {:ok, other_build} =
        RunsFixtures.build_fixture(
          project_id: other_project.id,
          issues: [
            %{
              type: "error",
              target: "Payments",
              project: "App",
              title: "cannot find 'internalToken' in scope",
              signature: "error:cannot-find",
              step_type: "swift_compilation",
              path: "Sources/Payments/Ledger.swift",
              message: "cannot find 'internalToken' in scope",
              starting_line: 1,
              ending_line: 1,
              starting_column: 1,
              ending_column: 1
            }
          ]
        )

      create_conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post("/api/projects/#{user.account.name}/#{project.name}/builds", %{
          id: other_build.id,
          is_ci: false,
          issues: [
            %{
              type: "warning",
              target: "Injected",
              project: "App",
              title: "injected",
              signature: "warning:injected",
              step_type: "swift_compilation",
              starting_line: 1,
              ending_line: 1,
              starting_column: 1,
              ending_column: 1
            }
          ]
        })

      assert json_response(create_conn, :bad_request) == %{"message" => "The request parameters are invalid"}

      issues_conn = get(conn, "/api/projects/#{user.account.name}/#{project.name}/xcode/builds/#{other_build.id}/issues")

      assert json_response(issues_conn, :not_found)
      assert [%{target: "Payments"}] = Builds.list_build_issues(other_build.id)
    end

    test "attributes the run to the authenticated user while keeping storage under the project account", %{conn: conn} do
      user = AccountsFixtures.user_fixture(preload: [:account])
      organization = AccountsFixtures.organization_fixture(creator: user, preload: [:account])
      project = ProjectsFixtures.project_fixture(account_id: organization.account.id)
      conn = Authentication.put_current_user(conn, user)
      build_id = UUIDv7.generate()

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post("/api/projects/#{organization.account.name}/#{project.name}/builds", %{
          id: build_id,
          status: "processing",
          is_ci: false
        })

      assert json_response(conn, 200)

      assert {:ok, %{account_id: account_id}} = Builds.get_build(build_id, project_id: project.id)
      assert account_id == user.account.id

      assert_enqueued(
        worker: ProcessBuildWorker,
        args: %{
          "build_id" => build_id,
          "account_id" => user.account.id,
          "project_id" => project.id,
          "storage_key" => "#{organization.account.name}/#{project.name}/builds/#{build_id}/build.zip"
        }
      )
    end

    test "strips credentials from the remote URL in the processing job args", %{conn: conn} do
      user = AccountsFixtures.user_fixture(preload: [:account])
      project = ProjectsFixtures.project_fixture(account_id: user.account.id)
      conn = Authentication.put_current_user(conn, user)
      build_id = UUIDv7.generate()

      stub(Tuist.VCS, :enqueue_vcs_pull_request_comment, fn _ -> :ok end)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post("/api/projects/#{user.account.name}/#{project.name}/builds", %{
          id: build_id,
          status: "processing",
          is_ci: true,
          git_ref: "refs/pull/42/merge",
          git_remote_url_origin: "https://x-access-token:fake-token@github.com/tuist/tuist.git"
        })

      assert json_response(conn, 200)

      assert_enqueued(
        worker: ProcessBuildWorker,
        args: %{"build_id" => build_id},
        meta: %{
          "build_metadata" => %{"git_remote_url_origin" => "https://github.com/tuist/tuist.git"},
          "vcs_comment_params" => %{"git_remote_url_origin" => "https://github.com/tuist/tuist.git"}
        }
      )
    end
  end

  describe "POST /api/projects/:account_handle/:project_handle/xcode/builds when enqueuing the processing job" do
    setup %{conn: conn} do
      user = AccountsFixtures.user_fixture(preload: [:account])
      project = ProjectsFixtures.project_fixture(account_id: user.account.id)

      create = fn build_id ->
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> post("/api/projects/#{user.account.name}/#{project.name}/xcode/builds", %{
          id: build_id,
          status: "processing",
          is_ci: false
        })
      end

      %{project: project, create: create}
    end

    test "leaves no build behind when it fails, so a retry processes the build", %{project: project, create: create} do
      build_id = UUIDv7.generate()
      expect(Oban, :insert!, fn _changeset -> raise DBConnection.ConnectionError, "connection not available" end)

      assert_raise DBConnection.ConnectionError, fn -> create.(build_id) end
      assert {:error, :not_found} = Builds.get_build(build_id, project_id: project.id)

      expect(Oban, :insert!, fn changeset -> call_original(Oban, :insert!, [changeset]) end)

      assert %{"status" => "processing"} = json_response(create.(build_id), 200)
      assert [%{meta: %{"build_metadata" => %{"inserted_at" => reported_at}}}] = all_enqueued(worker: ProcessBuildWorker)
      assert {:ok, build} = Builds.get_build(build_id, project_id: project.id)
      assert build.inserted_at == NaiveDateTime.from_iso8601!(reported_at)
    end

    test "enqueues nothing for a build identifier of another project", %{create: create} do
      {:ok, other_build} = RunsFixtures.build_fixture(project_id: ProjectsFixtures.project_fixture().id)

      assert json_response(create.(other_build.id), 400)
      refute_enqueued(worker: ProcessBuildWorker, args: %{build_id: other_build.id})
    end
  end

  # `tuist test` and a scheme's `tuist inspect build` post-action can both upload
  # and create the same build. The rows are still buffered when the second
  # request arrives, so its lookup misses them.
  describe "POST /api/projects/:account_handle/:project_handle/xcode/builds with a duplicate of a buffered build" do
    setup %{conn: conn} do
      user = AccountsFixtures.user_fixture(preload: [:account])
      project = ProjectsFixtures.project_fixture(account_id: user.account.id)
      build_id = UUIDv7.generate()

      buffer_build_rows()
      stub(Tuist.VCS, :enqueue_vcs_pull_request_comment, fn _ -> :ok end)
      stub(Storage, :download_to_file, fn _, _, _ -> {:ok, :done} end)

      create = fn ->
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> post("/api/projects/#{user.account.name}/#{project.name}/xcode/builds", %{
          id: build_id,
          status: "processing",
          is_ci: false
        })
        |> json_response(200)
      end

      %{build_id: build_id, create: create}
    end

    test "keeps the result when the duplicate arrives while the job is executing", %{build_id: build_id, create: create} do
      # The worker streams the steps after it wrote the processed row, so the
      # duplicate lands between that write and the job's completion.
      steps = Stream.flat_map([:duplicate], fn _ -> create.() && [] end)
      stub_processing(steps)

      create.()
      assert %{success: 1, failure: 0} = Oban.drain_queue(queue: :process_build)

      assert_processed_once(build_id)
    end

    test "keeps the result and does not process again when the duplicate arrives after the job completed", %{
      build_id: build_id,
      create: create
    } do
      stub_processing([])

      create.()
      assert %{success: 1, failure: 0} = Oban.drain_queue(queue: :process_build)

      create.()
      assert %{success: 0, failure: 0} = Oban.drain_queue(queue: :process_build)

      assert_processed_once(build_id)
    end

    # Tests write rows straight to ClickHouse by default, which hides this race.
    # Hold the build rows in the test's mailbox until `flush_build_rows/0`.
    defp buffer_build_rows do
      stub(Build.Buffer, :insert, fn row ->
        send(self(), {:buffered_build, row})
        {:ok, row}
      end)
    end

    defp flush_build_rows do
      receive do
        {:buffered_build, row} ->
          call_original(Build.Buffer, :insert, [row])
          flush_build_rows()
      after
        0 -> :ok
      end
    end

    defp stub_processing(build_steps) do
      stub(BuildProcessor, :process_build, fn _, _, consume ->
        consume.(%{
          "duration" => 1200,
          "status" => "success",
          "build_steps" => build_steps,
          "targets" => [
            %{
              "name" => "App",
              "project" => "App",
              "build_duration" => 800,
              "compilation_duration" => 700,
              "status" => "success"
            }
          ]
        })
      end)
    end

    defp assert_processed_once(build_id) do
      flush_build_rows()

      assert [%{status: "success", duration: 1200}] =
               ClickHouseRepo.all(from(b in Build, hints: ["FINAL"], where: b.id == ^build_id))

      assert [%{name: "App"}] = ClickHouseRepo.all(from(t in BuildTarget, where: t.build_run_id == ^build_id))
    end
  end

  describe "a build id that two projects hold, from before foreign ids were refused" do
    setup %{conn: conn} do
      owner = AccountsFixtures.user_fixture(preload: [:account])
      owner_project = ProjectsFixtures.project_fixture(account_id: owner.account.id)
      other = AccountsFixtures.user_fixture(preload: [:account])
      other_project = ProjectsFixtures.project_fixture(account_id: other.account.id)

      {:ok, build} = RunsFixtures.build_fixture([project_id: owner_project.id] ++ build_details())
      # `Builds.create_build` refuses the id by now, so the row is written directly.
      {:ok, _} = Build.Buffer.insert(Build.to_buffer_map(%{build | project_id: other_project.id}))

      builds_path = fn user, project ->
        "/api/projects/#{user.account.name}/#{project.name}/xcode/builds/#{build.id}"
      end

      %{
        build: build,
        other_project: other_project,
        owner_conn: Authentication.put_current_user(conn, owner),
        owner_path: builds_path.(owner, owner_project),
        other_conn: Authentication.put_current_user(build_conn(), other),
        other_path: builds_path.(other, other_project)
      }
    end

    for {resource, secret} <- [
          {"issues", "SecretIssue"},
          {"files", "SecretFile"},
          {"targets", "SecretTarget"},
          {"cache-tasks", "SecretTask"},
          {"cas-outputs", "SecretOutput"},
          {"steps", "SecretStep"},
          {"steps/1", "SecretLog"}
        ] do
      test "shows its #{resource} only to the project that reported it first", context do
        path = "/#{unquote(resource)}"

        owner_response = get(context.owner_conn, context.owner_path <> path)
        assert owner_response.status == 200
        assert owner_response.resp_body =~ unquote(secret)

        other_response = get(context.other_conn, context.other_path <> path)
        refute other_response.resp_body =~ unquote(secret)
        assert other_response.status == 404
      end
    end

    test "shows its cache totals only to the project that reported it first", context do
      assert %{"cas_output_download_bytes" => 4242} =
               context.owner_conn |> get(context.owner_path) |> json_response(200)

      assert context.other_conn |> get(context.other_path) |> json_response(404)
    end

    test "accepts no more rows from the other project", %{build: build, other_project: other_project} do
      assert {:error, changeset} =
               RunsFixtures.build_fixture([id: build.id, project_id: other_project.id] ++ build_details())

      assert Keyword.has_key?(changeset.errors, :id)
      assert [_] = Builds.list_build_issues(build.id)
    end

    defp build_details do
      [
        issues: [
          %{
            type: "error",
            target: "App",
            project: "App",
            title: "SecretIssue",
            signature: "error",
            step_type: "swift_compilation",
            starting_line: 1,
            ending_line: 1,
            starting_column: 1,
            ending_column: 1
          }
        ],
        files: [%{type: "swift", target: "App", project: "App", path: "SecretFile.swift", compilation_duration: 10}],
        targets: [
          %{name: "SecretTarget", project: "App", build_duration: 10, compilation_duration: 10, status: "success"}
        ],
        cacheable_tasks: [%{type: "swift", status: "miss", key: "SecretTask"}],
        cas_outputs: [
          %{
            node_id: "SecretOutput",
            checksum: "checksum",
            size: 4242,
            duration: 10,
            compressed_size: 100,
            operation: "download",
            type: "swift"
          }
        ],
        build_steps: [
          %{event_id: 1, title: "SecretStep", start_ms: 0.0, duration_ms: 1.0, status: "success", log: "SecretLog"}
        ]
      ]
    end
  end

  describe "creating a build with the id of another project's build that is still buffered" do
    # The deprecated runs endpoint creates builds too.
    for {endpoint, params} <- [
          {"xcode/builds", %{status: "processing"}},
          {"runs", %{type: "build", duration: 1000}}
        ] do
      test "is refused by POST #{endpoint}, and the owner can still report it", %{conn: conn} do
        stub(Tuist.VCS, :enqueue_vcs_pull_request_comment, fn _ -> :ok end)
        # Rows are readable at once in tests, so keep the build out of ClickHouse.
        stub(Build.Buffer, :insert, fn row -> {:ok, row} end)
        build_id = UUIDv7.generate()

        [report_as_owner, report_as_other] =
          for _ <- 1..2 do
            user = AccountsFixtures.user_fixture(preload: [:account])
            project = ProjectsFixtures.project_fixture(account_id: user.account.id)

            fn ->
              conn
              |> Authentication.put_current_user(user)
              |> put_req_header("content-type", "application/json")
              |> post(
                "/api/projects/#{user.account.name}/#{project.name}/#{unquote(endpoint)}",
                Map.merge(unquote(Macro.escape(params)), %{id: build_id, is_ci: false})
              )
            end
          end

        assert %{"id" => ^build_id, "project_id" => owner_project_id} = json_response(report_as_owner.(), 200)

        # Jobs are unique per build id, so a second one would be dropped silently.
        stub(Oban, :insert!, fn _changeset -> flunk("enqueued a job for a refused build") end)
        assert json_response(report_as_other.(), 400)
        stub(Oban, :insert!, fn changeset -> call_original(Oban, :insert!, [changeset]) end)

        assert %{"project_id" => ^owner_project_id} = json_response(report_as_owner.(), 200)
      end
    end
  end

  describe "POST /api/projects/:account_handle/:project_handle/builds/upload/start" do
    setup %{conn: conn} do
      user = AccountsFixtures.user_fixture(preload: [:account])
      project = ProjectsFixtures.project_fixture(account_id: user.account.id)
      conn = Authentication.put_current_user(conn, user)
      %{conn: conn, user: user, project: project}
    end

    test "starts a multipart upload for a build", %{conn: conn, user: user, project: project} do
      build_id = Ecto.UUID.generate()

      stub(Storage, :multipart_start, fn _key, _account ->
        {:ok, "multipart-upload-id-123"}
      end)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post("/api/projects/#{user.account.name}/#{project.name}/builds/upload/start", %{
          build_id: build_id
        })

      response = json_response(conn, 200)
      assert response["status"] == "success"
      assert response["data"]["upload_id"] == "multipart-upload-id-123"
    end

    test "returns 403 when user is not authorized", %{conn: conn, project: project} do
      other_user = AccountsFixtures.user_fixture(preload: [:account])
      conn = Authentication.put_current_user(conn, other_user)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post("/api/projects/#{project.account.name}/#{project.name}/builds/upload/start", %{
          build_id: Ecto.UUID.generate()
        })

      assert json_response(conn, :forbidden)
    end

    test "starts the upload against the project's account, not the authenticated subject's", %{conn: conn} do
      user = AccountsFixtures.user_fixture(preload: [:account])
      organization = AccountsFixtures.organization_fixture(creator: user, preload: [:account])
      project = ProjectsFixtures.project_fixture(account_id: organization.account.id)
      conn = Authentication.put_current_user(conn, user)

      test_pid = self()

      stub(Storage, :multipart_start, fn _key, account ->
        send(test_pid, {:multipart_start_account, account.id})
        {:ok, "multipart-upload-id-123"}
      end)

      conn
      |> put_req_header("content-type", "application/json")
      |> post("/api/projects/#{organization.account.name}/#{project.name}/builds/upload/start", %{
        build_id: Ecto.UUID.generate()
      })

      assert_received {:multipart_start_account, account_id}
      assert account_id == organization.account.id
      refute account_id == user.account.id
    end
  end

  describe "POST /api/projects/:account_handle/:project_handle/builds/upload/generate-url" do
    setup %{conn: conn} do
      user = AccountsFixtures.user_fixture(preload: [:account])
      project = ProjectsFixtures.project_fixture(account_id: user.account.id)
      conn = Authentication.put_current_user(conn, user)
      %{conn: conn, user: user, project: project}
    end

    test "generates a signed URL for a part", %{conn: conn, user: user, project: project} do
      build_id = Ecto.UUID.generate()

      stub(Storage, :multipart_generate_url, fn _key, _upload_id, _part_number, _account, _opts ->
        "https://s3.example.com/part-upload-url"
      end)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post("/api/projects/#{user.account.name}/#{project.name}/builds/upload/generate-url", %{
          build_id: build_id,
          multipart_upload_part: %{
            part_number: 1,
            upload_id: "multipart-upload-id-123"
          }
        })

      response = json_response(conn, 200)
      assert response["status"] == "success"
      assert response["data"]["url"] == "https://s3.example.com/part-upload-url"
    end
  end

  describe "POST /api/projects/:account_handle/:project_handle/builds/upload/complete" do
    setup %{conn: conn} do
      user = AccountsFixtures.user_fixture(preload: [:account])
      project = ProjectsFixtures.project_fixture(account_id: user.account.id)
      conn = Authentication.put_current_user(conn, user)
      %{conn: conn, user: user, project: project}
    end

    test "completes a multipart upload", %{conn: conn, user: user, project: project} do
      build_id = Ecto.UUID.generate()

      stub(Storage, :multipart_complete_upload, fn _key, _upload_id, _parts, _account ->
        :ok
      end)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post("/api/projects/#{user.account.name}/#{project.name}/builds/upload/complete", %{
          build_id: build_id,
          multipart_upload_parts: %{
            upload_id: "multipart-upload-id-123",
            parts: [
              %{part_number: 1, etag: "etag1"},
              %{part_number: 2, etag: "etag2"}
            ]
          }
        })

      response = json_response(conn, 200)
      assert response["status"] == "success"
      assert response["data"] == %{}
    end
  end

  defp zero_cas_output_metrics do
    %{
      download_count: 0,
      upload_count: 0,
      download_bytes: 0,
      upload_bytes: 0,
      time_weighted_avg_download_throughput: 0,
      time_weighted_avg_upload_throughput: 0
    }
  end
end
