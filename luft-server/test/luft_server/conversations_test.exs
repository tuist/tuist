defmodule LuftServer.ConversationsTest do
  use LuftServerWeb.ConnCase, async: false

  alias LuftServer.Conversations
  alias LuftServer.Conversations.Conversation
  alias LuftServer.Conversations.Event
  alias LuftServer.Conversations.Member
  alias LuftServer.Repo

  defp conversation(account_id) do
    Repo.insert!(%Conversation{
      account_id: account_id,
      kind: :lounge,
      name: "general",
      request_id: Ecto.UUID.generate()
    })
  end

  test "events and members take their conversation's account, whatever a writer sends" do
    conversation = conversation(100)
    _other = conversation(200)

    {:ok, _} =
      Conversations.append(conversation, %{
        author_id: 1,
        request_id: Ecto.UUID.generate(),
        body: "hello"
      })

    Repo.insert!(%Event{
      conversation_id: conversation.id,
      account_id: 200,
      request_id: Ecto.UUID.generate(),
      position: 2,
      body: "claims another account"
    })

    :ok = Conversations.join(conversation, [2])

    assert Event |> Repo.all() |> Enum.map(&{&1.position, &1.account_id, &1.kind}) |> Enum.sort() ==
             [{1, 100, :message}, {2, 100, :message}]

    assert Member |> Repo.all() |> Enum.map(&{&1.user_id, &1.account_id}) |> Enum.sort() ==
             [{1, 100}, {2, 100}]

    Repo.update_all(Event, set: [account_id: 200])
    assert Event |> Repo.all() |> Enum.map(& &1.account_id) == [100, 100]
  end

  # Replicas migrate at boot while the previous release still serves. These
  # are that release's statements against the names it knows. Delete this test
  # with the migration that drops the views.
  test "the previous release reads and writes the log through the lounge views" do
    lounge_id = Ecto.UUID.bingenerate()
    request_id = Ecto.UUID.bingenerate()
    now = DateTime.utc_now()

    create = fn id, request_id, name ->
      Repo.query!(
        """
        INSERT INTO lounges (id, account_id, kind, name, created_by_id, request_id, inserted_at, updated_at)
        VALUES ($1, 100, 'lounge', $2, 1, $3, $4, $4) ON CONFLICT DO NOTHING
        """,
        [id, name, request_id, now]
      ).num_rows
    end

    assert create.(lounge_id, request_id, "general") == 1
    assert create.(Ecto.UUID.bingenerate(), request_id, "replayed") == 0
    assert create.(Ecto.UUID.bingenerate(), Ecto.UUID.bingenerate(), "general") == 0

    direct = fn ->
      Repo.query!(
        """
        INSERT INTO lounges (id, account_id, kind, direct_key, created_by_id, request_id, inserted_at, updated_at)
        VALUES ($1, 100, 'direct', '1,2', 1, $2, $3, $3)
        ON CONFLICT (account_id, direct_key) WHERE kind = 'direct' DO NOTHING
        """,
        [Ecto.UUID.bingenerate(), Ecto.UUID.bingenerate(), now]
      ).num_rows
    end

    assert direct.() == 1
    assert direct.() == 0

    assert %{rows: [[0]]} =
             Repo.query!("SELECT last_position FROM lounges WHERE id = $1 FOR UPDATE", [lounge_id])

    Repo.query!(
      """
      INSERT INTO lounge_messages (id, lounge_id, author_id, request_id, position, body, inserted_at, updated_at)
      VALUES ($1, $2, 1, $3, 1, 'from the previous release', $4, $4)
      """,
      [Ecto.UUID.bingenerate(), lounge_id, Ecto.UUID.bingenerate(), now]
    )

    Repo.query!("UPDATE lounges SET last_position = 1, updated_at = $2 WHERE id = $1", [
      lounge_id,
      now
    ])

    mark = fn position ->
      Repo.query!(
        """
        INSERT INTO lounge_members AS m (lounge_id, user_id, last_read_position, inserted_at, updated_at)
        VALUES ($1, 1, $2, $3, $3)
        ON CONFLICT (lounge_id, user_id) DO UPDATE
          SET last_read_position = GREATEST(m.last_read_position, EXCLUDED.last_read_position)
        """,
        [lounge_id, position, now]
      )
    end

    mark.(1)
    mark.(0)

    assert %{rows: [[1, "from the previous release"]]} =
             Repo.query!("SELECT position, body FROM lounge_messages WHERE lounge_id = $1", [
               lounge_id
             ])

    conversation = Repo.get!(Conversation, Ecto.UUID.cast!(lounge_id))
    assert %Conversation{kind: :lounge, name: "general", last_position: 1} = conversation
    assert Conversations.read_position(conversation, 1) == 1

    assert {[%Event{position: 1, kind: :message, account_id: 100, author_id: 1}], false} =
             Conversations.page(conversation, nil, 50)
  end
end
