defmodule Tuist.AuthenticationTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  alias Guardian.Token.Jwt
  alias Tuist.Accounts
  alias Tuist.Accounts.Account
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Accounts.User
  alias Tuist.Authentication
  alias Tuist.Authorization.Checks
  alias Tuist.Projects
  alias Tuist.Repo
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.CommandEventsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  test "authenticated_subject returns nil if the token associated subject doesn't exist" do
    # Given
    token = Integer.to_string(unique_integer())

    # When
    result = Authentication.authenticated_subject(token)

    # Then
    assert result == nil
  end

  test "authenticated_subject returns the user associated to the guardian token" do
    # Given
    user = AccountsFixtures.user_fixture()
    user_token = "some_token"

    expect(Tuist.Guardian, :resource_from_token, fn ^user_token -> {:ok, user, %{}} end)

    # When
    subject = Authentication.authenticated_subject(user_token)

    # Then
    assert subject.id == user.id
    # Authenticating is activity, so the subject comes back with its
    # inactivity clock reset.
    assert subject.last_sign_in_at
  end

  test "authenticated_subject returns the project associated to the token" do
    # Given
    project = ProjectsFixtures.project_fixture()
    token = Projects.create_project_token(project)

    # When/Then
    assert (token |> Authentication.authenticated_subject() |> Repo.preload(:account)).id == project.id
  end

  test "authenticated_subject return the authenticated account associated to the token" do
    # Given
    account = AccountsFixtures.organization_fixture(preload: [:account]).account

    {:ok, {_, token_value}} =
      Accounts.create_account_token(%{account: account, scopes: ["project:cache:read"], name: "test-token"})

    # When/Then
    result = Authentication.authenticated_subject(token_value)
    assert result.scopes == ["project:cache:read"]
    assert result.account == account
    assert result.all_projects == false
    assert result.project_ids == []
  end

  test "authenticated_subject does not use stored account token creator as issued_by" do
    # Given
    account = AccountsFixtures.organization_fixture(preload: [:account]).account
    creator = AccountsFixtures.user_fixture(preload: [:account])
    target_organization = AccountsFixtures.organization_fixture(preload: [:account])
    Accounts.add_user_to_organization(creator, target_organization, role: :admin)
    target_project = ProjectsFixtures.project_fixture(account_id: target_organization.account.id)

    {:ok, {_, token_value}} =
      Accounts.create_account_token(%{
        account: account,
        created_by_account: creator.account,
        scopes: ["project:cache:read"],
        name: "test-token",
        all_projects: true
      })

    # When
    result = Authentication.authenticated_subject(token_value)

    # Then
    assert result.created_by_account_id == creator.account.id
    assert result.issued_by == nil

    assert Checks.scopes_permit(result, target_project, "project:cache:read") == false
  end

  test "authenticated_subject counts personal account token use as activity" do
    # Given an operator who only ever reaches the API through a command line
    # token. Without this the inactivity sweep sees no activity at all and
    # eventually retires an account in daily use.
    user = AccountsFixtures.user_fixture(preload: [:account])

    Repo.update_all(
      from(u in User, where: u.id == ^user.id),
      set: [last_sign_in_at: NaiveDateTime.add(NaiveDateTime.utc_now(:second), -200, :day)]
    )

    {:ok, {_, token_value}} =
      Accounts.create_account_token(%{account: user.account, scopes: ["project:cache:read"], name: "test-token"})

    # When
    assert %AuthenticatedAccount{} = Authentication.authenticated_subject(token_value)

    # Then
    refreshed = Accounts.get_user_by_id(user.id)
    assert NaiveDateTime.diff(NaiveDateTime.utc_now(:second), refreshed.last_sign_in_at, :day) == 0
  end

  test "an owner's key on the organization they share counts as activity, a teammate's does not" do
    owner = AccountsFixtures.user_fixture(email: "sharing-owner@workforce.example")
    teammate = AccountsFixtures.user_fixture()
    {:ok, org} = Accounts.get_organization_by_id(owner.account.organization_id)
    Accounts.add_user_to_organization(teammate, org, role: :admin)
    now = NaiveDateTime.utc_now(:second)
    dormant = fn -> now |> Accounts.Dormancy.list_disable_candidates({"workforce.example", []}) |> Enum.map(& &1.id) end

    for ready? <- [false, true] do
      stub(Tuist.Environment, :identity_readers_ready?, fn -> ready? end)

      use_token = fn creator ->
        attrs = %{account: owner.account, created_by_user: creator, scopes: ["ci"], name: "t#{unique_integer()}"}
        {:ok, {_, value}} = Accounts.create_account_token(attrs)

        Repo.update_all(from(u in User, where: u.id == ^owner.id),
          set: [last_sign_in_at: NaiveDateTime.add(now, -200, :day)]
        )

        assert %AuthenticatedAccount{} = Authentication.authenticated_subject(value)
      end

      use_token.(teammate)
      assert dormant.() == [owner.id]
      use_token.(owner)
      assert dormant.() == []
    end
  end

  test "only a detached sole member's own key prevents workforce retirement" do
    owner = AccountsFixtures.user_fixture(email: "operator@workforce.example")
    {:ok, org} = Accounts.get_organization_by_id(owner.account.organization_id)
    user = AccountsFixtures.unlink_user(owner)
    now = NaiveDateTime.utc_now(:second)
    dormant = fn -> now |> Accounts.Dormancy.list_disable_candidates({"workforce.example", []}) |> Enum.map(& &1.id) end

    age = fn ->
      Repo.update_all(from(u in User, where: u.id == ^user.id),
        set: [last_sign_in_at: NaiveDateTime.add(now, -200, :day)]
      )
    end

    create = fn kind ->
      {:ok, {_, value}} =
        Accounts.create_account_token(%{
          account: owner.account,
          created_by_user: user,
          creator_kind: kind,
          scopes: ["ci"],
          name: kind
        })

      value
    end

    age.()
    assert %AuthenticatedAccount{} = Authentication.authenticated_subject(create.("agent"))
    assert dormant.() == [user.id]
    token = create.("user")
    assert %AuthenticatedAccount{issued_by: nil} = Authentication.authenticated_subject(token)
    assert dormant.() == []
    age.()
    Accounts.add_user_to_organization(AccountsFixtures.user_fixture(), org)
    assert %AuthenticatedAccount{} = Authentication.authenticated_subject(token)
    assert dormant.() == [user.id]
  end

  test "a shared organization's tokens neither count as its person's activity nor stop when they are deactivated" do
    owner = AccountsFixtures.user_fixture(preload: [:account])
    member = AccountsFixtures.user_fixture(preload: [:account])
    {:ok, organization} = Accounts.get_organization_by_id(owner.account.organization_id)
    Accounts.add_user_to_organization(member, organization, role: :admin)
    long_ago = NaiveDateTime.add(NaiveDateTime.utc_now(:second), -200, :day)
    Repo.update_all(from(u in User, where: u.id == ^owner.id), set: [last_sign_in_at: long_ago, active: false])

    token = fn creator ->
      attrs = %{account: owner.account, created_by_account: creator, scopes: ["ci"], name: "t#{unique_integer()}"}
      {:ok, {_, value}} = Accounts.create_account_token(attrs)
      value
    end

    {:ok, own, _} =
      Tuist.Guardian.encode_and_sign(owner.account, %{"type" => "account", "scopes" => ["ci"], "user_id" => owner.id})

    {:ok, workload, _} =
      Tuist.Guardian.encode_and_sign(owner.account, %{"type" => "account", "scopes" => ["ci"], "all_projects" => true})

    assert %AuthenticatedAccount{} = Authentication.authenticated_subject(token.(member.account))
    assert %AuthenticatedAccount{} = Authentication.authenticated_subject(workload)
    assert Accounts.get_user_by_id(owner.id).last_sign_in_at == long_ago

    assert Authentication.authenticated_subject(token.(owner.account)) == nil
    assert Authentication.authenticated_subject(own) == nil
  end

  test "authenticated_subject returns nil for account tokens owned by inactive personal users" do
    # Given
    user = AccountsFixtures.user_fixture(preload: [:account])

    {:ok, {_, token_value}} =
      Accounts.create_account_token(%{account: user.account, scopes: ["project:cache:read"], name: "test-token"})

    user |> User.active_changeset(false) |> Repo.update!()

    # When/Then
    assert Authentication.authenticated_subject(token_value) == nil
  end

  test "authenticated_subject returns nil for organization account tokens created by inactive users" do
    # Given
    organization_account = AccountsFixtures.organization_fixture(preload: [:account]).account
    creator = AccountsFixtures.user_fixture(preload: [:account])

    {:ok, {_, token_value}} =
      Accounts.create_account_token(%{
        account: organization_account,
        created_by_account: creator.account,
        scopes: ["project:cache:read"],
        name: "test-token"
      })

    creator |> User.active_changeset(false) |> Repo.update!()

    # When/Then
    assert Authentication.authenticated_subject(token_value) == nil
  end

  test "authenticated_subject returns AuthenticatedAccount for JWT account token" do
    # Given
    account = AccountsFixtures.organization_fixture(preload: [:account]).account

    {:ok, jwt_token, _claims} =
      Authentication.encode_and_sign(
        account,
        %{
          "type" => "account",
          "scopes" => ["preview_create", "cache_read", "run_create"]
        },
        token_type: :access,
        ttl: {1, :hour}
      )

    # When
    %AuthenticatedAccount{
      account: %Account{id: account_id},
      scopes: ["preview_create", "cache_read", "run_create"]
    } = Authentication.authenticated_subject(jwt_token)

    # Then
    assert account_id == account.id
  end

  test "authenticated_subject returns nil for JWT account tokens owned by inactive personal users" do
    # Given
    user = AccountsFixtures.user_fixture(preload: [:account])

    {:ok, jwt_token, _claims} =
      Authentication.encode_and_sign(
        user.account,
        %{
          "type" => "account",
          "scopes" => ["project:cache:read"]
        },
        token_type: :access,
        ttl: {1, :hour}
      )

    user |> User.active_changeset(false) |> Repo.update!()

    # When/Then
    assert Authentication.authenticated_subject(jwt_token) == nil
  end

  test "refresh/2 refuses a refresh token that differs from the one issued under its id" do
    [user, victim] = for _ <- 1..2, do: AccountsFixtures.user_fixture(preload: [:account])
    account_claims = %{"type" => "account", "scopes" => ["cache_read"], "user_id" => user.id}

    for {resource, claims, forged_claims} <- [
          {user, %{}, %{"sub" => to_string(victim.id)}},
          {user.account, account_claims, %{"sub" => to_string(victim.account.id)}},
          {user.account, account_claims, %{"scopes" => ["mcp"]}},
          {user.account, account_claims, %{"all_projects" => true}}
        ] do
      {:ok, token, claims} = Authentication.encode_and_sign(resource, claims, token_type: :refresh)
      {:ok, forged} = Jwt.create_token(Tuist.Guardian, Map.merge(claims, forged_claims))

      assert {:error, :token_not_found} = Authentication.refresh(forged, ttl: {60, :minute})
      assert {:ok, _old, _new} = Authentication.refresh(token, ttl: {60, :minute})
    end
  end

  test "a refresh token is not a credential, however it was signed" do
    user = AccountsFixtures.user_fixture(preload: [:account])
    claims = %{"type" => "account", "scopes" => ["mcp"], "all_projects" => true, "user_id" => user.id}

    for {resource, claims} <- [{user, %{}}, {user.account, claims}], type <- ["refresh", "refresh_token"] do
      {:ok, token, _claims} = Tuist.Guardian.encode_and_sign(resource, claims, token_type: type)
      assert Authentication.authenticated_subject(token) == nil

      {:ok, access_token, _claims} = Tuist.Guardian.encode_and_sign(resource, claims, token_type: "access")
      assert Authentication.authenticated_subject(access_token)
    end
  end

  test "refresh/2 refuses a refresh token no one issued" do
    user = AccountsFixtures.user_fixture(preload: [:account])

    # Signed with the right key, as whoever holds a leaked one could.
    {:ok, claims} = Jwt.build_claims(Tuist.Guardian, user, to_string(user.id), %{"typ" => "refresh"})
    {:ok, forged} = Jwt.create_token(Tuist.Guardian, Map.put(claims, "typ", "refresh"))
    assert {:error, :token_not_found} = Authentication.refresh(forged, ttl: {60, :minute})
  end

  test "only an API refresh token can start an API rotation" do
    user = AccountsFixtures.user_fixture(preload: [:account])

    for type <- ["access", "access_token", "refresh_token"] do
      {:ok, token, _} = Tuist.Guardian.encode_and_sign(user, %{}, token_type: type)
      assert {:error, :invalid_token_type} = Authentication.refresh(token, ttl: {60, :minute})
    end
  end

  test "an account key cannot grant new access after its creator is deactivated" do
    account = AccountsFixtures.organization_fixture(preload: [:account]).account
    creator = AccountsFixtures.user_fixture(preload: [:account])

    {:ok, {_, key}} =
      Accounts.create_account_token(%{
        account: account,
        created_by_account: creator.account,
        scopes: ["ci"],
        name: "build"
      })

    subject = Authentication.authenticated_subject(key)
    assert {:ok, :issued} = Accounts.issue_account_access(subject, fn -> {:ok, :issued} end)
    creator |> User.active_changeset(false) |> Repo.update!()
    refute Authentication.authenticated_subject(key)
    assert {:error, :credentials_revoked} = Accounts.issue_account_access(subject, fn -> {:ok, :issued} end)
  end

  test "refresh/2 refreshes an account JWT" do
    # Given
    account = AccountsFixtures.organization_fixture(preload: [:account]).account

    {:ok, refresh_token, _claims} =
      Authentication.encode_and_sign(
        account,
        %{
          "type" => "account",
          "scopes" => ["preview_create"]
        },
        token_type: :refresh,
        ttl: {60, :minute}
      )

    # When
    {:ok, _old, {new_refresh_token, new_claims}} =
      Authentication.refresh(refresh_token, ttl: {60, :minute})

    # Then
    assert new_claims["preferred_username"] == account.name
    assert new_claims["type"] == "account"
    assert new_claims["scopes"] == ["preview_create"]

    {:ok, %AuthenticatedAccount{account: %Account{id: refreshed_account_id}}, _} =
      Tuist.Guardian.resource_from_token(new_refresh_token)

    assert refreshed_account_id == account.id
  end

  test "refresh/2 refreshes the account handle" do
    # Given
    %User{id: id, account: %{name: name}} =
      user = AccountsFixtures.user_fixture()

    {:ok, refresh_token, _opts} =
      Authentication.encode_and_sign(
        user,
        %{
          email: user.email,
          preferred_username: user.account.name
        },
        token_type: :refresh,
        ttl: {60, :minute}
      )

    {:ok, %User{id: ^id}, %{"preferred_username" => ^name}} =
      Tuist.Guardian.resource_from_token(refresh_token)

    # When
    new_handle = "new#{System.unique_integer()}"
    Accounts.update_account(user.account, %{name: new_handle})

    # Then
    {:ok, _old_token, {_new_refresh_token, new_claims}} =
      Authentication.refresh(refresh_token, ttl: {60, :minute})

    assert new_claims["preferred_username"] == new_handle
  end

  describe "encode_and_sign/3 with cache access claims" do
    test "adds projects claim with user's accessible project handles" do
      # Given
      user = AccountsFixtures.user_fixture()
      project1 = ProjectsFixtures.project_fixture(account: user.account)
      project2 = ProjectsFixtures.project_fixture(account: user.account)
      CommandEventsFixtures.command_event_fixture(project_id: project1.id)
      CommandEventsFixtures.command_event_fixture(project_id: project2.id)

      # When
      {:ok, _token, claims} =
        Authentication.encode_and_sign(
          user,
          %{email: user.email},
          token_type: :access,
          ttl: {1, :hour}
        )

      # Then
      assert is_list(claims["projects"])
      assert "#{user.account.name}/#{project1.name}" in claims["projects"]
      assert "#{user.account.name}/#{project2.name}" in claims["projects"]
      refute Map.has_key?(claims, "accounts")
      assert claims["cache_grants"]["account"]["read"] == []
      assert claims["cache_grants"]["account"]["write"] == []
      assert "#{user.account.name}/#{project1.name}" in claims["cache_grants"]["project"]["read"]
      assert "#{user.account.name}/#{project2.name}" in claims["cache_grants"]["project"]["write"]
    end

    test "adds empty projects claim without embedding account access when user has no projects" do
      # Given
      user = AccountsFixtures.user_fixture()

      # When
      {:ok, _token, claims} =
        Authentication.encode_and_sign(
          user,
          %{email: user.email},
          token_type: :access,
          ttl: {1, :hour}
        )

      # Then
      assert claims["projects"] == []
      refute Map.has_key?(claims, "accounts")
      assert claims["cache_grants"]["account"]["read"] == []
      assert claims["cache_grants"]["account"]["write"] == []
      assert claims["cache_grants"]["project"]["read"] == []
      assert claims["cache_grants"]["project"]["write"] == []
    end

    test "includes projects from organization memberships" do
      # Given
      user = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture()
      Accounts.add_user_to_organization(user, organization, role: :admin)
      project = ProjectsFixtures.project_fixture(account: organization.account)
      CommandEventsFixtures.command_event_fixture(project_id: project.id)

      # When
      {:ok, _token, claims} =
        Authentication.encode_and_sign(
          user,
          %{email: user.email},
          token_type: :access,
          ttl: {1, :hour}
        )

      # Then
      assert "#{organization.account.name}/#{project.name}" in claims["projects"]
      refute Map.has_key?(claims, "accounts")
      assert claims["cache_grants"]["account"]["read"] == []
      assert claims["cache_grants"]["account"]["write"] == []

      assert "#{organization.account.name}/#{project.name}" in claims["cache_grants"]["project"]["read"]
    end

    test "omits cache write grants for user-accessible accounts restricted to tokens" do
      # Given
      user = AccountsFixtures.user_fixture()
      personal_project = ProjectsFixtures.project_fixture(account: user.account)
      organization = AccountsFixtures.organization_fixture()
      Accounts.add_user_to_organization(user, organization, role: :admin)

      {:ok, organization_account} =
        Accounts.update_account(organization.account, %{cache_write_policy: :tokens_only})

      organization_project = ProjectsFixtures.project_fixture(account: organization_account)

      # When
      {:ok, _token, claims} =
        Authentication.encode_and_sign(
          user,
          %{email: user.email},
          token_type: :access,
          ttl: {1, :hour}
        )

      # Then
      personal_project_handle = "#{user.account.name}/#{personal_project.name}"
      organization_project_handle = "#{organization_account.name}/#{organization_project.name}"

      assert organization_project_handle in claims["projects"]
      assert organization_project_handle in claims["cache_grants"]["project"]["read"]
      refute organization_project_handle in claims["cache_grants"]["project"]["write"]
      assert personal_project_handle in claims["cache_grants"]["project"]["write"]
    end

    test "uses account JWT scopes when embedding account cache claims" do
      # Given
      account = AccountsFixtures.organization_fixture(preload: [:account]).account
      project = ProjectsFixtures.project_fixture(account: account)

      # When
      {:ok, _token, claims} =
        Authentication.encode_and_sign(
          account,
          %{
            "type" => "account",
            "scopes" => ["account:cache:write", "project:cache:write"],
            "all_projects" => true
          },
          token_type: :access,
          ttl: {1, :hour}
        )

      # Then
      project_handle = "#{account.name}/#{project.name}"

      assert claims["accounts"] == [account.name]
      assert claims["projects"] == [project_handle]
      assert claims["cache_grants"]["account"]["read"] == [account.name]
      assert claims["cache_grants"]["account"]["write"] == [account.name]
      assert claims["cache_grants"]["project"]["read"] == [project_handle]
      assert claims["cache_grants"]["project"]["write"] == [project_handle]
    end

    test "keeps user token size independent from accessible account count" do
      # Given
      user = AccountsFixtures.user_fixture()

      for _ <- 1..20 do
        organization = AccountsFixtures.organization_fixture()
        Accounts.add_user_to_organization(user, organization, role: :admin)
      end

      # When
      {:ok, token, claims} =
        Authentication.encode_and_sign(
          user,
          %{email: user.email},
          token_type: :access,
          ttl: {1, :hour}
        )

      # Then
      refute Map.has_key?(claims, "accounts")
      assert claims["cache_grants"]["account"]["read"] == []
      assert claims["cache_grants"]["account"]["write"] == []
      assert byte_size(token) < 5_000
    end

    test "drops stale account claims when signing user tokens" do
      # Given
      user = AccountsFixtures.user_fixture()

      # When
      {:ok, _token, claims} =
        Authentication.encode_and_sign(
          user,
          %{"accounts" => ["stale-account"], email: user.email},
          token_type: :access,
          ttl: {1, :hour}
        )

      # Then
      refute Map.has_key?(claims, "accounts")
    end

    test "does not grant account-scoped access to project-scoped subjects" do
      # Given
      project = ProjectsFixtures.project_fixture()

      # When
      {:ok, _token, claims} =
        Authentication.encode_and_sign(
          project,
          %{},
          token_type: :access,
          ttl: {1, :hour}
        )

      # Then
      assert claims["accounts"] == []
      assert claims["projects"] == ["#{project.account.name}/#{project.name}"]
      assert claims["cache_grants"]["account"]["read"] == []
      assert claims["cache_grants"]["project"]["read"] == ["#{project.account.name}/#{project.name}"]
      assert claims["cache_grants"]["project"]["write"] == ["#{project.account.name}/#{project.name}"]
    end

    test "preserves existing claims while adding projects" do
      # Given
      user = AccountsFixtures.user_fixture()
      ProjectsFixtures.project_fixture(account: user.account)

      # When
      {:ok, _token, claims} =
        Authentication.encode_and_sign(
          user,
          %{email: user.email, custom_claim: "custom_value"},
          token_type: :access,
          ttl: {1, :hour}
        )

      # Then
      assert claims["email"] == user.email
      assert claims["custom_claim"] == "custom_value"
      assert is_list(claims["projects"])
      refute Map.has_key?(claims, "accounts")
      assert is_map(claims["cache_grants"])
    end
  end
end
