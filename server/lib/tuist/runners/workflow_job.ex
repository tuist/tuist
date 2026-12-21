defmodule Tuist.Runners.WorkflowJob do
  @moduledoc """
  Postgres lifecycle row for a GitHub workflow_job — one row per
  `workflow_job_id`, mutated in place through guarded compare-and-set
  transitions (`queued → claimed → running → completed/cancelled`,
  with claim-release paths moving rows back to `queued`).

  This is the control-plane twin of the ClickHouse `runner_jobs`
  ReplacingMergeTree (`Tuist.Runners.Job`), which stays the
  analytics/history store. Unlike the CH table, transitions here are
  single-row UPDATEs guarded on the expected current status, so
  webhook redeliveries and claim races cannot regress a row. See
  `Tuist.Runners.WorkflowJobs` for the operational contract.

  Carries the full dispatch-candidate metadata (repository, shape,
  workflow correlation fields) so the flag-gated Postgres dispatch
  read can return the same candidate map the ClickHouse read does.
  """
  use Ecto.Schema

  alias Tuist.Accounts.Account

  @primary_key {:workflow_job_id, :integer, []}

  schema "runner_workflow_jobs" do
    # Which CI the job came from: `github` for a `workflow_job` webhook,
    # `buildkite` for a job reserved off the Stacks API. Everything past
    # the claim treats the two alike, so this exists for the paths that
    # cannot: the mint, the fork check, and the dashboard's link out.
    field :provider, :string, default: "github"
    field :fleet_name, :string
    field :status, :string
    field :conclusion, :string
    field :platform, :string, default: ""
    field :vcpus, :integer, default: 0
    field :memory_gb, :integer, default: 0
    field :repository, :string, default: ""
    field :workflow_run_id, :integer, default: 0
    field :workflow_name, :string, default: ""
    field :run_attempt, :integer, default: 1
    field :job_name, :string, default: ""
    field :head_branch, :string, default: ""
    field :head_sha, :string, default: ""
    field :requested_dispatch_label, :string, default: ""
    field :enqueued_at, :utc_datetime_usec
    # When GitHub created the job, from the `workflow_job` webhook that first
    # enqueued it. `enqueued_at` is when that webhook reached us, so the gap
    # is GitHub's delivery delay. NULL for other providers.
    field :github_created_at, :utc_datetime_usec
    field :claimed_at, :utc_datetime_usec
    field :started_at, :utc_datetime_usec
    field :completed_at, :utc_datetime_usec
    field :pod_name, :string
    # The rack site of the Node whose runner claimed the job, or nil for a
    # job no rack runner holds. A rack pool spans every site, so the job's
    # `fleet_name` does not say where it ran.
    field :site, :string
    field :runner_name, :string
    field :executed_workflow_job_id, :integer
    # The claim time of the runner GitHub ran this job on. `claimed_at` is
    # the claim-generation handle and moves with the job between claims.
    field :executor_claimed_at, :utc_datetime_usec
    field :log_archived_at, :utc_datetime_usec
    # Until when dispatch skips this queued job because its credential mint
    # failed for a reason only the customer can fix, such as an uninstalled
    # GitHub App. See `WorkflowJobs.hold_dispatch/2`.
    field :dispatch_held_until, :utc_datetime_usec
    # The account image an `-images` pool runs this job on (the profile's
    # image source, digest-pinned). NULL for jobs on Tuist runner images.
    field :runner_image, :string

    belongs_to :account, Account

    timestamps(type: :utc_datetime)
  end
end
