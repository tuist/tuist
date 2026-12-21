defmodule LuftServer.Home.State do
  @moduledoc false
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "home_states" do
    field :account_id, :integer
    field :user_id, :integer
    field :requested_generation, :integer, default: 0
    field :completed_generation, :integer, default: 0
    field :requested_at, :utc_datetime
    field :failed_at, :utc_datetime
    field :failure_reason, :string
    timestamps(type: :utc_datetime)
  end
end
