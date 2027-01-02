defmodule Atlas.DomainSecurityTest do
  use Atlas.MCP.ToolCase
  use Mimic
  use Oban.Testing, repo: Atlas.Repo

  alias Atlas.DomainSecurity
  alias Atlas.DomainSecurity.Alert
  alias Atlas.DomainSecurity.Health
  alias Atlas.DomainSecurity.Scan
  alias Atlas.DomainSecurity.Watch
  alias Atlas.MCP.Tools.GetDomainSecurity
  alias Atlas.MCP.Tools.ListDomainSecurity
  alias Atlas.MCP.Tools.SaveDomainSecurity
  alias Atlas.MCP.Tools.ScanDomainSecurity
  alias Atlas.MCP.Tools.WatchDomainBrand

  setup_all do
    Mimic.copy(Alert)
    Mimic.copy(Health)
    Mimic.copy(Watch)
  end

  setup do
    stub(Alert, :url, fn -> "https://example.invalid/alerts" end)
    stub(Alert, :secret, fn -> String.duplicate("a", 32) end)
    %{admin: executive_mcp_conn()}
  end

  test "admin tools never replace an owned name when watching spelling variants", %{admin: admin} do
    reader = mcp_conn(insert_user!(%{scopes: ["admin:read"]}))
    attrs = %{"name" => "Example.dev", "profile" => "parked", "auto_renew" => true}
    assert {:error, _} = execute_tool(SaveDomainSecurity, reader, attrs)
    assert {:ok, %{domain_id: id}} = execute_tool(SaveDomainSecurity, admin, attrs)
    assert {:ok, %{added: names}} = execute_tool(WatchDomainBrand, admin, %{"brand" => "example"})
    assert "example.org" in names
    refute "example.dev" in names
    assert {:ok, %{added: []}} = execute_tool(WatchDomainBrand, admin, %{"brand" => "example"})
    assert {:ok, %{domains: domains}} = execute_tool(ListDomainSecurity, reader, %{})
    assert length(domains) == length(names) + 1

    assert {:ok, %{domain: %{profile: "parked"}, observations: []}} =
             execute_tool(GetDomainSecurity, reader, %{"domain_id" => id})

    assert {:error, _} = execute_tool(ScanDomainSecurity, reader, %{"domain_id" => id})
    assert {:ok, %{queued: true}} = execute_tool(ScanDomainSecurity, admin, %{"domain_id" => id})
    assert_enqueued(worker: Scan, args: %{domain_id: id})
  end

  test "expiry escalates once per threshold until auto-renewal is on, without erasing evidence", %{admin: admin} do
    {:ok, domain} = DomainSecurity.save(%{"name" => "example.app", "profile" => "parked"})

    stub(Health, :check, fn _, _, _, _ ->
      %{"alerts" => [], "checks" => %{"SPF" => "pass"}, "evidence" => %{"SPF" => "strict"}}
    end)

    for {days, kinds} <- [
          {91, ["check_failed"]},
          {90, ["expiry"]},
          {89, []},
          {60, ["expiry"]},
          {30, ["expiry"]},
          {7, ["expiry"]},
          {0, ["expiry"]}
        ] do
      stub(Watch, :registration, fn _ ->
        %{"status" => "registered", "expires" => Date.to_iso8601(Date.add(Date.utc_today(), days))}
      end)

      assert {:ok, events} = perform_job(Scan, %{domain_id: domain.id})
      assert Map.values(events) == kinds
    end

    {:ok, _} = DomainSecurity.save(%{"name" => "example.app", "auto_renew" => true})
    assert {:ok, events} = perform_job(Scan, %{domain_id: domain.id})
    assert Map.values(events) == ["recovered"]

    assert {:ok, %{observations: observations}} = execute_tool(GetDomainSecurity, admin, %{"domain_id" => domain.id})
    assert length(observations) == 8
    assert hd(observations).snapshot["alerts"] == []
    assert length(all_enqueued(worker: Alert)) == 7
  end

  test "DNS changes, failures and new certificates generate opaque events; repeated checks do not" do
    {:ok, d} = DomainSecurity.save(%{"name" => "example.org", "profile" => "web"})
    base = %{"alerts" => [], "signals" => [], "checks" => %{}, "failures" => [], "dns" => %{"SPF" => "strict"}}
    assert {:ok, _} = DomainSecurity.record(d, base)
    changed = %{base | "alerts" => ["missing"], "failures" => ["missing"], "dns" => %{}}
    assert {:ok, :stale} = DomainSecurity.record(d, changed)
    assert {:ok, events} = DomainSecurity.record(DomainSecurity.get(d.id), changed)
    assert Enum.sort(Map.values(events)) == ~w(check_failed dns_changed)
    assert [%{args: %{"kind" => "check_failed"}}] = all_enqueued(worker: Alert)
    assert {:ok, events} = DomainSecurity.record(DomainSecurity.get(d.id), changed)
    assert map_size(events) == 0
    {:ok, watch} = DomainSecurity.save(%{"name" => "example.net", "profile" => "watch"})

    for {cert, kinds} <- [{11, ["threat"]}, {11, []}, {12, ["threat"]}] do
      stub(Watch, :check, fn _ ->
        %{
          "alerts" => ["logged"],
          "checks" => %{"Certificates" => "logged"},
          "evidence" => %{"certificate" => %{"id" => cert}}
        }
      end)

      assert {:ok, events} = perform_job(Scan, %{domain_id: watch.id})
      assert Map.values(events) == kinds
    end

    for {status, kinds} <- [{"unknown", []}, {"logged", []}, {"none logged", ["recovered"]}, {"unknown", []}] do
      stub(Watch, :check, fn _ ->
        %{
          "alerts" => if(status == "logged", do: ["logged"], else: []),
          "checks" => %{"Certificates" => status},
          "evidence" => %{"certificate" => %{"id" => 12}}
        }
      end)

      assert {:ok, events} = perform_job(Scan, %{domain_id: watch.id})
      assert {status, Map.values(events)} == {status, kinds}
    end

    [job | _] = all_enqueued(worker: Alert)

    expect(Req, :post, fn _, opts ->
      assert Map.keys(JSON.decode!(opts[:body])) |> Enum.sort() == ~w(domain_id event_id kind)
      assert Map.new(opts[:headers])["idempotency-key"] == job.args["event_id"]
      {:ok, %{status: 202}}
    end)

    assert :ok = perform_job(Alert, Map.put(job.args, "evidence", "private"))
  end
end
