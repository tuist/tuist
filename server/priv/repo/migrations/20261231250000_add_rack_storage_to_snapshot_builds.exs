defmodule Tuist.Repo.Migrations.AddRackStorageToSnapshotBuilds do
  use Ecto.Migration

  # Whether a rack Mac uploaded the build to the rack's snapshot store, so
  # its comparison reads there first and its objects are copied out after
  # the verdict. Builds before this column were all uploaded to the
  # account's storage or, for the tuist account, copied out already.
  def change do
    alter table(:snapshot_builds) do
      # A constant default is metadata-only on PostgreSQL 11+: no table rewrite.
      # excellent_migrations:safety-assured-for-next-line column_added_with_default
      add :rack_storage, :boolean, null: false, default: false
    end
  end
end
