defmodule Tuist.BazelMigrations.ChatGPTConnection do
  @moduledoc """
  A user's Sign in with ChatGPT connection: their OpenAI subject under our
  client, and the tokens that let Zero to Bazel's agent use their ChatGPT plan
  for their own runs. One per user; tokens are Vault-encrypted.
  """
  use Ecto.Schema

  alias Tuist.Vault.Binary

  @primary_key {:id, UUIDv7, autogenerate: true}
  schema "chatgpt_connections" do
    field :client_id, :string
    field :subject, :string
    field :email, :string
    field :access_token, Binary, redact: true
    field :refresh_token, Binary, redact: true
    field :expires_at, :utc_datetime
    field :scope, :string

    belongs_to :user, Tuist.Accounts.User

    timestamps(type: :utc_datetime)
  end
end
