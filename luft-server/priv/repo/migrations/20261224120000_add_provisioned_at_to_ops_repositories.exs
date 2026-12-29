defmodule LuftServer.Repo.Migrations.AddProvisionedAtToOpsRepositories do
  use Ecto.Migration

  # Null on existing rows: their next use creates the repository if needed, which
  # leaves an existing one alone, and records it.
  def change do
    alter table(:organization_ops_repositories) do
      add :provisioned_at, :utc_datetime
    end
  end
end
