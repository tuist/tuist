defmodule Tuist.Repo.Migrations.AddSandboxMacosVcpusLimit do
  use Ecto.Migration

  # Release the column DDL lock before backfilling and scanning the constraint.
  @disable_ddl_transaction true

  def up do
    alter table(:accounts) do
      # PostgreSQL 16 stores constant defaults without rewriting existing rows.
      # Air's default; paid plans and tuist are raised below.
      # excellent_migrations:safety-assured-for-next-line column_added_with_default
      add :sandbox_macos_vcpus_limit, :integer, default: 16, null: false
    end

    flush()

    # Small row updates: accounts with a live paid subscription, and tuist.
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute(paid_statement())
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute(tuist_statement())

    # NOT VALID avoids a table scan under the DDL lock; validation follows separately.
    # excellent_migrations:safety-assured-for-next-line check_constraint_added
    create constraint(:accounts, :accounts_sandbox_macos_vcpus_limit_positive,
             check: "sandbox_macos_vcpus_limit > 0",
             validate: false
           )

    flush()
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute "ALTER TABLE accounts VALIDATE CONSTRAINT accounts_sandbox_macos_vcpus_limit_positive"
  end

  def down do
    alter table(:accounts) do
      # Roll back binaries first; only this new account setting is removed.
      # excellent_migrations:safety-assured-for-next-line column_removed
      remove :sandbox_macos_vcpus_limit
    end
  end

  # Paid plans (enterprise = 1, pro = 3) get the runner macOS default, 48
  # vCPUs: six half-host Macs.
  def paid_statement do
    """
    UPDATE accounts AS a
       SET sandbox_macos_vcpus_limit = 48
     WHERE a.sandbox_macos_vcpus_limit < 48
       AND EXISTS (
         SELECT 1 FROM subscriptions s
          WHERE s.account_id = a.id
            AND s.status IN ('active', 'trialing', 'past_due')
            AND s.plan IN (1, 3)
       )
    """
  end

  # tuist's own agents ran about 16 Macs at once on 2026-12-01.
  def tuist_statement do
    """
    UPDATE accounts SET sandbox_macos_vcpus_limit = 128
     WHERE name = 'tuist' AND sandbox_macos_vcpus_limit < 128
    """
  end
end
