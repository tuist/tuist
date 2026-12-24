defmodule TuistWeb.ProjectSettingsLiveTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use TuistTestSupport.Cases.LiveCase
  use TuistTestSupport.Cases.StubCase, dashboard_project: true
  use Mimic

  import Phoenix.LiveViewTest

  alias Tuist.Accounts
  alias Tuist.Projects
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  test "renders the project settings page", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    # When
    {:ok, lv, html} = live(conn, ~p"/#{organization.account.name}/#{project.name}/settings")

    # Then
    assert html =~ "Settings"
    assert html =~ "Default branch"
    assert html =~ "Project logo"
    refute html =~ "Run report comments"

    assert has_element?(
             lv,
             "a[href='/#{organization.account.name}/#{project.name}/settings/integrations']",
             "Integrations"
           )

    refute has_element?(lv, "#oidc-trust-policies")

    refute has_element?(
             lv,
             ~s(a[href="/#{organization.account.name}/#{project.name}/settings/authentication"])
           )
  end

  test "a member allowed to manage project settings can't delete the project", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    path = ~p"/#{organization.account.name}/#{project.name}/settings"
    {:ok, admin_view, _html} = live(conn, path)
    assert has_element?(admin_view, "#delete-project-form")

    member = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(member, organization, role: :user)
    role = organization |> Accounts.organization_roles() |> Enum.find(&(&1.preset == :user))
    {:ok, _} = Accounts.update_organization_role(role, %{permissions: ["project:admin:write" | role.permissions]})

    {:ok, view, html} = conn |> log_in_user(member) |> live(path)
    assert html =~ "Rename project"
    refute has_element?(view, "#delete-project-form")

    Process.flag(:trap_exit, true)

    assert {{%TuistWeb.Errors.UnauthorizedError{}, _}, _} =
             catch_exit(render_hook(view, "delete_project", %{"name" => project.name}))

    assert Projects.get_project_by_id(project.id)

    render_hook(admin_view, "delete_project", %{"name" => project.name})
    refute Projects.get_project_by_id(project.id)
  end

  test "groups project options under GitHub without organization connection management for Xcode and Gradle", %{
    conn: conn,
    organization: organization
  } do
    for build_system <- [:xcode, :gradle] do
      project =
        ProjectsFixtures.project_fixture(
          account_id: organization.account.id,
          build_system: build_system
        )

      {:ok, lv, html} = live(conn, ~p"/#{organization.account.name}/#{project.name}/settings/integrations")
      assert has_element?(lv, "[data-part='github-card-section']", "Run report comments")
      assert html =~ "Configure GitHub behavior for this project."
      refute html =~ "Not connected"
      refute html =~ "Manage organization integrations"

      assert has_element?(lv, "#vcs-comments-toggle[data-checked]")
      render_hook(lv, "toggle_vcs_comments", %{"checked" => false})
      assert Projects.get_project_by_id(project.id).vcs_comments_enabled == false
    end
  end

  test "persists each project's comment preference without updating another project", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    account = organization.account
    other_project = ProjectsFixtures.project_fixture(account_id: account.id)
    {:ok, lv, _html} = live(conn, ~p"/#{account.name}/#{project.name}/settings/integrations")

    assert has_element?(lv, "#vcs-comments-toggle[data-checked]")

    for _ <- 1..2 do
      render_hook(lv, "toggle_vcs_comments", %{"checked" => false, "project_id" => other_project.id})
      refute Projects.get_project_by_id(project.id).vcs_comments_enabled
      assert Projects.get_project_by_id(other_project.id).vcs_comments_enabled
    end

    {:ok, reloaded_lv, _html} = live(conn, ~p"/#{account.name}/#{project.name}/settings/integrations")
    assert has_element?(reloaded_lv, "#vcs-comments-toggle:not([data-checked])")

    render_hook(reloaded_lv, "toggle_vcs_comments", %{"checked" => true})
    assert Projects.get_project_by_id(project.id).vcs_comments_enabled
    assert has_element?(reloaded_lv, "#vcs-comments-toggle[data-checked]")
  end

  test "report publishing has no dashboard control even when enabled for the instance", %{
    conn: conn,
    organization: organization
  } do
    stub(Tuist.Environment, :network_trusted_report_publishing_enabled?, fn -> true end)

    for system <- [:xcode, :gradle, :mix, :bazel] do
      project = ProjectsFixtures.project_fixture(account: organization.account, build_system: system)
      {:ok, lv, html} = live(conn, ~p"/#{organization.account.name}/#{project.name}/settings")
      refute html =~ "Network-trusted"
      refute has_element?(lv, "button[phx-click=toggle_network_trusted_builds]")
    end
  end

  test "keeps automation management out of project settings", %{
    conn: conn,
    organization: organization
  } do
    for system <- [:xcode, :bazel, :mix, :gradle, :cargo] do
      project = ProjectsFixtures.project_fixture(account: organization.account, build_system: system)
      base = "/#{organization.account.name}/#{project.name}"

      for page <- ["/settings", "/settings/integrations", "/settings/notifications"] do
        {:ok, lv, _html} = live(conn, base <> page)

        refute has_element?(lv, "a[href='#{base}/settings/automations']", "Automations"),
               "#{system} #{page}"
      end
    end
  end

  test "hides bundle settings for Bazel projects", %{
    conn: conn,
    organization: organization
  } do
    project =
      ProjectsFixtures.project_fixture(
        account: organization.account,
        build_system: :bazel
      )

    {:ok, live_view, _html} =
      live(conn, ~p"/#{organization.account.name}/#{project.name}/settings")

    refute has_element?(live_view, "#project-settings", "Bundles")
  end

  test "handles URL parameter changes via live_patch", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    # When
    {:ok, lv, _html} = live(conn, ~p"/#{organization.account.name}/#{project.name}/settings")

    # Patch the URL with query params - this triggers handle_params
    assert render_patch(lv, ~p"/#{organization.account.name}/#{project.name}/settings?tab=general") =~
             "Settings"
  end

  test "surfaces the project's default branch", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    {:ok, _project} = Projects.update_project(project, %{default_branch: "develop"})

    {:ok, lv, html} = live(conn, ~p"/#{organization.account.name}/#{project.name}/settings")

    assert html =~ "Default branch"
    assert html =~ "develop"
    assert has_element?(lv, "#default-branch-modal")
    assert has_element?(lv, "#default-branch-form button svg.icon-tabler-pencil")
  end

  test "updates the project's default branch", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    {:ok, lv, _html} = live(conn, ~p"/#{organization.account.name}/#{project.name}/settings")

    lv
    |> form("#default-branch-form", %{"project" => %{"default_branch" => "trunk"}})
    |> render_submit()

    assert Projects.get_project_by_id(project.id).default_branch == "trunk"
  end

  test "a blank default branch does not overwrite the current one", %{
    conn: conn,
    organization: organization,
    project: project
  } do
    {:ok, lv, _html} = live(conn, ~p"/#{organization.account.name}/#{project.name}/settings")

    lv
    |> form("#default-branch-form", %{"project" => %{"default_branch" => "develop"}})
    |> render_submit()

    assert Projects.get_project_by_id(project.id).default_branch == "develop"

    html =
      lv
      |> form("#default-branch-form", %{"project" => %{"default_branch" => "  "}})
      |> render_submit()

    assert html =~ "can&#39;t be blank"
    assert Projects.get_project_by_id(project.id).default_branch == "develop"
  end

  test "sets the sandbox snapshot rebuild schedule of a project connected to GitHub", %{
    conn: conn,
    organization: organization,
    user: user
  } do
    stub(Tuist.FeatureFlags, :sandboxes_enabled?, fn _ -> true end)

    project =
      ProjectsFixtures.project_fixture(
        account_id: organization.account.id,
        vcs_connection: [repository_full_handle: "acme/app"]
      )

    {:ok, lv, _html} = live(conn, ~p"/#{organization.account.name}/#{project.name}/settings")
    assert has_element?(lv, "#sandbox-prebuilds-card-section", "acme/app")
    assert has_element?(lv, "#sandbox-prebuild-schedule-dropdown-label-portal", "Off")

    Logger.put_module_level(TuistWeb.ProjectSettingsLive, :info)
    on_exit(fn -> Logger.delete_module_level(TuistWeb.ProjectSettingsLive) end)

    log =
      ExUnit.CaptureLog.capture_log([level: :info], fn ->
        render_click(lv, "update_sandbox_prebuild_schedule", %{"interval" => "24"})
      end)

    assert Projects.get_project_by_id(project.id).sandbox_prebuild_interval_hours == 24

    assert log =~
             "projects: sandbox prebuild schedule of project #{project.id} set to every 24 hours (was off) by user #{user.id}"

    assert has_element?(lv, "#sandbox-prebuild-schedule-dropdown-label-portal", "Daily")

    render_click(lv, "update_sandbox_prebuild_schedule", %{"interval" => "5"})
    assert Projects.get_project_by_id(project.id).sandbox_prebuild_interval_hours == 24

    render_click(lv, "update_sandbox_prebuild_schedule", %{"interval" => "off"})
    assert is_nil(Projects.get_project_by_id(project.id).sandbox_prebuild_interval_hours)
  end

  test "hides the sandbox snapshot schedule without sandboxes", %{conn: conn, organization: organization} do
    stub(Tuist.FeatureFlags, :sandboxes_enabled?, fn _ -> false end)

    project =
      ProjectsFixtures.project_fixture(
        account_id: organization.account.id,
        vcs_connection: [repository_full_handle: "acme/app"]
      )

    {:ok, lv, _html} = live(conn, ~p"/#{organization.account.name}/#{project.name}/settings")
    refute has_element?(lv, "#sandbox-prebuilds-card-section")
  end

  describe "project logo" do
    test "renders the logo upload card", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      {:ok, _lv, html} = live(conn, ~p"/#{organization.account.name}/#{project.name}/settings")

      assert html =~ "Project logo"
      assert html =~ "PNG, JPEG, or WebP"
    end

    test "uploads a logo and shows the preview", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      stub(Tuist.Storage, :put_object, fn _key, _binary, :project_logos -> :ok end)

      {:ok, lv, _html} = live(conn, ~p"/#{organization.account.name}/#{project.name}/settings")

      upload =
        file_input(lv, "#upload-logo-form", :logo, [
          %{
            name: "logo.png",
            content: "png-bytes",
            type: "image/png",
            size: byte_size("png-bytes")
          }
        ])

      render_upload(upload, "logo.png")

      html =
        lv
        |> element("#upload-logo-form")
        |> render_submit()

      assert html =~ "/logo?v="
      assert Projects.get_project_by_id(project.id).logo_storage_key
    end

    test "removes the logo", %{
      conn: conn,
      organization: organization,
      project: project
    } do
      stub(Tuist.Storage, :put_object, fn _key, _binary, :project_logos -> :ok end)
      stub(Tuist.Storage, :delete_object, fn _key, :project_logos -> :ok end)

      {:ok, _} = Projects.set_project_logo(project, "bytes", "image/png")

      {:ok, lv, html} = live(conn, ~p"/#{organization.account.name}/#{project.name}/settings")
      assert html =~ "/logo?v="

      html =
        lv
        |> element("button[phx-click=\"remove_logo\"]")
        |> render_click()

      refute html =~ "/logo?v="
      assert is_nil(Projects.get_project_by_id(project.id).logo_storage_key)
    end
  end
end
