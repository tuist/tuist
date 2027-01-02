defmodule Atlas.Repo.Migrations.AddImportedOrderKeyToDocuments do
  use Ecto.Migration

  def change do
    alter table(:documents) do
      add :imported_order_key, :string
    end

    create unique_index(:documents, [:account_id, :imported_order_key],
             where: "imported_order_key IS NOT NULL"
           )
  end
end
