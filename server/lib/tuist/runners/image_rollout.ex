defmodule Tuist.Runners.ImageRollout do
  @moduledoc """
  One rollout of one runner image release across this environment's lines,
  advanced one tick at a time by `Tuist.Runners.ImageRollouts`. `platform`
  names the image: `:macos` for `runner-image@<release>` and its catalog
  lines, `:linux` for `linux-runner-image@<release>` and its shape lines.
  Each platform has at most one non-terminal rollout. It mirrors
  `Tuist.Kura.Rollout`:

      running ⇄ paused
         │        │
         │        └→ aborted
         ├→ completed
         └→ superseded   (also reachable from paused)

  `mode` decides pacing: `:progressive` routes the account waves to the
  lines' candidate pools one at a time behind the health gate;
  `:expedited` promotes every line as soon as its hosts staged it, as an
  urgent release, staging, canary and rollbacks do.

  Waves move routing, not pool images: runner pools are shared, so a wave
  starting sends its accounts to each line's candidate pool, and only the
  rollout completing moves the lines' own pools to the target image.
  """
  use Ecto.Schema

  import Ecto.Changeset

  alias Tuist.Runners.ImageRolloutEvent
  alias Tuist.Runners.ImageRolloutLine
  alias Tuist.Runners.ImageRolloutWaveAssignment

  @status_mappings [running: 0, paused: 1, completed: 2, aborted: 3, superseded: 4]
  @mode_mappings [progressive: 0, expedited: 1]
  @platform_mappings [macos: 0, linux: 1]
  @allowed_status_transitions %{
    running: [:running, :paused, :completed, :aborted, :superseded],
    paused: [:paused, :running, :aborted, :superseded],
    completed: [:completed],
    aborted: [:aborted],
    superseded: [:superseded]
  }

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "runner_image_rollouts" do
    field :release, :string
    field :status, Ecto.Enum, values: @status_mappings, default: :running
    field :mode, Ecto.Enum, values: @mode_mappings, default: :progressive
    field :platform, Ecto.Enum, values: @platform_mappings, default: :macos
    field :current_wave, :integer, default: 0
    field :wave_started_at, :utc_datetime
    field :wave_healthy_since, :utc_datetime
    field :paused_at, :utc_datetime
    field :pause_reason, :string
    field :completed_at, :utc_datetime

    has_many :lines, ImageRolloutLine, foreign_key: :runner_image_rollout_id
    has_many :wave_assignments, ImageRolloutWaveAssignment, foreign_key: :runner_image_rollout_id
    has_many :events, ImageRolloutEvent, foreign_key: :runner_image_rollout_id

    # Sub-second precision so a supersede chain created in quick succession
    # keeps a deterministic latest-rollout order.
    # credo:disable-for-next-line Credo.Checks.TimestampsType
    timestamps(type: :utc_datetime_usec)
  end

  def create_changeset(rollout \\ %__MODULE__{}, attrs) do
    rollout
    |> cast(attrs, [:release, :mode, :platform])
    |> validate_required([:release, :mode, :platform])
    |> validate_format(:release, ~r/\A[0-9]+\.[0-9]+\.[0-9]+\z/, message: "must be a runner-image semver like 0.83.1")
    |> unique_constraint([:platform],
      name: :runner_image_rollouts_single_active_per_platform_index,
      message: "another runner image rollout is already active"
    )
  end

  def update_changeset(rollout, attrs) do
    rollout
    |> cast(attrs, [
      :status,
      :mode,
      :current_wave,
      :wave_started_at,
      :wave_healthy_since,
      :paused_at,
      :pause_reason,
      :completed_at
    ])
    |> validate_required([:status, :mode, :current_wave])
    |> validate_number(:current_wave, greater_than_or_equal_to: 0)
    |> validate_status_transition()
  end

  defp validate_status_transition(%Ecto.Changeset{errors: errors} = changeset) do
    if Keyword.has_key?(errors, :status) do
      changeset
    else
      from = changeset.data.status || :running
      to = get_field(changeset, :status)

      if to in Map.get(@allowed_status_transitions, from, []) do
        changeset
      else
        add_error(changeset, :status, "cannot transition from #{from} to #{to}")
      end
    end
  end
end
