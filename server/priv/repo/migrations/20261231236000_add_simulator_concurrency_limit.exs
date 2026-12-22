defmodule Tuist.Repo.Migrations.AddSimulatorConcurrencyLimit do
  use Ecto.Migration

  # Release the column DDL lock before backfilling and scanning the constraint.
  @disable_ddl_transaction true

  def up do
    alter table(:accounts) do
      # PostgreSQL 16 stores constant defaults without rewriting existing rows.
      # The free plan's default: four iOS simulators, one Mac. Paid plans are
      # raised below.
      # excellent_migrations:safety-assured-for-next-line column_added_with_default
      add :simulator_concurrency_limit, :integer, default: 4, null: false
    end

    alter table(:sandbox_concurrency_history) do
      # Simulators only: their limit counts simulators, not vCPUs.
      add :simulators, :integer
    end

    flush()

    # The simulators platform records no vCPUs.
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute "ALTER TABLE sandbox_concurrency_history ALTER COLUMN vcpus DROP NOT NULL"

    # Small row updates: accounts with a live paid subscription.
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute(paid_statement())

    # NOT VALID avoids a table scan under the DDL lock; validation follows separately.
    # excellent_migrations:safety-assured-for-next-line check_constraint_added
    create constraint(:accounts, :accounts_simulator_concurrency_limit_positive,
             check: "simulator_concurrency_limit > 0",
             validate: false
           )

    flush()
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute "ALTER TABLE accounts VALIDATE CONSTRAINT accounts_simulator_concurrency_limit_positive"

    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute function(true)
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute "DROP TRIGGER record_sandbox_concurrency_history ON accounts"
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute trigger(true)
  end

  def down do
    # Roll back binaries first.
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute "DROP TRIGGER record_sandbox_concurrency_history ON accounts"
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute function(false)
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute trigger(false)
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute "DELETE FROM sandbox_concurrency_history WHERE platform = 'simulators'"
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute "ALTER TABLE sandbox_concurrency_history ALTER COLUMN vcpus SET NOT NULL"

    alter table(:sandbox_concurrency_history) do
      # excellent_migrations:safety-assured-for-next-line column_removed
      remove :simulators
    end

    alter table(:accounts) do
      # excellent_migrations:safety-assured-for-next-line column_removed
      remove :simulator_concurrency_limit
    end
  end

  # Paid plans (enterprise = 1, pro = 3) get 8 simulators, two Macs.
  def paid_statement do
    """
    UPDATE accounts AS a
       SET simulator_concurrency_limit = 8
     WHERE a.simulator_concurrency_limit < 8
       AND EXISTS (
         SELECT 1 FROM subscriptions s
          WHERE s.account_id = a.id
            AND s.status IN ('active', 'trialing', 'past_due')
            AND s.plan IN (1, 3)
       )
    """
  end

  # As 20261202160000_record_sandbox_concurrency_growth wrote it, plus the
  # simulator limit when `simulators`.
  defp function(simulators) do
    simulator_branch =
      if simulators do
        """
          IF NEW.simulator_concurrency_limit IS DISTINCT FROM OLD.simulator_concurrency_limit THEN
            INSERT INTO sandbox_concurrency_history (account_id, platform, simulators, source, reason)
            VALUES (NEW.id, 'simulators', NEW.simulator_concurrency_limit, source, reason);
          END IF;
        """
      else
        ""
      end

    """
    CREATE OR REPLACE FUNCTION record_sandbox_concurrency_history() RETURNS trigger AS $$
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
    #{simulator_branch}
      RETURN NEW;
    END;
    $$ LANGUAGE plpgsql;
    """
  end

  defp trigger(simulators) do
    columns = "sandbox_vcpus_limit, sandbox_memory_gb_limit, sandbox_macos_vcpus_limit"
    columns = if simulators, do: columns <> ", simulator_concurrency_limit", else: columns

    """
    CREATE TRIGGER record_sandbox_concurrency_history
    AFTER UPDATE OF #{columns} ON accounts
    FOR EACH ROW EXECUTE FUNCTION record_sandbox_concurrency_history();
    """
  end
end
