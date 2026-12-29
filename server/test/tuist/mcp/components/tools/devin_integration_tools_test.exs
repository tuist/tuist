defmodule Tuist.MCP.Components.Tools.DevinIntegrationToolsTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  alias Tuist.Accounts
  alias Tuist.MCP.Components.Tools.ConnectDevin
  alias Tuist.MCP.Components.Tools.DisconnectDevin
  alias Tuist.MCP.Components.Tools.GetDevinIntegration
  alias Tuist.Sandboxes.Devin.Client
  alias Tuist.Sandboxes.DevinIntegrations
  alias TuistTestSupport.Fixtures.AccountsFixtures

  setup do
    stub(Tuist.FeatureFlags, :devin_integration_enabled?, fn _ -> true end)
    admin = AccountsFixtures.user_fixture(preload: [:account])
    organization = AccountsFixtures.organization_fixture(creator: admin, preload: [:account])
    member = AccountsFixtures.user_fixture(preload: [:account])
    Accounts.add_user_to_organization(member, organization, role: :user)

    %{
      admin: admin,
      member: member,
      organization: organization,
      account: organization.account,
      handle: organization.account.name
    }
  end

  defp user_conn(user), do: %Plug.Conn{assigns: %{current_user: user}}

  defp outpost(id, name), do: %{"metadata" => %{"outpost_id" => id}, "spec" => %{"name" => name}}

  test "an admin connects Devin, reads it and disconnects it", %{admin: admin, account: account, handle: handle} do
    token = "cog_secret#{System.unique_integer([:positive])}"
    expect(Client, :outposts, fn ^token -> {:ok, [outpost("op_mac", "tuist-macos")]} end)
    expect(Client, :create_outpost, fn ^token, "tuist-linux", "linux", _ -> {:ok, outpost("op_linux", "tuist-linux")} end)
    expect(Client, :org_id, fn ^token -> {:ok, "org-mcp"} end)

    connected =
      ConnectDevin.call(user_conn(admin), %{"account_handle" => handle, "api_token" => token, "max_sessions" => 3})

    refute connected["isError"]
    refute JSON.encode!(connected) =~ "secret"

    assert %{"enabled" => true, "linux_outpost_id" => "op_linux", "macos_outpost_id" => "op_mac", "max_sessions" => 3} =
             connected["structuredContent"]

    assert DevinIntegrations.get(account.id).api_token == token

    shown = GetDevinIntegration.call(user_conn(admin), %{"account_handle" => handle})
    refute JSON.encode!(shown) =~ "secret"
    assert %{"integration" => %{"linux_outpost_id" => "op_linux"}} = shown["structuredContent"]

    disconnected = DisconnectDevin.call(user_conn(admin), %{"account_handle" => handle})
    assert %{"integration" => %{"enabled" => false, "linux_outpost_id" => nil}} = disconnected["structuredContent"]
    assert DevinIntegrations.get(account.id).api_token == nil
  end

  test "shows a null integration before Devin is connected", %{admin: admin, handle: handle} do
    result = GetDevinIntegration.call(user_conn(admin), %{"account_handle" => handle})
    assert result["structuredContent"] == %{"integration" => nil}
  end

  test "explains a token Devin refuses", %{admin: admin, account: account, handle: handle} do
    expect(Client, :outposts, fn _ -> {:error, :unauthorized} end)

    result = ConnectDevin.call(user_conn(admin), %{"account_handle" => handle, "api_token" => "cog_refused"})

    assert result["isError"]
    assert JSON.encode!(result) =~ "Devin refused the service user's token."
    assert DevinIntegrations.get(account.id) == nil
  end

  test "refuses a token that isn't a Devin service user token", %{admin: admin, handle: handle} do
    reject(&Client.outposts/1)

    result = ConnectDevin.call(user_conn(admin), %{"account_handle" => handle, "api_token" => "apk_user_token"})

    assert result["isError"]
    assert JSON.encode!(result) =~ "cog_"
  end

  test "refuses members who aren't administrators", %{member: member, organization: organization, handle: handle} do
    reject(&Client.outposts/1)
    # A connection gives agents account-wide CI access, which managing organization settings doesn't include.
    AccountsFixtures.grant_role_permissions(organization, :user, ["account:organization:write"])

    for {tool, arguments} <- [
          {GetDevinIntegration, %{}},
          {ConnectDevin, %{"api_token" => "cog_member"}},
          {DisconnectDevin, %{}}
        ] do
      assert tool.call(user_conn(member), Map.put(arguments, "account_handle", handle))["isError"]
    end
  end

  test "refuses accounts without the Devin integration", %{admin: admin, handle: handle} do
    stub(Tuist.FeatureFlags, :devin_integration_enabled?, fn _ -> false end)
    reject(&Client.outposts/1)

    result = ConnectDevin.call(user_conn(admin), %{"account_handle" => handle, "api_token" => "cog_flagged"})

    assert result["isError"]
    assert JSON.encode!(result) =~ "not enabled"
  end
end
