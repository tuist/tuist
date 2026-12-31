defmodule Tuist.Repo.Migrations.RecordCheckRunRepositoryVisibility do
  use Ecto.Migration

  def change do
    alter table(:check_runs) do
      # A constant default doesn't rewrite the table.
      # excellent_migrations:safety-assured-for-next-line column_added_with_default
      add :public_repository, :boolean, null: false, default: false
    end
  end
end
