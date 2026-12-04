defmodule Tuist.Repo.Migrations.RecordSandboxConcurrencyGrowth do
  use Ecto.Migration

  def up do
    # Refused admissions at an account limit, one row per request (a
    # sandbox, an Amp Orb, or an agent environment's new sessions), so
    # `Tuist.Sandboxes.ConcurrencySizing` can grow the limit that refused them.
    create table(:sandbox_limit_refusals) do
      add :account_id, references(:accounts, on_delete: :delete_all), null: false
      add :platform, :string, null: false
      add :request_key, :string, null: false
      add :cpu_milli, :integer, null: false
      add :memory_mb, :integer, null: false
      add :refusals, :integer, null: false, default: 1
      add :first_refused_at, :timestamptz, null: false
      add :refused_at, :timestamptz, null: false
      add :admitted_at, :timestamptz
    end

    # New, empty tables.
    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create unique_index(:sandbox_limit_refusals, [:account_id, :request_key])
    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create index(:sandbox_limit_refusals, [:refused_at])

    create table(:sandbox_concurrency_history) do
      add :account_id, references(:accounts, on_delete: :delete_all), null: false
      add :platform, :string, null: false
      add :vcpus, :integer, null: false
      # Linux only: the macOS limit counts vCPUs alone.
      add :memory_gb, :integer
      add :source, :string, null: false
      add :reason, :text, null: false, default: ""
      add :recorded_at, :timestamptz, null: false, default: fragment("clock_timestamp()")
    end

    # excellent_migrations:safety-assured-for-next-line index_not_concurrently many_columns_index
    create index(:sandbox_concurrency_history, [:account_id, :platform, :recorded_at, :id])
    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create index(:sandbox_concurrency_history, [:source, :recorded_at])

    # Like runner limits' history, the trigger records every change, from
    # the ops UI, billing and direct SQL as `manual` unless the writer names
    # its source, and commits or rolls back with the limit itself.
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute """
    CREATE FUNCTION record_sandbox_concurrency_history() RETURNS trigger AS $$
    DECLARE
      source text := COALESCE(NULLIF(current_setting('tuist.sandbox_concurrency_source', true), ''), 'manual');
      reason text := COALESCE(current_setting('tuist.sandbox_concurrency_reason', true), '');
    BEGIN
      IF NEW.sandbox_vcpus_limit IS DISTINCT FROM OLD.sandbox_vcpus_limit
         OR NEW.sandbox_memory_gb_limit IS DISTINCT FROM OLD.sandbox_memory_gb_limit THEN
        INSERT INTO sandbox_concurrency_history (account_id, platform, vcpus, memory_gb, source, reason)
        VALUES (NEW.id, 'linux', NEW.sandbox_vcpus_limit, NEW.sandbox_memory_gb_limit, source, reason);
      END IF;
      IF NEW.sandbox_macos_vcpus_limit IS DISTINCT FROM OLD.sandbox_macos_vcpus_limit THEN
        INSERT INTO sandbox_concurrency_history (account_id, platform, vcpus, source, reason)
        VALUES (NEW.id, 'darwin', NEW.sandbox_macos_vcpus_limit, source, reason);
      END IF;
      RETURN NEW;
    END;
    $$ LANGUAGE plpgsql;
    """

    # Fires only for updates that touch a limit column, so other account
    # writes pay nothing.
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute """
    CREATE TRIGGER record_sandbox_concurrency_history
    AFTER UPDATE OF sandbox_vcpus_limit, sandbox_memory_gb_limit, sandbox_macos_vcpus_limit ON accounts
    FOR EACH ROW EXECUTE FUNCTION record_sandbox_concurrency_history();
    """
  end

  def down do
    # Roll back the application before removing what it writes.
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute "DROP TRIGGER record_sandbox_concurrency_history ON accounts"
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute "DROP FUNCTION record_sandbox_concurrency_history()"
    # excellent_migrations:safety-assured-for-next-line table_dropped
    drop table(:sandbox_concurrency_history)
    # excellent_migrations:safety-assured-for-next-line table_dropped
    drop table(:sandbox_limit_refusals)
  end
end
