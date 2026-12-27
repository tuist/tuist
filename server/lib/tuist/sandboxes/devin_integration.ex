defmodule Tuist.Sandboxes.DevinIntegration do
  @moduledoc """
  An account's Devin connection: the service-user token Tuist polls Devin's
  Outposts queue with, and the `tuist-linux` and `tuist-macos` outposts it
  serves (`Tuist.Sandboxes.DevinIntegrations`).
  """
  use Ecto.Schema

  import Ecto.Changeset

  alias Tuist.Accounts.Account
  alias Tuist.Vault.Binary

  @primary_key {:id, :binary_id, autogenerate: true}
  @derive {Inspect, except: [:api_token, :token_fingerprint]}
  schema "devin_integrations" do
    belongs_to :account, Account
    field :api_token, Binary, redact: true
    field :token_fingerprint, :string, redact: true
    field :enabled, :boolean, default: true
    field :linux_outpost_id, :string
    field :macos_outpost_id, :string
    field :devin_org_id, :string
    # When the current connection started; grants issued before it don't stand.
    field :connected_at, :utc_datetime
    field :xcode_version, :string
    field :max_sessions, :integer, default: 10
    field :last_error, :string
    field :last_polled_at, :utc_datetime
    # The policy its new Linux sandboxes get; nil is the account's default.
    field :egress_policy_id, Ecto.UUID
    timestamps(type: :utc_datetime)
  end

  def changeset(integration, attrs) do
    integration
    |> cast(attrs, [:api_token, :linux_outpost_id, :macos_outpost_id, :xcode_version, :max_sessions])
    |> cast(attrs, [:devin_org_id])
    |> update_change(:api_token, &String.trim/1)
    |> validate_required([:api_token, :linux_outpost_id, :macos_outpost_id])
    |> validate_length(:api_token, max: 4096)
    |> validate_format(:api_token, ~r/^cog_[A-Za-z0-9_-]+$/)
    |> unique_constraint(:devin_org_id)
    |> validate_number(:max_sessions, greater_than: 0, less_than_or_equal_to: 100)
    |> put_fingerprint()
    |> put_change(:enabled, true)
    |> put_change(:last_error, nil)
    |> unique_constraint(:account_id)
    |> unique_constraint(:token_fingerprint)
    |> unique_constraint(:linux_outpost_id)
    |> unique_constraint(:macos_outpost_id)
  end

  def token_format, do: ~r/^cog_[A-Za-z0-9_-]+$/

  defp put_fingerprint(changeset) do
    case get_change(changeset, :api_token) do
      token when is_binary(token) ->
        put_change(changeset, :token_fingerprint, Base.encode16(:crypto.hash(:sha256, token)))

      _ ->
        changeset
    end
  end
end
