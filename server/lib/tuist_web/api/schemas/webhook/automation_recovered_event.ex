defmodule TuistWeb.API.Schemas.Webhook.AutomationRecoveredEvent do
  @moduledoc """
  Envelope schema for the `automation.recovered` webhook event.
  """
  alias OpenApiSpex.Schema
  alias TuistWeb.API.Schemas.Webhook.Automation
  alias TuistWeb.API.Schemas.Webhook.TestCase

  require OpenApiSpex

  OpenApiSpex.schema(%{
    title: "WebhookAutomationRecoveredEvent",
    description:
      "Fires when the automation's recovery condition was met for a test case it had triggered for, and the automation has a Send webhook action targeting this endpoint.",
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
        enum: ["automation.recovered"],
        description: "Discriminator for the event type."
      },
      created: %Schema{
        type: :integer,
        format: :int64,
        description: "Unix timestamp (seconds) at which Tuist enqueued the delivery."
      },
      object: TestCase,
      automation: Automation
    }
  })
end
