defmodule TuistWeb.API.OrganizationsControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use TuistTestSupport.Cases.StubCase, billing: true
  use Mimic

  alias Tuist.Accounts
  alias Tuist.Billing
  alias Tuist.Billing.UsagePricing
  alias Tuist.Environment
  alias Tuist.Runners.Allowance
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.BillingFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistWeb.Authentication

  setup do
    user = AccountsFixtures.user_fixture(preload: [:account])
    %{user: user}
  end

  describe "GET /api/organizations" do
    test "discovers current memberships with a native OAuth PKCE grant", %{conn: conn, user: user} do
      client_id = Ecto.UUID.generate()
      stub(Environment, :oauth_client_id, fn -> client_id end)
      verifier = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
      organization = AccountsFixtures.organization_fixture()
      other_organization = AccountsFixtures.organization_fixture()
      Accounts.add_user_to_organization(user, organization, role: :viewer)
      Accounts.add_user_to_organization(user, other_organization, role: :admin)
      AccountsFixtures.organization_fixture()

      authorization =
        conn
        |> log_in_user(user)
        |> get(~p"/oauth2/authorize", %{
          "response_type" => "code",
          "client_id" => client_id,
          "redirect_uri" => "tuist://oauth-callback",
          "state" => "organization-discovery",
          "code_challenge" => :sha256 |> :crypto.hash(verifier) |> Base.url_encode64(padding: false),
          "code_challenge_method" => "S256"
        })

      %{"code" => code, "state" => "organization-discovery"} =
        authorization |> redirected_to() |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()

      %{"access_token" => token} =
        build_conn()
        |> post(~p"/oauth2/token", %{
          "grant_type" => "authorization_code",
          "client_id" => client_id,
          "redirect_uri" => "tuist://oauth-callback",
          "code" => code,
          "code_verifier" => verifier
        })
        |> json_response(200)

      response =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> get(~p"/api/organizations")
        |> json_response(200)

      assert Enum.sort(Enum.map(response["organizations"], & &1["name"])) ==
               Enum.sort([user.account.name, organization.account.name, other_organization.account.name])

      {:ok, restricted_token, _} =
        Tuist.Guardian.encode_and_sign(
          user.account,
          %{"type" => "account", "user_id" => user.id, "all_projects" => false, "scopes" => ["project:previews:read"]},
          token_type: "access_token"
        )

      own_organization_only = fn token ->
        assert %{"organizations" => [%{"name" => name}]} =
                 build_conn()
                 |> put_req_header("authorization", "Bearer #{token}")
                 |> get(~p"/api/organizations")
                 |> json_response(200)

        assert name == user.account.name
      end

      own_organization_only.(restricted_token)

      Accounts.remove_user_from_organization(user, organization, may_change_admins: true)
      Accounts.remove_user_from_organization(user, other_organization, may_change_admins: true)

      own_organization_only.(token)

      Accounts.add_user_to_organization(user, organization, role: :viewer)
      grant = Boruta.AccessTokensAdapter.get_by(value: token)
      {:ok, _} = Boruta.AccessTokensAdapter.revoke(grant)

      own_organization_only.(token)
    end

    test "account tokens do not discover their creator's other organizations", %{user: user} do
      organization = AccountsFixtures.organization_fixture(creator: user)
      AccountsFixtures.organization_fixture(creator: user)

      for account <- [user.account, organization.account], all_projects <- [false, true] do
        {:ok, {_, token}} =
          Accounts.create_account_token(%{
            account: account,
            created_by_account: user.account,
            scopes: ["project:previews:read"],
            all_projects: all_projects,
            name: "organization-discovery-#{all_projects}"
          })

        response =
          build_conn()
          |> put_req_header("authorization", "Bearer #{token}")
          |> get(~p"/api/organizations")
          |> json_response(200)

        assert Enum.map(response["organizations"], & &1["name"]) == [account.name]
      end
    end

    test "returns organizations", %{conn: conn, user: user} do
      # Given
      conn = Authentication.put_current_user(conn, user)

      organization_one = AccountsFixtures.organization_fixture(name: "tuist-org")
      Accounts.add_user_to_organization(user, organization_one)

      AccountsFixtures.organization_fixture(name: "tuist-org-2")

      organization_three = AccountsFixtures.organization_fixture(name: "tuist-org-3")
      Accounts.add_user_to_organization(user, organization_three, role: :admin)

      # When
      conn = get(conn, ~p"/api/organizations")

      # Then
      response = json_response(conn, :ok)

      assert [
               %{
                 "id" => organization_one.id,
                 "invitations" => [],
                 "members" => [],
                 "name" => "tuist-org",
                 "plan" => "air"
               },
               %{
                 "id" => organization_three.id,
                 "invitations" => [],
                 "members" => [],
                 "name" => "tuist-org-3",
                 "plan" => "air"
               }
             ] ==
               response["organizations"]
               |> Enum.reject(&(&1["id"] == user.account.organization_id))
               |> Enum.sort_by(& &1["name"])
    end

    test "returns the user's own account, which is an organization", %{conn: conn, user: user} do
      conn = conn |> Authentication.put_current_user(user) |> get(~p"/api/organizations")

      assert [%{"id" => id, "name" => name}] = json_response(conn, :ok)["organizations"]
      assert {id, name} == {user.account.organization_id, user.account.name}
    end

    test "returns empty list when user does not belong to any organization", %{conn: conn} do
      # Given
      user = AccountsFixtures.personal_user_fixture()
      conn = Authentication.put_current_user(conn, user)

      # When
      conn = get(conn, ~p"/api/organizations")

      # Then
      %{"organizations" => []} = json_response(conn, :ok)
    end

    test "returns the project's organization when authenticated with a project token", %{
      conn: conn
    } do
      # Given
      organization = AccountsFixtures.organization_fixture(name: "tuist-org")

      project =
        ProjectsFixtures.project_fixture(
          account: organization.account,
          preload: [:account]
        )

      conn = Authentication.put_current_project(conn, project)

      # When
      conn = get(conn, ~p"/api/organizations")

      # Then
      response = json_response(conn, :ok)

      assert [
               %{
                 "id" => organization.id,
                 "name" => "tuist-org",
                 "plan" => "air",
                 "members" => [],
                 "invitations" => []
               }
             ] == response["organizations"]
    end

    test "returns empty list when authenticated with a project token of a personal account", %{
      conn: conn
    } do
      # Given
      user = AccountsFixtures.personal_user_fixture()
      project = ProjectsFixtures.project_fixture(account: user.account, preload: [:account])
      conn = Authentication.put_current_project(conn, project)

      # When
      conn = get(conn, ~p"/api/organizations")

      # Then
      assert %{"organizations" => []} == json_response(conn, :ok)
    end
  end

  describe "GET /api/organizations with bearer credentials" do
    @describetag :organization_credentials

    for owner <- [:personal, :organization], credential <- [:account_token, :account_jwt] do
      @owner owner
      @credential credential

      test "returns only the owning organization for #{@owner} #{@credential}", %{conn: conn} do
        user = AccountsFixtures.personal_user_fixture()
        organization = AccountsFixtures.organization_fixture()
        Accounts.add_user_to_organization(user, organization)
        other_organization = AccountsFixtures.organization_fixture()
        Accounts.add_user_to_organization(user, other_organization)

        account = if @owner == :personal, do: user.account, else: organization.account

        token =
          case @credential do
            :account_token ->
              {:ok, {_, token}} =
                Accounts.create_account_token(%{
                  account: account,
                  name: "organizations",
                  scopes: ["project:cache:read"],
                  all_projects: true
                })

              token

            :account_jwt ->
              {:ok, token, _} =
                Tuist.Authentication.encode_and_sign(account, %{
                  "type" => "account",
                  "scopes" => ["project:cache:read"],
                  "all_projects" => true,
                  "user_id" => user.id
                })

              token
          end

        conn = conn |> put_req_header("authorization", "Bearer #{token}") |> get(~p"/api/organizations")

        expected =
          if @owner == :personal do
            []
          else
            [
              %{
                "id" => organization.id,
                "name" => account.name,
                "plan" => "air",
                "members" => [],
                "invitations" => []
              }
            ]
          end

        assert json_response(conn, :ok) == %{"organizations" => expected}
      end
    end
  end

  describe "GET /api/organizations/{id}" do
    setup do
      stub(Environment, :mail_configured?, fn -> false end)
      :ok
    end

    test "returns an organization", %{conn: conn, user: user} do
      # Given
      conn = Authentication.put_current_user(conn, user)

      organization = AccountsFixtures.organization_fixture(name: "tuist-org")
      Accounts.add_user_to_organization(user, organization)

      Accounts.invite_user_to_organization("tuist-inviter@tuist.io", %{
        inviter: user,
        to: organization,
        url: fn token -> token end
      })

      # When
      conn = get(conn, ~p"/api/organizations/tuist-org")

      # Then
      response = json_response(conn, :ok)
      assert response["name"] == "tuist-org"
      assert response["plan"] == "air"
    end

    test "embedded invitations carry the role they will grant", %{conn: conn, user: user} do
      # Given — the Invitation schema marks role required, so an embedded
      # invitation without it fails generated-client decoding.
      conn = Authentication.put_current_user(conn, user)
      organization = AccountsFixtures.organization_fixture(name: "tuist-org", creator: user)

      {:ok, _invitation} =
        Accounts.invite_user_to_organization(
          "invited-viewer@tuist.io",
          %{inviter: user, to: organization, url: fn token -> token end},
          role: :viewer
        )

      # When
      conn = get(conn, ~p"/api/organizations/tuist-org")

      # Then
      [invitation] = json_response(conn, :ok)["invitations"]
      assert invitation["role"] == "viewer"
    end

    test "lists viewers alongside admins and users", %{conn: conn, user: user} do
      # Given
      conn = Authentication.put_current_user(conn, user)

      organization = AccountsFixtures.organization_fixture(name: "tuist-org", creator: user)
      viewer = AccountsFixtures.user_fixture(email: "tuist-viewer@tuist.io")
      Accounts.add_user_to_organization(viewer, organization, role: :viewer)

      # When
      conn = get(conn, ~p"/api/organizations/tuist-org")

      # Then
      response = json_response(conn, :ok)

      assert Enum.find(response["members"], &(&1["id"] == viewer.id))["role"] == "viewer"
    end

    test "leaves the token out of Admin invitations for members who can't make someone an admin", %{
      conn: conn,
      user: user
    } do
      admin = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(creator: admin)
      opts = %{inviter: admin, to: organization, url: &"/#{&1}"}
      {:ok, for_admin} = Accounts.invite_user_to_organization("admin@example.com", opts, role: :admin)
      {:ok, for_user} = Accounts.invite_user_to_organization("user@example.com", opts, role: :user)
      Accounts.add_user_to_organization(user, organization, role: :user)
      role = organization |> Accounts.organization_roles() |> Enum.find(&(&1.preset == :user))
      {:ok, _} = Accounts.update_organization_role(role, %{permissions: ["account:invitations:read" | role.permissions]})

      tokens = fn user ->
        conn
        |> Authentication.put_current_user(user)
        |> get(~p"/api/organizations/#{organization.account.name}")
        |> json_response(:ok)
        |> Map.fetch!("invitations")
        |> Map.new(&{&1["role"], &1["token"]})
      end

      assert tokens.(user) == %{"admin" => "", "user" => for_user.token}
      assert tokens.(admin) == %{"admin" => for_admin.token, "user" => for_user.token}
    end

    test "does not return invitations to an organization member without invitation read access", %{conn: conn, user: user} do
      organization = AccountsFixtures.organization_fixture(name: "tuist-org", creator: user)
      member = AccountsFixtures.user_fixture(email: "tuist-member@tuist.io")
      Accounts.add_user_to_organization(member, organization)

      {:ok, _invitation} =
        Accounts.invite_user_to_organization(
          "invited-viewer@tuist.io",
          %{inviter: user, to: organization, url: fn token -> token end},
          role: :viewer
        )

      conn =
        conn
        |> Authentication.put_current_user(member)
        |> get(~p"/api/organizations/tuist-org")

      assert json_response(conn, :ok)["invitations"] == []
    end

    test "returns an organization with an active pro plan", %{conn: conn, user: user} do
      # Given
      conn = Authentication.put_current_user(conn, user)

      organization = AccountsFixtures.organization_fixture(name: "tuist-org")
      Accounts.add_user_to_organization(user, organization)

      Accounts.invite_user_to_organization("tuist-inviter@tuist.io", %{
        inviter: user,
        to: organization,
        url: fn token -> token end
      })

      BillingFixtures.subscription_fixture(
        account_id: organization.account.id,
        plan: :pro,
        status: "active"
      )

      # When
      conn = get(conn, ~p"/api/organizations/tuist-org")

      # Then
      response = json_response(conn, :ok)
      assert response["name"] == "tuist-org"
      assert response["plan"] == "pro"
    end

    test "returns an organization with an account token with members read scope", %{conn: conn, user: user} do
      # Given
      organization = AccountsFixtures.organization_fixture(name: "tuist-org", creator: user)
      member = AccountsFixtures.user_fixture(email: "tuist-member@tuist.io")
      Accounts.add_user_to_organization(member, organization)

      Accounts.invite_user_to_organization("tuist-inviter@tuist.io", %{
        inviter: user,
        to: organization,
        url: fn token -> token end
      })

      token = account_token_value(organization.account, user.account, ["account:members:read"])

      # When
      conn =
        conn
        |> put_req_header("authorization", "Bearer #{token}")
        |> get(~p"/api/organizations/tuist-org")

      # Then
      response = json_response(conn, :ok)

      assert response["name"] == "tuist-org"
      assert Enum.any?(response["members"], &(&1["name"] == "tuist-member"))
      assert Enum.any?(response["invitations"], &(&1["invitee_email"] == "tuist-inviter@tuist.io"))
    end

    test "returns :forbidden when an account token belongs to another organization", %{conn: conn, user: user} do
      # Given
      organization = AccountsFixtures.organization_fixture(name: "tuist-org", creator: user)
      other_organization = AccountsFixtures.organization_fixture()
      token = account_token_value(other_organization.account, user.account, ["account:members:read"])

      # When
      conn =
        conn
        |> put_req_header("authorization", "Bearer #{token}")
        |> get(~p"/api/organizations/#{organization.account.name}")

      # Then
      response = json_response(conn, :forbidden)

      assert response["message"] ==
               "The authenticated subject is not authorized to perform this action"
    end

    test "returns :not_found when organization does not exist", %{conn: conn, user: user} do
      # Given
      conn = Authentication.put_current_user(conn, user)

      # When
      conn = get(conn, ~p"/api/organizations/tuist-org")

      # Then
      response = json_response(conn, :not_found)
      assert response["message"] == "Organization not found"
    end

    test "returns :fobidden when user is not authorized to read an organization", %{
      conn: conn,
      user: user
    } do
      # Given
      conn = Authentication.put_current_user(conn, user)

      AccountsFixtures.organization_fixture(name: "tuist-org")

      # When
      conn = get(conn, ~p"/api/organizations/tuist-org")

      # Then
      response = json_response(conn, :forbidden)

      assert response["message"] ==
               "The authenticated subject is not authorized to perform this action"
    end
  end

  describe "GET /api/organizations/{id}/usage" do
    setup do
      stub(Environment, :mail_configured?, fn -> false end)
      :ok
    end

    test "returns the current billing period's usage and charges", %{conn: conn, user: user} do
      # Given
      conn = Authentication.put_current_user(conn, user)
      organization = AccountsFixtures.organization_fixture(name: "tuist-org")
      Accounts.add_user_to_organization(user, organization)
      account_id = organization.account.id

      period = {~U[2026-10-22 08:30:00.123456Z], ~U[2026-11-22 08:30:00.123456Z]}

      stub(Billing, :effective_plan, fn %{id: ^account_id} -> :pro end)
      stub_period_usage(account_id, period)

      # When
      conn = get(conn, ~p"/api/organizations/tuist-org/usage")

      # Then
      assert json_response(conn, :ok) == %{
               "current_month_remote_cache_hits" => 0,
               "period" => %{"start" => "2026-10-22T08:30:00Z", "end" => "2026-11-22T08:30:00Z"},
               "cache_egress" => %{
                 "used" => 120_300_000_000,
                 "included" => 100_000_000_000,
                 "billable" => 20_300_000_000,
                 "charge_cents" => 710
               },
               "cache_requests" => %{
                 "used" => 412_000,
                 "included" => 1_000_000,
                 "billable" => 0,
                 "charge_cents" => 0
               },
               "passing_test_cases" => %{
                 "used" => 6_200_000,
                 "included" => 5_000_000,
                 "billable" => 1_200_000,
                 "charge_cents" => 240
               },
               "runner_minutes" => %{"used" => 250, "included" => 100, "charge_cents" => 1_200},
               "estimated_charge_cents" => 2_150
             }
    end

    test "charges an account not on Pro only for runner minutes", %{conn: conn, user: user} do
      # Given
      conn = Authentication.put_current_user(conn, user)
      organization = AccountsFixtures.organization_fixture(name: "tuist-org")
      Accounts.add_user_to_organization(user, organization)
      stub_period_usage(organization.account.id, {~U[2026-10-01 00:00:00Z], ~U[2026-11-01 00:00:00Z]})

      # When
      conn = get(conn, ~p"/api/organizations/tuist-org/usage")

      # Then
      response = json_response(conn, :ok)
      assert response["cache_egress"]["billable"] == 20_300_000_000
      assert response["cache_egress"]["charge_cents"] == 0
      assert response["passing_test_cases"]["charge_cents"] == 0
      assert response["runner_minutes"]["charge_cents"] == 1_200
      assert response["estimated_charge_cents"] == 1_200
    end

    test "returns no charges for an organization without usage", %{conn: conn, user: user} do
      # Given
      conn = Authentication.put_current_user(conn, user)
      organization = AccountsFixtures.organization_fixture(name: "tuist-org")
      Accounts.add_user_to_organization(user, organization)

      # When
      conn = get(conn, ~p"/api/organizations/tuist-org/usage")

      # Then
      response = json_response(conn, :ok)
      assert response["current_month_remote_cache_hits"] == 0
      assert response["estimated_charge_cents"] == 0

      assert response["cache_egress"] == %{
               "used" => 0,
               "included" => 100_000_000_000,
               "billable" => 0,
               "charge_cents" => 0
             }

      assert response["passing_test_cases"] == %{
               "used" => 0,
               "included" => 5_000_000,
               "billable" => 0,
               "charge_cents" => 0
             }

      assert %{"used" => 0, "charge_cents" => 0} = response["runner_minutes"]
      assert {:ok, _, 0} = DateTime.from_iso8601(response["period"]["start"])
    end

    test "returns :not_found when organization does not exist", %{conn: conn, user: user} do
      # Given
      conn = Authentication.put_current_user(conn, user)

      # When
      conn = get(conn, ~p"/api/organizations/tuist-org/usage")

      # Then
      response = json_response(conn, :not_found)
      assert response["message"] == "Organization not found"
    end

    test "returns :fobidden when user is not authorized to read an organization", %{
      conn: conn,
      user: user
    } do
      # Given
      conn = Authentication.put_current_user(conn, user)

      AccountsFixtures.organization_fixture(name: "tuist-org")

      # When
      conn = get(conn, ~p"/api/organizations/tuist-org/usage")

      # Then
      response = json_response(conn, :forbidden)

      assert response["message"] ==
               "The authenticated subject is not authorized to perform this action"
    end
  end

  describe "DELETE /api/organizations/{id}" do
    test "deletes a given organization", %{conn: conn, user: user} do
      # Given
      conn = Authentication.put_current_user(conn, user)

      organization = AccountsFixtures.organization_fixture(name: "tuist-org", creator: user)

      # When
      conn = delete(conn, ~p"/api/organizations/tuist-org")

      # Then
      response = json_response(conn, :no_content)
      assert response == %{}
      assert Accounts.get_organization_by_id(organization.id) == {:error, :not_found}
    end

    test "returns :forbidden when a user is not an admin of an organization", %{
      conn: conn,
      user: user
    } do
      # Given
      conn = Authentication.put_current_user(conn, user)

      organization = AccountsFixtures.organization_fixture(name: "tuist-org")
      Accounts.add_user_to_organization(user, organization)

      # When
      conn = delete(conn, ~p"/api/organizations/tuist-org")

      # Then
      response = json_response(conn, :forbidden)

      assert response["message"] ==
               "The authenticated subject is not authorized to perform this action"
    end

    test "returns :not_found if an organization does not exist", %{conn: conn, user: user} do
      # Given
      conn = Authentication.put_current_user(conn, user)

      # When
      conn = delete(conn, ~p"/api/organizations/non-existent-tuist-org")

      # Then
      response = json_response(conn, :not_found)
      assert response["message"] == "Organization non-existent-tuist-org not found."
    end
  end

  describe "POST /api/organizations" do
    test "creates an organization", %{conn: conn, user: user} do
      # Given
      conn = Authentication.put_current_user(conn, user)

      # When

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/organizations", name: "tuist-org")

      # Then
      response = json_response(conn, :ok)
      assert response["name"] == "tuist-org"
    end

    test "returns bad request when organization already exists", %{conn: conn, user: user} do
      # Given
      conn = Authentication.put_current_user(conn, user)

      AccountsFixtures.organization_fixture(name: "tuist-org")

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/organizations", name: "tuist-org")

      # Then
      response = json_response(conn, :bad_request)

      assert response["message"] ==
               "A user or organization with the handle tuist-org already exists"
    end

    test "returns bad request when a user with the same handle already exists", %{
      conn: conn,
      user: user
    } do
      # Given
      conn = Authentication.put_current_user(conn, user)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/organizations", name: user.account.name)

      # Then
      response = json_response(conn, :bad_request)

      assert response["message"] ==
               "A user or organization with the handle #{user.account.name} already exists"
    end

    test "returns bad request when organization contains a dot", %{conn: conn, user: user} do
      # Given
      conn = Authentication.put_current_user(conn, user)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/organizations", name: "tuist.org")

      # Then
      response = json_response(conn, :bad_request)

      assert response["message"] ==
               "Organization name can't contain a dot. Please use a different name, such as tuist-org."
    end

    test "returns bad request when organization contains a space", %{conn: conn, user: user} do
      # Given
      conn = Authentication.put_current_user(conn, user)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/organizations", name: "tuist org")

      # Then
      response = json_response(conn, :bad_request)

      assert response["message"] ==
               "Organization must contain only alphanumeric characters"
    end
  end

  describe "PUT /api/organizations/:organization_name" do
    test "ordinary organization administrators can disable SSO under instance trust", %{conn: conn, user: user} do
      AccountsFixtures.organization_fixture(
        name: "tuist-org",
        creator: user,
        sso_provider: :google,
        sso_organization_id: "apiorgs-example.com"
      )

      stub(Environment, :sso_require_login_domain_verification?, fn -> false end)

      conn =
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> put(~p"/api/organizations/tuist-org", sso_provider: "none")

      assert json_response(conn, :ok)["sso_provider"] == nil
    end

    test "only the person can change SSO on the organization that is their own account", %{conn: conn, user: user} do
      owner = AccountsFixtures.user_fixture(preload: [:account])
      {:ok, organization} = Accounts.get_organization_by_id(owner.account.organization_id)
      Accounts.add_user_to_organization(user, organization, role: :admin)
      conn = put_req_header(conn, "content-type", "application/json")
      path = ~p"/api/organizations/#{owner.account.name}"

      assert conn |> Authentication.put_current_user(user) |> put(path, sso_provider: "none") |> json_response(:forbidden)
      assert conn |> Authentication.put_current_user(owner) |> put(path, sso_provider: "none") |> json_response(:ok)
    end

    test "instance trust does not bypass ordinary organization authorization", %{conn: conn, user: user} do
      AccountsFixtures.organization_fixture(name: "tuist-org")
      stub(Environment, :sso_require_login_domain_verification?, fn -> false end)

      conn =
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> put(~p"/api/organizations/tuist-org", sso_provider: "none")

      assert json_response(conn, :forbidden)
    end

    test "doesn't let a member allowed to manage organization settings change sign-on", %{conn: conn, user: user} do
      organization =
        AccountsFixtures.organization_fixture(sso_provider: :google, sso_organization_id: unique_sso_domain())

      Accounts.add_user_to_organization(user, organization, role: :user)
      role = organization |> Accounts.organization_roles() |> Enum.find(&(&1.preset == :user))

      {:ok, _} =
        Accounts.update_organization_role(role, %{permissions: ["account:organization:write" | role.permissions]})

      conn =
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> put(~p"/api/organizations/#{organization.account.name}", sso_provider: "none")

      assert json_response(conn, :forbidden)
      assert {:ok, %{sso_provider: :google}} = Accounts.get_organization_by_id(organization.id)
    end

    test "allows an ordinary organization administrator to configure Google under instance trust", %{conn: conn} do
      domain = unique_sso_domain()
      user = Accounts.find_or_create_user_from_oauth2(google_oauth_identity(domain))
      AccountsFixtures.organization_fixture(name: "tuist-org", creator: user)
      stub(Environment, :sso_require_login_domain_verification?, fn -> false end)

      conn =
        conn
        |> Authentication.put_current_user(user)
        |> put_req_header("content-type", "application/json")
        |> put(~p"/api/organizations/tuist-org", sso_provider: "google", sso_organization_id: domain)

      assert json_response(conn, :ok)["sso_provider"] == "google"
    end

    test "updates an organization with SSO settings when user's google hosted domain is equal to the new value",
         %{conn: conn} do
      # Given
      domain = unique_sso_domain()
      user = Accounts.find_or_create_user_from_oauth2(google_oauth_identity(domain))

      conn = Authentication.put_current_user(conn, user)

      AccountsFixtures.organization_fixture(name: "tuist-org", creator: user)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> put(~p"/api/organizations/tuist-org",
          sso_provider: "google",
          sso_organization_id: domain
        )

      # Then
      response = json_response(conn, :ok)
      assert response["name"] == "tuist-org"
      assert response["sso_provider"] == "google"
      assert response["sso_organization_id"] == domain
      assert response["sso_enforced"] == false
      assert response["sso_automatic_enrollment"] == true
    end

    test "can explicitly make Google enrollment invitation-only", %{conn: conn} do
      domain = unique_sso_domain()
      user = Accounts.find_or_create_user_from_oauth2(google_oauth_identity(domain))

      conn = Authentication.put_current_user(conn, user)

      AccountsFixtures.organization_fixture(name: "tuist-org", creator: user)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> put(~p"/api/organizations/tuist-org",
          sso_provider: "google",
          sso_organization_id: domain,
          sso_automatic_enrollment: false
        )

      response = json_response(conn, :ok)
      assert response["sso_automatic_enrollment"] == false
    end

    test "preserves an existing Google enrollment policy when it is omitted", %{conn: conn} do
      domain = unique_sso_domain()
      user = Accounts.find_or_create_user_from_oauth2(google_oauth_identity(domain))

      conn = Authentication.put_current_user(conn, user)

      AccountsFixtures.organization_fixture(
        name: "tuist-org",
        creator: user,
        sso_provider: :google,
        sso_organization_id: domain,
        sso_automatic_enrollment: false
      )

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> put(~p"/api/organizations/tuist-org",
          sso_provider: "google",
          sso_organization_id: domain
        )

      response = json_response(conn, :ok)
      assert response["sso_automatic_enrollment"] == false
    end

    test "preserves enforcement when updating the same provider", %{conn: conn} do
      domain = unique_sso_domain()
      user = Accounts.find_or_create_user_from_oauth2(google_oauth_identity(domain))

      conn = Authentication.put_current_user(conn, user)

      organization =
        AccountsFixtures.organization_fixture(
          name: "tuist-org",
          creator: user,
          sso_provider: :google,
          sso_organization_id: domain
        )

      {:ok, _organization} = Accounts.update_organization(organization, %{sso_enforced: true})

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> put(~p"/api/organizations/tuist-org",
          sso_provider: "google",
          sso_organization_id: domain
        )

      response = json_response(conn, :ok)
      assert response["sso_enforced"] == true
    end

    test "uses the incoming provider default when changing providers", %{conn: conn} do
      domain = unique_sso_domain()
      okta_domain = "#{System.unique_integer([:positive])}.okta.com"
      user = Accounts.find_or_create_user_from_oauth2(google_oauth_identity(domain))

      AccountsFixtures.oauth2_identity_fixture(user: user, provider: :okta, provider_organization_id: okta_domain)

      conn = Authentication.put_current_user(conn, user)

      AccountsFixtures.organization_fixture(
        name: "tuist-org",
        creator: user,
        sso_provider: :google,
        sso_organization_id: domain,
        sso_automatic_enrollment: true,
        oauth2_client_id: UUIDv7.generate(),
        oauth2_client_secret: UUIDv7.generate(),
        oauth2_authorize_url: "https://#{okta_domain}/oauth2/v1/authorize",
        oauth2_token_url: "https://#{okta_domain}/oauth2/v1/token",
        oauth2_user_info_url: "https://#{okta_domain}/oauth2/v1/userinfo"
      )

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> put(~p"/api/organizations/tuist-org",
          sso_provider: "okta",
          sso_organization_id: okta_domain
        )

      response = json_response(conn, :ok)
      assert response["sso_provider"] == "okta"
      assert response["sso_automatic_enrollment"] == false
    end

    test "uses the provider default when automatic enrollment is null", %{conn: conn} do
      domain = unique_sso_domain()
      user = Accounts.find_or_create_user_from_oauth2(google_oauth_identity(domain))

      conn = Authentication.put_current_user(conn, user)

      AccountsFixtures.organization_fixture(name: "tuist-org", creator: user)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> put(~p"/api/organizations/tuist-org",
          sso_provider: "google",
          sso_organization_id: domain,
          sso_automatic_enrollment: nil
        )

      response = json_response(conn, :ok)
      assert response["sso_automatic_enrollment"] == true
    end

    test "updates SSO to nil",
         %{conn: conn, user: user} do
      # Given
      conn = Authentication.put_current_user(conn, user)
      domain = unique_sso_domain()

      AccountsFixtures.organization_fixture(
        name: "tuist-org",
        creator: user,
        sso_provider: :google,
        sso_organization_id: domain,
        sso_login_domain: domain,
        sso_login_domain_verification_token: "verification-token",
        sso_login_domain_verified_at: ~U[2026-07-24 12:00:00Z],
        sso_automatic_enrollment: true
      )

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> put(~p"/api/organizations/tuist-org",
          sso_provider: "none"
        )

      # Then
      response = json_response(conn, :ok)
      assert response["name"] == "tuist-org"
      assert response["sso_provider"] == nil
      assert response["sso_organization_id"] == nil
      assert response["sso_enforced"] == false
      assert response["sso_automatic_enrollment"] == false

      organization = Accounts.get_organization_by_handle("tuist-org")
      assert organization.sso_login_domain == nil
      assert organization.sso_login_domain_verified_at == nil
      assert organization.sso_automatic_enrollment == false
    end

    test "returns :forbidden when user is not an admin of an organization", %{
      conn: conn,
      user: user
    } do
      conn = Authentication.put_current_user(conn, user)
      domain = unique_sso_domain()

      organization = AccountsFixtures.organization_fixture(name: "tuist-org")
      Accounts.add_user_to_organization(user, organization)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> put(~p"/api/organizations/tuist-org",
          sso_provider: "google",
          sso_organization_id: domain
        )

      # Then
      response = json_response(conn, :forbidden)

      assert response["message"] ==
               "The authenticated subject is not authorized to perform this action."
    end

    test "returns :bad_request when organization with a given google hosted domain already exists",
         %{
           conn: conn
         } do
      domain = unique_sso_domain()
      user = Accounts.find_or_create_user_from_oauth2(google_oauth_identity(domain))

      conn = Authentication.put_current_user(conn, user)

      AccountsFixtures.organization_fixture(
        creator: user,
        sso_provider: :google,
        sso_organization_id: domain
      )

      AccountsFixtures.organization_fixture(name: "tuist-org", creator: user)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> put(~p"/api/organizations/tuist-org",
          sso_provider: "google",
          sso_organization_id: domain
        )

      # Then
      response = json_response(conn, :bad_request)

      assert response["message"] ==
               "SSO provider and SSO organization ID must be unique. Make sure no other organization has the same SSO provider and SSO organization ID."
    end

    test "returns :bad_request when user's google hosted domain is not equal to the new value", %{
      conn: conn
    } do
      domain = unique_sso_domain()
      other_domain = unique_sso_domain("tools")
      user = Accounts.find_or_create_user_from_oauth2(google_oauth_identity(domain))

      conn = Authentication.put_current_user(conn, user)

      AccountsFixtures.organization_fixture(name: "tuist-org", creator: user)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> put(~p"/api/organizations/tuist-org",
          sso_provider: "google",
          sso_organization_id: other_domain
        )

      # Then
      response = json_response(conn, :bad_request)

      assert response["message"] ==
               "Your SSO organization must be the same as the one you are trying to update your organization to."
    end

    test "returns :not_found when organization does not exist", %{conn: conn, user: user} do
      conn = Authentication.put_current_user(conn, user)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> put(~p"/api/organizations/non-existent-tuist-org",
          sso_provider: "google",
          sso_organization_id: "tuist.io"
        )

      response = json_response(conn, :not_found)
      assert response["message"] == "Organization non-existent-tuist-org was not found."
    end
  end

  describe "DELETE /api/organizations/:organization_name/members/:user_name" do
    test "refuses to remove the organization's last admin", %{conn: conn, user: user} do
      # Given
      conn = Authentication.put_current_user(conn, user)
      organization = AccountsFixtures.organization_fixture(name: "tuist-org", creator: user)

      # When
      conn = delete(conn, ~p"/api/organizations/tuist-org/members/#{user.account.name}")

      # Then
      assert json_response(conn, :bad_request)["message"] =~ "at least one admin"
      assert Accounts.organization_admin?(user, organization)
    end

    test "removes a member from an organization", %{conn: conn, user: user} do
      # Given
      conn = Authentication.put_current_user(conn, user)

      organization = AccountsFixtures.organization_fixture(name: "tuist-org", creator: user)
      member = AccountsFixtures.user_fixture(email: "tuist-member@tuist.io")
      Accounts.add_user_to_organization(member, organization)

      # When
      conn = delete(conn, ~p"/api/organizations/tuist-org/members/tuist-member")

      # Then
      response = json_response(conn, :no_content)
      assert response == %{}
    end

    test "removes a member with an account token with members write scope", %{conn: conn, user: user} do
      # Given
      organization = AccountsFixtures.organization_fixture(name: "tuist-org", creator: user)
      member = AccountsFixtures.user_fixture(email: "tuist-member@tuist.io")
      Accounts.add_user_to_organization(member, organization)
      token = account_token_value(organization.account, user.account, ["account:members:write"])

      # When
      conn =
        conn
        |> put_req_header("authorization", "Bearer #{token}")
        |> delete(~p"/api/organizations/tuist-org/members/tuist-member")

      # Then
      response = json_response(conn, :no_content)
      assert response == %{}
    end

    test "removes a member with a google hosted domain and keeps their account", %{conn: conn, user: user} do
      # Given
      conn = Authentication.put_current_user(conn, user)
      domain = unique_sso_domain()

      organization =
        AccountsFixtures.organization_fixture(
          name: "tuist-org",
          creator: user,
          sso_provider: :google,
          sso_organization_id: domain,
          sso_automatic_enrollment: true
        )

      member = Accounts.find_or_create_user_from_oauth2(google_oauth_identity(domain, "tuist-member"))
      member_account = Accounts.get_account_from_user(member)

      # When
      conn = delete(conn, ~p"/api/organizations/tuist-org/members/#{member_account.name}")

      # Then
      response = json_response(conn, :no_content)
      assert response == %{}
      assert Accounts.get_user_by_id(member.id)
      refute Accounts.belongs_to_organization?(member, organization)
    end

    test "keeps the accounts a Google SSO claim enrolled when removing them" do
      # Given: accounts in the Workspace domain that existed before anyone claimed it
      domain = unique_sso_domain()
      org_admin = Accounts.find_or_create_user_from_oauth2(google_oauth_identity(domain, "org-admin"))
      victim_organization = AccountsFixtures.organization_fixture(creator: org_admin)
      project_owner = Accounts.find_or_create_user_from_oauth2(google_oauth_identity(domain, "project-owner"))
      ProjectsFixtures.project_fixture(account_id: Accounts.get_account_from_user(project_owner).id)
      new_user = Accounts.find_or_create_user_from_oauth2(google_oauth_identity(domain, "new-user"))

      # And: another identity in the domain claims it for a new organization
      claimant = Accounts.find_or_create_user_from_oauth2(google_oauth_identity(domain, "claimant"))
      AccountsFixtures.organization_fixture(name: "claimed-org", creator: claimant)

      build_conn()
      |> Authentication.put_current_user(claimant)
      |> put_req_header("content-type", "application/json")
      |> put(~p"/api/organizations/claimed-org", sso_provider: "google", sso_organization_id: domain)
      |> json_response(:ok)

      claimed_organization = Accounts.get_organization_by_handle("claimed-org")

      for victim <- [org_admin, project_owner, new_user] do
        assert Accounts.belongs_to_organization?(victim, claimed_organization)
        handle = Accounts.get_account_from_user(victim).name

        # When
        build_conn()
        |> Authentication.put_current_user(claimant)
        |> delete(~p"/api/organizations/claimed-org/members/#{handle}")
        |> json_response(:no_content)

        # Then
        assert Accounts.get_user_by_id(victim.id)
        refute Accounts.belongs_to_organization?(victim, claimed_organization)
      end

      assert Accounts.organization_admin?(org_admin, victim_organization)
    end

    test "returns :forbidden when user is not an admin of an organization", %{
      conn: conn,
      user: user
    } do
      conn = Authentication.put_current_user(conn, user)

      organization = AccountsFixtures.organization_fixture(name: "tuist-org")
      Accounts.add_user_to_organization(user, organization)
      member = AccountsFixtures.user_fixture(email: "tuist-member@tuist.io")
      Accounts.add_user_to_organization(member, organization)

      # When
      conn = delete(conn, ~p"/api/organizations/tuist-org/members/tuist-member")

      # Then
      response = json_response(conn, :forbidden)

      assert response["message"] ==
               "The authenticated subject is not authorized to perform this action"
    end

    test "returns :not_found when organization does not exist", %{conn: conn, user: user} do
      conn = Authentication.put_current_user(conn, user)

      conn = delete(conn, ~p"/api/organizations/non-existent-tuist-org/members/tuist-member")

      response = json_response(conn, :not_found)
      assert response["message"] == "Organization non-existent-tuist-org not found."
    end

    test "returns :bad_request when a user does not belong to the organization", %{
      conn: conn,
      user: user
    } do
      conn = Authentication.put_current_user(conn, user)

      AccountsFixtures.organization_fixture(name: "tuist-org", creator: user)
      AccountsFixtures.user_fixture(email: "tuist-member@tuist.io")

      # When
      conn = delete(conn, ~p"/api/organizations/tuist-org/members/tuist-member")

      # Then
      response = json_response(conn, :bad_request)

      assert response["message"] ==
               "User tuist-member is not a member of the organization tuist-org"
    end
  end

  describe "a member allowed to manage members" do
    setup %{conn: conn, user: user} do
      creator = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(creator: creator)
      admin = AccountsFixtures.user_fixture()
      member = AccountsFixtures.user_fixture()
      Accounts.add_user_to_organization(admin, organization, role: :admin)
      Accounts.add_user_to_organization(member, organization, role: :user)
      Accounts.add_user_to_organization(user, organization, role: :user)
      role = organization |> Accounts.organization_roles() |> Enum.find(&(&1.preset == :user))
      {:ok, _} = Accounts.update_organization_role(role, %{permissions: ["account:members:write" | role.permissions]})

      %{
        conn: put_req_header(conn, "content-type", "application/json"),
        creator: creator,
        organization: organization,
        admin: admin,
        member: member,
        path: &~p"/api/organizations/#{organization.account.name}/members/#{&1.account.name}"
      }
    end

    test "can't demote an admin", %{conn: conn, user: user, organization: organization, admin: admin, path: path} do
      conn = conn |> Authentication.put_current_user(user) |> put(path.(admin), role: "viewer")

      assert Accounts.get_user_role_in_organization(admin, organization).name == "admin"
      assert json_response(conn, :forbidden)
    end

    test "can't remove an admin", %{conn: conn, user: user, organization: organization, admin: admin, path: path} do
      conn = conn |> Authentication.put_current_user(user) |> delete(path.(admin))

      assert Accounts.get_user_role_in_organization(admin, organization).name == "admin"
      assert json_response(conn, :forbidden)
    end

    test "can remove other members", %{conn: conn, user: user, organization: organization, member: member, path: path} do
      conn = conn |> Authentication.put_current_user(user) |> delete(path.(member))

      assert json_response(conn, :no_content)
      refute Accounts.get_user_role_in_organization(member, organization)
    end

    test "is managed by admins, who can also demote and remove each other", context do
      %{conn: conn, creator: creator, organization: organization, admin: admin, path: path} = context
      conn = Authentication.put_current_user(conn, creator)

      assert %{"role" => "user"} = conn |> put(path.(admin), role: "user") |> json_response(:ok)
      {:ok, _} = Accounts.update_user_role_in_organization(admin, organization, :admin)
      assert conn |> delete(path.(admin)) |> json_response(:no_content)
      refute Accounts.get_user_role_in_organization(admin, organization)
    end
  end

  describe "PUT /api/organizations/{organization_name}/members/{user_name}" do
    test "refuses to demote the organization's last admin", %{conn: conn, user: user} do
      # Given
      conn = Authentication.put_current_user(conn, user)
      organization = AccountsFixtures.organization_fixture(name: "tuist-org", creator: user)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> put(~p"/api/organizations/tuist-org/members/#{user.account.name}", role: "user")

      # Then
      assert json_response(conn, :bad_request) == %{
               "message" => "The organization needs at least one admin. Make another member an admin first."
             }

      assert Accounts.organization_admin?(user, organization)
    end

    test "updates a member to an admin role", %{conn: conn, user: user} do
      # Given
      conn = Authentication.put_current_user(conn, user)

      organization = AccountsFixtures.organization_fixture(name: "tuist-org", creator: user)
      member = AccountsFixtures.user_fixture(email: "tuist-member@tuist.io")
      Accounts.add_user_to_organization(member, organization)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> put(~p"/api/organizations/tuist-org/members/tuist-member", role: "admin")

      # Then
      response = json_response(conn, :ok)
      assert response["name"] == "tuist-member"
      assert response["role"] == "admin"
      assert Accounts.organization_admin?(member, organization)
    end

    test "a detached member remains visible and manageable only within their organization", %{conn: conn, user: user} do
      org = AccountsFixtures.organization_fixture(name: "tuist-org", creator: user)
      member = AccountsFixtures.user_fixture(preload: [:account])
      Tuist.Repo.update!(Ecto.Changeset.change(member.account, user_id: nil))
      reference = "user:#{member.id}"
      conn = conn |> Authentication.put_current_user(user) |> put_req_header("content-type", "application/json")
      path = ~p"/api/organizations/tuist-org/members/#{reference}"
      assert json_response(put(conn, path, role: "viewer"), 404)
      Accounts.add_user_to_organization(member, org)
      assert Accounts.organization_shared?(org, user)
      assert {_, 2} = Accounts.list_organization_members_with_role(org)
      assert %{"name" => ^reference} = json_response(put(conn, path, role: "viewer"), 200)
      assert Accounts.organization_viewer?(member, org)
    end

    test "updates a member to a viewer role", %{conn: conn, user: user} do
      # Given
      conn = Authentication.put_current_user(conn, user)

      organization = AccountsFixtures.organization_fixture(name: "tuist-org", creator: user)
      member = AccountsFixtures.user_fixture(email: "tuist-member@tuist.io")
      Accounts.add_user_to_organization(member, organization)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> put(~p"/api/organizations/tuist-org/members/tuist-member", role: "viewer")

      # Then
      response = json_response(conn, :ok)
      assert response["role"] == "viewer"
      assert Accounts.organization_viewer?(member, organization)
      refute Accounts.organization_user?(member, organization)
      refute Accounts.organization_admin?(member, organization)
    end

    test "updates a member with an account token with members write scope", %{conn: conn, user: user} do
      # Given
      organization = AccountsFixtures.organization_fixture(name: "tuist-org", creator: user)
      member = AccountsFixtures.user_fixture(email: "tuist-member@tuist.io")
      Accounts.add_user_to_organization(member, organization)
      token = account_token_value(organization.account, user.account, ["account:members:write"])

      # When
      conn =
        conn
        |> put_req_header("authorization", "Bearer #{token}")
        |> put_req_header("content-type", "application/json")
        |> put(~p"/api/organizations/tuist-org/members/tuist-member", role: "admin")

      # Then
      response = json_response(conn, :ok)
      assert response["name"] == "tuist-member"
      assert response["role"] == "admin"
      assert Accounts.organization_admin?(member, organization)
    end

    test "updates a member that's a user through google hosted domain to an admin role", %{
      conn: conn,
      user: user
    } do
      # Given
      conn = Authentication.put_current_user(conn, user)
      domain = unique_sso_domain()

      organization =
        AccountsFixtures.organization_fixture(
          name: "tuist-org",
          creator: user,
          sso_provider: :google,
          sso_organization_id: domain
        )

      member = Accounts.find_or_create_user_from_oauth2(google_oauth_identity(domain, "tuist-member"))
      member_account = Accounts.get_account_from_user(member)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> put(~p"/api/organizations/tuist-org/members/#{member_account.name}", role: "admin")

      # Then
      response = json_response(conn, :ok)
      assert response["name"] == member_account.name
      assert response["role"] == "admin"
      assert Accounts.organization_admin?(Accounts.get_user!(member.id), organization) == true
    end

    test "returns :forbidden when user is not an admin of an organization", %{
      conn: conn,
      user: user
    } do
      conn = Authentication.put_current_user(conn, user)

      organization = AccountsFixtures.organization_fixture(name: "tuist-org")
      Accounts.add_user_to_organization(user, organization)
      member = AccountsFixtures.user_fixture(email: "tuist-member@tuist.io")
      Accounts.add_user_to_organization(member, organization)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> put(~p"/api/organizations/tuist-org/members/tuist-member", role: "admin")

      # Then
      response = json_response(conn, :forbidden)

      assert response["message"] ==
               "The authenticated subject is not authorized to perform this action"
    end

    test "lets a member allowed to manage members change roles, but not make anyone an admin", %{conn: conn, user: user} do
      organization = AccountsFixtures.organization_fixture()
      Accounts.add_user_to_organization(user, organization, role: :user)
      role = organization |> Accounts.organization_roles() |> Enum.find(&(&1.preset == :user))
      {:ok, _} = Accounts.update_organization_role(role, %{permissions: ["account:members:write" | role.permissions]})
      path = ~p"/api/organizations/#{organization.account.name}/members/#{user.account.name}"
      conn = conn |> Authentication.put_current_user(user) |> put_req_header("content-type", "application/json")

      assert conn |> put(path, role: "admin") |> json_response(:forbidden)
      assert Accounts.get_user_role_in_organization(user, organization).name == "user"
      assert %{"role" => "viewer"} = conn |> put(path, role: "viewer") |> json_response(:ok)
    end

    test "returns :not_found when organization does not exist", %{conn: conn, user: user} do
      conn = Authentication.put_current_user(conn, user)

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> put(~p"/api/organizations/non-existent-tuist-org/members/tuist-member", role: "admin")

      response = json_response(conn, :not_found)
      assert response["message"] == "Organization non-existent-tuist-org not found."
    end

    test "returns :bad_request when a user does not belong to the organization", %{
      conn: conn,
      user: user
    } do
      conn = Authentication.put_current_user(conn, user)

      AccountsFixtures.organization_fixture(name: "tuist-org", creator: user)
      AccountsFixtures.user_fixture(email: "tuist-member@tuist.io")

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> put(~p"/api/organizations/tuist-org/members/tuist-member", role: "admin")

      # Then
      response = json_response(conn, :bad_request)

      assert response["message"] ==
               "User tuist-member is not a member of the organization tuist-org"
    end
  end

  defp unique_sso_domain(prefix \\ "tuist") do
    "#{prefix}-#{TuistTestSupport.Utilities.unique_integer(6)}.io"
  end

  defp account_token_value(account, created_by_account, scopes) do
    {:ok, {_, token}} =
      Accounts.create_account_token(%{
        account: account,
        created_by_account: created_by_account,
        scopes: scopes,
        name: "token-#{TuistTestSupport.Utilities.unique_integer()}"
      })

    token
  end

  defp google_oauth_identity(domain, local \\ "tuist") do
    %{
      provider: :google,
      uid: System.unique_integer([:positive]),
      info: %{
        email: "#{local}-#{TuistTestSupport.Utilities.unique_integer(6)}@#{domain}"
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

  defp stub_period_usage(account_id, period) do
    stub(Billing, :recent_billing_periods, fn %{id: ^account_id}, 1 -> [period] end)

    stub(UsagePricing, :period_breakdown, fn %{id: ^account_id}, ^period ->
      %{
        cache: %{
          egress: %{
            quantity: 130_000_000_000,
            runner_quantity: 20_000_000_000,
            metered: 120_300_000_000,
            included: 100_000_000_000,
            billable: 20_300_000_000,
            charge: Money.new(710, :USD)
          },
          requests: %{
            quantity: 412_000,
            runner_quantity: 0,
            metered: 412_000,
            included: 1_000_000,
            billable: 0,
            charge: Money.new(0, :USD)
          },
          charge: Money.new(710, :USD)
        },
        tests: %{passed: 6_200_000, included: 5_000_000, billable: 1_200_000, charge: Money.new(240, :USD)}
      }
    end)

    stub(Allowance, :period_breakdown, fn %{id: ^account_id}, ^period ->
      %{minutes: 250, free_minutes: %{macos: 100, linux: 2_500}, billed: Money.new(1_200, :USD)}
    end)
  end
end
