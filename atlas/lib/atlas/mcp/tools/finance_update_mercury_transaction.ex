defmodule Atlas.MCP.Tools.FinanceUpdateMercuryTransaction do
  @moduledoc """
  Sets the note and the custom category of a Mercury transaction, for example
  to explain a payment to the tax adviser or to recategorize a SAFE wire that
  Mercury filed as revenue.

  Mercury's API cannot set the GL code that its accounting integration (Xero)
  syncs: that stays a step in Mercury's accounting view.
  """

  use Atlas.MCP.Tool,
    name: "finance_update_mercury_transaction",
    schema: %{
      "type" => "object",
      "properties" => %{
        "source_key" => %{
          "type" => "string",
          "description" => "Key of the Mercury finance source (from list_finance_accounts)."
        },
        "transaction_external_id" => %{
          "type" => "string",
          "description" => "The Mercury transaction ID (external_id from list_finance_transactions)."
        },
        "note" => %{
          "type" => "string",
          "maxLength" => 280,
          "description" => "Internal note to set on the transaction. An empty string clears it."
        },
        "category" => %{
          "type" => "string",
          "description" =>
            "Name or ID of one of the organization's custom Mercury categories. An empty string clears it. An unknown name returns the available categories."
        }
      },
      "required" => ["source_key", "transaction_external_id"],
      "additionalProperties" => false
    },
    output_schema: %{
      "type" => "object",
      "properties" => %{
        "transaction_external_id" => %{"type" => "string"},
        "note" => %{"type" => ["string", "null"]},
        "category" => %{"type" => ["string", "null"]},
        "message" => %{"type" => "string"}
      },
      "required" => ["transaction_external_id", "note", "category", "message"],
      "additionalProperties" => false
    }

  alias Atlas.Audit
  alias Atlas.Finance.Config
  alias Atlas.Finance.Providers.Mercury
  alias Atlas.MCP.Tool

  @impl EMCP.Tool
  def description do
    "Set the note and/or the custom category of a Mercury transaction, for example to explain a payment or to fix a SAFE wire categorized as revenue. Pass note, category, or both; an empty string clears either. Mercury's API cannot change the accounting (Xero) GL code; that must be changed in Mercury. Requires the finance:write scope."
  end

  def execute(conn, %{"source_key" => source_key, "transaction_external_id" => transaction_id} = args) do
    with :ok <- Tool.authorize_scope(conn, "finance:write", "Finance tools"),
         {:ok, source} <- fetch_mercury_source(source_key),
         :ok <- require_change(args),
         {:ok, body} <- update_body(source, args),
         {:ok, transaction} <- mercury(Mercury.update_transaction(source, transaction_id, body)) do
      category = get_in(transaction, ["categoryData", "name"])

      Audit.record("finance_mercury_transaction.updated", %{
        target_type: "finance_transaction",
        target_id: transaction_id,
        target_label: transaction["counterpartyName"],
        metadata: %{"source_key" => source_key, "note" => transaction["note"], "category" => category}
      })

      {:ok,
       %{
         transaction_external_id: transaction_id,
         note: transaction["note"],
         category: category,
         message: "Updated the transaction in Mercury. Atlas shows the change after its next Mercury sync."
       }}
    end
  end

  def execute(_conn, _args), do: {:error, "source_key and transaction_external_id are required."}

  defp require_change(args) do
    if Map.has_key?(args, "note") or Map.has_key?(args, "category"),
      do: :ok,
      else: {:error, "Pass note, category, or both."}
  end

  defp update_body(source, args) do
    body = if Map.has_key?(args, "note"), do: %{"note" => blank_to_nil(args["note"])}, else: %{}

    case Map.fetch(args, "category") do
      :error ->
        {:ok, body}

      {:ok, category} ->
        case blank_to_nil(category) do
          nil ->
            {:ok, Map.put(body, "categoryId", nil)}

          category ->
            with {:ok, id} <- resolve_category(source, category), do: {:ok, Map.put(body, "categoryId", id)}
        end
    end
  end

  defp resolve_category(source, category) do
    with {:ok, categories} <- mercury(Mercury.list_categories(source)) do
      wanted = String.downcase(category)

      case Enum.find(categories, &(&1["id"] == category or String.downcase(&1["name"] || "") == wanted)) do
        %{"id" => id} ->
          {:ok, id}

        nil ->
          names = categories |> Enum.map(& &1["name"]) |> Enum.sort() |> Enum.join(", ")
          {:error, "Mercury has no category '#{category}'. Its categories: #{names}."}
      end
    end
  end

  defp mercury({:ok, body}), do: {:ok, body}

  defp mercury({:error, :write_token_missing}),
    do:
      {:error,
       "The Mercury source has no write token. Set MERCURY_WRITE_API_TOKEN to a Custom token with the Update Transactions scope."}

  defp mercury({:error, :invalid_id}),
    do:
      {:error,
       "transaction_external_id must be a Mercury transaction ID, a UUID (external_id from list_finance_transactions)."}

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

  defp blank_to_nil(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp blank_to_nil(_value), do: nil
end
