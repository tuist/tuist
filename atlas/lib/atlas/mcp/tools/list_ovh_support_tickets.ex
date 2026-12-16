defmodule Atlas.MCP.Tools.ListOVHSupportTickets do
  @moduledoc "Lists the caller's OVHcloud US support tickets. See `Atlas.Integrations.OVHSupport`."

  use Atlas.MCP.Tool,
    name: "ovh_list_support_tickets",
    schema: %{
      "type" => "object",
      "properties" => %{
        "status" => %{"type" => "string", "enum" => ["open", "closed", "unknown"]},
        "serviceName" => %{
          "type" => "string",
          "minLength" => 1,
          "description" => "Only tickets about this service, for example a dedicated server's service name."
        },
        "minCreationDate" => %{
          "type" => "string",
          "format" => "date-time",
          "description" => "Only tickets opened at or after this time, e.g. 2026-11-26T00:00:00Z."
        },
        "limit" => %{
          "type" => "integer",
          "minimum" => 1,
          "maximum" => 50,
          "description" => "How many of the newest matching tickets to return with details (default 10)."
        }
      },
      "additionalProperties" => false
    },
    output_schema: %{
      "type" => "object",
      "required" => ["tickets", "total"],
      "properties" => %{
        "tickets" => %{"type" => "array", "items" => %{"type" => "object"}},
        "total" => %{"type" => "integer", "description" => "Matching tickets, including those beyond limit."}
      },
      "additionalProperties" => false
    }

  alias Atlas.Integrations.OVHSupport
  alias Atlas.MCP.Tool
  alias Atlas.MCP.Tools.ManageAccountConnections

  @impl EMCP.Tool
  def description do
    "[ovh-orders] List OVH US support tickets on your own OVH account through your ovh-orders connection, newest " <>
      "first, with ticketId, ticketNumber (the number OVH's console and emails show), subject, state, type, product, " <>
      "serviceName, creation and update dates and lastMessageFrom (support means OVH answered). Read a ticket's " <>
      "messages with ovh_get_support_ticket."
  end

  def execute(conn, args) do
    with true <- ManageAccountConnections.allowed_context?(conn),
         :ok <- Tool.authorize_authenticated(conn, "OVH support tickets"),
         :ok <- OVHSupport.validate(__MODULE__, args) do
      filters = for key <- ["status", "serviceName", "minCreationDate"], args[key], do: {String.to_atom(key), args[key]}
      OVHSupport.list_tickets(Tool.current_user(conn), filters, args["limit"] || 10)
    else
      false -> {:error, "Personal OVH support tickets are unavailable to shared Slack identities."}
      error -> error
    end
  end
end
