defmodule Atlas.Repo.Migrations.CreateSocialAccountDailyMetrics do
  use Ecto.Migration

  # LinkedIn's member analytics permission returns totals across a person's
  # posts per day, not the posts themselves, so personal LinkedIn accounts are
  # tracked per day instead of per post.
  def change do
    create table(:social_account_daily_metrics, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :social_account_id,
          references(:social_accounts, type: :binary_id, on_delete: :delete_all), null: false

      add :day, :date, null: false
      add :impressions, :integer, null: false, default: 0
      add :reactions, :integer, null: false, default: 0
      add :comments, :integer, null: false, default: 0
      add :reposts, :integer, null: false, default: 0

      timestamps(type: :utc_datetime)
    end

    create unique_index(:social_account_daily_metrics, [:social_account_id, :day])
  end
end
