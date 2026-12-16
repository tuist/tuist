defmodule Tuist.Sandboxes.NodeKey do
  @moduledoc """
  One version of a Linux sandbox node's data key: 32 random bytes wrapped by
  `Tuist.Kura.VolumeKeys.TuistRootShareProvider`, which unlock the node's
  encrypted `/data/sandboxes` filesystem. See `Tuist.Sandboxes.NodeKeys`.
  """
  use Ecto.Schema

  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "sandbox_node_keys" do
    field :node_name, :string
    field :version, :integer
    field :share, :map

    timestamps(type: :utc_datetime)
  end

  def create_changeset(attrs) do
    %__MODULE__{}
    |> cast(attrs, [:node_name, :version, :share])
    |> validate_required([:node_name, :version, :share])
    |> validate_number(:version, greater_than: 0)
    |> unique_constraint([:node_name, :version])
  end
end
