defmodule Atlas.Repo.Migrations.RequeueStuckInboxEmails do
  use Ecto.Migration

  # These 42 inbox emails were received between 2026-08-25 and 2026-12-23 and
  # never got an outcome: every attempt crashed before recording one, and Oban
  # has since pruned the jobs. The crashes are fixed, and Pedro approved
  # requeueing exactly these emails after a dry run. They exist only on Tuist's
  # own Atlas, so this does nothing on any other deployment.
  @ids ~w(
    01a03985-663b-7dc9-a1ce-1e45dccb973f 01a067dd-c5c0-7591-a2c3-3779b89eae7a
    01a06cc5-dbb0-786d-ba14-687d1187bfb8 01a07abb-fdc1-7c0b-bd9c-70ab304d2f9f
    01a07c21-ef99-7f1d-bff4-3831f006287f 01a08146-2da2-7c6b-bdaf-03aff99ea38a
    01a08c65-f16a-7c58-bccd-78b8ee9c6d22 01a08c6a-4b52-7dc2-a1f4-dc23c37efd1b
    01a08f41-b37e-7a06-81bc-f2aa8ab9f24b 01a09047-b850-7b3a-835f-92ec67f3fb06
    01a0a494-fb28-7293-990f-c4780c632622 01a0a4a1-c995-78c0-8314-af70d706e032
    01a0a4b7-bea0-7dfe-ae7a-02bf94094d33 01a0a9f9-415c-71e3-8901-b63174aa4d06
    01a0aea9-5373-7c76-86ff-ce94ae78eb07 01a0b44d-6426-7a81-a7c2-5bd642bc7cae
    01a0c30a-2cf9-70e8-96c3-7c8539c48a80 01a0c338-9232-712f-a923-3846706e3c60
    01a0c34b-0149-7d44-9c7a-0ce01d20b100 01a0c3d9-db41-756e-9fc1-8c93d5f16184
    01a0c8af-29c9-7be4-a643-36a1e3cf3725 01a0f11d-1139-7bd3-84f3-7077515e237b
    01a0f7b0-d36f-7efe-bc80-02044a116932 01a15396-56a4-7ac4-a8a0-c49dd191bc80
    01a153bc-a7b2-7836-86a9-5e8fb6e80f1e 01a15d8a-21e8-78f1-911a-e7add8d121fe
    01a162d1-d848-7f21-8c7b-e7f6e9349356 01a163e0-9ef1-77ed-af5b-3f6e3fc6fcc4
    01a163e3-fc51-79c1-a938-1feafb25215e 01a163ee-2cce-7984-8326-00c5e59ad76c
    01a1d017-ea0d-78a7-94c4-649ef612c757 01a1efe8-ddb7-776d-88de-7ebb69e87998
    01a1effc-8945-7ba1-833e-968397d36f8c 01a1f408-1fa2-7ddf-8e89-e8a8700096b7
    01a1f455-6dcf-72e2-8db0-9279eea7698a 01a1f60d-1ca9-73bb-a3ac-df5ec6ba1c0b
    01a270d8-01e2-782e-8eb0-f7dabc362563 01a274f7-87aa-7e07-905a-07f77b2504ee
    01a27609-ddaf-7238-aa71-da20010b2ef5 01a27985-463c-7ef6-8d33-c636a7ce6539
    01a29eb8-e5bd-7ef0-ae45-dade856c0810 01a2a396-cad1-70bf-beef-1985415cb6e6
  )

  # Starts 15 minutes after the migration, once the deploy has replaced the old
  # pods. Oldest first and ten seconds apart, to spread the model requests and
  # roughly keep the order; a retried email can still finish after a later one.
  # Skips any email that was processed or queued in the meantime.
  def up do
    repo().query!(
      """
      WITH emails AS (
        SELECT e.id::text AS id, row_number() OVER (ORDER BY e.received_at, e.id) AS position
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
               now() AT TIME ZONE 'UTC', now() AT TIME ZONE 'UTC' + interval '15 minutes' + position * interval '10 seconds'
        FROM emails
      )
      INSERT INTO audit_activities
        (id, action, interface, occurred_at, target_type, target_id, target_label, metadata, inserted_at, updated_at)
      SELECT gen_random_uuid(), 'inbox_email.requeued', 'system', date_trunc('second', now() AT TIME ZONE 'UTC'),
             'inbox_email', id, 'Inbound email',
             jsonb_build_object('reason', 'Never processed; requeued after a dry run (TUIST-X9-03)'),
             date_trunc('second', now() AT TIME ZONE 'UTC'), date_trunc('second', now() AT TIME ZONE 'UTC')
      FROM emails
      """,
      [@ids]
    )
  end

  def down, do: :ok
end
