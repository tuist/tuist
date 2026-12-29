defmodule TuistWeb.Webhooks.KuraAnalyticsSigningTest do
  use TuistTestSupport.Cases.ConnCase, async: false
  use Mimic

  import Ecto.Query

  alias Tuist.Accounts.Account
  alias Tuist.Cache.CASEvent
  alias Tuist.ClickHouseRepo
  alias Tuist.Kura.AnalyticsSigning
  alias Tuist.Kura.Identity
  alias Tuist.Repo
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistTestSupport.TelemetryCapture

  @fleet_key "kura-fleet-key"

  @webhooks ~w(/webhooks/cache /webhooks/gradle-cache /webhooks/reapi-cache /webhooks/bazel-invocations
               /webhooks/bazel-actions /webhooks/bazel-actions/batch /webhooks/bazel-profiles
               /webhooks/bazel-test-artifacts)

  setup do
    victim = AccountsFixtures.organization_fixture(preload: [:account])
    attacker = AccountsFixtures.organization_fixture(preload: [:account])
    victim_project = ProjectsFixtures.project_fixture(account_id: victim.account.id)
    attacker_project = ProjectsFixtures.project_fixture(account_id: attacker.account.id)

    stub(Tuist.Environment, :cache_webhook_secrets, fn -> [@fleet_key] end)
    stub(Tuist.Environment, :kura_analytics_tenant_keys_only?, fn -> false end)

    %{victim_project: victim_project, attacker_project: attacker_project}
  end

  defp tenant_key(project), do: AnalyticsSigning.tenant_key(@fleet_key, Identity.tenant_id(project.account))

  defp download(project) do
    %{
      "account_handle" => project.account.name,
      "project_handle" => project.name,
      "action" => "download",
      "size" => 9_000_000_000_000,
      "cas_id" => "forged"
    }
  end

  defp post_signed(conn, path, body, key) do
    json = JSON.encode!(body)
    signature = :hmac |> :crypto.mac(:sha256, key, json) |> Base.encode16(case: :lower)

    conn
    |> put_req_header("content-type", "application/json")
    |> put_req_header("x-cache-signature", signature)
    |> put_req_header("x-cache-endpoint", "kura.tuist.dev")
    |> post(path, json)
  end

  defp cas_events(project), do: ClickHouseRepo.all(from(e in CASEvent, where: e.project_id == ^project.id))

  # The Kura controller derives the same value (managed_credential_test.go);
  # computed independently with Python's hmac module.
  test "the tenant key matches the controller's derivation" do
    assert AnalyticsSigning.tenant_key("fleet-analytics", "acme") == "623G7QGjTFN3z_qAzSMaaNX6ZfZlbRuh3DQs34oFCsI"
  end

  describe "with tenant keys required" do
    setup do
      stub(Tuist.Environment, :kura_analytics_tenant_keys_only?, fn -> true end)
      :ok
    end

    test "a fleet or another tenant's key cannot write into an account's projects", %{
      conn: conn,
      victim_project: victim,
      attacker_project: attacker
    } do
      batch = %{"events" => [download(victim)]}
      top_level = %{"account_handle" => victim.account.name, "project_handle" => victim.name}

      for path <- @webhooks, body <- [batch, top_level], key <- [@fleet_key, tenant_key(attacker)] do
        assert build_conn() |> post_signed(path, body, key) |> response(403), "#{path} accepted #{inspect(body)}"
      end

      # A batch that names the signer's own account too still names the victim's.
      for events <- [[download(attacker), download(victim)], [download(victim), download(attacker)]] do
        assert build_conn()
               |> post_signed("/webhooks/cache", %{"events" => events}, tenant_key(attacker))
               |> response(403)
      end

      # The handlers interpolate the handle, so a list that spells the victim's
      # name is the victim's.
      spelled = %{"events" => [%{download(victim) | "account_handle" => String.graphemes(victim.account.name)}]}
      assert conn |> post_signed("/webhooks/cache", spelled, tenant_key(attacker)) |> response(403)

      assert cas_events(victim) == []
    end

    test "the account's own tenant key writes its events", %{conn: conn, victim_project: victim} do
      assert conn
             |> post_signed("/webhooks/cache", %{"events" => [download(victim)]}, tenant_key(victim))
             |> response(202)

      assert [%{size: 9_000_000_000_000}] = cas_events(victim)

      # Kura forwards whichever spelling each client used, so one account's
      # batch can carry its old and current names in many letter cases: more
      # raw spellings than the resolver's cap, but one account.
      new_name = "abcdef-#{System.unique_integer([:positive])}"
      Repo.update_all(from(a in Account, where: a.id == ^victim.account_id), set: [name: new_name])

      spellings =
        for bits <- 0..39 do
          new_name
          |> String.graphemes()
          |> Enum.with_index()
          |> Enum.map_join(fn {char, i} ->
            if Bitwise.band(bits, Bitwise.bsl(1, i)) > 0, do: String.upcase(char), else: char
          end)
        end

      events = for handle <- [victim.account.name | spellings], do: %{download(victim) | "account_handle" => handle}

      assert build_conn() |> post_signed("/webhooks/cache", %{"events" => events}, tenant_key(victim)) |> response(202)
      assert length(cas_events(victim)) == 42

      # A body that names its project at the top level reaches its handler,
      # which refuses this one as an incomplete test event.
      top_level = %{"account_handle" => victim.account.name, "project_handle" => victim.name}

      assert build_conn()
             |> post_signed("/webhooks/bazel-test-artifacts", top_level, tenant_key(victim))
             |> response(400)
    end

    test "a renamed account keeps the tenant key of its permanent Kura tenant", %{conn: conn, victim_project: victim} do
      original_tenant_key = tenant_key(victim)
      new_name = "renamed-#{System.unique_integer([:positive])}"
      Repo.update_all(from(a in Account, where: a.id == ^victim.account_id), set: [name: new_name])
      renamed = %{victim | account: %{victim.account | name: new_name}}

      # Kura reports under the current name and the original one alike.
      for project <- [renamed, victim] do
        body = %{"events" => [download(project)]}
        assert build_conn() |> post_signed("/webhooks/cache", body, original_tenant_key) |> response(202)
      end

      # The key a pod would hold had the tenant followed the new name.
      body = %{"events" => [download(renamed)]}

      assert conn
             |> post_signed("/webhooks/cache", body, AnalyticsSigning.tenant_key(@fleet_key, new_name))
             |> response(403)

      assert length(cas_events(victim)) == 2
    end
  end

  test "an unsigned body the resolver cannot read is refused, not an error", %{victim_project: victim} do
    bodies = [
      %{"events" => [%{"account_handle" => [-1], "project_handle" => "p"}]},
      %{"account_handle" => [1_114_112]},
      %{"events" => [%{"account_handle" => "a\u0000b", "project_handle" => "p"}]},
      %{"events" => for(n <- 1..40, do: %{"account_handle" => "#{victim.account.name}#{n}"})}
    ]

    for body <- bodies do
      response =
        build_conn()
        |> put_req_header("content-type", "application/json")
        |> put_req_header("x-cache-signature", "deadbeef")
        |> post("/webhooks/cache", JSON.encode!(body))

      assert response(response, 403)
    end
  end

  test "until tenant keys are required, nodes signing with the fleet key keep reporting", %{
    conn: conn,
    victim_project: victim
  } do
    ref = TelemetryCapture.attach_event_handlers([[:tuist, :webhooks, :signature_verified]])

    assert conn |> post_signed("/webhooks/cache", %{"events" => [download(victim)]}, @fleet_key) |> response(202)
    assert_received {_event, ^ref, _measurements, %{webhook: "/webhooks/cache", key: "fleet"}}

    assert build_conn()
           |> post_signed("/webhooks/cache", %{"events" => [download(victim)]}, tenant_key(victim))
           |> response(202)

    assert_received {_event, ^ref, _measurements, %{webhook: "/webhooks/cache", key: "tenant"}}
    assert length(cas_events(victim)) == 2
  end

  # Kura's key list starts with the retired CACHE_API_KEY in the managed
  # environments, and a stored value can carry stray whitespace: neither it nor
  # a tenant key derived from it verifies, and each verified request names the
  # fleet key it was signed with, or its tenant key derived from.
  @tag :capture_log
  test "the retired cache API key is refused and each verified request records its fleet key", %{
    victim_project: victim
  } do
    stub(Tuist.Environment, :cache_webhook_secrets, fn ->
      Tuist.Environment.cache_webhook_secrets(%{
        "cache_api_key" => "legacy-key\n",
        "kura_analytics" => %{"signing_keys" => "legacy-key, kura-own"}
      })
    end)

    body = %{"events" => [download(victim)]}
    tenant = Identity.tenant_id(victim.account)

    assert build_conn() |> post_signed("/webhooks/cache", body, "legacy-key") |> response(403)

    assert build_conn()
           |> post_signed("/webhooks/cache", body, AnalyticsSigning.tenant_key("legacy-key", tenant))
           |> response(403)

    assert cas_events(victim) == []

    key_id = fn key ->
      response = post_signed(build_conn(), "/webhooks/cache", body, key)
      assert response(response, 202)
      assert Logger.metadata()[:webhook_key_id] == response.assigns.webhook_key_id
      Logger.reset_metadata()
      response.assigns.webhook_key_id
    end

    assert "fleet/kura:" <> fingerprint = key_id.("kura-own")
    assert fingerprint =~ ~r/\A[0-9a-f]{12}\z/
    assert key_id.(AnalyticsSigning.tenant_key("kura-own", tenant)) == "tenant/kura:" <> fingerprint
  end
end
