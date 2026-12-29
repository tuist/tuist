defmodule Tuist.OIDC.Workload do
  @moduledoc false

  alias Tuist.Accounts
  alias Tuist.Accounts.OIDCTrustPolicy
  alias Tuist.OAuth2.SSRFGuard
  alias Tuist.OIDC.JWKSCache
  alias Tuist.OIDC.JWKSClient

  @algorithms ~w(RS256 RS384 RS512 PS256 PS384 PS512 ES256 ES384 EdDSA)
  @maximum_response_bytes 65_536
  @authorization_grant_type "oauth-wag+jwt"
  # Grants are short-lived (Claude Managed Agents signs them for 45 seconds);
  # the cap also bounds how long a replay record has to be kept.
  @authorization_grant_maximum_lifetime_seconds 600

  @doc """
  Whether `token` is a Workload Authorization Grant
  (draft-carleton-workload-authz-grant), which its `typ` header marks. Other
  JWT bearer assertions, such as Tuist's own agent identity assertions, keep
  their own exchange.
  """
  def authorization_grant?(token) when is_binary(token) and byte_size(token) <= 16_384 do
    case peek(token) do
      {:ok, header, _hints} -> authorization_grant_type?(header)
      :error -> false
    end
  end

  def authorization_grant?(_token), do: false

  @doc """
  The account handle a grant names in `aud_tenant`, unverified and downcased,
  or nil. It only keys rate limits, so agents of one account can't exhaust
  another's budget when platforms share egress addresses.
  """
  def authorization_grant_tenant(token) when is_binary(token) and byte_size(token) <= 16_384 do
    case peek(token) do
      {:ok, _header, %{"aud_tenant" => tenant}} when is_binary(tenant) and byte_size(tenant) in 1..255 ->
        String.downcase(tenant)

      _ ->
        nil
    end
  end

  def authorization_grant_tenant(_token), do: nil

  @doc """
  The grant's unverified `iss`, `sub`, `aud_tenant` and `jti`, truncated, for
  logging a refused or accepted exchange. These are identifiers, not secrets;
  the grant itself is never logged.
  """
  def authorization_grant_hints(token) when is_binary(token) and byte_size(token) <= 16_384 do
    case peek(token) do
      {:ok, _header, claims} -> Map.new(~w(iss sub aud_tenant jti), &{&1, log_hint(claims[&1])})
      :error -> %{}
    end
  end

  def authorization_grant_hints(_token), do: %{}

  defp log_hint(value) when is_binary(value), do: value |> String.slice(0, 256) |> String.replace(~r/[^\x20-\x7e]/, "?")
  defp log_hint(_value), do: nil

  @doc """
  Verifies a Workload Authorization Grant addressed to `audience`, this
  instance's issuer, and returns the `wag` trust policy that admits its agent,
  with the policy's account, and the verified claims.

  Every grant must name its Tuist account in `aud_tenant`, which the customer
  sets on the platform's credential, and only that account's policies for the
  grant's `iss` are considered. Looking an issuer up across accounts would let
  any account register another customer's issuer, which is no secret, and
  either block that customer's agents or receive them (WAG sections 6.3 and 10).

  The unverified `iss` and `aud_tenant` only select candidate policies. The
  grant must verify under keys configured or discovered for those policies'
  issuer, never under keys the grant points to, and only then are its claims
  matched against the policies.
  """
  def authorization_grant(token, audience) when is_binary(token) and byte_size(token) <= 16_384 do
    with {:ok, header, hints} <- peek(token),
         true <- authorization_grant_type?(header),
         {:ok, policies} <- authorization_grant_candidates(hints),
         {:ok, claims, policies} <- verify_authorization_grant(token, header, policies),
         :ok <- authorization_grant_claims(claims, audience) do
      case Enum.find(policies, &authorization_grant_admits?(&1, claims)) do
        nil -> {:error, :no_matching_policy}
        policy -> {:ok, policy, claims}
      end
    else
      {:error, reason} -> {:error, reason}
      _ -> {:error, :invalid_grant}
    end
  rescue
    _ -> {:error, :invalid_grant}
  end

  def authorization_grant(_token, _audience), do: {:error, :invalid_grant}

  # RFC 7515 section 4.1.9: media types compare case-insensitively, and the
  # `application/` prefix may be left out.
  defp authorization_grant_type?(%{"typ" => type}) when is_binary(type),
    do: String.downcase(type) in [@authorization_grant_type, "application/" <> @authorization_grant_type]

  defp authorization_grant_type?(_header), do: false

  defp authorization_grant_candidates(%{"iss" => issuer, "aud_tenant" => tenant})
       when is_binary(issuer) and is_binary(tenant) and byte_size(tenant) in 1..255 do
    # A policy's account owns it, so the candidates belong to one account.
    case Accounts.workload_authorization_grant_candidates(issuer, tenant) do
      [] -> {:error, :untrusted_issuer}
      policies when length(policies) <= 20 -> {:ok, policies}
      _ -> {:error, :invalid_grant}
    end
  end

  defp authorization_grant_candidates(%{"iss" => issuer}) when is_binary(issuer), do: {:error, :missing_tenant}
  defp authorization_grant_candidates(_hints), do: {:error, :invalid_grant}

  defp verify_authorization_grant(token, header, policies) do
    groups = Enum.group_by(policies, &(&1.jwks_url || {:discover, &1.issuer}))

    verified =
      if map_size(groups) <= 2 do
        Enum.flat_map(groups, fn {source, policies} ->
          case verify_with_source(token, header, source) do
            {:ok, claims} -> [{claims, policies}]
            _ -> []
          end
        end)
      else
        []
      end

    case verified do
      [] -> {:error, :invalid_grant}
      [{claims, _policies} | _] -> {:ok, claims, verified |> Enum.flat_map(&elem(&1, 1)) |> Enum.sort_by(& &1.id)}
    end
  end

  defp verify_with_source(token, header, source) do
    with url when is_binary(url) <- authorization_grant_jwks_url(source),
         %{"keys" => keys} <- fetch_jwks(url) do
      case verify(token, header, keys) do
        {:ok, claims} -> {:ok, claims}
        error -> if known_key_id?(keys, header), do: error, else: verify_with_refetched_keys(token, header, url)
      end
    end
  end

  # Providers rotate keys, and a grant signed with a new one names a `kid` the
  # cached set lacks. The set is fetched again then, at most once a minute per
  # URL whether or not the fetch succeeds, so grants with made-up key IDs can't
  # make Tuist fetch on every request, even while the URL is failing or slow.
  defp verify_with_refetched_keys(token, header, url) do
    case JWKSCache.get_or_update("refetch:" <> url, fn -> request_jwks(url) || :unavailable end,
           ttl: to_timeout(minute: 1)
         ) do
      %{"keys" => keys} = jwks ->
        JWKSCache.put(url, jwks)
        verify(token, header, keys)

      _ ->
        {:error, :invalid_signature}
    end
  end

  defp known_key_id?(keys, %{"kid" => kid}) when is_binary(kid), do: Enum.any?(keys, &(&1["kid"] == kid))
  defp known_key_id?(_keys, _header), do: true

  defp authorization_grant_jwks_url({:discover, issuer}), do: discover_jwks_url(issuer)
  defp authorization_grant_jwks_url(url), do: url

  # The issuer's metadata names its keys (WAG section 6.1). It must name the
  # issuer itself, so one issuer's metadata cannot vouch for another's keys.
  defp discover_jwks_url(issuer) do
    JWKSCache.get_or_update("openid-configuration:" <> issuer, fn ->
      fetch_json(String.trim_trailing(issuer, "/") <> "/.well-known/openid-configuration", fn
        %{"issuer" => ^issuer, "jwks_uri" => jwks_url} when is_binary(jwks_url) ->
          if OIDCTrustPolicy.https_url?(jwks_url), do: jwks_url

        _ ->
          nil
      end)
    end)
  end

  defp authorization_grant_claims(claims, audience) do
    now = System.system_time(:second)

    with true <- claims["aud"] in [audience, [audience]],
         sub when is_binary(sub) and byte_size(sub) in 1..1024 <- claims["sub"],
         # Replay records store the `jti` in a 255-character column.
         jti when is_binary(jti) and byte_size(jti) in 1..255 <- claims["jti"],
         iat when is_integer(iat) and iat <= now + 60 <- claims["iat"],
         exp when is_integer(exp) and exp <= now + @authorization_grant_maximum_lifetime_seconds <- claims["exp"] do
      :ok
    else
      _ -> {:error, :invalid_grant}
    end
  end

  # The signed `aud_tenant` must still name the policy's account; handles
  # compare case-insensitively, as account lookups do. `aud_tenant` is set by
  # whoever owns the platform credential, so it never tells the platform's
  # customers apart: a policy must also pin a claim the platform sets, such as
  # `tenant`. A policy saved without one, before that was required, admits no
  # grant, since on a shared issuer it would admit every customer's agents.
  defp authorization_grant_admits?(%{claims: claims} = policy, %{"aud_tenant" => tenant} = grant)
       when is_binary(tenant) and is_map(claims) and map_size(claims) > 0 and not is_map_key(claims, "aud_tenant") and
              not is_map_key(claims, "scope") and not is_map_key(claims, "nickname") do
    String.downcase(tenant) == String.downcase(policy.account.name) and OIDCTrustPolicy.claims_match?(policy, grant)
  end

  defp authorization_grant_admits?(_policy, _claims), do: false

  # Verification only: this does not issue a Tuist credential or grant CI access.
  def verify_identity(token, %OIDCTrustPolicy{} = policy) when is_binary(token) and byte_size(token) <= 16_384 do
    with {:ok, header, _hints} <- peek(token),
         %{"keys" => keys} <- fetch_jwks(policy.jwks_url),
         {:ok, claims} <- verify(token, header, keys),
         true <- OIDCTrustPolicy.matches?(policy, claims) do
      {:ok, claims}
    else
      _ -> {:error, :invalid_signature}
    end
  rescue
    _ -> {:error, :invalid_signature}
  end

  def verify_identity(_, _), do: {:error, :invalid_signature}

  def claims(_token, _issuer, account_handle) when account_handle in [nil, ""], do: {:error, :oidc_account_required}

  def claims(token, issuer, account_handle) do
    with {:ok, header, hints} <- peek(token),
         policies when length(policies) in 1..20 <- Accounts.oidc_trust_candidates(issuer, account_handle, hints),
         groups when map_size(groups) <= 2 <- Enum.group_by(policies, & &1.jwks_url) do
      grants =
        Enum.flat_map(groups, fn {url, policies} ->
          with %{"keys" => keys} <- fetch_jwks(url),
               {:ok, verified} <- verify(token, header, keys) do
            policies
            |> Enum.filter(&OIDCTrustPolicy.matches?(&1, verified))
            |> Enum.map(&%{policy_id: &1.id, jwks_url: url, claims: verified})
          else
            _ -> []
          end
        end)

      if grants == [],
        do: {:error, :invalid_signature},
        else: {:ok, %{provider: :oidc, account_handle: account_handle, grants: grants}}
    else
      _ -> {:error, :invalid_signature}
    end
  rescue
    _ -> {:error, :invalid_signature}
  end

  defp peek(token) do
    with [header, payload, _signature] <- String.split(token, "."),
         {:ok, header} <- Base.url_decode64(header, padding: false),
         {:ok, %{"alg" => algorithm} = header} <- JSON.decode(header),
         true <- algorithm in @algorithms and not Map.has_key?(header, "crit"),
         {:ok, payload} <- Base.url_decode64(payload, padding: false),
         {:ok, payload} when is_map(payload) <- JSON.decode(payload) do
      {:ok, header, payload}
    else
      _ -> :error
    end
  end

  defp fetch_jwks(url), do: JWKSCache.get_or_update(url, fn -> request_jwks(url) end)

  defp request_jwks(url) do
    fetch_json(url, fn
      %{"keys" => keys} when is_list(keys) and length(keys) in 1..20 ->
        case Enum.filter(keys, &eligible_key?/1) do
          [] -> nil
          keys -> %{"keys" => Enum.map(keys, &normalize_key/1)}
        end

      _ ->
        nil
    end)
  end

  # Fetches a JSON object and returns what `parse` makes of it, or nil.
  defp fetch_json(url, parse) do
    # The stream task bounds total duration, not just idle time between chunks.
    [url]
    |> Task.async_stream(
      fn url ->
        case request_json(url) do
          {:ok, json} -> parse.(json)
          _ -> nil
        end
      end,
      timeout: 8_000,
      on_timeout: :kill_task
    )
    |> Enum.at(0)
    |> case do
      {:ok, value} -> value
      _ -> nil
    end
  end

  defp request_json(url) do
    with true <- OIDCTrustPolicy.https_url?(url),
         {:ok, pinned_url, hostname} <- SSRFGuard.pin(url),
         {:ok, %{status: 200, body: body}} when is_binary(body) <-
           JWKSClient.get(pinned_url,
             connect_options: Keyword.put(SSRFGuard.connect_options(hostname), :timeout, 5_000),
             receive_timeout: 5_000,
             redirect: false,
             retry: false,
             decode_body: false,
             headers: [{"accept", "application/json"}],
             into: &bounded_response/2
           ),
         true <- byte_size(body) <= @maximum_response_bytes,
         {:ok, json} when is_map(json) <- JSON.decode(body) do
      {:ok, json}
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  defp bounded_response({:data, chunk}, {request, response}) do
    body = response.body || ""

    if byte_size(body) + byte_size(chunk) <= @maximum_response_bytes do
      {:cont, {request, %{response | body: body <> chunk}}}
    else
      {:halt, {request, %{response | body: :response_too_large}}}
    end
  end

  defp eligible_key?(%{"kty" => "RSA", "n" => n, "e" => e} = key) do
    with true <- signing_key?(key),
         {:ok, modulus} <- Base.url_decode64(n, padding: false),
         true <- byte_size(modulus) in 256..512,
         true <- byte_size(modulus) > 256 or :binary.first(modulus) >= 128,
         {:ok, exponent} <- Base.url_decode64(e, padding: false),
         true <- byte_size(exponent) in 1..4 do
      exponent = :binary.decode_unsigned(exponent)
      exponent in 3..65_537 and rem(exponent, 2) == 1
    else
      _ -> false
    end
  rescue
    _ -> false
  end

  defp eligible_key?(%{"kty" => "EC", "crv" => curve, "x" => x, "y" => y} = key) do
    size = if curve == "P-256", do: 32, else: 48
    curve in ["P-256", "P-384"] and signing_key?(key) and coordinate?(x, size) and coordinate?(y, size)
  end

  defp eligible_key?(%{"kty" => "OKP", "crv" => "Ed25519", "x" => x} = key) do
    signing_key?(key) and coordinate?(x, 32)
  end

  defp eligible_key?(_), do: false

  defp coordinate?(value, size) when is_binary(value) do
    case Base.url_decode64(value, padding: false) do
      {:ok, coordinate} -> byte_size(coordinate) == size
      _ -> false
    end
  end

  defp coordinate?(_, _), do: false

  defp signing_key?(key) do
    key_id_valid?(key) and Map.get(key, "use", "sig") == "sig" and Map.get(key, "alg", "RS256") in @algorithms and
      (not Map.has_key?(key, "key_ops") or (is_list(key["key_ops"]) and "verify" in key["key_ops"]))
  end

  defp key_id_valid?(%{"kid" => kid}), do: is_binary(kid) and byte_size(kid) <= 256
  defp key_id_valid?(_), do: true

  defp normalize_key(key) do
    fields =
      case key["kty"] do
        "RSA" -> ~w(n e)
        "EC" -> ~w(crv x y)
        "OKP" -> ~w(crv x)
      end

    Map.take(key, ~w(kty kid alg) ++ fields)
  end

  defp verify(token, header, keys) do
    keys = Enum.filter(keys, &key_matches_header?(&1, header))

    keys =
      case header["kid"] do
        nil -> if length(keys) == 1, do: keys, else: []
        kid when is_binary(kid) -> Enum.filter(keys, &(&1["kid"] == kid))
        _ -> []
      end

    Enum.find_value(keys, {:error, :invalid_signature}, fn key -> verify_key(token, header["alg"], key) end)
  end

  defp key_matches_header?(key, %{"alg" => algorithm}) do
    (not Map.has_key?(key, "alg") or key["alg"] == algorithm) and
      case key do
        %{"kty" => "RSA"} -> algorithm in ~w(RS256 RS384 RS512 PS256 PS384 PS512)
        %{"kty" => "EC", "crv" => "P-256"} -> algorithm == "ES256"
        %{"kty" => "EC", "crv" => "P-384"} -> algorithm == "ES384"
        %{"kty" => "OKP"} -> algorithm == "EdDSA"
      end
  end

  defp verify_key(token, algorithm, key) do
    now = DateTime.to_unix(DateTime.utc_now())

    with {true, %JOSE.JWT{fields: claims}, _} <- JOSE.JWT.verify_strict(JOSE.JWK.from_map(key), [algorithm], token),
         exp when is_integer(exp) and exp > now <- claims["exp"],
         true <- not_before_valid?(claims, now) do
      {:ok, claims}
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  defp not_before_valid?(%{"nbf" => nbf}, now) when is_integer(nbf), do: nbf <= now + 60
  defp not_before_valid?(%{"nbf" => _}, _), do: false
  defp not_before_valid?(_, _), do: true
end
