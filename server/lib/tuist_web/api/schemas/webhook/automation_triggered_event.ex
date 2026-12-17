defmodule TuistWeb.API.Schemas.Webhook.AutomationTriggeredEvent do
  @moduledoc """
  Envelope schema for the `automation.triggered` webhook event.
  """
  alias OpenApiSpex.Schema
  alias TuistWeb.API.Schemas.Webhook.Automation
  alias TuistWeb.API.Schemas.Webhook.ProjectEvent

  require OpenApiSpex

  OpenApiSpex.schema(%{
    title: "WebhookAutomationTriggeredEvent",
    description:
      "Fires when a test case, project event or regression triggers an automation with a Send webhook action targeting this endpoint.",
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
      object: ProjectEvent.automation_object(),
      automation: Automation
    }
  })
end
