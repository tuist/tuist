defmodule Atlas.Repo.Migrations.CreateAdSpendDays do
  use Ecto.Migration

  def change do
    create table(:ad_spend_days, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :platform, :string, null: false
      add :ad_id, :string, null: false
      add :day, :date, null: false
      add :campaign_id, :string, null: false
      add :campaign_name, :string, null: false
      add :ad_name, :string, null: false

      add :impressions, :integer, null: false, default: 0
      add :clicks, :integer, null: false, default: 0
      add :spend, :decimal, null: false, default: 0
      add :currency, :string, null: false

      timestamps()
    end

    create unique_index(:ad_spend_days, [:platform, :ad_id, :day])
    create index(:ad_spend_days, [:day])
  end
end
