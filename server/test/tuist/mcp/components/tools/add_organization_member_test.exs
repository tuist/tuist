defmodule Tuist.MCP.Components.Tools.AddOrganizationMemberTest do
  use TuistTestSupport.Cases.ConnCase, async: true

  alias Tuist.Accounts
  alias Tuist.MCP.Components.Tools.AddOrganizationMember
  alias TuistTestSupport.Fixtures.AccountsFixtures

  describe "add_organization_member" do
    test "adds a user who signed in through the organization's single sign-on" do
      creator = AccountsFixtures.user_fixture()
      member = AccountsFixtures.user_fixture()
      sso_domain = "sso-#{TuistTestSupport.Utilities.unique_integer()}.example.com"

      organization =
        AccountsFixtures.organization_fixture(
          creator: creator,
          sso_provider: :google,
          sso_organization_id: sso_domain
        )

      AccountsFixtures.oauth2_identity_fixture(user: member, provider: :google, provider_organization_id: sso_domain)

      conn = %Plug.Conn{assigns: %{current_user: creator}}

      result =
        AddOrganizationMember.call(conn, %{
          "organization_handle" => organization.account.name,
          "email" => member.email,
          "role" => "admin"
        })

      assert %{"content" => [%{"type" => "text", "text" => text}]} = result

      assert %{
               "email" => email,
               "organization_handle" => organization_handle,
               "role" => "admin"
             } = JSON.decode!(text)

      assert email == member.email
      assert organization_handle == organization.account.name
      assert Accounts.get_user_role_in_organization(member, organization).name == "admin"
    end

    test "refuses to make someone an admin for a member who is only allowed to manage members" do
      organization = AccountsFixtures.organization_fixture()
      member = AccountsFixtures.user_fixture()
      Accounts.add_user_to_organization(member, organization, role: :user)
      role = organization |> Accounts.organization_roles() |> Enum.find(&(&1.preset == :user))
      {:ok, _} = Accounts.update_organization_role(role, %{permissions: ["account:members:write" | role.permissions]})

      result =
        AddOrganizationMember.call(%Plug.Conn{assigns: %{current_user: member}}, %{
          "organization_handle" => organization.account.name,
          "email" => member.email,
          "role" => "admin"
        })

      assert %{"isError" => true, "content" => [%{"text" => "Only an admin" <> _}]} = result
      assert Accounts.get_user_role_in_organization(member, organization).name == "user"
    end

    test "refuses to demote an admin for a member who is only allowed to manage members" do
      organization = AccountsFixtures.organization_fixture()
      [admin, member] = for _ <- 1..2, do: AccountsFixtures.user_fixture()
      Accounts.add_user_to_organization(admin, organization, role: :admin)
      Accounts.add_user_to_organization(member, organization, role: :user)
      role = organization |> Accounts.organization_roles() |> Enum.find(&(&1.preset == :user))
      {:ok, _} = Accounts.update_organization_role(role, %{permissions: ["account:members:write" | role.permissions]})

      result =
        AddOrganizationMember.call(%Plug.Conn{assigns: %{current_user: member}}, %{
          "organization_handle" => organization.account.name,
          "email" => admin.email,
          "role" => "viewer"
        })

      assert Accounts.get_user_role_in_organization(admin, organization).name == "admin"
      assert %{"isError" => true, "content" => [%{"text" => "Only an admin" <> _}]} = result
    end

    test "does not add a user outside the organization's single sign-on without their consent" do
      creator = AccountsFixtures.user_fixture()
      outsider = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(creator: creator)

      conn = %Plug.Conn{assigns: %{current_user: creator}}

      registered =
        AddOrganizationMember.call(conn, %{
          "organization_handle" => organization.account.name,
          "email" => outsider.email,
          "role" => "admin"
        })

      unknown_email = AccountsFixtures.unique_user_email()

      unknown =
        AddOrganizationMember.call(conn, %{
          "organization_handle" => organization.account.name,
          "email" => unknown_email,
          "role" => "admin"
        })

      assert Accounts.get_user_role_in_organization(outsider, organization) == nil
      assert %{"isError" => true, "content" => [%{"text" => registered_text}]} = registered
      assert %{"isError" => true, "content" => [%{"text" => unknown_text}]} = unknown
      # A registered address and an unknown one get the same answer, so the
      # tool reveals neither the user's id and handle nor which emails have
      # Tuist accounts.
      assert String.replace(registered_text, outsider.email, "EMAIL") ==
               String.replace(unknown_text, unknown_email, "EMAIL")
    end

    test "refuses to demote the organization's last admin" do
      creator = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(creator: creator)
      conn = %Plug.Conn{assigns: %{current_user: creator}}

      result =
        AddOrganizationMember.call(conn, %{
          "organization_handle" => organization.account.name,
          "email" => creator.email,
          "role" => "viewer"
        })

      assert %{"isError" => true, "content" => [%{"text" => text}]} = result
      assert text =~ "needs at least one admin"
      assert Accounts.get_user_role_in_organization(creator, organization).name == "admin"
    end

    test "updates the role of an existing organization member" do
      creator = AccountsFixtures.user_fixture()
      member = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(creator: creator)
      :ok = Accounts.add_user_to_organization(member, organization, role: :user)

      conn = %Plug.Conn{assigns: %{current_user: creator}}

      result =
        AddOrganizationMember.call(conn, %{
          "organization_handle" => organization.account.name,
          "email" => member.email,
          "role" => "admin"
        })

      assert %{"content" => [%{"type" => "text", "text" => text}]} = result
      assert %{"role" => "admin"} = JSON.decode!(text)
      assert Accounts.get_user_role_in_organization(member, organization).name == "admin"
    end

    test "rejects regular organization members" do
      creator = AccountsFixtures.user_fixture()
      member = AccountsFixtures.user_fixture()
      added_member = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(creator: creator)
      :ok = Accounts.add_user_to_organization(member, organization, role: :user)

      conn = %Plug.Conn{assigns: %{current_user: member}}

      result =
        AddOrganizationMember.call(conn, %{
          "organization_handle" => organization.account.name,
          "email" => added_member.email
        })

      assert %{
               "content" => [
                 %{
                   "text" => "The authenticated subject is not authorized to perform this action.",
                   "type" => "text"
                 }
               ],
               "isError" => true
             } = result
    end

    test "rejects users outside the organization" do
      creator = AccountsFixtures.user_fixture()
      outsider = AccountsFixtures.user_fixture()
      member = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(creator: creator)

      conn = %Plug.Conn{assigns: %{current_user: outsider}}

      result =
        AddOrganizationMember.call(conn, %{
          "organization_handle" => organization.account.name,
          "email" => member.email
        })

      assert %{
               "content" => [
                 %{
                   "text" => "The authenticated subject is not authorized to perform this action.",
                   "type" => "text"
                 }
               ],
               "isError" => true
             } = result
    end

    test "does not reveal missing organizations" do
      user = AccountsFixtures.user_fixture()
      member = AccountsFixtures.user_fixture()

      conn = %Plug.Conn{assigns: %{current_user: user}}

      result =
        AddOrganizationMember.call(conn, %{
          "organization_handle" => "missing-organization-#{TuistTestSupport.Utilities.unique_integer()}",
          "email" => member.email
        })

      assert %{
               "content" => [
                 %{
                   "text" => "The authenticated subject is not authorized to perform this action.",
                   "type" => "text"
                 }
               ],
               "isError" => true
             } = result
    end
  end
end
