defmodule Tuist.Runners.Job do
  @moduledoc """
  A workflow_job's lifecycle record. One logical row per
  `workflow_job_id`, stored in ClickHouse (`runner_jobs`) as a
  ReplacingMergeTree where each state transition is an INSERT
  with an advanced `updated_at`. See `Tuist.Runners.Jobs` for
  the operational contract + `Tuist.IngestRepo.Migrations.CreateRunnerJobs`
  for the schema rationale.
  """
  use Ecto.Schema

  @primary_key false

  schema "runner_jobs" do
    field :workflow_job_id, Ch, type: "Int64"
    field :account_id, Ch, type: "Int64"
    field :fleet_name, Ch, type: "LowCardinality(String)"
    field :repository, Ch, type: "String"
    field :platform, Ch, type: "LowCardinality(String)", default: ""
    field :vcpus, Ch, type: "Int32", default: 0
    field :memory_gb, Ch, type: "Int32", default: 0

    field :workflow_run_id, Ch, type: "Int64", default: 0
    field :workflow_name, Ch, type: "String", default: ""
    field :run_attempt, Ch, type: "Int32", default: 1
    field :job_name, Ch, type: "String", default: ""
    field :head_branch, Ch, type: "String", default: ""
    field :head_sha, Ch, type: "String", default: ""

    field :status, Ch, type: "LowCardinality(String)"

    field :conclusion, Ch, type: "LowCardinality(String)", default: ""

    field :enqueued_at, Ch, type: "DateTime64(6, 'UTC')"
    field :claimed_at, Ch, type: "Nullable(DateTime64(6, 'UTC'))", default: nil
    field :started_at, Ch, type: "Nullable(DateTime64(6, 'UTC'))", default: nil
    field :completed_at, Ch, type: "Nullable(DateTime64(6, 'UTC'))", default: nil

    field :pod_name, Ch, type: "String", default: ""
    field :runner_name, Ch, type: "String", default: ""

    # When the gzipped full-log archive landed in S3. `nil` until the
    # `ArchiveLogsWorker` finishes uploading; the download endpoint
    # streams ClickHouse directly in that window. The S3 key itself is
    # derived from `(account_id, workflow_job_id)` via
    # `ArchiveLogsWorker.archive_key/2` — no column carries it.
    field :log_archived_at, Ch, type: "Nullable(DateTime64(6, 'UTC'))", default: nil

    # When the runner GitHub ran this job on was claimed, which can be a
    # different claim than `claimed_at` names. `nil` until GitHub names the
    # runner. Queue time is measured to it.
    field :executor_claimed_at, Ch, type: "Nullable(DateTime64(6, 'UTC'))", default: nil

    # When GitHub created the job, replicated from the Postgres lifecycle
    # row. The job page's queue time starts here when it is set.
    field :github_created_at, Ch, type: "Nullable(DateTime64(6, 'UTC'))", default: nil

    # The label the customer wrote in `runs-on:` (e.g.
    # `tuist-default`). Carried from webhook enqueue so JIT-mint
    # can stamp it on the runner — without this, the runner would
    # register under the pool's internal `dispatchLabel`
    # (`shape-linux-<vcpus>vcpu-<gb>gb`) which never matches the
    # workflow_job's `runs-on:`. Empty for legacy `runner_jobs`
    # rows pre-profiles; the dispatch path falls back to the
    # pool's dispatchLabel in that case.
    field :requested_dispatch_label, Ch, type: "String", default: ""

    # RMT version column. Every state-transition INSERT advances
    # this; merge keeps the row with the latest `updated_at` for
    # each `workflow_job_id`.
    field :updated_at, Ch, type: "DateTime64(6, 'UTC')"
  end
end
