defmodule Tuist.Runners.Workers.DispatchWorker do
  @moduledoc """
  Runs the `workflow_job` webhook pipeline asynchronously off the
  HTTP request path.

  ## Why

  The synchronous controller hits PG (account lookup), the K8s
  apiserver (RunnerPool LIST) and ClickHouse (job INSERT) before
  it can respond to GitHub. Any one of those stalling burns a
  Phoenix worker for the full 10 s GitHub timeout — and during the
  2026-05-19 incident every webhook hung that long, so the HTTP
  body-read pool saturated and ingress started returning 502/504
  to GitHub. Moving the work behind Oban lets the controller
  respond 200 the moment the signature is verified, and the
  `:webhooks` queue (concurrency 20, retry-with-backoff) absorbs
  the spike instead of the request path.

  ## Retries

  Real failures (`{:error, _}`) propagate back to Oban so it
  retries with exponential backoff. Deliberate ignores
  (`{:ignored, _}` for no-account / no-matching-pool /
  runners-disabled / etc.) are terminal — Oban marks the job
  successful so we don't redeliver a webhook GitHub will never
  send again.

  ## Idempotency

  GitHub may redeliver the same webhook on its own retry budget,
  and each delivery becomes its own job. A redelivery runs the
  pipeline again, which is safe: ClickHouse merges duplicate rows on
  `workflow_job_id`.

  The worker has no Oban `unique` option on purpose. Oban checks
  uniqueness with an `args @>` query on `oban_jobs` before every
  insert, and Postgres can plan that query as a full table scan. On
  this hot path, one insert per webhook, those scans outlasted the
  query timeout and exhausted the connection pool.

  ## Payload

  The webhook payload travels in the job's `meta`, not its `args`.
  `oban_jobs` has a GIN index on `args` (and none on `meta`), which
  records every key and value of every row, so full payloads in
  `args` bloated it and made every query that reads `args` slower.
  Jobs enqueued before this change still carry it in `args`, so the
  worker falls back to it.

  GitHub's `delivery_guid` is in `meta` for the same reason: it is
  different for every job, and the index keeps an entry for each value
  after the job is deleted. The worker doesn't read it; it is there to
  match a job to its GitHub delivery.
  """

  use Oban.Worker,
    queue: :webhooks,
    max_attempts: 6

  alias Tuist.Runners.Dispatch

  @impl Oban.Worker
  def perform(%Oban.Job{args: args, meta: meta}) do
    payload = Map.get_lazy(meta || %{}, "payload", fn -> Map.fetch!(args, "payload") end)
    installation_id = Map.fetch!(args, "installation_id")

    case apply(Dispatch, :handle_webhook, [payload, installation_id, Map.get(args, "account_id")]) do
      {:ok, _kind} -> :ok
      {:ignored, _reason} -> :ok
      :ignored -> :ok
      {:error, reason} -> {:error, reason}
    end
  end
end
