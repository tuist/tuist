defmodule Tuist.Tests.Coverage.Gates.Policy do
  @moduledoc """
  Whether a project's coverage gate (`Tuist.Tests.Coverage.Gates`) is on, and
  who may accept a failed check. Turning it off leaves its rules
  (`Gates.Rule`) as they are.
  """
  use Ecto.Schema

  import Ecto.Changeset

  @primary_key {:project_id, :id, autogenerate: false}
  schema "coverage_gate_policies" do
    field :enabled, :boolean, default: false
    field :approval_policy, Ecto.Enum, values: [:everyone, :selected], default: :everyone

    timestamps(type: :utc_datetime)
  end

  def changeset(policy, attrs) do
    policy
    |> cast(attrs, [:enabled, :approval_policy])
    |> validate_required([:enabled, :approval_policy])
    |> foreign_key_constraint(:project_id)
  end
end
