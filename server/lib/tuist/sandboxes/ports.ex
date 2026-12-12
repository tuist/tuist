defmodule Tuist.Sandboxes.Ports do
  @moduledoc """
  HTTPS ports. The gateway carries HTTP/WebSocket bytes; this context owns
  exposure, browser grants, access tokens and per-request authorization.

  A `members` exposure admits a signed-in browser with guest access (a grant
  backed by the viewer's original browser session) or a program presenting
  an access token. Each viewer who lists or exposes the port gets their own
  token: an HMAC of the exposure's ID, its `token_generation` and the
  viewer, under a key derived from the server secret. Every request
  rechecks that the viewer still has access to the sandbox (`authorize/2`),
  as browser grants do, so leaving the organization, creator-only access or
  a narrower `guest_grant` shuts their token out at once. `rotate_token`
  bumps the generation, which revokes every token; unexposing revokes
  everything. A `public` exposure admits anyone with the URL.
  """
  import Ecto.Query

  alias Tuist.Accounts
  alias Tuist.Accounts.AccountToken
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Accounts.Organization
  alias Tuist.Accounts.User
  alias Tuist.Accounts.UserToken
  alias Tuist.Authorization
  alias Tuist.Environment
  alias Tuist.FeatureFlags
  alias Tuist.KeyValueStore
  alias Tuist.Repo
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.CommandCredentials
  alias Tuist.Sandboxes.ExposedPort
  alias Tuist.Sandboxes.PortSession

  @visibilities ~w(members public)

  @doc """
  Exposes `port`, idempotently. Options: `visibility` (`"members"` or
  `"public"`, kept when omitted), `rotate_token: true`, which revokes every
  access token, and `by`, the subject logged as changing either.
  """
  def expose(sandbox, port, opts \\ [])

  def expose(sandbox, port, opts) when is_integer(port) and port in 1..65_535 do
    visibility = Keyword.get(opts, :visibility)

    cond do
      is_nil(Environment.sandbox_ports_domain()) ->
        {:error, :ports_unavailable}

      sandbox.platform not in [:darwin, :linux] ->
        {:error, :ports_unsupported}

      not is_nil(visibility) and visibility not in @visibilities ->
        {:error, :invalid_parameters}

      true ->
        rotate_token = Keyword.get(opts, :rotate_token, false)

        with {:ok, exposed} <- upsert(sandbox, port, visibility, rotate_token) do
          if visibility, do: log_change(sandbox, "HTTPS port #{port} visibility #{visibility}", opts)
          if rotate_token, do: log_change(sandbox, "HTTPS port #{port} access token rotation", opts)
          {:ok, exposed}
        end
    end
  end

  def expose(_sandbox, _port, _opts), do: {:error, :invalid_port}

  defp log_change(sandbox, kind, opts), do: Sandboxes.log_guest_action(sandbox, kind, plain(Keyword.fetch!(opts, :by)))

  defp plain({:mcp_user, subject}), do: subject
  defp plain(subject), do: subject

  defp upsert(sandbox, port, visibility, rotate_token) do
    now = DateTime.truncate(Tuist.Time.utc_now(), :second)

    update = [
      set: [updated_at: now] ++ if(visibility, do: [visibility: visibility], else: []),
      inc: [token_generation: if(rotate_token, do: 1, else: 0)]
    ]

    Repo.insert(%ExposedPort{sandbox_id: sandbox.id, port: port, visibility: visibility || "members"},
      on_conflict: update,
      conflict_target: [:sandbox_id, :port],
      returning: true
    )
  end

  def list(sandbox), do: Repo.all(from p in ExposedPort, where: p.sandbox_id == ^sandbox.id, order_by: p.port)

  def unexpose(sandbox, port) do
    Repo.delete_all(from p in ExposedPort, where: p.sandbox_id == ^sandbox.id and p.port == ^port)
    :ok
  end

  def get(id) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         %ExposedPort{} = port <- Repo.get(ExposedPort, id) do
      {:ok, Repo.preload(port, sandbox: :account)}
    else
      _ -> {:error, :not_found}
    end
  end

  def url(port), do: "https://#{port.id}.#{Environment.sandbox_ports_domain()}/"

  @doc """
  The exposure as `viewer`, the subject `authorize/2` admitted, sees it,
  with an access token of their own.
  """
  def serialize(port, viewer) do
    token = access_token(port, viewer)

    %{
      id: port.id,
      port: port.port,
      url: url(port),
      visibility: port.visibility,
      access_token: token,
      access_url: url(port) <> "?tuist_port_token=" <> token
    }
  end

  @doc """
  `viewer`'s access token for the exposure, which a program sends as the
  `X-Tuist-Port-Token` header or the `tuist_port_token` query parameter.
  It names the viewer, whose access every request rechecks.
  """
  def access_token(%ExposedPort{} = port, viewer) do
    holder = holder(viewer)
    "#{holder}.#{mac(port, holder)}"
  end

  # Who the token was issued to, and how to recheck them: `u` a user, `m` a
  # user through MCP's device tools (`CommandCredentials.guest_access?/2`),
  # `t` an account token, `x` a credential with no record to reload, such as
  # an Amp orb's or Claude Code's exchanged token.
  defp holder({:mcp_user, %User{id: id}}), do: "m#{id}"
  defp holder({:mcp_user, %AuthenticatedAccount{issued_by: %User{id: id}}}), do: "m#{id}"
  # A claimed `auth.md` registration's token names no user of its own.
  defp holder({:mcp_user, subject}), do: holder(subject)
  defp holder(%User{id: id}), do: "u#{id}"
  defp holder(%AuthenticatedAccount{issued_by: %User{id: id}}), do: "u#{id}"
  defp holder(%AuthenticatedAccount{token_id: id}) when is_binary(id), do: "t#{id}"
  defp holder(_subject), do: "x"

  defp mac(port, holder) do
    :hmac
    |> :crypto.mac(:sha256, access_key(), "#{port.id}:#{port.token_generation}:#{holder}")
    |> Base.url_encode64(padding: false)
  end

  # A key for this purpose only, not the session-signing secret.
  defp access_key, do: :crypto.mac(:hmac, :sha256, Environment.secret_key_base(), "tuist sandbox port access")

  @doc """
  Admits a gateway request without a browser grant: one presenting a
  current access token whose holder `authorize/2` still admits,
  or any request to a public exposure. The account must still have
  sandboxes enabled.
  """
  def validate_access(id, token) do
    with domain when is_binary(domain) <- Environment.sandbox_ports_domain(),
         {:ok, port} <- get(id),
         true <- FeatureFlags.sandboxes_enabled?(port.sandbox.account),
         :ok <- admit(port, token) do
      {:ok, port}
    else
      _ -> {:error, :unauthorized}
    end
  end

  defp admit(%ExposedPort{visibility: "public"}, nil), do: :ok

  defp admit(port, token) when is_binary(token) do
    with [holder, mac] <- String.split(token, ".", parts: 2),
         true <- Plug.Crypto.secure_compare(mac, mac(port, holder)),
         {:ok, subject} <- reload(holder, port.sandbox.account),
         :ok <- recheck(subject, port.sandbox) do
      log_token_use(port, holder, subject)
    else
      _ -> {:error, :unauthorized}
    end
  end

  defp admit(_port, _token), do: {:error, :unauthorized}

  defp reload("u" <> id, _account), do: user(id)

  defp reload("m" <> id, _account) do
    with {:ok, user} <- user(id), do: {:ok, {:mcp_user, user}}
  end

  # The same subject `Tuist.Authentication` builds from the token, while it
  # still exists and has not expired.
  defp reload("t" <> id, account) do
    now = now()

    case Repo.one(
           from t in AccountToken,
             where: t.id == ^id and t.account_id == ^account.id and (is_nil(t.expires_at) or t.expires_at > ^now),
             preload: [:account_token_projects]
         ) do
      %AccountToken{} = token ->
        {:ok,
         %AuthenticatedAccount{
           account: account,
           scopes: token.scopes,
           all_projects: token.all_projects,
           project_ids: Enum.map(token.account_token_projects, & &1.project_id),
           token_id: token.id,
           created_by_account_id: token.created_by_account_id
         }}

      nil ->
        {:error, :unauthorized}
    end
  end

  defp reload("x", account), do: {:ok, {:unrecorded, account}}
  defp reload(_holder, _account), do: {:error, :unauthorized}

  defp user(id) do
    with {id, ""} <- Integer.parse(id),
         %User{} = user <- Accounts.get_user_by_id(id) do
      {:ok, user}
    else
      _ -> {:error, :unauthorized}
    end
  end

  # A credential with nothing to reload keeps only the checks that don't
  # depend on who holds it; rotating the token revokes the rest.
  defp recheck({:unrecorded, account}, sandbox) do
    if Sandboxes.creator_access?(%AuthenticatedAccount{account: account, scopes: []}, sandbox),
      do: :ok,
      else: {:error, :creator_only}
  end

  defp recheck(subject, sandbox), do: authorize(subject, sandbox)

  # The gateway asks on every HTTP request; one line per holder and
  # exposure every ten minutes records who used a token without one per
  # asset. Never log the token.
  defp log_token_use(port, holder, subject) do
    KeyValueStore.get_or_update(
      [__MODULE__, :token_use, port.id, port.token_generation, holder],
      [ttl: to_timeout(minute: 10)],
      fn ->
        Sandboxes.log_guest_action(port.sandbox, "HTTPS port #{port.port} access token use", token_actor(subject))
        true
      end
    )

    :ok
  end

  defp token_actor({:mcp_user, user}), do: user
  defp token_actor({:unrecorded, account}), do: %AuthenticatedAccount{account: account, scopes: []}
  defp token_actor(subject), do: subject

  @doc """
  Whether `subject` may reach the sandbox's ports. `{:mcp_user, user}` is a
  user through MCP, judged as `SandboxTools` judges the call that gave them
  a token.
  """
  def authorize(subject, sandbox) do
    account = Repo.preload(sandbox, :account).account

    cond do
      not FeatureFlags.sandboxes_enabled?(account) ->
        {:error, :forbidden}

      Authorization.authorize(:sandboxes_write, plain(subject), account) != :ok ->
        {:error, :forbidden}

      not Sandboxes.creator_access?(subject, sandbox) ->
        {:error, :creator_only}

      not Sandboxes.member_sandbox?(sandbox) and
          Authorization.authorize(:account_update, plain(subject), account) != :ok ->
        {:error, :integration_sandbox}

      Sandboxes.member_sandbox?(sandbox) and not CommandCredentials.guest_access?(subject, sandbox) ->
        {:error, :guest_grant_exceeded}

      true ->
        :ok
    end
  end

  # The challenge is SHA-256 of the gateway's host-only HttpOnly nonce cookie.
  # A leaked callback code cannot be redeemed alone.
  def issue_code(port, %UserToken{} = session, challenge) when is_binary(challenge) do
    with true <- Regex.match?(~r/\A[0-9a-f]{64}\z/, challenge),
         :ok <- authorize(session.user, port.sandbox),
         :ok <- session_policy(session, port.sandbox.account) do
      now = now()
      expired = from s in PortSession, where: s.expires_at <= ^now, order_by: s.expires_at, limit: 1000, select: s.id
      Repo.delete_all(from s in PortSession, where: s.id in subquery(expired))
      token = random_token()

      with {:ok, _} <-
             Repo.insert(%PortSession{
               sandbox_port_id: port.id,
               user_token_id: session.id,
               token_hash: hash(token),
               challenge: challenge,
               expires_at: DateTime.add(now, 60, :second)
             }) do
        Sandboxes.log_guest_action(port.sandbox, "HTTPS browser authorization", session.user)
        {:ok, token}
      end
    else
      _ -> {:error, :forbidden}
    end
  end

  def issue_code(_port, _session, _challenge), do: {:error, :forbidden}

  def redeem(id, code, nonce) when is_binary(code) and is_binary(nonce) do
    with {:ok, port} <- get(id) do
      token = random_token()
      now = now()
      code_hash = hash(code)
      challenge = Base.encode16(hash(nonce), case: :lower)

      query =
        from s in PortSession,
          where:
            s.sandbox_port_id == ^port.id and s.token_hash == ^code_hash and
              s.challenge == ^challenge and s.expires_at > ^now

      # One SQL compare-and-swap works across replicas and consumes the code.
      case Repo.update_all(query, set: [token_hash: hash(token), challenge: nil, expires_at: DateTime.add(now, 3600)]) do
        {1, _} ->
          with {:ok, _port} <- validate(id, token), do: {:ok, token}

        _ ->
          {:error, :unauthorized}
      end
    end
  end

  def redeem(_id, _code, _nonce), do: {:error, :unauthorized}

  def validate(id, token) when is_binary(token) do
    with domain when is_binary(domain) <- Environment.sandbox_ports_domain(),
         {:ok, port} <- get(id),
         token_hash = hash(token),
         now = now(),
         %PortSession{} = grant <-
           Repo.one(
             from s in PortSession,
               where:
                 s.sandbox_port_id == ^port.id and s.token_hash == ^token_hash and
                   is_nil(s.challenge) and s.expires_at > ^now,
               preload: [:user_token]
           ),
         %UserToken{} = session <- Accounts.get_user_session(grant.user_token.token),
         :ok <- authorize(session.user, port.sandbox),
         :ok <- session_policy(session, port.sandbox.account) do
      {:ok, port}
    else
      _ -> {:error, :unauthorized}
    end
  end

  def validate(_id, _token), do: {:error, :unauthorized}

  @doc """
  Whether the sign-in `session` (a `UserToken`) meets the current SSO and
  two-factor policy of `account`'s organization. Personal accounts have none.
  """
  def session_policy(_session, %{organization_id: nil}), do: :ok

  def session_policy(session, %{organization_id: id}) do
    with {:ok, organization} <- Accounts.get_organization_by_id(id),
         true <- not organization.sso_enforced or UserToken.satisfies_sso?(session, organization),
         true <- not Organization.mfa_required?(organization) or UserToken.satisfies_mfa?(session, organization) do
      :ok
    else
      _ -> {:error, :forbidden}
    end
  end

  defp random_token, do: Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
  defp hash(token), do: :crypto.hash(:sha256, token)
  defp now, do: DateTime.truncate(Tuist.Time.utc_now(), :second)
end
