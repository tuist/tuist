defmodule TuistWeb.DashboardNavigationTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  alias Tuist.Accounts
  alias Tuist.Environment
  alias Tuist.FeatureFlags
  alias Tuist.Repo
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistWeb.DashboardNavigation

  test "viewer discovery does not advertise administrative destinations" do
    user = AccountsFixtures.user_fixture()
    organization = AccountsFixtures.organization_fixture(preload: [:account])
    :ok = Accounts.add_user_to_organization(user, organization, role: :viewer)
    project = [account_id: organization.account.id] |> ProjectsFixtures.project_fixture() |> Repo.preload(:account)
    pages = DashboardNavigation.pages(user, organization.account, project)
    paths = Enum.map(pages, & &1.path)
    assert "/#{organization.account.name}/projects" in paths
    refute Enum.any?(paths, &String.contains?(&1, ["/settings", "/billing", "/webhooks"]))
    refute "/#{organization.account.name}/cache" in paths

    owner = AccountsFixtures.user_fixture(preload: [:account])
    owner_pages = DashboardNavigation.pages(owner, owner.account, nil)
    owner_paths = Enum.map(owner_pages, & &1.path)
    settings = Enum.find(owner_pages, &(&1.path == "/#{owner.account.name}/settings"))
    assert settings.title == "Account Settings"
    assert settings.description == "Account: #{owner.account.name}"
    assert "/#{owner.account.name}/settings/authentication" in owner_paths
    assert "/#{owner.account.name}/automations/rules" in owner_paths
    assert "/#{owner.account.name}/billing" in owner_paths
  end

  test "a member is shown only the administrative pages their role opens" do
    stub(Environment, :tuist_hosted?, fn -> true end)
    stub(FeatureFlags, :organization_luft_enabled?, fn _ -> true end)
    user = AccountsFixtures.user_fixture()
    organization = AccountsFixtures.organization_fixture(preload: [:account])
    :ok = Accounts.add_user_to_organization(user, organization, role: :user)
    role = organization |> Accounts.organization_roles() |> Enum.find(&(&1.preset == :user))

    administrative =
      ~w(/webhooks /cache /billing /settings /settings/integrations /settings/authentication /settings/ai/routing)

    for {permission, expected} <- [
          {nil, []},
          {"account:organization:write", ["/settings"]},
          {"account:webhooks:write", ["/webhooks"]},
          {"account:cache_settings:write", ["/cache"]},
          {"account:billing:write", ["/billing"]},
          {"account:integrations:write", ["/settings/integrations"]},
          {"account:ai:write", ["/settings/ai/routing"]}
        ] do
      {:ok, _} = Accounts.update_organization_role(role, %{permissions: List.wrap(permission) ++ role.permissions})
      member = Accounts.get_user_by_id(user.id)
      paths = member |> DashboardNavigation.pages(organization.account, nil) |> Enum.map(& &1.path)
      shown = Enum.filter(administrative, &("/#{organization.account.name}#{&1}" in paths))
      assert {permission, shown} == {permission, expected}
    end
  end

  test "the sidebar's Settings link opens a settings page the member's role allows" do
    user = AccountsFixtures.user_fixture()
    organization = AccountsFixtures.organization_fixture(preload: [:account])
    :ok = Accounts.add_user_to_organization(user, organization, role: :user)
    role = organization |> Accounts.organization_roles() |> Enum.find(&(&1.preset == :user))
    root = "/#{organization.account.name}/settings"

    for {permissions, expected} <- [
          {[], []},
          {["account:integrations:write"], [root <> "/integrations"]},
          {["account:organization:write"], [root]},
          {["account:organization:write", "account:integrations:write"], [root]}
        ] do
      {:ok, _} = Accounts.update_organization_role(role, %{permissions: permissions ++ role.permissions})
      member = Accounts.get_user_by_id(user.id)
      sidebar = DashboardNavigation.account(member, organization.account)
      assert {permissions, for(%{title: "Settings", path: path} <- sidebar, do: path)} == {permissions, expected}

      # Search lists the same page once, under its own name.
      found =
        for %{path: path, title: title} <- DashboardNavigation.pages(member, organization.account, nil),
            path == root <> "/integrations",
            do: title

      assert found == if("account:integrations:write" in permissions, do: ["Account Integrations"], else: [])
    end
  end

  test "feature-disabled destinations are absent from the same catalog used by the sidebar" do
    user = AccountsFixtures.user_fixture(preload: [:account])
    stub(Environment, :runners_available?, fn -> false end)
    stub(FeatureFlags, :sandboxes_enabled?, fn _ -> false end)
    stub(FeatureFlags, :luft_enabled?, fn _ -> false end)
    paths = user |> DashboardNavigation.pages(user.account, nil) |> Enum.map(& &1.path)
    refute Enum.any?(paths, &String.contains?(&1, ["/runners", "/sandboxes", "/ai"]))
  end

  test "project settings respect native build-system capabilities" do
    user = AccountsFixtures.user_fixture(preload: [:account])

    for system <- [:xcode, :gradle, :bazel, :mix, :cargo, :once] do
      project =
        [account_id: user.account.id, build_system: system]
        |> ProjectsFixtures.project_fixture()
        |> Repo.preload(:account)

      pages = DashboardNavigation.pages(user, user.account, project)
      paths = Enum.map(pages, & &1.path)
      root = "/#{user.account.name}/#{project.name}/settings"
      assert root in paths
      assert Enum.find(pages, &(&1.path == root)).description == ""
      assert Enum.find(pages, &(&1.path == root)).title == "Settings"
      integrations = Enum.find(pages, &(&1.path == root <> "/integrations"))
      assert integrations.title == "Integrations"
      assert integrations.hierarchy == "Settings"
      refute Enum.any?(pages, &(String.downcase(&1.title) == String.downcase(&1.description)))
      assert (root <> "/notifications") in paths == (system == :xcode)
      refute (root <> "/automations") in paths
      assert "/#{user.account.name}/#{project.name}/remote-execution" in paths == system in [:bazel, :once]
    end
  end
end
