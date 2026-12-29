defmodule Tuist.AuthorizationTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  import Ecto.Query

  alias Tuist.Accounts
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Accounts.OrganizationRole
  alias Tuist.Authorization
  alias Tuist.Authorization.Permissions
  alias Tuist.Environment
  alias Tuist.Projects
  alias Tuist.Repo
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.BillingFixtures
  alias TuistTestSupport.Fixtures.CommandEventsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  test "can.read.account_dashboard when the account is public and the subject is anonymous" do
    # Given
    account = AccountsFixtures.organization_fixture(preload: [:account]).account
    {:ok, public_account} = Accounts.update_account_visibility(account, :public)

    # Then
    assert Authorization.authorize(:account_dashboard_read, nil, public_account) == :ok
  end

  test "cannot.read.account_dashboard when the account is private and the subject is anonymous" do
    # Given
    account = AccountsFixtures.organization_fixture(preload: [:account]).account

    # Then
    assert Authorization.authorize(:account_dashboard_read, nil, account) == {:error, :forbidden}
  end

  test "can.read.runners on a public account when the subject is not a member" do
    # A public account exposes runner state, but attaching to a running virtual
    # machine remains members-only through the separate interactive permission.
    account = AccountsFixtures.organization_fixture(preload: [:account]).account
    {:ok, public_account} = Accounts.update_account_visibility(account, :public)
    non_member = AccountsFixtures.user_fixture()

    # Then
    assert Authorization.authorize(:runners_read, nil, public_account) == :ok
    assert Authorization.authorize(:runners_read, non_member, public_account) == :ok
    assert Authorization.authorize(:account_dashboard_read, non_member, public_account) == :ok
  end

  test "can.update.account when the subject has an admin operator grant" do
    # Given — the grant only authorizes a Tuist operator (signed in with
    # Google) whose email matches the grant's subject. Operators only exist
    # on tuist-hosted instances.
    stub(Environment, :tuist_hosted?, fn -> true end)
    user = AccountsFixtures.user_fixture(email: "operator-#{System.unique_integer([:positive])}@tuist.dev")
    AccountsFixtures.oauth2_identity_fixture(user: user, provider: :google)
    account = AccountsFixtures.organization_fixture(preload: [:account]).account
    now = System.system_time(:second)

    user = %{
      user
      | operator_grant: %{
          tier: :admin,
          account_id: account.id,
          account_handle: account.name,
          sub: user.email,
          reason: "support",
          jti: "1",
          iat: now,
          exp: now + 600
        }
    }

    # When
    assert Authorization.authorize(:account_update, user, account) == :ok
  end

  test "cannot.update.account when the subject is not an admin or operator" do
    # Given
    user = AccountsFixtures.user_fixture()
    account = AccountsFixtures.organization_fixture(preload: [:account]).account

    # When
    assert Authorization.authorize(:account_update, user, account) == {:error, :forbidden}
  end

  test "can.update.account.billing when the subject is the same account being read and it's on-premise" do
    # Given
    user = AccountsFixtures.user_fixture()
    account = Accounts.get_account_from_user(user)
    stub(Environment, :tuist_hosted?, fn -> false end)

    # When
    assert Authorization.authorize(:billing_update, user, account) == {:error, :forbidden}
  end

  test "can.update.account.billing when the subject is the same account being read and it's not on-premise" do
    # Given
    user = AccountsFixtures.user_fixture()
    account = Accounts.get_account_from_user(user)
    stub(Environment, :tuist_hosted?, fn -> true end)

    # When
    assert Authorization.authorize(:billing_update, user, account) == :ok
  end

  test "can.update.account.billing when the subject is not the same account being read and it's on-premise" do
    # Given
    user = AccountsFixtures.user_fixture()
    user_two = AccountsFixtures.user_fixture()
    account_two = Accounts.get_account_from_user(user_two)
    stub(Environment, :tuist_hosted?, fn -> false end)

    # When
    assert Authorization.authorize(:billing_update, user, account_two) ==
             {:error, :forbidden}
  end

  test "can.update.account.billing when the subject is not the same account being read and it's not on-premise" do
    # Given
    user = AccountsFixtures.user_fixture()
    user_two = AccountsFixtures.user_fixture()
    account_two = Accounts.get_account_from_user(user_two)
    stub(Environment, :tuist_hosted?, fn -> true end)

    # When
    assert Authorization.authorize(:billing_update, user, account_two) ==
             {:error, :forbidden}
  end

  test "can.update.account.billing when the subject is an admin of the account being read and it's on-premise" do
    # Given
    user = AccountsFixtures.user_fixture()
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    Accounts.add_user_to_organization(user, organization, role: :admin)
    stub(Environment, :tuist_hosted?, fn -> false end)

    # When
    assert Authorization.authorize(:billing_update, user, account) == {:error, :forbidden}
  end

  test "can.update.account.billing when the subject is an admin of the account being read and it's not on-premise" do
    # Given
    user = AccountsFixtures.user_fixture()
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    Accounts.add_user_to_organization(user, organization, role: :admin)
    stub(Environment, :tuist_hosted?, fn -> true end)

    # When
    assert Authorization.authorize(:billing_update, user, account) == :ok
  end

  test "can.update.account.billing when the subject is an admin of the account being read, it's not on-premise, and the account has an open_source plan" do
    # Given
    user = AccountsFixtures.user_fixture()
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    Accounts.add_user_to_organization(user, organization, role: :admin)
    BillingFixtures.subscription_fixture(plan: :open_source, account_id: account.id)
    stub(Environment, :tuist_hosted?, fn -> true end)

    # When
    assert Authorization.authorize(:billing_update, user, account) == {:error, :forbidden}
  end

  test "can.update.account.billing when the subject is a user of the account being read and it's on-premise" do
    # Given
    user = AccountsFixtures.user_fixture()
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    Accounts.add_user_to_organization(user, organization, role: :user)
    stub(Environment, :tuist_hosted?, fn -> false end)

    # When
    assert Authorization.authorize(:billing_update, user, account) == {:error, :forbidden}
  end

  test "can.update.account.billing when the subject is a user of the account being read and it's not on-premise" do
    # Given
    user = AccountsFixtures.user_fixture()
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    Accounts.add_user_to_organization(user, organization, role: :user)
    stub(Environment, :tuist_hosted?, fn -> true end)

    # When
    assert Authorization.authorize(:billing_update, user, account) == {:error, :forbidden}
  end

  test "can.read.project.cache when the subject is the same project being read" do
    # Given
    project = ProjectsFixtures.project_fixture()

    # When
    assert Authorization.authorize(:project_cache_read, project, project) == :ok
  end

  test "can discover account cache endpoints with project cache access without gaining account cache access" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = organization.account
    project = ProjectsFixtures.project_fixture(account: account)

    subject = %AuthenticatedAccount{
      account: account,
      scopes: ["project:cache:read"],
      all_projects: false,
      project_ids: [project.id]
    }

    # When/Then
    assert Authorization.authorize(:account_cache_endpoint_read, subject, account) == :ok
    assert Authorization.authorize(:account_cache_read, subject, account) == {:error, :forbidden}
  end

  test "cannot discover account cache endpoints when project cache access has no accessible projects" do
    # Given
    account = AccountsFixtures.organization_fixture().account

    subject = %AuthenticatedAccount{
      account: account,
      scopes: ["project:cache:read"],
      all_projects: false,
      project_ids: []
    }

    # When/Then
    assert Authorization.authorize(:account_cache_endpoint_read, subject, account) == {:error, :forbidden}
  end

  test "can.read.project.cache when the subject is not the same project being read" do
    # Given
    project = ProjectsFixtures.project_fixture()
    another_project = ProjectsFixtures.project_fixture()

    # When
    assert Authorization.authorize(:project_cache_read, another_project, project) ==
             {:error, :forbidden}
  end

  test "can.create.project.cache when the subject is the same project being read" do
    # Given
    project = ProjectsFixtures.project_fixture()

    # When
    assert Authorization.authorize(:project_cache_create, project, project) == :ok
  end

  test "can.create.project.cache when the subject is not the same project being read" do
    # Given
    project = ProjectsFixtures.project_fixture()
    another_project = ProjectsFixtures.project_fixture()

    # When
    assert Authorization.authorize(:project_cache_create, another_project, project) ==
             {:error, :forbidden}
  end

  test "can.clean.project.cache when the subject is the same project being read" do
    # Given
    project = ProjectsFixtures.project_fixture()

    # When
    assert Authorization.authorize(:project_cache_clean, project, project) == :ok
  end

  test "can.clean.project.cache when the subject is not the same project being read" do
    # Given
    project = ProjectsFixtures.project_fixture()
    another_project = ProjectsFixtures.project_fixture()

    # When
    assert Authorization.authorize(:project_cache_clean, another_project, project) ==
             {:error, :forbidden}
  end

  test "can.read.project.cache when the subject is a user that belongs to the project organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    project = ProjectsFixtures.project_fixture(account_id: account.id)
    user = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(user, organization, role: :user)

    # When
    assert Authorization.authorize(:project_cache_read, user, project) == :ok
  end

  test "can.read.project.cache when the subject is a user that doesn't belong to the project organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    project = ProjectsFixtures.project_fixture(account_id: account.id)
    user = AccountsFixtures.user_fixture()

    # When
    assert Authorization.authorize(:project_cache_read, user, project) == {:error, :forbidden}
  end

  test "can.read.project.cache when the subject is a user that doesn't belong to the project organization and the project is public" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    project = ProjectsFixtures.project_fixture(account_id: account.id, visibility: :public)
    user = AccountsFixtures.user_fixture()

    # When
    assert Authorization.authorize(:project_cache_read, user, project) == :ok
  end

  test "can.create.project.cache when the subject is a user that belongs to the project organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    project = ProjectsFixtures.project_fixture(account_id: account.id)
    user = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(user, organization, role: :user)

    # When
    assert Authorization.authorize(:project_cache_create, user, project) == :ok
  end

  test "cannot.create.project.cache when the account restricts cache writes to tokens" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    {:ok, account} = Accounts.update_account(organization.account, %{cache_write_policy: :tokens_only})
    project = ProjectsFixtures.project_fixture(account: account)
    user = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(user, organization, role: :admin)

    # When
    assert Authorization.authorize(:project_cache_create, user, project) == {:error, :forbidden}
  end

  test "can.read.project.cache when the account restricts cache writes to tokens" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    {:ok, account} = Accounts.update_account(organization.account, %{cache_write_policy: :tokens_only})
    project = ProjectsFixtures.project_fixture(account: account)
    user = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(user, organization, role: :admin)

    # When
    assert Authorization.authorize(:project_cache_read, user, project) == :ok
  end

  test "can.create.project.cache when an account token has cache write scope and writes are restricted to tokens" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    {:ok, account} = Accounts.update_account(organization.account, %{cache_write_policy: :tokens_only})
    project = ProjectsFixtures.project_fixture(account: account)

    subject = %AuthenticatedAccount{
      account: account,
      scopes: ["project:cache:write"],
      all_projects: true
    }

    # When
    assert Authorization.authorize(:project_cache_create, subject, project) == :ok
  end

  test "can.create.account.cache when a CI account token writes to a token-restricted account" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    {:ok, account} = Accounts.update_account(organization.account, %{cache_write_policy: :tokens_only})

    subject = %AuthenticatedAccount{
      account: account,
      scopes: ["ci"],
      all_projects: true
    }

    # When
    assert Authorization.authorize(:account_cache_create, subject, account) == :ok
  end

  test "cannot.create.account.cache when an account token writes to another account" do
    # Given
    token_account = AccountsFixtures.organization_fixture(preload: [:account]).account
    other_account = AccountsFixtures.organization_fixture(preload: [:account]).account

    subject = %AuthenticatedAccount{account: token_account, scopes: ["account:cache:write"], all_projects: true}

    # Then
    assert Authorization.authorize(:account_cache_create, subject, token_account) == :ok
    assert Authorization.authorize(:account_cache_create, subject, other_account) == {:error, :forbidden}
  end

  test "can.create.account.cache only when the issuer of a user-issued token may write to the account" do
    # Given
    viewer = AccountsFixtures.user_fixture(preload: [:account])
    member = AccountsFixtures.user_fixture(preload: [:account])
    organization = AccountsFixtures.organization_fixture(preload: [:account])
    Accounts.add_user_to_organization(viewer, organization, role: :viewer)
    Accounts.add_user_to_organization(member, organization, role: :user)

    token_for = fn user ->
      %AuthenticatedAccount{account: user.account, issued_by: user, scopes: ["account:cache:write"], all_projects: true}
    end

    # Then
    assert Authorization.authorize(:account_cache_create, token_for.(viewer), organization.account) ==
             {:error, :forbidden}

    assert Authorization.authorize(:account_cache_create, token_for.(member), organization.account) == :ok
  end

  test "cannot.create.project.cache when a user-issued account token writes to a token-restricted account" do
    # Given
    user = AccountsFixtures.user_fixture()
    organization = AccountsFixtures.organization_fixture(creator: user)
    {:ok, account} = Accounts.update_account(organization.account, %{cache_write_policy: :tokens_only})
    project = ProjectsFixtures.project_fixture(account: account)

    subject = %AuthenticatedAccount{
      account: user.account,
      issued_by: user,
      scopes: ["project:cache:write"],
      all_projects: true
    }

    # When
    assert Authorization.authorize(:project_cache_create, subject, project) == {:error, :forbidden}
  end

  test "can.create.project.cache when the subject is a user that doesn't belong to the project organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    project = ProjectsFixtures.project_fixture(account_id: account.id)
    user = AccountsFixtures.user_fixture()

    # When
    assert Authorization.authorize(:project_cache_create, user, project) ==
             {:error, :forbidden}
  end

  test "can.clean.project.cache when the subject is a user that belongs to the project organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    project = ProjectsFixtures.project_fixture(account_id: account.id)
    user = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(user, organization, role: :user)

    # When
    assert Authorization.authorize(:project_cache_clean, user, project) == :ok
  end

  test "can.clean.project.cache when the subject is a user that doesn't belong to the project organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    project = ProjectsFixtures.project_fixture(account_id: account.id)
    user = AccountsFixtures.user_fixture()

    # When
    assert Authorization.authorize(:project_cache_clean, user, project) ==
             {:error, :forbidden}
  end

  test "can.access.project.url returns true when the project is public and the subject is nil" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    project = ProjectsFixtures.project_fixture(account_id: account.id, visibility: :public)

    # When/Then
    assert Authorization.authorize(:project_url_access, nil, project) == :ok
  end

  test "can.access.project.url returns true when the project is public and the subject is not nil" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    project = ProjectsFixtures.project_fixture(account_id: account.id, visibility: :public)
    user = AccountsFixtures.user_fixture()

    # When/Then
    assert Authorization.authorize(:project_url_access, user, project) == :ok
  end

  test "can.access.project.url returns false when the project is private and the subject is nil" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    project = ProjectsFixtures.project_fixture(account_id: account.id, visibility: :private)

    # When/Then
    assert Authorization.authorize(:project_url_access, nil, project) == {:error, :forbidden}
  end

  test "can.access.project.url returns true when the project is private and the subject is user of the organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)

    project =
      ProjectsFixtures.project_fixture(
        account_id: account.id,
        visibility: :private,
        preload: [:account]
      )

    user = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(user, organization, role: :user)

    # When/Then
    assert Authorization.authorize(:project_url_access, user, project) == :ok
  end

  test "can.access.project.url returns true when the project is private and the subject is admin of the organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)

    project =
      ProjectsFixtures.project_fixture(
        account_id: account.id,
        visibility: :private,
        preload: [:account]
      )

    user = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(user, organization, role: :admin)

    # When/Then
    assert Authorization.authorize(:project_url_access, user, project) == :ok
  end

  test "can.access.project.url returns true when the project is private and the subject doesn't belong to the organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)

    project =
      ProjectsFixtures.project_fixture(
        account_id: account.id,
        visibility: :private,
        preload: [:account]
      )

    user = AccountsFixtures.user_fixture()

    # When/Then
    assert Authorization.authorize(:project_url_access, user, project) == {:error, :forbidden}
  end

  test "publishing at any point in a membership's lifetime changes reads, never writes" do
    organization = AccountsFixtures.organization_fixture(preload: [:account])
    user = AccountsFixtures.user_fixture()
    roles = [:outside, :viewer, :user, :viewer, :outside]

    for publish_at <- 0..length(roles) do
      project = ProjectsFixtures.project_fixture(account_id: organization.account.id, visibility: :private)
      event = CommandEventsFixtures.command_event_fixture(project_id: project.id)

      Enum.reduce(Enum.with_index(roles), :outside, fn {role, step}, previous ->
        case {previous, role} do
          {:outside, :outside} -> :ok
          {:outside, _} -> :ok = Accounts.add_user_to_organization(user, organization, role: role)
          {_, :outside} -> :ok = Accounts.remove_user_from_organization(user, organization)
          _ -> {:ok, _} = Accounts.update_user_role_in_organization(user, organization, role)
        end

        if step == publish_at, do: {:ok, _} = Projects.update_project(project, %{visibility: :public})
        current = Repo.reload!(project)
        read = if role != :outside or step >= publish_at, do: :ok, else: {:error, :forbidden}
        write = if role == :user, do: :ok, else: {:error, :forbidden}
        assert Authorization.authorize(:command_event_read, user, event) == read
        assert Authorization.authorize(:project_cache_create, user, current) == write
        role
      end)
    end
  end

  test "can.read.command_event when the subject is a user that belongs to the command event's project organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    project = ProjectsFixtures.project_fixture(account_id: account.id)
    user = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(user, organization, role: :user)
    command_event = CommandEventsFixtures.command_event_fixture(project_id: project.id)

    # When
    assert Authorization.authorize(:command_event_read, user, command_event) == :ok
  end

  test "can.read.command_event when the subject is a user that doesn't belong to the command event's project organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    project = ProjectsFixtures.project_fixture(account_id: account.id)
    user = AccountsFixtures.user_fixture()
    command_event = CommandEventsFixtures.command_event_fixture(project_id: project.id)

    # When
    assert Authorization.authorize(:command_event_read, user, command_event) ==
             {:error, :forbidden}
  end

  test "can.read.command_event when the subject is a user that doesn't belong to the command event's project organization and the project's visibility is public" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    project = ProjectsFixtures.project_fixture(account_id: account.id, visibility: :public)
    user = AccountsFixtures.user_fixture()
    command_event = CommandEventsFixtures.command_event_fixture(project_id: project.id)

    # When
    assert Authorization.authorize(:command_event_read, user, command_event) == :ok
  end

  test "can.read.command_event when the subject is an anonymous user and the command event's project's visibility is private" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    project = ProjectsFixtures.project_fixture(account_id: account.id, visibility: :private)
    command_event = CommandEventsFixtures.command_event_fixture(project_id: project.id)

    # When
    assert Authorization.authorize(:command_event_read, nil, command_event) ==
             {:error, :forbidden}
  end

  test "can.read.command_event when the subject is an anonymous user and the command event's project's visibility is public" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    project = ProjectsFixtures.project_fixture(account_id: account.id, visibility: :public)
    command_event = CommandEventsFixtures.command_event_fixture(project_id: project.id)

    # When
    assert Authorization.authorize(:command_event_read, nil, command_event) == :ok
  end

  test "can.create.account.project when the subject is a user that belongs to an organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    user = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(user, organization)

    # When
    assert Authorization.authorize(:project_create, user, account) == :ok
  end

  test "can.create.account.project when the subject is a user that doesn't belong to an organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    user = AccountsFixtures.user_fixture()

    # When
    assert Authorization.authorize(:project_create, user, account) == {:error, :forbidden}
  end

  test "can.update.account.project when the subject is a user that belongs to an organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    user = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(user, organization)

    # When
    assert Authorization.authorize(:project_update, user, account) == {:error, :forbidden}
  end

  test "can.update.account.project when the subject is a user that is admin of an organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    user = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(user, organization, role: :admin)

    # When
    assert Authorization.authorize(:project_update, user, account) == :ok
  end

  test "can.update.account.project when the subject is a user that doesn't belong to an organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    user = AccountsFixtures.user_fixture()

    # When
    assert Authorization.authorize(:project_update, user, account) == {:error, :forbidden}
  end

  test "can.read.account.project when the subject is a user that belongs to an organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    user = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(user, organization)

    # When
    assert Authorization.authorize(:project_read, user, account) == :ok
  end

  test "can.read.account.project when the subject is a user that doesn't belong to an organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    user = AccountsFixtures.user_fixture()

    # When
    assert Authorization.authorize(:project_read, user, account) == {:error, :forbidden}
  end

  test "can.read.project.dashboard when the subject is a user that belongs to an organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    user = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(user, organization)
    project = ProjectsFixtures.project_fixture(account_id: account.id)

    # When
    assert Authorization.authorize(:dashboard_read, user, project) == :ok
  end

  test "can.read.project.dashboard when the subject is a user that doesn't belong to an organization" do
    # Given
    user = AccountsFixtures.user_fixture()
    project = ProjectsFixtures.project_fixture()

    # When
    assert Authorization.authorize(:dashboard_read, user, project) == {:error, :forbidden}
  end

  test "can.read.project.dashboard when the subject is a user and a project is public" do
    # Given
    user = AccountsFixtures.user_fixture()
    project = ProjectsFixtures.project_fixture(visibility: :public)

    # When
    assert Authorization.authorize(:dashboard_read, user, project) == :ok
  end

  test "can.read.project.dashboard when the subject is an anonymous user and a project is private" do
    # Given
    project = ProjectsFixtures.project_fixture(visibility: :private)

    # When
    assert Authorization.authorize(:dashboard_read, nil, project) == {:error, :forbidden}
  end

  test "can.read.project.dashboard when the subject is an anonymous user and a project is public" do
    # Given
    project = ProjectsFixtures.project_fixture(visibility: :public)

    # When
    assert Authorization.authorize(:dashboard_read, nil, project) == :ok
  end

  test "can.delete.account.project when the subject is a user that belongs to an organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    user = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(user, organization)

    # When
    assert Authorization.authorize(:project_delete, user, account) == {:error, :forbidden}
  end

  test "can.delete.account.project when the subject is a user that is admin of an organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    user = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(user, organization, role: :admin)

    # When
    assert Authorization.authorize(:project_delete, user, account) == :ok
  end

  test "can.delete.account.project when the subject is a user that doesn't belong to an organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    user = AccountsFixtures.user_fixture()

    # When
    assert Authorization.authorize(:project_delete, user, account) == {:error, :forbidden}
  end

  test "can.read.account.projects when the subject is a user that is admin of an organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    user = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(user, organization, role: :admin)

    # When
    assert Authorization.authorize(:projects_read, user, account) == :ok
  end

  test "can.read.account.projects when the subject is a user that belongs to an organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    user = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(user, organization, role: :user)

    # When
    assert Authorization.authorize(:projects_read, user, account) == :ok
  end

  test "can.read.account.projects when the subject is a user that doesn't belong to an organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    user = AccountsFixtures.user_fixture()

    # When
    assert Authorization.authorize(:projects_read, user, account) == {:error, :forbidden}
  end

  test "can.read.account.runners when the subject is a user that belongs to an organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    user = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(user, organization, role: :user)

    # When
    assert Authorization.authorize(:runners_read, user, account) == :ok
  end

  test "can.read.account.runners when the subject is a user that doesn't belong to an organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    user = AccountsFixtures.user_fixture()

    # When
    assert Authorization.authorize(:runners_read, user, account) == {:error, :forbidden}
  end

  test "can.read.account.runners when an account token has runner read scope" do
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)

    subject = %AuthenticatedAccount{
      account: account,
      scopes: ["account:runners:read"]
    }

    assert Authorization.authorize(:runners_read, subject, account) == :ok
  end

  test "can.read.account.runners when an account token has the coding-agent scope" do
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)

    subject = %AuthenticatedAccount{
      account: account,
      scopes: ["mcp"]
    }

    assert Authorization.authorize(:runners_read, subject, account) == :ok
  end

  test "cannot.read.account.runners when an account token lacks a runner read scope" do
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)

    subject = %AuthenticatedAccount{
      account: account,
      scopes: ["project:admin:read"]
    }

    assert Authorization.authorize(:runners_read, subject, account) == {:error, :forbidden}
  end

  test "cannot.read.account.runners when an account token targets another private account" do
    account = AccountsFixtures.organization_fixture(preload: [:account]).account
    other_account = AccountsFixtures.organization_fixture(preload: [:account]).account

    subject = %AuthenticatedAccount{
      account: account,
      scopes: ["account:runners:read"]
    }

    assert Authorization.authorize(:runners_read, subject, other_account) == {:error, :forbidden}
  end

  test "can.read.account.runners when an account token has runner write scope" do
    account = AccountsFixtures.organization_fixture(preload: [:account]).account
    subject = %AuthenticatedAccount{account: account, scopes: ["account:runners:write"]}

    assert Authorization.authorize(:runners_read, subject, account) == :ok
  end

  test "can.update.account.runners only when the subject is an admin of the organization" do
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    admin = AccountsFixtures.user_fixture()
    member = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(admin, organization, role: :admin)
    Accounts.add_user_to_organization(member, organization, role: :user)

    assert Authorization.authorize(:runners_update, admin, account) == :ok
    assert Authorization.authorize(:runners_update, member, account) == {:error, :forbidden}
  end

  test "can.update.account.runners when an account token has runner write scope for that account" do
    account = AccountsFixtures.organization_fixture(preload: [:account]).account
    other_account = AccountsFixtures.organization_fixture(preload: [:account]).account
    subject = %AuthenticatedAccount{account: account, scopes: ["account:runners:write"]}

    assert Authorization.authorize(:runners_update, subject, account) == :ok
    assert Authorization.authorize(:runners_update, subject, other_account) == {:error, :forbidden}

    for scopes <- [["account:runners:read"], ["mcp"]] do
      assert Authorization.authorize(:runners_update, %{subject | scopes: scopes}, account) == {:error, :forbidden}
    end
  end

  test "can.update.account.sandboxes when the user is a member of the account, but not a viewer" do
    organization = AccountsFixtures.organization_fixture(preload: [:account])
    member = AccountsFixtures.user_fixture()
    viewer = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(member, organization, role: :user)
    Accounts.add_user_to_organization(viewer, organization, role: :viewer)

    assert Authorization.authorize(:sandboxes_update, member, organization.account) == :ok
    assert Authorization.authorize(:sandboxes_write, member, organization.account) == :ok
    assert Authorization.authorize(:account_update, member, organization.account) == {:error, :forbidden}
    assert Authorization.authorize(:sandboxes_update, viewer, organization.account) == {:error, :forbidden}
  end

  test "can.use.account.sandboxes when an account token has the sandboxes write scope for that account" do
    account = AccountsFixtures.organization_fixture(preload: [:account]).account
    other_account = AccountsFixtures.organization_fixture(preload: [:account]).account
    subject = %AuthenticatedAccount{account: account, scopes: ["account:sandboxes:write"]}

    assert Authorization.authorize(:sandboxes_write, subject, account) == :ok
    assert Authorization.authorize(:sandboxes_write, subject, other_account) == {:error, :forbidden}

    for action <- [:sandboxes_read, :sandboxes_update, :account_update] do
      assert Authorization.authorize(action, subject, account) == {:error, :forbidden}
    end

    for scopes <- [["account:runners:write"], ["ci"], ["mcp"]] do
      assert Authorization.authorize(:sandboxes_write, %{subject | scopes: scopes}, account) == {:error, :forbidden}
    end
  end

  test "can.read.account.organization when the subject is a user that is admin of an organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    user = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(user, organization, role: :admin)

    # When
    assert Authorization.authorize(:organization_read, user, account) == :ok
  end

  test "can.read.account.billing when the subject is a user that belongs to the organization and it's on-premise" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    user = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(user, organization, role: :user)
    stub(Environment, :tuist_hosted?, fn -> false end)

    # When
    assert Authorization.authorize(:billing_read, user, account) == {:error, :forbidden}
  end

  test "can.read.account.billing when the subject is a user that belongs to the organization and it's not on-premise" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    user = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(user, organization, role: :user)
    stub(Environment, :tuist_hosted?, fn -> true end)

    # When
    assert Authorization.authorize(:billing_read, user, account) == {:error, :forbidden}
  end

  test "can.read.account.billing when the subject is a user that doesn't belong to an organization and it's on-premise" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    user = AccountsFixtures.user_fixture()
    stub(Environment, :tuist_hosted?, fn -> false end)

    # When
    assert Authorization.authorize(:billing_read, user, account) == {:error, :forbidden}
  end

  test "can.read.account.billing when the subject is a user that doesn't belong to an organization and it's not on-premise" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    user = AccountsFixtures.user_fixture()
    stub(Environment, :tuist_hosted?, fn -> true end)

    # When
    assert Authorization.authorize(:billing_read, user, account) == {:error, :forbidden}
  end

  test "can.read.account.billing when the subject is a user is admin of the organization and it's on-premise" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    user = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(user, organization, role: :admin)
    stub(Environment, :tuist_hosted?, fn -> false end)

    # When
    assert Authorization.authorize(:billing_read, user, account) == {:error, :forbidden}
  end

  test "can.read.account.billing when the subject is a user is admin of the organization and it's not on-premise" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    user = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(user, organization, role: :admin)
    stub(Environment, :tuist_hosted?, fn -> true end)

    # When
    assert Authorization.authorize(:billing_read, user, account) == :ok
  end

  test "can.read.account.billing when the subject is interacting with its account and it's on-premise" do
    # Given
    user = AccountsFixtures.user_fixture(preload: [:account])
    stub(Environment, :tuist_hosted?, fn -> false end)

    # When
    assert Authorization.authorize(:billing_read, user, user.account) ==
             {:error, :forbidden}
  end

  test "can.read.account.billing when the subject is interacting with its account and it's not on-premise" do
    # Given
    user = AccountsFixtures.user_fixture(preload: [:account])
    stub(Environment, :tuist_hosted?, fn -> true end)

    # When
    assert Authorization.authorize(:billing_read, user, user.account) == :ok
  end

  test "can.read.account.billing when the subject is interacting with its account and the account has an open_source subscription" do
    # Given
    user = AccountsFixtures.user_fixture(preload: [:account])

    BillingFixtures.subscription_fixture(account_id: user.account.id, plan: :open_source)

    stub(Environment, :tuist_hosted?, fn -> true end)

    # When
    assert Authorization.authorize(:billing_read, user, user.account) ==
             {:error, :forbidden}
  end

  test "can.read.account.organization when the subject is a user that belongs to an organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    user = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(user, organization, role: :user)

    # When
    assert Authorization.authorize(:organization_read, user, account) == :ok
  end

  test "can.read.account.organization when the subject is a user that doesn't belong to an organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    user = AccountsFixtures.user_fixture()

    # When
    assert Authorization.authorize(:organization_read, user, account) ==
             {:error, :forbidden}
  end

  test "can.read.account.organization when the subject is a matching account token with members read scope" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    subject = %AuthenticatedAccount{account: account, scopes: ["account:members:read"]}

    # When
    assert Authorization.authorize(:organization_read, subject, account) == :ok
  end

  test "cannot.read.account.organization when the subject is an account token for another account" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    other_account = AccountsFixtures.organization_fixture(preload: [:account]).account
    subject = %AuthenticatedAccount{account: other_account, scopes: ["account:members:read"]}

    # When
    assert Authorization.authorize(:organization_read, subject, account) ==
             {:error, :forbidden}
  end

  test "can.read.account.oragnization_usage when the subject is a user that is admin of an organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    user = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(user, organization, role: :admin)

    # When
    assert Authorization.authorize(:billing_usage_read, user, account) == :ok
  end

  test "can.read.account.oragnization_usage when the subject is a user that belongs to an organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    user = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(user, organization, role: :user)

    # When
    assert Authorization.authorize(:billing_usage_read, user, account) == :ok
  end

  test "can.read.account.oragnization_usage when the subject is a user that doesn't belong to an organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    user = AccountsFixtures.user_fixture()

    # When
    assert Authorization.authorize(:billing_usage_read, user, account) ==
             {:error, :forbidden}
  end

  test "can.update.account.organization when the subject is a user that is admin of an organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    user = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(user, organization, role: :admin)

    # When
    assert Authorization.authorize(:organization_update, user, account) == :ok
  end

  test "can.update.account.organization when the subject is a user that belongs to an organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    user = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(user, organization, role: :user)

    # When
    assert Authorization.authorize(:organization_update, user, account) ==
             {:error, :forbidden}
  end

  test "can.update.account.organization when the subject is a user that doesn't belong to an organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    user = AccountsFixtures.user_fixture()

    # When
    assert Authorization.authorize(:organization_update, user, account) ==
             {:error, :forbidden}
  end

  test "can.delete.account.organization when the subject is a user that is admin of an organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    user = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(user, organization, role: :admin)

    # When
    assert Authorization.authorize(:organization_delete, user, account) == :ok
  end

  test "can.delete.account.organization when the subject is a user that belongs to an organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    user = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(user, organization, role: :user)

    # When
    assert Authorization.authorize(:organization_delete, user, account) ==
             {:error, :forbidden}
  end

  test "can.delete.account.organization when the subject is a user that doesn't belong to an organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    user = AccountsFixtures.user_fixture()

    # When
    assert Authorization.authorize(:organization_delete, user, account) ==
             {:error, :forbidden}
  end

  test "can.create.account.invitation when the subject is a user that is admin of an organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    user = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(user, organization, role: :admin)

    # When
    assert Authorization.authorize(:invitation_create, user, account) == :ok
  end

  test "can.create.account.invitation when the subject is a user that belongs to an organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    user = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(user, organization, role: :user)

    # When
    assert Authorization.authorize(:invitation_create, user, account) ==
             {:error, :forbidden}
  end

  test "can.create.account.invitation when the subject is a user that doesn't belong to an organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    user = AccountsFixtures.user_fixture()

    # When
    assert Authorization.authorize(:invitation_create, user, account) ==
             {:error, :forbidden}
  end

  test "can.create.account.invitation when the subject is a matching account token with members write scope" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    subject = %AuthenticatedAccount{account: account, scopes: ["account:members:write"]}

    # When
    assert Authorization.authorize(:invitation_create, subject, account) == :ok
  end

  test "cannot.create.account.invitation when the subject is a matching account token with members read scope" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    subject = %AuthenticatedAccount{account: account, scopes: ["account:members:read"]}

    # When
    assert Authorization.authorize(:invitation_create, subject, account) ==
             {:error, :forbidden}
  end

  test "can.delete.account.invitation when the subject is a user that is admin of an organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    user = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(user, organization, role: :admin)

    # When
    assert Authorization.authorize(:invitation_delete, user, account) == :ok
  end

  test "can.delete.account.invitation when the subject is a user that belongs to an organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    user = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(user, organization, role: :user)

    # When
    assert Authorization.authorize(:invitation_delete, user, account) ==
             {:error, :forbidden}
  end

  test "can.delete.account.invitation when the subject is a user that doesn't belong to an organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    user = AccountsFixtures.user_fixture()

    # When
    assert Authorization.authorize(:invitation_delete, user, account) ==
             {:error, :forbidden}
  end

  test "can.delete.account.invitation when the subject is a matching account token with members write scope" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    subject = %AuthenticatedAccount{account: account, scopes: ["account:members:write"]}

    # When
    assert Authorization.authorize(:invitation_delete, subject, account) == :ok
  end

  test "can.delete.account.member when the subject is a user that is admin of an organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    user = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(user, organization, role: :admin)

    # When
    assert Authorization.authorize(:member_delete, user, account) == :ok
  end

  test "can.delete.account.member when the subject is a user that belongs to an organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    user = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(user, organization, role: :user)

    # When
    assert Authorization.authorize(:member_delete, user, account) == {:error, :forbidden}
  end

  test "can.delete.account.member when the subject is a user that doesn't belong to an organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    user = AccountsFixtures.user_fixture()

    # When
    assert Authorization.authorize(:member_delete, user, account) == {:error, :forbidden}
  end

  test "can.delete.account.member when the subject is a matching account token with members write scope" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    subject = %AuthenticatedAccount{account: account, scopes: ["account:members:write"]}

    # When
    assert Authorization.authorize(:member_delete, subject, account) == :ok
  end

  test "can.update.account.member when the subject is a user that is admin of an organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    user = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(user, organization, role: :admin)

    # When
    assert Authorization.authorize(:member_update, user, account) == :ok
  end

  test "can.update.account.member when the subject is a user that belongs to an organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    user = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(user, organization, role: :user)

    # When
    assert Authorization.authorize(:member_update, user, account) == {:error, :forbidden}
  end

  test "can.update.account.member when the subject is a user that doesn't belong to an organization" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    user = AccountsFixtures.user_fixture()

    # When
    assert Authorization.authorize(:member_update, user, account) == {:error, :forbidden}
  end

  test "can.update.account.member when the subject is a matching account token with members write scope" do
    # Given
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    subject = %AuthenticatedAccount{account: account, scopes: ["account:members:write"]}

    # When
    assert Authorization.authorize(:member_update, subject, account) == :ok
  end

  test "can.create.account.token when the subject is the same account being read" do
    # Given
    user = AccountsFixtures.user_fixture()
    account = Accounts.get_account_from_user(user)

    # When
    assert Authorization.authorize(:account_token_create, user, account) == :ok
  end

  test "can.create.account.token when the subject is not the same account being read" do
    # Given
    user = AccountsFixtures.user_fixture()
    user_two = AccountsFixtures.user_fixture()
    account_two = Accounts.get_account_from_user(user_two)

    # When
    assert Authorization.authorize(:account_token_read, user, account_two) == {:error, :forbidden}
  end

  test "can.create.account.token when the subject is an admin of the account being read" do
    # Given
    user = AccountsFixtures.user_fixture()
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    Accounts.add_user_to_organization(user, organization, role: :admin)

    # When
    assert Authorization.authorize(:account_token_create, user, account) == :ok
  end

  test "cannot.create.account.token when the subject is a user of the account being read" do
    # Given
    user = AccountsFixtures.user_fixture()
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    Accounts.add_user_to_organization(user, organization, role: :user)

    # When
    assert Authorization.authorize(:account_token_create, user, account) == {:error, :forbidden}
  end

  test "can.create.account.token when the subject does not belong to the account organization" do
    # Given
    user = AccountsFixtures.user_fixture()
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)

    # When
    assert Authorization.authorize(:account_token_create, user, account) == {:error, :forbidden}
  end

  test "can.read.account.token when the subject is not the same account being read" do
    # Given
    user = AccountsFixtures.user_fixture()
    user_two = AccountsFixtures.user_fixture()
    account_two = Accounts.get_account_from_user(user_two)

    # When
    assert Authorization.authorize(:account_token_read, user, account_two) == {:error, :forbidden}
  end

  test "can.read.account.token when the subject is an admin of the account being read" do
    # Given
    user = AccountsFixtures.user_fixture()
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    Accounts.add_user_to_organization(user, organization, role: :admin)

    # When
    assert Authorization.authorize(:account_token_read, user, account) == :ok
  end

  test "can.read.account.token when the subject is a user of the account being read" do
    # Given
    user = AccountsFixtures.user_fixture()
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    Accounts.add_user_to_organization(user, organization, role: :user)

    # When
    assert Authorization.authorize(:account_token_read, user, account) == :ok
  end

  test "can.read.account.token when the subject does not belong to the account organization" do
    # Given
    user = AccountsFixtures.user_fixture()
    account = Accounts.get_account_from_user(user)

    # When
    assert Authorization.authorize(:account_token_read, user, account) == :ok
  end

  test "can.delete.account.token when the subject is not the same account being read" do
    # Given
    user = AccountsFixtures.user_fixture()
    user_two = AccountsFixtures.user_fixture()
    account_two = Accounts.get_account_from_user(user_two)

    # When
    assert Authorization.authorize(:account_token_delete, user, account_two) ==
             {:error, :forbidden}
  end

  test "can.delete.account.token when the subject is an admin of the account being read" do
    # Given
    user = AccountsFixtures.user_fixture()
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    Accounts.add_user_to_organization(user, organization, role: :admin)

    # When
    assert Authorization.authorize(:account_token_delete, user, account) == :ok
  end

  test "can.delete.account.token when the subject is a user of the account being read" do
    # Given
    user = AccountsFixtures.user_fixture()
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    Accounts.add_user_to_organization(user, organization, role: :user)

    # When
    assert Authorization.authorize(:account_token_delete, user, account) == {:error, :forbidden}
  end

  test "can.delete.account.token when the subject does not belong to the account organization" do
    # Given
    user = AccountsFixtures.user_fixture()
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)

    # When
    assert Authorization.authorize(:account_token_delete, user, account) == {:error, :forbidden}
  end

  test "can.create.project.preview when the subject is not the same project account being created" do
    # Given
    user = AccountsFixtures.user_fixture()
    user_two = AccountsFixtures.user_fixture()
    account_two = Accounts.get_account_from_user(user_two)
    project = ProjectsFixtures.project_fixture(account_id: account_two.id)

    # When
    assert Authorization.authorize(:preview_create, user, project) == {:error, :forbidden}
  end

  test "can.create.project.preview when the subject is an admin of the project organization being created" do
    # Given
    user = AccountsFixtures.user_fixture()
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    Accounts.add_user_to_organization(user, organization, role: :admin)
    project = ProjectsFixtures.project_fixture(account_id: account.id)

    # When
    assert Authorization.authorize(:preview_create, user, project) == :ok
  end

  test "can.create.project.preview when the subject is a user of the project organization being created" do
    # Given
    user = AccountsFixtures.user_fixture()
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    Accounts.add_user_to_organization(user, organization, role: :user)
    project = ProjectsFixtures.project_fixture(account_id: account.id)

    # When
    assert Authorization.authorize(:preview_create, user, project) == :ok
  end

  test "can.create.project.preview when the subject does not belong to the project organization" do
    # Given
    user = AccountsFixtures.user_fixture()
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    project = ProjectsFixtures.project_fixture(account_id: account.id)

    # When
    assert Authorization.authorize(:preview_create, user, project) == {:error, :forbidden}
  end

  test "can.create.project.preview when the subject is the same project previews are being created for" do
    # Given
    project = ProjectsFixtures.project_fixture()

    # When
    assert Authorization.authorize(:preview_create, project, project) == :ok
  end

  test "can.create.project.preview when the subject is not the same project previews are being created for" do
    # Given
    project = ProjectsFixtures.project_fixture()
    another_project = ProjectsFixtures.project_fixture()

    # When
    assert Authorization.authorize(:preview_create, another_project, project) ==
             {:error, :forbidden}
  end

  test "can.read.project.preview when the subject is not the same project account being read" do
    # Given
    user = AccountsFixtures.user_fixture()
    user_two = AccountsFixtures.user_fixture()
    account_two = Accounts.get_account_from_user(user_two)
    project = ProjectsFixtures.project_fixture(account_id: account_two.id)

    # When
    assert Authorization.authorize(:preview_read, user, project) == {:error, :forbidden}
  end

  test "can.read.project.preview when the subject is an admin of the project organization being read" do
    # Given
    user = AccountsFixtures.user_fixture()
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    Accounts.add_user_to_organization(user, organization, role: :admin)
    project = ProjectsFixtures.project_fixture(account_id: account.id)

    # When
    assert Authorization.authorize(:preview_read, user, project) == :ok
  end

  test "can.read.project.preview when the subject is a user of the project organization being read" do
    # Given
    user = AccountsFixtures.user_fixture()
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    Accounts.add_user_to_organization(user, organization, role: :user)
    project = ProjectsFixtures.project_fixture(account_id: account.id)

    # When
    assert Authorization.authorize(:preview_read, user, project) == :ok
  end

  test "can.read.project.preview when the subject does not belong to the project organization" do
    # Given
    user = AccountsFixtures.user_fixture()
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    project = ProjectsFixtures.project_fixture(account_id: account.id)

    # When
    assert Authorization.authorize(:preview_read, user, project) == {:error, :forbidden}
  end

  test "can.read.project.preview when the subject does not belong to the project organization and the project is public" do
    # Given
    user = AccountsFixtures.user_fixture()
    project = ProjectsFixtures.project_fixture(visibility: :public)

    # When
    assert Authorization.authorize(:preview_read, user, project) == :ok
  end

  test "can.read.project.preview when the subject is anonymous and the project is public" do
    # Given
    project = ProjectsFixtures.project_fixture(visibility: :public)

    # When
    assert Authorization.authorize(:preview_read, nil, project) == :ok
  end

  test "can.update.project.settings when the subject is not the same project account being updated" do
    # Given
    user = AccountsFixtures.user_fixture()
    user_two = AccountsFixtures.user_fixture()
    account_two = Accounts.get_account_from_user(user_two)
    project = ProjectsFixtures.project_fixture(account_id: account_two.id)

    # When
    assert Authorization.authorize(:project_update, user, project) ==
             {:error, :forbidden}
  end

  test "can.update.project.settings when the subject is an admin of the project organization being updated" do
    # Given
    user = AccountsFixtures.user_fixture()
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    Accounts.add_user_to_organization(user, organization, role: :admin)
    project = ProjectsFixtures.project_fixture(account_id: account.id)

    # When
    assert Authorization.authorize(:project_update, user, project) == :ok
  end

  test "can.update.project.settings when the subject is a user of the project organizatio being updated" do
    # Given
    user = AccountsFixtures.user_fixture()
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    Accounts.add_user_to_organization(user, organization, role: :user)
    project = ProjectsFixtures.project_fixture(account_id: account.id)

    # When
    assert Authorization.authorize(:project_update, user, project) ==
             {:error, :forbidden}
  end

  test "can.update.project.settings when the subject does not belong to the project organization" do
    # Given
    user = AccountsFixtures.user_fixture()
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    project = ProjectsFixtures.project_fixture(account_id: account.id)

    # When
    assert Authorization.authorize(:project_update, user, project) ==
             {:error, :forbidden}
  end

  test "can.update.project.settings when the subject is a user-issued token whose user is an admin" do
    user = AccountsFixtures.user_fixture(preload: [:account])
    organization = AccountsFixtures.organization_fixture(creator: user)
    project = ProjectsFixtures.project_fixture(account_id: Accounts.get_account_from_organization(organization).id)

    subject = %AuthenticatedAccount{
      account: user.account,
      scopes: ["project:admin:write"],
      all_projects: true,
      issued_by: user
    }

    assert Authorization.authorize(:project_update, subject, project) == :ok
    assert Authorization.authorize(:project_delete, subject, project) == :ok
  end

  test "can.update.project.settings when the subject is a user-issued token whose user is not an admin" do
    user = AccountsFixtures.user_fixture(preload: [:account])
    organization = AccountsFixtures.organization_fixture()
    Accounts.add_user_to_organization(user, organization, role: :user)
    project = ProjectsFixtures.project_fixture(account_id: Accounts.get_account_from_organization(organization).id)

    subject = %AuthenticatedAccount{
      account: user.account,
      scopes: ["project:admin:write"],
      all_projects: true,
      issued_by: user
    }

    assert Authorization.authorize(:project_update, subject, project) == {:error, :forbidden}
    assert Authorization.authorize(:project_delete, subject, project) == {:error, :forbidden}
  end

  test "can.attach.runners.interactive when the subject is a user of the account" do
    # Given
    user = AccountsFixtures.user_fixture()
    organization = AccountsFixtures.organization_fixture()
    account = Accounts.get_account_from_organization(organization)
    Accounts.add_user_to_organization(user, organization, role: :user)

    # Then
    assert Authorization.authorize(:runners_interactive_access, user, account) == :ok
  end

  test "can.user.read.ops when the environment is :dev" do
    # Given
    stub(Environment, :dev?, fn -> true end)
    user = AccountsFixtures.user_fixture()

    # Then
    assert Authorization.authorize(:ops_read, user, :ops) == :ok
  end

  test "cannot.user.read.ops when the user is not an operator" do
    # Given
    user = AccountsFixtures.user_fixture(preload: [:account])
    stub(Accounts, :tuist_operator?, fn _ -> false end)

    # Then
    assert Authorization.authorize(:command_event_read, user, :ops) == {:error, :forbidden}
  end

  test "can.user.read.ops when the user is an operator" do
    # Given
    user = AccountsFixtures.user_fixture(preload: [:account])
    stub(Accounts, :tuist_operator?, fn _ -> true end)

    # Then
    assert Authorization.authorize(:ops_read, user, :ops) == :ok
  end

  describe "user-issued tokens" do
    setup do
      member = AccountsFixtures.user_fixture(preload: [:account])
      organization = AccountsFixtures.organization_fixture(preload: [:account])
      Accounts.add_user_to_organization(member, organization, role: :user)

      %{
        member: member,
        organization: organization,
        account: organization.account,
        project: ProjectsFixtures.project_fixture(account_id: organization.account.id)
      }
    end

    test "do only what both their scopes and the member's role allow", ctx do
      %{member: member, organization: organization, account: account, project: project} = ctx

      for {permission, scope, actions} <- [
            {"account:projects:create", "project:admin:write", project_create: account},
            {"project:admin:write", "project:admin:write", project_update: project},
            {"project:delete", "project:admin:write", project_delete: project},
            {"account:remote_builds:write", "account:remote_builds:write", project_remote_build: project,
             runners_remote_build_write: account},
            {"account:runners:write", "account:runners:write", runners_update: account},
            {"project:builds:write", "project:builds:write", build_create: project},
            {"project:tests:write", "project:tests:write", test_create: project, test_update: project},
            {"project:runs:write", "project:runs:write", run_create: project, run_update: project},
            {"project:bundles:write", "project:bundles:write", bundle_create: project},
            {"project:previews:write", "project:previews:write", preview_create: project, artifact_create: project},
            {"project:previews:delete", "project:previews:write", preview_delete: project},
            {"project:cache:write", "project:cache:write", project_cache_create: project, project_cache_clean: project},
            {"account:cache:write", "account:cache:write", account_cache_create: account},
            {"account:sandboxes:write", "account:sandboxes:write", sandboxes_write: account},
            {"account:members:write", "account:members:write", member_update: account, member_delete: account},
            {"account:invitations:write", "account:members:write", invitation_create: account,
             invitation_delete: account},
            {"account:invitations:read", "account:members:read", invitation_read: account}
          ],
          {action, object} <- actions do
        token = %AuthenticatedAccount{account: member.account, issued_by: member, scopes: [scope], all_projects: true}
        others = Permissions.keys() -- [permission]

        set_user_permissions(organization, others)
        assert {action, Authorization.authorize(action, token, object)} == {action, {:error, :forbidden}}

        set_user_permissions(organization, [permission])
        assert {action, Authorization.authorize(action, token, object)} == {action, :ok}
        assert {action, Authorization.authorize(action, %{token | scopes: []}, object)} == {action, {:error, :forbidden}}
      end
    end

    test "keep reading with a write scope after the role loses the write", ctx do
      set_user_permissions(ctx.organization, Permissions.keys() -- ["project:builds:write", "project:cache:write"])

      token = %AuthenticatedAccount{
        account: ctx.member.account,
        issued_by: ctx.member,
        scopes: ["project:builds:write", "project:cache:write"],
        all_projects: true
      }

      assert Authorization.authorize(:build_read, token, ctx.project) == :ok
      assert Authorization.authorize(:project_cache_read, token, ctx.project) == :ok
      assert Authorization.authorize(:build_create, token, ctx.project) == {:error, :forbidden}
    end

    test "follow each account's own settings", ctx do
      set_user_permissions(ctx.organization, [])
      other = AccountsFixtures.organization_fixture(preload: [:account])
      Accounts.add_user_to_organization(ctx.member, other, role: :user)

      token = %AuthenticatedAccount{
        account: ctx.member.account,
        issued_by: ctx.member,
        scopes: ["project:admin:write"],
        all_projects: true
      }

      assert Authorization.authorize(:project_create, token, ctx.account) == {:error, :forbidden}
      assert Authorization.authorize(:project_create, token, other.account) == :ok
      assert Authorization.authorize(:project_create, token, ctx.member.account) == :ok
    end

    test "limited to some projects also follow the member's role", ctx do
      token = %AuthenticatedAccount{
        account: ctx.account,
        issued_by: ctx.member,
        scopes: ["project:builds:write"],
        all_projects: false,
        project_ids: [ctx.project.id]
      }

      assert Authorization.authorize(:build_create, token, ctx.project) == :ok
      set_user_permissions(ctx.organization, Permissions.keys() -- ["project:builds:write"])
      assert Authorization.authorize(:build_create, token, ctx.project) == {:error, :forbidden}
    end

    test "account tokens have no member behind them, so the User role doesn't limit them", ctx do
      set_user_permissions(ctx.organization, [])
      token = %AuthenticatedAccount{account: ctx.account, scopes: ["ci", "project:admin:write"], all_projects: true}

      assert Authorization.authorize(:build_create, token, ctx.project) == :ok
      assert Authorization.authorize(:project_create, token, ctx.account) == :ok
    end

    defp set_user_permissions(organization, keys) do
      Repo.update_all(
        from(r in OrganizationRole, where: r.organization_id == ^organization.id and r.preset == :user),
        set: [permissions: Enum.sort(keys)]
      )
    end
  end

  test "admins hold every permission, also when their stored role lacks a newer one" do
    organization = AccountsFixtures.organization_fixture(preload: [:account])

    # As a server from before a permission existed stores a new organization.
    for {role, expected} <- [admin: :ok, user: {:error, :forbidden}] do
      member = AccountsFixtures.user_fixture()
      Accounts.add_user_to_organization(member, organization, role: role)

      Repo.update_all(from(r in OrganizationRole, where: r.organization_id == ^organization.id and r.preset == ^role),
        set: [permissions: ["account:organization:read"]]
      )

      for action <- [:account_images_update, :account_luft_update, :runners_update] do
        assert {role, action, Authorization.authorize(action, member, organization.account)} == {role, action, expected}
      end
    end
  end

  describe "run session archives" do
    setup do
      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)
      project = ProjectsFixtures.project_fixture(account_id: account.id, visibility: :public)
      %{organization: organization, account: account, project: project}
    end

    test "are not readable on a public project by anonymous visitors or other accounts' users", %{project: project} do
      outsider = AccountsFixtures.user_fixture()

      assert Authorization.authorize(:run_read, nil, project) == :ok
      assert Authorization.authorize(:run_read, outsider, project) == :ok
      assert Authorization.authorize(:run_read_session, nil, project) == {:error, :forbidden}
      assert Authorization.authorize(:run_read_session, outsider, project) == {:error, :forbidden}
    end

    test "are readable by the members who can write, and through their sign-in's tokens", %{
      organization: organization,
      account: account,
      project: project
    } do
      # A row stored when viewers could download session archives.
      Repo.update_all(from(r in OrganizationRole, where: r.organization_id == ^organization.id),
        push: [permissions: "project:runs:read_session"]
      )

      for {role, expected} <- [admin: :ok, user: :ok, viewer: {:error, :forbidden}] do
        member = AccountsFixtures.user_fixture()
        Accounts.add_user_to_organization(member, organization, role: role)

        token = %AuthenticatedAccount{
          account: account,
          scopes: ["project:runs:read", "project:runs:write"],
          all_projects: true,
          issued_by: member
        }

        assert Authorization.authorize(:run_read, member, project) == :ok
        assert Authorization.authorize(:run_read_session, member, project) == expected
        assert Authorization.authorize(:run_read_session, token, project) == expected
      end
    end

    test "are readable by the project itself and by the account's tokens that write runs", %{
      account: account,
      project: project
    } do
      other_project = ProjectsFixtures.project_fixture(visibility: :public)

      assert Authorization.authorize(:run_read_session, project, project) == :ok
      assert Authorization.authorize(:run_read_session, other_project, project) == {:error, :forbidden}

      for {scope, expected} <- [
            {"project:runs:write", :ok},
            {"ci", :ok},
            {"project:runs:read", {:error, :forbidden}},
            {"mcp", {:error, :forbidden}}
          ] do
        token = %AuthenticatedAccount{account: account, scopes: [scope], all_projects: true}
        assert Authorization.authorize(:run_read_session, token, project) == expected
      end

      other_token = %AuthenticatedAccount{
        account: AccountsFixtures.user_fixture().account,
        scopes: ["project:runs:write"],
        all_projects: true
      }

      assert Authorization.authorize(:run_read_session, other_token, project) == {:error, :forbidden}
    end
  end

  describe "viewer role" do
    setup do
      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)
      project = ProjectsFixtures.project_fixture(account_id: account.id)
      viewer = AccountsFixtures.user_fixture()
      Accounts.add_user_to_organization(viewer, organization, role: :viewer)

      %{organization: organization, account: account, project: project, viewer: viewer}
    end

    test "can read a project's tests", %{project: project, viewer: viewer} do
      assert Authorization.authorize(:test_read, viewer, project) == :ok
    end

    test "cannot update a test case, which is how test cases get quarantined", %{
      project: project,
      viewer: viewer
    } do
      assert Authorization.authorize(:test_update, viewer, project) == {:error, :forbidden}
    end

    test "can read a project's runs and builds", %{project: project, viewer: viewer} do
      assert Authorization.authorize(:run_read, viewer, project) == :ok
      assert Authorization.authorize(:build_read, viewer, project) == :ok
    end

    test "cannot create or update a project's runs", %{project: project, viewer: viewer} do
      assert Authorization.authorize(:run_create, viewer, project) == {:error, :forbidden}
      assert Authorization.authorize(:run_update, viewer, project) == {:error, :forbidden}
      assert Authorization.authorize(:build_create, viewer, project) == {:error, :forbidden}
    end

    test "can reach a private project's dashboards and URLs", %{
      account: account,
      project: project,
      viewer: viewer
    } do
      assert Authorization.authorize(:dashboard_read, viewer, project) == :ok
      assert Authorization.authorize(:project_url_access, viewer, project) == :ok
      assert Authorization.authorize(:account_dashboard_read, viewer, account) == :ok
    end

    test "can read a project's command events", %{project: project, viewer: viewer} do
      command_event = CommandEventsFixtures.command_event_fixture(project_id: project.id)

      assert Authorization.authorize(:command_event_read, viewer, command_event) == :ok
    end

    test "cannot write to the project or account cache", %{
      account: account,
      project: project,
      viewer: viewer
    } do
      assert Authorization.authorize(:project_cache_read, viewer, project) == :ok
      assert Authorization.authorize(:project_cache_create, viewer, project) == {:error, :forbidden}
      assert Authorization.authorize(:project_cache_clean, viewer, project) == {:error, :forbidden}
      assert Authorization.authorize(:account_cache_read, viewer, account) == :ok
      assert Authorization.authorize(:account_cache_create, viewer, account) == {:error, :forbidden}
    end

    test "cannot manage the project, the organization, or its members", %{
      account: account,
      project: project,
      viewer: viewer
    } do
      assert Authorization.authorize(:project_create, viewer, account) == {:error, :forbidden}
      assert Authorization.authorize(:project_update, viewer, project) == {:error, :forbidden}
      assert Authorization.authorize(:project_delete, viewer, project) == {:error, :forbidden}
      assert Authorization.authorize(:organization_update, viewer, account) == {:error, :forbidden}
      assert Authorization.authorize(:member_update, viewer, account) == {:error, :forbidden}
      assert Authorization.authorize(:member_delete, viewer, account) == {:error, :forbidden}
      assert Authorization.authorize(:invitation_create, viewer, account) == {:error, :forbidden}
      assert Authorization.authorize(:account_update, viewer, account) == {:error, :forbidden}
      assert Authorization.authorize(:account_delete, viewer, account) == {:error, :forbidden}
    end

    test "can read runner state but cannot attach an interactive shell or VNC session", %{
      account: account,
      viewer: viewer
    } do
      # Given — attaching executes commands on the running VM and reaches the
      # secrets the job was given, so it is withheld even though the runner
      # dashboards are readable.
      assert Authorization.authorize(:runners_read, viewer, account) == :ok

      assert Authorization.authorize(:runners_interactive_access, viewer, account) ==
               {:error, :forbidden}
    end

    test "cannot manage automation alerts but can read them", %{project: project, viewer: viewer} do
      assert Authorization.authorize(:automation_alert_read, viewer, project) == :ok
      assert Authorization.authorize(:automation_alert_create, viewer, project) == {:error, :forbidden}
      assert Authorization.authorize(:automation_alert_update, viewer, project) == {:error, :forbidden}
      assert Authorization.authorize(:automation_alert_delete, viewer, project) == {:error, :forbidden}
    end

    test "cannot create or delete previews but can read them", %{project: project, viewer: viewer} do
      assert Authorization.authorize(:preview_read, viewer, project) == :ok
      assert Authorization.authorize(:preview_create, viewer, project) == {:error, :forbidden}
      assert Authorization.authorize(:preview_delete, viewer, project) == {:error, :forbidden}
    end

    test "cannot reach account tokens at all", %{account: account, viewer: viewer} do
      # Given — tokens are credentials management rather than dashboard reading,
      # and granting the read half-opens the settings shell around them.
      assert Authorization.authorize(:account_token_read, viewer, account) == {:error, :forbidden}
      assert Authorization.authorize(:account_token_create, viewer, account) == {:error, :forbidden}
      assert Authorization.authorize(:account_token_delete, viewer, account) == {:error, :forbidden}
    end
  end
end
