defmodule TuistWeb.API.OIDCControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  import ExUnit.CaptureLog

  alias Tuist.Accounts
  alias Tuist.GitHub.Client
  alias Tuist.IngestRepo
  alias Tuist.OAuth.Introspection
  alias Tuist.OAuth2.SSRFGuard
  alias Tuist.OIDC
  alias Tuist.Tests
  alias Tuist.Tests.TestCase
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistTestSupport.Fixtures.RunsFixtures
  alias TuistTestSupport.Fixtures.SandboxesFixtures
  alias TuistWeb.API.OIDCController

  describe "POST /api/auth/oidc/token" do
    test "returns access token with cache write access when OIDC token is valid and project has VCS connection", %{
      conn: conn
    } do
      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [repository_full_handle: "tuist/tuist"],
          preload: [:account, :vcs_connection]
        )

      {:ok, account} = Accounts.update_account(project.account, %{cache_write_policy: :tokens_only})

      stub(OIDC, :claims, fn _token, _account -> {:ok, %{repository: "tuist/tuist"}} end)
      stub(TuistWeb.RemoteIp, :origin, fn _ -> "SG" end)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/auth/oidc/token", %{token: "oidc-token"})

      response = json_response(conn, :ok)
      assert response["access_token"]
      assert response["expires_in"] == 3600

      {:ok, claims} = Tuist.Guardian.decode_and_verify(response["access_token"])

      assert claims["type"] == "account"
      # The module cache's REAPI client sends this token itself, so it is the
      # only place Kura can read the client's origin from.
      assert claims["cache_origin"] == "SG"

      assert claims["scopes"] == ["ci"]

      assert project.id in claims["project_ids"]

      project_handle = "#{account.name}/#{project.name}"

      assert %{
               active: true,
               cache_grants: %{
                 "project" => %{"read" => [^project_handle], "write" => [^project_handle]}
               }
             } = Introspection.token_response(response["access_token"], account)
    end

    test "returns access token for multiple projects with same VCS connection (monorepo)", %{conn: conn} do
      project1 =
        ProjectsFixtures.project_fixture(
          vcs_connection: [repository_full_handle: "tuist/monorepo"],
          preload: [:account, :vcs_connection]
        )

      project2 =
        ProjectsFixtures.project_fixture(
          account: project1.account,
          vcs_connection: [repository_full_handle: "tuist/monorepo"],
          preload: [:account, :vcs_connection]
        )

      unrelated = ProjectsFixtures.project_fixture(account: project1.account)
      stub(OIDC, :claims, fn _token, _account -> {:ok, %{repository: "tuist/monorepo", all_projects: true}} end)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/auth/oidc/token", %{token: "oidc-token"})

      response = json_response(conn, :ok)
      assert response["access_token"]

      {:ok, claims} = Tuist.Guardian.decode_and_verify(response["access_token"])
      assert project1.id in claims["project_ids"]
      assert project2.id in claims["project_ids"]
      refute claims["all_projects"]
      refute unrelated.id in claims["project_ids"]
      future = ProjectsFixtures.project_fixture(account: project1.account)
      refute future.id in claims["project_ids"]
    end

    test "returns 403 naming the accounts when the repository is linked from multiple accounts", %{conn: conn} do
      project1 =
        ProjectsFixtures.project_fixture(
          vcs_connection: [repository_full_handle: "tuist/shared"],
          preload: [:account]
        )

      project2 =
        ProjectsFixtures.project_fixture(
          vcs_connection: [repository_full_handle: "tuist/shared"],
          preload: [:account]
        )

      stub(OIDC, :claims, fn _token, _account -> {:ok, %{repository: "tuist/shared"}} end)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/auth/oidc/token", %{token: "oidc-token"})

      response = json_response(conn, :forbidden)
      refute response["access_token"]
      assert response["message"] =~ "'tuist/shared' is linked to projects in multiple Tuist accounts"

      assert response["message"] =~
               "(#{Enum.join(Enum.sort([project1.account.name, project2.account.name]), ", ")})"
    end

    test "returns access token when the repository claim differs in case from the linked repository", %{conn: conn} do
      project =
        ProjectsFixtures.project_fixture(
          vcs_connection: [repository_full_handle: "Tuist/Renamed"],
          preload: [:account]
        )

      stub(OIDC, :claims, fn _token, _account -> {:ok, %{repository: "tuist/renamed"}} end)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/auth/oidc/token", %{token: "oidc-token"})

      response = json_response(conn, :ok)
      {:ok, claims} = Tuist.Guardian.decode_and_verify(response["access_token"])
      assert claims["project_ids"] == [project.id]
      assert claims["sub"] == to_string(project.account.id)
    end

    test "returns 403 when the repository is linked from multiple accounts with different casing", %{conn: conn} do
      ProjectsFixtures.project_fixture(vcs_connection: [repository_full_handle: "Tuist/Cased"])
      ProjectsFixtures.project_fixture(vcs_connection: [repository_full_handle: "tuist/cased"])

      stub(OIDC, :claims, fn _token, _account -> {:ok, %{repository: "tuist/cased"}} end)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/auth/oidc/token", %{token: "oidc-token"})

      assert json_response(conn, :forbidden)["message"] =~ "is linked to projects in multiple Tuist accounts"
    end

    test "returns 403 when no project is linked to the repository", %{conn: conn} do
      stub(OIDC, :claims, fn _token, _account -> {:ok, %{repository: "nonexistent/repo"}} end)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/auth/oidc/token", %{token: "oidc-token"})

      response = json_response(conn, :forbidden)
      assert response["message"] =~ "No projects linked"
    end

    test "returns 401 when OIDC token is invalid", %{conn: conn} do
      stub(OIDC, :claims, fn _token, _account -> {:error, :invalid_token} end)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/auth/oidc/token", %{token: "invalid-token"})

      response = json_response(conn, :unauthorized)
      assert response["message"] =~ "Invalid"
    end

    test "returns 400 when OIDC token is from unsupported CI provider", %{conn: conn} do
      stub(OIDC, :claims, fn _token, _account -> {:error, :unsupported_provider, "https://gitlab.com"} end)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/auth/oidc/token", %{token: "gitlab-token"})

      response = json_response(conn, :bad_request)
      assert response["message"] =~ "Unsupported CI provider"
      assert response["message"] =~ "gitlab.com"
      assert response["message"] =~ "GitHub Actions"
    end

    test "returns 401 when OIDC token is expired", %{conn: conn} do
      stub(OIDC, :claims, fn _token, _account -> {:error, :token_expired} end)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/auth/oidc/token", %{token: "expired-token"})

      response = json_response(conn, :unauthorized)
      assert response["message"] =~ "expired"
    end

    test "returns 401 when OIDC token audience is invalid", %{conn: conn} do
      stub(OIDC, :claims, fn _token, _account -> {:error, :invalid_audience} end)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/auth/oidc/token", %{token: "wrong-audience-token"})

      response = json_response(conn, :unauthorized)
      assert response["message"] =~ "audience"
    end
  end

  describe "POST /api/auth/oidc/token with a signed GitHub Actions token" do
    setup do
      stub(Tuist.KeyValueStore, :get_or_update, fn _key, _opts, func -> func.() end)
      :ok
    end

    test "does not authorize projects linked to a GitHub Enterprise Server repository with the same name", %{conn: conn} do
      account = AccountsFixtures.organization_fixture(preload: [:account]).account
      ghes_installation_fixture(account)

      ProjectsFixtures.project_fixture(
        account_id: account.id,
        vcs_connection: [repository_full_handle: "acme-internal/app"]
      )

      conn = exchange(conn, "acme-internal/app")

      assert json_response(conn, :forbidden)["message"] =~ "No projects linked"
    end

    test "authorizes only github.com-linked projects when a GitHub Enterprise Server link has the same name", %{
      conn: conn
    } do
      project =
        ProjectsFixtures.project_fixture(vcs_connection: [repository_full_handle: "acme/app"], preload: [:account])

      other_account = AccountsFixtures.organization_fixture(preload: [:account]).account
      ghes_installation_fixture(other_account)

      ProjectsFixtures.project_fixture(
        account_id: other_account.id,
        vcs_connection: [repository_full_handle: "acme/app"]
      )

      conn = exchange(conn, "acme/app")

      {:ok, claims} = Tuist.Guardian.decode_and_verify(json_response(conn, :ok)["access_token"])
      assert claims["sub"] == to_string(project.account.id)
      assert claims["project_ids"] == [project.id]
    end

    test "grants sandbox access only to the simulators probe workflow on tuist/tuist's main branch", %{conn: conn} do
      account = AccountsFixtures.organization_fixture(name: "tuist", preload: [:account]).account

      for repository <- ["tuist/tuist", "tuist/other"] do
        ProjectsFixtures.project_fixture(account_id: account.id, vcs_connection: [repository_full_handle: repository])
      end

      workflows = "tuist/tuist/.github/workflows"
      probe = %{"job_workflow_ref" => "#{workflows}/simulators-probe.yml@refs/heads/main", "ref" => "refs/heads/main"}

      # Its token is marked, so its creates stay out of the time-to-ready target.
      assert grant(conn, "tuist/tuist", probe) == {["ci", "account:sandboxes:write"], :simulators_probe}

      for {repository, claims} <- [
            {"tuist/tuist", %{}},
            {"tuist/tuist", %{probe | "job_workflow_ref" => "#{workflows}/server.yml@refs/heads/main"}},
            {"tuist/tuist", %{probe | "job_workflow_ref" => "#{workflows}/simulators-probe.yml@refs/heads/feature"}},
            {"tuist/tuist", %{probe | "ref" => "refs/heads/feature"}},
            {"tuist/other", probe}
          ] do
        assert grant(conn, repository, claims) == {["ci"], nil}
      end
    end

    test "keeps the simulators probe workflow CI-only on any other account", %{conn: conn} do
      ProjectsFixtures.project_fixture(vcs_connection: [repository_full_handle: "tuist/tuist"])

      assert grant(conn, "tuist/tuist", %{
               "job_workflow_ref" => "tuist/tuist/.github/workflows/simulators-probe.yml@refs/heads/main",
               "ref" => "refs/heads/main"
             }) == {["ci"], nil}
    end
  end

  describe "changing a test case with an exchanged GitHub Actions token" do
    test "records the workflow run that made the change", %{conn: conn} do
      project =
        ProjectsFixtures.project_fixture(vcs_connection: [repository_full_handle: "acme/app"], preload: [:account])

      test_case = RunsFixtures.test_case_fixture(project_id: project.id, state: "enabled")

      IngestRepo.insert_all(TestCase, [Map.take(Map.from_struct(test_case), TestCase.__schema__(:fields))])

      %{"access_token" => token} =
        conn
        |> exchange("acme/app", %{
          "job_workflow_ref" => "acme/app/.github/workflows/ci.yml@refs/pull/7/merge",
          "ref" => "refs/pull/7/merge",
          "run_id" => "4242"
        })
        |> json_response(:ok)

      response =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> put_req_header("content-type", "application/json")
        |> patch("/api/projects/#{project.account.name}/#{project.name}/tests/test-cases/#{test_case.id}", %{
          state: "muted"
        })
        |> json_response(:ok)

      assert response["state"] == "muted"

      assert {[%{event_type: "muted", actor_id: actor_id, credential: credential}], _meta} =
               Tests.list_test_case_events(test_case.id)

      assert actor_id == project.account.id

      assert credential ==
               "GitHub Actions run 4242 of acme/app on refs/pull/7/merge (acme/app/.github/workflows/ci.yml@refs/pull/7/merge)"
    end
  end

  describe "quarantining with an exchanged GitHub Actions token" do
    setup do
      stub(Tuist.KeyValueStore, :get_or_update, fn _key, _opts, func -> func.() end)

      project =
        ProjectsFixtures.project_fixture(vcs_connection: [repository_full_handle: "acme/app"], preload: [:account])

      # GitHub's default branch is `trunk`; the project still says `main`.
      assert project.default_branch == "main"

      stub(Client, :get_repository, fn _installation, "acme/app" ->
        {:ok, %{"id" => 4242, "default_branch" => "trunk"}}
      end)

      %{project: project}
    end

    @run %{"ref" => "refs/heads/trunk", "event_name" => "push", "repository_id" => "4242", "run_id" => "1"}

    test "logs, without refusing, all but runs of the default branch itself", %{conn: conn, project: project} do
      for event <- ["push", "schedule", "workflow_dispatch"] do
        assert {event, quarantine_log(conn, project, %{@run | "event_name" => event})} == {event, nil}
      end

      for claims <- [
            %{"ref" => "refs/pull/7/merge", "event_name" => "pull_request"},
            %{"ref" => "refs/heads/feature"},
            # The branch Tuist's own setting names isn't the repository's default.
            %{"ref" => "refs/heads/main"},
            %{"ref" => "refs/tags/trunk"},
            %{"ref" => "refs/heads/refs/heads/trunk"},
            %{"ref" => "refs/heads/feature/trunk"},
            %{"ref" => "trunk"},
            %{"event_name" => "pull_request_target"},
            %{"event_name" => "pull_request"},
            %{"event_name" => "workflow_run"},
            %{"event_name" => "issue_comment"},
            %{"event_name" => nil},
            %{"repository_id" => "4243"},
            %{"repository_id" => nil}
          ] do
        assert quarantine_log(conn, project, Map.merge(@run, claims)) =~ "job_type=github_actions"
      end

      assert quarantine_log(conn, project, %{@run | "ref" => "refs/pull/7/merge", "event_name" => "pull_request"}) =~
               ~s(event="pull_request" ref="refs/pull/7/merge" )

      # Undoing a quarantine is never refused.
      assert quarantine_log(conn, project, %{@run | "ref" => "refs/heads/feature"}, "enabled") == nil
    end

    test "logs a run it can't check because GitHub doesn't answer", %{conn: conn, project: project} do
      stub(Client, :get_repository, fn _installation, _handle -> {:error, :unavailable} end)

      assert quarantine_log(conn, project, @run) =~ "job_type=github_actions"
    end

    defp quarantine_log(conn, project, claims, state \\ "muted") do
      %{"access_token" => token} = conn |> exchange("acme/app", claims) |> json_response(:ok)
      test_case = RunsFixtures.test_case_fixture(project_id: project.id)
      stub(Tests, :get_test_case_by_id, fn _id -> {:ok, test_case} end)
      stub(Tests, :update_test_case, fn _id, attrs, _opts -> {:ok, Map.merge(test_case, attrs)} end)

      log =
        capture_log(fn ->
          assert build_conn()
                 |> put_req_header("authorization", "Bearer #{token}")
                 |> put_req_header("content-type", "application/json")
                 |> patch("/api/projects/#{project.account.name}/#{project.name}/tests/test-cases/#{test_case.id}", %{
                   state: state
                 })
                 |> json_response(:ok)
        end)

      # Other tests log at the same time, so look only at this project's line.
      refused = "test_quarantine would be refused: account_id=#{project.account_id} project_id=#{project.id} "
      log |> String.split("\n") |> Enum.find(&(&1 =~ refused))
    end
  end

  describe "POST /api/auth/oidc/token with a signed Bitrise token" do
    setup do
      stub(Tuist.KeyValueStore, :get_or_update, fn _key, _opts, func -> func.() end)
      stub(Tuist.OIDC.JWKSCache, :get_or_update, fn _url, func -> func.() end)
      stub(SSRFGuard, :pin, fn url -> {:ok, url, URI.parse(url).host} end)
      stub(SSRFGuard, :connect_options, fn _hostname -> [] end)
      :ok
    end

    # Bitrise takes the repository claims from the app's settings, which any
    # app admin can point at any repository.
    test "does not authorize projects linked to the repository a Bitrise app names", %{conn: conn} do
      stub(Tuist.Time, :utc_now, fn -> ~U[2027-01-01 00:00:00Z] end)
      victim = AccountsFixtures.organization_fixture(preload: [:account]).account

      ProjectsFixtures.project_fixture(
        account_id: victim.id,
        vcs_connection: [repository_full_handle: "victim-corp/ios-app"]
      )

      claims = %{
        "workspace_slug" => "attacker-workspace",
        "app_slug" => "attacker-app",
        "repository_owner" => "victim-corp",
        "repository_slug" => "ios-app",
        "repository_url" => "https://github.com/victim-corp/ios-app.git"
      }

      response = conn |> exchange_bitrise(claims) |> json_response(:bad_request)
      refute Map.has_key?(response, "access_token")
      assert response["message"] =~ "authentication#bitrise"

      refute build_conn()
             |> exchange_bitrise(claims, victim.name)
             |> json_response(:unauthorized)
             |> Map.has_key?("access_token")
    end

    # Until the cutoff the repository mapping stays only for the accounts
    # that relied on it, so a Bitrise app naming anyone else's repository
    # gets nothing.
    test "does not authorize a repository outside the legacy allowlist before the cutoff", %{conn: conn} do
      stub(Tuist.Time, :utc_now, fn -> ~U[2026-12-13 12:00:00Z] end)
      victim = AccountsFixtures.organization_fixture(preload: [:account]).account

      ProjectsFixtures.project_fixture(
        account_id: victim.id,
        vcs_connection: [repository_full_handle: "victim-corp/ios-app"]
      )

      claims = %{
        "workspace_slug" => "attacker-workspace",
        "app_slug" => "attacker-app",
        "repository_owner" => "victim-corp",
        "repository_slug" => "ios-app",
        "repository_url" => "https://github.com/victim-corp/ios-app.git"
      }

      {response, log} = with_log(fn -> conn |> exchange_bitrise(claims) |> json_response(:bad_request) end)

      refute Map.has_key?(response, "access_token")
      assert response["message"] =~ "authentication#bitrise"
      assert log =~ ~s(app_slug="attacker-app")
      assert log =~ ~s(repository="victim-corp/ios-app")
      assert log =~ "account_id=#{victim.id}"
      assert log =~ "outcome=denied"
    end

    test "keeps authorizing the repository's projects for allowlisted Bitrise accounts until the cutoff", %{conn: conn} do
      stub(Tuist.Time, :utc_now, fn -> ~U[2026-12-31 23:59:59Z] end)
      account = AccountsFixtures.organization_fixture(preload: [:account]).account
      stub(OIDC, :legacy_bitrise_account_ids, fn -> [account.id] end)

      project =
        ProjectsFixtures.project_fixture(
          account_id: account.id,
          vcs_connection: [repository_full_handle: "customer-corp/ios-app"]
        )

      claims = %{
        "repository_owner" => "customer-corp",
        "repository_slug" => "ios-app",
        "repository_url" => "https://github.com/customer-corp/ios-app.git"
      }

      claims = Map.put(claims, "app_slug", "customer-app")
      {response, log} = with_log(fn -> conn |> exchange_bitrise(claims) |> json_response(:ok) end)
      assert log =~ ~s(app_slug="customer-app")
      assert log =~ "outcome=granted"

      {:ok, token_claims} = Tuist.Guardian.decode_and_verify(response["access_token"])
      assert token_claims["project_ids"] == [project.id]
    end

    test "grants the account whose trust policy names the token's Bitrise workspace", %{conn: conn} do
      account = AccountsFixtures.organization_fixture(preload: [:account]).account

      {:ok, _policy} =
        Accounts.create_oidc_trust_policy(account, %{
          name: "Bitrise",
          issuer: "https://token.builds.bitrise.io",
          jwks_url: "https://token.builds.bitrise.io/.well-known/jwks",
          audience: "tuist",
          claims: %{"workspace_slug" => "customer-workspace"}
        })

      response = conn |> exchange_bitrise(%{"workspace_slug" => "customer-workspace"}, account.name) |> json_response(:ok)

      {:ok, claims} = Tuist.Guardian.decode_and_verify(response["access_token"])
      assert claims["sub"] == to_string(account.id)
      assert claims["scopes"] == ["ci"]
      assert claims["all_projects"] == true

      assert build_conn()
             |> exchange_bitrise(%{"workspace_slug" => "other-workspace"}, account.name)
             |> json_response(:unauthorized)
    end
  end

  describe "POST /api/auth/oidc/token with a Claude Code session token" do
    setup do
      stub(Tuist.KeyValueStore, :get_or_update, fn _key, _opts, func -> func.() end)
      stub(Tuist.FeatureFlags, :sandboxes_enabled?, fn _account -> true end)
      account = AccountsFixtures.organization_fixture(preload: [:account]).account

      SandboxesFixtures.agent_environment_fixture(
        account: account,
        kind: :claude_code,
        anthropic_environment_id: "ccpool_01connected"
      )

      %{account: account}
    end

    test "grants a session of a connected environment CI and sandbox access to its account, for no longer than the session token",
         %{conn: conn, account: account} do
      expires_at = DateTime.utc_now() |> DateTime.add(600) |> DateTime.to_unix()

      response = conn |> exchange_session_token(%{"exp" => expires_at}) |> json_response(:ok)

      {:ok, claims} = Tuist.Guardian.decode_and_verify(response["access_token"])
      assert claims["sub"] == to_string(account.id)
      assert claims["scopes"] == ["ci", "account:sandboxes:write", "account:remote_builds:write"]
      assert claims["preferred_username"] == account.name
      assert claims["all_projects"] == true
      assert response["expires_in"] in 590..600
      assert claims["exp"] <= expires_at
    end

    test "refuses other tokens of self-hosted environments, which share the signing keys", %{conn: conn} do
      conn = exchange_session_token(conn, %{"ccr:role" => "runner"})

      assert json_response(conn, :unauthorized)
    end

    test "refuses a token whose audience is not its environment", %{conn: conn} do
      conn = exchange_session_token(conn, %{"aud" => ["anthropic-api", "ccpool_01other"]})

      assert json_response(conn, :unauthorized)
    end

    test "refuses sessions of an environment no account connected or that was disabled", %{
      conn: conn,
      account: account
    } do
      unknown =
        exchange_session_token(conn, %{
          "ccr:pool_id" => "ccpool_01unknown",
          "aud" => ["anthropic-api", "ccpool_01unknown"]
        })

      assert json_response(unknown, :forbidden)["message"] =~ "Claude Code environment is not connected"

      [environment] = Tuist.Sandboxes.list_agent_environments(account)
      environment |> Ecto.Changeset.change(enabled: false) |> Tuist.Repo.update!()

      assert build_conn() |> exchange_session_token() |> json_response(:forbidden)
    end

    test "accepts a session token only with Anthropic's self-hosted prefix", %{conn: conn} do
      conn = exchange_session_token(conn, %{}, "")

      refute conn.status == 200
    end
  end

  describe "POST /api/auth/oidc/token with a Devin session token" do
    setup do
      stub(Tuist.KeyValueStore, :get_or_update, fn _key, _opts, func -> func.() end)
      stub(Tuist.FeatureFlags, :devin_integration_enabled?, fn _account -> true end)
      account = AccountsFixtures.organization_fixture(preload: [:account]).account

      integration =
        Tuist.Repo.insert!(%Tuist.Sandboxes.DevinIntegration{
          account_id: account.id,
          api_token: "cog_test",
          linux_outpost_id: "op_linux",
          macos_outpost_id: "op_mac",
          devin_org_id: "org-connected"
        })

      SandboxesFixtures.sandbox_fixture(
        account: account,
        devin_integration_id: integration.id,
        devin_session_id: "devin-running"
      )

      %{account: account, integration: integration}
    end

    test "grants a session Tuist runs CI access to the integration's account, without sandbox access", %{
      conn: conn,
      account: account
    } do
      response = conn |> exchange_devin_token() |> json_response(:ok)

      {:ok, claims} = Tuist.Guardian.decode_and_verify(response["access_token"])
      assert claims["sub"] == to_string(account.id)
      assert claims["scopes"] == ["ci"]
      assert claims["all_projects"] == true
    end

    test "refuses a session Tuist doesn't run, or one of another Devin organization", %{conn: conn} do
      assert conn |> exchange_devin_token(%{"devin_id" => "devin-elsewhere"}) |> json_response(:forbidden)

      assert build_conn()
             |> exchange_devin_token(%{"org_id" => "org-other"})
             |> json_response(:forbidden)
    end

    test "refuses sessions once Devin is disconnected", %{conn: conn, integration: integration} do
      integration |> Ecto.Changeset.change(enabled: false, api_token: nil) |> Tuist.Repo.update!()

      assert conn |> exchange_devin_token() |> json_response(:forbidden)
    end

    test "refuses a session's general token, which names no audience", %{conn: conn} do
      conn = exchange_devin_token(conn, %{"aud" => nil, "token_use" => "general"})

      assert json_response(conn, :unauthorized)
    end

    test "the grant names its integration and stops working once Devin is disconnected", %{
      conn: conn,
      integration: integration
    } do
      %{"access_token" => token} = conn |> exchange_devin_token() |> json_response(:ok)

      {:ok, claims} = Tuist.Guardian.decode_and_verify(token)
      assert claims["devin_integration_id"] == integration.id
      assert {:ok, subject, _claims} = Tuist.Guardian.resource_from_token(token)
      assert subject.connection == {:devin_integration, integration.id}

      integration |> Ecto.Changeset.change(enabled: false, api_token: nil) |> Tuist.Repo.update!()

      assert {:error, :credentials_revoked} = Tuist.Guardian.resource_from_token(token)
    end

    test "a grant stays revoked when the account reconnects another Devin organization", %{
      conn: conn,
      integration: integration
    } do
      %{"access_token" => token} = conn |> exchange_devin_token() |> json_response(:ok)

      {:ok, claims} = Tuist.Guardian.decode_and_verify(token)
      assert claims["devin_org_id"] == "org-connected"

      integration
      |> Ecto.Changeset.change(enabled: false, api_token: nil)
      |> Tuist.Repo.update!()
      |> Ecto.Changeset.change(enabled: true, api_token: "cog_other", devin_org_id: "org-other")
      |> Tuist.Repo.update!()

      assert {:error, :credentials_revoked} = Tuist.Guardian.resource_from_token(token)
    end

    test "a grant stays revoked when the account reconnects the same Devin organization", %{
      conn: conn,
      integration: integration
    } do
      %{"access_token" => token} = conn |> exchange_devin_token() |> json_response(:ok)
      reconnected_at = :second |> DateTime.utc_now() |> DateTime.add(1)

      integration
      |> Ecto.Changeset.change(enabled: false, api_token: nil)
      |> Tuist.Repo.update!()
      |> Ecto.Changeset.change(enabled: true, api_token: "cog_again", connected_at: reconnected_at)
      |> Tuist.Repo.update!()

      assert {:error, :credentials_revoked} = Tuist.Guardian.resource_from_token(token)
    end

    test "a grant issued after the integration connected stands", %{conn: conn, integration: integration} do
      integration
      |> Ecto.Changeset.change(connected_at: :second |> DateTime.utc_now() |> DateTime.add(-60))
      |> Tuist.Repo.update!()

      %{"access_token" => token} = conn |> exchange_devin_token() |> json_response(:ok)

      assert {:ok, _subject, _claims} = Tuist.Guardian.resource_from_token(token)
    end

    test "logs who signed in and who was refused, without the token", %{
      conn: conn,
      account: account,
      integration: integration
    } do
      Logger.put_module_level(OIDCController, :info)
      on_exit(fn -> Logger.delete_module_level(OIDCController) end)

      log =
        capture_log([level: :info], fn ->
          assert conn |> exchange_devin_token() |> json_response(:ok)
          assert build_conn() |> exchange_devin_token(%{"devin_id" => "devin-elsewhere"}) |> json_response(:forbidden)
        end)

      assert log =~
               "Devin OIDC exchange: org_id=org-connected devin_id=devin-running " <>
                 "integration_id=#{integration.id} account_id=#{account.id} outcome=granted"

      assert log =~ "Devin OIDC exchange: org_id=org-connected devin_id=devin-elsewhere outcome=denied"
      refute log =~ "eyJ"
    end

    test "refuses a session whose sandbox Tuist already deleted, as on a reconnected integration", %{
      conn: conn,
      account: account,
      integration: integration
    } do
      SandboxesFixtures.sandbox_fixture(
        account: account,
        devin_integration_id: integration.id,
        devin_session_id: "devin-ended",
        state: :deleted
      )

      assert conn |> exchange_devin_token(%{"devin_id" => "devin-ended"}) |> json_response(:forbidden)
    end

    test "grants no more time than the Devin token has left", %{conn: conn} do
      expires_at = DateTime.to_unix(DateTime.utc_now()) + 60

      response = conn |> exchange_devin_token(%{"exp" => expires_at}) |> json_response(:ok)

      {:ok, claims} = Tuist.Guardian.decode_and_verify(response["access_token"])
      assert response["expires_in"] <= 60
      assert claims["exp"] <= expires_at
    end
  end

  defp ghes_installation_fixture(account) do
    {:ok, _installation} =
      Tuist.VCS.create_github_app_installation(%{
        account_id: account.id,
        installation_id: "#{account.id}54321",
        client_url: "https://ghes.example.test"
      })
  end

  defp exchange_session_token(conn, claims \\ %{}, prefix \\ "sk-ant-cc-") do
    jwk = JOSE.JWK.generate_key({:ec, "P-256"})
    {_, public_jwk} = jwk |> JOSE.JWK.to_public() |> JOSE.JWK.to_map()
    jwks = %{"keys" => [Map.merge(public_jwk, %{"use" => "sig", "alg" => "ES256", "kid" => "ccr-key"})]}

    claims =
      Map.merge(
        %{
          "iss" => "ccr",
          "sub" => "ccr:session:cse_01abc",
          "aud" => ["anthropic-api", "ccpool_01connected"],
          "exp" => DateTime.utc_now() |> DateTime.add(4 * 3600) |> DateTime.to_unix(),
          "iat" => DateTime.to_unix(DateTime.utc_now()),
          "ccr:role" => "session_worker",
          "ccr:pool_id" => "ccpool_01connected",
          "ccr:session_id" => "cse_01abc"
        },
        claims
      )

    {_, token} =
      jwk |> JOSE.JWT.sign(%{"alg" => "ES256", "kid" => "ccr-key"}, JOSE.JWT.from_map(claims)) |> JOSE.JWS.compact()

    stub(Req, :get, fn "https://api.anthropic.com/v1/code/.well-known/jwks.json", _opts ->
      {:ok, %{status: 200, body: jwks}}
    end)

    conn
    |> put_req_header("content-type", "application/json")
    |> post(~p"/api/auth/oidc/token", %{token: prefix <> token})
  end

  defp exchange_devin_token(conn, claims \\ %{}) do
    jwk = JOSE.JWK.generate_key({:rsa, 2048})
    {_, public_jwk} = jwk |> JOSE.JWK.to_public() |> JOSE.JWK.to_map()
    jwks = %{"keys" => [Map.merge(public_jwk, %{"use" => "sig", "alg" => "RS256", "kid" => "devin-key"})]}
    now = DateTime.to_unix(DateTime.utc_now())

    claims =
      %{
        "iss" => "https://app.devin.ai",
        "sub" => "org_id:org-connected",
        "aud" => "tuist",
        "iat" => now,
        "nbf" => now,
        "exp" => now + 60,
        "org_id" => "org-connected",
        "devin_id" => "devin-running"
      }
      |> Map.merge(claims)
      |> Map.reject(fn {_key, value} -> is_nil(value) end)

    {_, token} =
      jwk |> JOSE.JWT.sign(%{"alg" => "RS256", "kid" => "devin-key"}, JOSE.JWT.from_map(claims)) |> JOSE.JWS.compact()

    stub(Req, :get, fn "https://app.devin.ai/.well-known/jwks.json", _opts -> {:ok, %{status: 200, body: jwks}} end)

    conn
    |> put_req_header("content-type", "application/json")
    |> post(~p"/api/auth/oidc/token", %{token: token})
  end

  defp exchange_bitrise(conn, claims, account_handle \\ nil) do
    jwk = JOSE.JWK.generate_key({:rsa, 2048})
    {_, public_jwk} = jwk |> JOSE.JWK.to_public() |> JOSE.JWK.to_map()
    jwks = %{"keys" => [Map.merge(public_jwk, %{"use" => "sig", "alg" => "RS256", "kid" => "bitrise-key"})]}

    claims =
      Map.merge(
        %{
          "iss" => "https://token.builds.bitrise.io",
          "aud" => "tuist",
          "exp" => DateTime.utc_now() |> DateTime.add(3600) |> DateTime.to_unix()
        },
        claims
      )

    {_, token} =
      jwk |> JOSE.JWT.sign(%{"alg" => "RS256", "kid" => "bitrise-key"}, JOSE.JWT.from_map(claims)) |> JOSE.JWS.compact()

    stub(Req, :get, fn "https://token.builds.bitrise.io/.well-known/jwks", _opts ->
      {:ok, %{status: 200, body: jwks}}
    end)

    stub(Tuist.OIDC.JWKSClient, :get, fn "https://token.builds.bitrise.io/.well-known/jwks", _opts ->
      {:ok, %{status: 200, body: JSON.encode!(jwks)}}
    end)

    body = if account_handle, do: %{token: token, account_handle: account_handle}, else: %{token: token}

    conn
    |> put_req_header("content-type", "application/json")
    |> post(~p"/api/auth/oidc/token", body)
  end

  # The exchanged token's scopes and the `connection` its subject resolves to.
  defp grant(conn, repository, claims) do
    response = conn |> exchange(repository, claims) |> json_response(:ok)
    {:ok, claims} = Tuist.Guardian.decode_and_verify(response["access_token"])
    {:ok, subject} = Tuist.Guardian.resource_from_claims(claims)
    {subject.scopes, subject.connection}
  end

  defp exchange(conn, repository, extra_claims \\ %{}) do
    jwk = JOSE.JWK.generate_key({:rsa, 2048})
    {_, public_jwk} = jwk |> JOSE.JWK.to_public() |> JOSE.JWK.to_map()
    jwks = %{"keys" => [Map.merge(public_jwk, %{"use" => "sig", "alg" => "RS256", "kid" => "test-key"})]}

    claims = %{
      "iss" => "https://token.actions.githubusercontent.com",
      "aud" => "tuist",
      "exp" => DateTime.utc_now() |> DateTime.add(3600) |> DateTime.to_unix(),
      "repository" => repository
    }

    claims = Map.merge(claims, extra_claims)

    {_, token} =
      jwk |> JOSE.JWT.sign(%{"alg" => "RS256", "kid" => "test-key"}, JOSE.JWT.from_map(claims)) |> JOSE.JWS.compact()

    stub(Req, :get, fn "https://token.actions.githubusercontent.com/.well-known/jwks", _opts ->
      {:ok, %{status: 200, body: jwks}}
    end)

    conn
    |> put_req_header("content-type", "application/json")
    |> post(~p"/api/auth/oidc/token", %{token: token})
  end
end
