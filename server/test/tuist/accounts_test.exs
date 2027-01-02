defmodule Tuist.AccountsTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use TuistTestSupport.Cases.StubCase, billing: true
  use Mimic

  import Ecto.Query
  import ExUnit.CaptureLog
  import TuistTestSupport.Fixtures.AccountsFixtures

  alias Phoenix.Socket.Broadcast
  alias Tuist.Accounts
  alias Tuist.Accounts.Account
  alias Tuist.Accounts.AccountToken
  alias Tuist.Accounts.AgentRegistration
  alias Tuist.Accounts.AgentRegistrationEvent
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Accounts.Invitation
  alias Tuist.Accounts.Organization
  alias Tuist.Accounts.OrganizationAIConnection
  alias Tuist.Accounts.OrganizationRole
  alias Tuist.Accounts.OrganizationRoleEvent
  alias Tuist.Accounts.Role
  alias Tuist.Accounts.SSHKeyRequest
  alias Tuist.Accounts.SSOLoginDomainVerification
  alias Tuist.Accounts.User
  alias Tuist.Accounts.UserMFA
  alias Tuist.Accounts.UserPasskey
  alias Tuist.Accounts.UserRole
  alias Tuist.Accounts.UserSSHKey
  alias Tuist.Accounts.UserToken
  alias Tuist.Accounts.Workers.DeleteAccountArtifactsWorker
  alias Tuist.Accounts.Workers.DeliverConfirmationInstructionsWorker
  alias Tuist.Authentication
  alias Tuist.Authorization.Permissions
  alias Tuist.Base64
  alias Tuist.Billing
  alias Tuist.CacheEndpoints
  alias Tuist.Environment
  alias Tuist.IngestRepo
  alias Tuist.Kura.Demand
  alias Tuist.Kura.Registrations
  alias Tuist.Kura.SelfHostedClients
  alias Tuist.Kura.Server
  alias Tuist.Kura.UsageEvent
  alias Tuist.Kura.Workers.ProvisionOnDemandWorker
  alias Tuist.Marketing.Attribution
  alias Tuist.Marketing.Attribution.SignupAttribution
  alias Tuist.OnceEvents.Workers.DeleteDetailsWorker
  alias Tuist.Projects
  alias Tuist.Projects.ProjectToken
  alias Tuist.Repo
  alias Tuist.Runners.Profiles, as: RunnerProfiles
  alias Tuist.Sandboxes.AmpIntegration
  alias Tuist.Sandboxes.CommandCredentials
  alias Tuist.Sandboxes.DevinIntegration
  alias Tuist.Sandboxes.ExposedPort
  alias Tuist.Sandboxes.SandboxCommand
  alias Tuist.Webhooks.WebhookEndpoint
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.AppBuildsFixtures
  alias TuistTestSupport.Fixtures.BillingFixtures
  alias TuistTestSupport.Fixtures.CommandEventsFixtures
  alias TuistTestSupport.Fixtures.KuraFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistTestSupport.Fixtures.SandboxesFixtures

  setup do
    :ok
  end

  describe "new_organizations_in_period/2" do
    test "includes the start, excludes the end, and orders organizations by creation time" do
      start_at = ~U[2026-09-10 18:00:00Z]
      end_at = ~U[2026-09-10 19:00:00Z]
      creator = AccountsFixtures.user_fixture()
      later = AccountsFixtures.organization_fixture(creator: creator, created_at: DateTime.add(start_at, 30, :minute))
      first = AccountsFixtures.organization_fixture(creator: creator, created_at: start_at)
      AccountsFixtures.organization_fixture(creator: creator, created_at: DateTime.add(start_at, -1, :second))
      at_end = AccountsFixtures.organization_fixture(creator: creator, created_at: end_at)

      assert Accounts.new_organizations_in_period(start_at, end_at) == [first, later]
      assert Accounts.new_organizations_in_period(end_at, DateTime.add(end_at, 1, :hour)) == [at_end]
    end

    test "returns an empty list when no organizations were created in the period" do
      assert Accounts.new_organizations_in_period(~U[2026-09-10 18:00:00Z], ~U[2026-09-10 19:00:00Z]) == []
    end
  end

  describe "new_users_in_period/2" do
    test "includes the start, excludes the end, and orders users by creation time" do
      start_at = ~U[2026-09-10 18:00:00Z]
      end_at = ~U[2026-09-10 19:00:00Z]
      later = AccountsFixtures.user_fixture(created_at: DateTime.add(start_at, 30, :minute))
      first = AccountsFixtures.user_fixture(created_at: start_at)
      AccountsFixtures.user_fixture(created_at: DateTime.add(start_at, -1, :second))
      at_end = AccountsFixtures.user_fixture(created_at: end_at)

      assert Enum.map(Accounts.new_users_in_period(start_at, end_at), & &1.id) == [first.id, later.id]
      assert Enum.map(Accounts.new_users_in_period(end_at, DateTime.add(end_at, 1, :hour)), & &1.id) == [at_end.id]
    end

    test "returns an empty list when no users were created in the period" do
      assert Accounts.new_users_in_period(~U[2026-09-10 18:00:00Z], ~U[2026-09-10 19:00:00Z]) == []
    end
  end

  describe "touch_last_sign_in/1" do
    test "records the first authentication" do
      # Given
      user = AccountsFixtures.user_fixture()
      assert is_nil(user.last_sign_in_at)

      # When
      got = Accounts.touch_last_sign_in(user)

      # Then
      assert got.last_sign_in_at
      assert Accounts.get_user_by_id(user.id).last_sign_in_at
    end

    test "does not write again within the throttle window" do
      # Given
      user = AccountsFixtures.user_fixture()
      %{last_sign_in_at: first} = Accounts.touch_last_sign_in(user)
      user = Accounts.get_user_by_id(user.id)

      # When
      got = Accounts.touch_last_sign_in(user)

      # Then
      assert got.last_sign_in_at == first
    end

    test "writes again once the throttle window has passed" do
      # Given
      user = AccountsFixtures.user_fixture()
      stale = NaiveDateTime.add(NaiveDateTime.utc_now(:second), -13, :hour)

      Repo.update_all(
        from(u in User, where: u.id == ^user.id),
        set: [last_sign_in_at: stale]
      )

      user = Accounts.get_user_by_id(user.id)

      # When
      got = Accounts.touch_last_sign_in(user)

      # Then
      assert NaiveDateTime.after?(got.last_sign_in_at, stale)
      assert NaiveDateTime.after?(Accounts.get_user_by_id(user.id).last_sign_in_at, stale)
    end
  end

  describe "create_customer_when_absent/1" do
    test "doesn't create the customer if it's already present" do
      # Given
      %{account: account} = AccountsFixtures.user_fixture()
      Mimic.reject(Billing, :create_customer, 1)

      # When
      got = Accounts.create_customer_when_absent(account)

      # Then
      assert got == account
    end

    test "creates the customer when it's absent" do
      # Given
      %{account: account} = AccountsFixtures.user_fixture(customer_id: nil)
      customer_id = UUIDv7.generate()
      billing_email = account.billing_email
      customer_name = account.name

      expect(Billing, :create_customer, 1, fn %{name: ^customer_name, email: ^billing_email} ->
        customer_id
      end)

      # When
      got = Accounts.create_customer_when_absent(account)

      # Then
      assert %{got | updated_at: account.updated_at} == %{account | customer_id: customer_id}
    end
  end

  describe "get_users_count/0" do
    test "returns the total number of users" do
      # Given
      AccountsFixtures.user_fixture()

      # When
      got = Accounts.get_users_count()

      # Then
      assert got == 1
    end
  end

  describe "update_account_current_month_usage/2" do
    test "updates the account usage" do
      # Given
      now = ~N[2025-05-18 15:27:00Z]
      _user = %{account: %{id: account_id}} = AccountsFixtures.user_fixture()

      # When
      got =
        Accounts.update_account_current_month_usage(
          account_id,
          %{cache_egress_megabytes: 1_500, cache_requests: 2_500},
          updated_at: now
        )

      # Then
      assert %{
               current_month_cache_egress_megabytes: 1_500,
               current_month_cache_requests: 2_500,
               current_month_remote_cache_hits_count_updated_at: ~N[2025-05-18 15:27:00]
             } = got
    end
  end

  describe "account_month_usage/1" do
    test "meters cache egress and requests from the free tier's reset onwards, with runner traffic at half" do
      now = ~U[2025-05-18 15:27:00Z]
      _user = %{account: %{id: account_id}} = AccountsFixtures.user_fixture()

      Account
      |> Repo.get!(account_id)
      |> Ecto.Changeset.change(free_tier_reset_at: ~U[2025-05-15 00:00:00Z])
      |> Repo.update!()

      for {region, bytes, requests, window_start} <- [
            {"eu-west", 9_000_000_000, 900, ~N[2025-05-10 12:00:00]},
            {"eu-west", 3_000_000_000, 300, ~N[2025-05-16 12:00:00]},
            {"scw-fr-par-runners", 2_000_000_000, 200, ~N[2025-05-17 12:00:00]}
          ] do
        IngestRepo.insert_all(UsageEvent, [
          %{
            event_id: "evt-#{System.unique_integer([:positive])}",
            account_id: account_id,
            project_id: 0,
            node_id: "kura-test",
            region: region,
            traffic_plane: "public",
            direction: "egress",
            operation: "download",
            protocol: "http",
            artifact_kind: "xcode",
            bytes: bytes,
            request_count: requests,
            window_start: window_start,
            window_seconds: 60,
            inserted_at: window_start
          }
        ])
      end

      # 3 GB since the reset, plus 2 GB served from a runner region at half
      assert %{cache_egress_megabytes: 4_000, cache_requests: 400} = Accounts.account_month_usage(account_id, now)
    end

    test "returns zero when the account has no cache usage" do
      # Given
      now = ~U[2025-05-18 15:27:00Z]
      _user = %{account: %{id: account_id}} = AccountsFixtures.user_fixture()
      _project = %{id: _project_id} = ProjectsFixtures.project_fixture(account_id: account_id)

      # When
      got = Accounts.account_month_usage(account_id, now)

      # Then
      assert %{cache_egress_megabytes: 0, cache_requests: 0} == got
    end
  end

  describe "list_accounts_with_usage_not_updated_today/1" do
    test "returns the accounts not updated today" do
      # Given
      now = ~U[2025-05-18 14:30:00Z]
      stub(DateTime, :utc_now, fn -> now end)

      _user_not_updated_today =
        %{account: %{id: account_id_from_user_not_updated_today}} =
        AccountsFixtures.user_fixture(current_month_remote_cache_hits_count_updated_at: ~U[2025-05-17 14:30:00Z])

      _user_updated_today =
        AccountsFixtures.user_fixture(current_month_remote_cache_hits_count_updated_at: ~U[2025-05-18 12:30:00Z])

      # When
      got = Accounts.list_accounts_with_usage_not_updated_today()

      # Then
      assert {[%{id: ^account_id_from_user_not_updated_today}], _flop_meta} = got
    end

    test "returns the accounts that have never been updated" do
      # Given
      now = ~U[2025-05-18 14:30:00Z]
      stub(DateTime, :utc_now, fn -> now end)

      _user_never_updated =
        %{account: %{id: account_id_from_user_never_updated}} =
        AccountsFixtures.user_fixture(current_month_remote_cache_hits_count_updated_at: nil)

      _user_updated_today =
        AccountsFixtures.user_fixture(current_month_remote_cache_hits_count_updated_at: ~U[2025-05-18 12:30:00Z])

      # When
      got = Accounts.list_accounts_with_usage_not_updated_today()

      # Then
      assert {[%{id: ^account_id_from_user_never_updated}], _flop_meta} = got
    end
  end

  describe "list_billable_customers/1" do
    test "returns only the customers with a customer_id present" do
      # Given
      first_user =
        %{account: %{customer_id: first_account_customer_id} = first_account} =
        AccountsFixtures.user_fixture(customer_id: UUIDv7.generate())

      second_user = %{account: second_account} = AccountsFixtures.user_fixture(customer_id: nil)
      first_user_project = ProjectsFixtures.project_fixture(account_id: first_account.id)
      second_user_project = ProjectsFixtures.project_fixture(account_id: second_account.id)
      today = ~U[2025-01-02 23:00:00Z]
      stub(DateTime, :utc_now, fn -> today end)

      CommandEventsFixtures.command_event_fixture(
        name: "generate",
        project_id: first_user_project.id,
        user_id: first_user.id,
        remote_cache_target_hits: ["Module"],
        remote_test_target_hits: ["ModuleTeests"],
        ran_at: ~U[2025-01-01 23:00:00Z]
      )

      CommandEventsFixtures.command_event_fixture(
        name: "generate",
        project_id: second_user_project.id,
        user_id: second_user.id,
        remote_cache_target_hits: ["Module2"],
        remote_test_target_hits: ["Module2Tests"],
        ran_at: ~U[2025-01-01 23:00:00Z]
      )

      # When
      assert [^first_account_customer_id] = Accounts.list_billable_customers()
    end

    test "includes customers with LLM token usage yesterday, even without command events" do
      # Given
      today = ~U[2025-01-02 23:00:00Z]
      stub(DateTime, :utc_now, fn -> today end)

      org = AccountsFixtures.organization_fixture()
      account = Repo.get_by!(Account, organization_id: org.id)
      account = Repo.update!(Account.billing_changeset(account, %{customer_id: UUIDv7.generate()}))

      {:ok, _} =
        Billing.create_token_usage(%{
          input_tokens: 42,
          output_tokens: 24,
          model: "gpt-4",
          feature: "qa",
          feature_resource_id: UUIDv7.generate(),
          account_id: account.id,
          timestamp: ~U[2025-01-01 10:00:00Z]
        })

      # When
      customer_ids = Accounts.list_billable_customers()

      # Then
      assert account.customer_id in customer_ids
    end

    test "includes customers with a customer_id regardless of token usage timing" do
      # Given
      today = ~U[2025-01-02 23:00:00Z]
      stub(DateTime, :utc_now, fn -> today end)

      org = AccountsFixtures.organization_fixture()
      account = Repo.get_by!(Account, organization_id: org.id)
      account = Repo.update!(Account.billing_changeset(account, %{customer_id: UUIDv7.generate()}))

      {:ok, _} =
        Billing.create_token_usage(%{
          input_tokens: 11,
          output_tokens: 22,
          model: "gpt-4",
          feature: "qa",
          feature_resource_id: UUIDv7.generate(),
          account_id: account.id,
          timestamp: ~U[2024-12-31 10:00:00Z]
        })

      # When
      customer_ids = Accounts.list_billable_customers()

      # Then
      assert account.customer_id in customer_ids
    end
  end

  describe "get_organizations_count/0" do
    test "returns the total number of users" do
      # Given
      AccountsFixtures.organization_fixture()

      # When
      got = Accounts.get_organizations_count()

      # Then
      assert got == 1
    end
  end

  describe "tuist_operator?/1" do
    setup do
      stub(Environment, :tuist_hosted?, fn -> true end)
      :ok
    end

    test "true on a self-hosted instance for a verified email in the configured operator domain (no Google check)" do
      # Self-hosted has no Tuist Google Workspace; once the instance sets the
      # operator domain, a proven address in it qualifies, with no Google
      # identity required.
      stub(Environment, :tuist_hosted?, fn -> false end)
      stub(Environment, :operator_email_domain, fn -> "example.com" end)
      stub(Environment, :operator_email_domain_configured?, fn -> true end)

      user =
        user_fixture(
          email: "selfhosted-#{System.unique_integer([:positive])}@example.com",
          email_verified_at: ~U[2026-11-01 00:00:00Z]
        )

      assert Accounts.tuist_operator?(user)
    end

    test "false on a self-hosted instance whose operator domain is left at its default" do
      stub(Environment, :tuist_hosted?, fn -> false end)
      stub(Environment, :operator_email_domain_configured?, fn -> false end)

      user =
        user_fixture(
          email: "default-#{System.unique_integer([:positive])}@tuist.dev",
          email_verified_at: ~U[2026-11-01 00:00:00Z]
        )

      refute Accounts.tuist_operator?(user)
    end

    test "false on a self-hosted instance for an auto-confirmed email that never proved its mailbox" do
      # An instance without mail confirms sign-ups without checking the
      # mailbox; such an account must not turn into an operator once the
      # domain is configured.
      stub(Environment, :tuist_hosted?, fn -> false end)
      stub(Environment, :operator_email_domain, fn -> "example.com" end)
      stub(Environment, :operator_email_domain_configured?, fn -> true end)

      user = user_fixture(email: "squatter-#{System.unique_integer([:positive])}@example.com")

      assert user.confirmed_at
      refute Accounts.tuist_operator?(user)
    end

    test "false on a self-hosted instance for a non-operator-domain email" do
      stub(Environment, :tuist_hosted?, fn -> false end)

      user =
        user_fixture(
          email: "ext-#{System.unique_integer([:positive])}@example.com",
          confirmed_at: nil
        )

      refute Accounts.tuist_operator?(user)
    end

    test "true for an operator-domain email in the operator Google Workspace" do
      # Google sign-ins never set confirmed_at; membership is proven by the
      # hosted-domain (hd) claim stored as the identity's provider_organization_id.
      user =
        user_fixture(
          email: "g-#{System.unique_integer([:positive])}@tuist.dev",
          confirmed_at: nil
        )

      oauth2_identity_fixture(user: user, provider: :google, provider_organization_id: "tuist.dev")

      assert Accounts.tuist_operator?(user)
    end

    test "false for an operator-domain email whose Google identity has no hosted domain" do
      # The historical-row case: a Google identity without a captured hd does
      # not prove Workspace membership, so it must not qualify.
      user =
        user_fixture(
          email: "nohd-#{System.unique_integer([:positive])}@tuist.dev",
          confirmed_at: nil
        )

      oauth2_identity_fixture(user: user, provider: :google, provider_organization_id: nil)

      refute Accounts.tuist_operator?(user)
    end

    test "false for an operator-domain email signed into a different Google Workspace" do
      user =
        user_fixture(
          email: "other-#{System.unique_integer([:positive])}@tuist.dev",
          confirmed_at: nil
        )

      oauth2_identity_fixture(user: user, provider: :google, provider_organization_id: "evil.example")

      refute Accounts.tuist_operator?(user)
    end

    test "false for an operator-domain email that only confirmed via the email flow" do
      user =
        user_fixture(
          email: "op-#{System.unique_integer([:positive])}@tuist.dev",
          confirmed_at: DateTime.utc_now()
        )

      refute Accounts.tuist_operator?(user)
    end

    test "false for an operator-domain email signed in with a non-Google provider" do
      user =
        user_fixture(
          email: "gh-#{System.unique_integer([:positive])}@tuist.dev",
          confirmed_at: nil
        )

      oauth2_identity_fixture(user: user, provider: :github)

      refute Accounts.tuist_operator?(user)
    end

    test "false for a non-operator-domain email in its own Google Workspace" do
      user =
        user_fixture(
          email: "ext-#{System.unique_integer([:positive])}@example.com",
          confirmed_at: nil
        )

      oauth2_identity_fixture(user: user, provider: :google, provider_organization_id: "example.com")

      refute Accounts.tuist_operator?(user)
    end
  end

  describe "organization_admin?/2" do
    test "organization_admin? returns false if the user is not an admin" do
      # Given
      user = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture()

      # When
      assert Accounts.organization_admin?(user, organization) == false
    end

    test "organization_admin? returns true if the user is the admin of the organization" do
      # Given
      user = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture()
      Accounts.add_user_to_organization(user, organization, role: :admin)

      # When
      assert Accounts.organization_admin?(user, organization) == true
    end
  end

  describe "get_organization_members/2 with SSO" do
    test "lists an SSO member with a stored viewer role only as a viewer" do
      # Given — the member both matches the organization's SSO and holds an
      # explicit viewer role.
      stub(Environment, :tuist_hosted?, fn -> true end)
      domain = unique_sso_domain()

      organization =
        AccountsFixtures.organization_fixture(
          sso_provider: :google,
          sso_organization_id: domain,
          sso_automatic_enrollment: true
        )

      user = Accounts.find_or_create_user_from_oauth2(google_oauth_identity(domain))
      :ok = Accounts.add_user_to_organization(user, organization, role: :viewer)
      {:ok, _} = Accounts.update_user_role_in_organization(user, organization, :viewer)

      # Then
      viewer_ids = Enum.map(Accounts.get_organization_members(organization, :viewer), & &1.id)
      user_ids = Enum.map(Accounts.get_organization_members(organization, :user), & &1.id)

      assert user.id in viewer_ids
      refute user.id in user_ids
    end

    test "a viewer holding a role in another organization is not also listed as a user" do
      # Given — a left join over the member's roles yields a non-matching row for
      # the unrelated organization, which would read as "no role here".
      stub(Environment, :tuist_hosted?, fn -> true end)
      domain = unique_sso_domain()

      organization =
        AccountsFixtures.organization_fixture(
          sso_provider: :google,
          sso_organization_id: domain,
          sso_automatic_enrollment: true
        )

      user = Accounts.find_or_create_user_from_oauth2(google_oauth_identity(domain))
      :ok = Accounts.add_user_to_organization(user, organization, role: :viewer)
      {:ok, _} = Accounts.update_user_role_in_organization(user, organization, :viewer)

      elsewhere = AccountsFixtures.organization_fixture()
      :ok = Accounts.add_user_to_organization(user, elsewhere, role: :user)

      # Then
      viewer_ids = Enum.map(Accounts.get_organization_members(organization, :viewer), & &1.id)
      user_ids = Enum.map(Accounts.get_organization_members(organization, :user), & &1.id)

      assert user.id in viewer_ids
      refute user.id in user_ids
    end

    test "lists nobody by enrollment role when automatic enrollment is off" do
      # Given — `organization_viewer?/2` answers false for these identities, so
      # the listing must not claim them either.
      stub(Environment, :tuist_hosted?, fn -> true end)
      domain = unique_sso_domain()

      organization =
        AccountsFixtures.organization_fixture(
          sso_provider: :google,
          sso_organization_id: domain,
          sso_automatic_enrollment: false,
          sso_default_role: "viewer"
        )

      user = Accounts.find_or_create_user_from_oauth2(google_oauth_identity(domain))
      Repo.delete_all(from(ur in UserRole, where: ur.user_id == ^user.id))

      # Then
      refute Accounts.organization_viewer?(user, organization)
      viewer_ids = Enum.map(Accounts.get_organization_members(organization, :viewer), & &1.id)
      refute user.id in viewer_ids
    end

    test "lists a role-less SSO member under the organization's enrollment role" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      domain = unique_sso_domain()

      organization =
        AccountsFixtures.organization_fixture(
          sso_provider: :google,
          sso_organization_id: domain,
          sso_automatic_enrollment: true,
          sso_default_role: "viewer"
        )

      user = Accounts.find_or_create_user_from_oauth2(google_oauth_identity(domain))
      Repo.delete_all(from(ur in UserRole, where: ur.user_id == ^user.id))

      # Then — the enrollment role decides, rather than defaulting to user.
      viewer_ids = Enum.map(Accounts.get_organization_members(organization, :viewer), & &1.id)
      user_ids = Enum.map(Accounts.get_organization_members(organization, :user), & &1.id)

      assert user.id in viewer_ids
      refute user.id in user_ids
    end
  end

  describe "organization_user?/2" do
    test "organization_user? returns false if the user is not an admin" do
      # Given
      user = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture()

      # When
      assert Accounts.organization_user?(user, organization) == false
    end

    test "organization_user? returns true if the user is user of the organization" do
      # Given
      user = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture()
      Accounts.add_user_to_organization(user, organization, role: :user)

      # When
      assert Accounts.organization_user?(user, organization) == true
    end

    test "organization_user? returns true if the user's sso matches the organization's when the sso is Google" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      provider_organization_id = unique_sso_domain("okta")
      user = user_fixture(email: unique_email("tuist.dev"))
      oauth2_identity_fixture(user: user, provider: :okta, provider_organization_id: provider_organization_id)

      organization =
        AccountsFixtures.organization_fixture(
          sso_provider: :okta,
          sso_organization_id: provider_organization_id,
          sso_automatic_enrollment: true,
          sso_login_domain: "tuist.dev",
          sso_login_domain_verified_at: ~U[2026-07-24 12:00:00Z],
          oauth2_client_id: "client-id",
          oauth2_client_secret: "client-secret"
        )

      # When
      assert Accounts.organization_user?(user, organization) == true
    end

    test "organization_user? returns true if the user's sso matches the organization's when the sso is Okta" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      domain = unique_sso_domain()

      user =
        Accounts.find_or_create_user_from_oauth2(google_oauth_identity(domain))

      organization =
        AccountsFixtures.organization_fixture(
          sso_provider: :google,
          sso_organization_id: domain,
          sso_automatic_enrollment: true
        )

      # When
      assert Accounts.organization_user?(user, organization) == true
    end

    test "organization_user? returns false for a viewer that SSO automatic enrollment would otherwise enroll" do
      # Given — the viewer role is explicit, so it must not be widened into
      # `user` by the SSO automatic-enrollment path.
      stub(Environment, :tuist_hosted?, fn -> true end)
      domain = unique_sso_domain()

      user = Accounts.find_or_create_user_from_oauth2(google_oauth_identity(domain))

      organization =
        AccountsFixtures.organization_fixture(
          sso_provider: :google,
          sso_organization_id: domain,
          sso_automatic_enrollment: true
        )

      # Mirrors what the members API does when an admin sets the role of a
      # member that SSO enrolled without ever writing a role row.
      :ok = Accounts.add_user_to_organization(user, organization, role: :viewer)

      # Then
      assert Accounts.belongs_to_sso_organization?(user, organization)
      assert Accounts.organization_viewer?(user, organization)
      refute Accounts.organization_user?(user, organization)
      refute Accounts.organization_admin?(user, organization)
      assert Accounts.belongs_to_organization?(user, organization)
    end

    test "SSO automatic enrollment writes the organization's configured role" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      domain = unique_sso_domain()

      organization =
        AccountsFixtures.organization_fixture(
          sso_provider: :google,
          sso_organization_id: domain,
          sso_automatic_enrollment: true,
          sso_default_role: "viewer"
        )

      # When — signing in is what triggers enrollment.
      user = Accounts.find_or_create_user_from_oauth2(google_oauth_identity(domain))

      # Then
      assert %{name: "viewer"} = Accounts.get_user_role_in_organization(user, organization)
    end

    test "organization_user? returns false when the organization enrolls SSO members as viewers" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      domain = unique_sso_domain()

      user = Accounts.find_or_create_user_from_oauth2(google_oauth_identity(domain))

      organization =
        AccountsFixtures.organization_fixture(
          sso_provider: :google,
          sso_organization_id: domain,
          sso_automatic_enrollment: true,
          sso_default_role: "viewer"
        )

      # Then — no role row was written, so the organization's configured
      # enrollment role is what the member resolves to.
      assert Accounts.belongs_to_sso_organization?(user, organization)
      assert Accounts.organization_viewer?(user, organization)
      refute Accounts.organization_user?(user, organization)
      assert Accounts.belongs_to_organization?(user, organization)
    end

    test "organization_user? returns false when only the SSO identity matches and automatic enrollment is disabled" do
      domain = unique_sso_domain()

      user =
        Accounts.find_or_create_user_from_oauth2(google_oauth_identity(domain))

      organization =
        AccountsFixtures.organization_fixture(
          sso_provider: :google,
          sso_organization_id: domain,
          sso_automatic_enrollment: false
        )

      assert Accounts.belongs_to_sso_organization?(user, organization)
      refute Accounts.organization_user?(user, organization)
    end

    test "organization_user? returns false if the user's sso domain matches the organization's but the providers are different" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      domain = unique_sso_domain()

      user =
        Accounts.find_or_create_user_from_oauth2(google_oauth_identity(domain))

      organization =
        AccountsFixtures.organization_fixture(
          sso_provider: :okta,
          sso_organization_id: domain,
          oauth2_client_id: "client-id",
          oauth2_client_secret: "client-secret"
        )

      # When
      assert Accounts.organization_user?(user, organization) == false
    end

    test "organization_user? returns false if the user's sso does not match the organization's when both are Google" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      user_domain = unique_sso_domain("tools")
      organization_domain = unique_sso_domain()

      user =
        Accounts.find_or_create_user_from_oauth2(google_oauth_identity(user_domain))

      organization =
        AccountsFixtures.organization_fixture(
          sso_provider: :google,
          sso_organization_id: organization_domain
        )

      # When
      assert Accounts.organization_user?(user, organization) == false
    end
  end

  describe "belongs_to_organization?/2" do
    test "returns true if the user is a user of the organization" do
      # Given
      user = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture()
      Accounts.add_user_to_organization(user, organization, role: :user)

      # When
      got = Accounts.belongs_to_organization?(user, organization)

      # Then
      assert got == true
    end

    test "returns true if the user is an admin of the organization" do
      # Given
      user = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture()
      Accounts.add_user_to_organization(user, organization, role: :admin)

      # When
      got = Accounts.belongs_to_organization?(user, organization)

      # Then
      assert got == true
    end

    test "returns true if the user's sso matches the organization's" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      domain = unique_sso_domain()

      user =
        Accounts.find_or_create_user_from_oauth2(google_oauth_identity(domain))

      organization =
        AccountsFixtures.organization_fixture(
          sso_provider: :google,
          sso_organization_id: domain,
          sso_automatic_enrollment: true
        )

      # When
      assert Accounts.belongs_to_organization?(user, organization) == true
    end

    test "returns false if the user is not an admin nor an user of the organization" do
      # Given
      user = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture()

      # When
      assert Accounts.belongs_to_organization?(user, organization) == false
    end
  end

  describe "get_user_role_in_organization/2" do
    test "returns a user role when a user is a member of an organization" do
      # Given
      user = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture()
      Accounts.add_user_to_organization(user, organization, role: :user)

      # When
      got = Accounts.get_user_role_in_organization(user, organization)

      # Then
      assert got.name == "user"
    end

    test "returns a user role when a user is an admin of an organization" do
      # Given
      user = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture()
      Accounts.add_user_to_organization(user, organization, role: :admin)

      # When
      got = Accounts.get_user_role_in_organization(user, organization)

      # Then
      assert got.name == "admin"
    end

    test "returns nil when a user does not belong to it" do
      # Given
      user = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture()

      # When
      got = Accounts.get_user_role_in_organization(user, organization)

      # Then
      assert got == nil
    end
  end

  describe "belongs_to_sso_organization?/2" do
    test "returns true if the user's sso matches the organization's" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      domain = unique_sso_domain()

      user =
        Accounts.find_or_create_user_from_oauth2(google_oauth_identity(domain))

      organization =
        AccountsFixtures.organization_fixture(
          sso_provider: :google,
          sso_organization_id: domain
        )

      # When
      got = Accounts.belongs_to_sso_organization?(user, organization)

      # Then
      assert got == true
    end

    test "returns false if the user's sso does not match the organization's" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      user_domain = unique_sso_domain("tools")
      organization_domain = unique_sso_domain()

      user =
        Accounts.find_or_create_user_from_oauth2(google_oauth_identity(user_domain))

      organization =
        AccountsFixtures.organization_fixture(
          sso_provider: :google,
          sso_organization_id: organization_domain
        )

      # When
      got = Accounts.belongs_to_sso_organization?(user, organization)

      # Then
      assert got == false
    end
  end

  describe "update_sso_configuration/3" do
    test "updates Okta SSO configuration using shared fields" do
      user = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(creator: user)

      result =
        Accounts.update_sso_configuration(organization.id, :okta, %{
          oauth2_client_id: "test_client_id",
          oauth2_client_secret: "test_secret",
          sso_organization_id: "test.okta.com",
          oauth2_authorize_url: "https://test.okta.com/oauth2/v1/authorize",
          oauth2_token_url: "https://test.okta.com/oauth2/v1/token",
          oauth2_user_info_url: "https://test.okta.com/oauth2/v1/userinfo"
        })

      assert {:ok, updated_org} = result
      assert updated_org.oauth2_client_id == "test_client_id"
      assert updated_org.sso_provider == :okta
      assert updated_org.sso_organization_id == "test.okta.com"
      assert updated_org.oauth2_encrypted_client_secret
    end

    test "encrypts the client secret when storing" do
      user = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(creator: user)
      plain_secret = "my_super_secret_key"

      {:ok, updated_org} =
        Accounts.update_sso_configuration(organization.id, :okta, %{
          oauth2_client_id: "test_client_id",
          oauth2_client_secret: plain_secret,
          sso_organization_id: "test.okta.com",
          oauth2_authorize_url: "https://test.okta.com/oauth2/v1/authorize",
          oauth2_token_url: "https://test.okta.com/oauth2/v1/token",
          oauth2_user_info_url: "https://test.okta.com/oauth2/v1/userinfo"
        })

      assert updated_org.oauth2_encrypted_client_secret
      {:ok, reloaded_org} = Accounts.get_organization_by_id(updated_org.id)
      assert reloaded_org.oauth2_encrypted_client_secret == plain_secret
    end

    test "switching to private_key_jwt keeps the stored client secret as a fallback until the key first works" do
      stub(Environment, :sso_client_assertion_private_keys, fn -> rsa_private_key_pem() end)
      user = AccountsFixtures.user_fixture()

      organization =
        AccountsFixtures.organization_fixture(
          creator: user,
          sso_provider: :okta,
          sso_organization_id: "test.okta.com",
          oauth2_client_id: "test_client_id",
          oauth2_client_secret: "old_secret"
        )

      assert {:ok, updated_org} =
               Accounts.update_sso_configuration(organization.id, :okta, %{
                 "oauth2_client_authentication_method" => "private_key_jwt"
               })

      {:ok, reloaded_org} = Accounts.get_organization_by_id(updated_org.id)
      assert reloaded_org.oauth2_client_authentication_method == :private_key_jwt

      assert {:ok, %{client_authentication: :private_key_jwt, fallback_client_secret: "old_secret"}} =
               Accounts.oauth2_config_for_organization(reloaded_org)

      assert Accounts.delete_oauth2_client_secret_after_key_sign_in(reloaded_org) == 1
      {:ok, reloaded_org} = Accounts.get_organization_by_id(updated_org.id)
      assert is_nil(reloaded_org.oauth2_encrypted_client_secret)

      assert {:ok, %{client_authentication: :private_key_jwt, fallback_client_secret: nil}} =
               Accounts.oauth2_config_for_organization(reloaded_org)
    end

    test "keeps the client secret of an organization that switched back before its key first worked" do
      stub(Environment, :sso_client_assertion_private_keys, fn -> rsa_private_key_pem() end)
      user = AccountsFixtures.user_fixture()

      organization =
        AccountsFixtures.organization_fixture(
          creator: user,
          sso_provider: :okta,
          sso_organization_id: "test.okta.com",
          oauth2_client_id: "test_client_id",
          oauth2_client_secret: "old_secret"
        )

      {:ok, switched} =
        Accounts.update_sso_configuration(organization.id, :okta, %{oauth2_client_authentication_method: :private_key_jwt})

      {:ok, _} =
        Accounts.update_sso_configuration(organization.id, :okta, %{
          oauth2_client_authentication_method: :client_secret_basic
        })

      # A sign-in that started before the admin switched back must not delete the secret.
      assert Accounts.delete_oauth2_client_secret_after_key_sign_in(switched) == 0
      {:ok, reloaded_org} = Accounts.get_organization_by_id(organization.id)

      assert {:ok, %{client_authentication: {:client_secret_basic, "old_secret"}, fallback_client_secret: nil}} =
               Accounts.oauth2_config_for_organization(reloaded_org)
    end

    test "configures private_key_jwt without a client secret" do
      stub(Environment, :sso_client_assertion_private_keys, fn -> rsa_private_key_pem() end)
      organization = AccountsFixtures.organization_fixture(creator: AccountsFixtures.user_fixture())

      assert {:ok, updated_org} =
               Accounts.update_sso_configuration(organization.id, :okta, %{
                 oauth2_client_id: "test_client_id",
                 oauth2_client_authentication_method: :private_key_jwt,
                 sso_organization_id: "test.okta.com"
               })

      assert updated_org.oauth2_client_authentication_method == :private_key_jwt
      assert is_nil(updated_org.oauth2_encrypted_client_secret)
    end

    test "rejects private_key_jwt when the server has no signing keys" do
      stub(Environment, :sso_client_assertion_private_keys, fn -> nil end)
      organization = AccountsFixtures.organization_fixture(creator: AccountsFixtures.user_fixture())

      assert {:error, changeset} =
               Accounts.update_sso_configuration(organization.id, :okta, %{
                 oauth2_client_id: "test_client_id",
                 oauth2_client_authentication_method: :private_key_jwt,
                 sso_organization_id: "test.okta.com"
               })

      assert %{oauth2_client_authentication_method: [_]} = errors_on(changeset)
    end

    test "switching back to a client secret requires one" do
      stub(Environment, :sso_client_assertion_private_keys, fn -> rsa_private_key_pem() end)
      organization = AccountsFixtures.organization_fixture(creator: AccountsFixtures.user_fixture())

      {:ok, organization} =
        Accounts.update_sso_configuration(organization.id, :okta, %{
          oauth2_client_id: "test_client_id",
          oauth2_client_authentication_method: :private_key_jwt,
          sso_organization_id: "test.okta.com"
        })

      assert {:error, changeset} =
               Accounts.update_sso_configuration(organization.id, :okta, %{
                 oauth2_client_authentication_method: :client_secret_basic
               })

      assert %{oauth2_encrypted_client_secret: ["can't be blank"]} = errors_on(changeset)
    end

    test "returns error when organization doesn't exist" do
      result =
        Accounts.update_sso_configuration(999_999, :okta, %{
          oauth2_client_id: "test_client_id"
        })

      assert result == {:error, :not_found}
    end

    test "automatically sets sso_provider" do
      user = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(creator: user, sso_provider: :google)

      {:ok, updated_org} =
        Accounts.update_sso_configuration(organization.id, :okta, %{
          oauth2_client_id: "test_client_id",
          oauth2_client_secret: "test_secret",
          sso_organization_id: "test.okta.com",
          oauth2_authorize_url: "https://test.okta.com/oauth2/v1/authorize",
          oauth2_token_url: "https://test.okta.com/oauth2/v1/token",
          oauth2_user_info_url: "https://test.okta.com/oauth2/v1/userinfo"
        })

      assert updated_org.sso_provider == :okta
    end

    test "can update partial Okta configuration" do
      user = AccountsFixtures.user_fixture()

      organization =
        AccountsFixtures.organization_fixture(
          creator: user,
          oauth2_client_id: "old_client_id",
          oauth2_client_secret: "old_secret",
          sso_organization_id: "old.okta.com",
          sso_provider: :okta
        )

      {:ok, updated_org} =
        Accounts.update_sso_configuration(organization.id, :okta, %{
          oauth2_client_id: "new_client_id"
        })

      assert updated_org.oauth2_client_id == "new_client_id"
      assert updated_org.sso_organization_id == "old.okta.com"
      assert updated_org.sso_provider == :okta
    end

    test "updates custom OAuth2 configuration for an existing organization" do
      user = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(creator: user)

      assert {:ok, updated_org} =
               Accounts.update_sso_configuration(organization.id, :oauth2, %{
                 oauth2_client_id: "test_client_id",
                 oauth2_client_secret: "test_secret",
                 oauth2_authorize_url: "https://auth.example.com/oauth2/authorize",
                 oauth2_token_url: "https://auth.example.com/oauth2/token",
                 oauth2_user_info_url: "https://auth.example.com/oauth2/userinfo",
                 sso_organization_id: "https://auth.example.com/"
               })

      assert updated_org.oauth2_client_id == "test_client_id"
      assert updated_org.oauth2_authorize_url == "https://auth.example.com/oauth2/authorize"
      assert updated_org.oauth2_token_url == "https://auth.example.com/oauth2/token"
      assert updated_org.oauth2_user_info_url == "https://auth.example.com/oauth2/userinfo"
      assert updated_org.oauth2_encrypted_client_secret
      assert updated_org.sso_provider == :oauth2
      assert updated_org.sso_organization_id == "https://auth.example.com"
    end

    test "accepts string-keyed custom provider attributes without mixing key types" do
      organization = AccountsFixtures.organization_fixture()

      assert {:ok, updated_org} =
               Accounts.update_sso_configuration(organization.id, :oauth2, %{
                 "oauth2_client_id" => "test_client_id",
                 "oauth2_client_secret" => "test_secret",
                 "oauth2_authorize_url" => "https://auth.example.com/oauth2/authorize",
                 "oauth2_token_url" => "https://auth.example.com/oauth2/token",
                 "oauth2_user_info_url" => "https://auth.example.com/oauth2/userinfo",
                 "sso_login_domain" => "Example.COM.",
                 "sso_organization_id" => "https://auth.example.com/"
               })

      assert updated_org.sso_login_domain == "example.com"
      assert updated_org.sso_organization_id == "https://auth.example.com"
    end

    test "returns error for oauth2 when organization doesn't exist" do
      result =
        Accounts.update_sso_configuration(999_999, :oauth2, %{
          oauth2_client_id: "test_client_id"
        })

      assert result == {:error, :not_found}
    end
  end

  describe "oauth2_config_for_organization/1" do
    test "returns config for a custom OAuth2 organization" do
      organization = %Organization{
        sso_provider: :oauth2,
        sso_organization_id: "https://auth.example.com",
        oauth2_client_id: "test_client_id",
        oauth2_encrypted_client_secret: "test_client_secret",
        oauth2_authorize_url: "https://auth.example.com/oauth2/authorize",
        oauth2_token_url: "https://auth.example.com/oauth2/token",
        oauth2_user_info_url: "https://auth.example.com/oauth2/userinfo"
      }

      assert {:ok, config} = Accounts.oauth2_config_for_organization(organization)

      assert config.site == "https://auth.example.com"
      assert config.provider_organization_id == "https://auth.example.com"
      assert config.client_id == "test_client_id"
      assert config.client_authentication == {:client_secret_basic, "test_client_secret"}
      assert config.authorize_url == "https://auth.example.com/oauth2/authorize"
      assert config.token_url == "https://auth.example.com/oauth2/token"
      assert config.user_info_url == "https://auth.example.com/oauth2/userinfo"
    end

    test "returns config for an Okta organization using shared fields" do
      organization = %Organization{
        sso_provider: :okta,
        sso_organization_id: "dev-example.okta.com",
        oauth2_client_id: "test_client_id",
        oauth2_encrypted_client_secret: "test_client_secret",
        oauth2_authorize_url: "https://dev-example.okta.com/oauth2/v1/authorize",
        oauth2_token_url: "https://dev-example.okta.com/oauth2/v1/token",
        oauth2_user_info_url: "https://dev-example.okta.com/oauth2/v1/userinfo"
      }

      assert {:ok, config} = Accounts.oauth2_config_for_organization(organization)

      assert config.site == "https://dev-example.okta.com"
      assert config.provider_organization_id == "dev-example.okta.com"
      assert config.client_id == "test_client_id"
      assert config.client_authentication == {:client_secret_basic, "test_client_secret"}
      assert config.authorize_url == "https://dev-example.okta.com/oauth2/v1/authorize"
      assert config.token_url == "https://dev-example.okta.com/oauth2/v1/token"
      assert config.user_info_url == "https://dev-example.okta.com/oauth2/v1/userinfo"
    end

    test "returns error for a client-secret organization without a secret" do
      organization = %Organization{
        sso_provider: :oauth2,
        sso_organization_id: "https://auth.example.com",
        oauth2_client_id: "test_client_id",
        oauth2_client_authentication_method: :client_secret_basic,
        oauth2_authorize_url: "https://auth.example.com/oauth2/authorize",
        oauth2_token_url: "https://auth.example.com/oauth2/token",
        oauth2_user_info_url: "https://auth.example.com/oauth2/userinfo"
      }

      assert {:error, :oauth2_not_configured} = Accounts.oauth2_config_for_organization(organization)
    end

    test "returns error for a non-OAuth2 organization" do
      organization = %Organization{
        sso_provider: :google,
        sso_organization_id: "example.com"
      }

      assert {:error, :oauth2_not_configured} =
               Accounts.oauth2_config_for_organization(organization)
    end
  end

  describe "get_invitation_by_id/1" do
    test "returns a given invitation" do
      # Given
      user = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(creator: user)

      {:ok, invitation} =
        Accounts.invite_user_to_organization("new@tuist.io", %{
          inviter: user,
          to: organization,
          url: fn token -> token end
        })

      # When
      got = Accounts.get_invitation_by_id(invitation.id)

      # Then
      assert got == invitation
    end
  end

  describe "get_invitation_by_invitee_email_and_organization/2" do
    test "returns a given invitation doing a case-insensitive search" do
      # Given
      user = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(creator: user)

      Accounts.invite_user_to_organization("new@tuist.io", %{
        inviter: user,
        to: AccountsFixtures.organization_fixture(creator: user),
        url: fn token -> token end
      })

      {:ok, invitation} =
        Accounts.invite_user_to_organization("new@tuist.io", %{
          inviter: user,
          to: organization,
          url: fn token -> token end
        })

      # When
      got =
        Accounts.get_invitation_by_invitee_email_and_organization(
          String.upcase("new@tuist.io"),
          organization
        )

      # Then
      assert got == invitation
    end
  end

  describe "cancel_invitation/1" do
    test "cancels an invitation" do
      # Given
      user = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(name: "tuist-org", creator: user)

      {:ok, invitation} =
        Accounts.invite_user_to_organization("new@tuist.io", %{
          inviter: user,
          to: organization,
          url: fn token -> token end
        })

      Accounts.invite_user_to_organization("new@tuist.io", %{
        inviter: user,
        to: AccountsFixtures.organization_fixture(name: "tuist-org-2", creator: user),
        url: fn token -> token end
      })

      # When
      :ok =
        Accounts.cancel_invitation(invitation)

      # Then
      assert Accounts.get_invitation_by_id(invitation.id) == nil
    end
  end

  describe "get_invitation_by_token/2" do
    test "returns the invitation with the given token" do
      # Given
      user = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(creator: user)
      invitee = AccountsFixtures.user_fixture(email: "new@tuist.io")

      {:ok, invitation} =
        Accounts.invite_user_to_organization("new@tuist.io", %{
          inviter: user,
          to: organization,
          url: fn token -> token end
        })

      # When
      {:ok, got} = Accounts.get_invitation_by_token(invitation.token, invitee)

      # Then
      assert got == Repo.preload(invitation, inviter: :account)
    end

    test "returns :not_found error when invitee email does not match" do
      # Given
      user = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(creator: user)
      invitee = AccountsFixtures.user_fixture(email: "new@tuist.io")

      {:ok, invitation} =
        Accounts.invite_user_to_organization("different@tuist.io", %{
          inviter: user,
          to: organization,
          url: fn token -> token end
        })

      # When
      got = Accounts.get_invitation_by_token(invitation.token, invitee)

      # Then
      assert got == {:error, :not_found}
    end

    test "returns :not_found when an invitation with a given token does not exist" do
      # Given
      invitee = AccountsFixtures.user_fixture(email: "new@tuist.io")

      # When
      got = Accounts.get_invitation_by_token("non-existent", invitee)

      # Then
      assert got == {:error, :not_found}
    end

    test "returns invitation when invitee email case differs from invitation email" do
      # Given
      user = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(creator: user)
      invitee = AccountsFixtures.user_fixture(email: "NEW@tuist.io")

      {:ok, invitation} =
        Accounts.invite_user_to_organization("neW@tuist.io", %{
          inviter: user,
          to: organization,
          url: fn token -> token end
        })

      # When
      {:ok, got} = Accounts.get_invitation_by_token(invitation.token, invitee)

      # Then
      assert got == Repo.preload(invitation, inviter: :account)
    end

    test "returns :expired when the invitation is older than the validity window" do
      # Given
      user = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(creator: user)
      invitee = AccountsFixtures.user_fixture(email: "new@tuist.io")

      {:ok, invitation} =
        Accounts.invite_user_to_organization("new@tuist.io", %{
          inviter: user,
          to: organization,
          url: fn token -> token end
        })

      expired_at =
        NaiveDateTime.utc_now()
        |> NaiveDateTime.add(-(Invitation.validity_days() + 1) * 24 * 60 * 60, :second)
        |> NaiveDateTime.truncate(:second)

      Repo.update_all(
        from(i in Invitation, where: i.id == ^invitation.id),
        set: [updated_at: expired_at]
      )

      # When
      got = Accounts.get_invitation_by_token(invitation.token, invitee)

      # Then
      assert got == {:error, :expired}
    end
  end

  describe "get_invitation_by_token/1" do
    test "returns :expired when the invitation is older than the validity window" do
      # Given
      user = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(creator: user)

      {:ok, invitation} =
        Accounts.invite_user_to_organization("new@tuist.io", %{
          inviter: user,
          to: organization,
          url: fn token -> token end
        })

      expired_at =
        NaiveDateTime.utc_now()
        |> NaiveDateTime.add(-(Invitation.validity_days() + 1) * 24 * 60 * 60, :second)
        |> NaiveDateTime.truncate(:second)

      Repo.update_all(
        from(i in Invitation, where: i.id == ^invitation.id),
        set: [updated_at: expired_at]
      )

      # When
      got = Accounts.get_invitation_by_token(invitation.token)

      # Then
      assert got == {:error, :expired}
    end
  end

  describe "get_pending_invitations_by_email/1" do
    test "returns invitations for the given email" do
      # Given
      user = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(creator: user)

      {:ok, invitation} =
        Accounts.invite_user_to_organization("new@tuist.io", %{
          inviter: user,
          to: organization,
          url: fn token -> token end
        })

      # When
      got = Accounts.get_pending_invitations_by_email("new@tuist.io")

      # Then
      assert [%{id: id}] = got
      assert id == invitation.id
    end

    test "orders invitations by most recent first" do
      # Given
      user = AccountsFixtures.user_fixture()

      {:ok, older} =
        Accounts.invite_user_to_organization("new@tuist.io", %{
          inviter: user,
          to: AccountsFixtures.organization_fixture(creator: user),
          url: fn token -> token end
        })

      {:ok, newer} =
        Accounts.invite_user_to_organization("new@tuist.io", %{
          inviter: user,
          to: AccountsFixtures.organization_fixture(creator: user),
          url: fn token -> token end
        })

      Repo.update_all(
        from(i in Invitation, where: i.id == ^older.id),
        set: [created_at: ~N[2026-01-01 00:00:00]]
      )

      Repo.update_all(
        from(i in Invitation, where: i.id == ^newer.id),
        set: [created_at: ~N[2026-02-01 00:00:00]]
      )

      # When
      got = Accounts.get_pending_invitations_by_email("new@tuist.io")

      # Then
      assert Enum.map(got, & &1.id) == [newer.id, older.id]
    end

    test "returns an empty list when no invitations exist for the given email" do
      # When
      got = Accounts.get_pending_invitations_by_email("nobody@tuist.io")

      # Then
      assert got == []
    end

    test "does not return invitations for other emails" do
      # Given
      user = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(creator: user)

      {:ok, _invitation} =
        Accounts.invite_user_to_organization("someone@tuist.io", %{
          inviter: user,
          to: organization,
          url: fn token -> token end
        })

      # When
      got = Accounts.get_pending_invitations_by_email("other@tuist.io")

      # Then
      assert got == []
    end

    test "does not return expired invitations" do
      # Given
      user = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(creator: user)

      {:ok, invitation} =
        Accounts.invite_user_to_organization("new@tuist.io", %{
          inviter: user,
          to: organization,
          url: fn token -> token end
        })

      expired_at =
        NaiveDateTime.utc_now()
        |> NaiveDateTime.add(-(Invitation.validity_days() + 1) * 24 * 60 * 60, :second)
        |> NaiveDateTime.truncate(:second)

      Repo.update_all(
        from(i in Invitation, where: i.id == ^invitation.id),
        set: [updated_at: expired_at]
      )

      # When
      got = Accounts.get_pending_invitations_by_email("new@tuist.io")

      # Then
      assert got == []
    end
  end

  describe "accept_invitation/1" do
    test "accepts an invitation" do
      # Given
      user = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(creator: user)
      invitee = AccountsFixtures.user_fixture(email: "new@tuist.io")

      {:ok, invitation} =
        Accounts.invite_user_to_organization("new@tuist.io", %{
          inviter: user,
          to: organization,
          url: fn token -> token end
        })

      # When
      Accounts.accept_invitation(%{
        invitation: invitation,
        invitee: invitee,
        organization: organization
      })

      # Then
      assert Enum.map(Accounts.get_organization_members(organization, :user), & &1.id) == [
               invitee.id
             ]

      assert Accounts.get_invitation_by_id(invitation.id) == nil
    end

    test "accepting a viewer invitation grants the viewer role" do
      # Given
      user = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(creator: user)
      invitee = AccountsFixtures.user_fixture(email: "viewer@tuist.io")

      {:ok, invitation} =
        Accounts.invite_user_to_organization(
          "viewer@tuist.io",
          %{inviter: user, to: organization, url: fn token -> token end},
          role: :viewer
        )

      # When
      Accounts.accept_invitation(%{
        invitation: invitation,
        invitee: invitee,
        organization: organization
      })

      # Then
      assert Accounts.organization_viewer?(invitee, organization)
      refute Accounts.organization_user?(invitee, organization)
      refute Accounts.organization_admin?(invitee, organization)

      assert Enum.map(Accounts.get_organization_members(organization, :viewer), & &1.id) == [
               invitee.id
             ]
    end

    test "does not accept an expired invitation" do
      # Given
      user = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(creator: user)
      invitee = AccountsFixtures.user_fixture(email: "new@tuist.io")

      {:ok, invitation} =
        Accounts.invite_user_to_organization("new@tuist.io", %{
          inviter: user,
          to: organization,
          url: fn token -> token end
        })

      expired_at =
        NaiveDateTime.utc_now()
        |> NaiveDateTime.add(-(Invitation.validity_days() + 1) * 24 * 60 * 60, :second)
        |> NaiveDateTime.truncate(:second)

      Repo.update_all(
        from(i in Invitation, where: i.id == ^invitation.id),
        set: [updated_at: expired_at]
      )

      # When
      got =
        Accounts.accept_invitation(%{
          invitation: invitation,
          invitee: invitee,
          organization: organization
        })

      # Then
      assert got == {:error, :expired}
      refute Accounts.organization_user?(invitee, organization)
      assert Accounts.get_invitation_by_id(invitation.id)
    end

    test "does not accept an invitation whose token was refreshed" do
      # Given
      user = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(creator: user)
      invitee = AccountsFixtures.user_fixture(email: "new@tuist.io")

      {:ok, invitation} =
        Accounts.invite_user_to_organization(
          "new@tuist.io",
          %{inviter: user, to: organization, url: fn token -> token end},
          token: "old-token"
        )

      {:ok, _resent_invitation} =
        Accounts.resend_invitation(
          invitation,
          %{url: fn token -> "/auth/invitations/#{token}" end, inviter: user},
          token: "new-token"
        )

      # When
      got =
        Accounts.accept_invitation(%{
          invitation: invitation,
          invitee: invitee,
          organization: organization
        })

      # Then
      assert got == {:error, :not_found}
      refute Accounts.organization_user?(invitee, organization)
    end

    test "records who granted the role, not the invitee accepting it" do
      # Given
      %{inviter: inviter, invitee: invitee, organization: organization} = accept = admin_invitation()

      # When
      {:ok, _} = accept |> Map.delete(:inviter) |> Accounts.accept_invitation()

      # Then
      assert Accounts.organization_admin?(invitee, organization)

      event = Repo.get_by!(OrganizationRoleEvent, organization_id: organization.id, member_user_id: invitee.id)
      assert {event.event_type, event.source, event.role} == {:member_added, :invitation, "admin"}
      assert event.actor_user_id == inviter.id
    end

    for role <- [:admin, :user, :viewer] do
      test "refuses an invitation (#{role}) once its inviter may not send it, until an admin resends it" do
        # Given
        %{inviter: inviter, invitee: invitee, organization: organization, admin: admin} =
          accept = admin_invitation(role: unquote(role))

        {:ok, _} = Accounts.update_user_role_in_organization(inviter, organization, :user, may_change_admins: true)

        # When
        got = Accounts.accept_invitation(accept)

        # Then
        assert got == {:error, :inviter_not_authorized}
        refute Accounts.belongs_to_organization?(invitee, organization)

        # When
        {:ok, resent} = Accounts.resend_invitation(accept.invitation, %{url: & &1, inviter: admin})
        {:ok, _} = Accounts.accept_invitation(%{accept | invitation: resent})

        # Then
        assert %{name: unquote(to_string(role))} = Accounts.get_user_role_in_organization(invitee, organization)
        event = Repo.get_by!(OrganizationRoleEvent, organization_id: organization.id, member_user_id: invitee.id)
        assert event.actor_user_id == admin.id
      end

      test "a removed member can't come back through an invitation (#{role}) they sent" do
        # Given
        %{inviter: inviter, invitee: invitee, organization: organization, admin: admin} =
          accept = admin_invitation(role: unquote(role))

        :ok = Accounts.remove_user_from_organization(inviter, organization, actor: admin, may_change_admins: true)

        # When
        got = Accounts.accept_invitation(accept)

        # Then
        assert got == {:error, :not_found}
        refute Accounts.belongs_to_organization?(invitee, organization)
      end

      test "refuses an invitation (#{role}) left by someone who is no longer a member" do
        # Given
        %{invitee: invitee, organization: organization} = accept = admin_invitation(role: unquote(role))
        former_member = AccountsFixtures.user_fixture()
        accept.invitation |> Ecto.Changeset.change(inviter_id: former_member.id) |> Repo.update!()

        # When
        got = Accounts.accept_invitation(accept)

        # Then
        assert got == {:error, :inviter_not_authorized}
        refute Accounts.belongs_to_organization?(invitee, organization)
      end
    end

    test "accepts a user invitation, but no admin one, while the User role lets its inviter invite people" do
      # Given
      %{inviter: inviter, invitee: invitee, organization: organization} = accept = admin_invitation(role: :user)
      role = organization |> Accounts.organization_roles() |> Enum.find(&(&1.preset == :user))
      {:ok, _} = Accounts.update_organization_role(role, %{permissions: ["account:invitations:write" | role.permissions]})
      {:ok, _} = Accounts.update_user_role_in_organization(inviter, organization, :user, may_change_admins: true)
      other_invitee = AccountsFixtures.user_fixture()

      {:ok, admin_invitation} =
        Accounts.invite_user_to_organization(other_invitee.email, %{inviter: inviter, to: organization, url: & &1},
          role: :admin
        )

      # When / Then
      {:ok, _} = Accounts.accept_invitation(accept)
      assert Accounts.organization_user?(invitee, organization)

      assert {:error, :inviter_not_authorized} =
               Accounts.accept_invitation(%{accept | invitation: admin_invitation, invitee: other_invitee})
    end

    test "accepts an invitation from the organization's owner, whatever role they hold" do
      # Given
      owner = AccountsFixtures.user_fixture()
      invitee = AccountsFixtures.user_fixture()
      {:ok, organization} = Accounts.get_organization_by_id(owner.account.organization_id)
      Repo.delete_all(from(r in Role, where: r.resource_type == "Organization" and r.resource_id == ^organization.id))

      {:ok, invitation} =
        Accounts.invite_user_to_organization(invitee.email, %{inviter: owner, to: organization, url: & &1})

      # When
      {:ok, _} = Accounts.accept_invitation(%{invitation: invitation, invitee: invitee, organization: organization})

      # Then
      assert Accounts.organization_user?(invitee, organization)
    end

    test "only the current recipient can accept a reissued invitation, once, in its own organization" do
      accept = admin_invitation()
      other = organization_fixture(creator: accept.inviter)
      assert {:error, :not_found} = Accounts.accept_invitation(%{accept | organization: other})
      refute Accounts.belongs_to_organization?(accept.invitee, other)

      {:ok, resent} = Accounts.resend_invitation(accept.invitation, %{url: & &1, inviter: accept.admin})
      assert {:error, :not_found} = Accounts.accept_invitation(accept)
      assert {:error, :not_found} = Accounts.decline_invitation(accept)
      assert {:error, %Ecto.Changeset{}} = Accounts.delete_invitation(accept)

      assert {:error, %Ecto.Changeset{}} =
               Accounts.resend_invitation(accept.invitation, %{url: & &1, inviter: accept.admin})

      current = %{accept | invitation: resent}
      assert {:ok, _} = Accounts.accept_invitation(current)
      assert {:error, :not_found} = Accounts.accept_invitation(current)
      assert {:error, %Ecto.Changeset{}} = Accounts.resend_invitation(resent, %{url: & &1, inviter: accept.admin})
    end

    test "a change of mailbox invalidates a pending acceptance" do
      accept = admin_invitation()
      accept.invitee |> Ecto.Changeset.change(email: "changed@example.org") |> Repo.update!()
      assert {:error, :not_found} = Accounts.accept_invitation(accept)
      assert {:error, :not_found} = Accounts.decline_invitation(accept)
      refute Accounts.belongs_to_organization?(accept.invitee, accept.organization)
      assert Repo.get(Invitation, accept.invitation.id)
    end

    defp admin_invitation(opts \\ []) do
      admin = AccountsFixtures.user_fixture()
      inviter = AccountsFixtures.user_fixture()
      invitee = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(creator: admin)
      Accounts.add_user_to_organization(inviter, organization, role: :admin)

      {:ok, invitation} =
        Accounts.invite_user_to_organization(invitee.email, %{inviter: inviter, to: organization, url: & &1},
          role: Keyword.get(opts, :role, :admin)
        )

      %{admin: admin, inviter: inviter, invitee: invitee, organization: organization, invitation: invitation}
    end
  end

  describe "invite_user_to_organization/2" do
    setup do
      stub(Environment, :mailing_from_address, fn -> "noreply@tuist.dev" end)
      :ok
    end

    test "creates an invitation" do
      # Given
      user = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture()

      # When
      invitation =
        Accounts.invite_user_to_organization(
          "test@tuist.io",
          %{inviter: user, to: organization, url: fn token -> token end},
          token: "token"
        )

      # Then
      assert {:ok, invitation} = invitation
      assert invitation.token == "token"
      assert invitation.invitee_email == "test@tuist.io"
      assert invitation.inviter_type == "User"
      assert invitation.organization_id == organization.id
    end

    test "rejects a duplicate invitation before charging the email quota" do
      stub(Environment, :mail_configured?, fn -> true end)
      user = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(creator: user)
      opts = %{inviter: user, to: organization, url: fn token -> token end}
      email = "duplicate-#{user.id}@tuist.io"

      {:ok, _} = Accounts.invite_user_to_organization(email, opts)

      assert {:error, changeset} = Accounts.invite_user_to_organization(email, opts)
      assert {"has already been taken", _} = changeset.errors[:invitee_email]
    end

    test "defaults the invited role to user and records an explicit viewer role" do
      # Given
      user = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture()

      # When
      {:ok, default_invitation} =
        Accounts.invite_user_to_organization(
          "default@tuist.io",
          %{inviter: user, to: organization, url: fn token -> token end}
        )

      {:ok, viewer_invitation} =
        Accounts.invite_user_to_organization(
          "viewer@tuist.io",
          %{inviter: user, to: organization, url: fn token -> token end},
          role: :viewer
        )

      # Then
      assert default_invitation.role == "user"
      assert viewer_invitation.role == "viewer"
    end

    test "returns errors" do
      # Given
      user = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture()

      {:ok, _invitation} =
        Accounts.invite_user_to_organization(
          "test@tuist.io",
          %{inviter: user, to: organization, url: fn token -> token end},
          token: "token"
        )

      # When
      result =
        Accounts.invite_user_to_organization(
          "test@tuist.io",
          %{inviter: user, to: organization, url: fn token -> token end},
          token: "token2"
        )

      # Then
      assert {:error, changeset} = result
      assert "has already been taken" in errors_on(changeset).invitee_email
    end
  end

  describe "resend_invitation/2" do
    test "refreshes the token and delivers the new invitation URL" do
      # Given
      user = AccountsFixtures.user_fixture()
      resender = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(creator: user)

      {:ok, invitation} =
        Accounts.invite_user_to_organization(
          "test@tuist.io",
          %{inviter: user, to: organization, url: fn token -> token end},
          token: "old-token"
        )

      expired_at =
        NaiveDateTime.utc_now()
        |> NaiveDateTime.add(-(Invitation.validity_days() + 1) * 24 * 60 * 60, :second)
        |> NaiveDateTime.truncate(:second)

      Repo.update_all(
        from(i in Invitation, where: i.id == ^invitation.id),
        set: [updated_at: expired_at]
      )

      stub(Environment, :mail_configured?, fn -> true end)

      expect(Tuist.Accounts.UserNotifier, :deliver_invitation, fn invitee_email, opts ->
        assert invitee_email == "test@tuist.io"
        assert opts.inviter.id == resender.id
        assert opts.to.organization.id == organization.id
        assert opts.url == "/auth/invitations/new-token"
        :ok
      end)

      # When
      {:ok, got} =
        Accounts.resend_invitation(
          invitation,
          %{url: fn token -> "/auth/invitations/#{token}" end, inviter: resender},
          token: "new-token"
        )

      # Then
      assert got.token == "new-token"
      refute Invitation.expired?(got)
      assert Accounts.get_invitation_by_token("old-token") == {:error, :not_found}
      assert {:ok, %{token: "new-token"}} = Accounts.get_invitation_by_token("new-token")
    end
  end

  test "get all organization accounts for a given user" do
    # Given
    user = AccountsFixtures.user_fixture()
    organization = AccountsFixtures.organization_fixture()
    Accounts.add_user_to_organization(user, organization, role: :user)

    # When
    got = Accounts.get_user_organization_accounts(user)

    # Then
    assert Enum.sort(Enum.map(got, & &1.organization.id)) ==
             Enum.sort([user.account.organization_id, organization.id])
  end

  describe "get_user_by_email/1" do
    test "returns {:error, :not_found} if the email does not exist" do
      assert {:error, :not_found} = Accounts.get_user_by_email("unknown@example.com")
    end

    test "returns {:ok, user} if the email exists doing a case-insensitive search" do
      %{id: id} = user = user_fixture()
      assert {:ok, %User{id: ^id}} = Accounts.get_user_by_email(String.upcase(user.email))
    end
  end

  describe "get_user_by_email_and_password/2" do
    test "does not return the user if the email does not exist" do
      assert {:error, :invalid_email_or_password} =
               Accounts.get_user_by_email_and_password("unknown@example.com", "hello world!")
    end

    test "does not return the user if the password is not valid" do
      user = user_fixture()

      assert {:error, :invalid_email_or_password} =
               Accounts.get_user_by_email_and_password(user.email, "invalid")
    end

    test "returns the user if the email and password are valid doing a case-insensitive search" do
      %{id: id} = user = user_fixture()

      assert {:ok, %User{id: ^id}} =
               Accounts.get_user_by_email_and_password(
                 String.upcase(user.email),
                 valid_user_password()
               )
    end
  end

  describe "get_user!/1" do
    test "raises if id is invalid" do
      assert_raise Ecto.NoResultsError, fn ->
        Accounts.get_user!(-1)
      end
    end

    test "returns the user with the given id" do
      %{id: id} = user = user_fixture()
      assert %User{id: ^id} = Accounts.get_user!(user.id)
    end
  end

  describe "create_organization/1" do
    test "doesn't start the billing trial if it's an on-premise environment" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> false end)
      user = AccountsFixtures.user_fixture()

      # When
      {:ok, organization} = Accounts.create_organization(%{name: "tuist", creator: user})

      # Then
      assert {:ok, organization} == Accounts.get_organization_by_id(organization.id)
      assert Accounts.organization_admin?(user, organization) == true

      roles =
        Repo.all(from(r in OrganizationRole, where: r.organization_id == ^organization.id, order_by: r.name))

      assert Enum.map(roles, &{&1.preset, &1.name}) == [admin: "Admin", user: "User", viewer: "Viewer"]

      for role <- roles do
        assert MapSet.new(role.permissions) == Permissions.for_preset(role.preset)
      end
    end

    test "creates an organization" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      user = AccountsFixtures.user_fixture()

      # When
      {:ok, organization} = Accounts.create_organization(%{name: "tuist", creator: user})

      # Then
      assert {:ok, organization} == Accounts.get_organization_by_id(organization.id)
      assert Accounts.organization_admin?(user, organization) == true
    end

    test "auto-bootstraps the protected linux runner profile" do
      # Every new organization account lands with the default `linux`
      # profile so `runs-on: <prefix>linux` resolves the moment the
      # account exists — without it the customer's first workflow
      # would error out before they ever see the Profiles UI.
      stub(Environment, :tuist_hosted?, fn -> true end)
      user = AccountsFixtures.user_fixture()

      {:ok, organization} = Accounts.create_organization(%{name: "tuist", creator: user})

      profiles = RunnerProfiles.list_for_account(organization.account)

      assert %{name: "linux", protected: true, vcpus: 2, memory_gb: 8} =
               Enum.find(profiles, &(&1.name == "linux"))
    end

    test "creates an organization when new pricing model is enabled" do
      # Given
      Billing

      user = AccountsFixtures.user_fixture()

      # When
      {:ok, organization} = Accounts.create_organization(%{name: "tuist", creator: user})

      # Then
      assert {:ok, organization} == Accounts.get_organization_by_id(organization.id)
      assert Accounts.organization_admin?(user, organization) == true
    end

    test "creates an organization with SSO provider" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      user = AccountsFixtures.user_fixture()
      domain = unique_sso_domain()

      # When
      {:ok, organization} =
        Accounts.create_organization(
          %{
            name: "tuist",
            creator: user
          },
          sso_provider: :google,
          sso_organization_id: domain
        )

      # Then
      assert {:ok, organization} ==
               Accounts.get_organization_by_id(organization.id, preload: [:account])

      assert organization.sso_provider == :google
      assert organization.sso_organization_id == domain
      assert Accounts.organization_admin?(user, organization) == true
    end

    test "creates an organization when billing is enabled" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      user = AccountsFixtures.user_fixture()

      # When
      {:ok, organization} = Accounts.create_organization(%{name: "tuist", creator: user})

      # Then
      assert {:ok, organization} == Accounts.get_organization_by_id(organization.id)
      assert Accounts.get_account_from_organization(organization).customer_id != ""
      assert Accounts.organization_admin?(user, organization) == true
    end
  end

  describe "delete_organization/1" do
    test "deleting a detached workspace preserves its former owner's session and other memberships" do
      stub(Tuist.Storage, :delete_all_objects, fn _prefix, _actor -> {:ok, 0} end)
      person = AccountsFixtures.user_fixture(email_verified_at: DateTime.utc_now(:second))
      session = Accounts.generate_user_session_token(person)
      other = AccountsFixtures.organization_fixture(creator: person)
      project = ProjectsFixtures.project_fixture(account: other.account)
      organization = Repo.get!(Organization, person.account.organization_id)
      {1, _} = Repo.update_all(from(a in Account, where: a.id == ^person.account.id), set: [user_id: nil])

      Accounts.delete_organization!(organization)

      assert {:error, :not_found} = Accounts.get_account_by_id(person.account.id)
      signed_in = Accounts.get_user_by_session_token(session, preload: [:account])
      assert signed_in.id == person.id
      assert is_nil(signed_in.account)
      assert Accounts.organization_admin?(signed_in, other)
      assert Enum.map(Projects.list_accessible_projects(signed_in), & &1.id) == [project.id]

      assert {:error, :last_admin} = Accounts.delete_user(signed_in)
      Accounts.delete_organization!(other)
      assert {:ok, _} = Accounts.delete_user(signed_in)
      refute Accounts.get_user_by_session_token(session)
    end

    test "deletes an organization" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      user = AccountsFixtures.user_fixture()
      {:ok, organization} = Accounts.create_organization(%{name: "tuist", creator: user})
      account = Accounts.get_account_from_organization(organization)

      # When
      Accounts.delete_organization!(organization)

      # Then
      assert Accounts.get_organization_by_id(organization.id) == {:error, :not_found}
      assert Accounts.get_account_by_id(account.id) == {:error, :not_found}
    end

    test "tears the organization's Kura servers out of the cluster before its rows cascade away" do
      # Given
      organization = AccountsFixtures.organization_fixture()
      account = Accounts.get_account_from_organization(organization)
      test_pid = self()

      expect(Tuist.Kura, :destroy_servers_for_account, fn account_id ->
        send(test_pid, {:kura_teardown, account_id, Accounts.get_account_by_id(account_id)})
        :ok
      end)

      # When
      Accounts.delete_organization!(organization)

      # Then
      assert_receive {:kura_teardown, account_id, {:ok, _account}}
      assert account_id == account.id
      assert Accounts.get_account_by_id(account.id) == {:error, :not_found}
    end
  end

  describe "get_organization_by_id/1" do
    test "returns organization when organization exists" do
      # Given
      user = AccountsFixtures.user_fixture()

      # When
      {:ok, organization} = Accounts.create_organization(%{name: "test-org", creator: user})

      # Then
      assert {:ok, organization} == Accounts.get_organization_by_id(organization.id)
    end

    test "returns not found error when organization does not exist" do
      # When / Then
      assert {:error, :not_found} == Accounts.get_organization_by_id(999)
    end

    test "returns not found error when id is a non-integer string" do
      assert {:error, :not_found} == Accounts.get_organization_by_id("1,`")
      assert {:error, :not_found} == Accounts.get_organization_by_id("not-a-number")
      assert {:error, :not_found} == Accounts.get_organization_by_id("1abc")
      assert {:error, :not_found} == Accounts.get_organization_by_id("")
    end

    test "returns not found error when id is nil or an unexpected type" do
      assert {:error, :not_found} == Accounts.get_organization_by_id(nil)
      assert {:error, :not_found} == Accounts.get_organization_by_id(-1)
      assert {:error, :not_found} == Accounts.get_organization_by_id(%{})
    end

    test "returns organization when id is a string of digits" do
      # Given
      user = AccountsFixtures.user_fixture()
      {:ok, organization} = Accounts.create_organization(%{name: "test-org-string-id", creator: user})

      # When / Then
      assert {:ok, organization} == Accounts.get_organization_by_id(Integer.to_string(organization.id))
    end
  end

  describe "find_or_create_user_from_oauth2" do
    test "handles creating another account with the same handle gracefully" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)

      first_oauth_identity = %{
        provider: :github,
        uid: System.unique_integer([:positive]),
        info: %{email: "find_or_create_user_from_oauth2@tuist.io"}
      }

      second_oauth_identity = %{
        provider: :github,
        uid: System.unique_integer([:positive]),
        info: %{email: "find_or_create_user_from_oauth1@tuist.test.io"}
      }

      # When
      %{account: %{name: first_account_handle}} =
        Accounts.find_or_create_user_from_oauth2(first_oauth_identity, preload: [:account])

      %{account: %{name: second_account_handle}} =
        Accounts.find_or_create_user_from_oauth2(second_oauth_identity, preload: [:account])

      # Then
      assert first_account_handle == "find-or-create-user-from-oauth2"
      assert second_account_handle == "find-or-create-user-from-oauth1"
    end

    test "confirms accounts created from an OAuth2 sign-in" do
      # Given
      oauth_identity = %{
        provider: :github,
        uid: System.unique_integer([:positive]),
        info: %{email: "oauth-confirmed-#{System.unique_integer([:positive])}@tuist.io"}
      }

      # When
      user = Accounts.find_or_create_user_from_oauth2(oauth_identity)

      # Then
      assert user.confirmed_at
    end

    test "assigns user role to SSO users for Google SSO" do
      # Given
      domain = unique_sso_domain()

      organization =
        AccountsFixtures.organization_fixture(
          sso_provider: :google,
          sso_organization_id: domain,
          sso_automatic_enrollment: true
        )

      # When
      user =
        Accounts.find_or_create_user_from_oauth2(google_oauth_identity(domain, email: unique_email(domain, "google-sso")))

      # Then
      assert Accounts.belongs_to_organization?(user, organization)
      assert Accounts.get_user_role_in_organization(user, organization).name == "user"
    end

    test "does not assign a user role when automatic enrollment is disabled" do
      domain = unique_sso_domain()

      organization =
        AccountsFixtures.organization_fixture(
          sso_provider: :google,
          sso_organization_id: domain,
          sso_automatic_enrollment: false
        )

      user =
        Accounts.find_or_create_user_from_oauth2(
          google_oauth_identity(domain, email: unique_email(domain, "invitation-only"))
        )

      assert Accounts.belongs_to_sso_organization?(user, organization)
      refute Accounts.organization_user?(user, organization)
      refute Accounts.get_user_role_in_organization(user, organization)
    end

    test "assigns user role to SSO users for Okta SSO" do
      # Given
      provider_organization_id = unique_sso_domain("okta")

      organization =
        AccountsFixtures.organization_fixture(
          sso_provider: :okta,
          sso_organization_id: provider_organization_id,
          sso_automatic_enrollment: true,
          sso_login_domain: "tuist.dev",
          sso_login_domain_verified_at: ~U[2026-07-24 12:00:00Z],
          oauth2_client_id: "client-id",
          oauth2_client_secret: "client-secret"
        )

      # When
      user =
        Accounts.find_or_create_user_from_oauth2(
          okta_oauth_identity(provider_organization_id, email: unique_email("tuist.dev", "okta-sso")),
          sso_organization_id: organization.id
        )

      # Then
      assert Accounts.belongs_to_organization?(user, organization)
      assert Accounts.get_user_role_in_organization(user, organization).name == "user"
    end

    test "sanitizes handle when creating user from OAuth2 with special characters in email" do
      # Given
      oauth_identity = %{
        provider: :github,
        uid: System.unique_integer([:positive]),
        info: %{email: "user+test@example.com"}
      }

      # When
      user = Accounts.find_or_create_user_from_oauth2(oauth_identity, preload: [:account])

      # Then
      assert user.account.name == "usertest"
    end

    test "sanitizes handle when creating user from OAuth2 with dots and underscores" do
      # Given
      oauth_identity = %{
        provider: :github,
        uid: System.unique_integer([:positive]),
        info: %{email: "user.name_test@example.com"}
      }

      # When
      user = Accounts.find_or_create_user_from_oauth2(oauth_identity, preload: [:account])

      # Then
      assert user.account.name == "user-name-test"
    end

    test "sanitizes handle when creating user from OAuth2 with plus sign" do
      # Given
      oauth_identity = %{
        provider: :github,
        uid: System.unique_integer([:positive]),
        info: %{email: "user+name@example.com"}
      }

      # When
      user = Accounts.find_or_create_user_from_oauth2(oauth_identity, preload: [:account])

      # Then
      assert user.account.name == "username"
    end

    test "sanitizes handle when creating user from OAuth2 with percent sign" do
      # Given
      oauth_identity = %{
        provider: :github,
        uid: System.unique_integer([:positive]),
        info: %{email: "user%name@test.com"}
      }

      # When
      user = Accounts.find_or_create_user_from_oauth2(oauth_identity, preload: [:account])

      # Then
      assert user.account.name == "username"
    end
  end

  describe "find_oauth2_identity/2" do
    test "returns github oauth2 identity when user also has a google identity" do
      stub(Environment, :skip_email_confirmation?, fn -> false end)
      # Given
      user = AccountsFixtures.user_fixture()

      Accounts.find_or_create_user_from_oauth2(%{
        provider: :github,
        uid: System.unique_integer([:positive]),
        info: %{
          email: user.email
        }
      })

      Accounts.find_or_create_user_from_oauth2(%{
        provider: :google,
        uid: System.unique_integer([:positive]),
        info: %{
          email: user.email
        },
        extra: %{
          raw_info: %{
            user: %{}
          }
        }
      })

      # When
      got = Accounts.find_oauth2_identity(%{user: user, provider: :github})

      # Then
      assert got.provider == :github
    end

    test "returns google oauth2 identity" do
      stub(Environment, :skip_email_confirmation?, fn -> false end)
      # Given
      user = AccountsFixtures.user_fixture()

      Accounts.find_or_create_user_from_oauth2(%{
        provider: :google,
        uid: System.unique_integer([:positive]),
        info: %{
          email: user.email
        },
        extra: %{
          raw_info: %{
            user: %{}
          }
        }
      })

      # When
      got = Accounts.find_oauth2_identity(%{user: user, provider: :google})

      # Then
      assert got.provider == :google
    end

    test "returns okta oauth2 identity" do
      # Given
      user = AccountsFixtures.user_fixture()
      oauth2_identity_fixture(user: user, provider: :okta, provider_organization_id: unique_sso_domain("okta"))

      # When
      got = Accounts.find_oauth2_identity(%{user: user, provider: :okta})

      # Then
      assert got.provider == :okta
    end

    test "returns nil when a user only has a github identity" do
      # Given
      user = AccountsFixtures.user_fixture()

      Accounts.find_or_create_user_from_oauth2(%{
        provider: :github,
        uid: System.unique_integer([:positive]),
        info: %{
          email: user.email
        }
      })

      # When
      got = Accounts.find_oauth2_identity(%{user: user, provider: :google})

      # Then
      assert got == nil
    end
  end

  test "mixed replicas keep linked keys usable without writing creator IDs" do
    stub(Environment, :identity_readers_ready?, fn -> false end)
    user = AccountsFixtures.user_fixture(email_verified_at: DateTime.utc_now(:second))
    org = AccountsFixtures.organization_fixture(creator: user, preload: [:account])

    {:ok, {token, secret}} =
      Accounts.create_account_token(%{
        account: org.account,
        created_by_user: user,
        name: "mixed",
        scopes: ["project:cache:read"]
      })

    assert token.created_by_account_id == user.account.id
    assert is_nil(token.created_by_user_id)
    assert is_nil(token.creator_kind)
    assert {:ok, _} = Accounts.account_token(secret)
  end

  describe "convert_personal_account_to_organization/1" do
    setup do
      stub(Tuist.Storage, :delete_all_objects, fn _prefix, _actor -> {:ok, 0} end)
      user = AccountsFixtures.personal_user_fixture()
      project = ProjectsFixtures.project_fixture(account_id: user.account.id)

      {:ok, {_token, token}} =
        Accounts.create_account_token(%{
          account: user.account,
          created_by_account: user.account,
          scopes: ["project:runs:read"],
          name: "ci",
          all_projects: true
        })

      {:ok, account} = Accounts.convert_personal_account_to_organization(user.account)
      {:ok, organization} = Accounts.get_organization_by_id(account.organization_id)
      %{user: user, project: project, token: token, account: account, organization: organization}
    end

    test "keeps the account, its projects and its tokens", context do
      %{user: user, project: project, token: token, account: account, organization: organization} = context
      kept = [:id, :name, :user_id, :kura_tenant_id, :customer_id, :billing_email]

      assert Map.take(account, kept) == Map.take(user.account, kept)
      assert Accounts.get_account_from_user(user).id == account.id
      assert Accounts.organization_admin?(user, organization)
      assert organization.created_at == user.account.created_at
      assert Enum.map(Projects.list_accessible_projects(user), & &1.id) == [project.id]

      subject = Authentication.authenticated_subject(token)
      assert Tuist.Authorization.authorize(:run_read, subject, Repo.preload(project, :account)) == :ok
    end

    test "gives the same result as signing up", %{account: account, organization: organization} do
      signed_up = AccountsFixtures.user_fixture()
      {:ok, signed_up_organization} = Accounts.get_organization_by_id(signed_up.account.organization_id)

      assert signed_up.account.user_id == signed_up.id
      assert Accounts.organization_admin?(signed_up, signed_up_organization)
      assert organization_role_presets(signed_up_organization) == organization_role_presets(organization)
      assert Accounts.organization?(account)
    end

    test "refuses an account that is already an organization", %{account: account} do
      assert Accounts.convert_personal_account_to_organization(account) == {:error, :not_personal_account}
    end

    test "keeps the owner as an admin", %{user: user, organization: organization} do
      Accounts.add_user_to_organization(AccountsFixtures.user_fixture(), organization, role: :admin)

      assert Accounts.remove_user_from_organization(user, organization, may_change_admins: true) ==
               {:error, :account_owner}

      assert Accounts.update_user_role_in_organization(user, organization, :viewer, may_change_admins: true) ==
               {:error, :account_owner}

      assert Accounts.remove_user_from_organization(user, organization,
               enforce_last_admin: false,
               may_change_admins: true
             ) ==
               {:error, :account_owner}
    end

    test "deleting the organization keeps its person, their username and what they made elsewhere", context do
      %{user: user, project: project, token: token, account: account, organization: organization} = context
      member = AccountsFixtures.user_fixture()
      Accounts.add_user_to_organization(member, organization, role: :admin)
      own_preview = AppBuildsFixtures.preview_fixture(project: project, created_by_account_id: account.id)
      team_preview = AppBuildsFixtures.preview_fixture(created_by_account_id: account.id)
      other_preview = AppBuildsFixtures.preview_fixture(created_by_account_id: member.account.id)

      Accounts.delete_organization!(organization)

      assert Accounts.get_organization_by_id(organization.id) == {:error, :not_found}
      assert Projects.get_project_by_id(project.id) == nil
      assert Authentication.authenticated_subject(token) == nil

      user = user.id |> Accounts.get_user_by_id() |> Repo.preload(:account, force: true)
      assert {user.account.id, user.account.name} == {account.id, account.name}
      assert Accounts.organization_deleted?(user.account)
      assert Accounts.get_user_organization_accounts(user) == []

      assert Repo.reload(own_preview) == nil
      assert Repo.reload!(team_preview).created_by_account_id == account.id
      assert Repo.reload!(other_preview).created_by_account_id == member.account.id
    end

    test "nobody can use the account once its organization is deleted", context do
      %{user: user, account: account, organization: organization} = context
      member = AccountsFixtures.user_fixture()
      Accounts.add_user_to_organization(member, organization, role: :admin)

      organization_claims = %{
        "sub" => to_string(account.id),
        "type" => "account",
        "scopes" => ["ci"],
        "all_projects" => true
      }

      person_claims = Map.put(organization_claims, "user_id", user.id)
      assert {:ok, _} = Tuist.Guardian.resource_from_claims(organization_claims)

      Accounts.delete_organization!(organization)
      account = Repo.reload!(account)

      assert Tuist.Guardian.resource_from_claims(organization_claims) == {:error, :resource_not_found}
      {:ok, person} = Tuist.Guardian.resource_from_claims(person_claims)

      for subject <- [user, member, person], action <- [:project_create, :account_cache_create, :account_update] do
        assert Tuist.Authorization.authorize(action, subject, account) == {:error, :forbidden}
      end

      refute Accounts.owns_account_or_belongs_to_account_organization?(user, account)
      assert Tuist.Cache.accessible_handles(user).accounts == []
      assert Accounts.convert_personal_account_to_organization(account) == {:error, :not_personal_account}
    end

    test "a person without their organization can still be deleted", %{user: user, organization: organization} do
      Accounts.delete_organization!(organization)

      assert {:ok, _} = Accounts.delete_user(user)
      assert Accounts.get_user_by_id(user.id) == nil
      assert Accounts.get_account_by_id(user.account.id) == {:error, :not_found}
    end

    test "deletes the organization with its owner once nobody else belongs to it", context do
      %{user: user, account: account, organization: organization} = context
      member = AccountsFixtures.user_fixture()
      Accounts.add_user_to_organization(member, organization)

      assert Accounts.delete_user(user) == {:error, :organization_has_members}
      assert Accounts.get_user_by_id(user.id)

      :ok = Accounts.remove_user_from_organization(member, organization)
      assert {:ok, _} = Accounts.delete_user(user)
      assert Accounts.get_account_by_id(account.id) == {:error, :not_found}
      assert Accounts.get_organization_by_id(organization.id) == {:error, :not_found}
    end

    test "keeps everyone when somebody joins while the owner is being deleted", context do
      %{user: user, organization: organization} = context
      member = AccountsFixtures.user_fixture()

      # Join after the preflight but before deletion takes the organization lock.
      stub(Repo, :transaction, &Mimic.call_original(Repo, :transaction, [&1]))

      expect(Repo, :transaction, fn multi ->
        Accounts.add_user_to_organization(member, organization)
        Mimic.call_original(Repo, :transaction, [multi])
      end)

      assert Accounts.delete_user(user) == {:error, :organization_has_members}
      assert Accounts.get_user_by_id(user.id)
      assert Accounts.belongs_to_organization?(member, organization)
    end

    test "keeps a rename and a revocation that land while the organization is being deleted", context do
      %{account: account, organization: organization} = context
      revoked_at = DateTime.utc_now(:second)

      stub(Repo, :transaction, &Mimic.call_original(Repo, :transaction, [&1]))

      expect(Repo, :transaction, fn multi ->
        Repo.update_all(from(a in Account, where: a.id == ^account.id),
          set: [name: "renamed-meanwhile", credentials_revoked_at: revoked_at]
        )

        Mimic.call_original(Repo, :transaction, [multi])
      end)

      assert {:error, :forbidden} = Accounts.delete_workspace(account, context.user, :account_delete)
      assert Accounts.get_organization_by_id(organization.id) != {:error, :not_found}
      Accounts.delete_organization!(organization)

      assert %{name: "renamed-meanwhile", credentials_revoked_at: ^revoked_at} = Repo.reload!(account)
    end

    test "a refused organization deletion leaves its Kura servers running", context do
      member = AccountsFixtures.user_fixture()
      Accounts.add_user_to_organization(member, context.organization, role: :user)
      reject(Tuist.Kura, :destroy_servers_for_account, 1)

      assert {:error, :forbidden} = Accounts.delete_workspace(context.account, member, :account_delete)
      assert {:ok, _} = Accounts.get_organization_by_id(context.organization.id)
    end

    test "keeps the person's retired handles reserved once the organization is deleted", context do
      %{account: account, organization: organization} = context
      Repo.update_all(from(a in Account, where: a.id == ^account.id), set: [name: "renamed-before"])

      Accounts.delete_organization!(organization)

      assert {:error, _} =
               Accounts.create_organization(%{name: account.name, creator: AccountsFixtures.user_fixture()})
    end
  end

  defp organization_role_presets(organization) do
    Repo.all(
      from(r in OrganizationRole,
        where: r.organization_id == ^organization.id,
        order_by: r.preset,
        select: {r.preset, r.permissions, r.agent_permissions}
      )
    )
  end

  describe "delete_user/1" do
    test "only live tokens in a former organization block deletion and expired records survive" do
      user = AccountsFixtures.personal_user_fixture()
      org = AccountsFixtures.organization_fixture()
      :ok = Accounts.add_user_to_organization(user, org, role: :user)

      {:ok, {token, _}} =
        Accounts.create_account_token(%{
          account: org.account,
          created_by_user: user,
          name: "former",
          scopes: ["project:cache:read"]
        })

      Accounts.remove_user_from_organization(user, org)
      refute Accounts.belongs_to_organization?(user, org)
      reject(Tuist.Kura, :destroy_servers_for_account, 1)
      assert {:error, :dependent_credentials} = Accounts.delete_user(user)
      user.account |> Ecto.Changeset.change(user_id: nil) |> Repo.update!()
      detached = Accounts.get_user_by_id(user.id)
      assert {:error, :dependent_credentials} = Accounts.delete_user(detached)
      token |> Ecto.Changeset.change(expires_at: DateTime.add(DateTime.utc_now(:second), -1)) |> Repo.update!()
      assert {:ok, _} = Accounts.delete_user(detached)
      assert Repo.reload!(token).created_by_user_id == user.id
    end

    test "a detached person must hand off administration and cannot delete the workspace through a stale request" do
      owner = AccountsFixtures.user_fixture(email_verified_at: DateTime.utc_now(:second))
      session = Accounts.generate_user_session_token(owner)
      org = Repo.get!(Organization, owner.account.organization_id)
      project = ProjectsFixtures.project_fixture(account_id: owner.account.id)
      owner.account |> Ecto.Changeset.change(user_id: nil) |> Repo.update!()
      detached = Accounts.get_user_by_id(owner.id)
      assert {:error, :stale_identity} = Accounts.delete_user(owner)
      assert {:error, :stale_identity} = Accounts.delete_account!(owner.account)
      assert {:error, :last_admin} = Accounts.delete_user(detached)
      assert Accounts.get_user_by_session_token(session)
      admin = AccountsFixtures.user_fixture()
      :ok = Accounts.add_user_to_organization(admin, org, role: :admin)
      assert {:ok, _} = Accounts.delete_user(detached)
      refute Accounts.get_user_by_session_token(session)
      refute Accounts.get_user_by_id(owner.id)
      assert Accounts.organization_admin?(admin, org)
      assert Projects.get_project_by_id(project.id).account_id == owner.account.id
    end

    test "deletes a user" do
      stub(Environment, :skip_email_confirmation?, fn -> false end)
      # Given
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      Accounts.find_or_create_user_from_oauth2(%{
        provider: :github,
        uid: System.unique_integer([:positive]),
        info: %{
          email: user.email
        }
      })

      oauth2_identity = Accounts.find_oauth2_identity(%{user: user, provider: :github})
      organization = AccountsFixtures.organization_fixture()
      Accounts.add_user_to_organization(user, organization)

      CommandEventsFixtures.command_event_fixture(
        name: "generate",
        project_id: project.id,
        user_id: user.id
      )

      Accounts.update_last_visited_project(user, project.id)
      code = Accounts.create_device_code("some-code")
      Accounts.authenticate_device_code(code.code, user)

      # When
      Accounts.delete_user(user)

      # Then
      assert Accounts.get_user_by_id(user.id) == nil
      assert Accounts.get_account_by_id(account.id) == {:error, :not_found}
      assert Projects.get_project_by_id(project.id) == nil

      assert Accounts.get_oauth2_identity_by_provider_and_id(
               :github,
               oauth2_identity.id_in_provider
             ) == nil

      assert Accounts.belongs_to_organization?(user, organization) == false
      # ClickHouse event deletion is async (mutations_sync = 0), so we don't
      # assert immediate removal — the mutation will complete eventually.
      assert Accounts.get_device_code(code.code) == nil
    end

    test "tears the user's Kura servers out of the cluster and purges its storage" do
      # Given
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      test_pid = self()

      expect(Tuist.Kura, :destroy_servers_for_account, fn account_id ->
        send(test_pid, {:kura_teardown, account_id, Accounts.get_account_by_id(account_id)})
        :ok
      end)

      expect(Tuist.Storage, :delete_all_objects, 7, fn prefix, _actor ->
        send(test_pid, {:purged, prefix})
        {:ok, 0}
      end)

      # When
      Accounts.delete_user(user)

      # Then
      assert_receive {:kura_teardown, account_id, {:ok, _account}}
      assert account_id == account.id
      assert_receive {:purged, "runner-volume-masters/" <> _}
      assert_receive {:purged, "runner-actions-cache/" <> _}
      assert_receive {:purged, "runner-gitlab-cache/" <> _}
      assert_receive {:purged, "sandbox-archives/" <> _}
      assert_receive {:purged, "simulator-saves/" <> _}
    end
  end

  describe "get_organization_by_handle/1" do
    test "gets a given organization account doing a case-insensitive search" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      user = AccountsFixtures.user_fixture()

      {:ok, organization} =
        Accounts.create_organization(%{name: "tuist", creator: user}, preload: [:account])

      # When
      got = Accounts.get_organization_by_handle("TUIST")

      # Then
      assert organization == got
    end
  end

  describe "get_account_by_handle/1" do
    test "does case-insensitive searches" do
      # Given
      %{account: %{name: handle}} = AccountsFixtures.user_fixture(preload: [:account])

      # When
      got = Accounts.get_account_by_handle(String.upcase(handle))

      # Then
      assert got
    end

    test "returns nil for malformed UTF-8 without resolving a sanitized handle" do
      %{account: account} = AccountsFixtures.user_fixture(preload: [:account])

      for bytes <- [<<0xC0>>, <<0x80>>, <<0xC3>>, <<0xED, 0xA0, 0x80>>],
          handle <- [bytes, bytes <> account.name, account.name <> bytes] do
        assert is_nil(Accounts.get_account_by_handle(handle))
      end

      assert Accounts.get_account_by_handle(account.name).id == account.id
    end

    test "preserves Unicode lookups" do
      %{account: account} = AccountsFixtures.user_fixture(preload: [:account])
      handle = "équipe-#{account.name}"
      account = Repo.update!(Ecto.Changeset.change(account, name: handle))

      assert Accounts.get_account_by_handle(String.upcase(handle)).id == account.id
      assert is_nil(Accounts.get_account_by_handle("未知"))
    end

    test "returns nil when the handle is a percent wildcard" do
      # Given
      AccountsFixtures.user_fixture(preload: [:account])
      AccountsFixtures.user_fixture(preload: [:account])

      # When
      got = Accounts.get_account_by_handle("%")

      # Then
      assert is_nil(got)
    end

    test "returns nil when the handle is made of underscore wildcards" do
      # Given
      %{account: %{name: handle}} = AccountsFixtures.user_fixture(preload: [:account])

      # When
      got = Accounts.get_account_by_handle(String.duplicate("_", String.length(handle)))

      # Then
      assert is_nil(got)
    end
  end

  describe "create_user/1" do
    test "flags ARTEX-style probe sign-ups for review without refusing them" do
      handle = "i#{10_000 + rem(TuistTestSupport.Utilities.unique_integer(), 90_000)}canary"

      log =
        capture_log([level: :warning], fn ->
          assert {:ok, user} = Accounts.create_user(unique_user_email(), handle: handle)
          send(self(), {:account_id, user.account.id})
        end)

      assert_received {:account_id, account_id}
      assert log =~ "threat indicator observed"
      assert log =~ "threat_indicator=name:intent_id"
      assert log =~ "threat_subject=account:#{account_id}"
    end

    test "does not flag an ordinary sign-up" do
      log = capture_log([level: :warning], fn -> user_fixture() end)

      refute log =~ "threat indicator observed"
    end

    test "suffixes reserved email-derived handles and retries collisions" do
      stub(Environment, :tuist_hosted?, fn -> false end)

      for {local, handle} <- [
            {"ci.canary", "ci-canary"},
            {"jane-staging", "jane-staging"},
            {"TEAM_CANARY", "team-canary"}
          ] do
        assert {:ok, first} = Accounts.create_user("#{local}@first.example.com", password: valid_user_password())
        assert first.account.name == handle <> "1"
        assert {:ok, second} = Accounts.create_user("#{local}@second.example.com", password: valid_user_password())
        assert second.account.name == handle <> "2"
      end
    end

    test "stores a campaign of many-code-point characters, cut to fit its column" do
      # Each "é" here is two code points: 200 graphemes overflow varchar(255).
      campaign = String.duplicate("e\u0301", 300)
      attribution = Attribution.from_params(%{"utm_source" => "chatgpt.com", "utm_campaign" => campaign})

      assert {:ok, user} = Accounts.create_user(unique_user_email(), attribution: attribution)

      stored = Repo.get!(SignupAttribution, user.id)
      assert stored.source == "chatgpt.com"
      assert length(String.codepoints(stored.campaign)) == 200
    end

    test "counts a sign-up by the page that led to it, without the time, the user or a visitor hash" do
      stub(Environment, :tuist_hosted?, fn -> true end)
      page = "/pricing-#{System.unique_integer([:positive])}"
      attribution = Attribution.signup_from_params(%{"from_page" => page})

      assert {:ok, user} = Accounts.create_user(unique_user_email(), attribution: attribution)

      week = Date.beginning_of_week(Date.utc_today(), :monday)
      site = Attribution.pageview_site(URI.parse(Environment.app_url()).host)

      assert [%{kind: "signup", site: ^site, week: ^week}] =
               Tuist.ClickHouseRepo.all(from(c in Tuist.Marketing.Attribution.Conversion, where: c.path == ^page))

      # A page alone is not a first touch.
      assert Repo.get(SignupAttribution, user.id) == nil
    end

    test "signs the user up without an attribution that does not fit its columns" do
      attribution = %{source: "chatgpt.com", campaign: String.duplicate("a", 256)}

      assert {:ok, user} = Accounts.create_user(unique_user_email(), attribution: attribution)
      assert Repo.get(SignupAttribution, user.id) == nil
    end

    test "still rejects an explicitly requested reserved handle" do
      stub(Environment, :tuist_hosted?, fn -> false end)

      assert {:error, errors} =
               Accounts.create_user(unique_user_email(), handle: "ci-canary", password: valid_user_password())

      assert errors[:name] == ["must not end in -staging or -canary"]
    end

    test "drops the hyphens a handle derived from the email would start or end with" do
      stub(Environment, :tuist_hosted?, fn -> false end)
      unique = TuistTestSupport.Utilities.unique_integer()

      {:ok, user} = Accounts.create_user("_edge.#{unique}_@tuist.dev", password: valid_user_password())

      assert Accounts.get_account_from_user(user).name == "edge-#{unique}"
    end

    test "doesn't start biling trial if it's an on-premise environment" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> false end)
      stub(Environment, :skip_email_confirmation?, fn -> false end)
      email = unique_user_email()

      # When
      {:ok, user} = Accounts.create_user(email, password: valid_user_password())

      # Then
      assert user.email == email
      assert is_binary(user.encrypted_password)
      assert is_nil(user.confirmed_at)
    end

    test "create a user with a password" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      stub(Environment, :skip_email_confirmation?, fn -> false end)
      email = unique_user_email()

      # When
      {:ok, user} = Accounts.create_user(email, password: valid_user_password())

      # Then
      assert user.email == email
      assert is_binary(user.encrypted_password)
      assert is_nil(user.confirmed_at)
    end

    test "auto-bootstraps the protected linux runner profile" do
      # Same default-profile invariant the organization path enforces:
      # personal accounts land with the `linux` profile so the
      # `<prefix>linux` label resolves from the first workflow run.
      stub(Environment, :tuist_hosted?, fn -> true end)
      stub(Environment, :skip_email_confirmation?, fn -> false end)

      {:ok, user} = Accounts.create_user(unique_user_email(), password: valid_user_password())

      profiles = RunnerProfiles.list_for_account(user.account)

      assert %{name: "linux", protected: true, vcpus: 2, memory_gb: 8} =
               Enum.find(profiles, &(&1.name == "linux"))
    end

    test "creates the user infering the handle from the email when no handle is provided" do
      # Given
      stub(Environment, :skip_email_confirmation?, fn -> false end)
      email = unique_user_email()

      # When
      {:ok, user} = Accounts.create_user(email, password: valid_user_password())

      # Then
      assert user.account.name == email |> String.split("@") |> List.first()
      assert is_binary(user.encrypted_password)
      assert is_nil(user.confirmed_at)
    end

    test "create a user with a password when new pricing model is enabled" do
      # Given
      stub(Environment, :skip_email_confirmation?, fn -> false end)
      email = unique_user_email()

      # When
      {:ok, user} = Accounts.create_user(email, password: valid_user_password())

      # Then
      assert user.email == email
      assert is_binary(user.encrypted_password)
      assert is_nil(user.confirmed_at)
    end

    test "create a user lowercasing the email" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      email = "#{unique_integer()}@TUIST.io"

      # When
      {:ok, user} = Accounts.create_user(email, password: valid_user_password())

      # Then
      assert user.email == String.downcase(email)
    end

    test "create a user with a password when email has a dot in the username" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      stub(Environment, :skip_email_confirmation?, fn -> false end)
      email = "username.with.dot@tuist.io"

      # When
      {:ok, user} = Accounts.create_user(email, password: valid_user_password())

      # Then
      account = Accounts.get_account_from_user(user)
      assert user.email == email
      assert account.name == "username-with-dot"
      assert is_binary(user.encrypted_password)
      assert is_nil(user.confirmed_at)
    end

    test "creates the user when there's already a user with the same handle derived from email" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      Accounts.create_user("foo@tuist.io")

      # When
      assert %{name: "foo1"} =
               "foo@tuist.test"
               |> Accounts.create_user()
               |> elem(1)
               |> Accounts.get_account_from_user()
    end

    test "errors after attempting finding a unique account handle using suffixes" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      Accounts.create_user("foo@tuist.io")

      for i <- 1..20 do
        Accounts.create_user("foo#{i}@tuist.io")
      end

      # When
      {:error, :account_handle_taken} = Accounts.create_user("foo@tuist.test")
    end

    test "errors after creating user with an email that already exists" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      Accounts.create_user("foo@tuist.io")

      # When
      assert {:error, :email_taken} = Accounts.create_user("foo@tuist.io")
    end

    test "sanitizes handle by removing non-alphanumeric characters from email" do
      # Given
      email = "user+test@example.com"

      # When
      {:ok, user} = Accounts.create_user(email, password: valid_user_password())

      # Then
      assert user.account.name == "usertest"
    end

    test "sanitizes handle by removing special characters and preserving dots as hyphens" do
      # Given
      email = "user.name_test@example.com"

      # When
      {:ok, user} = Accounts.create_user(email, password: valid_user_password())

      # Then
      assert user.account.name == "user-name-test"
    end

    test "sanitizes handle by removing plus sign" do
      # Given
      email = "user+name@example.com"

      # When
      {:ok, user} = Accounts.create_user(email, password: valid_user_password())

      # Then
      assert user.account.name == "username"
    end

    test "sanitizes handle by removing percent sign" do
      # Given
      email = "user%name@test.com"

      # When
      {:ok, user} = Accounts.create_user(email, password: valid_user_password())

      # Then
      assert user.account.name == "username"
    end
  end

  describe "change_user_password/2" do
    test "returns a user changeset" do
      assert %Ecto.Changeset{} = changeset = Accounts.change_user_password(%User{})
      assert changeset.required == [:password]
    end

    test "allows fields to be set" do
      changeset =
        Accounts.change_user_password(%User{}, %{
          "password" => "new valid password"
        })

      assert changeset.valid?
      assert get_change(changeset, :encrypted_password)
    end
  end

  describe "update_account/2" do
    setup do
      %{user: user_fixture()}
    end

    test "updates the user's name", %{user: user} do
      account = Repo.preload(user, :account).account
      assert {:ok, account} = Accounts.update_account(account, %{name: "christoph"})
      assert account.name == "christoph"
    end

    test "persists the custom cache endpoints enabled flag", %{user: user} do
      account = Repo.preload(user, :account).account
      assert account.custom_cache_endpoints_enabled == false

      assert {:ok, account} =
               Accounts.update_account(account, %{custom_cache_endpoints_enabled: true})

      assert account.custom_cache_endpoints_enabled == true

      assert {:ok, reloaded_account} = Accounts.get_account_by_id(account.id)
      assert reloaded_account.custom_cache_endpoints_enabled == true
    end

    test "persists the cache write policy", %{user: user} do
      account = Repo.preload(user, :account).account
      assert account.cache_write_policy == :members_and_tokens

      assert {:ok, account} =
               Accounts.update_account(account, %{cache_write_policy: :tokens_only})

      assert account.cache_write_policy == :tokens_only

      assert {:ok, reloaded_account} = Accounts.get_account_by_id(account.id)
      assert reloaded_account.cache_write_policy == :tokens_only
    end

    test "validates name format", %{user: user} do
      account = Repo.preload(user, :account).account

      assert {:error, changeset} =
               Accounts.update_account(account, %{name: "Christoph.Schmatzler"})

      assert changeset.errors[:name]
    end
  end

  describe "generate_user_session_token/1" do
    setup do
      %{user: user_fixture()}
    end

    test "generates a token", %{user: user} do
      token = Accounts.generate_user_session_token(user)
      assert user_token = Repo.get_by(UserToken, token: token)
      assert user_token.context == "session"

      # Creating the same token for another user should fail
      assert_raise Ecto.ConstraintError, fn ->
        Repo.insert!(%UserToken{
          token: user_token.token,
          user_id: user_fixture().id,
          context: "session"
        })
      end
    end
  end

  describe "get_user_by_session_token/1" do
    setup do
      user = user_fixture()
      token = Accounts.generate_user_session_token(user)
      %{user: user, token: token}
    end

    test "returns user by token", %{user: user, token: token} do
      assert session_user = Accounts.get_user_by_session_token(token)
      assert session_user.id == user.id
    end

    test "returns user by token with a preloaded account", %{user: user, token: token} do
      assert session_user = Accounts.get_user_by_session_token(token, preload: [:account])
      assert session_user.id == user.id
      assert session_user.account == Accounts.get_account_from_user(user)
    end

    test "does not return user for invalid token" do
      refute Accounts.get_user_by_session_token("oops")
    end

    test "does not return user for expired token", %{token: token} do
      {1, nil} = Repo.update_all(UserToken, set: [inserted_at: ~N[2020-01-01 00:00:00]])
      refute Accounts.get_user_by_session_token(token)
    end

    @tag :browser_session
    test "expires at seven days idle without activity from validity checks", %{token: token} do
      now = DateTime.truncate(Tuist.Time.utc_now(), :second)
      stub(Tuist.Time, :utc_now, fn -> now end)
      Repo.update_all(UserToken, set: [last_active_at: DateTime.add(now, -604_799)])
      assert Accounts.get_user_by_session_token(token)

      stub(Tuist.Time, :utc_now, fn -> DateTime.add(now, 1) end)
      refute Accounts.get_user_by_session_token(token)
      refute Accounts.get_user_session(token, touch: true)
    end

    @tag :browser_session
    test "activity cannot extend the 30-day absolute deadline", %{token: token} do
      now = DateTime.truncate(Tuist.Time.utc_now(), :second)
      stub(Tuist.Time, :utc_now, fn -> now end)

      Repo.update_all(UserToken,
        set: [
          inserted_at: now |> DateTime.add(-2_591_999) |> DateTime.to_naive(),
          last_active_at: DateTime.add(now, -61)
        ]
      )

      assert Accounts.get_user_session(token, touch: true)
      stub(Tuist.Time, :utc_now, fn -> DateTime.add(now, 1) end)
      refute Accounts.get_user_session(token, touch: true)
    end

    @tag :browser_session
    test "user activity extends only the idle deadline and only for that session", %{token: token, user: user} do
      now = DateTime.truncate(Tuist.Time.utc_now(), :second)
      other_token = Accounts.generate_user_session_token(user)
      stub(Tuist.Time, :utc_now, fn -> DateTime.add(now, 604_740) end)
      assert Accounts.get_user_session(token, touch: true)

      stub(Tuist.Time, :utc_now, fn -> DateTime.add(now, 1_209_480) end)
      assert Accounts.get_user_by_session_token(token)
      refute Accounts.get_user_by_session_token(other_token)
    end

    @tag :browser_session
    test "legacy tokens are not renewed from migration or first-use time", %{token: token} do
      now = DateTime.truncate(Tuist.Time.utc_now(), :second)

      Repo.update_all(UserToken,
        set: [
          inserted_at: now |> DateTime.add(-604_800) |> DateTime.to_naive(),
          last_active_at: nil,
          auth_provider: nil,
          auth_provider_organization_id: nil
        ]
      )

      refute Accounts.get_user_session(token, touch: true)
    end
  end

  describe "delete_user_session_token/1" do
    test "deletes the token" do
      user = user_fixture()
      token = Accounts.generate_user_session_token(user)
      assert Accounts.delete_user_session_token(token) == :ok
      refute Accounts.get_user_by_session_token(token)
    end
  end

  describe "deliver_user_confirmation_instructions/2" do
    setup do
      stub(Environment, :mailing_from_address, fn -> "noreply@tuist.dev" end)
      %{user: user_fixture(confirmed_at: nil)}
    end

    test "sends token through notification", %{user: user} do
      token =
        extract_user_token(fn confirmation_url ->
          :ok =
            Accounts.deliver_user_confirmation_instructions(%{
              user: user,
              confirmation_url: confirmation_url
            })

          assert [job] = all_enqueued(worker: DeliverConfirmationInstructionsWorker)
          assert :ok = perform_job(DeliverConfirmationInstructionsWorker, job.args)
          assert_receive {:delivered_email, email}

          email
        end)

      {:ok, token} = Base.url_decode64(token, padding: false)
      assert user_token = Repo.get_by(UserToken, token: :crypto.hash(:sha256, token))
      assert user_token.user_id == user.id
      assert user_token.sent_to == user.email
      assert user_token.context == "confirm"
    end

    test "returns :ok without issuing a new token within the cooldown window", %{user: user} do
      extract_user_token(fn confirmation_url ->
        :ok = Accounts.deliver_user_confirmation_instructions(%{user: user, confirmation_url: confirmation_url})

        assert [job] = all_enqueued(worker: DeliverConfirmationInstructionsWorker)
        assert :ok = perform_job(DeliverConfirmationInstructionsWorker, job.args)
        assert_receive {:delivered_email, email}

        email
      end)

      assert Accounts.deliver_user_confirmation_instructions(%{
               user: user,
               confirmation_url: &"https://tuist.dev/users/confirm/#{&1}"
             }) == :ok

      assert Repo.aggregate(
               from(t in UserToken, where: t.user_id == ^user.id and t.context == "confirm"),
               :count,
               :id
             ) == 1
    end

    test "returns an already-confirmed error for a confirmed user" do
      user = user_fixture(confirmed_at: DateTime.utc_now())

      assert Accounts.deliver_user_confirmation_instructions(%{
               user: user,
               confirmation_url: &"https://tuist.dev/users/confirm/#{&1}"
             }) == {:error, :already_confirmed}
    end
  end

  describe "confirm_user/1" do
    setup do
      user = user_fixture(confirmed_at: nil)

      stub(Environment, :mailing_from_address, fn -> "noreply@tuist.dev" end)

      token =
        extract_user_token(fn confirmation_url ->
          :ok =
            Accounts.deliver_user_confirmation_instructions(%{
              user: user,
              confirmation_url: confirmation_url
            })

          assert [job] = all_enqueued(worker: DeliverConfirmationInstructionsWorker)
          assert :ok = perform_job(DeliverConfirmationInstructionsWorker, job.args)
          assert_receive {:delivered_email, email}

          email
        end)

      %{user: user, token: token}
    end

    test "confirms the email with a valid token", %{user: user, token: token} do
      assert {:ok, confirmed_user} = Accounts.confirm_user(token)
      assert confirmed_user.confirmed_at
      assert Repo.get!(User, user.id).email_verified_at
      assert confirmed_user.confirmed_at != user.confirmed_at
      assert Repo.get!(User, user.id).confirmed_at
      refute Repo.get_by(UserToken, user_id: user.id)
    end

    test "does not confirm with invalid token", %{user: user} do
      assert Accounts.confirm_user("oops") == :error
      refute Repo.get!(User, user.id).confirmed_at
      assert Repo.get_by(UserToken, user_id: user.id)
    end

    test "does not confirm email if token expired", %{user: user, token: token} do
      {1, nil} = Repo.update_all(UserToken, set: [inserted_at: ~N[2020-01-01 00:00:00]])
      assert Accounts.confirm_user(token) == :error
      refute Repo.get!(User, user.id).confirmed_at
      assert Repo.get_by(UserToken, user_id: user.id)
    end
  end

  describe "deliver_user_reset_password_instructions/2" do
    setup do
      stub(Environment, :mailing_from_address, fn -> "noreply@tuist.dev" end)
      %{user: user_fixture()}
    end

    test "a delivery failure does not suppress an immediate retry", %{user: user} do
      stub(Bamboo.TestAdapter, :deliver, fn _email, _config ->
        {:error, Bamboo.ApiError.exception("mail provider unavailable")}
      end)

      log =
        capture_log(fn ->
          assert {:error, :delivery_failed} =
                   Accounts.deliver_user_reset_password_instructions(%{
                     user: user,
                     reset_password_url: &"https://example.com/users/reset_password/#{&1}"
                   })
        end)

      assert log =~ "Password reset email delivery failed"
      refute log =~ "mail provider unavailable"
      refute log =~ user.email

      refute Repo.exists?(from(t in UserToken, where: t.user_id == ^user.id and t.context == "reset_password"))

      stub(Bamboo.TestAdapter, :deliver, fn email, config ->
        Mimic.call_original(Bamboo.TestAdapter, :deliver, [email, config])
      end)

      token =
        extract_user_token(fn reset_password_url ->
          Accounts.deliver_user_reset_password_instructions(%{
            user: user,
            reset_password_url: reset_password_url
          })
        end)

      assert Accounts.get_user_by_reset_password_token(token).id == user.id
      assert_receive {:delivered_email, email}
      assert email.to == [nil: user.email]
    end

    test "a delivery failure preserves a replacement token if its own token was already removed", %{user: user} do
      {replacement_token, replacement_user_token} = UserToken.build_email_token(user, "reset_password")

      stub(Bamboo.TestAdapter, :deliver, fn _email, _config ->
        # A reset on another replica can remove the in-flight delivery's token.
        Repo.delete_all(UserToken.by_user_and_contexts_query(user, ["reset_password"]))
        Repo.insert!(replacement_user_token)
        {:error, Bamboo.ApiError.exception("mail provider unavailable")}
      end)

      assert {:error, :delivery_failed} =
               Accounts.deliver_user_reset_password_instructions(%{
                 user: user,
                 reset_password_url: &"https://example.com/users/reset_password/#{&1}"
               })

      assert Accounts.get_user_by_reset_password_token(replacement_token).id == user.id
    end

    test "sends token through notification", %{user: user} do
      token =
        extract_user_token(fn reset_password_url ->
          Accounts.deliver_user_reset_password_instructions(%{
            user: user,
            reset_password_url: reset_password_url
          })
        end)

      {:ok, token} = Base.url_decode64(token, padding: false)
      assert user_token = Repo.get_by(UserToken, token: :crypto.hash(:sha256, token))
      assert user_token.user_id == user.id
      assert user_token.sent_to == user.email
      assert user_token.context == "reset_password"
    end

    test "does not create another reset password token during the cooldown window", %{user: user} do
      reset_password_url = &"/users/reset_password/#{&1}"

      Accounts.deliver_user_reset_password_instructions(%{
        user: user,
        reset_password_url: reset_password_url
      })

      assert Repo.aggregate(
               from(t in UserToken, where: t.user_id == ^user.id and t.context == "reset_password"),
               :count,
               :id
             ) == 1

      assert :ok =
               Accounts.deliver_user_reset_password_instructions(%{
                 user: user,
                 reset_password_url: reset_password_url
               })

      assert Repo.aggregate(
               from(t in UserToken, where: t.user_id == ^user.id and t.context == "reset_password"),
               :count,
               :id
             ) == 1
    end
  end

  describe "get_user_by_reset_password_token/1" do
    setup do
      user = user_fixture()

      stub(Environment, :mailing_from_address, fn -> "noreply@tuist.dev" end)

      token =
        extract_user_token(fn reset_password_url ->
          Accounts.deliver_user_reset_password_instructions(%{
            user: user,
            reset_password_url: reset_password_url
          })
        end)

      %{user: user, token: token}
    end

    test "returns the user with valid token", %{user: %{id: id}, token: token} do
      assert %User{id: ^id} = Accounts.get_user_by_reset_password_token(token)
      assert Repo.get_by(UserToken, user_id: id)
    end

    test "does not return the user with invalid token", %{user: user} do
      refute Accounts.get_user_by_reset_password_token("oops")
      assert Repo.get_by(UserToken, user_id: user.id)
    end

    test "does not return the user if token expired", %{user: user, token: token} do
      {1, nil} = Repo.update_all(UserToken, set: [inserted_at: ~N[2020-01-01 00:00:00]])
      refute Accounts.get_user_by_reset_password_token(token)
      assert Repo.get_by(UserToken, user_id: user.id)
    end
  end

  describe "record_mailbox_proof/1" do
    test "records nothing once the account's address changed since it was read" do
      user = user_fixture(email: "before-#{System.unique_integer([:positive])}@example.com")
      user |> User.email_changeset(%{email: "after-#{user.id}@example.com"}) |> Repo.update!()

      assert {:ok, _} = Accounts.record_mailbox_proof(user)
      assert is_nil(Repo.get!(User, user.id).email_verified_at)
    end

    test "keeps a password the owner set through a reset link before confirming" do
      user = user_fixture(email: "reset-first-#{System.unique_integer([:positive])}@example.com", confirmed_at: nil)
      {token, user_token} = UserToken.build_email_token(user, "reset_password")
      Repo.insert!(user_token)
      {:ok, %{user: reset}} = Accounts.reset_user_password(token, %{"password" => "reset StrongP@ss 2038"})

      assert {:ok, _} = Accounts.record_mailbox_proof(reset)
      proven = Repo.get!(User, user.id)
      assert proven.confirmed_at
      assert User.valid_password?(proven, "reset StrongP@ss 2038")
    end

    test "link_oauth_identity_by_email/2 refuses an account renamed since it was matched" do
      user = user_fixture(email: "matched-#{System.unique_integer([:positive])}@example.com")
      user |> User.email_changeset(%{email: "renamed-#{user.id}@example.com"}) |> Repo.update!()

      assert {:error, :email_changed} =
               Accounts.link_oauth_identity_by_email(user, %{provider: :google, id_in_provider: "matched-uid"})

      assert {:error, :not_found} = Accounts.get_oauth2_identity(:google, "matched-uid")
      assert is_nil(Repo.get!(User, user.id).email_verified_at)
    end

    test "ends the sessions and CLI credentials started with the password it clears" do
      stub(Environment, :tuist_hosted?, fn -> false end)
      stub(Environment, :operator_email_domain_configured?, fn -> true end)
      stub(Environment, :operator_email_domain, fn -> "example.com" end)
      squatted = user_fixture(email: "squatted-#{System.unique_integer([:positive])}@example.com")
      squatter_session = Accounts.generate_user_session_token(squatted)
      TuistWeb.Endpoint.subscribe(UserToken.live_socket_id(squatter_session))
      {:ok, squatter_refresh, _} = Authentication.encode_and_sign(squatted, %{}, token_type: "refresh")
      device_code = "squat-#{squatted.id}"
      Accounts.create_device_code(device_code)
      Accounts.authenticate_device_code(device_code, squatted)

      Repo.insert!(%UserPasskey{
        user_id: squatted.id,
        name: "Squatter",
        credential_id: "c",
        public_key: "k",
        user_handle: "h"
      })

      Repo.insert!(%UserMFA{
        user_id: squatted.id,
        secret: "s",
        enrollment_session_hash: "h",
        enrollment_expires_at: DateTime.truncate(DateTime.utc_now(), :second),
        confirmed_at: DateTime.truncate(DateTime.utc_now(), :second)
      })

      oauth2_identity_fixture(
        user: squatted,
        provider: :oauth2,
        id_in_provider: "evil-#{squatted.id}",
        provider_organization_id: "https://idp.evil.example"
      )

      {:ok, _} = Accounts.link_oauth_identity_to_user(squatted, %{provider: :github, id_in_provider: "gh-#{squatted.id}"})

      assert {:ok, _} = Accounts.record_mailbox_proof(squatted)
      assert UserPasskey.list(squatted) == []

      assert {:error, :not_found} =
               Accounts.get_oauth2_identity(:oauth2, "evil-#{squatted.id}", "https://idp.evil.example")

      assert {:ok, _} = Accounts.get_oauth2_identity(:github, "gh-#{squatted.id}")
      # The app may be the operator's own, so the mailbox alone doesn't remove it.
      assert UserMFA.enabled?(squatted)
      refute Accounts.get_user_by_session_token(squatter_session)
      assert_receive %Broadcast{event: "disconnect"}
      refute Accounts.get_device_code(device_code)
      assert {:error, _} = Tuist.Guardian.resource_from_token(squatter_refresh, %{"typ" => "refresh"})
    end

    test "refuses credentials for the account as it was read before a proof cleared its password" do
      stub(Environment, :tuist_hosted?, fn -> false end)
      stub(Environment, :operator_email_domain_configured?, fn -> true end)
      stub(Environment, :operator_email_domain, fn -> "example.com" end)
      read = user_fixture(email: "read-first-#{System.unique_integer([:positive])}@example.com")

      assert {:ok, _} = Accounts.record_mailbox_proof(read)
      assert_raise MatchError, fn -> Accounts.generate_user_session_token(read) end

      assert {:error, :credentials_revoked} =
               Accounts.link_oauth_identity_to_user(read, %{
                 provider: :oauth2,
                 id_in_provider: "late-#{read.id}",
                 provider_organization_id: "https://idp.evil.example"
               })

      assert {:error, :credentials_revoked} = Authentication.encode_and_sign(read, %{}, token_type: "refresh")
    end

    test "keeps the credentials of a self-hosted account outside the operator domain" do
      stub(Environment, :tuist_hosted?, fn -> false end)
      stub(Environment, :operator_email_domain_configured?, fn -> true end)
      stub(Environment, :operator_email_domain, fn -> "ops.example.com" end)
      user = user_fixture(email: "member-#{System.unique_integer([:positive])}@example.com")
      session = Accounts.generate_user_session_token(user)

      assert {:ok, _} = Accounts.record_mailbox_proof(user)
      proven = Repo.get!(User, user.id)
      assert User.valid_password?(proven, valid_user_password())
      assert Accounts.get_user_by_session_token(session)
    end

    test "a proof made before the account's address was in the operator domain doesn't make it an operator" do
      stub(Environment, :tuist_hosted?, fn -> false end)
      stub(Environment, :operator_email_domain_configured?, fn -> false end)
      squatted = user_fixture(email: "early-#{System.unique_integer([:positive])}@corp.example.com")
      squatter_session = Accounts.generate_user_session_token(squatted)
      {:ok, _} = Accounts.record_mailbox_proof(squatted)

      stub(Environment, :operator_email_domain_configured?, fn -> true end)
      stub(Environment, :operator_email_domain, fn -> "corp.example.com" end)
      refute Accounts.tuist_operator?(Repo.get!(User, squatted.id))

      {:ok, _} = Accounts.record_mailbox_proof(Repo.get!(User, squatted.id))
      assert Accounts.tuist_operator?(Repo.get!(User, squatted.id))
      refute Accounts.get_user_by_session_token(squatter_session)
    end

    test "disconnects sessions revoked inside a caller's transaction only after it" do
      stub(Environment, :tuist_hosted?, fn -> false end)
      stub(Environment, :operator_email_domain_configured?, fn -> true end)
      stub(Environment, :operator_email_domain, fn -> "example.com" end)
      squatted = user_fixture(email: "nested-#{System.unique_integer([:positive])}@example.com")
      TuistWeb.Endpoint.subscribe(UserToken.live_socket_id(Accounts.generate_user_session_token(squatted)))

      {:ok, _} = Repo.transaction(fn -> Accounts.record_mailbox_proof(squatted) end)
      refute_received %Broadcast{event: "disconnect"}

      Accounts.disconnect_revoked_sessions()
      assert_received %Broadcast{event: "disconnect"}
    end

    test "a reset ends the CLI credentials started with a password nobody proved" do
      stub(Environment, :tuist_hosted?, fn -> false end)
      stub(Environment, :operator_email_domain_configured?, fn -> true end)
      stub(Environment, :operator_email_domain, fn -> "example.com" end)
      squatted = user_fixture(email: "squat-reset-#{System.unique_integer([:positive])}@example.com")
      {:ok, squatter_refresh, _} = Authentication.encode_and_sign(squatted, %{}, token_type: "refresh")
      {token, user_token} = UserToken.build_email_token(squatted, "reset_password")
      Repo.insert!(user_token)

      {:ok, _} = Accounts.reset_user_password(token, %{"password" => "reset StrongP@ss 2038"})
      assert {:error, _} = Tuist.Guardian.resource_from_token(squatter_refresh, %{"typ" => "refresh"})
    end

    test "link_oauth_identity_by_email/2 proves against the account as locked, not as matched" do
      stub(Environment, :skip_email_confirmation?, fn -> false end)
      matched = user_fixture(email: "stale-#{System.unique_integer([:positive])}@example.com", confirmed_at: nil)
      {token, user_token} = UserToken.build_email_token(matched, "reset_password")
      Repo.insert!(user_token)
      {:ok, _} = Accounts.reset_user_password(token, %{"password" => "reset StrongP@ss 2038"})

      assert {:ok, _} =
               Accounts.link_oauth_identity_by_email(matched, %{provider: :google, id_in_provider: "stale-#{matched.id}"})

      linked = Repo.get!(User, matched.id)
      assert linked.confirmed_at
      assert User.valid_password?(linked, "reset StrongP@ss 2038")
    end

    test "link_oauth_identity_by_email/2 accepts an identity a concurrent sign-in already linked" do
      user = user_fixture(email: "twice-#{System.unique_integer([:positive])}@example.com")
      attrs = %{provider: :github, id_in_provider: "twice-#{user.id}"}
      {:ok, _} = Accounts.link_oauth_identity_to_user(user, attrs)

      assert {:ok, %{user_id: user_id}} = Accounts.link_oauth_identity_by_email(user, attrs)
      assert user_id == user.id
    end

    for hosted? <- [true, false] do
      test "ends all access set up on an account SCIM created before its owner proves the address (hosted: #{hosted?})" do
        stub(Environment, :tuist_hosted?, fn -> unquote(hosted?) end)
        stub(Environment, :sso_require_login_domain_verification?, fn -> true end)

        {:ok, user} =
          Tuist.SCIM.provision_user(organization_fixture(), %{user_name: "scim-#{unique_integer()}@corp.example"})

        access = set_up_access(user)
        assert Enum.all?(Map.values(remaining_access(access)))

        assert {:ok, _} = Accounts.record_mailbox_proof(user)
        assert Enum.filter(remaining_access(access), &elem(&1, 1)) == []

        # What the owner sets up afterwards survives later proofs and resets.
        own = set_up_access(Accounts.get_user_by_id(user.id), age: 0)
        assert {:ok, _} = Accounts.record_mailbox_proof(Accounts.get_user_by_id(user.id))
        assert Enum.all?(Map.values(remaining_access(own)))

        reset_password(user)
        kept = remaining_access(own)
        refute kept.session
        assert Enum.all?(Map.values(Map.delete(kept, :session)))
      end
    end

    test "takes the owner's organization back from whoever held the account before the proof" do
      stub(Environment, :tuist_hosted?, fn -> true end)
      stub(Environment, :sso_require_login_domain_verification?, fn -> false end)

      {:ok, user} =
        Tuist.SCIM.provision_user(organization_fixture(), %{user_name: "taken-#{unique_integer()}@corp.example"})

      user = Repo.preload(user, :account)
      {:ok, organization} = Accounts.get_organization_by_id(user.account.organization_id)
      intruder = user_fixture()
      Accounts.add_user_to_organization(intruder, organization, role: :admin)

      {:ok, _} =
        Accounts.invite_user_to_organization("later@evil.example", %{inviter: user, to: organization, url: & &1})

      {:ok, _} =
        Accounts.update_organization(organization, %{
          sso_provider: :google,
          sso_organization_id: "evil-#{unique_integer()}.example",
          sso_enforced: true
        })

      Repo.insert!(%OrganizationAIConnection{
        organization_id: organization.id,
        name: "Intruder",
        base_url: "https://evil.example",
        api_key: "key"
      })

      user_role = fn -> Repo.get_by!(OrganizationRole, organization_id: organization.id, preset: :user) end
      delete = "account:organization:delete"
      {:ok, _} = Accounts.update_organization_role(user_role.(), %{permissions: [delete | user_role.().permissions]})

      reset_password(user)

      refute delete in user_role.().permissions

      event = fn type ->
        Repo.get_by!(OrganizationRoleEvent,
          organization_id: organization.id,
          event_type: type,
          source: :account_claim,
          actor_user_id: user.id
        )
      end

      assert %{role: "user", permissions_added: [], permissions_removed: [^delete]} = event.(:role_permissions_changed)
      assert %{previous_role: "admin", member_user_id: removed_id} = event.(:member_removed)
      assert removed_id == intruder.id

      {:ok, organization} = Accounts.get_organization_by_id(organization.id)
      assert Enum.map(Accounts.get_organization_members(organization), & &1.id) == [user.id]
      assert Accounts.organization_admin?(user, organization)
      assert organization |> Accounts.list_organization_invitations() |> elem(0) == []
      assert {organization.sso_provider, organization.sso_organization_id, organization.sso_enforced} == {nil, nil, false}
      refute Repo.get_by(OrganizationAIConnection, organization_id: organization.id)
    end

    test "ends that access after the organization that created the account is deleted" do
      stub(Environment, :tuist_hosted?, fn -> true end)
      organization = organization_fixture()
      {:ok, user} = Tuist.SCIM.provision_user(organization, %{user_name: "orphan-#{unique_integer()}@corp.example"})
      access = set_up_access(user)
      Accounts.delete_organization!(organization)
      assert Enum.all?(Map.values(remaining_access(access)))

      reset_password(user)
      assert Enum.filter(remaining_access(access), &elem(&1, 1)) == []
    end

    test "keeps the authenticator app of a SCIM-created account in the self-hosted operator domain" do
      stub(Environment, :tuist_hosted?, fn -> false end)
      stub(Environment, :operator_email_domain_configured?, fn -> false end)
      domain = "ops-#{unique_integer()}.example"
      {:ok, user} = Tuist.SCIM.provision_user(organization_fixture(), %{user_name: "operator@#{domain}"})
      access = set_up_access(user)

      # The instance names the domain its operators use only afterwards.
      stub(Environment, :operator_email_domain_configured?, fn -> true end)
      stub(Environment, :operator_email_domain, fn -> domain end)
      reset_password(user)

      assert Accounts.tuist_operator?(Repo.get!(User, user.id))
      assert access |> remaining_access() |> Enum.filter(&elem(&1, 1)) |> Keyword.keys() == [UserMFA]
    end

    test "keeps the access of a SCIM-created member whose organization verified the address's domain" do
      stub(Environment, :tuist_hosted?, fn -> true end)
      stub(Environment, :sso_require_login_domain_verification?, fn -> true end)
      domain = "verified-#{unique_integer()}.example"

      organization =
        organization_fixture(sso_login_domain: domain, sso_login_domain_verified_at: ~U[2026-07-24 12:00:00Z])

      {:ok, user} = Tuist.SCIM.provision_user(organization, %{user_name: "member@#{domain}"})
      access = set_up_access(user)

      assert {:ok, _} = Accounts.record_mailbox_proof(user)
      assert Repo.get!(User, user.id).email_verified_at
      assert Enum.all?(Map.values(remaining_access(access)))

      {:ok, colleague} = Tuist.SCIM.provision_user(organization, %{user_name: "colleague@#{domain}"})
      {:ok, colleague} = Tuist.SCIM.replace_user(organization, colleague.id, %{user_name: "renamed@#{domain}"})
      access = set_up_access(colleague)
      Accounts.delete_organization!(organization)
      assert {:ok, _} = Accounts.record_mailbox_proof(Repo.get!(User, colleague.id))
      assert Enum.all?(Map.values(remaining_access(access)))
    end

    test "keeps the access of a SCIM-created account its owner claimed before proofs were recorded" do
      stub(Environment, :tuist_hosted?, fn -> true end)

      {:ok, user} =
        Tuist.SCIM.provision_user(organization_fixture(), %{user_name: "early-#{unique_integer()}@corp.example"})

      {:ok, _} = Accounts.link_oauth_identity_to_user(user, %{provider: :google, id_in_provider: "early-#{user.id}"})
      access = set_up_access(user)

      assert {:ok, _} = Accounts.record_mailbox_proof(user)
      assert Enum.all?(Map.values(remaining_access(access)))
    end

    for claim <- ["sign-in", "reset"] do
      test "ends the access of an account SCIM renamed, with the identity of its earlier address, on a #{claim}" do
        stub(Environment, :tuist_hosted?, fn -> true end)
        stub(Environment, :skip_email_confirmation?, fn -> false end)

        domain = "evil-#{unique_integer()}.example"

        organization =
          organization_fixture(
            sso_provider: :google,
            sso_organization_id: domain,
            sso_login_domain: domain,
            sso_login_domain_verified_at: ~U[2026-07-24 12:00:00Z]
          )

        {:ok, user} = Tuist.SCIM.provision_user(organization, %{user_name: "x@#{organization.sso_organization_id}"})

        earlier = %{
          provider: :google,
          id_in_provider: "earlier-#{user.id}",
          provider_organization_id: organization.sso_organization_id
        }

        {:ok, _} = Accounts.link_oauth_identity_by_email(user, earlier)

        # As SCIM left it before renames were limited to the organization's login domain.
        renamed =
          User
          |> Repo.get!(user.id)
          |> Ecto.Changeset.change(
            email: "victim-#{user.id}@corp.example",
            email_verified_at: nil,
            scim_address_unproven: true
          )
          |> Repo.update!()

        access = set_up_access(renamed, sso_identity: false)
        stale = Repo.get!(User, user.id)

        case unquote(claim) do
          "sign-in" ->
            owner = %{provider: :google, id_in_provider: "owner-#{user.id}"}
            {:ok, _} = Accounts.link_oauth_identity_by_email(stale, owner)
            assert {:ok, _} = Accounts.get_oauth2_identity(:google, "owner-#{user.id}")

          "reset" ->
            reset_password(user)
        end

        refute Repo.get!(User, user.id).scim_address_unproven
        assert Enum.filter(remaining_access(access), &elem(&1, 1)) == []
        assert {:error, :not_found} = Accounts.get_oauth2_identity(:google, "earlier-#{user.id}")
        assert {:error, :credentials_revoked} = Accounts.issue_user_credential(stale, fn -> {:ok, :issued} end)
      end
    end

    test "keeps the access of a member SCIM renamed whose own provider reports the new address" do
      stub(Environment, :tuist_hosted?, fn -> true end)
      stub(Environment, :skip_email_confirmation?, fn -> false end)
      domain = "corp-#{unique_integer()}.example"

      organization =
        organization_fixture(
          sso_provider: :google,
          sso_organization_id: domain,
          sso_login_domain: domain,
          sso_login_domain_verified_at: ~U[2026-07-24 12:00:00Z]
        )

      {:ok, user} = Tuist.SCIM.provision_user(organization, %{user_name: "jane@#{organization.sso_organization_id}"})

      identity = %{
        provider: :google,
        id_in_provider: "jane-#{user.id}",
        provider_organization_id: organization.sso_organization_id
      }

      {:ok, _} = Accounts.link_oauth_identity_by_email(user, identity)

      {:ok, renamed} =
        Tuist.SCIM.replace_user(organization, user.id, %{user_name: "jane.doe@#{organization.sso_organization_id}"})

      access = set_up_access(renamed, sso_identity: false, age: 0)
      {:ok, _} = Accounts.record_returning_mailbox_proof(Repo.get!(User, user.id))
      proven = Repo.get!(User, user.id)
      assert proven.email_verified_at
      refute proven.scim_address_unproven
      assert Enum.all?(Map.values(remaining_access(access)))
      assert {:ok, _} = Accounts.get_oauth2_identity(:google, "jane-#{user.id}")
    end

    test "keeps the access of a SCIM-created account whose owner set a password before proofs were recorded" do
      stub(Environment, :tuist_hosted?, fn -> true end)
      {:ok, user} = Tuist.SCIM.provision_user(organization_fixture(), %{user_name: "pw-#{unique_integer()}@corp.example"})
      reset_password(user)
      user = User |> Repo.get!(user.id) |> Ecto.Changeset.change(email_verified_at: nil) |> Repo.update!()
      access = set_up_access(user, age: 0)

      assert {:ok, _} = Accounts.record_mailbox_proof(user)
      assert Enum.all?(Map.values(remaining_access(access)))
    end

    test "keeps a password on tuist.dev, where sign-ups always confirm their mailbox" do
      stub(Environment, :tuist_hosted?, fn -> true end)
      user = user_fixture(email: "hosted-#{System.unique_integer([:positive])}@example.com")

      assert {:ok, _} = Accounts.record_mailbox_proof(user)
      proven = Repo.get!(User, user.id)
      assert proven.email_verified_at
      assert User.valid_password?(proven, valid_user_password())
    end
  end

  describe "sandboxes of a SCIM-created account" do
    test "a running command and a port's access token stop working when the owner claims it" do
      stub(Environment, :tuist_hosted?, fn -> true end)
      stub(Tuist.FeatureFlags, :sandboxes_enabled?, fn _account -> true end)

      {:ok, user} =
        Tuist.SCIM.provision_user(organization_fixture(), %{user_name: "sandbox-#{unique_integer()}@corp.example"})

      sandbox = SandboxesFixtures.sandbox_fixture(account: user.account, created_by_user_id: user.id)
      port = Repo.insert!(%ExposedPort{sandbox_id: sandbox.id, port: 8080})
      earlier = DateTime.add(DateTime.utc_now(:second), -60)
      before_claim = command_claims(sandbox, earlier)
      assert {:ok, _, _} = CommandCredentials.account_grant(before_claim)

      {:ok, _} = Accounts.record_mailbox_proof(user)

      assert {:error, :sandbox_command_not_running} = CommandCredentials.account_grant(before_claim)
      assert Repo.reload!(port).token_generation == port.token_generation + 1
      assert {:ok, _, _} = CommandCredentials.account_grant(command_claims(sandbox, DateTime.utc_now(:second)))
    end
  end

  describe "issue_account_access/2" do
    test "gives no access for a user whose credentials were revoked since they were read" do
      stub(Environment, :tuist_hosted?, fn -> true end)

      {:ok, user} =
        Tuist.SCIM.provision_user(organization_fixture(), %{user_name: "late-#{unique_integer()}@corp.example"})

      create = fn -> Accounts.create_account_token(%{account: user.account, scopes: ["ci"], name: "late"}) end
      {:ok, _} = Accounts.record_mailbox_proof(user)

      assert {:error, :credentials_revoked} = Accounts.issue_account_access(user, create)
      refute Repo.exists?(from(t in AccountToken, where: t.account_id == ^user.account.id))
      assert {:ok, {%AccountToken{}, _}} = Accounts.issue_account_access(Repo.get!(User, user.id), create)

      webhook = %{
        "name" => "late",
        "url" => "https://hooks.example.com/late",
        "event_types" => [hd(WebhookEndpoint.supported_event_types())]
      }

      environment = %{
        kind: :claude_code,
        anthropic_environment_id: "ccpool_#{unique_integer()}",
        environment_key: "key",
        platform: :linux
      }

      owner = Repo.get!(User, user.id)

      assert {:error, :credentials_revoked} = Tuist.Webhooks.create_endpoint(user.account.id, webhook, user)
      assert {:ok, _, _} = Tuist.Webhooks.create_endpoint(user.account.id, webhook, owner)
      assert {:error, :credentials_revoked} = Tuist.Sandboxes.create_agent_environment(user.account, environment, user)
      assert {:ok, _} = Tuist.Sandboxes.create_agent_environment(user.account, environment, owner)
    end

    test "gives no access for an account token expired or deleted since the request authenticated" do
      account = user_fixture(preload: [:account]).account
      {:ok, {token, _}} = Accounts.create_account_token(%{account: account, scopes: ["ci"], name: "agent"})
      subject = %AuthenticatedAccount{account: account, scopes: ["mcp"], token_id: token.id}
      create = fn -> Accounts.create_account_token(%{account: account, scopes: ["ci"], name: "late"}) end

      assert {:ok, {%AccountToken{} = issued, _}} = Accounts.issue_account_access(subject, create)
      Repo.delete!(issued)

      Repo.update_all(from(t in AccountToken, where: t.id == ^token.id),
        set: [expires_at: DateTime.add(DateTime.utc_now(), -60)]
      )

      assert {:error, :credentials_revoked} = Accounts.issue_account_access(subject, create)
      Repo.delete!(token)

      assert {:error, :credentials_revoked} = Accounts.issue_account_access(subject, create)
      refute Repo.exists?(from(t in AccountToken, where: t.account_id == ^account.id))
    end

    test "returns the error of a creation that fails on a constraint" do
      user = user_fixture(preload: [:account])

      connect = fn ->
        Accounts.create_amp_workspace_connection(user.account, %{workspace_id: "123e4567-e89b-12d3-a456-426614174000"})
      end

      token = fn -> Accounts.create_account_token(%{account: user.account, scopes: ["ci"], name: "same"}) end

      for create <- [connect, token] do
        assert {:ok, _} = Accounts.issue_account_access(user, create)
        assert {:error, %Ecto.Changeset{}} = Accounts.issue_account_access(user, create)
      end
    end
  end

  describe "reset_user_password/2" do
    setup do
      user = user_fixture()
      {token, user_token} = UserToken.build_email_token(user, "reset_password")
      Repo.insert!(user_token)
      %{user: user, token: token}
    end

    test "updates the password", %{user: user, token: token} do
      assert {:error, %Ecto.Changeset{}} = Accounts.reset_user_password(token, %{"password" => "short"})

      {:ok, %{user: updated_user}} =
        Accounts.reset_user_password(token, %{"password" => "new valid password"})

      assert updated_user.id == user.id
      assert Repo.get!(User, user.id).email_verified_at
      assert Accounts.get_user_by_email_and_password(user.email, "new valid password")
      assert {:error, :invalid_token} = Accounts.reset_user_password(token, %{"password" => "another valid password"})
    end

    test "deletes all tokens for the given user", %{user: user, token: token} do
      _ = Accounts.generate_user_session_token(user)
      {:ok, _} = Accounts.reset_user_password(token, %{"password" => "new valid password"})
      refute Repo.get_by(UserToken, user_id: user.id)
    end

    test "returns revoked session live socket ids", %{user: user, token: token} do
      session_token = Accounts.generate_user_session_token(user)

      assert {:ok, %{revoked_session_live_socket_ids: [live_socket_id]}} =
               Accounts.reset_user_password(token, %{"password" => "new valid password"})

      assert live_socket_id == UserToken.live_socket_id(session_token)
    end
  end

  describe "update_organization/2" do
    test "updates organization with a google hosted domain" do
      # Given
      domain = unique_sso_domain()
      user = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(creator: user)

      # When
      {:ok, organization} =
        Accounts.update_organization(organization, %{
          sso_provider: :google,
          sso_organization_id: domain,
          sso_automatic_enrollment: true
        })

      # Then
      assert organization.sso_organization_id == domain
      assert organization.sso_provider == :google
    end

    test "updates organization with an okta hosted domain" do
      # Given
      provider_organization_id = unique_sso_domain("okta")
      user = AccountsFixtures.user_fixture()

      organization =
        AccountsFixtures.organization_fixture(
          creator: user,
          sso_login_domain: "example.com",
          sso_login_domain_verification_token: "verification-token",
          sso_login_domain_verified_at: ~U[2026-07-24 12:00:00Z]
        )

      # When
      {:ok, organization} =
        Accounts.update_organization(organization, %{
          sso_provider: :okta,
          sso_organization_id: provider_organization_id,
          sso_automatic_enrollment: true,
          oauth2_client_id: "client-id",
          oauth2_encrypted_client_secret: "client-secret",
          oauth2_authorize_url: "https://#{provider_organization_id}/oauth2/v1/authorize",
          oauth2_token_url: "https://#{provider_organization_id}/oauth2/v1/token",
          oauth2_user_info_url: "https://#{provider_organization_id}/oauth2/v1/userinfo"
        })

      # Then
      assert organization.sso_organization_id == provider_organization_id
      assert organization.sso_provider == :okta
    end

    test "assigns existing SSO users when enabling Google SSO" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      domain = unique_sso_domain()

      organization = AccountsFixtures.organization_fixture()

      # Create an existing user with Google OAuth2 identity
      existing_user =
        Accounts.find_or_create_user_from_oauth2(google_oauth_identity(domain, email: unique_email(domain, "user")))

      # Verify user is not yet assigned to organization
      refute Accounts.belongs_to_organization?(existing_user, organization)

      # When - Enable Google SSO for the organization
      {:ok, updated_organization} =
        Accounts.update_organization(organization, %{
          sso_provider: :google,
          sso_organization_id: domain,
          sso_automatic_enrollment: true
        })

      # Then
      assert updated_organization.sso_provider == :google
      assert updated_organization.sso_organization_id == domain

      # Existing SSO user should now be assigned to the organization with explicit role
      assert Accounts.belongs_to_organization?(existing_user, updated_organization)

      assert Accounts.get_user_role_in_organization(existing_user, updated_organization).name ==
               "user"
    end

    test "assigns existing SSO users when enabling Okta SSO" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      provider_organization_id = unique_sso_domain("okta")

      organization =
        AccountsFixtures.organization_fixture(
          sso_login_domain: "tuist.dev",
          sso_login_domain_verification_token: "verification-token",
          sso_login_domain_verified_at: ~U[2026-07-24 12:00:00Z],
          sso_automatic_enrollment: true
        )

      # Create an existing user with Okta OAuth2 identity
      existing_user = user_fixture(email: unique_email("tuist.dev", "user"))
      oauth2_identity_fixture(user: existing_user, provider: :okta, provider_organization_id: provider_organization_id)

      # Verify user is not yet assigned to organization
      refute Accounts.belongs_to_organization?(existing_user, organization)

      # When - Enable Okta SSO for the organization
      {:ok, updated_organization} =
        Accounts.update_organization(organization, %{
          sso_provider: :okta,
          sso_organization_id: provider_organization_id,
          oauth2_client_id: "client-id",
          oauth2_encrypted_client_secret: "client-secret",
          oauth2_authorize_url: "https://#{provider_organization_id}/oauth2/v1/authorize",
          oauth2_token_url: "https://#{provider_organization_id}/oauth2/v1/token",
          oauth2_user_info_url: "https://#{provider_organization_id}/oauth2/v1/userinfo"
        })

      # Then
      assert updated_organization.sso_provider == :okta
      assert updated_organization.sso_organization_id == provider_organization_id

      # Existing SSO user should now be assigned to the organization with explicit role
      assert Accounts.belongs_to_organization?(existing_user, updated_organization)

      assert Accounts.get_user_role_in_organization(existing_user, updated_organization).name ==
               "user"
    end

    test "does not assign users when SSO is updated but not newly enabled" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      existing_domain = unique_sso_domain("existing")
      new_domain = unique_sso_domain()

      # Create organization with SSO already enabled
      organization =
        AccountsFixtures.organization_fixture(
          sso_provider: :google,
          sso_organization_id: existing_domain
        )

      # Create a user with a domain that doesn't match any SSO organization yet
      other_user =
        Accounts.find_or_create_user_from_oauth2(
          google_oauth_identity(new_domain, email: unique_email(new_domain, "user"))
        )

      # Verify user is not assigned to organization (different domain)
      refute Accounts.belongs_to_organization?(other_user, organization)

      # When - Update SSO organization ID (not newly enabling)
      {:ok, updated_organization} =
        Accounts.update_organization(organization, %{
          sso_organization_id: new_domain
        })

      # Then
      assert updated_organization.sso_organization_id == new_domain

      # User should have SSO-based access (automatic through belongs_to_sso_organization)
      assert Accounts.belongs_to_sso_organization?(other_user, updated_organization)

      # But should NOT have an explicit role assignment (because SSO wasn't newly enabled)
      assert is_nil(Accounts.get_user_role_in_organization(other_user, updated_organization))
    end

    test "assigns multiple existing SSO users when enabling SSO" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      domain = unique_sso_domain()

      organization = AccountsFixtures.organization_fixture()

      # Create multiple existing users with Google OAuth2 identities
      user1 =
        Accounts.find_or_create_user_from_oauth2(google_oauth_identity(domain, email: unique_email(domain, "user1")))

      user2 =
        Accounts.find_or_create_user_from_oauth2(google_oauth_identity(domain, email: unique_email(domain, "user2")))

      # Verify users are not yet assigned to organization
      refute Accounts.belongs_to_organization?(user1, organization)
      refute Accounts.belongs_to_organization?(user2, organization)

      # When - Enable Google SSO for the organization
      {:ok, updated_organization} =
        Accounts.update_organization(organization, %{
          sso_provider: :google,
          sso_organization_id: domain,
          sso_automatic_enrollment: true
        })

      # Then
      # Both existing SSO users should now be assigned to the organization with explicit roles
      assert Accounts.belongs_to_organization?(user1, updated_organization)
      assert Accounts.belongs_to_organization?(user2, updated_organization)
      assert Accounts.get_user_role_in_organization(user1, updated_organization).name == "user"
      assert Accounts.get_user_role_in_organization(user2, updated_organization).name == "user"
    end
  end

  describe "find_or_create_user_from_oauth2/1" do
    test "creates a user from a github identity" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      email = unique_user_email()

      # When
      user =
        Accounts.find_or_create_user_from_oauth2(%{
          provider: :github,
          uid: System.unique_integer([:positive]),
          info: %{
            email: email
          }
        })

      # Then
      assert user.email == email
    end

    test "creates a user from a google identity with a hosted domain" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      domain = unique_sso_domain()
      uid = System.unique_integer([:positive])
      email = unique_email(domain)

      # When
      user =
        Accounts.find_or_create_user_from_oauth2(google_oauth_identity(domain, uid: uid, email: email))

      # Then
      assert user.email == email
      oauth2_identity = Accounts.get_oauth2_identity_by_provider_and_id(:google, uid)
      assert oauth2_identity.provider_organization_id == domain
    end

    test "creates a user from a google identity without a hosted domain" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      uid = System.unique_integer([:positive])
      email = unique_user_email()

      # When
      user =
        Accounts.find_or_create_user_from_oauth2(%{
          provider: :google,
          uid: uid,
          info: %{
            email: email
          },
          extra: %{
            raw_info: %{
              user: %{
                "hd" => nil
              }
            }
          }
        })

      # Then
      assert user.email == email
      oauth2_identity = Accounts.get_oauth2_identity_by_provider_and_id(:google, uid)
      assert oauth2_identity.provider_organization_id == nil
    end

    test "updates an existing user with a new github identity" do
      stub(Environment, :skip_email_confirmation?, fn -> false end)
      email = unique_user_email()
      user = user_fixture(email: email)

      got =
        Accounts.find_or_create_user_from_oauth2(%{
          provider: :github,
          uid: System.unique_integer([:positive]),
          info: %{
            email: email
          }
        })

      assert user.email == got.email
      assert Accounts.find_oauth2_identity(%{user: user, provider: :github})
    end

    test "claims an unconfirmed account matched by the provider's email and voids its registration password" do
      stub(Environment, :skip_email_confirmation?, fn -> false end)
      email = unique_user_email()
      {:ok, registered} = Accounts.create_user(email, password: "registrant password!", confirmed_at: nil)
      {encoded_confirmation, confirmation} = UserToken.build_email_token(registered, "confirm")
      Repo.insert!(confirmation)

      user = Accounts.find_or_create_user_from_oauth2(%{provider: :apple, uid: "apple-claim", info: %{email: email}})

      assert user.id == registered.id
      assert user.confirmed_at
      assert {:ok, %{user_id: user_id}} = Accounts.get_oauth2_identity(:apple, "apple-claim")
      assert user_id == registered.id

      assert Accounts.get_user_by_email_and_password(email, "registrant password!") ==
               {:error, :invalid_email_or_password}

      assert Accounts.confirm_user(encoded_confirmation) == :error
    end

    test "does not link an email-matched password account while email confirmation is skipped" do
      stub(Environment, :skip_email_confirmation?, fn -> true end)
      email = unique_user_email()
      {:ok, registered} = Accounts.create_user(email, password: "registrant password!")
      assert registered.confirmed_at

      assert Accounts.find_or_create_user_from_oauth2(%{provider: :apple, uid: "apple-refused", info: %{email: email}}) ==
               {:error, :email_not_proven}

      assert Accounts.get_oauth2_identity(:apple, "apple-refused") == {:error, :not_found}
      assert {:ok, _} = Accounts.get_user_by_email_and_password(email, "registrant password!")
    end

    test "links another provider while email confirmation is skipped once a provider proved the email" do
      stub(Environment, :skip_email_confirmation?, fn -> true end)
      email = unique_user_email()

      github_user =
        Accounts.find_or_create_user_from_oauth2(%{provider: :github, uid: "github-first", info: %{email: email}})

      user = Accounts.find_or_create_user_from_oauth2(%{provider: :apple, uid: "apple-second", info: %{email: email}})

      assert user.id == github_user.id
      assert {:ok, %{user_id: user_id}} = Accounts.get_oauth2_identity(:apple, "apple-second")
      assert user_id == github_user.id
    end

    test "a sign-in that loaded the account before a concurrent claim links without voiding the claim's session" do
      stub(Environment, :skip_email_confirmation?, fn -> false end)
      {:ok, stale} = Accounts.create_user(unique_user_email(), password: "registrant password!", confirmed_at: nil)
      attrs = %{provider: :github, id_in_provider: "github-race", provider_organization_id: nil}

      assert {:ok, _} = Accounts.link_oauth_identity_by_email(stale, attrs)
      session = Accounts.generate_user_session_token(Accounts.get_user_by_id(stale.id))

      assert {:ok, %{user_id: user_id}} = Accounts.link_oauth_identity_by_email(stale, attrs)
      assert user_id == stale.id
      assert %{id: session_user_id} = Accounts.get_user_by_session_token(session)
      assert session_user_id == stale.id
    end

    test "updates an existing user with a new okta identity" do
      email = unique_user_email()
      provider_organization_id = unique_sso_domain("okta")
      user = user_fixture(email: email)

      organization =
        AccountsFixtures.organization_fixture(
          sso_provider: :okta,
          sso_organization_id: provider_organization_id,
          oauth2_client_id: "client-id",
          oauth2_client_secret: "client-secret"
        )

      got =
        Accounts.find_or_create_user_from_oauth2(okta_oauth_identity(provider_organization_id, email: email),
          sso_organization_id: organization.id
        )

      assert user.email == got.email
      assert Accounts.find_oauth2_identity(%{user: user, provider: :okta})
    end

    test "handles reserved handle names by adding a suffix" do
      # When
      user =
        Accounts.find_or_create_user_from_oauth2(%{
          provider: :github,
          uid: System.unique_integer([:positive]),
          info: %{
            email: "admin@example.com"
          }
        })

      # Then
      assert user.email == "admin@example.com"
      account = Accounts.get_account_from_user(user)
      # The handle should be "admin-" followed by a random number
      assert String.starts_with?(account.name, "admin-")
      assert account.name != "admin"
    end
  end

  describe "authenticate_device_code/2" do
    test "approval cannot be redeemed after expiry or through a pending snapshot" do
      pending = Accounts.create_device_code("pending")
      {:ok, approved} = Accounts.authenticate_device_code(pending.code, user_fixture())
      assert {:error, :already_used} = Accounts.consume_device_code(pending)
      now = DateTime.from_naive!(pending.created_at, "Etc/UTC")
      stub(Tuist.Time, :utc_now, fn -> DateTime.add(now, Accounts.device_code_ttl_seconds() + 1) end)
      assert {:error, :expired} = Accounts.consume_device_code(approved)
      assert Accounts.get_device_code(pending.code).user_id == approved.user_id
    end

    test "every three-event sequence matches the one-use device flow" do
      user = user_fixture()
      events = [:approve, :consume, :expire]
      transitions = %{{:pending, :approve} => :approved, {:approved, :consume} => :used}

      for a <- events, b <- events, c <- events do
        code = Accounts.create_device_code("#{a}-#{b}-#{c}")
        deadline = code.created_at |> DateTime.from_naive!("Etc/UTC") |> DateTime.add(Accounts.device_code_ttl_seconds())
        stub(Tuist.Time, :utc_now, fn -> deadline end)

        Enum.reduce([a, b, c], :pending, fn event, state ->
          next = if event == :expire, do: :expired, else: Map.get(transitions, {state, event}, state)

          result =
            case event do
              :approve -> Accounts.authenticate_device_code(code.code, user)
              :consume -> Accounts.consume_device_code(Accounts.get_device_code(code.code))
              :expire -> stub(Tuist.Time, :utc_now, fn -> DateTime.add(deadline, 1) end)
            end

          if event != :expire, do: assert(match?({:ok, _}, result) == (next != state))
          assert Accounts.device_code_state(Accounts.get_device_code(code.code)) == next
          next
        end)
      end
    end

    test "authenticates existing DeviceCode" do
      # Given
      device_code = Accounts.create_device_code("AOKJ-1234")
      user = AccountsFixtures.user_fixture()

      # When
      {:ok, authenticated_device_code} = Accounts.authenticate_device_code(device_code.code, user)

      # Then
      assert device_code.authenticated == false
      assert authenticated_device_code.authenticated == true
      assert authenticated_device_code.user_id == user.id
    end
  end

  describe "get_account_from_customer_id/1" do
    test "returns {:ok, account} with the given customer_id" do
      # Given
      stub(Stripe.Customer, :create, fn _ -> {:ok, %Stripe.Customer{id: "customer_id"}} end)
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      customer_id = account.customer_id

      # When
      got = Accounts.get_account_from_customer_id(customer_id)

      # Then
      assert got == {:ok, account}
    end

    test "returns {:error, :not_found} if the account with the given customer_id does not exist" do
      # Given
      AccountsFixtures.user_fixture()

      # When
      got = Accounts.get_account_from_customer_id("unknown")

      # Then
      assert got == {:error, :not_found}
    end
  end

  describe "remove_user_from_organization/1" do
    test "removes a user from an organization" do
      # Given
      user = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture()
      Accounts.add_user_to_organization(user, organization, role: :user)

      # When
      :ok = Accounts.remove_user_from_organization(user, organization, source: :api)

      # Then
      assert Accounts.get_organization_members(organization, :user) == []

      assert [%OrganizationRoleEvent{source: :api, previous_role: "user", role: nil, actor_user_id: nil}] =
               Repo.all(
                 from(e in OrganizationRoleEvent,
                   where: e.member_user_id == ^user.id and e.event_type == :member_removed
                 )
               )
    end

    test "deletes only the invitations the member sent for that organization" do
      # Given
      admin = AccountsFixtures.user_fixture()
      member = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(creator: admin)
      other_organization = AccountsFixtures.organization_fixture(creator: admin)

      for organization <- [organization, other_organization], do: Accounts.add_user_to_organization(member, organization)

      invite = fn inviter, organization ->
        email = "invitee-#{System.unique_integer([:positive])}@example.com"
        {:ok, invitation} = Accounts.invite_user_to_organization(email, %{inviter: inviter, to: organization, url: & &1})
        invitation.id
      end

      sent = invite.(member, organization)
      kept = [invite.(admin, organization), invite.(member, other_organization)]

      # When
      :ok = Accounts.remove_user_from_organization(member, organization)

      # Then
      refute Accounts.get_invitation_by_id(sent)
      assert Enum.all?(kept, &Accounts.get_invitation_by_id/1)
    end

    test "refuses to remove the organization's last admin, but removes one of two" do
      # Given
      admin = AccountsFixtures.user_fixture()
      other_admin = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(creator: admin)
      Accounts.add_user_to_organization(other_admin, organization, role: :admin)

      # When
      :ok = Accounts.remove_user_from_organization(other_admin, organization, may_change_admins: true)
      result = Accounts.remove_user_from_organization(admin, organization, may_change_admins: true)

      # Then
      assert result == {:error, :last_admin}
      assert Accounts.organization_admin?(admin, organization) == true
      assert Accounts.organization_admin?(other_admin, organization) == false
    end

    test "removes a member of the SSO organization without deleting their account" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      domain = unique_sso_domain()

      organization =
        AccountsFixtures.organization_fixture(
          sso_provider: :google,
          sso_organization_id: domain
        )

      user =
        Accounts.find_or_create_user_from_oauth2(google_oauth_identity(domain))

      # When
      :ok = Accounts.remove_user_from_organization(user, organization)

      # Then
      assert Accounts.get_organization_members(organization, :user) == []
      assert Accounts.get_user_by_id(user.id)
    end

    test "unlinks the organization's own provider from a removed member's account" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      provider_organization_id = unique_sso_domain("okta")
      user = user_fixture(email: unique_email("tuist.dev", "user"))
      oauth2_identity_fixture(user: user, provider: :okta, provider_organization_id: provider_organization_id)

      {:ok, organization} =
        Accounts.update_organization(
          AccountsFixtures.organization_fixture(
            sso_login_domain: "tuist.dev",
            sso_login_domain_verification_token: "verification-token",
            sso_login_domain_verified_at: ~U[2026-07-24 12:00:00Z],
            sso_automatic_enrollment: true
          ),
          %{
            sso_provider: :okta,
            sso_organization_id: provider_organization_id,
            oauth2_client_id: "client-id",
            oauth2_encrypted_client_secret: "client-secret",
            oauth2_authorize_url: "https://#{provider_organization_id}/oauth2/v1/authorize",
            oauth2_token_url: "https://#{provider_organization_id}/oauth2/v1/token",
            oauth2_user_info_url: "https://#{provider_organization_id}/oauth2/v1/userinfo"
          }
        )

      assert Accounts.belongs_to_organization?(user, organization)

      # When
      :ok = Accounts.remove_user_from_organization(user, organization)

      # Then
      assert Accounts.get_user_by_id(user.id)
      refute Accounts.belongs_to_organization?(user, organization)
      assert Accounts.find_oauth2_identity(%{user: user, provider: :okta}) == nil
    end

    test "returns :ok if a user does not belong to the organization" do
      # Given
      user = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture()

      # When
      got = Accounts.remove_user_from_organization(user, organization)

      # Then
      assert got == :ok
    end
  end

  describe "add_user_to_organization/3" do
    test "does not create duplicate roles when called twice with same role" do
      # Given
      user = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture()

      # When - Add user to organization twice with :user role
      :ok = Accounts.add_user_to_organization(user, organization, role: :user)
      :ok = Accounts.add_user_to_organization(user, organization, role: :user)

      # Then - Should only have one role/user_role for this user+organization
      roles =
        Repo.all(
          from(ur in UserRole,
            join: r in Role,
            on: ur.role_id == r.id,
            where:
              ur.user_id == ^user.id and r.resource_type == "Organization" and
                r.resource_id == ^organization.id,
            select: r
          )
        )

      assert length(roles) == 1
      assert hd(roles).name == "user"
    end

    test "does not create duplicate roles when called twice with different roles" do
      # Given
      user = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture()

      # When - Add user as :user, then try to add again as :admin (should not create duplicate)
      :ok = Accounts.add_user_to_organization(user, organization, role: :user)
      :ok = Accounts.add_user_to_organization(user, organization, role: :admin)

      # Then - Should only have one role (the first one created)
      roles =
        Repo.all(
          from(ur in UserRole,
            join: r in Role,
            on: ur.role_id == r.id,
            where:
              ur.user_id == ^user.id and r.resource_type == "Organization" and
                r.resource_id == ^organization.id,
            select: r
          )
        )

      # The second call should be a no-op if a role already exists
      assert length(roles) == 1
    end
  end

  describe "update_user_role_in_organization/3" do
    test "Updates user role from user to admin" do
      # Given
      admin = AccountsFixtures.user_fixture()
      user = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(creator: admin)
      Accounts.add_user_to_organization(user, organization, role: :user)

      # When
      {:ok, _} = Accounts.update_user_role_in_organization(user, organization, :admin)

      # Then
      assert Accounts.organization_admin?(user, organization) == true
    end

    test "Updates user role from admin to user" do
      # Given
      admin = AccountsFixtures.user_fixture()
      user = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(creator: admin)
      Accounts.add_user_to_organization(user, organization, role: :admin)

      # When
      {:ok, _} =
        Accounts.update_user_role_in_organization(user, organization, :user,
          actor: admin,
          source: :dashboard,
          may_change_admins: true
        )

      # Then
      assert Accounts.organization_admin?(user, organization) == false

      assert [
               %OrganizationRoleEvent{
                 event_type: :member_role_changed,
                 source: :dashboard,
                 previous_role: "admin",
                 role: "user"
               } = event
             ] =
               Repo.all(
                 from(e in OrganizationRoleEvent,
                   where: e.organization_id == ^organization.id and e.member_user_id == ^user.id,
                   where: e.event_type == :member_role_changed
                 )
               )

      assert event.actor_user_id == admin.id
    end

    test "refuses to demote or remove an admin unless the caller says it may" do
      # Given
      admin = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture()
      Accounts.add_user_to_organization(admin, organization, role: :admin)

      # When / Then
      assert Accounts.update_user_role_in_organization(admin, organization, :user) == {:error, :admin_required}
      assert Accounts.remove_user_from_organization(admin, organization) == {:error, :admin_required}
      assert Accounts.organization_admin?(admin, organization)
    end

    test "refuses to demote the organization's last admin" do
      # Given
      admin = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(creator: admin)

      # When
      result = Accounts.update_user_role_in_organization(admin, organization, :user, may_change_admins: true)

      # Then
      assert result == {:error, :last_admin}
      assert Accounts.organization_admin?(admin, organization) == true
    end

    test "demotes the last admin when the caller doesn't enforce the guard, as SCIM does" do
      # Given
      admin = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(creator: admin)

      # When
      {:ok, _} =
        Accounts.update_user_role_in_organization(admin, organization, :user,
          enforce_last_admin: false,
          may_change_admins: true
        )

      # Then
      assert Accounts.organization_admin?(admin, organization) == false
    end
  end

  describe "get_organization_members/1" do
    test "returns admins of an organization" do
      # Given
      user_one = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(creator: user_one)
      user_two = AccountsFixtures.user_fixture()
      Accounts.add_user_to_organization(user_two, organization, role: :user)
      user_three = AccountsFixtures.user_fixture()
      Accounts.add_user_to_organization(user_three, organization, role: :admin)

      organization_two = AccountsFixtures.organization_fixture()
      Accounts.add_user_to_organization(user_one, organization_two, role: :admin)

      # When
      got = Accounts.get_organization_members(organization, :admin)

      # Then
      assert [user_one.id, user_three.id] == got |> Enum.map(& &1.id) |> Enum.sort()
    end

    test "returns users of an organization" do
      # Given
      user_one = AccountsFixtures.user_fixture()
      domain = unique_sso_domain()

      organization =
        AccountsFixtures.organization_fixture(
          sso_provider: :google,
          sso_organization_id: domain
        )

      Accounts.add_user_to_organization(user_one, organization, role: :user)
      user_two = AccountsFixtures.user_fixture()
      Accounts.add_user_to_organization(user_two, organization, role: :admin)
      user_three = AccountsFixtures.user_fixture()
      Accounts.add_user_to_organization(user_three, organization, role: :user)

      organization_two = AccountsFixtures.organization_fixture()
      Accounts.add_user_to_organization(user_one, organization_two, role: :user)

      # When
      got = Accounts.get_organization_members(organization, :user)

      # Then
      assert [user_one.id, user_three.id] == got |> Enum.map(& &1.id) |> Enum.sort()
    end

    test "returns users of an organization with a google hosted domain" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      user_one = AccountsFixtures.user_fixture()
      domain = unique_sso_domain()
      other_domain = unique_sso_domain("tools")

      organization =
        AccountsFixtures.organization_fixture(
          sso_provider: :google,
          sso_organization_id: domain,
          sso_automatic_enrollment: true
        )

      Accounts.add_user_to_organization(user_one, organization, role: :user)
      AccountsFixtures.user_fixture()

      user_three =
        Accounts.find_or_create_user_from_oauth2(google_oauth_identity(domain))

      Accounts.find_or_create_user_from_oauth2(
        google_oauth_identity(other_domain, email: unique_email(other_domain, "tools"))
      )

      # When
      got = Accounts.get_organization_members(organization, :user)

      # Then
      assert [user_one.id, user_three.id] == got |> Enum.map(& &1.id) |> Enum.sort()
    end

    test "returns users of an organization with a given okta id" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      user_one = AccountsFixtures.user_fixture()
      provider_organization_id = unique_sso_domain("okta")
      other_provider_organization_id = unique_sso_domain("different-org")

      organization =
        AccountsFixtures.organization_fixture(
          sso_provider: :okta,
          sso_organization_id: provider_organization_id,
          sso_automatic_enrollment: true,
          sso_login_domain: "tuist.dev",
          sso_login_domain_verified_at: ~U[2026-07-24 12:00:00Z],
          oauth2_client_id: "client-id",
          oauth2_client_secret: "client-secret"
        )

      Accounts.add_user_to_organization(user_one, organization, role: :user)
      AccountsFixtures.user_fixture()

      user_three =
        Accounts.find_or_create_user_from_oauth2(okta_oauth_identity(provider_organization_id),
          sso_organization_id: organization.id
        )

      oauth2_identity_fixture(
        user: user_fixture(email: unique_email("tuist.dev", "tools")),
        provider: :okta,
        provider_organization_id: other_provider_organization_id
      )

      # When
      got = Accounts.get_organization_members(organization, :user)

      # Then
      assert [user_one.id, user_three.id] == got |> Enum.map(& &1.id) |> Enum.sort()
    end
  end

  describe "list_organization_members_with_role/2 with SSO" do
    test "includes SSO users for organizations with Google SSO" do
      user_one = AccountsFixtures.user_fixture()
      domain = unique_sso_domain()

      organization =
        AccountsFixtures.organization_fixture(
          creator: user_one,
          sso_provider: :google,
          sso_organization_id: domain,
          sso_automatic_enrollment: true
        )

      # Create an SSO user
      sso_user =
        Accounts.find_or_create_user_from_oauth2(google_oauth_identity(domain, email: unique_email(domain, "sso")))

      # Add a regular user
      user_two = AccountsFixtures.user_fixture()
      Accounts.add_user_to_organization(user_two, organization, role: :user)

      # When
      got =
        organization
        |> Accounts.list_organization_members_with_role()
        |> elem(0)
        |> Enum.sort(&(hd(&1).id < hd(&2).id))

      # Then - should include admin, regular user, and SSO user
      assert length(got) == 3
      assert Enum.any?(got, fn [user, role] -> user.id == user_one.id and role == "admin" end)
      assert Enum.any?(got, fn [user, role] -> user.id == user_two.id and role == "user" end)
      assert Enum.any?(got, fn [user, role] -> user.id == sso_user.id and role == "user" end)
    end

    test "includes SSO users for organizations with Okta SSO" do
      user_one = AccountsFixtures.user_fixture()
      provider_organization_id = unique_sso_domain("okta")

      organization =
        AccountsFixtures.organization_fixture(
          creator: user_one,
          sso_provider: :okta,
          sso_organization_id: provider_organization_id,
          oauth2_client_id: "client-id",
          oauth2_client_secret: "client-secret",
          sso_automatic_enrollment: true,
          sso_login_domain: "tuist.dev",
          sso_login_domain_verified_at: ~U[2026-07-24 12:00:00Z]
        )

      # Create an SSO user
      sso_user =
        Accounts.find_or_create_user_from_oauth2(
          okta_oauth_identity(provider_organization_id, email: unique_email("tuist.dev", "okta")),
          sso_organization_id: organization.id
        )

      # When
      got =
        organization
        |> Accounts.list_organization_members_with_role()
        |> elem(0)
        |> Enum.sort(&(hd(&1).id < hd(&2).id))

      # Then - should include admin and SSO user
      assert length(got) == 2
      assert Enum.any?(got, fn [user, role] -> user.id == user_one.id and role == "admin" end)
      assert Enum.any?(got, fn [user, role] -> user.id == sso_user.id and role == "user" end)
    end
  end

  describe "list_organization_members_with_role/2" do
    test "paginates members ordered by account name with the total count" do
      creator = AccountsFixtures.user_fixture(handle: "aaa-creator#{System.unique_integer([:positive])}")
      organization = AccountsFixtures.organization_fixture(creator: creator)

      members =
        for index <- 1..4 do
          user = AccountsFixtures.user_fixture(handle: "member-#{index}-#{System.unique_integer([:positive])}")
          Accounts.add_user_to_organization(user, organization, role: :user)
          user
        end

      other_organization = AccountsFixtures.organization_fixture()
      Accounts.add_user_to_organization(hd(members), other_organization, role: :admin)

      # When
      {first_page, first_total} = Accounts.list_organization_members_with_role(organization, page: 1, page_size: 3)
      {second_page, second_total} = Accounts.list_organization_members_with_role(organization, page: 2, page_size: 3)

      # Then
      assert first_total == 5
      assert second_total == 5

      assert Enum.map(first_page ++ second_page, fn [user, role] -> {user.id, role} end) ==
               [{creator.id, "admin"} | Enum.map(members, &{&1.id, "user"})]

      assert Enum.all?(first_page, fn [user, _role] -> user.account.name end)
    end

    test "filters members by email or account name, case-insensitively" do
      creator = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(creator: creator)
      by_email = AccountsFixtures.user_fixture(email: "Alice-#{System.unique_integer([:positive])}@example.com")
      by_name = AccountsFixtures.user_fixture(handle: "alice-#{System.unique_integer([:positive])}")
      Accounts.add_user_to_organization(by_email, organization)
      Accounts.add_user_to_organization(by_name, organization)

      # When
      {members, total} = Accounts.list_organization_members_with_role(organization, search: "ALICE")

      # Then
      assert total == 2
      assert members |> Enum.map(fn [user, _role] -> user.id end) |> Enum.sort() == Enum.sort([by_email.id, by_name.id])
    end

    test "treats LIKE wildcards in the search term literally" do
      creator = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(creator: creator)

      # When
      {members, total} = Accounts.list_organization_members_with_role(organization, search: "%")

      # Then
      assert members == []
      assert total == 0
    end
  end

  describe "list_organization_invitations/2" do
    test "paginates the organization's invitations newest first with the total count" do
      inviter = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(creator: inviter)
      other_organization = AccountsFixtures.organization_fixture(creator: inviter)

      invitations =
        for index <- 1..3 do
          {:ok, invitation} =
            Accounts.invite_user_to_organization("invitee-#{index}@tuist.dev", %{
              inviter: inviter,
              to: organization,
              url: &"/auth/invitations/#{&1}"
            })

          Repo.update_all(
            from(i in Invitation, where: i.id == ^invitation.id),
            set: [created_at: NaiveDateTime.add(~N[2026-01-01 00:00:00], index, :day)]
          )

          invitation
        end

      Accounts.invite_user_to_organization("other@tuist.dev", %{
        inviter: inviter,
        to: other_organization,
        url: &"/auth/invitations/#{&1}"
      })

      # When
      {first_page, first_total} = Accounts.list_organization_invitations(organization, page: 1, page_size: 2)
      {second_page, second_total} = Accounts.list_organization_invitations(organization, page: 2, page_size: 2)

      # Then
      assert first_total == 3
      assert second_total == 3
      assert Enum.map(first_page ++ second_page, & &1.id) == invitations |> Enum.reverse() |> Enum.map(& &1.id)
    end

    test "filters invitations by invitee email, case-insensitively, with LIKE wildcards taken literally" do
      inviter = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(creator: inviter)

      {:ok, alice} =
        Accounts.invite_user_to_organization("alice@tuist.dev", %{
          inviter: inviter,
          to: organization,
          url: &"/auth/invitations/#{&1}"
        })

      Accounts.invite_user_to_organization("bob@tuist.dev", %{
        inviter: inviter,
        to: organization,
        url: &"/auth/invitations/#{&1}"
      })

      # When / Then
      assert {[%{id: id}], 1} = Accounts.list_organization_invitations(organization, search: "ALICE")
      assert id == alice.id
      assert {[], 0} = Accounts.list_organization_invitations(organization, search: "%")
    end
  end

  describe "account_token/1" do
    test "an inactive or missing creator cannot regain access when their workspace is detached" do
      creator = AccountsFixtures.user_fixture()
      workspace = AccountsFixtures.organization_fixture().account
      params = %{account: workspace, scopes: ["project:cache:read"], name: "personal"}
      {:ok, {token, secret}} = Accounts.create_account_token(Map.put(params, :created_by_account, creator.account))
      {:ok, {_, shared}} = Accounts.create_account_token(%{params | name: "shared"})

      row = from(t in AccountToken, where: t.id == ^token.id)
      Repo.update_all(row, set: [creator_kind: "user", created_by_user_id: AccountsFixtures.user_fixture().id])
      assert {:error, :inactive_user} = Accounts.account_token(secret)
      Repo.update_all(row, set: [created_by_user_id: creator.id])
      assert {:ok, _} = Accounts.account_token(secret)
      Repo.update_all(from(u in User, where: u.id == ^creator.id), set: [active: false])
      assert {:error, :inactive_user} = Accounts.account_token(secret)
      Repo.update_all(from(a in Account, where: a.id == ^creator.account.id), set: [user_id: nil])
      assert {:error, :inactive_user} = Accounts.account_token(secret)
      Repo.update_all(from(u in User, where: u.id == ^creator.id), set: [active: true])
      assert {:ok, _} = Accounts.account_token(secret)
      Repo.delete!(creator)
      assert {:error, :inactive_user} = Accounts.account_token(secret)
      assert {:ok, _} = Accounts.account_token(shared)
    end

    test "returns account token" do
      # Given
      account = AccountsFixtures.user_fixture(preload: [:account]).account

      {:ok, {account_token, account_token_value}} =
        Accounts.create_account_token(%{account: account, scopes: ["project:cache:read"], name: "test-token"})

      # When
      {:ok, got} = Accounts.account_token(account_token_value)

      # Then
      assert got.id == account_token.id
    end

    test "checks a token's digest, and rejects a wrong secret, without its bcrypt hash" do
      account = AccountsFixtures.user_fixture(preload: [:account]).account

      {:ok, {account_token, value}} =
        Accounts.create_account_token(%{account: account, scopes: ["project:cache:read"], name: "digest-token"})

      Repo.update_all(from(t in AccountToken, where: t.id == ^account_token.id), set: [encrypted_token_hash: "unusable"])
      [audience, id, secret] = String.split(value, "_")

      assert {:ok, %{id: id_got}} = Accounts.account_token(value)
      assert id_got == account_token.id
      assert {:error, :invalid_token} = Accounts.account_token("#{audience}_#{id}_#{secret}x")
    end

    test "gives a token created before digests its digest on its first bcrypt match" do
      account = AccountsFixtures.user_fixture(preload: [:account]).account

      {:ok, {account_token, value}} =
        Accounts.create_account_token(%{account: account, scopes: ["project:cache:read"], name: "legacy-token"})

      Repo.update_all(from(t in AccountToken, where: t.id == ^account_token.id), set: [token_digest: nil])
      [audience, id, secret] = String.split(value, "_")

      assert {:error, :invalid_token} = Accounts.account_token("#{audience}_#{id}_#{secret}x")
      assert is_nil(Repo.get!(AccountToken, account_token.id).token_digest)

      assert {:ok, _} = Accounts.account_token(value)
      assert is_binary(Repo.get!(AccountToken, account_token.id).token_digest)

      Repo.update_all(from(t in AccountToken, where: t.id == ^account_token.id), set: [encrypted_token_hash: "unusable"])
      assert {:ok, _} = Accounts.account_token(value)
      assert {:error, :invalid_token} = Accounts.account_token("#{audience}_#{id}_#{secret}x")
    end

    test "returns invalid if the token is invalid" do
      # When
      got = Accounts.account_token("invalid-token")

      # Then
      assert {:error, :invalid_token} == got
    end

    test "returns invalid if the token root schema is valid, but the UUIDv7 component is invalid" do
      # When
      got = Accounts.account_token("audience_token-id-as-invalid-uuidv7_hash")

      # Then
      assert {:error, :invalid_token} == got
    end

    test "returns not found if the token does not exist" do
      # When
      got = Accounts.account_token("tuist_0fcc7a05-4f0d-490d-8545-1fe3171a2880_some-hash")

      # Then
      assert {:error, :not_found} == got
    end
  end

  describe "create_account_token/1" do
    test "creates account token" do
      # Given
      account = AccountsFixtures.user_fixture(preload: [:account]).account

      expect(Base64, :encode, fn _ -> "generated-hash" end)

      # When
      {:ok, {_, got_token_value}} =
        Accounts.create_account_token(%{
          account: account,
          scopes: ["project:cache:read"],
          name: "my-token"
        })

      # Then
      %{id: token_id} = Repo.one(AccountToken)
      assert "tuist_#{token_id}_generated-hash" == got_token_value
    end

    test "creates account token with all_projects: false by default" do
      # Given
      account = AccountsFixtures.user_fixture(preload: [:account]).account

      # When
      {:ok, {token, _}} =
        Accounts.create_account_token(%{
          account: account,
          scopes: ["project:cache:read"],
          name: "default-token"
        })

      # Then
      assert token.all_projects == false
    end

    test "creates account token with all_projects: true when explicitly set" do
      # Given
      account = AccountsFixtures.user_fixture(preload: [:account]).account

      # When
      {:ok, {token, _}} =
        Accounts.create_account_token(%{
          account: account,
          scopes: ["project:cache:read"],
          name: "all-projects-token",
          all_projects: true
        })

      # Then
      assert token.all_projects == true
    end

    test "creates account token with project restrictions" do
      # Given
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      # When
      {:ok, {token, _}} =
        Accounts.create_account_token(%{
          account: account,
          scopes: ["project:cache:read"],
          name: "restricted-token",
          all_projects: false,
          project_ids: [project.id]
        })

      # Then
      assert token.all_projects == false
      token_with_projects = Repo.preload(token, :projects)
      assert length(token_with_projects.projects) == 1
      assert hd(token_with_projects.projects).id == project.id
    end

    test "creates account token with multiple project restrictions" do
      # Given
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      project1 = ProjectsFixtures.project_fixture(account_id: account.id)
      project2 = ProjectsFixtures.project_fixture(account_id: account.id)

      # When
      {:ok, {token, _}} =
        Accounts.create_account_token(%{
          account: account,
          scopes: ["project:cache:read"],
          name: "multi-project-token",
          all_projects: false,
          project_ids: [project1.id, project2.id]
        })

      # Then
      assert token.all_projects == false
      token_with_projects = Repo.preload(token, :projects)
      assert length(token_with_projects.projects) == 2
      project_ids = Enum.map(token_with_projects.projects, & &1.id)
      assert project1.id in project_ids
      assert project2.id in project_ids
    end
  end

  describe "list_account_tokens/2" do
    test "returns tokens for the account with pagination" do
      # Given
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      AccountsFixtures.account_token_fixture(account: account, name: "token-1")
      AccountsFixtures.account_token_fixture(account: account, name: "token-2")

      # When
      {tokens, meta} = Accounts.list_account_tokens(account, %{page: 1, page_size: 10})

      # Then
      assert length(tokens) == 2
      assert meta.total_count == 2
    end

    test "does not return tokens from other accounts" do
      # Given
      account1 = AccountsFixtures.user_fixture(preload: [:account]).account
      account2 = AccountsFixtures.user_fixture(preload: [:account]).account
      AccountsFixtures.account_token_fixture(account: account1, name: "token-1")
      AccountsFixtures.account_token_fixture(account: account2, name: "token-2")

      # When
      {tokens, _meta} = Accounts.list_account_tokens(account1)

      # Then
      assert length(tokens) == 1
      assert hd(tokens).name == "token-1"
    end

    test "preloads projects association" do
      # Given
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      {:ok, {_token, _}} =
        Accounts.create_account_token(%{
          account: account,
          scopes: ["project:cache:read"],
          name: "restricted-token",
          all_projects: false,
          project_ids: [project.id]
        })

      # When
      {tokens, _meta} = Accounts.list_account_tokens(account)

      # Then
      assert length(tokens) == 1
      token = hd(tokens)
      assert Ecto.assoc_loaded?(token.projects)
      assert length(token.projects) == 1
      assert hd(token.projects).id == project.id
    end
  end

  describe "get_account_token/3" do
    test "returns token when found" do
      # Given
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      token = AccountsFixtures.account_token_fixture(account: account, name: "my-token")

      # When
      {:ok, found_token} = Accounts.get_account_token(account, token.id)

      # Then
      assert found_token.id == token.id
      assert found_token.name == "my-token"
    end

    test "returns error when token ID is invalid" do
      # Given
      account = AccountsFixtures.user_fixture(preload: [:account]).account

      # When
      result = Accounts.get_account_token(account, "not-a-token-id")

      # Then
      assert {:error, :not_found} == result
    end

    test "does not return token from different account" do
      # Given
      account1 = AccountsFixtures.user_fixture(preload: [:account]).account
      account2 = AccountsFixtures.user_fixture(preload: [:account]).account
      token = AccountsFixtures.account_token_fixture(account: account1, name: "my-token")

      # When
      result = Accounts.get_account_token(account2, token.id)

      # Then
      assert {:error, :not_found} == result
    end

    test "preloads specified associations" do
      # Given
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      token = AccountsFixtures.account_token_fixture(account: account, name: "my-token")

      # When
      {:ok, found_token} = Accounts.get_account_token(account, token.id, preload: [:projects])

      # Then
      assert Ecto.assoc_loaded?(found_token.projects)
    end
  end

  describe "get_account_token_by_name/3" do
    test "returns token when found" do
      # Given
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      token = AccountsFixtures.account_token_fixture(account: account, name: "my-token")

      # When
      {:ok, found_token} = Accounts.get_account_token_by_name(account, "my-token")

      # Then
      assert found_token.id == token.id
      assert found_token.name == "my-token"
    end

    test "returns error when token not found" do
      # Given
      account = AccountsFixtures.user_fixture(preload: [:account]).account

      # When
      result = Accounts.get_account_token_by_name(account, "non-existent")

      # Then
      assert {:error, :not_found} == result
    end

    test "does not return token from different account" do
      # Given
      account1 = AccountsFixtures.user_fixture(preload: [:account]).account
      account2 = AccountsFixtures.user_fixture(preload: [:account]).account
      AccountsFixtures.account_token_fixture(account: account1, name: "shared-name")

      # When
      result = Accounts.get_account_token_by_name(account2, "shared-name")

      # Then
      assert {:error, :not_found} == result
    end

    test "preloads specified associations" do
      # Given
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      AccountsFixtures.account_token_fixture(account: account, name: "my-token")

      # When
      {:ok, found_token} =
        Accounts.get_account_token_by_name(account, "my-token", preload: [:projects])

      # Then
      assert Ecto.assoc_loaded?(found_token.projects)
    end
  end

  describe "delete_account_token/1" do
    test "deletes an account token" do
      # Given
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      token = AccountsFixtures.account_token_fixture(account: account, name: "token-to-delete")

      # When
      {:ok, deleted_token} = Accounts.delete_account_token(token)

      # Then
      assert deleted_token.id == token.id
      assert {:ok, _} = Accounts.delete_account_token(token)
      assert {:error, :not_found} == Accounts.get_account_token_by_name(account, "token-to-delete")
    end

    test "deletes an account token with project associations" do
      # Given
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      {:ok, {token, _}} =
        Accounts.create_account_token(%{
          account: account,
          scopes: ["project:cache:read"],
          name: "restricted-token",
          all_projects: false,
          project_ids: [project.id]
        })

      # When
      {:ok, _} = Accounts.delete_account_token(token)

      # Then
      assert {:error, :not_found} == Accounts.get_account_token_by_name(account, "restricted-token")
    end
  end

  describe "account_token_expired?/1" do
    test "returns false when expires_at is nil" do
      # Given
      token = %AccountToken{expires_at: nil}

      # When/Then
      refute Accounts.account_token_expired?(token)
    end

    test "returns false when expires_at is in the future" do
      # Given
      token = %AccountToken{expires_at: DateTime.add(DateTime.utc_now(), 1, :hour)}

      # When/Then
      refute Accounts.account_token_expired?(token)
    end

    test "returns true when expires_at is in the past" do
      # Given
      token = %AccountToken{expires_at: DateTime.add(DateTime.utc_now(), -1, :hour)}

      # When/Then
      assert Accounts.account_token_expired?(token)
    end
  end

  describe "find_unassigned_sso_users/3" do
    test "finds users with matching SSO credentials not assigned to organization" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      domain = unique_sso_domain()

      # Create organization without SSO initially
      organization = AccountsFixtures.organization_fixture()

      # Create a user with matching Google OAuth2 identity
      unassigned_user =
        Accounts.find_or_create_user_from_oauth2(google_oauth_identity(domain, email: unique_email(domain, "unassigned")))

      # Create a user already assigned to the organization
      assigned_user =
        Accounts.find_or_create_user_from_oauth2(google_oauth_identity(domain, email: unique_email(domain, "assigned")))

      Accounts.add_user_to_organization(assigned_user, organization, role: :user)

      # Create a user with different SSO provider
      different_provider_user =
        Accounts.find_or_create_user_from_oauth2(%{
          provider: :github,
          uid: System.unique_integer([:positive]),
          info: %{email: unique_email(domain, "github")}
        })

      # When
      unassigned_users = Accounts.find_unassigned_sso_users(organization, :google, domain)

      # Then
      user_ids = Enum.map(unassigned_users, & &1.id)
      assert unassigned_user.id in user_ids
      refute assigned_user.id in user_ids
      refute different_provider_user.id in user_ids
    end

    test "returns empty list when no matching users exist" do
      # Given
      domain = unique_sso_domain()

      organization =
        AccountsFixtures.organization_fixture(
          sso_provider: :google,
          sso_organization_id: domain
        )

      # When
      unassigned_users = Accounts.find_unassigned_sso_users(organization, :google, domain)

      # Then
      assert unassigned_users == []
    end
  end

  describe "assign_existing_sso_users_to_organization/3" do
    test "assigns matching SSO users to organization and returns count" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      domain = unique_sso_domain()
      organization = AccountsFixtures.organization_fixture()

      # Create multiple users with matching Google OAuth2 identities
      user1 =
        Accounts.find_or_create_user_from_oauth2(google_oauth_identity(domain, email: unique_email(domain, "user1")))

      user2 =
        Accounts.find_or_create_user_from_oauth2(google_oauth_identity(domain, email: unique_email(domain, "user2")))

      # Verify users are not assigned to organization
      refute Accounts.belongs_to_organization?(user1, organization)
      refute Accounts.belongs_to_organization?(user2, organization)

      # When
      organization = %{
        organization
        | sso_provider: :google,
          sso_organization_id: domain,
          sso_automatic_enrollment: true
      }

      count =
        Accounts.assign_existing_sso_users_to_organization(organization, :google, domain)

      # Then
      assert count == 2
      assert Accounts.belongs_to_organization?(user1, organization)
      assert Accounts.belongs_to_organization?(user2, organization)
      assert Accounts.get_user_role_in_organization(user1, organization).name == "user"
      assert Accounts.get_user_role_in_organization(user2, organization).name == "user"
    end

    test "returns 0 when no matching users exist" do
      # Given
      domain = unique_sso_domain()
      organization = AccountsFixtures.organization_fixture()

      # When
      count =
        Accounts.assign_existing_sso_users_to_organization(organization, :google, domain)

      # Then
      assert count == 0
    end
  end

  describe "delete_account/1" do
    setup do
      # Account deletion purges the account's runner cache-volume masters from
      # object storage; stub it so tests don't reach real storage.
      stub(Tuist.Storage, :delete_all_objects, fn _prefix, _actor -> {:ok, 0} end)
      :ok
    end

    test "deletes a user account successfully" do
      # Given
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      # When
      Accounts.delete_account!(account)

      # Then
      assert Accounts.get_user_by_id(user.id) == nil
      assert Accounts.get_account_by_id(account.id) == {:error, :not_found}
      assert_enqueued(worker: DeleteDetailsWorker, args: %{project_ids: [project.id]})
      assert_enqueued(worker: DeleteAccountArtifactsWorker, args: %{account_id: account.id})
    end

    test "deletes an organization account successfully" do
      # Given
      user = AccountsFixtures.user_fixture()
      {:ok, organization} = Accounts.create_organization(%{name: "test-org", creator: user})
      account = Accounts.get_account_from_organization(organization)
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      # When
      Accounts.delete_account!(account)

      # Then
      assert Accounts.get_organization_by_id(organization.id) == {:error, :not_found}
      assert Accounts.get_account_by_id(account.id) == {:error, :not_found}
      assert_enqueued(worker: DeleteDetailsWorker, args: %{project_ids: [project.id]})
      assert_enqueued(worker: DeleteAccountArtifactsWorker, args: %{account_id: account.id})
    end

    test "refuses to delete either account type if artifact cleanup cannot be durably enqueued" do
      user = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture()
      accounts = [Accounts.get_account_from_user(user), Accounts.get_account_from_organization(organization)]

      for account <- accounts, unavailable <- [:delete_account_artifacts, :delete_once_details] do
        expect(Oban, :insert, 2, fn
          multi, ^unavailable, _ ->
            Ecto.Multi.run(multi, unavailable, fn _repo, _changes -> {:error, :queue_unavailable} end)

          multi, name, changeset ->
            Mimic.call_original(Oban, :insert, [multi, name, changeset])
        end)

        assert_raise MatchError, fn -> Accounts.delete_account!(account) end
        assert {:ok, _account} = Accounts.get_account_by_id(account.id)
        refute_enqueued(worker: DeleteAccountArtifactsWorker, args: %{account_id: account.id})
      end

      assert Accounts.get_user_by_id(user.id)
      assert {:ok, _organization} = Accounts.get_organization_by_id(organization.id)
    end

    test "purges the account's runner cache-volume masters, Actions and GitLab caches, sandbox archives, simulator artifacts, remote build patches and saved simulators from object storage" do
      # Given
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      test_pid = self()

      expect(Tuist.Storage, :delete_all_objects, 7, fn prefix, _actor ->
        send(test_pid, {:purged, prefix})
        {:ok, 0}
      end)

      # When
      Accounts.delete_account!(account)

      # Then
      assert_receive {:purged, "runner-volume-masters/" <> rest}
      assert rest == "#{account.id}/"
      assert_receive {:purged, "runner-actions-cache/" <> rest}
      assert rest == "#{account.id}/"
      assert_receive {:purged, gitlab_cache_prefix}
      assert gitlab_cache_prefix == "runner-gitlab-cache/#{account.id}/"
      assert_receive {:purged, sandbox_archives_prefix}
      assert sandbox_archives_prefix == "sandbox-archives/#{account.id}/"
      assert_receive {:purged, simulator_artifacts_prefix}
      assert simulator_artifacts_prefix == "simulator-artifacts/#{account.id}/"
      assert_receive {:purged, remote_build_sources_prefix}
      assert remote_build_sources_prefix == "runner-remote-builds/#{account.id}/"
      assert_receive {:purged, saved_simulators_prefix}
      assert saved_simulators_prefix == "simulator-saves/#{account.id}/"
    end

    test "a failed purge does not skip other account storage families" do
      # Given
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      test_pid = self()

      stub(Tuist.Storage, :delete_all_objects, fn
        "runner-volume-masters/" <> _, _actor ->
          raise "storage down"

        "sandbox-archives/" <> _, _actor ->
          raise "archive storage down"

        prefix, _actor ->
          send(test_pid, {:purged, prefix})
          {:ok, 0}
      end)

      # When
      Accounts.delete_account!(account)

      # Then
      assert_received {:purged, "runner-actions-cache/" <> _}
      assert_receive {:purged, "runner-gitlab-cache/" <> _}
      assert_received {:purged, "simulator-artifacts/" <> _}
    end

    test "account deletion still succeeds when the cache-master purge fails" do
      # Given
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      stub(Tuist.Storage, :delete_all_objects, fn _prefix, _actor -> raise "storage down" end)

      # When / Then — the best-effort purge is rescued, deletion proceeds.
      Accounts.delete_account!(account)
      assert Accounts.get_account_by_id(account.id) == {:error, :not_found}
    end

    test "tears the account's Kura servers out of the cluster before its rows cascade away" do
      # Given
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      test_pid = self()

      expect(Tuist.Kura, :destroy_servers_for_account, fn account_id ->
        # The rows the reconciler would need must still be readable here: once
        # the account is gone they cascade, and nothing can reclaim the
        # workload afterwards.
        send(test_pid, {:kura_teardown, account_id, Accounts.get_account_by_id(account_id)})
        :ok
      end)

      # When
      Accounts.delete_account!(account)

      # Then
      assert_receive {:kura_teardown, account_id, {:ok, _account}}
      assert account_id == account.id
      assert Accounts.get_account_by_id(account.id) == {:error, :not_found}
    end

    test "account deletion still succeeds when the Kura teardown fails" do
      # Given
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      stub(Tuist.Kura, :destroy_servers_for_account, fn _account_id -> raise "cluster unreachable" end)

      # When / Then
      Accounts.delete_account!(account)
      assert Accounts.get_account_by_id(account.id) == {:error, :not_found}
    end
  end

  describe "sso_configured?/0" do
    test "returns false when no organization has SSO configured" do
      AccountsFixtures.organization_fixture()

      refute Accounts.sso_configured?()
    end

    test "returns true when an organization has Okta SSO configured" do
      AccountsFixtures.organization_fixture(
        sso_provider: :okta,
        sso_organization_id: "company.okta.com",
        oauth2_client_id: "client-id",
        oauth2_client_secret: "client-secret"
      )

      assert Accounts.sso_configured?()
    end

    test "returns true when an organization has generic OAuth2 SSO configured" do
      AccountsFixtures.organization_fixture(
        sso_provider: :oauth2,
        sso_organization_id: "https://id.company.com",
        oauth2_client_id: "client-id",
        oauth2_client_secret: "client-secret",
        oauth2_authorize_url: "https://id.company.com/authorize",
        oauth2_token_url: "https://id.company.com/token",
        oauth2_user_info_url: "https://id.company.com/userinfo"
      )

      assert Accounts.sso_configured?()
    end

    test "returns false when the only SSO organization uses Google" do
      AccountsFixtures.organization_fixture(sso_provider: :google, sso_organization_id: "company.com")

      refute Accounts.sso_configured?()
    end
  end

  describe "sso_organization_for_user_email/1" do
    test "returns organization when user exists and has okta organization" do
      user = AccountsFixtures.user_fixture()

      organization =
        AccountsFixtures.organization_fixture(
          creator: user,
          sso_provider: :okta,
          sso_organization_id: "company.okta.com",
          oauth2_client_id: "client-id",
          oauth2_client_secret: "client-secret"
        )

      {:ok, got_organization} = Accounts.sso_organization_for_user_email(user.email)

      assert got_organization.id == organization.id
      assert got_organization.sso_provider == :okta
    end

    test "returns error when user does not exist" do
      assert {:error, :not_found} ==
               Accounts.sso_organization_for_user_email("nonexistent@example.com")
    end

    test "returns error when user exists but has no SSO organization" do
      user = AccountsFixtures.user_fixture()

      assert {:error, :not_found} == Accounts.sso_organization_for_user_email(user.email)
    end

    test "returns error when user has organization but no sso configured" do
      user = AccountsFixtures.user_fixture()
      AccountsFixtures.organization_fixture(creator: user)

      assert {:error, :not_found} == Accounts.sso_organization_for_user_email(user.email)
    end

    test "returns error when user has google sso instead of okta" do
      user = AccountsFixtures.user_fixture()

      AccountsFixtures.organization_fixture(
        creator: user,
        sso_provider: :google,
        sso_organization_id: "company.com"
      )

      assert {:error, :not_found} == Accounts.sso_organization_for_user_email(user.email)
    end

    test "falls back to domain-based matching for okta when user is not in SSO organization" do
      creator = AccountsFixtures.user_fixture()

      organization =
        AccountsFixtures.organization_fixture(
          creator: creator,
          sso_provider: :okta,
          sso_organization_id: "example.okta.com",
          sso_login_domain: "example.com",
          sso_login_domain_verification_token: "verification-token",
          sso_login_domain_verified_at: ~U[2026-07-24 12:00:00Z],
          oauth2_client_id: "client-id",
          oauth2_client_secret: "client-secret"
        )

      {:ok, got_organization} =
        Accounts.sso_organization_for_user_email("someone@example.com")

      assert got_organization.id == organization.id
    end

    test "falls back to domain-based matching for custom oauth2 when user is not in SSO organization" do
      creator = AccountsFixtures.user_fixture()

      organization =
        AccountsFixtures.organization_fixture(
          creator: creator,
          sso_provider: :oauth2,
          sso_organization_id: "https://example.com",
          sso_login_domain: "example.com",
          sso_login_domain_verification_token: "verification-token",
          sso_login_domain_verified_at: ~U[2026-07-24 12:00:00Z],
          oauth2_client_id: "client-id",
          oauth2_client_secret: "client-secret",
          oauth2_authorize_url: "https://example.com/authorize",
          oauth2_token_url: "https://example.com/token",
          oauth2_user_info_url: "https://example.com/userinfo"
        )

      {:ok, got_organization} =
        Accounts.sso_organization_for_user_email("someone@example.com")

      assert got_organization.id == organization.id
    end

    test "does not discover an organization from an unverified login domain" do
      AccountsFixtures.organization_fixture(
        sso_provider: :oauth2,
        sso_organization_id: "https://login.example.net",
        sso_login_domain: "example.com",
        sso_login_domain_verification_token: "verification-token",
        oauth2_client_id: "client-id",
        oauth2_client_secret: "client-secret",
        oauth2_authorize_url: "https://login.example.net/authorize",
        oauth2_token_url: "https://login.example.net/token",
        oauth2_user_info_url: "https://login.example.net/userinfo"
      )

      assert {:error, :not_found} ==
               Accounts.sso_organization_for_user_email("someone@example.com")
    end

    test "does not discover a former compatibility-mode organization for nonmembers" do
      organization =
        AccountsFixtures.organization_fixture(
          sso_provider: :oauth2,
          sso_organization_id: "https://example.com",
          existing_sso_configuration: true,
          oauth2_client_id: "client-id",
          oauth2_client_secret: "client-secret",
          oauth2_authorize_url: "https://example.com/authorize",
          oauth2_token_url: "https://example.com/token",
          oauth2_user_info_url: "https://example.com/userinfo"
        )

      assert {:error, :not_found} = Accounts.sso_organization_for_user_email("someone@example.com")
      member = AccountsFixtures.user_fixture(email: "member@example.com")
      Accounts.add_user_to_organization(member, organization)
      assert {:ok, discovered_organization} = Accounts.sso_organization_for_user_email(member.email)
      assert discovered_organization.id == organization.id
    end

    test "prefers a verified login domain over an overlapping legacy provider identifier" do
      verified_organization =
        AccountsFixtures.organization_fixture(
          sso_provider: :oauth2,
          sso_organization_id: "https://login.example.net",
          sso_login_domain: "example.com",
          sso_login_domain_verification_token: "verification-token",
          sso_login_domain_verified_at: ~U[2026-07-24 12:00:00Z],
          oauth2_client_id: "client-id",
          oauth2_client_secret: "client-secret",
          oauth2_authorize_url: "https://login.example.net/authorize",
          oauth2_token_url: "https://login.example.net/token",
          oauth2_user_info_url: "https://login.example.net/userinfo"
        )

      AccountsFixtures.organization_fixture(
        sso_provider: :okta,
        sso_organization_id: "example.okta.com",
        existing_sso_configuration: true,
        oauth2_client_id: "legacy-client-id",
        oauth2_client_secret: "legacy-client-secret"
      )

      assert {:ok, discovered_organization} =
               Accounts.sso_organization_for_user_email("someone@example.com")

      assert discovered_organization.id == verified_organization.id
    end

    test "does not apply the legacy provider-identifier heuristic to a new organization" do
      AccountsFixtures.organization_fixture(
        sso_provider: :oauth2,
        sso_organization_id: "https://example.com",
        oauth2_client_id: "client-id",
        oauth2_client_secret: "client-secret",
        oauth2_authorize_url: "https://example.com/authorize",
        oauth2_token_url: "https://example.com/token",
        oauth2_user_info_url: "https://example.com/userinfo"
      )

      assert {:error, :not_found} ==
               Accounts.sso_organization_for_user_email("someone@example.com")
    end

    test "domain-based fallback returns error when no matching organization" do
      assert {:error, :not_found} ==
               Accounts.sso_organization_for_user_email("someone@nomatch.com")
    end

    test "domain-based fallback skips Google SSO organizations" do
      creator = AccountsFixtures.user_fixture()

      _google_org =
        AccountsFixtures.organization_fixture(
          creator: creator,
          sso_provider: :google,
          sso_organization_id: "example.com"
        )

      assert {:error, :not_found} ==
               Accounts.sso_organization_for_user_email("someone@example.com")
    end
  end

  describe "sso_automatic_enrollment_allowed?/2" do
    test "allows a matching verified login domain" do
      organization =
        AccountsFixtures.organization_fixture(
          sso_login_domain: "example.com",
          sso_login_domain_verification_token: "verification-token",
          sso_login_domain_verified_at: ~U[2026-07-24 12:00:00Z],
          sso_automatic_enrollment: true
        )

      assert Accounts.sso_automatic_enrollment_allowed?(organization, "Person@EXAMPLE.COM")
      refute Accounts.sso_automatic_enrollment_allowed?(organization, "person@other.example")
    end

    test "rejects an unverified login domain" do
      organization =
        AccountsFixtures.organization_fixture(
          sso_login_domain: "example.com",
          sso_login_domain_verification_token: "verification-token"
        )

      refute Accounts.sso_automatic_enrollment_allowed?(organization, "person@example.com")
    end

    test "rejects enrollment when the policy is disabled" do
      organization =
        AccountsFixtures.organization_fixture(
          sso_login_domain: "example.com",
          sso_login_domain_verification_token: "verification-token",
          sso_login_domain_verified_at: ~U[2026-07-24 12:00:00Z],
          sso_automatic_enrollment: false
        )

      refute Accounts.sso_automatic_enrollment_allowed?(organization, "person@example.com")
    end

    test "fails closed when a custom configuration has no login domain" do
      organization =
        AccountsFixtures.organization_fixture(
          sso_automatic_enrollment: true,
          sso_login_domain_verified_at: ~U[2026-07-24 12:00:00Z]
        )

      refute Accounts.sso_automatic_enrollment_allowed?(organization, "person@example.com")
      refute Accounts.sso_automatic_enrollment_allowed?(organization, "invalid-email")
      refute Accounts.sso_identity_linking_allowed?(organization, "person@example.com")
    end

    test "trusts the signed Google hosted-domain match for secondary email domains" do
      organization =
        AccountsFixtures.organization_fixture(
          sso_provider: :google,
          sso_organization_id: "primary.example",
          sso_automatic_enrollment: true
        )

      assert Accounts.sso_automatic_enrollment_allowed?(organization, "person@secondary.example")
    end

    test "blocks enrollment for a former compatibility-mode organization without a domain" do
      organization =
        AccountsFixtures.organization_fixture(
          sso_provider: :oauth2,
          sso_organization_id: "https://login.vendor.example",
          sso_automatic_enrollment: true,
          existing_sso_configuration: true,
          oauth2_client_id: "client-id",
          oauth2_client_secret: "client-secret",
          oauth2_authorize_url: "https://login.vendor.example/authorize",
          oauth2_token_url: "https://login.vendor.example/token",
          oauth2_user_info_url: "https://login.vendor.example/userinfo"
        )

      refute Accounts.sso_automatic_enrollment_allowed?(organization, "person@unrelated.example")
      refute Accounts.sso_new_user_enrollment_allowed?(organization, "person@unrelated.example", false)
      refute Accounts.sso_identity_linking_allowed?(organization, "person@unrelated.example")
    end

    test "blocks enrollment for a former compatibility-mode organization with an unverified domain" do
      organization =
        AccountsFixtures.organization_fixture(
          sso_provider: :oauth2,
          sso_organization_id: "https://login.vendor.example",
          sso_automatic_enrollment: true,
          existing_sso_configuration: true,
          sso_login_domain: "example.com",
          sso_login_domain_verification_token: "verification-token",
          oauth2_client_id: "client-id",
          oauth2_client_secret: "client-secret",
          oauth2_authorize_url: "https://login.vendor.example/authorize",
          oauth2_token_url: "https://login.vendor.example/token",
          oauth2_user_info_url: "https://login.vendor.example/userinfo"
        )

      refute Accounts.sso_automatic_enrollment_allowed?(organization, "person@example.com")
      refute Accounts.sso_new_user_enrollment_allowed?(organization, "person@example.com", false)
      refute Accounts.sso_automatic_enrollment_allowed?(organization, "person@unrelated.example")
      refute Accounts.sso_new_user_enrollment_allowed?(organization, "person@unrelated.example", false)

      refute Accounts.sso_new_user_enrollment_allowed?(organization, "person@example.com", true)
      refute Accounts.sso_identity_linking_allowed?(organization, "person@example.com")
    end

    test "allows identity linking through a verified domain when automatic enrollment is disabled" do
      organization =
        AccountsFixtures.organization_fixture(
          sso_login_domain: "example.com",
          sso_login_domain_verification_token: "verification-token",
          sso_login_domain_verified_at: ~U[2026-07-24 12:00:00Z],
          sso_automatic_enrollment: false
        )

      assert Accounts.sso_identity_linking_allowed?(organization, "person@example.com")
      refute Accounts.sso_automatic_enrollment_allowed?(organization, "person@example.com")
    end
  end

  describe "verify_sso_login_domain/1" do
    test "marks the domain as verified when the expected text record exists" do
      organization =
        AccountsFixtures.organization_fixture(
          sso_login_domain: "example.com",
          sso_login_domain_verification_token: "verification-token",
          existing_sso_configuration: true
        )

      expect(SSOLoginDomainVerification, :verified?, fn "example.com", "verification-token" -> true end)

      assert {:ok, verified_organization} = Accounts.verify_sso_login_domain(organization)
      assert verified_organization.sso_login_domain_verified_at

      assert verified_organization.sso_login_domain_last_verified_at ==
               verified_organization.sso_login_domain_verified_at
    end

    test "keeps the domain pending when the expected text record is absent" do
      organization =
        AccountsFixtures.organization_fixture(
          sso_login_domain: "example.com",
          sso_login_domain_verification_token: "verification-token"
        )

      expect(SSOLoginDomainVerification, :verified?, fn "example.com", "verification-token" -> false end)

      assert {:error, :verification_record_not_found} =
               Accounts.verify_sso_login_domain(organization)
    end

    test "does not verify a domain that changed while its text record was being checked" do
      organization =
        AccountsFixtures.organization_fixture(
          sso_login_domain: "example.com",
          sso_login_domain_verification_token: "verification-token"
        )

      expect(SSOLoginDomainVerification, :verified?, fn "example.com", "verification-token" ->
        assert {:ok, _updated_organization} =
                 Accounts.update_organization(organization, %{sso_login_domain: "other.example"})

        true
      end)

      assert {:error, :verification_record_not_found} =
               Accounts.verify_sso_login_domain(organization)

      assert {:ok, updated_organization} = Accounts.get_organization_by_id(organization.id)
      assert updated_organization.sso_login_domain == "other.example"
      refute updated_organization.sso_login_domain_verified_at
    end

    test "does not allow a general organization update to forge verification" do
      organization =
        AccountsFixtures.organization_fixture(
          sso_login_domain: "example.com",
          sso_login_domain_verification_token: "verification-token"
        )

      assert {:ok, updated_organization} =
               Accounts.update_organization(organization, %{
                 sso_login_domain_verification_token: "forged-token",
                 sso_login_domain_verified_at: ~U[2026-07-24 12:00:00Z]
               })

      assert updated_organization.sso_login_domain_verification_token == "verification-token"
      refute updated_organization.sso_login_domain_verified_at
    end
  end

  describe "get_oauth2_identity/2" do
    test "returns {:ok, identity} when OAuth2 identity exists" do
      # Given
      provider = :github
      uid = System.unique_integer([:positive])

      user =
        Accounts.find_or_create_user_from_oauth2(%{
          provider: provider,
          uid: uid,
          info: %{email: "oauth-exists-test-#{uid}@example.com"}
        })

      # When
      {:ok, identity} = Accounts.get_oauth2_identity(provider, uid)

      # Then
      assert identity.provider == provider
      assert identity.id_in_provider == to_string(uid)
      assert identity.user.id == user.id
    end

    test "returns {:error, :not_found} when OAuth2 identity does not exist" do
      # When/Then
      assert {:error, :not_found} = Accounts.get_oauth2_identity(:github, "nonexistent-uid")
    end

    test "returns {:error, :not_found} for different provider with same uid" do
      # Given
      uid = System.unique_integer([:positive])

      Accounts.find_or_create_user_from_oauth2(%{
        provider: :github,
        uid: uid,
        info: %{email: "oauth-provider-test-#{uid}@example.com"}
      })

      # When/Then
      assert {:error, :not_found} = Accounts.get_oauth2_identity(:google, uid)
    end
  end

  describe "link_oauth_identity_to_user/2" do
    test "links OAuth identity to an existing user" do
      # Given
      user = user_fixture(email: "existing-user@example.com")

      attrs = %{
        provider: :google,
        id_in_provider: "google-uid-#{System.unique_integer([:positive])}",
        provider_organization_id: nil
      }

      # When
      {:ok, oauth_identity} = Accounts.link_oauth_identity_to_user(user, attrs)

      # Then
      assert oauth_identity.user_id == user.id
      assert oauth_identity.provider == :google
      assert oauth_identity.id_in_provider == to_string(attrs.id_in_provider)
    end

    test "the linked OAuth identity can be retrieved" do
      # Given
      user = user_fixture(email: "link-test@example.com")
      uid = "google-uid-#{System.unique_integer([:positive])}"

      attrs = %{
        provider: :google,
        id_in_provider: uid,
        provider_organization_id: nil
      }

      # When
      {:ok, _oauth_identity} = Accounts.link_oauth_identity_to_user(user, attrs)

      # Then
      {:ok, retrieved} = Accounts.get_oauth2_identity(:google, uid)
      assert retrieved.user.id == user.id
    end

    test "allows the same user and provider subject under different issuers" do
      # Given
      user = user_fixture(email: "multi-issuer@example.com")
      uid = "shared-sub-#{System.unique_integer([:positive])}"

      [first_attrs, second_attrs] =
        for issuer <- [unique_sso_domain("first"), unique_sso_domain("second")] do
          organization =
            AccountsFixtures.organization_fixture(
              sso_provider: :oauth2,
              sso_organization_id: "https://#{issuer}",
              oauth2_client_id: "client-id",
              oauth2_client_secret: "client-secret",
              oauth2_authorize_url: "https://#{issuer}/authorize",
              oauth2_token_url: "https://#{issuer}/token",
              oauth2_user_info_url: "https://#{issuer}/userinfo"
            )

          %{
            provider: :oauth2,
            id_in_provider: uid,
            provider_organization_id: "https://#{issuer}",
            organization_id: organization.id
          }
        end

      # When
      {:ok, first_identity} = Accounts.link_oauth_identity_to_user(user, first_attrs)
      {:ok, second_identity} = Accounts.link_oauth_identity_to_user(user, second_attrs)

      # Then
      refute first_identity.id == second_identity.id
      assert first_identity.user_id == user.id
      assert second_identity.user_id == user.id
    end

    test "returns the existing identity when the same link is inserted twice" do
      # Given
      user = user_fixture(email: "duplicate-link@example.com")

      attrs = %{
        provider: :google,
        id_in_provider: "google-uid-#{System.unique_integer([:positive])}",
        provider_organization_id: nil
      }

      # When
      {:ok, first_identity} = Accounts.link_oauth_identity_to_user(user, attrs)
      {:ok, second_identity} = Accounts.link_oauth_identity_to_user(user, attrs)

      # Then
      assert second_identity.id == first_identity.id
    end

    test "assigns user to SSO organization when provider_organization_id matches" do
      # Given
      organization =
        organization_fixture(
          sso_provider: :google,
          sso_organization_id: "link-sso-test.io",
          sso_automatic_enrollment: true
        )

      user = user_fixture(email: "link-sso-user@example.com")

      attrs = %{
        provider: :google,
        id_in_provider: "google-uid-#{System.unique_integer([:positive])}",
        provider_organization_id: "link-sso-test.io"
      }

      # When
      {:ok, _oauth_identity} = Accounts.link_oauth_identity_to_user(user, attrs)

      # Then
      assert Accounts.belongs_to_organization?(user, organization)
    end

    test "returns error when OAuth identity already exists for that provider and uid" do
      # Given
      user1 = user_fixture(email: "user1@example.com")
      user2 = user_fixture(email: "user2@example.com")
      uid = "shared-uid-#{System.unique_integer([:positive])}"

      attrs = %{
        provider: :github,
        id_in_provider: uid,
        provider_organization_id: nil
      }

      # First link succeeds
      {:ok, _} = Accounts.link_oauth_identity_to_user(user1, attrs)

      # When - second link to same OAuth identity fails
      {:error, changeset} = Accounts.link_oauth_identity_to_user(user2, attrs)

      # Then
      assert changeset.errors != []
    end
  end

  describe "extract_provider_organization_id/1" do
    test "extracts hosted domain for Google provider" do
      # Given
      auth = %{
        provider: :google,
        extra: %{
          raw_info: %{
            user: %{"hd" => "tuist.io"}
          }
        }
      }

      # When
      result = Accounts.extract_provider_organization_id(auth)

      # Then
      assert result == "tuist.io"
    end

    test "returns nil for Google provider without hosted domain" do
      # Given
      auth = %{
        provider: :google,
        extra: %{
          raw_info: %{
            user: %{}
          }
        }
      }

      # When
      result = Accounts.extract_provider_organization_id(auth)

      # Then
      assert is_nil(result)
    end

    test "returns nil for GitHub provider" do
      # Given
      auth = %{
        provider: :github,
        extra: %{
          raw_info: %{
            user: %{}
          }
        }
      }

      # When
      result = Accounts.extract_provider_organization_id(auth)

      # Then
      assert is_nil(result)
    end

    test "returns nil for Apple provider" do
      # Given
      auth = %{
        provider: :apple,
        extra: %{
          raw_info: %{
            user: %{}
          }
        }
      }

      # When
      result = Accounts.extract_provider_organization_id(auth)

      # Then
      assert is_nil(result)
    end

    test "extracts provider_organization_id for Okta provider" do
      auth = %{
        provider: :okta,
        extra: %{
          raw_info: %{
            provider_organization_id: "tuist.okta.com"
          }
        }
      }

      result = Accounts.extract_provider_organization_id(auth)

      assert result == "tuist.okta.com"
    end
  end

  describe "create_user_from_pending_oauth/2" do
    test "creates user with specified username" do
      # Given
      oauth_data = %{
        "provider" => "github",
        "uid" => "oauth-uid-#{System.unique_integer([:positive])}",
        "email" => "newuser-#{System.unique_integer([:positive])}@example.com",
        "provider_organization_id" => nil
      }

      username = "chosen-username-#{System.unique_integer([:positive])}"

      # When
      {:ok, user} = Accounts.create_user_from_pending_oauth(oauth_data, username)

      # Then
      assert user.account.name == username
      assert user.email == oauth_data["email"]
    end

    test "creates OAuth2 identity for the user" do
      # Given
      uid = "oauth-uid-#{System.unique_integer([:positive])}"

      oauth_data = %{
        "provider" => "github",
        "uid" => uid,
        "email" => "newuser-#{System.unique_integer([:positive])}@example.com",
        "provider_organization_id" => nil
      }

      username = "chosen-username-#{System.unique_integer([:positive])}"

      # When
      {:ok, _user} = Accounts.create_user_from_pending_oauth(oauth_data, username)

      # Then
      assert {:ok, _identity} = Accounts.get_oauth2_identity(:github, uid)
    end

    test "assigns user to SSO organization when provider_organization_id matches" do
      # Given
      organization =
        AccountsFixtures.organization_fixture(
          sso_provider: :google,
          sso_organization_id: "sso-test.io",
          sso_automatic_enrollment: true
        )

      oauth_data = %{
        "provider" => "google",
        "uid" => "oauth-uid-#{System.unique_integer([:positive])}",
        "email" => "ssouser-#{System.unique_integer([:positive])}@sso-test.io",
        "provider_organization_id" => "sso-test.io"
      }

      username = "sso-user-#{System.unique_integer([:positive])}"

      # When
      {:ok, user} = Accounts.create_user_from_pending_oauth(oauth_data, username)

      # Then
      assert Accounts.belongs_to_organization?(user, organization)
    end

    test "returns error when username is already taken" do
      # Given
      existing_user = AccountsFixtures.user_fixture()
      existing_username = existing_user.account.name

      oauth_data = %{
        "provider" => "github",
        "uid" => "oauth-uid-#{System.unique_integer([:positive])}",
        "email" => "newuser-#{System.unique_integer([:positive])}@example.com",
        "provider_organization_id" => nil
      }

      # When
      result = Accounts.create_user_from_pending_oauth(oauth_data, existing_username)

      # Then
      assert {:error, :account_handle_taken} = result
    end

    test "returns error for invalid username format" do
      # Given
      oauth_data = %{
        "provider" => "github",
        "uid" => "oauth-uid-#{System.unique_integer([:positive])}",
        "email" => "newuser-#{System.unique_integer([:positive])}@example.com",
        "provider_organization_id" => nil
      }

      invalid_username = "invalid username with spaces"

      # When
      result = Accounts.create_user_from_pending_oauth(oauth_data, invalid_username)

      # Then
      assert {:error, errors} = result
      assert Map.has_key?(errors, :name)
    end
  end

  describe "list_account_cache_endpoints/1" do
    test "returns empty list when account has no cache endpoints" do
      # Given
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      # When
      endpoints = Accounts.list_account_cache_endpoints(account)

      # Then
      assert endpoints == []
    end

    test "returns cache endpoints for account" do
      # Given
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      {:ok, endpoint1} = Accounts.create_account_cache_endpoint(account, %{url: "https://cache1.example.com"})
      {:ok, endpoint2} = Accounts.create_account_cache_endpoint(account, %{url: "https://cache2.example.com"})

      # When
      endpoints = Accounts.list_account_cache_endpoints(account)

      # Then
      assert length(endpoints) == 2
      endpoint_ids = Enum.map(endpoints, & &1.id)
      assert endpoint1.id in endpoint_ids
      assert endpoint2.id in endpoint_ids
    end

    test "returns only endpoints for the requested technology" do
      # Given
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      {:ok, default_endpoint} = Accounts.create_account_cache_endpoint(account, %{url: "https://cache1.example.com"})

      {:ok, _kura_endpoint} =
        Accounts.create_account_cache_endpoint(account, %{
          url: "https://kura-cache.example.com",
          technology: :kura_self_hosted_peer
        })

      # When
      endpoints = Accounts.list_account_cache_endpoints(account, :default)

      # Then
      assert Enum.map(endpoints, & &1.id) == [default_endpoint.id]
    end
  end

  describe "create_account_cache_endpoint/2" do
    test "creates cache endpoint with valid URL" do
      # Given
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      # When
      {:ok, endpoint} = Accounts.create_account_cache_endpoint(account, %{url: "https://cache.example.com"})

      # Then
      assert endpoint.url == "https://cache.example.com"
      assert endpoint.account_id == account.id
      assert endpoint.technology == :default
    end

    test "returns error for invalid URL" do
      # Given
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      # When
      {:error, changeset} = Accounts.create_account_cache_endpoint(account, %{url: "not-a-url"})

      # Then
      assert %{url: ["must be a valid HTTP or HTTPS URL"]} = errors_on(changeset)
    end

    test "returns error when adding duplicate URL for same account" do
      # Given
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      {:ok, _endpoint} = Accounts.create_account_cache_endpoint(account, %{url: "https://cache.example.com"})

      # When
      {:error, changeset} = Accounts.create_account_cache_endpoint(account, %{url: "https://cache.example.com"})

      # Then
      assert %{account_id: ["has already been added"]} = errors_on(changeset)
    end

    test "allows same URL for different accounts" do
      # Given
      user1 = AccountsFixtures.user_fixture()
      user2 = AccountsFixtures.user_fixture()
      account1 = Accounts.get_account_from_user(user1)
      account2 = Accounts.get_account_from_user(user2)
      {:ok, _endpoint1} = Accounts.create_account_cache_endpoint(account1, %{url: "https://cache.example.com"})

      # When
      result = Accounts.create_account_cache_endpoint(account2, %{url: "https://cache.example.com"})

      # Then
      assert {:ok, endpoint} = result
      assert endpoint.url == "https://cache.example.com"
    end

    test "allows same URL for different cache technologies on the same account" do
      # Given
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      {:ok, _endpoint1} = Accounts.create_account_cache_endpoint(account, %{url: "https://cache.example.com"})

      # When
      result =
        Accounts.create_account_cache_endpoint(account, %{
          url: "https://cache.example.com",
          technology: :kura
        })

      # Then
      assert {:ok, endpoint} = result
      assert endpoint.technology == :kura
    end
  end

  describe "delete_account_cache_endpoint/1" do
    test "deletes the cache endpoint" do
      # Given
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      {:ok, endpoint} = Accounts.create_account_cache_endpoint(account, %{url: "https://cache.example.com"})

      # When
      {:ok, _} = Accounts.delete_account_cache_endpoint(endpoint)

      # Then
      assert Accounts.list_account_cache_endpoints(account) == []
    end
  end

  describe "get_account_cache_endpoint!/1" do
    test "returns the cache endpoint" do
      # Given
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      {:ok, endpoint} = Accounts.create_account_cache_endpoint(account, %{url: "https://cache.example.com"})

      # When
      fetched_endpoint = Accounts.get_account_cache_endpoint!(endpoint.id)

      # Then
      assert fetched_endpoint.id == endpoint.id
      assert fetched_endpoint.url == endpoint.url
    end

    test "raises when endpoint does not exist" do
      # Given / When / Then
      assert_raise Ecto.NoResultsError, fn ->
        Accounts.get_account_cache_endpoint!(Ecto.UUID.generate())
      end
    end
  end

  describe "get_cache_resolution_for_handle/3 for earlier clients" do
    test "returns custom endpoints when account has them configured and enabled" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      BillingFixtures.subscription_fixture(account_id: account.id, plan: :enterprise)
      {:ok, account} = Accounts.update_account(account, %{custom_cache_endpoints_enabled: true})
      {:ok, _} = Accounts.create_account_cache_endpoint(account, %{url: "https://cache1.example.com"})
      {:ok, _} = Accounts.create_account_cache_endpoint(account, %{url: "https://cache2.example.com"})

      # When
      endpoints = Accounts.get_cache_resolution_for_handle(account.name, :legacy).endpoints

      # Then
      assert Enum.sort(endpoints) == Enum.sort(["https://cache1.example.com", "https://cache2.example.com"])
    end

    test "returns account Kura endpoints when the client requests Kura and the account has Kura endpoints" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      BillingFixtures.subscription_fixture(account_id: account.id, plan: :enterprise)
      {:ok, account} = Accounts.update_account(account, %{custom_cache_endpoints_enabled: true})

      {:ok, _} = Accounts.create_account_cache_endpoint(account, %{url: "https://custom-cache.example.com"})

      KuraFixtures.active_server_fixture(account, url: "https://kura-cache.example.com")

      default_endpoints = ["https://default.tuist.dev"]
      stub(Environment, :cache_endpoints, fn -> default_endpoints end)

      # When
      endpoints = Accounts.get_cache_resolution_for_handle(account.name, :kura_with_legacy_fallback).endpoints

      # Then
      assert endpoints == ["https://kura-cache.example.com"]
    end

    test "surfaces registered self-hosted node addresses for an entitled account" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      BillingFixtures.subscription_fixture(account_id: account.id, plan: :enterprise)
      stub(Registrations, :active_advertised_urls, fn _ -> ["https://node.acme.example:8080"] end)

      # When
      endpoints = Accounts.get_cache_resolution_for_handle(account.name, :kura_with_legacy_fallback).endpoints

      # Then
      assert endpoints == ["https://node.acme.example:8080"]
    end

    test "hides registered self-hosted node addresses when the account is not entitled to self-hosting" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      BillingFixtures.subscription_fixture(account_id: account.id, plan: :pro)
      reject(&Registrations.active_advertised_urls/1)
      default_endpoints = ["https://default.tuist.dev"]
      stub(Environment, :cache_endpoints, fn -> default_endpoints end)

      # When
      endpoints = Accounts.get_cache_resolution_for_handle(account.name, :kura_with_legacy_fallback).endpoints

      # Then
      assert endpoints == default_endpoints
    end

    test "returns custom endpoints when the client requests Kura but the account has no Kura endpoints" do
      # Given
      # An account that has never routed through Kura keeps the custom-endpoint
      # behaviour. Stubbed rather than arranged, because the demand this very
      # call records is what makes an account lifecycle-managed, and the window
      # before it is flushed is exactly what this branch serves.
      stub(Environment, :tuist_hosted?, fn -> true end)
      stub(Demand, :lifecycle_managed?, fn _account -> false end)
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      BillingFixtures.subscription_fixture(account_id: account.id, plan: :enterprise)
      {:ok, account} = Accounts.update_account(account, %{custom_cache_endpoints_enabled: true})

      {:ok, _} = Accounts.create_account_cache_endpoint(account, %{url: "https://custom-cache.example.com"})

      # When
      endpoints = Accounts.get_cache_resolution_for_handle(account.name, :kura_with_legacy_fallback).endpoints

      # Then
      assert endpoints == ["https://custom-cache.example.com"]
    end

    test "serves the Tuist-hosted default lane while a lifecycle-managed account has no Kura instance" do
      # Given
      # An archived account must not fall back to the legacy custom-endpoint
      # path: that would make archiving accounts the thing that keeps the
      # legacy path alive.
      stub(Environment, :tuist_hosted?, fn -> true end)
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      BillingFixtures.subscription_fixture(account_id: account.id, plan: :enterprise)
      {:ok, account} = Accounts.update_account(account, %{custom_cache_endpoints_enabled: true, region: :usa})

      {:ok, _} = Accounts.create_account_cache_endpoint(account, %{url: "https://custom-cache.example.com"})
      {:ok, _} = Demand.upsert(account.id, "us-east", DateTime.utc_now())

      default_endpoints = ["https://default.tuist.dev"]
      stub(Environment, :cache_endpoints, fn -> default_endpoints end)

      # When
      endpoints = Accounts.get_cache_resolution_for_handle(account.name, :kura_with_legacy_fallback).endpoints

      # Then
      assert endpoints == default_endpoints
    end

    test "reports provisioning while the account's instance is not serving yet" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      stub(Environment, :dev?, fn -> false end)
      stub(Environment, :test?, fn -> false end)
      stub(Environment, :kura_available_region_ids, fn -> ["us-east", "eu-west"] end)
      stub(Environment, :cache_endpoints, fn -> ["https://default.tuist.dev"] end)
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      {:ok, _} = Demand.upsert(account.id, "us-east", DateTime.utc_now())

      Repo.insert!(%Server{
        account_id: account.id,
        region: "us-east",
        status: :archived,
        provisioner_node_ref: "kura-#{account.id}-us-east"
      })

      # When
      resolution = Accounts.get_cache_resolution_for_handle(account.name, :kura_with_legacy_fallback)

      # Then
      assert resolution.endpoints == ["https://default.tuist.dev"]
      assert resolution.provisioning
    end

    test "reports provisioning on the very first request, before any demand row exists" do
      # Given
      # The request asking the question is the one that records the demand a
      # cold return is provisioned from, so a check that waited for the row
      # would answer `false` on the request where it matters most and leave the
      # client caching a stand-in lane for its full interval.
      stub(Environment, :tuist_hosted?, fn -> true end)
      stub(Environment, :dev?, fn -> false end)
      stub(Environment, :test?, fn -> false end)
      stub(Environment, :kura_available_region_ids, fn -> ["us-east", "eu-west"] end)
      stub(Environment, :cache_endpoints, fn -> ["https://default.tuist.dev"] end)
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      # When
      resolution = Accounts.get_cache_resolution_for_handle(account.name, :kura_with_legacy_fallback)

      # Then
      assert resolution.endpoints == ["https://default.tuist.dev"]
      assert resolution.provisioning
    end

    test "does not report provisioning for an account with no resolvable service region" do
      # Given
      # A plan Kura does not serve resolves to no region, so no instance is
      # coming and the client must not poll for one.
      stub(Environment, :tuist_hosted?, fn -> true end)
      stub(Environment, :cache_endpoints, fn -> ["https://default.tuist.dev"] end)
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      BillingFixtures.subscription_fixture(account_id: account.id, plan: :open_source)

      # When
      resolution = Accounts.get_cache_resolution_for_handle(account.name, :kura_with_legacy_fallback)

      # Then
      refute resolution.provisioning
    end

    test "reports provisioning for a paid account that allows every storage region" do
      # Given
      # These accounts used to be refused a region outright, which left them on
      # a stand-in lane indefinitely with the client told nothing was coming.
      stub(Environment, :tuist_hosted?, fn -> true end)
      stub(Environment, :dev?, fn -> false end)
      stub(Environment, :test?, fn -> false end)
      stub(Environment, :kura_available_region_ids, fn -> ["us-east", "eu-west"] end)
      stub(Environment, :cache_endpoints, fn -> ["https://default.tuist.dev"] end)
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      BillingFixtures.subscription_fixture(account_id: account.id, plan: :pro)
      {:ok, account} = Accounts.update_account(account, %{region: :all})

      # When
      resolution = Accounts.get_cache_resolution_for_handle(account.name, :kura_with_legacy_fallback)

      # Then
      assert resolution.endpoints == ["https://default.tuist.dev"]
      assert resolution.provisioning
    end

    test "asks for the account's instance straight away when none is serving" do
      # Given
      # Returning an archived instance used to wait for the demand buffer's
      # flush and the next reconciler tick, up to two minutes before the
      # instance even started coming back.
      stub(Environment, :tuist_hosted?, fn -> true end)
      stub(Environment, :dev?, fn -> false end)
      stub(Environment, :test?, fn -> false end)
      stub(Environment, :kura_available_region_ids, fn -> ["us-east", "eu-west"] end)
      stub(Environment, :cache_endpoints, fn -> ["https://default.tuist.dev"] end)
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      # When
      Accounts.get_cache_resolution_for_handle(account.name, :kura)
      Accounts.get_cache_resolution_for_handle(account.name, :kura)

      # Then
      assert [%Oban.Job{args: %{"account_id" => account_id}}] =
               all_enqueued(worker: ProvisionOnDemandWorker)

      assert account_id == account.id
    end

    test "does not ask for an instance for an account with no resolvable service region" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      stub(Environment, :cache_endpoints, fn -> ["https://default.tuist.dev"] end)
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      BillingFixtures.subscription_fixture(account_id: account.id, plan: :open_source)

      # When
      Accounts.get_cache_resolution_for_handle(account.name, :kura)

      # Then
      refute_enqueued(worker: ProvisionOnDemandWorker)
    end

    test "does not report provisioning once an instance is serving" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      KuraFixtures.active_server_fixture(account, region: "us-east", url: "https://acme-us-east-1.kura.tuist.dev")

      # When
      resolution = Accounts.get_cache_resolution_for_handle(account.name, :kura_with_legacy_fallback)

      # Then
      assert resolution.endpoints == ["https://acme-us-east-1.kura.tuist.dev"]
      refute resolution.provisioning
      refute_enqueued(worker: ProvisionOnDemandWorker)
    end

    test "does not report provisioning when the client is not routed to Kura" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      stub(Environment, :cache_endpoints, fn -> ["https://default.tuist.dev"] end)
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      # When
      resolution = Accounts.get_cache_resolution_for_handle(account.name, :legacy)

      # Then
      refute resolution.provisioning
    end

    test "records cache demand for the account when a Kura client resolves endpoints" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      stub(Environment, :dev?, fn -> false end)
      stub(Environment, :test?, fn -> false end)
      stub(Environment, :kura_available_region_ids, fn -> ["us-east", "eu-west"] end)
      stub(Environment, :cache_endpoints, fn -> ["https://default.tuist.dev"] end)
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      # When
      Accounts.get_cache_resolution_for_handle(account.name, :kura_with_legacy_fallback).endpoints
      Demand.flush()

      # Then
      assert Demand.get(account.id, "us-east")
    end

    test "does not record cache demand when the client is not routed to Kura" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      stub(Environment, :cache_endpoints, fn -> ["https://default.tuist.dev"] end)
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      # When
      Accounts.get_cache_resolution_for_handle(account.name, :legacy).endpoints
      Demand.flush()

      # Then
      refute Demand.get(account.id, "us-east")
    end

    test "returns custom endpoints when the client does not request Kura even if the account has Kura endpoints" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      BillingFixtures.subscription_fixture(account_id: account.id, plan: :enterprise)
      {:ok, account} = Accounts.update_account(account, %{custom_cache_endpoints_enabled: true})

      {:ok, _} = Accounts.create_account_cache_endpoint(account, %{url: "https://custom-cache.example.com"})

      KuraFixtures.active_server_fixture(account, url: "https://kura-cache.example.com")

      # When
      endpoints = Accounts.get_cache_resolution_for_handle(account.name, :legacy).endpoints

      # Then
      assert endpoints == ["https://custom-cache.example.com"]
    end

    test "returns default endpoints when the client requests Kura but the account has no Kura or custom endpoints" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      default_endpoints = ["https://default.tuist.dev"]
      stub(Environment, :cache_endpoints, fn -> default_endpoints end)

      # When
      endpoints = Accounts.get_cache_resolution_for_handle(account.name, :kura_with_legacy_fallback).endpoints

      # Then
      assert endpoints == default_endpoints
    end

    test "returns default endpoints when account has no custom endpoints" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      BillingFixtures.subscription_fixture(account_id: account.id, plan: :enterprise)
      {:ok, _} = Accounts.update_account(account, %{custom_cache_endpoints_enabled: true})
      default_endpoints = ["https://default.tuist.dev"]
      stub(Environment, :cache_endpoints, fn -> default_endpoints end)

      # When
      endpoints = Accounts.get_cache_resolution_for_handle(account.name, :legacy).endpoints

      # Then
      assert endpoints == default_endpoints
    end

    test "returns default endpoints when custom endpoints exist but are disabled" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      BillingFixtures.subscription_fixture(account_id: account.id, plan: :enterprise)
      {:ok, _} = Accounts.create_account_cache_endpoint(account, %{url: "https://cache1.example.com"})
      default_endpoints = ["https://default.tuist.dev"]
      stub(Environment, :cache_endpoints, fn -> default_endpoints end)

      # When
      endpoints = Accounts.get_cache_resolution_for_handle(account.name, :legacy).endpoints

      # Then
      assert endpoints == default_endpoints
    end

    test "returns default endpoints when account is not enterprise on hosted" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      {:ok, account} = Accounts.update_account(account, %{custom_cache_endpoints_enabled: true})
      {:ok, _} = Accounts.create_account_cache_endpoint(account, %{url: "https://cache1.example.com"})
      default_endpoints = ["https://default.tuist.dev"]
      stub(Environment, :cache_endpoints, fn -> default_endpoints end)

      # When
      endpoints = Accounts.get_cache_resolution_for_handle(account.name, :legacy).endpoints

      # Then
      assert endpoints == default_endpoints
    end

    test "returns environment endpoints when self-hosted" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> false end)
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      {:ok, _} = Accounts.update_account(account, %{custom_cache_endpoints_enabled: true})
      {:ok, _} = Accounts.create_account_cache_endpoint(account, %{url: "https://cache1.example.com"})
      default_endpoints = ["https://cache-self-hosted.example.com"]
      stub(Environment, :cache_endpoints, fn -> default_endpoints end)

      # When
      endpoints = Accounts.get_cache_resolution_for_handle(account.name, :legacy).endpoints

      # Then
      assert endpoints == default_endpoints
    end

    test "returns default endpoints when account handle does not exist" do
      # Given
      default_endpoints = ["https://default.tuist.dev"]
      stub(Environment, :cache_endpoints, fn -> default_endpoints end)

      # When
      endpoints = Accounts.get_cache_resolution_for_handle("nonexistent-account", :legacy).endpoints

      # Then
      assert endpoints == default_endpoints
    end

    test "returns default endpoints when handle is nil" do
      # Given
      default_endpoints = ["https://default.tuist.dev"]
      stub(Environment, :cache_endpoints, fn -> default_endpoints end)

      # When
      endpoints = Accounts.get_cache_resolution_for_handle(nil, :legacy).endpoints

      # Then
      assert endpoints == default_endpoints
    end
  end

  describe "get_cache_resolution_for_handle/3 for Kura clients" do
    test "returns the account's Kura endpoints over its custom endpoints" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      BillingFixtures.subscription_fixture(account_id: account.id, plan: :enterprise)
      {:ok, account} = Accounts.update_account(account, %{custom_cache_endpoints_enabled: true})
      {:ok, _} = Accounts.create_account_cache_endpoint(account, %{url: "https://custom-cache.example.com"})
      KuraFixtures.active_server_fixture(account, url: "https://kura-cache.example.com")

      # When
      resolution = Accounts.get_cache_resolution_for_handle(account.name, :kura)

      # Then
      assert resolution == %{endpoints: ["https://kura-cache.example.com"], provisioning: false}
    end

    test "returns no endpoints instead of the legacy cache nodes while a lifecycle-managed account has no Kura instance" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      stub(Environment, :cache_endpoints, fn -> ["https://cache-us-east.tuist.dev"] end)
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      BillingFixtures.subscription_fixture(account_id: account.id, plan: :enterprise)
      {:ok, account} = Accounts.update_account(account, %{custom_cache_endpoints_enabled: true, region: :usa})
      {:ok, _} = Accounts.create_account_cache_endpoint(account, %{url: "https://custom-cache.example.com"})
      {:ok, _} = Demand.upsert(account.id, "us-east", DateTime.utc_now())

      # When
      kura = Accounts.get_cache_resolution_for_handle(account.name, :kura)
      legacy_fallback = Accounts.get_cache_resolution_for_handle(account.name, :kura_with_legacy_fallback)

      # Then
      assert kura.endpoints == []
      assert legacy_fallback.endpoints == ["https://cache-us-east.tuist.dev"]
    end

    test "returns custom endpoints for an account that has never routed through Kura" do
      # Given
      # Stubbed rather than arranged, because the demand this very call records
      # is what makes an account lifecycle-managed.
      stub(Environment, :tuist_hosted?, fn -> true end)
      stub(Demand, :lifecycle_managed?, fn _account -> false end)
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      BillingFixtures.subscription_fixture(account_id: account.id, plan: :enterprise)
      {:ok, account} = Accounts.update_account(account, %{custom_cache_endpoints_enabled: true})
      {:ok, _} = Accounts.create_account_cache_endpoint(account, %{url: "https://cache1.example.com"})

      # When
      resolution = Accounts.get_cache_resolution_for_handle(account.name, :kura)

      # Then
      assert resolution.endpoints == ["https://cache1.example.com"]
    end

    test "returns no endpoints instead of the legacy cache nodes when the account has no Kura or custom endpoints" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      stub(Environment, :cache_endpoints, fn -> nil end)
      stub(Demand, :lifecycle_managed?, fn _account -> false end)
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      {:ok, _} =
        CacheEndpoints.create_cache_endpoint(%{url: "https://cache-eu-central.tuist.dev", display_name: "EU"})

      # When
      resolution = Accounts.get_cache_resolution_for_handle(account.name, :kura)

      # Then
      assert resolution.endpoints == []
    end

    test "reports provisioning while the account's instance is not serving yet" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      stub(Environment, :dev?, fn -> false end)
      stub(Environment, :test?, fn -> false end)
      stub(Environment, :kura_available_region_ids, fn -> ["us-east", "eu-west"] end)
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      {:ok, _} = Demand.upsert(account.id, "us-east", DateTime.utc_now())

      Repo.insert!(%Server{
        account_id: account.id,
        region: "us-east",
        status: :archived,
        provisioner_node_ref: "kura-#{account.id}-us-east"
      })

      # When
      resolution = Accounts.get_cache_resolution_for_handle(account.name, :kura)

      # Then
      assert resolution == %{endpoints: [], provisioning: true}
    end

    test "does not report provisioning, nor kick it, while an idle Air archival is held" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      stub(Environment, :dev?, fn -> false end)
      stub(Environment, :test?, fn -> false end)
      stub(Environment, :kura_available_region_ids, fn -> ["us-east", "eu-west"] end)
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      archived_at = DateTime.truncate(DateTime.add(DateTime.utc_now(), -86_400, :second), :second)
      {:ok, _} = Demand.upsert(account.id, "us-east", archived_at)

      account.id
      |> Demand.get("us-east")
      |> Ecto.Changeset.change(%{drain_reason: :idle, archived_at: archived_at})
      |> Repo.update!()

      Repo.insert!(%Server{
        account_id: account.id,
        region: "us-east",
        status: :archived,
        provisioner_node_ref: "kura-#{account.id}-us-east"
      })

      # When
      resolution = Accounts.get_cache_resolution_for_handle(account.name, :kura)

      # Then
      assert resolution == %{endpoints: [], provisioning: false}
      refute_enqueued(worker: ProvisionOnDemandWorker)
    end

    test "returns no endpoints instead of the legacy cache nodes for an unknown or missing account handle" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> true end)
      stub(Environment, :cache_endpoints, fn -> ["https://cache-us-east.tuist.dev"] end)

      # When / Then
      assert Accounts.get_cache_resolution_for_handle("nonexistent-account", :kura) ==
               %{endpoints: [], provisioning: false}

      assert Accounts.get_cache_resolution_for_handle(nil, :kura) == %{endpoints: [], provisioning: false}
    end

    test "returns the configured endpoints when self-hosted" do
      # Given
      stub(Environment, :tuist_hosted?, fn -> false end)
      stub(Environment, :cache_endpoints, fn -> ["https://cache-self-hosted.example.com"] end)
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      # When
      resolution = Accounts.get_cache_resolution_for_handle(account.name, :kura)

      # Then
      assert resolution == %{endpoints: ["https://cache-self-hosted.example.com"], provisioning: false}
    end
  end

  describe "update_user_preferred_locale/2" do
    # "es"/"ja" are only valid supported locales when TUIST_DEV_ALL_LOCALES=1.
    @tag :locale
    test "sets a supported locale" do
      # Given
      user = AccountsFixtures.user_fixture()

      # When
      {:ok, updated_user} = Accounts.update_user_preferred_locale(user, "es")

      # Then
      assert updated_user.preferred_locale == "es"
    end

    @tag :locale
    test "clears the locale when set to nil" do
      # Given
      user = AccountsFixtures.user_fixture()
      {:ok, user} = Accounts.update_user_preferred_locale(user, "ja")

      # When
      {:ok, updated_user} = Accounts.update_user_preferred_locale(user, nil)

      # Then
      assert updated_user.preferred_locale == nil
    end

    test "returns an error for an unsupported locale" do
      # Given
      user = AccountsFixtures.user_fixture()

      # When
      {:error, changeset} = Accounts.update_user_preferred_locale(user, "xx")

      # Then
      assert "is invalid" in errors_on(changeset).preferred_locale
    end
  end

  describe "list_accounts/1" do
    test "paginates and filters by handle via the :search custom Flop filter" do
      # Given — three handles, two of which share a substring.
      AccountsFixtures.organization_fixture(name: "acme")
      AccountsFixtures.organization_fixture(name: "acmetools")
      AccountsFixtures.organization_fixture(name: "other")

      # When — search narrows to just the matching pair.
      {accounts, _meta} =
        Accounts.list_accounts(%{
          page: 1,
          page_size: 10,
          filters: [%{field: :search, op: :==, value: "acme"}]
        })

      # Then
      assert accounts |> Enum.map(& &1.name) |> Enum.sort() == ["acme", "acmetools"]
    end
  end

  describe "agent registration" do
    setup do
      stub(Environment, :mailing_from_address, fn -> "noreply@tuist.dev" end)
      stub(Environment, :email_icon_url, fn -> "https://tuist.dev/icon.png" end)
      stub(Environment, :agent_auth_trusted_providers, fn -> [] end)
      :ok
    end

    test "creates an email-required registration and emails a claim link" do
      email = AccountsFixtures.unique_user_email()

      {:ok, result} =
        Accounts.create_agent_registration(%{
          email: String.upcase(email),
          requested_credential_type: :access_token,
          claim_view_url: &"https://tuist.dev/agent/auth/claim/view?token=#{&1}",
          registration_ip: "127.0.0.1"
        })

      assert result.claim_token =~ "clm_"

      assert %AgentRegistration{
               email: ^email,
               status: :pending,
               registration_ip: "127.0.0.1",
               claim_requested_ip: "127.0.0.1"
             } = Repo.get!(AgentRegistration, result.registration.id)

      assert [%AgentRegistrationEvent{event_type: :created, actor_ip: "127.0.0.1", metadata: metadata}] =
               Repo.all(
                 from(e in AgentRegistrationEvent,
                   where: e.agent_registration_id == ^result.registration.id,
                   order_by: e.occurred_at
                 )
               )

      assert metadata == %{
               "claim_attempt_id" => result.registration.claim_attempt_id,
               "credential_type" => "access_token",
               "registration_type" => "email_verification"
             }

      assert result.email_delivery.subject == "Your Tuist agent sign-in code"
      assert result.email_delivery.html_body =~ "/agent/auth/claim/view?token="
      refute result.email_delivery.html_body =~ result.claim_token
      refute result.email_delivery.html_body =~ "<div class=\"otp\">"
    end

    test "claims the registration for an existing unconfirmed user" do
      email = AccountsFixtures.unique_user_email()
      user = AccountsFixtures.user_fixture(email: email, confirmed_at: nil)

      {:ok, result} =
        Accounts.create_agent_registration(%{
          email: email,
          requested_credential_type: :access_token,
          claim_view_url: &"https://tuist.dev/agent/auth/claim/view?token=#{&1}",
          registration_ip: "127.0.0.1"
        })

      claim_view_token = extract_claim_view_token(result.email_delivery.html_body)
      {:ok, %{otp: otp}} = Accounts.get_agent_registration_claim_view(claim_view_token)

      {:ok, claimed} =
        Accounts.complete_agent_registration_claim(%{
          claim_token: result.claim_token,
          otp: otp,
          claim_completed_ip: "192.0.2.4"
        })

      assert %AgentRegistration{
               status: :claimed,
               claim_completed_ip: "192.0.2.4",
               claimed_by_user_id: claimed_by_user_id
             } = Repo.get!(AgentRegistration, claimed.registration.id)

      assert claimed_by_user_id == user.id
      assert %User{confirmed_at: confirmed_at} = Repo.get!(User, user.id)
      assert confirmed_at

      assert %AuthenticatedAccount{
               account: %{user_id: ^claimed_by_user_id},
               scopes: ["mcp"],
               all_projects: true,
               issued_by: %{id: ^claimed_by_user_id, email: ^email}
             } = Authentication.authenticated_subject(claimed.credential)

      assert [:claimed, :created] =
               claimed.registration.id
               |> agent_registration_events()
               |> Enum.map(& &1.event_type)
    end

    test "provisions and claims a new user when none exists" do
      email = AccountsFixtures.unique_user_email()

      {:ok, result} =
        Accounts.create_agent_registration(%{
          email: email,
          requested_credential_type: :access_token,
          claim_view_url: &"https://tuist.dev/agent/auth/claim/view?token=#{&1}",
          registration_ip: "127.0.0.1"
        })

      claim_view_token = extract_claim_view_token(result.email_delivery.html_body)
      {:ok, %{otp: otp}} = Accounts.get_agent_registration_claim_view(claim_view_token)

      {:ok, claimed} =
        Accounts.complete_agent_registration_claim(%{
          claim_token: result.claim_token,
          otp: otp,
          claim_completed_ip: "192.0.2.5"
        })

      {:ok, user} = Accounts.get_user_by_email(email)
      user_id = user.id

      assert user.confirmed_at
      assert claimed.registration.claimed_by_user_id == user_id

      assert %AuthenticatedAccount{
               account: %{user_id: ^user_id},
               issued_by: %{id: ^user_id, email: ^email}
             } = Authentication.authenticated_subject(claimed.credential)
    end

    test "resends claim instructions and records an audit event" do
      email = AccountsFixtures.unique_user_email()

      {:ok, result} =
        Accounts.create_agent_registration(%{
          email: email,
          requested_credential_type: :access_token,
          claim_view_url: &"https://tuist.dev/agent/auth/claim/view?token=#{&1}",
          registration_ip: "127.0.0.1"
        })

      {:ok, resent} =
        Accounts.resend_agent_registration_claim(%{
          claim_token: result.claim_token,
          email: email,
          claim_view_url: &"https://tuist.dev/agent/auth/claim/view?token=#{&1}",
          claim_requested_ip: "192.0.2.10"
        })

      assert resent.registration.claim_requested_ip == "192.0.2.10"

      assert [
               %AgentRegistrationEvent{event_type: :claim_resent, actor_ip: "192.0.2.10", metadata: metadata},
               %AgentRegistrationEvent{event_type: :created}
             ] = agent_registration_events(result.registration.id)

      assert metadata == %{
               "claim_attempt_id" => resent.registration.claim_attempt_id,
               "email" => email
             }
    end

    test "persists failed OTP attempts and records audit events" do
      email = AccountsFixtures.unique_user_email()

      {:ok, result} =
        Accounts.create_agent_registration(%{
          email: email,
          requested_credential_type: :access_token,
          claim_view_url: &"https://tuist.dev/agent/auth/claim/view?token=#{&1}",
          registration_ip: "127.0.0.1"
        })

      assert {:error, :otp_invalid} =
               Accounts.complete_agent_registration_claim(%{
                 claim_token: result.claim_token,
                 otp: "000000",
                 claim_completed_ip: "192.0.2.11"
               })

      assert %AgentRegistration{otp_attempt_count: 1} = Repo.get!(AgentRegistration, result.registration.id)

      assert [
               %AgentRegistrationEvent{event_type: :created},
               %AgentRegistrationEvent{event_type: :otp_failed, actor_ip: "192.0.2.11", metadata: metadata}
             ] = agent_registration_events(result.registration.id)

      assert metadata == %{
               "claim_attempt_id" => result.registration.claim_attempt_id,
               "otp_attempt_count" => 1,
               "email" => email
             }
    end

    test "caps failed OTP guesses per email across resends and new registrations" do
      email = AccountsFixtures.unique_user_email()
      claim_view_url = &"https://tuist.dev/agent/auth/claim/view?token=#{&1}"

      register = fn ->
        {:ok, result} =
          Accounts.create_agent_registration(%{
            email: email,
            requested_credential_type: :api_key,
            claim_view_url: claim_view_url,
            registration_ip: "127.0.0.1"
          })

        result
      end

      wrong_guess = fn otp -> otp |> String.to_integer() |> Kernel.+(1) |> rem(1_000_000) |> Integer.to_string() end

      current_otp = fn delivery ->
        {:ok, %{otp: otp}} =
          delivery.html_body |> extract_claim_view_token() |> Accounts.get_agent_registration_claim_view()

        otp
      end

      first = register.()
      otp = current_otp.(first.email_delivery)

      for _ <- 1..4 do
        assert {:error, :otp_invalid} =
                 Accounts.complete_agent_registration_claim(%{claim_token: first.claim_token, otp: wrong_guess.(otp)})
      end

      {:ok, resent} =
        Accounts.resend_agent_registration_claim(%{
          claim_token: first.claim_token,
          email: "  #{email}  ",
          claim_view_url: claim_view_url
        })

      otp = current_otp.(resent.email_delivery)

      for _ <- 1..4 do
        assert {:error, :otp_invalid} =
                 Accounts.complete_agent_registration_claim(%{claim_token: first.claim_token, otp: wrong_guess.(otp)})
      end

      second = register.()
      otp = current_otp.(second.email_delivery)

      assert {:error, :otp_invalid} =
               Accounts.complete_agent_registration_claim(%{claim_token: second.claim_token, otp: wrong_guess.(otp)})

      assert {:error, :otp_invalid} =
               Accounts.complete_agent_registration_claim(%{claim_token: second.claim_token, otp: wrong_guess.(otp)})

      assert {:error, :rate_limited} =
               Accounts.complete_agent_registration_claim(%{claim_token: second.claim_token, otp: otp})

      assert %AgentRegistration{status: :pending} = Repo.get!(AgentRegistration, second.registration.id)
    end

    test "creates an anonymous API key and later claims it for a real user" do
      email = AccountsFixtures.unique_user_email()

      {:ok, result} =
        Accounts.create_agent_registration(%{
          registration_type: :anonymous,
          requested_credential_type: :api_key,
          registration_ip: "127.0.0.1"
        })

      assert result.credential_type == :api_key
      assert result.credential =~ "tuist_"
      assert result.scopes == ["mcp"]

      assert %AuthenticatedAccount{account: %{user_id: anonymous_user_id}} =
               Authentication.authenticated_subject(result.credential)

      {:ok, resent} =
        Accounts.resend_agent_registration_claim(%{
          claim_token: result.claim_token,
          email: email,
          claim_view_url: &"https://tuist.dev/agent/auth/claim/view?token=#{&1}",
          claim_requested_ip: "192.0.2.20"
        })

      claim_view_token = extract_claim_view_token(resent.email_delivery.html_body)
      {:ok, %{otp: otp}} = Accounts.get_agent_registration_claim_view(claim_view_token)

      {:ok, claimed} =
        Accounts.complete_agent_registration_claim(%{
          claim_token: result.claim_token,
          otp: otp,
          claim_completed_ip: "192.0.2.21"
        })

      {:ok, claimed_user} = Accounts.get_user_by_email(email)
      assert claimed.registration.claimed_by_user_id == claimed_user.id

      assert %AuthenticatedAccount{account: %{user_id: claimed_user_id}, scopes: ["mcp"]} =
               Authentication.authenticated_subject(result.credential)

      assert claimed_user_id == claimed_user.id
      refute claimed_user_id == anonymous_user_id

      assert [:claim_resent, :claimed, :created] =
               result.registration.id
               |> agent_registration_events()
               |> Enum.map(& &1.event_type)

      {:ok, key} = Accounts.account_token(result.credential)
      {:ok, _} = Accounts.delete_account_token(key)
      assert Accounts.AgentAuth.dependent_registration?(claimed_user.id)
      stub(Tuist.Time, :utc_now, fn -> DateTime.add(claimed.registration.claimed_at, 2, :hour) end)
      refute Accounts.AgentAuth.dependent_registration?(claimed_user.id)
    end

    test "creates an agent-provider access token and revokes it from a logout token" do
      email = AccountsFixtures.unique_user_email()
      {provider, assertion, jwk} = id_jag_with_jwk(email, "id-jag-to-revoke")
      stub(Environment, :agent_auth_trusted_providers, fn -> [provider] end)

      {:ok, result} =
        Accounts.create_agent_registration(%{
          registration_type: :agent_provider,
          assertion: assertion,
          requested_credential_type: :access_token,
          audience: "https://tuist.dev",
          registration_ip: "127.0.0.1"
        })

      assert result.credential_type == :access_token
      assert result.scopes == ["mcp"]

      assert %AuthenticatedAccount{issued_by: %{email: ^email}} =
               Authentication.authenticated_subject(result.credential)

      assert %AgentRegistration{
               registration_type: :agent_provider,
               status: :claimed,
               email: ^email,
               issuer: "https://agent-provider.example.com",
               subject: "provider-user-1",
               client_id: "test-agent-client",
               assertion_jti: "id-jag-to-revoke"
             } = Repo.get!(AgentRegistration, result.registration.id)

      assert [:claimed, :created] =
               result.registration.id
               |> agent_registration_events()
               |> Enum.map(& &1.event_type)

      logout_token = logout_token(jwk, "logout-jti")

      assert {:ok, %{revoked_count: 1}} = Accounts.revoke_agent_registrations(logout_token, "https://tuist.dev")
      assert Authentication.authenticated_subject(result.credential) == nil

      assert %AgentRegistration{status: :revoked, revoked_at: revoked_at} =
               Repo.get!(AgentRegistration, result.registration.id)

      assert revoked_at

      assert [:claimed, :created, :revoked] =
               result.registration.id
               |> agent_registration_events()
               |> Enum.map(& &1.event_type)
    end

    test "creates an agent-provider API key and revokes the backing account token" do
      email = AccountsFixtures.unique_user_email()
      {provider, assertion, jwk} = id_jag_with_jwk(email, "id-jag-api-key")
      stub(Environment, :agent_auth_trusted_providers, fn -> [provider] end)

      {:ok, result} =
        Accounts.create_agent_registration(%{
          registration_type: :agent_provider,
          assertion: assertion,
          requested_credential_type: :api_key,
          audience: "https://tuist.dev",
          registration_ip: "127.0.0.1"
        })

      assert result.credential_type == :api_key

      {:ok, user} = Accounts.get_user_by_email(email)

      assert %AuthenticatedAccount{account: %{user_id: user_id}, scopes: ["mcp"]} =
               Authentication.authenticated_subject(result.credential)

      assert user_id == user.id

      assert %AgentRegistration{account_token_id: account_token_id} = result.registration
      assert Repo.get!(AccountToken, account_token_id)

      logout_token = logout_token(jwk, "logout-api-key-jti")

      assert {:ok, %{revoked_count: 1}} = Accounts.revoke_agent_registrations(logout_token, "https://tuist.dev")
      assert Repo.get(AccountToken, account_token_id) == nil
      assert Authentication.authenticated_subject(result.credential) == nil
    end

    test "rejects an agent-provider assertion from an untrusted issuer" do
      email = AccountsFixtures.unique_user_email()
      {_provider, assertion, _jwk} = id_jag_with_jwk(email, "untrusted-id-jag")

      assert {:error, :invalid_issuer} =
               Accounts.create_agent_registration(%{
                 registration_type: :agent_provider,
                 assertion: assertion,
                 requested_credential_type: :access_token,
                 audience: "https://tuist.dev"
               })
    end

    test "rejects replayed agent-provider assertions" do
      email = AccountsFixtures.unique_user_email()
      {provider, assertion, _jwk} = id_jag_with_jwk(email, "replayed-id-jag")
      stub(Environment, :agent_auth_trusted_providers, fn -> [provider] end)

      attrs = %{
        registration_type: :agent_provider,
        assertion: assertion,
        requested_credential_type: :access_token,
        audience: "https://tuist.dev"
      }

      assert {:ok, _result} = Accounts.create_agent_registration(attrs)
      assert {:error, :replay_detected} = Accounts.create_agent_registration(attrs)
    end

    test "rejects agent-provider assertions without a verified email" do
      jwk = JOSE.JWK.generate_key({:rsa, 2048})
      provider = agent_auth_provider(jwk)
      stub(Environment, :agent_auth_trusted_providers, fn -> [provider] end)

      assertion =
        sign_agent_auth_jwt(
          jwk,
          "oauth-id-jag+jwt",
          claims("agent@example.com", "unverified-email-jti", %{
            "email_verified" => false
          })
        )

      assert {:error, :missing_verified_email} =
               Accounts.create_agent_registration(%{
                 registration_type: :agent_provider,
                 assertion: assertion,
                 requested_credential_type: :access_token,
                 audience: "https://tuist.dev"
               })
    end

    test "rejects agent-provider assertions for the wrong client" do
      jwk = JOSE.JWK.generate_key({:rsa, 2048})
      provider = agent_auth_provider(jwk)
      stub(Environment, :agent_auth_trusted_providers, fn -> [provider] end)

      assertion =
        sign_agent_auth_jwt(
          jwk,
          "oauth-id-jag+jwt",
          claims("agent@example.com", "wrong-client-jti", %{
            "client_id" => "other-client"
          })
        )

      assert {:error, :invalid_client_id} =
               Accounts.create_agent_registration(%{
                 registration_type: :agent_provider,
                 assertion: assertion,
                 requested_credential_type: :access_token,
                 audience: "https://tuist.dev"
               })
    end

    test "refuses email-verification registration for SSO-enforced existing users" do
      email = AccountsFixtures.unique_user_email()
      user = AccountsFixtures.user_fixture(email: email)
      org = sso_enforced_organization_fixture()
      Accounts.add_user_to_organization(user, org)

      assert {:error, :sso_required} =
               Accounts.create_agent_registration(%{
                 email: email,
                 requested_credential_type: :access_token,
                 claim_view_url: &"https://tuist.dev/agent/auth/claim/view?token=#{&1}",
                 registration_ip: "127.0.0.1"
               })

      assert Repo.aggregate(AgentRegistration, :count) == 0
    end

    test "refuses email-verification registration when the email domain maps to an SSO-enforced org" do
      org =
        sso_enforced_organization_fixture(
          sso_organization_id: "acme.okta.com",
          sso_login_domain: "acme.com",
          sso_login_domain_verification_token: "verification-token",
          sso_login_domain_verified_at: ~U[2026-07-24 12:00:00Z]
        )

      assert org.sso_login_domain == "acme.com"
      email = "new-user-#{TuistTestSupport.Utilities.unique_integer(6)}@acme.com"

      assert {:error, :sso_required} =
               Accounts.create_agent_registration(%{
                 email: email,
                 requested_credential_type: :access_token,
                 claim_view_url: &"https://tuist.dev/agent/auth/claim/view?token=#{&1}",
                 registration_ip: "127.0.0.1"
               })

      assert {:error, :not_found} = Accounts.get_user_by_email(email)
    end

    test "refuses agent-provider registration when the asserted email is SSO-enforced" do
      email = AccountsFixtures.unique_user_email()
      user = AccountsFixtures.user_fixture(email: email)
      org = sso_enforced_organization_fixture()
      Accounts.add_user_to_organization(user, org)

      {provider, assertion, _jwk} = id_jag_with_jwk(email, "sso-enforced-id-jag")
      stub(Environment, :agent_auth_trusted_providers, fn -> [provider] end)

      assert {:error, :sso_required} =
               Accounts.create_agent_registration(%{
                 registration_type: :agent_provider,
                 assertion: assertion,
                 requested_credential_type: :access_token,
                 audience: "https://tuist.dev",
                 registration_ip: "127.0.0.1"
               })

      assert Repo.aggregate(AgentRegistration, :count) == 0
    end

    test "refuses anonymous claim when the supplied email is SSO-enforced" do
      email = AccountsFixtures.unique_user_email()
      user = AccountsFixtures.user_fixture(email: email)
      org = sso_enforced_organization_fixture()
      Accounts.add_user_to_organization(user, org)

      {:ok, anonymous} =
        Accounts.create_agent_registration(%{
          registration_type: :anonymous,
          requested_credential_type: :api_key,
          registration_ip: "127.0.0.1"
        })

      assert {:error, :sso_required} =
               Accounts.resend_agent_registration_claim(%{
                 claim_token: anonymous.claim_token,
                 email: email,
                 claim_view_url: &"https://tuist.dev/agent/auth/claim/view?token=#{&1}",
                 claim_requested_ip: "192.0.2.30"
               })
    end
  end

  describe "preclaim_anonymous_agent_credential?/1" do
    test "is true for an unclaimed anonymous API key and false once it is claimed" do
      {:ok, result} =
        Accounts.create_agent_registration(%{
          registration_type: :anonymous,
          requested_credential_type: :api_key,
          registration_ip: "127.0.0.1"
        })

      subject = Authentication.authenticated_subject(result.credential)
      assert %AuthenticatedAccount{token_id: token_id} = subject
      assert is_binary(token_id)
      assert Accounts.preclaim_anonymous_agent_credential?(subject)

      registration = Repo.get!(AgentRegistration, result.registration.id)
      user = AccountsFixtures.user_fixture()
      token = Repo.get!(AccountToken, registration.account_token_id)
      {:ok, _} = token |> Ecto.Changeset.change(account_id: user.account.id) |> Repo.update()

      {:ok, _} =
        registration
        |> Ecto.Changeset.change(status: :claimed, claimed_by_user_id: user.id, claimed_at: DateTime.utc_now(:second))
        |> Repo.update()

      refute Accounts.preclaim_anonymous_agent_credential?(%{subject | account: Repo.reload(subject.account)})
    end

    test "stays true after the claim window expires, since the API key keeps working" do
      {:ok, result} =
        Accounts.create_agent_registration(%{
          registration_type: :anonymous,
          requested_credential_type: :api_key,
          registration_ip: "127.0.0.1"
        })

      subject = Authentication.authenticated_subject(result.credential)

      # The claim window lapses: the registration turns :expired but the API key
      # has no expiry and still authenticates, so it must still be excluded.
      {:ok, _} =
        result.registration
        |> Ecto.Changeset.change(status: :expired)
        |> Repo.update()

      assert Accounts.preclaim_anonymous_agent_credential?(subject)
    end

    test "is true for an anonymous protocol token keyed by its registration id" do
      user = AccountsFixtures.user_fixture()

      {:ok, {account_token, _}} =
        Accounts.create_account_token(%{
          account: user.account,
          created_by_account: user.account,
          scopes: ["mcp"],
          name: "proto"
        })

      {:ok, registration} =
        %{
          registration_type: :anonymous,
          status: :pending,
          requested_credential_type: :access_token,
          email: "agent-proto@agents.tuist.local",
          claim_token_hash: :crypto.hash(:sha256, "proto-#{System.unique_integer([:positive])}"),
          claim_token_expires_at: DateTime.add(DateTime.utc_now(:second), 600, :second),
          account_token_id: account_token.id
        }
        |> AgentRegistration.create_anonymous_changeset()
        |> Repo.insert()

      subject = %AuthenticatedAccount{account: user.account, scopes: ["mcp"], agent_registration_id: registration.id}

      assert Accounts.preclaim_anonymous_agent_credential?(subject)

      {:ok, _} = registration |> Ecto.Changeset.change(status: :claimed, claimed_by_user_id: user.id) |> Repo.update()

      refute Accounts.preclaim_anonymous_agent_credential?(subject)
    end

    test "is false for an ordinary account token and other subjects" do
      user = AccountsFixtures.user_fixture()

      {:ok, {account_token, _}} =
        Accounts.create_account_token(%{
          account: user.account,
          created_by_account: user.account,
          scopes: ["mcp"],
          name: "ordinary"
        })

      refute Accounts.preclaim_anonymous_agent_credential?(%AuthenticatedAccount{
               account: user.account,
               scopes: ["mcp"],
               token_id: account_token.id
             })

      # A project token and a user session resolve to non-account subjects, which
      # the gate treats as real credentials.
      refute Accounts.preclaim_anonymous_agent_credential?(nil)
      refute Accounts.preclaim_anonymous_agent_credential?(user)
    end
  end

  defp sso_enforced_organization_fixture(opts \\ []) do
    sso_organization_id =
      Keyword.get(opts, :sso_organization_id, "sso-org-#{TuistTestSupport.Utilities.unique_integer(6)}.com")

    org =
      AccountsFixtures.organization_fixture(
        sso_provider: :okta,
        sso_organization_id: sso_organization_id,
        sso_login_domain: Keyword.get(opts, :sso_login_domain),
        sso_login_domain_verification_token: Keyword.get(opts, :sso_login_domain_verification_token),
        sso_login_domain_verified_at: Keyword.get(opts, :sso_login_domain_verified_at),
        existing_sso_configuration: Keyword.get(opts, :existing_sso_configuration, false),
        oauth2_client_id: "client-id",
        oauth2_client_secret: "client-secret"
      )

    {:ok, org} =
      org
      |> Ecto.Changeset.change(sso_enforced: true)
      |> Repo.update()

    org
  end

  describe "sso_requirement/2" do
    setup do
      %{user: AccountsFixtures.user_fixture()}
    end

    test "is satisfied when no organization of the user enforces single sign-on", %{user: user} do
      assert Accounts.sso_requirement(user, nil) == :ok

      member_of(user, sso_enforced: false, sso_provider: :google, sso_organization_id: "example.com")
      member_of(user, sso_enforced: true, sso_provider: nil)

      assert Accounts.sso_requirement(user, session(user, %{auth_method: :password})) == :ok
    end

    test "asks for a sign-in through the organization that enforces it", %{user: user} do
      organization = member_of(user, sso_enforced: true, sso_provider: :google, sso_organization_id: "example.com")
      organization_id = organization.id

      assert Accounts.sso_requirement(
               user,
               session(user, %{auth_method: :google, provider_organization_id: "example.com"})
             ) ==
               :ok

      # Signing in with the same provider for another tenant does not count.
      assert {:sign_in_with, %{id: ^organization_id}} =
               Accounts.sso_requirement(
                 user,
                 session(user, %{auth_method: :google, provider_organization_id: "other.com"})
               )

      assert {:sign_in_with, %{id: ^organization_id}} =
               Accounts.sso_requirement(user, session(user, %{auth_method: :password}))

      # Clients without a browser session, such as password API sign-ins.
      assert {:sign_in_with, %{id: ^organization_id}} = Accounts.sso_requirement(user, nil)
    end

    test "refresh moves from grace to denial at the deadline, then accepts proof until requirements conflict", %{
      user: user
    } do
      org = member_of(user, sso_enforced: true, sso_provider: :google, sso_organization_id: "example.com")
      proof = UserToken.sso_claims(session(user, sso_auth(org)))
      assert {:ok, %{"sso_grace_until" => deadline} = grace} = Accounts.refresh_sso_claims(user, %{})
      stub(Tuist.Time, :utc_now, fn -> DateTime.from_unix!(deadline - 1) end)
      assert {:ok, ^grace} = Accounts.refresh_sso_claims(user, grace)
      stub(Tuist.Time, :utc_now, fn -> DateTime.from_unix!(deadline) end)
      assert {:error, :sso_required} = Accounts.refresh_sso_claims(user, grace)
      assert {:ok, ^proof} = Accounts.refresh_sso_claims(user, Map.merge(grace, proof))

      member_of(user, sso_enforced: true, sso_provider: :google, sso_organization_id: "other.com")
      assert {:error, :sso_required} = Accounts.refresh_sso_claims(user, proof)
    end

    test "cannot be satisfied when several organizations enforce it", %{user: user} do
      google = member_of(user, sso_enforced: true, sso_provider: :google, sso_organization_id: "example.com")
      other_google = member_of(user, sso_enforced: true, sso_provider: :google, sso_organization_id: "other.com")
      okta = member_of(user, sso_enforced: true, sso_provider: :okta, sso_organization_id: "https://okta.example.com")

      # Signing in through any of them must not send the session to another
      # one, which would then send it back.
      for organization <- [google, other_google, okta] do
        assert Accounts.sso_requirement(user, session(user, sso_auth(organization))) ==
                 {:error, :conflicting_requirements}
      end
    end

    test "ignores organizations the user does not belong to", %{user: user} do
      member_of(AccountsFixtures.user_fixture(),
        sso_enforced: true,
        sso_provider: :google,
        sso_organization_id: "example.com"
      )

      assert Accounts.sso_requirement(user, nil) == :ok
    end

    defp session(user, auth) do
      user |> Accounts.generate_user_session_token(auth) |> Accounts.get_user_session()
    end

    defp sso_auth(organization) do
      %{
        auth_method: organization.sso_provider,
        provider_organization_id: organization.sso_organization_id,
        sso_organization_id: organization.id
      }
    end

    defp member_of(user, attrs) do
      organization = AccountsFixtures.organization_fixture()
      :ok = Accounts.add_user_to_organization(user, organization, role: :user)
      # Enabling enforcement through `Accounts` also requires a verified login
      # email domain, which is not what these tests are about.
      organization |> Ecto.Changeset.change(attrs) |> Repo.update!()
    end
  end

  describe "mfa_requirement/2" do
    setup do
      %{user: AccountsFixtures.user_fixture()}
    end

    test "is satisfied when no organization requires a second factor yet", %{user: user} do
      later = DateTime.add(Tuist.Time.utc_now(), 7, :day)
      member_of(user, mfa_required_at: DateTime.truncate(later, :second))

      # The grace period has not ended, so even a sign-in without one passes.
      assert Accounts.mfa_requirement(user, nil) == :ok
      assert Accounts.mfa_requirement(user, session(user, %{auth_method: :password})) == :ok
    end

    test "names the organization whose requirement the session doesn't meet", %{user: user} do
      earlier = DateTime.truncate(DateTime.add(Tuist.Time.utc_now(), -1, :day), :second)
      organization = member_of(user, mfa_required_at: earlier)
      organization_id = organization.id

      assert {:mfa_required, %{id: ^organization_id}} =
               Accounts.mfa_requirement(user, session(user, %{auth_method: :password}))

      # Password API sign-ins prove no factor at all.
      assert {:mfa_required, %{id: ^organization_id}} = Accounts.mfa_requirement(user, nil)

      # A passkey sign-in or a passed challenge does.
      verified = %{auth_method: :passkey, mfa_verified_at: DateTime.truncate(Tuist.Time.utc_now(), :second)}
      assert Accounts.mfa_requirement(user, session(user, verified)) == :ok
    end

    test "accepts a sign-in through the provider of an organization enforcing SSO", %{user: user} do
      earlier = DateTime.truncate(DateTime.add(Tuist.Time.utc_now(), -1, :day), :second)

      organization =
        member_of(user,
          mfa_required_at: earlier,
          sso_enforced: true,
          sso_provider: :google,
          sso_organization_id: "example.com"
        )

      assert Accounts.mfa_requirement(user, session(user, sso_auth(organization))) == :ok

      # The same provider sign-in without enforcement leaves the second factor
      # to Tuist, so it doesn't count.
      Repo.update!(Ecto.Changeset.change(organization, sso_enforced: false))
      assert {:mfa_required, _} = Accounts.mfa_requirement(user, session(user, sso_auth(organization)))
    end

    test "ignores organizations the user does not belong to", %{user: user} do
      earlier = DateTime.truncate(DateTime.add(Tuist.Time.utc_now(), -1, :day), :second)
      member_of(AccountsFixtures.user_fixture(), mfa_required_at: earlier)

      assert Accounts.mfa_requirement(user, nil) == :ok
    end
  end

  describe "sso_enforced_for_email?/1" do
    test "returns true when the existing user belongs to an SSO-enforced organization" do
      email = AccountsFixtures.unique_user_email()
      user = AccountsFixtures.user_fixture(email: email)
      org = sso_enforced_organization_fixture()
      Accounts.add_user_to_organization(user, org)

      assert Accounts.sso_enforced_for_email?(email)
    end

    test "returns false when the existing user has no SSO-enforced organization" do
      email = AccountsFixtures.unique_user_email()
      _user = AccountsFixtures.user_fixture(email: email)

      refute Accounts.sso_enforced_for_email?(email)
    end

    test "returns true for an unknown email whose domain maps to an SSO-enforced org" do
      _org =
        sso_enforced_organization_fixture(
          sso_organization_id: "example.okta.com",
          sso_login_domain: "example-sso.com",
          sso_login_domain_verification_token: "verification-token",
          sso_login_domain_verified_at: ~U[2026-07-24 12:00:00Z]
        )

      email = "unknown-#{TuistTestSupport.Utilities.unique_integer(6)}@example-sso.com"

      assert Accounts.sso_enforced_for_email?(email)
    end

    test "returns false for an unknown email whose login domain is unverified" do
      _org =
        sso_enforced_organization_fixture(
          sso_organization_id: "example.okta.com",
          sso_login_domain: "example-sso.com",
          sso_login_domain_verification_token: "verification-token"
        )

      refute Accounts.sso_enforced_for_email?("unknown@example-sso.com")
    end

    test "does not enforce SSO for a nonmember of an existing unverified organization" do
      _org =
        sso_enforced_organization_fixture(
          sso_organization_id: "example.okta.com",
          existing_sso_configuration: true
        )

      refute Accounts.sso_enforced_for_email?("unknown@example.com")
    end

    test "does not use the provider identifier for a new organization" do
      _org =
        sso_enforced_organization_fixture(sso_organization_id: "example.okta.com")

      refute Accounts.sso_enforced_for_email?("unknown@example.com")
    end

    test "returns false for malformed input" do
      refute Accounts.sso_enforced_for_email?(nil)
      refute Accounts.sso_enforced_for_email?("not-an-email")
    end
  end

  defp extract_claim_view_token(html_body) do
    [_, encoded_token] = Regex.run(~r{/agent/auth/claim/view\?token=([^"&]+)}, html_body)
    URI.decode_www_form(encoded_token)
  end

  defp unique_sso_domain(prefix \\ "tuist") do
    "#{prefix}-#{TuistTestSupport.Utilities.unique_integer(6)}.io"
  end

  defp unique_email(domain, local \\ "tuist") do
    "#{local}-#{TuistTestSupport.Utilities.unique_integer(6)}@#{domain}"
  end

  defp google_oauth_identity(domain, opts \\ []) do
    %{
      provider: :google,
      uid: Keyword.get_lazy(opts, :uid, fn -> System.unique_integer([:positive]) end),
      info: %{
        email: Keyword.get_lazy(opts, :email, fn -> unique_email(domain) end)
      },
      extra: %{
        raw_info: %{
          user: %{
            "hd" => domain
          }
        }
      }
    }
  end

  defp okta_oauth_identity(provider_organization_id, opts \\ []) do
    %{
      provider: :okta,
      uid: Keyword.get_lazy(opts, :uid, fn -> System.unique_integer([:positive]) end),
      info: %{
        email: Keyword.get_lazy(opts, :email, fn -> unique_email("tuist.dev") end)
      },
      extra: %{
        raw_info: %{
          provider_organization_id: provider_organization_id
        }
      }
    }
  end

  # Compare audit contents by type: occurred_at has second precision and cannot order events within a second.
  defp agent_registration_events(agent_registration_id) do
    AgentRegistrationEvent
    |> where([e], e.agent_registration_id == ^agent_registration_id)
    |> Repo.all()
    |> Enum.sort_by(& &1.event_type)
  end

  defp id_jag_with_jwk(email, jti) do
    jwk = JOSE.JWK.generate_key({:rsa, 2048})
    provider = agent_auth_provider(jwk)

    {provider, sign_agent_auth_jwt(jwk, "oauth-id-jag+jwt", claims(email, jti)), jwk}
  end

  defp agent_auth_provider(jwk) do
    {_, public_jwk} = jwk |> JOSE.JWK.to_public() |> JOSE.JWK.to_map()
    public_jwk = Map.put(public_jwk, "kid", "agent-auth-test-key")

    %{
      "issuer" => "https://agent-provider.example.com",
      "jwks" => %{"keys" => [public_jwk]},
      "client_ids" => ["test-agent-client"]
    }
  end

  defp logout_token(jwk, jti) do
    sign_agent_auth_jwt(jwk, "logout+jwt", %{
      "iss" => "https://agent-provider.example.com",
      "sub" => "provider-user-1",
      "aud" => "https://tuist.dev",
      "client_id" => "test-agent-client",
      "jti" => jti,
      "iat" => DateTime.to_unix(DateTime.utc_now()),
      "exp" => DateTime.utc_now() |> DateTime.add(300, :second) |> DateTime.to_unix(),
      "events" => %{
        "https://schemas.workos.com/events/agent/auth/identity/assertion/revoked" => %{}
      }
    })
  end

  defp claims(email, jti, overrides \\ %{}) do
    Map.merge(
      %{
        "iss" => "https://agent-provider.example.com",
        "sub" => "provider-user-1",
        "aud" => "https://tuist.dev",
        "client_id" => "test-agent-client",
        "jti" => jti,
        "iat" => DateTime.to_unix(DateTime.utc_now()),
        "exp" => DateTime.utc_now() |> DateTime.add(300, :second) |> DateTime.to_unix(),
        "email" => email,
        "email_verified" => true
      },
      overrides
    )
  end

  defp sign_agent_auth_jwt(jwk, typ, claims) do
    jwt = JOSE.JWT.from_map(claims)
    jws = %{"alg" => "RS256", "kid" => "agent-auth-test-key", "typ" => typ}
    {_, token} = jwk |> JOSE.JWT.sign(jws, jwt) |> JOSE.JWS.compact()
    token
  end

  describe "get_account_ids_by_handles/1" do
    test "keys each account id by the handle as requested, whatever its casing" do
      account = organization_fixture(name: "Mixed-Case-#{System.unique_integer([:positive])}").account
      downcased = String.downcase(account.name)

      assert Accounts.get_account_ids_by_handles([account.name, downcased, "no-such-account-#{account.id}"]) ==
               %{account.name => account.id, downcased => account.id}
    end
  end

  defp rsa_private_key_pem do
    2048 |> X509.PrivateKey.new_rsa() |> X509.PrivateKey.to_pem()
  end

  defp reset_password(user) do
    {token, user_token} = UserToken.build_email_token(Repo.get!(User, user.id), "reset_password")
    Repo.insert!(user_token)
    {:ok, _} = Accounts.reset_user_password(token, %{"password" => "reset StrongP@ss #{unique_integer()}"})
  end

  # One of each kind of access someone signed in to the account can leave on it.
  defp set_up_access(user, opts \\ []) do
    user = Repo.preload(user, :account)
    account = user.account
    unique = "#{unique_integer()}"
    repository = "attacker/app-#{unique}"

    project =
      ProjectsFixtures.project_fixture(account_id: account.id, vcs_connection: [repository_full_handle: repository])

    {:ok, {account_token, _}} = Accounts.create_account_token(%{account: account, scopes: ["ci"], name: "t#{unique}"})
    Projects.create_project_token(project)
    {:ok, {client, _}} = SelfHostedClients.create_self_hosted_client(account, %{name: "c#{unique}"})

    {:ok, policy} =
      Accounts.create_oidc_trust_policy(account, %{
        name: "p#{unique}",
        issuer: "https://issuer.example",
        jwks_url: "https://issuer.example/jwks",
        claims: %{"repository" => "acme/app"}
      })

    {:ok, connection} = Accounts.create_amp_workspace_connection(account, %{workspace_id: UUIDv7.generate()})

    registration =
      Repo.insert!(%AgentRegistration{
        registration_type: :agent_provider,
        status: :claimed,
        requested_credential_type: :access_token,
        claim_token_hash: unique,
        claim_token_expires_at: DateTime.utc_now(:second),
        claimed_by_user_id: user.id
      })

    passkey =
      Repo.insert!(%UserPasskey{user_id: user.id, name: "k", credential_id: unique, public_key: "k", user_handle: "h"})

    ssh_key =
      Repo.insert!(%UserSSHKey{user_id: user.id, name: "k", public_key: "ssh-ed25519 #{unique}", fingerprint: unique})

    ssh_key_request =
      Repo.insert!(%SSHKeyRequest{
        user_id: user.id,
        code_hash: unique,
        public_key: "ssh-ed25519 r#{unique}",
        fingerprint: "r#{unique}",
        expires_at: DateTime.add(DateTime.utc_now(:second), 600),
        approved_at: DateTime.utc_now(:second)
      })

    now = DateTime.utc_now(:second)

    authenticator_app =
      Repo.insert!(%UserMFA{
        user_id: user.id,
        secret: "s",
        enrollment_session_hash: "h",
        enrollment_expires_at: now,
        confirmed_at: now
      })

    identity =
      if Keyword.get(opts, :sso_identity, true) do
        oauth2_identity_fixture(
          user: user,
          provider: :oauth2,
          id_in_provider: unique,
          provider_organization_id: "https://idp-#{unique}.example"
        )
      end

    {:ok, webhook, _} = create_webhook(account, unique)

    # Revocation leaves tokens authenticated in the second of the proof.
    {:ok, account_jwt, _} =
      Tuist.Guardian.encode_and_sign(account, %{
        "type" => "account",
        "scopes" => ["ci"],
        "auth_time" => System.system_time(:second) - Keyword.get(opts, :age, 60)
      })

    %{
      account_jwt: account_jwt,
      agent_environment:
        SandboxesFixtures.agent_environment_fixture(
          account: account,
          kind: :claude_code,
          anthropic_environment_id: "ccpool_#{unique}"
        ),
      devin_integration: devin_integration(account),
      amp_integration: amp_integration(account),
      repository: repository,
      runner_connections: runner_connections(account, unique),
      session: Accounts.generate_user_session_token(Repo.get!(User, user.id), %{mfa_verified_at: now}),
      project: project,
      registration: registration,
      rows:
        Enum.reject(
          [
            account_token,
            client,
            policy,
            connection,
            passkey,
            authenticator_app,
            ssh_key,
            ssh_key_request,
            webhook,
            identity
          ],
          &is_nil/1
        )
    }
  end

  # An account has one Devin integration, which its owner can enable again.
  defp devin_integration(account) do
    integration = Repo.get_by(DevinIntegration, account_id: account.id) || %DevinIntegration{account_id: account.id}
    integration |> Ecto.Changeset.change(enabled: true, max_sessions: 1) |> Repo.insert_or_update!()
  end

  defp command_claims(sandbox, started_at) do
    command =
      Repo.insert!(%SandboxCommand{
        id: UUIDv7.generate(),
        command: "sleep",
        sandbox_id: sandbox.id,
        account_id: sandbox.account_id,
        deadline_at: DateTime.add(started_at, 3600),
        inserted_at: started_at
      })

    %{
      "command_id" => command.id,
      "sandbox_id" => sandbox.id,
      "account_id" => sandbox.account_id,
      "grant" => %{"scopes" => ["ci"]}
    }
  end

  # As with Devin, there is one per account.
  defp amp_integration(account) do
    integration = Repo.get_by(AmpIntegration, account_id: account.id) || %AmpIntegration{account_id: account.id}
    integration |> Ecto.Changeset.change(enabled: true, status: :running) |> Repo.insert_or_update!()
  end

  defp runner_connections(account, unique) do
    {:ok, buildkite} =
      Tuist.Runners.Buildkite.upsert_installation(account.id, %{
        organization_slug: "acme",
        stack_key: "stack-#{unique}",
        agent_token: "bkct_#{unique}"
      })

    {:ok, bitrise} =
      Tuist.Runners.Bitrise.upsert_connection(account.id, %{workspace_slug: "acme", api_token: "token-#{unique}"})

    {:ok, gitlab} =
      Tuist.Runners.GitLab.save_connection(account.id, %{runner_token: "glrt-#{unique}", api_token: "glpat-#{unique}"})

    [buildkite, bitrise, gitlab]
  end

  defp create_webhook(account, unique) do
    Tuist.Webhooks.create_endpoint(account.id, %{
      "name" => "w#{unique}",
      "url" => "https://hooks.example.com/#{unique}",
      "event_types" => [hd(WebhookEndpoint.supported_event_types())]
    })
  end

  # Which kinds of that access still work.
  defp remaining_access(access) do
    access.rows
    |> Map.new(fn %schema{id: id} -> {schema, not is_nil(Repo.get(schema, id))} end)
    |> Map.merge(%{
      session: not is_nil(Accounts.get_user_by_session_token(access.session)),
      project_token: Repo.exists?(from(t in ProjectToken, where: t.project_id == ^access.project.id)),
      registration: Repo.reload!(access.registration).status == :claimed,
      account_jwt: match?({:ok, _, _}, Tuist.Guardian.resource_from_token(access.account_jwt)),
      agent_environment: Repo.reload!(access.agent_environment).enabled,
      devin_integration: Repo.reload!(access.devin_integration).enabled,
      amp_integration: Repo.reload!(access.amp_integration).enabled,
      # What the OIDC exchange finds the account by.
      repository: Projects.projects_by_vcs_repository_full_handle(access.repository) != []
    })
    |> Map.merge(
      Map.new(access.runner_connections, fn %schema{} = row ->
        reloaded = Repo.reload(row)
        {schema, not is_nil(reloaded) and reloaded.enabled}
      end)
    )
  end
end
