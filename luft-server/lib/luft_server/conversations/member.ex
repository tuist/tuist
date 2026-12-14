defmodule LuftServer.Conversations.Member do
  @moduledoc "A person in a conversation and their monotonic read position."
  use Ecto.Schema

  @primary_key false
  schema "conversation_members" do
    field :conversation_id, :binary_id, primary_key: true
    field :user_id, :integer, primary_key: true
    # The database copies this from the conversation; writers do not set it.
    field :account_id, :integer
    field :last_read_position, :integer, default: 0
    timestamps(type: :utc_datetime)
  end
end
