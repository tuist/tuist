defmodule Tuist.OnceEvents.DependencyScope do
  @moduledoc "Persisted declaration and validation state for a selected build scope."
  use Ecto.Schema

  @primary_key {:id, UUIDv7, autogenerate: true}
  schema "once_dependency_scopes" do
    field :once_run_id, UUIDv7
    field :scope_id, :string
    field :completion, :map
    field :invalid, :boolean, default: false
  end
end
