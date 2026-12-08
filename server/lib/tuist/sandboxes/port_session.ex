defmodule Tuist.Sandboxes.PortSession do
  @moduledoc false
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "sandbox_port_sessions" do
    field :token_hash, :binary
    field :challenge, :string
    field :expires_at, :utc_datetime
    belongs_to :sandbox_port, Tuist.Sandboxes.ExposedPort, type: :binary_id
    belongs_to :user_token, Tuist.Accounts.UserToken
  end
end
