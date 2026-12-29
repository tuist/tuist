defmodule Tuist.Sandboxes.SimulatorActivity do
  @moduledoc """
  One thing an agent or a person did to a cloud simulator, such as an
  install, a tap or a screenshot, with who did it (a user, or an account
  token that names nobody) and where from: the CLI, MCP, the HTTP API or the
  dashboard. `details` holds what the timeline shows about the action, never
  typed or pasted text, clipboard contents or a URL's path and query.
  `error_code` is the `Tuist.Sandboxes.Query` error code of an action that
  failed. Rows are deleted with their simulator.

  `action` is one of `created`, `viewed`, `installed`, `launched`,
  `opened_url`, `tap`, `fill`, `swipe`, `type`, `key`, `button`, `pinch`,
  `rotate`, `shake`, `app_switcher`, `paste`, `screenshot`,
  `recording_started`, `recording_stopped`, `location`, `push`, `settings`,
  `status_bar`, `clipboard`, `privacy` or `paused` (on demand).
  """
  use Ecto.Schema

  # Time-ordered, so entries recorded in the same microsecond keep their order.
  @primary_key {:id, UUIDv7, autogenerate: true}
  schema "simulator_activities" do
    field :action, :string
    field :source, Ecto.Enum, values: [:api, :cli, :mcp, :dashboard]
    field :details, :map, default: %{}
    field :error_code, :string

    belongs_to :simulator, Tuist.Sandboxes.Simulator, type: :binary_id
    belongs_to :user, Tuist.Accounts.User
    field :account_token_id, Ecto.UUID

    # The actor's name for display, filled by `Tuist.Sandboxes.Simulators.activity/2`.
    field :actor, :map, virtual: true

    # An agent acts several times a second, and the timeline orders by this.
    # credo:disable-for-next-line Credo.Checks.TimestampsType
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end
end
