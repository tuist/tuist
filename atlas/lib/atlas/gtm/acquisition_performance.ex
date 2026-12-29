defmodule Atlas.GTM.AcquisitionPerformance do
  @moduledoc "Joins delivery aggregates to exact URL channels and independently observed invoice settlements."
  import Ecto.Query

  alias Atlas.Audit
  alias Atlas.GTM.AdSpend
  alias Atlas.GTM.AdSpend.Config
  alias Atlas.GTM.AdSpendDay
  alias Atlas.GTM.PaidHistory
  alias Atlas.GTM.Workers.SyncAdSpend
  alias Atlas.GTM.Workers.SyncPaidAcquisition
  alias Atlas.Repo
  alias Atlas.TuistAcquisition
  alias Atlas.TuistServer

  @channel [:source, :medium, :campaign, :content]
  @identity [:platform, :account_id, :currency, :site, :source, :medium, :campaign, :content]

  def collection_status do
    delivery =
      Repo.all(
        from d in AdSpendDay,
          group_by: [d.platform, d.account_id, d.currency],
          select: %{
            platform: d.platform,
            account_id: d.account_id,
            currency: d.currency,
            rows: count(d.id),
            first_day: min(d.day),
            last_day: max(d.day),
            refreshed_at: max(d.updated_at)
          }
      )
      |> Enum.map(fn row ->
        %{
          row
          | first_day: Date.to_iso8601(row.first_day),
            last_day: Date.to_iso8601(row.last_day),
            refreshed_at: DateTime.to_iso8601(row.refreshed_at)
        }
      end)

    fresh_after = DateTime.add(DateTime.utc_now(), -86_400)
    payment_histories = Repo.aggregate(PaidHistory, :count)
    fresh_histories = Repo.aggregate(from(h in PaidHistory, where: h.observed_at >= ^fresh_after), :count)

    %{
      ingestion: "automated_read_only_api",
      ads_configured: AdSpend.configured?(),
      tuist_configured: TuistServer.configured?(),
      refresh_interval_hours: 6,
      ad_reread_days: 7,
      payment_freshness_hours: 24,
      reporting_timezone: "Etc/UTC",
      mappings: Config.mappings(),
      delivery: delivery,
      payment_histories: payment_histories,
      fresh_payment_histories: fresh_histories
    }
  end

  def request_sync(kind, range, opts \\ []) do
    with {:ok, changeset} <- sync_job(kind, range),
         {:ok, job} <- Oban.insert(changeset) do
      Audit.record(
        "acquisition.refresh_requested",
        %{
          metadata: %{kind: kind, job_id: job.id, range: inspect(range), dashboard_path: "/commercial/gtm/acquisition"}
        },
        opts
      )

      {:ok, job}
    end
  end

  defp sync_job("ad_delivery", {%Date{} = first, %Date{} = last}) do
    cond do
      Date.diff(last, first) not in 0..365 -> {:error, "Select 1–366 ordered UTC dates."}
      not AdSpend.configured?() -> {:error, "The read-only OpenAI Ads API key is not configured."}
      true -> {:ok, SyncAdSpend.new(%{"start_date" => Date.to_iso8601(first), "end_date" => Date.to_iso8601(last)})}
    end
  end

  defp sync_job("paid_history", nil) do
    if TuistServer.configured?(),
      do: {:ok, SyncPaidAcquisition.new(%{})},
      else: {:error, "The read-only Tuist source is not configured."}
  end

  defp sync_job(_kind, _range), do: {:error, "Use ad_delivery with start_date/end_date, or paid_history without dates."}

  def report({start_date, end_date} = range, funnel, opts \\ []) do
    source = Keyword.get(opts, :source)
    campaign = Keyword.get(opts, :campaign)
    site = Keyword.get(opts, :site, "tuist.dev")

    paid = paid(range, source, campaign, site)

    groups =
      from(d in AdSpendDay, where: d.day >= ^start_date and d.day <= ^end_date)
      |> Repo.all()
      |> Enum.filter(&selected_delivery?(&1, source, campaign, site))
      |> Enum.group_by(&Map.take(&1, @identity))

    channel_counts = Enum.frequencies_by(Map.keys(groups), &Map.take(&1, [:site | @channel]))

    ads =
      groups
      |> Enum.map(fn {key, rows} ->
        delivery(key, rows, range, funnel.channels, paid, channel_counts[Map.take(key, [:site | @channel])] == 1)
      end)
      |> Enum.sort_by(&{&1.platform, &1.campaign || "", &1.content || "", &1.currency})

    %{
      ingestion: "automated_read_only_api",
      reporting_timezone: "Etc/UTC",
      paid: paid,
      ads: ads,
      limitations: [
        "Platform clicks and anonymous landing events are independent aggregates, not matched visitors.",
        "URL-only signup attribution has no cross-visit or cross-device memory; no conversion data is sent to OpenAI.",
        "Costs use mapped URL signup cohorts, not a click-attribution window; recent spend and cohort outcomes can change.",
        "Costs are unavailable when multiple ad accounts or currencies share the same URL channel; signups cannot be allocated between them.",
        "First paid is a positive settled Stripe invoice, not subscription creation; Enterprise/offline billing is unknown. Existing customer activity is excluded, not called acquisition or expansion.",
        "No revenue or payback: refunds, tax, credits, margins and non-Stripe contract history are not reconciled. Promotional ad credits do not reduce gross spend."
      ]
    }
  end

  defp selected_delivery?(row, source, campaign, site) do
    (is_nil(source) or row.source == source) and
      (is_nil(campaign) or (row.campaign || row.campaign_name) == campaign) and
      row.site in [site, nil]
  end

  defp paid(_range, _source, _campaign, site) when site != "tuist.dev", do: %{status: "not_measured", accounts: []}

  defp paid(range, source, campaign, _site) do
    if TuistServer.configured?() do
      case TuistAcquisition.paid_candidates() do
        {:ok, candidates} -> paid_report(candidates, range, source, campaign)
        {:error, _} -> %{status: "unavailable", accounts: []}
      end
    else
      %{status: "not_connected", accounts: []}
    end
  end

  defp paid_report(candidates, range, source, campaign) do
    customer_ids = candidates |> Enum.map(& &1["customer_id"]) |> Enum.reject(&is_nil/1) |> Enum.uniq()
    histories = Repo.all(from h in PaidHistory, where: h.customer_id in ^customer_ids)
    by_customer = Map.new(histories, &{&1.customer_id, &1})
    fresh_after = DateTime.add(DateTime.utc_now(), -86_400)

    # Select an owner from ALL dates before filtering the requested cohort.
    # The Stripe customer is the economic unit if several Tuist accounts share it.
    accounts =
      candidates
      |> Enum.group_by(&(&1["customer_id"] || "account:#{&1["account_id"]}"))
      |> Enum.map(fn {_customer, owners} -> account_payment(owners, by_customer, fresh_after) end)
      |> Enum.flat_map(&selected_attribution(&1, range, source, campaign))

    cohort = Enum.filter(accounts, &inside?(&1.signed_up_on, range))
    unknown = Enum.count(cohort, &(&1.state == "unknown"))

    %{
      status:
        if(Enum.any?(accounts, &(&1.state == "unknown" and Date.compare(&1.signed_up_on, elem(range, 1)) != :gt)),
          do: "partial",
          else: "complete"
        ),
      cohort_upgrades: Enum.count(cohort, &(&1.state == "first_paid")),
      upgrades_in_period: Enum.count(accounts, &(&1.state == "first_paid" and inside?(&1.upgraded_on, range))),
      unknown_accounts: unknown,
      existing_customer_accounts: Enum.count(cohort, &(&1.state == "existing_customer")),
      accounts: Enum.filter(accounts, &(inside?(&1.signed_up_on, range) or inside?(&1.upgraded_on, range)))
    }
  end

  defp selected_attribution(account, range, source, campaign) do
    possible =
      Enum.filter(account.possible_attributions, fn owner ->
        (is_nil(source) or owner.source == source) and (is_nil(campaign) or owner.campaign == campaign)
      end)

    case possible do
      [] ->
        []

      owners ->
        owner = Enum.find(owners, &inside?(&1.signed_up_on, range)) || hd(owners)
        [account |> Map.merge(owner) |> Map.put(:possible_attributions, owners)]
    end
  end

  defp account_payment(owners, by_customer, fresh_after) do
    history = by_customer[hd(owners)["customer_id"]]
    first = history && history.first_paid_at

    eligible =
      if first,
        do: Enum.filter(owners, &(DateTime.compare(timestamp(&1["eligible_at"]), first) != :gt)),
        else: owners

    ordered =
      Enum.sort_by(owners, fn row ->
        {DateTime.to_unix(timestamp(row["signed_up_at"]), :microsecond), row["user_id"]}
      end)

    owner = Enum.find(ordered, &(&1 in eligible)) || hd(ordered)
    signed_up_at = timestamp(owner["signed_up_at"])
    enterprise? = Enum.any?(owners, &(&1["has_enterprise"] == true))
    state = payment_state(history, fresh_after, enterprise?, eligible, signed_up_at)

    owner_attribution(owner)
    |> Map.merge(%{
      state: state,
      possible_attributions: Enum.map(if(state == "unknown", do: ordered, else: [owner]), &owner_attribution/1),
      upgraded_on: if(first, do: DateTime.to_date(first)),
      observed_at: history && history.observed_at
    })
  end

  defp owner_attribution(owner) do
    owner
    |> Map.take(~w(account account_id source medium campaign content subscription_status))
    |> Map.new(fn {k, v} -> {String.to_existing_atom(k), v} end)
    |> Map.put(:signed_up_on, DateTime.to_date(timestamp(owner["signed_up_at"])))
  end

  defp payment_state(nil, _fresh, _enterprise, _eligible, _signup), do: "unknown"

  defp payment_state(history, fresh, enterprise?, eligible, signup) do
    cond do
      history.offline_payment or enterprise? or DateTime.before?(history.observed_at, fresh) -> "unknown"
      is_nil(history.first_paid_at) -> "not_paid"
      eligible == [] or DateTime.before?(history.first_paid_at, signup) -> "existing_customer"
      true -> "first_paid"
    end
  end

  defp delivery(key, rows, range, channels, paid, exclusive_channel?) do
    mapped? = Enum.all?(@channel ++ [:site], &is_binary(Map.get(key, &1)))
    matching = Enum.filter(channels, &(Map.take(&1, @channel) == Map.take(key, @channel)))
    signups = Enum.sum(Enum.map(matching, & &1.signups))
    landings = Enum.sum(Enum.map(matching, & &1.landings))

    cohort = paid_cohort(paid, range, key)
    days = rows |> Enum.map(& &1.day) |> Enum.uniq()
    {start_date, end_date} = range

    complete? =
      rows
      |> Enum.group_by(& &1.ad_id)
      |> Enum.all?(fn {_ad, observations} ->
        observations |> Enum.map(& &1.day) |> Enum.uniq() |> length() == Date.diff(end_date, start_date) + 1 and
          Enum.all?(observations, &full_utc_day?/1)
      end)

    spend = Enum.reduce(rows, Decimal.new(0), &Decimal.add(&1.spend, &2))
    clicks = Enum.sum(Enum.map(rows, & &1.clicks))
    impressions = Enum.sum(Enum.map(rows, & &1.impressions))
    costs? = Enum.all?([mapped?, complete?, exclusive_channel?])

    Map.merge(key, %{
      campaign_ids: rows |> Enum.map(& &1.campaign_id) |> Enum.uniq(),
      ad_ids: rows |> Enum.map(& &1.ad_id) |> Enum.uniq(),
      mapping: if(mapped?, do: "explicit", else: "unmapped"),
      exclusive_channel: exclusive_channel?,
      spend: Decimal.to_string(spend),
      impressions: impressions,
      clicks: clicks,
      ctr: ratio(clicks, impressions),
      cpc: cost(spend, clicks),
      first_day: Enum.min(days, Date),
      last_day: Enum.max(days, Date),
      period_start: rows |> Enum.map(& &1.period_start) |> Enum.reject(&is_nil/1) |> Enum.min(DateTime, fn -> nil end),
      period_end: rows |> Enum.map(& &1.period_end) |> Enum.reject(&is_nil/1) |> Enum.max(DateTime, fn -> nil end),
      refreshed_at: rows |> Enum.map(& &1.updated_at) |> Enum.min(DateTime),
      coverage: if(complete?, do: "reported_days_present", else: "partial_days"),
      provisional: true,
      landings: if(mapped?, do: landings),
      signups: if(mapped?, do: signups),
      cost_per_signup: if(costs?, do: cost(spend, signups))
    })
    |> Map.merge(conversion_metrics(mapped? and cohort.known?, costs?, spend, signups, cohort.upgrades))
  end

  defp full_utc_day?(row) do
    row.reporting_timezone == "Etc/UTC" and
      row.period_start == DateTime.new!(row.day, ~T[00:00:00]) and
      row.period_end == DateTime.new!(Date.add(row.day, 1), ~T[00:00:00])
  end

  defp paid_cohort(paid, range, key) do
    accounts =
      Enum.filter(paid.accounts, fn account ->
        Enum.any?(account.possible_attributions, fn owner ->
          inside?(owner.signed_up_on, range) and Map.take(owner, @channel) == Map.take(key, @channel)
        end)
      end)

    %{
      upgrades: Enum.count(accounts, &(&1.state == "first_paid")),
      known?: paid.status in ["complete", "partial"] and Enum.all?(accounts, &(&1.state != "unknown"))
    }
  end

  defp conversion_metrics(true, costs?, spend, signups, upgrades) do
    %{
      paid_upgrades: upgrades,
      paid_upgrade_conversion: ratio(upgrades, signups),
      acquisition_cost: if(costs?, do: cost(spend, upgrades))
    }
  end

  defp conversion_metrics(false, _, _, _, _),
    do: %{paid_upgrades: nil, paid_upgrade_conversion: nil, acquisition_cost: nil}

  defp ratio(_, 0), do: nil
  defp ratio(a, b), do: a / b
  defp cost(_, 0), do: nil
  defp cost(spend, count), do: spend |> Decimal.div(count) |> Decimal.round(2) |> Decimal.to_string()
  defp inside?(nil, _), do: false
  defp inside?(date, {first, last}), do: Date.compare(date, first) != :lt and Date.compare(date, last) != :gt

  defp timestamp(value) do
    value = String.replace(value, " ", "T")

    case DateTime.from_iso8601(value) do
      {:ok, datetime, _offset} ->
        datetime

      {:error, :missing_offset} ->
        {:ok, naive} = NaiveDateTime.from_iso8601(value)
        DateTime.from_naive!(naive, "Etc/UTC")
    end
  end
end
