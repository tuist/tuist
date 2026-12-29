defmodule Tuist.Repo.Migrations.AddBazelMigrationIdToSandboxes do
  @moduledoc """
  `sandboxes.bazel_migration_id`: the Zero to Bazel run a sandbox belongs to
  (`Tuist.BazelMigrations.Executor.Sandbox`). Such a sandbox holds the
  requester's ChatGPT token, a cache credential of theirs and a private
  checkout, so the account's sandbox list, API, MCP, dashboard and SSH never
  show it or reach inside it. No foreign key: the run's row may go first and
  the sandbox still has to stay hidden until it is deleted. Existing rows stay
  NULL.
  """
  use Ecto.Migration

  def change do
    alter table(:sandboxes) do
      add :bazel_migration_id, :uuid
    end
  end
end
