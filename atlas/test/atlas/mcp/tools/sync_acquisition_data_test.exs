defmodule Atlas.MCP.Tools.SyncAcquisitionDataTest do
  use Atlas.MCP.ToolCase
  use Mimic
  use Oban.Testing, repo: Atlas.Repo

  alias Atlas.Audit.Activity
  alias Atlas.GTM.AdSpend.Config
  alias Atlas.GTM.Workers.SyncAdSpend
  alias Atlas.GTM.Workers.SyncPaidAcquisition
  alias Atlas.MCP.Proxy
  alias Atlas.MCP.Server
  alias Atlas.MCP.Tools.SyncAcquisitionData
  alias Atlas.TuistServer

  test "discovery and direct calls enforce admin write, including workflow declarations" do
    reader = mcp_conn(insert_user!(%{scopes: ["gtm:read"]}))
    writer = mcp_conn(insert_user!(%{scopes: ["admin:write"]}))
    stub(Proxy, :list_hoisted_tools, fn _ -> [] end)

    list = fn conn ->
      result = Server.handle_message(conn, %{"jsonrpc" => "2.0", "method" => "tools/list", "id" => 1})
      Enum.map(result["result"]["tools"], & &1["name"])
    end

    refute "sync_acquisition_data" in list.(reader)
    assert "sync_acquisition_data" in list.(writer)
    assert "get_acquisition_collection_status" in list.(reader)
    assert Server.workflow_tool_scopes(SyncAcquisitionData) == ["admin:write"]
    assert {:error, _} = execute_tool(SyncAcquisitionData, reader, %{"kind" => "paid_history"})
    assert {:error, _} = execute_tool(SyncAcquisitionData, mcp_conn(nil), %{"kind" => "paid_history"})
    refute_enqueued(worker: SyncPaidAcquisition)
  end

  test "queues idempotent historical delivery reads with exact dates and an actor audit" do
    conn = mcp_conn(insert_user!(%{scopes: ["admin:write"]}))
    stub(Config, :openai_api_key, fn -> "test-read-key" end)
    args = %{"kind" => "ad_delivery", "start_date" => "2025-01-02", "end_date" => "2025-01-03"}
    assert {:ok, %{job_id: id, state: "available"}} = execute_tool(SyncAcquisitionData, conn, args)
    assert {:ok, %{job_id: ^id}} = execute_tool(SyncAcquisitionData, conn, args)
    assert_enqueued(worker: SyncAdSpend, args: Map.delete(args, "kind"))
    audit = Repo.one!(from a in Activity, where: a.action == "acquisition.refresh_requested", limit: 1)
    assert audit.actor_id == conn.assigns.current_user.id
    assert audit.interface == "mcp"

    stub(Req, :request, fn opts ->
      case opts[:url] do
        "https://api.ads.openai.com/v1/ad_account" ->
          {:ok, %Req.Response{status: 200, body: %{"id" => "test", "currency_code" => "EUR"}}}

        "https://api.ads.openai.com/v1/ad_account/insights" ->
          assert %{"since" => "2025-01-02", "until" => "2025-01-03"} = JSON.decode!(opts[:params][:"time_ranges[]"])
          {:ok, %Req.Response{status: 200, body: %{"data" => [], "has_more" => false}}}
      end
    end)

    assert :ok = perform_job(SyncAdSpend, Map.delete(args, "kind"))
  end

  test "validates dates and configuration and queues payment refresh without dates" do
    conn = mcp_conn(insert_user!(%{scopes: ["admin:write"]}))
    stub(Config, :openai_api_key, fn -> nil end)
    args = %{"kind" => "ad_delivery", "start_date" => "2026-01-01", "end_date" => "2026-01-01"}
    assert {:error, _} = execute_tool(SyncAcquisitionData, conn, args)
    stub(Config, :openai_api_key, fn -> "key" end)

    for last <- ["2025-12-31", "2027-01-02", "not-a-date"] do
      assert {:error, _} = execute_tool(SyncAcquisitionData, conn, %{args | "end_date" => last})
    end

    assert {:error, _} =
             execute_tool(SyncAcquisitionData, conn, %{"kind" => "paid_history", "start_date" => "2026-01-01"})

    assert {:error, _} = execute_tool(SyncAcquisitionData, conn, %{"kind" => "unsupported"})
    refute_enqueued(worker: SyncAdSpend)
    assert {:ok, _} = execute_tool(SyncAcquisitionData, conn, %{args | "end_date" => "2027-01-01"})

    stub(TuistServer, :configured?, fn -> false end)
    assert {:error, _} = execute_tool(SyncAcquisitionData, conn, %{"kind" => "paid_history"})
    stub(TuistServer, :configured?, fn -> true end)
    assert {:ok, _} = execute_tool(SyncAcquisitionData, conn, %{"kind" => "paid_history"})
    assert_enqueued(worker: SyncPaidAcquisition, args: %{})
  end
end
