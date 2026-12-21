defmodule Tuist.Repo.Migrations.AddEventToAutomationSlackDigestEntries do
  use Ecto.Migration

  def change do
    alter table(:automation_slack_digest_entries) do
      # What happened to the test: "triggered" or "recovered" for metric
      # automations, or the event (such as "marked_flaky") that fired an
      # event-driven automation. Older rows are read as "triggered".
      add :event, :string
    end
  end
end
