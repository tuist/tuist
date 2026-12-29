defmodule TuistWeb.AmpOrbsControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  import TuistTestSupport.Fixtures.AccountsFixtures

  alias Tuist.Kubernetes.Client
  alias Tuist.Sandboxes.AmpIntegrations
  alias Tuist.Sandboxes.AmpRuntime
  alias Tuist.Sandboxes.Concurrency
  alias Tuist.Sandboxes.Sandbox
  alias TuistTestSupport.Fixtures.SandboxesFixtures

  setup do
    user = user_fixture()
    stub(Tuist.FeatureFlags, :sandboxes_enabled?, fn _ -> true end)
    {:ok, integration} = AmpIntegrations.connect(user.account.id, user, "aop_live_#{Ecto.UUID.generate()}")
    %{user: user, integration: integration}
  end

  defp request(conn, attrs \\ %{"operation" => "pause"}) do
    conn |> put_req_header("authorization", "Bearer workload") |> post("/api/internal/amp-orbs/amp-thread", attrs)
  end

  defp identity(integration, namespace \\ "tuist-amp-orbs") do
    stub(Client, :create_amp_provider_token_review, fn "workload" ->
      {:ok, %{namespace: namespace, name: AmpRuntime.name(integration), uid: "sa-id"}}
    end)
  end

  test "a forged account parameter never changes the authenticated account", %{conn: conn, integration: integration} do
    identity(integration)
    other = user_fixture()

    sandbox =
      SandboxesFixtures.sandbox_fixture(
        account: other.account,
        amp_orb_id: "amp-thread",
        state: :paused
      )

    assert response(
             request(conn, %{
               "operation" => "delete",
               "account_id" => other.account.id,
               "account_handle" => other.account.name
             }),
             204
           ) == ""

    assert Tuist.Repo.get!(Sandbox, sandbox.id).state == :paused
  end

  test "reports account resource exhaustion separately from fleet capacity", %{
    conn: conn,
    integration: integration,
    user: user
  } do
    identity(integration)

    {:ok, _} =
      Concurrency.update_limits(user.account, %{sandbox_vcpus_limit: 2, sandbox_memory_gb_limit: 4})

    SandboxesFixtures.sandbox_fixture(account: user.account)

    assert response(request(conn, %{"operation" => "spawn", "orb_token" => "orb-fixture"}), 429) ==
             "Account sandbox CPU or memory limit reached"
  end

  test "fails a pause whose snapshot cannot be saved, so Amp records none", %{
    conn: conn,
    integration: integration,
    user: user
  } do
    identity(integration)

    SandboxesFixtures.sandbox_fixture(
      account: user.account,
      amp_orb_id: "amp-thread",
      amp_integration_id: integration.id,
      state: :archived,
      node_name: nil
    )

    result = request(conn, %{"operation" => "pause", "snapshot_id" => "proj-1"})

    assert response(result, 503)
    assert get_resp_header(result, "x-tuist-orb-refusal") == ["snapshot-not-saved"]
    assert get_resp_header(result, "x-tuist-orb-retry") == []
  end

  test "refuses a pause during a restore with its own reason, not as retryable admission", %{
    conn: conn,
    integration: integration
  } do
    identity(integration)
    expect(Tuist.Sandboxes, :dispatch_amp_orb, fn _, _, _ -> {:error, :restoring} end)

    result = request(conn, %{"operation" => "pause"})

    assert response(result, 503)
    assert get_resp_header(result, "x-tuist-orb-refusal") == ["restoring"]
    assert get_resp_header(result, "x-tuist-orb-retry") == []
  end

  test "requires workload authentication", %{conn: conn} do
    stub(Client, :create_amp_provider_token_review, fn _ -> {:error, :unauthenticated} end)
    assert response(request(conn), 401)
  end

  test "marks only explicit admission refusals as retryable", %{conn: conn, integration: integration} do
    identity(integration)

    for {reason, status, hint} <- [
          {:no_capacity, 503, ["admission"]},
          {{:host_busy, :ci}, 503, ["admission"]},
          {:not_connected, 503, ["admission"]},
          {:sandbox_concurrency_limit, 429, ["admission"]},
          {:sandbox_account_busy, 409, ["admission"]},
          {:locked, 409, ["admission"]},
          {:orb_bootstrap_failed, 503, []},
          {:timeout, 503, []},
          {:node_disconnected, 503, []},
          {:unauthorized, 403, []}
        ] do
      expect(Tuist.Sandboxes, :dispatch_amp_orb, fn _, _, _ -> {:error, reason} end)
      result = request(conn, %{"operation" => "spawn", "orb_token" => "orb-fixture"})
      assert response(result, status)
      assert get_resp_header(result, "x-tuist-orb-retry") == hint
    end
  end

  test "rejects another namespace", %{conn: conn, integration: integration} do
    identity(integration, "another-environment")
    assert response(request(conn), 401)
  end

  test "pause is authorized for the verified provider without an account parameter", %{
    conn: conn,
    integration: integration
  } do
    identity(integration)
    assert response(request(conn), 204) == ""
  end

  test "disconnect and rotation revoke earlier identities", %{conn: conn, integration: integration, user: user} do
    identity(integration)
    assert {:ok, _} = AmpIntegrations.connect(user.account.id, user, "aop_live_rotated")
    assert response(request(conn), 403)
    {:ok, latest} = AmpIntegrations.connect(user.account.id, user, "aop_live_latest")
    identity(latest)
    assert {:ok, _} = AmpIntegrations.disconnect(user.account.id, user)
    assert response(request(Phoenix.ConnTest.build_conn()), 403)
  end

  test "flag denial prevents new work and permits cleanup", %{conn: conn, integration: integration} do
    identity(integration)
    stub(Tuist.FeatureFlags, :sandboxes_enabled?, fn _ -> false end)
    assert response(request(conn, %{"operation" => "spawn", "orb_token" => "orb-fixture"}), 403)
    assert response(request(Phoenix.ConnTest.build_conn()), 204) == ""
  end

  test "rejects missing guest credentials before dispatch", %{conn: conn, integration: integration} do
    identity(integration)
    assert response(request(conn, %{"operation" => "spawn"}), 400)
  end

  test "spawns take the platform and shape of their orb type; threads without one get Linux", %{
    conn: conn,
    integration: integration
  } do
    identity(integration)
    parent = self()

    stub(Tuist.Sandboxes, :dispatch_amp_orb, fn _account, _orb_id, attrs ->
      send(parent, {:shape, Map.take(attrs, [:platform, :template, :vcpus, :memory_mb])})
      {:ok, nil}
    end)

    request(conn, %{"operation" => "spawn", "orb_token" => "orb-fixture", "orb_type" => "macos"})
    assert_received {:shape, %{platform: :darwin, template: "macos", vcpus: 8, memory_mb: 8192}}

    request(conn, %{"operation" => "spawn", "orb_token" => "orb-fixture", "orb_type" => "linux-small"})
    assert_received {:shape, %{platform: :linux, template: "default", vcpus: 2, memory_mb: 4096}}

    request(conn, %{"operation" => "spawn", "orb_token" => "orb-fixture", "template" => "macos", "vcpus" => 8})
    assert_received {:shape, %{platform: :linux, template: "default", vcpus: 4, memory_mb: 8192}}
  end

  test "a macOS Orb of an account with only Linux open is refused for good, without a sandbox", %{
    conn: conn,
    integration: integration,
    user: user
  } do
    identity(integration)
    stub(Tuist.FeatureFlags, :sandbox_platform_enabled?, fn _account, platform -> platform == :linux end)

    result = request(conn, %{"operation" => "spawn", "orb_token" => "orb-fixture", "orb_type" => "macos"})

    assert response(result, 403) == "macOS Orbs are not enabled for this account"
    assert get_resp_header(result, "x-tuist-orb-refusal") == ["platform-not-enabled"]
    assert get_resp_header(result, "x-tuist-orb-retry") == []
    assert Tuist.Sandboxes.list_sandboxes(user.account) == []
  end

  test "an unknown orb type is refused before dispatch", %{conn: conn, integration: integration} do
    identity(integration)
    reject(&Tuist.Sandboxes.dispatch_amp_orb/3)

    conn = request(conn, %{"operation" => "spawn", "orb_token" => "orb-fixture", "orb_type" => "gpu"})

    assert response(conn, 400) == "Unknown orb type"
    assert get_resp_header(conn, "x-tuist-orb-refusal") == ["unknown-orb-type"]
  end

  test "failed dispatch retains the sandbox identity and recovery state", %{
    conn: conn,
    integration: integration,
    user: user
  } do
    identity(integration)

    expect(Tuist.Sandboxes, :dispatch_amp_orb, fn account, orb_id, attrs ->
      assert account.id == user.account.id

      SandboxesFixtures.sandbox_fixture(
        account: account,
        amp_orb_id: orb_id,
        amp_integration_id: attrs.amp_integration_id,
        state: :error,
        node_name: "node-with-preserved-disk"
      )

      {:error, :orb_bootstrap_failed}
    end)

    assert response(request(conn, %{"operation" => "spawn", "orb_token" => "guest-fixture"}), 503)

    assert %{state: :error, node_name: "node-with-preserved-disk"} =
             Tuist.Repo.get_by!(Sandbox, account_id: user.account.id, amp_orb_id: "amp-thread")
  end

  test "a slow operation on one Orb only refuses that Orb's concurrent jobs", %{
    integration: integration,
    user: user
  } do
    identity(integration)
    parent = self()

    SandboxesFixtures.sandbox_fixture(
      account: user.account,
      amp_orb_id: "amp-slow",
      amp_integration_id: integration.id,
      state: :paused
    )

    stub(Tuist.Sandboxes, :delete, fn sandbox ->
      send(parent, {:deleting, self()})

      receive do
        :release -> {:ok, sandbox}
      after
        5_000 -> {:error, :timeout}
      end
    end)

    slow_delete = fn ->
      build_conn()
      |> put_req_header("authorization", "Bearer workload")
      |> post("/api/internal/amp-orbs/amp-slow", %{"operation" => "delete"})
    end

    task = Task.async(slow_delete)
    assert_receive {:deleting, deleting}, 5_000

    try do
      assert response(request(build_conn()), 204)
      assert response(slow_delete.(), 409)
    after
      send(deleting, :release)
    end

    assert response(Task.await(task), 204)
  end
end
