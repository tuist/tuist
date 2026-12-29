defmodule Tuist.Repo.Migrations.CreatePublicAdvisoryCache do
  use Ecto.Migration

  def change do
    create table(:public_advisory_cache, primary_key: false) do
      add :key, :binary, primary_key: true
      add :advisories, {:array, :map}, null: false
      add :checked_at, :timestamptz, null: false
    end
  end
end
