defmodule Tuist.Repo.Migrations.IndexAutomationAccountBindings do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def change do
    create unique_index(:automation_alerts, [:account_rule_id, :project_id],
             where: "account_rule_id IS NOT NULL",
             concurrently: true
           )
  end
end
