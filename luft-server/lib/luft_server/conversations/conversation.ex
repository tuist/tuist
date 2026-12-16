defmodule LuftServer.Conversations.Conversation do
  @moduledoc """
  One conversation in an account. Its kind decides which columns apply: a
  `:lounge` is public to its organization and has a `name` and `topic`; a
  `:direct` is private to the people in `direct_key`.
  """
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "conversations" do
    field :account_id, :integer
    field :kind, Ecto.Enum, values: [:lounge, :direct]
    field :name, :string
    field :topic, :string
    field :direct_key, :string
    field :created_by_id, :integer
    field :request_id, Ecto.UUID
    field :last_position, :integer, default: 0
    timestamps(type: :utc_datetime)
  end
end
