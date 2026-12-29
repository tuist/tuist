defmodule Tuist.Repo.Migrations.AddScimAddressUnprovenToUsers do
  use Ecto.Migration

  # A constant default is stored in the catalog, so no rows are rewritten.
  def change do
    alter table(:users) do
      # excellent_migrations:safety-assured-for-next-line column_added_with_default
      add :scim_address_unproven, :boolean, null: false, default: false
    end
  end
end
