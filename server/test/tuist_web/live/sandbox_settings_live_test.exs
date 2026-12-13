defmodule TuistWeb.SandboxSettingsLiveTest do
  use TuistTestSupport.Cases.ConnCase, async: false
  use TuistTestSupport.Cases.LiveCase
  use Mimic

  import ExUnit.CaptureLog
  import Phoenix.LiveViewTest

  alias Tuist.Sandboxes.Concurrency
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistWeb.Errors.UnauthorizedError

  require Logger

  setup %{conn: conn} do
    user = AccountsFixtures.user_fixture()

    %{account: account} =
      AccountsFixtures.organization_fixture(name: "test-org", creator: user, preload: [:account])

    %{conn: log_in_user(conn, user), user: user, account: account}
  end

  test "organization admins turn the per-member limit on, set it, and turn it off", %{
    conn: conn,
    account: account,
    user: user
  } do
    {:ok, view, _html} = live(conn, ~p"/#{account.name}/settings/sandboxes")

    saved = fn ->
      account = Tuist.Repo.reload!(account)
      {account.sandbox_member_limit_enabled, account.sandbox_member_running_limit}
    end

    # Off by default: the number can't be edited.
    assert has_element?(view, "#sandbox-member-limits-form input[type=number][disabled]")

    # Turning it on without a number saves nothing and asks for one.
    render_hook(view, "toggle_member_limit", %{"checked" => true})
    assert has_element?(view, "#sandbox-member-limits-form", "is required while the limit is on")
    refute has_element?(view, "#sandbox-member-limits-form input[type=number][disabled]")
    assert saved.() == {false, nil}

    view |> form("#sandbox-member-limits-form", member_limits: %{sandbox_member_running_limit: "0"}) |> render_submit()
    assert has_element?(view, "#sandbox-member-limits-form", "must be at least 1")
    assert saved.() == {false, nil}

    view |> form("#sandbox-member-limits-form", member_limits: %{sandbox_member_running_limit: "3"}) |> render_submit()
    assert saved.() == {true, 3}

    # The toggle saves on its own, and the number is kept for when it is turned back on.
    render_hook(view, "toggle_member_limit", %{"checked" => false})
    assert saved.() == {false, 3}
    render_hook(view, "toggle_member_limit", %{"checked" => true})
    assert saved.() == {true, 3}

    # Creator-only access saves on its own and leaves the member limit alone.
    assert has_element?(view, "#sandbox-creator-only-toggle-false")
    Logger.put_module_level(Concurrency, :info)
    on_exit(fn -> Logger.delete_module_level(Concurrency) end)
    log = capture_log([level: :info], fn -> render_hook(view, "toggle_creator_only_access", %{"checked" => true}) end)

    assert log =~
             "sandboxes: settings of account #{account.id} changed (sandbox_creator_only_access: true) by user #{user.id}"

    assert Tuist.Repo.reload!(account).sandbox_creator_only_access
    assert has_element?(view, "#sandbox-creator-only-toggle-true")
    assert saved.() == {true, 3}
    render_hook(view, "toggle_creator_only_access", %{"checked" => false})
    refute Tuist.Repo.reload!(account).sandbox_creator_only_access
  end

  test "the Sandboxes tab shows on the organization's settings", %{conn: conn, account: account} do
    {:ok, view, _html} = live(conn, ~p"/#{account.name}/settings")
    assert has_element?(view, ~s(a[href="/#{account.name}/settings/sandboxes"]), "Sandboxes")
  end

  test "is unavailable without sandboxes", %{conn: conn, account: account} do
    stub(Tuist.FeatureFlags, :sandboxes_enabled?, fn _ -> false end)

    {:ok, view, _html} = live(conn, ~p"/#{account.name}/settings")
    refute has_element?(view, ~s(a[href="/#{account.name}/settings/sandboxes"]))

    assert_raise UnauthorizedError, fn ->
      live(conn, ~p"/#{account.name}/settings/sandboxes")
    end
  end

  test "is unavailable on personal accounts", %{conn: conn} do
    user = AccountsFixtures.user_fixture(preload: [:account])

    assert_raise UnauthorizedError, fn ->
      live(log_in_user(conn, user), ~p"/#{user.account.name}/settings/sandboxes")
    end
  end

  test "is unavailable to non-admin members", %{conn: conn, account: account} do
    member = AccountsFixtures.user_fixture()
    {:ok, organization} = Tuist.Accounts.get_organization_by_id(account.organization_id)
    Tuist.Accounts.add_user_to_organization(member, organization)

    assert_raise UnauthorizedError, fn ->
      live(log_in_user(conn, member), ~p"/#{account.name}/settings/sandboxes")
    end
  end
end
