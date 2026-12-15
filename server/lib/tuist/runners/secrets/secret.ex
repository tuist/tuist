defmodule Tuist.Runners.Secrets.Secret do
  @moduledoc "A build secret of an account (`Tuist.Runners.Secrets`). `value` is encrypted at rest."
  use Ecto.Schema

  import Ecto.Changeset

  alias Tuist.Accounts.Account
  alias Tuist.Vault.Binary

  # The limits of a runner job's variables (`Tuist.Runners.APIJobs`).
  @max_value_bytes 32 * 1024

  @primary_key {:id, UUIDv7, autogenerate: true}
  schema "runner_secrets" do
    field :name, :string
    field :value, Binary, redact: true

    belongs_to :account, Account

    timestamps(type: :utc_datetime)
  end

  def changeset(secret, attrs) do
    secret
    |> cast(attrs, [:account_id, :name, :value])
    |> validate_required([:account_id, :name, :value])
    |> validate_format(:name, ~r/\A[A-Za-z_][A-Za-z0-9_]*\z/,
      message: "must start with a letter or underscore and contain only letters, digits and underscores"
    )
    |> validate_length(:name, max: 255)
    |> validate_change(:name, fn :name, name ->
      if String.starts_with?(String.upcase(name), "TUIST_"),
        do: [name: "can't start with TUIST_, which Tuist sets itself"],
        else: []
    end)
    |> validate_change(:value, fn :value, value ->
      if byte_size(value) > @max_value_bytes, do: [value: "must be at most 32 KB"], else: []
    end)
    |> unique_constraint([:account_id, :name])
  end
end
