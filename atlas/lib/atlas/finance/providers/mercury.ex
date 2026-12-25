defmodule Atlas.Finance.Providers.Mercury do
  @moduledoc false

  alias Atlas.Finance.Account
  alias Atlas.Finance.Providers.Helpers

  require Logger

  @base_url "https://api.mercury.com/api/v1"
  @page_size 1000
  @receive_timeout 20_000
  @recent_backfill_days 30
  @zero Decimal.new("0")
  @credit_kinds ~w(
    card_international_transaction_fee_rebate
    card_international_transaction_fee_rebate_reversal
    check_deposit
    credit_card_credit
    currency_cloud_return
    debit_card_credit
    incoming_domestic_wire
    incoming_international_wire
  )
  @debit_kinds ~w(
    billing_engine_subscription_fee
    card_international_transaction_fee
    card_international_transaction_fee_reversal
    credit_card_transaction
    debit_card_transaction
    expense_reimbursement
    exogenous_wire_drawdown
    external_transfer
    outgoing_payment
    personal_banking_subscription_fee
    wire_fee
  )
  @non_cash_statuses ~w(blocked cancelled failed pending)
  @non_runway_kinds ~w(internal_transfer treasury_transfer)

  def describe_source(config) do
    case get(config, "/organization", []) do
      {:ok, organization} ->
        {:ok,
         %{
           external_id: Helpers.presence(organization["id"]) || Helpers.presence(organization["organizationId"]),
           name:
             Helpers.presence(organization["legalBusinessName"]) ||
               Helpers.presence(organization["name"]) ||
               config.name,
           metadata:
             Helpers.compact_map(%{
               "dba_names" => organization["dbaNames"] || organization["dbas"],
               "ein" => organization["ein"],
               "legal_business_name" => organization["legalBusinessName"]
             })
         }}

      {:error, {:http, 404, _body}} ->
        describe_source_from_accounts(config)

      error ->
        error
    end
  end

  def list_accounts(config) do
    fetch_accounts(config, nil, [])
  end

  def list_transactions(config, account, opts \\ [])

  def list_transactions(_config, %Account{external_id: nil}, _opts), do: {:ok, %{transactions: [], next_cursor: nil}}

  def list_transactions(config, %Account{} = account, opts) do
    now = Keyword.fetch!(opts, :now)
    synced_after = Keyword.fetch!(opts, :synced_after)
    start_datetime = backfill_start(synced_after, now)

    with {:ok, transactions} <-
           fetch_transactions(config, account.external_id, start_datetime, now, 0, []) do
      {:ok, %{transactions: transactions, next_cursor: now}}
    end
  end

  @doc """
  The organization's active payment recipients.
  """
  def list_recipients(config), do: fetch_pages(config, "/recipients", "recipients", nil, [])

  @doc """
  The organization's custom transaction categories.
  """
  def list_categories(config), do: fetch_pages(config, "/categories", "categories", nil, [])

  @doc """
  Queues a payment from `account_id` that moves nothing until a member with
  send-money permission, other than the person who created the write token,
  approves it in Mercury. Mercury treats a repeated `idempotencyKey` as the
  same request.
  """
  def request_send_money(config, account_id, %{} = body) do
    with :ok <- validate_id(account_id) do
      write(config, :post, "/account/#{account_id}/request-send-money", json: body)
    end
  end

  @doc """
  Sets the note and/or custom category of a transaction. A `nil` value clears it.
  """
  def update_transaction(config, transaction_id, %{} = body) do
    with :ok <- validate_id(transaction_id) do
      write(config, :patch, "/transaction/#{transaction_id}", json: body)
    end
  end

  @doc """
  Uploads a file to a transaction as a `receipt`, `bill` or `other` attachment.
  """
  def add_attachment(config, transaction_id, file_body, filename, content_type, attachment_type) do
    with :ok <- validate_id(transaction_id) do
      write(config, :post, "/transaction/#{transaction_id}/attachments",
        form_multipart: [
          attachmentType: attachment_type,
          file: {file_body, filename: filename, content_type: content_type}
        ]
      )
    end
  end

  # Callers pass these IDs into the path of a request that carries the write
  # token, so an ID such as `../recipient/<id>?x=` would name another endpoint.
  # `Ecto.UUID.cast/1` also accepts any 16-byte string as a raw UUID; `dump/1`
  # takes only the textual form.
  defp validate_id(id) do
    case Ecto.UUID.dump(id) do
      {:ok, _raw} -> :ok
      :error -> {:error, :invalid_id}
    end
  end

  defp fetch_pages(config, path, key, cursor, items) do
    params = maybe_add_param([limit: @page_size, order: "asc"], :start_after, cursor)

    case get(config, path, params) do
      {:ok, %{^key => page} = body} when is_list(page) ->
        case Helpers.presence(get_in(body, ["page", "nextPage"])) do
          nil -> {:ok, items ++ page}
          next_cursor -> fetch_pages(config, path, key, next_cursor, items ++ page)
        end

      {:ok, other} ->
        {:error, {:invalid_response, other}}

      error ->
        error
    end
  end

  defp describe_source_from_accounts(config) do
    case list_accounts(config) do
      {:ok, [first_account | _rest]} ->
        {:ok,
         %{
           external_id: first_account.external_id,
           name: get_in(first_account.metadata, ["legal_business_name"]) || config.name,
           metadata: Helpers.compact_map(%{"inferred_from_account" => true})
         }}

      {:ok, []} ->
        {:ok, %{external_id: nil, name: config.name, metadata: %{"inferred_from_account" => true}}}

      error ->
        error
    end
  end

  defp fetch_accounts(config, cursor, accounts) do
    params =
      [limit: @page_size, order: "asc"]
      |> maybe_add_param(:start_after, cursor)

    case get(config, "/accounts", params) do
      {:ok, %{"accounts" => fetched_accounts} = body} when is_list(fetched_accounts) ->
        accounts = accounts ++ Enum.map(fetched_accounts, &normalize_account/1)

        get_in(body, ["page", "nextPage"])
        |> Helpers.presence()
        |> case do
          nil -> {:ok, accounts}
          next_cursor -> fetch_accounts(config, next_cursor, accounts)
        end

      {:ok, other} ->
        {:error, {:invalid_response, other}}

      error ->
        error
    end
  end

  defp fetch_transactions(config, account_id, start_datetime, end_datetime, offset, transactions) do
    params = [
      limit: @page_size,
      offset: offset,
      order: "asc",
      start: DateTime.to_iso8601(start_datetime),
      end: DateTime.to_iso8601(end_datetime)
    ]

    case get(config, "/account/#{account_id}/transactions", params) do
      {:ok, %{"transactions" => fetched_transactions} = body} when is_list(fetched_transactions) ->
        normalized_transactions = Enum.map(fetched_transactions, &normalize_transaction/1)
        transactions = transactions ++ normalized_transactions
        fetched_count = length(fetched_transactions)

        cond do
          fetched_count == 0 ->
            {:ok, transactions}

          is_integer(body["total"]) and offset + fetched_count < body["total"] ->
            fetch_transactions(config, account_id, start_datetime, end_datetime, offset + fetched_count, transactions)

          fetched_count == @page_size ->
            fetch_transactions(config, account_id, start_datetime, end_datetime, offset + fetched_count, transactions)

          true ->
            {:ok, transactions}
        end

      {:ok, other} ->
        {:error, {:invalid_response, other}}

      error ->
        error
    end
  end

  defp normalize_account(account) do
    currency = Helpers.presence(account["currency"]) || "USD"
    kind = normalize_kind(account["kind"]) || "bank_account"
    subtype = normalize_kind(account["type"])

    %{
      external_id: Helpers.presence(account["id"]),
      name:
        Helpers.presence(account["nickname"]) ||
          Helpers.presence(account["name"]) ||
          Helpers.presence(account["legalBusinessName"]) ||
          "Mercury account",
      account_type: kind,
      account_subtype: subtype,
      currency: currency,
      iban: nil,
      bic: nil,
      main: subtype == "mercury",
      status: normalize_status(account["status"]) || "active",
      balance_value: Helpers.decimal(account["currentBalance"]),
      balance_currency: currency,
      available_balance_value: Helpers.decimal(account["availableBalance"]),
      available_balance_currency: currency,
      metadata:
        Helpers.compact_map(%{
          "account_number_last4" => last4(account["accountNumber"]),
          "can_receive_transactions" => account["canReceiveTransactions"],
          "created_at" => account["createdAt"],
          "dashboard_link" => account["dashboardLink"],
          "legal_business_name" => account["legalBusinessName"],
          "routing_number" => account["routingNumber"],
          "type" => account["type"]
        })
    }
  end

  defp normalize_transaction(transaction) do
    amount = Helpers.decimal(transaction["amount"]) || @zero
    kind = normalize_kind(transaction["kind"]) || "transaction"
    status = normalize_status(transaction["status"]) || "sent"
    amount_currency = Helpers.presence(transaction["currency"]) || "USD"
    {local_amount_value, local_amount_currency} = local_amount(transaction["currencyExchangeInfo"], amount_currency)
    fee_value = Helpers.decimal(get_in(transaction, ["currencyExchangeInfo", "feeAmount"]))
    booked_at = booked_at(transaction)

    %{
      external_id: Helpers.presence(transaction["id"]),
      status: status,
      direction: normalize_direction(amount, kind),
      kind: kind,
      counterparty_name: counterparty_name(transaction),
      description: description(transaction),
      reference: reference(transaction),
      amount_value: Decimal.abs(amount),
      amount_currency: amount_currency,
      local_amount_value: local_amount_value,
      local_amount_currency: local_amount_currency,
      fee_value: fee_value,
      fee_currency: if(!is_nil(fee_value), do: amount_currency),
      running_balance_value: nil,
      running_balance_currency: nil,
      booked_at: booked_at,
      settled_at: Helpers.datetime(transaction["postedAt"]),
      provider_updated_at: Helpers.datetime(transaction["createdAt"]),
      affects_cash_balance: cash_balance_status?(status),
      affects_runway: runway_relevant?(status, kind),
      metadata: transaction_metadata(transaction),
      raw: transaction
    }
  end

  defp counterparty_name(transaction) do
    Helpers.presence(transaction["counterpartyName"]) || Helpers.presence(transaction["counterpartyNickname"])
  end

  defp description(transaction) do
    Helpers.presence(transaction["note"]) ||
      Helpers.presence(transaction["externalMemo"]) ||
      Helpers.presence(transaction["bankDescription"])
  end

  defp reference(transaction) do
    Helpers.presence(transaction["trackingNumber"]) ||
      Helpers.presence(transaction["requestId"]) ||
      Helpers.presence(transaction["checkNumber"])
  end

  defp booked_at(transaction), do: Helpers.datetime(transaction["postedAt"] || transaction["createdAt"])

  defp cash_balance_status?(status), do: status not in @non_cash_statuses

  defp runway_relevant?(status, kind) do
    cash_balance_status?(status) and kind not in @non_runway_kinds
  end

  defp transaction_metadata(transaction) do
    Helpers.compact_map(%{
      "account_id" => transaction["accountId"],
      "category_data" => transaction["categoryData"],
      "check_number" => transaction["checkNumber"],
      "counterparty_id" => transaction["counterpartyId"],
      "details" => transaction["details"],
      "failed_at" => transaction["failedAt"],
      "kind" => transaction["kind"],
      "mercury_category" => transaction["mercuryCategory"],
      "reason_for_failure" => transaction["reasonForFailure"],
      "request_id" => transaction["requestId"],
      "tracking_number" => transaction["trackingNumber"]
    })
  end

  defp local_amount(nil, _amount_currency), do: {nil, nil}

  defp local_amount(exchange_info, amount_currency) when is_map(exchange_info) do
    from_currency = Helpers.presence(exchange_info["convertedFromCurrency"])
    to_currency = Helpers.presence(exchange_info["convertedToCurrency"])
    from_amount = Helpers.decimal(exchange_info["convertedFromAmount"])
    to_amount = Helpers.decimal(exchange_info["convertedToAmount"])

    cond do
      from_currency == nil or to_currency == nil ->
        {nil, nil}

      to_currency == amount_currency ->
        {from_amount, from_currency}

      from_currency == amount_currency ->
        {to_amount, to_currency}

      true ->
        {nil, nil}
    end
  end

  defp local_amount(_exchange_info, _amount_currency), do: {nil, nil}

  defp normalize_direction(amount, kind) do
    case inferred_direction(kind) do
      nil ->
        case Decimal.compare(amount, @zero) do
          :lt -> "debit"
          :gt -> "credit"
          :eq -> "debit"
        end

      direction ->
        direction
    end
  end

  defp inferred_direction(kind) when kind in @credit_kinds, do: "credit"
  defp inferred_direction(kind) when kind in @debit_kinds, do: "debit"
  defp inferred_direction(_kind), do: nil

  defp normalize_status(nil), do: nil

  defp normalize_status(value) when is_binary(value) do
    value
    |> String.trim()
    |> String.downcase()
  end

  defp normalize_status(value), do: value |> to_string() |> normalize_status()

  defp normalize_kind(nil), do: nil

  defp normalize_kind(value) when is_binary(value) do
    value
    |> String.trim()
    |> Macro.underscore()
  end

  defp normalize_kind(value), do: value |> to_string() |> normalize_kind()

  defp backfill_start(%DateTime{} = synced_after, %DateTime{} = now) do
    recent_start = DateTime.add(now, -@recent_backfill_days, :day)

    case DateTime.compare(synced_after, recent_start) do
      :lt -> synced_after
      :eq -> recent_start
      :gt -> recent_start
    end
  end

  defp maybe_add_param(params, _key, nil), do: params
  defp maybe_add_param(params, key, value), do: params ++ [{key, value}]

  defp last4(value) when is_binary(value) do
    if String.length(value) > 4, do: String.slice(value, -4, 4), else: value
  end

  defp last4(_value), do: nil

  defp get(config, path, params) do
    request =
      Req.new(
        url: url(config, path),
        auth: {:bearer, config[:api_token]},
        receive_timeout: receive_timeout(config),
        headers: [{"accept", "application/json"}]
      )
      |> Req.merge(params: params)

    case Req.get(request) do
      {:ok, %Req.Response{status: status, body: body}} when status in 200..299 ->
        {:ok, body}

      {:ok, %Req.Response{status: status, body: body}} ->
        Logger.warning("Mercury request failed: status=#{status} body=#{inspect(body)}")
        {:error, {:http, status, body}}

      {:error, reason} ->
        Logger.warning("Mercury transport error: #{inspect(reason)}")
        {:error, reason}
    end
  end

  # Writes use a separate token so the sync token stays read-only. Mercury's
  # write endpoints other than request-send-money are not idempotent, so Req
  # must not retry them.
  defp write(config, method, path, body_opts) do
    case Helpers.presence(config[:write_api_token]) do
      nil ->
        {:error, :write_token_missing}

      token ->
        [
          method: method,
          url: url(config, path),
          auth: {:bearer, token},
          receive_timeout: receive_timeout(config),
          headers: [{"accept", "application/json"}],
          retry: false
        ]
        |> Kernel.++(body_opts)
        |> Req.new()
        |> Req.request()
        |> case do
          {:ok, %Req.Response{status: status, body: body}} when status in 200..299 ->
            {:ok, body}

          {:ok, %Req.Response{status: status, body: body}} ->
            Logger.warning("Mercury write failed: path=#{path} status=#{status}")
            {:error, {:http, status, body}}

          {:error, reason} ->
            Logger.warning("Mercury write transport error: path=#{path} reason=#{inspect(reason)}")
            {:error, reason}
        end
    end
  end

  defp base_url(config), do: String.trim_trailing(config[:base_url] || @base_url, "/")

  defp url(config, path) do
    config
    |> base_url()
    |> URI.new!()
    |> URI.append_path(path)
    |> URI.to_string()
  end

  defp receive_timeout(config) do
    case config[:receive_timeout] do
      timeout when is_integer(timeout) and timeout > 0 -> timeout
      _other -> @receive_timeout
    end
  end
end
