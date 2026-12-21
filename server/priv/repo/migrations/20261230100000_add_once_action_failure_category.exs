defmodule Tuist.Repo.Migrations.AddOnceActionFailureCategory do
  use Ecto.Migration

  def change do
    alter table(:once_runs) do
      add :action_failure_category, :string
      add :legacy_detail_totals, :map
    end

    # Old servers turn a failed insert into NEEDS_RESYNC. Serialize that
    # decision with the first ClickHouse write, even on a long-lived stream.
    # These temporary triggers do not scan or rewrite historical details.
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute """
            CREATE FUNCTION once_guard_legacy_insert() RETURNS trigger LANGUAGE plpgsql AS $$
            BEGIN
              PERFORM 1 FROM once_runs WHERE id = NEW.once_run_id AND legacy_detail_totals IS NULL FOR UPDATE;
              IF NOT FOUND THEN
                RAISE EXCEPTION 'Struo run has switched to ClickHouse';
              END IF;
              RETURN NEW;
            END $$
            """,
            "DROP FUNCTION once_guard_legacy_insert()"

    for table <- ~w(once_actions once_cache_events once_system_samples) do
      # excellent_migrations:safety-assured-for-next-line raw_sql_executed
      execute """
              CREATE TRIGGER once_guard_legacy_insert BEFORE INSERT ON #{table}
              FOR EACH ROW EXECUTE FUNCTION once_guard_legacy_insert()
              """,
              "DROP TRIGGER once_guard_legacy_insert ON #{table}"
    end

    # Old finalizers and hourly workers still recount these three fields
    # from PostgreSQL alone. Confirmed event totals only ever grow.
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute """
            CREATE FUNCTION once_guard_legacy_recount() RETURNS trigger LANGUAGE plpgsql AS $$
            BEGIN
              NEW.cached_action_ms_total := greatest(OLD.cached_action_ms_total, NEW.cached_action_ms_total);
              NEW.executed_action_ms_total := greatest(OLD.executed_action_ms_total, NEW.executed_action_ms_total);
              NEW.cache_event_count := greatest(OLD.cache_event_count, NEW.cache_event_count);
              RETURN NEW;
            END $$
            """,
            "DROP FUNCTION once_guard_legacy_recount()"

    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute """
            CREATE TRIGGER once_guard_legacy_recount
            BEFORE UPDATE OF cached_action_ms_total, executed_action_ms_total, cache_event_count ON once_runs
            FOR EACH ROW WHEN (OLD.legacy_detail_totals IS NOT NULL) EXECUTE FUNCTION once_guard_legacy_recount()
            """,
            "DROP TRIGGER once_guard_legacy_recount ON once_runs"
  end
end
