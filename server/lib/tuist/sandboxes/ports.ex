defmodule Tuist.Sandboxes.Ports do
  @moduledoc """
  Members-only HTTPS ports. The gateway carries HTTP/WebSocket bytes; this
  context owns exposure, browser grants, and per-request authorization.
  Every credential is scoped to one exposure and backed by the viewer's
  original browser session. Revoking either immediately refuses new requests.
  """
  import Ecto.Query

  alias Tuist.Accounts
  alias Tuist.Accounts.Organization
  alias Tuist.Accounts.UserToken
  alias Tuist.Authorization
  alias Tuist.Environment
  alias Tuist.FeatureFlags
  alias Tuist.Repo
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.CommandCredentials
  alias Tuist.Sandboxes.ExposedPort
  alias Tuist.Sandboxes.PortSession

  def expose(sandbox, port) when is_integer(port) and port in 1..65_535 do
    cond do
      is_nil(Environment.sandbox_ports_domain()) ->
        {:error, :ports_unavailable}

      sandbox.platform != :darwin ->
        {:error, :ports_unsupported}

      true ->
        Repo.insert(%ExposedPort{sandbox_id: sandbox.id, port: port},
          on_conflict: {:replace, [:port]},
          conflict_target: [:sandbox_id, :port],
          returning: true
        )
    end
  end

  def expose(_sandbox, _port), do: {:error, :invalid_port}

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
  def serialize(port), do: %{id: port.id, port: port.port, url: url(port), visibility: "members"}

  def authorize(subject, sandbox) do
    account = Repo.preload(sandbox, :account).account

    cond do
      not FeatureFlags.sandboxes_enabled?(account) ->
        {:error, :forbidden}

      Authorization.authorize(:sandboxes_write, subject, account) != :ok ->
        {:error, :forbidden}

      not Sandboxes.creator_access?(subject, sandbox) ->
        {:error, :creator_only}

      not Sandboxes.member_sandbox?(sandbox) and Authorization.authorize(:account_update, subject, account) != :ok ->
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
