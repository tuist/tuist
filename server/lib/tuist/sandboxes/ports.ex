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
  a narrower `guest_grant` shuts their token out at once. A token issued to
  a credential that can be revoked on its own, an OAuth grant, an `auth.md`
  registration, an Amp workspace connection, a Claude Code environment or a
  workload trust policy, also names it and works only while it stands
  (`viewer/2`). `rotate_token`
  bumps the generation, which revokes every token; unexposing revokes
  everything. A `public` exposure admits anyone with the URL.
  """
  import Ecto.Query

  alias Tuist.Accounts
  alias Tuist.Accounts.AccountToken
  alias Tuist.Accounts.AgentAuthCredential
  alias Tuist.Accounts.AgentRegistration
  alias Tuist.Accounts.AmpWorkspaceConnection
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Accounts.OIDCTrustPolicy
  alias Tuist.Accounts.User
  alias Tuist.Accounts.UserToken
  alias Tuist.Authorization
  alias Tuist.Environment
  alias Tuist.FeatureFlags
  alias Tuist.KeyValueStore
  alias Tuist.MCP.Events.OAuthGrants
  alias Tuist.OAuth.Clients
  alias Tuist.Repo
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.AgentEnvironment
  alias Tuist.Sandboxes.CommandCredentials
  alias Tuist.Sandboxes.ExposedPort
  alias Tuist.Sandboxes.PortSession
  alias Tuist.Sandboxes.Sandbox
  alias Tuist.Sandboxes.Simulators

  @visibilities ~w(members public)
  @access_key_label "tuist sandbox port access 2"
  @legacy_access_key_label "tuist sandbox port access"

  @doc """
  Exposes `port`, idempotently. Options: `visibility` (`"members"` or
  `"public"`, kept when omitted), `wake` (whether a request resumes the
  sandbox when it sleeps; persistent sandboxes only, kept when omitted),
  `cross_origin` (whether the gateway serves requests from other origins,
  such as a desktop app's window, kept when omitted), `rotate_token: true`, which revokes every access token, and `by`, the
  subject logged as changing any of them.

  A link otherwise never resumes a sandbox: visiting it must not spend
  compute. `wake` opts a persistent sandbox in, for an application that
  clients reconnect to, such as a T3 Code server; a public exposure with it
  lets anyone with the URL wake the sandbox.

  The gateway otherwise refuses requests from other origins, so a page on
  another site can't act as a viewer signed in to a members exposure.
  `cross_origin` lifts that only while the exposure is public: those requests
  carry no Tuist credential, and the guest application's CORS headers decide
  what the browser lets the other origin read.
  """
  def expose(sandbox, port, opts \\ [])

  def expose(sandbox, port, opts) when is_integer(port) and port in 1..65_535 do
    visibility = Keyword.get(opts, :visibility)
    wake = Keyword.get(opts, :wake)
    cross_origin = Keyword.get(opts, :cross_origin)

    with :ok <- check(sandbox, visibility, wake, cross_origin) do
      rotate_token = Keyword.get(opts, :rotate_token, false)
      settings = Enum.filter([visibility: visibility, wake: wake, cross_origin: cross_origin], &(not is_nil(elem(&1, 1))))

      with {:ok, exposed} <- upsert(sandbox, port, settings, rotate_token) do
        if visibility, do: log_change(sandbox, "HTTPS port #{port} visibility #{visibility}", opts)
        if is_boolean(wake), do: log_change(sandbox, "HTTPS port #{port} wake #{wake}", opts)
        if is_boolean(cross_origin), do: log_change(sandbox, "HTTPS port #{port} cross-origin #{cross_origin}", opts)
        if rotate_token, do: log_change(sandbox, "HTTPS port #{port} access token rotation", opts)
        {:ok, exposed}
      end
    end
  end

  def expose(_sandbox, _port, _opts), do: {:error, :invalid_port}

  defp check(sandbox, visibility, wake, cross_origin) do
    cond do
      is_nil(Environment.sandbox_ports_domain()) -> {:error, :ports_unavailable}
      sandbox.platform not in [:darwin, :linux] -> {:error, :ports_unsupported}
      visibility not in [nil | @visibilities] -> {:error, :invalid_parameters}
      true -> check_options(sandbox, visibility, wake, cross_origin)
    end
  end

  defp check_options(sandbox, visibility, wake, cross_origin) do
    cond do
      not Enum.all?([wake, cross_origin], &(&1 in [nil, true, false])) -> {:error, :invalid_parameters}
      wake == true and not sandbox.persistent -> {:error, :wake_requires_persistent}
      cross_origin == true and visibility == "members" -> {:error, :cross_origin_requires_public}
      true -> :ok
    end
  end

  defp log_change(sandbox, kind, opts), do: Sandboxes.log_guest_action(sandbox, kind, plain(Keyword.fetch!(opts, :by)))

  defp plain({:mcp_user, subject}), do: subject
  defp plain(subject), do: subject

  defp upsert(sandbox, port, settings, rotate_token) do
    now = DateTime.truncate(Tuist.Time.utc_now(), :second)
    update = [set: [updated_at: now] ++ settings, inc: [token_generation: if(rotate_token, do: 1, else: 0)]]

    Repo.insert(
      struct(%ExposedPort{sandbox_id: sandbox.id, port: port}, settings),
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

    serialized = %{
      id: port.id,
      port: port.port,
      url: url(port),
      visibility: port.visibility,
      access_token: token,
      access_url: url(port) <> "?tuist_port_token=" <> token
    }

    # Released CLIs reject keys they don't know, so only an exposure that
    # wakes its sandbox, which only newer clients set, carries `wake`, and
    # likewise `cross_origin`.
    serialized
    |> then(&if(port.wake, do: Map.put(&1, :wake, true), else: &1))
    |> then(&if(port.cross_origin, do: Map.put(&1, :cross_origin, true), else: &1))
  end

  @doc """
  `viewer`'s access token for the exposure, which a program sends as the
  `X-Tuist-Port-Token` header or the `tuist_port_token` query parameter.
  It names the viewer, whose access every request rechecks.
  """
  def access_token(%ExposedPort{} = port, viewer) do
    holder = holder(viewer) <> credential(viewer)
    "#{holder}.#{mac(port, holder)}"
  end

  @doc """
  `subject`, the request's authenticated subject, with the OAuth grant its
  `bearer` belongs to, so the access tokens it gets end with that grant
  rather than outliving it as long as its user keeps access. Only the grant
  knows it: the bearer is read for nothing else.
  """
  def viewer({:mcp_user, subject}, bearer), do: {:mcp_user, viewer(subject, bearer)}

  def viewer(%AuthenticatedAccount{issued_by: %User{id: user_id}, connection: nil} = subject, bearer)
      when is_binary(bearer) do
    with %{claims: %{"client_id" => client_id}} when is_binary(client_id) <- Tuist.Guardian.peek(bearer),
         {:ok, _} <- Ecto.UUID.cast(client_id),
         %Boruta.Ecto.Token{} = grant <- OAuthGrants.find_access_token(bearer, client_id, user_id),
         {:ok, grant_id} <- OAuthGrants.root_id(grant) do
      %{subject | connection: {:oauth_grant, client_id, grant_id}}
    else
      _ -> subject
    end
  end

  def viewer(subject, _bearer), do: subject

  # Who the token was issued to, and how to recheck them: `u` a user, `m` a
  # user through MCP, judged as `u` is (`authorize/2`), `t` an account token,
  # `x` a credential with no record to reload, such as an Amp orb's or Claude
  # Code's exchanged token.
  defp holder({:mcp_user, %User{id: id}}), do: "m#{id}"
  defp holder({:mcp_user, %AuthenticatedAccount{issued_by: %User{id: id}}}), do: "m#{id}"
  # A claimed `auth.md` registration's token names no user of its own.
  defp holder({:mcp_user, subject}), do: holder(subject)
  defp holder(%User{id: id}), do: "u#{id}"
  defp holder(%AuthenticatedAccount{issued_by: %User{id: id}}), do: "u#{id}"
  defp holder(%AuthenticatedAccount{token_id: id}) when is_binary(id), do: "t#{id}"
  defp holder(_subject), do: "x"

  # The credential the token was issued through, after `~`, when revoking it
  # must end the token too (`AuthenticatedAccount`'s `connection`).
  defp credential({:mcp_user, subject}), do: credential(subject)
  defp credential(%AuthenticatedAccount{connection: {:oauth_grant, client, grant}}), do: "~o#{client},#{grant}"
  defp credential(%AuthenticatedAccount{connection: {:agent_registration, id}}), do: "~r#{id}"
  defp credential(%AuthenticatedAccount{connection: {:amp_workspace_connection, id}}), do: "~a#{id}"
  defp credential(%AuthenticatedAccount{connection: {:agent_environment, id}}), do: "~e#{id}"
  defp credential(%AuthenticatedAccount{connection: {:oidc_trust_policy, id}}), do: "~p#{id}"
  defp credential(_subject), do: ""

  defp mac(port, holder, label \\ @access_key_label) do
    :hmac
    |> :crypto.mac(:sha256, access_key(label), "#{port.id}:#{port.token_generation}:#{holder}")
    |> Base.url_encode64(padding: false)
  end

  # A key for this purpose only, not the session-signing secret. Its label
  # changed when tokens started naming their credential: a token under the
  # legacy label names none, so it is admitted only until
  # `FeatureFlags.sandbox_port_legacy_tokens_rejected?/1` is on.
  defp access_key(label), do: :crypto.mac(:hmac, :sha256, Environment.secret_key_base(), label)

  @doc """
  Admits a gateway request without a browser grant: one presenting a
  current access token whose holder `authorize/2` still admits,
  or any request to a public exposure. The account must still have
  sandboxes enabled.
  """
  def validate_access(id, token) do
    with domain when is_binary(domain) <- Environment.sandbox_ports_domain(),
         {:ok, port} <- get(id),
         true <- enabled?(port.sandbox),
         :ok <- admit(port, token) do
      Simulators.touch_view(port)
      {:ok, port}
    else
      _ -> {:error, :unauthorized}
    end
  end

  # A simulator's live view streams its screen and takes its input, guarded
  # only by a stream token that never rotates, so only viewers the gateway
  # rechecks reach it: never anonymously, even on a view port made public
  # before simulator hosts refused exposures.
  defp admit(%ExposedPort{visibility: "public"} = port, nil) do
    if view_port?(port.sandbox, port.port), do: {:error, :unauthorized}, else: :ok
  end

  defp admit(port, token) when is_binary(token) do
    with [holder, mac] <- String.split(token, ".", parts: 2),
         {:ok, kind} <- verify(port, holder, mac),
         [subject_holder | credential] = String.split(holder, "~", parts: 2),
         {:ok, subject} <- reload(subject_holder, port.sandbox.account),
         true <- credential_stands?(credential, subject, port.sandbox.account),
         :ok <- recheck(subject, port.sandbox) do
      log_token_use(port, holder, subject, kind)
    else
      _ -> {:error, :unauthorized}
    end
  end

  defp admit(_port, _token), do: {:error, :unauthorized}

  defp view_port?(%{simulator_host: true}, port), do: port in Simulators.view_ports()
  defp view_port?(_sandbox, _port), do: false

  # A token minted before tokens named their credential holds none, so its
  # holder is checked alone; the use log says `legacy` so the rollout can see
  # when they stop arriving before rejecting them.
  defp verify(port, holder, mac) do
    cond do
      Plug.Crypto.secure_compare(mac, mac(port, holder)) ->
        {:ok, :current}

      not String.contains?(holder, "~") and
        Plug.Crypto.secure_compare(mac, mac(port, holder, @legacy_access_key_label)) and
          not FeatureFlags.sandbox_port_legacy_tokens_rejected?(port.sandbox.account) ->
        {:ok, :legacy}

      true ->
        {:error, :unauthorized}
    end
  end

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

  # Whether the credential a token names is still in force, as its own
  # revocation path decides: an OAuth grant until it is revoked or its
  # refresh window lapses (`OAuthGrants.active_scope/4`), a claimed `auth.md`
  # registration while it holds a live credential, and the account's Amp
  # workspace connection, Claude Code environment or WAG trust policy while
  # it exists.
  defp credential_stands?([], _subject, _account), do: true

  defp credential_stands?(["o" <> ids], subject, _account) do
    with [client_id, grant_id] <- String.split(ids, ",", parts: 2),
         {:ok, client_id} <- Ecto.UUID.cast(client_id),
         {:ok, grant_id} <- Ecto.UUID.cast(grant_id),
         %User{id: user_id} <- token_user(subject),
         %{refresh_token_ttl: ttl} = client <- Clients.get_client(client_id) do
      # The gateway asks on every HTTP request and the check walks the
      # grant's refresh history, so its answer is kept on this node for 30
      # seconds: a revocation ends the token within that.
      KeyValueStore.get_or_update(
        [__MODULE__, :oauth_grant, client.id, grant_id, user_id],
        [ttl: to_timeout(second: 30)],
        fn -> OAuthGrants.active?(grant_id, client_id, user_id, ttl) end
      )
    else
      _ -> false
    end
  end

  defp credential_stands?(["r" <> id], subject, _account) do
    now = DateTime.utc_now()

    with {:ok, id} <- Ecto.UUID.cast(id),
         %User{id: user_id} <- token_user(subject),
         %AgentRegistration{status: :claimed, claimed_by_user_id: ^user_id} <- Repo.get(AgentRegistration, id) do
      Repo.exists?(
        from c in AgentAuthCredential,
          where: c.agent_registration_id == ^id and is_nil(c.revoked_at) and c.expires_at > ^now
      )
    else
      _ -> false
    end
  end

  defp credential_stands?(["a" <> id], _subject, account), do: account_record?(AmpWorkspaceConnection, id, account)

  defp credential_stands?(["e" <> id], _subject, account),
    do: account_record?(from(e in AgentEnvironment, where: e.kind == :claude_code and e.enabled), id, account)

  defp credential_stands?(["p" <> id], _subject, account),
    do: account_record?(from(p in OIDCTrustPolicy, where: p.grant_profile == :wag), id, account)

  defp credential_stands?(_credential, _subject, _account), do: false

  defp account_record?(queryable, id, account) do
    case Integer.parse(id) do
      {id, ""} -> Repo.exists?(from r in queryable, where: r.id == ^id and r.account_id == ^account.id)
      _ -> false
    end
  end

  defp token_user({:mcp_user, %User{} = user}), do: user
  defp token_user(%User{} = user), do: user
  defp token_user(_subject), do: nil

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
  defp log_token_use(port, holder, subject, kind) do
    KeyValueStore.get_or_update(
      [__MODULE__, :token_use, port.id, port.token_generation, holder, kind],
      [ttl: to_timeout(minute: 10)],
      fn ->
        label = if kind == :legacy, do: "legacy access token use", else: "access token use"
        Sandboxes.log_guest_action(port.sandbox, "HTTPS port #{port.port} #{label}", token_actor(subject))
        true
      end
    )

    :ok
  end

  defp token_actor({:mcp_user, user}), do: user
  defp token_actor({:unrecorded, account}), do: %AuthenticatedAccount{account: account, scopes: []}
  defp token_actor(subject), do: subject

  # A simulator's Mac serves its live view under the simulators flag
  # (`FeatureFlags.simulators_available?/1`); any other sandbox's ports need
  # the sandboxes flags.
  defp enabled?(%Sandbox{simulator_host: true, account: account}), do: FeatureFlags.simulators_available?(account)
  defp enabled?(%Sandbox{account: account}), do: FeatureFlags.sandboxes_enabled?(account)

  @doc """
  Whether `subject` may reach the sandbox's ports. `{:mcp_user, user}`, a
  user through MCP, is judged by the user's own access: a port reaches
  whatever the guest serves.
  """
  def authorize(subject, sandbox) do
    account = Repo.preload(sandbox, :account).account

    cond do
      not enabled?(%{sandbox | account: account}) ->
        {:error, :forbidden}

      Authorization.authorize(:sandboxes_write, plain(subject), account) != :ok ->
        {:error, :forbidden}

      not Sandboxes.creator_access?(subject, sandbox) ->
        {:error, :creator_only}

      not Sandboxes.member_sandbox?(sandbox) and
          Authorization.authorize(:account_sandbox_guests_access, plain(subject), account) != :ok ->
        {:error, :integration_sandbox}

      Sandboxes.member_sandbox?(sandbox) and not CommandCredentials.guest_access?(plain(subject), sandbox) ->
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

  @doc """
  A grant for a dashboard page, which opens a WebSocket to `port` from the
  Tuist origin with it as the `tuist_port_grant` query parameter. The
  gateway takes it only from that origin and only for an upgrade, so the
  page needs no cookie on the ports domain. It names the sign-in `session`
  and lasts as long as a redeemed browser grant, and `validate/2` rechecks
  the session and the viewer's access on connect and every 30 seconds.
  """
  def issue_page_grant(%ExposedPort{} = port, %UserToken{} = session) do
    port = Repo.preload(port, sandbox: :account)

    with :ok <- authorize(session.user, port.sandbox),
         :ok <- session_policy(session, port.sandbox.account) do
      token = random_token()

      with {:ok, _} <-
             Repo.insert(%PortSession{
               sandbox_port_id: port.id,
               user_token_id: session.id,
               token_hash: hash(token),
               expires_at: DateTime.add(now(), 3600, :second)
             }) do
        Sandboxes.log_guest_action(port.sandbox, "HTTPS dashboard view authorization", session.user)
        {:ok, token}
      end
    else
      _ -> {:error, :forbidden}
    end
  end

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
      Simulators.touch_view(port)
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
         true <- UserToken.satisfies_policy?(session, organization) do
      :ok
    else
      _ -> {:error, :forbidden}
    end
  end

  defp random_token, do: Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
  defp hash(token), do: :crypto.hash(:sha256, token)
  defp now, do: DateTime.truncate(Tuist.Time.utc_now(), :second)
end
