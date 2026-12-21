defmodule TuistOps.GitHub.OrgMembershipTest do
  use ExUnit.Case, async: true
  use Mimic

  alias TuistOps.Environment
  alias TuistOps.GitHub.AppToken
  alias TuistOps.GitHub.OrgMembership

  setup :verify_on_exit!

  setup do
    stub(Environment, :github_repository, fn -> "tuist/tuist" end)
    stub(AppToken, :token, fn -> {:ok, "installation-token"} end)
    :ok
  end

  test "membership/1 reads the org from the repository owner" do
    expect(Req, :get, fn "https://api.github.com/orgs/tuist/memberships/octocat", opts ->
      assert {"Authorization", "Bearer installation-token"} in opts[:headers]
      {:ok, %Req.Response{status: 200, body: %{"state" => "active", "role" => "member"}}}
    end)

    assert {:ok, %{state: "active", role: "member"}} = OrgMembership.membership("octocat")
  end

  test "membership/1 returns the account's numeric id" do
    stub(Req, :get, fn _url, _opts ->
      {:ok,
       %Req.Response{
         status: 200,
         body: %{"state" => "active", "role" => "admin", "user" => %{"id" => 583_231}}
       }}
    end)

    assert {:ok, %{role: "admin", user_id: 583_231}} = OrgMembership.membership("octocat")
  end

  test "admin_login/1 finds an owner by id across pages" do
    other_owners = for id <- 1..100, do: %{"id" => id, "login" => "owner-#{id}"}

    stub(Req, :get, fn "https://api.github.com/orgs/tuist/members", opts ->
      assert opts[:params][:role] == "admin"
      assert opts[:params][:per_page] == 100

      body =
        case opts[:params][:page] do
          1 -> other_owners
          2 -> [%{"id" => 583_231, "login" => "octocat-renamed"}]
        end

      {:ok, %Req.Response{status: 200, body: body}}
    end)

    assert {:ok, "octocat-renamed"} = OrgMembership.admin_login(583_231)
    assert {:error, :not_admin} = OrgMembership.admin_login(4242)
  end

  test "admin_login/1 surfaces GitHub errors instead of reporting no owner" do
    stub(Req, :get, fn _url, _opts -> {:ok, %Req.Response{status: 403, body: %{}}} end)

    assert {:error, {:github_status, 403, _}} = OrgMembership.admin_login(583_231)
  end

  test "login_for_user_id/1 resolves the current login and maps a missing account" do
    expect(Req, :get, fn "https://api.github.com/user/583231", _opts ->
      {:ok, %Req.Response{status: 200, body: %{"id" => 583_231, "login" => "octocat-renamed"}}}
    end)

    assert {:ok, "octocat-renamed"} = OrgMembership.login_for_user_id(583_231)

    stub(Req, :get, fn _url, _opts -> {:ok, %Req.Response{status: 404, body: %{}}} end)
    assert {:error, :not_found} = OrgMembership.login_for_user_id(583_231)
  end

  test "membership/1 maps 404 to :not_member" do
    stub(Req, :get, fn _url, _opts -> {:ok, %Req.Response{status: 404, body: %{}}} end)

    assert {:error, :not_member} = OrgMembership.membership("octocat")
  end

  test "set_role/2 PUTs the role" do
    expect(Req, :put, fn "https://api.github.com/orgs/tuist/memberships/octocat", opts ->
      assert JSON.decode!(opts[:body]) == %{"role" => "admin"}
      {:ok, %Req.Response{status: 200, body: %{"state" => "active", "role" => "admin"}}}
    end)

    assert {:ok, %{role: "admin"}} = OrgMembership.set_role("octocat", "admin")
  end

  test "surfaces GitHub errors" do
    stub(Req, :put, fn _url, _opts ->
      {:ok, %Req.Response{status: 403, body: %{"message" => "Resource not accessible"}}}
    end)

    assert {:error, {:github_status, 403, _}} = OrgMembership.set_role("octocat", "admin")
  end

  test "surfaces token failures without calling GitHub" do
    stub(AppToken, :token, fn -> {:error, {:missing_env, "GITHUB_APP_ID"}} end)
    reject(&Req.get/2)

    assert {:error, {:github_app_token, _}} = OrgMembership.membership("octocat")
  end
end
