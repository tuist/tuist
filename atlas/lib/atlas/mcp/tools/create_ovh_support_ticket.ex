defmodule Atlas.MCP.Tools.CreateOVHSupportTicket do
  @moduledoc """
  Opens an OVHcloud US support ticket as the caller, once they approve the exact
  call (`ovh-orders`/`create-support-ticket`). See `Atlas.Integrations.OVHSupport`.
  """

  use Atlas.MCP.Tool,
    name: "ovh_create_support_ticket",
    schema: %{
      "type" => "object",
      "required" => ["subject", "body"],
      "properties" => %{
        "subject" => %{"type" => "string", "minLength" => 1, "maxLength" => 255},
        "body" => %{"type" => "string", "minLength" => 1, "description" => "The first message, in plain text."},
        "type" => %{
          "type" => "string",
          "enum" => ["genericRequest", "criticalIntervention"],
          "description" => "genericRequest unless a production service is down."
        },
        "category" => %{"type" => "string", "enum" => ["assistance", "billing", "incident"]},
        "subcategory" => %{
          "type" => "string",
          "enum" => ["alerts", "autorenew", "bill", "down", "inProgress", "new", "other", "perfs", "start", "usage"]
        },
        "product" => %{
          "type" => "string",
          "enum" =>
            ~w(adsl cdn dedicated dedicated-billing dedicated-other dedicatedcloud domain exchange fax hosting housing iaas mail network publiccloud sms ssl storage telecom-billing telecom-other vac voip vps web-billing web-other),
          "description" => "The product the ticket is about, e.g. dedicated for a dedicated server or its order."
        },
        "serviceName" => %{
          "type" => "string",
          "minLength" => 1,
          "description" =>
            "The service the ticket is about, e.g. a dedicated server's service name. An order is not a service: " <>
              "name its order ID in the subject and body."
        }
      },
      "additionalProperties" => false
    },
    output_schema: %{
      "type" => "object",
      "required" => ["ticketId"],
      "properties" => %{
        "ticketId" => %{"type" => "integer"},
        "ticketNumber" => %{"type" => "integer"},
        "messageId" => %{"type" => "integer"}
      },
      "additionalProperties" => false
    }

  alias Atlas.Integrations.OVHSupport
  alias Atlas.MCP.Tool

  @impl EMCP.Tool
  def description do
    "[ovh-orders] Open an OVH US support ticket on your own OVH account, as you, through your ovh-orders " <>
      "connection. Each call needs its own approval: the first call files a request and returns a link, the person " <>
      "approves it in Atlas, and the same call with identical arguments then opens the ticket once. Check " <>
      "ovh_list_support_tickets for an existing ticket first, and follow it with ovh_get_support_ticket."
  end

  def execute(conn, args) do
    with :ok <- Tool.authorize_authenticated(conn, "OVH support tickets"),
         :ok <- OVHSupport.validate(__MODULE__, args),
         :ok <-
           OVHSupport.approve(conn, "create-support-ticket", args, "Opening OVH ticket #{inspect(args["subject"])}") do
      OVHSupport.create_ticket(Tool.current_user(conn), args)
    end
  end
end
