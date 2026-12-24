defmodule Atlas.MCP.Tools.FinanceCreateWiseTransfer do
  @moduledoc """
  Drafts a transfer from a Wise balance to one of Tuist's own Qonto accounts,
  for example to move a customer payment that landed in Wise. Nothing moves
  until a person pays the transfer in Wise, which asks them for strong
  customer authentication: Wise does not let a personal API token of an EEA
  business fund transfers.

  The destination must be the IBAN of a synced Qonto account and already a
  saved recipient in Wise, so an agent cannot draft a payment to anyone
  outside Tuist, even from a forged email.
  """

  use Atlas.MCP.Tool,
    name: "finance_create_wise_transfer",
    schema: %{
      "type" => "object",
      "properties" => %{
        "source_key" => %{
          "type" => "string",
          "description" => "Key of the Wise finance source (from list_finance_accounts)."
        },
        "currency" => %{
          "type" => "string",
          "description" => "Currency of the Wise balance to send from, for example USD."
        },
        "amount" => %{
          "type" => "string",
          "description" =>
            "Amount to take from that balance, with at most two decimals, for example 1234.56. Wise's fee comes out of it."
        },
        "iban" => %{
          "type" => "string",
          "description" =>
            "IBAN of the Tuist Qonto account to send to (from list_finance_accounts). Spaces are ignored."
        },
        "reference" => %{
          "type" => "string",
          "maxLength" => 140,
          "description" => "Reference shown on the Qonto transaction, usually the invoice number and customer."
        }
      },
      "required" => ["source_key", "currency", "amount", "iban", "reference"],
      "additionalProperties" => false
    },
    output_schema: %{
      "type" => "object",
      "properties" => %{
        "id" => %{"type" => "string"},
        "status" => %{"type" => ["string", "null"]},
        "source_amount" => %{"type" => ["number", "null"]},
        "source_currency" => %{"type" => ["string", "null"]},
        "target_amount" => %{"type" => ["number", "null"]},
        "target_currency" => %{"type" => ["string", "null"]},
        "rate" => %{"type" => ["number", "null"]},
        "message" => %{"type" => "string"}
      },
      "required" => [
        "id",
        "status",
        "source_amount",
        "source_currency",
        "target_amount",
        "target_currency",
        "rate",
        "message"
      ],
      "additionalProperties" => false
    }

  alias Atlas.Audit
  alias Atlas.Finance
  alias Atlas.Finance.Config
  alias Atlas.Finance.Providers.Wise
  alias Atlas.MCP.Tool

  @impl EMCP.Tool
  def description do
    "Draft a transfer from a Wise balance to one of Tuist's own Qonto accounts, for example to move a customer payment that arrived in Wise. Wise converts the currency if needed and takes its fee from the amount. The destination must be a synced Qonto account that is already a saved recipient in Wise. Nothing moves until someone pays the transfer in Wise with strong customer authentication. Retrying the same request does not create a duplicate. Requires the finance:write scope, and only the configured payment initiators may call it, over their own MCP connection."
  end

  def execute(conn, %{"source_key" => source_key, "currency" => currency, "amount" => amount, "iban" => iban} = args) do
    currency = currency |> String.trim() |> String.upcase()
    amount = String.trim(amount)
    iban = iban |> String.replace(~r/\s+/, "") |> String.upcase()
    reference = String.trim(args["reference"] || "")

    with :ok <- Tool.authorize_scope(conn, "finance:write", "Finance tools"),
         :ok <- Tool.authorize_named_caller(conn, Config.payment_initiator_emails(), "Wise transfers"),
         {:ok, source} <- fetch_wise_source(source_key),
         :ok <- validate(currency, amount, reference),
         {:ok, account} <- fetch_qonto_account(iban),
         {:ok, transfer} <- draft(source, account, currency, amount, reference) do
      Audit.record("finance_wise_transfer.created", %{
        target_type: "finance_wise_transfer",
        target_id: to_string(transfer["id"]),
        target_label: reference,
        metadata: %{
          "source_key" => source_key,
          "source_amount" => amount,
          "source_currency" => currency,
          "target_amount" => transfer["targetValue"],
          "target_currency" => transfer["targetCurrency"],
          "iban" => iban,
          "reference" => reference
        }
      })

      {:ok,
       %{
         id: to_string(transfer["id"]),
         status: transfer["status"],
         source_amount: transfer["sourceValue"],
         source_currency: transfer["sourceCurrency"],
         target_amount: transfer["targetValue"],
         target_currency: transfer["targetCurrency"],
         rate: transfer["rate"],
         message:
           "Transfer ##{transfer["id"]} is drafted in Wise and waits to be paid. Ask someone with access to the Wise business account to open it in Wise (Home, or Payments) and pay it from the #{currency} balance; Wise asks them to confirm."
       }}
    end
  end

  def execute(_conn, _args), do: {:error, "source_key, currency, amount, iban, and reference are required."}

  defp draft(source, account, currency, amount, reference) do
    target_currency = account.currency || "EUR"

    with {:ok, recipient} <- find_recipient(source, account, target_currency),
         {:ok, quote} <-
           wise(
             Wise.create_quote(source, %{
               source_currency: currency,
               target_currency: target_currency,
               source_amount: amount,
               recipient_id: recipient["id"]
             })
           ) do
      wise(
        Wise.create_transfer(source, %{
          recipient_id: recipient["id"],
          quote_id: quote["id"],
          customer_transaction_id: customer_transaction_id([source.key, currency, amount, account.iban, reference]),
          reference: reference
        })
      )
    end
  end

  defp find_recipient(source, account, currency) do
    case Wise.find_recipient(source, account.iban, currency) do
      {:error, :recipient_not_found} ->
        {:error,
         "#{account.iban} is not a saved #{currency} recipient in Wise. Ask someone with access to the Wise business account to add it once as a recipient in Wise, then retry."}

      result ->
        wise(result)
    end
  end

  defp wise({:ok, body}), do: {:ok, body}

  defp wise({:error, {:http, status, body}}),
    do: {:error, "Wise rejected the request (HTTP #{status}): #{inspect(body)}"}

  defp wise({:error, reason}), do: {:error, "Could not reach Wise: #{inspect(reason)}"}

  defp fetch_wise_source(source_key) do
    case Config.fetch_source(source_key) do
      {:ok, %{provider: :wise} = source} ->
        {:ok, source}

      _other ->
        keys = for %{provider: :wise, key: key} <- Config.configured_sources(), do: key
        {:error, "No Wise finance source with key '#{source_key}'. Wise source keys: #{Enum.join(keys, ", ")}."}
    end
  end

  defp fetch_qonto_account(iban) do
    case Finance.qonto_account_by_iban(iban) do
      nil ->
        {:error,
         "#{iban} is not one of Tuist's synced Qonto accounts. This tool only moves money between Tuist's own accounts; list_finance_accounts with provider qonto shows their IBANs."}

      account ->
        {:ok, %{account | iban: iban}}
    end
  end

  defp validate(currency, amount, reference) do
    cond do
      not Regex.match?(~r/\A[A-Z]{3}\z/, currency) ->
        {:error, "currency must be a three-letter code, for example USD."}

      not Regex.match?(~r/\A\d+(\.\d{1,2})?\z/, amount) or Decimal.compare(Decimal.new(amount), 0) != :gt ->
        {:error, "amount must be a positive amount with at most two decimals, for example 1234.56."}

      reference == "" or String.length(reference) > 140 ->
        {:error, "reference must be 1 to 140 characters."}

      true ->
        :ok
    end
  end

  # Wise treats a repeated customer transaction ID as the same transfer, so
  # deriving it from the request makes a retry return the first transfer.
  defp customer_transaction_id(parts) do
    <<a::32, b::16, _::4, c::12, _::2, d::62, _rest::binary>> =
      :crypto.hash(:sha256, Enum.join(parts, "\n"))

    <<a::32, b::16, 5::4, c::12, 2::2, d::62>>
    |> Base.encode16(case: :lower)
    |> then(fn <<p1::binary-8, p2::binary-4, p3::binary-4, p4::binary-4, p5::binary-12>> ->
      Enum.join([p1, p2, p3, p4, p5], "-")
    end)
  end
end
