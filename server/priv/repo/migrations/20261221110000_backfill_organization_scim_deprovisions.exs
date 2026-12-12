defmodule Tuist.Repo.Migrations.BackfillOrganizationSCIMDeprovisions do
  @moduledoc """
  Marks accounts deprovisioned before `organization_scim_deprovisions` existed.

  SCIM never stored a deactivation, so this uses a proxy: an account the
  organization's SCIM created (`provisioned_by_organization_id`) that holds no
  role in that organization. It misses existing accounts SCIM attached, and it
  also marks SCIM-created accounts an admin removed by hand; those only need an
  explicit grant (invitation, member add or SCIM) to come back, which clears
  the marker.
  """
  # credo:disable-for-this-file ExcellentMigrations.CredoCheck.MigrationsSafety
  use Ecto.Migration

  def up do
    execute(backfill_statement())
  end

  # The backfilled rows can't be told apart from real deprovisionings, so
  # rolling back keeps them.
  def down, do: :ok

  def backfill_statement do
    """
    INSERT INTO organization_scim_deprovisions (organization_id, user_id)
    SELECT u.provisioned_by_organization_id, u.id
    FROM users u
    WHERE u.provisioned_by_organization_id IS NOT NULL
      AND NOT EXISTS (
        SELECT 1
        FROM users_roles ur
        JOIN roles r ON r.id = ur.role_id
        WHERE ur.user_id = u.id
          AND r.resource_type = 'Organization'
          AND r.resource_id = u.provisioned_by_organization_id
      )
    ON CONFLICT DO NOTHING
    """
  end
end
