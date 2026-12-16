defmodule Atlas.MCP.Tools.CloseOVHSupportTicket do
  @moduledoc """
  Closes an OVHcloud US support ticket as the caller, once they approve the exact
  call (`ovh-orders`/`close-support-ticket`). See `Atlas.Integrations.OVHSupport`.
  """

  use Atlas.MCP.Tool,
    name: "ovh_close_support_ticket",
    schema: %{
      "type" => "object",
      "required" => ["ticketId"],
      "properties" => %{
        "ticketId" => %{"type" => "integer", "description" => "The ticketId from ovh_list_support_tickets."}
      },
      "additionalProperties" => false
    },
    output_schema: %{
      "type" => "object",
      "required" => ["ticketId", "ticketNumber", "changed"],
      "properties" => %{
        "ticketId" => %{"type" => "integer"},
        "ticketNumber" => %{"type" => "integer"},
        "changed" => %{"type" => "boolean"}
      },
      "additionalProperties" => false
    }

  alias Atlas.Integrations.OVHSupport
  alias Atlas.MCP.Tool

  @impl EMCP.Tool
  def description do
    "[ovh-orders] Close an OVH US support ticket on your own OVH account, as you, through your ovh-orders " <>
      "connection. Each call needs its own approval: the first call files a request and returns a link, the person " <>
      "approves it in Atlas, and the same call with identical arguments then closes it once. A closed ticket is " <>
      "left alone."
  end

  def execute(conn, args) do
    with :ok <- Tool.authorize_authenticated(conn, "OVH support tickets"),
         :ok <- OVHSupport.validate(__MODULE__, args),
         user = Tool.current_user(conn),
         {:ok, ticket} <- OVHSupport.fetch_ticket(user, args["ticketId"]) do
      result = %{ticketId: ticket["ticketId"], ticketNumber: ticket["ticketNumber"], changed: false}

      cond do
        ticket["state"] == "closed" ->
          {:ok, result}

        ticket["canBeClosed"] == false ->
          {:error, "OVH does not allow closing ticket #{ticket["ticketNumber"]} yet."}

        true ->
          with :ok <- OVHSupport.approve(conn, "close-support-ticket", args, "Closing OVH ticket #{label(ticket)}"),
               :ok <- OVHSupport.close(user, args["ticketId"]) do
            {:ok, %{result | changed: true}}
          end
      end
    end
  end

  defp label(ticket), do: "#{ticket["ticketNumber"]} (#{inspect(ticket["subject"])})"
end
