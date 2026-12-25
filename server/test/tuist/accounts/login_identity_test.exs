defmodule Tuist.Accounts.LoginIdentityTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use TuistTestSupport.Cases.LiveCase, async: true
  use Mimic

  import Ecto.Query
  import Phoenix.LiveViewTest

  alias Boruta.Ecto.Token
  alias Boruta.Oauth.ResourceOwner
  alias Tuist.Accounts
  alias Tuist.Accounts.Account
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Accounts.User
  alias Tuist.Authentication
  alias Tuist.Cache
  alias Tuist.OAuth.Clients
  alias Tuist.OAuth.ResourceOwners
  alias Tuist.OAuth.TokenGenerator
  alias Tuist.Projects
  alias Tuist.Repo
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  setup do
    stub(Clients, :get_client, fn _ -> %{id: "test-client", access_token_ttl: 3600, refresh_token_ttl: 86_400} end)
    stub(Tuist.Environment, :oauth_client_id, fn -> "test-client" end)
    user = AccountsFixtures.user_fixture()
    {:ok, user: user, account: user.account}
  end

  describe "after the sign-up organization is unlinked and renamed" do
    setup %{user: user, account: account} do
      Repo.update_all(from(a in Account, where: a.id == ^account.id), set: [user_id: nil, name: "org-#{account.id}"])
      {:ok, user: Accounts.get_user_by_id(user.id), organization: Repo.reload!(account)}
    end

    test "CLI login keeps the user subject and username", %{conn: conn, user: user, account: account} do
      response =
        conn
        |> put_req_header("content-type", "application/json")
        |> post("/api/auth", %{email: user.email, password: AccountsFixtures.valid_user_password()})
        |> json_response(:ok)

      assert {:ok, claims} = Authentication.decode_and_verify(response["access_token"])
      assert claims["sub"] == to_string(user.id)
      assert claims["preferred_username"] == account.name
    end

    test "CLI refresh updates the username", %{user: user, account: account} do
      {:ok, token, _} = Tuist.Guardian.encode_and_sign(user, %{"preferred_username" => "old"}, token_type: :refresh)
      assert {:ok, _, {_, claims}} = Authentication.refresh(token, ttl: {1, :hour})
      assert claims["preferred_username"] == account.name
    end

    test "app tokens keep the identity subject and OpenID profile", %{user: user, account: account} do
      token = oauth_token(user)
      assert {:ok, claims} = Tuist.Guardian.decode_and_verify(token)
      assert claims["preferred_username"] == account.name
      assert claims["sub"] == to_string(account.id)
      assert %AuthenticatedAccount{issued_by: %User{id: id}} = Authentication.authenticated_subject(token)
      assert id == user.id

      assert ResourceOwners.claims(%ResourceOwner{sub: to_string(id)}, "openid profile") ==
               %{"name" => account.name, "preferred_username" => account.name}
    end

    test "the landing page renders the person separately from the organization", %{
      conn: conn,
      user: user,
      organization: organization
    } do
      path = TuistWeb.Authentication.signed_in_path(user)
      assert path == "/#{organization.name}/projects"
      assert {:ok, _view, html} = live(log_in_user(conn, user), path)
      assert html =~ user.username
    end

    test "projects and cache follow membership", %{user: user, organization: organization} do
      project = ProjectsFixtures.project_fixture(account_id: organization.id)
      assert Enum.map(Projects.list_accessible_projects(user), & &1.id) == [project.id]
      assert Cache.accessible_account_handles(user) == [organization.name]

      token = oauth_token(user)
      {:ok, org} = Accounts.get_organization_by_id(organization.organization_id)
      :ok = Accounts.remove_user_from_organization(user, org, enforce_last_admin: false)
      assert %AuthenticatedAccount{} = subject = Authentication.authenticated_subject(token)
      assert Projects.list_accessible_projects(subject) == []
      assert Cache.accessible_account_handles(subject) == []
      assert TuistWeb.Authentication.signed_in_path(user) == "/organizations/new"
    end

    test "the organization cannot supply a missing identity", %{conn: conn, user: user} do
      {:ok, refresh, _} = Tuist.Guardian.encode_and_sign(user, %{}, token_type: :refresh)
      Repo.update_all(from(u in User, where: u.id == ^user.id), set: [identity_id: nil, username: nil])
      assert {:error, :invalid_grant} = Authentication.refresh(refresh, ttl: {1, :hour})

      conn
      |> put_req_header("content-type", "application/json")
      |> post("/api/auth", %{email: user.email, password: AccountsFixtures.valid_user_password()})
      |> json_response(:unauthorized)

      refute oauth_token(user)
      assert ResourceOwners.claims(%ResourceOwner{sub: to_string(user.id)}, "openid profile") == %{}
    end

    test "deletion leaves the organization and invalidates personal grants", %{user: user, account: account} do
      {:ok, token, _} = Tuist.Guardian.encode_and_sign(account, %{"type" => "account", "user_id" => user.id})
      assert {:ok, _} = Accounts.delete_user(user)
      refute Repo.get(User, user.id)
      assert Repo.get(Account, account.id)
      refute Authentication.authenticated_subject(token)
    end

    test "deactivation stops the creator's token but not a colleague's", %{user: user, account: account} do
      colleague = AccountsFixtures.user_fixture()

      issue = fn creator ->
        {:ok, {_, token}} =
          Accounts.create_account_token(%{
            account: account,
            created_by_account: creator,
            name: "ci-#{creator.id}",
            scopes: ["ci"]
          })

        token
      end

      own = issue.(account)
      other = issue.(colleague.account)
      assert Authentication.authenticated_subject(own)
      user |> User.active_changeset(false) |> Repo.update!()
      assert Authentication.authenticated_subject(other)
      refute Authentication.authenticated_subject(own)
    end
  end

  test "a linked account fills missing identity fields during backfill", %{user: user, account: account} do
    for missing <- [[identity_id: nil], [username: nil], [identity_id: nil, username: nil]] do
      Repo.update_all(from(u in User, where: u.id == ^user.id),
        set: Keyword.merge([identity_id: account.id, username: account.name], missing)
      )

      assert {:ok, claims} = user |> oauth_token() |> Tuist.Guardian.decode_and_verify()
      assert claims["sub"] == to_string(account.id)
      assert claims["preferred_username"] == account.name
    end
  end

  defp oauth_token(user) do
    TokenGenerator.generate(:access_token, %Token{sub: to_string(user.id), client_id: "test-client"})
  end
end
