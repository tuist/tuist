defmodule TuistWeb.VaultsLiveTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use TuistTestSupport.Cases.LiveCase
  use Mimic

  import Phoenix.LiveViewTest

  alias Tuist.Accounts
  alias Tuist.Environment
  alias Tuist.Secrets
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistWeb.Errors.NotFoundError
  alias TuistWeb.Errors.UnauthorizedError

  setup %{conn: conn} do
    stub(Environment, :runners_available?, fn -> true end)
    user = AccountsFixtures.user_fixture(preload: [:account])
    %{account: account} = organization = AccountsFixtures.organization_fixture(creator: user, preload: [:account])
    ProjectsFixtures.project_fixture(account_id: account.id, name: "app")

    %{
      conn: conn |> assign(:selected_account, account) |> log_in_user(user),
      user: user,
      account: account,
      organization: organization,
      path: ~p"/#{account.name}/settings/vaults"
    }
  end

  # A vault with one secret, NPM_TOKEN.
  defp vault_fixture(%{account: account, user: user}, name \\ "ios") do
    actor = Secrets.actor(user, :api)
    {:ok, vault} = Secrets.create_vault(account, name, actor)
    {:ok, vault} = Secrets.put_secret(vault, "NPM_TOKEN", "s3cret-value", actor)
    vault
  end

  test "a new vault opens empty and connected to nothing", %{account: account} = context do
    {:ok, lv, html} = live(context.conn, context.path)
    assert html =~ "No vaults yet"
    assert render_submit(lv, "create_vault", %{"vault" => %{"name" => " "}}) =~ "Enter a name."

    result = render_submit(lv, "create_vault", %{"vault" => %{"name" => "ios"}})
    assert [%{name: "ios"} = vault] = Secrets.list_vaults(account)
    {:ok, _lv, html} = follow_redirect(result, context.conn, "#{context.path}/#{vault.id}")
    assert html =~ "Not connected"
    assert html =~ "No secrets yet"

    {:ok, lv, _html} = live(context.conn, context.path)
    assert render_submit(lv, "create_vault", %{"vault" => %{"name" => "ios"}}) =~ "already taken"
  end

  test "secrets are added, changed and deleted, and never shown", %{account: account} = context do
    vault = vault_fixture(context)
    {:ok, lv, _html} = live(context.conn, "#{context.path}/#{vault.id}")
    names = fn -> for %{secrets: secrets} <- Secrets.list_vaults(account), s <- secrets, do: s.name end
    add = &render_submit(lv, "add_secret", %{"secret" => %{"name" => &1, "value" => &2}})

    assert add.("OTHER", "") =~ "Enter a value."
    # Adding one that exists must not replace it.
    assert add.("NPM_TOKEN", "x") =~ "already taken"
    refute add.("OTHER", "other-value") =~ "other-value"
    assert names.() == ["NPM_TOKEN", "OTHER"]

    render_click(lv, "open_value", %{"name" => "OTHER"})
    html = render_submit(lv, "change_value", %{"value" => "another-value"})
    assert html =~ "Value changed"
    refute html =~ "another-value"

    render_click(lv, "delete_secret", %{"name" => "OTHER"})
    assert names.() == ["NPM_TOKEN"]
    refute render(lv) =~ "s3cret-value"
  end

  test "a vault is connected and disconnected, and says who receives a new secret", %{account: account} = context do
    vault = vault_fixture(context)
    {:ok, lv, html} = live(context.conn, "#{context.path}/#{vault.id}")
    projects = fn -> for v <- Secrets.list_vaults(account), do: Secrets.serialize(v).connections.remote_builds end
    assert html =~ "Nothing receives it until you connect the vault."

    assert render_submit(lv, "connect", %{"project" => ""}) =~ "Select a project"
    assert projects.() == [[]]
    assert render_submit(lv, "connect", %{"project" => "app"}) =~ "Remote builds of these projects will receive it: app."
    assert projects.() == [["app"]]

    # Another with the same secret can't reach the same project.
    other = vault_fixture(context, "android")
    {:ok, other_lv, _html} = live(context.conn, "#{context.path}/#{other.id}")
    assert render_submit(other_lv, "connect", %{"project" => "*"}) =~ "also has a secret named NPM_TOKEN"

    render_click(lv, "disconnect", %{"feature" => "remote_builds", "project" => "app"})
    assert projects.() == [[], []]
    assert render(lv) =~ "Disconnected"
  end

  test "the log filters by event, on its own page and the vault's", context do
    vault = vault_fixture(context)

    events = fn lv ->
      Enum.filter(["Vault created", "Secret added"], &has_element?(lv, "#vault-events-table td", &1))
    end

    for path <- [context.path, "#{context.path}/#{vault.id}"] do
      {:ok, lv, _html} = live(context.conn, path)
      assert events.(lv) == ["Vault created", "Secret added"]

      render_click(lv, "add_filter", %{"value" => "type"})
      assert events.(lv) == ["Vault created", "Secret added"]

      for {operator, shown} <- [{"==", ["Secret added"]}, {"!=", ["Vault created"]}] do
        query = URI.encode_query(%{"filter_type_op" => operator, "filter_type_val" => "secret_created"})
        {:ok, lv, _html} = live(context.conn, "#{path}?#{query}")
        assert events.(lv) == shown
      end
    end
  end

  test "deleting a vault keeps its log", context do
    vault = vault_fixture(context)
    {:ok, lv, _html} = live(context.conn, "#{context.path}/#{vault.id}")

    {:ok, _lv, html} = lv |> render_click("delete_vault") |> follow_redirect(context.conn, context.path)
    assert html =~ "No vaults yet"
    assert html =~ "Vault deleted"
    assert html =~ "NPM_TOKEN"
    assert_raise NotFoundError, fn -> live(context.conn, "#{context.path}/#{vault.id}") end
  end

  test "another account's vault can't be opened", context do
    vault = vault_fixture(context)
    other = AccountsFixtures.organization_fixture(creator: context.user, preload: [:account]).account

    assert_raise NotFoundError, fn -> live(context.conn, ~p"/#{other.name}/settings/vaults/#{vault.id}") end
  end

  test "a member who isn't an admin can't open them, nor change them once demoted", context do
    vault = vault_fixture(context)
    member = AccountsFixtures.user_fixture()
    Accounts.add_user_to_organization(member, context.organization, role: :admin)
    conn = log_in_user(context.conn, member)
    {:ok, lv, _html} = live(conn, "#{context.path}/#{vault.id}")
    {:ok, list, _html} = live(conn, context.path)

    {:ok, _} = Accounts.update_user_role_in_organization(member, context.organization, :user, may_change_admins: true)
    assert render_submit(list, "create_vault", %{"vault" => %{"name" => "mine"}}) =~ "not authorized"

    for {event, params} <- [
          {"add_secret", %{"secret" => %{"name" => "A", "value" => "x"}}},
          {"connect", %{"project" => "*"}},
          {"delete_secret", %{"name" => "NPM_TOKEN"}},
          {"delete_vault", %{}}
        ] do
      assert render_click(lv, event, params) =~ "not authorized"
    end

    assert Secrets.list_vaults(context.account) == [vault]

    # Nor read on in a page that is still open.
    Process.flag(:trap_exit, true)
    assert {{%UnauthorizedError{}, _}, _} = catch_exit(render_patch(lv, "#{context.path}/#{vault.id}?page=2"))

    for path <- [context.path, "#{context.path}/#{vault.id}"] do
      assert_raise UnauthorizedError, fn -> live(conn, path) end
    end
  end
end
