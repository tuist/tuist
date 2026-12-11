defmodule TuistWeb.Internal.KuraUsageControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  import Ecto.Query

  alias Boruta.Oauth.Client
  alias Tuist.Accounts
  alias Tuist.ClickHouseRepo
  alias Tuist.Environment
  alias Tuist.IngestRepo
  alias Tuist.KeyValueStore.LoadLimiter
  alias Tuist.Kura.EvictionEvent
  alias Tuist.Kura.ManagedCredentials
  alias Tuist.Kura.SelfHostedClients
  alias Tuist.Kura.Server
  alias Tuist.Kura.StorageSnapshot
  alias Tuist.Kura.Usage
  alias Tuist.Kura.UsageEvent
  alias Tuist.OAuth.Clients
  alias Tuist.Repo
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.KuraFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  setup :set_mimic_from_context

  setup do
    kura_client = %Client{
      id: "00000000-0000-0000-0000-000000000001",
      secret: "kura-secret",
      confidential: true,
      supported_grant_types: ["introspect", "kura_usage"],
      token_endpoint_auth_methods: ["client_secret_basic"]
    }

    stub(Environment, :kura_control_plane_configured?, fn -> true end)
    stub(Environment, :kura_control_plane_client_id, fn -> kura_client.id end)
    stub(Environment, :kura_control_plane_client_secret, fn -> kura_client.secret end)

    stub(Clients, :get_client, fn
      "00000000-0000-0000-0000-000000000001" -> kura_client
      _ -> nil
    end)

    # Each async test represents a separate replica's admission pool.
    limiter = Module.concat(__MODULE__, "Pool#{System.unique_integer([:positive])}")
    start_supervised!({LoadLimiter, name: limiter, max_concurrency: 1, max_pending_loads: 1, load_timeout: 3_000})

    stub(Usage, :ingest_batch, fn events, evictions, snapshots, account ->
      Mimic.call_original(Usage, :ingest_batch, [events, evictions, snapshots, account, [limiter: limiter]])
    end)

    {:ok, kura_client: kura_client}
  end

  defp authorization_header(client_id, client_secret) do
    "Basic " <> Base.encode64("#{client_id}:#{client_secret}")
  end

  defp build_event(overrides \\ %{}) do
    Map.merge(
      %{
        "event_id" => "event-1",
        "tenant_id" => "acme",
        "namespace_id" => "ios",
        "node_id" => "kura-0",
        "region" => "eu-west",
        "traffic_plane" => "public",
        "direction" => "egress",
        "operation" => "download",
        "protocol" => "http",
        "artifact_kind" => "xcode",
        "bytes" => 123,
        "request_count" => 2,
        "window_start_unix_seconds" => 1_774_438_400,
        "window_seconds" => 60
      },
      overrides
    )
  end

  defp post_events(conn, events, opts \\ []) do
    payload =
      %{"schema_version" => 1, "node_id" => "kura-0", "region" => "eu-west", "events" => events}

    conn =
      case Keyword.get(opts, :authorization) do
        nil -> conn
        header -> put_req_header(conn, "authorization", header)
      end

    post(conn, "/_internal/kura/usage", payload)
  end

  test "persists usage events with account and project mapping", %{conn: conn, kura_client: client} do
    account = AccountsFixtures.organization_fixture(name: "acme").account
    project = ProjectsFixtures.project_fixture(account: account, name: "ios")

    conn =
      post_events(conn, [build_event()], authorization: authorization_header(client.id, client.secret))

    assert %{"accepted" => 1} = json_response(conn, 202)

    assert [
             %UsageEvent{
               event_id: "event-1",
               account_id: account_id,
               project_id: project_id,
               bytes: 123,
               request_count: 2
             }
           ] = ClickHouseRepo.all(UsageEvent)

    assert account_id == account.id
    assert project_id == project.id
  end

  describe "managed pod credentials (TUIST-X10-01)" do
    setup do
      stub(Environment, :kura_fleet_credential_accepted?, fn -> false end)
      :ok
    end

    test "ingests a managed pod's usage for its own account, storage telemetry and origins included", %{conn: conn} do
      account = AccountsFixtures.organization_fixture(name: "acme").account
      id = ManagedCredentials.client_id("acme")
      secret = ManagedCredentials.secret("acme")

      conn = post_events(conn, [build_event(%{"origin" => "eu-west"})], authorization: authorization_header(id, secret))

      assert %{"accepted" => 1} = json_response(conn, 202)
      assert [%UsageEvent{account_id: account_id}] = ClickHouseRepo.all(UsageEvent)
      assert account_id == account.id
    end

    test "rejects a managed pod's batch naming another account", %{conn: conn} do
      AccountsFixtures.organization_fixture(name: "acme")
      AccountsFixtures.organization_fixture(name: "victim")
      id = ManagedCredentials.client_id("acme")
      secret = ManagedCredentials.secret("acme")

      conn =
        post_events(conn, [build_event(), build_event(%{"event_id" => "forged", "tenant_id" => "victim"})],
          authorization: authorization_header(id, secret)
        )

      assert %{"error" => "tenant_mismatch"} = json_response(conn, 403)
      assert ClickHouseRepo.all(UsageEvent) == []
    end

    test "keeps a managed pod's own event ids, so a redelivered batch still dedupes", %{conn: conn} do
      account = AccountsFixtures.organization_fixture(name: "acme").account
      pod = managed_pod_host(KuraFixtures.active_server_fixture(account))
      usage_id = "#{pod}:1774438400:acme:ios:public:egress:download:http:xcode:US-IL"
      eviction_id = "evict:#{pod}:segment-1"
      snapshot_id = "snapshot:#{pod}:7"

      payload = %{
        "schema_version" => 1,
        "events" => [build_event(%{"event_id" => usage_id, "node_id" => pod})],
        "evictions" => [build_eviction(%{"event_id" => eviction_id, "node_id" => pod})],
        "storage_snapshots" => [build_snapshot(%{"event_id" => snapshot_id, "node_id" => pod})]
      }

      for request <- [conn, build_conn()] do
        response =
          request
          |> put_req_header("authorization", managed_authorization("acme"))
          |> post("/_internal/kura/usage", payload)

        assert %{"accepted" => 1} = json_response(response, 202)
      end

      assert final_rows("kura_usage_events", account.id) == [[usage_id]]
      assert final_rows("kura_eviction_events", account.id) == [[eviction_id]]
      assert final_rows("kura_storage_snapshots", account.id) == [[snapshot_id]]
    end

    test "keeps the event ids a renamed account's pod reports under its permanent tenant", %{conn: conn} do
      account = AccountsFixtures.organization_fixture(name: "acme").account
      pod = managed_pod_host(KuraFixtures.active_server_fixture(account))
      {:ok, _renamed} = Accounts.update_account(account, %{name: "acme-renamed-#{account.id}"})
      usage_id = "#{pod}:1774438400:acme:ios:public:egress:download:http:xcode"

      response =
        post_events(conn, [build_event(%{"event_id" => usage_id, "node_id" => pod})],
          authorization: managed_authorization("acme")
        )

      assert %{"accepted" => 1} = json_response(response, 202)
      assert final_rows("kura_usage_events", account.id) == [[usage_id]]
    end

    test "a managed pod cannot replace another tenant's usage or storage telemetry by reusing its event ids", %{
      conn: conn
    } do
      attacker = AccountsFixtures.organization_fixture(name: "acme").account
      KuraFixtures.active_server_fixture(attacker)
      victim = AccountsFixtures.organization_fixture().account
      victim_pod = managed_pod_host(KuraFixtures.active_server_fixture(victim))
      usage_id = "#{victim_pod}:1774438400:#{victim.name}:ios:public:egress:download:http:xcode"
      eviction_id = "evict:#{victim_pod}:segment-1"
      snapshot_id = "snapshot:#{victim_pod}:7"
      earlier = NaiveDateTime.utc_now() |> NaiveDateTime.add(-3600) |> NaiveDateTime.truncate(:second)

      # The victim's pod reported these an hour ago; readers keep the newest row per id.
      IngestRepo.insert_all(UsageEvent, [
        %{
          event_id: usage_id,
          account_id: victim.id,
          project_id: 0,
          node_id: victim_pod,
          region: "eu-west",
          traffic_plane: "public",
          direction: "egress",
          operation: "download",
          protocol: "http",
          artifact_kind: "xcode",
          bytes: 5_000_000_000,
          request_count: 1_000,
          origin: "",
          window_start: ~N[2026-03-25 12:00:00],
          window_seconds: 60,
          inserted_at: earlier
        }
      ])

      IngestRepo.insert_all(EvictionEvent, [
        %{
          event_id: eviction_id,
          account_id: victim.id,
          node_id: victim_pod,
          region: "eu-west",
          segment_id: "segment-1",
          reason: "capacity",
          evicted_at: ~N[2026-03-25 12:00:00],
          segment_created_at: ~N[2026-03-24 12:00:00],
          newest_content_at: ~N[2026-03-25 11:00:00],
          artifact_count: 12,
          bytes: 536_870_912,
          inserted_at: earlier
        }
      ])

      IngestRepo.insert_all(StorageSnapshot, [
        %{
          event_id: snapshot_id,
          account_id: victim.id,
          node_id: victim_pod,
          region: "eu-west",
          captured_at: ~N[2026-03-25 12:00:00],
          ring_budget_bytes: 26_843_545_600,
          desired_segment_count: 50,
          live_segment_count: 10,
          live_segment_bytes: 5_368_709_120,
          oldest_segment_created_at: ~N[2026-03-24 12:00:00],
          newest_content_at: ~N[2026-03-25 11:00:00],
          inserted_at: earlier
        }
      ])

      response =
        conn
        |> put_req_header("authorization", managed_authorization("acme"))
        |> post("/_internal/kura/usage", %{
          "schema_version" => 1,
          "events" => [
            build_event(%{"event_id" => usage_id, "node_id" => victim_pod, "bytes" => 0, "request_count" => 0})
          ],
          "evictions" => [build_eviction(%{"event_id" => eviction_id, "node_id" => victim_pod, "bytes" => 0})],
          "storage_snapshots" => [
            build_snapshot(%{"event_id" => snapshot_id, "node_id" => victim_pod, "live_segment_bytes" => 0})
          ]
        })

      assert %{"accepted" => 1} = json_response(response, 202)

      assert final_rows("kura_usage_events", victim.id) == [[usage_id]]
      assert final_rows("kura_eviction_events", victim.id) == [[eviction_id]]
      assert final_rows("kura_storage_snapshots", victim.id) == [[snapshot_id]]
      assert final_rows("kura_usage_events", attacker.id) == [["managed:#{attacker.id}:#{usage_id}"]]
      assert final_rows("kura_eviction_events", attacker.id) == [["managed:#{attacker.id}:#{eviction_id}"]]
      assert final_rows("kura_storage_snapshots", attacker.id) == [["managed:#{attacker.id}:#{snapshot_id}"]]
    end

    test "does not trust an instance name another account also holds from before names were unique", %{conn: conn} do
      attacker = AccountsFixtures.organization_fixture(name: "acme").account
      KuraFixtures.active_server_fixture(attacker)
      shared = KuraFixtures.active_server_fixture(AccountsFixtures.organization_fixture().account)

      Repo.insert!(%Server{
        account_id: attacker.id,
        region: shared.region,
        status: :destroyed,
        provisioner_node_ref: shared.provisioner_node_ref
      })

      eviction_id = "evict:#{managed_pod_host(shared)}:segment-1"

      response =
        conn
        |> put_req_header("authorization", managed_authorization("acme"))
        |> post("/_internal/kura/usage", %{
          "schema_version" => 1,
          "events" => [],
          "evictions" => [build_eviction(%{"event_id" => eviction_id, "node_id" => managed_pod_host(shared)})],
          "storage_snapshots" => []
        })

      assert %{"accepted" => 0} = json_response(response, 202)
      assert final_rows("kura_eviction_events", attacker.id) == [["managed:#{attacker.id}:#{eviction_id}"]]
    end

    test "rejects the deployment-wide credential once it is no longer accepted", %{conn: conn, kura_client: client} do
      AccountsFixtures.organization_fixture(name: "victim")

      conn =
        post_events(conn, [build_event(%{"tenant_id" => "victim"})],
          authorization: authorization_header(client.id, client.secret)
        )

      assert %{"error" => "unauthorized"} = json_response(conn, 401)
      assert ClickHouseRepo.all(UsageEvent) == []
    end
  end

  test "rejects missing credentials", %{conn: conn} do
    conn = post_events(conn, [])

    assert %{"error" => "unauthorized"} = json_response(conn, 401)
  end

  test "rejects wrong client_secret", %{conn: conn, kura_client: client} do
    conn = post_events(conn, [], authorization: authorization_header(client.id, "wrong-secret"))

    assert %{"error" => "unauthorized"} = json_response(conn, 401)
  end

  test "rejects unknown client_id", %{conn: conn} do
    conn = post_events(conn, [], authorization: authorization_header("not-kura", "kura-secret"))

    assert %{"error" => "unauthorized"} = json_response(conn, 401)
  end

  test "rejects when Kura control plane is not configured", %{conn: conn, kura_client: client} do
    stub(Environment, :kura_control_plane_configured?, fn -> false end)

    conn = post_events(conn, [], authorization: authorization_header(client.id, client.secret))

    assert %{"error" => "unauthorized"} = json_response(conn, 401)
  end

  test "rejects malformed payload", %{conn: conn, kura_client: client} do
    conn =
      conn
      |> put_req_header("authorization", authorization_header(client.id, client.secret))
      |> post("/_internal/kura/usage", %{"schema_version" => 2})

    assert %{"error" => "invalid_payload"} = json_response(conn, 400)
  end

  # A managed pod's node id: the host of the KURA_NODE_URL the kura-controller
  # renders, `<instance>-<ordinal>.<instance>-headless.<namespace>.svc.cluster.local`.
  defp managed_pod_host(%{provisioner_node_ref: instance}),
    do: "#{instance}-0.#{instance}-headless.kura.svc.cluster.local"

  defp managed_authorization(tenant),
    do: authorization_header(ManagedCredentials.client_id(tenant), ManagedCredentials.secret(tenant))

  defp final_rows(table, account_id) do
    ClickHouseRepo.query!(
      "SELECT event_id FROM #{table} FINAL WHERE account_id = {account_id:Int64} ORDER BY event_id",
      %{"account_id" => account_id}
    ).rows
  end

  defp build_eviction(overrides) do
    Map.merge(
      %{
        "event_id" => "evict-ctrl-#{System.unique_integer([:positive])}",
        "tenant_id" => "acme",
        "node_id" => "kura-0",
        "region" => "eu-west",
        "segment_id" => "segment-1",
        "reason" => "capacity",
        "evicted_at_unix_ms" => 1_774_438_400_000,
        "segment_created_at_unix_ms" => 1_774_338_400_000,
        "newest_content_at_unix_ms" => 1_774_388_400_000,
        "artifact_count" => 12,
        "bytes" => 536_870_912
      },
      overrides
    )
  end

  defp build_snapshot(overrides) do
    Map.merge(
      %{
        "event_id" => "snapshot-ctrl-#{System.unique_integer([:positive])}",
        "tenant_id" => "acme",
        "node_id" => "kura-0",
        "region" => "eu-west",
        "captured_at_unix_ms" => 1_774_438_400_000,
        "ring_budget_bytes" => 26_843_545_600,
        "desired_segment_count" => 50,
        "live_segment_count" => 10,
        "live_segment_bytes" => 5_368_709_120,
        "oldest_segment_created_at_unix_ms" => 1_774_338_400_000,
        "newest_content_at_unix_ms" => 1_774_388_400_000
      },
      overrides
    )
  end

  test "persists storage telemetry attached to the batch", %{conn: conn, kura_client: client} do
    account = AccountsFixtures.organization_fixture().account
    eviction = build_eviction(%{"tenant_id" => account.name})
    snapshot = build_snapshot(%{"tenant_id" => account.name})

    conn =
      conn
      |> put_req_header("authorization", authorization_header(client.id, client.secret))
      |> post("/_internal/kura/usage", %{
        "schema_version" => 1,
        "node_id" => "kura-0",
        "region" => "eu-west",
        "events" => [],
        "evictions" => [eviction],
        "storage_snapshots" => [snapshot]
      })

    assert %{"accepted" => 0} = json_response(conn, 202)

    eviction_row =
      ClickHouseRepo.one(from(e in EvictionEvent, where: e.event_id == ^eviction["event_id"]))

    assert eviction_row.account_id == account.id
    assert eviction_row.bytes == 536_870_912

    snapshot_row =
      ClickHouseRepo.one(from(s in StorageSnapshot, where: s.event_id == ^snapshot["event_id"]))

    assert snapshot_row.account_id == account.id
    assert snapshot_row.ring_budget_bytes == 26_843_545_600
  end

  test "a partial ClickHouse failure returns 503 and a full replay does not inflate usage", %{
    conn: conn,
    kura_client: client
  } do
    account = AccountsFixtures.organization_fixture().account
    event = build_event(%{"tenant_id" => account.name, "window_start_unix_seconds" => System.system_time(:second) - 60})

    payload = %{
      "schema_version" => 1,
      "events" => [event],
      "evictions" => [build_eviction(%{"tenant_id" => account.name})],
      "storage_snapshots" => [build_snapshot(%{"tenant_id" => account.name})]
    }

    stub(IngestRepo, :insert_all, fn
      StorageSnapshot, _rows, _opts -> raise DBConnection.ConnectionError, "unavailable"
      schema, rows, opts -> Mimic.call_original(IngestRepo, :insert_all, [schema, rows, opts])
    end)

    failed =
      conn
      |> put_req_header("authorization", authorization_header(client.id, client.secret))
      |> post("/_internal/kura/usage", payload)

    assert %{"error" => "ingestion_unavailable"} = json_response(failed, 503)
    assert get_resp_header(failed, "retry-after") == ["1"]
    assert [_] = ClickHouseRepo.all(UsageEvent)
    assert [_] = ClickHouseRepo.all(EvictionEvent)
    assert ClickHouseRepo.all(StorageSnapshot) == []

    stub(IngestRepo, :insert_all, fn schema, rows, opts ->
      Mimic.call_original(IngestRepo, :insert_all, [schema, rows, opts])
    end)

    recovered =
      conn
      |> put_req_header("authorization", authorization_header(client.id, client.secret))
      |> post("/_internal/kura/usage", payload)

    assert %{"accepted" => 1} = json_response(recovered, 202)
    assert Usage.recent_request_counts_by_account([account.id]) == %{account.id => 2}
    assert [_] = ClickHouseRepo.all(StorageSnapshot)
  end

  test "storage telemetry from a self-hosted credential is discarded, not persisted", %{conn: conn} do
    account = AccountsFixtures.organization_fixture().account
    stub(SelfHostedClients, :verify, fn "self-hosted-client", "self-hosted-secret" -> {:ok, account} end)
    eviction = build_eviction(%{"tenant_id" => account.name})
    snapshot = build_snapshot(%{"tenant_id" => account.name})

    conn =
      conn
      |> put_req_header("authorization", authorization_header("self-hosted-client", "self-hosted-secret"))
      |> post("/_internal/kura/usage", %{
        "schema_version" => 1,
        "node_id" => "kura-0",
        "region" => "eu-west",
        "events" => [build_event(%{"tenant_id" => account.name, "event_id" => "self-hosted-usage-#{account.id}"})],
        "evictions" => [eviction],
        "storage_snapshots" => [snapshot]
      })

    # Usage still meters, but the storage arrays never reach ClickHouse:
    # their fields are customer-controlled while claim sizing reads the
    # tables as trusted managed-node signal.
    assert %{"accepted" => 1} = json_response(conn, 202)

    assert ClickHouseRepo.one(from(e in EvictionEvent, where: e.event_id == ^eviction["event_id"])) == nil

    assert ClickHouseRepo.one(from(s in StorageSnapshot, where: s.event_id == ^snapshot["event_id"])) == nil
  end

  test "self-hosted usage retains attribution across a rename", %{conn: conn} do
    account = AccountsFixtures.organization_fixture().account
    {:ok, middle} = Accounts.update_account(account, %{name: "middle-#{account.id}"})
    tenant = middle.name
    {:ok, renamed} = Accounts.update_account(middle, %{name: "renamed-#{account.id}"})
    stub(SelfHostedClients, :verify, fn "self-hosted-client", "self-hosted-secret" -> {:ok, renamed} end)
    event_id = "renamed-usage-#{account.id}"

    response =
      post_events(conn, [build_event(%{"tenant_id" => tenant, "event_id" => event_id})],
        authorization: authorization_header("self-hosted-client", "self-hosted-secret")
      )

    assert %{"accepted" => 1} = json_response(response, 202)
    stored_id = "self-hosted:#{account.id}:#{event_id}"
    assert ClickHouseRepo.one(from e in UsageEvent, where: e.event_id == ^stored_id, select: e.account_id) == account.id
  end

  test "a self-hosted node's usage lands on its credential's account whatever the casing of its tenant", %{conn: conn} do
    account = AccountsFixtures.organization_fixture(name: "Acme-#{System.unique_integer([:positive])}").account
    stub(SelfHostedClients, :verify, fn "self-hosted-client", "self-hosted-secret" -> {:ok, account} end)
    event_id = "self-hosted-mixed-case-#{account.id}"

    conn =
      post_events(
        conn,
        [build_event(%{"event_id" => event_id, "tenant_id" => String.downcase(account.name)})],
        authorization: authorization_header("self-hosted-client", "self-hosted-secret")
      )

    assert %{"accepted" => 1} = json_response(conn, 202)

    stored_id = "self-hosted:#{account.id}:#{event_id}"

    assert [%UsageEvent{account_id: account_id}] =
             ClickHouseRepo.all(from(e in UsageEvent, where: e.event_id == ^stored_id))

    assert account_id == account.id
  end

  test "a self-hosted credential cannot replace another tenant's usage by reusing its event id (TUIST-X8-03)" do
    victim = AccountsFixtures.organization_fixture().account
    attacker = AccountsFixtures.organization_fixture().account
    stub(SelfHostedClients, :verify, fn "self-hosted-client", "self-hosted-secret" -> {:ok, attacker} end)
    window_start = DateTime.utc_now() |> DateTime.add(-3600) |> DateTime.to_unix()
    event_id = "kura-0:#{window_start}:#{victim.name}:ios:public:egress:download:http:xcode"

    victim_event =
      build_event(%{"event_id" => event_id, "tenant_id" => victim.name, "window_start_unix_seconds" => window_start})

    # The victim's managed node reported this window earlier: readers keep the
    # newest row per event id.
    IngestRepo.insert_all(UsageEvent, [
      %{
        event_id: event_id,
        account_id: victim.id,
        project_id: 0,
        node_id: "kura-0",
        region: "eu-west",
        traffic_plane: "public",
        direction: "egress",
        operation: "download",
        protocol: "http",
        artifact_kind: "xcode",
        bytes: 5_000_000_000,
        request_count: 1_000,
        origin: "",
        window_start: window_start |> DateTime.from_unix!() |> DateTime.to_naive(),
        window_seconds: 60,
        inserted_at: NaiveDateTime.utc_now() |> NaiveDateTime.add(-3600) |> NaiveDateTime.truncate(:second)
      }
    ])

    forged =
      post_events(
        build_conn(),
        [Map.merge(victim_event, %{"tenant_id" => attacker.name, "bytes" => 0, "request_count" => 0})],
        authorization: authorization_header("self-hosted-client", "self-hosted-secret")
      )

    assert %{"accepted" => 1} = json_response(forged, 202)

    date = window_start |> DateTime.from_unix!() |> DateTime.to_date()

    assert [%{hit_count: 1_000}] =
             Enum.filter(Tuist.Kura.StorageTelemetry.hit_day_aggregates([date]), &(&1.account_id == victim.id))

    period_start = DateTime.from_unix!(window_start - 60)
    period_end = DateTime.from_unix!(window_start + 60)

    assert [%{bytes: 5_000_000_000, requests: 1_000}] =
             Tuist.Billing.UsageMeters.cache_downloads(victim.id, period_start, period_end)

    # A merge keeps one row per event id, whatever account the readers filter
    # on, so the victim's row must survive one.
    assert %{rows: [[1_000]]} =
             ClickHouseRepo.query!(
               "SELECT sum(request_count) FROM kura_usage_events FINAL WHERE account_id = {account_id:Int64}",
               %{"account_id" => victim.id}
             )
  end

  test "a self-hosted credential cannot attribute storage telemetry to another tenant", %{conn: conn} do
    account = AccountsFixtures.organization_fixture().account
    stub(SelfHostedClients, :verify, fn "self-hosted-client", "self-hosted-secret" -> {:ok, account} end)

    conn =
      conn
      |> put_req_header("authorization", authorization_header("self-hosted-client", "self-hosted-secret"))
      |> post("/_internal/kura/usage", %{
        "schema_version" => 1,
        "node_id" => "kura-0",
        "region" => "eu-west",
        "events" => [],
        "evictions" => [build_eviction(%{"tenant_id" => "someone-else"})]
      })

    assert %{"error" => "tenant_mismatch"} = json_response(conn, 403)
  end

  test "rejects a non-list evictions payload", %{conn: conn, kura_client: client} do
    conn =
      conn
      |> put_req_header("authorization", authorization_header(client.id, client.secret))
      |> post("/_internal/kura/usage", %{
        "schema_version" => 1,
        "events" => [],
        "evictions" => "not-a-list"
      })

    assert %{"error" => "invalid_payload"} = json_response(conn, 400)
  end
end
