defmodule Atlas.Repo.Migrations.CreateSalesReviewCheckpoints do
  use Ecto.Migration

  def change do
    create table(:sales_review_checkpoints, primary_key: false) do
      add :account_id, references(:accounts, type: :binary_id, on_delete: :delete_all),
        primary_key: true

      add :revision, :binary, null: false
      add :completed, :integer, null: false
      add :review, :map, null: false
      add :saved_at, :utc_datetime_usec, null: false
    end
  end
end
