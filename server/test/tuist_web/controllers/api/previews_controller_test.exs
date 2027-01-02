defmodule TuistWeb.PreviewsControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: false
  use Mimic

  import Ecto.Query

  alias Tuist.Accounts
  alias Tuist.AppBuilds
  alias Tuist.AppBuilds.Preview
  alias Tuist.Environment
  alias Tuist.Projects
  alias Tuist.Projects.Project
  alias Tuist.Repo
  alias Tuist.Runners.APIJobs.Job
  alias Tuist.Runners.RemoteBuilds.RemoteBuild
  alias Tuist.Storage
  alias Tuist.Webhooks.Dispatcher
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.AppBuildsFixtures
  alias TuistTestSupport.Fixtures.CommandEventsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistWeb.Authentication

  setup do
    user = %{account: account} = AccountsFixtures.user_fixture(email: "tuist@tuist.dev")
    project = ProjectsFixtures.project_fixture(account_id: account.id)
    stub(AppBuilds, :preview_install_token, fn _preview -> "install-token" end)
    stub(AppBuilds, :preview_icon_token, fn _preview -> "icon-token" end)
    %{user: user, project: project, account: account}
  end

  describe "POST /api/projects/:account_handle/:project_handle/previews/start" do
    test "a remote build's upload becomes one private preview that notifies no one", %{
      conn: conn,
      project: project,
      account: account
    } do
      {:ok, project} = Projects.update_project(project, %{default_previews_visibility: :public})

      {:ok, {token, value}} =
        Accounts.create_account_token(%{
          account: account,
          scopes: ["project:previews:write"],
          name: "rb-1-abc",
          project_ids: [project.id]
        })

      job =
        Repo.insert!(%Job{
          account_id: account.id,
          name: "build App",
          repository: "acme/app",
          repository_url: "https://github.com/acme/app.git",
          commit_sha: String.duplicate("a", 40),
          payload: "{}"
        })

      remote_build =
        Repo.insert!(%RemoteBuild{
          workflow_job_id: job.workflow_job_id,
          account_id: account.id,
          project_id: project.id,
          action: "build",
          scheme: "App",
          token_id: token.id
        })

      stub(Storage, :multipart_start, fn _object_key, _actor -> {:ok, "upload-id"} end)
      stub(Storage, :multipart_complete_upload, fn _key, _upload, _parts, _actor -> :ok end)
      reject(&Tuist.Push.notify_new_preview/1)
      reject(&Dispatcher.dispatch_preview_created/1)
      reject(&Dispatcher.dispatch_project_events/3)

      conn = put_req_header(conn, "authorization", "Bearer " <> value)

      [first, second] =
        for platform <- ["ios", "ios"] do
          conn
          |> put_req_header("content-type", "application/json")
          |> post(~p"/api/projects/#{account.name}/#{project.name}/previews/start",
            type: "app_bundle",
            display_name: "App",
            bundle_identifier: "dev.acme.app",
            version: "1.0",
            supported_platforms: [platform]
          )
          |> json_response(:ok)
        end

      conn
      |> put_req_header("content-type", "application/json")
      |> post(~p"/api/projects/#{account.name}/#{project.name}/previews/complete",
        preview_id: first["data"]["app_build_id"],
        app_build_id: first["data"]["app_build_id"],
        multipart_upload_parts: %{upload_id: "upload-id", parts: [%{part_number: 1, etag: "etag"}]}
      )
      |> json_response(:ok)

      %{preview_id: preview_id} = Repo.reload!(remote_build)
      {:ok, first_build} = AppBuilds.app_build_by_id(first["data"]["app_build_id"])
      {:ok, second_build} = AppBuilds.app_build_by_id(second["data"]["app_build_id"])
      assert first_build.preview_id == preview_id
      assert second_build.preview_id == preview_id
      assert Repo.get!(Preview, preview_id).visibility == :private

      # Once storage no longer verifies an upload, a replay needs read access.
      stub(AppBuilds, :authorize_preview_read, fn _, _, _ -> {:error, :forbidden} end)
      reject(&Storage.generate_download_url/3)

      conn
      |> put_req_header("content-type", "application/json")
      |> post(~p"/api/projects/#{account.name}/#{project.name}/previews/complete",
        preview_id: first_build.id,
        multipart_upload_parts: %{upload_id: "unrelated", parts: []}
      )
      |> json_response(:not_found)
    end

    test "a remote build of unchanged source keeps the Preview of the earlier build with its binary", %{
      conn: conn,
      project: project,
      account: account
    } do
      earlier = AppBuildsFixtures.preview_fixture(project: project)
      AppBuildsFixtures.app_build_fixture(preview: earlier, binary_id: "BINARY", build_version: "7")

      {:ok, {token, value}} =
        Accounts.create_account_token(%{
          account: account,
          scopes: ["project:previews:write"],
          name: "rb-2-abc",
          project_ids: [project.id]
        })

      job =
        Repo.insert!(%Job{
          account_id: account.id,
          name: "build App",
          repository: "acme/app",
          repository_url: "https://github.com/acme/app.git",
          commit_sha: String.duplicate("a", 40),
          payload: "{}"
        })

      remote_build =
        Repo.insert!(%RemoteBuild{
          workflow_job_id: job.workflow_job_id,
          account_id: account.id,
          project_id: project.id,
          action: "build",
          scheme: "App",
          token_id: token.id
        })

      start = fn conn, binary_id ->
        conn
        |> put_req_header("authorization", "Bearer " <> value)
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/projects/#{account.name}/#{project.name}/previews/start",
          type: "app_bundle",
          display_name: "App",
          bundle_identifier: "dev.acme.app",
          supported_platforms: ["ios"],
          binary_id: binary_id,
          build_version: "7"
        )
      end

      assert conn |> start.("BINARY") |> json_response(:conflict)
      assert Repo.reload!(remote_build).preview_id == earlier.id
      assert [earlier.id] == Repo.all(from(p in Preview, where: p.project_id == ^project.id, select: p.id))

      # The same app again keeps it too.
      assert conn |> start.("BINARY") |> json_response(:conflict)
      assert Repo.reload!(remote_build).preview_id == earlier.id

      # Another app of the job never joins the shared preview.
      stub(Storage, :multipart_start, fn _object_key, _actor -> {:ok, "upload-id"} end)
      response = conn |> start.("OTHER") |> json_response(:ok)
      {:ok, build} = AppBuilds.app_build_by_id(response["data"]["app_build_id"], preload: [:preview])
      refute build.preview_id == earlier.id
      assert build.preview.visibility == :private
      assert Repo.reload!(remote_build).preview_id == build.preview_id
    end

    for build_system <- [:once, :bazel, :mix, :cargo] do
      @build_system build_system
      test "accepts previews from #{@build_system}", %{conn: conn, user: user, project: project, account: account} do
        {:ok, project} = Projects.update_project(project, %{build_system: @build_system})
        expect(Storage, :multipart_start, fn _object_key, _actor -> {:ok, "upload-id"} end)

        conn =
          conn
          |> Authentication.put_current_user(user)
          |> put_req_header("content-type", "application/json")
          |> post(~p"/api/projects/#{account.name}/#{project.name}/previews/start",
            type: "ipa",
            display_name: "Atlas",
            supported_platforms: ["ios"],
            version: "0.1.0",
            bundle_identifier: "dev.tuist.atlas"
          )

        response = json_response(conn, :ok)
        assert response["status"] == "success"
        assert AppBuilds.has_previews?(project)
        assert Repo.get!(Project, project.id).build_system == @build_system
      end
    end

    test "starts multipart upload", %{conn: conn, user: user, project: project, account: account} do
      # Given
      upload_id = "upload-id"

      expect(Storage, :multipart_start, fn _object_key, _actor ->
        {:ok, upload_id}
      end)

      # When
      conn =
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/projects/#{account.name}/#{project.name}/previews/start",
          display_name: "name",
          supported_platforms: ["ios", "watchos"],
          version: "1.0.0",
          bundle_identifier: "dev.tuist.app",
          git_branch: "main",
          git_commit_sha: "commit-sha",
          git_ref: "git-ref"
        )

      # Then
      response = json_response(conn, :ok)
      assert response["status"] == "success"
      response_data = response["data"]
      assert response_data["upload_id"] == upload_id

      {:ok, app_build} =
        AppBuilds.app_build_by_id(response["data"]["preview_id"], preload: [:preview])

      assert app_build.preview.display_name == "name"
      assert Enum.sort(app_build.supported_platforms) == [:ios, :watchos]
      assert response_data["preview_id"] == app_build.id

      assert app_build.preview.created_by_user_id == user.id
      assert app_build.preview.created_from_ci == false

      assert Map.take(app_build.preview, [
               :display_name,
               :version,
               :bundle_identifier,
               :git_branch,
               :git_commit_sha,
               :git_ref,
               :created_by_account_id,
               :visibility
             ]) == %{
               display_name: "name",
               version: "1.0.0",
               bundle_identifier: "dev.tuist.app",
               git_branch: "main",
               git_commit_sha: "commit-sha",
               git_ref: "git-ref",
               created_by_account_id: account.id,
               visibility: nil
             }
    end

    test "old and future upload payloads reuse annotated previews without clearing notes", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      stub(Storage, :multipart_start, fn _object_key, _actor -> {:ok, "upload-id"} end)
      base = %{display_name: "App", bundle_identifier: "dev.tuist.app", version: "1.0.0", git_commit_sha: "commit-sha"}

      payloads = [
        Map.put(base, :release_notes, "Fix sign-in"),
        base,
        Map.put(base, :release_notes, nil),
        Map.put(base, :release_notes, ""),
        Map.merge(base, %{release_notes: "  \n", future_metadata: %{title: "Ignored safely"}})
      ]

      preview_ids =
        for payload <- payloads do
          response =
            conn
            |> Authentication.put_current_user(user)
            |> put_req_header("content-type", "application/json")
            |> post(~p"/api/projects/#{account.name}/#{project.name}/previews/start", payload)
            |> json_response(:ok)

          {:ok, build} = AppBuilds.app_build_by_id(response["data"]["app_build_id"], preload: [:preview])
          assert build.preview.release_notes == "Fix sign-in"
          assert build.preview.track == ""
          build.preview.id
        end

      assert length(Enum.uniq(preview_ids)) == 1
    end

    test "starts multipart upload with track", %{conn: conn, user: user, project: project, account: account} do
      # Given
      upload_id = "upload-id"

      expect(Storage, :multipart_start, fn _object_key, _actor ->
        {:ok, upload_id}
      end)

      # When
      conn =
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/projects/#{account.name}/#{project.name}/previews/start",
          display_name: "name",
          track: "beta",
          release_notes: "Fix the sign-in flow\nReady for QA"
        )

      # Then
      response = json_response(conn, :ok)
      assert response["status"] == "success"

      {:ok, app_build} =
        AppBuilds.app_build_by_id(response["data"]["preview_id"], preload: [:preview])

      assert app_build.preview.track == "beta"
      assert app_build.preview.release_notes == "Fix the sign-in flow\nReady for QA"
    end

    test "starts multipart upload of a bundle app build", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      # Given
      upload_id = "upload-id"

      expect(Storage, :multipart_start, fn _object_key, _actor ->
        {:ok, upload_id}
      end)

      conn = Authentication.put_current_user(conn, user)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/projects/#{account.name}/#{project.name}/previews/start",
          display_name: "name",
          type: "app_bundle"
        )

      # Then
      response = json_response(conn, :ok)
      {:ok, app_build} = AppBuilds.app_build_by_id(response["data"]["preview_id"])
      assert app_build.type == :app_bundle
    end

    test "starts multipart upload of an ipa preview", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      # Given
      upload_id = "upload-id"

      expect(Storage, :multipart_start, fn _object_key, _actor ->
        {:ok, upload_id}
      end)

      conn = Authentication.put_current_user(conn, user)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/projects/#{account.name}/#{project.name}/previews/start",
          type: "ipa"
        )

      # Then
      response = json_response(conn, :ok)
      {:ok, app_build} = AppBuilds.app_build_by_id(response["data"]["preview_id"])
      assert app_build.type == :ipa
    end

    for platform <- ["macos", "linux"], env <- [:test, :can, :prod] do
      @platform platform
      @env env
      test "starts executable preview uploads for #{platform} in #{env} without enrollment", %{
        conn: conn,
        user: user,
        project: project,
        account: account
      } do
        stub(Environment, :env, fn -> @env end)
        stub(FunWithFlags, :enabled?, fn _flag, _opts -> false end)

        expect(Storage, :multipart_start, fn object_key, _actor ->
          assert String.ends_with?(object_key, ".zip")
          {:ok, "upload-id"}
        end)

        conn =
          conn
          |> Authentication.put_current_user(user)
          |> put_req_header("content-type", "application/json")
          |> post(~p"/api/projects/#{account.name}/#{project.name}/previews/start",
            type: "executable",
            display_name: "tuist",
            git_commit_sha: "commit-sha",
            supported_platforms: [@platform]
          )

        response = json_response(conn, :ok)
        {:ok, build} = AppBuilds.app_build_by_id(response["data"]["app_build_id"])
        assert build.type == :executable
        assert build.supported_platforms == [String.to_existing_atom(@platform)]
        assert build.supported_architectures == []
      end
    end

    test "groups CLI target builds under one preview without mixing commits", %{
      conn: conn,
      user: user,
      account: account,
      project: project
    } do
      stub(Storage, :multipart_start, fn _key, _actor -> {:ok, "upload-id"} end)
      stub(Storage, :multipart_complete_upload, fn _key, _upload, _parts, _actor -> :ok end)
      stub(Storage, :generate_download_url, fn _key, _actor, _opts -> "https://example.com/build.zip" end)
      conn = Authentication.put_current_user(conn, user)

      targets = [
        {"macos", "macos-arm64", ["arm64"]},
        {"macos", "macos-x86_64", ["x86_64"]},
        {"macos", "macos-universal", ["arm64", "x86_64"]},
        {"linux", "linux-x86_64", ["x86_64"]}
      ]

      responses =
        Enum.map(targets, fn {platform, binary_id, architectures} ->
          started =
            conn
            |> put_req_header("content-type", "application/json")
            |> post(~p"/api/projects/#{account.name}/#{project.name}/previews/start",
              type: "executable",
              display_name: "tuist",
              git_commit_sha: "preview-commit",
              build_version: "preview-commit",
              binary_id: binary_id,
              supported_platforms: [platform],
              supported_architectures: architectures
            )
            |> json_response(:ok)

          {:ok, build} = AppBuilds.app_build_by_id(started["data"]["app_build_id"])
          assert build.supported_architectures == architectures

          conn
          |> put_req_header("content-type", "application/json")
          |> put_req_header("x-tuist-preview-capabilities", "desktop")
          |> post(~p"/api/projects/#{account.name}/#{project.name}/previews/complete",
            preview_id: started["data"]["app_build_id"],
            app_build_id: started["data"]["app_build_id"],
            multipart_upload_parts: %{upload_id: "upload-id", parts: [%{part_number: 1, etag: "etag"}]}
          )
          |> json_response(:ok)
        end)

      assert responses |> Enum.map(& &1["id"]) |> Enum.uniq() |> length() == 1
      preview = List.last(responses)
      assert Enum.sort(preview["supported_platforms"]) == ["linux", "macos"]
      assert length(preview["builds"]) == 4
      assert Enum.all?(preview["builds"], &(&1["type"] == "executable"))

      assert Enum.sort(
               Enum.map(preview["builds"], fn build ->
                 {hd(build["supported_platforms"]), build["binary_id"], build["supported_architectures"]}
               end)
             ) == Enum.sort(targets)

      started =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/projects/#{account.name}/#{project.name}/previews/start",
          type: "executable",
          display_name: "tuist",
          git_commit_sha: "next-commit",
          supported_platforms: ["macos"]
        )
        |> json_response(:ok)

      {:ok, next_build} = AppBuilds.app_build_by_id(started["data"]["app_build_id"])
      assert next_build.preview_id != preview["id"]
    end

    test "starts multipart upload of an apk preview", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      # Given
      upload_id = "upload-id"

      expect(Storage, :multipart_start, fn _object_key, _actor ->
        {:ok, upload_id}
      end)

      conn = Authentication.put_current_user(conn, user)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/projects/#{account.name}/#{project.name}/previews/start",
          type: "apk",
          display_name: "MyApp",
          bundle_identifier: "com.example.myapp",
          version: "1.0.0",
          supported_platforms: ["android"]
        )

      # Then
      response = json_response(conn, :ok)
      {:ok, app_build} = AppBuilds.app_build_by_id(response["data"]["app_build_id"])
      assert app_build.type == :apk
      assert app_build.supported_platforms == [:android]
    end

    test "credits nobody for a preview uploaded with the account's token", %{
      conn: conn,
      project: project,
      account: account
    } do
      attrs = %{account: account, created_by_account: account, scopes: ["ci"], name: "ci", all_projects: true}
      {:ok, {_, token}} = Accounts.create_account_token(attrs)
      stub(Storage, :multipart_start, fn _object_key, _actor -> {:ok, "upload-id"} end)

      conn
      |> put_req_header("authorization", "Bearer #{token}")
      |> put_req_header("content-type", "application/json")
      |> post(~p"/api/projects/#{account.name}/#{project.name}/previews/start",
        type: "ipa",
        version: "1.0.0",
        bundle_identifier: "dev.tuist.ci",
        supported_platforms: ["ios"]
      )
      |> json_response(:ok)

      assert [%Preview{created_by_account_id: nil, created_by_user_id: nil, created_from_ci: true}] = Repo.all(Preview)
    end

    test "does not create a new preview when account and commit_sha are the same", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      # Given
      upload_id = "upload-id"
      git_commit_sha = "existing-commit-sha"

      _existing_preview =
        AppBuildsFixtures.preview_fixture(
          project: project,
          git_commit_sha: git_commit_sha,
          ran_by_account_id: account.id,
          bundle_identifier: "dev.tuist.updated",
          version: "2.0.0",
          supported_platforms: [:ios]
        )

      expect(Storage, :multipart_start, fn _object_key, _actor ->
        {:ok, upload_id}
      end)

      conn = Authentication.put_current_user(conn, user)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/projects/#{account.name}/#{project.name}/previews/start",
          type: "ipa",
          version: "2.0.0",
          bundle_identifier: "dev.tuist.updated",
          git_branch: "main",
          git_commit_sha: git_commit_sha,
          supported_platforms: ["ios", "macos"]
        )

      # Then
      response = json_response(conn, :ok)

      {:ok, app_build} = AppBuilds.app_build_by_id(response["data"]["preview_id"])
      [preview] = Repo.all(Preview)
      assert app_build.preview_id == preview.id
    end

    test "starts multipart upload with binary_id", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      # Given
      upload_id = "upload-id"
      binary_id = "550E8400-E29B-41D4-A716-446655440000"

      expect(Storage, :multipart_start, fn _object_key, _actor ->
        {:ok, upload_id}
      end)

      # When
      conn =
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/projects/#{account.name}/#{project.name}/previews/start",
          display_name: "App",
          type: "ipa",
          binary_id: binary_id
        )

      # Then
      response = json_response(conn, :ok)
      assert response["status"] == "success"

      {:ok, app_build} = AppBuilds.app_build_by_id(response["data"]["app_build_id"])
      assert app_build.binary_id == binary_id
    end

    test "starts multipart upload with binary_id and build_version", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      # Given
      upload_id = "upload-id"
      binary_id = "550E8400-E29B-41D4-A716-446655440000"
      build_version = "123"

      expect(Storage, :multipart_start, fn _object_key, _actor ->
        {:ok, upload_id}
      end)

      # When
      conn =
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/projects/#{account.name}/#{project.name}/previews/start",
          display_name: "App",
          type: "ipa",
          binary_id: binary_id,
          build_version: build_version
        )

      # Then
      response = json_response(conn, :ok)
      assert response["status"] == "success"

      {:ok, app_build} = AppBuilds.app_build_by_id(response["data"]["app_build_id"])
      assert app_build.binary_id == binary_id
      assert app_build.build_version == build_version
    end

    test "returns 409 conflict when uploading duplicate app build with same binary_id and build_version", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      # Given
      binary_id = "550E8400-E29B-41D4-A716-446655440000"
      build_version = "123"

      _existing_app_build =
        AppBuildsFixtures.app_build_fixture(
          project: project,
          binary_id: binary_id,
          build_version: build_version
        )

      # When
      conn =
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/projects/#{account.name}/#{project.name}/previews/start",
          display_name: "App",
          type: "ipa",
          binary_id: binary_id,
          build_version: build_version
        )

      # Then
      response = json_response(conn, :conflict)
      assert response["status"] == "error"
      assert response["code"] == "duplicate_app_build"

      assert response["message"] ==
               "An app build with the same binary ID '#{binary_id}' and build version '#{build_version}' already exists."
    end

    test "a retried upload reuses the app build an unfinished upload of the same binary started", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      # Given
      params = [display_name: "App", type: "ipa", binary_id: "550E8400-E29B-41D4-A716-446655440000", build_version: "1"]
      expect(Storage, :multipart_start, fn _object_key, _actor -> {:error, :unavailable} end)
      expect(Storage, :multipart_start, fn _object_key, _actor -> {:ok, "upload-id"} end)
      conn = conn |> Authentication.put_current_user(user) |> put_req_header("content-type", "application/json")
      path = ~p"/api/projects/#{account.name}/#{project.name}/previews/start"

      # When
      conn |> post(path, params) |> json_response(:internal_server_error)
      response = conn |> post(path, params) |> json_response(:ok)

      # Then
      assert response["data"]["upload_id"] == "upload-id"
      assert [%{id: id, upload_completed: false}] = Repo.all(AppBuilds.AppBuild)
      assert response["data"]["app_build_id"] == id
    end

    test "an upload of the same binary for another preview that may still be running conflicts", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      # Given
      running_preview = AppBuildsFixtures.preview_fixture(project: project, git_commit_sha: "other-commit")

      running =
        AppBuildsFixtures.app_build_fixture(
          preview: running_preview,
          type: :ipa,
          binary_id: "550E8400-E29B-41D4-A716-446655440000",
          build_version: "1",
          upload_completed: false
        )

      reject(&Storage.multipart_start/2)

      # When
      conn =
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/projects/#{account.name}/#{project.name}/previews/start",
          display_name: "App",
          type: "ipa",
          git_commit_sha: "commit-sha",
          binary_id: "550E8400-E29B-41D4-A716-446655440000",
          build_version: "1"
        )

      # Then
      assert json_response(conn, :conflict)["code"] == "duplicate_app_build"
      assert Repo.reload!(running).preview_id == running_preview.id
    end

    test "an abandoned upload of the same binary is taken over as a new build", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      # Given
      abandoned_at = DateTime.add(DateTime.utc_now(:second), -40, :day)
      abandoned_preview = AppBuildsFixtures.preview_fixture(project: project, git_commit_sha: "other-commit")

      abandoned =
        [
          preview: abandoned_preview,
          type: :ipa,
          binary_id: "550E8400-E29B-41D4-A716-446655440000",
          build_version: "1",
          upload_completed: false
        ]
        |> AppBuildsFixtures.app_build_fixture()
        |> Ecto.Changeset.change(inserted_at: abandoned_at, updated_at: abandoned_at)
        |> Repo.update!()

      expect(Storage, :multipart_start, fn _object_key, _actor -> {:ok, "upload-id"} end)

      # When
      conn =
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/projects/#{account.name}/#{project.name}/previews/start",
          display_name: "App",
          type: "ipa",
          git_commit_sha: "commit-sha",
          binary_id: "550E8400-E29B-41D4-A716-446655440000",
          build_version: "1"
        )

      # Then
      assert json_response(conn, :ok)["data"]["app_build_id"] == abandoned.id
      taken_over = Repo.reload!(abandoned)
      assert taken_over.preview_id != abandoned_preview.id
      # Retention walks app builds by inserted_at, so the new upload starts its own window.
      assert DateTime.diff(DateTime.utc_now(), taken_over.inserted_at, :minute) < 1
    end

    test "an unfinished upload of another project's binary still conflicts", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      # Given
      other_preview = AppBuildsFixtures.preview_fixture()

      AppBuildsFixtures.app_build_fixture(
        preview: other_preview,
        binary_id: "550E8400-E29B-41D4-A716-446655440000",
        build_version: "1",
        upload_completed: false
      )

      reject(&Storage.multipart_start/2)

      # When
      conn =
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/projects/#{account.name}/#{project.name}/previews/start",
          display_name: "App",
          type: "ipa",
          binary_id: "550E8400-E29B-41D4-A716-446655440000",
          build_version: "1"
        )

      # Then
      assert json_response(conn, :conflict)["code"] == "duplicate_app_build"
    end

    test "allows uploading app build with same binary_id but different build_version", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      # Given
      upload_id = "upload-id"
      binary_id = "550E8400-E29B-41D4-A716-446655440000"
      build_version_one = "123"
      build_version_two = "124"

      _existing_app_build =
        AppBuildsFixtures.app_build_fixture(
          project: project,
          binary_id: binary_id,
          build_version: build_version_one
        )

      expect(Storage, :multipart_start, fn _object_key, _actor ->
        {:ok, upload_id}
      end)

      # When
      conn =
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/projects/#{account.name}/#{project.name}/previews/start",
          display_name: "App",
          type: "ipa",
          binary_id: binary_id,
          build_version: build_version_two
        )

      # Then
      response = json_response(conn, :ok)
      assert response["status"] == "success"

      {:ok, app_build} = AppBuilds.app_build_by_id(response["data"]["app_build_id"])
      assert app_build.binary_id == binary_id
      assert app_build.build_version == build_version_two
    end

    test "returns error when project doesn't exist", %{
      conn: conn,
      user: user,
      account: account
    } do
      # Given
      conn = Authentication.put_current_user(conn, user)

      # When
      {_, _, payload} =
        assert_error_sent(:not_found, fn ->
          conn
          |> put_req_header("content-type", "application/json")
          |> post(~p"/api/projects/#{account.name}/non-existing-project/previews/start")
        end)

      # Then
      assert JSON.decode!(payload) == %{
               "message" => "The project tuist/non-existing-project was not found."
             }
    end

    test "returns forbidden when user is not authorized to create preview", %{
      conn: conn,
      user: user
    } do
      # Given
      conn = Authentication.put_current_user(conn, user)

      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/projects/#{account.name}/#{project.name}/previews/start")

      # Then
      response = json_response(conn, :forbidden)

      assert response["message"] ==
               "tuist is not authorized to create preview"
    end
  end

  describe "POST /api/projects/:account_handle/:project_handle/previews/generate-url" do
    test "generates multipart url", %{conn: conn, user: user, project: project, account: account} do
      # Given
      preview = AppBuildsFixtures.preview_fixture(project: project)
      app_build = AppBuildsFixtures.app_build_fixture(preview: preview)
      upload_id = "12344"
      part_number = 3
      upload_url = "https://url.com"

      object_key =
        "#{account.name}/#{project.name}/previews/#{app_build.id}.zip"

      expect(Storage, :multipart_generate_url, fn ^object_key,
                                                  ^upload_id,
                                                  ^part_number,
                                                  _actor,
                                                  [expires_in: _, content_length: 100] ->
        upload_url
      end)

      conn = Authentication.put_current_user(conn, user)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/projects/#{account.name}/#{project.name}/previews/generate-url",
          preview_id: app_build.id,
          multipart_upload_part: %{
            part_number: part_number,
            upload_id: upload_id,
            content_length: 100
          }
        )

      # Then
      response = json_response(conn, :ok)
      assert response["status"] == "success"
      response_data = response["data"]
      assert response_data["url"] == "https://url.com"
    end

    test "generates platform-specific multipart url", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      # Given
      preview = AppBuildsFixtures.preview_fixture(project: project)
      app_build = AppBuildsFixtures.app_build_fixture(preview: preview)
      upload_id = "12344"
      part_number = 3
      platform = "ios"
      upload_url = "https://url.com/ios"

      object_key = "#{account.name}/#{project.name}/previews/#{app_build.id}.zip"

      expect(Storage, :multipart_generate_url, fn ^object_key,
                                                  ^upload_id,
                                                  ^part_number,
                                                  _actor,
                                                  [expires_in: _, content_length: 100] ->
        upload_url
      end)

      conn = Authentication.put_current_user(conn, user)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/projects/#{account.name}/#{project.name}/previews/generate-url",
          preview_id: app_build.id,
          platform: platform,
          multipart_upload_part: %{
            part_number: part_number,
            upload_id: upload_id,
            content_length: 100
          }
        )

      # Then
      response = json_response(conn, :ok)
      assert response["status"] == "success"
      response_data = response["data"]
      assert response_data["url"] == "https://url.com/ios"
    end

    test "returns error when project doesn't exist", %{
      conn: conn,
      user: user,
      account: account
    } do
      # Given
      conn = Authentication.put_current_user(conn, user)

      # When
      {_, _, payload} =
        assert_error_sent(:not_found, fn ->
          conn
          |> put_req_header("content-type", "application/json")
          |> post(~p"/api/projects/#{account.name}/non-existing-project/previews/generate-url",
            preview_id: "preview-id",
            multipart_upload_part: %{part_number: 0, upload_id: "upload-id"}
          )
        end)

      # Then
      assert JSON.decode!(payload) == %{
               "message" => "The project tuist/non-existing-project was not found."
             }
    end

    test "returns forbidden when user is not authorized to create preview", %{
      conn: conn,
      user: user
    } do
      # Given
      conn = Authentication.put_current_user(conn, user)

      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)
      project = ProjectsFixtures.project_fixture(account_id: account.id)
      preview = AppBuildsFixtures.app_build_fixture(project: project)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/projects/#{account.name}/#{project.name}/previews/generate-url",
          preview_id: preview.id,
          multipart_upload_part: %{part_number: 0, upload_id: "upload-id"}
        )

      # Then
      response = json_response(conn, :forbidden)

      assert response["message"] ==
               "tuist is not authorized to create preview"
    end
  end

  describe "client compatibility" do
    for operation <- [:show, :index, :latest, :complete], capabilities <- [nil, "desktop", "future-capability"] do
      @operation operation
      @capabilities capabilities
      test "#{operation} with #{inspect(capabilities)} preserves supported builds", %{
        conn: conn,
        user: user,
        project: project,
        account: account
      } do
        previous = AppBuildsFixtures.preview_fixture(project: project, inserted_at: ~U[2020-01-01 00:00:00Z])

        AppBuildsFixtures.app_build_fixture(
          preview: previous,
          binary_id: "previous",
          build_version: "1",
          supported_platforms: [:ios_simulator]
        )

        preview =
          AppBuildsFixtures.preview_fixture(
            project: project,
            supported_platforms: [:ios_simulator, :android, :macos, :linux]
          )

        legacy_types = [{:app_bundle, :ios_simulator}, {:ipa, :ios}, {:apk, :android}, {:app_bundle, :macos}]

        legacy_builds =
          for {type, platform} <- legacy_types do
            AppBuildsFixtures.app_build_fixture(preview: preview, type: type, supported_platforms: [platform])
          end

        cli =
          AppBuildsFixtures.app_build_fixture(
            preview: preview,
            type: :executable,
            supported_platforms: [:macos, :linux]
          )

        new_platform =
          AppBuildsFixtures.app_build_fixture(preview: preview, type: :app_bundle, supported_platforms: [:linux])

        stub(Storage, :generate_download_url, fn key, _actor, _opts -> "https://example.com/#{key}" end)
        stub(Storage, :multipart_complete_upload, fn _key, _upload, _parts, _actor -> :ok end)
        conn = Authentication.put_current_user(conn, user)
        conn = if @capabilities, do: put_req_header(conn, "x-tuist-preview-capabilities", @capabilities), else: conn

        response =
          case @operation do
            :show ->
              conn |> get(~p"/api/projects/#{account.name}/#{project.name}/previews/#{preview.id}") |> json_response(:ok)

            :index ->
              conn
              |> get(~p"/api/projects/#{account.name}/#{project.name}/previews")
              |> json_response(:ok)
              |> Map.fetch!("previews")
              |> Enum.find(&(&1["id"] == preview.id))

            :latest ->
              conn
              |> get(~p"/api/projects/#{account.name}/#{project.name}/previews/latest?binary_id=previous&build_version=1")
              |> json_response(:ok)
              |> Map.fetch!("preview")

            :complete ->
              conn
              |> put_req_header("content-type", "application/json")
              |> post(~p"/api/projects/#{account.name}/#{project.name}/previews/complete",
                preview_id: hd(legacy_builds).id,
                multipart_upload_parts: %{upload_id: "upload", parts: [%{part_number: 1, etag: "etag"}]}
              )
              |> json_response(:ok)
          end

        assert response["id"] == preview.id

        expected_ids =
          Enum.map(legacy_builds, & &1.id) ++ if(@capabilities == "desktop", do: [cli.id, new_platform.id], else: [])

        assert Enum.sort(Enum.map(response["builds"], & &1["id"])) == Enum.sort(expected_ids)
        assert "linux" in response["supported_platforms"] == (@capabilities == "desktop")

        if @capabilities != "desktop" do
          assert Enum.all?(response["builds"], &(&1["type"] in ["app_bundle", "ipa", "apk"]))
          refute Enum.any?(response["builds"], &("linux" in &1["supported_platforms"]))
          if @operation == :show, do: assert(response["url"] == hd(response["builds"])["url"])
        end
      end
    end

    test "old clients get upgrade guidance for CLI-only previews", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      preview = AppBuildsFixtures.preview_fixture(project: project, supported_platforms: [:linux])
      AppBuildsFixtures.app_build_fixture(preview: preview, type: :executable, supported_platforms: [:linux])
      reject(Storage, :generate_download_url, 3)

      response =
        conn
        |> Authentication.put_current_user(user)
        |> get(~p"/api/projects/#{account.name}/#{project.name}/previews/#{preview.id}")
        |> json_response(:bad_request)

      assert response["message"] =~ "newer Tuist client"
    end

    test "legacy install links and platforms reflect only compatible completed builds", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      preview = AppBuildsFixtures.preview_fixture(project: project, supported_platforms: [:android, :macos])
      AppBuildsFixtures.app_build_fixture(preview: preview, type: :apk, supported_platforms: [:android])
      AppBuildsFixtures.app_build_fixture(preview: preview, type: :executable, supported_platforms: [:macos])
      AppBuildsFixtures.app_build_fixture(preview: preview, type: :app_bundle, supported_platforms: [:ios_simulator])
      stub(Storage, :generate_download_url, fn key, _actor, _opts -> "https://example.com/#{key}" end)

      response =
        conn
        |> Authentication.put_current_user(user)
        |> get(~p"/api/projects/#{account.name}/#{project.name}/previews/#{preview.id}")
        |> json_response(:ok)

      assert response["supported_platforms"] == ["android"]

      assert response["device_url"] ==
               url(~p"/#{account.name}/#{project.name}/previews/#{preview.id}/app.apk?token=install-token")
    end

    test "legacy builds without per-build platform metadata retain their preview platforms", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      preview = AppBuildsFixtures.preview_fixture(project: project, supported_platforms: [:ios_simulator])
      build = AppBuildsFixtures.app_build_fixture(preview: preview, supported_platforms: [])
      stub(Storage, :generate_download_url, fn key, _actor, _opts -> "https://example.com/#{key}" end)

      response =
        conn
        |> Authentication.put_current_user(user)
        |> get(~p"/api/projects/#{account.name}/#{project.name}/previews/#{preview.id}")
        |> json_response(:ok)

      assert response["supported_platforms"] == ["ios_simulator"]
      assert [%{"id" => build_id, "supported_platforms" => []}] = response["builds"]
      assert build_id == build.id
    end

    for mixed <- [false, true], capabilities <- [nil, "desktop"] do
      @mixed mixed
      @capabilities capabilities
      test "latest selects an eligible build before limiting with mixed=#{mixed} and #{inspect(capabilities)}", %{
        conn: conn,
        user: user,
        project: project,
        account: account
      } do
        [source, compatible, native] =
          for date <- [~U[2020-01-01 00:00:00Z], ~U[2021-01-01 00:00:00Z], ~U[2022-01-01 00:00:00Z]] do
            AppBuildsFixtures.preview_fixture(project: project, supported_platforms: [:macos], inserted_at: date)
          end

        AppBuildsFixtures.app_build_fixture(
          preview: source,
          binary_id: "original",
          build_version: "1",
          supported_platforms: [:macos]
        )

        AppBuildsFixtures.app_build_fixture(preview: compatible, supported_platforms: [:macos])
        AppBuildsFixtures.app_build_fixture(preview: native, type: :executable, supported_platforms: [:macos])

        if @mixed do
          AppBuildsFixtures.app_build_fixture(preview: native, supported_platforms: [:ios_simulator])
        end

        stub(Storage, :generate_download_url, fn key, _actor, _opts -> "https://example.com/#{key}" end)
        conn = Authentication.put_current_user(conn, user)
        conn = if @capabilities, do: put_req_header(conn, "x-tuist-preview-capabilities", @capabilities), else: conn

        response =
          conn
          |> get(~p"/api/projects/#{account.name}/#{project.name}/previews/latest?binary_id=original&build_version=1")
          |> json_response(:ok)

        expected = if @capabilities, do: native, else: compatible
        assert response["preview"]["id"] == expected.id
      end
    end
  end

  describe "POST /api/projects/:account_handle/:project_handle/previews/complete" do
    test "a late storage response cannot publish a build taken over by another preview", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      preview = AppBuildsFixtures.preview_fixture(project: project)
      replacement = AppBuildsFixtures.preview_fixture(project: project)
      build = AppBuildsFixtures.app_build_fixture(preview: preview, upload_completed: false)

      expect(Storage, :multipart_complete_upload, fn _, _, _, _ ->
        build |> Ecto.Changeset.change(preview_id: replacement.id) |> Repo.update!()
        :ok
      end)

      reject(&Tuist.Push.notify_new_preview/1)
      reject(&Dispatcher.dispatch_project_events/3)

      conn =
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/projects/#{account.name}/#{project.name}/previews/complete",
          preview_id: build.id,
          multipart_upload_parts: %{parts: [], upload_id: "old"}
        )

      refute Repo.reload!(build).upload_completed
      assert json_response(conn, :conflict)
    end

    test "completes multipart upload", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      # Given
      upload_id = "1234"

      preview =
        AppBuildsFixtures.preview_fixture(
          project: project,
          git_commit_sha: "commit-sha",
          git_branch: "main"
        )

      app_build = AppBuildsFixtures.app_build_fixture(preview: preview, upload_completed: false)

      expect(Dispatcher, :dispatch_project_events, fn "preview.published", project_id, [{data, source_id}] ->
        assert project_id == project.id
        assert source_id == preview.id
        assert data == %{"preview_id" => preview.id, "project_id" => project.id}
        :ok
      end)

      object_key =
        "#{account.name}/#{project.name}/previews/#{app_build.id}.zip"

      parts = [
        %{part_number: 1, etag: "etag1"},
        %{part_number: 2, etag: "etag2"},
        %{part_number: 3, etag: "etag3"}
      ]

      expect(Storage, :multipart_complete_upload, fn ^object_key,
                                                     ^upload_id,
                                                     [{1, "etag1"}, {2, "etag2"}, {3, "etag3"}],
                                                     _actor ->
        :ok
      end)

      stub(Storage, :generate_download_url, fn _object_key, _actor, _opts -> "https://mocked-url.com" end)

      conn = conn |> Authentication.put_current_user(user) |> put_req_header("content-type", "application/json")
      path = ~p"/api/projects/#{account.name}/#{project.name}/previews/complete"
      params = %{preview_id: app_build.id, multipart_upload_parts: %{parts: parts, upload_id: upload_id}}
      response = json_response(post(conn, path, params), :ok)

      reject(&Storage.multipart_complete_upload/4)
      reject(&Dispatcher.dispatch_project_events/3)
      reject(&Tuist.Push.notify_new_preview/1)
      assert ^response = json_response(post(conn, path, params), :ok)

      assert response == %{
               "id" => preview.id,
               "url" => url(~p"/#{account.name}/#{project.name}/previews/#{preview.id}"),
               "qr_code_url" => url(~p"/#{account.name}/#{project.name}/previews/#{preview.id}/qr-code.png"),
               "icon_url" => url(~p"/#{account.name}/#{project.name}/previews/#{preview.id}/icon.png?token=icon-token"),
               "device_url" =>
                 "itms-services://?action=download-manifest&url=" <>
                   URI.encode_www_form(
                     url(~p"/#{account.name}/#{project.name}/previews/#{preview.id}/manifest.plist?token=install-token")
                   ),
               "bundle_identifier" => "dev.tuist.app",
               "display_name" => "App",
               "git_commit_sha" => "commit-sha",
               "git_branch" => "main",
               "track" => "",
               "release_notes" => nil,
               "version" => "1.0.0",
               "builds" => [
                 %{
                   "id" => app_build.id,
                   "type" => "app_bundle",
                   "supported_architectures" => [],
                   "supported_platforms" => ["ios"],
                   "url" => "https://mocked-url.com",
                   "inserted_at" => DateTime.to_iso8601(app_build.inserted_at),
                   "binary_id" => nil,
                   "build_version" => nil
                 }
               ],
               "supported_platforms" => ["ios"],
               "inserted_at" => DateTime.to_iso8601(preview.inserted_at),
               "created_by" => %{
                 "id" => account.id,
                 "handle" => account.name
               },
               "created_from_ci" => false
             }
    end

    test "completes multipart upload with track", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      # Given
      upload_id = "1234"

      preview =
        AppBuildsFixtures.preview_fixture(
          project: project,
          git_commit_sha: "commit-sha",
          git_branch: "main",
          track: "beta"
        )

      app_build = AppBuildsFixtures.app_build_fixture(preview: preview, upload_completed: false)

      expect(Storage, :multipart_complete_upload, fn _object_key, _upload_id, _parts, _actor ->
        :ok
      end)

      expect(Storage, :generate_download_url, fn _object_key, _actor, _opts -> "https://mocked-url.com" end)

      conn = Authentication.put_current_user(conn, user)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/projects/#{account.name}/#{project.name}/previews/complete",
          preview_id: app_build.id,
          multipart_upload_parts: %{
            parts: [],
            upload_id: upload_id
          }
        )

      # Then
      response = json_response(conn, :ok)

      assert response["track"] == "beta"
    end

    test "completes multipart upload for apk preview with android device_url", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      # Given
      upload_id = "1234"

      preview =
        AppBuildsFixtures.preview_fixture(
          project: project,
          git_commit_sha: "commit-sha",
          git_branch: "main",
          bundle_identifier: "com.example.myapp",
          display_name: "MyApp",
          version: "1.0.0"
        )

      app_build =
        AppBuildsFixtures.app_build_fixture(
          preview: preview,
          type: :apk,
          upload_completed: false,
          supported_platforms: [:android]
        )

      expect(Storage, :multipart_complete_upload, fn _object_key, _upload_id, _parts, _actor ->
        :ok
      end)

      expect(Storage, :generate_download_url, fn _object_key, _actor, _opts -> "https://mocked-url.com" end)

      conn = Authentication.put_current_user(conn, user)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/projects/#{account.name}/#{project.name}/previews/complete",
          preview_id: app_build.id,
          multipart_upload_parts: %{
            parts: [],
            upload_id: upload_id
          }
        )

      # Then
      response = json_response(conn, :ok)
      assert response["supported_platforms"] == ["android"]

      assert response["device_url"] ==
               url(~p"/#{account.name}/#{project.name}/previews/#{preview.id}/app.apk?token=install-token")
    end

    test "returns error when project doesn't exist", %{
      conn: conn,
      user: user,
      account: account
    } do
      # Given
      conn = Authentication.put_current_user(conn, user)

      # When
      {_, _, payload} =
        assert_error_sent(:not_found, fn ->
          conn
          |> put_req_header("content-type", "application/json")
          |> post(~p"/api/projects/#{account.name}/non-existing-project/previews/complete",
            preview_id: "preview_id",
            multipart_upload_parts: %{
              parts: [],
              upload_id: "upload-id"
            }
          )
        end)

      # Then
      assert JSON.decode!(payload) == %{
               "message" => "The project tuist/non-existing-project was not found."
             }
    end

    test "returns error when preview doesn't exist", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      # Given
      conn = Authentication.put_current_user(conn, user)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/projects/#{account.name}/#{project.name}/previews/complete",
          preview_id: "01930188-401e-7529-a9e8-84f6c71a406c",
          multipart_upload_parts: %{
            parts: [],
            upload_id: "upload-id"
          }
        )

      # Then
      response = json_response(conn, :not_found)

      assert response["message"] ==
               "Preview not found."
    end

    test "returns forbidden when user is not authorized to create app_build", %{
      conn: conn,
      user: user
    } do
      # Given
      conn = Authentication.put_current_user(conn, user)

      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/projects/#{account.name}/#{project.name}/previews/complete",
          preview_id: "app_build_id",
          multipart_upload_parts: %{
            parts: [],
            upload_id: "upload-id"
          }
        )

      # Then
      response = json_response(conn, :forbidden)

      assert response["message"] ==
               "tuist is not authorized to create preview"
    end
  end

  describe "GET /api/projects/:account_handle/:project_handle/previews/:preview_id" do
    test "omits builds whose upload never completed", %{conn: conn, user: user, project: project, account: account} do
      preview = AppBuildsFixtures.preview_fixture(project: project)
      completed = AppBuildsFixtures.app_build_fixture(preview: preview, type: :ipa)
      AppBuildsFixtures.app_build_fixture(preview: preview, type: :app_bundle, upload_completed: false)
      stub(Storage, :generate_download_url, fn _object_key, _actor, _opts -> "https://url.com" end)

      response =
        conn
        |> Authentication.put_current_user(user)
        |> get(~p"/api/projects/#{account.name}/#{project.name}/previews/#{preview.id}")
        |> json_response(:ok)

      assert Enum.map(response["builds"], & &1["id"]) == [completed.id]
    end

    test "a detached uploader is neither a renamed workspace nor CI", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      uploader = AccountsFixtures.user_fixture()
      preview = AppBuildsFixtures.preview_fixture(project: project, created_by_account_id: uploader.account.id)
      preview |> Ecto.Changeset.change(created_by_user_id: uploader.id, created_from_ci: nil) |> Repo.update!()
      uploader.account |> Ecto.Changeset.change(user_id: nil, name: "renamed-#{uploader.id}") |> Repo.update!()

      response =
        conn
        |> Authentication.put_current_user(user)
        |> get(~p"/api/projects/#{account.name}/#{project.name}/previews/#{preview.id}")
        |> json_response(:ok)

      assert %{"created_by" => nil, "created_from_ci" => false} = response
    end

    test "return preview download URL", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      # Given
      preview =
        AppBuildsFixtures.preview_fixture(
          project: project,
          git_commit_sha: "preview-commit-sha",
          git_branch: "main"
        )

      app_build =
        AppBuildsFixtures.app_build_fixture(preview: preview)

      object_key =
        "#{account.name}/#{project.name}/previews/#{app_build.id}.zip"

      expect(Storage, :generate_download_url, fn ^object_key, _actor, [expires_in: 3600] ->
        "https://url.com"
      end)

      conn = Authentication.put_current_user(conn, user)

      # When
      conn = get(conn, ~p"/api/projects/#{account.name}/#{project.name}/previews/#{preview.id}")

      # Then
      response = json_response(conn, :ok)

      assert response["url"] == "https://url.com"
      assert response["git_branch"] == "main"
      assert response["git_commit_sha"] == "preview-commit-sha"
      assert response["inserted_at"] == DateTime.to_iso8601(preview.inserted_at)

      assert response["created_by"] == %{
               "id" => account.id,
               "handle" => account.name
             }

      assert response["created_from_ci"] == false

      assert Enum.map(
               response["builds"],
               &Map.take(&1, ["id", "url", "type", "supported_platforms"])
             ) == [
               %{
                 "id" => app_build.id,
                 "url" => "https://url.com",
                 "type" => "app_bundle",
                 "supported_platforms" => ["ios"]
               }
             ]
    end

    test "returns not_found when project doesn't exist", %{
      conn: conn,
      user: user,
      account: account
    } do
      # Given
      conn = Authentication.put_current_user(conn, user)

      preview = AppBuildsFixtures.app_build_fixture()

      # When
      {_, _, payload} =
        assert_error_sent(:not_found, fn ->
          get(conn, ~p"/api/projects/#{account.name}/non-existing-project/previews/#{preview.id}")
        end)

      # Then
      assert JSON.decode!(payload) == %{
               "message" => "The project tuist/non-existing-project was not found."
             }
    end

    test "returns bad_request when the id is invalid", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      # Given
      conn = Authentication.put_current_user(conn, user)

      # When
      conn = get(conn, ~p"/api/projects/#{account.name}/#{project.name}/previews/invalid-id")

      # Then
      response = json_response(conn, :bad_request)

      assert response["message"] ==
               "The provided preview ID invalid-id doesn't have a valid format."
    end

    test "returns forbidden when user is not authorized to read preview", %{
      conn: conn,
      user: user
    } do
      # Given
      conn = Authentication.put_current_user(conn, user)

      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)
      project = ProjectsFixtures.project_fixture(account_id: account.id)
      preview = AppBuildsFixtures.app_build_fixture(project: project)

      # When
      conn = get(conn, ~p"/api/projects/#{account.name}/#{project.name}/previews/#{preview.id}")

      # Then
      response = json_response(conn, :forbidden)

      assert response["message"] ==
               "tuist is not authorized to read preview"
    end
  end

  describe "GET /api/projects/:account_handle/:project_handle/previews/tracks" do
    test "lists all project tracks beyond a preview page, excluding untracked builds and other projects", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      tracks = Enum.map(1..25, &"track-#{String.pad_leading(to_string(&1), 2, "0")}")
      Enum.each(tracks, &AppBuildsFixtures.preview_fixture(project: project, track: &1))
      AppBuildsFixtures.preview_fixture(project: project, track: "QA")
      AppBuildsFixtures.preview_fixture(project: project, track: "qa")
      AppBuildsFixtures.preview_fixture(project: project, track: "")
      AppBuildsFixtures.preview_fixture(track: "private-other-project")
      AppBuildsFixtures.preview_fixture(project: project, track: "hidden", bundle_identifier: nil)

      response =
        conn
        |> Authentication.put_current_user(user)
        |> get(~p"/api/projects/#{account.name}/#{project.name}/previews/tracks")
        |> json_response(:ok)

      assert response["total_count"] == 28
      assert Enum.map(response["tracks"], &String.downcase(&1["name"])) == ["qa" | tracks]
      assert hd(response["tracks"])["count"] == 2
      assert Enum.all?(tl(response["tracks"]), &(&1["count"] == 1))
    end

    test "counts only previews the list shows, leaving out ones whose builds never finished uploading", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      completed = AppBuildsFixtures.preview_fixture(project: project, track: "beta")
      AppBuildsFixtures.app_build_fixture(preview: completed)
      unfinished = AppBuildsFixtures.preview_fixture(project: project, track: "beta")
      AppBuildsFixtures.app_build_fixture(preview: unfinished, upload_completed: false)

      response =
        conn
        |> Authentication.put_current_user(user)
        |> get(~p"/api/projects/#{account.name}/#{project.name}/previews/tracks")
        |> json_response(:ok)

      assert response["total_count"] == 1
      assert [%{"name" => "beta", "count" => 1}] = response["tracks"]
    end

    test "returns an empty list when a project has no named tracks", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      AppBuildsFixtures.preview_fixture(project: project, track: "")

      assert conn
             |> Authentication.put_current_user(user)
             |> get(~p"/api/projects/#{account.name}/#{project.name}/previews/tracks")
             |> json_response(:ok) == %{"total_count" => 1, "tracks" => []}
    end

    test "requires preview-read authorization", %{conn: conn, project: project, account: account} do
      other_user = AccountsFixtures.user_fixture()
      AppBuildsFixtures.preview_fixture(project: project, track: "secret")

      response =
        conn
        |> Authentication.put_current_user(other_user)
        |> get(~p"/api/projects/#{account.name}/#{project.name}/previews/tracks")
        |> json_response(:forbidden)

      assert response["message"] =~ "not authorized to read preview"
    end
  end

  describe "GET /api/projects/:account_handle/:project_handle/previews" do
    test "search matches display names before pagination and combines with a track", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      matches =
        Enum.map(1..22, fn _ ->
          AppBuildsFixtures.preview_fixture(project: project, display_name: "Blueprint App", track: "QA")
        end)

      AppBuildsFixtures.preview_fixture(project: project, display_name: "Blueprint App", track: "beta")
      AppBuildsFixtures.preview_fixture(project: project, display_name: "Other App", track: "QA")
      AppBuildsFixtures.preview_fixture(display_name: "Blueprint App", track: "QA")

      response =
        conn
        |> Authentication.put_current_user(user)
        |> get(~p"/api/projects/#{account.name}/#{project.name}/previews", %{
          "search" => "BLUEprint",
          "track" => "qa",
          "page" => 2,
          "page_size" => 20
        })
        |> json_response(:ok)

      assert response["pagination_metadata"]["total_count"] == 22
      assert length(response["previews"]) == 2
      assert Enum.all?(response["previews"], &(&1["id"] in Enum.map(matches, fn preview -> preview.id end)))
    end

    test "search matches full release notes before pagination and combines with a track", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      matches =
        Enum.map(1..22, fn _ ->
          AppBuildsFixtures.preview_fixture(
            project: project,
            display_name: "Atlas",
            track: "QA",
            release_notes: "Build 204\nFix CHECKOUT"
          )
        end)

      AppBuildsFixtures.preview_fixture(project: project, track: "beta", release_notes: "Fix checkout")
      AppBuildsFixtures.preview_fixture(project: project, track: "QA", release_notes: nil)
      AppBuildsFixtures.preview_fixture(track: "QA", release_notes: "Fix checkout")

      response =
        conn
        |> Authentication.put_current_user(user)
        |> get(~p"/api/projects/#{account.name}/#{project.name}/previews", %{
          "search" => "checkout",
          "track" => "qa",
          "page" => 2,
          "page_size" => 20
        })
        |> json_response(:ok)

      assert response["pagination_metadata"]["total_count"] == 22
      assert length(response["previews"]) == 2
      assert Enum.all?(response["previews"], &(&1["id"] in Enum.map(matches, fn preview -> preview.id end)))
    end

    test "search treats wildcard characters literally and an empty search returns all names", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      AppBuildsFixtures.preview_fixture(project: project, display_name: "Build 100%_ready")
      AppBuildsFixtures.preview_fixture(project: project, display_name: "Other App", release_notes: "Build 100%_ready")
      AppBuildsFixtures.preview_fixture(project: project, display_name: "Unrelated", release_notes: "Build 100XXready")
      authenticated = Authentication.put_current_user(conn, user)

      filtered =
        authenticated
        |> get(~p"/api/projects/#{account.name}/#{project.name}/previews", %{"search" => "%_"})
        |> json_response(:ok)

      assert filtered["pagination_metadata"]["total_count"] == 2
      assert Enum.sort(Enum.map(filtered["previews"], & &1["display_name"])) == ["Build 100%_ready", "Other App"]

      unfiltered =
        authenticated
        |> get(~p"/api/projects/#{account.name}/#{project.name}/previews", %{"search" => ""})
        |> json_response(:ok)

      assert unfiltered["pagination_metadata"]["total_count"] == 3
    end

    test "omitting track or sending an empty track returns all tracks", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      untracked = AppBuildsFixtures.preview_fixture(project: project, track: "")
      AppBuildsFixtures.preview_fixture(project: project, track: "beta")
      authenticated_conn = Authentication.put_current_user(conn, user)
      all = authenticated_conn |> get(~p"/api/projects/#{account.name}/#{project.name}/previews") |> json_response(:ok)
      assert all["pagination_metadata"]["total_count"] == 2

      untracked_response =
        authenticated_conn
        |> get(~p"/api/projects/#{account.name}/#{project.name}/previews", %{"track" => ""})
        |> json_response(:ok)

      assert untracked_response["pagination_metadata"]["total_count"] == 2
      assert untracked.id in Enum.map(untracked_response["previews"], & &1["id"])
    end

    test "leaves out previews whose builds never finished uploading, before pagination", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      completed = AppBuildsFixtures.preview_fixture(project: project, inserted_at: ~U[2021-01-01 00:00:00Z])
      AppBuildsFixtures.app_build_fixture(preview: completed)
      unfinished = AppBuildsFixtures.preview_fixture(project: project, inserted_at: ~U[2021-01-02 00:00:00Z])
      AppBuildsFixtures.app_build_fixture(preview: unfinished, upload_completed: false)
      stub(Storage, :generate_download_url, fn _object_key, _actor, _opts -> "https://url.com" end)

      response =
        conn
        |> Authentication.put_current_user(user)
        |> get(~p"/api/projects/#{account.name}/#{project.name}/previews?page_size=1")
        |> json_response(:ok)

      assert [%{"id" => id}] = response["previews"]
      assert id == completed.id
      assert response["pagination_metadata"]["total_count"] == 1
    end

    test "filters tracks before pagination and returns build notes", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      qa = AppBuildsFixtures.preview_fixture(project: project, track: "QA", release_notes: "Test sign-in")
      AppBuildsFixtures.preview_fixture(project: project, track: "beta")
      AppBuildsFixtures.preview_fixture(project: project, track: "")
      AppBuildsFixtures.preview_fixture(track: "QA")

      response =
        conn
        |> Authentication.put_current_user(user)
        |> get(~p"/api/projects/#{account.name}/#{project.name}/previews?track=QA&page_size=1")
        |> json_response(:ok)

      assert [%{"id" => id, "track" => "QA", "release_notes" => "Test sign-in"}] = response["previews"]
      assert id == qa.id
      assert response["pagination_metadata"]["total_count"] == 1
      refute response["pagination_metadata"]["has_next_page"]
    end

    test "lists a single latest preview for a given display name", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      # Given
      _preview_one =
        AppBuildsFixtures.preview_fixture(
          project: project,
          display_name: "App",
          git_commit_sha: "commit-sha-one",
          inserted_at: ~U[2021-01-01 00:00:00Z]
        )

      preview_two =
        AppBuildsFixtures.preview_fixture(
          project: project,
          display_name: "App",
          bundle_identifier: "dev.tuist.app",
          git_branch: "main",
          git_commit_sha: "commit-sha-two",
          inserted_at: ~U[2021-01-01 01:00:00Z]
        )

      app_build_two = AppBuildsFixtures.app_build_fixture(preview: preview_two)

      expect(Storage, :generate_download_url, fn _object_key, _actor, _opts -> "https://mocked-url.com" end)

      _preview_three =
        AppBuildsFixtures.preview_fixture(
          project: project,
          display_name: "App",
          git_branch: "feature-branch",
          git_commit_sha: "commit-sha-three",
          inserted_at: ~U[2021-01-01 02:00:00Z]
        )

      _preview_four =
        AppBuildsFixtures.preview_fixture(
          project: project,
          display_name: "AppTwo",
          git_branch: "main",
          git_commit_sha: "commit-sha-four",
          inserted_at: ~U[2021-01-01 03:00:00Z]
        )

      conn = Authentication.put_current_user(conn, user)

      # When
      conn =
        get(
          conn,
          ~p"/api/projects/#{account.name}/#{project.name}/previews?display_name=App&specifier=latest&page_size=1"
        )

      # Then
      response =
        json_response(conn, :ok)

      assert response["previews"] == [
               %{
                 "id" => preview_two.id,
                 "url" => url(~p"/#{account.name}/#{project.name}/previews/#{preview_two.id}"),
                 "qr_code_url" => url(~p"/#{account.name}/#{project.name}/previews/#{preview_two.id}/qr-code.png"),
                 "icon_url" =>
                   url(~p"/#{account.name}/#{project.name}/previews/#{preview_two.id}/icon.png?token=icon-token"),
                 "device_url" =>
                   "itms-services://?action=download-manifest&url=" <>
                     URI.encode_www_form(
                       url(
                         ~p"/#{account.name}/#{project.name}/previews/#{preview_two.id}/manifest.plist?token=install-token"
                       )
                     ),
                 "bundle_identifier" => "dev.tuist.app",
                 "display_name" => "App",
                 "git_commit_sha" => "commit-sha-two",
                 "git_branch" => "main",
                 "track" => "",
                 "release_notes" => nil,
                 "version" => "1.0.0",
                 "builds" => [
                   %{
                     "id" => app_build_two.id,
                     "type" => "app_bundle",
                     "supported_architectures" => [],
                     "supported_platforms" => ["ios"],
                     "url" => "https://mocked-url.com",
                     "inserted_at" => DateTime.to_iso8601(app_build_two.inserted_at),
                     "binary_id" => nil,
                     "build_version" => nil
                   }
                 ],
                 "supported_platforms" => [],
                 "inserted_at" => DateTime.to_iso8601(preview_two.inserted_at),
                 "created_by" => %{
                   "id" => account.id,
                   "handle" => account.name
                 },
                 "created_from_ci" => false
               }
             ]

      assert response["pagination_metadata"] == %{
               "total_count" => 2,
               "current_page" => 1,
               "page_size" => 1,
               "has_previous_page" => false,
               "has_next_page" => true,
               "total_pages" => 2
             }
    end

    test "lists a single latest preview for a given display name and supported platform", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      # Given
      preview_one =
        AppBuildsFixtures.preview_fixture(
          project: project,
          display_name: "App",
          supported_platforms: [:ios, :macos]
        )

      _preview_two =
        AppBuildsFixtures.preview_fixture(
          project: project,
          display_name: "App",
          bundle_identifier: "dev.tuist.app",
          supported_platforms: [:watchos, :macos]
        )

      conn = Authentication.put_current_user(conn, user)

      # When
      conn =
        get(
          conn,
          ~p"/api/projects/#{account.name}/#{project.name}/previews?display_name=App&specifier=latest&page_size=1&supported_platforms=ios"
        )

      # Then
      response =
        json_response(conn, :ok)

      assert Enum.map(response["previews"], & &1["id"]) == [preview_one.id]
    end

    test "lists no previews when no preview for latest is available", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      # Given
      _preview_one =
        AppBuildsFixtures.preview_fixture(
          project: project,
          display_name: "preview-one",
          inserted_at: ~U[2021-01-01 00:00:00Z],
          git_branch: "feature"
        )

      conn = Authentication.put_current_user(conn, user)

      # When
      conn =
        get(
          conn,
          ~p"/api/projects/#{account.name}/#{project.name}/previews?specifier=latest&page_size=1"
        )

      # Then
      response =
        json_response(conn, :ok)

      assert response["previews"] == []

      assert response["pagination_metadata"] == %{
               "has_next_page" => false,
               "has_previous_page" => false,
               "current_page" => 1,
               "page_size" => 1,
               "total_count" => 0,
               "total_pages" => 0
             }
    end

    test "lists previews with distinct bundle identifiers for the latest specifier", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      # Given — stamped a second apart. Preview timestamps are
      # second-precision and the listing orders on them alone, so
      # fixtures created in the same second tie and come back in
      # whichever order Postgres pleases.
      now = DateTime.truncate(DateTime.utc_now(), :second)

      for {identifier, seconds_ago} <- [
            {"com.bundle.app.one", 40},
            {"com.bundle.app.one", 30},
            {"com.bundle.app.two", 20},
            {"com.bundle.app.two", 10}
          ] do
        AppBuildsFixtures.preview_fixture(
          project: project,
          bundle_identifier: identifier,
          inserted_at: DateTime.add(now, -seconds_ago, :second)
        )
      end

      conn = Authentication.put_current_user(conn, user)

      # When
      conn =
        get(
          conn,
          ~p"/api/projects/#{account.name}/#{project.name}/previews?distinct_field=bundle_identifier&specifier=latest"
        )

      # Then
      response =
        json_response(conn, :ok)

      # One per identifier, which is what distinct_field asks for. Which
      # identifier sorts first is incidental to that.
      assert response["previews"]
             |> Enum.map(& &1["bundle_identifier"])
             |> Enum.sort() == ["com.bundle.app.one", "com.bundle.app.two"]
    end

    test "does not list any previews with distinct bundle identifiers for the latest specifier when the only preview has a nil preview_id",
         %{
           conn: conn,
           user: user,
           project: project,
           account: account
         } do
      # Given
      _command_event_one =
        CommandEventsFixtures.command_event_fixture(
          name: "share",
          project_id: project.id,
          preview_id: nil,
          created_at: ~N[2021-01-01 00:00:00],
          git_branch: "main"
        )

      conn = Authentication.put_current_user(conn, user)

      # When
      conn =
        get(
          conn,
          ~p"/api/projects/#{account.name}/#{project.name}/previews?distinct_field=bundle_identifier&specifier=latest"
        )

      # Then
      response =
        json_response(conn, :ok)

      assert response["previews"] == []
    end

    test "does not list any previews with distinct bundle identifiers for the latest specifier when the only preview has a nil bundle_identifier",
         %{
           conn: conn,
           user: user,
           project: project,
           account: account
         } do
      # Given
      preview_one =
        AppBuildsFixtures.app_build_fixture(
          project: project,
          bundle_identifier: nil
        )

      _command_event_one =
        CommandEventsFixtures.command_event_fixture(
          name: "share",
          project_id: project.id,
          preview_id: preview_one.id,
          created_at: ~N[2021-01-01 00:00:00],
          git_branch: "main"
        )

      conn = Authentication.put_current_user(conn, user)

      # When
      conn =
        get(
          conn,
          ~p"/api/projects/#{account.name}/#{project.name}/previews?distinct_field=bundle_identifier&specifier=latest"
        )

      # Then
      response =
        json_response(conn, :ok)

      assert response["previews"] == []
    end

    test "lists a single preview from feature branch", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      # Given
      preview_one =
        AppBuildsFixtures.preview_fixture(
          project: project,
          display_name: "preview-one",
          git_branch: "feature-branch"
        )

      _preview_two =
        AppBuildsFixtures.preview_fixture(
          project: project,
          display_name: "preview-one",
          git_branch: "main"
        )

      conn = Authentication.put_current_user(conn, user)

      # When
      conn =
        get(
          conn,
          ~p"/api/projects/#{account.name}/#{project.name}/previews?specifier=feature-branch&page_size=1"
        )

      # Then
      response =
        json_response(conn, :ok)

      assert Enum.map(response["previews"], & &1["id"]) == [
               preview_one.id
             ]
    end

    test "lists a single preview for a git commit SHA", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      # Given
      preview_one =
        AppBuildsFixtures.preview_fixture(
          project: project,
          display_name: "preview-one",
          git_commit_sha: "36fa9d5c3cb9f1dd45f194035a665444ea2d316f",
          inserted_at: ~U[2021-01-01 00:00:00Z]
        )

      _preview_two =
        AppBuildsFixtures.preview_fixture(
          project: project,
          display_name: "preview-one",
          git_commit_sha: "a8169b2276adc2a4fb8c41030e5c640541b46ef9",
          inserted_at: ~U[2021-01-01 01:00:00Z]
        )

      conn = Authentication.put_current_user(conn, user)

      # When
      conn =
        get(
          conn,
          ~p"/api/projects/#{account.name}/#{project.name}/previews?specifier=36fa9d5c3cb9f1dd45f194035a665444ea2d316f&page_size=1"
        )

      # Then
      response =
        json_response(conn, :ok)

      assert Enum.map(response["previews"], & &1["id"]) == [
               preview_one.id
             ]
    end

    test "lists previews page by two", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      # Given
      preview_one =
        AppBuildsFixtures.preview_fixture(
          project: project,
          display_name: "preview-one",
          git_commit_sha: "commit-sha-1",
          inserted_at: ~U[2021-01-01 00:00:00Z]
        )

      preview_two =
        AppBuildsFixtures.preview_fixture(
          project: project,
          display_name: "preview-two",
          git_commit_sha: "commit-sha-2",
          inserted_at: ~U[2021-01-01 01:00:00Z]
        )

      preview_three =
        AppBuildsFixtures.preview_fixture(
          project: project,
          display_name: "preview-three",
          git_commit_sha: "commit-sha-3",
          inserted_at: ~U[2021-01-01 02:00:00Z]
        )

      conn = Authentication.put_current_user(conn, user)

      # When
      first_page_conn =
        get(conn, ~p"/api/projects/#{account.name}/#{project.name}/previews?page_size=2")

      second_page_conn =
        get(conn, ~p"/api/projects/#{account.name}/#{project.name}/previews?page_size=2&page=2")

      # Then
      first_page_response =
        json_response(first_page_conn, :ok)

      second_page_response = json_response(second_page_conn, :ok)

      assert Enum.map(first_page_response["previews"], & &1["id"]) == [
               preview_three.id,
               preview_two.id
             ]

      assert Enum.map(second_page_response["previews"], & &1["id"]) == [
               preview_one.id
             ]

      assert first_page_response["pagination_metadata"] == %{
               "total_count" => 3,
               "current_page" => 1,
               "page_size" => 2,
               "total_pages" => 2,
               "has_next_page" => true,
               "has_previous_page" => false
             }

      assert second_page_response["pagination_metadata"] == %{
               "total_count" => 3,
               "current_page" => 2,
               "page_size" => 2,
               "total_pages" => 2,
               "has_next_page" => false,
               "has_previous_page" => true
             }
    end

    test "returns not_found when project doesn't exist", %{
      conn: conn,
      user: user,
      account: account
    } do
      # Given
      conn = Authentication.put_current_user(conn, user)

      # When
      {_, _, payload} =
        assert_error_sent(:not_found, fn ->
          get(
            conn,
            ~p"/api/projects/#{account.name}/non-existing-project/previews?specifier=latest&page_size=1"
          )
        end)

      # Then
      assert JSON.decode!(payload) == %{
               "message" => "The project tuist/non-existing-project was not found."
             }
    end

    test "returns forbidden when user is not authorized to read preview", %{
      conn: conn,
      user: user
    } do
      # Given
      conn = Authentication.put_current_user(conn, user)

      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      # When
      conn =
        get(
          conn,
          ~p"/api/projects/#{account.name}/#{project.name}/previews?specifier=latest&page_size=1"
        )

      # Then
      response = json_response(conn, :forbidden)

      assert response["message"] ==
               "tuist is not authorized to read preview"
    end
  end

  describe "GET /api/projects/:account_handle/:project_handle/previews/latest" do
    test "returns the latest preview on the same track", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      # Given
      binary_id = "550E8400-E29B-41D4-A716-446655440000"
      build_version = "123"

      preview_one =
        AppBuildsFixtures.preview_fixture(
          project: project,
          display_name: "App",
          bundle_identifier: "com.example.app",
          git_branch: "main",
          inserted_at: ~U[2021-01-01 00:00:00Z]
        )

      _app_build_one =
        AppBuildsFixtures.app_build_fixture(preview: preview_one, binary_id: binary_id, build_version: build_version)

      preview_two =
        AppBuildsFixtures.preview_fixture(
          project: project,
          display_name: "App",
          bundle_identifier: "com.example.app",
          git_branch: "main",
          inserted_at: ~U[2021-01-02 00:00:00Z]
        )

      app_build_two = AppBuildsFixtures.app_build_fixture(preview: preview_two)

      expect(Storage, :generate_download_url, fn _object_key, _actor, _opts -> "https://mocked-url.com" end)

      conn = Authentication.put_current_user(conn, user)

      # When
      conn =
        get(
          conn,
          ~p"/api/projects/#{account.name}/#{project.name}/previews/latest?binary_id=#{binary_id}&build_version=#{build_version}"
        )

      # Then
      response = json_response(conn, :ok)

      assert response["preview"]["id"] == preview_two.id
      assert response["preview"]["bundle_identifier"] == "com.example.app"
      assert response["preview"]["git_branch"] == "main"
      assert hd(response["preview"]["builds"])["id"] == app_build_two.id
    end

    test "skips a newer preview whose upload never completed", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      # Given
      binary_id = "550E8400-E29B-41D4-A716-446655440000"

      preview_attrs = [project: project, display_name: "App", bundle_identifier: "com.example.app", git_branch: "main"]
      installed = AppBuildsFixtures.preview_fixture([inserted_at: ~U[2021-01-01 00:00:00Z]] ++ preview_attrs)
      AppBuildsFixtures.app_build_fixture(preview: installed, binary_id: binary_id, build_version: "1")
      completed = AppBuildsFixtures.preview_fixture([inserted_at: ~U[2021-01-02 00:00:00Z]] ++ preview_attrs)
      AppBuildsFixtures.app_build_fixture(preview: completed)
      unfinished = AppBuildsFixtures.preview_fixture([inserted_at: ~U[2021-01-03 00:00:00Z]] ++ preview_attrs)
      AppBuildsFixtures.app_build_fixture(preview: unfinished, upload_completed: false)

      stub(Storage, :generate_download_url, fn _object_key, _actor, _opts -> "https://mocked-url.com" end)

      # When
      conn =
        conn
        |> Authentication.put_current_user(user)
        |> get(~p"/api/projects/#{account.name}/#{project.name}/previews/latest?binary_id=#{binary_id}&build_version=1")

      # Then
      assert json_response(conn, :ok)["preview"]["id"] == completed.id
    end

    test "returns nil when binary_id is not found", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      # Given
      _preview =
        AppBuildsFixtures.preview_fixture(
          project: project,
          display_name: "App",
          bundle_identifier: "com.example.app"
        )

      conn = Authentication.put_current_user(conn, user)

      # When
      conn =
        get(
          conn,
          ~p"/api/projects/#{account.name}/#{project.name}/previews/latest?binary_id=nonexistent-id&build_version=123"
        )

      # Then
      response = json_response(conn, :ok)

      assert response["preview"] == nil
    end

    test "respects git_branch when finding latest preview", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      # Given
      binary_id = "550E8400-E29B-41D4-A716-446655440001"
      build_version = "123"

      preview_main =
        AppBuildsFixtures.preview_fixture(
          project: project,
          display_name: "App",
          bundle_identifier: "com.example.app",
          git_branch: "main",
          inserted_at: ~U[2021-01-01 00:00:00Z]
        )

      _app_build_main =
        AppBuildsFixtures.app_build_fixture(preview: preview_main, binary_id: binary_id, build_version: build_version)

      _preview_feature =
        AppBuildsFixtures.preview_fixture(
          project: project,
          display_name: "App",
          bundle_identifier: "com.example.app",
          git_branch: "feature-branch",
          inserted_at: ~U[2021-01-02 00:00:00Z]
        )

      expect(Storage, :generate_download_url, fn _object_key, _actor, _opts -> "https://mocked-url.com" end)

      conn = Authentication.put_current_user(conn, user)

      # When
      conn =
        get(
          conn,
          ~p"/api/projects/#{account.name}/#{project.name}/previews/latest?binary_id=#{binary_id}&build_version=#{build_version}"
        )

      # Then
      response = json_response(conn, :ok)

      assert response["preview"]["id"] == preview_main.id
      assert response["preview"]["git_branch"] == "main"
    end

    test "returns nil when no preview matches the track", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      # Given
      binary_id = "550E8400-E29B-41D4-A716-446655440002"
      build_version = "123"

      preview =
        AppBuildsFixtures.preview_fixture(
          project: project,
          display_name: "App",
          bundle_identifier: nil,
          git_branch: "main"
        )

      _app_build =
        AppBuildsFixtures.app_build_fixture(preview: preview, binary_id: binary_id, build_version: build_version)

      conn = Authentication.put_current_user(conn, user)

      # When
      conn =
        get(
          conn,
          ~p"/api/projects/#{account.name}/#{project.name}/previews/latest?binary_id=#{binary_id}&build_version=#{build_version}"
        )

      # Then
      response = json_response(conn, :ok)

      assert response["preview"] == nil
    end

    test "returns forbidden when user is not authorized", %{
      conn: conn,
      user: user
    } do
      # Given
      conn = Authentication.put_current_user(conn, user)

      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      # When
      conn =
        get(
          conn,
          ~p"/api/projects/#{account.name}/#{project.name}/previews/latest?binary_id=some-id&build_version=123"
        )

      # Then
      response = json_response(conn, :forbidden)

      assert response["message"] ==
               "tuist is not authorized to read preview"
    end

    test "returns latest preview that has an app build matching the platform of the binary_id", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      # Given
      binary_id = "550E8400-E29B-41D4-A716-446655440003"
      build_version = "123"

      preview_one =
        AppBuildsFixtures.preview_fixture(
          project: project,
          display_name: "App",
          bundle_identifier: "com.example.app",
          git_branch: "main",
          inserted_at: ~U[2021-01-01 00:00:00Z]
        )

      _app_build_one =
        AppBuildsFixtures.app_build_fixture(
          preview: preview_one,
          binary_id: binary_id,
          build_version: build_version,
          supported_platforms: [:ios]
        )

      # This preview has no iOS app build, so it should be skipped
      preview_two =
        AppBuildsFixtures.preview_fixture(
          project: project,
          display_name: "App",
          bundle_identifier: "com.example.app",
          git_branch: "main",
          inserted_at: ~U[2021-01-02 00:00:00Z]
        )

      _app_build_macos_only =
        AppBuildsFixtures.app_build_fixture(
          preview: preview_two,
          supported_platforms: [:macos]
        )

      # This is the latest preview with an iOS app build
      preview_three =
        AppBuildsFixtures.preview_fixture(
          project: project,
          display_name: "App",
          bundle_identifier: "com.example.app",
          git_branch: "main",
          inserted_at: ~U[2021-01-03 00:00:00Z]
        )

      _app_build_ios =
        AppBuildsFixtures.app_build_fixture(
          preview: preview_three,
          supported_platforms: [:ios]
        )

      stub(Storage, :generate_download_url, fn _object_key, _actor, _opts -> "https://mocked-url.com" end)

      conn = Authentication.put_current_user(conn, user)

      # When
      conn =
        get(
          conn,
          ~p"/api/projects/#{account.name}/#{project.name}/previews/latest?binary_id=#{binary_id}&build_version=#{build_version}"
        )

      # Then
      response = json_response(conn, :ok)

      # Should return preview_three (latest with iOS build), skipping preview_two (no iOS build)
      assert response["preview"]["id"] == preview_three.id
    end
  end

  describe "POST /api/projects/:account_handle/:project_handle/previews/:preview_id/icons" do
    test "return preview icon upload URL", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      # Given
      preview = AppBuildsFixtures.preview_fixture(project: project)

      object_key =
        "#{account.name}/#{project.name}/previews/#{preview.id}/icon.png"

      expect(Storage, :generate_upload_url, fn ^object_key, _actor, [expires_in: 3600] ->
        "https://url.com"
      end)

      conn = Authentication.put_current_user(conn, user)

      # When
      conn =
        post(conn, ~p"/api/projects/#{account.name}/#{project.name}/previews/#{preview.id}/icons")

      # Then
      response = json_response(conn, :ok)

      assert response["url"] == "https://url.com"
    end

    test "returns not_found when project doesn't exist", %{
      conn: conn,
      user: user,
      account: account
    } do
      # Given
      conn = Authentication.put_current_user(conn, user)

      preview = AppBuildsFixtures.app_build_fixture()

      # When
      {_, _, payload} =
        assert_error_sent(:not_found, fn ->
          post(
            conn,
            ~p"/api/projects/#{account.name}/non-existing-project/previews/#{preview.id}/icons"
          )
        end)

      # Then
      assert JSON.decode!(payload) == %{
               "message" => "The project tuist/non-existing-project was not found."
             }
    end

    test "returns forbidden when user is not authorized to read preview", %{
      conn: conn,
      user: user
    } do
      # Given
      conn = Authentication.put_current_user(conn, user)

      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)
      project = ProjectsFixtures.project_fixture(account_id: account.id)
      preview = AppBuildsFixtures.app_build_fixture(project: project)

      # When
      conn =
        post(conn, ~p"/api/projects/#{account.name}/#{project.name}/previews/#{preview.id}/icons")

      # Then
      response = json_response(conn, :forbidden)

      assert response["message"] ==
               "tuist is not authorized to create preview"
    end
  end

  describe "DELETE /api/projects/:account_handle/:project_handle/previews/:preview_id" do
    test "deletes a preview successfully", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      # Given
      preview = AppBuildsFixtures.preview_fixture(project: project, created_by_account: account)
      conn = Authentication.put_current_user(conn, user)

      # When
      conn =
        delete(conn, ~p"/api/projects/#{account.name}/#{project.name}/previews/#{preview.id}")

      # Then
      assert conn.status == 204

      assert Repo.get(Preview, preview.id) == nil
    end

    test "returns not_found when preview doesn't exist", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      # Given
      conn = Authentication.put_current_user(conn, user)
      non_existing_id = "00000000-0000-0000-0000-000000000000"

      # When
      conn =
        delete(
          conn,
          ~p"/api/projects/#{account.name}/#{project.name}/previews/#{non_existing_id}"
        )

      # Then
      response = json_response(conn, :not_found)
      assert response["message"] == "Preview not found."
    end

    test "returns forbidden when user is not authorized to delete preview", %{
      conn: conn,
      user: user
    } do
      # Given
      conn = Authentication.put_current_user(conn, user)

      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)
      project = ProjectsFixtures.project_fixture(account_id: account.id)
      preview = AppBuildsFixtures.preview_fixture(project: project)

      # When
      conn =
        delete(conn, ~p"/api/projects/#{account.name}/#{project.name}/previews/#{preview.id}")

      # Then
      response = json_response(conn, :forbidden)

      assert response["message"] ==
               "tuist is not authorized to delete preview"
    end

    test "returns not_found and does not delete the preview when it belongs to a different project", %{
      conn: conn,
      user: user,
      project: project,
      account: account
    } do
      # Given
      other_account = Accounts.get_account_from_organization(AccountsFixtures.organization_fixture())

      other_project = ProjectsFixtures.project_fixture(account_id: other_account.id)
      other_preview = AppBuildsFixtures.preview_fixture(project: other_project)
      conn = Authentication.put_current_user(conn, user)

      # When
      conn =
        delete(
          conn,
          ~p"/api/projects/#{account.name}/#{project.name}/previews/#{other_preview.id}"
        )

      # Then
      response = json_response(conn, :not_found)
      assert response["message"] == "Preview not found."
      assert Repo.get(Preview, other_preview.id)
    end
  end

  describe "previews of remote builds of a public project" do
    setup %{account: account} do
      project = ProjectsFixtures.project_fixture(account_id: account.id, visibility: :public, preload: [:account])
      preview = AppBuildsFixtures.remote_build_preview_fixture(project: project, track: "wip")

      AppBuildsFixtures.app_build_fixture(
        preview: preview,
        supported_platforms: [:ios],
        binary_id: "REMOTE",
        build_version: "1"
      )

      stub(Storage, :generate_download_url, fn _object_key, _actor, _opts -> "https://storage.tuist.dev/app.zip" end)

      %{
        project: project,
        preview: preview,
        base_path: "/api/projects/#{account.name}/#{project.name}/previews",
        outsider: AccountsFixtures.user_fixture()
      }
    end

    test "are left out of every read of a signed-in outsider", %{
      conn: conn,
      outsider: outsider,
      preview: preview,
      base_path: base_path
    } do
      conn = Authentication.put_current_user(conn, outsider)

      assert %{"previews" => [], "pagination_metadata" => %{"total_count" => 0}} =
               conn |> get(base_path) |> json_response(:ok)

      assert conn |> get("#{base_path}/tracks") |> json_response(:ok) == %{"total_count" => 0, "tracks" => []}

      assert conn |> get("#{base_path}/latest?binary_id=REMOTE&build_version=1") |> json_response(:ok) ==
               %{"preview" => nil}

      assert conn |> get("#{base_path}/#{preview.id}") |> json_response(:not_found) ==
               %{"message" => "Preview not found."}
    end

    test "are served to members and to account tokens that read previews", %{
      conn: conn,
      user: user,
      account: account,
      preview: %{id: id},
      base_path: base_path
    } do
      {:ok, {_token, value}} =
        Accounts.create_account_token(%{
          account: account,
          scopes: ["project:previews:read"],
          name: "previews",
          all_projects: true
        })

      for conn <- [
            Authentication.put_current_user(conn, user),
            put_req_header(conn, "authorization", "Bearer " <> value)
          ] do
        assert %{"previews" => [%{"id" => ^id}]} = conn |> get(base_path) |> json_response(:ok)

        assert %{"total_count" => 1, "tracks" => [%{"name" => "wip"}]} =
                 conn |> get("#{base_path}/tracks") |> json_response(:ok)

        assert %{"preview" => %{"id" => ^id}} =
                 conn |> get("#{base_path}/latest?binary_id=REMOTE&build_version=1") |> json_response(:ok)

        assert %{"id" => ^id} = conn |> get("#{base_path}/#{id}") |> json_response(:ok)
      end
    end

    # The upload would otherwise vanish for the project's other readers.
    test "never take in a shared upload of the same version", %{
      conn: conn,
      user: user,
      project: project,
      preview: preview,
      base_path: base_path
    } do
      stub(Storage, :multipart_start, fn _object_key, _actor -> {:ok, "upload-id"} end)

      response =
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> post("#{base_path}/start",
          type: "app_bundle",
          display_name: preview.display_name,
          bundle_identifier: preview.bundle_identifier,
          version: preview.version,
          track: preview.track,
          supported_platforms: ["ios"]
        )
        |> json_response(:ok)

      {:ok, build} = AppBuilds.app_build_by_id(response["data"]["app_build_id"], project_id: project.id)
      refute build.preview_id == preview.id
    end
  end
end
