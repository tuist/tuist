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

        {_, token} =
          jwk
          |> JOSE.JWT.sign(header(jwk), claims)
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

  @doc """
  Logs why a GitHub job gets no grant. The run and reason are in the message
  because Loki's structured metadata has no field for the run.
  """
  def log_refusal(job, reason) do
    Logger.warning(
      "runners: cache-signing grant refused for run #{Map.get(job, :workflow_run_id)} of #{Map.get(job, :repository)}: #{reason}",
      account_id: job.account_id,
      workflow_job_id: job.workflow_job_id,
      reason: reason
    )
  end

  # `kid` lets a CLI that pins several keys pick the one that signed. It is
  # the key's RFC 7638 thumbprint, which the CLI computes from its pinned key
  # the same way. Released CLIs ignore it.
  defp header(jwk), do: %{"alg" => "EdDSA", "kid" => JOSE.JWK.thumbprint(jwk)}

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
