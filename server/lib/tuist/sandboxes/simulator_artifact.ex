defmodule Tuist.Sandboxes.SimulatorArtifact do
  @moduledoc """
  A screenshot or screen recording of a cloud simulator, kept in the
  account's storage (`Tuist.Sandboxes.SimulatorArtifacts`). The simulator's
  row is deleted with it, so this names the simulator by id only and keeps
  its `platform` and `device_type` for the dashboard page that lists the
  artifacts afterwards.
  """
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: false}
  schema "simulator_artifacts" do
    field :simulator_id, Ecto.UUID
    field :platform, Ecto.Enum, values: [:ios, :android]
    field :device_type, :string
    field :kind, Ecto.Enum, values: [:screenshot, :recording]
    field :content_type, :string
    field :size_bytes, :integer
    # A screenshot's pixels; nil for a recording.
    field :width, :integer
    field :height, :integer

    belongs_to :account, Tuist.Accounts.Account

    timestamps(type: :utc_datetime, updated_at: false)
  end
end
