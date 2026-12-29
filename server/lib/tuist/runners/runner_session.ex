defmodule Tuist.Runners.RunnerSession do
  @moduledoc """
  Append-only billing record for every runner Pod we
  provisioned. One row per (workflow_job_id, claim) — re-claims
  create new rows so retries are billed for the time the
  customer actually held a Pod.

  See `priv/repo/migrations/20260525120000_create_runner_sessions.exs`
  for the schema rationale and `Tuist.Runners.Billing` for the
  query API that aggregates over these rows.
  """
  use Ecto.Schema

  alias Tuist.Accounts.Account

  schema "runner_sessions" do
    field :workflow_job_id, :integer
    field :fleet_name, :string
    field :platform, Ecto.Enum, values: [:linux, :macos]
    field :vcpus, :integer
    field :memory_gb, :integer
    # Cost-weighted machine factor in basis points, frozen at open time so
    # a later rate-card change can't reprice usage that already happened.
    field :billing_multiplier, :integer
    field :job_started_at, :utc_datetime_usec
    field :job_ended_at, :utc_datetime_usec
    field :pod_name, :string, default: ""
    field :runner_name, :string, default: ""
    # The host the Pod ran on. Recorded here because the pod-to-node mapping
    # lives only in Kubernetes and disappears when the Pod is reaped, so
    # without it a finished job cannot be attributed to a machine. NULL for
    # sessions opened before the column existed, and for any dispatch that
    # could not resolve a node.
    field :node_name, :string
    # The runner image the Pod ran, read from its runner container at
    # dispatch, so a job is attributed to an image even while a promoted
    # line's idle Pods still run the previous one. NULL when the Pod could
    # not be read, and for sessions opened before the column existed.
    field :image, :string
    # The workflow_job GitHub actually ran on this runner, learned
    # from the `in_progress` / `completed` webhook. Durable ground
    # truth that outlives the pod; NULL until GitHub proves it.
    field :executed_workflow_job_id, :integer
    # What the GitHub OIDC token that bound `executed_workflow_job_id` claimed
    # about the job (repository, ref, trigger, run), recorded only when the
    # token bound it (`Tuist.Runners.ExecutionTokens`). Never the token.
    field :execution_identity, :map
    field :repository, :string, default: ""
    field :workflow_name, :string, default: ""
    field :started_at, :utc_datetime_usec
    field :ended_at, :utc_datetime_usec

    belongs_to :account, Account

    timestamps(type: :utc_datetime)
  end
end
