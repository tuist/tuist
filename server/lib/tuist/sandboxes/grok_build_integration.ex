defmodule Tuist.Sandboxes.GrokBuildIntegration do
  @moduledoc """
  An account's Grok Build connection: the service account API key Tuist
  watches the `tuist-linux` and `tuist-macos` pools of a Grok Build team
  with (`Tuist.Sandboxes.GrokBuildIntegrations`).
  """
  use Ecto.Schema

  import Ecto.Changeset

  alias Tuist.Accounts.Account
  alias Tuist.Vault.Binary

  @primary_key {:id, :binary_id, autogenerate: true}
  @derive {Inspect, except: [:api_key, :key_fingerprint]}
  schema "grok_build_integrations" do
    belongs_to :account, Account
    field :api_key, Binary, redact: true
    field :key_fingerprint, :string, redact: true
    field :enabled, :boolean, default: true
    field :grok_team_id, :string
    field :xcode_version, :string
    field :max_sessions, :integer, default: 10
    field :last_error, :string
    field :last_polled_at, :utc_datetime
    timestamps(type: :utc_datetime)
  end

  def changeset(integration, attrs) do
    integration
    |> cast(attrs, [:api_key, :grok_team_id, :xcode_version, :max_sessions])
    |> update_change(:api_key, &String.trim/1)
    |> validate_required([:api_key, :grok_team_id])
    |> validate_length(:api_key, max: 4096)
    |> validate_format(:api_key, key_format())
    |> validate_number(:max_sessions, greater_than: 0, less_than_or_equal_to: 100)
    |> put_fingerprint()
    |> put_change(:enabled, true)
    |> put_change(:last_error, nil)
    |> unique_constraint(:account_id)
    |> unique_constraint(:key_fingerprint)
    |> unique_constraint(:grok_team_id)
  end

  # Grok Build documents no prefix for service account keys, so only refuse
  # what can't be one: blanks, whitespace and control characters.
  def key_format, do: ~r/^[\x21-\x7E]{8,}$/

  def fingerprint(key), do: Base.encode16(:crypto.hash(:sha256, key))

  defp put_fingerprint(changeset) do
    case get_change(changeset, :api_key) do
      key when is_binary(key) -> put_change(changeset, :key_fingerprint, fingerprint(key))
      _ -> changeset
    end
  end
end
