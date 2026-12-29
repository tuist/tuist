defmodule Tuist.OnceEvents.DependencyReceipt do
  @moduledoc "An inventory event's durable run-local sequence identity."
  use Ecto.Schema

  @primary_key false
  schema "once_dependency_receipts" do
    field :once_run_id, UUIDv7, primary_key: true
    field :seq, :integer, primary_key: true
    field :scope_record_id, UUIDv7
    field :chunk_index, :integer
  end
end
