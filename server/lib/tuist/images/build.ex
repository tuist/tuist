defmodule Tuist.Images.Build do
  @moduledoc """
  One build of an account image, its first or an update's
  (`Tuist.Images.Builds`): the source or Dockerfile it ran, where it got to,
  why it failed and the tail of its Dockerfile build's output.

  `state` is queued, building (the Dockerfile), converting (to a sandbox
  template), converted or failed.
  """
  use Ecto.Schema

  @primary_key {:id, UUIDv7, autogenerate: true}

  schema "account_image_builds" do
    field :build_id, Ecto.UUID
    field :kind, :string
    field :source, :string
    field :dockerfile, :string
    field :state, :string
    field :build_error, :string
    field :build_message, :string
    field :log, :string
    field :requested_at, :utc_datetime
    field :finished_at, :utc_datetime
    belongs_to :image, Tuist.Images.Image, type: UUIDv7
    belongs_to :account, Tuist.Accounts.Account

    timestamps(type: :utc_datetime)
  end
end
