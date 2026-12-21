defmodule Tuist.Runners.CacheGrant do
  @moduledoc """
  Mints the per-account cache-signing grant delivered to runner jobs.

  A grant is a compact EdDSA-signed token whose `scope` claim
  (`account-<id>`) the runner's Tuist EE CLI substitutes for the machine
  MAC when signing and validating cached artifacts — but only after
  verifying the grant OFFLINE against the public half baked into the
  binary. That makes a warm cache volume's binaries validate as local hits
  across VMs of the same account, while a raw environment-variable
  substitution (which any third-party fleet could set to an arbitrary
  consistent value) stays impossible: the cross-machine bar remains
  "extract the binary's obfuscated keys", not "set an env var".

  The signing key is distinct from the artifact-signing key and lives only
  server-side; verification is fully offline, so an unreachable server also
  degrades to the MAC default. When no signing key is configured `mint/1`
  returns nil: dispatch omits the grant, the CLI falls back to the MAC
  default, and the (unsigned) manifest + helper cache warmth still applies.
  """

  alias Tuist.Environment

  require Logger

  @issuer "tuist-runners"

  @doc """
  Mints a cache-signing grant for `account_id`, or nil when grant minting
  is disabled (no private key configured) or signing fails. Grants rotate
  per job while the scope they carry (`account-<id>`) is stable across
  jobs, so volume warmth persists.
  """
  def mint(account_id, opts \\ [])

  def mint(account_id, opts) when is_integer(account_id) do
    case private_jwk() do
      {:ok, jwk} ->
        now = System.system_time(:second)

        claims = %{
          "scope" => "account-#{account_id}",
          "aud" => Environment.cache_grant_audience(),
          "iss" => @issuer,
          "iat" => now,
          "exp" => now + Environment.cache_grant_ttl_seconds(),
          "site" => Keyword.get(opts, :site),
          "platform" => platform(Keyword.get(opts, :platform))
        }

        payload = JSON.encode!(claims)
        header = Map.merge(header(jwk), mldsa65_header(payload))

        {_, token} =
          jwk
          |> JOSE.JWS.sign(payload, header)
          |> JOSE.JWS.compact()

        token

      :error ->
        nil
    end
  rescue
    e ->
      Logger.warning("runners: cache grant mint failed: #{Exception.message(e)}")
      nil
  end

  def mint(_, _), do: nil

  # `kid` lets a CLI that pins several keys pick the one that signed. It is
  # the key's RFC 7638 thumbprint, which the CLI computes from its pinned key
  # the same way. Released CLIs ignore it.
  defp header(jwk), do: %{"alg" => "EdDSA", "kid" => JOSE.JWK.thumbprint(jwk), "typ" => "JWT"}

  @mldsa65_context "tuist-cache-grant"

  @doc """
  The FIPS 204 context string of the grant's ML-DSA-65 signature.
  """
  def mldsa65_context, do: @mldsa65_context

  # The post-quantum half of a hybrid grant, off until
  # TUIST_CACHE_GRANT_MLDSA65_SEED is set (server overrides Secret, so turning
  # it on or off takes a restart, not a deploy). `mldsa65_sig` is an ML-DSA-65
  # signature, with the context above, over the base64url payload segment
  # exactly as the token carries it; `mldsa65_kid` names its key (see
  # mldsa65_key_id/1). Both sit in the Ed25519-signed protected header, which
  # released CLIs read only for `alg`, so they keep accepting the grant. A
  # CLI that pins the ML-DSA key verifies both signatures. A broken seed or
  # an unloaded NIF drops only this half, never the grant.
  defp mldsa65_header(payload) do
    with seed when is_binary(seed) <- Environment.cache_grant_mldsa65_seed(),
         {:ok, seed} <- Base.decode64(seed),
         {:ok, public_key} <- MLDSA.public_key(seed),
         {:ok, signature} <-
           MLDSA.sign(Base.url_encode64(payload, padding: false), seed, @mldsa65_context) do
      %{"mldsa65_kid" => mldsa65_key_id(public_key), "mldsa65_sig" => Base.url_encode64(signature, padding: false)}
    else
      nil ->
        %{}

      error ->
        Logger.warning("runners: cache grant minted without its ML-DSA-65 signature: #{inspect(error)}")
        %{}
    end
  end

  @doc """
  The RFC 7638 thumbprint of an ML-DSA-65 public key as an `AKP` JWK
  (draft-ietf-cose-dilithium: required members `alg`, `kty` and `pub`).
  """
  def mldsa65_key_id(public_key) do
    ~s({"alg":"ML-DSA-65","kty":"AKP","pub":"#{Base.url_encode64(public_key, padding: false)}"})
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.url_encode64(padding: false)
  end

  # A grant without `kid` predates the header; one with it must name this key.
  defp key_id_matches?(jwk, token) do
    case token |> JOSE.JWS.peek_protected() |> JSON.decode() do
      {:ok, %{"kid" => kid}} -> kid == JOSE.JWK.thumbprint(jwk)
      {:ok, %{}} -> true
      _ -> false
    end
  end

  defp platform(value) when value in [:linux, :macos], do: Atom.to_string(value)
  defp platform(_), do: nil

  @doc """
  Verifies the dispatch-signed platform and site, including account, issuer,
  audience and lifetime: `{:ok, :linux | :macos, site}`. A Linux grant's site is
  its node's attested shard storage site, a macOS grant's the rack site its Mac
  claimed at.
  """
  def runner_site(token, account_id) when is_binary(token) and byte_size(token) <= 8192 do
    with {:ok, jwk} <- private_jwk(),
         {true, %JOSE.JWT{fields: claims}, _} <- JOSE.JWT.verify_strict(JOSE.JWK.to_public(jwk), ["EdDSA"], token),
         true <- key_id_matches?(jwk, token),
         %{
           "scope" => scope,
           "iss" => @issuer,
           "aud" => audience,
           "platform" => platform,
           "site" => site,
           "iat" => issued,
           "exp" => expires
         } <- claims,
         true <- scope == "account-#{account_id}" and audience == Environment.cache_grant_audience(),
         true <- platform in ["linux", "macos"],
         true <- is_binary(site) and site != "",
         true <- is_integer(issued) and is_integer(expires),
         now = System.system_time(:second),
         true <- issued <= now and expires > now and expires > issued do
      {:ok, String.to_existing_atom(platform), site}
    else
      _ -> {:error, :invalid_runner_grant}
    end
  rescue
    _ -> {:error, :invalid_runner_grant}
  end

  def runner_site(_, _), do: {:error, :invalid_runner_grant}

  defp private_jwk do
    case Environment.cache_grant_private_key() do
      pem when is_binary(pem) and byte_size(pem) > 0 ->
        try do
          {:ok, JOSE.JWK.from_pem(pem)}
        rescue
          _ -> :error
        end

      _ ->
        :error
    end
  end
end
