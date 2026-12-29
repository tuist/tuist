defmodule Atlas.MCP.Tools.SendAccountEmail do
  @moduledoc """
  Sends one transactional email to a primary recipient, addressed either
  directly or through the account whose billing contact should receive it, with
  any other contacts copied in CC on the same message.
  """

  use Atlas.MCP.Tool,
    name: "send_account_email",
    schema: %{
      "type" => "object",
      "description" =>
        "Provide either email, or one of account_id, account_key, or handle to address the account's billing contact.",
      "required" => ["subject", "body_markdown"],
      "properties" =>
        Map.merge(Atlas.MCP.AccountLookup.identifier_schema_properties(), %{
          "email" => %{
            "type" => "string",
            "description" => "Recipient address. Takes precedence over the account identifiers."
          },
          "cc_emails" => %{
            "type" => "array",
            "items" => %{"type" => "string"},
            "description" => "Addresses copied on the same email. Duplicates and the primary recipient are dropped."
          },
          "recipient_name" => %{"type" => "string"},
          "subject" => %{"type" => "string"},
          "body_markdown" => %{"type" => "string"},
          "from_name" => %{"type" => "string"},
          "from_email" => %{"type" => "string"},
          "reply_to_email" => %{"type" => "string"}
        })
    },
    output_schema: %{
      "type" => "object",
      "properties" => %{
        "delivery" => Atlas.MCP.Serializers.GTMEmail.delivery_schema(),
        "duplicate" => %{"type" => "boolean"}
      },
      "required" => ["delivery", "duplicate"],
      "additionalProperties" => false
    }

  alias Atlas.Accounts.Account
  alias Atlas.GTM
  alias Atlas.MCP.AccountLookup
  alias Atlas.MCP.Serializers.GTMEmail
  alias Atlas.MCP.Tool

  @account_identifiers ~w(account_id account_key handle)

  @impl EMCP.Tool
  def description do
    "Send a single transactional email, such as a billing, pricing, or contract notice, to one primary recipient. To reach several contacts at one organization, send one email to the primary contact and list the others in cc_emails rather than sending separate copies. Unlike send_email_broadcast this carries no unsubscribe footer and ignores subscriber status, so a recipient who left a marketing audience still receives it. Only call it when the user explicitly asks to send. Every send needs that person's approval of the exact message: the first call files a request and returns a link, the person approves it in Atlas, and the same call with identical arguments then queues delivery once. Never approve it yourself. Emails leave from, and take replies at, the company address Atlas is configured with, so omit from_email and reply_to_email."
  end

  def execute(conn, args) do
    # Nobody should approve a message that would then be refused.
    with :ok <- GTM.validate_direct_email_addresses(args),
         {:ok, recipient_email, account} <- resolve_recipient(args),
         message =
           args
           |> Map.take(~w(recipient_name cc_emails subject body_markdown from_name from_email reply_to_email))
           |> Map.put("recipient_email", recipient_email),
         :ok <-
           Tool.authorize_send(
             conn,
             "send-account-email",
             Map.put(message, "account_key", account && account.account_key),
             "Sending email"
           ),
         {:ok, result} <- GTM.queue_direct_email(Map.put(message, "account", account), Tool.current_user(conn)) do
      {:ok, %{delivery: GTMEmail.delivery(result.delivery), duplicate: result.duplicate}}
    else
      {:error, {:invalid, field, message}} ->
        {:error, "Could not queue email: #{field} #{message}."}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:error, "Could not queue email: #{Tool.format_changeset_errors(changeset)}"}

      {:error, reason} when is_binary(reason) ->
        {:error, reason}

      {:error, reason} ->
        {:error, "Could not queue email: #{inspect(reason)}"}
    end
  end

  defp resolve_recipient(%{"email" => email} = args) when is_binary(email) and email != "" do
    case account_identifiers(args) do
      %{} = identifiers when map_size(identifiers) > 0 ->
        with {:ok, account} <- AccountLookup.resolve(identifiers), do: {:ok, email, account}

      _identifiers ->
        {:ok, email, nil}
    end
  end

  defp resolve_recipient(args) do
    case account_identifiers(args) do
      %{} = identifiers when map_size(identifiers) > 0 ->
        with {:ok, account} <- AccountLookup.resolve(identifiers),
             {:ok, email} <- billing_email(account) do
          {:ok, email, account}
        end

      _identifiers ->
        {:error, "Provide email, or one of account_id, account_key, or handle."}
    end
  end

  defp account_identifiers(args) do
    args
    |> Map.take(@account_identifiers)
    |> Map.filter(fn {_key, value} -> is_binary(value) and value != "" end)
  end

  # Contractual mail goes to the contact the account nominated for it. Anything
  # else would be a guess about who is entitled to a price or contract notice,
  # so the caller is asked for the address instead.
  defp billing_email(%Account{billing: %{email: email}}) when is_binary(email) and email != "" do
    {:ok, email}
  end

  defp billing_email(%Account{} = account) do
    {:error, "Account #{account.account_key} has no billing email. Pass email explicitly to choose the recipient."}
  end
end
