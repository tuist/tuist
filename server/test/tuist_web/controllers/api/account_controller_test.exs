defmodule TuistWeb.API.AccountControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  import TuistTestSupport.Fixtures.AccountsFixtures
  import TuistTestSupport.Fixtures.ProjectsFixtures

  alias Tuist.Accounts
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Repo

  describe "PATCH /api/accounts" do
    setup [:register_and_log_in_user]

    test "successfully updates handle when valid (explicit user handle)", %{
      conn: conn,
      user: user
    } do
      user = Repo.preload(user, :account)
      new_handle = "test#{System.unique_integer()}"

      response =
        conn
        |> assign(:current_user, user)
        |> put_req_header("content-type", "application/json")
        |> patch("/api/accounts/#{user.account.name}", %{handle: new_handle})
        |> json_response(:ok)

      assert response == %{"id" => user.account.id, "handle" => new_handle}

      assert (user |> Repo.reload() |> Repo.preload(:account) |> Map.get(:account)).name ==
               String.downcase(new_handle)
    end

    test "successfully updates handle when valid (explicit organization handle)", %{
      conn: conn,
      user: user
    } do
      organization = organization_fixture()
      Accounts.add_user_to_organization(user, organization, role: :admin)
      new_handle = "test#{System.unique_integer()}"

      response =
        conn
        |> assign(:current_user, user)
        |> put_req_header("content-type", "application/json")
        |> patch("/api/accounts/#{organization.account.name}", %{handle: new_handle})
        |> json_response(:ok)

      assert response == %{"id" => organization.account.id, "handle" => new_handle}

      assert (organization |> Repo.reload() |> Repo.preload(:account) |> Map.get(:account)).name ==
               String.downcase(new_handle)
    end

    test "checks authorization of the user (explicit user handle)", %{
      conn: conn,
      user: user
    } do
      other_user = Repo.preload(user_fixture(), :account)
      new_handle = "test#{System.unique_integer()}"

      conn
      |> assign(:current_user, user)
      |> put_req_header("content-type", "application/json")
      |> patch("/api/accounts/#{other_user.account.name}", %{handle: new_handle})
      |> json_response(:forbidden)
    end

    test "checks authorization of the user (explicit organization handle)", %{
      conn: conn,
      user: user
    } do
      organization = organization_fixture()
      new_handle = "test#{System.unique_integer()}"

      conn
      |> assign(:current_user, user)
      |> put_req_header("content-type", "application/json")
      |> patch("/api/accounts/#{organization.account.name}", %{handle: new_handle})
      |> json_response(:forbidden)
    end

    test "returns forbidden for account token subject", %{conn: conn, user: user} do
      user = Repo.preload(user, :account)
      new_handle = "test#{System.unique_integer()}"

      response =
        conn
        |> assign(:current_subject, %AuthenticatedAccount{account: user.account, scopes: ["project:admin:read"]})
        |> put_req_header("content-type", "application/json")
        |> patch("/api/accounts/#{user.account.name}", %{handle: new_handle})
        |> json_response(:forbidden)

      assert response["message"] == "You are not authorized to view this resource."
    end

    test "returns forbidden for project token subject", %{conn: conn, user: user} do
      user = Repo.preload(user, :account)
      project = project_fixture(account_id: user.account.id)
      new_handle = "test#{System.unique_integer()}"

      response =
        conn
        |> assign(:current_project, project)
        |> put_req_header("content-type", "application/json")
        |> patch("/api/accounts/#{user.account.name}", %{handle: new_handle})
        |> json_response(:forbidden)

      assert response["message"] == "You are not authorized to view this resource."
    end

    test "returns error when handle is invalid", %{conn: conn, user: user} do
      user = Repo.preload(user, :account)
      invalid_handle = "test.#{System.unique_integer()}"

      response =
        conn
        |> assign(:current_user, user)
        |> put_req_header("content-type", "application/json")
        |> patch("/api/accounts/#{user.account.name}", %{handle: invalid_handle})
        |> json_response(:bad_request)

      assert response == %{
               "fields" => %{"name" => ["must contain only alphanumeric characters"]},
               "message" => "There was an error handling your request."
             }
    end
  end

  describe "an organization that is a person's account" do
    test "the CLI deletes the organization and the apps delete the person", %{conn: conn} do
      user = user_fixture(preload: [:account])
      handle = user.account.name
      conn = assign(conn, :current_user, user)
      cli = put_req_header(conn, "x-tuist-cli-version", "4.100.0")

      cli |> delete("/api/accounts/#{handle}") |> json_response(:no_content)
      assert Accounts.get_organization_by_id(user.account.organization_id) == {:error, :not_found}
      assert Accounts.get_account_from_user(user).name == handle

      cli |> delete("/api/accounts/#{handle}") |> json_response(:not_found)
      assert Accounts.get_user_by_id(user.id)

      json = put_req_header(conn, "content-type", "application/json")
      json |> patch("/api/accounts/#{handle}", %{handle: "#{handle}-new"}) |> json_response(:ok)
      handle = "#{handle}-new"

      conn |> assign(:current_user, user_fixture()) |> delete("/api/accounts/#{handle}") |> json_response(:forbidden)
      assert Accounts.get_user_by_id(user.id)

      conn |> delete("/api/accounts/#{handle}") |> json_response(:no_content)
      assert Accounts.get_user_by_id(user.id) == nil
    end

    test "can't be renamed or deleted by another admin", %{conn: conn} do
      owner = user_fixture(preload: [:account])
      account = owner.account
      {:ok, organization} = Accounts.get_organization_by_id(account.organization_id)
      admin = user_fixture(preload: [:account])
      Accounts.add_user_to_organization(admin, organization, role: :admin)

      conn = assign(conn, :current_user, admin)

      conn
      |> put_req_header("content-type", "application/json")
      |> patch("/api/accounts/#{account.name}", %{handle: "renamed"})
      |> json_response(:forbidden)

      conn |> delete("/api/accounts/#{account.name}") |> json_response(:forbidden)

      assert Accounts.get_account_from_user(owner).name == account.name
    end
  end

  describe "DELETE /api/accounts/:account_handle" do
    setup [:register_and_log_in_user]

    test "deletes a user account", %{conn: conn, user: user} do
      # Given
      user = Repo.preload(user, :account)

      # When
      response =
        conn
        |> assign(:current_user, user)
        |> delete("/api/accounts/#{user.account.name}")
        |> json_response(:no_content)

      # Then
      assert response == %{}
      assert Accounts.get_user_by_id(user.id) == nil
    end

    test "keeps the user and another organization's active key until rotation", %{conn: conn, user: user} do
      user = Repo.preload(user, :account)
      organization = organization_fixture(creator: user)

      {:ok, {key, secret}} =
        Accounts.create_account_token(%{
          account: organization.account,
          created_by_user: user,
          name: "cache",
          scopes: ["project:cache:read"]
        })

      response =
        conn
        |> assign(:current_user, user)
        |> delete("/api/accounts/#{user.account.name}")
        |> json_response(:forbidden)

      assert response["message"] == "Rotate or revoke the API keys you created in other organizations first."
      assert Accounts.get_user_by_id(user.id).account.id == user.account.id
      assert {:ok, surviving_key} = Accounts.account_token(secret)
      assert surviving_key.id == key.id
    end

    test "deletes an organization account", %{conn: conn, user: user} do
      # Given
      organization = organization_fixture(creator: user)

      # When
      response =
        conn
        |> assign(:current_user, user)
        |> delete("/api/accounts/#{organization.account.name}")
        |> json_response(:no_content)

      # Then
      assert response == %{}
      assert Accounts.get_organization_by_id(organization.id) == {:error, :not_found}
    end

    test "returns not found when account does not exist", %{conn: conn, user: user} do
      # When
      response =
        conn
        |> assign(:current_user, user)
        |> delete("/api/accounts/non-existent-account")
        |> json_response(:not_found)

      # Then
      assert response["message"] == "Account non-existent-account not found."
    end

    test "returns forbidden when user is not authorized to delete user account", %{conn: conn, user: user} do
      # Given
      other_user = Repo.preload(user_fixture(), :account)

      # When
      response =
        conn
        |> assign(:current_user, user)
        |> delete("/api/accounts/#{other_user.account.name}")
        |> json_response(:forbidden)

      # Then
      assert response["message"] == "The authenticated subject is not authorized to perform this action"
    end

    test "returns forbidden when user is not authorized to delete organization account", %{conn: conn, user: user} do
      # Given
      organization = organization_fixture()

      # When
      response =
        conn
        |> assign(:current_user, user)
        |> delete("/api/accounts/#{organization.account.name}")
        |> json_response(:forbidden)

      # Then
      assert response["message"] == "The authenticated subject is not authorized to perform this action"
    end

    test "user can delete organization account when they are admin", %{conn: conn, user: user} do
      # Given
      organization = organization_fixture()
      Accounts.add_user_to_organization(user, organization, role: :admin)

      # When
      response =
        conn
        |> assign(:current_user, user)
        |> delete("/api/accounts/#{organization.account.name}")
        |> json_response(:no_content)

      # Then
      assert response == %{}
      assert Accounts.get_organization_by_id(organization.id) == {:error, :not_found}
    end

    test "returns forbidden for account token subject", %{conn: conn, user: user} do
      user = Repo.preload(user, :account)

      response =
        conn
        |> assign(:current_subject, %AuthenticatedAccount{account: user.account, scopes: ["project:admin:read"]})
        |> delete("/api/accounts/#{user.account.name}")
        |> json_response(:forbidden)

      assert response["message"] == "The authenticated subject is not authorized to perform this action"
    end

    test "returns forbidden for project token subject", %{conn: conn, user: user} do
      user = Repo.preload(user, :account)
      project = project_fixture(account_id: user.account.id)

      response =
        conn
        |> assign(:current_project, project)
        |> delete("/api/accounts/#{user.account.name}")
        |> json_response(:forbidden)

      assert response["message"] == "The authenticated subject is not authorized to perform this action"
    end
  end
end
