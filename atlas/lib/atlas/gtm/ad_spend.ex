defmodule Atlas.GTM.AdSpend do
  @moduledoc """
  Ad delivery and spend per ad and day, read from the ad platforms so the
  acquisition funnel can put a cost next to its landings and signups.

  Only ChatGPT ads (OpenAI's Advertiser API) are supported. A daily job reads
  the last seven days at ad level through `GET /v1/ad_account/insights` and
  upserts one `ad_spend_days` row per ad and day: OpenAI finalizes spend after
  the day ends, so recent days are read again until they settle. Days are in
  the ad account's time zone and spend in its currency (major units, not
  micros). The billing balance and promotion progress are not in the API.

  Campaign and ad names are expected to match the links' `utm_campaign` and
  `utm_content`, which is how `for_campaign/2` lines spend up with the funnel.
  The API key is account-scoped and read from `OPENAI_ADS_API_KEY`; without it
  the sync is a no-op.
  """

  import Ecto.Query

  alias Atlas.GTM.AdSpend.Config
  alias Atlas.GTM.AdSpendDay
  alias Atlas.Repo

  @api "https://api.ads.openai.com/v1"
  @platform "chatgpt"
  @window_days 7
  @page_size 500
  @max_pages 20

  @fields ~w(metadata.readable_time campaign.id campaign.name ad.id ad.name ad.impressions ad.clicks ad.spend)

  def configured?, do: is_binary(api_key())

  @doc """
  Reads the last #{@window_days} days of ad-level insights and stores them.
  Returns `{:ok, rows_stored}`, or `{:error, :not_configured}` without a key.
  """
  def sync(today \\ Date.utc_today()) do
    with key when is_binary(key) <- api_key() || {:error, :not_configured},
         {:ok, currency} <- currency(key),
         {:ok, rows} <- fetch(key, Date.add(today, -(@window_days - 1)), today) do
      now = DateTime.utc_now() |> DateTime.truncate(:second)
      entries = rows |> Enum.map(&entry(&1, currency, now)) |> Enum.reject(&is_nil/1)

      {count, _} =
        Repo.insert_all(AdSpendDay, entries,
          on_conflict:
            {:replace, [:campaign_id, :campaign_name, :ad_name, :impressions, :clicks, :spend, :currency, :updated_at]},
          conflict_target: [:platform, :ad_id, :day]
        )

      {:ok, count}
    end
  end

  @doc """
  Spend, impressions and clicks of one campaign (matched by name, the
  `utm_campaign`) between two dates inclusive, in total and per ad (by name,
  the `utm_content`). `nil` when nothing was recorded for it.
  """
  def for_campaign(campaign, {%Date{} = start_date, %Date{} = end_date}) do
    rows =
      from(d in AdSpendDay,
        where: d.campaign_name == ^campaign and d.day >= ^start_date and d.day <= ^end_date,
        group_by: [d.platform, d.ad_name, d.currency],
        select: %{
          platform: d.platform,
          ad: d.ad_name,
          currency: d.currency,
          impressions: sum(d.impressions),
          clicks: sum(d.clicks),
          spend: sum(d.spend)
        }
      )
      |> Repo.all()

    case rows do
      [] ->
        nil

      rows ->
        %{
          currencies: rows |> Enum.map(& &1.currency) |> Enum.uniq(),
          impressions: Enum.sum(Enum.map(rows, & &1.impressions)),
          clicks: Enum.sum(Enum.map(rows, & &1.clicks)),
          spend: rows |> Enum.map(& &1.spend) |> Enum.reduce(Decimal.new(0), &Decimal.add/2),
          last_day: last_day(campaign),
          ads: rows
        }
    end
  end

  defp last_day(campaign), do: Repo.one(from d in AdSpendDay, where: d.campaign_name == ^campaign, select: max(d.day))

  defp entry(row, currency, now) do
    with ad_id when is_binary(ad_id) <- row["ad_id"],
         {:ok, day} <- Date.from_iso8601(row["readable_time"] || "") do
      %{
        id: Atlas.UUIDv7.generate(),
        platform: @platform,
        ad_id: ad_id,
        day: day,
        campaign_id: row["campaign_id"] || "",
        campaign_name: row["campaign_name"] || "",
        ad_name: row["ad_name"] || "",
        impressions: integer(row["impressions"]),
        clicks: integer(row["clicks"]),
        spend: decimal(row["spend"]),
        currency: currency,
        inserted_at: now,
        updated_at: now
      }
    else
      _ -> nil
    end
  end

  defp integer(value) when is_integer(value), do: value
  defp integer(_), do: 0

  defp decimal(value) when is_integer(value), do: Decimal.new(value)
  defp decimal(value) when is_float(value), do: Decimal.from_float(value)
  defp decimal(value) when is_binary(value), do: Decimal.new(value)
  defp decimal(_), do: Decimal.new(0)

  defp currency(key) do
    case get(key, "/ad_account", []) do
      {:ok, %{"currency_code" => code}} when is_binary(code) -> {:ok, code}
      {:ok, _} -> {:error, :missing_currency}
      error -> error
    end
  end

  # date_range uses the account's time zone and an inclusive `until`.
  defp fetch(key, since, until) do
    range = JSON.encode!(%{type: "date_range", since: Date.to_iso8601(since), until: Date.to_iso8601(until)})

    params =
      [aggregation_level: "ad", time_granularity: "daily", limit: @page_size, "time_ranges[]": range] ++
        Enum.map(@fields, &{:"fields[]", &1})

    page(key, params, nil, [], 0)
  end

  defp page(_key, _params, _after, _acc, @max_pages), do: {:error, :too_many_pages}

  defp page(key, params, cursor, acc, n) do
    params = if cursor, do: params ++ [after: cursor], else: params

    case get(key, "/ad_account/insights", params) do
      {:ok, %{"data" => data} = body} when is_list(data) ->
        acc = acc ++ data

        if body["has_more"] == true and is_binary(body["last_id"]),
          do: page(key, params, body["last_id"], acc, n + 1),
          else: {:ok, acc}

      {:ok, _} ->
        {:error, :unexpected_response}

      error ->
        error
    end
  end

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
