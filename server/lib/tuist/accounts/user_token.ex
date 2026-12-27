defmodule Tuist.Accounts.UserToken do
  @moduledoc """
  A module that represents the user tokens table.
  """
  use Ecto.Schema

  import Ecto.Query

  alias Tuist.Accounts.Organization
  alias Tuist.Accounts.UserToken

  @hash_algorithm :sha256
  @rand_size 32

  # It is very important to keep the reset password token expiry short,
  # since someone with access to the email may take over the account.
  @reset_password_validity_in_minutes 15
  @confirm_validity_in_days 7
  @change_email_validity_in_days 7
  @session_idle_seconds 7 * 24 * 60 * 60
  @session_absolute_seconds 30 * 24 * 60 * 60

  schema "users_tokens" do
    field :token, :binary
    field :context, :string
    field :sent_to, :string
    field :last_active_at, :utc_datetime
    field :auth_provider, :string
    field :auth_provider_organization_id, :string
    field :mfa_verified_at, :utc_datetime
    # See `Tuist.Accounts.UserMFA.reauthenticate/3`.
    field :reauthenticated_at, :utc_datetime
    belongs_to :auth_organization, Organization
    belongs_to :user, Tuist.Accounts.User

    # credo:disable-for-next-line Credo.Checks.TimestampsType
    timestamps(updated_at: false)
  end

  @doc """
  Generates a token that will be stored in a signed place,
  such as session or cookie. As they are signed, those
  tokens do not need to be hashed.

  The reason why we store session tokens in the database, even
  though Phoenix already provides a session cookie, is because
  Phoenix' default session cookies are not persisted, they are
  simply signed and potentially encrypted. This means they are
  valid indefinitely, unless you change the signing/encryption
  salt.

  Therefore, storing them allows individual user
  sessions to be expired. The token system can also be extended
  to store additional data, such as the device used for logging in.
  You could then use this information to display all valid sessions
  and devices in the UI and allow users to explicitly expire any
  session they deem invalid.
  """
  def build_session_token(user, auth \\ %{}) do
    token = :crypto.strong_rand_bytes(@rand_size)
    now = DateTime.truncate(Tuist.Time.utc_now(), :second)

    {token,
     %UserToken{
       token: token,
       context: "session",
       user_id: user.id,
       inserted_at: DateTime.to_naive(now),
       last_active_at: now,
       auth_provider: to_string(Map.get(auth, :auth_method, :password)),
       auth_provider_organization_id: Map.get(auth, :provider_organization_id),
       mfa_verified_at: Map.get(auth, :mfa_verified_at),
       auth_organization_id: Map.get(auth, :sso_organization_id)
     }}
  end

  def session_absolute_seconds, do: @session_absolute_seconds

  def session_expires_at(session) do
    created_at = DateTime.from_naive!(session.inserted_at, "Etc/UTC")
    last_active_at = session.last_active_at || created_at

    Enum.min_by(
      [DateTime.add(created_at, @session_absolute_seconds), DateTime.add(last_active_at, @session_idle_seconds)],
      &DateTime.to_unix/1
    )
  end

  def satisfies_sso?(%UserToken{} = session, organization) do
    session.auth_provider == to_string(organization.sso_provider) and
      is_binary(session.auth_provider_organization_id) and
      session.auth_provider_organization_id == organization.sso_organization_id and
      (organization.sso_provider == :google or session.auth_organization_id == organization.id)
  end

  def satisfies_sso?(_, _), do: false

  @doc """
  Whether the browser `session` meets an organization's two-factor
  requirement (`Tuist.Accounts.Organization.mfa_required?/2`). A session
  passed a second factor when it was signed in with a passkey or completed
  an authenticator-app or passkey challenge. A sign-in through the provider
  of an organization that enforces single sign-on also counts for that
  organization: its identity provider, not Tuist, owns the second factor.
  """
  def satisfies_mfa?(%UserToken{mfa_verified_at: %DateTime{}}, _organization), do: true

  def satisfies_mfa?(%UserToken{} = session, organization),
    do: organization.sso_enforced and satisfies_sso?(session, organization)

  def satisfies_mfa?(_, _), do: false

  def satisfies_policy?(session, organization) do
    (not organization.sso_enforced or satisfies_sso?(session, organization)) and
      (not Organization.mfa_required?(organization) or satisfies_mfa?(session, organization))
  end

  @doc """
  The single sign-on `proof` (a session, or a device code its session
  approved) as claims for the credentials it issues, so refreshing them can
  check the organizations' SSO again. Empty when it proves no SSO sign-in.
  """
  def sso_claims(%{auth_provider: provider, auth_provider_organization_id: provider_organization_id} = proof)
      when is_binary(provider) and is_binary(provider_organization_id) do
    %{
      "sso" => %{
        "provider" => provider,
        "provider_organization_id" => provider_organization_id,
        "organization_id" => proof.auth_organization_id
      }
    }
  end

  def sso_claims(_proof), do: %{}

  @doc """
  The inverse of `sso_claims/1`: what a credential's claims prove, for
  `Tuist.Accounts.sso_requirement/2`. `nil` for credentials issued without
  that proof, including every one issued before credentials carried it.
  """
  def from_sso_claims(%{"sso" => %{"provider" => provider, "provider_organization_id" => provider_organization_id} = sso})
      when is_binary(provider) and is_binary(provider_organization_id) do
    organization_id = sso["organization_id"]

    %UserToken{
      auth_provider: provider,
      auth_provider_organization_id: provider_organization_id,
      auth_organization_id: if(is_integer(organization_id), do: organization_id)
    }
  end

  def from_sso_claims(_claims), do: nil

  def live_socket_id(%UserToken{context: "session", token: token}) do
    live_socket_id(token)
  end

  def live_socket_id(token) when is_binary(token) do
    "users_sessions:#{Base.url_encode64(token)}"
  end

  @doc """
  Checks if the token is valid and returns its underlying lookup query.

  The query returns the user found by the token, if any.

  The token must meet both server-side idle and absolute deadlines.
  Legacy sessions use their creation time, never migration or resumption time.
  """
  def verify_session_token_query(token) do
    query = from session in valid_session_query(token), join: user in assoc(session, :user), select: user
    {:ok, query}
  end

  def valid_session_query(token) do
    from session in valid_session_query(), where: session.token == ^token
  end

  def valid_session_query do
    now = DateTime.truncate(Tuist.Time.utc_now(), :second)
    idle_cutoff = DateTime.add(now, -@session_idle_seconds)
    absolute_cutoff = now |> DateTime.add(-@session_absolute_seconds) |> DateTime.to_naive()
    legacy_idle_cutoff = DateTime.to_naive(idle_cutoff)

    from session in UserToken,
      where: session.context == "session",
      where: session.inserted_at > ^absolute_cutoff,
      where:
        session.last_active_at > ^idle_cutoff or
          (is_nil(session.last_active_at) and session.inserted_at > ^legacy_idle_cutoff)
  end

  @doc """
  Builds a token and its hash to be delivered to the user's email.

  The non-hashed token is sent to the user email while the
  hashed part is stored in the database. The original token cannot be reconstructed,
  which means anyone with read-only access to the database cannot directly use
  the token in the application to gain access. Furthermore, if the user changes
  their email in the system, the tokens sent to the previous email are no longer
  valid.

  Users can easily adapt the existing code to provide other types of delivery methods,
  for example, by phone numbers.
  """
  def build_email_token(user, context) do
    build_hashed_token(user, context, user.email)
  end

  defp build_hashed_token(user, context, sent_to) do
    token = :crypto.strong_rand_bytes(@rand_size)
    hashed_token = :crypto.hash(@hash_algorithm, token)

    {Base.url_encode64(token, padding: false),
     %UserToken{
       token: hashed_token,
       context: context,
       sent_to: sent_to,
       user_id: user.id
     }}
  end

  @doc """
  Checks if the token is valid and returns its underlying lookup query.

  The query returns the user found by the token, if any.

  The given token is valid if it matches its hashed counterpart in the
  database and the user email has not changed. This function also checks
  if the token is being used within a certain period, depending on the
  context. The default contexts supported by this function are either
  "confirm", for account confirmation emails, and "reset_password",
  for resetting the password. For verifying requests to change the email,
  see `verify_change_email_token_query/2`.
  """
  def verify_email_token_query(token, context) do
    case Base.url_decode64(token, padding: false) do
      {:ok, decoded_token} ->
        hashed_token = :crypto.hash(@hash_algorithm, decoded_token)
        minutes = minutes_for_context(context)

        query =
          from token in by_token_and_context_query(hashed_token, context),
            join: user in assoc(token, :user),
            where: token.inserted_at > ago(^minutes, "minute") and token.sent_to == user.email,
            select: user

        {:ok, query}

      :error ->
        :error
    end
  end

  defp minutes_for_context("confirm"), do: @confirm_validity_in_days * 24 * 60
  defp minutes_for_context("reset_password"), do: @reset_password_validity_in_minutes

  @doc """
  Checks if the token is valid and returns its underlying lookup query.

  The query returns the user found by the token, if any.

  This is used to validate requests to change the user
  email. It is different from `verify_email_token_query/2` precisely because
  `verify_email_token_query/2` validates the email has not changed, which is
  the starting point by this function.

  The given token is valid if it matches its hashed counterpart in the
  database and if it has not expired (after @change_email_validity_in_days).
  The context must always start with "change:".
  """
  def verify_change_email_token_query(token, "change:" <> _ = context) do
    case Base.url_decode64(token, padding: false) do
      {:ok, decoded_token} ->
        hashed_token = :crypto.hash(@hash_algorithm, decoded_token)

        query =
          from token in by_token_and_context_query(hashed_token, context),
            where: token.inserted_at > ago(@change_email_validity_in_days, "day")

        {:ok, query}

      :error ->
        :error
    end
  end

  @doc """
  Returns the token struct for the given token value and context.
  """
  def by_token_and_context_query(token, context) do
    from UserToken, where: [token: ^token, context: ^context]
  end

  @doc """
  Gets all tokens for the given user for the given contexts.
  """
  def by_user_and_contexts_query(user, :all) do
    from t in UserToken, where: t.user_id == ^user.id
  end

  def by_user_and_contexts_query(user, [_ | _] = contexts) do
    from t in UserToken, where: t.user_id == ^user.id and t.context in ^contexts
  end
end
