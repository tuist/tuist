defmodule Tuist.Repo.Migrations.ClearGithubAppInstallationClientSecrets do
  use Ecto.Migration

  # Manifest-flow (GitHub Enterprise Server) installations stored the App's
  # OAuth client secret, but Tuist never uses it: it only authenticates as the
  # App with its private key. Holding an unused credential only adds exposure,
  # so the manifest flow stopped persisting it and this clears existing values.
  # The column stays so older releases keep loading the schema during rollout.
  def up do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute(
      "UPDATE github_app_installations SET client_secret = NULL WHERE client_secret IS NOT NULL"
    )
  end

  def down, do: :ok
end
