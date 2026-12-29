defmodule Tuist.Repo.Migrations.RecordRemoteExecutionLimitHistory do
  use Ecto.Migration

  def up do
    # Every change to an account's remote execution limits, so
    # `Tuist.RemoteExecution.Limits` can hold growth after an operator's edit
    # and pace its own.
    create table(:remote_execution_limit_history) do
      add :account_id, references(:accounts, on_delete: :delete_all), null: false
      add :vcpus, :integer, null: false
      add :memory_gb, :integer, null: false
      add :source, :string, null: false
      add :reason, :text, null: false, default: ""
      add :recorded_at, :timestamptz, null: false, default: fragment("clock_timestamp()")
    end

    # New, empty table.
    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create index(:remote_execution_limit_history, [:account_id, :recorded_at])
    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create index(:remote_execution_limit_history, [:source, :recorded_at])

    # Like the sandbox limits' history, the trigger records every change, from
    # the ops UI and direct SQL as `manual` unless the writer names its
    # source, and commits or rolls back with the limit itself.
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute """
    CREATE FUNCTION record_remote_execution_limit_history() RETURNS trigger AS $$
    BEGIN
      IF NEW.remote_execution_vcpus_limit IS DISTINCT FROM OLD.remote_execution_vcpus_limit
         OR NEW.remote_execution_memory_gb_limit IS DISTINCT FROM OLD.remote_execution_memory_gb_limit THEN
        INSERT INTO remote_execution_limit_history (account_id, vcpus, memory_gb, source, reason)
        VALUES (
          NEW.id,
          NEW.remote_execution_vcpus_limit,
          NEW.remote_execution_memory_gb_limit,
          COALESCE(NULLIF(current_setting('tuist.remote_execution_limit_source', true), ''), 'manual'),
          COALESCE(current_setting('tuist.remote_execution_limit_reason', true), '')
        );
      END IF;
      RETURN NEW;
    END;
    $$ LANGUAGE plpgsql;
    """

    # Fires only for updates that touch a limit column, so other account
    # writes pay nothing.
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute """
    CREATE TRIGGER record_remote_execution_limit_history
    AFTER UPDATE OF remote_execution_vcpus_limit, remote_execution_memory_gb_limit ON accounts
    FOR EACH ROW EXECUTE FUNCTION record_remote_execution_limit_history();
    """
  end

  def down do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute "DROP TRIGGER record_remote_execution_limit_history ON accounts"
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute "DROP FUNCTION record_remote_execution_limit_history()"
    # excellent_migrations:safety-assured-for-next-line table_dropped
    drop table(:remote_execution_limit_history)
  end
end
