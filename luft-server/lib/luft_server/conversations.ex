defmodule LuftServer.Conversations do
  @moduledoc """
  The ordered event log that every kind of conversation shares.

  A conversation belongs to one account. Its events take consecutive positions,
  a request ID appends at most once, and each member holds a read position that
  only advances. Callers authorize first: nothing here decides who may see a
  conversation, and each kind (`LuftServer.Lounges` for lounges and DMs) keeps
  its own rules for creating and listing them.
  """
  import Ecto.Query

  alias LuftServer.Conversations.Conversation
  alias LuftServer.Conversations.Event
  alias LuftServer.Conversations.Member
  alias LuftServer.Repo

  @doc """
  Appends a message at the next position and marks it read for its author.

  A retry with the same request ID, author and body returns the stored event
  without taking a position; the same request ID with another author or body
  is a `:request_conflict`.
  """
  def append(%Conversation{id: id}, %{author_id: author_id, request_id: request_id, body: body}) do
    Repo.transaction(
      fn ->
        # The row lock orders writers, so positions are consecutive.
        conversation = Repo.one!(from c in Conversation, where: c.id == ^id, lock: "FOR UPDATE")

        case Repo.get_by(Event, conversation_id: id, request_id: request_id) do
          %Event{author_id: ^author_id, body: ^body} = event ->
            event

          %Event{} ->
            Repo.rollback(:request_conflict)

          nil ->
            position = conversation.last_position + 1

            event =
              Repo.insert!(%Event{
                conversation_id: id,
                author_id: author_id,
                request_id: request_id,
                position: position,
                body: body
              })

            conversation =
              Repo.update!(
                Ecto.Changeset.change(conversation, last_position: position, updated_at: now())
              )

            mark_read(conversation, author_id, position)
            event
        end
      end,
      log: false
    )
  end

  @doc """
  Returns up to `limit` events in chronological order, the newest ones or
  those before position `before`, and whether older ones remain.
  """
  def page(%Conversation{id: id}, before, limit) do
    query =
      from e in Event,
        where: e.conversation_id == ^id,
        order_by: [desc: e.position],
        limit: ^(limit + 1)

    query = if before, do: from(e in query, where: e.position < ^before), else: query
    rows = Repo.all(query)
    {rows |> Enum.take(limit) |> Enum.reverse(), length(rows) > limit}
  end

  @doc "Adds people to a conversation; those already in it keep their read position."
  def join(%Conversation{}, []), do: :ok

  def join(%Conversation{id: id}, user_ids) do
    now = now()

    Repo.insert_all(
      Member,
      Enum.map(user_ids, &%{conversation_id: id, user_id: &1, inserted_at: now, updated_at: now}),
      on_conflict: :nothing,
      conflict_target: [:conversation_id, :user_id]
    )

    :ok
  end

  def member_ids(%Conversation{id: id}) do
    Repo.all(
      from m in Member, where: m.conversation_id == ^id, order_by: m.user_id, select: m.user_id
    )
  end

  @doc "A member's read position, or nil for someone who is not a member."
  def read_position(%Conversation{id: id}, user_id) do
    Repo.one(
      from m in Member,
        where: m.conversation_id == ^id and m.user_id == ^user_id,
        select: m.last_read_position
    )
  end

  @doc """
  Moves a person's read position forward to `position`, at most the last
  position `conversation` holds, and returns where it now stands. A lower
  position than the stored one changes nothing.
  """
  def mark_read(%Conversation{id: id, last_position: last}, user_id, position) do
    now = now()

    {1, [%{last_read_position: read}]} =
      Repo.insert_all(
        Member,
        [
          %{
            conversation_id: id,
            user_id: user_id,
            last_read_position: min(position, last),
            inserted_at: now,
            updated_at: now
          }
        ],
        conflict_target: [:conversation_id, :user_id],
        on_conflict:
          from(m in Member,
            update: [
              set: [
                last_read_position:
                  fragment("GREATEST(?, EXCLUDED.last_read_position)", m.last_read_position)
              ]
            ]
          ),
        returning: [:last_read_position]
      )

    read
  end

  defp now, do: DateTime.truncate(DateTime.utc_now(), :second)
end
