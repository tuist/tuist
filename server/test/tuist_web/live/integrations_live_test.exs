defmodule TuistWeb.IntegrationsLiveTest do
  use TuistTestSupport.Cases.ConnCase, async: false
  use TuistTestSupport.Cases.LiveCase
  use Mimic

  import Phoenix.LiveViewTest

  alias Tuist.Entire.Client, as: Entire
  alias Tuist.Entire.Installation
  alias Tuist.EntireTrails
  alias Tuist.Environment
  alias Tuist.GitHub.App
  alias Tuist.Origin.Client, as: OriginClient
  alias Tuist.Origin.Installation, as: OriginInstallation
  alias Tuist.Projects
  alias Tuist.Repo
  alias Tuist.Runners.Bitrise
  alias Tuist.Runners.Bitrise.Client, as: BitriseClient
  alias Tuist.Runners.Buildkite
  alias Tuist.Runners.GitLab
  alias Tuist.Runners.Profile
  alias Tuist.Runners.Profiles
  alias Tuist.VCS
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.BillingFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistTestSupport.Fixtures.VCSFixtures
  alias TuistWeb.Errors.UnauthorizedError

  setup %{conn: conn} do
    user = AccountsFixtures.user_fixture(handle: "user123#{System.unique_integer([:positive])}")
    stub(Environment, :github_app_configured?, fn -> true end)
    # The integrations UI gates its Enterprise tab on
    # `Entitlements.allows?(account, :github_enterprise_server)` which
    # short-circuits to true on self-hosted (`tuist_hosted?` false).
    # CI runs with `TUIST_HOSTED=1`, so without this stub the tab is
    # hidden and every test that interacts with it fails. The dedicated
    # entitlement-gate describe block (further down) overrides this.
    stub(Environment, :tuist_hosted?, fn -> false end)

    %{account: account} =
      organization =
      AccountsFixtures.organization_fixture(
        name: "tuist-org",
        creator: user,
        preload: [:account]
      )

    selected_project = ProjectsFixtures.project_fixture(name: "tuist", account_id: account.id)

    conn =
      conn
      |> assign(:selected_project, selected_project)
      |> assign(:selected_account, account)
      |> log_in_user(user)

    %{conn: conn, user: user, project: selected_project, organization: organization, account: account}
  end

  test "renders integrations page with GitHub section", %{conn: conn, organization: organization} do
    {:ok, _lv, html} = live(conn, ~p"/#{organization.account.name}/settings/integrations")

    assert html =~ "Integrations"
    assert html =~ "GitHub"
    assert html =~ "Connect any of your GitHub repositories to a project"
  end

  test "shows agent connections only to members allowed to manage them", %{
    conn: conn,
    organization: organization,
    account: account
  } do
    agent_sections =
      ["#amp-workspaces", "#amp-integration", "#claude-integration", "#gemini-integration", "#devin-integration"]

    {:ok, admin_view, _html} = live(conn, ~p"/#{account.name}/settings/integrations")
    for section <- agent_sections, do: assert(has_element?(admin_view, section))

    member = AccountsFixtures.user_fixture()
    Tuist.Accounts.add_user_to_organization(member, organization, role: :user)
    role = organization |> Tuist.Accounts.organization_roles() |> Enum.find(&(&1.preset == :user))

    {:ok, _} =
      Tuist.Accounts.update_organization_role(role, %{permissions: ["account:integrations:write" | role.permissions]})

    {:ok, member_view, html} =
      build_conn() |> log_in_user(member) |> live(~p"/#{account.name}/settings/integrations")

    assert html =~ "Connect any of your GitHub repositories to a project"
    for section <- agent_sections, do: refute(has_element?(member_view, section))
  end

  describe "Amp workspaces" do
    test "connects a workspace by its ID and disconnects it", %{conn: conn, account: account, user: user} do
      workspace_id = "8e5f0d8f-a1a5-429d-843d-6096a60fa0a1"
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/integrations")
      component = with_target(lv, "#amp-workspaces")

      assert render_submit(component, "connect", %{"workspace_id" => "my-workspace"}) =~ "Enter the workspace ID"
      assert Tuist.Accounts.list_amp_workspace_connections(account) == []

      render_submit(component, "connect", %{"workspace_id" => " #{workspace_id} "})

      assert [%{workspace_id: ^workspace_id} = connection] = Tuist.Accounts.list_amp_workspace_connections(account)
      assert has_element?(lv, "#amp-workspace-#{connection.id}", workspace_id)
      assert has_element?(lv, "#amp-workspace-#{connection.id}", "All projects")

      assert render_submit(component, "connect", %{"workspace_id" => workspace_id}) =~
               "This Amp workspace is already connected."

      assert render_submit(component, "connect", %{
               "workspace_id" => "5b3ca4b4-55a2-4d33-9c87-1d0b0f2f3c11",
               "project_id" => "x"
             }) =~
               "Enter the project ID as a UUID"

      project_id = "1e345004-78e8-4e1d-bb72-27bb1a22d450"

      render_submit(component, "connect", %{
        "workspace_id" => "5b3ca4b4-55a2-4d33-9c87-1d0b0f2f3c11",
        "project_id" => project_id
      })

      assert render(lv) =~ "Project #{project_id}"

      lv |> element("#amp-workspace-#{connection.id} button", "Disconnect") |> render_click()

      assert [%{project_id: ^project_id}] = Tuist.Accounts.list_amp_workspace_connections(account)
      refute has_element?(lv, "#amp-workspace-#{connection.id}")

      events = Tuist.Accounts.Audit.list(account)
      assert Enum.sort(Enum.map(events, & &1.action)) == ["created", "created", "deleted"]
      assert Enum.all?(events, &(&1.actor == %{"type" => "user", "id" => user.id}))
    end
  end

  describe "Origin visibility" do
    test "hides unconfigured Origin in development", %{
      conn: conn,
      organization: organization
    } do
      stub(Environment, :dev?, fn -> true end)
      stub(OriginClient, :configured?, fn -> false end)

      {:ok, lv, html} = live(conn, ~p"/#{organization.account.name}/settings/integrations")

      refute has_element?(lv, "[data-part=origin-card-section]")
      refute html =~ "Origin app not configured"
      refute html =~ "TUIST_ORIGIN_APP_ID"
      refute html =~ "TUIST_ORIGIN_APP_PRIVATE_KEY"
      refute has_element?(lv, "#add-origin-connection-modal")
    end

    test "hides unconfigured Origin on a self-hosted release", %{conn: conn, organization: organization} do
      stub(Environment, :dev?, fn -> false end)
      stub(OriginClient, :configured?, fn -> false end)

      {:ok, lv, _html} = live(conn, ~p"/#{organization.account.name}/settings/integrations")

      refute has_element?(lv, "[data-part=origin-card-section]")
    end

    test "shows configured Origin after GitHub and enables installation", %{
      conn: conn,
      organization: organization,
      account: account
    } do
      stub(Environment, :dev?, fn -> false end)
      stub(OriginClient, :configured?, fn -> true end)

      {:ok, lv, html} = live(conn, ~p"/#{organization.account.name}/settings/integrations")

      assert has_element?(
               lv,
               "[data-part=origin-card-section] a.noora-button[data-variant=primary][href='/integrations/origin/start?account_id=#{account.id}']",
               "Install Origin App"
             )

      assert html =~ "Connect any of your Origin repositories to a project"
      assert has_element?(lv, "#integrations > [data-part=github-card-section] + [data-part=origin-card-section]")
      refute html =~ "Origin app not configured"
    end
  end

  describe "Origin account connections" do
    setup %{account: account} do
      stub(Environment, :origin_app_id, fn -> "app_tuist" end)
      stub(OriginClient, :configured?, fn -> true end)
      installation = origin_installation_fixture(account)

      stub(OriginClient, :get_installation, fn "i_origin" ->
        {:ok,
         %{
           "id" => "i_origin",
           "appId" => "app_tuist",
           "target" => %{"id" => "ns_origin", "slug" => "acme"},
           "scopes" => OriginClient.scopes()
         }}
      end)

      repositories = [
        %{"fullName" => "acme/native", "defaultBranch" => "develop"},
        %{"fullName" => "acme/mirror", "mirror" => %{"source" => "github"}}
      ]

      stub(OriginClient, :list_repositories, fn ^installation -> {:ok, repositories} end)

      stub(OriginClient, :get_repository, fn ^installation, "acme/native" ->
        {:ok, %{"defaultBranch" => "develop"}}
      end)

      %{origin_installation: installation, origin_repositories: repositories}
    end

    test "shows integration actions without standalone installation rows", %{
      conn: conn,
      organization: organization,
      account: account
    } do
      {:ok, lv, _} = live(conn, ~p"/#{organization.account.name}/settings/integrations")
      render_async(lv)
      refute has_element?(lv, "[data-part=installation-card-section]")
      refute has_element?(lv, "[data-part=origin-card-section] [data-part=connection-card-section]")
      refute has_element?(lv, "[phx-click=disconnect-origin]")

      assert has_element?(
               lv,
               "a[href='/integrations/origin/start?account_id=#{account.id}'][target='_blank'][rel='noopener noreferrer']",
               "Manage integration"
             )

      assert has_element?(
               lv,
               "#add-origin-connection-modal .noora-button[data-variant=primary]",
               "Add new project connection"
             )

      assert origin_element?(lv, "#origin-project-dropdown.noora-dropdown")
      assert origin_element?(lv, "#origin-repository-dropdown-content-portal .noora-menu-item", "acme/native")
      refute origin_element?(lv, "#origin-repository-dropdown-content-portal .noora-menu-item", "acme/mirror")
      refute origin_element?(lv, "#origin-installation-dropdown")
      refute has_element?(lv, "[data-part=origin-card-section] select")
      refute has_element?(lv, "[data-part=origin-card-section] input[name=repository]")
      refute has_element?(lv, "#connect-origin-project")
      assert origin_element?(lv, "button[phx-click=connect-origin-project][disabled]")
    end

    test "connects through the account installation and renders the shared connection layout", %{
      conn: conn,
      organization: organization,
      project: project,
      origin_installation: installation
    } do
      {:ok, lv, _} = live(conn, ~p"/#{organization.account.name}/settings/integrations")
      render_async(lv)
      render_hook(lv, "select-origin-repository", %{"repository" => "acme/native"})
      refute origin_element?(lv, "button[phx-click=connect-origin-project][disabled]")
      render_click(lv, "connect-origin-project")
      connection = Repo.get_by!(Projects.VCSConnection, project_id: project.id)
      assert connection.provider == :origin
      assert connection.origin_app_installation_id == installation.id
      assert connection.repository_full_handle == "acme/native"
      assert Projects.get_project_by_id(project.id).default_branch == "develop"

      assert has_element?(
               lv,
               "[data-part=origin-card-section] [data-part=connection-card-section] [data-part=label]",
               project.name
             )

      assert has_element?(lv, "#origin-connection-actions-#{connection.id}", "Manage")
      refute has_element?(lv, "[data-part=github-card-section] [data-value='#{connection.id}']")
      assert_push_event(lv, "close-modal", %{id: "add-origin-connection-modal"})
    end

    test "renders both providers with the same project connection controls", %{
      conn: conn,
      organization: organization,
      account: account,
      project: origin_project,
      origin_installation: origin_installation
    } do
      github_project = ProjectsFixtures.project_fixture(account_id: account.id)

      github_installation =
        VCSFixtures.github_app_installation_fixture(
          account_id: account.id,
          html_url: "https://github.com/organizations/acme/settings/installations/123"
        )

      stub(VCS, :get_github_app_installation_repositories, fn _ -> {:ok, []} end)

      for {provider, project, installation_key, installation} <- [
            {:github, github_project, :github_app_installation_id, github_installation},
            {:origin, origin_project, :origin_app_installation_id, origin_installation}
          ] do
        {:ok, _} =
          Projects.create_vcs_connection(%{
            :project_id => project.id,
            :provider => provider,
            :repository_full_handle => "acme/#{provider}",
            installation_key => installation.id
          })
      end

      {:ok, lv, _} = live(conn, ~p"/#{organization.account.name}/settings/integrations")
      html = render_async(lv)

      for {provider, project} <- [github: github_project, origin: origin_project] do
        card = "[data-part=#{provider}-card-section]"
        row = "#{card} [data-part=connection-card-section]"
        assert has_element?(lv, "#{row} [data-part=header] [data-part=label]", project.name)
        assert has_element?(lv, "#{row} [data-part=header] [data-part=label]", "acme/#{provider}")
        assert has_element?(lv, "#{row} [data-part=footer] [data-part=subtitle]", "Connected")
        assert has_element?(lv, "#{row} .noora-inline-dropdown", "Manage")
        assert has_element?(lv, "#{row} [phx-click=delete-connection]", "Remove connection")
        assert has_element?(lv, "#{card} > [data-part=content] > [data-part=actions] a", "Manage integration")

        assert html
               |> Floki.parse_document!()
               |> Floki.find("#{card} [data-part=connection-card-section]")
               |> length() == 1
      end

      refute has_element?(lv, "[data-part=installation-card-section]")
    end

    test "requires a project when several are available and clears modal selections on cancel", %{
      conn: conn,
      organization: organization,
      account: account,
      project: project
    } do
      ProjectsFixtures.project_fixture(account_id: account.id)
      {:ok, lv, _} = live(conn, ~p"/#{organization.account.name}/settings/integrations")
      render_async(lv)
      render_hook(lv, "select-origin-repository", %{"repository" => "acme/native"})
      assert origin_element?(lv, "button[phx-click=connect-origin-project][disabled]")
      render_hook(lv, "select-origin-project", %{"project_id" => to_string(project.id)})
      refute origin_element?(lv, "button[phx-click=connect-origin-project][disabled]")
      render_click(lv, "close-add-origin-connection-modal")
      assert origin_element?(lv, "#origin-project-dropdown-label-portal", "Choose Tuist project")
      assert origin_element?(lv, "#origin-repository-dropdown-label-portal", "Choose a repository")
      assert origin_element?(lv, "button[phx-click=connect-origin-project][disabled]")
    end

    test "rejects forged repository and malformed project selections without a repository probe", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      reject(&OriginClient.get_repository/2)
      {:ok, lv, _} = live(conn, ~p"/#{organization.account.name}/settings/integrations")
      render_async(lv)
      render_hook(lv, "select-origin-project", %{"project_id" => "not-an-id"})
      render_hook(lv, "select-origin-repository", %{"repository" => "other/private"})
      render_hook(lv, "connect-origin-project", %{"repository" => "other/private", "project_id" => project.id})
      assert origin_element?(lv, "#add-origin-connection-error", "Could not connect")
      refute Repo.get_by(Projects.VCSConnection, project_id: project.id)
    end

    test "rechecks native access at creation and preserves the modal on failure", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      stub(OriginClient, :get_repository, fn _, "acme/native" -> {:error, {:origin_http_error, 404}} end)
      {:ok, lv, _} = live(conn, ~p"/#{organization.account.name}/settings/integrations")
      render_async(lv)
      render_hook(lv, "select-origin-repository", %{"repository" => "acme/native"})
      render_click(lv, "connect-origin-project")
      assert origin_element?(lv, "#add-origin-connection-error", "Could not connect")
      assert origin_element?(lv, "#origin-repository-dropdown-label-portal", "acme/native")
      refute Repo.get_by(Projects.VCSConnection, project_id: project.id)
    end

    test "excludes projects already connected to GitHub", %{
      conn: conn,
      organization: organization,
      account: account,
      project: project
    } do
      github = VCSFixtures.github_app_installation_fixture(account_id: account.id)
      stub(VCS, :get_github_app_installation_repositories, fn _ -> {:ok, []} end)

      {:ok, connection} =
        Projects.create_vcs_connection(%{
          project_id: project.id,
          provider: :github,
          repository_full_handle: "acme/github",
          github_app_installation_id: github.id
        })

      {:ok, lv, _} = live(conn, ~p"/#{organization.account.name}/settings/integrations")
      render_async(lv)
      refute origin_element?(lv, "#origin-project-dropdown-content-portal .noora-menu-item", project.name)
      render_hook(lv, "select-origin-project", %{"project_id" => to_string(project.id)})
      render_hook(lv, "select-origin-repository", %{"repository" => "acme/native"})
      render_click(lv, "connect-origin-project")
      assert origin_element?(lv, "#add-origin-connection-error")
      assert Repo.get!(Projects.VCSConnection, connection.id).provider == :github
    end

    test "removes a project connection without disconnecting the integration", %{
      conn: conn,
      organization: organization,
      project: project,
      origin_installation: installation
    } do
      {:ok, connection} =
        Projects.create_vcs_connection(%{
          project_id: project.id,
          provider: :origin,
          repository_full_handle: "acme/native",
          origin_app_installation_id: installation.id
        })

      {:ok, lv, _} = live(conn, ~p"/#{organization.account.name}/settings/integrations")
      render_async(lv)

      lv
      |> element("#origin-connection-actions-#{connection.id} [phx-click=delete-connection]")
      |> render_click()

      assert Repo.get!(OriginInstallation, installation.id)
      refute Repo.get(Projects.VCSConnection, connection.id)
      refute has_element?(lv, "[data-part=origin-card-section] [data-part=connection-card-section]")
      assert has_element?(lv, "[data-part=origin-card-section] a", "Manage integration")
      assert has_element?(lv, "#add-origin-connection-modal")
      assert origin_element?(lv, "#origin-project-dropdown-label-portal", project.name)
    end

    test "shows setup guidance without installation rows when server credentials are missing", %{
      conn: conn,
      organization: organization,
      project: project,
      origin_installation: installation
    } do
      {:ok, connection} =
        Projects.create_vcs_connection(%{
          project_id: project.id,
          provider: :origin,
          repository_full_handle: "acme/native",
          origin_app_installation_id: installation.id
        })

      stub(OriginClient, :configured?, fn -> false end)
      {:ok, lv, html} = live(conn, ~p"/#{organization.account.name}/settings/integrations")
      render_async(lv)

      assert has_element?(lv, "[data-part=origin-card-section]")
      assert html =~ "Origin app not configured"
      assert html =~ "TUIST_ORIGIN_APP_ID"
      assert html =~ "TUIST_ORIGIN_APP_PRIVATE_KEY"
      assert has_element?(lv, "[data-part=origin-card-section] button[disabled]", "Manage integration")
      refute has_element?(lv, "[data-part=installation-card-section]")
      refute has_element?(lv, "[phx-click=disconnect-origin]")

      lv
      |> element("#origin-connection-actions-#{connection.id} [phx-click=delete-connection]")
      |> render_click()

      refute Repo.get(Projects.VCSConnection, connection.id)
      assert Repo.get!(OriginInstallation, installation.id)
    end

    test "does not expose or select another account's installation", %{conn: conn, organization: organization} do
      other = AccountsFixtures.user_fixture()
      installation = origin_installation_fixture(other.account, installation_id: "i_other", namespace_id: "ns_other")
      {:ok, lv, _} = live(conn, ~p"/#{organization.account.name}/settings/integrations")
      render_async(lv)
      refute has_element?(lv, "[data-value='#{installation.id}']")
      render_hook(lv, "select-origin-installation", %{"installation_id" => installation.id})
      assert Repo.get!(OriginInstallation, installation.id).account_id == other.account.id
      assert origin_element?(lv, "#origin-repository-dropdown-content-portal .noora-menu-item", "acme/native")
      refute origin_element?(lv, "#origin-installation-dropdown")
    end

    test "shows discovery errors with retry rather than an empty repository state", %{
      conn: conn,
      organization: organization,
      origin_repositories: repositories
    } do
      stub(OriginClient, :list_repositories, fn _ -> {:error, :origin_unavailable} end)
      {:ok, lv, _} = live(conn, ~p"/#{organization.account.name}/settings/integrations")
      render_async(lv)
      assert origin_element?(lv, ".noora-alert", "Could not load Origin repositories")
      refute origin_element?(lv, ".noora-alert", "No native Origin repositories available")
      refute has_element?(lv, "#add-origin-connection-modal button[disabled]", "Add new project connection")
      stub(OriginClient, :list_repositories, fn _ -> {:ok, repositories} end)
      render_click(lv, "retry-origin-details")
      render_async(lv)
      refute origin_element?(lv, ".noora-alert", "Could not load Origin repositories")
      assert origin_element?(lv, "#origin-repository-dropdown-content-portal .noora-menu-item", "acme/native")
    end

    test "shows loading feedback and prevents creation until repository discovery completes", %{
      conn: conn,
      organization: organization,
      origin_repositories: repositories
    } do
      parent = self()

      stub(OriginClient, :list_repositories, fn _ ->
        send(parent, {:origin_loading, self()})

        receive do
          :release_origin -> {:ok, repositories}
        after
          5_000 -> {:error, :origin_unavailable}
        end
      end)

      {:ok, lv, _} = live(conn, ~p"/#{organization.account.name}/settings/integrations")
      assert_receive {:origin_loading, loader}, 2_000

      try do
        assert origin_element?(lv, ".noora-alert", "Loading repositories...")
        assert origin_element?(lv, "button[phx-click=connect-origin-project][disabled]")
        refute origin_element?(lv, ".noora-alert", "No native Origin repositories available")
      after
        send(loader, :release_origin)
      end

      render_async(lv)
      refute origin_element?(lv, ".noora-alert", "Loading repositories...")
      assert origin_element?(lv, "#origin-repository-dropdown-content-portal .noora-menu-item", "acme/native")
    end

    test "switching connected Origin accounts clears the repository and uses the selected installation", %{
      conn: conn,
      organization: organization,
      account: account,
      project: project,
      origin_installation: first,
      origin_repositories: repositories
    } do
      second = origin_installation_fixture(account, installation_id: "i_second", namespace_id: "ns_second")

      stub(OriginClient, :get_installation, fn id ->
        {namespace, slug} = if id == "i_origin", do: {"ns_origin", "acme"}, else: {"ns_second", "second"}

        {:ok,
         %{
           "id" => id,
           "appId" => "app_tuist",
           "target" => %{"id" => namespace, "slug" => slug},
           "scopes" => OriginClient.scopes()
         }}
      end)

      stub(OriginClient, :list_repositories, fn
        ^first -> {:ok, repositories}
        ^second -> {:ok, [%{"fullName" => "second/native"}]}
      end)

      expect(OriginClient, :get_repository, fn ^second, "second/native" -> {:ok, %{}} end)
      {:ok, lv, _} = live(conn, ~p"/#{organization.account.name}/settings/integrations")
      render_async(lv)
      render_hook(lv, "select-origin-installation", %{"installation_id" => first.id})
      render_hook(lv, "select-origin-repository", %{"repository" => "acme/native"})
      refute origin_element?(lv, "button[phx-click=connect-origin-project][disabled]")
      render_hook(lv, "select-origin-installation", %{"installation_id" => second.id})
      assert origin_element?(lv, "#origin-installation-dropdown-label-portal", "second")
      assert origin_element?(lv, "button[phx-click=connect-origin-project][disabled]")
      refute origin_element?(lv, "#origin-repository-dropdown-content-portal .noora-menu-item", "acme/native")
      render_hook(lv, "select-origin-repository", %{"repository" => "second/native"})
      render_click(lv, "connect-origin-project")
      assert Repo.get_by!(Projects.VCSConnection, project_id: project.id).origin_app_installation_id == second.id
    end

    test "explains a successfully loaded empty native repository list", %{conn: conn, organization: organization} do
      stub(OriginClient, :list_repositories, fn _ -> {:ok, []} end)
      {:ok, lv, _} = live(conn, ~p"/#{organization.account.name}/settings/integrations")
      render_async(lv)
      assert origin_element?(lv, ".noora-alert", "No native Origin repositories available")
      refute origin_element?(lv, ".noora-alert", "Could not load Origin repositories")
      assert origin_element?(lv, "button[phx-click=connect-origin-project][disabled]")
    end
  end

  describe "Entire Trail insights" do
    setup %{account: account} do
      stub(Entire, :configured?, fn -> true end)
      stub(FunWithFlags, :enabled?, fn flag, _ -> flag == :entire_trails end)
      installation = Repo.insert!(%Installation{account_id: account.id, remote_id: "ins_live"})
      %{entire_installation: installation}
    end

    test "creates and removes a project connection without a GitHub installation", %{
      conn: conn,
      account: account,
      project: project,
      entire_installation: installation
    } do
      stub(Entire, :repositories, fn ^installation ->
        {:ok, [%{"id" => "repo_live", "full_name" => "tuist/ios"}]}
      end)

      stub(Entire, :repository, fn ^installation, "repo_live" ->
        {:ok, %{id: "repo_live", name: "tuist/ios"}}
      end)

      {:ok, lv, _} = live(conn, ~p"/#{account.name}/settings/integrations")
      assert render_async(lv) =~ "Your access to repositories depends on your Entire and Tuist integration setup."
      refute has_element?(lv, "a", "Install Entire plugin")

      assert has_element?(
               lv,
               ~s([data-part=entire-card-section] a[href="/integrations/entire/start?account_handle=#{account.name}"][target=_blank][rel="noopener noreferrer"]),
               "Manage integration"
             )

      render_click(lv, "select-entire-repository", %{
        "repository" => "#{installation.id}:repo_live"
      })

      render_click(lv, "create-entire-connection")
      assert [%{project_id: project_id, repository_id: "repo_live"} = connection] = EntireTrails.connections(account)
      assert project_id == project.id
      assert has_element?(lv, "[data-part=connection-card-section]", "tuist/ios")
      assert has_element?(lv, "[data-part=connection-card-section]", "Connected")
      assert has_element?(lv, "#entire-connection-actions-#{connection.id}", "Manage")
      assert has_element?(lv, "#entire-connection-modal")

      render_click(lv, "delete-entire-connection", %{"connection_id" => connection.id})
      assert EntireTrails.connections(account) == []
      refute has_element?(lv, "[data-part=connection-card-section]")
    end

    test "can retry a failed repository load", %{conn: conn, account: account} do
      stub(Entire, :repositories, fn _ -> {:error, :unavailable} end)
      {:ok, lv, _} = live(conn, ~p"/#{account.name}/settings/integrations")
      assert render_async(lv) =~ "Could not load Entire repositories."

      stub(Entire, :repositories, fn _ -> {:ok, [%{"id" => "repo_live", "full_name" => "tuist/ios"}]} end)
      render_click(lv, "retry-entire-repositories")
      html = render_async(lv)
      refute html =~ "Could not load Entire repositories."
      assert has_element?(lv, "#entire-connection-modal")
      refute has_element?(lv, "a", "Install Entire plugin")
    end

    test "shows only installation before the plugin is installed", %{
      conn: conn,
      account: account,
      entire_installation: installation
    } do
      Repo.delete!(installation)
      {:ok, lv, _} = live(conn, ~p"/#{account.name}/settings/integrations")
      render_async(lv)
      assert has_element?(lv, "a[data-variant=primary]", "Install Entire plugin")
      refute has_element?(lv, "#entire-connection-modal")
    end
  end

  test "shows install GitHub app button when no installation exists", %{
    conn: conn,
    organization: organization,
    account: _account
  } do
    stub(VCS, :get_github_app_installation_url, fn _account, _opts ->
      "https://github.com/apps/test-app/installations/new"
    end)

    {:ok, lv, _html} = live(conn, ~p"/#{organization.account.name}/settings/integrations")

    assert has_element?(lv, "a", "Install GitHub App")
  end

  test "hides the GitHub Enterprise URL input by default", %{conn: conn, organization: organization} do
    stub(VCS, :get_github_app_installation_url, fn _account, _opts ->
      "https://github.com/apps/test-app/installations/new"
    end)

    {:ok, _lv, html} = live(conn, ~p"/#{organization.account.name}/settings/integrations")

    refute html =~ "Server URL"
    assert html =~ "github.com"
    assert html =~ "Enterprise server"
  end

  test "reveals the URL input when the Enterprise server tab is selected", %{
    conn: conn,
    organization: organization
  } do
    stub(VCS, :get_github_app_installation_url, fn _account, _opts ->
      "https://github.example.com/apps/test-app/installations/new"
    end)

    {:ok, lv, _html} = live(conn, ~p"/#{organization.account.name}/settings/integrations")

    html = render_click(lv, "select-github-enterprise")
    assert html =~ "Server URL"
    assert html =~ "Organization"
    assert has_element?(lv, "#github-client-url[required]")

    assert has_element?(
             lv,
             "#github-enterprise-registration-form > .noora-text-input:first-child [data-part=required-indicator]",
             "*"
           )

    refute has_element?(lv, "#github-api-url[required]")
    refute html =~ "API URL (optional)"
    assert has_element?(lv, "#github-api-url-hint", "Leave empty to use the Server URL followed by /api/v3.")
    refute has_element?(lv, "#github-enterprise-registration-form > .noora-text-input:nth-child(2) > .noora-hint-text")
  end

  test "shows a validation error and disables the install button for malformed URLs", %{
    conn: conn,
    organization: organization
  } do
    stub(VCS, :get_github_app_installation_url, fn _account, _opts ->
      "https://github.com/apps/test-app/installations/new"
    end)

    {:ok, lv, _html} = live(conn, ~p"/#{organization.account.name}/settings/integrations")

    render_click(lv, "select-github-enterprise")

    html =
      lv
      |> form("form[phx-change=update-github-client-url]", %{
        "github_client_url" => "not-a-url"
      })
      |> render_change()

    assert html =~ "Invalid URL"
  end

  test "rejects github.com URLs on the Enterprise server tab", %{
    conn: conn,
    organization: organization
  } do
    stub(VCS, :get_github_app_installation_url, fn _account, _opts ->
      "https://github.com/apps/test-app/installations/new"
    end)

    {:ok, lv, _html} = live(conn, ~p"/#{organization.account.name}/settings/integrations")

    render_click(lv, "select-github-enterprise")

    html =
      lv
      |> form("form[phx-change=update-github-client-url]", %{
        "github_client_url" => "https://github.com/tuist/tuist"
      })
      |> render_change()

    assert html =~ "Use a GitHub Enterprise Server URL"
  end

  test "rejects repository URLs in the GitHub Enterprise Server URL field", %{
    conn: conn,
    organization: organization
  } do
    stub(VCS, :get_github_app_installation_url, fn _account, _opts ->
      "https://tuist.dev/integrations/github/manifest/start?state=test"
    end)

    {:ok, lv, _html} = live(conn, ~p"/#{organization.account.name}/settings/integrations")

    render_click(lv, "select-github-enterprise")

    html =
      lv
      |> form("form[phx-change=update-github-client-url]", %{
        "github_client_url" => "https://github.example.com/ios/app"
      })
      |> render_change()

    assert html =~ "Use a GitHub Enterprise Server URL"
  end

  test "carries a separate API URL in the signed registration link", %{conn: conn, organization: organization} do
    {:ok, lv, _} = live(conn, ~p"/#{organization.account.name}/settings/integrations")
    render_click(lv, "select-github-enterprise")
    assert has_element?(lv, "#github-api-url")

    html =
      lv
      |> form("form[phx-change=update-github-client-url]", %{
        "github_client_url" => "https://github.internal.example.com",
        "github_api_url" => "  https://proxy.example.com/api/v3/  "
      })
      |> render_change()

    assert has_element?(lv, "a", "Install GitHub App")
    assert [_, url] = Regex.run(~r/href="([^"]*\/integrations\/github\/manifest\/start[^\"]*)"/, html)
    token = url |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query() |> Map.fetch!("state")

    assert {:ok, %{client_url: "https://github.internal.example.com", api_url: "https://proxy.example.com/api/v3"}} =
             VCS.verify_github_state_token(token)
  end

  test "invalid API URLs disable installation but an empty override is allowed", %{conn: conn, organization: organization} do
    {:ok, lv, _} = live(conn, ~p"/#{organization.account.name}/settings/integrations")
    render_click(lv, "select-github-enterprise")

    for value <- ["invalid", "https://proxy.example.com/api/v3?token=secret", "https://u:p@proxy.example.com/api/v3"] do
      html =
        lv
        |> form("form[phx-change=update-github-client-url]", %{
          "github_client_url" => "https://github.internal.example.com",
          "github_api_url" => value
        })
        |> render_change()

      assert html =~ "Invalid URL"
      assert has_element?(lv, "button[disabled]", "Install GitHub App")
    end

    lv |> form("form[phx-change=update-github-client-url]", %{"github_api_url" => ""}) |> render_change()
    assert has_element?(lv, "a", "Install GitHub App")
  end

  test "switching tabs clears the API URL and any errors", %{conn: conn, organization: organization} do
    {:ok, lv, _} = live(conn, ~p"/#{organization.account.name}/settings/integrations")
    render_click(lv, "select-github-enterprise")

    lv
    |> form("form[phx-change=update-github-client-url]", %{
      "github_client_url" => "https://github.internal.example.com",
      "github_api_url" => "invalid"
    })
    |> render_change()

    render_click(lv, "select-github-com")
    refute has_element?(lv, "#github-api-url")
    assert has_element?(lv, "a", "Install GitHub App")
    html = render_click(lv, "select-github-enterprise")
    assert has_element?(lv, "#github-api-url[value='']")
    refute html =~ "Invalid URL"
  end

  test "passes the optional GitHub organization to the manifest flow", %{
    conn: conn,
    organization: organization
  } do
    stub(VCS, :get_github_app_installation_url, fn _account, opts ->
      case Keyword.get(opts, :github_app_owner) do
        "ios" -> "https://tuist.dev/integrations/github/manifest/start?state=with-org"
        _ -> "https://tuist.dev/integrations/github/manifest/start?state=without-org"
      end
    end)

    {:ok, lv, _html} = live(conn, ~p"/#{organization.account.name}/settings/integrations")

    render_click(lv, "select-github-enterprise")

    html =
      lv
      |> form("form[phx-change=update-github-client-url]", %{
        "github_client_url" => "https://github.example.com",
        "github_app_owner" => "ios"
      })
      |> render_change()

    assert html =~ "state=with-org"
  end

  test "a member allowed to manage integrations registers an Enterprise App without choosing its API URL", %{
    organization: organization
  } do
    member = AccountsFixtures.user_fixture()
    Tuist.Accounts.add_user_to_organization(member, organization, role: :user)
    role = organization |> Tuist.Accounts.organization_roles() |> Enum.find(&(&1.preset == :user))

    {:ok, _} =
      Tuist.Accounts.update_organization_role(role, %{permissions: ["account:integrations:write" | role.permissions]})

    stub(VCS, :get_github_app_installation_url, fn _account, opts ->
      if Keyword.get(opts, :api_url) in [nil, ""],
        do: "https://tuist.dev/integrations/github/manifest/start?state=no-api-url",
        else: "https://tuist.dev/integrations/github/manifest/start?state=#{opts[:api_url]}"
    end)

    {:ok, lv, _} = build_conn() |> log_in_user(member) |> live(~p"/#{organization.account.name}/settings/integrations")
    render_click(lv, "select-github-enterprise")
    refute has_element?(lv, "#github-enterprise-registration-form #github-api-url")

    render_hook(lv, "validate-github-api-url", %{"github_api_url" => "https://elsewhere.example.net/api/v3"})

    html =
      render_change(lv, "update-github-client-url", %{
        "github_client_url" => "https://github.example.com",
        "github_api_url" => "https://elsewhere.example.net/api/v3"
      })

    assert html =~ "state=no-api-url"
    refute html =~ "elsewhere.example.net"
  end

  test "shows a validation error for malformed GitHub organization names", %{
    conn: conn,
    organization: organization
  } do
    stub(VCS, :get_github_app_installation_url, fn _account, _opts ->
      "https://tuist.dev/integrations/github/manifest/start?state=test"
    end)

    {:ok, lv, _html} = live(conn, ~p"/#{organization.account.name}/settings/integrations")

    render_click(lv, "select-github-enterprise")

    html =
      lv
      |> form("form[phx-change=update-github-client-url]", %{
        "github_client_url" => "https://github.example.com",
        "github_app_owner" => "ios/bumble"
      })
      |> render_change()

    assert html =~ "Invalid organization"
  end

  test "switching back to github.com hides the input and clears the URL", %{
    conn: conn,
    organization: organization
  } do
    stub(VCS, :get_github_app_installation_url, fn _account, _opts ->
      "https://github.com/apps/test-app/installations/new"
    end)

    {:ok, lv, _html} = live(conn, ~p"/#{organization.account.name}/settings/integrations")

    render_click(lv, "select-github-enterprise")

    lv
    |> form("form[phx-change=update-github-client-url]", %{
      "github_client_url" => "https://github.example.com"
    })
    |> render_change()

    html = render_click(lv, "select-github-com")

    refute html =~ "Server URL"
    assert html =~ "Install GitHub App"
  end

  test "defaults to the Enterprise tab when github.com isn't configured but GHES is entitled",
       %{conn: conn, organization: organization} do
    # Regression: a self-hosted Tuist deployment with no `TUIST_GITHUB_APP_*`
    # env vars but a GHES-entitled account would otherwise land on the
    # github.com tab by default — clicking Install would generate a
    # broken `/apps//installations/new` URL because there is no global
    # app name to interpolate.
    stub(Environment, :github_app_configured?, fn -> false end)

    {:ok, lv, html} = live(conn, ~p"/#{organization.account.name}/settings/integrations")

    # Server URL input renders (Enterprise tab is the default).
    assert html =~ "Server URL"

    # Form is interactive — change events trigger the validator.
    error_html =
      lv
      |> form("form[phx-change=update-github-client-url]", %{"github_client_url" => ""})
      |> render_change()

    # Empty URL on the Enterprise tab surfaces a "Required" error
    # (validate_github_client_url/2 distinguishes empty + Enterprise
    # from empty + github.com).
    assert error_html =~ "Required"
  end

  test "disables the Install button on the github.com tab when no github.com App is configured",
       %{conn: conn, organization: organization} do
    # Regression: the install URL interpolates `TUIST_GITHUB_APP_NAME`, so
    # with no github.com App configured the button linked to
    # `https://github.com/apps//installations/new`, which 404s on GitHub.
    stub(Environment, :github_app_configured?, fn -> false end)

    {:ok, lv, _html} = live(conn, ~p"/#{organization.account.name}/settings/integrations")

    html = render_click(lv, "select-github-com")

    assert html =~ "No github.com App is configured"
    assert html =~ "TUIST_GITHUB_APP_NAME"
    assert has_element?(lv, "button[disabled]", "Install GitHub App")
    refute has_element?(lv, "a", "Install GitHub App")
  end

  test "keeps the Install button enabled on the github.com tab when the App is configured", %{
    conn: conn,
    organization: organization
  } do
    stub(VCS, :get_github_app_installation_url, fn _account, _opts ->
      "https://github.com/apps/test-app/installations/new"
    end)

    {:ok, lv, html} = live(conn, ~p"/#{organization.account.name}/settings/integrations")

    refute html =~ "No github.com App is configured"
    assert has_element?(lv, "a", "Install GitHub App")
  end

  describe "delete-connection" do
    test "does not allow deleting a VCS connection belonging to a different account", %{
      conn: conn,
      organization: organization
    } do
      # Given: a VCS connection on a completely different account
      other_user = AccountsFixtures.user_fixture()
      other_org = AccountsFixtures.organization_fixture(creator: other_user, preload: [:account])
      other_project = ProjectsFixtures.project_fixture(account_id: other_org.account.id)

      other_installation =
        VCSFixtures.github_app_installation_fixture(account_id: other_org.account.id)

      {:ok, other_connection} =
        Projects.create_vcs_connection(%{
          project_id: other_project.id,
          provider: :github,
          repository_full_handle: "other-org/other-repo",
          github_app_installation_id: other_installation.id
        })

      {:ok, lv, _html} = live(conn, ~p"/#{organization.account.name}/settings/integrations")

      # When: the user sends a delete event with the other account's connection ID
      render_hook(lv, "delete-connection", %{"connection_id" => other_connection.id})

      # Then: the connection should still exist
      assert {:ok, _} = Projects.get_vcs_connection(other_connection.id)
    end
  end

  test "rotates an Enterprise installation's private key and webhook secret", %{
    conn: conn,
    organization: organization,
    account: account
  } do
    installation =
      VCSFixtures.github_app_installation_fixture(
        account_id: account.id,
        client_url: "https://github.internal.example.com",
        app_id: "42",
        private_key: "old-pem",
        webhook_secret: "old-secret"
      )

    stub(VCS, :get_github_app_installation_repositories, fn _ -> {:ok, []} end)
    {:ok, lv, _} = live(conn, ~p"/#{organization.account.name}/settings/integrations")

    assert has_element?(lv, "#github-private-key-modal button", "Replace private key…")
    assert has_element?(lv, "#github-webhook-secret-modal button", "Rotate webhook secret…")
    refute has_element?(lv, "input[name=revoke_previous][checked]")

    expect(VCS, :rotate_github_app_private_key, fn %{id: id}, "bad" ->
      assert id == installation.id
      {:error, :app_mismatch}
    end)

    html = render_hook(lv, "rotate-github-private-key", %{"private_key" => "bad"})
    assert html =~ "This key belongs to a different GitHub App."

    expect(VCS, :rotate_github_app_private_key, fn installation, "new-pem" -> {:ok, installation} end)
    html = render_hook(lv, "rotate-github-private-key", %{"private_key" => "new-pem"})
    assert html =~ "Private key updated."
    refute html =~ "This key belongs to a different GitHub App."

    expect(App, :update_webhook_secret, fn _, _, _ -> :ok end)

    assert render_hook(lv, "rotate-github-webhook-secret", %{}) =~ "Webhook secret rotated."
    assert has_element?(lv, "#github-webhook-previous-secret", "Accepted until")
    assert has_element?(lv, "#github-webhook-previous-secret #github-webhook-revoke-link", "Revoke…")
    refute has_element?(lv, "#github-webhook-actions")
    assert_push_event(lv, "close-modal", %{id: "github-webhook-secret-modal"})
    refute render(lv) =~ "old-secret"

    installation
    |> Repo.reload!()
    |> Ecto.Changeset.change(previous_webhook_secret_expires_at: ~U[2000-01-01 00:00:00Z])
    |> Repo.update!()

    {:ok, expired, _} = live(conn, ~p"/#{organization.account.name}/settings/integrations")
    refute has_element?(expired, "#github-webhook-revoke-modal")
    refute has_element?(expired, "#github-webhook-revoke-link")
    refute has_element?(expired, "#github-webhook-previous-secret")
  end

  test "a member allowed to manage integrations rotates Enterprise credentials but cannot move their API URL", %{
    organization: organization,
    account: account
  } do
    VCSFixtures.github_app_installation_fixture(
      account_id: account.id,
      client_url: "https://github.internal.example.com",
      app_id: "42",
      private_key: "old-pem",
      webhook_secret: "old-secret"
    )

    member = AccountsFixtures.user_fixture()
    Tuist.Accounts.add_user_to_organization(member, organization, role: :user)
    role = organization |> Tuist.Accounts.organization_roles() |> Enum.find(&(&1.preset == :user))

    {:ok, _} =
      Tuist.Accounts.update_organization_role(role, %{permissions: ["account:integrations:write" | role.permissions]})

    stub(VCS, :get_github_app_installation_repositories, fn _ -> {:ok, []} end)
    {:ok, lv, _} = build_conn() |> log_in_user(member) |> live(~p"/#{account.name}/settings/integrations")

    # General needs its own permission, so its tab would only lead to an error.
    refute has_element?(lv, ~s(a[href="/#{account.name}/settings"]))

    expect(VCS, :rotate_github_app_private_key, fn installation, "new-pem" -> {:ok, installation} end)
    assert render_hook(lv, "rotate-github-private-key", %{"private_key" => "new-pem"}) =~ "Private key updated."

    expect(App, :update_webhook_secret, fn _, _, _ -> :ok end)
    assert render_hook(lv, "rotate-github-webhook-secret", %{}) =~ "Webhook secret rotated."

    # Tuist sends the App's tokens and new webhook secrets to the API URL, so
    # only admins may change it, even with the form rendered read-only.
    assert has_element?(lv, "#github-api-url[readonly]")
    refute has_element?(lv, "#github-api-url-form button[type=submit]")
    assert has_element?(lv, "#github-api-url-hint", "Only admins can change the API URL")

    Process.flag(:trap_exit, true)

    assert {{%UnauthorizedError{}, _}, _} =
             catch_exit(
               render_hook(lv, "save-github-api-url", %{"github_api_url" => "https://elsewhere.example.net/api/v3"})
             )

    assert {:ok, %{api_url: nil}} = VCS.get_github_app_installation_for_account(account.id)
  end

  test "the immediate-revocation option keeps the old secret revoked when GitHub cannot confirm", %{
    conn: conn,
    organization: organization,
    account: account
  } do
    installation =
      VCSFixtures.github_app_installation_fixture(
        account_id: account.id,
        client_url: "https://github.example.com",
        app_id: "42",
        private_key: "pem",
        webhook_secret: "old-secret"
      )

    stub(VCS, :get_github_app_installation_repositories, fn _ -> {:ok, []} end)
    expect(App, :update_webhook_secret, fn _, _, _ -> {:error, :timeout} end)
    {:ok, lv, _} = live(conn, ~p"/#{organization.account.name}/settings/integrations")
    html = render_hook(lv, "rotate-github-webhook-secret", %{"revoke_previous" => "true"})
    assert html =~ "Couldn&#39;t confirm the secret update"
    assert html =~ "The old secret is no longer accepted."
    assert Repo.reload!(installation).webhook_secret_rotation_pending
    assert is_nil(Repo.reload!(installation).previous_webhook_secret)
    refute has_element?(lv, "#github-webhook-secret-modal")
    refute has_element?(lv, "#github-webhook-revoke-modal")
    refute has_element?(lv, "#github-webhook-revoke-link")
  end

  test "recovers an unconfirmed rotation after reload without restoring an emergency-revoked secret", %{
    conn: conn,
    organization: organization,
    account: account
  } do
    installation =
      VCSFixtures.github_app_installation_fixture(
        account_id: account.id,
        client_url: "https://github.example.com",
        app_id: "42",
        private_key: "pem",
        webhook_secret: "old-secret"
      )

    stub(VCS, :get_github_app_installation_repositories, fn _ -> {:ok, []} end)
    expect(App, :update_webhook_secret, fn _, _, _ -> {:error, :timeout} end)
    path = ~p"/#{organization.account.name}/settings/integrations"
    {:ok, lv, _} = live(conn, path)
    html = render_hook(lv, "rotate-github-webhook-secret", %{})
    assert html =~ "Couldn&#39;t confirm the secret update"
    refute has_element?(lv, "#github-credentials-flash")
    assert has_element?(lv, "#github-webhook-rotation-pending #github-webhook-retry-form button", "Retry update")
    # Recovery offers only Retry; revocation lives in its own row below the notice.
    refute has_element?(lv, "#github-webhook-rotation-pending #github-webhook-revoke-link")
    assert has_element?(lv, "#github-webhook-previous-secret #github-webhook-revoke-link", "Revoke…")

    refute has_element?(lv, "#github-webhook-actions")
    assert has_element?(lv, "section[aria-labelledby=github-connections-title] #add-connection-modal")
    target = Repo.reload!(installation).webhook_secret

    {:ok, reloaded, html} = live(conn, path)
    assert html =~ "The replacement is saved, but GitHub hasn&#39;t confirmed it."
    assert has_element?(reloaded, "#github-webhook-retry-form button[type=submit][data-variant=primary]")
    refute has_element?(reloaded, "#github-webhook-secret-modal")

    render_hook(reloaded, "rotate-github-webhook-secret", %{"mode" => "retire"})
    assert is_nil(Repo.reload!(installation).previous_webhook_secret)
    refute has_element?(reloaded, "#github-webhook-revoke-link")
    refute has_element?(reloaded, "button[phx-value-mode=retire]")
    refute has_element?(reloaded, "button[phx-value-mode=emergency]")
    assert render(reloaded) =~ "The old secret is no longer accepted."

    expect(App, :update_webhook_secret, fn _, _, secret ->
      assert secret == target
      :ok
    end)

    html = reloaded |> form("#github-webhook-retry-form") |> render_submit()
    assert html =~ "Webhook secret rotated."
    refute has_element?(reloaded, "button", "Retry update")
    refute Repo.reload!(installation).webhook_secret_rotation_pending
    refute html =~ target
  end

  test "hides credential rotation for github.com installations", %{
    conn: conn,
    organization: organization,
    account: account
  } do
    VCSFixtures.github_app_installation_fixture(account_id: account.id)

    stub(VCS, :get_github_app_installation_repositories, fn _ -> {:ok, []} end)
    {:ok, lv, _} = live(conn, ~p"/#{organization.account.name}/settings/integrations")

    refute has_element?(lv, "#github-private-key-form")
    refute has_element?(lv, "#github-webhook-secret-form")
  end

  test "updates and clears an existing Enterprise API URL without replacing the App or project connections", %{
    conn: conn,
    organization: organization,
    account: account,
    project: project
  } do
    installation =
      VCSFixtures.github_app_installation_fixture(
        account_id: account.id,
        client_url: "https://github.internal.example.com",
        api_url: "https://old-proxy.example.com/api/v3",
        app_id: "42",
        private_key: "pem",
        webhook_secret: "secret"
      )

    {:ok, connection} =
      Projects.create_vcs_connection(%{
        project_id: project.id,
        provider: :github,
        repository_full_handle: "org/repo",
        github_app_installation_id: installation.id
      })

    stub(VCS, :get_github_app_installation_repositories, fn _ -> {:ok, []} end)
    {:ok, lv, _} = live(conn, ~p"/#{organization.account.name}/settings/integrations")

    assert has_element?(
             lv,
             "[data-part=github-card-section] > [data-part=header] > [data-part=title]",
             "GitHub Enterprise Server"
           )

    assert has_element?(lv, "#github-client-url[readonly][value='https://github.internal.example.com']")
    assert has_element?(lv, "#github-api-url-form > .noora-text-input:first-child [data-part=label]", "Server URL")
    assert has_element?(lv, "#github-api-url[value='https://old-proxy.example.com/api/v3']")
    refute has_element?(lv, "#github-api-url[required]")
    refute render(lv) =~ "API URL (optional)"
    assert has_element?(lv, "#github-api-url-hint", "Leave empty to use the Server URL followed by /api/v3.")
    assert has_element?(lv, "#github-api-url-hint [data-part=trigger][tabindex='0']")
    refute has_element?(lv, "#github-api-url-form > .noora-text-input:nth-child(2) > .noora-hint-text")

    lv
    |> form("form[phx-submit=save-github-api-url]", %{"github_api_url" => "https://new-proxy.example.com/api/v3/"})
    |> render_submit()

    assert {:ok, updated} = VCS.get_github_app_installation_for_account(account.id)
    assert updated.api_url == "https://new-proxy.example.com/api/v3"
    assert updated.id == installation.id
    assert updated.client_url == installation.client_url
    assert updated.installation_id == installation.installation_id
    assert updated.private_key == installation.private_key
    assert updated.webhook_secret == installation.webhook_secret
    assert {:ok, ^connection} = Projects.get_vcs_connection(connection.id)

    lv |> form("form[phx-submit=save-github-api-url]", %{"github_api_url" => ""}) |> render_submit()
    assert {:ok, cleared} = VCS.get_github_app_installation_for_account(account.id)
    assert cleared.api_url == nil
    assert cleared.id == installation.id
    assert cleared.client_url == installation.client_url
    assert VCS.installation_api_url(cleared) == "https://github.internal.example.com/api/v3"
    assert has_element?(lv, "#github-client-url[readonly][value='https://github.internal.example.com']")
  end

  test "identifies an existing Enterprise instance without an API override", %{
    conn: conn,
    organization: organization,
    account: account
  } do
    VCSFixtures.github_app_installation_fixture(account_id: account.id, client_url: "https://github.internal.example.com")
    stub(VCS, :get_github_app_installation_repositories, fn _ -> {:ok, []} end)
    {:ok, lv, _} = live(conn, ~p"/#{organization.account.name}/settings/integrations")

    assert has_element?(
             lv,
             "[data-part=github-card-section] > [data-part=header] > [data-part=title]",
             "GitHub Enterprise Server"
           )

    assert has_element?(lv, "#github-client-url[readonly][value='https://github.internal.example.com']")
    assert has_element?(lv, "#github-api-url[value='']")
  end

  test "rejects invalid API updates even when submitted without client-side validation", %{
    conn: conn,
    organization: organization,
    account: account
  } do
    installation =
      VCSFixtures.github_app_installation_fixture(
        account_id: account.id,
        client_url: "https://github.internal.example.com",
        api_url: "https://proxy.example.com/api/v3"
      )

    stub(VCS, :get_github_app_installation_repositories, fn _ -> {:ok, []} end)
    {:ok, lv, _} = live(conn, ~p"/#{organization.account.name}/settings/integrations")

    html =
      lv
      |> form("form[phx-submit=save-github-api-url]", %{"github_api_url" => "https://api.github.com"})
      |> render_submit()

    assert html =~ "Invalid URL"
    assert {:ok, unchanged} = VCS.get_github_app_installation_for_account(account.id)
    assert unchanged.api_url == installation.api_url
  end

  test "cannot update another account's API URL through a forged installation ID", %{
    conn: conn,
    organization: organization,
    account: account
  } do
    own = VCSFixtures.github_app_installation_fixture(account_id: account.id, client_url: "https://own.example.com")

    other =
      VCSFixtures.github_app_installation_fixture(
        client_url: "https://other.example.com",
        api_url: "https://other-proxy.example.com/api/v3"
      )

    stub(VCS, :get_github_app_installation_repositories, fn _ -> {:ok, []} end)
    {:ok, lv, _} = live(conn, ~p"/#{organization.account.name}/settings/integrations")

    render_hook(lv, "save-github-api-url", %{
      "id" => other.id,
      "github_client_url" => "https://spoofed.example.com",
      "github_api_url" => "https://new-proxy.example.com/api/v3"
    })

    assert {:ok, own_updated} = VCS.get_github_app_installation_for_account(account.id)
    assert own_updated.id == own.id
    assert own_updated.client_url == own.client_url
    assert has_element?(lv, "#github-client-url[readonly][value='https://own.example.com']")
    assert own_updated.api_url == "https://new-proxy.example.com/api/v3"
    assert {:ok, other_unchanged} = VCS.get_github_app_installation_for_account(other.account_id)
    assert other_unchanged.api_url == other.api_url
  end

  test "shows GitHub repositories when GitHub app is installed", %{
    conn: conn,
    organization: organization,
    account: account
  } do
    _github_installation = VCSFixtures.github_app_installation_fixture(account_id: account.id)

    stub(VCS, :get_github_app_installation_repositories, fn _installation ->
      {:ok, [%{id: 123, full_name: "test-org/test-repo"}]}
    end)

    {:ok, lv, _html} = live(conn, ~p"/#{organization.account.name}/settings/integrations")

    assert has_element?(lv, "button", "Add new project connection")
    assert has_element?(lv, "[data-part=github-card-section] > [data-part=header] > [data-part=title]", "GitHub")
    refute has_element?(lv, "#github-client-url")

    html = render_async(lv)
    assert html =~ "test-org/test-repo"
  end

  test "adopts the repository's default branch when creating a connection", %{
    conn: conn,
    organization: organization,
    account: account,
    project: project
  } do
    _github_installation = VCSFixtures.github_app_installation_fixture(account_id: account.id)

    stub(VCS, :get_github_app_installation_repositories, fn _installation ->
      {:ok, [%{id: 123, full_name: "test-org/test-repo", default_branch: "develop"}]}
    end)

    {:ok, lv, _html} = live(conn, ~p"/#{organization.account.name}/settings/integrations")
    render_async(lv)

    render_hook(lv, "select-project", %{"project_id" => Integer.to_string(project.id)})
    render_hook(lv, "select-repository", %{"repository" => "test-org/test-repo"})
    render_hook(lv, "create-connection", %{})

    assert Projects.get_project_by_id(project.id).default_branch == "develop"
    assert [%{id: project_id}] = Projects.projects_by_vcs_repository_full_handle("test-org/test-repo")
    assert project_id == project.id
  end

  test "rejects a repository that is not accessible to the account's GitHub App installation", %{
    conn: conn,
    organization: organization,
    account: account,
    project: project
  } do
    _github_installation = VCSFixtures.github_app_installation_fixture(account_id: account.id)

    stub(VCS, :get_github_app_installation_repositories, fn _installation ->
      {:ok, [%{id: 123, full_name: "test-org/test-repo", default_branch: "main"}]}
    end)

    {:ok, lv, _html} = live(conn, ~p"/#{organization.account.name}/settings/integrations")
    render_async(lv)

    render_hook(lv, "select-project", %{"project_id" => Integer.to_string(project.id)})
    render_hook(lv, "select-repository", %{"repository" => "victim-org/victim-repo"})
    html = render_hook(lv, "create-connection", %{})

    assert html =~ "The selected repository is not accessible to this account&#39;s GitHub App installation."
    assert Projects.projects_by_vcs_repository_full_handle("victim-org/victim-repo") == []
  end

  test "rejects a repository when the installation repositories cannot be fetched", %{
    conn: conn,
    organization: organization,
    account: account,
    project: project
  } do
    _github_installation = VCSFixtures.github_app_installation_fixture(account_id: account.id)

    stub(VCS, :get_github_app_installation_repositories, fn _installation -> {:error, :unauthorized} end)

    {:ok, lv, _html} = live(conn, ~p"/#{organization.account.name}/settings/integrations")
    render_async(lv)

    render_hook(lv, "select-project", %{"project_id" => Integer.to_string(project.id)})
    render_hook(lv, "select-repository", %{"repository" => "test-org/test-repo"})
    html = render_hook(lv, "create-connection", %{})

    assert html =~ "The selected repository is not accessible to this account&#39;s GitHub App installation."
    assert Projects.projects_by_vcs_repository_full_handle("test-org/test-repo") == []
  end

  test "reuses the repositories loaded at mount when creating a connection", %{
    conn: conn,
    organization: organization,
    account: account,
    project: project
  } do
    _github_installation = VCSFixtures.github_app_installation_fixture(account_id: account.id)
    calls = :counters.new(1, [])

    stub(VCS, :get_github_app_installation_repositories, fn _installation ->
      :counters.add(calls, 1, 1)
      {:ok, [%{id: 123, full_name: "test-org/test-repo"}]}
    end)

    {:ok, lv, _html} = live(conn, ~p"/#{organization.account.name}/settings/integrations")
    render_async(lv)

    render_hook(lv, "select-project", %{"project_id" => Integer.to_string(project.id)})
    render_hook(lv, "select-repository", %{"repository" => "test-org/test-repo"})
    render_hook(lv, "create-connection", %{})

    assert [%{id: project_id}] = Projects.projects_by_vcs_repository_full_handle("test-org/test-repo")
    assert project_id == project.id
    assert :counters.get(calls, 1) == 1
  end

  test "fetches the repositories again when the load at mount failed", %{
    conn: conn,
    organization: organization,
    account: account,
    project: project
  } do
    _github_installation = VCSFixtures.github_app_installation_fixture(account_id: account.id)
    calls = :counters.new(1, [])

    stub(VCS, :get_github_app_installation_repositories, fn _installation ->
      :counters.add(calls, 1, 1)

      if :counters.get(calls, 1) == 1,
        do: {:error, :timeout},
        else: {:ok, [%{id: 123, full_name: "test-org/test-repo"}]}
    end)

    {:ok, lv, _html} = live(conn, ~p"/#{organization.account.name}/settings/integrations")
    render_async(lv)

    render_hook(lv, "select-project", %{"project_id" => Integer.to_string(project.id)})
    render_hook(lv, "select-repository", %{"repository" => "test-org/test-repo"})
    render_hook(lv, "create-connection", %{})

    assert [%{id: project_id}] = Projects.projects_by_vcs_repository_full_handle("test-org/test-repo")
    assert project_id == project.id
  end

  describe "Bitrise" do
    setup do
      :ok
    end

    test "connects with only an API token and shows the workspace it belongs to", %{conn: conn, account: account} do
      expect(BitriseClient, :list_workspaces, fn "bitwat_private" ->
        {:ok, [%{slug: "6f7fab30975d4c3a", name: "Acme Workspace"}]}
      end)

      stub(BitriseClient, :list_self_hosted_pools, fn _connection -> {:ok, []} end)

      {:ok, lv, html} = live(conn, ~p"/#{account.name}/settings/integrations")
      assert html =~ "connect-bitrise-form"

      assert html |> Floki.parse_document!() |> Floki.find("input#bitrise-api-token") |> Floki.attribute("type") == [
               "password"
             ]

      html = lv |> form("#connect-bitrise-form", %{api_token: "bitwat_private"}) |> render_submit()

      assert %{workspace_slug: "6f7fab30975d4c3a", api_token: "bitwat_private"} = Bitrise.get_connection(account.id)
      refute html =~ "bitwat_private"
      assert html =~ "Connected to Acme Workspace."
      refute has_element?(lv, "#connect-bitrise-form")

      assert render_async(lv) =~ "This workspace has no self-hosted runner pools yet."
    end

    test "asks for the workspace when the token sees several", %{conn: conn, account: account} do
      stub(BitriseClient, :list_workspaces, fn "personal" ->
        {:ok, [%{slug: "a1", name: "Acme"}, %{slug: "b2", name: "Beta"}]}
      end)

      stub(BitriseClient, :list_self_hosted_pools, fn _connection -> {:ok, []} end)

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/integrations")
      html = lv |> form("#connect-bitrise-form", %{api_token: "personal"}) |> render_submit()
      document = Floki.parse_document!(html)

      assert Bitrise.get_connection(account.id) == nil
      assert Floki.find(document, "#bitrise-workspace") != []
      assert Floki.find(document, "#bitrise-api-token") == []

      lv |> element("#connect-bitrise-form") |> render_submit(%{workspace_slug: "b2"})

      assert %{workspace_slug: "b2", api_token: "personal"} = Bitrise.get_connection(account.id)
    end

    test "explains a rejected token", %{conn: conn, account: account} do
      stub(BitriseClient, :list_workspaces, fn _token -> {:error, :unauthorized} end)

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/integrations")
      html = lv |> form("#connect-bitrise-form", %{api_token: "revoked"}) |> render_submit()

      assert html =~ "Bitrise rejected this API token."
      assert Bitrise.get_connection(account.id) == nil
    end

    test "pairs a pool picked from Bitrise with a profile, keeps its token secret, and removes it", %{
      conn: conn,
      account: account
    } do
      stub(BitriseClient, :list_workspaces, fn _token -> {:ok, [%{slug: "a1", name: "Acme"}]} end)
      {:ok, _connection} = Bitrise.connect(account.id, "bitwat_private")

      stub(BitriseClient, :list_self_hosted_pools, fn _connection ->
        {:ok, [%{stack_identifier: "agent-pool-a0c641c0", name: "tuist-macos"}]}
      end)

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/integrations")
      document = lv |> render_async() |> Floki.parse_document!()

      assert has_element?(lv, "#bitrise-pools [data-part=pools-header] #add-bitrise-pool-modal")
      refute has_element?(lv, "#bitrise-pools > #add-bitrise-pool-form")
      assert Floki.find(document, ~s(#bitrise-pool-profile option[selected][value="tuist-macos"])) != []

      label = account |> Profiles.list_for_account() |> Enum.map(&Profile.dispatch_label/1) |> List.first()

      html =
        lv
        |> form("#add-bitrise-pool-form", %{
          stack_identifier: "agent-pool-a0c641c0",
          profile_label: label,
          intro_secret: "bitrise-private-intro"
        })
        |> render_submit()

      assert [%{id: pool_id, name: "tuist-macos", stack_identifier: "agent-pool-a0c641c0", profile_label: ^label}] =
               Bitrise.list_pools(account.id)

      refute html =~ "bitrise-private-intro"
      assert has_element?(lv, "#bitrise-pool-#{pool_id} [data-part=name]", "tuist-macos")

      html = render_async(lv)
      refute html =~ "Reload pools"
      refute has_element?(lv, "#add-bitrise-pool-modal")

      lv
      |> element(~s(#bitrise-pool-#{pool_id} button[phx-click=remove-bitrise-pool][aria-label="Remove pool"]))
      |> render_click()

      assert Bitrise.list_pools(account.id) == []

      lv |> element("button[phx-click=disconnect-bitrise]") |> render_click()
      assert Bitrise.get_connection(account.id) == nil
      assert has_element?(lv, "#connect-bitrise-form")
    end

    test "rotates the API token only for the connected workspace", %{conn: conn, account: account} do
      stub(BitriseClient, :list_workspaces, fn
        "first" -> {:ok, [%{slug: "a1", name: "Acme"}]}
        "rotated" -> {:ok, [%{slug: "a1", name: "Acme"}]}
        "elsewhere" -> {:ok, [%{slug: "b2", name: "Beta"}]}
      end)

      stub(BitriseClient, :list_self_hosted_pools, fn _connection -> {:ok, []} end)
      {:ok, _connection} = Bitrise.connect(account.id, "first")
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/integrations")

      html = lv |> form("#bitrise-token-form", %{api_token: "elsewhere"}) |> render_submit()
      assert html =~ "This API token can&#39;t see the connected workspace."
      assert Bitrise.get_connection(account.id).api_token == "first"

      html = lv |> form("#bitrise-token-form", %{api_token: "rotated"}) |> render_submit()
      assert html =~ "Bitrise API token updated."
      refute html =~ "rotated"
      assert Bitrise.get_connection(account.id).api_token == "rotated"
    end

    test "falls back to typing the stack ID when Bitrise cannot list pools", %{conn: conn, account: account} do
      stub(BitriseClient, :list_workspaces, fn _token -> {:ok, [%{slug: "a1", name: "Acme"}]} end)
      {:ok, _connection} = Bitrise.connect(account.id, "bitwat_private")
      stub(BitriseClient, :list_self_hosted_pools, fn _connection -> {:error, {:transport, :timeout}} end)

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/integrations")
      assert render_async(lv) =~ "Enter the pool&#39;s stack ID"

      html =
        lv
        |> form("#add-bitrise-pool-form", %{stack_identifier: "agent-pool-a0c641c0", intro_secret: ""})
        |> render_submit()

      assert html =~ "Choose a runner pool and paste its pool token."
      assert Bitrise.list_pools(account.id) == []

      html = render_click(lv, "close-add-bitrise-pool-modal", %{})
      refute html =~ "Choose a runner pool and paste its pool token."
    end

    test "shows the card disconnected when Bitrise was disconnected elsewhere", %{conn: conn, account: account} do
      stub(BitriseClient, :list_workspaces, fn _token -> {:ok, [%{slug: "a1", name: "Acme"}]} end)
      {:ok, _connection} = Bitrise.connect(account.id, "bitwat_private")
      stub(BitriseClient, :list_self_hosted_pools, fn _connection -> {:error, {:transport, :timeout}} end)

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/integrations")
      render_async(lv)
      :ok = Bitrise.delete_connection(account.id)

      label = account |> Profiles.list_for_account() |> Enum.map(&Profile.dispatch_label/1) |> List.first()

      html =
        lv
        |> form("#add-bitrise-pool-form", %{
          stack_identifier: "agent-pool-a0c641c0",
          profile_label: label,
          intro_secret: "bitrise-private-intro"
        })
        |> render_submit()

      refute html =~ "Choose a runner pool and paste its pool token."
      assert has_element?(lv, "#connect-bitrise-form")
      refute has_element?(lv, "#bitrise-pools")
    end
  end

  describe "GitHub Enterprise Server entitlement gate (hosted Tuist server)" do
    setup do
      stub(Environment, :tuist_hosted?, fn -> true end)
      :ok
    end

    test "hides the Enterprise server tab when the account is not on the Enterprise plan",
         %{conn: conn, organization: organization, account: account} do
      BillingFixtures.subscription_fixture(account_id: account.id, plan: :pro)

      {:ok, _lv, html} = live(conn, ~p"/#{organization.account.name}/settings/integrations")

      refute html =~ "Enterprise server"
    end

    test "shows the Enterprise server tab when the account is on the Enterprise plan",
         %{conn: conn, organization: organization, account: account} do
      BillingFixtures.subscription_fixture(account_id: account.id, plan: :enterprise)

      {:ok, _lv, html} = live(conn, ~p"/#{organization.account.name}/settings/integrations")

      assert html =~ "Enterprise server"
    end

    test "ignores a fabricated select-github-enterprise event when the account is not entitled",
         %{conn: conn, organization: organization, account: account} do
      BillingFixtures.subscription_fixture(account_id: account.id, plan: :pro)

      {:ok, lv, _html} = live(conn, ~p"/#{organization.account.name}/settings/integrations")

      html = render_click(lv, "select-github-enterprise")

      refute html =~ "Server URL"
    end
  end

  describe "GitLab CI" do
    setup do
      :ok
    end

    test "connects with only URL and token, rotates tokens without reflecting secrets, and disconnects", %{
      conn: conn,
      account: account
    } do
      {:ok, lv, html} = live(conn, ~p"/#{account.name}/settings/integrations")
      assert html =~ "connect-gitlab-form"

      assert Floki.find(Floki.parse_document!(html), "#gitlab-profile") == []

      assert html |> Floki.parse_document!() |> Floki.find("input#gitlab-token") |> Floki.attribute("type") == [
               "password"
             ]

      html =
        lv
        |> form("#connect-gitlab-form", %{
          url: "https://gitlab.com",
          runner_token: "glrt-private-token"
        })
        |> render_submit()

      [connection] = GitLab.list_connections(account.id)
      assert connection.runner_token == "glrt-private-token"
      refute html =~ "glrt-private-token"
      refute has_element?(lv, "#connect-gitlab-form")

      assert has_element?(
               lv,
               "[data-part=gitlab-card-section] > [data-part=header-row] button[phx-click=disconnect-gitlab]"
             )

      refute has_element?(lv, "#gitlab-connection-#{connection.id} [data-part=title]")
      assert has_element?(lv, "#gitlab-connection-#{connection.id} input[name=_id]")
      refute has_element?(lv, "#gitlab-connection-#{connection.id} input[name=id]")
      lv |> form("#gitlab-connection-#{connection.id}", %{runner_token: ""}) |> render_submit()
      assert GitLab.get_connection(connection.id).runner_token == "glrt-private-token"
      html = lv |> form("#gitlab-connection-#{connection.id}", %{runner_token: "glrt-rotated"}) |> render_submit()
      refute html =~ "glrt-rotated"
      assert GitLab.get_connection(connection.id).runner_token == "glrt-rotated"
      lv |> element("button[phx-click=disconnect-gitlab][phx-value-id='#{connection.id}']") |> render_click()
      assert GitLab.list_connections(account.id) == []
      assert has_element?(lv, "#connect-gitlab-form")
      refute has_element?(lv, "button[phx-click=disconnect-gitlab]")
    end

    test "stores an optional API token without reflecting it and keeps it on a blank save", %{
      conn: conn,
      account: account
    } do
      {:ok, lv, html} = live(conn, ~p"/#{account.name}/settings/integrations")

      assert html |> Floki.parse_document!() |> Floki.find("input#gitlab-api-token") |> Floki.attribute("type") == [
               "password"
             ]

      html =
        lv
        |> form("#connect-gitlab-form", %{
          url: "https://gitlab.com",
          runner_token: "glrt-private-token",
          api_token: "glpat-private-api-token"
        })
        |> render_submit()

      [connection] = GitLab.list_connections(account.id)
      assert connection.api_token == "glpat-private-api-token"
      refute html =~ "glpat-private-api-token"

      html =
        lv
        |> form("#gitlab-connection-#{connection.id}", %{runner_token: "", api_token: ""})
        |> render_submit()

      assert [%{api_token: "glpat-private-api-token"}] = GitLab.list_connections(account.id)
      refute html =~ "glpat-private-api-token"
    end

    test "rejects invalid credentials without exposing the submitted token", %{conn: conn, account: account} do
      {:ok, lv, _} = live(conn, ~p"/#{account.name}/settings/integrations")

      html =
        lv
        |> form("#connect-gitlab-form", %{
          url: "https://gitlab.com",
          runner_token: "personal-access-secret"
        })
        |> render_submit()

      assert html =~ "Check the GitLab URL"
      refute html =~ "personal-access-secret"
      assert GitLab.list_connections(account.id) == []
    end

    test "does not connect runners when the feature is disabled", %{conn: conn, account: account} do
      stub(Environment, :runners_available?, fn -> false end)
      {:ok, lv, html} = live(conn, ~p"/#{account.name}/settings/integrations")
      refute html =~ "connect-gitlab-form"

      render_hook(lv, "save-gitlab", %{
        url: "https://gitlab.com",
        runner_token: "glrt-secret"
      })

      assert GitLab.list_connections(account.id) == []
    end
  end

  describe "Buildkite" do
    setup do
      :ok
    end

    defp connect_buildkite(lv, attrs) do
      lv
      |> form(
        "#connect-buildkite-form",
        Map.merge(%{"organization_slug" => "acme", "agent_token" => "bkct_secret"}, attrs)
      )
      |> render_submit()
    end

    test "connects a cluster from the modal and shows it on the card", %{conn: conn, account: account} do
      {:ok, lv, html} = live(conn, ~p"/#{account.name}/settings/integrations")

      # Nothing connected: the card offers the modal and takes no more room.
      refute html =~ ~s(id="buildkite-form")

      html = connect_buildkite(lv, %{})

      installation = Buildkite.get_installation(account.id)
      assert installation.organization_slug == "acme"
      assert installation.agent_token == "bkct_secret"
      # Derived, never taken from the form: a customer-chosen key could
      # collide with another account's and swap their reservations.
      assert installation.stack_key == "tuist-#{account.id}"
      assert html =~ ~s(value="acme")
    end

    test "masks the agent token so it is never typed in the clear", %{conn: conn, account: account} do
      # Noora's `text_input` derives the HTML input type from `input_type`,
      # not from `type`, so `type="password"` alone renders a plaintext
      # field. Only the rendered attribute catches it.
      {:ok, _lv, html} = live(conn, ~p"/#{account.name}/settings/integrations")

      token_input = html |> Floki.parse_document!() |> Floki.find("input#buildkite-agent-token")

      assert [_] = token_input
      assert Floki.attribute(token_input, "type") == ["password"]
    end

    test "reports a rejected token instead of storing it", %{conn: conn, account: account} do
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/integrations")

      html = connect_buildkite(lv, %{"agent_token" => "bkua_wrong_kind_of_token"})

      assert html =~ "cluster agent token"
      assert is_nil(Buildkite.get_installation(account.id))
    end

    test "surfaces the last poll error so a broken connection is visible", %{conn: conn, account: account} do
      {:ok, installation} =
        Buildkite.upsert_installation(account.id, %{
          organization_slug: "acme",
          stack_key: "tuist-#{account.id}",
          agent_token: "bkct_secret"
        })

      Buildkite.record_poll_result(installation, {:error, :unauthorized})

      {:ok, _lv, html} = live(conn, ~p"/#{account.name}/settings/integrations")

      assert html =~ "Buildkite rejected the agent token"
    end

    test "disconnects a cluster", %{conn: conn, account: account} do
      {:ok, _installation} =
        Buildkite.upsert_installation(account.id, %{
          organization_slug: "acme",
          stack_key: "tuist-#{account.id}",
          agent_token: "bkct_secret"
        })

      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/integrations")

      lv |> element("button[phx-click=disconnect-buildkite]") |> render_click()

      assert is_nil(Buildkite.get_installation(account.id))
    end

    defp connected(account) do
      {:ok, _installation} =
        Buildkite.upsert_installation(account.id, %{
          organization_slug: "acme",
          stack_key: "tuist-#{account.id}",
          agent_token: "bkct_secret"
        })

      :ok
    end

    test "saves a new organization from the card while a blank token keeps the current one", %{
      conn: conn,
      account: account
    } do
      connected(account)
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/integrations")

      html =
        lv
        |> form("#buildkite-form", %{"organization_slug" => "acme-mobile", "agent_token" => ""})
        |> render_submit()

      assert html =~ "Buildkite connection saved."
      installation = Buildkite.get_installation(account.id)
      assert installation.organization_slug == "acme-mobile"
      assert installation.agent_token == "bkct_secret"
    end

    test "saves a new token from the card", %{conn: conn, account: account} do
      connected(account)
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/integrations")

      lv
      |> form("#buildkite-form", %{"organization_slug" => "acme", "agent_token" => "bkct_rotated"})
      |> render_submit()

      installation = Buildkite.get_installation(account.id)
      assert installation.agent_token == "bkct_rotated"
      assert installation.organization_slug == "acme"
    end

    test "keeps an invalid organization on screen with its error instead of saving it", %{
      conn: conn,
      account: account
    } do
      connected(account)
      {:ok, lv, _html} = live(conn, ~p"/#{account.name}/settings/integrations")

      html =
        lv
        |> form("#buildkite-form", %{"organization_slug" => "acme corp", "agent_token" => ""})
        |> render_submit()

      assert html =~ ~s(value="acme corp")
      assert html =~ "has invalid format"
      assert Buildkite.get_installation(account.id).organization_slug == "acme"
    end

    test "enables Save changes only once something changed", %{conn: conn, account: account} do
      connected(account)
      {:ok, lv, html} = live(conn, ~p"/#{account.name}/settings/integrations")

      save = fn html -> html |> Floki.parse_document!() |> Floki.find("#buildkite-form button[type=submit]") end

      # Rendered valueless, which Floki reads back as an empty string.
      assert Floki.attribute(save.(html), "disabled") == [""]

      html =
        lv
        |> form("#buildkite-form", %{"organization_slug" => "acme", "agent_token" => "bkct_new"})
        |> render_change()

      assert Floki.attribute(save.(html), "disabled") == []
    end

    test "masks the token field on the card", %{conn: conn, account: account} do
      connected(account)
      {:ok, _lv, html} = live(conn, ~p"/#{account.name}/settings/integrations")

      token_input = html |> Floki.parse_document!() |> Floki.find("input#buildkite-token")

      assert [_] = token_input
      assert Floki.attribute(token_input, "type") == ["password"]
    end

    test "is hidden when runners are not enabled for the account", %{conn: conn, account: account} do
      stub(Environment, :runners_available?, fn -> false end)

      {:ok, _lv, html} = live(conn, ~p"/#{account.name}/settings/integrations")

      refute html =~ "buildkite-card-section"
    end
  end

  # LiveViewTest does not relocate Noora's inert portal templates into their browser targets.
  defp origin_element?(view, selector, text \\ nil) do
    view
    |> render()
    |> Floki.parse_document!()
    |> Floki.find(selector)
    |> Enum.any?(fn node -> is_nil(text) or Floki.text(node) =~ text end)
  end

  defp origin_installation_fixture(account, attrs \\ []) do
    %OriginInstallation{}
    |> OriginInstallation.changeset(
      Map.merge(
        %{
          account_id: account.id,
          app_id: "app_tuist",
          installation_id: "i_origin",
          namespace_id: "ns_origin"
        },
        Map.new(attrs)
      )
    )
    |> Repo.insert!()
  end
end
