defmodule Tuist.Repo.Migrations.AddSpendPeriodToAutomationRules do
  use Ecto.Migration

  def change do
    alter table(:automation_account_rules) do
      add :spend_period_start, :timestamptz
      add :spend_period_end, :timestamptz
      add :pending_spend_period_start, :timestamptz
      add :last_spend_period_start, :timestamptz
    end
  end
end
