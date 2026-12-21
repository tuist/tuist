defmodule Tuist.Repo.Migrations.AddAccountImageBuilds do
  use Ecto.Migration

  def change do
    alter table(:account_images) do
      add :build_id, :uuid
      add :build_requested_at, :timestamptz
      add :build_error, :string
      add :artifact, :map
    end
  end
end
