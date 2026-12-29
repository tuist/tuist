defmodule Atlas.Repo.Migrations.RequeueBlankTextInboxEmails do
  use Ecto.Migration

  # These two emails were part of `RequeueStuckInboxEmails` and stayed pending
  # with no recorded error. The likely cause, a blank text part that made storing
  # them raise, is fixed. Pedro approved requeueing exactly these two. They exist
  # only on Tuist's own Atlas, so this does nothing on any other deployment.
  @ids ~w(01a0f7b0-d36f-7efe-bc80-02044a116932 01a1f60d-1ca9-73bb-a3ac-df5ec6ba1c0b)

  # Skips an email that was processed or queued in the meantime.
  def up do
    repo().query!(
      """
      WITH emails AS (
        SELECT e.id::text AS id
        FROM inbox_emails e
        WHERE e.id::text = ANY($1) AND e.status = 'pending'
          AND NOT EXISTS (
            SELECT 1 FROM oban_jobs j
            WHERE j.worker = 'Atlas.Inbox.Workers.IngestEmail'
              AND j.args->>'inbox_email_id' = e.id::text
              AND j.state IN ('available', 'scheduled', 'executing', 'retryable')
          )
      ), jobs AS (
        INSERT INTO oban_jobs (state, queue, worker, args, max_attempts, inserted_at, scheduled_at)
        SELECT 'scheduled', 'default', 'Atlas.Inbox.Workers.IngestEmail', jsonb_build_object('inbox_email_id', id), 5,
               now() AT TIME ZONE 'UTC', now() AT TIME ZONE 'UTC'
        FROM emails
      )
      INSERT INTO audit_activities
        (id, action, interface, occurred_at, target_type, target_id, target_label, metadata, inserted_at, updated_at)
      SELECT gen_random_uuid(), 'inbox_email.requeued', 'system', date_trunc('second', now() AT TIME ZONE 'UTC'),
             'inbox_email', id, 'Inbound email',
             jsonb_build_object('reason', 'Never finished processing; requeued after the blank text fix (TUIST-X9-03)'),
             date_trunc('second', now() AT TIME ZONE 'UTC'), date_trunc('second', now() AT TIME ZONE 'UTC')
      FROM emails
      """,
      [@ids]
    )
  end

  def down, do: :ok
end
