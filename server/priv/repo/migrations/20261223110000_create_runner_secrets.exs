defmodule Tuist.Repo.Migrations.CreateRunnerSecrets do
  @moduledoc """
  An account's build secrets (`Tuist.Runners.Secrets`), which its remote
  builds receive as masked environment variables. `value` is Cloak-encrypted
  through `Tuist.Vault.Binary`.
  """
  use Ecto.Migration

  def change do
    create table(:runner_secrets, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :account_id, references(:accounts, on_delete: :delete_all), null: false
      add :name, :string, null: false
      add :value, :binary, null: false

      timestamps(type: :timestamptz)
    end

    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create unique_index(:runner_secrets, [:account_id, :name])
  end
end
