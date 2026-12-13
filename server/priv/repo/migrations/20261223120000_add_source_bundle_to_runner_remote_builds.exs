defmodule Tuist.Repo.Migrations.AddSourceBundleToRunnerRemoteBuilds do
  @moduledoc """
  Whether a remote build's CLI uploaded its commit as a Git bundle, which the
  runner checks out instead of cloning the connected repository. Builds from
  CLIs that predate the upload clone as before.
  """
  use Ecto.Migration

  def change do
    alter table(:runner_remote_builds) do
      # A constant default is metadata-only on PostgreSQL 11+, so no table rewrite.
      # excellent_migrations:safety-assured-for-next-line column_added_with_default
      add :source_bundle, :boolean, null: false, default: false
    end
  end
end
