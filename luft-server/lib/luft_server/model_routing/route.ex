defmodule LuftServer.ModelRouting.Route do
  @moduledoc """
  One of a person's model routes. A nil `subscription_id`, `model` or
  `reasoning_effort` follows Luft's default. Only `LuftServer.ModelRouting`
  reads these rows.
  """
  use Ecto.Schema

  @primary_key false
  schema "model_routes" do
    field :user_sub, :string, primary_key: true
    field :route, :string, primary_key: true
    field :subscription_id, :binary_id
    field :model, :string
    field :reasoning_effort, :string

    timestamps(type: :utc_datetime)
  end
end
