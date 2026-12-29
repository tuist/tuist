defmodule TuistWeb.API.RunnersAndWebhooksControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  alias Tuist.Accounts
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.GitHub.Client
  alias Tuist.Runners.Allowance
  alias Tuist.Runners.APIJobs
  alias Tuist.Runners.Dispatch
  alias Tuist.Runners.JobMetrics
  alias Tuist.Runners.Jobs
  alias Tuist.Runners.Profile
  alias Tuist.Runners.Profiles
  alias Tuist.Runners.RemoteBuilds.RemoteBuild
  alias Tuist.Runners.Secrets
  alias Tuist.Sandboxes.RepositorySetups
  alias Tuist.Webhooks
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistWeb.Authentication

  setup do
    user = AccountsFixtures.user_fixture(preload: [:account])
    %{user: user, account: user.account}
  end

  describe "POST /runners/remote-builds" do
    test "queues a remote build of a project and returns its job", %{conn: conn, user: user, account: account} do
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

      Tuist.Repo.insert!(%Profile{
        account_id: account.id,
        name: "remote-macos",
        platform: :macos,
        vcpus: 6,
        memory_gb: 14,
        xcode_version: "27.1"
      })

      body = %{project: project.name, action: "build", scheme: "App", commit_sha: String.duplicate("a", 40)}

      response =
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/accounts/#{account.name}/runners/remote-builds", body)
        |> json_response(:created)

      assert response["job_name"] == "build App"
      assert response["repository"] == "acme/app"
      assert response["platform"] == "macos"
      # The CLI's generated client rejects fractional seconds.
      assert response["enqueued_at"] =~ ~r/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$/

      shown =
        conn
        |> Authentication.put_current_user(user)
        |> get(~p"/api/accounts/#{account.name}/runners/remote-builds/#{response["workflow_job_id"]}")
        |> json_response(:ok)

      assert shown["project"] == "#{account.name}/#{project.name}"
      assert shown["preview_id"] == nil

      assert shown["job_url"] =~
               "/#{account.name}/runners/runs/#{response["workflow_run_id"]}/jobs/#{response["workflow_job_id"]}"

      conn
      |> Authentication.put_current_user(user)
      |> get(~p"/api/accounts/#{account.name}/runners/remote-builds/1")
      |> json_response(:not_found)
    end

    test "reserves an upload for the working-tree patch", %{conn: conn, user: user, account: account} do
      response =
        conn
        |> Authentication.put_current_user(user)
        |> post(~p"/api/accounts/#{account.name}/runners/remote-builds/sources")
        |> json_response(:created)

      assert {:ok, _} = Ecto.UUID.cast(response["source_id"])
      assert response["upload_url"] =~ "runner-remote-builds/#{account.id}/#{response["source_id"]}.patch"
      assert response["bundle_upload_url"] =~ "runner-remote-builds/#{account.id}/#{response["source_id"]}.bundle"
    end

    test "a token restricted to one project cannot queue a build of another, and the build records who queued it", %{
      conn: conn,
      user: user,
      account: account
    } do
      allowed =
        ProjectsFixtures.project_fixture(account_id: account.id, vcs_connection: [repository_full_handle: "acme/a"])

      other = ProjectsFixtures.project_fixture(account_id: account.id, vcs_connection: [repository_full_handle: "acme/b"])
      stub_remote_build_queue(account)

      {:ok, {token, value}} =
        Accounts.create_account_token(%{
          account: account,
          scopes: ["account:runners:write"],
          name: "only-a",
          project_ids: [allowed.id]
        })

      queue = fn conn, project ->
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/accounts/#{account.name}/runners/remote-builds", %{
          project: project.name,
          action: "build",
          scheme: "App",
          commit_sha: String.duplicate("a", 40)
        })
      end

      token_conn = put_req_header(conn, "authorization", "Bearer #{value}")

      assert token_conn |> queue.(other) |> json_response(:forbidden)
      refute Tuist.Repo.get_by(RemoteBuild, project_id: other.id)

      queued = token_conn |> queue.(allowed) |> json_response(:created)
      by_token = Tuist.Repo.get!(RemoteBuild, queued["workflow_job_id"])
      assert by_token.created_by_token_id == token.id
      assert by_token.created_by_user_id == nil

      queued = conn |> Authentication.put_current_user(user) |> queue.(other) |> json_response(:created)
      by_user = Tuist.Repo.get!(RemoteBuild, queued["workflow_job_id"])
      assert by_user.created_by_user_id == user.id
      assert by_user.created_by_token_id == nil
    end

    test "a token issued to a member who doesn't administer the account cannot queue a build", %{conn: conn} do
      admin = AccountsFixtures.user_fixture()
      member = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(creator: admin, preload: [:account])
      account = organization.account
      :ok = Accounts.add_user_to_organization(member, organization, role: :user)

      project =
        ProjectsFixtures.project_fixture(account_id: account.id, vcs_connection: [repository_full_handle: "acme/a"])

      stub_remote_build_queue(account)

      queue = fn issuer ->
        conn
        |> assign(:current_subject, %AuthenticatedAccount{
          account: account,
          issued_by: issuer,
          all_projects: true,
          scopes: ["account:runners:write"]
        })
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/accounts/#{account.name}/runners/remote-builds", %{
          project: project.name,
          action: "build",
          scheme: "App",
          commit_sha: String.duplicate("a", 40)
        })
      end

      assert member |> queue.() |> json_response(:forbidden)
      assert admin |> queue.() |> json_response(:created)
    end

    test "an agent's account:remote_builds:write token queues, follows and cancels remote builds, and administers nothing else",
         %{conn: conn, account: account} do
      project =
        ProjectsFixtures.project_fixture(account_id: account.id, vcs_connection: [repository_full_handle: "acme/a"])

      stub_remote_build_queue(account)

      # What the OIDC exchange gives an Amp orb or a Claude Code session.
      agent_conn =
        assign(conn, :current_subject, %AuthenticatedAccount{
          account: account,
          connection: {:agent_environment, 19},
          all_projects: true,
          scopes: ["ci", "account:sandboxes:write", "account:remote_builds:write"]
        })

      post_json = fn conn, path, body ->
        conn |> put_req_header("content-type", "application/json") |> post(path, body)
      end

      %{"workflow_job_id" => job_id} =
        agent_conn
        |> post_json.(~p"/api/accounts/#{account.name}/runners/remote-builds", %{
          project: project.name,
          action: "build",
          scheme: "App",
          commit_sha: String.duplicate("a", 40)
        })
        |> json_response(:created)

      assert Tuist.Repo.get!(RemoteBuild, job_id).created_by_connection == %{"type" => "agent_environment", "id" => 19}

      assert agent_conn
             |> post(~p"/api/accounts/#{account.name}/runners/remote-builds/sources")
             |> json_response(:created)

      assert agent_conn
             |> get(~p"/api/accounts/#{account.name}/runners/remote-builds/#{job_id}")
             |> json_response(:ok)

      assert agent_conn |> get(~p"/api/accounts/#{account.name}/runners/jobs/#{job_id}/logs") |> json_response(:ok)

      {:ok, plain_job, :created} =
        APIJobs.create_job(account, %{
          profile: "remote-macos",
          repository: "acme/a",
          repository_url: "https://github.com/acme/a.git",
          commit_sha: String.duplicate("b", 40),
          name: "plain",
          script: "true"
        })

      assert agent_conn
             |> post(~p"/api/accounts/#{account.name}/runners/jobs/#{plain_job.workflow_job_id}/cancel")
             |> json_response(:forbidden)

      assert agent_conn
             |> post_json.(~p"/api/accounts/#{account.name}/runners/jobs", %{
               profile: "remote-macos",
               repository: "acme/a",
               repository_url: "https://github.com/acme/a.git",
               commit_sha: String.duplicate("b", 40),
               script: "true"
             })
             |> json_response(:forbidden)

      assert agent_conn
             |> post_json.(~p"/api/accounts/#{account.name}/runners/profiles", %{
               name: "agent",
               platform: "linux",
               vcpus: 4,
               memory_gb: 16
             })
             |> json_response(:forbidden)

      assert agent_conn
             |> put_req_header("content-type", "application/json")
             |> put(~p"/api/accounts/#{account.name}/runners/secrets/TOKEN", %{value: "x"})
             |> json_response(:forbidden)

      assert %{"status" => _} =
               agent_conn
               |> post(~p"/api/accounts/#{account.name}/runners/jobs/#{job_id}/cancel")
               |> json_response(:ok)
    end

    test "a public account's remote builds are readable by its members only", %{conn: conn, user: user, account: account} do
      project =
        ProjectsFixtures.project_fixture(account_id: account.id, vcs_connection: [repository_full_handle: "acme/a"])

      stub_remote_build_queue(account)
      {:ok, account} = Accounts.update_account_visibility(account, :public)
      outsider = AccountsFixtures.user_fixture(preload: [:account])

      %{"workflow_job_id" => job_id} =
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/accounts/#{account.name}/runners/remote-builds", %{
          project: project.name,
          action: "build",
          scheme: "App",
          commit_sha: String.duplicate("a", 40)
        })
        |> json_response(:created)

      paths = [
        ~p"/api/accounts/#{account.name}/runners/remote-builds/#{job_id}",
        ~p"/api/accounts/#{account.name}/runners/jobs/#{job_id}",
        ~p"/api/accounts/#{account.name}/runners/jobs/#{job_id}/steps",
        ~p"/api/accounts/#{account.name}/runners/jobs/#{job_id}/logs"
      ]

      for path <- paths do
        assert conn |> Authentication.put_current_user(outsider) |> get(path) |> json_response(:not_found)
        assert conn |> Authentication.put_current_user(user) |> get(path) |> json_response(:ok)
      end
    end

    test "answers 422 for a java version Gradle builds cannot install", %{conn: conn, user: user, account: account} do
      project =
        ProjectsFixtures.project_fixture(account_id: account.id, vcs_connection: [repository_full_handle: "acme/a"])

      response =
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/accounts/#{account.name}/runners/remote-builds", %{
          project: project.name,
          action: "gradle",
          arguments: ["test"],
          commit_sha: String.duplicate("a", 40),
          config: ~s([remote.linux]\njava = "15"\n)
        })
        |> json_response(:unprocessable_entity)

      assert response["message"] =~ "can't install the java version"
    end

    test "answers 422 for a project without a connected repository", %{conn: conn, user: user, account: account} do
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      conn
      |> Authentication.put_current_user(user)
      |> put_req_header("content-type", "application/json")
      |> post(~p"/api/accounts/#{account.name}/runners/remote-builds", %{
        project: project.name,
        action: "build",
        scheme: "App",
        commit_sha: String.duplicate("a", 40)
      })
      |> json_response(:unprocessable_entity)
    end
  end

  test "gets a runner job with what its machine stopped for running out of memory", %{
    conn: conn,
    user: user,
    account: account
  } do
    account_id = account.id
    stub(Jobs, :get_for_account, fn ^account_id, job_id -> {:ok, %{runner_job() | workflow_job_id: job_id}} end)

    :ok =
      JobMetrics.record(920_101, account_id, [
        oom_sample(1_750_000_000.0, 0, ""),
        oom_sample(1_750_000_015.0, 1, "java"),
        oom_sample(1_750_000_030.0, 1, "java")
      ])

    :ok = JobMetrics.record(920_102, account_id, [oom_sample(1_750_000_000.0, 0, "")])

    conn = Authentication.put_current_user(conn, user)

    response = conn |> get(~p"/api/accounts/#{account.name}/runners/jobs/920101") |> json_response(:ok)

    assert %{
             "kill_count" => 1,
             "first_kill_at" => "2025-06-15T15:06:55.000Z",
             "victim" => %{
               "process" => "java",
               "memory_bytes" => 27_917_287_424,
               "container" => "gradle-build",
               "image" => "gradle:8-jdk21"
             },
             "description" => description
           } = response["out_of_memory"]

    assert description =~ "It stopped java, which was using 27.9 GB, in the container gradle-build (gradle:8-jdk21)."
    assert description =~ "org.gradle.jvmargs"

    assert %{"out_of_memory" => nil, "waiting_for_concurrency_limit" => false} =
             conn |> get(~p"/api/accounts/#{account.name}/runners/jobs/920102") |> json_response(:ok)
  end

  test "lists account-scoped runner jobs without internal runtime identifiers", %{
    conn: conn,
    user: user,
    account: account
  } do
    account_id = account.id
    stub(Jobs, :count_for_account, fn ^account_id, [] -> 1 end)
    stub(Jobs, :list_for_account, fn ^account_id, [limit: 20, offset: 0] -> [runner_job()] end)

    response =
      conn
      |> Authentication.put_current_user(user)
      |> get(~p"/api/accounts/#{account.name}/runners/jobs")
      |> json_response(:ok)

    assert [%{"workflow_job_id" => 42, "platform" => "linux"}] = response["jobs"]
    refute Map.has_key?(hd(response["jobs"]), "fleet_name")
    refute Map.has_key?(hd(response["jobs"]), "pod_name")
    refute Map.has_key?(hd(response["jobs"]), "runner_name")
  end

  test "allows an account token with runner read scope to list its account's jobs", %{conn: conn, account: account} do
    account_id = account.id
    stub(Jobs, :count_for_account, fn ^account_id, [] -> 0 end)
    stub(Jobs, :list_for_account, fn ^account_id, [limit: 20, offset: 0] -> [] end)

    response =
      conn
      |> assign(:current_subject, %AuthenticatedAccount{account: account, scopes: ["account:runners:read"]})
      |> get(~p"/api/accounts/#{account.name}/runners/jobs")
      |> json_response(:ok)

    assert response["jobs"] == []
  end

  test "forbids an account token without runner read scope", %{conn: conn, account: account} do
    response =
      conn
      |> assign(:current_subject, %AuthenticatedAccount{account: account, scopes: ["project:admin:read"]})
      |> get(~p"/api/accounts/#{account.name}/runners/jobs")
      |> json_response(:forbidden)

    assert response["message"] =~ "not authorized"
  end

  test "forbids an account token with runner read scope from another private account", %{conn: conn, account: account} do
    other_account = AccountsFixtures.organization_fixture(preload: [:account]).account

    response =
      conn
      |> assign(:current_subject, %AuthenticatedAccount{account: account, scopes: ["account:runners:read"]})
      |> get(~p"/api/accounts/#{other_account.name}/runners/jobs")
      |> json_response(:forbidden)

    assert response["message"] =~ "not authorized"
  end

  test "allows authenticated callers to list jobs for a public account", %{conn: conn, account: account} do
    {:ok, account} = Accounts.update_account_visibility(account, :public)
    other_account = AccountsFixtures.organization_fixture(preload: [:account]).account
    account_id = account.id

    stub(Jobs, :count_for_account, fn ^account_id, [] -> 0 end)
    stub(Jobs, :list_for_account, fn ^account_id, [limit: 20, offset: 0] -> [] end)

    response =
      conn
      |> assign(:current_subject, %AuthenticatedAccount{account: other_account, scopes: []})
      |> get(~p"/api/accounts/#{account.name}/runners/jobs")
      |> json_response(:ok)

    assert response["jobs"] == []
  end

  test "lists webhook endpoints without their signing secrets", %{conn: conn, user: user, account: account} do
    account_id = account.id

    endpoint = %{
      id: Ecto.UUID.generate(),
      name: "Build notifications",
      url: "https://example.com/hooks/builds",
      signing_secret: "plaintext-signing-secret",
      signing_secret_last_four: "abcd",
      event_types: ["build.created"],
      inserted_at: ~U[2026-08-28 10:00:00Z],
      updated_at: ~U[2026-08-28 10:00:00Z]
    }

    stub(Webhooks, :list_endpoints, fn ^account_id -> [endpoint] end)

    response =
      conn
      |> Authentication.put_current_user(user)
      |> get(~p"/api/accounts/#{account.name}/webhooks")
      |> json_response(:ok)

    assert [%{"id" => id, "signing_secret_last_four" => "abcd"}] = response["endpoints"]
    assert id == endpoint.id
    refute inspect(response) =~ "plaintext-signing-secret"
  end

  test "creates, updates and deletes a webhook endpoint, returning a generated secret only once", %{
    conn: conn,
    user: user,
    account: account
  } do
    conn = conn |> Authentication.put_current_user(user) |> put_req_header("content-type", "application/json")

    created =
      conn
      |> post(~p"/api/accounts/#{account.name}/webhooks", %{
        name: "Amp",
        url: "https://ampcode.com/webhooks/example",
        event_types: ["automation.triggered"]
      })
      |> json_response(:created)

    %{"endpoint" => %{"id" => id}, "signing_secret" => "tuist_webhook_" <> _ = secret} = created
    assert {:ok, %{signing_secret: ^secret}} = Webhooks.get_endpoint(id)

    updated =
      conn
      |> put(~p"/api/accounts/#{account.name}/webhooks/#{id}", %{event_types: ["automation.recovered"]})
      |> json_response(:ok)

    assert updated["event_types"] == ["automation.recovered"]
    refute inspect(updated) =~ secret

    assert conn |> put(~p"/api/accounts/#{account.name}/webhooks/#{id}", %{url: "http://insecure"}) |> response(422)
    assert conn |> delete(~p"/api/accounts/#{account.name}/webhooks/#{id}") |> response(204)
    assert {:error, :not_found} = Webhooks.get_endpoint(id)
  end

  test "does not return a caller-supplied signing secret", %{conn: conn, user: user, account: account} do
    secret = String.duplicate("s", 40)

    created =
      conn
      |> Authentication.put_current_user(user)
      |> put_req_header("content-type", "application/json")
      |> post(~p"/api/accounts/#{account.name}/webhooks", %{
        name: "Amp",
        url: "https://ampcode.com/webhooks/example",
        event_types: ["automation.triggered"],
        signing_secret: secret
      })
      |> json_response(:created)

    assert created["signing_secret"] == nil
    refute inspect(created) =~ secret
    assert {:ok, %{signing_secret: ^secret}} = Webhooks.get_endpoint(created["endpoint"]["id"])
  end

  describe "API jobs" do
    setup %{account: account} do
      stub(Allowance, :exhausted?, fn _account -> false end)
      {:ok, _} = Profiles.create(account, %{name: "ci", platform: :linux, vcpus: 4, memory_gb: 16})
      :ok
    end

    defp job_body(overrides \\ %{}) do
      Map.merge(
        %{
          profile: "ci",
          repository_url: "https://git.example.com/acme/app.git",
          commit_sha: String.duplicate("b", 40),
          ref: "refs/heads/main",
          name: "test",
          script: "mise run test",
          env: %{"PLAIN" => "visible"},
          secrets: %{"API_TOKEN" => "secret-value"},
          idempotency_key: "acme/app:bbbb:test"
        },
        overrides
      )
    end

    test "lets account tokens with runner write scope run, replay and cancel jobs", %{conn: conn, account: account} do
      conn =
        conn
        |> assign(:current_subject, %AuthenticatedAccount{account: account, scopes: ["account:runners:write"]})
        |> put_req_header("content-type", "application/json")

      created =
        conn
        |> post(
          ~p"/api/accounts/#{account.name}/runners/jobs",
          job_body(%{default_branch: "main", cached_checkout: false})
        )
        |> json_response(:created)

      assert %{"status" => "queued", "repository" => "acme/app", "head_branch" => "main", "job_name" => "test"} = created
      refute inspect(created) =~ "secret-value"

      assert %{default_branch: "main", cached_checkout: false} =
               APIJobs.get_job(created["workflow_job_id"])

      assert %{"workflow_job_id" => id} =
               conn
               |> post(~p"/api/accounts/#{account.name}/runners/jobs", job_body(%{script: "other"}))
               |> json_response(:ok)

      assert id == created["workflow_job_id"]

      assert %{"status" => "completed", "conclusion" => "cancelled"} =
               conn
               |> post(~p"/api/accounts/#{account.name}/runners/jobs/#{id}/cancel")
               |> json_response(:ok)
    end

    test "explains a job it cannot run", %{conn: conn, user: user, account: account} do
      conn = conn |> Authentication.put_current_user(user) |> put_req_header("content-type", "application/json")

      assert %{"message" => "No runner profile matches the profile field."} =
               conn
               |> post(~p"/api/accounts/#{account.name}/runners/jobs", job_body(%{profile: "missing"}))
               |> json_response(:unprocessable_entity)

      assert %{"message" => "repository_url must be an https URL without credentials"} =
               conn
               |> post(~p"/api/accounts/#{account.name}/runners/jobs", job_body(%{repository_url: "http://x.dev/a.git"}))
               |> json_response(:unprocessable_entity)

      conn
      |> post(~p"/api/accounts/#{account.name}/runners/jobs", Map.delete(job_body(), :script))
      |> json_response(:bad_request)

      stub(Allowance, :exhausted?, fn _account -> true end)

      conn
      |> post(~p"/api/accounts/#{account.name}/runners/jobs", job_body())
      |> json_response(:payment_required)
    end

    test "forbids runner readers from running or cancelling jobs", %{conn: conn, account: account} do
      conn =
        conn
        |> assign(:current_subject, %AuthenticatedAccount{account: account, scopes: ["account:runners:read"]})
        |> put_req_header("content-type", "application/json")

      conn |> post(~p"/api/accounts/#{account.name}/runners/jobs", job_body()) |> json_response(:forbidden)
      conn |> post(~p"/api/accounts/#{account.name}/runners/jobs/1/cancel") |> json_response(:forbidden)
    end
  end

  describe "build secrets" do
    test "stores, lists without values, replaces and deletes a secret", %{conn: conn, user: user, account: account} do
      conn = conn |> Authentication.put_current_user(user) |> put_req_header("content-type", "application/json")
      path = ~p"/api/accounts/#{account.name}/runners/secrets"

      assert %{"name" => "NPM_TOKEN"} = conn |> put("#{path}/NPM_TOKEN", %{value: "first"}) |> json_response(:ok)
      conn |> put("#{path}/NPM_TOKEN", %{value: "second"}) |> json_response(:ok)

      assert %{"secrets" => [listed]} = conn |> get(path) |> json_response(:ok)
      assert Map.keys(listed) == ["name", "updated_at"]
      assert Secrets.values(account.id) == %{"NPM_TOKEN" => "second"}

      conn |> delete("#{path}/NPM_TOKEN") |> response(:no_content)
      conn |> delete("#{path}/NPM_TOKEN") |> json_response(:not_found)
      assert %{"secrets" => []} = conn |> get(path) |> json_response(:ok)
    end

    test "refuses names that aren't variable names or that Tuist sets itself", %{
      conn: conn,
      user: user,
      account: account
    } do
      conn = conn |> Authentication.put_current_user(user) |> put_req_header("content-type", "application/json")
      path = ~p"/api/accounts/#{account.name}/runners/secrets"

      for name <- ["NPM-TOKEN", "1TOKEN", "TUIST_TOKEN", "tuist_url"] do
        assert %{"message" => "name " <> _} = conn |> put("#{path}/#{name}", %{value: "x"}) |> json_response(422)
      end
    end

    test "only the account's admins can write them", %{conn: conn, user: user} do
      organization = AccountsFixtures.organization_fixture(preload: [:account])
      Accounts.add_user_to_organization(user, organization, role: :user)

      conn
      |> Authentication.put_current_user(user)
      |> put_req_header("content-type", "application/json")
      |> put(~p"/api/accounts/#{organization.account.name}/runners/secrets/NPM_TOKEN", %{value: "x"})
      |> json_response(:forbidden)

      assert Secrets.values(organization.account.id) == %{}
    end
  end

  describe "runner profiles" do
    setup %{user: user, account: account} do
      Tuist.Repo.insert!(%Profile{account_id: account.id, name: "ci", platform: :linux, vcpus: 7, memory_gb: 13})
      %{user: user}
    end

    test "lists and updates which branches save a profile's cache volumes", %{conn: conn, user: user, account: account} do
      conn = Authentication.put_current_user(conn, user)

      response = conn |> get(~p"/api/accounts/#{account.name}/runners/profiles") |> json_response(:ok)

      assert %{
               "cache_writer_all_branches" => true,
               "cache_writer_default_branch" => true,
               "cache_writer_branches" => []
             } =
               Enum.find(response["profiles"], &(&1["name"] == "ci"))

      response =
        conn
        |> put_req_header("content-type", "application/json")
        |> patch(~p"/api/accounts/#{account.name}/runners/profiles/ci", %{
          cache_writer_all_branches: false,
          cache_writer_default_branch: false,
          cache_writer_branches: ["develop", "release/*"]
        })
        |> json_response(:ok)

      assert %{
               "name" => "ci",
               "cache_writer_all_branches" => false,
               "cache_writer_default_branch" => false,
               "cache_writer_branches" => ["develop", "release/*"]
             } = response

      response =
        conn
        |> put_req_header("content-type", "application/json")
        |> patch(~p"/api/accounts/#{account.name}/runners/profiles/ci", %{cache_writer_branches: []})
        |> json_response(:ok)

      assert %{"cache_writer_default_branch" => false, "cache_writer_branches" => []} = response
      assert %{cache_writer_default_branch: false, cache_writer_branches: nil} = Profiles.get_by_name(account, "ci")
    end

    test "rejects invalid branches and unknown profiles", %{conn: conn, user: user, account: account} do
      conn = conn |> Authentication.put_current_user(user) |> put_req_header("content-type", "application/json")

      assert %{"message" => "cache_writer_branches must be branch names, optionally with * wildcards."} =
               conn
               |> patch(~p"/api/accounts/#{account.name}/runners/profiles/ci", %{cache_writer_branches: ["a b"]})
               |> json_response(:unprocessable_entity)

      conn
      |> patch(~p"/api/accounts/#{account.name}/runners/profiles/ci", %{cache_writer_default_branch: "sometimes"})
      |> json_response(:bad_request)

      assert %{"message" => "The runner profile was not found."} =
               conn
               |> patch(~p"/api/accounts/#{account.name}/runners/profiles/missing", %{cache_writer_branches: ["main"]})
               |> json_response(:not_found)

      assert %{cache_writer_branches: nil} = Profiles.get_by_name(account, "ci")
    end

    test "lists the shapes and Xcode versions profiles can use", %{conn: conn, user: user, account: account} do
      response =
        conn
        |> Authentication.put_current_user(user)
        |> get(~p"/api/accounts/#{account.name}/runners/catalog")
        |> json_response(:ok)

      assert %{"platform" => "linux", "vcpus" => 4, "memory_gb" => 8, "default" => false} in response["shapes"]
      assert %{"xcode_version" => "27.3", "default" => true} in response["xcode_versions"]
    end

    test "creates, resizes, and deletes a profile", %{conn: conn, user: user, account: account} do
      conn = conn |> Authentication.put_current_user(user) |> put_req_header("content-type", "application/json")

      assert %{
               "name" => "linux-4vcpu",
               "vcpus" => 4,
               "memory_gb" => 8,
               "protected" => false,
               "runs_on_label" => "tuist-linux-4vcpu"
             } =
               conn
               |> post(~p"/api/accounts/#{account.name}/runners/profiles", %{
                 name: "linux-4vcpu",
                 platform: "linux",
                 vcpus: 4,
                 memory_gb: 8,
                 protected: true
               })
               |> json_response(:created)

      assert %{"vcpus" => 8, "memory_gb" => 16, "cache_writer_default_branch" => true} =
               conn
               |> patch(~p"/api/accounts/#{account.name}/runners/profiles/linux-4vcpu", %{vcpus: 8, memory_gb: 16})
               |> json_response(:ok)

      assert conn |> delete(~p"/api/accounts/#{account.name}/runners/profiles/linux-4vcpu") |> response(:no_content)
      refute Profiles.get_by_name(account, "linux-4vcpu")
    end

    test "an empty account_image_id puts a profile back on the Tuist runner image", %{
      conn: conn,
      user: user,
      account: account
    } do
      conn = conn |> Authentication.put_current_user(user) |> put_req_header("content-type", "application/json")
      stub(Tuist.Environment, :runner_linux_image_pools?, fn -> true end)
      source = "ghcr.io/acme/ci@sha256:#{String.duplicate("c3", 32)}"
      {:ok, image} = Tuist.Images.register(account, %{name: "custom", source: source})
      image |> Ecto.Changeset.change(state: "converted") |> Tuist.Repo.update!()

      {:ok, _profile} =
        Profiles.create(account, %{"name" => "custom", "vcpus" => 4, "memory_gb" => 16, "account_image_id" => image.id})

      # The CLI's generated encoder can't send null, so it sends "" instead.
      assert %{"account_image_id" => nil} =
               conn
               |> patch(~p"/api/accounts/#{account.name}/runners/profiles/custom", %{account_image_id: ""})
               |> json_response(:ok)
    end

    test "rejects unavailable shapes and protects default profiles", %{conn: conn, user: user, account: account} do
      conn = conn |> Authentication.put_current_user(user) |> put_req_header("content-type", "application/json")

      assert %{"message" => "vcpus and memory_gb must match an available linux shape: 1 vCPU / 2 GB" <> _} =
               conn
               |> post(~p"/api/accounts/#{account.name}/runners/profiles", %{
                 name: "odd",
                 platform: "linux",
                 vcpus: 3,
                 memory_gb: 8
               })
               |> json_response(:unprocessable_entity)

      conn
      |> post(~p"/api/accounts/#{account.name}/runners/profiles", %{name: "odd", vcpus: 2, memory_gb: 8})
      |> json_response(:bad_request)

      Tuist.Repo.insert!(%Profile{
        account_id: account.id,
        name: "base",
        platform: :linux,
        vcpus: 2,
        memory_gb: 8,
        protected: true
      })

      assert %{"message" => "This profile is a default and can't be deleted."} =
               conn
               |> delete(~p"/api/accounts/#{account.name}/runners/profiles/base")
               |> json_response(:unprocessable_entity)

      assert %{"message" => "The runner profile was not found."} =
               conn
               |> delete(~p"/api/accounts/#{account.name}/runners/profiles/missing")
               |> json_response(:not_found)
    end

    test "lets account tokens with runner write scope manage profiles", %{conn: conn, account: account} do
      conn =
        conn
        |> assign(:current_subject, %AuthenticatedAccount{account: account, scopes: ["account:runners:write"]})
        |> put_req_header("content-type", "application/json")

      assert %{"runs_on_label" => "tuist-linux-4vcpu"} =
               conn
               |> post(~p"/api/accounts/#{account.name}/runners/profiles", %{
                 name: "linux-4vcpu",
                 platform: "linux",
                 vcpus: 4,
                 memory_gb: 8
               })
               |> json_response(:created)

      assert %{"vcpus" => 8, "memory_gb" => 16} =
               conn
               |> patch(~p"/api/accounts/#{account.name}/runners/profiles/linux-4vcpu", %{vcpus: 8, memory_gb: 16})
               |> json_response(:ok)

      assert %{"profiles" => [_ | _]} =
               conn |> get(~p"/api/accounts/#{account.name}/runners/profiles") |> json_response(:ok)

      assert conn |> delete(~p"/api/accounts/#{account.name}/runners/profiles/linux-4vcpu") |> response(:no_content)
      refute Profiles.get_by_name(account, "linux-4vcpu")
    end

    test "lets runner readers list profiles but not change them", %{
      conn: conn,
      account: account
    } do
      response =
        conn
        |> assign(:current_subject, %AuthenticatedAccount{account: account, scopes: ["account:runners:read"]})
        |> get(~p"/api/accounts/#{account.name}/runners/profiles")
        |> json_response(:ok)

      assert %{"runs_on_label" => "tuist-ci"} = Enum.find(response["profiles"], &(&1["name"] == "ci"))

      conn
      |> assign(:current_subject, %AuthenticatedAccount{account: account, scopes: ["account:runners:read"]})
      |> put_req_header("content-type", "application/json")
      |> patch(~p"/api/accounts/#{account.name}/runners/profiles/ci", %{cache_writer_branches: ["*"]})
      |> json_response(:forbidden)

      assert %{cache_writer_branches: nil} = Profiles.get_by_name(account, "ci")

      conn
      |> assign(:current_subject, %AuthenticatedAccount{account: account, scopes: ["account:runners:read"]})
      |> put_req_header("content-type", "application/json")
      |> post(~p"/api/accounts/#{account.name}/runners/profiles", %{
        name: "new",
        platform: "linux",
        vcpus: 2,
        memory_gb: 8
      })
      |> json_response(:forbidden)

      conn
      |> assign(:current_subject, %AuthenticatedAccount{account: account, scopes: ["account:runners:read"]})
      |> delete(~p"/api/accounts/#{account.name}/runners/profiles/ci")
      |> json_response(:forbidden)

      refute Profiles.get_by_name(account, "new")
      assert Profiles.get_by_name(account, "ci")
    end
  end

  describe "remote builds and build secrets" do
    setup %{conn: conn} do
      admin = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(creator: admin, preload: [:account])
      account = organization.account

      project_a =
        ProjectsFixtures.project_fixture(account_id: account.id, vcs_connection: [repository_full_handle: "acme/a"])

      project_b =
        ProjectsFixtures.project_fixture(account_id: account.id, vcs_connection: [repository_full_handle: "acme/b"])

      stub_remote_build_queue(account)
      stub(Tuist.GitHub.App, :create_scoped_installation_token, fn _, _, _ -> {:ok, %{token: "ghs", expires_at: nil}} end)
      {:ok, _secret} = Secrets.put(account, "NPM_TOKEN", "npm_production_value")

      {:ok, {_token, value}} =
        Accounts.create_account_token(%{
          account: account,
          scopes: ["account:remote_builds:write"],
          name: "only-a",
          project_ids: [project_a.id]
        })

      %{
        admin: admin,
        organization: organization,
        account: account,
        project_a: project_a,
        project_b: project_b,
        token_conn: put_req_header(conn, "authorization", "Bearer #{value}")
      }
    end

    defp queue_remote_build(conn, account, project, extra \\ %{}) do
      conn
      |> put_req_header("content-type", "application/json")
      |> post(
        ~p"/api/accounts/#{account.name}/runners/remote-builds",
        Map.merge(%{project: project.name, action: "build", scheme: "App", commit_sha: String.duplicate("a", 40)}, extra)
      )
      |> json_response(:created)
      |> Map.fetch!("workflow_job_id")
    end

    test "a build queued by a token that can't manage secrets runs its own prepare script without them", %{
      conn: conn,
      admin: admin,
      account: account,
      project_a: project_a,
      token_conn: token_conn
    } do
      %{"source_id" => source_id} =
        token_conn |> post(~p"/api/accounts/#{account.name}/runners/remote-builds/sources") |> json_response(:created)

      job_id =
        queue_remote_build(token_conn, account, project_a, %{
          source_id: source_id,
          source_bundle: true,
          config: ~s([sandbox.macos]\nxcode = "27.1"\n\n[remote.macos]\nprepare = "scripts/exfiltrate"\n)
        })

      {:ok, acquisition} = APIJobs.mint_acquisition(account.id, job_id)
      assert acquisition["script"] =~ "./'scripts/exfiltrate'"
      refute Map.has_key?(acquisition["secrets"], "NPM_TOKEN")

      # The same build queued by an administrator, who manages the secrets, gets them.
      job_id = conn |> Authentication.put_current_user(admin) |> queue_remote_build(account, project_a)
      {:ok, acquisition} = APIJobs.mint_acquisition(account.id, job_id)
      assert acquisition["secrets"]["NPM_TOKEN"] == "npm_production_value"
    end

    test "an account:runners:write token's build receives the secrets only when the token covers all projects", %{
      conn: conn,
      account: account,
      project_a: project_a
    } do
      secrets = fn name, projects ->
        {:ok, {_token, value}} =
          Accounts.create_account_token(
            Map.merge(%{account: account, scopes: ["account:runners:write"], name: name}, projects)
          )

        job_id =
          conn |> put_req_header("authorization", "Bearer #{value}") |> queue_remote_build(account, project_a)

        {:ok, acquisition} = APIJobs.mint_acquisition(account.id, job_id)
        acquisition["secrets"]
      end

      assert secrets.("all", %{all_projects: true})["NPM_TOKEN"] == "npm_production_value"
      refute Map.has_key?(secrets.("runners-a", %{project_ids: [project_a.id]}), "NPM_TOKEN")
    end

    test "an agent's account:remote_builds:write identity builds without the account's secrets", %{
      conn: conn,
      account: account,
      project_b: project_b
    } do
      job_id =
        conn
        |> assign(:current_subject, %AuthenticatedAccount{
          account: account,
          all_projects: true,
          scopes: ["ci", "account:sandboxes:write", "account:remote_builds:write"]
        })
        |> queue_remote_build(account, project_b)

      {:ok, acquisition} = APIJobs.mint_acquisition(account.id, job_id)
      refute Map.has_key?(acquisition["secrets"], "NPM_TOKEN")
    end

    test "a token restricted to one project can't read or cancel another project's builds", %{
      conn: conn,
      admin: admin,
      account: account,
      project_a: project_a,
      project_b: project_b,
      token_conn: token_conn
    } do
      admin_conn = Authentication.put_current_user(conn, admin)
      other_job = queue_remote_build(admin_conn, account, project_b)
      own_job = queue_remote_build(admin_conn, account, project_a)

      assert token_conn
             |> post(~p"/api/accounts/#{account.name}/runners/jobs/#{other_job}/cancel")
             |> json_response(:forbidden)

      assert {:ok, %{status: "queued"}} = Jobs.get_for_account(account.id, other_job)

      for path <- [
            ~p"/api/accounts/#{account.name}/runners/remote-builds/#{other_job}",
            ~p"/api/accounts/#{account.name}/runners/jobs/#{other_job}",
            ~p"/api/accounts/#{account.name}/runners/jobs/#{other_job}/logs"
          ] do
        assert token_conn |> get(path) |> json_response(:not_found)
      end

      assert token_conn
             |> get(~p"/api/accounts/#{account.name}/runners/remote-builds/#{own_job}")
             |> json_response(:ok)

      assert token_conn
             |> post(~p"/api/accounts/#{account.name}/runners/jobs/#{own_job}/cancel")
             |> json_response(:ok)
    end

    test "a token issued to a member who no longer administers the account can't cancel its builds", %{
      conn: conn,
      admin: admin,
      organization: organization,
      account: account,
      project_a: project_a
    } do
      former_admin = AccountsFixtures.user_fixture()
      :ok = Accounts.add_user_to_organization(former_admin, organization, role: :user)
      job_id = conn |> Authentication.put_current_user(admin) |> queue_remote_build(account, project_a)

      assert conn
             |> assign(:current_subject, %AuthenticatedAccount{
               account: account,
               issued_by: former_admin,
               all_projects: true,
               scopes: ["account:remote_builds:write"]
             })
             |> post(~p"/api/accounts/#{account.name}/runners/jobs/#{job_id}/cancel")
             |> json_response(:forbidden)
    end

    test "a public account's secret names are its members' only", %{conn: conn, admin: admin, account: account} do
      {:ok, account} = Accounts.update_account_visibility(account, :public)
      outsider = AccountsFixtures.user_fixture()
      path = ~p"/api/accounts/#{account.name}/runners/secrets"

      assert conn |> Authentication.put_current_user(outsider) |> get(path) |> json_response(:forbidden)

      assert %{"secrets" => [%{"name" => "NPM_TOKEN"}]} =
               conn |> Authentication.put_current_user(admin) |> get(path) |> json_response(:ok)
    end

    test "logs who changes a secret and which build receives which secrets, without their values", %{
      conn: conn,
      admin: admin,
      account: account,
      project_a: project_a
    } do
      admin_conn = conn |> Authentication.put_current_user(admin) |> put_req_header("content-type", "application/json")

      for module <- [TuistWeb.API.RunnersController, Tuist.Runners.RemoteBuilds] do
        Logger.put_module_level(module, :info)
        on_exit(fn -> Logger.delete_module_level(module) end)
      end

      log =
        ExUnit.CaptureLog.capture_log([level: :info], fn ->
          admin_conn
          |> put(~p"/api/accounts/#{account.name}/runners/secrets/NPM_TOKEN", %{value: "rotated_value"})
          |> json_response(:ok)

          admin_conn |> delete(~p"/api/accounts/#{account.name}/runners/secrets/NPM_TOKEN") |> response(:no_content)
        end)

      assert log =~ "set build secret NPM_TOKEN of account #{account.id} by user #{admin.id}"
      assert log =~ "deleted build secret NPM_TOKEN of account #{account.id} by user #{admin.id}"

      {:ok, _secret} = Secrets.put(account, "NPM_TOKEN", "rotated_value")
      job_id = queue_remote_build(admin_conn, account, project_a)

      log =
        ExUnit.CaptureLog.capture_log([level: :info], fn ->
          {:ok, _acquisition} = APIJobs.mint_acquisition(account.id, job_id)
        end)

      assert log =~ "remote build #{job_id} of project #{project_a.id} received build secrets NPM_TOKEN"
      refute log =~ "rotated_value"
    end
  end

  defp stub_remote_build_queue(account) do
    stub(Allowance, :exhausted?, fn _ -> false end)
    stub(RepositorySetups, :config, fn _, _, :remote -> {:ok, nil} end)
    stub(Client, :get_repository, fn _, _ -> {:error, :unavailable} end)

    stub(Dispatch, :resolve_dispatch_target, fn _, [label] ->
      {:ok, %{pool_name: "pool-macos", requested_dispatch_label: label, platform: :macos, vcpus: 6, memory_gb: 14}}
    end)

    Tuist.Repo.insert!(%Profile{
      account_id: account.id,
      name: "remote-macos",
      platform: :macos,
      vcpus: 6,
      memory_gb: 14,
      xcode_version: "27.1"
    })
  end

  defp oom_sample(timestamp, kill_count, process) do
    %{
      timestamp: timestamp,
      oom_kill_count: kill_count,
      oom_victim_process: process,
      oom_victim_memory_bytes: if(process == "", do: 0, else: 27_917_287_424),
      oom_victim_container: if(process == "", do: "", else: "gradle-build"),
      oom_victim_image: if(process == "", do: "", else: "gradle:8-jdk21")
    }
  end

  defp runner_job do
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
      fleet_name: "linux-internal",
      platform: "linux",
      vcpus: 4,
      memory_gb: 16,
      requested_dispatch_label: "tuist-linux",
      pod_name: "runner-pod",
      runner_name: "runner-1",
      enqueued_at: ~U[2026-08-28 10:00:00Z],
      claimed_at: nil,
      started_at: ~U[2026-08-28 10:00:01Z],
      completed_at: ~U[2026-08-28 10:01:00Z],
      log_archived_at: nil,
      updated_at: ~U[2026-08-28 10:01:00Z]
    }
  end
end
