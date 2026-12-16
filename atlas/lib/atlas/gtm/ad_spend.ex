defmodule Atlas.GTM.AdSpend do
  @moduledoc """
  Ad delivery and spend per ad and day, read from the ad platforms so the
  acquisition funnel can put a cost next to its landings and signups.

  Only ChatGPT ads (OpenAI's Advertiser API) are supported. A six-hourly job reads
  the last seven days at ad level through `GET /v1/ad_account/insights` and
  upserts one `ad_spend_days` row per ad and day: OpenAI finalizes spend after
  the day ends, so recent days are read again until they settle. Days are
  explicitly requested in UTC and spend in the account's currency (major units, not
  micros). The billing balance and promotion progress are not in the API.

  Explicit account-scoped mappings connect platform entities to URL tags.
  The API key is account-scoped and read from `OPENAI_ADS_API_KEY`; without it
  the sync is a no-op.
  """

  alias Atlas.Audit
  alias Atlas.GTM.AdSpend.Config
  alias Atlas.GTM.AdSpendDay
  alias Atlas.Repo

  @api "https://api.ads.openai.com/v1"
  @platform "chatgpt"
  @window_days 7
  @page_size 500
  @max_pages 20

  @fields ~w(metadata.readable_time metadata.timezone campaign.id campaign.name ad.id ad.name ad.impressions ad.clicks ad.spend)

  def configured?, do: is_binary(api_key())

  @doc """
  Reads the last #{@window_days} days of ad-level insights and stores them.
  Returns `{:ok, rows_stored}`, or `{:error, :not_configured}` without a key.
  """
  def sync(today \\ Date.utc_today()) do
    sync_range({Date.add(today, -(@window_days - 1)), today})
  end

  # Also supports operator-driven historical backfill, with identical upsert
  # semantics. No API writes or browser session are involved.
  def sync_range({%Date{} = since, %Date{} = until}) do
    with key when is_binary(key) <- api_key() || {:error, :not_configured},
         true <- Date.diff(until, since) in 0..365,
         {:ok, account} <- account(key),
         {:ok, rows} <- fetch(key, since, until) do
      now = DateTime.utc_now() |> DateTime.truncate(:second)
      entries = Enum.map(rows, &entry(&1, account, now))

      if Enum.any?(entries, &(is_nil(&1) or Date.before?(&1.day, since) or Date.after?(&1.day, until))) do
        {:error, :incomplete_metrics}
      else
        {count, _} =
          Repo.insert_all(AdSpendDay, entries,
            on_conflict: {:replace_all_except, [:id, :inserted_at]},
            conflict_target: [:platform, :account_id, :ad_id, :day]
          )

        Audit.record("acquisition.ad_spend_synced", %{
          interface: "worker",
          target_type: "ad_account",
          target_id: account.id,
          metadata: %{rows: count, since: since, until: until, dashboard_path: "/commercial/gtm/acquisition"}
        })

        {:ok, count}
      end
    else
      false -> {:error, :invalid_range}
      error -> error
    end
  end

  defp entry(row, account, now) do
    with ad_id when is_binary(ad_id) and ad_id != "" <- row["ad_id"],
         campaign_id when is_binary(campaign_id) and campaign_id != "" <- row["campaign_id"],
         impressions when is_integer(impressions) and impressions >= 0 <- row["impressions"],
         clicks when is_integer(clicks) and clicks >= 0 <- row["clicks"],
         {:ok, spend} <- decimal(row["spend"]),
         {:ok, day} <- Date.from_iso8601(row["readable_time"] || ""),
         {:ok, period_start, period_end} <- period(row, day) do
      mapping = Enum.find(Config.mappings(), %{}, &matches_mapping?(&1, account, row))

      Map.merge(
        %{
          id: Atlas.UUIDv7.generate(),
          platform: @platform,
          account_id: account.id,
          reporting_timezone: "Etc/UTC",
          period_start: period_start,
          period_end: period_end,
          ad_id: ad_id,
          day: day,
          campaign_id: campaign_id,
          campaign_name: row["campaign_name"] || "",
          ad_name: row["ad_name"] || "",
          impressions: impressions,
          clicks: clicks,
          spend: spend,
          currency: account.currency,
          inserted_at: now,
          updated_at: now
        },
        Map.new([:source, :medium, :campaign, :content, :site], &{&1, Map.get(mapping, &1)})
      )
    else
      _ -> nil
    end
  end

  defp period(%{"start_time" => first, "end_time" => last, "timezone" => zone}, day)
       when is_integer(first) and is_integer(last) and zone in ["Etc/UTC", "UTC"] do
    with {:ok, first} <- DateTime.from_unix(first),
         {:ok, last} <- DateTime.from_unix(last),
         true <- DateTime.to_date(first) == day,
         :gt <- DateTime.compare(last, first),
         false <- DateTime.after?(last, DateTime.new!(Date.add(day, 1), ~T[00:00:00])) do
      {:ok, first, last}
    else
      _ -> :error
    end
  end

  defp period(_, _), do: :error

  defp matches_mapping?(mapping, account, row) do
    mapping.account_id == account.id and
      Enum.all?([:campaign_id, :ad_id, :campaign_name, :ad_name], fn field ->
        Map.get(mapping, field, row[to_string(field)]) == row[to_string(field)]
      end)
  end

  defp decimal(value) when is_number(value) or is_binary(value) do
    case Decimal.parse(to_string(value)) do
      {decimal, ""} -> if Decimal.compare(decimal, 0) in [:eq, :gt], do: {:ok, decimal}, else: :error
      _ -> :error
    end
  end

  defp decimal(_), do: :error

  defp account(key) do
    case get(key, "/ad_account", []) do
      {:ok, %{"id" => id, "currency_code" => code}} when is_binary(id) and is_binary(code) ->
        {:ok, %{id: id, currency: code}}

      {:ok, _} ->
        {:error, :missing_account_identity}

      error ->
        error
    end
  end

  # OpenAI supports an explicit IANA timezone. Align reporting with Tuist's
  # UTC cohorts rather than silently joining account-local dates to UTC dates.
  defp fetch(key, since, until) do
    range =
      JSON.encode!(%{
        type: "date_range",
        since: Date.to_iso8601(since),
        until: Date.to_iso8601(until),
        timezone: "Etc/UTC"
      })

    params =
      [aggregation_level: "ad", time_granularity: "daily", limit: @page_size, "time_ranges[]": range] ++
        Enum.map(@fields, &{:"fields[]", &1})

    page(key, params, nil, [], 0)
  end

  defp page(_key, _params, _after, _acc, @max_pages), do: {:error, :too_many_pages}

  defp page(key, params, cursor, acc, n) do
    request_params = if cursor, do: Keyword.put(params, :after, cursor), else: params

    case get(key, "/ad_account/insights", request_params) do
      {:ok, %{"data" => data} = body} when is_list(data) ->
        next_page(body, key, params, cursor, acc ++ data, n)

      {:ok, _} ->
        {:error, :unexpected_response}

      error ->
        error
    end
  end

  defp next_page(%{"has_more" => false}, _key, _params, _cursor, acc, _n), do: {:ok, acc}

  defp next_page(%{"has_more" => true, "last_id" => next}, key, params, cursor, acc, n)
       when is_binary(next) and next != cursor, do: page(key, params, next, acc, n + 1)

  defp next_page(_, _, _, _, _, _), do: {:error, :incomplete_pagination}
  # The key is never logged; errors carry only the status.
  defp get(key, path, params) do
    case Req.request(method: :get, url: @api <> path, params: params, auth: {:bearer, key}, retry: false) do
      {:ok, %Req.Response{status: 200, body: body}} when is_map(body) -> {:ok, body}
      {:ok, %Req.Response{status: status}} -> {:error, {:http, status}}
      {:error, _} -> {:error, :transport}
    end
  end

  defp api_key, do: Config.openai_api_key()
end
