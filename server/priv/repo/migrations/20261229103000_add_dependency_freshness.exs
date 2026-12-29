defmodule Tuist.Repo.Migrations.AddDependencyFreshness do
  use Ecto.Migration

  def change do
    alter table(:once_dependencies) do
      add :latest_version, :text
      add :update_kind, :text
      add :freshness_retry_at, :timestamptz
    end

    create table(:package_release_index, primary_key: false) do
      add :ecosystem, :text, primary_key: true
      add :name, :text, primary_key: true
      add :versions, :map, null: false
      add :swift_sources, {:array, :binary}
      add :checked_at, :timestamptz, null: false
      add :refresh_at, :timestamptz
    end

    create table(:release_feeds, primary_key: false) do
      add :provider, :text, primary_key: true
      add :cursor, :text
      add :checked_at, :timestamptz
      add :next_request_at, :timestamptz
      add :blocked_until, :timestamptz
      add :failures, :integer, null: false, default: 0
    end
  end
end
