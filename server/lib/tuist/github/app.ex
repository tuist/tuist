defmodule Tuist.GitHub.App do
  @moduledoc """
  Manages GitHub App authentication: signs the app-level JWT and exchanges
  it for short-lived installation tokens.

  Accepts an optional `installation` so per-installation App credentials
  (registered on a GHES instance via the manifest flow) take precedence
  over the globally-configured env vars. The env-var-configured App is
  Tuist's github.com App: it is used only for requests to github.com's API,
  never for another host, which must pass its own credentials.
  """

  alias Tuist.GitHub.Retry
  alias Tuist.KeyValueStore
  alias Tuist.OAuth2.SSRFGuard
  alias Tuist.VCS

  @doc """
  Returns a short-lived (default 10 min) signed App JWT for calling
  `/app/*` REST endpoints (installation token issuance, App-wide
  webhook delivery introspection, etc.). Use this — not an
  installation token — for endpoints that operate on the App
  itself rather than on a specific installation.
  """
  def get_jwt(opts \\ []) do
    case Keyword.get_lazy(opts, :credentials, fn -> global_credentials(Keyword.get(opts, :api_url)) end) do
      nil -> {:error, "GitHub App is not configured"}
      creds -> {:ok, generate_app_jwt(creds, opts)}
    end
  end

  @doc """
  Mints a fresh installation token limited to `repositories` (names
  without the owner) and `permissions`, for handing to code Tuist does
  not control. Unlike `get_installation_token/2` it is never cached or
  shared.
  """
  def create_scoped_installation_token(
        %{installation_id: installation_id} = installation,
        repositories,
        permissions,
        opts \\ []
      )
      when is_binary(installation_id) and is_list(repositories) and is_map(permissions) do
    api_url = Keyword.get(opts, :api_url, VCS.installation_api_url(installation))

    case Keyword.get(opts, :credentials, VCS.github_app_credentials(installation)) do
      nil ->
        {:error, "GitHub App is not configured"}

      creds ->
        refresh_installation_token(
          installation_id,
          api_url,
          creds,
          Keyword.merge(opts,
            expires_in: to_timeout(minute: 10),
            body: %{repositories: repositories, permissions: permissions}
          )
        )
    end
  end

  @doc """
  Returns a cached installation token. `:request_options` override the retry and
  timeout options of the request that mints it.
  """
  def get_installation_token(installation, opts \\ [])

  def get_installation_token(%{installation_id: installation_id} = installation, opts) when is_binary(installation_id) do
    api_url = Keyword.get(opts, :api_url, VCS.installation_api_url(installation))
    creds = Keyword.get(opts, :credentials, VCS.github_app_credentials(installation))
    fetch_installation_token(installation_id, api_url, creds, opts, Map.get(installation, :id))
  end

  def get_installation_token(installation_id, opts) when is_binary(installation_id) do
    api_url = Keyword.get(opts, :api_url, VCS.api_url(:github, nil))
    creds = Keyword.get_lazy(opts, :credentials, fn -> global_credentials(api_url) end)
    fetch_installation_token(installation_id, api_url, creds, opts, nil)
  end

  # Tuist's own App exists only on github.com, so its key must never sign a
  # request bound for another host.
  defp global_credentials(api_url) do
    if api_url in [nil, VCS.api_url(:github, nil)], do: VCS.github_app_credentials()
  end

  defp fetch_installation_token(_installation_id, _api_url, nil, _opts, _row_id) do
    {:error, "GitHub App is not configured"}
  end

  defp fetch_installation_token(installation_id, api_url, creds, opts, row_id) do
    ttl = to_timeout(minute: 10)
    identity = if row_id, do: "installation:#{row_id}", else: "app:#{creds.app_id}"

    # The key fingerprint keeps tokens minted with a rotated-out private key
    # from being served after the switch, on every replica and in Redis,
    # without an invalidation broadcast.
    case KeyValueStore.get_or_update(
           [__MODULE__, "installation_token", identity, key_fingerprint(creds.private_key), api_url, installation_id],
           [
             cache: get_cache(opts),
             ttl: Keyword.get(opts, :ttl, ttl)
           ],
           fn ->
             refresh_installation_token(
               installation_id,
               api_url,
               creds,
               Keyword.put(Keyword.take(opts, [:request_options]), :expires_in, ttl)
             )
           end
         ) do
      {:ok, token} -> {:ok, token}
      {:error, error} -> {:error, error}
    end
  end

  @doc """
  Resolves the GitHub App installation_id for a repo by asking
  GitHub directly. Returns `{:ok, installation_id}` (an integer)
  on success, `{:error, reason}` otherwise.

  Cached for 6 h via `KeyValueStore` because installation_ids are
  stable in normal operation — they only change on deliberate ops
  actions (uninstall + reinstall, App rotation). The TTL bounds
  staleness on the rare case where they do change.

  Used by `TuistWeb.RunnersController.dispatch/2` to mint JIT
  runner configs without the chart needing to enumerate
  installation_ids per customer pool.
  """
  def get_installation_id_for_repo(owner, repo, opts \\ []) when is_binary(owner) and is_binary(repo) do
    ttl = Keyword.get(opts, :ttl, to_timeout(hour: 6))

    KeyValueStore.get_or_update(
      [__MODULE__, "installation_id_for_repo", owner, repo],
      [cache: get_cache(opts), ttl: ttl],
      fn ->
        refresh_installation_id_for_repo(owner, repo, expires_in: to_timeout(minute: 10))
      end
    )
  end

  @doc """
  Returns the GitHub App installation id for an organization
  account. Used by the runner-pool path, which is org-scoped:
  the runner group's repo allowlist on the GitHub side is the
  source of truth for which repos can consume capacity, so the
  pool itself only needs the org's installation id (one per
  customer org, not one per repo).

  Same 6 h cache + 404 → `{:error, :not_installed}` shape as
  the per-repo variant.
  """
  def get_installation_id_for_org(owner, opts \\ []) when is_binary(owner) do
    ttl = Keyword.get(opts, :ttl, to_timeout(hour: 6))

    KeyValueStore.get_or_update(
      [__MODULE__, "installation_id_for_org", owner],
      [cache: get_cache(opts), ttl: ttl],
      fn ->
        refresh_installation_id_for_org(owner, expires_in: to_timeout(minute: 10))
      end
    )
  end

  @doc """
  Checks that `creds` authenticate as their App by reading `GET /app` with an
  App JWT. Returns `{:ok, app}` when GitHub accepts the key and the App it
  names has `creds.app_id`; used to validate a new private key before Tuist
  stores it.
  """
  def verify_credentials(creds, api_url) do
    case app_request(:get, "/app", creds, api_url, []) do
      {:ok, %Req.Response{status: 200, body: %{"id" => id} = app}} ->
        if to_string(id) == to_string(creds.app_id), do: {:ok, app}, else: {:error, :app_mismatch}

      {:ok, %Req.Response{status: status}} when status in [401, 403] ->
        {:error, :unauthorized}

      {:ok, %Req.Response{status: status}} ->
        {:error, {:unexpected_status, status}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Sets the secret GitHub signs this App's webhook deliveries with, through
  `PATCH /app/hook/config`. The change applies to deliveries GitHub sends
  from then on.
  """
  def update_webhook_secret(creds, api_url, secret) when is_binary(secret) do
    case app_request(:patch, "/app/hook/config", creds, api_url, json: %{secret: secret}) do
      {:ok, %Req.Response{status: 200}} -> :ok
      {:ok, %Req.Response{status: status}} -> {:error, {:unexpected_status, status}}
      {:error, reason} -> {:error, reason}
    end
  end

  defp app_request(method, path, creds, api_url, extra_opts) do
    headers = [
      {"Accept", "application/vnd.github+json"},
      {"Authorization", "Bearer #{generate_app_jwt(creds, [])}"},
      {"X-GitHub-Api-Version", "2022-11-28"}
    ]

    with {:ok, pinned_url, ssrf_opts} <- pin_for_request(api_url <> path, api_url) do
      retry_opts = if method == :patch, do: [retry: false, receive_timeout: 5_000], else: Retry.retry_options()
      req_opts = [method: method, url: pinned_url, headers: headers] ++ extra_opts ++ ssrf_opts ++ retry_opts

      case Req.request(req_opts) do
        {:ok, %Req.Response{} = response} -> {:ok, response}
        {:error, _error} -> {:error, :github_api_unavailable}
      end
    end
  end

  defp key_fingerprint(private_key) when is_binary(private_key) do
    :sha256 |> :crypto.hash(private_key) |> binary_part(0, 12) |> Base.encode16(case: :lower)
  end

  def clear_token(opts \\ []) do
    opts |> get_cache() |> Cachex.clear()
  end

  def get_cache(opts) do
    Keyword.get(opts, :cache, :tuist)
  end

  defp generate_app_jwt(creds, opts) do
    private_key = JOSE.JWK.from_pem(creds.private_key)

    now = DateTime.to_unix(DateTime.utc_now())

    # Converted to seconds
    expires_in = trunc(Keyword.get(opts, :expires_in, to_timeout(minute: 10)) / 1000)

    claims = %{
      "iat" => now,
      "exp" => now + expires_in,
      "iss" => creds.app_id
    }

    {_, jwt} =
      private_key
      |> JOSE.JWT.sign(%{"alg" => "RS256"}, claims)
      |> JOSE.JWS.compact()

    jwt
  end

  defp request_body(opts) do
    case Keyword.get(opts, :body) do
      nil -> []
      body -> [json: body]
    end
  end

  defp refresh_installation_token(installation_id, api_url, creds, opts) do
    jwt = generate_app_jwt(creds, opts)

    headers = [
      {"Accept", "application/vnd.github+json"},
      {"Authorization", "Bearer #{jwt}"},
      {"X-GitHub-Api-Version", "2022-11-28"}
    ]

    url = "#{api_url}/app/installations/#{installation_id}/access_tokens"

    with {:ok, pinned_url, ssrf_opts} <- pin_for_request(url, api_url) do
      req_opts =
        [
          url: pinned_url,
          headers: headers
        ] ++
          request_body(opts) ++
          ssrf_opts ++ Keyword.merge(Retry.retry_options(), Keyword.get(opts, :request_options, []))

      case Req.post(req_opts) do
        {:ok, %Req.Response{status: 201, body: %{"token" => token, "expires_at" => expires_at}}} ->
          {:ok, expires_at, _} = DateTime.from_iso8601(expires_at)
          {:ok, %{token: token, expires_at: expires_at}}

        {:ok, %Req.Response{status: status}} when status == 429 or status >= 500 ->
          {:error, "GitHub API unavailable: HTTP #{status}"}

        {:ok, %Req.Response{status: _status, body: _body}} ->
          {:error, "Failed to get installation token"}

        {:error, %Req.HTTPError{} = error} ->
          {:error, "GitHub API connection error: #{inspect(error.reason)}"}

        {:error, error} ->
          {:error, "Unexpected error getting installation token: #{inspect(error)}"}
      end
    end
  end

  # Skip SSRF pinning for the canonical github.com REST host; pin every
  # GHES instance, since their hostnames are user-controlled.
  #
  # github.com uses the shared `Tuist.Finch` pool. GHES uses Req's default
  # pool because the per-host `:connect_options` (SNI / cert hostname) are
  # mutually exclusive with a user-supplied `:finch` pool.
  defp pin_for_request(url, "https://api.github.com"), do: {:ok, url, [finch: Tuist.Finch]}

  defp pin_for_request(url, _api_url) do
    case SSRFGuard.pin(url) do
      {:ok, pinned_url, hostname} ->
        {:ok, pinned_url, [connect_options: SSRFGuard.connect_options(hostname), redirect: false]}

      {:error, reason} ->
        {:error, "SSRF guard rejected GHES URL: #{inspect(reason)}"}
    end
  end

  defp refresh_installation_id_for_repo(owner, repo, opts) do
    creds = Keyword.get(opts, :credentials, VCS.github_app_credentials())

    if is_nil(creds) do
      {:error, "GitHub App is not configured"}
    else
      do_refresh_installation_id_for_repo(owner, repo, creds, opts)
    end
  end

  defp do_refresh_installation_id_for_repo(owner, repo, creds, opts) do
    jwt = generate_app_jwt(creds, opts)

    headers = [
      {"Accept", "application/vnd.github+json"},
      {"Authorization", "Bearer #{jwt}"},
      {"X-GitHub-Api-Version", "2022-11-28"}
    ]

    req_opts =
      [
        url: "https://api.github.com/repos/#{owner}/#{repo}/installation",
        headers: headers,
        finch: Tuist.Finch
      ] ++ Retry.retry_options()

    case Req.get(req_opts) do
      {:ok, %Req.Response{status: 200, body: %{"id" => id}}} when is_integer(id) ->
        {:ok, id}

      {:ok, %Req.Response{status: 404}} ->
        # The Tuist App is not installed on this repo — possible
        # during a fresh staging cluster bring-up before the App
        # is granted access, or if a customer's pool config
        # references a repo without an active install.
        {:error, :not_installed}

      {:ok, %Req.Response{status: status, body: body}} ->
        {:error, "Failed to resolve installation_id (HTTP #{status}): #{inspect(body)}"}

      {:error, %Req.HTTPError{} = error} ->
        {:error, "GitHub API connection error: #{inspect(error.reason)}"}

      {:error, error} ->
        {:error, "Unexpected error resolving installation_id: #{inspect(error)}"}
    end
  end

  defp refresh_installation_id_for_org(owner, opts) do
    creds = Keyword.get(opts, :credentials, VCS.github_app_credentials())

    if is_nil(creds) do
      {:error, "GitHub App is not configured"}
    else
      do_refresh_installation_id_for_org(owner, creds, opts)
    end
  end

  defp do_refresh_installation_id_for_org(owner, creds, opts) do
    jwt = generate_app_jwt(creds, opts)

    headers = [
      {"Accept", "application/vnd.github+json"},
      {"Authorization", "Bearer #{jwt}"},
      {"X-GitHub-Api-Version", "2022-11-28"}
    ]

    req_opts =
      [
        url: "https://api.github.com/orgs/#{owner}/installation",
        headers: headers,
        finch: Tuist.Finch
      ] ++ Retry.retry_options()

    case Req.get(req_opts) do
      {:ok, %Req.Response{status: 200, body: %{"id" => id}}} when is_integer(id) ->
        {:ok, id}

      {:ok, %Req.Response{status: 404}} ->
        # The Tuist App is not installed on this org. Mirrors the
        # per-repo variant's :not_installed signal so pool callers
        # can degrade gracefully (skip reconcile / drop dispatch).
        {:error, :not_installed}

      {:ok, %Req.Response{status: status, body: body}} ->
        {:error, "Failed to resolve installation_id (HTTP #{status}): #{inspect(body)}"}

      {:error, %Req.HTTPError{} = error} ->
        {:error, "GitHub API connection error: #{inspect(error.reason)}"}

      {:error, error} ->
        {:error, "Unexpected error resolving installation_id: #{inspect(error)}"}
    end
  end
end
