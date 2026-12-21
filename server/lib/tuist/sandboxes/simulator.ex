defmodule Tuist.Sandboxes.Simulator do
  @moduledoc """
  A cloud simulator: one device on a sandbox of its account
  (`Tuist.Sandboxes.Simulators`), named by its own `id` as its `session`:
  an iOS simulator in that device set on a Mac, or an Android emulator with
  that AVD on a Linux sandbox. `creating` until the device booted, then
  `ready`; with no sandbox until one is placed. A create that failed after
  its caller stopped waiting is `failed`, without a sandbox, and keeps
  the reason (`error_code`, `error_message`) for whoever polls it.
  """
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "simulators" do
    field :platform, Ecto.Enum, values: [:ios, :android], default: :ios
    field :device_type, :string
    # The simulator's UDID once created.
    field :device_id, :string
    field :runtime, :string
    field :state, Ecto.Enum, values: [:creating, :ready, :failed], default: :creating
    # `Tuist.Sandboxes.Query.error/1`'s code and message, once `failed`.
    field :error_code, :string
    field :error_message, :string
    # Moved by the device tools that name this simulator as their `session`;
    # an idle simulator is deleted (`Tuist.Sandboxes.Simulators.reap/0`).
    field :last_active_at, :utc_datetime
    # The Mac port its live view (simstream) serves on, once one was opened
    # (`Tuist.Sandboxes.Simulators.view/2`).
    field :view_port, :integer
    # The Mac port its resident helper takes agent actions on
    # (`Tuist.Sandboxes.SimulatorHelper`), nil when its Mac has no helper and
    # actions run as scripts.
    field :helper_port, :integer

    # Who created it, as `Tuist.Sandboxes.Sandbox` records it: a user, or an
    # account token that names nobody. Neither decides access.
    belongs_to :created_by_user, Tuist.Accounts.User
    field :created_by_account_token_id, Ecto.UUID

    belongs_to :account, Tuist.Accounts.Account
    belongs_to :sandbox, Tuist.Sandboxes.Sandbox, type: :binary_id

    timestamps(type: :utc_datetime)
  end
end
