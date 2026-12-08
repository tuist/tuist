defmodule Atlas.Accounts.Revenue do
  @moduledoc false

  import Ecto.Query

  alias Atlas.Accounts.Account
  alias Atlas.Accounts.Event
  alias Atlas.Accounts.ExchangeRates
  alias Atlas.Accounts.Snapshot
  alias Atlas.Accounts.Term
  alias Atlas.Repo
  alias Atlas.Stripe

  require Logger

  @usage_window_days 30
  @usage_max_pages 20

  def snapshot(opts \\ []) do
    accounts =
      Account
      |> where(
        [account],
        account.segment == :customer and
          (is_nil(account.status) or account.status != "churned") and
          is_nil(account.not_an_account_at)
      )
      |> preload(terms: ^latest_terms_query())
      |> Repo.all()

    term_events_by_account =
      accounts
      |> Enum.map(& &1.id)
      |> latest_term_events_by_account()

    usage_invoices = usage_invoices(opts)

    exchange_rates =
      accounts
      |> snapshot_currencies()
      |> Enum.concat(usage_currencies(usage_invoices))
      |> Enum.uniq()
      |> Enum.sort()
      |> latest_exchange_rates(opts)
      |> case do
        {:ok, rates} ->
          rates

        {:error, reason} ->
          Logger.warning("Failed to load live ECB exchange rates for revenue snapshot: #{inspect(reason)}")
          nil
      end

    Snapshot.build(accounts, term_events_by_account, exchange_rates, usage_invoices)
  end

  # Pro plan revenue is metered and billed monthly in arrears, so the last 30
  # days of paid subscription invoices are one month of usage revenue. Most Pro
  # customers have no Atlas account, which is why this reads Stripe rather than
  # the reconciled account invoices. Snapshot drops customers already counted
  # through a contract. When Stripe is unavailable usage is left out, never
  # guessed.
  defp usage_invoices(opts) do
    since = DateTime.utc_now() |> DateTime.add(-@usage_window_days, :day) |> DateTime.to_unix()
    query = ~s(status:"paid" AND total>0 AND created>=#{since})

    case search_usage_invoices(stripe_client(opts), query, nil, @usage_max_pages) do
      {:ok, invoices} ->
        Enum.filter(invoices, &subscription_invoice?/1)

      :disabled ->
        []

      {:error, reason} ->
        Logger.warning("Failed to load Stripe usage invoices for revenue snapshot: #{inspect(reason)}")
        []
    end
  end

  defp search_usage_invoices(_client, _query, _page, 0), do: {:error, :too_many_usage_invoice_pages}

  defp search_usage_invoices(client, query, page, pages_left) do
    with {:ok, %{invoices: invoices, next_page: next_page}} <- client.search_invoices(query, page: page) do
      if next_page do
        with {:ok, rest} <- search_usage_invoices(client, query, next_page, pages_left - 1), do: {:ok, invoices ++ rest}
      else
        {:ok, invoices}
      end
    end
  end

  # Manual invoices are enterprise contract billing, already in the term-based figure.
  defp subscription_invoice?(%{billing_reason: "subscription" <> _rest}), do: true
  defp subscription_invoice?(_invoice), do: false

  defp usage_currencies(invoices) do
    invoices
    |> Enum.map(& &1.amount_currency)
    |> Enum.reject(&(is_nil(&1) or &1 == "EUR"))
  end

  defp latest_term_events_by_account([]), do: %{}

  defp latest_term_events_by_account(account_ids) do
    Event
    |> where([event], event.account_id in ^account_ids and event.kind == "term" and event.source == "enterprise")
    |> order_by([event], desc: event.occurred_at)
    |> Repo.all()
    |> Enum.group_by(& &1.account_id)
    |> Map.new(fn {account_id, [latest_event | _rest]} -> {account_id, latest_event} end)
  end

  defp latest_terms_query do
    from(term in Term,
      order_by: [desc: term.start_date, desc: term.inserted_at]
    )
  end

  defp snapshot_currencies(accounts) do
    accounts
    |> Enum.flat_map(fn account ->
      [account.currency | Enum.map(Term.loaded(account), & &1.currency)]
    end)
    |> Enum.reject(&is_nil/1)
    |> Enum.map(&String.upcase/1)
    |> Enum.reject(&(&1 == "EUR"))
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp latest_exchange_rates(currencies, opts) do
    client = exchange_rates_client(opts)
    client.latest_rates(currencies)
  end

  defp stripe_client(opts) do
    Keyword.get(opts, :stripe_client) ||
      :atlas
      |> Application.get_env(:accounts, [])
      |> Keyword.get(:stripe_client, Stripe)
  end

  defp exchange_rates_client(opts) do
    Keyword.get(opts, :exchange_rates_client) ||
      :atlas
      |> Application.get_env(:accounts, [])
      |> Keyword.get(:exchange_rates_client, ExchangeRates)
  end
end
