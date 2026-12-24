defmodule Atlas.MCP.Tools.FinanceRequestMercuryPayment do
  @moduledoc """
  Queues a payment from a Mercury account to one of the organization's saved
  Mercury recipients, for example a capital contribution from Tuist Inc. to
  Tuist GmbH. Nothing moves until someone approves it in Mercury.

  It uses Mercury's request-send-money endpoint, which Mercury always holds
  for approval by a member with send-money permission who did not create the
  API token. The token therefore cannot approve its own payments, whatever the
  approval rules say. Recipients are only ever created in Mercury, so bank
  details from a forged email cannot reach a payment through this tool.
  """

  use Atlas.MCP.Tool,
    name: "finance_request_mercury_payment",
    schema: %{
      "type" => "object",
      "properties" => %{
        "source_key" => %{
          "type" => "string",
          "description" => "Key of the Mercury finance source (from list_finance_accounts)."
        },
        "recipient" => %{
          "type" => "string",
          "description" =>
            "Name, nickname, or ID of a recipient already saved in Mercury. An unknown or ambiguous name returns the matching recipients."
        },
        "amount" => %{
          "type" => "string",
          "description" => "Amount in USD with at most two decimals, for example 100000.00."
        },
        "payment_method" => %{
          "type" => "string",
          "enum" => ["ach", "domesticWire", "internationalWire"],
          "description" => "How Mercury sends it. Defaults to ach."
        },
        "external_memo" => %{
          "type" => "string",
          "maxLength" => 299,
          "description" => "Reference the recipient sees, for example \"Zahlung freie Kapitalrücklage 2026 / 3\"."
        },
        "note" => %{
          "type" => "string",
          "maxLength" => 280,
          "description" => "Internal note shown on the transaction in Mercury and to the approver."
        },
        "purpose" => %{
          "type" => "string",
          "enum" => [
            "employee",
            "landlord",
            "vendor",
            "contractor",
            "subsidiary",
            "transferToMyExternalAccount",
            "forGoodsOrServices",
            "savingsOrInvestments",
            "expenses",
            "other"
          ],
          "description" => "Purpose of the payment. Required for wires, ignored for ACH."
        },
        "purpose_details" => %{
          "type" => "string",
          "description" =>
            "Name or description that goes with the purpose. Required for vendor, contractor, and other; optional for subsidiary."
        },
        "account_id" => %{
          "type" => "string",
          "description" =>
            "Mercury account to pay from (external_id from list_finance_accounts). Defaults to the only Mercury checking account."
        }
      },
      "required" => ["source_key", "recipient", "amount", "external_memo"],
      "additionalProperties" => false
    },
    output_schema: %{
      "type" => "object",
      "properties" => %{
        "request_id" => %{"type" => "string"},
        "status" => %{"type" => ["string", "null"]},
        "amount" => %{"type" => ["number", "null"]},
        "recipient" => %{"type" => "string"},
        "account" => %{"type" => "string"},
        "payment_method" => %{"type" => "string"},
        "approvers_required" => %{"type" => ["integer", "null"]},
        "message" => %{"type" => "string"}
      },
      "required" => [
        "request_id",
        "status",
        "amount",
        "recipient",
        "account",
        "payment_method",
        "approvers_required",
        "message"
      ],
      "additionalProperties" => false
    }

  alias Atlas.Audit
  alias Atlas.Finance.Config
  alias Atlas.Finance.Providers.Mercury
  alias Atlas.MCP.Tool

  @impl EMCP.Tool
  def description do
    "Request a USD payment from a Mercury account to a recipient already saved in Mercury, for example a transfer from Tuist Inc. to Tuist GmbH. It moves nothing: Mercury holds it until a member with send-money permission, other than the person who created Atlas's Mercury write token, approves it in Mercury. New recipients and changed bank details are added in Mercury directly. Retrying the same request does not create a duplicate. Requires the finance:write scope, and only the configured payment initiators may call it, over their own MCP connection."
  end

  def execute(conn, %{"source_key" => source_key, "recipient" => recipient, "amount" => amount} = args) do
    amount = String.trim(amount)
    method = args["payment_method"] || "ach"
    memo = String.trim(args["external_memo"] || "")

    with :ok <- Tool.authorize_scope(conn, "finance:write", "Finance tools"),
         :ok <- Tool.authorize_named_caller(conn, Config.payment_initiator_emails(), "Mercury payment requests"),
         {:ok, source} <- fetch_mercury_source(source_key),
         :ok <- validate(amount, memo, method, args),
         {:ok, account} <- resolve_account(source, args["account_id"]),
         {:ok, recipient} <- resolve_recipient(source, String.trim(recipient)),
         body = request_body(source, account, recipient, amount, method, memo, args),
         {:ok, request} <- mercury(Mercury.request_send_money(source, account.external_id, body)) do
      Audit.record("finance_mercury_payment.requested", %{
        target_type: "finance_mercury_payment",
        target_id: to_string(request["requestId"]),
        target_label: memo,
        metadata: %{
          "source_key" => source_key,
          "account_id" => account.external_id,
          "recipient_id" => recipient["id"],
          "recipient_name" => recipient["name"],
          "amount" => amount,
          "payment_method" => method,
          "external_memo" => memo
        }
      })

      {:ok,
       %{
         request_id: to_string(request["requestId"]),
         status: request["status"],
         amount: request["amount"],
         recipient: recipient["name"],
         account: account.name,
         payment_method: method,
         approvers_required: request["numberOfApproversRequired"],
         message:
           "The payment waits for approval in Mercury. Ask a teammate with send-money permission, other than the person who created Atlas's Mercury write token, to approve it in Mercury's Approvals; nothing is sent before that."
       }}
    end
  end

  def execute(_conn, _args), do: {:error, "source_key, recipient, amount, and external_memo are required."}

  defp request_body(source, account, recipient, amount, method, memo, args) do
    note = args["note"] && String.trim(args["note"])

    purpose =
      if method != "ach" do
        %{"simple" => compact(%{"category" => args["purpose"], "additionalInfo" => args["purpose_details"]})}
      end

    compact(%{
      "recipientId" => recipient["id"],
      "amount" => Decimal.to_float(Decimal.new(amount)),
      "paymentMethod" => method,
      "externalMemo" => memo,
      "note" => if(note != "", do: note),
      "purpose" => purpose,
      "idempotencyKey" => idempotency_key([source.key, account.external_id, recipient["id"], amount, method, memo])
    })
  end

  defp validate(amount, memo, method, args) do
    cond do
      not Regex.match?(~r/\A\d+(\.\d{1,2})?\z/, amount) or Decimal.compare(Decimal.new(amount), 0) != :gt ->
        {:error, "amount must be a positive USD amount with at most two decimals, for example 100000.00."}

      memo == "" or String.length(memo) > 299 ->
        {:error, "external_memo must be 1 to 299 characters."}

      method != "ach" and is_nil(args["purpose"]) ->
        {:error, "purpose is required for #{method} payments."}

      true ->
        :ok
    end
  end

  defp resolve_account(source, account_id) do
    with {:ok, accounts} <- mercury(Mercury.list_accounts(source)) do
      candidates =
        if account_id,
          do: Enum.filter(accounts, &(&1.external_id == account_id)),
          else: Enum.filter(accounts, &(&1.main and &1.account_type == "checking" and &1.status == "active"))

      case candidates do
        [account] ->
          {:ok, account}

        _none_or_many ->
          list = Enum.map_join(accounts, ", ", &"#{&1.name} (#{&1.external_id})")

          {:error,
           if(account_id,
             do: "No Mercury account with ID #{account_id}. Mercury accounts: #{list}.",
             else: "Pass account_id to pick the Mercury account to pay from: #{list}."
           )}
      end
    end
  end

  defp resolve_recipient(source, wanted) do
    with {:ok, recipients} <- mercury(Mercury.list_recipients(source)) do
      active = Enum.filter(recipients, &(&1["status"] != "deleted"))
      key = String.downcase(wanted)

      matches =
        case Enum.filter(active, &(&1["id"] == wanted)) do
          [] -> Enum.filter(active, &(key in names(&1)))
          by_id -> by_id
        end

      case matches do
        [recipient] ->
          {:ok, recipient}

        [] ->
          similar = Enum.filter(active, fn recipient -> Enum.any?(names(recipient), &String.contains?(&1, key)) end)

          {:error,
           "No saved Mercury recipient is named '#{wanted}'#{describe(similar, "Similar ones")}. Atlas only pays recipients saved in Mercury; add a new one in Mercury first, after checking its bank details through a channel you trust."}

        many ->
          {:error, "Several Mercury recipients match '#{wanted}'#{describe(many, "Pass one ID")}."}
      end
    end
  end

  defp names(recipient),
    do: for(name <- [recipient["name"], recipient["nickname"]], is_binary(name), do: String.downcase(String.trim(name)))

  defp describe([], _label), do: ""

  defp describe(recipients, label) do
    list =
      Enum.map_join(recipients, "; ", fn recipient ->
        [recipient["name"], recipient["nickname"]]
        |> Enum.reject(&is_nil/1)
        |> Enum.join(" / ")
        |> Kernel.<>(" (#{recipient["id"]}, #{recipient["defaultPaymentMethod"]})")
      end)

    ". #{label}: #{list}"
  end

  defp mercury({:ok, body}), do: {:ok, body}

  defp mercury({:error, :write_token_missing}),
    do:
      {:error,
       "The Mercury source has no write token. Set MERCURY_WRITE_API_TOKEN to a Custom token with the Send Money with Approval scope."}

  defp mercury({:error, {:http, status, body}}),
    do: {:error, "Mercury rejected the request (HTTP #{status}): #{inspect(body)}"}

  defp mercury({:error, reason}), do: {:error, "Could not reach Mercury: #{inspect(reason)}"}

  defp fetch_mercury_source(source_key) do
    case Config.fetch_source(source_key) do
      {:ok, %{provider: :mercury} = source} ->
        {:ok, source}

      _other ->
        keys = for %{provider: :mercury, key: key} <- Config.configured_sources(), do: key
        {:error, "No Mercury finance source with key '#{source_key}'. Mercury source keys: #{Enum.join(keys, ", ")}."}
    end
  end

  defp compact(map), do: map |> Enum.reject(fn {_key, value} -> is_nil(value) end) |> Map.new()

  # Mercury treats a repeated idempotency key as the same request, so deriving
  # it from the request makes a retry return the first one.
  defp idempotency_key(parts), do: :sha256 |> :crypto.hash(Enum.join(parts, "\n")) |> Base.encode16(case: :lower)
end
