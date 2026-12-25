defmodule Tuist.Accounts.UserIdentityTest do
  @moduledoc """
  A person's sign-in, username and history belong to their user, so they
  survive when the organization they got at sign-up stops being linked to them
  (`accounts.user_id` is cleared) or is deleted.
  """
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  import Ecto.Query

  alias Boruta.Ecto.Token
  alias Tuist.Accounts
  alias Tuist.Accounts.Account
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Accounts.User
  alias Tuist.Authentication
  alias Tuist.Environment
  alias Tuist.OAuth.Clients
  alias Tuist.OAuth.TokenGenerator
  alias Tuist.Projects
  alias Tuist.Repo
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  setup do
    client = %{id: "test-client-id", access_token_ttl: 3600, refresh_token_ttl: 86_400}
    stub(Clients, :get_client, fn _ -> client end)
    stub(Environment, :oauth_client_id, fn -> "test-client-id" end)

    user = AccountsFixtures.user_fixture()
    {:ok, user: user, account: user.account}
  end

  describe "the database copies a person's identity from their account" do
    test "at sign-up", %{user: user, account: account} do
      assert %User{username: username, identity_id: identity_id} = Repo.get!(User, user.id)
      assert username == account.name
      assert identity_id == account.id
    end

    test "when the account is renamed, including only its casing", %{user: user, account: account} do
      Repo.update_all(from(a in Account, where: a.id == ^account.id), set: [name: String.upcase(account.name)])

      assert Repo.get!(User, user.id).username == String.upcase(account.name)
    end

    test "but not from an account that is no longer theirs", %{user: user, account: account} do
      unlink(account)
      Repo.update_all(from(a in Account, where: a.id == ^account.id), set: [name: "renamed-#{account.id}"])

      assert Repo.get!(User, user.id).username == account.name
    end
  end

  describe "a person whose account was unlinked" do
    setup %{account: account} do
      unlink(account)
      :ok
    end

    test "signs in to the CLI and the apps", %{user: user, account: account} do
      token = oauth_token(user)

      assert {:ok, claims} = Tuist.Guardian.decode_and_verify(token)
      assert claims["preferred_username"] == account.name
      assert claims["sub"] == to_string(account.id)

      assert %AuthenticatedAccount{issued_by: %User{id: user_id}} = Authentication.authenticated_subject(token)
      assert user_id == user.id
    end

    test "sees the projects of their organizations", %{user: user, account: account} do
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      assert user |> reload() |> Projects.list_accessible_projects() |> Enum.map(& &1.id) == [project.id]
    end

    test "can be deleted without deleting the organization", %{user: user, account: account} do
      assert {:ok, _} = user |> reload() |> Accounts.delete_user()

      assert is_nil(Repo.get(User, user.id))
      assert Repo.get(Account, account.id)
    end

    test "is refused once deactivated", %{user: user} do
      token = oauth_token(user)
      user |> reload() |> User.active_changeset(false) |> Repo.update!()

      assert is_nil(Authentication.authenticated_subject(token))
    end
  end

  test "a new person gets another handle when theirs is somebody's username", %{user: user, account: account} do
    unlink(account)
    {:ok, organization} = Accounts.get_organization_by_id(account.organization_id)
    Accounts.delete_organization!(organization)

    assert {:ok, newcomer} = Accounts.create_user("#{account.name}@another.example")
    assert newcomer.username != account.name
    assert Repo.get!(User, user.id).username == account.name

    assert {:error, :account_handle_taken} =
             Accounts.create_user("someone-#{user.id}@another.example", handle: account.name)
  end

  test "sessions from before the organization was deleted keep working", %{user: user, account: account} do
    token = oauth_token(user)
    unlink(account)
    {:ok, organization} = Accounts.get_organization_by_id(account.organization_id)
    Accounts.delete_organization!(organization)

    assert is_nil(Repo.get(Account, account.id))
    assert %AuthenticatedAccount{issued_by: %User{id: user_id}} = Authentication.authenticated_subject(token)
    assert user_id == user.id
    assert {:ok, claims} = user |> oauth_token() |> Tuist.Guardian.decode_and_verify()
    assert claims["preferred_username"] == account.name
  end

  defp unlink(%Account{id: id}), do: Repo.update_all(from(a in Account, where: a.id == ^id), set: [user_id: nil])

  defp reload(%User{id: id}), do: User |> Repo.get!(id) |> Repo.preload(:account)

  defp oauth_token(user) do
    TokenGenerator.generate(:access_token, %Token{sub: to_string(user.id), client_id: "test-client-id"})
  end
end
