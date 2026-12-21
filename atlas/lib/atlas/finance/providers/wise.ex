defmodule Atlas.Finance.Providers.Wise do
  @moduledoc """
  Wise business account, read and drafted through a personal API token.

  Wise limits personal tokens of UK and EEA businesses: they can read profiles,
  balances, recipients and the activity feed, and create quotes and transfers,
  but they cannot fund a transfer or read balance statements. So Atlas syncs
  balances and the activity feed, and a transfer it creates waits unfunded
  until a person pays it in Wise, which asks them for strong customer
  authentication.

  The activity feed reports amounts as display text, such as
  `"<positive>+ 1,234.56 USD</positive>"`, so `activity_legs/1` parses them.
  For a debit, the primary amount is what the recipient received and the
  secondary amount, when it has one, is what left the balance.
  """

  alias Atlas.Finance.Account
  alias Atlas.Finance.Providers.Helpers

  require Logger

  @base_url "https://api.wise.com"
  @receive_timeout 20_000
  @activity_page_size 100
  @recipient_page_size 20
  @recent_backfill_days 30

  # Conversions between two of the profile's own balances: the primary amount
  # is credited to one balance and the secondary amount debited from another.
  @two_leg_types ~w(INTERBALANCE AUTO_CONVERSION)
  # Types that only ever pay money in, so an unmarked amount is still a credit.
  @credit_only_types ~w(REWARD CARD_CASHBACK BALANCE_INTEREST BALANCE_CASHBACK)

  def describe_source(config) do
    with {:ok, profile} <- get(config, "/v2/profiles/#{profile_id(config)}", []) do
      {:ok,
       %{
         external_id: profile["id"] && to_string(profile["id"]),
         name:
           Helpers.presence(profile["businessName"]) ||
             Helpers.presence(get_in(profile, ["details", "name"])) ||
             Helpers.presence(profile["fullName"]) ||
             config.name,
         metadata: Helpers.compact_map(%{"type" => profile["type"]})
       }}
    end
  end

  def list_accounts(config) do
    case get(config, "/v4/profiles/#{profile_id(config)}/balances", types: "STANDARD") do
      {:ok, balances} when is_list(balances) -> {:ok, Enum.map(balances, &normalize_balance/1)}
      {:ok, other} -> {:error, {:invalid_response, other}}
      error -> error
    end
  end

  # The feed covers the whole profile, so each balance keeps the legs in its
  # currency. It filters by creation time, and a transfer can complete days
  # after it was created, so every sync rereads the last 30 days.
  def list_transactions(config, %Account{} = account, opts) do
    now = Keyword.fetch!(opts, :now)
    since = backfill_start(Keyword.fetch!(opts, :synced_after), now)
    params = [since: DateTime.to_iso8601(since), until: DateTime.to_iso8601(now), size: @activity_page_size]

    with {:ok, activities} <- fetch_activities(config, params, nil, []) do
      transactions =
        activities
        |> Enum.flat_map(&activity_legs/1)
        |> Enum.filter(&(&1.amount_currency == account.currency))

      {:ok, %{transactions: transactions, next_cursor: now}}
    end
  end

  @doc """
  The Wise recipient for `iban` in `currency`, or `{:error, :recipient_not_found}`.
  """
  def find_recipient(config, iban, currency) do
    find_recipient(config, iban, currency, nil)
  end

  defp find_recipient(config, iban, currency, seek_position) do
    params =
      Enum.reject(
        [profileId: profile_id(config), currency: currency, size: @recipient_page_size, seekPosition: seek_position],
        fn {_key, value} -> is_nil(value) end
      )

    case get(config, "/v2/accounts", params) do
      {:ok, %{"content" => recipients} = body} when is_list(recipients) ->
        next = body["seekPositionForNext"]

        case Enum.find(recipients, &(recipient_iban(&1) == iban)) do
          nil when length(recipients) == @recipient_page_size and is_integer(next) ->
            find_recipient(config, iban, currency, next)

          nil ->
            {:error, :recipient_not_found}

          recipient ->
            {:ok, recipient}
        end

      {:ok, other} ->
        {:error, {:invalid_response, other}}

      error ->
        error
    end
  end

  defp recipient_iban(recipient) do
    details = recipient["details"] || %{}
    field = get_in(recipient, ["commonFieldMap", "accountNumberField"]) || "iban"

    (details[field] || details["iban"] || details["IBAN"] || "")
    |> to_string()
    |> String.replace(~r/\s+/, "")
    |> String.upcase()
  end

  @doc """
  Creates a quote for sending `source_amount` from the `source_currency`
  balance to `recipient_id`, priced for paying from the balance.
  """
  def create_quote(config, %{source_currency: source, target_currency: target, source_amount: amount, recipient_id: id}) do
    body = %{
      "sourceCurrency" => source,
      "targetCurrency" => target,
      "sourceAmount" => Decimal.to_float(Decimal.new(amount)),
      "targetAccount" => id,
      "payIn" => "BALANCE"
    }

    post(config, "/v3/profiles/#{profile_id(config)}/quotes", body)
  end

  @doc """
  Creates an unfunded transfer from a quote. Wise treats a repeated
  `customer_transaction_id` as the same transfer, so retrying cannot create a
  second one.
  """
  def create_transfer(config, %{recipient_id: id, quote_id: quote_id, customer_transaction_id: key, reference: ref}) do
    post(config, "/v1/transfers", %{
      "targetAccount" => id,
      "quoteUuid" => quote_id,
      "customerTransactionId" => key,
      "details" => %{"reference" => ref}
    })
  end

  defp fetch_activities(config, params, cursor, activities) do
    params = if cursor, do: params ++ [nextCursor: cursor], else: params

    case get(config, "/v1/profiles/#{profile_id(config)}/activities", params) do
      {:ok, %{"activities" => page} = body} when is_list(page) ->
        case Helpers.presence(body["cursor"]) do
          next when is_binary(next) and page != [] -> fetch_activities(config, params, next, activities ++ page)
          _done -> {:ok, activities ++ page}
        end

      {:ok, other} ->
        {:error, {:invalid_response, other}}

      error ->
        error
    end
  end

  defp normalize_balance(balance) do
    currency = Helpers.presence(balance["currency"])
    value = Helpers.decimal(get_in(balance, ["amount", "value"]))

    %{
      external_id: to_string(balance["id"]),
      name: Helpers.presence(balance["name"]) || "Wise #{currency}",
      account_type: "balance",
      account_subtype: balance["type"] && String.downcase(balance["type"]),
      currency: currency,
      iban: nil,
      bic: nil,
      main: false,
      status: if(balance["visible"] == false, do: "hidden", else: "active"),
      balance_value: value,
      balance_currency: currency,
      available_balance_value: value,
      available_balance_currency: currency,
      metadata:
        Helpers.compact_map(%{
          "reserved_amount" => get_in(balance, ["reservedAmount", "value"]),
          "created_at" => balance["creationTime"]
        })
    }
  end

  @doc false
  def activity_legs(%{"type" => type} = activity) when type in @two_leg_types do
    primary = parse_amount(activity["primaryAmount"])
    secondary = parse_amount(activity["secondaryAmount"])

    # A move into a jar keeps one currency and only touches savings balances,
    # which Atlas does not sync.
    if primary.value && secondary.value && primary.currency != secondary.currency do
      [
        leg(activity, "#{activity["id"]}:debit", "debit", secondary, false),
        leg(activity, "#{activity["id"]}:credit", "credit", primary, false)
      ]
    else
      []
    end
  end

  def activity_legs(activity) do
    primary = parse_amount(activity["primaryAmount"])
    secondary = parse_amount(activity["secondaryAmount"])

    direction =
      cond do
        :positive in [primary.mark, secondary.mark] -> "credit"
        :negative in [primary.mark, secondary.mark] -> "debit"
        activity["type"] in @credit_only_types -> "credit"
        true -> "debit"
      end

    booked = if direction == "debit" and secondary.value, do: secondary, else: primary

    # A card payment drawn from several balances lists their currencies without
    # amounts, so there is nothing to book on any one of them.
    if booked.value && booked.currency do
      [leg(activity, activity["id"], direction, booked, true)]
    else
      []
    end
  end

  defp leg(activity, external_id, direction, amount, runway?) do
    status = activity["status"] && String.downcase(activity["status"])
    completed? = status == "completed"
    updated_at = Helpers.datetime(activity["updatedOn"])

    %{
      external_id: external_id,
      status: status,
      direction: direction,
      kind: activity["type"] && String.downcase(activity["type"]),
      counterparty_name: plain_text(activity["title"]),
      description: plain_text(activity["description"]),
      reference: nil,
      amount_value: amount.value,
      amount_currency: amount.currency,
      local_amount_value: nil,
      local_amount_currency: nil,
      fee_value: nil,
      fee_currency: nil,
      running_balance_value: nil,
      running_balance_currency: nil,
      booked_at: Helpers.datetime(activity["createdOn"]),
      settled_at: if(completed?, do: updated_at),
      provider_updated_at: updated_at,
      affects_cash_balance: completed?,
      affects_runway: completed? and runway?,
      metadata:
        Helpers.compact_map(%{
          "activity_id" => activity["id"],
          "activity_type" => activity["type"],
          "resource_type" => get_in(activity, ["resource", "type"]),
          "resource_id" => get_in(activity, ["resource", "id"]),
          "primary_amount" => plain_text(activity["primaryAmount"]),
          "secondary_amount" => plain_text(activity["secondaryAmount"])
        }),
      raw: activity
    }
  end

  @doc false
  def parse_amount(raw) do
    raw = to_string(raw || "")
    text = plain_text(raw) || ""
    number = first_match(~r/\d[\d,]*(?:\.\d+)?/, text)

    %{
      value: number && Helpers.decimal(String.replace(number, ",", "")),
      currency: first_match(~r/\b[A-Z]{3}\b/, text),
      mark: amount_mark(raw, text)
    }
  end

  defp amount_mark(raw, text) do
    cond do
      raw =~ ~r/<positive>/i or String.starts_with?(text, "+") -> :positive
      raw =~ ~r/<negative>/i or String.starts_with?(text, "-") -> :negative
      true -> nil
    end
  end

  defp first_match(regex, text) do
    case Regex.run(regex, text) do
      [match] -> match
      nil -> nil
    end
  end

  defp plain_text(nil), do: nil

  defp plain_text(html) do
    html
    |> String.replace(~r/<[^>]*>/, "")
    |> String.replace("&amp;", "&")
    |> String.replace("&lt;", "<")
    |> String.replace("&gt;", ">")
    |> String.replace("&quot;", "\"")
    |> String.replace("&#39;", "'")
    |> Helpers.presence()
  end

  defp backfill_start(%DateTime{} = synced_after, %DateTime{} = now) do
    recent_start = DateTime.add(now, -@recent_backfill_days, :day)
    if DateTime.before?(synced_after, recent_start), do: synced_after, else: recent_start
  end

  defp profile_id(config), do: config[:profile_id]

  defp get(config, path, params) do
    config
    |> request(path)
    |> Req.merge(params: params)
    |> Req.get()
    |> handle_response(path)
  end

  # Wise's create endpoints are not idempotent by themselves (the transfer is,
  # by its customer transaction ID), so Req must not retry them.
  defp post(config, path, body) do
    config
    |> request(path)
    |> Req.merge(retry: false)
    |> Req.post(json: body)
    |> handle_response(path)
  end

  defp request(config, path) do
    Req.new(
      url: String.trim_trailing(config[:base_url] || @base_url, "/") <> path,
      auth: {:bearer, config[:api_token]},
      receive_timeout: @receive_timeout,
      headers: [{"accept", "application/json"}]
    )
  end

  defp handle_response({:ok, %Req.Response{status: status, body: body}}, _path) when status in 200..299, do: {:ok, body}

  defp handle_response({:ok, %Req.Response{status: status, body: body}}, path) do
    Logger.warning("Wise request failed: path=#{path} status=#{status}")
    {:error, {:http, status, body}}
  end

  defp handle_response({:error, reason}, path) do
    Logger.warning("Wise transport error: path=#{path} reason=#{inspect(reason)}")
    {:error, reason}
  end
end
