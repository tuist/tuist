defmodule Atlas.GTM.AdSpendTest do
  use Atlas.DataCase, async: true
  use Mimic

  alias Atlas.GTM.AdSpend
  alias Atlas.GTM.AdSpend.Config
  alias Atlas.GTM.AdSpendDay

  setup do
    n = System.unique_integer([:positive])
    stub(Config, :openai_api_key, fn -> "ads-key" end)

    %{campaign: "runners-#{n}", ad: "ad_#{n}"}
  end

  defp row(ctx, day, spend, extra \\ %{}) do
    Map.merge(
      %{
        "readable_time" => day,
        "campaign_id" => "cmpn_1",
        "campaign_name" => ctx.campaign,
        "ad_id" => ctx.ad,
        "ad_name" => "runners-image",
        "impressions" => 1000,
        "clicks" => 12,
        "spend" => spend
      },
      extra
    )
  end

  defp stub_api(pages) do
    {:ok, agent} = Agent.start_link(fn -> pages end)

    stub(Req, :request, fn opts ->
      assert opts[:auth] == {:bearer, "ads-key"}

      case opts[:url] do
        "https://api.ads.openai.com/v1/ad_account" ->
          {:ok, %Req.Response{status: 200, body: %{"currency_code" => "EUR"}}}

        "https://api.ads.openai.com/v1/ad_account/insights" ->
          assert {:aggregation_level, "ad"} in opts[:params]
          assert {:"fields[]", "ad.spend"} in opts[:params]
          [page | rest] = Agent.get(agent, & &1)
          Agent.update(agent, fn _ -> rest end)
          {:ok, %Req.Response{status: 200, body: page}}
      end
    end)
  end

  test "stores ad-level daily spend across pages and replaces days that settle later", ctx do
    stub_api([
      %{"data" => [row(ctx, "2026-12-02", 41.5)], "has_more" => true, "last_id" => "c1"},
      %{"data" => [row(ctx, "2026-12-03", 0)], "has_more" => false}
    ])

    assert {:ok, 2} = AdSpend.sync(~D[2026-12-03])

    # The next read finalizes Dec 3's spend: the row is replaced, not duplicated.
    stub_api([%{"data" => [row(ctx, "2026-12-03", 18.25, %{"clicks" => 20})], "has_more" => false}])
    assert {:ok, 1} = AdSpend.sync(~D[2026-12-03])

    days = Repo.all(from d in AdSpendDay, where: d.ad_id == ^ctx.ad, order_by: d.day)
    assert [%{day: ~D[2026-12-02], currency: "EUR"}, %{day: ~D[2026-12-03], clicks: 20}] = days
    assert Decimal.equal?(List.last(days).spend, Decimal.new("18.25"))

    assert %{spend: spend, clicks: 32, currencies: ["EUR"], last_day: ~D[2026-12-03], ads: [%{ad: "runners-image"}]} =
             AdSpend.for_campaign(ctx.campaign, {~D[2026-12-01], ~D[2026-12-03]})

    assert Decimal.equal?(spend, Decimal.new("59.75"))
    # Days outside the range are left out.
    assert %{clicks: 12} = AdSpend.for_campaign(ctx.campaign, {~D[2026-12-02], ~D[2026-12-02]})
    assert AdSpend.for_campaign("never-ran-#{ctx.ad}", {~D[2026-12-01], ~D[2026-12-03]}) == nil
  end

  test "does nothing without an API key" do
    stub(Config, :openai_api_key, fn -> nil end)
    reject(&Req.request/1)
    assert {:error, :not_configured} = AdSpend.sync()
  end

  test "reports an API failure without storing anything", ctx do
    stub(Req, :request, fn _ -> {:ok, %Req.Response{status: 401, body: %{}}} end)
    assert {:error, {:http, 401}} = AdSpend.sync()
    assert AdSpend.for_campaign(ctx.campaign, {~D[2026-11-01], ~D[2026-12-31]}) == nil
  end
end
