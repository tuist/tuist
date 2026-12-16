defmodule Tuist.Repo.Migrations.IndexPendingDependencyFreshness do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def change do
    create index(:package_release_index, [:swift_sources],
             using: :gin,
             where: "swift_sources IS NOT NULL",
             concurrently: true
           )

    create index(:once_dependencies, [:freshness_retry_at, :id],
             name: :pending_dependency_freshness,
             where: "update_kind IS NULL OR freshness_retry_at IS NOT NULL",
             concurrently: true
           )
  end
end
