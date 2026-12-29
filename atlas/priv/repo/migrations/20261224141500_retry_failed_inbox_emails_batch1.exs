defmodule Atlas.Repo.Migrations.RetryFailedInboxEmailsBatch1 do
  use Ecto.Migration

  # Every attempt to process these inbox emails failed. The causes are fixed, and
  # Pedro approved retrying 228 such emails in batches after a dry run. This is
  # the first batch, the 20 oldest. They exist only on Tuist's own Atlas, so this
  # does nothing on any other deployment.
  @ids ~w(
    019f46f9-d7d5-7cdc-91db-e88666318042 019f5a85-2f03-7f5b-bfe4-f317a46becba
    019f5a97-42f0-776c-abd6-1997a49e0aea 019f9389-367b-7910-a83a-e59879b3d751
    019fa956-ee4b-7d85-b878-f7a0a0ff03f0 019fe60f-6589-7a69-b477-d024dbf50831
    019ffb88-0efb-77fc-98ca-34b8944cf6d4 019fff4d-0f8b-7982-b400-5013c0841fd0
    01a02100-9dc5-79df-a8ca-e2621d28f18e 01a02392-cb2d-7748-aa76-c7ffe509451f
    01a02412-8136-7d2f-8884-739f4425b18c 01a034b3-e7bd-7049-8de5-99aa86e32d04
    01a037ef-a357-7b21-b554-fa7b7f0726d3 01a03956-b983-7d6a-a3d3-aa257d47a58c
    01a03e7d-9623-70cc-9aa7-3066e323ca61 01a03ec4-eb7a-79d1-b80d-b857fe991f9c
    01a05e60-97c8-71f9-97fc-38f8f39078bc 01a05eb3-1586-70d8-96ea-53e14478359f
    01a06bcc-db10-791f-b69b-cccac38a360e 01a06be0-85c5-7458-9d90-476a891c4f2b
  )

  # Oldest first and ten seconds apart, to spread the model requests and roughly
  # keep the order; a retried email can still finish after a later one. Skips
  # any email that was processed or queued in the meantime. Waiting jobs for new
  # mail start first (priority 9), and ten attempts ride out a longer provider
  # outage.
  def up do
    repo().query!(
      """
      WITH emails AS (
        SELECT e.id::text AS id, row_number() OVER (ORDER BY e.received_at, e.id) AS position
        FROM inbox_emails e
        WHERE e.id::text = ANY($1) AND e.status = 'failed'
          AND NOT EXISTS (
            SELECT 1 FROM oban_jobs j
            WHERE j.worker = 'Atlas.Inbox.Workers.IngestEmail'
              AND j.args->>'inbox_email_id' = e.id::text
              AND j.state IN ('available', 'scheduled', 'executing', 'retryable')
          )
      ), jobs AS (
        INSERT INTO oban_jobs (state, queue, worker, args, max_attempts, priority, inserted_at, scheduled_at)
        SELECT 'scheduled', 'default', 'Atlas.Inbox.Workers.IngestEmail', jsonb_build_object('inbox_email_id', id), 10, 9,
               now() AT TIME ZONE 'UTC', now() AT TIME ZONE 'UTC' + position * interval '10 seconds'
        FROM emails
      )
      INSERT INTO audit_activities
        (id, action, interface, occurred_at, target_type, target_id, target_label, metadata, inserted_at, updated_at)
      SELECT gen_random_uuid(), 'inbox_email.requeued', 'system', date_trunc('second', now() AT TIME ZONE 'UTC'),
             'inbox_email', id, 'Inbound email',
             jsonb_build_object('reason', 'Every attempt failed; retried after a dry run (TUIST-X9-03)'),
             date_trunc('second', now() AT TIME ZONE 'UTC'), date_trunc('second', now() AT TIME ZONE 'UTC')
      FROM emails
      """,
      [@ids]
    )
  end

  def down, do: :ok
end
