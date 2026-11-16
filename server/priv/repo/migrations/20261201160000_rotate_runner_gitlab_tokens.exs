defmodule Tuist.Repo.Migrations.RotateRunnerGitlabTokens do
  @moduledoc """
  Tuist rotates GitLab runner authentication tokens itself, and merge request
  lookups use the job token instead of a stored access token.

  The stored access tokens are erased here. The `api_token` column stays until
  a follow-up release drops it: servers still running the previous release
  select it while this migration runs as a pre-upgrade hook. A trigger discards
  legacy writes so those servers cannot restore a credential after the wipe.
  """
  use Ecto.Migration

  def up do
    alter table(:runner_gitlab_connections) do
      add :runner_token_rotated_at, :timestamptz
      add :runner_token_expires_at, :timestamptz
    end

    # Install the guard in the same transaction as the wipe. Old replicas can
    # still save runner settings, but their unused access tokens are discarded.
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute """
    CREATE FUNCTION clear_runner_gitlab_api_token() RETURNS trigger AS $$
    BEGIN
      NEW.api_token := NULL;
      RETURN NEW;
    END;
    $$ LANGUAGE plpgsql;
    """

    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute """
    CREATE TRIGGER clear_runner_gitlab_api_token
      BEFORE INSERT OR UPDATE OF api_token ON runner_gitlab_connections
      FOR EACH ROW EXECUTE FUNCTION clear_runner_gitlab_api_token();
    """

    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute "UPDATE runner_gitlab_connections SET api_token = NULL WHERE api_token IS NOT NULL"
  end

  def down do
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute "DROP TRIGGER IF EXISTS clear_runner_gitlab_api_token ON runner_gitlab_connections"
    # excellent_migrations:safety-assured-for-next-line raw_sql_executed
    execute "DROP FUNCTION IF EXISTS clear_runner_gitlab_api_token()"

    alter table(:runner_gitlab_connections) do
      # excellent_migrations:safety-assured-for-next-line column_removed
      remove :runner_token_rotated_at
      # excellent_migrations:safety-assured-for-next-line column_removed
      remove :runner_token_expires_at
    end
  end
end
