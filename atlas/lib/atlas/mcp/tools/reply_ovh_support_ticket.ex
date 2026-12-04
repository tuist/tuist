defmodule Atlas.MCP.Tools.ReplyOVHSupportTicket do
  @moduledoc """
  Replies to an OVHcloud US support ticket as the caller, once they approve the
  exact call (`ovh-orders`/`reply-support-ticket`). See `Atlas.Integrations.OVHSupport`.
  """

  use Atlas.MCP.Tool,
    name: "ovh_reply_support_ticket",
    schema: %{
      "type" => "object",
      "required" => ["ticketId", "body"],
      "properties" => %{
        "ticketId" => %{"type" => "integer", "description" => "The ticketId from ovh_list_support_tickets."},
        "body" => %{"type" => "string", "minLength" => 1, "description" => "The reply, in plain text."}
      },
      "additionalProperties" => false
    },
    output_schema: %{
      "type" => "object",
      "required" => ["ticketId", "ticketNumber", "replied"],
      "properties" => %{
        "ticketId" => %{"type" => "integer"},
        "ticketNumber" => %{"type" => "integer"},
        "replied" => %{"type" => "boolean"}
      },
      "additionalProperties" => false
    }

  alias Atlas.Integrations.OVHSupport
  alias Atlas.MCP.Tool

  @impl EMCP.Tool
  def description do
    "[ovh-orders] Reply to an open OVH US support ticket on your own OVH account, as you, through your ovh-orders " <>
      "connection. Each call needs its own approval: the first call files a request and returns a link, the person " <>
      "approves it in Atlas, and the same call with identical arguments then posts the reply once."
  end

  def execute(conn, args) do
    with :ok <- Tool.authorize_authenticated(conn, "OVH support tickets"),
         :ok <- OVHSupport.validate(__MODULE__, args),
         user = Tool.current_user(conn),
         {:ok, ticket} <- OVHSupport.fetch_ticket(user, args["ticketId"]),
         :ok <- open(ticket),
         :ok <- OVHSupport.approve(conn, "reply-support-ticket", args, "Replying to OVH ticket #{label(ticket)}"),
         :ok <- OVHSupport.reply(user, args["ticketId"], args["body"]) do
      {:ok, %{ticketId: ticket["ticketId"], ticketNumber: ticket["ticketNumber"], replied: true}}
    end
  end

  # Checked before asking for approval, so a person is not asked to approve a
  # reply OVH would refuse.
  defp open(%{"state" => "closed"} = ticket),
    do: {:error, "OVH ticket #{label(ticket)} is closed. Open a new ticket with ovh_create_support_ticket instead."}

  defp open(_ticket), do: :ok

  defp label(ticket), do: "#{ticket["ticketNumber"]} (#{inspect(ticket["subject"])})"
end
