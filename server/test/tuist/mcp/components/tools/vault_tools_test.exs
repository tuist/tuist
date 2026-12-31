defmodule Tuist.MCP.Components.Tools.VaultToolsTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  alias Tuist.Accounts
  alias Tuist.Accounts.Audit
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Environment
  alias Tuist.MCP.Components.Tools.CreateVault
  alias Tuist.MCP.Components.Tools.DeleteSecret
  alias Tuist.MCP.Components.Tools.DeleteVault
  alias Tuist.MCP.Components.Tools.DisconnectVault
  alias Tuist.MCP.Components.Tools.ListVaultEvents
  alias Tuist.MCP.Components.Tools.ListVaults
  alias Tuist.MCP.Components.Tools.SetSecret
  alias Tuist.Secrets
  alias TuistTestSupport.Fixtures.AccountsFixtures

  setup %{conn: conn} do
    stub(Environment, :runners_available?, fn -> true end)
    user = AccountsFixtures.user_fixture(preload: [:account])
    organization = AccountsFixtures.organization_fixture(creator: user, preload: [:account])

    %{
      conn: assign(conn, :current_subject, user),
      user: user,
      organization: organization,
      account: organization.account,
      vault: %{"account_handle" => organization.account.name, "vault" => "ios"}
    }
  end

  test "changes and deletes a vault the user filled, without returning a value", %{conn: conn, vault: vault} = context do
    call = fn tool, arguments ->
      assert %{"structuredContent" => content} = response = tool.call(conn, Map.merge(vault, arguments))
      refute inspect(response) =~ "s3cret-value"
      content
    end

    account = Map.take(vault, ["account_handle"])
    everywhere = %{"feature" => "remote_builds", "project" => "*"}
    secret = %{"name" => "NPM_TOKEN"}

    call.(CreateVault, %{})
    value = Map.put(secret, "value", "s3cret-value")

    # Adding a secret is the user's, even with their own rights.
    assert %{"isError" => true, "content" => [%{"text" => text}]} = SetSecret.call(conn, Map.merge(vault, value))
    assert text =~ "Only someone signed in can add a secret"

    {:ok, stored} = Secrets.get_vault_by_name(context.account, "ios")
    actor = Secrets.actor(context.user, :dashboard)
    {:ok, _} = Secrets.put_secret(stored, "NPM_TOKEN", "first", actor)
    {:ok, _} = Secrets.connect(stored, "remote_builds", "*", actor)
    call.(SetSecret, value)

    [rotation] = Enum.filter(Audit.list(context.account), &(&1.action == "updated"))
    assert [%{actor_type: "agent", actor_name: name}] = Audit.serialize([rotation])
    assert name == context.user.account.name

    assert %{"structuredContent" => %{"vaults" => [%{"name" => "ios", "secrets" => [%{"name" => "NPM_TOKEN"}]}]}} =
             ListVaults.call(conn, account)

    assert %{"vault" => %{"connections" => %{"remote_builds" => []}}} = call.(DisconnectVault, everywhere)
    assert %{"vault" => %{"secrets" => []}} = call.(DeleteSecret, secret)
    assert %{"isError" => true} = DeleteSecret.call(conn, Map.merge(vault, secret))
    assert %{"deleted" => true} = call.(DeleteVault, %{})
    assert %{"isError" => true} = DeleteVault.call(conn, vault)

    assert %{"events" => [%{"type" => "vault_deleted", "source" => "mcp"}, _], "next_cursor" => next} =
             call.(ListVaultEvents, %{"page_size" => 2})

    assert is_integer(next)
  end

  test "keeps the connected app and its user in the audit log", context do
    grant_id = Ecto.UUID.generate()

    subject = %AuthenticatedAccount{
      account: context.user.account,
      issued_by: context.user,
      scopes: ["mcp"],
      connection: {:oauth_grant, "client", grant_id}
    }

    conn = context.conn |> assign(:current_subject, subject) |> assign(:current_user, context.user)
    assert %{"structuredContent" => _} = CreateVault.call(conn, context.vault)
    assert [event] = Audit.list(context.account)
    assert event.actor["connection"] == %{"type" => "oauth_grant", "client_id" => "client", "id" => grant_id}
    assert event.actor["issued_by_user_id"] == context.user.id
    assert [%{actor_type: "connected_app"}] = Audit.serialize([event])
  end

  test "a member who isn't an admin can't use them", %{conn: conn, vault: vault} = context do
    CreateVault.call(conn, vault)
    member = AccountsFixtures.user_fixture(preload: [:account])
    Accounts.add_user_to_organization(member, context.organization, role: :user)
    conn = assign(conn, :current_subject, member)
    account = Map.take(vault, ["account_handle"])
    connection = %{"feature" => "remote_builds", "project" => "*"}

    for {tool, arguments} <- [
          {ListVaults, account},
          {ListVaultEvents, account},
          {CreateVault, %{vault | "vault" => "other"}},
          {DeleteVault, vault},
          {DisconnectVault, Map.merge(vault, connection)},
          {SetSecret, Map.merge(vault, %{"name" => "A", "value" => "x"})},
          {DeleteSecret, Map.put(vault, "name", "A")}
        ] do
      assert %{"isError" => true} = tool.call(conn, arguments)
    end

    assert [%{name: "ios", secrets: [], connections: []}] = Secrets.list_vaults(context.account)
  end
end
