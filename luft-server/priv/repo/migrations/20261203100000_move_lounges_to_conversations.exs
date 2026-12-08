defmodule LuftServer.Repo.Migrations.MoveLoungesToConversations do
  use Ecto.Migration

  # Lounges and DMs become the first kinds in the conversation log that every
  # kind of conversation will share. The tables are renamed in place, so IDs,
  # positions, request IDs and read positions stay as they are and no row is
  # copied.
  #
  # Replicas migrate at boot while the previous release still serves, and that
  # release only knows the old names. The views at the end keep `lounges`,
  # `lounge_members` and `lounge_messages` readable and writable for it. A
  # later release drops them, and must do so before a conversation or event
  # kind exists that the previous release cannot read.

  @tables [
    {"lounges", "conversations"},
    {"lounge_members", "conversation_members"},
    {"lounge_messages", "conversation_events"}
  ]

  @constraints [
    {"conversations", "lounges_pkey", "conversations_pkey"},
    {"conversation_members", "lounge_members_pkey", "conversation_members_pkey"},
    {"conversation_members", "lounge_members_lounge_id_fkey",
     "conversation_members_conversation_id_fkey"},
    {"conversation_events", "lounge_messages_pkey", "conversation_events_pkey"},
    {"conversation_events", "lounge_messages_lounge_id_fkey",
     "conversation_events_conversation_id_fkey"}
  ]

  @indexes [
    {"lounges_account_id_request_id_index", "conversations_account_id_request_id_index"},
    {"lounges_account_id_name_index", "conversations_account_id_name_index"},
    {"lounges_account_id_direct_key_index", "conversations_account_id_direct_key_index"},
    {"lounges_created_by_id_index", "conversations_created_by_id_index"},
    {"lounge_members_user_id_index", "conversation_members_user_id_index"},
    {"lounge_messages_lounge_id_position_index",
     "conversation_events_conversation_id_position_index"},
    {"lounge_messages_lounge_id_request_id_index",
     "conversation_events_conversation_id_request_id_index"},
    {"lounge_messages_author_id_index", "conversation_events_author_id_index"}
  ]

  def up do
    for {old, new} <- @tables, do: execute("ALTER TABLE #{old} RENAME TO #{new}")

    execute "ALTER TABLE conversation_members RENAME COLUMN lounge_id TO conversation_id"
    execute "ALTER TABLE conversation_events RENAME COLUMN lounge_id TO conversation_id"

    for {table, old, new} <- @constraints,
        do: execute("ALTER TABLE #{table} RENAME CONSTRAINT #{old} TO #{new}")

    for {old, new} <- @indexes, do: execute("ALTER INDEX #{old} RENAME TO #{new}")

    # Every tenant row names its account, so a conversation's rows can be
    # exported, erased or moved by account without going through the parent.
    # Both tables are weeks old, so the backfill and the NOT NULL check run
    # here; on a table that has grown they would need their own batched steps.
    alter table(:conversation_members) do
      add :account_id, :bigint
    end

    alter table(:conversation_events) do
      add :account_id, :bigint
      add :kind, :text, null: false, default: "message"
    end

    for table <- ~w(conversation_members conversation_events) do
      execute """
      UPDATE #{table} r SET account_id = c.account_id
        FROM conversations c WHERE c.id = r.conversation_id
      """

      execute "ALTER TABLE #{table} ALTER COLUMN account_id SET NOT NULL"
    end

    # The conversation is the only source of a row's account: a writer cannot
    # choose it, and the previous release and the offline import, which do not
    # send it, still store it.
    execute """
    CREATE FUNCTION conversation_rows_account_id() RETURNS trigger AS $$
    BEGIN
      -- Without a conversation this is NULL and NOT NULL rejects the row.
      NEW.account_id := (SELECT account_id FROM conversations WHERE id = NEW.conversation_id);
      RETURN NEW;
    END
    $$ LANGUAGE plpgsql
    """

    for table <- ~w(conversation_members conversation_events) do
      execute """
      CREATE TRIGGER #{table}_account_id
        BEFORE INSERT OR UPDATE OF conversation_id, account_id ON #{table}
        FOR EACH ROW EXECUTE FUNCTION conversation_rows_account_id()
      """
    end

    execute """
    CREATE VIEW lounges AS
      SELECT id, account_id, kind, name, topic, direct_key, created_by_id, request_id,
             last_position, inserted_at, updated_at
        FROM conversations
    """

    execute """
    CREATE VIEW lounge_members AS
      SELECT conversation_id AS lounge_id, user_id, last_read_position, inserted_at, updated_at
        FROM conversation_members
    """

    execute """
    CREATE VIEW lounge_messages AS
      SELECT id, conversation_id AS lounge_id, author_id, request_id, position, body,
             inserted_at, updated_at
        FROM conversation_events
    """
  end

  def down do
    for {old, _new} <- @tables, do: execute("DROP VIEW #{old}")

    for table <- ~w(conversation_members conversation_events),
        do: execute("DROP TRIGGER #{table}_account_id ON #{table}")

    execute "DROP FUNCTION conversation_rows_account_id()"

    alter table(:conversation_events) do
      remove :kind
      remove :account_id
    end

    alter table(:conversation_members) do
      remove :account_id
    end

    for {old, new} <- @indexes, do: execute("ALTER INDEX #{new} RENAME TO #{old}")

    for {table, old, new} <- @constraints,
        do: execute("ALTER TABLE #{table} RENAME CONSTRAINT #{new} TO #{old}")

    execute "ALTER TABLE conversation_events RENAME COLUMN conversation_id TO lounge_id"
    execute "ALTER TABLE conversation_members RENAME COLUMN conversation_id TO lounge_id"

    for {old, new} <- @tables, do: execute("ALTER TABLE #{new} RENAME TO #{old}")
  end
end
