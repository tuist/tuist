defmodule Tuist.Secrets.Vault do
  @moduledoc """
  A named group of an account's secrets (`Tuist.Secrets`). Everything its
  `connections` name can receive all of its `secrets`.

  Not to be confused with `Tuist.Vault`, which encrypts columns.
  """
  use Ecto.Schema

  import Ecto.Changeset

  alias Tuist.Accounts.Account
  alias Tuist.Secrets.Connection
  alias Tuist.Secrets.Secret

  @primary_key {:id, UUIDv7, autogenerate: true}
  schema "secret_vaults" do
    field :name, :string

    belongs_to :account, Account
    has_many :secrets, Secret
    has_many :connections, Connection

    timestamps(type: :utc_datetime)
  end

  def changeset(vault, attrs) do
    vault
    |> cast(attrs, [:account_id, :name])
    |> validate_required([:account_id, :name])
    # It is typed in commands and URLs.
    |> validate_format(:name, ~r/\A[A-Za-z0-9][A-Za-z0-9_-]*\z/,
      message: "must start with a letter or digit and contain only letters, digits, hyphens and underscores"
    )
    |> validate_length(:name, max: 64)
    |> unique_constraint(:name, name: :secret_vaults_account_id_name_index, message: "is already taken")
  end
end
