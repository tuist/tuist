defmodule Tuist.Repo.Migrations.AddCreatedByToRunnerRemoteBuilds do
  @moduledoc """
  Who queued a remote build: the user (a session, or the person an OAuth
  token was issued to) and the account token it authenticated with.
  `created_by_token_id` has no foreign key, so revoking a leaked token
  keeps the record of what it queued. `source_id` becomes unique: the first
  build to complete deletes its patch, so two builds cannot share one.
  """
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def change do
    alter table(:runner_remote_builds) do
      # excellent_migrations:safety-assured-for-next-line column_reference_added
      add :created_by_user_id, references(:users, on_delete: :nilify_all)
      add :created_by_token_id, :uuid
    end

    # Deleting a user nulls its column, which this keeps from scanning the table.
    create index(:runner_remote_builds, [:created_by_user_id], concurrently: true)
    # One build per uploaded patch, since the first to complete deletes it.
    create unique_index(:runner_remote_builds, [:source_id], concurrently: true)
  end
end
