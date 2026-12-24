defmodule Tuist.Repo.Migrations.AddImagesAndLuftPermissions do
  use Ecto.Migration

  alias Tuist.Authorization.PermissionMigration

  def change do
    PermissionMigration.add_permission("account:images:write", [:admin])
    PermissionMigration.add_permission("account:luft:write", [:admin])
  end
end
