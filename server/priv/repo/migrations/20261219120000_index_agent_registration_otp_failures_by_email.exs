defmodule Tuist.Repo.Migrations.IndexAgentRegistrationOtpFailuresByEmail do
  @moduledoc false
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  # Agent email-claim completion counts an email's failed code guesses in the
  # last hour; this keeps that count from scanning every recent failure.
  def change do
    create index(:agent_registration_events, ["(metadata->>'email')", :occurred_at],
             name: :agent_registration_events_otp_failed_email_index,
             where: "event_type = 'otp_failed'",
             concurrently: true
           )
  end
end
