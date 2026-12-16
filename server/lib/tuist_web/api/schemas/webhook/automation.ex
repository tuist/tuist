defmodule TuistWeb.API.Schemas.Webhook.Automation do
  @moduledoc """
  The `automation` payload of `automation.*` webhook events. Mirrors the
  map built in `Tuist.Webhooks.Dispatcher.dispatch_automation_event/4`.
  """
  alias OpenApiSpex.Schema

  require OpenApiSpex

  OpenApiSpex.schema(%{
    title: "WebhookAutomation",
    description: "The automation whose Send webhook action produced the event.",
    type: :object,
    required: [:id, :name, :monitor_type],
    properties: %{
      id: %Schema{type: :string, format: :uuid, description: "Identifier of the automation."},
      name: %Schema{type: :string, description: "Name of the automation."},
      monitor_type: %Schema{
        type: :string,
        enum: ["flakiness_rate", "flaky_run_count", "reliability_rate", "test_duration", "test_updated"],
        description: "What the automation monitors."
      }
    }
  })
end
