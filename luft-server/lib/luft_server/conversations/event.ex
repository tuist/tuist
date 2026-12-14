defmodule LuftServer.Conversations.Event do
  @moduledoc "One entry in a conversation's log, ordered by `position`."
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "conversation_events" do
    field :conversation_id, :binary_id
    # The database copies this from the conversation; writers do not set it.
    field :account_id, :integer
    field :kind, Ecto.Enum, values: [:message], default: :message
    field :author_id, :integer
    field :request_id, Ecto.UUID
    field :position, :integer
    field :body, :string
    timestamps(type: :utc_datetime)
  end
end
