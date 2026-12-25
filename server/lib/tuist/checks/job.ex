defmodule Tuist.Checks.Job do
  @moduledoc """
  One `invoke` entry of a trigger a run started, on its own runner.
  `workflow_job_id` is its `Tuist.Runners.APIJobs` job, nil when it could not
  be queued (`error` says why).

  `token_id` is the account token of its latest claim. The token is deleted
  when the job ends and the ID stays: it tells that claim's logs from those of
  an earlier one.
  """
  use Ecto.Schema

  alias Tuist.Checks.Run

  @unfinished ~w(queued running)

  @primary_key {:id, UUIDv7, autogenerate: true}
  @foreign_key_type UUIDv7
  schema "check_jobs" do
    field :trigger, :string
    field :position, :integer
    field :verb, :string
    field :target, :string
    field :configuration, :map
    field :status, :string, default: "queued"
    field :error, :string
    field :workflow_job_id, :integer
    field :started_at, :utc_datetime
    field :finished_at, :utc_datetime

    field :token_id, UUIDv7

    belongs_to :run, Run

    timestamps(type: :utc_datetime)
  end

  def finished?(%__MODULE__{status: status}), do: status not in @unfinished
  def unfinished_statuses, do: @unfinished

  def name(%__MODULE__{target: nil}), do: "test affected"
  def name(%__MODULE__{verb: verb, target: target}), do: "#{verb} #{target}"
end
