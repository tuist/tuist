defmodule Atlas.Repo.Migrations.ExtendAcquisitionEvidence do
  use Ecto.Migration

  def change do
    alter table(:ad_spend_days) do
      add :account_id, :string
      add :reporting_timezone, :string
      add :period_start, :utc_datetime
      add :period_end, :utc_datetime
      add :source, :string
      add :medium, :string
      add :campaign, :string
      add :content, :string
      add :site, :string
    end

    # The original unique key was account-agnostic. Legacy rows stay unmapped
    # (unknown account/timezone) until re-read; never guess their provenance.
    drop unique_index(:ad_spend_days, [:platform, :ad_id, :day])
    create unique_index(:ad_spend_days, [:platform, :account_id, :ad_id, :day])

    create table(:acquisition_paid_histories, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :customer_id, :string, null: false
      add :first_paid_at, :utc_datetime
      add :first_invoice_id, :string
      add :offline_payment, :boolean, null: false, default: false
      add :observed_at, :utc_datetime, null: false
    end

    create unique_index(:acquisition_paid_histories, [:customer_id])
  end
end
