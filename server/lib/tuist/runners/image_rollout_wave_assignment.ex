defmodule Tuist.Runners.ImageRolloutWaveAssignment do
  @moduledoc """
  One account's wave in a runner image rollout, frozen at rollout creation
  like `Tuist.Kura.RolloutWaveAssignment`. Wave 0 is the accounts on
  `runner_image_candidate_rollout`; waves 1..3 order the remaining macOS
  runner accounts by recent jobs ascending, so lower-traffic accounts absorb
  earlier exposure.
  """
  use Ecto.Schema

  import Ecto.Changeset

  alias Tuist.Accounts.Account
  alias Tuist.Runners.ImageRollout

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "runner_image_rollout_wave_assignments" do
    field :wave, :integer

    belongs_to :rollout, ImageRollout, foreign_key: :runner_image_rollout_id, type: :binary_id
    belongs_to :account, Account

    timestamps(type: :utc_datetime)
  end

  def create_changeset(assignment \\ %__MODULE__{}, attrs) do
    assignment
    |> cast(attrs, [:runner_image_rollout_id, :account_id, :wave])
    |> validate_required([:runner_image_rollout_id, :account_id, :wave])
    |> validate_number(:wave, greater_than_or_equal_to: 0)
    |> foreign_key_constraint(:runner_image_rollout_id)
    |> foreign_key_constraint(:account_id)
    |> unique_constraint([:runner_image_rollout_id, :account_id])
  end
end
