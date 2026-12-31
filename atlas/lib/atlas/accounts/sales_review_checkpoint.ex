defmodule Atlas.Accounts.SalesReviewCheckpoint do
  @moduledoc "Validated progress for one unchanged timeline, never a reportable review."
  use Ecto.Schema

  @primary_key {:account_id, :binary_id, autogenerate: false}
  schema "sales_review_checkpoints" do
    field :revision, :binary
    field :completed, :integer
    field :review, :map
    field :saved_at, :utc_datetime_usec
  end
end
