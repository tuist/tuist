defmodule Tuist.Repo.Migrations.CreateAccountImages do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def change do
    create table(:account_images, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :account_id, references(:accounts, on_delete: :delete_all), null: false
      add :name, :string, null: false
      add :source, :text, null: false
      add :target_platform, :string, null: false, default: "linux/amd64"
      add :state, :string, null: false, default: "registered"

      timestamps(type: :timestamptz)
    end

    create unique_index(:account_images, [:account_id, :name], concurrently: true)
  end
end
