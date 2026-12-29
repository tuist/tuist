defmodule TuistWeb.Internal.KuraActivationControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  alias Tuist.Accounts
  alias Tuist.Cache
  alias Tuist.Environment
  alias Tuist.Kura.Demand
  alias Tuist.Kura.PlacerRegions
  alias Tuist.Kura.Registrations
  alias Tuist.Kura.StableEndpoint
  alias Tuist.Kura.Workers.ProvisionOnDemandWorker
  alias Tuist.Repo
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.KuraFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  setup :set_mimic_from_context

  setup do
    stub(Environment, :tuist_hosted?, fn -> true end)
    stub(Environment, :env, fn -> :prod end)
    stub(Demand, :instance_expected?, fn _ -> true end)
    user = AccountsFixtures.user_fixture(preload: [:account])
    project = ProjectsFixtures.project_fixture(account_id: user.account.id)
    {:ok, token, _claims} = Cache.issue_cache_token(project)
    %{user: user, account: user.account, project: project, token: token}
  end

  defp activate(conn, host, token) do
    conn
    |> put_req_header("authorization", "Bearer #{token}")
    |> put_req_header("x-tuist-cache-activation-billing", "1")
    |> post("/_internal/kura/activate", %{host: host})
  end

  test "the first cache request queues provisioning immediately", %{conn: conn, account: account, token: token} do
    conn = activate(conn, "#{account.name}.cache.tuist.dev", token)
    assert json_response(conn, 202) == %{"status" => "provisioning"}
    assert get_resp_header(conn, "cache-control") == ["no-store"]
    assert_enqueued(worker: ProvisionOnDemandWorker, args: %{account_id: account.id, traffic: true})
  end

  test "a token issued before the organization was deleted provisions nothing", %{
    conn: conn,
    account: account,
    token: token
  } do
    {:ok, organization} = Accounts.get_organization_by_id(account.organization_id)
    Accounts.delete_organization!(organization)

    assert conn |> activate("#{account.name}.cache.tuist.dev", token) |> json_response(403)
    refute_enqueued(worker: ProvisionOnDemandWorker)
  end

  test "an admitted cache request counts as traffic", %{conn: conn, account: account, token: token} do
    expect(Demand, :record, fn id, _origin, opts ->
      assert id == account.id
      assert opts[:traffic]
      :ok
    end)

    assert conn |> activate("#{account.name}.cache.tuist.dev", token) |> json_response(202)
  end

  test "an archived account wakes without retaining a cache pod", %{conn: conn, account: account, token: token} do
    server = ready_server(account)
    server |> Ecto.Changeset.change(status: :archived, url: nil) |> Repo.update!()
    assert conn |> activate("#{account.name}.cache.tuist.dev", token) |> json_response(202)
    assert_enqueued(worker: ProvisionOnDemandWorker, args: %{account_id: account.id})
  end

  test "serving accounts return a regional URL, never the stable hostname", %{conn: conn, account: account, token: token} do
    server = ready_server(account)
    assert conn |> activate("#{account.name}.cache.tuist.dev", token) |> json_response(200) == %{"endpoint" => server.url}
    refute_enqueued(worker: ProvisionOnDemandWorker)
  end

  test "a serving account without placement rows can leave the wildcard gateway", %{
    conn: conn,
    account: account,
    token: token
  } do
    server = ready_server(account)
    :ok = PlacerRegions.remove(account, server.region)
    assert PlacerRegions.all_for(account) == []

    assert conn |> activate("#{account.name}.cache.tuist.dev", token) |> json_response(200) == %{"endpoint" => server.url}
    assert PlacerRegions.all_for(account) == []
    refute_enqueued(worker: ProvisionOnDemandWorker)
  end

  test "an archived account without placement rows becomes routable after activation", %{
    conn: conn,
    account: account,
    token: token
  } do
    server = ready_server(account)
    :ok = PlacerRegions.remove(account, server.region)
    server |> Ecto.Changeset.change(status: :archived, url: nil, stable_endpoint: nil) |> Repo.update!()
    assert conn |> activate("#{account.name}.cache.tuist.dev", token) |> json_response(202)
    assert_enqueued(worker: ProvisionOnDemandWorker, args: %{account_id: account.id})

    active =
      Tuist.Kura.Server
      |> Repo.get!(server.id)
      |> Ecto.Changeset.change(status: :active, url: server.url)
      |> Repo.update!()

    assert conn |> activate("#{account.name}.cache.tuist.dev", token) |> json_response(202)
    active |> Ecto.Changeset.change(stable_endpoint: server.stable_endpoint) |> Repo.update!()
    assert conn |> activate("#{account.name}.cache.tuist.dev", token) |> json_response(200) == %{"endpoint" => server.url}
    assert PlacerRegions.all_for(account) == []
  end

  test "retiring placement never falls back to a live instance", %{conn: conn, account: account, token: token} do
    server = ready_server(account)
    {:ok, _} = PlacerRegions.mark_retiring(account, server.region)
    assert conn |> activate("#{account.name}.cache.tuist.dev", token) |> json_response(202)
    refute_enqueued(worker: ProvisionOnDemandWorker)
  end

  test "ordinary credentials and exchanged cache credentials both work", %{conn: conn, account: account, user: user} do
    server = ready_server(account)
    {:ok, token, _} = Tuist.Authentication.encode_and_sign(user)
    assert conn |> activate("#{account.name}.cache.tuist.dev", token) |> json_response(200) == %{"endpoint" => server.url}
  end

  test "foreign, invalid and expired credentials cannot start capacity", %{conn: conn, account: account, project: project} do
    other = ProjectsFixtures.project_fixture()
    {:ok, foreign, _} = Cache.issue_cache_token(other)
    {:ok, expired, _} = Cache.issue_cache_token(project, ttl: -60)
    reject(Demand, :record, 3)

    for {token, status} <- [{foreign, 403}, {expired, 401}, {"invalid", 401}] do
      assert conn |> activate("#{account.name}.cache.tuist.dev", token) |> json_response(status)
    end

    refute_enqueued(worker: ProvisionOnDemandWorker)
  end

  test "raw account tokens must carry a cache scope", %{conn: conn, account: account, project: project} do
    {:ok, {_record, token}} =
      Accounts.create_account_token(%{
        account: account,
        name: "cache-reader",
        scopes: ["project:cache:read"],
        project_ids: [project.id]
      })

    assert conn |> activate("#{account.name}.cache.tuist.dev", token) |> json_response(202)
    assert_enqueued(worker: ProvisionOnDemandWorker, args: %{account_id: account.id})

    subject = %Tuist.Accounts.AuthenticatedAccount{account: account, scopes: [], all_projects: true}
    {:ok, empty_token, _} = Cache.issue_cache_token(subject)
    reject(Demand, :record, 3)
    assert conn |> activate("#{account.name}.cache.tuist.dev", empty_token) |> json_response(403)
  end

  test "missing authorization cannot start capacity", %{conn: conn, account: account} do
    assert conn |> post("/_internal/kura/activate", %{host: "#{account.name}.cache.tuist.dev"}) |> json_response(401)
    refute_enqueued(worker: ProvisionOnDemandWorker)
  end

  test "environment suffixes cannot activate a different environment", %{conn: conn, account: account, token: token} do
    for host <- [
          "#{account.name}-canary.cache.tuist.dev",
          "#{account.name}-staging.cache.tuist.dev",
          "#{account.name}.cache.tuist.dev.evil"
        ] do
      assert conn |> activate(host, token) |> json_response(403)
    end

    refute_enqueued(worker: ProvisionOnDemandWorker)
    stub(Environment, :env, fn -> :stag end)
    assert conn |> activate("#{account.name}-staging.cache.tuist.dev", token) |> json_response(202)
  end

  test "retained client aliases resolve but expired aliases do not", %{conn: conn, account: account, user: user} do
    {:ok, renamed} = Accounts.update_account(account, %{name: "renamed-#{account.id}"})
    user = Repo.preload(user, :account, force: true)
    project = ProjectsFixtures.project_fixture(account_id: account.id)
    {:ok, token, _} = Cache.issue_cache_token(project)
    server = ready_server(renamed)
    assert conn |> activate("#{account.name}.cache.tuist.dev", token) |> json_response(200) == %{"endpoint" => server.url}

    renamed |> Ecto.Changeset.change(current_month_cache_egress_megabytes: 100_001) |> Repo.update!()
    project = Repo.preload(project, :account, force: true)
    {:ok, token, _} = Cache.issue_cache_token(project)
    assert conn |> activate("#{account.name}.cache.tuist.dev", token) |> json_response(402)
    assert conn |> activate("#{renamed.name}.cache.tuist.dev", token) |> json_response(402)

    stub(Tuist.Kura.Identity, :client_handles, fn _ -> [user.account.name] end)
    assert conn |> activate("#{account.name}.cache.tuist.dev", token) |> json_response(403)
  end

  test "billing blocks provisioning even with an earlier valid token", %{conn: conn, account: account, token: token} do
    stub(Tuist.Billing, :cache_access_blocked?, fn _ -> true end)
    assert conn |> activate("#{account.name}.cache.tuist.dev", token) |> json_response(402)
    refute_enqueued(worker: ProvisionOnDemandWorker)
  end

  test "legacy gateways retain a terminal forbidden refusal", %{conn: conn, account: account, token: token} do
    stub(Tuist.Billing, :cache_access_blocked?, fn _ -> true end)

    for capability <- [nil, "2"] do
      request = put_req_header(conn, "authorization", "Bearer #{token}")
      request = if capability, do: put_req_header(request, "x-tuist-cache-activation-billing", capability), else: request
      response = post(request, "/_internal/kura/activate", %{host: "#{account.name}.cache.tuist.dev"})
      assert json_response(response, 403) == %{"error" => "forbidden"}
    end

    refute_enqueued(worker: ProvisionOnDemandWorker)
    refute Demand.lifecycle_managed?(account)
  end

  test "exhausted accounts return payment required for ordinary and exchanged credentials", %{
    conn: conn,
    account: account,
    user: user,
    project: project,
    token: earlier_token
  } do
    account |> Ecto.Changeset.change(current_month_cache_egress_megabytes: 100_001) |> Repo.update!()
    project = Repo.preload(project, :account, force: true)
    {:ok, cache_token, _} = Cache.issue_cache_token(project)
    {:ok, user_token, _} = Tuist.Authentication.encode_and_sign(user)
    project_token = Tuist.Projects.create_project_token(project)

    {:ok, {_record, account_token}} =
      Accounts.create_account_token(%{
        account: account,
        name: "exhausted-cache-reader",
        scopes: ["project:cache:read"],
        project_ids: [project.id]
      })

    for token <- [earlier_token, cache_token, user_token, account_token, project_token] do
      conn = activate(conn, "#{account.name}.cache.tuist.dev", token)
      assert json_response(conn, 402) == %{"error" => "payment_required"}
      assert get_resp_header(conn, "cache-control") == ["no-store"]
    end

    refute_enqueued(worker: ProvisionOnDemandWorker)
    refute Demand.lifecycle_managed?(account)
  end

  test "billing refusals cannot disclose a foreign tenant or authorize a stale empty-grant token", %{
    conn: conn,
    account: account,
    project: project
  } do
    account |> Ecto.Changeset.change(current_month_cache_egress_megabytes: 100_001) |> Repo.update!()
    project = Repo.preload(project, :account, force: true)
    {:ok, refused_token, claims} = Cache.issue_cache_token(project)

    {:ok, legacy_token, _} =
      Tuist.Guardian.encode_and_sign(project, Map.take(claims, ["cache_grants"]), token_type: "cache")

    {:ok, expired_token, _} = Cache.issue_cache_token(project, ttl: -60)
    other = ProjectsFixtures.project_fixture()
    {:ok, foreign_token, _} = Cache.issue_cache_token(other)

    assert conn |> activate("#{other.account.name}.cache.tuist.dev", refused_token) |> json_response(403)
    assert conn |> activate("#{account.name}.cache.tuist.dev", foreign_token) |> json_response(403)
    assert conn |> activate("#{account.name}.cache.tuist.dev", legacy_token) |> json_response(403)
    assert conn |> activate("#{account.name}.cache.tuist.dev", expired_token) |> json_response(401)
    assert conn |> activate("#{account.name}.cache.tuist.dev", "invalid") |> json_response(401)

    account |> Repo.reload!() |> Ecto.Changeset.change(current_month_cache_egress_megabytes: 0) |> Repo.update!()
    assert conn |> activate("#{account.name}.cache.tuist.dev", refused_token) |> json_response(402)
    refute_enqueued(worker: ProvisionOnDemandWorker)

    project = Repo.preload(project, :account, force: true)
    {:ok, refreshed_token, _} = Cache.issue_cache_token(project)
    assert conn |> activate("#{account.name}.cache.tuist.dev", refreshed_token) |> json_response(202)
  end

  test "self-hosted server does not provision managed capacity", %{conn: conn, account: account, token: token} do
    stub(Environment, :tuist_hosted?, fn -> false end)
    assert conn |> activate("#{account.name}.cache.tuist.dev", token) |> json_response(403)
    refute_enqueued(worker: ProvisionOnDemandWorker)
  end

  test "custom and registered endpoints never trigger managed provisioning", %{conn: conn, account: account, token: token} do
    account |> Ecto.Changeset.change(custom_cache_endpoints_enabled: true) |> Repo.update!()
    reject(Demand, :record, 3)
    assert conn |> activate("#{account.name}.cache.tuist.dev", token) |> json_response(409)
    account |> Ecto.Changeset.change(custom_cache_endpoints_enabled: false) |> Repo.update!()
    stub(Registrations, :list_endpoints, fn _ -> [%{}] end)
    assert conn |> activate("#{account.name}.cache.tuist.dev", token) |> json_response(409)
    refute_enqueued(worker: ProvisionOnDemandWorker)
  end

  test "signed origin is persisted before the cold provisioning job", %{conn: conn, account: account, project: project} do
    {:ok, token, _} = Cache.issue_cache_token(project, origin: "SG")

    expect(Demand, :record, fn id, origin, opts ->
      assert id == account.id
      assert origin == "SG"
      assert opts[:persist_origin]
    end)

    assert conn |> activate("#{account.name}.cache.tuist.dev", token) |> json_response(202)
    assert_enqueued(worker: ProvisionOnDemandWorker)
  end

  test "signed origin orders regional routes and draining or stale routes are excluded", %{
    conn: conn,
    account: account,
    project: project
  } do
    eu = ready_server(account, "eu-west")
    apac = ready_server(account, "ap-southeast")
    {:ok, _} = PlacerRegions.put_secondary(account, "eu-west")
    {:ok, token, _} = Cache.issue_cache_token(project, origin: "SG")
    assert conn |> activate("#{account.name}.cache.tuist.dev", token) |> json_response(200) == %{"endpoint" => apac.url}
    apac |> Ecto.Changeset.change(move_phase: :moving_out) |> Repo.update!()
    assert conn |> activate("#{account.name}.cache.tuist.dev", token) |> json_response(200) == %{"endpoint" => eu.url}
    eu |> Ecto.Changeset.change(stable_endpoint: nil) |> Repo.update!()
    assert conn |> activate("#{account.name}.cache.tuist.dev", token) |> json_response(202)
    refute_enqueued(worker: ProvisionOnDemandWorker)
  end

  test "forged geo headers on the gateway request are not placement evidence", %{
    conn: conn,
    account: account,
    token: token
  } do
    expect(Demand, :record, fn _, origin, _ -> assert origin == nil end)
    conn = conn |> put_req_header("cf-ipcountry", "SG") |> put_req_header("x-forwarded-for", "1.1.1.1")
    assert conn |> activate("#{account.name}.cache.tuist.dev", token) |> json_response(202)
  end

  test "reads miss while an instance drains as unused, and a write waits for it to return", %{
    conn: conn,
    account: account,
    token: token
  } do
    server = draining_server(account, drain_reason: :unused)

    assert conn |> activate("#{account.name}.cache.tuist.dev", token) |> json_response(404)
    refute_enqueued(worker: ProvisionOnDemandWorker)
    assert lifecycle(account).last_cache_upload_at == nil

    assert conn
           |> put_req_header("x-tuist-cache-activation-write", "1")
           |> activate("#{account.name}.cache.tuist.dev", token)
           |> json_response(202)

    assert lifecycle(account).last_cache_upload_at
    assert Repo.reload!(server).status == :drain_pending
  end

  test "every request misses once a drain is past teardown, but a cancellable drain still waits", %{
    conn: conn,
    account: account,
    token: token
  } do
    draining_server(account, drain_reason: :inactive)
    assert conn |> activate("#{account.name}.cache.tuist.dev", token) |> json_response(202)

    account
    |> lifecycle()
    |> Ecto.Changeset.change(teardown_started_at: DateTime.truncate(DateTime.utc_now(), :second))
    |> Repo.update!()

    assert conn
           |> put_req_header("x-tuist-cache-activation-write", "1")
           |> activate("#{account.name}.cache.tuist.dev", token)
           |> json_response(404)
  end

  defp draining_server(account, lifecycle_changes) do
    server = account |> ready_server() |> Ecto.Changeset.change(status: :drain_pending) |> Repo.update!()
    now = DateTime.truncate(DateTime.utc_now(), :second)
    {:ok, _} = Demand.upsert(account.id, server.region, now)

    account
    |> lifecycle()
    |> Ecto.Changeset.change([drain_started_at: now] ++ lifecycle_changes)
    |> Repo.update!()

    server
  end

  defp lifecycle(account), do: Demand.get(account.id, "eu-west")

  defp ready_server(account, region \\ "eu-west") do
    {:ok, _} = PlacerRegions.put_primary(account, region)

    account
    |> KuraFixtures.active_server_fixture(region: region)
    |> Ecto.Changeset.change(
      stable_endpoint: %{
        "host" => StableEndpoint.host(account),
        "ready" => true,
        "checked_at" => DateTime.to_iso8601(DateTime.utc_now())
      }
    )
    |> Repo.update!()
  end
end
