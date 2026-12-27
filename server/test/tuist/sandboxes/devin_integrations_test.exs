defmodule Tuist.Sandboxes.DevinIntegrationsTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  import TuistTestSupport.Fixtures.AccountsFixtures
  import TuistTestSupport.Fixtures.SandboxesFixtures

  alias Tuist.Repo
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.Devin.Client
  alias Tuist.Sandboxes.DevinIntegrations

  setup do
    user = user_fixture()
    stub(Tuist.FeatureFlags, :devin_integration_enabled?, fn _ -> true end)
    stub(Client, :org_id, fn _token -> {:ok, "org-" <> Ecto.UUID.generate()} end)
    %{user: user, account: user.account}
  end

  defp outpost(id, name), do: %{"metadata" => %{"outpost_id" => id}, "spec" => %{"name" => name}}

  test "creates only the outposts the organization lacks and stores the token encrypted", %{
    user: user,
    account: account
  } do
    token = "cog_#{Ecto.UUID.generate()}"
    expect(Client, :outposts, fn ^token -> {:ok, [outpost("op_mac", "tuist-macos"), outpost("op_x", "other")]} end)
    expect(Client, :create_outpost, fn ^token, "tuist-linux", "linux", _ -> {:ok, outpost("op_linux", "tuist-linux")} end)
    expect(Client, :org_id, fn ^token -> {:ok, "org-first"} end)

    assert {:ok, integration} = DevinIntegrations.connect(account.id, user, %{"api_token" => " #{token}\n"})
    assert integration.api_token == token
    assert integration.linux_outpost_id == "op_linux"
    assert integration.macos_outpost_id == "op_mac"
    assert integration.devin_org_id == "org-first"

    assert [[encrypted]] =
             Repo.query!("SELECT api_token FROM devin_integrations WHERE account_id=$1", [account.id]).rows

    refute encrypted == token
    refute inspect(integration) =~ token
    refute Map.has_key?(DevinIntegrations.public_status(integration), :api_token)
  end

  test "a token Devin refuses saves nothing", %{user: user, account: account} do
    expect(Client, :outposts, fn _ -> {:error, :unauthorized} end)
    assert {:error, :unauthorized} = DevinIntegrations.connect(account.id, user, %{"api_token" => "cog_bad"})
    refute DevinIntegrations.get(account.id)
  end

  test "rejects a token that is not a service user token before calling Devin", %{user: user, account: account} do
    reject(&Client.outposts/1)
    assert {:error, :invalid_token} = DevinIntegrations.connect(account.id, user, %{"api_token" => "apk_user_x"})
  end

  test "only administrators connect or disconnect", %{user: user, account: account} do
    stub(Client, :outposts, fn _ -> {:ok, [outpost("op_l", "tuist-linux"), outpost("op_m", "tuist-macos")]} end)
    other = user_fixture()

    assert {:error, :forbidden} = DevinIntegrations.connect(account.id, other, %{"api_token" => "cog_a"})
    assert {:ok, _} = DevinIntegrations.connect(account.id, user, %{"api_token" => "cog_a"})
    assert {:error, _} = DevinIntegrations.disconnect(account.id, other)
    assert DevinIntegrations.get(account.id).enabled

    assert {:ok, disconnected} = DevinIntegrations.disconnect(account.id, user)
    refute disconnected.enabled
    assert is_nil(disconnected.api_token)
    assert DevinIntegrations.list_enabled() == []
  end

  test "refuses a token from another Devin account while connected", %{user: user, account: account} do
    stub(Client, :outposts, fn
      "cog_first" -> {:ok, [outpost("op_l1", "tuist-linux"), outpost("op_m1", "tuist-macos")]}
      "cog_second" -> {:ok, [outpost("op_l2", "tuist-linux"), outpost("op_m2", "tuist-macos")]}
    end)

    assert {:ok, _} = DevinIntegrations.connect(account.id, user, %{"api_token" => "cog_first"})

    assert {:error, :different_devin_account} =
             DevinIntegrations.connect(account.id, user, %{"api_token" => "cog_second"})

    assert DevinIntegrations.get(account.id).api_token == "cog_first"

    # After a disconnect the other Devin account connects.
    assert {:ok, _} = DevinIntegrations.disconnect(account.id, user)
    assert {:ok, connected} = DevinIntegrations.connect(account.id, user, %{"api_token" => "cog_second"})
    assert connected.linux_outpost_id == "op_l2"
  end

  test "one Devin account serves one Tuist account", %{user: user, account: account} do
    stub(Client, :outposts, fn _ -> {:ok, [outpost("op_l", "tuist-linux"), outpost("op_m", "tuist-macos")]} end)
    other = user_fixture()

    assert {:ok, _} = DevinIntegrations.connect(account.id, user, %{"api_token" => "cog_one"})
    assert {:error, %Ecto.Changeset{}} = DevinIntegrations.connect(other.account.id, other, %{"api_token" => "cog_two"})
    refute DevinIntegrations.get(other.account.id)
  end

  test "rejects an Xcode the Macs don't serve before calling Devin", %{user: user, account: account} do
    reject(&Client.outposts/1)

    assert {:error, {:unserved_xcode_version, "1.0"}} =
             DevinIntegrations.connect(account.id, user, %{"api_token" => "cog_a", "xcode_version" => "1.0"})
  end

  test "connecting and disconnecting log who did it, without the token", %{user: user, account: account} do
    stub(Client, :outposts, fn _ -> {:ok, [outpost("op_l", "tuist-linux"), outpost("op_m", "tuist-macos")]} end)
    token = "cog_#{Ecto.UUID.generate()}"
    Logger.put_module_level(Sandboxes, :info)
    on_exit(fn -> Logger.delete_module_level(Sandboxes) end)

    log =
      ExUnit.CaptureLog.capture_log([level: :info], fn ->
        assert {:ok, _} = DevinIntegrations.connect(account.id, user, %{"api_token" => token})
        assert {:ok, _} = DevinIntegrations.disconnect(account.id, user)
      end)

    integration = DevinIntegrations.get(account.id)
    assert log =~ "sandboxes: Devin integration #{integration.id} connected of account #{account.id} by user #{user.id}"

    assert log =~
             "sandboxes: Devin integration #{integration.id} disconnected of account #{account.id} by user #{user.id}"

    refute log =~ token
  end

  test "a connection is stamped when it starts, not when a connected integration is saved again", %{
    user: user,
    account: account
  } do
    stub(Client, :outposts, fn _ -> {:ok, [outpost("op_l", "tuist-linux"), outpost("op_m", "tuist-macos")]} end)

    assert {:ok, %{connected_at: %DateTime{} = first}} =
             DevinIntegrations.connect(account.id, user, %{"api_token" => "cog_a"})

    stale = DateTime.add(first, -3600)
    account.id |> DevinIntegrations.get() |> Ecto.Changeset.change(connected_at: stale) |> Repo.update!()

    assert {:ok, %{connected_at: ^stale}} = DevinIntegrations.connect(account.id, user, %{"api_token" => "cog_a"})

    assert {:ok, _} = DevinIntegrations.disconnect(account.id, user)
    assert {:ok, %{connected_at: reconnected}} = DevinIntegrations.connect(account.id, user, %{"api_token" => "cog_a"})
    assert DateTime.after?(reconnected, stale)
  end

  test "disconnecting queues the cleanup of the integration's sandboxes", %{user: user, account: account} do
    stub(Client, :outposts, fn _ -> {:ok, [outpost("op_l", "tuist-linux"), outpost("op_m", "tuist-macos")]} end)
    {:ok, integration} = DevinIntegrations.connect(account.id, user, %{"api_token" => "cog_a"})

    assert {:ok, disconnected} = DevinIntegrations.disconnect(account.id, user)
    assert is_nil(disconnected.linux_outpost_id)

    assert_enqueued(
      worker: Tuist.Sandboxes.Workers.DevinSessionWorker,
      args: %{"phase" => "cleanup", "integration_id" => integration.id}
    )
  end

  test "a Devin session's sandbox is not a member sandbox", %{user: user, account: account} do
    stub(Client, :outposts, fn _ -> {:ok, [outpost("op_l", "tuist-linux"), outpost("op_m", "tuist-macos")]} end)
    {:ok, integration} = DevinIntegrations.connect(account.id, user, %{"api_token" => "cog_a"})

    refute Sandboxes.member_sandbox?(
             sandbox_fixture(account: account, devin_integration_id: integration.id, devin_session_id: "devin-1")
           )

    assert Sandboxes.member_sandbox?(sandbox_fixture(account: account))
  end
end
