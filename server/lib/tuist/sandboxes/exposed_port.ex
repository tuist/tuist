defmodule Tuist.Sandboxes.ExposedPort do
  @moduledoc false
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "sandbox_ports" do
    field :port, :integer
    field :visibility, :string, default: "members"
    field :token_generation, :integer, default: 0
    # A request resumes the persistent sandbox when it sleeps.
    field :wake, :boolean, default: false
    # While public, the gateway serves other origins without Tuist credentials.
    field :cross_origin, :boolean, default: false
    belongs_to :sandbox, Tuist.Sandboxes.Sandbox, type: :binary_id
    timestamps(type: :utc_datetime)
  end
end
