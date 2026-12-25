defmodule Tuist.Checks.Target do
  @moduledoc """
  A Struo target a check job builds or tests, as Struo reports it while the
  job runs (`Tuist.Checks.Targets`). `deps` are the IDs of the job's targets
  it waits for. `kind` is nil until Struo sends its plan, which releases
  without the `graph_plan.v1` feature never do. `generated_by` is the target
  the repository declares whose resolver made this one, such as the package
  manager of a third-party library, and nil for a declared target.

  `started_at` is when its first action got a worker. Struo reports a target as
  started before that, when it only waits for a free CPU, and that is still
  `queued` here. `log_bytes` counts what it printed (`Tuist.Checks.Logs`).
  """
  use Ecto.Schema

  alias Tuist.Checks.Job

  # In order of precedence: a job can run several Struo commands that share
  # targets, and a target keeps the highest status any of them gave it. That
  # also makes replayed and reordered events harmless.
  @statuses [queued: 0, running: 1, cached: 2, passed: 3, failed: 4]

  @primary_key false
  schema "check_targets" do
    belongs_to :job, Job, type: UUIDv7, primary_key: true
    field :target_id, :string, primary_key: true
    field :kind, :string
    field :deps, {:array, :string}, default: []
    field :generated_by, :string
    field :status, Ecto.Enum, values: @statuses, default: :queued
    field :started_at, :utc_datetime_usec
    field :finished_at, :utc_datetime_usec
    field :log_bytes, :integer, default: 0
  end

  def statuses, do: Keyword.keys(@statuses)

  @doc "How long a target ran, or nil when it didn't, or hasn't finished."
  def duration_ms(%{started_at: %DateTime{} = from, finished_at: %DateTime{} = to}),
    do: max(DateTime.diff(to, from, :millisecond), 0)

  def duration_ms(_target), do: nil
end
