defmodule Tuist.Repo.Migrations.CreateBazelModelKeys do
  use Ecto.Migration

  def change do
    create table(:bazel_model_keys, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :provider, :string, null: false
      # Vault-encrypted.
      add :key, :binary, null: false

      timestamps(type: :timestamptz)
    end

    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create unique_index(:bazel_model_keys, [:user_id])
  end
end
