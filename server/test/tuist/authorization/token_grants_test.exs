defmodule Tuist.Authorization.TokenGrantsTest do
  use TuistTestSupport.Cases.DataCase, async: true

  alias Tuist.Accounts
  alias Tuist.Accounts.AccountToken
  alias Tuist.Authorization.Permissions
  alias Tuist.Authorization.TokenGrants
  alias TuistTestSupport.Fixtures.AccountsFixtures

  setup do
    admin = AccountsFixtures.user_fixture(preload: [:account])
    member = AccountsFixtures.user_fixture(preload: [:account])
    organization = AccountsFixtures.organization_fixture(creator: admin, preload: [:account])
    Accounts.add_user_to_organization(member, organization, role: :user)
    %{admin: admin, member: member, organization: organization, account: organization.account}
  end

  test "admins and personal account owners may grant every scope", %{admin: admin, member: member, account: account} do
    scopes = AccountToken.user_creatable_scopes()

    assert TokenGrants.grantable_scopes(admin, account, scopes) == scopes
    assert TokenGrants.grantable_scopes(member, member.account, scopes) == scopes
    assert TokenGrants.project_token_grantable?(admin, account)
  end

  test "a member may grant the scopes whose every use their role allows", ctx do
    withheld = AccountToken.user_creatable_scopes() -- granted(ctx, AccountToken.user_creatable_scopes())

    # With the default User role, only scopes that manage something are withheld.
    # Reading members also reads pending invitations.
    assert Enum.sort(withheld) ==
             ~w(account:audit_log:read account:members:read account:members:write account:remote_builds:write account:runners:write account:secrets:read account:secrets:write project:admin:write)

    # A project:admin:write token also creates and deletes projects.
    allow(ctx.organization, ["project:admin:write", "account:projects:create"])
    assert granted(ctx, ["project:admin:write"]) == []
    allow(ctx.organization, ["project:admin:write", "account:projects:create", "project:delete", "project:admin:read"])
    assert granted(ctx, ["project:admin:write"]) == ["project:admin:write"]

    # A write scope also reads.
    allow(ctx.organization, ["project:builds:write"])
    assert granted(ctx, ["project:builds:write"]) == []
  end

  test "the ci preset and project tokens need everything they can do", ctx do
    defaults = MapSet.to_list(Permissions.for_preset(:user))
    assert granted(ctx, ["ci"]) == ["ci"]
    assert TokenGrants.project_token_grantable?(ctx.member, ctx.account)

    allow(ctx.organization, defaults -- ["project:cache:write"])
    assert granted(ctx, ["ci", "project:builds:write"]) == ["project:builds:write"]
    refute TokenGrants.project_token_grantable?(ctx.member, ctx.account)
  end

  test "account:members:write takes an admin, because its tokens can make someone an admin", ctx do
    # The User role can never hold these five.
    never =
      ~w(account:agent_integrations:write account:authentication:write account:images:write account:luft:write account:workload_identities:write)

    allow(ctx.organization, Permissions.keys() -- never)

    assert granted(ctx, AccountToken.user_creatable_scopes()) ==
             AccountToken.user_creatable_scopes() -- ["account:members:write"]
  end

  defp granted(ctx, scopes), do: TokenGrants.grantable_scopes(ctx.member, ctx.account, scopes)

  defp allow(organization, permissions) do
    role = organization |> Accounts.organization_roles() |> Enum.find(&(&1.preset == :user))
    {:ok, _} = Accounts.update_organization_role(role, %{permissions: permissions, agent_permissions: []})
  end
end
