defmodule Tuist.OnceEvents.Dependency do
  @moduledoc "One native dependency identity reported in a Struo build scope."
  use Ecto.Schema

  @primary_key {:id, Ecto.UUID, autogenerate: false}
  schema "once_dependencies" do
    belongs_to :scope, Tuist.OnceEvents.DependencyScope, foreign_key: :scope_record_id, type: UUIDv7
    field :namespace, :string
    field :name, :string
    field :version, :string
    field :latest_version, :string
    field :update_kind, :string
    field :freshness_retry_at, :utc_datetime
    field :source_id, :binary
    field :revision, :string
    field :osv, :map
    field :declared_license, :map
    belongs_to :scan, Tuist.OnceEvents.DependencyScan, type: Ecto.UUID
  end
end
