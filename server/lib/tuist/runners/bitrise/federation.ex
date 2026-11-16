defmodule Tuist.Runners.Bitrise.Federation do
  @moduledoc """
  Short-lived Bitrise workspace tokens from a Bitrise OIDC trust policy, so a
  connection stores no Bitrise credential.

  Tuist signs an identity token as the account's OpenID Connect issuer
  (`<app url>/oidc/accounts/<account id>`, the same issuer
  `TuistWeb.OIDCIssuerController` serves for Anthropic federation) and
  exchanges it at Bitrise's `POST /oidc/token` (RFC 8693 token exchange) under
  the customer's trust policy. The trust policy names that issuer and matches
  `sub`, `account:<id>:bitrise-runners`; its role and project access bound what
  the token can do, and its session duration how long it lives.

  `iss` and `sub` always come from the connection's account, never from the
  request, and the issuer is per account, so a policy that trusts one
  account's issuer never accepts another account's tokens.

  The access token is cached on this node only (never Redis) until five minutes
  before it expires; every replica exchanges on its own.

  Rotate the signing key the way `Tuist.Sandboxes.Anthropic.Federation`
  describes: publish the next purpose, deploy, then sign with it.
  """

  alias Tuist.Accounts.AgentAuthSigningKey
  alias Tuist.Environment
  alias Tuist.KeyValueStore
  alias Tuist.Time

  @token_url "https://app.bitrise.io/oidc/token"
  @audience "app.bitrise.io"
  @assertion_ttl_seconds 5 * 60
  @refresh_before_expiry_seconds 5 * 60
  @signing_key_purpose "tuist-bitrise-federation-signing-key-v1"
  @published_key_purposes [@signing_key_purpose]

  def issuer(account_id) when is_integer(account_id) do
    Environment.app_url(path: "/oidc/accounts/#{account_id}", route_type: :app)
  end

  def subject(account_id) when is_integer(account_id), do: "account:#{account_id}:bitrise-runners"

  @doc "The public keys Bitrise verifies identity tokens with, for the issuer's JWKS."
  def public_keys do
    Enum.map(@published_key_purposes, fn purpose ->
      jwk = AgentAuthSigningKey.derived_jwk(purpose)
      {_, public_map} = JOSE.JWK.to_public_map(jwk)
      Map.merge(public_map, %{"kid" => JOSE.JWK.thumbprint(jwk), "alg" => "ES256", "use" => "sig"})
    end)
  end

  @doc """
  A Bitrise access token for the account under `policy_id`, cached until close
  to its expiry. Returns `{:ok, token}` or `{:error, reason}`.
  """
  def token(account_id, policy_id) when is_integer(account_id) and is_binary(policy_id) do
    key = ["bitrise_federation", account_id, policy_id]

    case KeyValueStore.get(key) do
      %{token: token, expires_at: expires_at} ->
        if fresh?(expires_at), do: {:ok, token}, else: exchange_and_cache(account_id, policy_id, key)

      _miss ->
        exchange_and_cache(account_id, policy_id, key)
    end
  end

  defp exchange_and_cache(account_id, policy_id, key) do
    with {:ok, %{token: token, expires_at: expires_at} = entry} <- exchange(account_id, policy_id) do
      ttl_ms = DateTime.diff(expires_at, Time.utc_now(), :millisecond)
      if ttl_ms > 0, do: KeyValueStore.put(key, entry, ttl: ttl_ms)
      {:ok, token}
    end
  end

  defp fresh?(expires_at), do: DateTime.diff(expires_at, Time.utc_now(), :second) > @refresh_before_expiry_seconds

  @doc false
  def exchange(account_id, policy_id) do
    form = [
      grant_type: "urn:ietf:params:oauth:grant-type:token-exchange",
      subject_token_type: "id_token",
      policy_id: policy_id,
      subject_token: sign(account_id)
    ]

    case Req.post(@token_url, form: form, retry: false, receive_timeout: to_timeout(second: 15), finch: Tuist.Finch) do
      {:ok, %{status: 200, body: %{"access_token" => token, "expires_in" => expires_in}}}
      when is_binary(token) and token != "" and is_integer(expires_in) and expires_in > 0 ->
        {:ok, %{token: token, expires_at: DateTime.add(Time.utc_now(), expires_in, :second)}}

      {:ok, %{status: status}} when status in 400..499 ->
        {:error, :federation_rejected}

      {:ok, %{status: status}} ->
        {:error, {:unexpected_status, status, ""}}

      {:error, reason} ->
        {:error, {:transport, reason}}
    end
  end

  @doc false
  def sign(account_id) do
    now = DateTime.to_unix(Time.utc_now())

    claims = %{
      "iss" => issuer(account_id),
      "sub" => subject(account_id),
      "aud" => @audience,
      "jti" => UUIDv7.generate(),
      "iat" => now,
      "nbf" => now,
      "exp" => now + @assertion_ttl_seconds
    }

    jwk = AgentAuthSigningKey.derived_jwk(@signing_key_purpose)
    header = %{"alg" => "ES256", "kid" => JOSE.JWK.thumbprint(jwk), "typ" => "JWT"}
    {_, token} = jwk |> JOSE.JWT.sign(header, JOSE.JWT.from_map(claims)) |> JOSE.JWS.compact()
    token
  end
end
