defmodule Tuist.OnceEvents.DependencyScan do
  @moduledoc "Refreshable OSV evidence for an explicitly reported coordinate within a run."
  use Ecto.Schema

  @primary_key {:id, Ecto.UUID, autogenerate: false}
  schema "once_dependency_scans" do
    field :once_run_id, UUIDv7
    field :coordinate, :map
    field :status, :string, default: "pending"
    field :advisories, {:array, :map}, default: []
    field :database, :string
    field :scanned_at, :utc_datetime
    field :next_scan_at, :utc_datetime
  end
end
