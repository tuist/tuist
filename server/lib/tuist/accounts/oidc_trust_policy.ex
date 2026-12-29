defmodule Tuist.Accounts.OIDCTrustPolicy do
  @moduledoc """
  Workload identity trust for an account.

  A `ci` policy grants CI access to every project owned by its account through
  the OIDC token exchange. A `wag` policy trusts a Workload Identity Provider,
  such as an AI agent platform, whose agents exchange Workload Authorization
  Grants at the OAuth token endpoint for read-only access to the account
  through the MCP server. A `wag` policy's audience is this instance's issuer,
  and its keys are discovered from the issuer when it has no JWKS URL.
  """
  use Ecto.Schema

  import Ecto.Changeset

  alias Tuist.Accounts.Account
  alias Tuist.Environment

  @reserved_claims ~w(iss aud exp nbf iat jti)
  @customer_set_wag_claims ~w(aud_tenant scope nickname)

  # Bitrise takes `repository_*` claims, `branch` and the like from settings any
  # Bitrise user can point anywhere. Only the slugs Bitrise assigns, alone or
  # in `sub` (`app:<app slug>:workflow:<workflow>`), tell its customers apart.
  @bitrise_issuer "https://token.builds.bitrise.io"
  @bitrise_tenant_claims ~w(workspace_slug app_slug sub)

  schema "account_oidc_trust_policies" do
    field :name, :string
    field :issuer, :string
    field :jwks_url, :string
    field :audience, :string, default: "tuist"
    field :claims, :map
    field :grant_profile, Ecto.Enum, values: [:ci, :wag], default: :ci
    belongs_to :account, Account

    timestamps(type: :utc_datetime)
  end

  def changeset(policy \\ %__MODULE__{}, attrs) do
    changeset = cast(policy, attrs, [:name, :issuer, :jwks_url, :audience, :claims, :grant_profile])

    changeset
    |> profile_requirements(get_field(changeset, :grant_profile))
    |> validate_bitrise_tenant()
    |> validate_length(:name, max: 100)
    |> validate_length(:issuer, max: 512)
    |> validate_length(:jwks_url, max: 2048)
    |> validate_length(:audience, max: 255)
    |> validate_change(:issuer, &validate_issuer/2)
    |> validate_change(:jwks_url, &validate_jwks_url/2)
    |> unique_constraint(:name, name: :account_oidc_trust_policies_account_id_name_index)
  end

  defp profile_requirements(changeset, :wag) do
    # A grant names this instance as its audience. Every policy pins at least
    # one claim the platform signs, such as `tenant`: some platforms (Claude
    # Tag, self-hosted Claude Managed Agents and camelRun) sign for all their
    # customers under one issuer, and `aud_tenant` is chosen by the customer,
    # so the issuer alone would trust every customer of the platform.
    changeset
    |> force_change(:audience, Environment.app_url(route_type: :app))
    |> validate_required([:name, :issuer, :claims])
    # Replay records store the issuer in a 255-character column.
    |> validate_length(:issuer, max: 255)
    |> validate_change(:claims, &validate_claims(&1, &2, 1))
    |> validate_change(:claims, &validate_platform_claims/2)
  end

  defp profile_requirements(changeset, _ci) do
    changeset
    |> validate_required([:name, :issuer, :jwks_url, :audience, :claims])
    |> validate_change(:claims, &validate_claims(&1, &2, 1))
  end

  defp validate_bitrise_tenant(changeset) do
    claims = get_field(changeset, :claims)

    if get_field(changeset, :issuer) == @bitrise_issuer and is_map(claims) and
         not Enum.any?(@bitrise_tenant_claims, &Map.has_key?(claims, &1)) do
      add_error(changeset, :claims, "must name your Bitrise workspace_slug, app_slug or sub")
    else
      changeset
    end
  end

  def reserved_issuer?(issuer) do
    issuer == "https://token.actions.githubusercontent.com" or
      String.starts_with?(issuer, "https://token.actions.githubusercontent.com/") or
      String.starts_with?(issuer, "https://oidc.circleci.com/org/")
  end

  def https_url?(value) when is_binary(value) do
    case URI.new(value) do
      {:ok, %URI{scheme: "https", host: host, userinfo: nil, fragment: nil}} when is_binary(host) and host != "" -> true
      _ -> false
    end
  end

  def https_url?(_), do: false

  def matches?(policy, claims) do
    claims["iss"] == policy.issuer and audience_matches?(claims["aud"], policy.audience) and
      claims_match?(policy, claims)
  end

  def claims_match?(policy, claims) do
    Enum.all?(policy.claims, fn {key, value} -> Map.has_key?(claims, key) and claims[key] === value end)
  end

  defp audience_matches?(audience, expected) when is_binary(audience), do: audience == expected

  defp audience_matches?(audiences, expected) when is_list(audiences),
    do: Enum.all?(audiences, &is_binary/1) and expected in audiences

  defp audience_matches?(_, _), do: false

  defp validate_issuer(field, value) do
    cond do
      not https_url?(value) or not is_nil(URI.parse(value).query) ->
        [{field, "must be an HTTPS issuer without query parameters"}]

      reserved_issuer?(value) ->
        [{field, "uses built-in repository authentication"}]

      true ->
        []
    end
  end

  defp validate_jwks_url(field, value) do
    if https_url?(value), do: [], else: [{field, "must be an HTTPS URL without credentials or a fragment"}]
  end

  defp validate_claims(field, claims, minimum) do
    valid? =
      is_map(claims) and map_size(claims) in minimum..10 and Enum.all?(claims, &valid_claim?/1)

    if valid?,
      do: [],
      else: [{field, "must contain #{minimum} to 10 exact string, 64-bit integer or boolean identity claims"}]
  end

  # The platform's customer sets these on its own credential (WAG section 4),
  # so pinning them tells no customer apart from another.
  defp validate_platform_claims(field, claims) when is_map(claims) do
    if Enum.any?(Map.keys(claims), &(&1 in @customer_set_wag_claims)),
      do: [{field, "cannot pin aud_tenant, scope or nickname, which the agent platform's customer chooses"}],
      else: []
  end

  defp validate_platform_claims(_field, _claims), do: []

  defp valid_claim?({key, value}) do
    is_binary(key) and byte_size(key) in 1..128 and key not in @reserved_claims and valid_claim_value?(value)
  end

  defp valid_claim_value?(value) when is_binary(value), do: byte_size(value) in 1..512

  defp valid_claim_value?(value) when is_integer(value),
    do: value in -9_223_372_036_854_775_808..9_223_372_036_854_775_807

  defp valid_claim_value?(value), do: is_boolean(value)
end
