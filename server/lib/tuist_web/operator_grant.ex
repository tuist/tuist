defmodule TuistWeb.OperatorGrant do
  @moduledoc """
  Server side of operator access to customer projects.

  A Tuist operator who isn't a member of a customer account is
  redirected to the ops.tuist.dev reason form, justifies access, and
  comes back with a signed grant token in the query string. This
  module:

    * `verify/1` — verifies that token OFFLINE with the configured
      Ed25519 public key (no runtime call to ops). EdDSA-strict, with
      `exp`, max-TTL ceiling, and `iss`/`aud` pinning.
    * `prune_operator_grants/2` — removes expired grants and fields that
      are not needed for authorization before the session cookie is written.
    * `accept_operator_grant/2` — a plug in `:browser_app` that takes
      the `?operator_grant=` token on the redirect-back, verifies it,
      pins the resolved `account_id` into the claims, stores the minimal
      authorization fields in
      the session, and immediately redirects to strip the token from
      the URL (so it never lands in a rendered page, Referer, or the
      observability logs).
    * `load_operator_grant/2` + `on_mount(:load, …)` — attach the
      session grant for the current `account_handle` onto
      `current_user.operator_grant` (controller and LiveView paths).
    * `accept_atlas_identity_header/2` — a plug in `:mcp` that lets an
      operator calling through Atlas read any account without a grant,
      once Atlas' ServiceAccount token in `x-tuist-atlas-identity`
      verifies.
    * `redirect_to_ops_if_operator/2` — a plug that bounces a
      non-member operator with no grant to the reason form instead of
      404ing them.

  The session stores only the normalised, atom-keyed fields that the
  authorization checks and audit logging rely on:

      %{tier: :read | :admin, account_id: integer, account_handle: string,
        sub: string, jti: string, exp: integer}

  Revocation is by short TTL (re-checked on every request) plus signing
  key rotation as the break-glass; there is deliberately no server→ops
  call.
  """

  import Phoenix.Controller, only: [redirect: 2, current_url: 1, json: 2]
  import Plug.Conn

  alias Tuist.Accounts
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Accounts.User
  alias Tuist.AtlasWorkloadIdentity
  alias Tuist.Environment
  alias Tuist.Projects.Project

  require Logger

  @issuer "ops.tuist.dev"
  @session_key "operator_grants"
  @session_grant_keys [:tier, :account_id, :account_handle, :sub, :jti, :exp]
  @session_payload_warning_bytes 3_000
  # Tolerance for clock drift between the ops signer and this server.
  @clock_skew_seconds 60
  # Account handles are alphanumeric + dashes (mirrors the server's name
  # validation). Anything else is rejected before the handle is resolved.
  @account_handle_regex ~r/^[a-zA-Z0-9-]+$/
  @atlas_identity_header "x-tuist-atlas-identity"

  # No longer accepted on `/mcp`, but older clients and the MCP docs of the
  # time sent a live grant in it, so it stays out of recorded headers.
  @retired_grant_header "x-tuist-operator-grant"

  @doc """
  Request headers that carry live credentials: Atlas' ServiceAccount token,
  which also authenticates the internal Atlas API, and the retired operator
  grant header. Keep them out of anything that records request headers.
  """
  def credential_headers, do: [@atlas_identity_header, @retired_grant_header]

  # --- verification ------------------------------------------------------

  # JWS algorithms this release can verify, mapped from the key types that
  # carry them. An ML-DSA entry joins once JOSE (or a NIF) can verify it.
  @algorithms ["EdDSA"]

  @doc """
  The algorithms a grant may use: every one this release knows, narrowed by
  `TUIST_OPERATOR_GRANT_ALGORITHMS`. Unknown names are dropped, so a list of
  only unknown names accepts nothing.
  """
  def accepted_algorithms do
    case Environment.operator_grant_algorithms() do
      nil -> @algorithms
      names -> Enum.filter(@algorithms, &(&1 in names))
    end
  end

  @doc """
  Verifies a grant token and returns its normalised claims, or
  `{:error, reason}`. Fail-closed: an unconfigured public key, a wrong
  algorithm, a bad signature, a missing/over-long TTL, or a wrong
  `iss`/`aud` all reject.

  The configured keys may be several (a rollover). A grant's header `alg`
  must be accepted and match the algorithm of the key that verifies it, and
  that algorithm comes from the key's type, never from the token: the classic
  JWT confusion attack (`none`, or `HS256` signed with the public key) has no
  key to land on. A `kid` must name one of the keys (its RFC 7638
  thumbprint); grants minted before ops stamped it are tried against each.
  """
  def verify(token) when is_binary(token) and byte_size(token) > 0 do
    case public_jwks() do
      [] ->
        {:error, :no_public_key}

      keys ->
        with {:ok, %{"alg" => alg} = header} when is_binary(alg) <- protected_header(token),
             false <- Map.has_key?(header, "crit"),
             true <- alg in accepted_algorithms(),
             {true, %JOSE.JWT{fields: fields}, _jws} <- verify_with_any(candidates(keys, alg, header), alg, token) do
          validate_claims(fields)
        else
          _ -> {:error, :invalid_signature}
        end
    end
  end

  def verify(_), do: {:error, :invalid_token}

  defp protected_header(token) do
    token |> JOSE.JWS.peek_protected() |> JSON.decode()
  rescue
    _ -> :error
  end

  defp candidates(keys, alg, header) do
    Enum.filter(keys, fn {key_alg, kid, _jwk} ->
      key_alg == alg and (not Map.has_key?(header, "kid") or header["kid"] == kid)
    end)
  end

  defp verify_with_any(candidates, alg, token) do
    Enum.find_value(candidates, :error, fn {_alg, _kid, jwk} ->
      case JOSE.JWT.verify_strict(jwk, [alg], token) do
        {true, _jwt, _jws} = verified -> verified
        _ -> nil
      end
    end)
  end

  # Every PEM block in the pinned key and the additional keys, as
  # `{alg, kid, jwk}`. A block that doesn't parse, or whose key type no
  # accepted algorithm uses, is left out: a misconfigured key must fail
  # closed, not crash the request. Additional keys only count beside a pinned
  # one, so they can't stand in for an unconfigured verifier.
  defp public_jwks do
    case Environment.operator_grant_public_key() do
      pem when is_binary(pem) and byte_size(pem) > 0 ->
        additional = Environment.operator_grant_additional_public_keys() || ""

        ~r/-----BEGIN PUBLIC KEY-----.*?-----END PUBLIC KEY-----/s
        |> Regex.scan(pem <> "\n" <> additional)
        |> Enum.flat_map(fn [block] -> public_jwk(block) end)

      _ ->
        []
    end
  end

  defp public_jwk(block) do
    jwk = JOSE.JWK.from_pem(block)

    case JOSE.JWK.to_map(jwk) do
      {_, %{"kty" => "OKP", "crv" => "Ed25519"}} -> [{"EdDSA", JOSE.JWK.thumbprint(jwk), jwk}]
      _ -> []
    end
  rescue
    _ -> []
  end

  defp validate_claims(fields) do
    with {:ok, tier} <- fetch_tier(fields),
         {:ok, account_handle} <- fetch_string(fields, "account_handle"),
         :ok <- check_account_handle(account_handle),
         {:ok, sub} <- fetch_string(fields, "sub"),
         {:ok, iat} <- fetch_int(fields, "iat"),
         {:ok, exp} <- fetch_int(fields, "exp"),
         :ok <- check_not_expired(exp),
         :ok <- check_iat_not_future(iat),
         :ok <- check_ttl_ceiling(iat, exp),
         :ok <- check_issuer(fields),
         :ok <- check_audience(fields) do
      {:ok,
       %{
         tier: tier,
         account_handle: account_handle,
         sub: sub,
         reason: Map.get(fields, "reason"),
         jti: Map.get(fields, "jti"),
         iat: iat,
         exp: exp
       }}
    end
  end

  defp fetch_tier(%{"tier" => "read"}), do: {:ok, :read}
  defp fetch_tier(%{"tier" => "admin"}), do: {:ok, :admin}
  defp fetch_tier(_), do: {:error, :invalid_tier}

  defp check_account_handle(handle) do
    if Regex.match?(@account_handle_regex, handle), do: :ok, else: {:error, :invalid_account_handle}
  end

  defp fetch_string(fields, key) do
    case Map.get(fields, key) do
      value when is_binary(value) and byte_size(value) > 0 -> {:ok, value}
      _ -> {:error, {:missing_claim, key}}
    end
  end

  defp fetch_int(fields, key) do
    case Map.get(fields, key) do
      value when is_integer(value) -> {:ok, value}
      _ -> {:error, {:missing_claim, key}}
    end
  end

  defp check_not_expired(exp) do
    if exp > System.system_time(:second), do: :ok, else: {:error, :expired}
  end

  # A future-dated `iat` would otherwise sail past the TTL ceiling
  # (`exp - iat` stays small while `exp` is pushed far out), yielding a
  # long-lived grant. Pinning `iat` to "now" also bounds the absolute
  # expiry to `now + skew + max_ttl`.
  defp check_iat_not_future(iat) do
    if iat <= System.system_time(:second) + @clock_skew_seconds,
      do: :ok,
      else: {:error, :iat_in_future}
  end

  defp check_ttl_ceiling(iat, exp) do
    if exp - iat <= Environment.operator_grant_max_ttl_seconds(),
      do: :ok,
      else: {:error, :ttl_too_long}
  end

  defp check_issuer(%{"iss" => @issuer}), do: :ok
  defp check_issuer(_), do: {:error, :bad_issuer}

  defp check_audience(%{"aud" => aud}) do
    if aud == Environment.operator_grant_audience(), do: :ok, else: {:error, :bad_audience}
  end

  defp check_audience(_), do: {:error, :bad_audience}

  # --- handoff plug (runs in :browser_app) -------------------------------

  @doc """
  Removes expired grants and compacts active grants before the browser
  session is written back to the cookie.
  """
  def prune_operator_grants(conn, _opts) do
    case get_session(conn, @session_key) do
      grants when is_map(grants) ->
        compacted_grants = compact_active_grants(grants)

        cond do
          compacted_grants == grants ->
            conn

          map_size(compacted_grants) == 0 ->
            delete_session(conn, @session_key)

          true ->
            conn
            |> put_session(@session_key, compacted_grants)
            |> maybe_warn_session_payload_size()
        end

      _ ->
        conn
    end
  end

  @doc """
  If the request carries `?operator_grant=`, verify it, pin the
  account, store it in the session, and redirect to the same path with
  the token stripped. No-ops otherwise.
  """
  def accept_operator_grant(conn, _opts) do
    conn = fetch_query_params(conn)

    case conn.query_params do
      %{"operator_grant" => token} when is_binary(token) -> do_accept(conn, token)
      _ -> conn
    end
  end

  defp do_accept(conn, token) do
    with {:ok, claims} <- verify(token),
         :ok <- check_subject_is_current_operator(conn, claims),
         %{id: account_id} <- Accounts.get_account_by_handle(claims.account_handle) do
      grants =
        conn
        |> get_session(@session_key)
        |> compact_active_grants()
        |> Map.put(grant_key(claims.account_handle), session_grant(claims, account_id))

      conn
      |> put_session(@session_key, grants)
      |> maybe_warn_session_payload_size()
      |> redirect(to: stripped_path(conn))
      |> halt()
    else
      _ ->
        # Invalid/unknown token, or a valid token presented by someone
        # who is not the operator it was minted for: strip it and
        # continue unauthenticated. The grant is never stored.
        conn |> redirect(to: stripped_path(conn)) |> halt()
    end
  end

  # The grant is a bearer token, so it must only be honoured for the
  # confirmed operator named in `sub` — otherwise a leaked redirect-back
  # URL would let any logged-in session attach the grant and bypass SSO.
  # The session must also be Google-Workspace authenticated (same signal
  # the redirect gate uses), so a phished `@tuist.dev` password alone
  # can't carry a grant.
  defp check_subject_is_current_operator(conn, %{sub: sub}) do
    case conn.assigns[:current_user] do
      %User{email: email} = user ->
        if google_authenticated?(conn) and Accounts.tuist_operator?(user) and emails_match?(email, sub) do
          :ok
        else
          Logger.warning("operator grant rejected: subject does not match the session user")
          {:error, :subject_mismatch}
        end

      _ ->
        {:error, :no_current_user}
    end
  end

  defp emails_match?(a, b) when is_binary(a) and is_binary(b) do
    String.downcase(a) == String.downcase(b)
  end

  defp emails_match?(_, _), do: false

  defp compact_active_grants(grants) when is_map(grants) do
    now = System.system_time(:second)

    Enum.reduce(grants, %{}, fn
      {handle, %{exp: exp} = grant}, compacted when is_binary(handle) and is_integer(exp) and exp > now ->
        Map.put(compacted, grant_key(handle), Map.take(grant, @session_grant_keys))

      _, compacted ->
        compacted
    end)
  end

  defp compact_active_grants(_), do: %{}

  defp session_grant(claims, account_id) do
    claims
    |> Map.take(@session_grant_keys)
    |> Map.put(:account_id, account_id)
  end

  defp maybe_warn_session_payload_size(conn) do
    payload_size =
      conn
      |> get_session()
      |> :erlang.term_to_binary()
      |> Base.url_encode64(padding: false)
      |> byte_size()

    if payload_size >= @session_payload_warning_bytes do
      Logger.warning("operator grant session payload is approaching the cookie size limit",
        session_payload_bytes: payload_size,
        warning_threshold_bytes: @session_payload_warning_bytes
      )
    end

    conn
  end

  defp stripped_path(conn) do
    query =
      conn.query_params
      |> Map.delete("operator_grant")
      |> URI.encode_query()

    if query == "", do: conn.request_path, else: conn.request_path <> "?" <> query
  end

  # --- Atlas identity (runs in :mcp) ------------------------------------

  @doc """
  Plug for the MCP pipeline: lets a Tuist operator read any account when the
  request comes through Atlas.

  Atlas proxies MCP calls with the operator's own OAuth token and adds its
  projected ServiceAccount token in the `x-tuist-atlas-identity` header. Atlas
  records every proxied call in its audit log, so a verified header is what
  makes grant-free reads acceptable; the same operator calling `/mcp` directly
  only sees their own memberships. Reads only: `Tuist.MCP.Authorization` consults
  `:atlas_operator` for `:read` actions and nothing else.

  Trust model: the header proves the caller holds Atlas' credential, not that
  this particular request went through Atlas or produced an audit record there.
  Atlas is a trusted credential holder, and the token also authenticates the
  internal Atlas API, so it has to be protected as such. Use outside the proxy
  is detected by reconciling the `atlas_operator_*` log fields set here and in
  `Tuist.MCP.Authorization` against Atlas' audit log (`infra/log-review.md`).

  A header that fails verification rejects the request, so an agent can tell a
  rejected identity from a plain refusal. A verifier that is not configured is
  not the caller's fault, so the request continues without the elevation.
  """
  def accept_atlas_identity_header(conn, _opts) do
    case get_req_header(conn, @atlas_identity_header) do
      [token | _] when is_binary(token) and token != "" -> attach_atlas_operator(conn, token)
      _ -> conn
    end
  end

  defp attach_atlas_operator(conn, token) do
    case AtlasWorkloadIdentity.verify(token) do
      {:ok, _principal} ->
        case operator_from_conn(conn) do
          %User{} = user -> if Accounts.tuist_operator?(user), do: attach_atlas_operator_user(conn, user), else: conn
          nil -> conn
        end

      {:error, reason} when reason in [:not_configured, :invalid_jwks] ->
        Logger.error("atlas identity header ignored: workload identity verifier unavailable",
          reason: inspect(reason)
        )

        conn

      {:error, reason} ->
        Logger.warning("atlas identity header rejected", reason: inspect(reason))

        conn
        |> put_status(:unauthorized)
        |> json(%{error: "atlas_identity_rejected"})
        |> halt()
    end
  end

  # Server-side trace of operator access through Atlas, independent of Atlas'
  # own audit log. `Tuist.MCP.Authorization` adds the account when a read
  # actually uses it.
  defp attach_atlas_operator_user(conn, %User{email: email} = user) do
    Logger.metadata(atlas_operator_email: email)
    assign(conn, :atlas_operator, user)
  end

  # An OAuth access token authenticates as the account it was issued for, so the
  # human is on `current_subject.issued_by`. `current_user` is populated for a
  # browser session, and on the MCP endpoint for an `mcp`-scoped credential a user
  # granted or claimed, so both are consulted.
  defp operator_from_conn(conn) do
    case conn.assigns do
      %{current_user: %User{} = user} -> user
      %{current_subject: %AuthenticatedAccount{issued_by: %User{} = user}} -> user
      _ -> nil
    end
  end

  # --- grant loading (controller + LiveView) -----------------------------

  @doc """
  Controller plug: attach the session grant for the current
  `account_handle` onto `current_user.operator_grant`.

  Grants live in the ordinary session cookie, which a slow response from
  before a new sign-in can write back, so loading one checks the session
  token again (`Accounts.operator_session?/1`), as accepting it did.
  """
  def load_operator_grant(conn, _opts) do
    with %User{} = user <- conn.assigns[:current_user],
         true <- Accounts.operator_session?(conn.assigns[:current_user_session]),
         account_handle when is_binary(account_handle) <- conn.params["account_handle"],
         %{} = claims <- active_session_grant(get_session(conn, @session_key), account_handle) do
      log_grant_context(claims)
      assign(conn, :current_user, %{user | operator_grant: claims})
    else
      _ -> conn
    end
  end

  # Stamp the grant's jti/sub onto logger metadata so every request made
  # under a grant is joinable to the ops audit row by `operator_grant_jti`
  # — the forensic key the runbook promises.
  defp log_grant_context(claims) do
    Logger.metadata(
      operator_grant_jti: Map.get(claims, :jti),
      operator_grant_sub: Map.get(claims, :sub)
    )
  end

  @doc """
  LiveView on_mount: same as `load_operator_grant/2` but from the
  serialized `session` (the on_mount process has no conn assigns).
  """
  def on_mount(:load, params, session, socket) do
    current_user = socket.assigns[:current_user]
    account_handle = params["account_handle"]
    claims = active_session_grant(session[@session_key], account_handle)

    socket =
      if match?(%User{}, current_user) and is_binary(account_handle) and is_map(claims) and
           Accounts.operator_session?(socket.assigns[:current_user_session]) do
        log_grant_context(claims)
        log_live_grant_view(socket, params)
        Phoenix.Component.assign(socket, :current_user, %{current_user | operator_grant: claims})
      else
        socket
      end

    {:cont, socket}
  end

  # Navigating between dashboard pages happens over the LiveView socket, which
  # never produces a request line, so without this only the first page an
  # operator opened under a grant would be recorded. The disconnected mount is
  # the HTTP request, already logged.
  defp log_live_grant_view(socket, params) do
    if Phoenix.LiveView.connected?(socket) do
      Logger.info("Operator grant page view",
        live_view: inspect(socket.view),
        selected_account_handle: params["account_handle"],
        selected_project_handle: params["project_handle"]
      )
    end
  end

  @doc """
  True when the current user holds a valid (loaded, unexpired) operator
  grant for `account_handle`. Used by the SSO-enforcement bypass — so it
  carries the same operator-identity binding as the authorization checks
  (the session user must be a confirmed Tuist operator and the one the
  grant was minted for) plus an explicit check that the grant is for the
  account on this request.
  """
  def active_grant?(conn, account_handle) do
    case conn.assigns[:current_user] do
      %User{operator_grant: %{exp: exp} = grant, email: email} = user when is_integer(exp) ->
        exp > System.system_time(:second) and
          Accounts.tuist_operator?(user) and
          emails_match?(email, Map.get(grant, :sub)) and
          handle_matches?(grant, account_handle)

      _ ->
        false
    end
  end

  # The SSO bypass asserts the loaded grant is for THIS request's account,
  # rather than trusting that `load_operator_grant` keyed the session map
  # correctly. Keeps the bypass safe if the loader is ever refactored.
  defp handle_matches?(%{account_handle: handle}, param) when is_binary(handle) and is_binary(param),
    do: grant_key(handle) == grant_key(param)

  defp handle_matches?(_, _), do: false

  # Session grants are keyed by the case-folded handle so a case difference
  # between the stored claim and the URL param can't lose the grant (which
  # would bounce the operator back to ops to mint another).
  defp grant_key(handle) when is_binary(handle), do: String.downcase(handle)

  defp active_session_grant(grants, account_handle) when is_map(grants) and is_binary(account_handle) do
    case Map.get(grants, grant_key(account_handle)) do
      %{exp: exp} = claims when is_integer(exp) ->
        if exp > System.system_time(:second), do: claims

      _ ->
        nil
    end
  end

  defp active_session_grant(_grants, _account_handle), do: nil

  # --- redirect-to-ops gate ----------------------------------------------

  @doc """
  Plug: bounce a non-member operator with no grant to the ops reason
  form instead of 404ing. A non-operator, a member, an operator who
  already holds a grant, and a public project all pass through
  untouched.
  """
  def redirect_to_ops_if_operator(conn, _opts) do
    user = conn.assigns[:current_user]
    account_handle = conn.params["account_handle"]
    project_handle = conn.params["project_handle"]

    if ops_redirect_configured?() and google_authenticated?(conn) and
         redirect_to_ops?(user, account_handle, project_handle) do
      conn
      |> redirect(external: ops_reason_form_url(conn, account_handle))
      |> halt()
    else
      conn
    end
  end

  # The reason-form URL is opt-in per environment: until ops.tuist.dev is
  # fronted by Pomerium and routes `/grants` (with a matching per-env
  # audience and return_to allowlist), leave it unset so operators get
  # the normal 404 instead of being bounced to a dead endpoint. Offline
  # grant verification stays active regardless — only the convenience
  # redirect is gated.
  defp ops_redirect_configured? do
    case Environment.ops_reason_form_url() do
      url when is_binary(url) and byte_size(url) > 0 -> true
      _ -> false
    end
  end

  # The "google sso identity under the @tuist.dev org" signal from the
  # requirement: only operators whose session signed in through Google
  # Workspace accept grants or are auto-routed. Password and passkey
  # sessions stay on the normal path. The cookie's sign-in method alone
  # would accept a Google account outside the Workspace, so on Tuist-hosted
  # the session token must also carry the operator domain's hosted-domain
  # claim (`Accounts.operator_session?/1`), the same rule `/ops` applies.
  defp google_authenticated?(conn) do
    get_session(conn, :auth_method) == :google and Accounts.operator_session?(conn.assigns[:current_user_session])
  end

  defp redirect_to_ops?(%User{operator_grant: grant} = user, account_handle, project_handle)
       when is_binary(account_handle) do
    with true <- is_nil(grant),
         true <- Accounts.tuist_operator?(user),
         account when not is_nil(account) <- Accounts.get_account_by_handle(account_handle),
         false <- Accounts.owns_account_or_belongs_to_account_organization?(user, account),
         false <- public_project?(account_handle, project_handle) do
      true
    else
      _ -> false
    end
  end

  defp redirect_to_ops?(_user, _account_handle, _project_handle), do: false

  # Account-level routes have no public notion; private access there
  # should still route an operator to ops.
  defp public_project?(_account_handle, nil), do: false

  defp public_project?(account_handle, project_handle) do
    case Tuist.Projects.get_project_by_account_and_project_handles(account_handle, project_handle) do
      %Project{} = project -> Tuist.Authorization.authorize(:dashboard_read, nil, project) == :ok
      _ -> false
    end
  end

  defp ops_reason_form_url(conn, account_handle) do
    query =
      URI.encode_query(%{
        "return_to" => current_url(conn),
        "account" => account_handle,
        "tier" => "read"
      })

    Environment.ops_reason_form_url() <> "?" <> query
  end
end
