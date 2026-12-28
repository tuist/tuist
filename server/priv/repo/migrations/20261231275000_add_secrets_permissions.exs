defmodule Tuist.Repo.Migrations.AddSecretsPermissions do
  use Ecto.Migration

  alias Tuist.Authorization.PermissionMigration

  def change do
    PermissionMigration.add_permission("account:secrets:read", [:admin])
    PermissionMigration.add_permission("account:secrets:write", [:admin])
  end
end
