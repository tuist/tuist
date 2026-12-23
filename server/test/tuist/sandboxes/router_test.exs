defmodule Tuist.Sandboxes.RouterTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  import ExUnit.CaptureLog
  import TuistTestSupport.Fixtures.AccountsFixtures
  import TuistTestSupport.Fixtures.SandboxesFixtures

  alias Tuist.Environment
  alias Tuist.GitHub
  alias Tuist.Repo
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.AgentSession
  alias Tuist.Sandboxes.Anthropic.Client
  alias Tuist.Sandboxes.Anthropic.ControlPlane
  alias Tuist.Sandboxes.Capacity
  alias Tuist.Sandboxes.EgressPolicies
  alias Tuist.Sandboxes.Nodes
  alias Tuist.Sandboxes.Router
  alias Tuist.Sandboxes.Sandbox
  alias Tuist.VCS

  setup do
    account = account_fixture()

    agent_environment =
      agent_environment_fixture(
        account: account,
        anthropic_environment_id: "env_router",
        environment_key: "sk-ant-router",
        max_idle_seconds: 45
      )

    %{account: account, agent_environment: agent_environment}
  end

  defp work_item(session_id, work_id \\ "work_1") do
    %{
      "id" => work_id,
      "type" => "work",
      "data" => %{"id" => session_id, "type" => "session"},
      "secret" => "work-secret",
      "state" => "starting"
    }
  end

  test "creates a sandbox for a new session and starts the worker with the session credentials", %{
    account: account,
    agent_environment: agent_environment
  } do
    stub(Environment, :anthropic_api_url_override, fn -> nil end)
    expect(Capacity, :place, fn %{template: "default"} -> {:ok, "node-a"} end)
    expect(Nodes, :call, fn "node-a", "create", _args, _opts -> {:ok, %{"boot_ms" => 100}} end)

    expect(Nodes, :call, fn "node-a", "start_worker", %{sandbox_id: sandbox_id, env: env, work_id: "work_1"}, _opts ->
      assert %Sandbox{residency_work_id: "work_1", residency_epoch: 1, state: :running} = Repo.get(Sandbox, sandbox_id)

      assert env == %{
               "ANTHROPIC_SESSION_ID" => "session_1",
               "ANTHROPIC_WORK_ID" => "work_1",
               "ANTHROPIC_ENVIRONMENT_ID" => "env_router",
               "ANTHROPIC_ENVIRONMENT_KEY" => "sk-ant-router",
               "ANTHROPIC_WORK_SECRET" => "work-secret",
               "SBX_MAX_IDLE" => "45s"
             }

      {:ok, %{"pid" => 42}}
    end)

    reject(&Client.stop/4)

    assert :ok = Router.dispatch(agent_environment, work_item("session_1"))

    assert %Sandbox{
             account_id: account_id,
             anthropic_session_id: "session_1",
             residency_work_id: "work_1",
             node_name: "node-a"
           } = Sandboxes.get_sandbox_for_session(agent_environment.id, "session_1")

    assert account_id == account.id
  end

  describe "the account's default egress policy" do
    setup %{account: account} do
      {:ok, policy} =
        EgressPolicies.create(account.id, %{name: "ci", egress: %{"domains" => ["pypi.org"]}, default: true})

      stub(Environment, :anthropic_api_url_override, fn -> nil end)
      stub(Capacity, :place, fn _ -> {:ok, "node-a"} end)
      test = self()

      stub(Nodes, :call, fn
        "node-a", "create", args, _opts ->
          send(test, {:egress, args[:egress]})
          {:ok, %{}}

        "node-a", _op, _args, _opts ->
          {:ok, %{}}
      end)

      %{policy: policy}
    end

    test "covers a session, which still reaches its own agent's hosts", %{
      account: account,
      agent_environment: managed,
      policy: policy
    } do
      assert {:ok, sandbox, true} = Router.find_or_create_sandbox(managed, "session_1")
      assert sandbox.egress_policy_id == policy.id
      assert_received {:egress, %{domains: domains}}
      assert "pypi.org" in domains and "api.anthropic.com" in domains
      refute "github.com" in domains

      gemini = agent_environment_fixture(account: account, kind: :gemini_managed_agents)
      assert {:ok, _sandbox, true} = Router.find_or_create_sandbox(gemini, "session_2")
      assert_received {:egress, %{domains: domains}}
      assert "generativelanguage.googleapis.com" in domains
      refute "api.anthropic.com" in domains
    end

    test "gives way to the policy the environment chose", %{account: account, agent_environment: agent_environment} do
      {:ok, chosen} = EgressPolicies.create(account.id, %{name: "claude", egress: %{"domains" => ["hex.pm"]}})
      {:ok, agent_environment} = Sandboxes.update_agent_environment(agent_environment, %{egress_policy_id: chosen.id})

      assert {:ok, sandbox, true} = Router.find_or_create_sandbox(agent_environment, "session_1")
      assert sandbox.egress_policy_id == chosen.id
      assert_received {:egress, %{domains: domains}}
      assert "hex.pm" in domains and "api.anthropic.com" in domains
      refute "pypi.org" in domains
    end

    test "opens github.com to a session that names a GitHub repository", %{agent_environment: agent_environment} do
      stub(Sandboxes, :exec, fn _, _, _ -> {:ok, %{exit_code: 0, stdout: "", stderr: ""}} end)

      for {url, session_id, expected} <- [
            {"https://github.com/tuist/tuist", "session_1", true},
            {"https://github.com.evil.example/tuist/tuist", "session_2", false}
          ] do
        item = put_in(work_item(session_id), ["data", "metadata"], %{"repository_url" => url})
        assert :ok = Router.dispatch(agent_environment, item)
        assert_received {:egress, %{domains: domains}}
        assert "github.com" in domains == expected
        refute "github.com.evil.example" in domains
      end
    end
  end

  test "adds ANTHROPIC_BASE_URL when the API URL is overridden", %{agent_environment: agent_environment} do
    stub(Environment, :anthropic_api_url_override, fn -> "http://anthropic.test" end)
    expect(Capacity, :place, fn _ -> {:ok, "node-a"} end)
    expect(Nodes, :call, fn "node-a", "create", _args, _opts -> {:ok, %{}} end)

    expect(Nodes, :call, fn "node-a", "start_worker", %{env: env}, _opts ->
      assert env["ANTHROPIC_BASE_URL"] == "http://anthropic.test"
      {:ok, %{}}
    end)

    assert :ok = Router.dispatch(agent_environment, work_item("session_2"))
  end

  test "resumes the session's paused sandbox instead of creating one", %{
    account: account,
    agent_environment: agent_environment
  } do
    node_visible()

    sandbox =
      sandbox_fixture(
        account: account,
        agent_environment_id: agent_environment.id,
        anthropic_session_id: "session_3",
        state: :paused,
        node_name: "node-b",
        residency_epoch: 6
      )

    sandbox_id = sandbox.id
    reject(&Capacity.place/1)
    expect(Nodes, :call, fn "node-b", "resume", %{sandbox_id: ^sandbox_id}, _opts -> {:ok, %{"restore_ms" => 50}} end)
    expect(Nodes, :call, fn "node-b", "start_worker", %{sandbox_id: ^sandbox_id}, _opts -> {:ok, %{}} end)

    assert :ok = Router.dispatch(agent_environment, work_item("session_3", "work_7"))

    assert %Sandbox{state: :running, residency_work_id: "work_7", residency_epoch: 7} = Repo.reload!(sandbox)
  end

  test "restores the session's archived sandbox instead of replacing it", %{
    account: account,
    agent_environment: agent_environment
  } do
    sandbox =
      sandbox_fixture(
        account: account,
        agent_environment_id: agent_environment.id,
        anthropic_session_id: "session_archived",
        state: :archived,
        node_name: nil,
        paused_at: DateTime.add(DateTime.utc_now(), -30, :hour),
        archive_key: "sandbox-archives/#{account.id}/x/y.sbxa",
        archive_bytes: 1024,
        archive_sha256: "abc123",
        archived_at: DateTime.add(DateTime.utc_now(), -5, :hour)
      )

    sandbox_id = sandbox.id
    stub(Tuist.Storage, :generate_download_url, fn _key, _account, _opts -> "https://s3/get" end)
    stub(Tuist.Storage, :delete_object, fn _key, _account -> :ok end)

    expect(Capacity, :place, fn %Sandbox{id: ^sandbox_id, state: :creating} = placed ->
      Repo.update!(Sandbox.update_changeset(placed, %{node_name: "node-a"}))
      {:ok, "node-a"}
    end)

    expect(Nodes, :call, fn "node-a",
                            "create",
                            %{sandbox_id: ^sandbox_id, from_archive: %{url: "https://s3/get"}},
                            _opts ->
      {:ok, %{}}
    end)

    expect(Nodes, :call, fn "node-a", "start_worker", %{sandbox_id: ^sandbox_id}, _opts -> {:ok, %{}} end)

    assert :ok = Router.dispatch(agent_environment, work_item("session_archived", "work_8"))

    assert %Sandbox{state: :running, node_name: "node-a", residency_work_id: "work_8"} = Repo.reload!(sandbox)
  end

  test "replaces an errored sandbox for the session", %{account: account, agent_environment: agent_environment} do
    dead =
      sandbox_fixture(
        account: account,
        agent_environment_id: agent_environment.id,
        anthropic_session_id: "session_4",
        state: :error,
        node_name: "node-b"
      )

    dead_id = dead.id
    expect(Nodes, :call, fn "node-b", "delete", %{sandbox_id: ^dead_id}, _opts -> {:ok, %{}} end)
    expect(Capacity, :place, fn _ -> {:ok, "node-a"} end)
    expect(Nodes, :call, fn "node-a", "create", _args, _opts -> {:ok, %{}} end)
    expect(Nodes, :call, fn "node-a", "start_worker", _args, _opts -> {:ok, %{}} end)

    assert :ok = Router.dispatch(agent_environment, work_item("session_4"))

    assert Repo.get(Sandbox, dead_id) == nil

    assert %Sandbox{state: :running, node_name: "node-a"} =
             Sandboxes.get_sandbox_for_session(agent_environment.id, "session_4")
  end

  test "releases the work item when no node can host the sandbox", %{agent_environment: agent_environment} do
    expect(Capacity, :place, fn _ -> {:error, :no_node} end)
    expect(Client, :stop, fn "env_router", "sk-ant-router", "work_1", true -> {:ok, %{"state" => "stopped"}} end)

    assert {:error, :no_node} = Router.dispatch(agent_environment, work_item("session_5"))
    assert %Sandbox{state: :error} = Sandboxes.get_sandbox_for_session(agent_environment.id, "session_5")
  end

  test "ends the residency and releases the work item when the worker fails to start", %{
    account: account,
    agent_environment: agent_environment
  } do
    sandbox =
      sandbox_fixture(
        account: account,
        agent_environment_id: agent_environment.id,
        anthropic_session_id: "session_6",
        state: :running,
        node_name: "node-b",
        residency_epoch: 0
      )

    expect(Nodes, :call, fn "node-b", "start_worker", _args, _opts -> {:error, "vsock connect refused"} end)
    expect(Client, :stop, fn "env_router", "sk-ant-router", "work_1", true -> {:ok, %{}} end)

    assert {:error, "vsock connect refused"} = Router.dispatch(agent_environment, work_item("session_6"))
    assert %Sandbox{residency_work_id: nil, residency_epoch: 2} = Repo.reload!(sandbox)
  end

  test "releases a work item without a session", %{agent_environment: agent_environment} do
    expect(Client, :stop, fn "env_router", "sk-ant-router", "work_x", true -> {:ok, %{}} end)
    assert {:error, :malformed_work_item} = Router.dispatch(agent_environment, %{"id" => "work_x", "data" => %{}})
  end

  describe "repository staging" do
    @git "/usr/bin/git"

    setup do
      stub(Environment, :anthropic_api_url_override, fn -> nil end)
      :ok
    end

    test "clones the agent session's repository into the new sandbox before the worker starts and binds the sandbox",
         %{account: account, agent_environment: agent_environment} do
      agent_session =
        agent_session_fixture(
          account: account,
          agent_environment: agent_environment,
          anthropic_session_id: "session_repo",
          repository_url: "https://github.com/tuist/tuist.git",
          repository_ref: "main"
        )

      expect(VCS, :get_github_app_installation_for_account, fn _account_id -> {:error, :not_found} end)
      expect(Capacity, :place, fn _ -> {:ok, "node-a"} end)
      expect(Nodes, :call, fn "node-a", "create", _args, _opts -> {:ok, %{}} end)

      expect(Nodes, :call, fn "node-a", "exec", args, _opts ->
        assert args.cmd == [
                 @git,
                 "clone",
                 "--filter=blob:none",
                 "--branch",
                 "main",
                 "https://github.com/tuist/tuist.git",
                 "/workspace/tuist"
               ]

        assert args.timeout_ms == 90_000
        assert args.env == %{"GIT_TERMINAL_PROMPT" => "0"}
        {:ok, %{"exit_code" => 0}}
      end)

      expect(Nodes, :call, fn "node-a", "start_worker", _args, _opts -> {:ok, %{}} end)

      assert :ok = Router.dispatch(agent_environment, work_item("session_repo"))

      %Sandbox{id: sandbox_id} = Sandboxes.get_sandbox_for_session(agent_environment.id, "session_repo")
      assert %AgentSession{sandbox_id: ^sandbox_id} = Repo.reload!(agent_session)
    end

    test "a macOS environment's first turn clones under the macOS workspace and starts the worker even after CI closed the grant",
         %{account: account} do
      agent_environment =
        agent_environment_fixture(
          account: account,
          anthropic_environment_id: "env_mac",
          environment_key: "sk-ant-mac",
          platform: :darwin,
          template: "macos",
          vcpus: 8,
          memory_mb: 8192
        )

      agent_session_fixture(
        account: account,
        agent_environment: agent_environment,
        anthropic_session_id: "session_mac",
        repository_url: "https://gitlab.com/acme/app.git"
      )

      expect(Capacity, :place, fn %Sandbox{platform: :darwin, template: "macos", vcpus: 8, memory_mb: 8192} ->
        {:ok, "mac-a"}
      end)

      expect(Nodes, :call, fn "mac-a", "create", _args, _opts -> {:ok, %{"boot_ms" => 19_000}} end)
      # CI closed the host's grant while the VM booted; the VM already holds its slot.
      stub(Capacity, :admit_turn, fn _sandbox, _fun -> {:error, :no_capacity} end)

      expect(Nodes, :call, fn "mac-a", "exec", args, _opts ->
        assert args.cmd == [
                 @git,
                 "clone",
                 "--filter=blob:none",
                 "https://gitlab.com/acme/app.git",
                 "/Users/runner/work/app"
               ]

        {:ok, %{"exit_code" => 0}}
      end)

      expect(Nodes, :call, fn "mac-a", "start_worker", %{env: env}, _opts ->
        assert env["SBX_WORKDIR"] == "/Users/runner/work"
        assert env["ANTHROPIC_SESSION_ID"] == "session_mac"
        {:ok, %{}}
      end)

      reject(&Client.stop/4)

      assert :ok = Router.dispatch(agent_environment, work_item("session_mac"))

      assert %Sandbox{platform: :darwin, node_name: "mac-a", residency_work_id: "work_1"} =
               Sandboxes.get_sandbox_for_session(agent_environment.id, "session_mac")
    end

    test "a Linux environment runs a session on macOS when its metadata asks for it", %{
      agent_environment: agent_environment
    } do
      agent_environment = Repo.update!(Ecto.Changeset.change(agent_environment, anthropic_api_key: "sk-ant-api"))

      expect(ControlPlane, :get_session, fn {:api_key, "sk-ant-api"}, "session_meta_mac" ->
        {:ok, %{"id" => "session_meta_mac", "metadata" => %{"tuist_platform" => "macos"}}}
      end)

      expect(Capacity, :place, fn %Sandbox{platform: :darwin, template: "macos", vcpus: 8, memory_mb: 8192} ->
        {:ok, "mac-a"}
      end)

      expect(Nodes, :call, fn "mac-a", "create", _args, _opts -> {:ok, %{}} end)

      expect(Nodes, :call, fn "mac-a", "start_worker", %{env: env}, _opts ->
        assert env["SBX_WORKDIR"] == "/Users/runner/work"
        {:ok, %{}}
      end)

      assert :ok = Router.dispatch(agent_environment, work_item("session_meta_mac"))

      assert %Sandbox{platform: :darwin, node_name: "mac-a"} =
               Sandboxes.get_sandbox_for_session(agent_environment.id, "session_meta_mac")
    end

    test "the platform on the agent session row wins over the session metadata", %{
      account: account,
      agent_environment: agent_environment
    } do
      agent_session_fixture(
        account: account,
        agent_environment: agent_environment,
        anthropic_session_id: "session_row_mac",
        platform: :darwin
      )

      reject(&ControlPlane.get_session/2)

      assert {:ok,
              %{platform: :darwin, template: "macos", vcpus: 8, memory_mb: 8192, anthropic_environment_id: "env_router"}} =
               Router.session_environment(agent_environment, work_item("session_row_mac"))
    end

    test "a session keeps the platform of the sandbox it already has", %{
      account: account,
      agent_environment: agent_environment
    } do
      sandbox_fixture(
        account: account,
        agent_environment_id: agent_environment.id,
        anthropic_session_id: "session_linux",
        node_name: "node-a"
      )

      reject(&ControlPlane.get_session/2)
      assert Router.session_environment(agent_environment, work_item("session_linux")) == {:ok, agent_environment}
    end

    test "a new macOS session boots the Xcode its row, else its metadata, else the environment names", %{
      account: account,
      agent_environment: agent_environment
    } do
      stub(Environment, :macos_sandbox_xcode_versions, fn -> ["26.6", "26.1.1", "27.0"] end)

      agent_environment =
        Repo.update!(
          Ecto.Changeset.change(agent_environment,
            platform: :darwin,
            template: "macos-xcode-27-0",
            xcode_version: "27.0",
            anthropic_api_key: "sk-ant-api"
          )
        )

      agent_session_fixture(
        account: account,
        agent_environment: agent_environment,
        anthropic_session_id: "session_row_xcode",
        platform: :darwin,
        xcode_version: "26.6"
      )

      stub(ControlPlane, :get_session, fn _credential, session_id ->
        case session_id do
          "session_meta_xcode" -> {:ok, %{"metadata" => %{"tuist_xcode_version" => "26.1.1"}}}
          _ -> {:ok, %{"metadata" => %{"tuist_platform" => ""}}}
        end
      end)

      assert {:ok, %{template: "macos-xcode-26-6", xcode_version: "26.6"}} =
               Router.session_environment(agent_environment, work_item("session_row_xcode"))

      assert {:ok, %{template: "macos-xcode-26-1-1", xcode_version: "26.1.1"}} =
               Router.session_environment(agent_environment, work_item("session_meta_xcode"))

      assert {:ok, %{template: "macos-xcode-27-0"}} =
               Router.session_environment(agent_environment, work_item("session_env_xcode"))
    end

    test "a Linux environment's session that names an Xcode runs on macOS with it, not the default", %{
      agent_environment: agent_environment
    } do
      stub(Environment, :macos_sandbox_xcode_versions, fn -> ["26.6", "26.1.1"] end)
      agent_environment = Repo.update!(Ecto.Changeset.change(agent_environment, anthropic_api_key: "sk-ant-api"))

      expect(ControlPlane, :get_session, fn _credential, "session_linux_xcode" ->
        {:ok, %{"metadata" => %{"tuist_xcode_version" => "26.1.1"}}}
      end)

      assert {:ok, %{platform: :darwin, template: "macos-xcode-26-1-1", vcpus: 8}} =
               Router.session_environment(agent_environment, work_item("session_linux_xcode"))
    end

    test "a failed metadata read holds a macOS environment's item instead of booting its Xcode", %{
      agent_environment: agent_environment
    } do
      macos =
        Repo.update!(
          Ecto.Changeset.change(agent_environment, platform: :darwin, template: "macos", anthropic_api_key: "sk-ant-api")
        )

      stub(ControlPlane, :get_session, fn _credential, _session_id -> {:error, %{status: 503, message: "down"}} end)

      capture_log(fn ->
        assert {:error, :session_metadata_unavailable} =
                 Router.session_environment(macos, work_item("session_unreadable"))

        assert {:error, :session_metadata_unavailable} = Router.admission(macos, work_item("session_unreadable"))

        linux = Repo.update!(Ecto.Changeset.change(agent_environment, anthropic_api_key: "sk-ant-api"))
        assert {:ok, ^linux} = Router.session_environment(linux, work_item("session_unreadable"))
      end)
    end

    test "a session asking for an unserved Xcode is admitted, then stopped without a sandbox", %{
      agent_environment: agent_environment
    } do
      stub(Environment, :macos_sandbox_xcode_versions, fn -> ["26.6", "26.1.1"] end)
      agent_environment = Repo.update!(Ecto.Changeset.change(agent_environment, anthropic_api_key: "sk-ant-api"))

      stub(ControlPlane, :get_session, fn _credential, "session_old_xcode" ->
        {:ok, %{"metadata" => %{"tuist_platform" => "macos", "tuist_xcode_version" => "15.4"}}}
      end)

      reject(&Capacity.place/1)
      expect(Client, :stop, fn "env_router", "sk-ant-router", "work_1", true -> {:ok, %{}} end)

      assert :ok = Router.admission(agent_environment, work_item("session_old_xcode"))

      log =
        capture_log(fn ->
          assert {:error, {:unserved_xcode_version, "15.4"}} =
                   Router.dispatch(agent_environment, work_item("session_old_xcode"))
        end)

      assert log =~ "Served: 26.6, 26.1.1"
      assert Sandboxes.get_sandbox_for_session(agent_environment.id, "session_old_xcode") == nil
    end

    test "clones private github.com repositories with a repository-scoped token passed only through git's environment",
         %{
           account: account,
           agent_environment: agent_environment
         } do
      agent_session_fixture(
        account: account,
        agent_environment: agent_environment,
        anthropic_session_id: "session_private",
        repository_url: "https://github.com/tuist/private.git"
      )

      account_id = account.id
      installation = %{installation_id: "123", account_id: account_id}
      expect(VCS, :get_github_app_installation_for_account, fn ^account_id -> {:ok, installation} end)

      expect(GitHub.App, :create_scoped_installation_token, fn ^installation, ["private"], %{contents: "read"} ->
        {:ok, %{token: "ghs_secret_token", expires_at: DateTime.utc_now()}}
      end)

      expect(Capacity, :place, fn _ -> {:ok, "node-a"} end)
      expect(Nodes, :call, fn "node-a", "create", _args, _opts -> {:ok, %{}} end)

      expect(Nodes, :call, fn "node-a", "exec", args, opts ->
        assert args.cmd == [
                 @git,
                 "clone",
                 "--filter=blob:none",
                 "https://github.com/tuist/private.git",
                 "/workspace/private"
               ]

        assert args.env == %{
                 "GIT_TERMINAL_PROMPT" => "0",
                 "GIT_CONFIG_COUNT" => "1",
                 "GIT_CONFIG_KEY_0" => "http.https://github.com/.extraheader",
                 "GIT_CONFIG_VALUE_0" => "AUTHORIZATION: basic " <> Base.encode64("x-access-token:ghs_secret_token")
               }

        opts[:on_stream].({:stderr, "fatal: authentication failed with token ghs_secret_token\n"})

        {:ok, %{"exit_code" => 128}}
      end)

      expect(Nodes, :call, fn "node-a", "start_worker", _args, _opts -> {:ok, %{}} end)

      log = capture_log(fn -> assert :ok = Router.dispatch(agent_environment, work_item("session_private")) end)

      assert log =~ "repository clone failed"
      refute log =~ "ghs_secret_token"
    end

    test "checks a commit sha out after cloning", %{account: account, agent_environment: agent_environment} do
      sha = String.duplicate("a", 40)

      agent_session_fixture(
        account: account,
        agent_environment: agent_environment,
        anthropic_session_id: "session_sha",
        repository_url: "https://github.com/tuist/tuist",
        repository_ref: sha
      )

      expect(VCS, :get_github_app_installation_for_account, fn _account_id -> {:error, :not_found} end)
      expect(Capacity, :place, fn _ -> {:ok, "node-a"} end)
      expect(Nodes, :call, fn "node-a", "create", _args, _opts -> {:ok, %{}} end)

      expect(Nodes, :call, fn "node-a", "exec", args, _opts ->
        assert args.cmd == [@git, "clone", "--filter=blob:none", "https://github.com/tuist/tuist", "/workspace/tuist"]
        {:ok, %{"exit_code" => 0}}
      end)

      expect(Nodes, :call, fn "node-a", "exec", args, _opts ->
        assert args.cmd == [@git, "-C", "/workspace/tuist", "checkout", sha]
        assert args.timeout_ms == 60_000
        {:ok, %{"exit_code" => 0}}
      end)

      expect(Nodes, :call, fn "node-a", "start_worker", _args, _opts -> {:ok, %{}} end)

      assert :ok = Router.dispatch(agent_environment, work_item("session_sha"))
    end

    test "starts the worker even when the clone times out", %{account: account, agent_environment: agent_environment} do
      agent_session_fixture(
        account: account,
        agent_environment: agent_environment,
        anthropic_session_id: "session_timeout",
        repository_url: "https://gitlab.com/acme/app.git"
      )

      reject(&VCS.get_github_app_installation_for_account/1)
      expect(Capacity, :place, fn _ -> {:ok, "node-a"} end)
      expect(Nodes, :call, fn "node-a", "create", _args, _opts -> {:ok, %{}} end)
      expect(Nodes, :call, fn "node-a", "exec", _args, _opts -> {:error, :timeout} end)

      expect(Nodes, :call, fn "node-a", "start_worker", %{sandbox_id: sandbox_id}, _opts ->
        assert %Sandbox{residency_work_id: "work_1"} = Repo.get(Sandbox, sandbox_id)
        {:ok, %{}}
      end)

      log = capture_log(fn -> assert :ok = Router.dispatch(agent_environment, work_item("session_timeout")) end)
      assert log =~ "repository clone failed"
    end

    test "clones a github.com repository named only in session metadata without the account's credentials", %{
      agent_environment: agent_environment
    } do
      item =
        put_in(work_item("session_meta_private"), ["data", "metadata"], %{
          "repository_url" => "https://github.com/tuist/private.git"
        })

      reject(&VCS.get_github_app_installation_for_account/1)
      reject(&GitHub.App.create_scoped_installation_token/4)
      expect(Capacity, :place, fn _ -> {:ok, "node-a"} end)
      expect(Nodes, :call, fn "node-a", "create", _args, _opts -> {:ok, %{}} end)

      expect(Nodes, :call, fn "node-a", "exec", args, _opts ->
        assert args.cmd == [
                 @git,
                 "clone",
                 "--filter=blob:none",
                 "https://github.com/tuist/private.git",
                 "/workspace/private"
               ]

        assert args.env == %{"GIT_TERMINAL_PROMPT" => "0"}
        {:ok, %{"exit_code" => 0}}
      end)

      expect(Nodes, :call, fn "node-a", "start_worker", _args, _opts -> {:ok, %{}} end)

      assert :ok = Router.dispatch(agent_environment, item)
    end

    test "falls back to the work item's metadata when no agent session row exists", %{
      agent_environment: agent_environment
    } do
      item =
        put_in(work_item("session_meta"), ["data", "metadata"], %{
          "repository_url" => "https://gitlab.com/acme/app.git",
          "repository_ref" => ""
        })

      reject(&VCS.get_github_app_installation_for_account/1)
      expect(Capacity, :place, fn _ -> {:ok, "node-a"} end)
      expect(Nodes, :call, fn "node-a", "create", _args, _opts -> {:ok, %{}} end)

      expect(Nodes, :call, fn "node-a", "exec", args, _opts ->
        assert args.cmd == [@git, "clone", "--filter=blob:none", "https://gitlab.com/acme/app.git", "/workspace/app"]
        {:ok, %{"exit_code" => 0}}
      end)

      expect(Nodes, :call, fn "node-a", "start_worker", _args, _opts -> {:ok, %{}} end)

      assert :ok = Router.dispatch(agent_environment, item)
    end

    test "binds the sandbox without touching git when the session has no repository", %{
      account: account,
      agent_environment: agent_environment
    } do
      agent_session =
        agent_session_fixture(
          account: account,
          agent_environment: agent_environment,
          anthropic_session_id: "session_bare"
        )

      expect(Capacity, :place, fn _ -> {:ok, "node-a"} end)
      expect(Nodes, :call, fn "node-a", "create", _args, _opts -> {:ok, %{}} end)
      expect(Nodes, :call, fn "node-a", "start_worker", _args, _opts -> {:ok, %{}} end)

      assert :ok = Router.dispatch(agent_environment, work_item("session_bare"))

      %Sandbox{id: sandbox_id} = Sandboxes.get_sandbox_for_session(agent_environment.id, "session_bare")
      assert %AgentSession{sandbox_id: ^sandbox_id} = Repo.reload!(agent_session)
    end
  end

  # Resume admission budgets only a node it can see, so these tests, which
  # mock the node's commands, make it visible with nothing to budget against.
  defp node_visible, do: stub(Nodes, :await_lookup, fn _node -> {:ok, self(), %{}} end)
end
