defmodule Tuist.Accounts.UserMFA do
  @moduledoc """
  Opt-in authenticator-app MFA. Factor verification and recovery consumption
  serialize on the factor row, including the shared per-user attempt budget.
  """
  use Ecto.Schema

  import Ecto.Changeset
  import Ecto.Query

  alias Tuist.Accounts
  alias Tuist.Accounts.User
  alias Tuist.Accounts.UserPasskey
  alias Tuist.Accounts.UserToken
  alias Tuist.Accounts.Workers.SecurityNotificationWorker
  alias Tuist.Environment
  alias Tuist.Repo
  alias Tuist.Time

  # Matches the five minutes a session counts as fresh for changing factors.
  @verification_carry_over_seconds 300

  schema "user_mfa" do
    belongs_to :user, User
    field :secret, Tuist.Vault.Binary, redact: true
    field :enrollment_session_hash, :binary, redact: true
    field :enrollment_expires_at, :utc_datetime
    field :confirmed_at, :utc_datetime
    field :last_used_at, :utc_datetime
    field :recovery_code_hashes, {:array, :binary}, default: [], redact: true
    field :failed_attempts, :integer, default: 0
    field :attempt_window_started_at, :utc_datetime
  end

  def enabled?(user) do
    Repo.exists?(from factor in __MODULE__, where: factor.user_id == ^user.id and not is_nil(factor.confirmed_at))
  end

  def recovery_code_count(user) do
    Repo.one(
      from factor in __MODULE__,
        where: factor.user_id == ^user.id and not is_nil(factor.confirmed_at),
        select: fragment("cardinality(?)", factor.recovery_code_hashes)
    ) || 0
  end

  @doc """
  Whether `session` may change the user's security settings (factors, SSH
  keys): it signed in, or confirmed it's the user, in the last five minutes.

  A user who has a passkey must also have passed a second factor in this
  session. Otherwise their password alone could set up an authenticator app,
  add or remove a passkey, and so satisfy an organization's two-factor
  requirement without the passkey. Sessions of users with an authenticator
  app always passed it (see `Tuist.Accounts.get_user_session/2`).
  """
  def fresh_session?(%UserToken{token: token}, %User{id: id}) do
    # Re-read after acquiring the user lock: logout or reset may have revoked
    # the session while this request was waiting to change the factor.
    case Accounts.get_user_session(token) do
      %UserToken{user_id: ^id, auth_provider: provider} = session when is_binary(provider) ->
        # A confirmation on the session's own page counts like a new sign-in.
        signed_in_at =
          Enum.max(
            [
              DateTime.from_naive!(session.inserted_at, "Etc/UTC"),
              session.reauthenticated_at || ~U[1970-01-01 00:00:00Z]
            ],
            DateTime
          )

        DateTime.diff(Time.utc_now(), signed_in_at) in 0..300 and
          (not is_nil(session.mfa_verified_at) or not passkey?(id))

      _ ->
        false
    end
  end

  def fresh_session?(_, _), do: false

  def begin_enrollment(user, session) do
    transaction(fn ->
      # Lock the user even when no factor exists, so concurrent enrollments
      # cannot overwrite a just-confirmed secret.
      lock_user(user.id)
      factor = Repo.get_by(__MODULE__, user_id: user.id)

      cond do
        not fresh_session?(session, user) ->
          {:error, :reauthentication_required}

        factor && factor.confirmed_at ->
          {:error, :already_enabled}

        factor && factor.enrollment_session_hash == hash(session.token) &&
            DateTime.after?(factor.enrollment_expires_at, Time.utc_now()) ->
          {:ok, factor}

        true ->
          (factor || %__MODULE__{user_id: user.id})
          |> change(%{
            secret: NimbleTOTP.secret(),
            enrollment_session_hash: hash(session.token),
            enrollment_expires_at: DateTime.add(now(), 300),
            failed_attempts: 0,
            attempt_window_started_at: nil
          })
          |> Repo.insert_or_update()
      end
    end)
  end

  def get_pending_enrollment(user, session) do
    Repo.one(
      from factor in __MODULE__,
        where: factor.user_id == ^user.id and is_nil(factor.confirmed_at),
        where: factor.enrollment_session_hash == ^hash(session.token),
        where: factor.enrollment_expires_at > ^now()
    )
  end

  def confirm_enrollment(user, session, code) do
    with_factor(user, fn factor ->
      with true <- fresh_session?(session, user),
           true <- is_nil(factor.confirmed_at),
           true <- factor.enrollment_session_hash == hash(session.token),
           true <- DateTime.after?(factor.enrollment_expires_at, now()),
           {:ok, factor} <- verify_locked(factor, code, false) do
        codes = recovery_codes()
        factor |> change(confirmed_at: now(), recovery_code_hashes: Enum.map(codes, &hash/1)) |> Repo.update!()
        revoked_sessions = revoke_sessions(user)
        session = issue_session(user, auth_params(session))
        SecurityNotificationWorker.enqueue(user, :mfa_enabled)
        {:ok, %{recovery_codes: codes, revoked_sessions: revoked_sessions, session: session}}
      else
        false -> {:error, :enrollment_expired}
        error -> error
      end
    end)
  end

  defp verify(user, code) do
    with_factor(user, fn factor ->
      if factor.confirmed_at, do: verify_locked(factor, code, true), else: {:error, :not_enabled}
    end)
  end

  def cancel_enrollment(user, session) do
    transaction(fn ->
      lock_user(user.id)

      Repo.delete_all(
        from factor in __MODULE__,
          where: factor.user_id == ^user.id and is_nil(factor.confirmed_at),
          where: factor.enrollment_session_hash == ^hash(session.token)
      )

      :ok
    end)
  end

  def disable(user, session, code) do
    with_factor(user, fn factor ->
      with true <- fresh_session?(session, user),
           true <- not is_nil(factor.confirmed_at),
           {:ok, _} <- verify_locked(factor, code, true) do
        Repo.delete!(factor)
        revoked_sessions = revoke_sessions(user)
        session = issue_session(user, auth_params(session))
        SecurityNotificationWorker.enqueue(user, :mfa_disabled)
        {:ok, %{revoked_sessions: revoked_sessions, session: session}}
      else
        false -> {:error, :reauthentication_required}
        error -> error
      end
    end)
  end

  def regenerate_recovery_codes(user, session, code) do
    with_factor(user, fn factor ->
      with true <- fresh_session?(session, user),
           true <- not is_nil(factor.confirmed_at),
           {:ok, factor} <- verify_locked(factor, code, true) do
        codes = recovery_codes()
        factor |> change(recovery_code_hashes: Enum.map(codes, &hash/1)) |> Repo.update!()
        revoked_sessions = revoke_sessions(user)
        session = issue_session(user, auth_params(session))
        SecurityNotificationWorker.enqueue(user, :recovery_regenerated)
        {:ok, %{recovery_codes: codes, revoked_sessions: revoked_sessions, session: session}}
      else
        false -> {:error, :reauthentication_required}
        error -> error
      end
    end)
  end

  def create_challenge(user, auth) do
    {:ok, token} =
      Accounts.issue_user_credential(user, fn ->
        {token, session} = UserToken.build_session_token(user, auth)
        Repo.insert!(%{session | context: "mfa"})
        {:ok, token}
      end)

    token
  end

  def get_challenge(token) when is_binary(token) do
    Repo.one(
      from session in UserToken,
        join: user in assoc(session, :user),
        where: session.token == ^token and session.context == "mfa" and user.active,
        where: session.inserted_at > ^NaiveDateTime.add(DateTime.to_naive(now()), -300),
        preload: [user: user]
    )
  end

  def get_challenge(_), do: nil

  def delete_challenge(token) do
    Repo.delete_all(from session in UserToken, where: session.token == ^token and session.context == "mfa")
    :ok
  end

  @doc """
  Whether a password or provider sign-in by `user` must pass a second factor
  before it gets a session: when they enrolled an authenticator app, or when
  they have a passkey and one of their organizations requires two-factor
  authentication, so the passkey is asked for at sign-in instead of the
  organization sending them to set up an app.

  A passkey alone does not make every password sign-in ask for it: a
  passkey-only account has no recovery codes, so losing the passkey would lock
  the account.

  `auth` describes the sign-in in progress, as for
  `Tuist.Accounts.generate_user_session_token/2`: a sign-in through the
  provider of an organization that enforces single sign-on already satisfies
  that organization's requirement.
  """
  def challenge_required?(user, auth \\ %{}) do
    enabled?(user) or
      (Environment.email_auth_enabled?() and passkey?(user.id) and
         match?(
           {:mfa_required, _},
           Accounts.mfa_requirement(user, elem(UserToken.build_session_token(user, auth), 1))
         ))
  end

  # `proof` is an authenticator or recovery code, or a function that verifies
  # another factor (a passkey assertion) for the challenged user.
  def complete_challenge(token, proof) when is_binary(token) do
    consume_challenge(token, &verify_proof(&1, proof), &issue_session/2)
  end

  def complete_challenge(_, _), do: {:error, :challenge_expired}

  @doc """
  Ends a challenge without a second factor, for a user who has no
  authenticator app and was asked for a passkey they can't use. The session is
  not MFA-verified, so it can't use organizations that require two-factor
  authentication or change security settings (`fresh_session?/2`): it reaches
  only what a password alone could before. Refused once an app is enrolled.
  """
  def skip_challenge(token) when is_binary(token) do
    consume_challenge(
      token,
      fn user -> if enabled?(user), do: {:error, :factor_required}, else: {:ok, user} end,
      fn user, auth ->
        user |> Accounts.generate_user_session_token(auth) |> Accounts.get_user_session(preload: [:account])
      end
    )
  end

  def skip_challenge(_), do: {:error, :challenge_expired}

  defp consume_challenge(token, verify, issue) do
    transaction(fn ->
      if challenge = get_challenge(token) do
        lock_user(challenge.user_id)
      end

      # The challenge is single-use independently of the TOTP/recovery code.
      case Repo.one(
             from session in UserToken, where: session.token == ^token and session.context == "mfa", lock: "FOR UPDATE"
           ) do
        nil ->
          {:error, :challenge_expired}

        _ ->
          with %UserToken{} = challenge <- get_challenge(token),
               {:ok, _} <- verify.(challenge.user) do
            Repo.delete!(challenge)
            {:ok, issue.(challenge.user, auth_params(challenge))}
          else
            nil -> {:error, :challenge_expired}
            error -> error
          end
      end
    end)
  end

  defp verify_proof(user, verifier) when is_function(verifier, 1), do: verifier.(user)
  defp verify_proof(user, code), do: verify(user, code)

  @doc """
  Confirms that the user of this browser's `session` is still who signed in,
  so they can change security settings without signing out: the session counts
  as fresh (`fresh_session?/2`) for five minutes. `proof` is
  `{:passkey, verifier}` (see `Tuist.Accounts.UserPasskey.challenge_verifier/2`)
  or `{:password, password, code}`, where the code is required when an
  authenticator app is enrolled, as a new sign-in would require it.

  The session's token is replaced, but its creation time and sign-in method
  stay, so neither its absolute lifetime nor the organization SSO it proved is
  extended. A passkey or authenticator code also verifies a second factor now.
  Returns the new session and the live socket of the replaced one.
  """
  def reauthenticate(%User{} = user, %UserToken{token: token}, proof) do
    transaction(fn ->
      locked_user = lock_user(user.id)

      with %UserToken{user_id: user_id} = current when user_id == user.id <-
             Accounts.get_user_session(token) || {:error, :session_expired},
           {:ok, verified_at} <- verify_reauthentication(locked_user, current, proof),
           {:ok, new_token} <-
             Accounts.issue_user_credential(locked_user, fn ->
               new_token = :crypto.strong_rand_bytes(32)

               Repo.insert!(%UserToken{
                 token: new_token,
                 context: "session",
                 user_id: current.user_id,
                 inserted_at: current.inserted_at,
                 last_active_at: now(),
                 auth_provider: current.auth_provider,
                 auth_provider_organization_id: current.auth_provider_organization_id,
                 auth_organization_id: current.auth_organization_id,
                 mfa_verified_at: verified_at,
                 reauthenticated_at: now()
               })

               {:ok, new_token}
             end) do
        Repo.delete!(current)

        {:ok,
         %{
           session: Accounts.get_user_session(new_token, preload: [:account]),
           revoked_sessions: [UserToken.live_socket_id(current)]
         }}
      else
        %UserToken{} -> {:error, :session_expired}
        error -> error
      end
    end)
  end

  defp verify_reauthentication(user, _current, {:passkey, verifier}) do
    with {:ok, _passkey} <- verifier.(user), do: {:ok, now()}
  end

  defp verify_reauthentication(user, current, {:password, password, code}) do
    cond do
      # The confirmation would not make the session fresh (`fresh_session?/2`).
      is_nil(current.mfa_verified_at) and passkey?(user.id) ->
        {:error, :passkey_required}

      not (is_binary(password) and User.valid_password?(user, password)) ->
        {:error, :invalid_password}

      enabled?(user) ->
        with {:ok, _factor} <- verify(user, code), do: {:ok, now()}

      true ->
        {:ok, current.mfa_verified_at}
    end
  end

  @doc """
  Issues a new session for `user` when `token` is this browser's current
  MFA-verified session for the same user, such as a passkey session that an
  organization's SSO sends through its provider. The factor was already proven
  in this browser moments ago, so the new session keeps that verification time
  instead of challenging again. Older verifications are challenged, so an old
  stolen session cookie plus the provider's credentials cannot skip the factor.
  Returns nil when a challenge is still needed.
  """
  def continue_verified_session(user, token, auth) when is_binary(token) do
    transaction(fn ->
      lock_user(user.id)

      # get_user_session also refuses sessions verified before the current factor.
      with %UserToken{user_id: user_id, mfa_verified_at: %DateTime{} = verified_at} when user_id == user.id <-
             Accounts.get_user_session(token),
           true <- DateTime.diff(now(), verified_at) in 0..@verification_carry_over_seconds do
        token = Accounts.generate_user_session_token(user, Map.put(auth, :mfa_verified_at, verified_at))
        Accounts.get_user_session(token, preload: [:account])
      else
        _ -> nil
      end
    end)
  end

  def continue_verified_session(_user, _token, _auth), do: nil

  # Call only while holding the user lock. Proof consumption, factor changes
  # and session creation must commit together, before reset can revoke them.
  @doc false
  def issue_session(user, auth) do
    token = Accounts.generate_user_session_token(user, Map.put(auth, :mfa_verified_at, now()))
    Accounts.get_user_session(token, preload: [:account])
  end

  def auth_params(session) do
    %{
      auth_method: String.to_existing_atom(session.auth_provider),
      provider_organization_id: session.auth_provider_organization_id,
      sso_organization_id: session.auth_organization_id
    }
  end

  defp verify_locked(factor, code, allow_recovery?) do
    current = now()
    window = factor.attempt_window_started_at
    attempts = failed_attempts(factor, current)
    code = if is_binary(code), do: String.trim(code), else: ""

    accepted_time = valid_totp_time(factor, code, current)

    recovery_hash = hash(code)
    recovery? = allow_recovery? and Enum.any?(factor.recovery_code_hashes, &Plug.Crypto.secure_compare(&1, recovery_hash))

    cond do
      attempts >= 5 ->
        {:error, :rate_limited}

      accepted_time || recovery? ->
        changes = %{failed_attempts: 0, attempt_window_started_at: nil}

        changes =
          if accepted_time do
            Map.put(changes, :last_used_at, accepted_time)
          else
            SecurityNotificationWorker.enqueue(%User{id: factor.user_id}, :recovery_used)
            Map.put(changes, :recovery_code_hashes, List.delete(factor.recovery_code_hashes, recovery_hash))
          end

        {:ok, factor |> change(changes) |> Repo.update!()}

      true ->
        factor
        |> change(%{
          failed_attempts: attempts + 1,
          attempt_window_started_at: if(attempts == 0, do: current, else: window)
        })
        |> Repo.update!()

        {:error, :invalid_code}
    end
  end

  defp failed_attempts(%{attempt_window_started_at: nil}, _current), do: 0

  defp failed_attempts(factor, current) do
    if DateTime.diff(current, factor.attempt_window_started_at) < 300, do: factor.failed_attempts, else: 0
  end

  defp valid_totp_time(factor, code, current) do
    Enum.find([current, DateTime.add(current, -30), DateTime.add(current, 30)], fn time ->
      NimbleTOTP.valid?(factor.secret, code, time: time, since: factor.last_used_at)
    end)
  end

  @doc false
  def revoke_sessions(user) do
    sessions = Repo.all(UserToken.by_user_and_contexts_query(user, ["session"]))
    Repo.delete_all(UserToken.by_user_and_contexts_query(user, ["session", "mfa"]))
    Enum.map(sessions, &UserToken.live_socket_id/1)
  end

  defp with_factor(user, fun) do
    transaction(fn ->
      lock_user(user.id)

      case Repo.one(from factor in __MODULE__, where: factor.user_id == ^user.id, lock: "FOR UPDATE") do
        nil -> {:error, :not_enabled}
        factor -> fun.(factor)
      end
    end)
  end

  defp passkey?(user_id), do: Repo.exists?(from(p in UserPasskey, where: p.user_id == ^user_id))

  @doc """
  Emails `user` that a wrong authenticator code followed their correct
  password at `step` (`"mfa_challenge"` or `"reauthentication"`) from `ip`.
  At most one email per user every five minutes, across replicas (see
  `SecurityNotificationWorker.enqueue_wrong_code/3`).
  """
  def notify_wrong_code(user, step, ip), do: SecurityNotificationWorker.enqueue_wrong_code(user, step, ip)

  @doc false
  def lock_user(id), do: Repo.one!(from user in User, where: user.id == ^id, lock: "FOR UPDATE")

  defp transaction(fun) do
    case Repo.transaction(fun) do
      {:ok, result} -> result
      {:error, reason} -> {:error, reason}
    end
  end

  defp recovery_codes, do: Enum.map(1..10, fn _ -> Base.encode32(:crypto.strong_rand_bytes(16), padding: false) end)
  defp hash(value), do: :crypto.hash(:sha256, value)
  defp now, do: DateTime.truncate(Time.utc_now(), :second)
end
