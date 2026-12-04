defmodule Tuist.Sandboxes.Simulator do
  @moduledoc """
  A cloud simulator: one device on a Mac sandbox of its account, in the
  device set named by its own `id` (`Tuist.Sandboxes.Simulators`).
  `creating` until the device booted, then `ready`.
  """
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "simulators" do
    field :device_type, :string
    # The simulator's UDID once created.
    field :device_id, :string
    field :runtime, :string
    field :state, Ecto.Enum, values: [:creating, :ready], default: :creating
    # Moved by the device tools that name this simulator as their `session`;
    # an idle simulator is deleted (`Tuist.Sandboxes.Simulators.reap/0`).
    field :last_active_at, :utc_datetime

    belongs_to :account, Tuist.Accounts.Account
    belongs_to :sandbox, Tuist.Sandboxes.Sandbox, type: :binary_id

    timestamps(type: :utc_datetime)
  end
end
