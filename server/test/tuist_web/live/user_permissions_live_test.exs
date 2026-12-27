defmodule TuistWeb.UserPermissionsLiveTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use TuistTestSupport.Cases.LiveCase
  use Mimic

  import Ecto.Query
  import Phoenix.LiveViewTest

  alias Tuist.Accounts
  alias Tuist.Accounts.OrganizationRole
  alias Tuist.Accounts.OrganizationRoleEvent
  alias Tuist.Authorization
  alias Tuist.Authorization.Permissions
  alias Tuist.FeatureFlags
  alias Tuist.Repo
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistWeb.Errors.NotFoundError

  setup %{conn: conn} do
    admin = AccountsFixtures.user_fixture(preload: [:account])
    member = AccountsFixtures.user_fixture(preload: [:account])
    organization = AccountsFixtures.organization_fixture(creator: admin, preload: [:account])
    Accounts.add_user_to_organization(member, organization, role: :user)

    %{
      conn: conn,
      admin: admin,
      member: member,
      organization: organization,
      path: "/#{organization.account.name}/members/user-permissions"
    }
  end

  test "an admin turns a permission off for members with the User role, on the record", %{
    conn: conn,
    admin: admin,
    member: member,
    organization: organization,
    path: path
  } do
    account = organization.account
    assert Authorization.authorize(:sandboxes_write, member, account) == :ok

    {:ok, view, _html} = conn |> log_in_user(admin) |> live(path)
    toggle(view, "sandboxes-write")
    assert Authorization.authorize(:sandboxes_write, member, account) == :ok
    view |> element("#save-permissions") |> render_click()

    assert Authorization.authorize(:sandboxes_write, member, account) == {:error, :forbidden}
    assert Authorization.authorize(:sandboxes_write, admin, account) == :ok

    assert [event] =
             Repo.all(
               from(e in OrganizationRoleEvent,
                 where: e.organization_id == ^organization.id and e.event_type == :role_permissions_changed
               )
             )

    assert %{role: "user", source: :dashboard, permissions_added: [], permissions_removed: ["account:sandboxes:write"]} =
             event

    assert event.actor_user_id == admin.id
  end

  test "a member allowed to manage members can neither edit permissions nor make anyone an admin", %{
    conn: conn,
    member: member,
    organization: organization,
    path: path
  } do
    grant(organization, "account:members:write")

    {:ok, view, _html} = conn |> log_in_user(member) |> live(path)
    refute has_element?(view, "#save-permissions")
    render_click(view, "toggle", %{"switch" => "billing-manage"})
    render_click(view, "save", %{})
    refute "account:billing:write" in user_permissions(organization)

    {:ok, members, _html} = conn |> log_in_user(member) |> live("/#{organization.account.name}/members")
    render_click(members, "select-member-role", %{"member_id" => "#{member.id}", "role" => "admin"})
    render_click(members, "save-member-role", %{"member-id" => "#{member.id}"})
    assert Accounts.get_user_role_in_organization(member, organization).name == "user"
  end

  test "an admin demoted while the page is open can no longer save", %{
    conn: conn,
    admin: admin,
    organization: organization,
    path: path
  } do
    {:ok, view, _html} = conn |> log_in_user(admin) |> live(path)
    toggle(view, "billing-manage")

    other_admin = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(other_admin, organization, role: :admin)
    {:ok, _} = Accounts.update_user_role_in_organization(admin, organization, :user, may_change_admins: true)

    view |> element("#save-permissions") |> render_click()

    refute "account:billing:read" in user_permissions(organization)
    refute has_element?(view, "#save-permissions")
  end

  test "has a switch for everything beyond what Viewer holds, except what the page leaves to admins", %{
    conn: conn,
    admin: admin,
    organization: organization,
    path: path
  } do
    set_user_permissions(organization, [])
    {:ok, view, _html} = conn |> log_in_user(admin) |> live(path)

    ids =
      ~r/id="switch-([a-z-]+)"/ |> Regex.scan(render(view), capture: :all_but_first) |> List.flatten() |> Enum.uniq()

    # Turning on a switch also turns on what it requires, so skip those already on.
    for id <- ids, not has_element?(view, "#switch-#{id} [data-state=checked]"), do: toggle(view, id)
    view |> element("#save-permissions") |> render_click()

    assert MapSet.new(user_permissions(organization)) ==
             Permissions.keys()
             |> MapSet.new()
             |> MapSet.difference(Permissions.for_preset(:viewer))
             |> MapSet.difference(
               MapSet.new(
                 ~w(account:agent_integrations:write account:authentication:write account:images:write account:luft:write account:workload_identities:write)
               )
             )
  end

  test "is not available without the feature flag", %{conn: conn, admin: admin, path: path} do
    stub(FeatureFlags, :user_permissions_enabled?, fn _ -> false end)

    assert_raise NotFoundError, fn -> conn |> log_in_user(admin) |> live(path) end
  end

  defp toggle(view, id), do: view |> element("#switch-#{id} .noora-toggle") |> render_click()

  defp grant(organization, key), do: set_user_permissions(organization, [key | user_permissions(organization)])

  defp set_user_permissions(organization, keys) do
    Repo.update_all(row(organization), set: [permissions: Enum.sort(keys), agent_permissions: Enum.sort(keys)])
  end

  defp user_permissions(organization), do: organization |> row() |> select([r], r.permissions) |> Repo.one!()

  defp row(organization),
    do: from(r in OrganizationRole, where: r.organization_id == ^organization.id and r.preset == :user)
end
