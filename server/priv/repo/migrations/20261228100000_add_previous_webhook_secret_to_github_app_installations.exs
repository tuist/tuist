defmodule Tuist.Repo.Migrations.AddPreviousWebhookSecretToGithubAppInstallations do
  use Ecto.Migration

  def change do
    alter table(:github_app_installations) do
      # The webhook secret a rotation replaced, accepted alongside the current
      # one until `previous_webhook_secret_expires_at` so deliveries GitHub
      # signed before the switch still verify.
      add :previous_webhook_secret, :binary
      add :previous_webhook_secret_expires_at, :timestamptz
    end
  end
end
