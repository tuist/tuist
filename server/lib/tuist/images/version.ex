defmodule Tuist.Images.Version do
  @moduledoc """
  A source an account image ran, recorded when it converted. Runner jobs
  record the source they ran and sandboxes the template they booted, so an
  image's versions attribute its usage across updates.
  """
  use Ecto.Schema

  @primary_key {:id, UUIDv7, autogenerate: true}

  schema "account_image_versions" do
    field :source, :string
    field :sandbox_template, :string
    field :build_id, Ecto.UUID
    belongs_to :image, Tuist.Images.Image, type: UUIDv7
    belongs_to :account, Tuist.Accounts.Account

    field :inserted_at, :utc_datetime
  end
end
