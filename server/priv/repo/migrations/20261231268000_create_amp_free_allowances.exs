defmodule Tuist.Repo.Migrations.CreateAmpFreeAllowances do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def change do
    create table(:amp_free_allowances, primary_key: false) do
      add :month, :date, primary_key: true
      add :creator_digest, :binary, primary_key: true
      add :account_id, references(:accounts, on_delete: :nilify_all)
    end

    create index(:amp_free_allowances, [:account_id], concurrently: true)
  end
end
