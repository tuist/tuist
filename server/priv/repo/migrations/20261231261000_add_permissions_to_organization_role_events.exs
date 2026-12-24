defmodule Tuist.Repo.Migrations.AddPermissionsToOrganizationRoleEvents do
  @moduledoc """
  The permission keys an admin added to and removed from a role, for the
  `role_permissions_changed` audit entries. Null on membership entries.
  """
  use Ecto.Migration

  def change do
    alter table(:organization_role_events) do
      add :permissions_added, {:array, :string}
      add :permissions_removed, {:array, :string}
    end
  end
end
