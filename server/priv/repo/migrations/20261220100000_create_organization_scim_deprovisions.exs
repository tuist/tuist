# excellent_migrations:safety-assured-for-this-file index_not_concurrently
defmodule Tuist.Repo.Migrations.CreateOrganizationSCIMDeprovisions do
  @moduledoc """
  Users an organization's SCIM provisioning deprovisioned. Automatic SSO
  enrollment skips them until an explicit grant (SCIM, an invitation or an
  admin) adds them back, so turning enrollment on later doesn't re-admit
  someone the identity provider removed.
  """
  use Ecto.Migration

  def change do
    create table(:organization_scim_deprovisions, primary_key: false) do
      add :organization_id, references(:organizations, on_delete: :delete_all),
        null: false,
        primary_key: true

      add :user_id, references(:users, on_delete: :delete_all), null: false, primary_key: true
      add :inserted_at, :timestamptz, null: false, default: fragment("now()")
    end

    create index(:organization_scim_deprovisions, [:user_id])
  end
end
