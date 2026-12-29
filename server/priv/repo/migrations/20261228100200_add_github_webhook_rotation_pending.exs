defmodule Tuist.Repo.Migrations.AddGithubWebhookRotationPending do
  use Ecto.Migration

  def change do
    alter table(:github_app_installations) do
      # A constant default does not rewrite the table on PostgreSQL 11+.
      # excellent_migrations:safety-assured-for-next-line column_added_with_default
      add :webhook_secret_rotation_pending, :boolean, default: false, null: false
    end
  end
end
