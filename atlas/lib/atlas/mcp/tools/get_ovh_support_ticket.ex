defmodule Atlas.MCP.Tools.GetOVHSupportTicket do
  @moduledoc "Reads one of the caller's OVHcloud US support tickets with its messages. See `Atlas.Integrations.OVHSupport`."

  use Atlas.MCP.Tool,
    name: "ovh_get_support_ticket",
    schema: %{
      "type" => "object",
      "properties" => %{
        "ticketId" => %{"type" => "integer", "description" => "The ticketId from ovh_list_support_tickets."},
        "ticketNumber" => %{
          "type" => "integer",
          "description" => "Instead of ticketId: the ticket number OVH's console and emails show, e.g. 789792."
        }
      },
      "additionalProperties" => false
    },
    output_schema: %{
      "type" => "object",
      "required" => ["ticket", "messages"],
      "properties" => %{
        "ticket" => %{"type" => "object"},
        "messages" => %{
          "type" => "array",
          "description" => "Oldest first; from is customer or support.",
          "items" => %{"type" => "object"}
        }
      },
      "additionalProperties" => false
    }

  alias Atlas.Integrations.OVHSupport
  alias Atlas.MCP.Tool
  alias Atlas.MCP.Tools.ManageAccountConnections

  @impl EMCP.Tool
  def description do
    "[ovh-orders] Read an OVH US support ticket on your own OVH account and its messages, oldest first, through " <>
      "your ovh-orders connection. Pass ticketId, or the ticketNumber OVH's console and emails show."
  end

  def execute(conn, args) do
    with true <- ManageAccountConnections.allowed_context?(conn),
         :ok <- Tool.authorize_authenticated(conn, "OVH support tickets"),
         :ok <- OVHSupport.validate(__MODULE__, args) do
      OVHSupport.get_ticket(Tool.current_user(conn), args)
    else
      false -> {:error, "Personal OVH support tickets are unavailable to shared Slack identities."}
      error -> error
    end
  end
end
