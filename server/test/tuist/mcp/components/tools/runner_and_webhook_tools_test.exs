defmodule Tuist.MCP.Components.Tools.RunnerAndWebhookToolsTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  alias Tuist.Accounts
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Checks.Run
  alias Tuist.Docs.CLI
  alias Tuist.GitHub.Client
  alias Tuist.MCP.Components.Tools.CreateRunnerProfile
  alias Tuist.MCP.Components.Tools.DeleteRunnerProfile
  alias Tuist.MCP.Components.Tools.GetRunnerCatalog
  alias Tuist.MCP.Components.Tools.GetRunnerJob
  alias Tuist.MCP.Components.Tools.GetWebhookEndpoint
  alias Tuist.MCP.Components.Tools.ListRunnerJobLogs
  alias Tuist.MCP.Components.Tools.ListRunnerJobMetrics
  alias Tuist.MCP.Components.Tools.ListRunnerJobs
  alias Tuist.MCP.Components.Tools.ListRunnerJobSteps
  alias Tuist.MCP.Components.Tools.ListRunnerProfiles
  alias Tuist.MCP.Components.Tools.ListWebhookEndpoints
  alias Tuist.MCP.Components.Tools.StartRemoteBuild
  alias Tuist.MCP.Components.Tools.UpdateRunnerProfile
  alias Tuist.Repo
  alias Tuist.Runners.Allowance
  alias Tuist.Runners.APIJobs
  alias Tuist.Runners.Dispatch
  alias Tuist.Runners.JobMetrics
  alias Tuist.Runners.Jobs
  alias Tuist.Runners.Profile
  alias Tuist.Runners.Profiles
  alias Tuist.Runners.RemoteBuilds.RemoteBuild
  alias Tuist.Sandboxes.RepositorySetups
  alias Tuist.Webhooks
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  describe "list_runner_jobs" do
    test "uses the runner permission and account-scoped query" do
      account = %{id: 1, name: "acme"}
      job = runner_job_fixture()

      stub(Accounts, :get_account_by_handle, fn "acme" -> account end)
      stub(Tuist.Authorization, :authorize, fn :runners_read, :subject, ^account -> :ok end)
      stub(Jobs, :count_for_account, fn 1, [] -> 1 end)
      stub(Jobs, :list_for_account, fn 1, [limit: 20, offset: 0] -> [job] end)

      conn = %Plug.Conn{assigns: %{current_subject: :subject}}

      assert %{"content" => [%{"type" => "text", "text" => text}]} =
               ListRunnerJobs.call(conn, %{"account_handle" => "acme"})

      assert %{"jobs" => [%{"workflow_job_id" => 42, "repository" => "acme/app"}]} = JSON.decode!(text)

      refute JSON.decode!(text)["jobs"] |> hd() |> Map.has_key?("fleet_name")
      refute JSON.decode!(text)["jobs"] |> hd() |> Map.has_key?("pod_name")
      refute JSON.decode!(text)["jobs"] |> hd() |> Map.has_key?("runner_name")
    end
  end

  describe "get_runner_job" do
    test "uses the account-scoped job lookup" do
      account = %{id: 1, name: "acme"}

      stub(Accounts, :get_account_by_handle, fn "acme" -> account end)
      stub(Tuist.Authorization, :authorize, fn :runners_read, :subject, ^account -> :ok end)
      stub(Jobs, :get_for_account, fn 1, 42 -> {:ok, runner_job_fixture()} end)

      conn = %Plug.Conn{assigns: %{current_subject: :subject}}

      assert %{"content" => [%{"type" => "text", "text" => text}]} =
               GetRunnerJob.call(conn, %{"account_handle" => "acme", "workflow_job_id" => 42})

      assert %{"workflow_job_id" => 42, "out_of_memory" => nil, "waiting_for_concurrency_limit" => false} =
               JSON.decode!(text)
    end

    test "says what the job's machine stopped for running out of memory" do
      account = %{id: 1, name: "acme"}

      stub(Accounts, :get_account_by_handle, fn "acme" -> account end)
      stub(Tuist.Authorization, :authorize, fn :runners_read, :subject, ^account -> :ok end)
      stub(Jobs, :get_for_account, fn 1, 920_201 -> {:ok, %{runner_job_fixture() | workflow_job_id: 920_201}} end)

      :ok =
        JobMetrics.record(920_201, 1, [
          %{
            timestamp: 1_750_000_015.0,
            oom_kill_count: 2,
            oom_victim_process: "node",
            oom_victim_memory_bytes: 3_000_000_000
          }
        ])

      conn = %Plug.Conn{assigns: %{current_subject: :subject}}

      assert %{"content" => [%{"type" => "text", "text" => text}]} =
               GetRunnerJob.call(conn, %{"account_handle" => "acme", "workflow_job_id" => 920_201})

      assert %{
               "kill_count" => 2,
               "victim" => %{"process" => "node", "container" => nil, "image" => nil},
               "description" => description
             } = JSON.decode!(text)["out_of_memory"]

      assert description =~ "The last one was node, which was using 3.0 GB, outside any container."
      refute description =~ "JVM"
    end

    test "rejects malformed arguments before querying runner data" do
      conn = %Plug.Conn{assigns: %{current_subject: :subject}}

      assert %{
               "content" => [%{"type" => "text", "text" => "Arguments do not match the tool schema."}],
               "isError" => true
             } =
               GetRunnerJob.call(conn, %{"account_handle" => "acme", "workflow_job_id" => "42"})
    end
  end

  describe "a public account's remote builds and checks" do
    test "are readable by its members only, through every job tool" do
      user = AccountsFixtures.user_fixture(preload: [:account])
      {:ok, account} = Accounts.update_account_visibility(user.account, :public)
      outsider = AccountsFixtures.user_fixture()

      project =
        ProjectsFixtures.project_fixture(
          account_id: account.id,
          vcs_connection: [repository_full_handle: "acme/app"]
        )

      stub(Allowance, :exhausted?, fn _ -> false end)
      stub(RepositorySetups, :config, fn _, _, :remote -> {:ok, nil} end)
      stub(Client, :get_repository, fn _, _ -> {:error, :unavailable} end)

      stub(Dispatch, :resolve_dispatch_target, fn _, [label] ->
        {:ok, %{pool_name: "pool-macos", requested_dispatch_label: label, platform: :macos, vcpus: 6, memory_gb: 14}}
      end)

      Repo.insert!(%Profile{
        account_id: account.id,
        name: "remote-macos",
        platform: :macos,
        vcpus: 6,
        memory_gb: 14,
        xcode_version: "27.1"
      })

      {:ok, job, :created} =
        Tuist.Runners.RemoteBuilds.create(project, %{
          action: "build",
          scheme: "App",
          commit_sha: String.duplicate("a", 40)
        })

      {:ok, planning, :created} =
        APIJobs.create_job(account, %{
          profile: "remote-macos",
          repository_url: "https://github.com/acme/app.git",
          commit_sha: String.duplicate("a", 40),
          script: "true"
        })

      Repo.insert!(%Run{
        account_id: account.id,
        repository: "acme/app",
        idempotency_key: "key",
        event: "manual",
        ref: "refs/heads/main",
        revision: String.duplicate("a", 40),
        definition_revision: String.duplicate("a", 40),
        plan_workflow_job_id: planning.workflow_job_id
      })

      for %{workflow_job_id: id} <- [job, planning],
          arguments = %{"account_handle" => account.name, "workflow_job_id" => id},
          tool <- [GetRunnerJob, ListRunnerJobSteps, ListRunnerJobMetrics, ListRunnerJobLogs] do
        assert %{"isError" => true, "content" => [%{"text" => "Runner job not found: " <> _}]} =
                 tool.call(%Plug.Conn{assigns: %{current_user: outsider}}, arguments)

        refute Map.has_key?(tool.call(%Plug.Conn{assigns: %{current_user: user}}, arguments), "isError")
      end
    end
  end

  describe "webhook endpoint tools" do
    test "use the same administrative account permission as the dashboard and never return the signing secret" do
      account = %{id: 1, name: "acme"}
      endpoint = webhook_endpoint_fixture()

      stub(Accounts, :get_account_by_handle, fn "acme" -> account end)
      stub(Tuist.Authorization, :authorize, fn :account_webhooks_update, :subject, ^account -> :ok end)
      stub(Webhooks, :list_endpoints, fn 1 -> [endpoint] end)

      conn = %Plug.Conn{assigns: %{current_subject: :subject}}

      assert %{"content" => [%{"type" => "text", "text" => text}]} =
               ListWebhookEndpoints.call(conn, %{"account_handle" => "acme"})

      refute inspect(JSON.decode!(text)) =~ "plaintext-signing-secret"
    end

    test "scopes an endpoint identifier to the authorized account" do
      account = %{id: 1, name: "acme"}
      endpoint = webhook_endpoint_fixture()

      stub(Accounts, :get_account_by_handle, fn "acme" -> account end)
      stub(Tuist.Authorization, :authorize, fn :account_webhooks_update, :subject, ^account -> :ok end)
      stub(Webhooks, :get_account_endpoint, fn "0d574fe6-8908-4c8f-9413-b1d54a4aa465", 1 -> {:ok, endpoint} end)

      conn = %Plug.Conn{assigns: %{current_subject: :subject}}

      assert %{"content" => [%{"type" => "text", "text" => text}]} =
               GetWebhookEndpoint.call(conn, %{
                 "account_handle" => "acme",
                 "webhook_endpoint_id" => "0d574fe6-8908-4c8f-9413-b1d54a4aa465"
               })

      assert JSON.decode!(text)["id"] == "0d574fe6-8908-4c8f-9413-b1d54a4aa465"
    end

    test "rejects an invalid endpoint identifier before the database lookup" do
      conn = %Plug.Conn{assigns: %{current_subject: :subject}}

      assert %{
               "content" => [%{"type" => "text", "text" => "Webhook endpoint identifier must be a UUID."}],
               "isError" => true
             } =
               GetWebhookEndpoint.call(conn, %{
                 "account_handle" => "acme",
                 "webhook_endpoint_id" => "https://tuist.dev/acme/webhooks"
               })
    end
  end

  describe "runner profile tools" do
    setup do
      account = AccountsFixtures.organization_fixture(preload: [:account]).account
      account_id = account.id

      stub(Tuist.Authorization, :authorize, fn action, :subject, %{id: ^account_id}
                                               when action in [:runners_update, :runners_read] ->
        :ok
      end)

      %{account: account, conn: %Plug.Conn{assigns: %{current_subject: :subject}}}
    end

    test "list and update cache branches with the administrative account permission", %{account: account, conn: conn} do
      profile =
        Repo.insert!(%Profile{account_id: account.id, name: "ci", platform: :linux, vcpus: 7, memory_gb: 13})

      assert %{"content" => [%{"text" => text}]} =
               ListRunnerProfiles.call(conn, %{"account_handle" => account.name})

      assert %{
               "name" => "ci",
               "runs_on_label" => "tuist-ci",
               "cache_writer_all_branches" => true,
               "cache_writer_default_branch" => true,
               "cache_writer_branches" => []
             } = Enum.find(JSON.decode!(text)["profiles"], &(&1["name"] == "ci"))

      arguments = %{"account_handle" => account.name, "profile_name" => "ci"}

      assert %{"content" => [%{"text" => text}]} =
               UpdateRunnerProfile.call(
                 conn,
                 Map.merge(arguments, %{
                   "cache_writer_all_branches" => false,
                   "cache_writer_default_branch" => false,
                   "cache_writer_branches" => ["develop", "release/*"]
                 })
               )

      assert %{
               "cache_writer_all_branches" => false,
               "cache_writer_default_branch" => false,
               "cache_writer_branches" => ["develop", "release/*"]
             } = JSON.decode!(text)

      assert %{
               cache_writer_all_branches: false,
               cache_writer_default_branch: false,
               cache_writer_branches: ["develop", "release/*"]
             } = Repo.get!(Profile, profile.id)

      assert %{"content" => [%{"text" => text}]} =
               UpdateRunnerProfile.call(conn, Map.put(arguments, "cache_writer_branches", []))

      assert %{"cache_writer_default_branch" => false, "cache_writer_branches" => []} = JSON.decode!(text)

      assert %{"content" => [%{"text" => text}]} =
               UpdateRunnerProfile.call(conn, Map.put(arguments, "cache_writer_default_branch", true))

      assert %{"cache_writer_default_branch" => true, "cache_writer_branches" => []} = JSON.decode!(text)

      assert %{
               "isError" => true,
               "content" => [%{"text" => "cache_writer_branches must be branch names, optionally with * wildcards."}]
             } = UpdateRunnerProfile.call(conn, Map.put(arguments, "cache_writer_branches", ["a b"]))

      assert %{"isError" => true, "content" => [%{"text" => "The runner profile was not found."}]} =
               UpdateRunnerProfile.call(conn, %{
                 "account_handle" => account.name,
                 "profile_name" => "missing",
                 "cache_writer_branches" => ["main"]
               })

      assert UpdateRunnerProfile.annotations().destructiveHint
    end

    test "lists the shapes and Xcode versions profiles can use", %{account: account, conn: conn} do
      stub(Tuist.Authorization, :authorize, fn _action, :subject, _account -> :ok end)

      assert %{"content" => [%{"text" => text}]} =
               GetRunnerCatalog.call(conn, %{"account_handle" => account.name})

      assert %{"shapes" => shapes, "xcode_versions" => xcode_versions} = JSON.decode!(text)
      assert %{"platform" => "linux", "vcpus" => 4, "memory_gb" => 8, "default" => false} in shapes
      assert %{"platform" => "macos", "vcpus" => 8, "memory_gb" => 24, "default" => true} in shapes
      assert %{"xcode_version" => "27.3", "default" => true} in xcode_versions
    end

    test "creates a profile and returns its runs-on label", %{account: account, conn: conn} do
      arguments = %{
        "account_handle" => account.name,
        "name" => "linux-4vcpu",
        "platform" => "linux",
        "vcpus" => 4,
        "memory_gb" => 8
      }

      assert %{"content" => [%{"text" => text}]} = CreateRunnerProfile.call(conn, arguments)

      assert %{
               "name" => "linux-4vcpu",
               "platform" => "linux",
               "vcpus" => 4,
               "memory_gb" => 8,
               "protected" => false,
               "runs_on_label" => "tuist-linux-4vcpu"
             } = JSON.decode!(text)

      assert %{vcpus: 4, memory_gb: 8} = Repo.get_by!(Profile, account_id: account.id, name: "linux-4vcpu")

      assert %{"isError" => true, "content" => [%{"text" => "A profile with this name already exists in this account."}]} =
               CreateRunnerProfile.call(conn, arguments)
    end

    test "lists the available shapes when the requested one isn't in the catalog", %{account: account, conn: conn} do
      assert %{"isError" => true, "content" => [%{"text" => text}]} =
               CreateRunnerProfile.call(conn, %{
                 "account_handle" => account.name,
                 "name" => "huge",
                 "platform" => "linux",
                 "vcpus" => 3,
                 "memory_gb" => 8
               })

      assert text =~ "vcpus and memory_gb must match an available linux shape: 1 vCPU / 2 GB, 2 vCPU / 4 GB"
      assert text =~ "4 vCPU / 8 GB"

      assert %{"isError" => true, "content" => [%{"text" => text}]} =
               CreateRunnerProfile.call(conn, %{
                 "account_handle" => account.name,
                 "name" => "old-xcode",
                 "platform" => "macos",
                 "vcpus" => 6,
                 "memory_gb" => 14,
                 "xcode_version" => "15.0"
               })

      assert text =~ "xcode_version must be one of: 27.3, 27.3-rc, 27.2, 27.1"
    end

    test "refuses to create a profile past the account limit", %{account: account, conn: conn} do
      existing = account |> Profiles.list_for_account() |> length()

      for index <- existing..(Profiles.max_per_account() - 1)//1 do
        Repo.insert!(%Profile{account_id: account.id, name: "p#{index}", platform: :linux, vcpus: 2, memory_gb: 8})
      end

      assert %{"isError" => true, "content" => [%{"text" => "The account already has the maximum of 10" <> _}]} =
               CreateRunnerProfile.call(conn, %{
                 "account_handle" => account.name,
                 "name" => "one-more",
                 "platform" => "linux",
                 "vcpus" => 2,
                 "memory_gb" => 8
               })
    end

    test "changes a profile's shape and validates it against the catalog", %{account: account, conn: conn} do
      Repo.insert!(%Profile{account_id: account.id, name: "ci", platform: :linux, vcpus: 2, memory_gb: 8})
      arguments = %{"account_handle" => account.name, "profile_name" => "ci"}

      assert %{"content" => [%{"text" => text}]} =
               UpdateRunnerProfile.call(conn, Map.merge(arguments, %{"vcpus" => 8, "memory_gb" => 32}))

      assert %{"vcpus" => 8, "memory_gb" => 32, "cache_writer_default_branch" => true} = JSON.decode!(text)

      assert %{
               "isError" => true,
               "content" => [%{"text" => "vcpus and memory_gb must match an available linux shape" <> _}]
             } =
               UpdateRunnerProfile.call(conn, Map.put(arguments, "vcpus", 5))

      assert %{vcpus: 8, memory_gb: 32} = Repo.get_by!(Profile, account_id: account.id, name: "ci")
    end

    test "changes only a macOS profile's Xcode version", %{account: account, conn: conn} do
      Repo.insert!(%Profile{
        account_id: account.id,
        name: "xcode",
        platform: :macos,
        vcpus: 8,
        memory_gb: 24,
        xcode_version: "26.5"
      })

      assert %{"content" => [%{"text" => text}]} =
               UpdateRunnerProfile.call(conn, %{
                 "account_handle" => account.name,
                 "profile_name" => "xcode",
                 "xcode_version" => "26.4.1"
               })

      assert %{"vcpus" => 8, "memory_gb" => 24, "xcode_version" => "26.4.1"} = JSON.decode!(text)
    end

    test "deletes a profile but not a default one", %{account: account, conn: conn} do
      Repo.insert!(%Profile{account_id: account.id, name: "ci", platform: :linux, vcpus: 2, memory_gb: 8})

      Repo.insert!(%Profile{
        account_id: account.id,
        name: "base",
        platform: :linux,
        vcpus: 2,
        memory_gb: 8,
        protected: true
      })

      assert %{"content" => [%{"text" => text}]} =
               DeleteRunnerProfile.call(conn, %{"account_handle" => account.name, "profile_name" => "ci"})

      assert %{"name" => "ci"} = JSON.decode!(text)
      refute Repo.get_by(Profile, account_id: account.id, name: "ci")

      assert %{"isError" => true, "content" => [%{"text" => "This profile is a default and can't be deleted."}]} =
               DeleteRunnerProfile.call(conn, %{"account_handle" => account.name, "profile_name" => "base"})

      assert Repo.get_by(Profile, account_id: account.id, name: "base")
    end

    test "lets runner readers list profiles but not change them", %{account: account, conn: conn} do
      stub(Tuist.Authorization, :authorize, fn
        :runners_read, :subject, _account -> :ok
        _action, :subject, _account -> {:error, :forbidden}
      end)

      reject(&Profiles.create/2)
      reject(&Profiles.update/2)
      reject(&Profiles.delete/1)

      assert %{"content" => [%{"text" => text}]} = ListRunnerProfiles.call(conn, %{"account_handle" => account.name})
      assert is_list(JSON.decode!(text)["profiles"])

      assert %{"isError" => true} =
               CreateRunnerProfile.call(conn, %{
                 "account_handle" => account.name,
                 "name" => "ci",
                 "platform" => "linux",
                 "vcpus" => 2,
                 "memory_gb" => 8
               })

      assert %{"isError" => true} =
               UpdateRunnerProfile.call(conn, %{
                 "account_handle" => account.name,
                 "profile_name" => "linux",
                 "cache_writer_branches" => ["*"]
               })

      assert %{"isError" => true} =
               DeleteRunnerProfile.call(conn, %{"account_handle" => account.name, "profile_name" => "linux"})
    end
  end

  describe "start_remote_build" do
    setup do
      stub(Client, :get_repository, fn _installation, "acme/app" ->
        {:ok, %{"id" => 4242, "full_name" => "acme/app", "default_branch" => "main"}}
      end)

      stub(Allowance, :exhausted?, fn _ -> false end)
      stub(RepositorySetups, :config, fn _, "acme/app", _kind -> {:ok, nil} end)

      stub(Dispatch, :resolve_dispatch_target, fn _, [label] ->
        {:ok, %{pool_name: "pool-linux", requested_dispatch_label: label, platform: :linux, vcpus: 4, memory_gb: 16}}
      end)

      admin = AccountsFixtures.user_fixture()
      member = AccountsFixtures.user_fixture()
      # Organizations come with a default Linux profile.
      organization = AccountsFixtures.organization_fixture(creator: admin, preload: [:account])
      :ok = Accounts.add_user_to_organization(member, organization, role: :user)
      account = organization.account

      project =
        ProjectsFixtures.project_fixture(
          account_id: account.id,
          vcs_connection: [repository_full_handle: "acme/app"]
        )

      %{account: account, project: project, admin: admin, member: member}
    end

    defp gradle_build_arguments(account, project),
      do: %{
        "account_handle" => account.name,
        "project_handle" => project.name,
        "action" => "gradle",
        "commit_sha" => String.duplicate("a", 40),
        "arguments" => [":app:assembleDebug"]
      }

    test "an administrator's MCP session queues a Gradle build that shares its APK with the newest CLI release", %{
      account: account,
      project: project,
      admin: admin
    } do
      stub(CLI, :latest_release, fn -> "4.220.1" end)

      conn = %Plug.Conn{
        assigns: %{
          current_subject: %AuthenticatedAccount{account: admin.account, scopes: ["mcp"]},
          current_user: admin
        }
      }

      assert %{"structuredContent" => %{"created" => true, "job" => job, "job_url" => job_url}} =
               StartRemoteBuild.call(conn, gradle_build_arguments(account, project))

      assert job["job_name"] == "gradle :app:assembleDebug"
      assert job_url =~ "/#{account.name}/runners/runs/"

      remote_build = Repo.get!(RemoteBuild, job["workflow_job_id"])
      assert remote_build.created_by_user_id == admin.id

      script =
        job["workflow_job_id"]
        |> APIJobs.get_job()
        |> Map.fetch!(:payload)
        |> JSON.decode!()
        |> Map.fetch!("script")

      assert script =~ "tuist_version='4.220.1'\n"
    end

    test "keeps the agent connection that queued each build", %{account: account, project: project} do
      stub(CLI, :latest_release, fn -> "4.220.1" end)

      for {type, id} <- [{:amp_workspace_connection, 41}, {:agent_environment, 72}] do
        subject = %AuthenticatedAccount{
          account: account,
          scopes: ["mcp", "account:remote_builds:write"],
          all_projects: true,
          connection: {type, id}
        }

        conn = %Plug.Conn{assigns: %{current_subject: subject}}

        assert %{"structuredContent" => %{"created" => true, "job" => job}} =
                 StartRemoteBuild.call(conn, gradle_build_arguments(account, project))

        build = Repo.get!(RemoteBuild, job["workflow_job_id"])
        assert is_nil(build.created_by_user_id)
        assert is_nil(build.created_by_token_id)
        assert Map.get(build, :created_by_connection) == %{"type" => to_string(type), "id" => id}
      end
    end

    test "an account:remote_builds:write token may queue builds; members and mcp-only credentials may not",
         %{account: account, project: project, member: member} do
      stub(CLI, :latest_release, fn -> "4.220.1" end)
      arguments = gradle_build_arguments(account, project)

      call = fn assigns -> StartRemoteBuild.call(%Plug.Conn{assigns: assigns}, arguments) end

      assert %{"structuredContent" => %{"created" => true}} =
               call.(%{
                 current_subject: %AuthenticatedAccount{
                   account: account,
                   all_projects: true,
                   scopes: ["ci", "account:sandboxes:write", "account:remote_builds:write"]
                 }
               })

      # A read-only MCP credential with no administrator behind it.
      assert %{"isError" => true} =
               call.(%{
                 current_subject: %AuthenticatedAccount{
                   account: account,
                   all_projects: true,
                   scopes: ["mcp"]
                 }
               })

      assert %{"isError" => true} =
               call.(%{
                 current_subject: %AuthenticatedAccount{account: member.account, scopes: ["mcp"]},
                 current_user: member
               })
    end

    test "a build receives no secrets, and its log says why", %{
      account: account,
      project: project,
      admin: admin
    } do
      stub(CLI, :latest_release, fn -> "4.220.1" end)
      stub(Tuist.GitHub.App, :create_scoped_installation_token, fn _, _, _ -> {:ok, %{token: "ghs", expires_at: nil}} end)

      actor = Tuist.Secrets.actor(admin, :api)
      {:ok, vault} = Tuist.Secrets.create_vault(account, "npm", actor)
      {:ok, _} = Tuist.Secrets.put_secret(vault, "NPM_TOKEN", "npm-value", actor)
      {:ok, _} = Tuist.Secrets.connect(vault, "remote_builds", "*", actor)

      refused? = fn assigns ->
        %{"structuredContent" => %{"job" => %{"workflow_job_id" => job_id}}} =
          StartRemoteBuild.call(%Plug.Conn{assigns: assigns}, gradle_build_arguments(account, project))

        {:ok, acquisition} = APIJobs.mint_acquisition(account.id, job_id)
        refute Map.has_key?(acquisition["secrets"], "NPM_TOKEN")
        assert acquisition["script"] =~ ~s(echo "$TUIST_SECRETS_NOTICE")
        acquisition["env"]["TUIST_SECRETS_NOTICE"] =~ "didn't receive the project's secrets"
      end

      # An Amp orb's or a Claude Code session's identity.
      agent = %AuthenticatedAccount{
        account: account,
        all_projects: true,
        scopes: ["mcp", "account:remote_builds:write"]
      }

      assert refused?.(%{current_subject: agent})

      # Nor when an administrator's own MCP client asks.
      assert refused?.(%{
               current_subject: %AuthenticatedAccount{account: admin.account, scopes: ["mcp"]},
               current_user: admin
             })
    end
  end

  defp runner_job_fixture do
    %{
      workflow_job_id: 42,
      repository: "acme/app",
      workflow_run_id: 7,
      workflow_name: "Test",
      run_attempt: 1,
      job_name: "Unit tests",
      head_branch: "main",
      head_sha: "abc",
      status: "completed",
      conclusion: "success",
      fleet_name: "linux",
      platform: "linux",
      vcpus: 4,
      memory_gb: 16,
      requested_dispatch_label: "tuist-linux",
      pod_name: "pod",
      runner_name: "runner",
      enqueued_at: ~U[2026-08-28 10:00:00Z],
      claimed_at: nil,
      started_at: ~U[2026-08-28 10:00:01Z],
      completed_at: ~U[2026-08-28 10:01:00Z],
      log_archived_at: nil,
      updated_at: ~U[2026-08-28 10:01:00Z]
    }
  end

  defp webhook_endpoint_fixture do
    %{
      id: "0d574fe6-8908-4c8f-9413-b1d54a4aa465",
      name: "Build notifications",
      url: "https://example.com/hooks/builds",
      signing_secret: "plaintext-signing-secret",
      signing_secret_last_four: "abcd",
      event_types: ["build.created"],
      inserted_at: ~U[2026-08-28 10:00:00Z],
      updated_at: ~U[2026-08-28 10:00:00Z]
    }
  end
end
