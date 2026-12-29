max_unapproved_amount = "25000.00"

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

  The amount, memo, and note still come from an agent that may have read a
  forged invoice, and the note is what the approver in Mercury reads. So a
  request above #{max_unapproved_amount} USD also needs the caller's approval
  of that exact payment in Atlas before it reaches Mercury. It is not refused,
  because capital contributions are routinely larger. The limit applies to each
  request: Atlas does not add up several smaller ones.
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
          "maxLength" => 140,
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

  @max_unapproved_amount max_unapproved_amount

  @routing_info %{
    "ach" => "electronicRoutingInfo",
    "domesticWire" => "domesticWireRoutingInfo",
    "internationalWire" => "internationalWireRoutingInfo"
  }

  @impl EMCP.Tool
  def description do
    "Request a USD payment from a Mercury account to a recipient already saved in Mercury, for example a transfer from Tuist Inc. to Tuist GmbH. It moves nothing: Mercury holds it until a member with send-money permission, other than the person who created Atlas's Mercury write token, approves it in Mercury. Above #{@max_unapproved_amount} USD, the person you work for must first approve the exact request in Atlas: the first call returns a link, and the same call with identical arguments then queues it once. Never approve it yourself. New recipients and changed bank details are added in Mercury directly. Retrying the same request does not create a duplicate. Requires the finance:write scope, and only the configured payment initiators may call it, over their own MCP connection."
  end

  # The MCP server does not enforce string-keyed schemas, so an unlisted payment
  # method, which Mercury may well accept, would otherwise get through.
  def execute(conn, args) do
    # Some clients send null for an argument they leave out.
    args = compact(args)

    case ExJsonSchema.Validator.validate(ExJsonSchema.Schema.resolve(input_schema()), args) do
      :ok ->
        request_payment(conn, args)

      {:error, errors} ->
        {:error, "Invalid arguments: " <> Enum.map_join(errors, " ", fn {message, path} -> "#{path}: #{message}" end)}
    end
  end

  defp request_payment(conn, args) do
    method = args["payment_method"] || "ach"

    args =
      args
      |> Map.new(fn {key, value} -> {key, String.trim(value)} end)
      |> Map.reject(fn {key, value} -> value == "" and key in ["note", "purpose_details", "account_id"] end)

    memo = args["external_memo"]

    with :ok <- Tool.authorize_scope(conn, "finance:write", "Finance tools"),
         :ok <- Tool.authorize_named_caller(conn, Config.payment_initiator_emails(), "Mercury payment requests"),
         {:ok, source} <- fetch_mercury_source(args["source_key"]),
         {:ok, amount} <- normalize_amount(args["amount"]),
         :ok <- validate(memo, method, args),
         {:ok, account} <- resolve_account(source, args["account_id"]),
         {:ok, recipient} <- resolve_recipient(source, args["recipient"]),
         {:ok, recipient_account} <- recipient_account(recipient, method),
         body = request_body(source, account, recipient, amount, method, memo, args),
         payment = %{
           "source_key" => source.key,
           "account_id" => account.external_id,
           "recipient_id" => recipient["id"],
           "recipient_name" => recipient["name"],
           "recipient_account" => recipient_account,
           "amount" => amount,
           "payment_method" => method
         },
         :ok <- authorize_amount(conn, payment, account, body),
         {:ok, request, repeated} <- send_request(source, account, body, payment) do
      Audit.record("finance_mercury_payment.requested", %{
        target_type: "finance_mercury_payment",
        target_id: to_string(request["requestId"]),
        target_label: memo,
        metadata: Map.merge(payment, %{"external_memo" => memo, "status" => request["status"], "repeated" => repeated})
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
         message: message(request["status"], repeated)
       }}
    end
  end

  defp message(status, true) do
    "Mercury already had this exact request, so nothing new was queued. For a separate payment, change external_memo; Mercury refuses the same amount to the same recipient within 24 hours. " <>
      message(status, false)
  end

  defp message("pendingApproval", false) do
    "The payment waits for approval in Mercury. Ask a teammate with send-money permission, other than the person who created Atlas's Mercury write token, to approve it in Mercury's Approvals; nothing is sent before that."
  end

  defp message(status, false) when status in [nil, ""],
    do: "Mercury did not report the request's status. Check it in Mercury."

  defp message(status, false), do: "Mercury reports the request's status as #{status}. Check it in Mercury."

  defp send_request(source, account, body, payment) do
    result = Mercury.request_send_money(source, account.external_id, body)

    case result do
      {:ok, %{"requestId" => id} = request} when is_binary(id) ->
        {:ok, request, false}

      # Mercury answers a repeated idempotency key with the request it already has.
      {:error, {:http, 409, %{"requestId" => id} = request}} when is_binary(id) ->
        {:ok, request, true}

      {:error, reason} when reason in [:write_token_missing, :invalid_id] ->
        mercury(result)

      {:error, {:http, status, _body}} when status < 500 and status not in [408, 409] ->
        mercury(result)

      # Mercury may have queued the payment without telling us so.
      _unknown ->
        Audit.record("finance_mercury_payment.outcome_unknown", %{
          target_type: "finance_mercury_payment",
          target_id: body["idempotencyKey"],
          target_label: body["externalMemo"],
          metadata: Map.put(payment, "external_memo", body["externalMemo"])
        })

        {:error,
         "Mercury did not confirm the payment request, so it may or may not be queued. Check Mercury's Approvals before trying again, and only repeat the call with identical arguments."}
    end
  end

  # The approval page prints keys in alphabetical order, so what the agent wrote
  # comes after, and cannot push out of view, where the money goes.
  defp authorize_amount(conn, payment, account, body) do
    if Decimal.compare(Decimal.new(payment["amount"]), Decimal.new(@max_unapproved_amount)) == :gt do
      approval_args = %{
        "payment" => Map.merge(payment, %{"account_name" => account.name, "currency" => "USD"}),
        "text_written_by_agent" => Map.take(body, ["externalMemo", "note", "purpose"])
      }

      Tool.authorize_send(
        conn,
        "request-mercury-payment",
        approval_args,
        "A Mercury payment above #{@max_unapproved_amount} USD"
      )
    else
      :ok
    end
  end

  # Where the money goes for this payment method. A recipient's bank details
  # can be edited in Mercury later, so its ID alone does not tell who was paid.
  # The fingerprint covers all of them, so an approval stops matching when any
  # changes, without storing the full account number. It is keyed because an
  # account number is short enough to guess from a plain hash.
  defp recipient_account(recipient, method) do
    info = recipient[@routing_info[method]] || %{}
    required = if method == "internationalWire", do: ["iban", "swiftCode"], else: ["accountNumber", "routingNumber"]

    if Enum.all?(required, &(is_binary(info[&1]) and String.trim(info[&1]) != "")) do
      fingerprint =
        :hmac
        |> :crypto.mac(
          :sha256,
          AtlasWeb.Endpoint.config(:secret_key_base),
          :erlang.term_to_binary(info, [:deterministic])
        )
        |> Base.encode16(case: :lower)

      {:ok, info |> visible_details(method) |> Map.put("details_fingerprint", fingerprint)}
    else
      {:error, "#{recipient["name"]} has no #{method} bank details saved in Mercury. Add them in Mercury first."}
    end
  end

  defp visible_details(info, "internationalWire") do
    compact(%{
      "iban" => info["iban"],
      "swift_code" => info["swiftCode"],
      "bank_name" => get_in(info, ["bankDetails", "bankName"])
    })
  end

  defp visible_details(info, _method) do
    compact(%{
      "account_number_last4" => String.slice(info["accountNumber"], -4..-1//1),
      "routing_number" => info["routingNumber"],
      "bank_name" => info["bankName"]
    })
  end

  defp request_body(source, account, recipient, amount, method, memo, args) do
    purpose =
      if method != "ach" do
        %{"simple" => compact(%{"category" => args["purpose"], "additionalInfo" => args["purpose_details"]})}
      end

    compact(%{
      "recipientId" => recipient["id"],
      "amount" => Decimal.to_float(Decimal.new(amount)),
      "paymentMethod" => method,
      "externalMemo" => memo,
      "note" => args["note"],
      "purpose" => purpose
    })
    |> then(fn body ->
      Map.put(body, "idempotencyKey", idempotency_key(source.key, account.external_id, body))
    end)
  end

  # One spelling per amount, so "25000" and "025000.0" are the same payment.
  defp normalize_amount(amount) do
    if Regex.match?(~r/\A\d{1,12}(\.\d{1,2})?\z/, amount) and Decimal.compare(Decimal.new(amount), 0) == :gt do
      {:ok, amount |> Decimal.new() |> Decimal.round(2) |> Decimal.to_string(:normal)}
    else
      {:error, "amount must be a positive USD amount with at most two decimals, for example 100000.00."}
    end
  end

  defp validate(memo, method, args) do
    cond do
      memo == "" ->
        {:error, "external_memo must be 1 to 299 characters."}

      # NUL cannot be stored in the audit trail, and text direction controls
      # can disguise what an approver reads.
      Enum.any?(Map.values(args), &(&1 =~ ~r/[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]/u)) ->
        {:error, "Arguments must be single lines without control or formatting characters."}

      # maxLength counts an "e" with any number of accents as one character.
      field = Enum.find(Map.keys(args), &(length(String.codepoints(args[&1])) > max_length(&1))) ->
        {:error,
         "#{field} must have at most #{max_length(field)} characters, counting accents and joined symbols separately."}

      true ->
        validate_purpose(method, args["purpose"], args["purpose_details"])
    end
  end

  # Mercury refuses the wrong combination, which would waste an approval.
  defp validate_purpose("ach", _purpose, _details), do: :ok
  defp validate_purpose(method, nil, _details), do: {:error, "purpose is required for #{method} payments."}

  defp validate_purpose(_method, purpose, nil) when purpose in ["vendor", "contractor", "other"],
    do: {:error, "purpose_details is required when purpose is #{purpose}."}

  defp validate_purpose(_method, purpose, details)
       when is_binary(details) and purpose not in ["vendor", "contractor", "other", "subsidiary"],
       do: {:error, "Leave out purpose_details when purpose is #{purpose}."}

  defp validate_purpose(_method, _purpose, _details), do: :ok

  defp max_length(field), do: input_schema()["properties"][field]["maxLength"] || 299

  defp resolve_account(source, account_id) do
    with {:ok, accounts} <- mercury(Mercury.list_accounts(source)) do
      accounts = Enum.filter(accounts, &(&1.status == "active" and &1.currency == "USD"))

      candidates =
        if account_id,
          do: Enum.filter(accounts, &(&1.external_id == account_id)),
          else: Enum.filter(accounts, &(&1.main and &1.account_type == "checking"))

      case candidates do
        [account] ->
          {:ok, account}

        _none_or_many ->
          list = Enum.map_join(accounts, ", ", &"#{&1.name} (#{&1.external_id})")

          {:error,
           if(account_id,
             do: "No active USD Mercury account with ID #{account_id}. Mercury accounts: #{list}.",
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
  # it from the whole request makes a retry return the first one, and a
  # corrected note a new one.
  defp idempotency_key(source_key, account_id, body) do
    :sha256
    |> :crypto.hash(:erlang.term_to_binary({source_key, account_id, body}, [:deterministic]))
    |> Base.encode16(case: :lower)
  end
end
