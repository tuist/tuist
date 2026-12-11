defmodule TuistWeb.EntirePluginControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  alias Tuist.Accounts
  alias Tuist.Entire.Client, as: Entire
  alias Tuist.Entire.Installation
  alias Tuist.EntireTrails
  alias Tuist.Repo
  alias TuistTestSupport.Fixtures.AccountsFixtures

  setup :register_and_log_in_user

  setup do
    stub(EntireTrails, :enabled?, fn _ -> true end)
    stub(Entire, :config, fn -> [slug: "tuist"] end)
    :ok
  end

  test "installs for Trail insights without enabling CI and consumes callback state once", %{conn: conn, user: user} do
    started = get(conn, ~p"/integrations/entire/start?#{%{account_handle: user.account.name}}")
    destination = URI.parse(redirected_to(started))
    assert destination.host == "entire.com"
    assert destination.path == "/plugins/tuist/install"
    %{state: state} = get_session(started, :entire_install)
    assert URI.decode_query(destination.query)["state"] == state

    stub(Entire, :verify_receipt, fn "receipt", ^state ->
      {:ok, %{"installation_id" => "ins_controller"}}
    end)

    callback = get(recycle(started), ~p"/integrations/entire/callback?#{%{state: state, receipt: "receipt"}}")
    assert redirected_to(callback) == ~p"/#{user.account.name}/settings/integrations"
    assert Repo.get_by!(Installation, remote_id: "ins_controller").account_id == user.account.id
    assert get_session(callback, :entire_install) == nil

    replayed = get(recycle(started), ~p"/integrations/entire/callback?#{%{state: state, receipt: "receipt"}}")
    assert json_response(replayed, 400)["error"] == "Invalid or expired Entire installation"
  end

  test "rejects callbacks from another browser or with mismatched state", %{conn: conn, user: user} do
    started = get(conn, ~p"/integrations/entire/start?#{%{account_handle: user.account.name}}")
    %{state: state} = get_session(started, :entire_install)

    assert json_response(get(conn, ~p"/integrations/entire/callback?#{%{state: state, receipt: "receipt"}}"), 400)

    assert json_response(
             get(recycle(started), ~p"/integrations/entire/callback?#{%{state: "wrong", receipt: "receipt"}}"),
             400
           )

    assert Repo.aggregate(Installation, :count) == 0
  end

  test "rejects installation for an account the user cannot manage", %{conn: conn} do
    other = AccountsFixtures.user_fixture()
    assert json_response(get(conn, ~p"/integrations/entire/start?#{%{account_handle: other.account.name}}"), 403)
  end

  describe "start without an account handle, as Entire opens it" do
    test "sends a signed-out browser through login and back" do
      conn = get(build_conn(), ~p"/integrations/entire/start")

      assert redirected_to(conn) =~ "/users/log_in"
      assert get_session(conn, :user_return_to) == "/integrations/entire/start"
    end

    test "continues with the only account that can install Entire", %{conn: conn, user: user} do
      disabled = AccountsFixtures.organization_fixture(creator: user, name: "disabled-org")
      member = AccountsFixtures.organization_fixture(name: "member-org")
      Accounts.add_user_to_organization(user, member)
      stub(EntireTrails, :enabled?, fn account -> account.id != disabled.account.id end)

      started = get(conn, ~p"/integrations/entire/start")

      assert URI.parse(redirected_to(started)).host == "entire.com"
      assert %{account_id: account_id} = get_session(started, :entire_install)
      assert account_id == user.account.id
    end

    test "asks which account to use when several can install Entire", %{conn: conn, user: user} do
      organization = AccountsFixtures.organization_fixture(creator: user, name: "entire-org")
      disabled = AccountsFixtures.organization_fixture(creator: user, name: "disabled-org")
      stub(EntireTrails, :enabled?, fn account -> account.id != disabled.account.id end)

      started = get(conn, ~p"/integrations/entire/start")
      assert redirected_to(started) == ~p"/integrations/installation"
      assert get_session(started, :entire_install) == nil

      chooser = get(recycle(started), ~p"/integrations/installation")
      html = html_response(chooser, 200)
      assert html =~ "Select the Tuist organization to connect to Entire."
      assert html =~ organization.account.name
      assert html =~ user.account.name
      refute html =~ disabled.account.name

      selected = post(recycle(chooser), ~p"/integrations/installation", %{account_id: to_string(organization.account.id)})
      assert redirected_to(selected) == ~p"/integrations/entire/start?#{%{account_handle: organization.account.name}}"
      assert get_session(selected, :integration_installation) == nil

      continued = get(recycle(selected), redirected_to(selected))
      assert URI.parse(redirected_to(continued)).host == "entire.com"
      assert get_session(continued, :entire_install).account_id == organization.account.id
    end

    test "shows the chooser's empty state when no account can install Entire", %{conn: conn} do
      stub(EntireTrails, :enabled?, fn _ -> false end)

      started = get(conn, ~p"/integrations/entire/start")
      html = html_response(get(recycle(started), redirected_to(started)), 200)

      assert html =~ "You need administrator access to connect an integration."
    end
  end

  test "rejects installation when Trail insights are disabled", %{conn: conn, user: user} do
    stub(EntireTrails, :enabled?, fn _ -> false end)
    assert json_response(get(conn, ~p"/integrations/entire/start?#{%{account_handle: user.account.name}}"), 403)
  end
end
