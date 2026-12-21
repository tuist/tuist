defmodule LuftServer.AISubscriptions.Subscription do
  @moduledoc """
  One of a person's Claude or ChatGPT subscriptions; a person may have
  several of each. Credential fields are encrypted and redacted from
  inspection. Only `LuftServer.AISubscriptions` reads these rows.
  """
  use Ecto.Schema

  import Ecto.Changeset

  alias LuftServer.AISubscriptions.EncryptedBinary

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "ai_subscriptions" do
    field :user_sub, :string
    field :provider, Ecto.Enum, values: [:claude, :chatgpt]
    field :access_token, EncryptedBinary, redact: true
    field :refresh_token, EncryptedBinary, redact: true
    field :expires_at, :utc_datetime
    # The OAuth client the ChatGPT tokens were issued to; refreshes must use it.
    field :client_id, :string
    # The lease of the refresh in flight, so concurrent readers share it.
    field :refreshing_until, :utc_datetime
    field :pending_login, EncryptedBinary, redact: true
    field :pending_expires_at, :utc_datetime
    field :next_poll_at, :utc_datetime
    # Who the subscription signed in as (the ChatGPT account's email), when known.
    field :account, :string
    # What the person calls it, or nil for the provider's name.
    field :name, :string

    timestamps(type: :utc_datetime)
  end

  def changeset(subscription, attrs) do
    subscription
    |> cast(attrs, [
      :access_token,
      :refresh_token,
      :expires_at,
      :client_id,
      :refreshing_until,
      :pending_login,
      :pending_expires_at,
      :next_poll_at,
      :account,
      :name
    ])
    |> validate_required([:user_sub, :provider])
  end
end
