defmodule TuistWeb.DashboardControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  alias Tuist.Accounts
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  describe "dashboard/2" do
    test "redirects to the last visited project when user has last_visited_project_id", %{
      conn: conn
    } do
      # Given
      user = AccountsFixtures.user_fixture()
      account = user.account
      ProjectsFixtures.project_fixture(account_id: account.id)
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      Accounts.update_last_visited_project(user, project.id)

      conn = log_in_user(conn, user)

      # When
      conn = get(conn, ~p"/dashboard")

      # Then
      assert redirected_to(conn) == ~p"/#{account.name}/#{project.name}"
    end

    test "redirects to first available project when user has no last_visited_project_id", %{
      conn: conn
    } do
      # Given
      user = AccountsFixtures.user_fixture()
      account = user.account
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      conn = log_in_user(conn, user)

      # When
      conn = get(conn, ~p"/dashboard")

      # Then
      assert redirected_to(conn) == ~p"/#{account.name}/#{project.name}"
    end

    test "redirects to projects page when user has no projects", %{conn: conn} do
      # Given
      user = AccountsFixtures.user_fixture()
      account = user.account

      conn = log_in_user(conn, user)

      # When
      conn = get(conn, ~p"/dashboard")

      # Then
      assert redirected_to(conn) == ~p"/#{account.name}/projects"
    end

    test "redirects someone who deleted their organization to a team or to create one", %{conn: conn} do
      user = AccountsFixtures.user_fixture()
      {:ok, organization} = Accounts.get_organization_by_id(user.account.organization_id)
      Accounts.delete_organization!(organization)
      conn = log_in_user(conn, user)

      assert conn |> get(~p"/dashboard") |> redirected_to() == ~p"/organizations/new"

      team = AccountsFixtures.organization_fixture()
      Accounts.add_user_to_organization(user, team)
      assert conn |> get(~p"/dashboard") |> redirected_to() == ~p"/#{team.account.name}/projects"
    end

    test "redirects to login when user is not authenticated", %{conn: conn} do
      # Given an unauthenticated connection

      # When
      conn = get(conn, ~p"/dashboard")

      # Then
      assert redirected_to(conn) == ~p"/users/log_in?#{%{return_to: "/dashboard"}}"
    end
  end
end
