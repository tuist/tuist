defmodule Atlas.MCP.Tools.GetAcquisitionCollectionStatusTest do
  use Atlas.MCP.ToolCase
  use Mimic

  alias Atlas.GTM.AdSpend.Config
  alias Atlas.GTM.AdSpendDay
  alias Atlas.GTM.PaidHistory
  alias Atlas.MCP.Tools.GetAcquisitionCollectionStatus
  alias Atlas.TuistServer

  test "reports stored provenance, explicit mappings and freshness without disclosing keys or calling providers" do
    stub(Config, :openai_api_key, fn -> "never-return-this-key" end)
    stub(TuistServer, :configured?, fn -> false end)
    reject(&Req.request/1)
    id = "review-#{System.unique_integer([:positive])}"
    now = DateTime.truncate(DateTime.utc_now(), :second)

    Repo.insert!(%AdSpendDay{
      platform: "chatgpt",
      account_id: id,
      campaign_id: id,
      campaign_name: "Synthetic campaign",
      ad_id: id,
      ad_name: "Synthetic ad",
      day: ~D[2026-12-02],
      currency: "EUR",
      updated_at: now
    })

    Repo.insert!(%PaidHistory{customer_id: id, observed_at: now})
    Repo.insert!(%PaidHistory{customer_id: id <> "old", observed_at: DateTime.add(now, -90_000)})

    assert {:ok, result} = execute_tool(GetAcquisitionCollectionStatus, mcp_conn(insert_user!()), %{})
    assert result.ads_configured
    refute result.tuist_configured
    assert result.payment_histories == 2
    assert result.fresh_payment_histories == 1
    assert [%{account_id: ^id, currency: "EUR", first_day: "2026-12-02", rows: 1}] = result.delivery

    assert [%{source: "chatgpt", medium: "cpc", campaign: "runners-2026-12", content: "runners-image"}] =
             result.mappings

    refute JSON.encode!(result) =~ "never-return-this-key"
    assert {:error, _} = execute_tool(GetAcquisitionCollectionStatus, mcp_conn(nil), %{})
  end
end
