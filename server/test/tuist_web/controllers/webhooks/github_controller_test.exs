defmodule TuistWeb.Webhooks.GitHubControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  alias Tuist.Bundles
  alias Tuist.Checks.Workers.StartRunWorker
  alias Tuist.Projects
  alias Tuist.Repo
  alias Tuist.Runners.Claims
  alias Tuist.Runners.Jobs
  alias Tuist.Runners.Workers.DispatchWorker
  alias Tuist.Runners.Workers.RecordWorkflowRunWorker
  alias Tuist.Runners.WorkflowJob
  alias Tuist.Runners.WorkflowJobs
  alias Tuist.Snapshots.Build
  alias Tuist.Tests.Coverage.Gates
  alias Tuist.Tests.Coverage.Gates.Approver
  alias Tuist.VCS
  alias Tuist.VCS.GitHubAppInstallation
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.BundlesFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistTestSupport.Fixtures.VCSFixtures
  alias TuistWeb.Webhooks.GitHubController

  describe "handle/2" do
    test "returns ok for unknown event types", %{conn: conn} do
      # Given
      conn = put_req_header(conn, "x-github-event", "push")

      # When
      result = GitHubController.handle(conn, %{})

      # Then
      assert result.status == 200
    end

    test "a push starts the checks of its repository, for an account that has them", %{conn: conn} do
      stub(Tuist.Environment, :runners_available?, fn -> true end)
      %{account: account} = AccountsFixtures.user_fixture()
      VCSFixtures.github_app_installation_fixture(account_id: account.id, installation_id: "12345")

      push = fn ->
        conn
        |> put_req_header("x-github-event", "push")
        |> GitHubController.handle(%{
          "ref" => "refs/heads/main",
          "before" => String.duplicate("a", 40),
          "after" => String.duplicate("b", 40),
          "repository" => %{"full_name" => "acme/app", "default_branch" => "main"},
          "installation" => %{"id" => 12_345}
        })
      end

      assert push.().status == 200
      refute_enqueued(worker: StartRunWorker)

      stub(FunWithFlags, :enabled?, fn
        :ci, [for: actor] -> actor.id == account.id
        flag, opts -> call_original(FunWithFlags, :enabled?, [flag, opts])
      end)

      assert push.().status == 200

      assert_enqueued(
        worker: StartRunWorker,
        args: %{repository: "acme/app", installation_id: 12_345, revision: String.duplicate("b", 40)}
      )
    end

    test "handles installation deleted event successfully", %{conn: conn} do
      # Given
      user = AccountsFixtures.user_fixture()
      account = user.account
      installation_id = "12345"

      github_app_installation =
        VCSFixtures.github_app_installation_fixture(
          account_id: account.id,
          installation_id: installation_id
        )

      conn = put_req_header(conn, "x-github-event", "installation")

      expect(VCS, :get_github_app_installation_by_installation_id, fn ^installation_id ->
        {:ok, github_app_installation}
      end)

      expect(VCS, :delete_github_app_installation, fn ^github_app_installation ->
        {:ok, github_app_installation}
      end)

      # When
      result =
        GitHubController.handle(conn, %{
          "action" => "deleted",
          "installation" => %{"id" => installation_id}
        })

      # Then
      assert result.status == 200
    end

    test "deletes the github.com row on uninstall when GitHub sends the App ID via X-GitHub-Hook-Installation-Target-ID",
         %{conn: conn} do
      # Regression: github.com installations leave `app_id` NULL on the
      # row, so a naive `app_id = ?` filter on the lookup would miss
      # the row and the uninstall webhook would 200 OK without actually
      # deleting it (the symptom the user hit on staging). The fix is
      # to route github.com webhooks (App ID matches the env var) by
      # `client_url='https://github.com'` instead.
      user = AccountsFixtures.user_fixture()
      installation_id = "gh-com-12345"
      app_id = "777"

      stub(Tuist.Environment, :github_app_id, fn -> app_id end)

      installation =
        VCSFixtures.github_app_installation_fixture(
          account_id: user.account.id,
          installation_id: installation_id,
          client_url: "https://github.com"
        )

      conn =
        conn
        |> put_req_header("x-github-event", "installation")
        |> put_req_header("x-github-hook-installation-target-id", app_id)

      expect(VCS, :get_github_app_installation_by_installation_id, fn ^installation_id, opts ->
        assert Keyword.fetch!(opts, :client_url) == "https://github.com"
        refute Keyword.has_key?(opts, :app_id)
        {:ok, installation}
      end)

      expect(VCS, :delete_github_app_installation, fn ^installation ->
        {:ok, installation}
      end)

      result =
        GitHubController.handle(conn, %{
          "action" => "deleted",
          "installation" => %{"id" => installation_id}
        })

      assert result.status == 200
    end

    test "handles installation deleted event when installation not found", %{conn: conn} do
      # Given
      installation_id = "99999"
      conn = put_req_header(conn, "x-github-event", "installation")

      expect(VCS, :get_github_app_installation_by_installation_id, fn ^installation_id ->
        {:error, :not_found}
      end)

      # When
      result =
        GitHubController.handle(conn, %{
          "action" => "deleted",
          "installation" => %{"id" => installation_id}
        })

      # Then
      assert result.status == 200
    end

    test "handles installation created event successfully", %{conn: conn} do
      # Given
      user = AccountsFixtures.user_fixture()
      account = user.account
      installation_id = "67890"
      html_url = "https://github.com/organizations/tuist/settings/installations/67890"

      github_app_installation =
        VCSFixtures.github_app_installation_fixture(
          account_id: account.id,
          installation_id: installation_id
        )

      conn = put_req_header(conn, "x-github-event", "installation")

      expect(VCS, :get_github_app_installation_by_installation_id, fn ^installation_id ->
        {:ok, github_app_installation}
      end)

      expect(VCS, :update_github_app_installation, fn ^github_app_installation, %{html_url: ^html_url} ->
        {:ok, %{github_app_installation | html_url: html_url}}
      end)

      # When
      result =
        GitHubController.handle(conn, %{
          "action" => "created",
          "installation" => %{"id" => installation_id, "html_url" => html_url}
        })

      # Then
      assert result.status == 200
    end

    test "handles installation created event when installation not found after retries",
         %{
           conn: conn
         } do
      # Given
      installation_id = "88888"
      html_url = "https://github.com/organizations/tuist/settings/installations/88888"
      conn = put_req_header(conn, "x-github-event", "installation")

      # Expect 3 attempts (original + 2 retries)
      expect(VCS, :get_github_app_installation_by_installation_id, 3, fn ^installation_id ->
        {:error, :not_found}
      end)

      # When
      log =
        ExUnit.CaptureLog.capture_log(fn ->
          result =
            GitHubController.handle(conn, %{
              "action" => "created",
              "installation" => %{"id" => installation_id, "html_url" => html_url}
            })

          # Then
          assert result.status == 200
        end)

      # Verify final error was logged after all retries exhausted
      assert log =~ "installation_id=#{installation_id}"
      assert log =~ "not found after retries"
    end

    test "handles installation created event with successful retry",
         %{
           conn: conn
         } do
      # Given
      user = AccountsFixtures.user_fixture()
      account = user.account
      installation_id = "99999"
      html_url = "https://github.com/organizations/tuist/settings/installations/99999"

      github_app_installation =
        VCSFixtures.github_app_installation_fixture(
          account_id: account.id,
          installation_id: installation_id
        )

      conn = put_req_header(conn, "x-github-event", "installation")

      # Simulate race condition: first call returns not found, but installation
      # is created by the time of the retry
      call_count = :counters.new(1, [])

      expect(VCS, :get_github_app_installation_by_installation_id, 2, fn ^installation_id ->
        count = :counters.get(call_count, 1)
        :counters.add(call_count, 1, 1)

        if count == 0 do
          {:error, :not_found}
        else
          {:ok, github_app_installation}
        end
      end)

      expect(VCS, :update_github_app_installation, fn ^github_app_installation, %{html_url: ^html_url} ->
        {:ok, %{github_app_installation | html_url: html_url}}
      end)

      # When
      result =
        GitHubController.handle(conn, %{
          "action" => "created",
          "installation" => %{"id" => installation_id, "html_url" => html_url}
        })

      # Then - successfully handled after retry
      assert result.status == 200
    end

    test "fills installation_id on a pending GHES row when installation.created arrives before the setup callback (manifest-flow bootstrap race)",
         %{conn: conn} do
      # Regression: when `resolve_webhook_secret/1` HMAC-matches a row by
      # app_id (its `installation_id` is still nil — the setup callback
      # hasn't fired yet) and stashes it on conn.assigns, the
      # `installation.created` handler must fill the row's
      # `installation_id` from the body. Previously the handler looked
      # the row up by the body's installation_id, missed the pending
      # row entirely, and left it orphaned.
      user = AccountsFixtures.user_fixture()
      installation_id = "fresh-install-id"
      html_url = "https://github.example.com/organizations/x/settings/installations/fresh-install-id"

      pending_row = %GitHubAppInstallation{
        id: "00000000-0000-0000-0000-000000000001",
        account_id: user.account.id,
        installation_id: nil,
        client_url: "https://github.example.com",
        app_id: "999",
        webhook_secret: "wh"
      }

      conn =
        conn
        |> put_req_header("x-github-event", "installation")
        |> Plug.Conn.assign(:github_installation, pending_row)

      expect(VCS, :update_github_app_installation, fn ^pending_row, attrs ->
        assert attrs.installation_id == installation_id
        assert attrs.html_url == html_url
        {:ok, %{pending_row | installation_id: installation_id, html_url: html_url}}
      end)

      result =
        GitHubController.handle(conn, %{
          "action" => "created",
          "installation" => %{"id" => installation_id, "html_url" => html_url}
        })

      assert result.status == 200
    end

    test "releases the installation account's parked runner jobs when it accepts new permissions", %{conn: conn} do
      account = AccountsFixtures.user_fixture().account
      other_account = AccountsFixtures.user_fixture().account
      VCSFixtures.github_app_installation_fixture(account_id: account.id, installation_id: "770001")
      held_until = DateTime.add(DateTime.utc_now(), 1800, :second)

      for {workflow_job_id, account_id} <- [{770_011, account.id}, {770_012, other_account.id}] do
        :ok =
          WorkflowJobs.upsert_queued(%{workflow_job_id: workflow_job_id, account_id: account_id, fleet_name: "fleet-a"})

        :ok = WorkflowJobs.hold_dispatch(workflow_job_id, held_until)
      end

      conn = put_req_header(conn, "x-github-event", "installation")

      result =
        GitHubController.handle(conn, %{
          "action" => "new_permissions_accepted",
          "installation" => %{"id" => 770_001}
        })

      assert result.status == 200
      assert is_nil(Repo.get!(WorkflowJob, 770_011).dispatch_held_until)
      assert Repo.get!(WorkflowJob, 770_012).dispatch_held_until
    end

    test "returns ok for installation events with non-deleted actions", %{conn: conn} do
      # Given
      conn = put_req_header(conn, "x-github-event", "installation")

      # When
      result =
        GitHubController.handle(conn, %{
          "action" => "suspend",
          "installation" => %{"id" => "12345"}
        })

      # Then
      assert result.status == 200
    end
  end

  describe "handle/2 check_run events" do
    test "updates check run to success on accept action", %{conn: conn} do
      conn = put_req_header(conn, "x-github-event", "check_run")

      expect(VCS, :get_github_app_installation_by_installation_id, fn installation_id ->
        assert installation_id == "12345"
        {:ok, %{installation_id: "12345"}}
      end)

      expect(VCS, :update_check_run, fn params ->
        assert params.check_run_id == 42
        assert params.conclusion == "success"
        assert params.installation.installation_id == "12345"
        assert params.repository_full_handle == "org/repo"
        assert params.output.title == "Bundle size increase accepted"
        {:ok, %{"id" => 42}}
      end)

      result =
        GitHubController.handle(conn, %{
          "action" => "requested_action",
          "check_run" => %{"id" => 42, "name" => "tuist/bundle-size"},
          "requested_action" => %{"identifier" => "accept_bundle_size"},
          "installation" => %{"id" => 12_345},
          "repository" => %{"full_name" => "org/repo"}
        })

      assert result.status == 200
    end

    test "routes the lookup by app_id when the App ID header points at a manifest-flow GHES App",
         %{conn: conn} do
      stub(Tuist.Environment, :github_app_id, fn -> "999" end)

      conn =
        conn
        |> put_req_header("x-github-event", "check_run")
        |> put_req_header("x-github-hook-installation-target-id", "777")

      expect(VCS, :get_github_app_installation_by_installation_id, fn installation_id, opts ->
        assert installation_id == "12345"
        assert Keyword.fetch!(opts, :app_id) == "777"
        {:ok, %{installation_id: "12345"}}
      end)

      expect(VCS, :update_check_run, fn _params -> {:ok, %{"id" => 42}} end)

      result =
        GitHubController.handle(conn, %{
          "action" => "requested_action",
          "check_run" => %{"id" => 42, "name" => "tuist/bundle-size"},
          "requested_action" => %{"identifier" => "accept_bundle_size"},
          "installation" => %{"id" => 12_345},
          "repository" => %{"full_name" => "org/repo"}
        })

      assert result.status == 200
    end

    test "routes the lookup by client_url when the App ID matches the github.com Tuist App so github.com rows (with NULL app_id) still match",
         %{conn: conn} do
      # Regression: github.com installations leave `app_id` NULL on the
      # row (env-var fallback). An `app_id = ?` filter would miss them
      # entirely and post-HMAC handlers (uninstall, html_url update,
      # check_run) would silently no-op. Routing by `client_url` for
      # the github.com Tuist App restores the match.
      stub(Tuist.Environment, :github_app_id, fn -> "777" end)

      conn =
        conn
        |> put_req_header("x-github-event", "check_run")
        |> put_req_header("x-github-hook-installation-target-id", "777")

      expect(VCS, :get_github_app_installation_by_installation_id, fn installation_id, opts ->
        assert installation_id == "12345"
        assert Keyword.fetch!(opts, :client_url) == "https://github.com"
        refute Keyword.has_key?(opts, :app_id)
        {:ok, %{installation_id: "12345"}}
      end)

      expect(VCS, :update_check_run, fn _params -> {:ok, %{"id" => 42}} end)

      result =
        GitHubController.handle(conn, %{
          "action" => "requested_action",
          "check_run" => %{"id" => 42, "name" => "tuist/bundle-size"},
          "requested_action" => %{"identifier" => "accept_bundle_size"},
          "installation" => %{"id" => 12_345},
          "repository" => %{"full_name" => "org/repo"}
        })

      assert result.status == 200
    end

    test "accepts when the project's policy is everyone", %{conn: conn} do
      # Given
      %{project: project} = bundle_size_check_run_setup()
      bundle = BundlesFixtures.bundle_fixture(project: project)
      conn = put_req_header(conn, "x-github-event", "check_run")

      expect(VCS, :get_github_app_installation_by_installation_id, fn _ -> {:ok, %{installation_id: "12345"}} end)

      expect(VCS, :update_check_run, fn params ->
        assert params.conclusion == "success"
        assert params.output.summary == "The bundle size increase was accepted by @octocat."
        {:ok, %{"id" => 42}}
      end)

      # When
      result = GitHubController.handle(conn, check_run_params(bundle.id))

      # Then
      assert result.status == 200
      assert Bundles.get_bundle_size_approval(bundle.id).approved_by_handle == "octocat"
    end

    test "keeps the size report under the refusal so whoever can accept sees what they would accept", %{conn: conn} do
      # Given
      %{project: project} = bundle_size_check_run_setup()
      {:ok, project} = Projects.update_project(project, %{bundle_size_approval_policy: :selected})
      bundle = BundlesFixtures.bundle_fixture(project: project)
      conn = put_req_header(conn, "x-github-event", "check_run")

      report = "| Metric | Baseline | Current |\n|---|---|---|\n\n[View bundle details](https://tuist.dev)"

      expect(VCS, :get_github_app_installation_by_installation_id, fn _ -> {:ok, %{installation_id: "12345"}} end)

      expect(VCS, :update_check_run, fn params ->
        assert params.output.summary =~ "View bundle details"
        assert params.output.summary =~ "is not allowed to accept"
        assert params.output.title == "Bundle size threshold exceeded"
        {:ok, %{"id" => 42}}
      end)

      params =
        bundle.id
        |> check_run_params()
        |> put_in(["check_run", "output"], %{"title" => "Bundle size threshold exceeded", "summary" => report})

      # When
      result = GitHubController.handle(conn, params)

      # Then
      assert result.status == 200
    end

    test "replaces a previous refusal rather than stacking them on repeated presses", %{conn: conn} do
      # Given
      %{project: project} = bundle_size_check_run_setup()
      {:ok, project} = Projects.update_project(project, %{bundle_size_approval_policy: :selected})
      bundle = BundlesFixtures.bundle_fixture(project: project)
      conn = put_req_header(conn, "x-github-event", "check_run")

      already_refused =
        "The size report\n\n---\n\n@octocat is not allowed to accept bundle size increases for this project."

      expect(VCS, :get_github_app_installation_by_installation_id, fn _ -> {:ok, %{installation_id: "12345"}} end)

      expect(VCS, :update_check_run, fn params ->
        assert params.output.summary =~ "The size report"
        refusals = params.output.summary |> String.split("is not allowed to accept") |> length()
        assert refusals == 2
        {:ok, %{"id" => 42}}
      end)

      params =
        bundle.id
        |> check_run_params()
        |> put_in(["check_run", "output"], %{"summary" => already_refused})

      # When
      result = GitHubController.handle(conn, params)

      # Then
      assert result.status == 200
    end

    test "refuses an unstamped check run when a project on the repository restricts approvals", %{conn: conn} do
      # Given
      %{project: project} = bundle_size_check_run_setup(repository_full_handle: "org/repo")
      {:ok, _project} = Projects.update_project(project, %{bundle_size_approval_policy: :selected})
      conn = put_req_header(conn, "x-github-event", "check_run")

      expect(VCS, :get_github_app_installation_by_installation_id, fn _ -> {:ok, %{installation_id: "12345"}} end)

      expect(VCS, :update_check_run, fn params ->
        assert params.conclusion == "action_required"
        assert params.output.summary =~ "created before approvals were restricted"
        {:ok, %{"id" => 42}}
      end)

      params = nil |> check_run_params() |> update_in(["check_run"], &Map.delete(&1, "external_id"))

      # When
      result = GitHubController.handle(conn, params)

      # Then
      assert result.status == 200
    end

    test "still accepts an unstamped check run when no project on the repository restricts approvals", %{conn: conn} do
      # Given
      bundle_size_check_run_setup(repository_full_handle: "org/repo")
      conn = put_req_header(conn, "x-github-event", "check_run")

      expect(VCS, :get_github_app_installation_by_installation_id, fn _ -> {:ok, %{installation_id: "12345"}} end)

      expect(VCS, :update_check_run, fn params ->
        assert params.conclusion == "success"
        {:ok, %{"id" => 42}}
      end)

      params = nil |> check_run_params() |> update_in(["check_run"], &Map.delete(&1, "external_id"))

      # When
      result = GitHubController.handle(conn, params)

      # Then
      assert result.status == 200
    end

    test "leaves the check run failing when the sender is not an approver", %{conn: conn} do
      # Given
      %{project: project} = bundle_size_check_run_setup()
      {:ok, project} = Projects.update_project(project, %{bundle_size_approval_policy: :selected})
      bundle = BundlesFixtures.bundle_fixture(project: project)
      conn = put_req_header(conn, "x-github-event", "check_run")

      expect(VCS, :get_github_app_installation_by_installation_id, fn _ -> {:ok, %{installation_id: "12345"}} end)

      expect(VCS, :update_check_run, fn params ->
        assert params.conclusion == "action_required"
        assert params.output.title == "Bundle size increase not accepted"
        assert params.output.summary =~ "@octocat is not allowed to accept"
        assert hd(params.actions).identifier == "accept_bundle_size"
        {:ok, %{"id" => 42}}
      end)

      # When
      result = GitHubController.handle(conn, check_run_params(bundle.id))

      # Then
      assert result.status == 200
      assert is_nil(Bundles.get_bundle_size_approval(bundle.id))
    end

    test "accepts when the sender is on the allowlist", %{conn: conn} do
      # Given
      %{project: project} = bundle_size_check_run_setup()
      {:ok, project} = Projects.update_project(project, %{bundle_size_approval_policy: :selected})
      BundlesFixtures.bundle_size_approver_fixture(project: project, github_handle: "octocat", github_id: "999")
      bundle = BundlesFixtures.bundle_fixture(project: project)
      conn = put_req_header(conn, "x-github-event", "check_run")

      expect(VCS, :get_github_app_installation_by_installation_id, fn _ -> {:ok, %{installation_id: "12345"}} end)

      expect(VCS, :update_check_run, fn params ->
        assert params.conclusion == "success"
        {:ok, %{"id" => 42}}
      end)

      # When
      result = GitHubController.handle(conn, check_run_params(bundle.id))

      # Then
      assert result.status == 200
    end

    test "records nothing for a bundle whose project another installation's secret signed for", %{conn: conn} do
      # Given
      %{project: project} = bundle_size_check_run_setup()
      bundle = BundlesFixtures.bundle_fixture(project: project)
      other_tenant = AccountsFixtures.organization_fixture().account
      signer = ghes_bundle_installation_fixture(other_tenant)

      conn = conn |> put_req_header("x-github-event", "check_run") |> Plug.Conn.assign(:github_installation, signer)

      expect(VCS, :update_check_run, fn params ->
        assert params.installation.id == signer.id
        assert params.conclusion == "action_required"
        {:ok, %{"id" => 42}}
      end)

      # When
      result = GitHubController.handle(conn, check_run_params(bundle.id))

      # Then
      assert result.status == 200
      assert is_nil(Bundles.get_bundle_size_approval(bundle.id))
    end

    test "records an accept signed by the GHES installation the project is connected through", %{conn: conn} do
      # Given
      account = AccountsFixtures.organization_fixture().account
      signer = ghes_bundle_installation_fixture(account)

      project =
        ProjectsFixtures.project_fixture(
          account_id: account.id,
          vcs_connection: [repository_full_handle: "org/repo", provider: :github]
        )

      bundle = BundlesFixtures.bundle_fixture(project: project)
      conn = conn |> put_req_header("x-github-event", "check_run") |> Plug.Conn.assign(:github_installation, signer)

      # A github.com account whose numeric id happens to equal the GHES sender's.
      github_com_user = AccountsFixtures.user_fixture()
      AccountsFixtures.oauth2_identity_fixture(user: github_com_user, provider: :github, id_in_provider: "999")

      expect(VCS, :update_check_run, fn params ->
        assert params.conclusion == "success"
        {:ok, %{"id" => 42}}
      end)

      # When
      result = GitHubController.handle(conn, check_run_params(bundle.id))

      # Then
      assert result.status == 200
      approval = Bundles.get_bundle_size_approval(bundle.id)
      assert approval.approved_by_handle == "octocat"
      assert is_nil(approval.approved_by_user_id)
    end

    test "attributes a github.com accept to the Tuist user who signed in with that GitHub account", %{conn: conn} do
      # Given
      %{project: project} = bundle_size_check_run_setup()
      bundle = BundlesFixtures.bundle_fixture(project: project)
      user = AccountsFixtures.user_fixture()
      AccountsFixtures.oauth2_identity_fixture(user: user, provider: :github, id_in_provider: "999")
      conn = put_req_header(conn, "x-github-event", "check_run")

      expect(VCS, :get_github_app_installation_by_installation_id, fn _ -> {:ok, %{installation_id: "12345"}} end)
      expect(VCS, :update_check_run, fn _params -> {:ok, %{"id" => 42}} end)

      # When
      GitHubController.handle(conn, check_run_params(bundle.id))

      # Then
      assert Bundles.get_bundle_size_approval(bundle.id).approved_by_user_id == user.id
    end

    test "records nothing for a bundle whose project is connected to another repository", %{conn: conn} do
      # Given
      %{project: project} = bundle_size_check_run_setup(repository_full_handle: "org/other-repo")
      bundle = BundlesFixtures.bundle_fixture(project: project)
      conn = put_req_header(conn, "x-github-event", "check_run")

      expect(VCS, :get_github_app_installation_by_installation_id, fn _ -> {:ok, %{installation_id: "12345"}} end)

      expect(VCS, :update_check_run, fn params ->
        assert params.conclusion == "action_required"
        assert params.output.summary =~ "not the one this project is connected to"
        assert hd(params.actions).identifier == "accept_bundle_size"
        {:ok, %{"id" => 42}}
      end)

      # When
      result = GitHubController.handle(conn, check_run_params(bundle.id))

      # Then
      assert result.status == 200
      assert is_nil(Bundles.get_bundle_size_approval(bundle.id))
    end

    test "matches the repository regardless of letter case", %{conn: conn} do
      # Given
      %{project: project} = bundle_size_check_run_setup(repository_full_handle: "Org/Repo")
      bundle = BundlesFixtures.bundle_fixture(project: project)
      conn = put_req_header(conn, "x-github-event", "check_run")

      expect(VCS, :get_github_app_installation_by_installation_id, fn _ -> {:ok, %{installation_id: "12345"}} end)

      expect(VCS, :update_check_run, fn params ->
        assert params.conclusion == "success"
        {:ok, %{"id" => 42}}
      end)

      # When
      GitHubController.handle(conn, check_run_params(bundle.id))

      # Then
      assert Bundles.get_bundle_size_approval(bundle.id).approved_by_handle == "octocat"
    end

    test "a GHES approver on a selected-approvers project is matched by that server's user id", %{conn: conn} do
      # Given
      account = AccountsFixtures.organization_fixture().account
      signer = ghes_bundle_installation_fixture(account)

      project =
        ProjectsFixtures.project_fixture(
          account_id: account.id,
          vcs_connection: [repository_full_handle: "org/repo", provider: :github]
        )

      {:ok, project} = Projects.update_project(project, %{bundle_size_approval_policy: :selected})
      BundlesFixtures.bundle_size_approver_fixture(project: project, github_handle: "octocat", github_id: "999")
      bundle = BundlesFixtures.bundle_fixture(project: project)
      conn = conn |> put_req_header("x-github-event", "check_run") |> Plug.Conn.assign(:github_installation, signer)

      expect(VCS, :update_check_run, fn params ->
        assert params.conclusion == "success"
        {:ok, %{"id" => 42}}
      end)

      # When
      GitHubController.handle(conn, check_run_params(bundle.id))

      # Then
      approval = Bundles.get_bundle_size_approval(bundle.id)
      assert approval.approved_by_handle == "octocat"
      assert is_nil(approval.approved_by_user_id)
    end

    test "does not accept when a stamped check run cannot be matched to its bundle", %{conn: conn} do
      # A bundle read that comes back empty is not evidence that nobody needs
      # to be checked, so this must not take the accept path.
      %{project: project} = bundle_size_check_run_setup()
      {:ok, _project} = Projects.update_project(project, %{bundle_size_approval_policy: :selected})
      conn = put_req_header(conn, "x-github-event", "check_run")

      expect(VCS, :get_github_app_installation_by_installation_id, fn _ -> {:ok, %{installation_id: "12345"}} end)

      expect(VCS, :update_check_run, fn params ->
        assert params.conclusion == "action_required"
        assert params.output.summary =~ "could not be matched to its bundle"
        assert hd(params.actions).identifier == "accept_bundle_size"
        {:ok, %{"id" => 42}}
      end)

      # When
      result = GitHubController.handle(conn, check_run_params(UUIDv7.generate()))

      # Then
      assert result.status == 200
    end

    test "ignores check_run events for unknown installations", %{conn: conn} do
      conn = put_req_header(conn, "x-github-event", "check_run")

      expect(VCS, :get_github_app_installation_by_installation_id, fn _installation_id ->
        {:error, :not_found}
      end)

      reject(VCS, :update_check_run, 1)

      result =
        GitHubController.handle(conn, %{
          "action" => "requested_action",
          "check_run" => %{"id" => 42, "name" => "tuist/bundle-size"},
          "requested_action" => %{"identifier" => "accept_bundle_size"},
          "installation" => %{"id" => 99_999},
          "repository" => %{"full_name" => "org/repo"}
        })

      assert result.status == 200
    end

    test "ignores check_run events for other check names", %{conn: conn} do
      conn = put_req_header(conn, "x-github-event", "check_run")

      reject(VCS, :update_check_run, 1)

      result =
        GitHubController.handle(conn, %{
          "action" => "requested_action",
          "check_run" => %{"id" => 42, "name" => "other-check"},
          "requested_action" => %{"identifier" => "accept_bundle_size"},
          "installation" => %{"id" => 12_345},
          "repository" => %{"full_name" => "org/repo"}
        })

      assert result.status == 200
    end

    test "ignores check_run events for other actions", %{conn: conn} do
      conn = put_req_header(conn, "x-github-event", "check_run")

      reject(VCS, :update_check_run, 1)

      result =
        GitHubController.handle(conn, %{
          "action" => "completed",
          "check_run" => %{"id" => 42, "name" => "tuist/bundle-size"}
        })

      assert result.status == 200
    end
  end

  describe "resolve_webhook_secret/1" do
    # Helper: produce the X-Hub-Signature-256 header value GitHub
    # would send for `body` signed with `secret`. The resolver picks
    # the row whose secret reproduces this signature, so any test that
    # wants a per-installation row to win has to compute one.
    defp sign(body, secret) do
      "sha256=" <>
        (:hmac
         |> :crypto.mac(:sha256, secret, body)
         |> Base.encode16(case: :lower))
    end

    defp put_signed_body(conn, raw_body, secret) do
      conn
      |> put_req_header("x-hub-signature-256", sign(raw_body, secret))
      |> Plug.Conn.assign(:raw_body, raw_body)
      |> Map.put(:body_params, JSON.decode!(raw_body))
    end

    test "returns the per-installation secret of the row whose webhook_secret HMACs the body",
         %{conn: conn} do
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      secret = "row-webhook-secret"

      installation =
        VCSFixtures.github_app_installation_fixture(
          account_id: account.id,
          installation_id: "inst-1",
          client_url: "https://github.example.com",
          app_id: "555",
          app_slug: "tuist-on-ghes",
          client_id: "Iv1.x",
          client_secret: "csec",
          private_key: "-----BEGIN RSA PRIVATE KEY-----\nfake\n-----END RSA PRIVATE KEY-----",
          webhook_secret: secret
        )

      raw_body = ~s({"installation":{"id":"#{installation.installation_id}"}})
      conn = put_signed_body(conn, raw_body, secret)

      assert {:ok, ^secret, conn} = GitHubController.resolve_webhook_secret(conn)
      assert conn.assigns[:github_installation].id == installation.id
    end

    test "matches by app_id when installation_id on the row is still nil (manifest-flow bootstrap race)",
         %{conn: conn} do
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      secret = "row-webhook-secret"

      VCSFixtures.github_app_installation_fixture(
        account_id: account.id,
        installation_id: nil,
        client_url: "https://github.example.com",
        app_id: "555",
        app_slug: "tuist-on-ghes",
        client_id: "Iv1.x",
        client_secret: "csec",
        private_key: "-----BEGIN RSA PRIVATE KEY-----\nfake\n-----END RSA PRIVATE KEY-----",
        webhook_secret: secret
      )

      raw_body = ~s({"installation":{"id":999,"app_id":555}})
      conn = put_signed_body(conn, raw_body, secret)

      assert {:ok, ^secret, _conn} = GitHubController.resolve_webhook_secret(conn)
    end

    test "matches by the X-GitHub-Hook-Installation-Target-ID header",
         %{conn: conn} do
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      secret = "header-webhook-secret"

      VCSFixtures.github_app_installation_fixture(
        account_id: account.id,
        installation_id: nil,
        client_url: "https://github.example.com",
        app_id: "777",
        app_slug: "tuist-on-ghes",
        client_id: "Iv1.x",
        client_secret: "csec",
        private_key: "-----BEGIN RSA PRIVATE KEY-----\nfake\n-----END RSA PRIVATE KEY-----",
        webhook_secret: secret
      )

      raw_body = ~s({"installation":{"id":999}})

      conn =
        conn
        |> put_req_header("x-github-hook-installation-target-id", "777")
        |> put_signed_body(raw_body, secret)

      assert {:ok, ^secret, _conn} = GitHubController.resolve_webhook_secret(conn)
    end

    test "picks the row whose webhook_secret HMACs the body when two rows share (installation_id, app_id) across hosts (P1 disambiguation)",
         %{conn: conn} do
      # Schema permits this: composite unique index is per host. Two
      # GHES instances can independently assign overlapping numeric IDs
      # to their Apps. Without HMAC-driven row resolution, the lookup
      # picks an arbitrary one (or crashes on multi-result). With it,
      # only the row whose webhook_secret matches GitHub's signature
      # is selected.
      account_a = AccountsFixtures.user_fixture(preload: [:account]).account
      account_b = AccountsFixtures.user_fixture(preload: [:account]).account
      secret_a = "secret-from-ghes-a"
      secret_b = "secret-from-ghes-b"

      _row_a =
        VCSFixtures.github_app_installation_fixture(
          account_id: account_a.id,
          installation_id: "1",
          client_url: "https://ghes-a.example.com",
          app_id: "42",
          app_slug: "tuist",
          client_id: "Iv1.a",
          client_secret: "csec-a",
          private_key: "-----BEGIN RSA PRIVATE KEY-----\nfake-a\n-----END RSA PRIVATE KEY-----",
          webhook_secret: secret_a
        )

      row_b =
        VCSFixtures.github_app_installation_fixture(
          account_id: account_b.id,
          installation_id: "1",
          client_url: "https://ghes-b.example.com",
          app_id: "42",
          app_slug: "tuist",
          client_id: "Iv1.b",
          client_secret: "csec-b",
          private_key: "-----BEGIN RSA PRIVATE KEY-----\nfake-b\n-----END RSA PRIVATE KEY-----",
          webhook_secret: secret_b
        )

      raw_body = ~s({"installation":{"id":"1","app_id":"42"}})
      conn = put_signed_body(conn, raw_body, secret_b)

      assert {:ok, ^secret_b, conn} = GitHubController.resolve_webhook_secret(conn)
      assert conn.assigns[:github_installation].id == row_b.id
    end

    test "accepts the secret a rotation replaced until its overlap ends", %{conn: conn} do
      stub(Tuist.Environment, :github_app_webhook_secret, fn -> "env-secret" end)

      installation =
        VCSFixtures.github_app_installation_fixture(
          client_url: "https://github.example.com",
          app_id: "888",
          client_id: "Iv1.x",
          private_key: "pem",
          webhook_secret: "new-secret"
        )

      raw_body = ~s({"installation":{"id":"#{installation.installation_id}"}})

      installation
      |> GitHubAppInstallation.credentials_changeset(%{
        previous_webhook_secret: "old-secret",
        previous_webhook_secret_expires_at: DateTime.add(DateTime.utc_now(), 30, :minute)
      })
      |> Repo.update!()

      signed = put_signed_body(conn, raw_body, "old-secret")
      assert {:ok, "old-secret", signed} = GitHubController.resolve_webhook_secret(signed)
      assert signed.assigns[:github_installation].id == installation.id

      expired =
        VCSFixtures.github_app_installation_fixture(
          client_url: "https://github.example.com",
          app_id: "890",
          client_id: "Iv1.x",
          private_key: "pem",
          webhook_secret: "new-secret"
        )

      expired
      |> GitHubAppInstallation.credentials_changeset(%{
        previous_webhook_secret: "old-secret",
        previous_webhook_secret_expires_at: DateTime.add(DateTime.utc_now(), -1, :minute)
      })
      |> Repo.update!()

      expired_body = ~s({"installation":{"id":"#{expired.installation_id}"}})

      assert GitHubController.resolve_webhook_secret(put_signed_body(recycle(conn), expired_body, "old-secret")) ==
               "env-secret"
    end

    test "verifies a delivery signed with a secret rotated after the lookup was cached", %{conn: conn} do
      installation =
        VCSFixtures.github_app_installation_fixture(
          client_url: "https://github.example.com",
          app_id: "889",
          client_id: "Iv1.x",
          private_key: "pem",
          webhook_secret: "before-rotation"
        )

      raw_body = ~s({"installation":{"id":"#{installation.installation_id}"}})

      assert {:ok, "before-rotation", _} =
               GitHubController.resolve_webhook_secret(put_signed_body(conn, raw_body, "before-rotation"))

      # Another replica rotates the secret; this one still has the old row cached.
      installation
      |> GitHubAppInstallation.credentials_changeset(%{webhook_secret: "after-rotation"})
      |> Repo.update!()

      assert {:ok, "after-rotation", _} =
               GitHubController.resolve_webhook_secret(put_signed_body(recycle(conn), raw_body, "after-rotation"))
    end

    test "falls back to the env-var secret when no row matches", %{conn: conn} do
      stub(Tuist.Environment, :github_app_webhook_secret, fn -> "env-secret" end)

      conn = %{conn | body_params: %{"installation" => %{"id" => 4242}}}

      assert GitHubController.resolve_webhook_secret(conn) == "env-secret"
    end

    test "rejects a revoked secret despite a warm lookup cache", %{conn: conn} do
      stub(Tuist.Environment, :github_app_webhook_secret, fn -> "global" end)

      installation =
        VCSFixtures.github_app_installation_fixture(
          client_url: "https://github.example.com",
          app_id: "891",
          private_key: "pem",
          webhook_secret: "revoked"
        )

      raw_body = ~s({"installation":{"id":"#{installation.installation_id}"}})
      assert {:ok, "revoked", _} = GitHubController.resolve_webhook_secret(put_signed_body(conn, raw_body, "revoked"))

      installation
      |> GitHubAppInstallation.credentials_changeset(%{webhook_secret: "replacement"})
      |> Repo.update!()

      assert GitHubController.resolve_webhook_secret(put_signed_body(recycle(conn), raw_body, "revoked")) == "global"

      assert post_signed_webhook(recycle(conn), "ping", JSON.decode!(raw_body), "revoked").status == 403

      assert {:ok, "replacement", _} =
               GitHubController.resolve_webhook_secret(put_signed_body(recycle(conn), raw_body, "replacement"))
    end

    test "accepts the staged global secret only before its shared deadline", %{conn: conn} do
      stub(Tuist.Environment, :github_app_webhook_secret, fn -> "primary" end)

      stub(Tuist.Environment, :github_app_webhook_rotation, fn ->
        {"staged", DateTime.to_iso8601(DateTime.add(DateTime.utc_now(), 60, :second))}
      end)

      raw_body = ~s({"installation":{"id":424242}})
      assert GitHubController.resolve_webhook_secret(put_signed_body(conn, raw_body, "staged")) == "staged"
      stub(Tuist.Environment, :github_app_webhook_rotation, fn -> {"staged", "2000-01-01T00:00:00Z"} end)
      assert GitHubController.resolve_webhook_secret(put_signed_body(recycle(conn), raw_body, "staged")) == "primary"
      assert post_signed_webhook(recycle(conn), "ping", JSON.decode!(raw_body), "staged").status == 403
    end

    test "falls back to the env-var secret for github.com installations whose row carries no per-installation secret",
         %{conn: conn} do
      # Regression: github.com installations land in the DB via the setup
      # callback with `installation_id` populated but no per-installation
      # `webhook_secret` (those columns belong to the manifest flow).
      # Step 1 of resolve_webhook_secret/1 finds the row but its secret is
      # nil; we must fall through to the env var rather than authenticate
      # the webhook with `nil` (which would either crash HMAC or, worse,
      # let unsigned traffic through).
      stub(Tuist.Environment, :github_app_webhook_secret, fn -> "github-com-env-secret" end)

      account = AccountsFixtures.user_fixture(preload: [:account]).account

      VCSFixtures.github_app_installation_fixture(
        account_id: account.id,
        installation_id: "gh-com-12345",
        client_url: "https://github.com"
      )

      conn = %{conn | body_params: %{"installation" => %{"id" => "gh-com-12345"}}}

      assert GitHubController.resolve_webhook_secret(conn) == "github-com-env-secret"
    end
  end

  describe "handle/2 workflow_job" do
    test "200s immediately and enqueues a DispatchWorker job with the payload + GUID", %{conn: conn} do
      installation_id = System.unique_integer([:positive])
      delivery_guid = "deadbeef-0000-1111-2222-333344445555"

      conn =
        conn
        |> put_req_header("x-github-event", "workflow_job")
        |> put_req_header("x-github-delivery", delivery_guid)

      params = %{
        "action" => "queued",
        "installation" => %{"id" => installation_id},
        "workflow_job" => %{"id" => 76_773_615_870, "labels" => ["tuist-macos"]},
        "repository" => %{"full_name" => "tuist/tuist"}
      }

      result = GitHubController.handle(conn, params)

      assert result.status == 200

      assert_enqueued(
        worker: DispatchWorker,
        args: %{"installation_id" => installation_id},
        meta: %{"payload" => params, "delivery_guid" => delivery_guid}
      )

      assert [%Oban.Job{args: args}] = all_enqueued(worker: DispatchWorker)
      assert args == %{"installation_id" => installation_id}
    end

    test "enqueues for action=waiting", %{conn: conn} do
      installation_id = System.unique_integer([:positive])
      delivery_guid = "deadbeef-waiting"

      conn =
        conn
        |> put_req_header("x-github-event", "workflow_job")
        |> put_req_header("x-github-delivery", delivery_guid)

      params = %{
        "action" => "waiting",
        "installation" => %{"id" => installation_id},
        "workflow_job" => %{"id" => 76_773_615_871, "labels" => ["tuist-macos"]},
        "repository" => %{"full_name" => "tuist/tuist"}
      }

      result = GitHubController.handle(conn, params)

      assert result.status == 200

      assert_enqueued(
        worker: DispatchWorker,
        args: %{"installation_id" => installation_id},
        meta: %{"payload" => params, "delivery_guid" => delivery_guid}
      )
    end

    test "200s without enqueueing when the payload has no installation.id", %{conn: conn} do
      conn =
        conn
        |> put_req_header("x-github-event", "workflow_job")
        |> put_req_header("x-github-delivery", "deadbeef-no-installation")

      params = %{
        "action" => "queued",
        "workflow_job" => %{"id" => 1, "labels" => ["tuist-macos"]},
        "repository" => %{"full_name" => "tuist/tuist"}
      }

      result = GitHubController.handle(conn, params)

      assert result.status == 200
      refute_enqueued(worker: DispatchWorker)
    end

    test "200s without enqueueing when workflow_job is null", %{conn: conn} do
      conn =
        conn
        |> put_req_header("x-github-event", "workflow_job")
        |> put_req_header("x-github-delivery", "deadbeef-null-workflow-job")

      params = %{
        "action" => "queued",
        "installation" => %{"id" => System.unique_integer([:positive])},
        "workflow_job" => nil,
        "repository" => %{"full_name" => "tuist/tuist"}
      }

      result = GitHubController.handle(conn, params)

      assert result.status == 200
      refute_enqueued(worker: DispatchWorker)
    end

    test "enqueues for action=in_progress so the worker can record the runner→job binding",
         %{conn: conn} do
      installation_id = System.unique_integer([:positive])
      delivery_guid = "deadbeef-in-progress"

      conn =
        conn
        |> put_req_header("x-github-event", "workflow_job")
        |> put_req_header("x-github-delivery", delivery_guid)

      params = %{
        "action" => "in_progress",
        "installation" => %{"id" => installation_id},
        "workflow_job" => %{"id" => 1, "labels" => ["tuist-macos"], "runner_name" => "runner-x"},
        "repository" => %{"full_name" => "tuist/tuist"}
      }

      result = GitHubController.handle(conn, params)

      assert result.status == 200

      assert_enqueued(
        worker: DispatchWorker,
        args: %{"installation_id" => installation_id},
        meta: %{"payload" => params, "delivery_guid" => delivery_guid}
      )
    end

    test "200s without enqueueing for action=in_progress on a non-Tuist runner label", %{conn: conn} do
      # VCS-only customers get an in_progress for every job that runs on a
      # GitHub-hosted runner. Those can never match one of our claims, and
      # admitting them would restore the per-event Oban insert this
      # short-circuit exists to avoid.
      conn =
        conn
        |> put_req_header("x-github-event", "workflow_job")
        |> put_req_header("x-github-delivery", "deadbeef-in-progress-foreign")

      params = %{
        "action" => "in_progress",
        "installation" => %{"id" => System.unique_integer([:positive])},
        "workflow_job" => %{"id" => 1, "labels" => ["ubuntu-latest"], "runner_name" => "GitHub Actions 2"},
        "repository" => %{"full_name" => "tuist/tuist"}
      }

      result = GitHubController.handle(conn, params)

      assert result.status == 200
      refute_enqueued(worker: DispatchWorker)
    end

    test "200s without enqueueing for unknown actions", %{conn: conn} do
      conn =
        conn
        |> put_req_header("x-github-event", "workflow_job")
        |> put_req_header("x-github-delivery", "deadbeef-unknown-action")

      params = %{
        "action" => "requested",
        "installation" => %{"id" => System.unique_integer([:positive])},
        "workflow_job" => %{"id" => 1, "labels" => ["tuist-macos"]},
        "repository" => %{"full_name" => "tuist/tuist"}
      }

      result = GitHubController.handle(conn, params)

      assert result.status == 200
      refute_enqueued(worker: DispatchWorker)
    end

    test "enqueues for action=completed", %{conn: conn} do
      installation_id = System.unique_integer([:positive])
      delivery_guid = "deadbeef-completed"

      conn =
        conn
        |> put_req_header("x-github-event", "workflow_job")
        |> put_req_header("x-github-delivery", delivery_guid)

      params = %{
        "action" => "completed",
        "installation" => %{"id" => installation_id},
        "workflow_job" => %{"id" => 2, "labels" => ["tuist-macos"]},
        "repository" => %{"full_name" => "tuist/tuist"}
      }

      result = GitHubController.handle(conn, params)

      assert result.status == 200

      assert_enqueued(
        worker: DispatchWorker,
        args: %{"installation_id" => installation_id},
        meta: %{"payload" => params, "delivery_guid" => delivery_guid}
      )
    end
  end

  describe "handle/2 workflow_run" do
    defp workflow_run_params(action) do
      %{
        "action" => action,
        "installation" => %{"id" => 42},
        "workflow_run" => %{
          "id" => 30_433_642,
          "run_attempt" => 1,
          "event" => "push",
          "head_branch" => "main",
          "head_commit" => %{"message" => "Fix the thing"},
          "head_repository" => %{"id" => 123},
          "repository" => %{"id" => 123},
          "pull_requests" => []
        },
        "repository" => %{"id" => 123, "full_name" => "org/repo", "default_branch" => "main"}
      }
    end

    test "enqueues the requested run's scope inputs", %{conn: conn} do
      conn =
        conn
        |> put_req_header("x-github-event", "workflow_run")
        |> put_req_header("x-github-delivery", "run-delivery")
        |> GitHubController.handle(workflow_run_params("requested"))

      assert conn.status == 200

      assert_enqueued(
        worker: RecordWorkflowRunWorker,
        args: %{
          "installation_id" => 42,
          "run" => %{
            "id" => 30_433_642,
            "run_attempt" => 1,
            "event" => "push",
            "head_branch" => "main",
            "head_repository" => %{"id" => 123},
            "pull_requests" => [],
            "repository" => %{"id" => 123, "full_name" => "org/repo", "default_branch" => "main"}
          }
        },
        meta: %{"delivery_guid" => "run-delivery"}
      )

      assert [%Oban.Job{args: args}] = all_enqueued(worker: RecordWorkflowRunWorker)
      refute Map.has_key?(args, "delivery_guid")
    end

    test "200s without enqueueing other actions", %{conn: conn} do
      conn =
        conn
        |> put_req_header("x-github-event", "workflow_run")
        |> GitHubController.handle(workflow_run_params("completed"))

      assert conn.status == 200
      refute_enqueued(worker: RecordWorkflowRunWorker)
    end
  end

  describe "POST /webhooks/github tenant binding" do
    # These cases go through the endpoint, so the real `WebhookPlug` HMAC
    # check and `resolve_webhook_secret/1` pick the installation row, and
    # then run the enqueued `DispatchWorker` so the runner job lands (or
    # not) against a real account.
    setup do
      cache = :"github_webhook_dispatch_#{System.unique_integer([:positive])}"
      start_supervised!({Cachex, name: cache})
      stub(Tuist.Runners.Dispatch, :cache_name, fn -> cache end)
      stub(Tuist.Runners.Catalog, :default_xcode_version, fn -> nil end)

      stub(Tuist.Kubernetes.Client, :list_runner_pools, fn _ns ->
        {:ok, [%{"metadata" => %{"name" => "macos-pool"}, "spec" => %{"dispatchLabel" => "tuist-macos"}}]}
      end)

      stub(Tuist.Environment, :github_app_webhook_secret, fn -> "github-com-env-secret" end)
      stub(Tuist.Environment, :github_app_id, fn -> "1" end)

      attacker = AccountsFixtures.organization_fixture().account
      victim = AccountsFixtures.organization_fixture().account
      victim_installation_id = System.unique_integer([:positive])

      VCSFixtures.github_app_installation_fixture(
        account_id: victim.id,
        installation_id: to_string(victim_installation_id),
        client_url: "https://github.com"
      )

      %{attacker: attacker, victim: victim, victim_installation_id: victim_installation_id}
    end

    defp ghes_installation_fixture(account, installation_id, webhook_secret \\ "s") do
      app_id = System.unique_integer([:positive])

      VCSFixtures.github_app_installation_fixture(
        account_id: account.id,
        installation_id: installation_id,
        client_url: "https://ghes-#{app_id}.example.com",
        app_id: to_string(app_id),
        app_slug: "tuist",
        client_id: "Iv1.x",
        client_secret: "csec",
        private_key: "-----BEGIN RSA PRIVATE KEY-----\nfake\n-----END RSA PRIVATE KEY-----",
        webhook_secret: webhook_secret
      )
    end

    defp post_signed_webhook(conn, event, body, secret) do
      raw_body = JSON.encode!(body)

      conn
      |> put_req_header("content-type", "application/json")
      |> put_req_header("x-github-event", event)
      |> put_req_header("x-github-delivery", "delivery-#{System.unique_integer([:positive])}")
      |> put_req_header("x-hub-signature-256", sign(raw_body, secret))
      |> post("/webhooks/github", raw_body)
    end

    # `WebhookPlug` answers a failed HMAC check with 401/403; anything else
    # means the signature verified and the controller handled the event.
    defp assert_signature_accepted(conn) do
      assert conn.state == :sent
      refute conn.status in [401, 403]
    end

    defp queued_workflow_job(installation, owner) do
      %{
        "action" => "queued",
        "installation" => installation,
        "workflow_job" => %{
          "id" => System.unique_integer([:positive]),
          "labels" => ["tuist-macos"],
          "run_id" => 1,
          "run_attempt" => 1,
          "name" => "Build",
          "head_branch" => "main",
          "head_sha" => "abc"
        },
        "repository" => %{"full_name" => "#{owner}/repo"}
      }
    end

    defp run_dispatch_jobs do
      for job <- all_enqueued(worker: DispatchWorker), do: perform_job(DispatchWorker, job.args, meta: job.meta)
      :ok = perform_job(Tuist.Runners.Workers.FlushJobTransitionEventsWorker, %{})
    end

    defp queued_count(account), do: Map.get(Jobs.status_counts(account.id), "queued", 0)

    test "a GHES tenant cannot queue runner jobs for another tenant's installation id",
         %{conn: conn, attacker: attacker, victim: victim, victim_installation_id: victim_installation_id} do
      attacker_installation = ghes_installation_fixture(attacker, "1001")

      body =
        queued_workflow_job(
          %{"id" => victim_installation_id, "app_id" => String.to_integer(attacker_installation.app_id)},
          "attacker"
        )

      conn |> post_signed_webhook("workflow_job", body, "s") |> assert_signature_accepted()
      run_dispatch_jobs()

      # The delivery speaks only for the account whose secret signed it.
      assert queued_count(victim) == 0
      assert queued_count(attacker) == 1
    end

    test "a GHES tenant cannot queue runner jobs for another tenant through the repository owner handle",
         %{conn: conn, attacker: attacker, victim: victim} do
      attacker_installation = ghes_installation_fixture(attacker, "1002")

      # An installation id no row carries, so the old account resolution
      # fell through to `owner == account.name`.
      body =
        queued_workflow_job(
          %{"id" => System.unique_integer([:positive]), "app_id" => String.to_integer(attacker_installation.app_id)},
          victim.name
        )

      conn |> post_signed_webhook("workflow_job", body, "s") |> assert_signature_accepted()
      run_dispatch_jobs()

      assert queued_count(victim) == 0
      assert queued_count(attacker) == 1
    end

    test "a GHES tenant cannot complete another tenant's queued job by its workflow_job id",
         %{conn: conn, attacker: attacker, victim: victim, victim_installation_id: victim_installation_id} do
      attacker_installation = ghes_installation_fixture(attacker, "1004")
      genuine_job = queued_workflow_job(%{"id" => victim_installation_id, "app_id" => 1}, "victim-org-login")

      conn
      |> post_signed_webhook("workflow_job", genuine_job, "github-com-env-secret")
      |> assert_signature_accepted()

      run_dispatch_jobs()
      assert queued_count(victim) == 1

      forged_completion =
        genuine_job
        |> Map.put("action", "completed")
        |> Map.put("installation", %{"id" => 1004, "app_id" => String.to_integer(attacker_installation.app_id)})
        |> put_in(["workflow_job", "conclusion"], "failure")

      build_conn() |> post_signed_webhook("workflow_job", forged_completion, "s") |> assert_signature_accepted()
      run_dispatch_jobs()

      assert Jobs.status_counts(victim.id) == %{"queued" => 1}
    end

    test "a GHES tenant completes its own job",
         %{conn: conn, attacker: tenant} do
      installation = ghes_installation_fixture(tenant, "1005")
      job = queued_workflow_job(%{"id" => 1005, "app_id" => String.to_integer(installation.app_id)}, "ghes-org")

      conn |> post_signed_webhook("workflow_job", job, "s") |> assert_signature_accepted()
      run_dispatch_jobs()

      completion =
        job
        |> Map.put("action", "completed")
        |> put_in(["workflow_job", "conclusion"], "success")

      build_conn() |> post_signed_webhook("workflow_job", completion, "s") |> assert_signature_accepted()
      run_dispatch_jobs()

      assert Jobs.status_counts(tenant.id) == %{"completed" => 1}
    end

    test "a GHES tenant cannot move another tenant's queued job onto its own runner with in_progress",
         %{conn: conn, attacker: attacker, victim: victim, victim_installation_id: victim_installation_id} do
      attacker_installation = ghes_installation_fixture(attacker, "1006")
      genuine_job = queued_workflow_job(%{"id" => victim_installation_id, "app_id" => 1}, "victim-org-login")

      conn
      |> post_signed_webhook("workflow_job", genuine_job, "github-com-env-secret")
      |> assert_signature_accepted()

      run_dispatch_jobs()
      assert Jobs.status_counts(victim.id) == %{"queued" => 1}

      # The attacker's own runner holds a live claim on one of its jobs.
      attacker_job_id = System.unique_integer([:positive])

      :ok =
        WorkflowJobs.upsert_queued(%{
          workflow_job_id: attacker_job_id,
          account_id: attacker.id,
          fleet_name: "macos-pool",
          platform: "macos",
          vcpus: 6,
          memory_gb: 14,
          repository: "ghes-org/repo"
        })

      {:ok, claim} =
        Claims.attempt(attacker_job_id, attacker.id, "macos-pool", "pod-att", %{
          platform: :macos,
          vcpus: 6,
          memory_gb: 14
        })

      :ok = Claims.mark_running(attacker_job_id, "runner-att", claim.claimed_at)

      forged_in_progress = %{
        "action" => "in_progress",
        "installation" => %{"id" => 1006, "app_id" => String.to_integer(attacker_installation.app_id)},
        "workflow_job" => %{
          "id" => genuine_job["workflow_job"]["id"],
          "labels" => ["tuist-macos"],
          "runner_name" => "runner-att"
        },
        "repository" => %{"full_name" => "ghes-org/repo"}
      }

      build_conn() |> post_signed_webhook("workflow_job", forged_in_progress, "s") |> assert_signature_accepted()
      run_dispatch_jobs()

      assert Jobs.status_counts(victim.id) == %{"queued" => 1}
    end

    test "a GHES tenant that queues a github.com job's id first does not receive its completion",
         %{conn: conn, attacker: attacker, victim: victim, victim_installation_id: victim_installation_id} do
      attacker_installation = ghes_installation_fixture(attacker, "1007")
      genuine_job = queued_workflow_job(%{"id" => victim_installation_id, "app_id" => 1}, "victim-org-login")
      workflow_job_id = genuine_job["workflow_job"]["id"]

      squat =
        Map.put(genuine_job, "installation", %{"id" => 1007, "app_id" => String.to_integer(attacker_installation.app_id)})

      conn |> post_signed_webhook("workflow_job", squat, "s") |> assert_signature_accepted()
      run_dispatch_jobs()

      genuine_completion =
        genuine_job
        |> Map.put("action", "completed")
        |> put_in(["workflow_job", "conclusion"], "success")
        |> put_in(["workflow_job", "steps"], [
          %{
            "number" => 1,
            "name" => "victim-private-step",
            "status" => "completed",
            "conclusion" => "success",
            "started_at" => "2026-11-05T10:00:00Z",
            "completed_at" => "2026-11-05T10:01:00Z"
          }
        ])

      build_conn()
      |> post_signed_webhook("workflow_job", genuine_completion, "github-com-env-secret")
      |> assert_signature_accepted()

      run_dispatch_jobs()

      assert Jobs.status_counts(attacker.id) == %{"queued" => 1}
      assert Tuist.Runners.JobSteps.list_for_job(workflow_job_id) == []
      assert Jobs.status_counts(victim.id) == %{}
    end

    test "a GHES tenant's job queues while its row has no installation id yet (bootstrap window)",
         %{conn: conn, attacker: tenant} do
      pending_row = ghes_installation_fixture(tenant, nil)

      body =
        queued_workflow_job(
          %{"id" => System.unique_integer([:positive]), "app_id" => String.to_integer(pending_row.app_id)},
          "ghes-org"
        )

      conn |> post_signed_webhook("workflow_job", body, "s") |> assert_signature_accepted()
      run_dispatch_jobs()

      assert queued_count(tenant) == 1
    end

    test "a GHES tenant's installation.created cannot break dispatch for the github.com installation it names",
         %{conn: conn, attacker: attacker, victim: victim, victim_installation_id: victim_installation_id} do
      pending_row = ghes_installation_fixture(attacker, nil)

      installation_created = %{
        "action" => "created",
        "installation" => %{
          "id" => victim_installation_id,
          "app_id" => String.to_integer(pending_row.app_id),
          "html_url" => "https://ghes.example.com/installations/#{victim_installation_id}"
        }
      }

      conn |> post_signed_webhook("installation", installation_created, "s") |> assert_signature_accepted()

      genuine_github_com_job =
        queued_workflow_job(%{"id" => victim_installation_id, "app_id" => 1}, "victim-org-login")

      build_conn()
      |> post_signed_webhook("workflow_job", genuine_github_com_job, "github-com-env-secret")
      |> assert_signature_accepted()

      run_dispatch_jobs()

      assert queued_count(victim) == 1
      assert queued_count(attacker) == 0
    end

    test "a GHES tenant's own signed workflow_job still queues against its account",
         %{conn: conn, attacker: tenant} do
      installation = ghes_installation_fixture(tenant, "1003")

      body = queued_workflow_job(%{"id" => 1003, "app_id" => String.to_integer(installation.app_id)}, "ghes-org")

      conn |> post_signed_webhook("workflow_job", body, "s") |> assert_signature_accepted()
      run_dispatch_jobs()

      assert queued_count(tenant) == 1
    end

    defp reviewable_snapshot_build(account, repository_full_handle) do
      project =
        ProjectsFixtures.project_fixture(
          account_id: account.id,
          vcs_connection: [repository_full_handle: repository_full_handle, provider: :github]
        )

      Repo.insert!(%Build{
        project_id: project.id,
        set_name: "phone",
        git_commit_sha: "abc123",
        git_branch: "feature",
        state: "processed",
        changed_count: 1
      })
    end

    defp snapshot_press(installation, build, repository_full_handle) do
      %{
        "action" => "requested_action",
        "installation" => installation,
        "check_run" => %{"id" => 77, "name" => "tuist/snapshots (phone)", "external_id" => build.id},
        "requested_action" => %{"identifier" => "approve_snapshots"},
        "repository" => %{"full_name" => repository_full_handle},
        "sender" => %{"id" => 1, "login" => "trusted-reviewer"}
      }
    end

    defp approved_by(build), do: Repo.get!(Build, build.id).approved_by_github_handle

    test "a GHES tenant cannot approve another tenant's snapshot build",
         %{conn: conn, attacker: attacker, victim: victim, victim_installation_id: victim_installation_id} do
      attacker_installation = ghes_installation_fixture(attacker, "1008")
      attacker_press = %{"id" => 1008, "app_id" => String.to_integer(attacker_installation.app_id)}

      # A github.com-connected victim, whose check run lives on github.com.
      github_com_build = reviewable_snapshot_build(victim, "victim/repo")

      conn
      |> post_signed_webhook("check_run", snapshot_press(attacker_press, github_com_build, "victim/repo"), "s")
      |> assert_signature_accepted()

      # A victim on another GHES host, with its own App and secret.
      ghes_victim = AccountsFixtures.organization_fixture().account
      ghes_installation_fixture(ghes_victim, "1009", "victim-secret")
      ghes_build = reviewable_snapshot_build(ghes_victim, "victim/ghes-repo")

      build_conn()
      |> post_signed_webhook("check_run", snapshot_press(attacker_press, ghes_build, "victim/ghes-repo"), "s")
      |> assert_signature_accepted()

      assert approved_by(github_com_build) == nil
      assert approved_by(ghes_build) == nil

      # The same presses, delivered by each build's own installation, approve.
      build_conn()
      |> post_signed_webhook(
        "check_run",
        snapshot_press(%{"id" => victim_installation_id, "app_id" => 1}, github_com_build, "victim/repo"),
        "github-com-env-secret"
      )
      |> assert_signature_accepted()

      ghes_victim_installation = Repo.get_by!(GitHubAppInstallation, account_id: ghes_victim.id)

      build_conn()
      |> post_signed_webhook(
        "check_run",
        snapshot_press(
          %{"id" => 1009, "app_id" => String.to_integer(ghes_victim_installation.app_id)},
          ghes_build,
          "victim/ghes-repo"
        ),
        "victim-secret"
      )
      |> assert_signature_accepted()

      assert approved_by(github_com_build) == "trusted-reviewer"
      assert approved_by(ghes_build) == "trusted-reviewer"
    end

    test "accepts a failed coverage check only for its own installation, repository and approvers",
         %{conn: conn, attacker: attacker, victim: victim, victim_installation_id: victim_installation_id} do
      test_pid = self()

      stub(VCS, :update_check_run, fn params ->
        send(test_pid, {:check_run, params})
        {:ok, %{}}
      end)

      attacker_installation = ghes_installation_fixture(attacker, "1011")

      project =
        ProjectsFixtures.project_fixture(
          account_id: victim.id,
          vcs_connection: [repository_full_handle: "victim/repo", provider: :github]
        )

      {:ok, _} = Gates.update_policy(project, %{approval_policy: :selected})
      Repo.insert!(%Approver{project_id: project.id, github_handle: "lead", github_id: "1"})

      {:ok, check} = Gates.ensure_check(project, "head", "head")
      check = Gates.update_check(check, %{github_check_run_id: 77, conclusion: "action_required"})

      press = fn installation, repository, sender ->
        %{
          "action" => "requested_action",
          "installation" => installation,
          "check_run" => %{
            "id" => 77,
            "name" => "tuist/coverage",
            "external_id" => check.id,
            "output" => %{"title" => "1 coverage rule failed", "summary" => "The report"}
          },
          "requested_action" => %{"identifier" => "accept_coverage"},
          "repository" => %{"full_name" => repository},
          "sender" => sender
        }
      end

      accepted_by = fn -> Gates.get_check(project, "head").accepted_by_handle end
      own = %{"id" => victim_installation_id, "app_id" => 1}
      lead = %{"id" => 1, "login" => "lead"}

      foreign = %{"id" => 1011, "app_id" => String.to_integer(attacker_installation.app_id)}
      conn |> post_signed_webhook("check_run", press.(foreign, "victim/repo", lead), "s") |> assert_signature_accepted()
      refute_received {:check_run, _}

      build_conn()
      |> post_signed_webhook("check_run", press.(own, "victim/other", lead), "github-com-env-secret")
      |> assert_signature_accepted()

      assert_received {:check_run, %{conclusion: "action_required"}}

      # Holding an approver's username isn't enough.
      impostor = %{"id" => 2, "login" => "lead"}

      build_conn()
      |> post_signed_webhook("check_run", press.(own, "victim/repo", impostor), "github-com-env-secret")
      |> assert_signature_accepted()

      assert_received {:check_run, %{conclusion: "action_required", actions: [_], output: %{summary: summary}}}
      assert summary =~ "The report"
      assert summary =~ "@lead is not allowed to accept"
      assert accepted_by.() == nil

      build_conn()
      |> post_signed_webhook("check_run", press.(own, "victim/repo", lead), "github-com-env-secret")
      |> assert_signature_accepted()

      assert accepted_by.() == "lead"
    end

    test "a GHES tenant cannot record a bundle size approval for another tenant's bundle",
         %{conn: conn, attacker: attacker, victim: victim, victim_installation_id: victim_installation_id} do
      stub(VCS, :update_check_run, fn _params -> {:ok, %{"id" => 42}} end)
      attacker_installation = ghes_installation_fixture(attacker, "1010")

      project =
        ProjectsFixtures.project_fixture(
          account_id: victim.id,
          vcs_connection: [repository_full_handle: "victim/repo", provider: :github]
        )

      bundle = BundlesFixtures.bundle_fixture(project: project)

      press = fn installation ->
        %{
          "action" => "requested_action",
          "installation" => installation,
          "check_run" => %{"id" => 42, "name" => "tuist/bundle-size", "external_id" => bundle.id},
          "requested_action" => %{"identifier" => "accept_bundle_size"},
          "repository" => %{"full_name" => "victim/repo"},
          "sender" => %{"id" => 1, "login" => "trusted-reviewer"}
        }
      end

      conn
      |> post_signed_webhook(
        "check_run",
        press.(%{"id" => 1010, "app_id" => String.to_integer(attacker_installation.app_id)}),
        "s"
      )
      |> assert_signature_accepted()

      assert is_nil(Bundles.get_bundle_size_approval(bundle.id))

      # The same press from the victim's own github.com installation records.
      build_conn()
      |> post_signed_webhook(
        "check_run",
        press.(%{"id" => victim_installation_id, "app_id" => 1}),
        "github-com-env-secret"
      )
      |> assert_signature_accepted()

      assert Bundles.get_bundle_size_approval(bundle.id).approved_by_handle == "trusted-reviewer"
    end
  end

  defp bundle_size_check_run_setup(opts \\ []) do
    user = AccountsFixtures.user_fixture(preload: [:account])
    organization = AccountsFixtures.organization_fixture(creator: user, preload: [:account])

    # A bundle-size check run is only posted through the project's GitHub
    # connection, and a press counts only from the installation behind it.
    project =
      ProjectsFixtures.project_fixture(
        account_id: organization.account.id,
        vcs_connection: [
          repository_full_handle: Keyword.get(opts, :repository_full_handle, "org/repo"),
          provider: :github
        ]
      )

    %{user: user, project: project}
  end

  defp ghes_bundle_installation_fixture(account) do
    app_id = System.unique_integer([:positive])

    VCSFixtures.github_app_installation_fixture(
      account_id: account.id,
      client_url: "https://ghes-#{app_id}.example.com",
      app_id: to_string(app_id),
      webhook_secret: "secret-#{app_id}"
    )
  end

  defp check_run_params(bundle_id) do
    %{
      "action" => "requested_action",
      "check_run" => %{"id" => 42, "name" => "tuist/bundle-size", "external_id" => bundle_id},
      "requested_action" => %{"identifier" => "accept_bundle_size"},
      "installation" => %{"id" => 12_345},
      "repository" => %{"full_name" => "org/repo"},
      "sender" => %{"id" => 999, "login" => "octocat"}
    }
  end
end
