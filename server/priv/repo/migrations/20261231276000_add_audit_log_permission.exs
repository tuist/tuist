defmodule Tuist.Repo.Migrations.AddAuditLogPermission do
  use Ecto.Migration

  alias Tuist.Authorization.PermissionMigration

  def change, do: PermissionMigration.add_permission("account:audit_log:read", [:admin])
end
