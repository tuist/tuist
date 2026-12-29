defmodule Atlas.MCP.Tools.CaptureAccountContext do
  @moduledoc false

  use Atlas.MCP.Tool,
    name: "capture_account_context",
    schema: %{
      "type" => "object",
      "required" => ["submission_id", "occurred_at", "summary"],
      "properties" =>
        Map.merge(Atlas.MCP.AccountLookup.identifier_schema_properties(), %{
          "submission_id" => %{
            "type" => "string",
            "pattern" => "^[A-Za-z0-9._:-]{1,128}$",
            "description" =>
              "Stable client ID unique to this submission by this caller. Reuse with unchanged details on retry."
          },
          "occurred_at" => %{
            "type" => "string",
            "description" => "When it happened: YYYY-MM-DD (midnight UTC) or an ISO 8601 timestamp with timezone."
          },
          "summary" => %{
            "type" => "string",
            "maxLength" => 1000,
            "description" =>
              "One line of relevant business facts for the shared account timeline. Omit private details and transcripts."
          }
        }),
      "additionalProperties" => false
    },
    output_schema: %{
      "type" => "object",
      "required" => ["account_id", "event_id", "submission_id", "occurred_at", "status"],
      "properties" => %{
        "account_id" => %{"type" => "string"},
        "event_id" => %{"type" => "string"},
        "submission_id" => %{"type" => "string"},
        "occurred_at" => %{"type" => "string"},
        "status" => %{"type" => "string", "enum" => ["created", "duplicate"]}
      },
      "additionalProperties" => false
    }

  alias Atlas.Accounts.ContextCapture
  alias Atlas.MCP.AccountLookup
  alias Atlas.MCP.Tool
  alias Atlas.Users

  @impl EMCP.Tool
  def description do
    "Record dated sales evidence for one account (account_id, account_key or handle) and queue sales reconciliation. Returns an event receipt, not a stage decision. Use create_account_note for general notes."
  end

  def execute(conn, args) do
    with :ok <- Tool.authorize_authenticated(conn),
         {:ok, author} <- capture_author(conn),
         :ok <- validate_arguments(args),
         {:ok, account} <- AccountLookup.resolve(args),
         {:ok, {event, status}} <- ContextCapture.capture(account, author, args) do
      {:ok,
       %{
         account_id: account.id,
         event_id: event.id,
         submission_id: args["submission_id"],
         occurred_at: Tool.iso8601(event.occurred_at),
         status: Atom.to_string(status)
       }}
    end
  end

  defp capture_author(conn) do
    if Tool.shared_slack_session?(conn) do
      with true <- Tool.has_scope?(conn, "accounts:write"),
           {:ok, id} <- Atlas.UUIDv7.cast(get_in(conn.assigns, [:mcp_claims, "slack_requester_user_id"])),
           requester = Users.get_user(id),
           true <- Users.has_scope?(requester, "accounts:write") do
        {:ok, requester}
      else
        _ -> {:error, "Account capture requires a verified Slack requester with accounts:write."}
      end
    else
      {:ok, Tool.current_user(conn)}
    end
  end

  defp validate_arguments(args) do
    cond do
      Map.keys(args) -- Map.keys(input_schema()["properties"]) != [] ->
        {:error, "Only an account identifier, submission_id, occurred_at and summary are accepted."}

      map_size(Map.take(args, ~w(account_id account_key handle))) != 1 ->
        {:error, "Provide exactly one of account_id, account_key or handle."}

      Map.has_key?(args, "account_id") and Atlas.UUIDv7.cast(args["account_id"]) == :error ->
        {:error, "Provide a valid account_id UUID."}

      true ->
        :ok
    end
  end
end
