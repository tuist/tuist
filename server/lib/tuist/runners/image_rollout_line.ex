defmodule Tuist.Runners.ImageRolloutLine do
  @moduledoc """
  One catalog line a runner image rollout moves, the way
  `Tuist.Kura.RolloutServer` is one server a Kura rollout moves.

  `line` is the line's key as the candidate records name it (an Xcode or a
  bundle, and a variant, such as `bundle-27.stacked`), and `candidate_pool`
  the pool its flagged accounts queue on while the rollout runs. A line
  waits for its hosts to stage `target_image` (`staged_at`), then for its
  probe on the rolled candidate pool (`probe_status`). A line that cannot be
  staged is `skipped_reason`ed out of the rollout instead of holding it, as
  a Kura server on an operator image hold is. Once promoted, the line is
  watched for a day (`watch_status`).
  """
  use Ecto.Schema

  import Ecto.Changeset

  alias Tuist.Runners.ImageRollout

  # A Tuist runner image pinned by digest. The chart renders a line's pools on
  # the images a rollout records (`LineImages`), and the cluster's admission
  # policy for the server refuses any other image (`runner-pool-admission.yaml`).
  @pinned_image ~r/\Aghcr\.io\/tuist\/[a-z0-9][a-z0-9._-]*@sha256:[a-f0-9]{64}\z/

  @doc "Whether `image` is a Tuist runner image pinned by digest."
  def pinned_image?(image) when is_binary(image), do: Regex.match?(@pinned_image, image)
  def pinned_image?(_image), do: false

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "runner_image_rollout_lines" do
    field :line, :string
    field :candidate_pool, :string
    field :baseline_image, :string
    field :target_image, :string
    field :staged_at, :utc_datetime
    field :probe_status, Ecto.Enum, values: [pending: 0, passed: 1, failed: 2], default: :pending
    field :probe_url, :string
    field :probed_at, :utc_datetime
    field :skipped_reason, :string
    field :promoted_at, :utc_datetime
    field :candidate_opened_at, :utc_datetime
    field :candidate_closed_at, :utc_datetime
    # The post-promotion check (`ImageRollouts`): nil before promotion,
    # `watching` for a day after it, then `cleared`, or `reverted` (the
    # line went back to `baseline_image`) or `regressed` (it could not, and
    # an operator has to act).
    field :watch_status, Ecto.Enum, values: [watching: 0, cleared: 1, regressed: 2, reverted: 3]
    field :watch_checked_at, :utc_datetime
    field :watch_ended_at, :utc_datetime

    belongs_to :rollout, ImageRollout, foreign_key: :runner_image_rollout_id, type: :binary_id

    timestamps(type: :utc_datetime)
  end

  def create_changeset(line \\ %__MODULE__{}, attrs) do
    line
    |> cast(attrs, [:runner_image_rollout_id, :line, :candidate_pool, :baseline_image, :target_image])
    |> validate_required([:runner_image_rollout_id, :line, :candidate_pool, :target_image])
    |> validate_format(:target_image, @pinned_image, message: "must be a ghcr.io/tuist image pinned by digest")
    |> validate_format(:baseline_image, @pinned_image, message: "must be a ghcr.io/tuist image pinned by digest")
    |> foreign_key_constraint(:runner_image_rollout_id)
    |> unique_constraint([:runner_image_rollout_id, :line])
  end

  def update_changeset(line, attrs) do
    cast(line, attrs, [
      :staged_at,
      :probe_status,
      :probe_url,
      :probed_at,
      :skipped_reason,
      :promoted_at,
      :candidate_opened_at,
      :candidate_closed_at,
      :watch_status,
      :watch_checked_at,
      :watch_ended_at
    ])
  end
end
