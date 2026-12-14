defmodule Tuist.BazelMigrations.ModelKey do
  @moduledoc """
  The model API key a user's Zero to Bazel runs use: one minted for them by
  Sign in with OpenRouter, or an OpenAI API key they pasted. One per user;
  the key is Vault-encrypted and billed to the user's own provider account.
  """
  use Ecto.Schema

  alias Tuist.Vault.Binary

  @primary_key {:id, UUIDv7, autogenerate: true}
  schema "bazel_model_keys" do
    field :provider, :string
    field :key, Binary, redact: true

    belongs_to :user, Tuist.Accounts.User

    timestamps(type: :utc_datetime)
  end
end
