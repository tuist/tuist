defmodule Atlas.Repo.Migrations.CreateSalesReviews do
  use Ecto.Migration

  def change do
    create table(:sales_reviews, primary_key: false) do
      add :id, :bigserial, primary_key: true

      add :account_id, references(:accounts, type: :binary_id, on_delete: :delete_all),
        null: false

      add :revision, :binary, null: false
      add :result, :map, null: false
      add :attention, {:array, :string}, null: false, default: []
      add :recorded_at, :utc_datetime_usec, null: false
    end

    create index(:sales_reviews, [:account_id, :id])
  end
end
