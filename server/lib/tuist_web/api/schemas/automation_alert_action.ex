defmodule TuistWeb.API.Schemas.AutomationAlertAction do
  @moduledoc """
  An action run when an automation alert triggers or recovers.

  The JSON shape is a tagged union keyed on `type`; required sibling fields
  depend on that tag. Only `type` is listed as required at the OpenAPI level
  because JSON Schema doesn't express conditional requirements cleanly; the
  server-side changeset on `Tuist.Automations.Alerts.Alert` enforces the
  per-type contract and returns a 422 with a structured error otherwise.

    * `change_state` — requires `state` (one of `enabled`, `muted`).
    * `add_label` / `remove_label` — requires `label`.
    * `send_slack` — requires `channel` and `message`. An optional `delivery`
      of `grouped` collects the tests for five minutes after the first match,
      and `daily` until 09:00 in the project's Slack report time zone (UTC
      when it has none), and sends them in one message instead of sending
      `message` for each test. `digest_message` optionally sets the template
      of each test's line.
    * `send_email` — requires `recipient`, a member's @handle.
    * `send_webhook` — requires `webhook_endpoint_id`, an endpoint of the
      project's account subscribed to `automation.triggered` (trigger
      actions) or `automation.recovered` (recovery actions).
  """
  alias OpenApiSpex.Schema

  require OpenApiSpex

  OpenApiSpex.schema(%{
    title: "AutomationAlertAction",
    description: "An action run when an automation alert triggers or recovers.",
    type: :object,
    properties: %{
      type: %Schema{
        type: :string,
        enum: ["change_state", "send_slack", "send_email", "send_webhook", "add_label", "remove_label"]
      },
      recipient: %Schema{type: :string, description: "Member @handle for send_email. Sends one email per match."},
      state: %Schema{type: :string, enum: ["enabled", "muted"], description: "Required for change_state actions."},
      label: %Schema{type: :string, description: "Label name. Required for add_label and remove_label actions."},
      channel: %Schema{type: :string, description: "Slack channel ID. Required for send_slack actions."},
      channel_name: %Schema{type: :string, description: "Slack channel name for display."},
      webhook_endpoint_id: %Schema{
        type: :string,
        format: :uuid,
        description:
          "Webhook endpoint of the project's account. Required for send_webhook actions. Trigger actions send automation.triggered and recovery actions send automation.recovered, if the endpoint subscribes to that event."
      },
      webhook_endpoint_name: %Schema{type: :string, description: "Webhook endpoint name for display."},
      message: %Schema{
        type: :string,
        description: "Message template. Required for send_slack actions. Supports {{variable}} interpolation."
      },
      delivery: %Schema{
        type: :string,
        enum: ["immediate", "grouped", "daily"],
        description:
          "For send_slack actions. immediate (the default) sends message for each test; grouped waits 5 minutes after the first match, then sends one message with every test the automation matched for the channel, grouped by module; daily sends that message once a day at 09:00 in the project's Slack report time zone, or UTC when it has none."
      },
      digest_message: %Schema{
        type: :string,
        description:
          "For send_slack actions with grouped or daily delivery. Template of each test's line in the message, with the message variables plus {{event}} (what happened to the test). Defaults to *<{{test_case.url}}|{{test_case.name}}>*  has been {{event}}."
      }
    },
    required: [:type]
  })
end
