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
      of `daily_digest` batches the tests into one daily message per channel
      instead of sending `message` for each test. `digest_message` optionally
      sets the template of each test's line in the digest.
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
      type: %Schema{type: :string, enum: ["change_state", "send_slack", "send_webhook", "add_label", "remove_label"]},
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
        enum: ["immediate", "daily_digest"],
        description:
          "For send_slack actions. immediate (the default) sends message for each test; daily_digest sends one message a day at 09:00 in the project's Slack report timezone (UTC when unset), listing the tests grouped by module."
      },
      digest_message: %Schema{
        type: :string,
        description:
          "For send_slack actions with daily_digest delivery. Template of each test's line in the digest, with the message variables plus {{event}} (what happened to the test). Defaults to a link to the test case."
      }
    },
    required: [:type]
  })
end
