defmodule TuistWeb.API.Schemas.Webhook.AutomationTriggeredEvent do
  @moduledoc """
  Envelope schema for the `automation.triggered` webhook event.
  """
  alias OpenApiSpex.Schema
  alias TuistWeb.API.Schemas.Webhook.Automation
  alias TuistWeb.API.Schemas.Webhook.ProjectEvent

  require OpenApiSpex

  @spend %{
    account_name: %Schema{type: :string},
    product: %Schema{type: :string},
    measure: %Schema{type: :string, enum: ["actual", "projected"]},
    amount_cents: %Schema{type: :integer, format: :int64},
    threshold_cents: %Schema{type: :integer, format: :int64},
    currency: %Schema{type: :string},
    period_start: %Schema{type: :string, format: :"date-time"},
    period_end: %Schema{type: :string, format: :"date-time"}
  }

  OpenApiSpex.schema(%{
    title: "WebhookAutomationTriggeredEvent",
    description:
      "Fires when a test case, project event, regression or spend threshold triggers an automation targeting this endpoint.",
    type: :object,
    required: [:id, :type, :created, :object, :automation],
    properties: %{
      id: %Schema{
        type: :string,
        format: :uuid,
        description: "UUID unique to this delivery. Use it to deduplicate when retries fire."
      },
      type: %Schema{
        type: :string,
        enum: ["automation.triggered"],
        description: "Discriminator for the event type."
      },
      created: %Schema{
        type: :integer,
        format: :int64,
        description: "Unix timestamp (seconds) at which Tuist enqueued the delivery."
      },
      object: ProjectEvent.automation_object([%Schema{type: :object, properties: @spend, required: Map.keys(@spend)}]),
      automation: Automation
    }
  })
end
