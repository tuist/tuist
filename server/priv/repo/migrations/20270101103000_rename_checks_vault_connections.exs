defmodule Tuist.Repo.Migrations.RenameChecksVaultConnections do
  @moduledoc """
  A vault is connected to a repository's `workflows`, which were called
  `checks` (`Tuist.Secrets.Connection`).
  """
  use Ecto.Migration

  # Only administrators create connections, so the table is tiny.
  # excellent_migrations:safety-assured-for-this-file check_constraint_added
  # excellent_migrations:safety-assured-for-this-file raw_sql_executed

  def up, do: rename_feature("checks", "workflows")
  def down, do: rename_feature("workflows", "checks")

  defp rename_feature(from, to) do
    drop constraint(:secret_vault_connections, :secret_vault_connections_one_target)

    execute "UPDATE secret_vault_connections SET feature = '#{to}' WHERE feature = '#{from}'"
    execute "UPDATE secret_events SET feature = '#{to}' WHERE feature = '#{from}'"

    create constraint(:secret_vault_connections, :secret_vault_connections_one_target,
             check: """
             CASE WHEN feature = '#{to}'
               THEN github_repository_id IS NOT NULL AND repository IS NOT NULL AND project_id IS NULL AND NOT everywhere
               ELSE github_repository_id IS NULL AND repository IS NULL AND (project_id IS NULL) = everywhere
             END
             """
           )
  end
end
