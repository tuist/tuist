defmodule Tuist.Repo.Migrations.AddDevinOrgIdToDevinIntegrations do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def change do
    alter table(:devin_integrations) do
      add :devin_org_id, :string
    end

    # A Devin session's identity token names its organization, which signs it
    # in to the one account whose integration serves that organization.
    create unique_index(:devin_integrations, [:devin_org_id],
             concurrently: true,
             where: "devin_org_id IS NOT NULL"
           )
  end
end
