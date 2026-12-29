defmodule Tuist.Sandboxes.Simulator do
  @moduledoc """
  A cloud simulator: one device on a sandbox of its account
  (`Tuist.Sandboxes.Simulators`), named by its own `id` as its `session`:
  an iOS simulator in that device set on a Mac, or an Android emulator with
  that AVD on a Linux sandbox. `creating` until the device booted, then
  `ready`; with no sandbox until one is placed. A create that failed after
  its caller stopped waiting is `failed`, without a sandbox, and keeps
  the reason (`error_code`, `error_message`) for whoever polls it. An idle
  iOS simulator goes `pausing` while its device is saved, then `paused`,
  without a sandbox, and `resuming` while a Mac restores it.
  """
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "simulators" do
    field :platform, Ecto.Enum, values: [:ios, :android], default: :ios
    field :device_type, :string
    # The simulator's UDID once created.
    field :device_id, :string
    field :runtime, :string

    field :state, Ecto.Enum,
      values: [:creating, :ready, :pausing, :paused, :resuming, :failed],
      default: :creating

    # While `paused`: when it was saved and taken off its Mac, which the
    # retention counts from, and the size of its saved copy.
    field :paused_at, :utc_datetime
    field :saved_bytes, :integer
    # While `resuming`: the restore that owns the row. It alone may finish it,
    # and moves `updated_at` as its heartbeat
    # (`Tuist.Sandboxes.Simulators.recover_restores/0`).
    field :restore_id, Ecto.UUID
    # `Tuist.Sandboxes.Query.error/1`'s code and message, once `failed`.
    field :error_code, :string
    field :error_message, :string
    # Moved by the device tools that name this simulator as their `session`;
    # an idle simulator is paused, or deleted on Android
    # (`Tuist.Sandboxes.Simulators.reap/0`).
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

  # The simulator's lifecycle as a finite state machine: every state change
  # goes through `Tuist.Sandboxes.Simulators`' `transition/4`, which refuses
  # a move this table does not list. A row is inserted `creating`, and
  # deleting it (`remove/1`) ends the lifecycle from any state.
  @transitions %{
    creating: [:ready, :failed],
    ready: [:pausing],
    pausing: [:paused, :ready],
    paused: [:resuming],
    resuming: [:ready, :paused],
    failed: []
  }

  @doc "The state machine: each state and the states it may move to."
  def transitions, do: @transitions

  @doc "Whether a simulator may move from `from` to `to`."
  def transition?(from, to), do: to in Map.get(@transitions, from, [])
end
