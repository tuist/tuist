defmodule Tuist.Sandboxes.GrokBuildIntegrationsTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  import TuistTestSupport.Fixtures.AccountsFixtures
  import TuistTestSupport.Fixtures.SandboxesFixtures

  alias Tuist.Repo
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.GrokBuild.Client
  alias Tuist.Sandboxes.GrokBuildIntegrations
  alias Tuist.Sandboxes.Workers.GrokBuildSessionWorker

  setup do
    user = user_fixture()
    stub(Tuist.FeatureFlags, :grok_build_integration_enabled?, fn _ -> true end)
    stub(Client, :register_pool, fn _key, _name, 600 -> :ok end)
    %{user: user, account: user.account}
  end

  # The team pools a key sees, by the team the key belongs to.
  defp stub_team(teams) do
    stub(Client, :pools, fn key ->
      {:ok,
       [
         %{"scope" => "user", "ownerId" => 7, "poolName" => "tuist-linux"},
         %{"scope" => "team", "ownerId" => Map.fetch!(teams, key), "poolName" => "tuist-linux"}
       ]}
    end)
  end

  test "registers both pools, keeps the team that owns them and stores the key encrypted", %{
    user: user,
    account: account
  } do
    key = "key_#{Ecto.UUID.generate()}"
    stub_team(%{key => 456})
    expect(Client, :register_pool, fn ^key, "tuist-linux", 600 -> :ok end)
    expect(Client, :register_pool, fn ^key, "tuist-macos", 600 -> :ok end)

    assert {:ok, integration} = GrokBuildIntegrations.connect(account.id, user, %{"api_key" => " #{key}\n"})
    assert integration.api_key == key
    assert integration.grok_team_id == "456"

    assert [[encrypted]] =
             Repo.query!("SELECT api_key FROM grok_build_integrations WHERE account_id=$1", [account.id]).rows

    refute encrypted == key
    refute inspect(integration) =~ key
    refute Map.has_key?(GrokBuildIntegrations.public_status(integration), :api_key)
  end

  test "a key Grok Build refuses saves nothing and registers nothing", %{user: user, account: account} do
    expect(Client, :pools, fn "key_bad_one" -> {:error, :unauthorized} end)
    reject(&Client.register_pool/3)
    assert {:error, :unauthorized} = GrokBuildIntegrations.connect(account.id, user, %{"api_key" => "key_bad_one"})
    refute GrokBuildIntegrations.get(account.id)
  end

  test "a team with no pools yet gets them registered, then its ID from them", %{user: user, account: account} do
    test = self()

    # No pools before Tuist registers them, then the team's.
    Client
    |> expect(:pools, fn "key_new_team" -> {:ok, []} end)
    |> expect(:pools, fn "key_new_team" ->
      {:ok, [%{"scope" => "team", "ownerId" => 77, "poolName" => "tuist-linux"}]}
    end)

    stub(Client, :register_pool, fn "key_new_team", name, 600 ->
      send(test, {:registered, name})
      :ok
    end)

    assert {:ok, %{grok_team_id: "77"}} = GrokBuildIntegrations.connect(account.id, user, %{"api_key" => "key_new_team"})
    assert_received {:registered, "tuist-linux"}
    assert_received {:registered, "tuist-macos"}
  end

  test "only administrators connect or disconnect", %{user: user, account: account} do
    stub_team(%{"key_admin_a" => 1})
    other = user_fixture()

    assert {:error, :forbidden} = GrokBuildIntegrations.connect(account.id, other, %{"api_key" => "key_admin_a"})
    assert {:ok, _} = GrokBuildIntegrations.connect(account.id, user, %{"api_key" => "key_admin_a"})
    assert {:error, _} = GrokBuildIntegrations.disconnect(account.id, other)
    assert GrokBuildIntegrations.get(account.id).enabled
  end

  test "refuses a key of another team while connected, and takes it after a disconnect", %{
    user: user,
    account: account
  } do
    stub_team(%{"key_first_1" => 1, "key_second" => 2})
    test = self()

    stub(Client, :register_pool, fn key, _name, 600 ->
      send(test, {:registered, key})
      :ok
    end)

    assert {:ok, _} = GrokBuildIntegrations.connect(account.id, user, %{"api_key" => "key_first_1"})

    assert {:error, :different_grok_team} =
             GrokBuildIntegrations.connect(account.id, user, %{"api_key" => "key_second"})

    # Refused before Tuist writes anything to the other team.
    refute_received {:registered, "key_second"}
    assert GrokBuildIntegrations.get(account.id).api_key == "key_first_1"

    assert {:ok, _} = GrokBuildIntegrations.disconnect(account.id, user)
    assert {:ok, connected} = GrokBuildIntegrations.connect(account.id, user, %{"api_key" => "key_second"})
    assert_received {:registered, "key_second"}
    assert connected.grok_team_id == "2"
  end

  test "one Grok Build team serves one Tuist account", %{user: user, account: account} do
    stub_team(%{"key_one_1" => 9, "key_two_2" => 9})
    other = user_fixture()

    assert {:ok, _} = GrokBuildIntegrations.connect(account.id, user, %{"api_key" => "key_one_1"})
    reject(&Client.register_pool/3)

    assert {:error, %Ecto.Changeset{errors: [grok_team_id: _]}} =
             GrokBuildIntegrations.connect(other.account.id, other, %{"api_key" => "key_two_2"})

    refute GrokBuildIntegrations.get(other.account.id)
  end

  test "disconnecting forgets the key and queues the cleanup of the sandboxes and claims of its agents", %{
    user: user,
    account: account
  } do
    stub_team(%{"key_cleanup" => 3})
    {:ok, integration} = GrokBuildIntegrations.connect(account.id, user, %{"api_key" => "key_cleanup"})

    sandbox_fixture(
      account: account,
      state: :paused,
      grok_build_integration_id: integration.id,
      grok_build_agent_id: "paused"
    )

    {:ok, _} =
      integration
      |> GrokBuildSessionWorker.new_start("starting", "tuist-#{integration.id}-aa", "tuist-macos", "t")
      |> Oban.insert()

    assert {:ok, disconnected} = GrokBuildIntegrations.disconnect(account.id, user)
    refute disconnected.enabled
    assert is_nil(disconnected.api_key)
    assert is_nil(disconnected.grok_team_id)
    assert GrokBuildIntegrations.list_enabled() == []

    assert [%{args: %{"agent_ids" => agent_ids, "api_key" => encrypted} = args}] =
             Enum.filter(all_enqueued(worker: GrokBuildSessionWorker), &(&1.args["phase"] == "cleanup"))

    assert Enum.sort(agent_ids) == ["paused", "starting"]
    assert args["integration_id"] == integration.id
    refute encrypted =~ "key_cleanup"
    assert {:ok, "key_cleanup"} = encrypted |> Base.decode64!() |> Tuist.Vault.decrypt()
  end

  test "a Grok Build agent's sandbox is not a member sandbox", %{user: user, account: account} do
    stub_team(%{"key_member" => 4})
    {:ok, integration} = GrokBuildIntegrations.connect(account.id, user, %{"api_key" => "key_member"})

    refute Sandboxes.member_sandbox?(
             sandbox_fixture(account: account, grok_build_integration_id: integration.id, grok_build_agent_id: "bc-1")
           )
  end
end
