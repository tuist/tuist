defmodule Tuist.Runners.ImageRolloutEvent do
  @moduledoc """
  Audit trail entry for a runner image rollout, like
  `Tuist.Kura.RolloutEvent`: automatic transitions (created, a line staged,
  probed or skipped, a wave started or completed, paused by the gate,
  completed, superseded) and operator verbs (pause, resume, expedite,
  abort), which record their actor and reason.
  """
  use Ecto.Schema

  import Ecto.Changeset

  alias Tuist.Runners.ImageRollout

  @actions ~w(created line_staged line_probed line_skipped wave_started wave_completed candidate_opened candidate_closed line_promoted paused resumed expedited aborted superseded completed probe_waived watch_ended line_reverted line_regressed)

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "runner_image_rollout_events" do
    field :action, :string
    field :actor, :string
    field :reason, :string
    field :metadata, :map, default: %{}

    belongs_to :rollout, ImageRollout, foreign_key: :runner_image_rollout_id, type: :binary_id

    # Sub-second precision so events recorded within one tick keep a
    # deterministic order in the audit trail.
    # credo:disable-for-next-line Credo.Checks.TimestampsType
    timestamps(type: :utc_datetime_usec)
  end

  def create_changeset(event \\ %__MODULE__{}, attrs) do
    event
    |> cast(attrs, [:runner_image_rollout_id, :action, :actor, :reason, :metadata])
    |> validate_required([:runner_image_rollout_id, :action, :actor])
    |> validate_inclusion(:action, @actions)
    |> foreign_key_constraint(:runner_image_rollout_id)
  end
end
