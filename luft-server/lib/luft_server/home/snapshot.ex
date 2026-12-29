defmodule LuftServer.Home.Snapshot do
  @moduledoc false
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "home_snapshots" do
    field :state_id, :binary_id
    field :generation, :integer
    field :recipe_version, :integer
    field :items, {:array, :map}, default: []
    field :opener, :string
    field :sources, {:array, :map}, default: []
    field :generated_at, :utc_datetime
    field :expires_at, :utc_datetime
  end
end
