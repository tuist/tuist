defmodule Tuist.Runners.ImageLineHold do
  @moduledoc """
  An operator's hold on a runner image line (`Tuist.Runners.LineHolds`): the
  line runs `image` until the hold is lifted, and no release moves it. A
  hold placed on an image the line does not run yet is a rollback, which
  stages `image` on the line's hosts first and switches at `switched_at`.
  `hosts_holding` of `hosts_serving` is the staging progress the last tick
  saw, and `upcoming_lost_at` when a release run overwrote the line's
  upcoming image (`LineHolds`).
  """
  use Ecto.Schema

  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "runner_image_line_holds" do
    field :line, :string
    field :image, :string
    field :previous_image, :string
    field :immediate, :boolean, default: false
    field :reason, :string
    field :held_by, :string
    field :hosts_holding, :integer
    field :hosts_serving, :integer
    field :upcoming_written_at, :utc_datetime
    field :upcoming_lost_at, :utc_datetime
    field :switched_at, :utc_datetime
    field :lifted_at, :utc_datetime
    field :lifted_by, :string
    field :lift_reason, :string

    timestamps(type: :utc_datetime)
  end

  def create_changeset(attrs) do
    %__MODULE__{}
    |> cast(attrs, [:line, :image, :previous_image, :immediate, :reason, :held_by])
    |> validate_required([:line, :image, :reason, :held_by])
    |> validate_format(:image, ~r/@sha256:[a-f0-9]{64}\z/, message: "must be pinned by digest")
    |> unique_constraint(:line, name: :runner_image_line_holds_one_in_force_index, message: "is already held")
  end

  def update_changeset(hold, attrs) do
    cast(hold, attrs, [
      :hosts_holding,
      :hosts_serving,
      :upcoming_written_at,
      :upcoming_lost_at,
      :switched_at,
      :lifted_at,
      :lifted_by,
      :lift_reason
    ])
  end
end
