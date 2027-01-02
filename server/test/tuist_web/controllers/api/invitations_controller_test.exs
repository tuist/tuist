defmodule TuistWeb.API.InvitationsControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  alias Tuist.Accounts
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistWeb.Authentication

  setup do
    user = AccountsFixtures.user_fixture(email: "tuist@tuist.dev")
    %{user: user}
  end

  test "admin and existing token can still invite after detachment", %{conn: conn, user: user} do
    stub(Tuist.Environment, :mail_configured?, fn -> true end)
    stub(Tuist.Environment, :mailing_from_address, fn -> "noreply@tuist.dev" end)
    org = AccountsFixtures.organization_fixture(preload: [:account])
    Accounts.add_user_to_organization(user, org, role: :admin)

    {:ok, {_, token}} =
      Accounts.create_account_token(%{
        account: org.account,
        created_by_user: user,
        scopes: ["account:members:write"],
        name: "invite"
      })

    user = AccountsFixtures.unlink_user(user)
    path = "/api/organizations/#{org.account.name}/invitations"
    conn = put_req_header(conn, "content-type", "application/json")

    for {request, email} <- [
          {Authentication.put_current_user(conn, user), "direct@example.com"},
          {put_req_header(conn, "authorization", "Bearer #{token}"), "token@example.com"}
        ] do
      response = request |> post(path, invitee_email: email) |> json_response(200)
      assert response["inviter"]["name"] == "user:#{user.id}"
      assert response["inviter"]["id"] == user.id
      assert_receive {:delivered_email, _}
    end

    {:ok, _} = Accounts.update_user_role_in_organization(user, org, :viewer, may_change_admins: true)

    assert conn
           |> put_req_header("authorization", "Bearer #{token}")
           |> post(path, invitee_email: "denied@example.com")
           |> json_response(403)

    refute Accounts.get_invitation_by_invitee_email_and_organization("denied@example.com", org)
  end

  test "cancellation cannot reset the invitation email cooldown", %{conn: conn, user: user} do
    stub(Tuist.Environment, :mail_configured?, fn -> true end)
    stub(Tuist.Environment, :mailing_from_address, fn -> "noreply@tuist.dev" end)
    organization = AccountsFixtures.organization_fixture(creator: user, preload: [:account])
    conn = conn |> Authentication.put_current_user(user) |> put_req_header("content-type", "application/json")
    path = "/api/organizations/#{organization.account.name}/invitations"
    params = %{invitee_email: "cancel-#{user.id}@example.com"}

    assert conn |> post(path, params) |> json_response(200)
    assert_receive {:delivered_email, _}
    assert conn |> delete(path, params) |> json_response(204)
    response = post(conn, path, params)
    assert json_response(response, 429)["message"] =~ "Too many invitations"
    assert ["300"] = get_resp_header(response, "retry-after")
    refute_receive {:delivered_email, _}
  end

  describe "DELETE /api/organizations/:organization_name/invitations/:invitation_id" do
    test "returns :forbidden when a member allowed to invite people invites an admin", %{conn: conn, user: user} do
      organization = AccountsFixtures.organization_fixture()
      Accounts.add_user_to_organization(user, organization, role: :user)
      role = organization |> Accounts.organization_roles() |> Enum.find(&(&1.preset == :user))
      {:ok, _} = Accounts.update_organization_role(role, %{permissions: ["account:invitations:write" | role.permissions]})
      path = ~p"/api/organizations/#{organization.account.name}/invitations"
      conn = conn |> Authentication.put_current_user(user) |> put_req_header("content-type", "application/json")

      assert conn |> post(path, invitee_email: "new@tuist.io", role: "admin") |> json_response(:forbidden)
      assert %{"role" => "user"} = conn |> post(path, invitee_email: "new@tuist.io") |> json_response(:ok)
    end

    test "deletes an invitation", %{conn: conn, user: user} do
      # Given
      conn = Authentication.put_current_user(conn, user)

      Accounts.get_account_from_user(user)

      organization = AccountsFixtures.organization_fixture(name: "tuist-org", creator: user)

      Accounts.invite_user_to_organization("new@tuist.io", %{
        inviter: user,
        to: organization,
        url: &url(~p"/auth/invitations/#{&1}")
      })

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> delete(~p"/api/organizations/tuist-org/invitations", invitee_email: "new@tuist.io")

      # Then
      response = json_response(conn, :no_content)
      assert response == %{}
    end

    test "deletes an invitation with an account token with members write scope", %{conn: conn, user: user} do
      # Given
      organization = AccountsFixtures.organization_fixture(name: "tuist-org", creator: user)

      Accounts.invite_user_to_organization("new@tuist.io", %{
        inviter: user,
        to: organization,
        url: &url(~p"/auth/invitations/#{&1}")
      })

      token = account_token_value(organization.account, user.account, ["account:members:write"])

      # When
      conn =
        conn
        |> put_req_header("authorization", "Bearer #{token}")
        |> put_req_header("content-type", "application/json")
        |> delete(~p"/api/organizations/tuist-org/invitations", invitee_email: "new@tuist.io")

      # Then
      response = json_response(conn, :no_content)
      assert response == %{}
    end

    test "returns :not_found when an organization that should be invited is not found", %{
      conn: conn,
      user: user
    } do
      # Given
      conn = Authentication.put_current_user(conn, user)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> delete(~p"/api/organizations/non-existent-tuist-org/invitations",
          invitee_email: "new@tuist.io"
        )

      # Then
      response = json_response(conn, :not_found)

      assert response["message"] ==
               "The invitation with the given invitee email and organization name was not found"
    end

    test "returns :not_found when an invitation with the given invitee email is not found", %{
      conn: conn,
      user: user
    } do
      # Given
      conn = Authentication.put_current_user(conn, user)

      AccountsFixtures.organization_fixture(name: "tuist-org", creator: user)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> delete(~p"/api/organizations/tuist-org/invitations",
          invitee_email: "new@tuist.io"
        )

      # Then
      response = json_response(conn, :not_found)

      assert response["message"] ==
               "The invitation with the given invitee email and organization name was not found"
    end

    test "returns :forbidden when a user is not authorized to cancel an invitation", %{
      conn: conn,
      user: user
    } do
      # Given
      conn = Authentication.put_current_user(conn, user)

      organization = AccountsFixtures.organization_fixture(name: "tuist-org")
      Accounts.add_user_to_organization(user, organization)

      Accounts.invite_user_to_organization("new@tuist.io", %{
        inviter: user,
        to: organization,
        url: &url(~p"/auth/invitations/#{&1}")
      })

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> delete(~p"/api/organizations/tuist-org/invitations",
          invitee_email: "new@tuist.io"
        )

      # Then
      response = json_response(conn, :forbidden)

      assert response["message"] ==
               "The authenticated subject is not authorized to perform this action"
    end
  end

  describe "POST /api/organizations/:organization_name/invitations" do
    test "invites user to an organization", %{conn: conn, user: user} do
      # Given
      conn = Authentication.put_current_user(conn, user)

      user_account = Accounts.get_account_from_user(user)
      organization = AccountsFixtures.organization_fixture(name: "tuist-org", creator: user)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/organizations/tuist-org/invitations", invitee_email: "new@tuist.io")

      # Then
      response = json_response(conn, :ok)
      assert response["invitee_email"] == "new@tuist.io"

      assert response["inviter"] == %{
               "id" => user.id,
               "email" => user.email,
               "name" => user_account.name
             }

      assert response["organization_id"] == organization.id
    end

    test "defaults the invited role to user", %{conn: conn, user: user} do
      # Given
      conn = Authentication.put_current_user(conn, user)
      AccountsFixtures.organization_fixture(name: "tuist-org", creator: user)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/organizations/tuist-org/invitations", invitee_email: "new@tuist.io")

      # Then
      assert json_response(conn, :ok)["role"] == "user"
    end

    test "invites a user as a viewer", %{conn: conn, user: user} do
      # Given
      conn = Authentication.put_current_user(conn, user)
      organization = AccountsFixtures.organization_fixture(name: "tuist-org", creator: user)
      invitee = AccountsFixtures.user_fixture(email: "new@tuist.io")

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/organizations/tuist-org/invitations",
          invitee_email: "new@tuist.io",
          role: "viewer"
        )

      # Then
      response = json_response(conn, :ok)
      assert response["role"] == "viewer"

      {:ok, invitation} = Accounts.get_invitation_by_token(response["token"])

      Accounts.accept_invitation(%{
        invitation: invitation,
        invitee: invitee,
        organization: organization
      })

      assert Accounts.organization_viewer?(invitee, organization)
      refute Accounts.organization_user?(invitee, organization)
    end

    test "returns :bad_request when a viewer is invited again", %{conn: conn, user: user} do
      # Given
      conn = Authentication.put_current_user(conn, user)
      invitee = AccountsFixtures.user_fixture(email: "new@tuist.io")
      organization = AccountsFixtures.organization_fixture(name: "tuist-org", creator: user)
      Accounts.add_user_to_organization(invitee, organization, role: :viewer)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/organizations/tuist-org/invitations", invitee_email: "new@tuist.io")

      # Then
      assert json_response(conn, :bad_request)["message"] ==
               "The user is already a member of the organization."
    end

    test "invites user to an organization with an account token with members write scope", %{conn: conn, user: user} do
      # Given
      organization = AccountsFixtures.organization_fixture(name: "tuist-org", creator: user)
      token = account_token_value(organization.account, user.account, ["account:members:write"])

      # When
      conn =
        conn
        |> put_req_header("authorization", "Bearer #{token}")
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/organizations/tuist-org/invitations", invitee_email: "new@tuist.io")

      # Then
      response = json_response(conn, :ok)

      assert response["invitee_email"] == "new@tuist.io"

      assert response["inviter"] == %{
               "id" => user.id,
               "email" => user.email,
               "name" => user.account.name
             }

      assert response["organization_id"] == organization.id
    end

    test "an account token invites people only while its creator may", %{conn: conn, user: user} do
      organization = AccountsFixtures.organization_fixture()
      Accounts.add_user_to_organization(user, organization, role: :admin)
      token = account_token_value(organization.account, user.account, ["account:members:write"])
      path = ~p"/api/organizations/#{organization.account.name}/invitations"

      conn =
        conn |> put_req_header("authorization", "Bearer #{token}") |> put_req_header("content-type", "application/json")

      assert %{"role" => "admin"} =
               conn |> post(path, invitee_email: "first@tuist.io", role: "admin") |> json_response(:ok)

      {:ok, _} = Accounts.update_user_role_in_organization(user, organization, :user, may_change_admins: true)

      for role <- ["admin", "user", "viewer"] do
        assert conn |> post(path, invitee_email: "second@tuist.io", role: role) |> json_response(:forbidden)
      end

      role = organization |> Accounts.organization_roles() |> Enum.find(&(&1.preset == :user))
      {:ok, _} = Accounts.update_organization_role(role, %{permissions: ["account:invitations:write" | role.permissions]})

      assert conn |> post(path, invitee_email: "second@tuist.io", role: "admin") |> json_response(:forbidden)
      assert conn |> post(path, invitee_email: "second@tuist.io") |> json_response(:ok)
    end

    test "returns :forbidden when an account token only has members read scope", %{conn: conn, user: user} do
      # Given
      organization = AccountsFixtures.organization_fixture(name: "tuist-org", creator: user)
      token = account_token_value(organization.account, user.account, ["account:members:read"])

      # When
      conn =
        conn
        |> put_req_header("authorization", "Bearer #{token}")
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/organizations/tuist-org/invitations", invitee_email: "new@tuist.io")

      # Then
      response = json_response(conn, :forbidden)

      assert response["message"] ==
               "The authenticated subject is not authorized to perform this action"
    end

    test "returns an error if the invitee email is not a valid email address", %{
      conn: conn,
      user: user
    } do
      # Given
      conn = Authentication.put_current_user(conn, user)

      AccountsFixtures.organization_fixture(name: "tuist-org", creator: user)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/organizations/tuist-org/invitations", invitee_email: "invalid")

      # Then
      response = json_response(conn, :bad_request)

      assert response["message"] ==
               "The invitee email address is not a valid email address."
    end

    test "returns :bad_request when a user was already invited to an organization", %{
      conn: conn,
      user: user
    } do
      # Given
      conn = Authentication.put_current_user(conn, user)

      organization = AccountsFixtures.organization_fixture(name: "tuist-org", creator: user)

      Accounts.invite_user_to_organization("new@tuist.io", %{
        inviter: user,
        to: organization,
        url: &url(~p"/auth/invitations/#{&1}")
      })

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/organizations/tuist-org/invitations", invitee_email: "new@tuist.io")

      # Then
      response = json_response(conn, :bad_request)

      assert response["message"] ==
               "The user is already invited to the organization."
    end

    test "returns :bad_request when a user is already a member of an organization", %{
      conn: conn,
      user: user
    } do
      # Given
      conn = Authentication.put_current_user(conn, user)

      invitee = AccountsFixtures.user_fixture(email: "new@tuist.io")
      organization = AccountsFixtures.organization_fixture(name: "tuist-org", creator: user)

      Accounts.add_user_to_organization(invitee, organization)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/organizations/tuist-org/invitations", invitee_email: "new@tuist.io")

      # Then
      response = json_response(conn, :bad_request)

      assert response["message"] ==
               "The user is already a member of the organization."
    end

    test "returns :forbidden when a user is not authorized to invite new users", %{
      conn: conn,
      user: user
    } do
      # Given
      conn = Authentication.put_current_user(conn, user)

      organization = AccountsFixtures.organization_fixture(name: "tuist-org")
      Accounts.add_user_to_organization(user, organization)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/organizations/tuist-org/invitations", invitee_email: "new@tuist.io")

      # Then
      response = json_response(conn, :forbidden)

      assert response["message"] ==
               "The authenticated subject is not authorized to perform this action"
    end
  end

  test "returns :not_found when an organization that should be invited is not found", %{
    conn: conn,
    user: user
  } do
    # Given
    conn = Authentication.put_current_user(conn, user)

    # When
    conn =
      conn
      |> put_req_header("content-type", "application/json")
      |> post(~p"/api/organizations/non-existent-tuist-org/invitations",
        invitee_email: "new@tuist.io"
      )

    # Given
    response = json_response(conn, :not_found)
    assert response["message"] == "Organization non-existent-tuist-org was not found."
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
end
