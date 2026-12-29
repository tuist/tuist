defmodule Tuist.Automations.SlackDigestEntry do
  @moduledoc """
  A test case an automation matched whose Slack action groups its messages.
  `SlackDigestWorker` turns an automation's pending entries for a channel
  into one message and deletes them.
  """
  use Ecto.Schema

  alias Tuist.Automations.Alerts.Alert

  @primary_key {:id, UUIDv7, autogenerate: true}
  @foreign_key_type UUIDv7

  schema "automation_slack_digest_entries" do
    field :channel, :string
    # "triggered" for trigger actions, "recovered" for recovery actions.
    field :phase, :string
    # "triggered" or "recovered" for metric automations, or the event (such
    # as "marked_flaky") that fired an event-driven automation.
    field :event, :string, default: "triggered"
    field :test_case_id, Ecto.UUID
    field :test_case_name, :string
    field :module_name, :string
    field :suite_name, :string

    belongs_to :alert, Alert

    timestamps(type: :utc_datetime, updated_at: false)
  end
end
