defmodule TuistOps.Repo.Migrations.AddGithubUserIdToJitElevations do
  use Ecto.Migration

  # A GitHub login can be renamed while its account is an organization
  # admin, so the revert finds the promoted account by its numeric user
  # id. Null for cluster elevations and rows created before this column.
  def change do
    alter table(:tailscale_jit_elevations) do
      add :github_user_id, :bigint
    end
  end
end
