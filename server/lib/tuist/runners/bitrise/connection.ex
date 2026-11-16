defmodule Tuist.Runners.Bitrise.Connection do
  @moduledoc """
  An account's link to one Bitrise workspace: the workspace slug and either
  the ID of a Bitrise OIDC trust policy, which Tuist exchanges its own signed
  identity token under for short-lived workspace tokens
  (`Tuist.Runners.Bitrise.Federation`), or an encrypted API token. Exactly one
  of the two is set.
  """
  use Ecto.Schema

  import Ecto.Changeset

  alias Tuist.Accounts.Account
  alias Tuist.Runners.Bitrise.Pool
  alias Tuist.Vault.Binary

  schema "runner_bitrise_connections" do
    field :workspace_slug, :string
    field :workspace_name, :string
    field :api_token, Binary, redact: true
    field :oidc_policy_id, :string
    field :enabled, :boolean, default: true
    field :last_polled_at, :utc_datetime
    field :last_error, :string
    field :last_error_at, :utc_datetime

    belongs_to :account, Account
    has_many :pools, Pool

    timestamps(type: :utc_datetime)
  end

  def changeset(connection, attrs) do
    connection
    |> cast(attrs, [:account_id, :workspace_slug, :workspace_name, :api_token, :oidc_policy_id, :enabled],
      empty_values: [nil, ""]
    )
    |> update_change(:workspace_slug, &String.trim/1)
    |> update_change(:api_token, &trim/1)
    |> update_change(:oidc_policy_id, &trim/1)
    |> validate_required([:account_id, :workspace_slug])
    |> validate_format(:workspace_slug, ~r/\A[a-zA-Z0-9_-]+\z/)
    |> validate_format(:oidc_policy_id, ~r/\A[a-zA-Z0-9-]{1,64}\z/)
    |> validate_one_credential()
    |> unique_constraint(:account_id)
  end

  defp trim(value) when is_binary(value), do: String.trim(value)
  defp trim(nil), do: nil

  defp validate_one_credential(changeset) do
    case {get_field(changeset, :api_token), get_field(changeset, :oidc_policy_id)} do
      {nil, nil} ->
        add_error(changeset, :api_token, "an API token or an OIDC trust policy is required")

      {token, policy} when is_binary(token) and is_binary(policy) ->
        add_error(changeset, :oidc_policy_id, "set either an API token or an OIDC trust policy")

      _ ->
        changeset
    end
  end
end
