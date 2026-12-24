defmodule Tuist.MCP.Components.Tools.GenerationAndCacheToolsTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  import ExUnit.CaptureLog

  alias Tuist.Accounts.Account
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Accounts.User
  alias Tuist.CommandEvents
  alias Tuist.MCP.Components.Tools.GetCacheRun
  alias Tuist.MCP.Components.Tools.GetGeneration
  alias Tuist.MCP.Components.Tools.GetRun
  alias Tuist.MCP.Components.Tools.ListCacheRuns
  alias Tuist.MCP.Components.Tools.ListGenerations
  alias Tuist.MCP.Components.Tools.ListXcodeModuleCacheTargets
  alias Tuist.MCP.Tool
  alias Tuist.Projects
  alias Tuist.Projects.Project
  alias Tuist.Storage
  alias Tuist.Xcode

  describe "list_generations" do
    test "returns paginated generations" do
      stub(Projects, :get_project_by_account_and_project_handles, fn "acme", "app" ->
        %{id: 1, account: %{name: "acme"}, name: "app"}
      end)

      stub(Tuist.Authorization, :authorize, fn _action, _subject, _project -> :ok end)

      stub(CommandEvents, :list_command_events, fn _attrs ->
        {[
           %{
             id: "gen-1",
             name: "generate",
             duration: 5000,
             status: 0,
             tuist_version: "4.0.0",
             swift_version: "5.10",
             macos_version: "14.0",
             is_ci: false,
             git_branch: "main",
             git_commit_sha: "abc123",
             git_ref: nil,
             command_arguments: nil,
             cacheable_targets: ["App", "Core"],
             local_cache_target_hits: ["Core"],
             remote_cache_target_hits: [],
             created_at: ~N[2025-01-01 12:00:00],
             user_account_name: nil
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

      conn = %Plug.Conn{assigns: %{}}

      assert %{"content" => [%{"text" => json}]} =
               ListGenerations.call(conn, %{
                 "account_handle" => "acme",
                 "project_handle" => "app"
               })

      data = JSON.decode!(json)
      assert length(data["generations"]) == 1
      assert hd(data["generations"])["id"] == "gen-1"
      assert hd(data["generations"])["status"] == "success"
      assert hd(data["generations"])["cacheable_targets"] == ["App", "Core"]
    end
  end

  describe "get_generation" do
    test "returns generation details" do
      stub(CommandEvents, :get_command_event_by_id, fn "gen-1" ->
        {:ok,
         %{
           id: "gen-1",
           name: "generate",
           project_id: 1,
           duration: 5000,
           status: 0,
           tuist_version: "4.0.0",
           swift_version: "5.10",
           macos_version: "14.0",
           is_ci: false,
           git_branch: "main",
           git_commit_sha: "abc123",
           git_ref: nil,
           command_arguments: nil,
           cacheable_targets: ["App"],
           local_cache_target_hits: [],
           remote_cache_target_hits: [],
           created_at: ~N[2025-01-01 12:00:00]
         }}
      end)

      stub(Projects, :get_project_by_id, fn 1 ->
        %{id: 1, account: %{name: "acme"}, name: "app"}
      end)

      stub(Tuist.Authorization, :authorize, fn _action, _subject, _project -> :ok end)

      stub(Storage, :generate_download_url, fn object_key, %{name: "acme"}, opts ->
        assert Keyword.fetch!(opts, :expires_in) == 900
        "https://storage.test/#{object_key}"
      end)

      conn = %Plug.Conn{assigns: %{current_user: %User{id: 7}}}

      assert %{"content" => [%{"text" => json}]} =
               GetGeneration.call(conn, %{"generation_id" => "gen-1"})

      data = JSON.decode!(json)
      assert data["id"] == "gen-1"
      assert data["status"] == "success"
      assert data["session_url"] == "https://storage.test/acme/app/runs/gen-1/session.zip"
    end

    test "rejects non-generate events" do
      stub(CommandEvents, :get_command_event_by_id, fn "cache-1" ->
        {:ok, %{id: "cache-1", name: "cache", project_id: 1}}
      end)

      conn = %Plug.Conn{assigns: %{}}

      assert %{"content" => [%{"type" => "text", "text" => text}], "isError" => true} =
               GetGeneration.call(conn, %{"generation_id" => "cache-1"})

      assert text =~ "Generation not found"
    end

    test "accepts a dashboard URL in place of the generation ID" do
      generation_id = "38338b32-3437-42e4-bc01-f048d6d3368f"

      stub(CommandEvents, :get_command_event_by_id, fn ^generation_id ->
        {:ok,
         %{
           id: generation_id,
           name: "generate",
           project_id: 1,
           duration: 5000,
           status: 0,
           tuist_version: "4.0.0",
           swift_version: "5.10",
           macos_version: "14.0",
           is_ci: false,
           git_branch: "main",
           git_commit_sha: "abc123",
           git_ref: nil,
           command_arguments: nil,
           cacheable_targets: ["App"],
           local_cache_target_hits: [],
           remote_cache_target_hits: [],
           created_at: ~N[2025-01-01 12:00:00]
         }}
      end)

      stub(Projects, :get_project_by_id, fn 1 -> %{id: 1, account: %{name: "acme"}, name: "app"} end)
      stub(Tuist.Authorization, :authorize, fn _action, _subject, _project -> :ok end)

      conn = %Plug.Conn{assigns: %{current_user: %User{id: 7}}}

      assert %{"content" => [%{"text" => json}]} =
               GetGeneration.call(conn, %{
                 "generation_id" => "https://tuist.dev/acme/app/runs/#{generation_id}"
               })

      assert JSON.decode!(json)["id"] == generation_id
    end
  end

  describe "list_cache_runs" do
    test "returns paginated cache runs" do
      stub(Projects, :get_project_by_account_and_project_handles, fn "acme", "app" ->
        %{id: 1, account: %{name: "acme"}, name: "app"}
      end)

      stub(Tuist.Authorization, :authorize, fn _action, _subject, _project -> :ok end)

      stub(CommandEvents, :list_command_events, fn _attrs ->
        {[
           %{
             id: "cr-1",
             name: "cache",
             duration: 3000,
             status: 0,
             tuist_version: "4.0.0",
             swift_version: "5.10",
             macos_version: "14.0",
             is_ci: true,
             git_branch: "main",
             git_commit_sha: "def456",
             git_ref: nil,
             command_arguments: "warm",
             cacheable_targets: ["App", "Core", "UI"],
             local_cache_target_hits: ["Core"],
             remote_cache_target_hits: ["UI"],
             created_at: ~N[2025-01-01 12:00:00],
             user_account_name: nil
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

      conn = %Plug.Conn{assigns: %{}}

      assert %{"content" => [%{"text" => json}]} =
               ListCacheRuns.call(conn, %{
                 "account_handle" => "acme",
                 "project_handle" => "app"
               })

      data = JSON.decode!(json)
      assert length(data["cache_runs"]) == 1
      assert hd(data["cache_runs"])["id"] == "cr-1"
    end
  end

  describe "get_cache_run" do
    test "returns cache run details" do
      stub(CommandEvents, :get_command_event_by_id, fn "cr-1" ->
        {:ok,
         %{
           id: "cr-1",
           name: "cache",
           project_id: 1,
           duration: 3000,
           status: 0,
           tuist_version: "4.0.0",
           swift_version: "5.10",
           macos_version: "14.0",
           is_ci: true,
           git_branch: "main",
           git_commit_sha: "def456",
           git_ref: nil,
           command_arguments: "warm",
           cacheable_targets: ["App"],
           local_cache_target_hits: [],
           remote_cache_target_hits: [],
           created_at: ~N[2025-01-01 12:00:00]
         }}
      end)

      stub(Projects, :get_project_by_id, fn 1 ->
        %{id: 1, account: %{name: "acme"}, name: "app"}
      end)

      stub(Tuist.Authorization, :authorize, fn _action, _subject, _project -> :ok end)

      stub(Storage, :generate_download_url, fn object_key, %{name: "acme"}, opts ->
        assert Keyword.fetch!(opts, :expires_in) == 900
        "https://storage.test/#{object_key}"
      end)

      conn = %Plug.Conn{assigns: %{current_user: %User{id: 7}}}

      assert %{"content" => [%{"text" => json}]} =
               GetCacheRun.call(conn, %{"cache_run_id" => "cr-1"})

      data = JSON.decode!(json)
      assert data["id"] == "cr-1"
      assert data["command_arguments"] == "warm"
      assert data["session_url"] == "https://storage.test/acme/app/runs/cr-1/session.zip"
    end
  end

  describe "get_run" do
    test "returns a test command event without a linked test run, resolved from a dashboard URL" do
      run_id = "0b6e5f1c-3d2a-4c8e-9f7b-1a2b3c4d5e6f"

      stub(CommandEvents, :get_command_event_by_id, fn ^run_id ->
        {:ok,
         %{
           id: run_id,
           name: "test",
           subcommand: nil,
           project_id: 1,
           duration: 3000,
           status: :failure,
           tuist_version: "4.0.0",
           is_ci: true,
           git_branch: "gh-readonly-queue/main/pr-1",
           git_commit_sha: "def456",
           git_ref: nil,
           command_arguments: "test App",
           test_run_id: nil,
           build_run_id: nil,
           created_at: ~N[2025-01-01 12:00:00]
         }}
      end)

      stub(Projects, :get_project_by_id, fn 1 ->
        %{id: 1, account: %{name: "acme"}, name: "app"}
      end)

      stub(Tuist.Authorization, :authorize, fn _action, _subject, _project -> :ok end)

      stub(Storage, :generate_download_url, fn object_key, %{name: "acme"}, opts ->
        assert Keyword.fetch!(opts, :expires_in) == 900
        "https://storage.test/#{object_key}"
      end)

      conn = %Plug.Conn{assigns: %{current_user: %User{id: 7}}}

      assert %{"content" => [%{"text" => json}]} =
               GetRun.call(conn, %{"run_id" => "https://tuist.dev/acme/app/runs/#{run_id}"})

      data = JSON.decode!(json)
      assert data["name"] == "test"
      assert data["status"] == "failure"
      assert data["test_run_id"] == nil
      assert data["session_url"] == "https://storage.test/acme/app/runs/#{run_id}/session.zip"
    end

    test "does not return a URL when the caller cannot read the project's runs" do
      stub(CommandEvents, :get_command_event_by_id, fn "run-1" ->
        {:ok, %{id: "run-1", name: "build", project_id: 1}}
      end)

      stub(Projects, :get_project_by_id, fn 1 ->
        %{id: 1, account: %{name: "acme"}, name: "app"}
      end)

      stub(Tuist.Authorization, :authorize, fn _action, _subject, _project -> {:error, :forbidden} end)
      reject(&Storage.generate_download_url/3)

      conn = %Plug.Conn{assigns: %{}}

      assert %{"isError" => true} = GetRun.call(conn, %{"run_id" => "run-1"})
    end
  end

  describe "session archive links" do
    setup do
      Logger.put_module_level(Tool, :info)
      on_exit(fn -> Logger.delete_module_level(Tool) end)

      stub(Projects, :get_project_by_id, fn 1 -> %{id: 1, account: %{name: "acme"}, name: "app"} end)
      stub(Storage, :generate_download_url, fn _key, _account, _opts -> "https://storage.test/signed-link" end)
      :ok
    end

    for {tool, tool_name, event_name, id_param} <- [
          {GetRun, "get_run", "build", "run_id"},
          {GetGeneration, "get_generation", "generate", "generation_id"},
          {GetCacheRun, "get_cache_run", "cache", "cache_run_id"}
        ] do
      test "#{tool_name} logs who got a link to which run, but not the link" do
        stub_event(unquote(event_name))
        stub(Tuist.Authorization, :authorize, fn _action, _subject, _project -> :ok end)

        for {assigns, actor} <- [
              {%{current_user: %User{id: 7}}, "user 7"},
              {%{
                 current_subject: %AuthenticatedAccount{
                   account: %Account{id: 9},
                   scopes: ["mcp"],
                   issued_by: %User{id: 8}
                 }
               }, "account token (exchanged) of account 9 issued by user 8"},
              {%{current_project: %Project{id: 1}}, "project token of project 1"}
            ] do
          log =
            capture_log([level: :info], fn ->
              unquote(tool).call(%Plug.Conn{assigns: assigns}, %{unquote(id_param) => "event-1"})
            end)

          assert log =~
                   "mcp: #{unquote(tool_name)} issued a session archive link for run event-1 of acme/app to #{actor}\n"

          refute log =~ "signed-link"
        end
      end
    end

    test "logs nothing when the caller gets no link" do
      stub_event("build")

      stub(Tuist.Authorization, :authorize, fn
        :run_read_session, _subject, _project -> {:error, :forbidden}
        _action, _subject, _project -> :ok
      end)

      log =
        capture_log([level: :info], fn ->
          GetRun.call(%Plug.Conn{assigns: %{current_user: %User{id: 6}}}, %{"run_id" => "event-1"})
        end)

      refute log =~ "to user 6"
    end

    defp stub_event(name) do
      stub(CommandEvents, :get_command_event_by_id, fn "event-1" ->
        {:ok,
         %{
           id: "event-1",
           name: name,
           subcommand: nil,
           project_id: 1,
           duration: 3000,
           status: 0,
           tuist_version: "4.0.0",
           swift_version: "5.10",
           macos_version: "14.0",
           is_ci: true,
           git_branch: "main",
           git_commit_sha: "def456",
           git_ref: nil,
           command_arguments: nil,
           cacheable_targets: [],
           local_cache_target_hits: [],
           remote_cache_target_hits: [],
           test_run_id: nil,
           build_run_id: nil,
           created_at: ~N[2025-01-01 12:00:00]
         }}
      end)
    end
  end

  describe "session_url for callers who can read the run but aren't project members" do
    for {tool, event_name, id_param} <- [
          {GetRun, "build", "run_id"},
          {GetGeneration, "generate", "generation_id"},
          {GetCacheRun, "cache", "cache_run_id"}
        ] do
      test "#{inspect(tool)} returns null" do
        stub(CommandEvents, :get_command_event_by_id, fn "event-1" ->
          {:ok,
           %{
             id: "event-1",
             name: unquote(event_name),
             subcommand: nil,
             project_id: 1,
             duration: 3000,
             status: 0,
             tuist_version: "4.0.0",
             swift_version: "5.10",
             macos_version: "14.0",
             is_ci: true,
             git_branch: "main",
             git_commit_sha: "def456",
             git_ref: nil,
             command_arguments: nil,
             cacheable_targets: [],
             local_cache_target_hits: [],
             remote_cache_target_hits: [],
             test_run_id: nil,
             build_run_id: nil,
             created_at: ~N[2025-01-01 12:00:00]
           }}
        end)

        stub(Projects, :get_project_by_id, fn 1 ->
          %{id: 1, account: %{name: "acme"}, name: "app"}
        end)

        stub(Tuist.Authorization, :authorize, fn
          :run_read_session, _subject, _project -> {:error, :forbidden}
          _action, _subject, _project -> :ok
        end)

        reject(&Storage.generate_download_url/3)

        conn = %Plug.Conn{assigns: %{}}

        assert %{"content" => [%{"text" => json}]} =
                 unquote(tool).call(conn, %{unquote(id_param) => "event-1"})

        data = JSON.decode!(json)
        assert data["id"] == "event-1"
        assert Map.has_key?(data, "session_url")
        assert data["session_url"] == nil
      end
    end
  end

  describe "list_xcode_module_cache_targets" do
    test "returns module cache targets with subhashes" do
      stub(CommandEvents, :get_command_event_by_id, fn "gen-1" ->
        {:ok,
         %{
           id: "gen-1",
           name: "generate",
           project_id: 1,
           created_at: ~N[2025-01-01 12:00:00]
         }}
      end)

      stub(Projects, :get_project_by_id, fn 1 ->
        %{id: 1, account: %{name: "acme"}, name: "app"}
      end)

      stub(Tuist.Authorization, :authorize, fn _action, _subject, _project -> :ok end)

      stub(Xcode, :binary_cache_analytics, fn _event, _flop_params ->
        {%{
           cacheable_targets: [
             %{
               name: "App",
               binary_cache_hit: :miss,
               binary_cache_hash: "hash-abc",
               product: "App.app",
               bundle_id: "com.example.app",
               product_name: "App",
               external_hash: "",
               sources_hash: "src-hash",
               resources_hash: "res-hash",
               copy_files_hash: "",
               core_data_models_hash: "",
               target_scripts_hash: "",
               environment_hash: "",
               headers_hash: "",
               deployment_target_hash: "",
               info_plist_hash: "",
               entitlements_hash: "",
               dependencies_hash: "dep-hash",
               project_settings_hash: "",
               target_settings_hash: "",
               buildable_folders_hash: "",
               additional_hashing_inputs_hash: "additional-inputs-hash",
               destinations: ["iphone"],
               additional_strings: []
             }
           ]
         },
         %{
           has_next_page?: false,
           has_previous_page?: false,
           total_count: 1,
           total_pages: 1,
           current_page: 1,
           page_size: 20
         }}
      end)

      conn = %Plug.Conn{assigns: %{}}

      assert %{"content" => [%{"text" => json}]} =
               ListXcodeModuleCacheTargets.call(conn, %{"run_id" => "gen-1"})

      data = JSON.decode!(json)
      assert length(data["targets"]) == 1
      target = hd(data["targets"])
      assert target["name"] == "App"
      assert target["cache_status"] == "miss"
      assert target["cache_hash"] == "hash-abc"
      assert target["subhashes"]["sources"] == "src-hash"
      assert target["subhashes"]["dependencies"] == "dep-hash"
      assert target["subhashes"]["additional_hashing_inputs"] == "additional-inputs-hash"
      refute Map.has_key?(target["subhashes"], "headers")
    end
  end
end
