defmodule Tuist.Accounts do
  @moduledoc ~S"""
  A module that provides functions to interact with the accounts in the system.
  """
  import Ecto.Query, only: [from: 2]

  alias Ecto.Changeset
  alias Ecto.Multi
  alias Tuist.Accounts.Account
  alias Tuist.Accounts.AccountCacheEndpoint
  alias Tuist.Accounts.AccountToken
  alias Tuist.Accounts.AccountTokenProject
  alias Tuist.Accounts.AgentAuth
  alias Tuist.Accounts.AgentRegistration
  alias Tuist.Accounts.AmpWorkspaceConnection
  alias Tuist.Accounts.AmpWorkspaceConnections
  alias Tuist.Accounts.Audit
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Accounts.CredentialRevocation
  alias Tuist.Accounts.DeviceCode
  alias Tuist.Accounts.Invitation
  alias Tuist.Accounts.Oauth2Identity
  alias Tuist.Accounts.OIDCTrustPolicies
  alias Tuist.Accounts.OIDCTrustPolicy
  alias Tuist.Accounts.Organization
  alias Tuist.Accounts.OrganizationAIConnection
  alias Tuist.Accounts.OrganizationRole
  alias Tuist.Accounts.OrganizationRoleEvent
  alias Tuist.Accounts.Role
  alias Tuist.Accounts.SSHKeyRequest
  alias Tuist.Accounts.SSOLoginDomainRecheck
  alias Tuist.Accounts.SSOLoginDomainTrust
  alias Tuist.Accounts.SSOLoginDomainVerification
  alias Tuist.Accounts.User
  alias Tuist.Accounts.UserGitHubConnection
  alias Tuist.Accounts.UserMFA
  alias Tuist.Accounts.UserNotifier
  alias Tuist.Accounts.UserRole
  alias Tuist.Accounts.UserSSHKey
  alias Tuist.Accounts.UserToken
  alias Tuist.Accounts.Workers.DeleteAccountArtifactsWorker
  alias Tuist.Accounts.Workers.DeleteAccountRunArtifactsWorker
  alias Tuist.Accounts.Workers.DeliverConfirmationInstructionsWorker
  alias Tuist.Accounts.Workers.EvaluateSignupWorker
  alias Tuist.Accounts.WorkloadAuthorizationGrants
  alias Tuist.Authentication.TokenVerificationCache
  alias Tuist.Authorization
  alias Tuist.Authorization.Permissions
  alias Tuist.Base64
  alias Tuist.Billing
  alias Tuist.Billing.UsagePricing
  alias Tuist.CacheEndpoints
  alias Tuist.CommandEvents
  alias Tuist.Ecto.Utils
  alias Tuist.Environment
  alias Tuist.FeatureFlags
  alias Tuist.Images.RegistryCleanupWorker
  alias Tuist.Kura
  alias Tuist.Kura.Demand
  alias Tuist.Kura.Identity
  alias Tuist.Kura.Origins
  alias Tuist.Kura.Registrations
  alias Tuist.Kura.SelfHostedClient
  alias Tuist.Kura.StableEndpoint
  alias Tuist.Kura.Workers.ProvisionOnDemandWorker
  alias Tuist.Marketing.Attribution
  alias Tuist.OnceEvents.Workers.DeleteDetailsWorker
  alias Tuist.RateLimit
  alias Tuist.Repo
  alias Tuist.Runners.Concurrency, as: RunnerConcurrency
  alias Tuist.Runners.GitLab.Cache, as: GitLabCache
  alias Tuist.Runners.Profiles, as: RunnerProfiles
  alias Tuist.Runners.RemoteBuilds
  alias Tuist.Sandboxes.AgentEnvironment
  alias Tuist.Sandboxes.AmpIntegrations
  alias Tuist.Sandboxes.Archives, as: SandboxArchives
  alias Tuist.Sandboxes.DevinIntegrations
  alias Tuist.Sandboxes.ExposedPort
  alias Tuist.Sandboxes.SimulatorArtifacts
  alias Tuist.ThreatIndicators
  alias Tuist.VCS.GitHubAppInstallation
  alias Tuist.Webhooks.WebhookEndpoint

  require Logger

  @revoked_sessions_key {__MODULE__, :revoked_session_live_socket_ids}

  @reset_password_delivery_cooldown_in_minutes 5
  @confirmation_delivery_cooldown_in_minutes 5
  @last_sign_in_touch_interval_seconds 12 * 60 * 60
  @sso_configuration_attr_keys [
    :sso_provider,
    :sso_organization_id,
    :sso_enforced,
    :sso_default_role,
    :sso_login_domain,
    :sso_login_domain_verification_token,
    :sso_login_domain_verified_at,
    :sso_automatic_enrollment,
    :oauth2_client_id,
    :oauth2_client_authentication_method,
    :oauth2_client_secret,
    :oauth2_encrypted_client_secret,
    :oauth2_authorize_url,
    :oauth2_token_url,
    :oauth2_user_info_url
  ]

  defdelegate list_oidc_trust_policies(account), to: OIDCTrustPolicies, as: :list
  defdelegate create_oidc_trust_policy(account, attrs, actor \\ nil), to: OIDCTrustPolicies, as: :create
  defdelegate delete_oidc_trust_policy(account, policy_id, actor \\ nil), to: OIDCTrustPolicies, as: :delete
  defdelegate oidc_trust_candidates(issuer, account_handle, claims), to: OIDCTrustPolicies, as: :candidates
  defdelegate oidc_account_by_grants(identity), to: OIDCTrustPolicies, as: :account_for_identity

  defdelegate workload_authorization_grant_candidates(issuer, aud_tenant),
    to: OIDCTrustPolicies,
    as: :authorization_grant_candidates

  defdelegate workload_authorization_grant?(assertion), to: WorkloadAuthorizationGrants, as: :authorization_grant?

  defdelegate workload_authorization_grant_tenant(assertion),
    to: WorkloadAuthorizationGrants,
    as: :authorization_grant_tenant

  defdelegate workload_authorization_grant_hints(assertion),
    to: WorkloadAuthorizationGrants,
    as: :authorization_grant_hints

  defdelegate workload_authorization_grant_mcp_resource(), to: WorkloadAuthorizationGrants, as: :mcp_resource

  defdelegate exchange_workload_authorization_grant(assertion, resource, scope),
    to: WorkloadAuthorizationGrants,
    as: :exchange

  defdelegate list_amp_workspace_connections(account), to: AmpWorkspaceConnections, as: :list
  defdelegate create_amp_workspace_connection(account, attrs, actor \\ nil), to: AmpWorkspaceConnections, as: :create

  defdelegate delete_amp_workspace_connection(account, connection_id, actor \\ nil),
    to: AmpWorkspaceConnections,
    as: :delete

  defdelegate amp_workspace_account(workspace_id, project_id, account_handle),
    to: AmpWorkspaceConnections,
    as: :account_for_workspace

  # auth.md agent registration workflow lives in `Tuist.Accounts.AgentAuth`.
  # These delegators keep `Tuist.Accounts` as the single context facade.
  defdelegate agent_registration_scopes(), to: AgentAuth, as: :scopes
  defdelegate agent_auth_poll_interval_seconds(), to: AgentAuth, as: :protocol_poll_interval_seconds
  defdelegate agent_auth_id_jag_max_auth_age_seconds(), to: AgentAuth, as: :id_jag_max_auth_age_seconds
  defdelegate agent_auth_service_jwks(), to: AgentAuth, as: :service_jwks
  defdelegate claimed_agent_registration_user(account_token_id), to: AgentAuth, as: :claimed_user_for_account_token
  defdelegate claimed_protocol_agent_user(registration_id), to: AgentAuth, as: :claimed_user_for_registration
  defdelegate preclaim_anonymous_agent_credential?(subject), to: AgentAuth, as: :preclaim_anonymous_credential?
  defdelegate create_agent_registration(attrs), to: AgentAuth, as: :create_registration
  defdelegate create_protocol_agent_registration(attrs), to: AgentAuth, as: :create_protocol_registration
  defdelegate initiate_protocol_agent_claim(attrs), to: AgentAuth, as: :initiate_protocol_claim
  defdelegate protocol_agent_claim_view(claim_view_token, user), to: AgentAuth, as: :get_protocol_claim_view
  defdelegate confirm_protocol_agent_claim(attrs), to: AgentAuth, as: :confirm_protocol_claim

  defdelegate exchange_protocol_agent_assertion(assertion, audience, resource),
    to: AgentAuth,
    as: :exchange_protocol_assertion

  defdelegate poll_protocol_agent_claim(claim_token, audience), to: AgentAuth, as: :poll_protocol_claim
  defdelegate revoke_protocol_agent_access_token(token), to: AgentAuth, as: :revoke_protocol_access_token
  defdelegate receive_protocol_agent_event(token, audience), to: AgentAuth, as: :receive_protocol_event

  defdelegate revoke_agent_registrations(logout_token, audience),
    to: AgentAuth,
    as: :revoke_registrations

  defdelegate agent_registration_credential_status(claims),
    to: AgentAuth,
    as: :credential_status

  defdelegate resend_agent_registration_claim(attrs), to: AgentAuth, as: :resend_claim
  defdelegate complete_agent_registration_claim(attrs), to: AgentAuth, as: :complete_claim

  defdelegate get_agent_registration_claim_view(claim_view_token),
    to: AgentAuth,
    as: :get_claim_view

  def new_organizations_in_period(start_at, end_at) do
    Repo.all(
      from(o in team_organizations(),
        where: o.created_at >= ^start_at and o.created_at < ^end_at,
        order_by: [asc: o.created_at, asc: o.id],
        preload: [:account]
      )
    )
  end

  def new_users_in_period(start_at, end_at) do
    Repo.all(
      from(u in User,
        where: u.created_at >= ^start_at and u.created_at < ^end_at,
        order_by: [asc: u.created_at, asc: u.id],
        preload: [:account, :signup_evaluation]
      )
    )
  end

  def create_customer_when_absent(%Account{} = account) do
    if is_nil(account.customer_id) do
      customer_id =
        Billing.create_customer(%{
          name: account.name,
          email: account.billing_email
        })

      account
      |> Account.update_customer_id_changeset(%{customer_id: customer_id})
      |> Repo.update!()
    else
      account
    end
  end

  def get_users_count do
    Repo.aggregate(User, :count, :id)
  end

  def get_organizations_count do
    Repo.aggregate(team_organizations(), :count, :id)
  end

  @doc """
  The organizations somebody created, without the one every person gets with
  their account. Growth reports count these; people are counted as users.
  """
  def team_organizations do
    from(o in Organization,
      join: a in Account,
      on: a.organization_id == o.id,
      where: is_nil(a.user_id) and not a.signup_organization
    )
  end

  @doc """
  Given an id, it returns the account associated with it.
  """
  def get_account_by_id(id, opts \\ []) do
    preload = Keyword.get(opts, :preload, [])

    case Repo.get(Account, id) do
      nil -> {:error, :not_found}
      account -> {:ok, Repo.preload(account, preload)}
    end
  end

  def get_account_by_handle(handle) do
    if String.valid?(handle) do
      Repo.one(from(a in Account, where: a.name == ^handle))
    end
  end

  @doc """
  Batch lookup for `get_account_by_handle/1`. Returns a map of
  `handle => account_id` for every handle that resolves, keyed by the handle
  as requested. Handles match regardless of casing, like account names, so a
  handle that differs from the account's only in casing still resolves.
  Handles that don't match an account are absent from the map.

  Use this instead of mapping over `get_account_by_handle/1` to avoid
  the N+1 query pattern when resolving Kura-style handle batches.
  """
  def get_account_ids_by_handles(handles) when is_list(handles) do
    handles = handles |> Enum.filter(&is_binary/1) |> Enum.uniq()

    ids =
      from(a in Account, where: a.name in ^handles, select: {a.name, a.id})
      |> Repo.all()
      |> Map.new(fn {name, id} -> {String.downcase(name), id} end)

    for handle <- handles, {:ok, id} <- [Map.fetch(ids, String.downcase(handle))], into: %{}, do: {handle, id}
  end

  @doc ~S"""
  Given an id, it returns the organization associated with it.

  The id may be an integer or a string of digits; any other value returns
  `{:error, :not_found}` rather than raising, so callers exposed to
  user-controlled input (e.g. the SSO entry point at
  `/users/auth/okta?organization_id=...`) don't crash on malformed values.
  """
  def get_organization_by_id(id, attrs \\ []) do
    preload = Keyword.get(attrs, :preload, [:account])

    with {:ok, id} when not is_nil(id) <- Ecto.Type.cast(:id, id),
         %Organization{} = organization <-
           Repo.one(from(o in Organization, where: o.id == ^id, preload: ^preload)) do
      {:ok, organization}
    else
      _ -> {:error, :not_found}
    end
  end

  def get_organization_by_handle(handle) do
    query =
      from(o in Organization,
        join: a in assoc(o, :account),
        where: a.name == ^handle,
        select: o,
        preload: [:account]
      )

    Repo.one(query)
  end

  def organization_by_sso_credentials(provider, provider_organization_id) do
    query =
      from(o in Organization,
        where: o.sso_provider == ^provider and o.sso_organization_id == ^provider_organization_id,
        preload: [:account]
      )

    Repo.one(query)
  end

  def get_organization_members(%Organization{id: organization_id}) do
    Repo.all(
      from(u in User,
        preload: [:account],
        join: ur in UserRole,
        on: ur.user_id == u.id,
        join: r in Role,
        on: ur.role_id == r.id,
        left_join: a in assoc(u, :account),
        where: r.resource_type == "Organization" and r.resource_id == ^organization_id,
        order_by: [a.name, u.id]
      )
    )
  end

  def list_organization_members_with_role(%Organization{id: organization_id}, opts \\ []) do
    page = Keyword.get(opts, :page, 1)
    page_size = Keyword.get(opts, :page_size, 20)

    query =
      from(u in User,
        join: ur in UserRole,
        on: ur.user_id == u.id,
        join: r in Role,
        on: ur.role_id == r.id,
        left_join: a in assoc(u, :account),
        where: r.resource_type == "Organization" and r.resource_id == ^organization_id
      )

    query =
      case opts |> Keyword.get(:search, "") |> String.trim() do
        "" ->
          query

        search ->
          pattern = "%#{escape_like(search)}%"
          from([u, _ur, _r, a] in query, where: ilike(u.email, ^pattern) or ilike(a.name, ^pattern))
      end

    total_count = Repo.one(from([u, ...] in query, select: count(u.id, :distinct)))

    members =
      Repo.all(
        from([u, _ur, r, a] in query,
          distinct: [asc: a.name, asc: u.id],
          order_by: [asc: a.name, asc: u.id],
          limit: ^page_size,
          offset: ^((page - 1) * page_size),
          preload: [account: a],
          select: [u, r.name]
        )
      )

    {members, total_count}
  end

  defp escape_like(value), do: String.replace(value, ~r/[\\%_]/, "\\\\\\0")

  def get_organization_members(%Organization{id: organization_id} = organization, role) do
    stored_members =
      Repo.all(
        from(user_role in UserRole,
          join: r in Role,
          on: r.resource_type == "Organization" and r.resource_id == ^organization_id,
          join: u in User,
          on: user_role.user_id == u.id,
          on: user_role.role_id == r.id,
          where: r.name == ^Atom.to_string(role) and r.resource_type == "Organization",
          select: u
        )
      )

    # A member SSO enrolled without a role row of their own resolves to the
    # organization's configured enrollment role, the same one
    # `organization_user?/2` and `organization_viewer?/2` answer with, so they
    # are listed under that role and no other. Anyone holding a stored role is
    # already covered by it above, whatever that role is.
    members =
      if sso_default_role(organization) == Atom.to_string(role) do
        stored_members ++ sso_enrolled_members_without_role(organization)
      else
        stored_members
      end

    Repo.preload(members, :account)
  end

  # "Holds no role in this organization" has to be an anti-join rather than a
  # left join tested for nil: a left join over the user's roles produces a
  # non-matching row for every role they hold elsewhere, so a viewer who is also
  # a member of another organization would satisfy `is_nil(r.id)` and be counted
  # under the enrollment role as well as their own.
  #
  # Eligibility is then the same predicate the membership checks apply, so an
  # organization that has automatic enrollment switched off lists nobody here,
  # matching `organization_user?/2` and `organization_viewer?/2` answering false
  # for those identities.
  defp sso_enrolled_members_without_role(%Organization{id: organization_id} = organization) do
    enrollment_allowed? = sso_enrollment_predicate(organization)

    from([u, oauth] in unassigned_sso_users(organization_id),
      join: org in Organization,
      on:
        org.id == ^organization_id and oauth.provider_organization_id == org.sso_organization_id and
          oauth.provider == org.sso_provider
    )
    |> Repo.all()
    |> Enum.filter(&enrollment_allowed?.(&1.email))
  end

  defp unassigned_sso_users(organization_id) do
    stored_role_for_organization =
      from(ur in UserRole,
        join: r in Role,
        on: r.id == ur.role_id,
        where:
          ur.user_id == parent_as(:sso_user).id and r.resource_type == "Organization" and
            r.resource_id == ^organization_id,
        select: 1
      )

    from(u in User,
      as: :sso_user,
      join: oauth in Oauth2Identity,
      on: oauth.user_id == u.id,
      where: not exists(stored_role_for_organization),
      where:
        not exists(
          from(d in "organization_scim_deprovisions",
            where: d.organization_id == ^organization_id and d.user_id == parent_as(:sso_user).id,
            select: 1
          )
        ),
      distinct: u.id,
      select: u
    )
  end

  def get_device_code(code) do
    Repo.get_by(DeviceCode, code: code)
  end

  @device_code_ttl_minutes 5

  def device_code_state(nil), do: :missing

  def device_code_state(%DeviceCode{} = code) do
    cond do
      NaiveDateTime.before?(code.created_at, device_code_cutoff()) -> :expired
      !code.authenticated -> :pending
      is_nil(code.user_id) -> :used
      true -> :approved
    end
  end

  @doc """
  Approves a pending, unexpired device code from the link-based flow for
  `user`. Codes issued with a user code (`create_device_authorization/0`) can
  only be approved by entering that code (`approve_device_code_by_user_code/3`),
  so a link alone cannot approve them.

  Whoever wrote the link knows its code and can poll for it, so the approving
  browser's IP becomes the code's `requester_ip` and only a poll from that IP
  receives the tokens.
  """
  def authenticate_device_code(code, %User{} = user, session \\ nil, approver_ip \\ nil) do
    approve_pending_device_code(
      from(d in DeviceCode, where: d.code == ^code and is_nil(d.user_code)),
      user,
      session,
      requester_ip: approver_ip
    )
  end

  @doc """
  Approves the pending, unexpired device code with the given user code, as a
  person types it (case, spaces and dashes don't matter).
  """
  def approve_device_code_by_user_code(user_code, %User{} = user, session \\ nil) do
    # Bounds how many codes one account can try, so user codes can't be
    # guessed by submitting many of them.
    with {:allow, _count} <-
           RateLimit.hit("device-code:user-code:#{user.id}", limit: 10, window: to_timeout(minute: 5)),
         user_code when is_binary(user_code) <- normalize_user_code(user_code) do
      approve_pending_device_code(from(d in DeviceCode, where: d.user_code == ^user_code), user, session)
    else
      {:deny, _retry_after} -> {:error, :rate_limited}
      nil -> {:error, :not_pending}
    end
  end

  @doc """
  The device code waiting for approval under a user code, or nil, so a link
  carrying a stale or made-up code doesn't offer a one-click approval, and the
  page can tell who started it. It has a per-account limit of its own, so it
  can't be used to guess codes, without spending the attempts approving needs:
  a LiveView page checks once per mount, twice per visit.
  """
  def pending_device_code_by_user_code(user_code, %User{} = user) do
    with {:allow, _count} <-
           RateLimit.hit("device-code:user-code-lookup:#{user.id}", limit: 30, window: to_timeout(minute: 5)),
         user_code when is_binary(user_code) <- normalize_user_code(user_code) do
      Repo.get_by(pending_device_codes(DeviceCode), user_code: user_code)
    else
      _ -> nil
    end
  end

  defp pending_device_codes(query) do
    from(d in query, where: not coalesce(d.authenticated, false) and d.created_at >= ^device_code_cutoff())
  end

  # The single conditional update means a code can only be approved once, so a
  # second approval (by the same or another user) cannot replace the account
  # the code signs in to.
  defp approve_pending_device_code(query, user, session, extra_set \\ []) do
    # Approval is a credential: it lets the code's poll sign in as `user`.
    issue_user_credential(user, fn ->
      query = from(d in pending_device_codes(query), select: d)

      case Repo.update_all(query,
             set:
               [
                 authenticated: true,
                 user_id: user.id,
                 auth_provider: session && session.auth_provider,
                 auth_provider_organization_id: session && session.auth_provider_organization_id,
                 auth_organization_id: session && session.auth_organization_id,
                 updated_at: NaiveDateTime.utc_now()
               ] ++ extra_set
           ) do
        {1, [device_code]} -> {:ok, device_code}
        {0, []} -> {:error, :not_pending}
      end
    end)
  end

  # RFC 8628 §6.1: eight characters from 20 consonants (no vowels, so no words;
  # no digits, so nothing to confuse with letters), shown as `WDJB-MJHT`.
  @user_code_alphabet ~c"BCDFGHJKLMNPQRSTVWXZ"
  @user_code_length 8

  @doc """
  Starts the standard device flow: issues a secret device code for the client
  to poll with and a short user code for the person to type in the browser.
  `requester` holds the `:ip` and `:user_agent` of the request that started it.
  """
  def create_device_authorization(requester \\ %{}) do
    device_code = 32 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)
    user_code = random_user_code()

    %DeviceCode{}
    |> DeviceCode.create_changeset(%{
      code: device_code,
      user_code: user_code,
      requester_ip: requester[:ip],
      requester_user_agent: requester[:user_agent] && String.slice(requester[:user_agent], 0, 255),
      created_at: DateTime.utc_now()
    })
    |> Repo.insert()
    |> case do
      {:ok, device_code} -> {:ok, device_code}
      # A user code still held by an earlier code; draw another.
      {:error, %Changeset{errors: [user_code: _]}} -> create_device_authorization(requester)
    end
  end

  # Bytes of 240 and above are dropped so each of the 20 characters is equally
  # likely (240 is the largest multiple of 20 below 256).
  defp random_user_code(acc \\ "")

  defp random_user_code(acc) when byte_size(acc) >= @user_code_length, do: binary_part(acc, 0, @user_code_length)

  defp random_user_code(acc) do
    chars =
      for <<byte <- :crypto.strong_rand_bytes(@user_code_length)>>, byte < 240,
        into: "",
        do: <<Enum.at(@user_code_alphabet, rem(byte, 20))>>

    random_user_code(acc <> chars)
  end

  def device_code_ttl_seconds, do: @device_code_ttl_minutes * 60

  def format_user_code(<<first::binary-size(4), second::binary-size(4)>>), do: first <> "-" <> second

  def normalize_user_code(user_code) when is_binary(user_code) do
    normalized = user_code |> String.upcase() |> String.replace(~r/[^A-Z]/, "")
    if byte_size(normalized) == @user_code_length, do: normalized
  end

  def normalize_user_code(_user_code), do: nil

  def redeemable_device_codes(user_id) do
    from(d in DeviceCode, where: d.authenticated and d.user_id == ^user_id and d.created_at >= ^device_code_cutoff())
  end

  @doc """
  Marks an approved device code as used, so the tokens it grants are issued
  to exactly one poll. The row is kept, with its user cleared, rather than
  deleted: a deleted code could be created again by opening the same link and
  approved a second time.
  """
  def consume_device_code(%DeviceCode{authenticated: true, user_id: user_id} = code) when not is_nil(user_id) do
    query = from(d in redeemable_device_codes(user_id), where: d.id == ^code.id)

    case Repo.update_all(query,
           set: [
             user_id: nil,
             user_code: nil,
             auth_provider: nil,
             auth_provider_organization_id: nil,
             auth_organization_id: nil,
             updated_at: NaiveDateTime.utc_now()
           ]
         ) do
      {1, _} -> {:ok, code}
      {0, _} -> if device_code_state(code) == :expired, do: {:error, :expired}, else: {:error, :already_used}
    end
  end

  def consume_device_code(%DeviceCode{}), do: {:error, :already_used}

  defp device_code_cutoff do
    Tuist.Time.utc_now() |> DateTime.add(-@device_code_ttl_minutes, :minute) |> DateTime.to_naive()
  end

  def create_device_code(code, attrs \\ []) do
    created_at = Keyword.get(attrs, :created_at, DateTime.utc_now())

    {:ok, device_code} =
      Repo.insert(DeviceCode.create_changeset(%DeviceCode{}, %{code: code, created_at: created_at}))

    device_code
  end

  @doc """
  Given an email address, it returns the user associated with it.

  # Parameters
    - `email` - The email address of the user.

  # Returns
    - `{:ok, user}` - If the user is found.
    - `{:error, :not_found}` - If the user is not found.
  """
  def get_user_by_email(email) do
    case Repo.one(from(u in User, where: u.email == ^email, preload: [:account])) do
      nil -> {:error, :not_found}
      user -> {:ok, user}
    end
  end

  def get_user_by_id(id) do
    Repo.one(from(u in User, where: u.id == ^id, preload: [:account]))
  end

  # A typed reference cannot be mistaken for an account handle, including
  # when a numeric handle matches another member's ID.
  def member_reference(%User{account: %Account{name: name}}), do: name
  def member_reference(%User{id: id, account: nil}), do: "user:#{id}"

  # A surviving organization cannot represent a verified person after detachment.
  # Keep the legacy association when the record has no verified user ID.
  def author_account(%{user_id: id} = account, id), do: account
  def author_account(_, id) when is_integer(id) and id > 0, do: nil
  def author_account(account, _), do: account

  def resolve_member(%Organization{} = organization, "user:" <> value) do
    with {id, ""} when id > 0 and id <= 9_223_372_036_854_775_807 <- Integer.parse(value),
         true <- to_string(id) == value,
         %User{} = member <- get_user_by_id(id),
         true <- belongs_to_organization?(member, organization) do
      member
    else
      _ -> nil
    end
  end

  def resolve_member(%Organization{}, handle) do
    case get_account_by_handle(handle) do
      %Account{user_id: id} when is_integer(id) -> get_user_by_id(id)
      _ -> nil
    end
  end

  def list_users_with_accounts_by_ids(ids) when is_list(ids) do
    Repo.all(from(u in User, where: u.id in ^ids, preload: [:account]))
  end

  def get_oauth2_identity_by_provider_and_id(provider, id_in_provider) do
    Repo.get_by(Oauth2Identity, provider: provider, id_in_provider: to_string(id_in_provider))
  end

  def update_sso_configuration(organization_id, sso_provider, attrs) do
    case get_organization_by_id(organization_id) do
      {:ok, organization} ->
        sso_attrs =
          attrs
          |> normalize_sso_configuration_attr_keys()
          |> drop_sso_login_domain_verification_attrs()
          |> Map.put(:sso_provider, sso_provider)
          |> prepare_sso_login_domain_attrs(organization)
          |> maybe_rename_secret(
            :oauth2_client_secret,
            :oauth2_encrypted_client_secret
          )

        Multi.new()
        |> Multi.update(:organization, sso_configuration_changeset(organization, sso_attrs))
        |> Multi.run(:unlink_claimed_issuer, fn _repo, %{organization: updated_organization} ->
          unlink_identities_of_claimed_issuer(organization, updated_organization)
        end)
        |> Repo.transaction()
        |> case do
          {:ok, %{organization: updated_organization}} -> {:ok, updated_organization}
          {:error, :organization, changeset, _changes} -> {:error, changeset}
        end

      {:error, :not_found} = error ->
        error
    end
  end

  # Okta and custom OAuth2 identities are keyed on the issuer label the
  # organization chose, which names no endpoint it must control. The unique
  # index keeps one organization on a label at a time, but once an organization
  # moves to another label, turns SSO off or is deleted, any organization can
  # save the label with its own endpoints, and every identity linked under it
  # would sign in through that organization's provider for its members.
  #
  # So when an organization takes a label, the identities under it that it
  # could not have linked itself are removed. It keeps those whose email is on
  # its trusted domain, which it could link by email anyway: that is what
  # enrolls users who signed in through the issuer before it was configured.
  # Members whose identity is removed link again through the confirmation a
  # signed-in member gives, and accounts its SCIM created that never signed in
  # link on sign-in.
  defp unlink_identities_of_claimed_issuer(%Organization{} = before, %Organization{} = organization) do
    provider = organization.sso_provider
    issuer = organization.sso_organization_id

    if provider in [:okta, :oauth2] and is_binary(issuer) and
         {before.sso_provider, before.sso_organization_id} != {provider, issuer} do
      untrusted_ids =
        from(i in Oauth2Identity,
          join: u in assoc(i, :user),
          where: i.provider == ^provider and i.provider_organization_id == ^issuer,
          select: {i.id, u.email}
        )
        |> Repo.all()
        |> Enum.reject(fn {_id, email} -> sso_identity_linking_allowed?(organization, email) end)
        |> Enum.map(&elem(&1, 0))

      {count, _} = Repo.delete_all(from(i in Oauth2Identity, where: i.id in ^untrusted_ids))
      {:ok, count}
    else
      {:ok, 0}
    end
  end

  def verify_sso_login_domain(
        %Organization{sso_login_domain: domain, sso_login_domain_verification_token: token} = organization
      )
      when is_binary(domain) and is_binary(token) do
    if SSOLoginDomainVerification.verified?(domain, token),
      do: persist_verified_sso_login_domain(organization.id, domain, token),
      else: {:error, :verification_record_not_found}
  end

  def verify_sso_login_domain(%Organization{}), do: {:error, :login_domain_not_configured}

  def sso_login_domain_record_name(%Organization{sso_login_domain: domain}) when is_binary(domain) do
    SSOLoginDomainVerification.record_name(domain)
  end

  def sso_login_domain_record_name(%Organization{}), do: nil

  def sso_login_domain_record_value(%Organization{sso_login_domain_verification_token: token}) when is_binary(token) do
    SSOLoginDomainVerification.record_value(token)
  end

  def sso_login_domain_record_value(%Organization{}), do: nil

  defdelegate sso_login_domain_trust(organization), to: SSOLoginDomainTrust, as: :trust
  defdelegate sso_login_domain_shared?(organization), to: SSOLoginDomainTrust, as: :shared_domain?

  defdelegate sso_login_domain_expiring?(organization), to: SSOLoginDomainRecheck, as: :expiring?

  defdelegate sso_login_domain_awaiting_record?(organization),
    to: SSOLoginDomainRecheck,
    as: :awaiting_record?

  defdelegate sso_login_domain_days_until_expiry(organization),
    to: SSOLoginDomainRecheck,
    as: :days_until_expiry

  defp persist_verified_sso_login_domain(organization_id, domain, token) do
    Repo.transaction(fn ->
      from(o in Organization,
        where:
          o.id == ^organization_id and o.sso_login_domain == ^domain and
            o.sso_login_domain_verification_token == ^token,
        lock: "FOR UPDATE"
      )
      |> Repo.one()
      |> update_verified_sso_login_domain()
    end)
  end

  defp update_verified_sso_login_domain(nil), do: Repo.rollback(:verification_record_not_found)

  defp update_verified_sso_login_domain(organization) do
    organization
    |> Organization.verify_sso_login_domain_changeset(DateTime.truncate(DateTime.utc_now(), :second))
    |> Repo.update()
    |> case do
      {:ok, organization} -> organization
      {:error, changeset} -> Repo.rollback(changeset)
    end
  end

  defp prepare_sso_login_domain_attrs(attrs, organization) do
    case Map.fetch(attrs, :sso_login_domain) do
      {:ok, login_domain} ->
        domain = normalize_sso_login_domain(login_domain)

        if domain == organization.sso_login_domain do
          Map.put(attrs, :sso_login_domain, domain)
        else
          attrs
          |> Map.put(:sso_login_domain, domain)
          |> Map.put(
            :sso_login_domain_verification_token,
            if(is_nil(domain), do: nil, else: generate_random_string(32))
          )
          |> Map.put(:sso_login_domain_verified_at, nil)
          |> Map.put(:sso_login_domain_last_verified_at, nil)
        end

      :error ->
        attrs
    end
  end

  defp normalize_sso_configuration_attr_keys(attrs) do
    Enum.reduce(@sso_configuration_attr_keys, attrs, fn key, attrs ->
      string_key = Atom.to_string(key)

      case Map.fetch(attrs, string_key) do
        {:ok, value} ->
          attrs
          |> Map.delete(string_key)
          |> Map.put_new(key, value)

        :error ->
          attrs
      end
    end)
  end

  defp drop_sso_login_domain_verification_attrs(attrs) do
    Map.drop(attrs, [
      :sso_login_domain_verification_token,
      :sso_login_domain_verified_at,
      :sso_login_domain_last_verified_at
    ])
  end

  defp normalize_sso_login_domain(nil), do: nil

  defp normalize_sso_login_domain(domain) do
    case domain |> String.trim() |> String.trim_trailing(".") |> String.downcase() do
      "" -> nil
      normalized_domain -> normalized_domain
    end
  end

  defp maybe_rename_secret(attrs, secret_key, encrypted_secret_key) do
    case Map.pop(attrs, secret_key) do
      {nil, attrs} -> attrs
      {secret, attrs} -> Map.put(attrs, encrypted_secret_key, secret)
    end
  end

  defp sso_configuration_changeset(organization, attrs) do
    changeset = Organization.sso_configuration_changeset(organization, attrs, validate_security_policy: false)
    trust = changeset |> Changeset.apply_changes() |> SSOLoginDomainTrust.trust()
    Organization.validate_sso_security_policy(changeset, trust)
  end

  def update_organization(%Organization{} = organization, attrs) do
    attrs =
      attrs
      |> normalize_sso_configuration_attr_keys()
      |> drop_sso_login_domain_verification_attrs()
      |> prepare_sso_login_domain_attrs(organization)

    Multi.new()
    |> Multi.update(:organization, sso_configuration_changeset(organization, attrs))
    |> Multi.run(:unlink_claimed_issuer, fn _repo, %{organization: updated_organization} ->
      unlink_identities_of_claimed_issuer(organization, updated_organization)
    end)
    |> Multi.run(:assign_sso_users, fn _repo, %{organization: updated_organization} ->
      if sso_newly_enabled?(
           organization.sso_provider,
           updated_organization.sso_provider,
           organization.sso_organization_id,
           updated_organization.sso_organization_id
         ) do
        count =
          assign_existing_sso_users_to_organization(
            updated_organization,
            updated_organization.sso_provider,
            updated_organization.sso_organization_id
          )

        {:ok, count}
      else
        {:ok, 0}
      end
    end)
    |> Repo.transaction()
    |> case do
      {:ok, %{organization: updated_organization}} -> {:ok, updated_organization}
      {:error, :organization, changeset, _changes} -> {:error, changeset}
      {:error, :assign_sso_users, reason, _changes} -> {:error, reason}
    end
  end

  @doc """
  Creates an organization with the given attributes.
  """
  def create_organization(attrs, opts \\ []) do
    attrs
    |> create_organization_multi(opts)
    |> Repo.transaction()
    |> case do
      {:ok, %{organization: organization}} ->
        organization = Repo.preload(organization, :account)
        broadcast_organization_memberships_changed(attrs.creator.id)
        flag_threat_indicators(organization.account, nil)

        {:ok, organization}

      {:error, part, changeset, _changes}
      when part in [
             :organization,
             :account,
             :runner_concurrency_limits,
             :default_runner_profile,
             :default_macos_runner_profile
           ] ->
        {:error, changeset}

      {:error, part, changeset, _changes} ->
        Logger.error("Unknown error caught: #{part}, #{inspect(changeset)}")
        {:error, :internal_server_error}
    end
  end

  defp create_organization_multi(%{name: name, creator: %User{id: user_id, email: user_email}}, opts) do
    sso_provider = Keyword.get(opts, :sso_provider)
    sso_organization_id = Keyword.get(opts, :sso_organization_id)
    sso_login_domain = Keyword.get(opts, :sso_login_domain)
    sso_login_domain_verification_token = Keyword.get(opts, :sso_login_domain_verification_token)
    sso_login_domain_verified_at = Keyword.get(opts, :sso_login_domain_verified_at)
    sso_automatic_enrollment = Keyword.get(opts, :sso_automatic_enrollment, false)
    sso_default_role = Keyword.get(opts, :sso_default_role, "user")
    oauth2_client_id = Keyword.get(opts, :oauth2_client_id)
    oauth2_client_secret = Keyword.get(opts, :oauth2_client_secret)
    oauth2_authorize_url = Keyword.get(opts, :oauth2_authorize_url)
    oauth2_token_url = Keyword.get(opts, :oauth2_token_url)
    oauth2_user_info_url = Keyword.get(opts, :oauth2_user_info_url)
    created_at = Keyword.get(opts, :created_at, DateTime.utc_now())

    Multi.new()
    |> Multi.insert(
      :organization,
      Organization.create_changeset(%Organization{}, %{
        sso_provider: sso_provider,
        sso_organization_id: sso_organization_id,
        sso_login_domain: sso_login_domain,
        sso_login_domain_verification_token: sso_login_domain_verification_token,
        sso_login_domain_verified_at: sso_login_domain_verified_at,
        sso_automatic_enrollment: sso_automatic_enrollment,
        sso_default_role: sso_default_role,
        oauth2_client_id: oauth2_client_id,
        oauth2_encrypted_client_secret: oauth2_client_secret,
        oauth2_authorize_url: oauth2_authorize_url,
        oauth2_token_url: oauth2_token_url,
        oauth2_user_info_url: oauth2_user_info_url,
        created_at: created_at
      })
    )
    |> Multi.run(:unlink_claimed_issuer, fn _repo, %{organization: organization} ->
      unlink_identities_of_claimed_issuer(%Organization{}, organization)
    end)
    |> Multi.run(:account, fn repo, %{organization: %{id: organization_id}} ->
      repo.insert(
        Account.create_changeset(%Account{}, %{
          organization_id: organization_id,
          name: name,
          billing_email: user_email,
          customer_id:
            Keyword.get(
              opts,
              :customer_id
            )
        })
      )
    end)
    |> Multi.run(:runner_concurrency_limits, fn _repo, %{account: account} ->
      RunnerConcurrency.create_default_limits(account)
    end)
    |> Multi.run(:default_runner_profile, fn _repo, %{account: account} ->
      RunnerProfiles.create_default_for_account(account)
    end)
    |> Multi.run(:default_macos_runner_profile, fn _repo, %{account: account} ->
      RunnerProfiles.create_default_macos_for_account(account)
    end)
    |> Multi.run(:role, fn repo, %{organization: %{id: organization_id}} ->
      repo.insert(
        Role.create_changeset(
          %Role{},
          %{
            name: "admin",
            resource_type: "Organization",
            resource_id: organization_id
          }
        )
      )
    end)
    |> Multi.run(:user_role, fn repo, %{role: role} ->
      repo.insert(
        UserRole.create_changeset(%UserRole{}, %{
          user_id: user_id,
          role_id: role.id
        })
      )
    end)
    |> Multi.run(:organization_roles, fn repo, %{organization: %{id: organization_id}} ->
      {count, _} = repo.insert_all(OrganizationRole, OrganizationRole.preset_entries(organization_id))
      {:ok, count}
    end)
    |> Multi.run(:role_event, fn _repo, %{organization: organization} ->
      {:ok,
       insert_role_event!(organization, :member_added,
         member_user_id: user_id,
         role: "admin",
         actor: %User{id: user_id},
         source: :organization_created
       )}
    end)
  end

  @doc """
  Turns a personal account into an organization its owner administers.

  The account row stays linked to its owner (`user_id`) and gains the
  organization, so its ID, handle, projects, tokens, subscription and storage
  are untouched, and the owner's sign-ins and attribution, which resolve
  through `user.account`, keep working. The owner administers it until it is
  deleted (`delete_organization!/1`), which leaves them their sign-in.
  """
  def convert_personal_account_to_organization(%Account{id: account_id}) do
    Repo.transaction(fn ->
      case Repo.one(from(a in Account, where: a.id == ^account_id, lock: "FOR UPDATE")) do
        %Account{organization_id: nil, organization_deleted_at: nil, user_id: user_id} = account
        when not is_nil(user_id) ->
          organization = Repo.insert!(%Organization{created_at: account.created_at})
          Repo.insert_all(OrganizationRole, OrganizationRole.preset_entries(organization.id))
          account = account |> Changeset.change(organization_id: organization.id) |> Repo.update!()
          :ok = add_user_to_organization(%User{id: user_id}, organization, role: :admin)
          account

        %Account{} ->
          Repo.rollback(:not_personal_account)

        nil ->
          Repo.rollback(:not_found)
      end
    end)
  end

  @doc """
  Deletes the user and their account. When the account is also an organization
  (`convert_personal_account_to_organization/1`), the organization goes with
  it, so this refuses with `{:error, :organization_has_members}` while other
  people belong to it.
  """
  def delete_user(%User{account: nil} = user), do: delete_identity(user, :internal)

  def delete_user(%User{} = user) do
    case get_account_from_user(user) do
      nil ->
        {:error, :stale_identity}

      account
      when is_struct(user.account, Account) and (user.account.id != account.id or user.account.name != account.name) ->
        {:error, :stale_identity}

      account ->
        organization = account.organization_id && Repo.get!(Organization, account.organization_id)

        # Tearing down Kura cannot be rolled back, so refuse before it runs.
        with :ok <- user_deletable(user, account, organization) do
          destroy_account_kura_servers(account)
          delete_user(user, account, organization)
        end
    end
  end

  # Never infer permission to delete an organization from a request to delete a
  # detached person. Lock memberships in the same order as role changes and
  # recheck the set after locking the person against new grants.
  def delete_identity(%User{account: nil} = user, session, redirecting_transport \\ nil) do
    result =
      Repo.transaction(fn ->
        memberships =
          from(u in UserRole,
            join: r in Role,
            on: u.role_id == r.id,
            join: o in Organization,
            on: o.id == r.resource_id,
            where: u.user_id == ^user.id and r.resource_type == "Organization",
            order_by: o.id,
            select: o.id
          )

        ids = Repo.all(from([_, _, o] in memberships, lock: fragment("FOR NO KEY UPDATE OF ?", o)))
        current = Repo.one(from(u in User, where: u.id == ^user.id, lock: "FOR UPDATE"))

        if !(unchanged_identity?(current, user) && ids == Repo.all(memberships)), do: Repo.rollback(:stale_identity)

        if !(session == :internal or UserMFA.fresh_session?(session, current)), do: Repo.rollback(:sign_in_required)

        if dependent_credentials?(user), do: Repo.rollback(:dependent_credentials)

        Enum.each(ids, &remove_detached_membership(current, &1))

        sockets = revoke_stored_credentials(current)
        {Repo.delete!(current), sockets}
      end)

    case result do
      {:ok, {deleted, sockets}} ->
        disconnect_sessions(sockets, redirecting_transport)
        {:ok, %{delete_user: deleted}}

      error ->
        error
    end
  end

  defp unchanged_identity?(current, user) do
    current && current.email == user.email && current.credentials_revoked_at == user.credentials_revoked_at &&
      is_nil(get_account_from_user(current))
  end

  # Removing a shared token can also remove subscriptions and runner
  # bindings. Require explicit rotation or revocation before deletion.
  defp dependent_credentials?(user) do
    Repo.exists?(from(t in live_account_tokens(), where: t.created_by_user_id == ^user.id)) or
      AgentAuth.dependent_registration?(user.id)
  end

  defp remove_detached_membership(user, organization_id) do
    case remove_user_from_organization(user, %Organization{id: organization_id},
           may_change_admins: true,
           unlink_sso_identity: false
         ) do
      :ok -> :ok
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  @doc """
  Whether anyone other than the user belongs to the organization.
  """
  def organization_shared?(nil, _user), do: false

  def organization_shared?(organization, user) do
    Enum.any?(get_organization_members(organization), &(&1.id != user.id))
  end

  defp delete_user(user, account, organization) do
    Multi.new()
    # Someone may have joined since the first check. Joining writes a role event
    # that references the organization, so it waits for this lock and then fails.
    |> Multi.run(:sole_member, fn _repo, _changes ->
      if organization, do: lock_organization(organization)
      locked = lock_account(account)

      if locked.user_id != user.id or locked.organization_id != account.organization_id or locked.name != account.name do
        {:error, :stale_identity}
      else
        with :ok <- user_deletable(user, account, organization), do: {:ok, true}
      end
    end)
    |> Oban.insert(:delete_account_artifacts, DeleteAccountArtifactsWorker.new_cleanup(account))
    |> Oban.insert(:delete_once_details, fn _ -> DeleteDetailsWorker.for_account(account.id) end)
    |> Oban.insert_all(:cancel_subscriptions, fn _ -> Billing.cancellation_jobs(account) end)
    |> Multi.run(:delete_registry_images, fn repo, _changes ->
      RegistryCleanupWorker.enqueue_for_account(repo, account)
    end)
    |> Multi.run(:delete_command_events, fn _repo, _changes ->
      CommandEvents.delete_account_events(account.id)
      {:ok, :deleted}
    end)
    |> Oban.insert_all(:delete_run_artifacts, fn _ ->
      account |> lock_account() |> DeleteAccountRunArtifactsWorker.new_cleanups()
    end)
    |> Multi.delete(:delete_account, account)
    |> Multi.delete(:delete_user, user)
    |> delete_owned_organization(organization)
    |> Repo.transaction()
    |> case do
      {:error, :sole_member, reason, _changes} ->
        {:error, reason}

      result ->
        {:ok, _} = result
        purge_account_storage(account)
        result
    end
  end

  defp user_deletable(user, account, organization) do
    # Keys in this organization cascade with it. Other organizations
    # must rotate theirs before the creator disappears, even after leaving.
    dependent =
      from(t in live_account_tokens(), where: t.created_by_user_id == ^user.id and t.account_id != ^account.id)

    cond do
      organization_shared?(organization, user) -> {:error, :organization_has_members}
      Repo.exists?(dependent) -> {:error, :dependent_credentials}
      true -> :ok
    end
  end

  defp delete_owned_organization(multi, nil), do: multi

  defp delete_owned_organization(multi, organization) do
    multi
    |> Multi.run(:mark_provisioned_users, fn _repo, _changes -> {:ok, mark_provisioned_users(organization)} end)
    |> Multi.delete(:delete_organization, organization)
  end

  @doc "Deletes the exact organization the caller authorized, rechecking its identity and permissions under lock."
  def delete_workspace(%Account{organization_id: org} = expected, %User{} = actor, action)
      when is_integer(org) and action in [:account_delete, :organization_delete] do
    authorize = fn account ->
      case Repo.one(from(u in User, where: u.id == ^actor.id, lock: "FOR SHARE NOWAIT")) do
        %User{active: true, disabled_at: nil} = current
        when current.credentials_revoked_at == actor.credentials_revoked_at ->
          Authorization.authorize(action, %{current | operator_grant: actor.operator_grant}, account)

        _ ->
          {:error, :forbidden}
      end
    end

    case delete_organization_rows(%Organization{id: org}, expected, authorize) do
      {:ok, _} -> :ok
      {:error, :locked_account, _, _} -> {:error, :forbidden}
    end
  end

  @doc """
  Deletes the organization with its account and everything the account owns.
  A person whose account it is keeps their sign-in, username and authorship
  (`organization_deleted?/1`).
  """
  def delete_organization!(%Organization{} = organization) do
    account = get_account_from_organization(organization)
    {:ok, %{delete_organization: deleted}} = delete_organization_rows(organization, account, fn _ -> :ok end)
    deleted
  end

  defp delete_organization_rows(organization, account, authorize) do
    lock = Multi.run(Multi.new(), :locked_account, fn _, _ -> lock_workspace(organization, account, authorize) end)

    # Tearing down Kura cannot be rolled back, so refuse before it runs.
    with {:ok, _} <- Repo.transaction(lock) do
      destroy_account_kura_servers(account)
      delete_locked_organization(lock, organization, account)
    end
  end

  defp lock_workspace(organization, account, authorize) do
    with %Organization{} <- lock_organization(organization),
         locked = lock_account(account),
         true <-
           locked.user_id == account.user_id and locked.organization_id == organization.id and
             locked.name == account.name,
         :ok <- authorize.(locked) do
      {:ok, locked}
    else
      _ -> {:error, :stale_workspace}
    end
  end

  defp delete_locked_organization(lock, organization, account) do
    result =
      lock
      |> Oban.insert(:delete_account_artifacts, DeleteAccountArtifactsWorker.new_cleanup(account))
      |> Oban.insert(:delete_once_details, fn _ -> DeleteDetailsWorker.for_account(account.id) end)
      |> Oban.insert_all(:cancel_subscriptions, fn _ -> Billing.cancellation_jobs(account) end)
      |> Multi.run(:delete_registry_images, fn repo, _changes ->
        RegistryCleanupWorker.enqueue_for_account(repo, account)
      end)
      |> Multi.run(:mark_provisioned_users, fn _repo, _changes -> {:ok, mark_provisioned_users(organization)} end)
      |> Multi.run(:authorship, fn _repo, _changes ->
        {:ok, if(user?(account), do: detach_authorship(account), else: [])}
      end)
      |> Multi.run(:reserved_handles, fn _repo, _changes -> {:ok, reserved_handles(account)} end)
      |> Oban.insert_all(:delete_run_artifacts, &DeleteAccountRunArtifactsWorker.new_cleanups(&1.locked_account))
      |> Multi.delete(:delete_organization, fn _ -> Repo.get!(Organization, organization.id) end)
      |> Multi.run(:identity, fn _repo, changes ->
        {:ok,
         if(user?(account), do: restore_identity(changes.locked_account, changes.authorship, changes.reserved_handles))}
      end)
      |> Repo.transaction()

    if match?({:ok, _}, result), do: purge_account_storage(account)
    result
  end

  # Read again under the lock, so a rename or a credential revocation that
  # committed since is not undone when the row is put back. Its person is locked
  # first, the order a revocation takes.
  defp lock_account(%Account{id: account_id, user_id: user_id}) do
    if user_id, do: Repo.one!(from(u in User, where: u.id == ^user_id, lock: "FOR UPDATE", select: u.id))
    Repo.one!(from(a in Account, where: a.id == ^account_id, lock: "FOR UPDATE"))
  end

  defp lock_organization(%Organization{id: organization_id}) do
    Repo.one(from(o in Organization, where: o.id == ^organization_id, lock: "FOR UPDATE"))
  end

  # What a person made in other accounts, by the account that made it. Deleting
  # the row would delete or clear these, so they are set aside while it goes.
  @authorship [
    {"previews", :created_by_account_id},
    {"account_tokens", :created_by_account_id},
    {"artifact_publications", :created_by_account_id},
    {"snapshot_commits", :approved_by_account_id},
    {"snapshot_commits", :rejected_by_account_id},
    {"snapshot_builds", :approved_by_account_id},
    {"snapshot_builds", :rejected_by_account_id}
  ]

  defp detach_authorship(%Account{id: account_id}) do
    for {table, column} <- @authorship do
      {_count, ids} =
        Repo.update_all(from(r in table, where: field(r, ^column) == ^account_id, select: r.id), set: [{column, nil}])

      {table, column, ids}
    end
  end

  defp reserved_handles(%Account{id: account_id}) do
    Repo.all(
      from(r in "account_handle_reservations",
        where: r.account_id == ^account_id,
        select: %{
          name: r.name,
          account_id: r.account_id,
          inserted_at: r.inserted_at,
          client_url_expires_at: r.client_url_expires_at
        }
      )
    )
  end

  # The organization took the account row and everything it owned. The person
  # keeps the row's ID and handle: "ran by" history, the tokens apps hold for
  # them, and their username refer to it. Cleanup of the deleted organization
  # still runs by this ID, so the row never owns anything again.
  defp restore_identity(%Account{} = account, authorship, reserved_handles) do
    identity =
      Repo.insert!(%Account{
        id: account.id,
        name: account.name,
        user_id: account.user_id,
        billing_email: account.billing_email,
        created_at: account.created_at,
        credentials_revoked_at: account.credentials_revoked_at,
        organization_deleted_at: DateTime.utc_now(:second)
      })

    # Inserting the row reserves its current handle. The retired ones stay
    # reserved too, so nobody can take over links to the person's old name.
    Repo.insert_all("account_handle_reservations", reserved_handles, on_conflict: :nothing)

    for {table, column, ids} <- authorship do
      Repo.update_all(from(r in table, where: r.id in ^ids), set: [{column, account.id}])
    end

    identity
  end

  # Deleting the organization clears `provisioned_by_organization_id` on the
  # accounts its SCIM created, but not what it could set up on them, so the
  # unclaimed ones are marked until their address is proved
  # (`unclaimed_scim_account?/1`). Members on its trusted login domain keep
  # their access, as while it existed. The row lock makes a concurrent SCIM
  # create finish first or fail.
  defp mark_provisioned_users(%Organization{id: organization_id} = organization) do
    organization = lock_organization(organization)

    unproven =
      from(u in User, where: u.provisioned_by_organization_id == ^organization_id and is_nil(u.email_verified_at))

    untrusted =
      if organization && SSOLoginDomainTrust.trusted?(organization) do
        domain = organization.sso_login_domain
        # A rename may have marked one, which only the organization's trust offset.
        trusted = from(u in unproven, where: fragment("split_part(?, '@', 2)", u.email) == ^domain)
        Repo.update_all(trusted, set: [scim_address_unproven: false])
        from(u in unproven, where: fragment("split_part(?, '@', 2)", u.email) != ^domain)
      else
        unproven
      end

    claimed = from(i in Oauth2Identity, where: i.provider in [:github, :google, :apple], select: i.user_id)
    Repo.update_all(from(u in untrusted, where: u.id not in subquery(claimed)), set: [scim_address_unproven: true])
  end

  def find_or_create_user_from_oauth2(
        %{provider: provider, uid: id_in_provider, info: %{email: email}} = auth,
        opts \\ []
      ) do
    oauth2_identity = get_oauth2_identity_by_provider_and_id(provider, id_in_provider)

    provider_organization_id =
      case provider do
        # Google hosted domain. See more at https://developers.google.com/identity/openid-connect/openid-connect#an-id-tokens-payload
        :google ->
          auth.extra.raw_info.user["hd"]

        :github ->
          nil

        :apple ->
          nil

        provider when provider in [:okta, :oauth2] ->
          auth.extra.raw_info[:provider_organization_id] ||
            auth.extra.raw_info["provider_organization_id"]
      end

    if oauth2_identity do
      if oauth2_identity.provider_organization_id != provider_organization_id do
        oauth2_identity
        |> Changeset.change(provider_organization_id: provider_organization_id)
        |> Repo.update!()
      end

      oauth2_identity.user_id
      |> get_user_by_id()
      |> Repo.preload(Keyword.get(opts, :preload, [:account]))
    else
      link_or_create_oauth2_user(
        %{
          provider: provider,
          id_in_provider: id_in_provider,
          email: email,
          provider_organization_id: provider_organization_id,
          organization_id: Keyword.get(opts, :sso_organization_id)
        },
        opts
      )
    end
  end

  defp link_or_create_oauth2_user(attrs, opts) do
    case create_oauth2_identity(attrs) do
      {:ok, oauth2_identity} ->
        user =
          oauth2_identity.user_id
          |> get_user_by_id()
          |> Repo.preload(Keyword.get(opts, :preload, [:account]))

        # Add SSO user to their organization with default :user role
        assign_sso_user_to_organization(user, attrs.provider, attrs.provider_organization_id)

        user

      {:error, reason} = error when reason in [:email_not_proven, :sso_issuer_released] ->
        error
    end
  end

  @doc """
  Links an OAuth identity to an existing user.
  Used when a user signs in with OAuth using an email that already exists.

  The identity is a sign-in credential, so it is linked through
  `issue_user_credential/2`: a link can't outlive a mailbox proof that ends the
  account's organization identities, and returns
  `{:error, :credentials_revoked}` once one did.

  An Okta or custom OAuth 2.0 identity also takes the `:organization_id` whose
  single sign-on the user signed in through, and returns
  `{:error, :sso_issuer_released}` unless that organization still holds the
  issuer (`:provider_organization_id`).
  """
  def link_oauth_identity_to_user(%User{id: user_id} = user, attrs) do
    issue_user_credential(user, fn ->
      with :ok <- hold_sso_issuer(attrs) do
        insert_oauth_identity(user, user_id, attrs)
      end
    end)
  end

  defp insert_oauth_identity(user, user_id, attrs) do
    # A savepoint keeps a duplicate from aborting the transaction, so the
    # identity a concurrent sign-in linked can be looked up instead.
    case Repo.insert(oauth2_identity_changeset(user, attrs), mode: :savepoint) do
      {:ok, oauth_identity} ->
        assign_sso_user_to_organization(user, attrs.provider, attrs[:provider_organization_id])
        {:ok, oauth_identity}

      {:error, %Changeset{}} = error ->
        case get_oauth2_identity(
               attrs.provider,
               attrs.id_in_provider,
               attrs[:provider_organization_id]
             ) do
          {:ok, %Oauth2Identity{user_id: ^user_id} = oauth_identity} ->
            assign_sso_user_to_organization(user, attrs.provider, attrs[:provider_organization_id])
            {:ok, oauth_identity}

          _ ->
            error
        end
    end
  end

  # Okta and custom OAuth 2.0 identities are keyed on the issuer label the
  # organization saved, which any other organization can save once this one
  # moves to another label, turns SSO off or is deleted. A sign-in that started
  # through the organization can finish after that, so the link must still be
  # the organization's to make: it takes the organization's row lock and
  # requires the organization to hold the label. A release then waits for the
  # link to commit, and the claim that follows unlinks it like any other
  # identity under the label (`unlink_identities_of_claimed_issuer/2`).
  defp hold_sso_issuer(%{provider: provider} = attrs) when provider in [:okta, :oauth2] do
    organization_id = attrs[:organization_id]
    issuer = attrs[:provider_organization_id]

    held? =
      not is_nil(organization_id) and is_binary(issuer) and
        Repo.one(
          from(o in Organization,
            where: o.id == ^organization_id and o.sso_provider == ^provider and o.sso_organization_id == ^issuer,
            select: o.id,
            lock: "FOR SHARE"
          )
        ) != nil

    if held?, do: :ok, else: {:error, :sso_issuer_released}
  end

  defp hold_sso_issuer(_attrs), do: :ok

  @doc """
  Links an OAuth identity to the existing user whose email the provider
  reported, for a sign-in that is not already linked. Every sign-in path that
  matches an account by provider email goes through here.

  An unconfirmed account's email was never proven, so whoever registered it
  may not own the address, while the provider's sign-in does prove it. The
  link therefore claims the account: it is confirmed, and the password it was
  registered with and its outstanding email tokens are voided, so the
  registrant cannot sign in once the account is confirmed. An unconfirmed
  account cannot sign in, so it holds no sessions or other credentials.

  Without email confirmation, registration confirms an account on the spot,
  so its email proves nothing and its registrant may already hold sessions,
  MFA factors and tokens. A global provider (GitHub, Google, Apple) then links
  only to an account a global provider already proved the email of, and
  returns `{:error, :email_not_proven}` otherwise. Custom providers link by
  domain trust or SCIM provenance, which their callers check.

  A global provider's sign-in also records the mailbox proof
  (`record_mailbox_proof/1`), which on an account that could become an
  operator ends the credentials set up before it. Returns
  `{:error, :email_changed}` when the account's address changed since `user`
  was read, or, for a custom provider and an account SCIM created, when its
  password did: the caller trusted the provider for the account as it read it,
  and an owner who claimed the account meanwhile changed or cleared the password.
  """
  def link_oauth_identity_by_email(%User{} = user, attrs) do
    result =
      Repo.transaction(fn ->
        # The lock orders concurrent sign-ins for the same account: the later
        # one sees the account confirmed and links without claiming it again,
        # so it cannot void the session the earlier one just issued. It also
        # keeps a SCIM rename from landing between the email match and the link.
        # The issuer is held first, in the order an organization's update takes
        # its row and then its members', so the two cannot deadlock.
        with {:error, reason} <- hold_sso_issuer(attrs), do: Repo.rollback(reason)
        locked = Repo.one!(from(u in User, where: u.id == ^user.id, lock: "FOR UPDATE"))

        cond do
          locked.email != user.email or claimed_since_read?(locked, user, attrs.provider) ->
            Repo.rollback(:email_changed)

          not is_nil(locked.confirmed_at) and not email_proven_for_provider_link?(locked, attrs.provider) ->
            Repo.rollback(:email_not_proven)

          true ->
            {:ok, locked} = prove_mailbox_by_link(locked, attrs)

            case link_oauth_identity_to_user(locked, attrs) do
              {:ok, oauth_identity} -> oauth_identity
              {:error, reason} -> Repo.rollback(reason)
            end
        end
      end)

    disconnect_revoked_sessions()
    result
  end

  defp claimed_since_read?(locked, user, provider) do
    provider in [:okta, :oauth2] and not is_nil(locked.provisioned_by_organization_id) and
      locked.encrypted_password != user.encrypted_password
  end

  # A global provider's sign-in proves the address. Any provider's sign-in
  # claims an unconfirmed account, whose email nobody proved, without
  # recording a proof.
  defp prove_mailbox_by_link(user, %{provider: provider} = attrs) do
    cond do
      instance_email_provider?(provider) -> prove_mailbox(user, records_mailbox_proof?(user), attrs)
      is_nil(user.confirmed_at) -> prove_mailbox(user, false, attrs)
      true -> {:ok, user}
    end
  end

  defp email_proven_for_provider_link?(_user, provider) when provider in [:okta, :oauth2], do: true

  defp email_proven_for_provider_link?(%User{id: user_id}, _provider) do
    not Environment.skip_email_confirmation?() or
      Repo.exists?(from(o in Oauth2Identity, where: o.user_id == ^user_id and o.provider in [:github, :google, :apple]))
  end

  defp oauth2_identity_changeset(%User{id: user_id}, attrs) do
    Oauth2Identity.create_changeset(%Oauth2Identity{}, %{
      provider: attrs.provider,
      id_in_provider: to_string(attrs.id_in_provider),
      user_id: user_id,
      provider_organization_id: attrs[:provider_organization_id]
    })
  end

  @doc """
  Gets an OAuth2 identity by provider and id, preloading the user and account.
  Used to determine if a user signing in via OAuth is new or existing.

  For per-issuer providers (`:okta`, `:oauth2`) the caller MUST pass the
  `provider_organization_id` that identifies the issuer. OIDC `sub` is only
  unique within a single issuer, so looking up without the issuer across these
  providers would allow cross-tenant account takeover — two different
  customer-configured IdPs can legally return the same `sub`. Passing `nil`
  for a per-issuer provider returns `{:error, :not_found}` on purpose, as a
  safer default: a buggy caller causes a loud login failure instead of a
  silent authentication as the wrong user.

  For global providers (`:github`, `:google`, `:apple`) the `sub` is globally
  unique and `provider_organization_id` is ignored.

  Returns `{:ok, identity}` if found, `{:error, :not_found}` otherwise.
  """
  def get_oauth2_identity(provider, id_in_provider, provider_organization_id \\ nil)

  def get_oauth2_identity(provider, _id_in_provider, provider_organization_id)
      when provider in [:okta, :oauth2] and (is_nil(provider_organization_id) or provider_organization_id == "") do
    {:error, :not_found}
  end

  def get_oauth2_identity(provider, id_in_provider, provider_organization_id) do
    # One query, so the user is as it was while the identity was linked: a
    # sign-in with it is refused once a mailbox proof revoked the identity.
    query =
      from(o in Oauth2Identity,
        join: u in assoc(o, :user),
        left_join: a in assoc(u, :account),
        where: o.provider == ^provider and o.id_in_provider == ^to_string(id_in_provider),
        preload: [user: {u, account: a}]
      )

    query =
      if provider in [:okta, :oauth2] do
        from(o in query, where: o.provider_organization_id == ^provider_organization_id)
      else
        query
      end

    case Repo.one(query) do
      nil -> {:error, :not_found}
      identity -> {:ok, identity}
    end
  end

  @doc """
  Extracts the provider organization ID from an OAuth auth struct.
  Used during OAuth sign-up to store the SSO organization info.
  """
  def extract_provider_organization_id(auth) do
    case auth.provider do
      :google ->
        auth.extra.raw_info.user["hd"]

      :github ->
        nil

      :apple ->
        nil

      provider when provider in [:okta, :oauth2] ->
        auth.extra.raw_info[:provider_organization_id] ||
          auth.extra.raw_info["provider_organization_id"]
    end
  end

  @doc """
  Creates a user from pending OAuth sign-up data with a specific username.
  Used after the user selects their username during OAuth sign-up flow.
  """
  def create_user_from_pending_oauth(oauth_data, username, opts \\ []) do
    oauth2_attrs = %{
      provider: String.to_existing_atom(oauth_data["provider"]),
      id_in_provider: oauth_data["uid"],
      provider_organization_id: oauth_data["provider_organization_id"],
      organization_id: oauth_data["sso_organization_id"]
    }

    case create_user(oauth_data["email"],
           password: generate_random_string(16),
           handle: username,
           oauth2_identity: oauth2_attrs,
           email_verified_at: oauth_email_verified_at(oauth2_attrs.provider),
           attribution: Keyword.get(opts, :attribution)
         ) do
      {:ok, user} ->
        assign_sso_user_to_organization(
          user,
          String.to_existing_atom(oauth_data["provider"]),
          oauth_data["provider_organization_id"]
        )

        {:ok, user}

      error ->
        error
    end
  end

  @doc """
  Has Stripe Radar score the sign-up of `user` in the background
  (`Tuist.Accounts.Workers.EvaluateSignupWorker`). `client` holds the browser's
  `radar_session` or, when it gave none, the `session_error` that says why with
  the `ip` and `user_agent` to score instead.
  """
  def evaluate_signup(%User{id: user_id}, client) do
    client
    |> Map.put(:user_id, user_id)
    |> EvaluateSignupWorker.new()
    |> Oban.insert()
  end

  def find_oauth2_identity(%{user: %{id: user_id}, provider: provider}, opts \\ []) do
    provider_organization_id = Keyword.get(opts, :provider_organization_id)

    if is_nil(provider_organization_id) do
      Repo.get_by(Oauth2Identity, user_id: user_id, provider: provider)
    else
      Repo.get_by(Oauth2Identity,
        user_id: user_id,
        provider: provider,
        provider_organization_id: provider_organization_id
      )
    end
  end

  @doc """
  Creates a user with the given attributes and their account, an organization
  they administer (`convert_personal_account_to_organization/1`).
  """
  # New users get no legacy CLI token: CLI sign-ins, account tokens and OIDC
  # replace it, and it was never shown to anyone. `token:` sets one, for tests
  # of users that still have one.
  def create_user(email, opts \\ []) do
    token = Keyword.get(opts, :token)

    password = Keyword.get(opts, :password, "")
    confirmed_at = Keyword.get(opts, :confirmed_at, default_confirmed_at())
    oauth2_identity = Keyword.get(opts, :oauth2_identity, nil)
    created_at = Keyword.get(opts, :created_at, DateTime.utc_now())

    multi =
      Multi.new()
      |> Multi.insert(
        :user,
        User.create_user_changeset(%User{}, %{
          email: email,
          token: token,
          password: password,
          confirmed_at: confirmed_at,
          created_at: created_at,
          provisioned_by_organization_id: Keyword.get(opts, :provisioned_by_organization_id),
          email_verified_at: Keyword.get(opts, :email_verified_at)
        })
      )
      |> Multi.run(:account, fn repo, %{user: %{id: user_id, email: email}} ->
        insert_user_account(
          repo,
          %{
            user_id: user_id,
            current_month_remote_cache_hits_count_updated_at:
              Keyword.get(opts, :current_month_remote_cache_hits_count_updated_at),
            customer_id: Keyword.get(opts, :customer_id),
            billing_email: email
          },
          email,
          opts
        )
      end)
      |> Multi.run(:runner_concurrency_limits, fn _repo, %{account: account} ->
        RunnerConcurrency.create_default_limits(account)
      end)
      |> Multi.run(:default_runner_profile, fn _repo, %{account: account} ->
        RunnerProfiles.create_default_for_account(account)
      end)
      |> Multi.run(:default_macos_runner_profile, fn _repo, %{account: account} ->
        RunnerProfiles.create_default_macos_for_account(account)
      end)
      |> Multi.run(:organization, fn _repo, %{account: account} ->
        convert_personal_account_to_organization(account)
      end)
      |> insert_signup_attribution(Keyword.get(opts, :attribution))

    user_account =
      if is_nil(oauth2_identity) do
        Repo.transaction(multi)
      else
        multi
        |> Multi.run(:sso_issuer, fn _repo, _changes ->
          with :ok <- hold_sso_issuer(oauth2_identity), do: {:ok, nil}
        end)
        |> Multi.run(:oauth2_identity, fn repo, %{user: %{id: user_id}} ->
          repo.insert(
            Oauth2Identity.create_changeset(%Oauth2Identity{}, %{
              provider: oauth2_identity.provider,
              id_in_provider: to_string(oauth2_identity.id_in_provider),
              provider_organization_id: oauth2_identity.provider_organization_id,
              user_id: user_id
            })
          )
        end)
        |> Repo.transaction()
      end

    case user_account do
      {:ok, %{user: user, organization: workspace}} ->
        user = Repo.preload(user, :account)
        Tuist.Analytics.user_create(user)
        Attribution.record_signup(Keyword.get(opts, :attribution))
        flag_threat_indicators(workspace, user.email)

        {:ok, user}

      {:error, :account, :account_handle_taken, _} ->
        {:error, :account_handle_taken}

      {:error, :sso_issuer, reason, _} ->
        {:error, reason}

      {:error, :account, %Changeset{} = changeset, _} ->
        {:error, Utils.errors_on(changeset)}

      {:error, :user, %Changeset{} = changeset, _} ->
        if Utils.unique_error?(changeset, :email) do
          {:error, :email_taken}
        else
          {:error, changeset}
        end

      {:error, step, reason, _}
      when step in [:runner_concurrency_limits, :default_runner_profile, :default_macos_runner_profile] ->
        Logger.error("create_user: account bootstrap insert failed (#{step}): #{inspect(reason)}")
        {:error, :internal_server_error}
    end
  end

  defp insert_signup_attribution(multi, attribution) when is_map(attribution) do
    Multi.run(multi, :signup_attribution, fn repo, %{user: %{id: user_id}} ->
      # Attribution is best effort: a malformed one must not fail the sign-up.
      case user_id |> Attribution.signup_changeset(attribution) |> repo.insert() do
        {:ok, signup_attribution} -> {:ok, signup_attribution}
        {:error, %Changeset{}} -> {:ok, nil}
      end
    end)
  end

  defp insert_signup_attribution(multi, _attribution), do: multi

  defp user_handle(email, opts) do
    suffix = Keyword.get(opts, :suffix, "")

    handle =
      Keyword.get(
        opts,
        :handle
      ) ||
        (email
         |> String.split("@")
         |> List.first()
         |> String.replace(".", "-")
         |> String.replace("_", "-")
         |> String.replace(~r/[^a-zA-Z0-9-]/, "")
         |> String.trim("-")
         |> String.downcase()) <> suffix

    if not Keyword.has_key?(opts, :handle) and StableEndpoint.reserved_handle?(handle) do
      {handle <> "1", Keyword.put(opts, :suffix, "1")}
    else
      {handle, opts}
    end
  end

  # ARTEX-style throw-away sign-ups (i3694canary, pentestprobe-1d2bf9). Flagged
  # for review, not refused: a name alone is too weak a signal to block on.
  defp flag_threat_indicators(%Account{id: id, name: handle}, email) do
    ThreatIndicators.observed(
      [ThreatIndicators.name_indicator(handle), ThreatIndicators.email_indicator(email)],
      threat_subject: "account:#{id}"
    )
  end

  # Tries the next numeric suffix when an email-derived handle is taken. Each
  # attempt runs in a savepoint: a failed insert would otherwise abort the
  # transaction, including one the caller wraps around `create_user/2`, such as
  # SCIM provisioning, and every later attempt in it would raise.
  defp insert_user_account(repo, attrs, email, opts) do
    {handle, opts} = user_handle(email, opts)
    changeset = Account.create_changeset(%Account{}, Map.put(attrs, :name, handle))

    with {:error, changeset} <- repo.insert(changeset, mode: :savepoint) do
      attempt = Keyword.get(opts, :attempt, 0)

      cond do
        not Utils.unique_error?(changeset, :name) ->
          {:error, changeset}

        Keyword.has_key?(opts, :handle) or attempt >= 20 ->
          {:error, :account_handle_taken}

        true ->
          suffix = Keyword.get(opts, :suffix, "")
          next_suffix = if suffix == "", do: 1, else: String.to_integer(suffix) + 1

          opts =
            opts
            |> Keyword.put(:attempt, attempt + 1)
            |> Keyword.put(:suffix, "#{next_suffix}")

          insert_user_account(repo, attrs, email, opts)
      end
    end
  end

  def update_account_current_month_usage(account_id, usage, opts \\ []) do
    %Account{id: account_id}
    |> Account.billing_changeset(%{
      current_month_cache_egress_megabytes: Map.get(usage, :cache_egress_megabytes, 0),
      current_month_cache_requests: Map.get(usage, :cache_requests, 0),
      current_month_remote_cache_hits_count_updated_at: Keyword.get(opts, :updated_at, NaiveDateTime.utc_now())
    })
    |> Repo.update!()
  end

  @doc """
  The account's metered cache egress and requests since its free tier last
  started counting, which gate an Air account.
  """
  def account_month_usage(account_id, date \\ DateTime.utc_now()) do
    counted_from = Account |> Repo.get!(account_id) |> CommandEvents.usage_counted_from(date)
    cache = UsagePricing.metered_cache_usage(account_id, counted_from, date)

    %{cache_egress_megabytes: cache.egress_megabytes, cache_requests: cache.requests}
  end

  def list_accounts_with_usage_not_updated_today(attrs \\ %{}) do
    start_of_today = Timex.beginning_of_day(DateTime.utc_now())

    query =
      from(a in Account,
        where:
          is_nil(a.current_month_remote_cache_hits_count_updated_at) or
            a.current_month_remote_cache_hits_count_updated_at < ^start_of_today
      )

    Flop.validate_and_run!(query, attrs, for: Account)
  end

  @doc """
  Returns a paginated list of accounts. Accepts any Flop params (`page`,
  `page_size`, `filters`, `order_by`, ...). Use the `:search` custom filter
  for a handle substring match — see `Account.search_filter/3`. Callers are
  expected to preload associations they need.
  """
  def list_accounts(attrs \\ %{}) do
    base_query = from(a in Account, order_by: [asc: a.name])
    Flop.validate_and_run!(base_query, attrs, for: Account)
  end

  def list_billable_customers do
    Repo.all(
      from(a in Account,
        where: not is_nil(a.customer_id),
        select: a.customer_id
      )
    )
  end

  defp create_oauth2_identity(%{provider: provider, email: email} = attrs) do
    identity_attrs = Map.take(attrs, [:provider, :id_in_provider, :provider_organization_id, :organization_id])

    case get_user_by_email(email) do
      {:ok, user} ->
        case link_oauth_identity_by_email(user, identity_attrs) do
          {:ok, oauth2_identity} -> {:ok, oauth2_identity}
          {:error, reason} = error when reason in [:email_not_proven, :sso_issuer_released] -> error
        end

      {:error, :not_found} ->
        with %User{} = user <- create_oauth2_user(email, identity_attrs) do
          {:ok, find_oauth2_identity(%{user: user, provider: provider})}
        end
    end
  end

  defp oauth_email_verified_at(provider) do
    if instance_email_provider?(provider), do: DateTime.truncate(DateTime.utc_now(), :second)
  end

  defp create_oauth2_user(email, %{provider: provider} = identity_attrs) do
    oauth2_attrs = Map.update!(identity_attrs, :id_in_provider, &to_string/1)

    # The provider has already verified the email, so an OAuth sign-in is itself
    # proof of ownership. Confirming keeps these accounts out of the email
    # confirmation gate they cannot otherwise satisfy (they have no password and
    # no way to request a confirmation email).
    case create_user(email,
           password: generate_random_string(16),
           confirmed_at: NaiveDateTime.utc_now(),
           oauth2_identity: oauth2_attrs,
           email_verified_at: oauth_email_verified_at(provider)
         ) do
      {:ok, user} ->
        user

      {:error, :sso_issuer_released} = error ->
        error

      {:error, %{name: _name_error}} ->
        # If name has an error (reserved, taken, etc), retry with a random suffix
        case create_user(email,
               password: generate_random_string(16),
               confirmed_at: NaiveDateTime.utc_now(),
               suffix: "-#{:rand.uniform(9999)}",
               oauth2_identity: oauth2_attrs,
               email_verified_at: oauth_email_verified_at(provider)
             ) do
          {:ok, user} -> user
          {:error, :sso_issuer_released} = error -> error
        end

      error ->
        raise "Unexpected result from create_user/2 while creating OAuth2 user: #{inspect(error)}"
    end
  end

  defp assign_sso_user_to_organization(user, provider, provider_organization_id)
       when not is_nil(provider_organization_id) do
    organization = organization_by_sso_credentials(provider, provider_organization_id)

    if organization &&
         (not is_nil(get_user_role_in_organization(user, organization)) ||
            sso_automatically_enrolls?(organization, user)) do
      # The organization's configured enrollment role, `user` unless it was
      # changed. It only applies to members with no role row yet:
      # `add_user_to_organization/3` is a no-op once a role exists, so a role an
      # admin set by hand survives the member's next login.
      add_user_to_organization(user, organization, role: sso_enrollment_role(organization), automatic: true)
    end
  end

  defp assign_sso_user_to_organization(_user, _provider, nil), do: :ok

  defp sso_newly_enabled?(old_provider, new_provider, old_org_id, new_org_id) do
    is_nil(old_provider) and not is_nil(new_provider) and
      is_nil(old_org_id) and not is_nil(new_org_id)
  end

  @doc """
  Finds existing users who have oauth2_identities matching the given provider and provider_organization_id
  but are not yet assigned to the given organization.
  """
  def find_unassigned_sso_users(organization, provider, provider_organization_id) do
    Repo.all(
      from([_user, oi] in unassigned_sso_users(organization.id),
        where: oi.provider == ^provider and oi.provider_organization_id == ^provider_organization_id,
        preload: [:oauth2_identities]
      )
    )
  end

  @doc """
  Assigns existing SSO users to an organization when SSO is enabled.
  This handles the case where users logged in before the organization configured SSO.
  """
  def assign_existing_sso_users_to_organization(organization, provider, provider_organization_id)
      when not is_nil(provider) and not is_nil(provider_organization_id) do
    enrollment_allowed? = sso_enrollment_predicate(organization)

    users =
      organization
      |> find_unassigned_sso_users(provider, provider_organization_id)
      |> Enum.filter(&enrollment_allowed?.(&1.email))

    role = sso_enrollment_role(organization)

    Enum.each(users, fn user ->
      add_user_to_organization(user, organization, role: role, automatic: true)
    end)

    length(users)
  end

  def assign_existing_sso_users_to_organization(_organization, _provider, _provider_organization_id), do: 0

  def get_account_from_customer_id(customer_id) do
    query =
      from(a in Account,
        where: a.customer_id == ^customer_id
      )

    case Repo.one(query) do
      nil -> {:error, :not_found}
      account -> {:ok, account}
    end
  end

  def get_account_from_user(%User{} = user) do
    query =
      from(a in Account,
        where: a.user_id == ^user.id
      )

    Repo.one(query)
  end

  def get_account_from_organization(%Organization{} = organization) do
    query =
      from(a in Account,
        where: a.organization_id == ^organization.id
      )

    Repo.one(query)
  end

  # The decision only needs the account and its organization, so a caller that
  # already holds both answers it without touching the database. Resolving cache
  # grants walks every accessible project, and those projects share a handful of
  # accounts, so re-reading the account per project dominated the call.
  def owns_account_or_belongs_to_account_organization?(user, account) do
    owns_account_or_holds_organization_role?(user, account, [:admin, :user])
  end

  def owns_account_or_is_admin_to_account_organization?(user, account) do
    owns_account_or_holds_organization_role?(user, account, [:admin])
  end

  @doc """
  Whether the user is a read-only viewer of the account's organization. Backs the
  `user_role: :viewer` policy condition, which is granted on read actions only.
  """
  def owns_account_or_is_viewer_of_account_organization?(user, account) do
    owns_account_or_holds_organization_role?(user, account, [:viewer])
  end

  @doc """
  Whether the user holds any organization role, `viewer` included. Use this where
  the question is membership rather than what the member is allowed to do.
  """
  def owns_account_or_is_member_of_account_organization?(user, account) do
    owns_account_or_holds_organization_role?(user, account, [:admin, :user, :viewer])
  end

  defp owns_account_or_holds_organization_role?(
         user,
         %Account{organization: %Organization{} = organization} = account,
         roles
       ) do
    owns_account?(user, account) or holds_any_organization_role?(user, organization, roles)
  end

  defp owns_account_or_holds_organization_role?(user, %Account{organization: nil} = account, _roles) do
    owns_account?(user, account)
  end

  defp owns_account_or_holds_organization_role?(user, %{id: account_id}, roles) do
    case get_account_by_id(account_id, preload: [:organization]) do
      {:ok, account} -> owns_account_or_holds_organization_role?(user, account, roles)
      {:error, :not_found} -> false
    end
  end

  defp holds_any_organization_role?(user, organization, roles) do
    Enum.any?(roles, fn
      :admin -> organization_admin?(user, organization)
      :user -> organization_user?(user, organization)
      :viewer -> organization_viewer?(user, organization)
    end)
  end

  defp owns_account?(user, account) do
    account.user_id == user.id and not organization_deleted?(account)
  end

  def add_user_to_organization(%User{id: user_id}, %Organization{id: organization_id}, opts \\ []) do
    role = Keyword.get(opts, :role, :user)
    # Automatic enrollment never admits someone the organization's SCIM
    # deprovisioned. Checked under the lock, so a deprovisioning that commits
    # first wins over a sign-in already past its own check.
    automatic? = Keyword.get(opts, :automatic, false)
    source = Keyword.get(opts, :source, if(automatic?, do: :sso, else: :system))

    {:ok, added?} =
      Repo.transaction(fn ->
        # Use SCIM's membership lock for every enrollment path, including
        # invitations and SSO, before checking whether the grant exists.
        Repo.query!("SELECT pg_advisory_xact_lock($1::integer, $2::integer)", [user_id, organization_id])

        cond do
          Repo.exists?(membership_query(user_id, organization_id)) ->
            false

          automatic? and Repo.exists?(scim_deprovision_query(organization_id, user_id)) ->
            false

          true ->
            role =
              Repo.insert!(%Role{
                name: Atom.to_string(role),
                resource_type: "Organization",
                resource_id: organization_id
              })

            Repo.insert!(%UserRole{user_id: user_id, role_id: role.id})
            # An explicit grant supersedes an earlier SCIM deprovisioning.
            Repo.delete_all(scim_deprovision_query(organization_id, user_id))

            insert_role_event!(%Organization{id: organization_id}, :member_added,
              member_user_id: user_id,
              role: role.name,
              actor: Keyword.get(opts, :actor),
              source: source
            )

            true
        end
      end)

    if added?, do: broadcast_organization_memberships_changed(user_id)
    :ok
  end

  @doc """
  The PubSub topic that receives `{:organization_memberships_changed, %{user_id: user_id}}` after
  the user joins an organization, creates one, or has their role in one changed. Only those grants
  are broadcast; removals and demotions are not.
  """
  def organization_memberships_topic(user_id) when is_integer(user_id), do: "organization_memberships:#{user_id}"

  defp broadcast_organization_memberships_changed(user_id) do
    Tuist.PubSub.broadcast(
      %{user_id: user_id},
      organization_memberships_topic(user_id),
      :organization_memberships_changed
    )
  end

  @doc """
  Ends the user's membership in the organization.

  Refuses with `{:error, :account_owner}` when the organization is the user's
  own account, and `{:error, :last_admin}` when the user is its only admin, so the
  organization keeps someone who can manage it. SCIM passes
  `enforce_last_admin: false`, since the identity provider stays authoritative
  over who else belongs to the organization, and `unlink_sso_identity: false` to
  keep the organization's SSO identity linked. `:actor` and `:source`
  attribute the audit entry. The invitations the user sent for the organization
  are deleted, so they can't return through one.

  Removing a current admin is refused with `{:error, :admin_required}` unless
  `:may_change_admins` is true. Callers acting for someone pass whether that
  person has admin authority (`:admin_role_assign`); SCIM and Tuist itself pass
  true.
  """
  def remove_user_from_organization(
        %User{id: user_id} = user,
        %Organization{id: organization_id} = organization,
        opts \\ []
      ) do
    result =
      Repo.transaction(fn ->
        if Keyword.get(opts, :enforce_last_admin, true), do: hold_organization(organization_id)
        hold_member(user_id)
        # Before the role, in the order `accept_held_invitation/1` takes them.
        Repo.delete_all(from(i in Invitation, where: i.inviter_id == ^user_id and i.organization_id == ^organization_id))

        case Repo.one(from([u, r] in membership_query(user_id, organization_id), select: %{user_role: u, role: r})) do
          nil ->
            :ok

          %{user_role: user_role, role: role} ->
            ensure_role_can_end!(user_id, organization_id, role.name, opts)

            Repo.delete!(user_role)
            Repo.delete!(role)

            insert_role_event!(organization, :member_removed,
              member_user_id: user_id,
              previous_role: role.name,
              actor: Keyword.get(opts, :actor),
              source: Keyword.get(opts, :source, :system)
            )
        end
      end)

    with {:ok, _} <- result do
      if Keyword.get(opts, :unlink_sso_identity, true), do: unlink_sso_identity(user, organization)
      :ok
    end
  end

  defp unlink_sso_identity(%User{id: user_id} = user, %Organization{} = organization) do
    # An SSO identity keeps an account a member through automatic enrollment,
    # so removing the member unlinks the organization's identity, until the
    # member signs in through it again. The account itself stays: a Google
    # organization enrols every account with an identity in its Workspace
    # domain, including accounts that existed before it claimed the domain, so
    # nothing shows the organization owns them.
    if belongs_to_sso_organization?(user, organization) do
      Repo.delete_all(
        from(i in Oauth2Identity,
          where:
            i.user_id == ^user_id and i.provider == ^organization.sso_provider and
              i.provider_organization_id == ^organization.sso_organization_id
        )
      )
    end
  end

  # Taken before the role row, in the order an owner's claim of the account
  # takes them (`end_provisioned_membership/2`), so the two can't deadlock and
  # the role is read as the claim left it.
  defp hold_member(user_id), do: Repo.one(from(u in User, where: u.id == ^user_id, select: u.id, lock: "FOR SHARE"))

  defp membership_query(user_id, organization_id) do
    from(u in UserRole,
      join: r in Role,
      on: u.role_id == r.id,
      where: u.user_id == ^user_id and r.resource_type == "Organization" and r.resource_id == ^organization_id
    )
  end

  # Of two admins demoting or removing each other at once, the second waits
  # here, then `last_admin?/1` counts what the first committed. Taken before
  # the member's row, in the order a sign-in that links an identity takes them
  # (`link_oauth_identity_by_email/2`), so the two can't deadlock.
  defp hold_organization(organization_id) do
    Repo.one(from(o in Organization, where: o.id == ^organization_id, select: o.id, lock: "FOR NO KEY UPDATE"))
  end

  # Rolls back when the member has to keep the role they hold. Callers that
  # enforce the last admin hold the organization's row (`hold_organization/1`).
  defp ensure_role_can_end!(user_id, organization_id, role_name, opts) do
    admin? = role_name == "admin"
    enforce_last_admin? = Keyword.get(opts, :enforce_last_admin, true)

    cond do
      admin? and not Keyword.get(opts, :may_change_admins, false) -> Repo.rollback(:admin_required)
      account_owner?(%User{id: user_id}, %Organization{id: organization_id}) -> Repo.rollback(:account_owner)
      enforce_last_admin? and admin? and last_admin?(organization_id) -> Repo.rollback(:last_admin)
      true -> :ok
    end
  end

  @doc """
  Whether the organization is the user's own account, which they always
  administer whatever role they hold.
  """
  def account_owner?(%User{id: user_id}, %Organization{id: organization_id}) do
    Repo.exists?(from(a in Account, where: a.user_id == ^user_id and a.organization_id == ^organization_id))
  end

  @doc """
  Whether the user may change how members of the organization sign in. When the
  organization is a person's own account, only they may: they can't leave it, so
  another admin could otherwise lock them out of their own account.
  """
  def can_manage_sso?(%User{id: user_id}, %Organization{id: organization_id}) do
    not Repo.exists?(from(a in Account, where: a.organization_id == ^organization_id and a.user_id != ^user_id))
  end

  # Whether the organization has at most one admin. Callers hold its row
  # (`hold_organization/1`).
  defp last_admin?(organization_id) do
    Repo.aggregate(
      from(r in Role,
        join: u in UserRole,
        on: u.role_id == r.id,
        where: r.resource_type == "Organization" and r.resource_id == ^organization_id and r.name == "admin"
      ),
      :count
    ) <= 1
  end

  defp insert_role_event!(%Organization{id: organization_id}, event_type, attrs) do
    actor_user_id =
      case Keyword.get(attrs, :actor) do
        %User{id: id} -> id
        _ -> nil
      end

    Repo.insert!(%OrganizationRoleEvent{
      organization_id: organization_id,
      event_type: event_type,
      source: Keyword.get(attrs, :source, :system),
      actor_user_id: actor_user_id,
      member_user_id: Keyword.get(attrs, :member_user_id),
      previous_role: Keyword.get(attrs, :previous_role),
      role: Keyword.get(attrs, :role),
      permissions_added: Keyword.get(attrs, :permissions_added),
      permissions_removed: Keyword.get(attrs, :permissions_removed)
    })
  end

  def get_user_role_in_organization(%User{id: user_id}, %Organization{id: organization_id}) do
    Repo.one(from([_u, r] in membership_query(user_id, organization_id), select: r))
  end

  @doc """
  Changes the user's role in the organization.

  Refuses with `{:error, :account_owner}` when the organization is the user's
  own account, and `{:error, :last_admin}` when that would leave the organization
  without an admin; SCIM passes `enforce_last_admin: false`, as for
  `remove_user_from_organization/3`. `:actor`, `:source` and `:may_change_admins`
  work as they do there.
  """
  def update_user_role_in_organization(
        %User{id: user_id} = user,
        %Organization{id: organization_id} = organization,
        role,
        opts \\ []
      ) do
    new_name = Atom.to_string(role)

    result =
      Repo.transaction(fn ->
        if Keyword.get(opts, :enforce_last_admin, true), do: hold_organization(organization_id)
        hold_member(user_id)

        case get_user_role_in_organization(user, organization) do
          nil ->
            Repo.rollback(:not_found)

          %Role{name: ^new_name} = current ->
            current

          %Role{name: previous_name} = current ->
            ensure_role_can_end!(user_id, organization_id, previous_name, opts)

            updated = current |> Changeset.change(name: new_name) |> Repo.update!()

            insert_role_event!(organization, :member_role_changed,
              member_user_id: user_id,
              previous_role: previous_name,
              role: new_name,
              actor: Keyword.get(opts, :actor),
              source: Keyword.get(opts, :source, :system)
            )

            updated
        end
      end)

    with {:ok, _} <- result do
      broadcast_organization_memberships_changed(user_id)
      result
    end
  end

  @doc """
  The organizations the user belongs to with their accounts. The one that is the
  user's own account comes last, so callers that default to the first one pick a
  team's.
  """
  def get_user_organization_accounts(%User{id: user_id}) do
    query =
      from(u in UserRole,
        join: r in Role,
        on: u.role_id == r.id,
        join: o in Organization,
        on: o.id == r.resource_id,
        join: a in Account,
        on: a.organization_id == o.id,
        where: u.user_id == ^user_id and r.resource_type == "Organization",
        distinct: o.id,
        select: %{
          organization: o,
          account: a
        }
      )

    query |> Repo.all() |> Enum.sort_by(&(&1.account.user_id == user_id))
  end

  def accessible_accounts(%User{} = user) do
    personal = get_account_from_user(user)
    memberships = Enum.map(get_user_organization_accounts(user), & &1.account)

    [personal | memberships]
    |> Enum.reject(&(is_nil(&1) or organization_deleted?(&1)))
    |> Enum.uniq_by(& &1.id)
  end

  def list_organization_invitations(%Organization{id: organization_id}, opts \\ []) do
    page = Keyword.get(opts, :page, 1)
    page_size = Keyword.get(opts, :page_size, 20)

    query = from(i in Invitation, where: i.organization_id == ^organization_id)

    query =
      case opts |> Keyword.get(:search, "") |> String.trim() do
        "" -> query
        search -> from(i in query, where: ilike(i.invitee_email, ^"%#{escape_like(search)}%"))
      end

    total_count = Repo.aggregate(query, :count)

    invitations =
      Repo.all(
        from(i in query,
          order_by: [desc: i.created_at, desc: i.id],
          limit: ^page_size,
          offset: ^((page - 1) * page_size)
        )
      )

    {invitations, total_count}
  end

  def invite_user_to_organization(email, %{url: url} = attrs, opts \\ []) when is_function(url, 1) do
    with {:ok, invitation} <- insert_invitation(Repo, email, attrs, opts) do
      send_invitation_emails([invitation], attrs)
      {:ok, invitation}
    end
  end

  defp insert_invitation(repo, email, %{inviter: %User{id: user_id}, to: %Organization{id: organization_id}}, opts) do
    %Invitation{}
    |> Invitation.create_changeset(%{
      token: Keyword.get_lazy(opts, :token, fn -> Tuist.Tokens.generate_token(16) end),
      invitee_email: email,
      inviter_id: user_id,
      organization_id: organization_id,
      role: to_string(Keyword.get(opts, :role, :user))
    })
    # A duplicate must fail before it spends email quota.
    |> Changeset.unsafe_validate_unique([:invitee_email, :organization_id], repo)
    |> limit_invitation_email(email, user_id, organization_id)
    |> repo.insert()
  end

  @doc """
  Sends the invitation again with a new token. `inviter`, who resends it,
  becomes its inviter, who has to be allowed to send it when it is accepted.
  """
  def resend_invitation(%Invitation{} = invitation, %{url: url_fun, inviter: %User{} = inviter}, opts \\ [])
      when is_function(url_fun, 1) do
    token = Keyword.get(opts, :token, Tuist.Tokens.generate_token(16))
    invitation = Repo.preload(invitation, :organization)

    changeset =
      invitation
      |> Changeset.optimistic_lock(:token, fn _ -> token end)
      |> Invitation.resend_changeset(%{token: token, inviter_id: inviter.id})
      |> limit_invitation_email(invitation.invitee_email, inviter.id, invitation.organization_id)

    # The new inviter's row before the invitation's, as in `accept_held_invitation/1`.
    result =
      Repo.transact(fn ->
        hold_member(inviter.id)
        Repo.update(changeset, stale_error_field: :token)
      end)

    with {:ok, resent} <- result do
      send_invitation_emails([resent], %{inviter: inviter, to: invitation.organization, url: url_fun})
      {:ok, resent}
    end
  end

  def invitation_expired?(%Invitation{} = invitation), do: Invitation.expired?(invitation)

  def invite_users_to_organization(emails, attrs, opts \\ []) do
    opts = Keyword.take(opts, [:role])

    multi =
      Enum.reduce(Enum.uniq(emails), Multi.new(), fn email, multi ->
        Multi.run(multi, {:invitation, email}, fn repo, _changes ->
          insert_invitation(repo, email, attrs, opts)
        end)
      end)

    with {:ok, results} <- Repo.transaction(multi) do
      send_invitation_emails(Map.values(results), attrs)
      {:ok, results}
    end
  end

  defp send_invitation_emails(invitations, %{inviter: inviter, to: organization, url: url_fun}) do
    if Environment.mail_configured?() do
      to = %{organization: organization, account: get_account_from_organization(organization)}

      Enum.each(invitations, fn invitation ->
        UserNotifier.deliver_invitation(invitation.invitee_email, %{
          inviter: inviter,
          to: to,
          url: url_fun.(invitation.token)
        })
      end)
    end
  end

  # Quotas live outside invitation rows, so cancelling does not refund them, and
  # create, bulk and resend share them. No-mail installations skip them.
  defp limit_invitation_email(changeset, email, inviter_id, organization_id) do
    if changeset.valid? and Environment.mail_configured?() do
      recipient = :sha256 |> :crypto.hash(email |> String.trim() |> String.downcase()) |> Base.encode16()

      # Every allowed hit spends a token, so the shared organization bucket comes
      # last: an exhausted inviter must not keep draining it.
      buckets = [
        {"invitation:recipient:#{recipient}", 1, 300},
        {"invitation:inviter:#{inviter_id}", 50, 3600},
        {"invitation:organization:#{organization_id}", 50, 3600}
      ]

      Enum.find_value(buckets, changeset, fn {key, capacity, period} ->
        case RateLimit.hit(key, algorithm: :token_bucket, capacity: capacity, refill_rate: capacity / period) do
          {:allow, _} ->
            nil

          # Hammer's token-bucket hint is a fixed second, so advertise the time one token takes to refill.
          {:deny, _} ->
            Changeset.add_error(changeset, :invitee_email, "Too many invitations. Please try again later.",
              validation: :rate_limit,
              retry_after: div(period, capacity)
            )
        end
      end)
    else
      changeset
    end
  end

  @doc """
  Adds `invitee` to the organization and deletes the invitation.

  Returns `{:error, :credentials_revoked}` when the owner of the invitee's
  address claimed the account since `invitee` was read, so that whoever held
  the account before can't accept for them, and
  `{:error, :inviter_not_authorized}` when its inviter could no longer send it:
  they left the organization, or their role doesn't allow inviting people or,
  for an admin invitation, making someone an admin.
  """
  def accept_invitation(%{invitee: %User{} = invitee} = attrs) do
    with {:ok, _} = accepted <- issue_account_access(invitee, fn -> accept_held_invitation(attrs) end) do
      # The grant's own broadcast went out before this committed.
      broadcast_organization_memberships_changed(invitee.id)
      accepted
    end
  end

  def decline_invitation(%{invitee: %User{} = invitee} = attrs) do
    issue_account_access(invitee, fn ->
      with {:ok, invitation} <- held_invitation(invitation_query(attrs)) do
        Repo.delete(invitation)
      end
    end)
  end

  defp invitation_query(%{
         invitation: %Invitation{} = invitation,
         invitee: %User{} = invitee,
         organization: %Organization{} = organization
       }) do
    mailbox = from(u in User, where: u.id == ^invitee.id, select: u.email)

    from(i in Invitation,
      where: i.id == ^invitation.id and i.token == ^invitation.token and i.organization_id == ^organization.id,
      where: i.invitee_email in subquery(mailbox)
    )
  end

  defp held_invitation(query), do: invitation_result(Repo.one(from(i in query, lock: "FOR UPDATE")))

  defp accept_held_invitation(%{invitee: invitee, organization: organization} = attrs) do
    query = invitation_query(attrs)

    # The inviter, then the invitation, then the inviter's role: the order an
    # account claim takes them (`revoke_unproven_credentials/3`), so the two
    # can't deadlock. A resend in between changes the token, which is refused.
    if inviter_id = Repo.one(from(i in query, select: i.inviter_id)), do: hold_member(inviter_id)

    with {:ok, invitation} <- held_invitation(query) do
      inviter = %User{id: invitation.inviter_id}

      if inviter_authorized?(inviter, invitation.role, organization) do
        add_user_to_organization(invitee, organization,
          role: String.to_existing_atom(invitation.role),
          actor: inviter,
          source: :invitation
        )

        Repo.delete(invitation)
      else
        {:error, :inviter_not_authorized}
      end
    end
  end

  # Whether the inviter may still send an invitation for the role. Share-locks
  # their membership first, so a demotion or removal under way commits before
  # this reads it, and a later one waits for the caller's transaction.
  defp inviter_authorized?(%User{id: user_id} = inviter, role, %Organization{id: organization_id} = organization) do
    Repo.all(from([_u, r] in membership_query(user_id, organization_id), select: r.id, lock: "FOR SHARE"))
    account = %{get_account_from_organization(organization) | organization: organization}

    Authorization.authorize(:invitation_create, inviter, account) == :ok and
      (role != "admin" or Authorization.authorize(:admin_role_assign, inviter, account) == :ok)
  end

  def delete_invitation(%{invitation: %Invitation{} = invitation}) do
    invitation |> Changeset.optimistic_lock(:token, & &1) |> Repo.delete(stale_error_field: :token)
  end

  def get_invitation_by_token(token, %User{} = invitee), do: lookup_invitation(token: token, invitee_email: invitee.email)
  def get_invitation_by_token(token), do: lookup_invitation(token: token)

  defp lookup_invitation(filters) do
    Invitation |> Repo.get_by(filters) |> Repo.preload(inviter: :account) |> invitation_result()
  end

  defp invitation_result(nil), do: {:error, :not_found}

  defp invitation_result(%Invitation{} = invitation) do
    if Invitation.expired?(invitation) do
      {:error, :expired}
    else
      {:ok, invitation}
    end
  end

  def belongs_to_organization?(%User{} = user, %Organization{} = organization) do
    organization_user?(user, organization) or organization_admin?(user, organization) or
      organization_viewer?(user, organization)
  end

  def belongs_to_sso_organization?(%User{} = user, %Organization{} = organization) do
    oauth2_identity_query =
      from(oauth in Oauth2Identity,
        join: u in User,
        on: oauth.user_id == u.id,
        join: org in Organization,
        on:
          oauth.provider_organization_id == org.sso_organization_id and
            oauth.provider == org.sso_provider,
        where: oauth.user_id == ^user.id and org.id == ^organization.id
      )

    Repo.exists?(oauth2_identity_query)
  end

  @doc """
  Returns true when single sign-on is enforced for the given email. Existing
  users are resolved through organization membership. Unknown users are
  resolved through a verified login email domain.

  Used by the auth.md agent-registration flow to refuse minting MCP credentials
  for SSO-managed users via mailbox proof or trusted agent-provider assertions:
  those paths bypass the configured IdP and would otherwise be a back door
  around the organization's SSO policy.
  """
  def sso_enforced_for_email?(email) when is_binary(email) do
    case get_user_by_email(email) do
      {:ok, user} -> user_has_sso_enforced_organization?(user)
      {:error, :not_found} -> email_domain_has_sso_enforced_organization?(email)
    end
  end

  def sso_enforced_for_email?(_email), do: false

  @doc """
  Returns what the browser `session` (a `UserToken`, or `nil` when there is
  none) needs before it can issue credentials that act for `user` in every
  organization they belong to, such as OAuth authorizations and CLI device
  codes:

    * `:ok` when the session satisfies every SSO-enforcing organization.
    * `{:sign_in_with, organization}` when the session has to sign in through
      that organization's provider first.
    * `{:error, :conflicting_requirements}` when several organizations
      enforce single sign-on, which no single session can satisfy.
  """
  def sso_requirement(%User{} = user, session) do
    enforcing =
      user
      |> get_user_organization_accounts()
      |> Enum.map(& &1.organization)
      |> Enum.filter(&(&1.sso_enforced and not is_nil(&1.sso_provider)))

    # A session proves a single organization's sign-in (see
    # `UserToken.satisfies_sso?/2`; no two organizations share a provider
    # tenant), so it can satisfy at most one enforcing organization.
    case enforcing do
      [] -> :ok
      [organization] -> if UserToken.satisfies_sso?(session, organization), do: :ok, else: {:sign_in_with, organization}
      _ -> {:error, :conflicting_requirements}
    end
  end

  @doc """
  Returns what the browser `session` (a `UserToken`, or `nil` for sign-ins
  without one, such as a direct password exchange for API tokens) needs before
  it can issue credentials that act for `user` in every organization they
  belong to:

    * `:ok` when the session meets the two-factor requirement of every
      organization of the user (see `UserToken.satisfies_mfa?/2`).
    * `{:mfa_required, organization}` naming an organization whose
      requirement it doesn't meet.
  """
  def mfa_requirement(%User{} = user, session) do
    now = Tuist.Time.utc_now()

    unmet =
      user
      |> get_user_organization_accounts()
      |> Enum.map(& &1.organization)
      |> Enum.find(&(Organization.mfa_required?(&1, now) and not UserToken.satisfies_mfa?(session, &1)))

    if unmet, do: {:mfa_required, unmet}, else: :ok
  end

  @doc """
  Makes `organization` require two-factor authentication from its members
  from `required_at` on, or stops requiring it with `nil`. Members who have
  not enrolled a factor by then are sent to enroll one before they can use
  the organization or issue credentials.
  """
  def update_organization_mfa_requirement(%Organization{} = organization, required_at) do
    organization
    |> Organization.mfa_requirement_changeset(required_at)
    |> Repo.update()
  end

  @sso_refresh_grace_seconds 4 * 7 * 24 * 60 * 60

  @doc """
  The SSO claims (see `UserToken.sso_claims/1`) of the credentials that
  replace refreshed ones whose `claims` act for `user`, or
  `{:error, :sso_required}` when they can't be refreshed and the user has to
  sign in again through the browser:

    * Claims that satisfy the user's SSO-enforcing organizations, or a user
      no organization of which enforces SSO, keep their proof.
    * Without that proof, an identity the user linked by signing in through
      the organization's provider proves the same, so it becomes the proof.
    * Otherwise the credentials keep refreshing for a grace period, carried
      in an `sso_grace_until` claim (Unix seconds), that starts at the first
      such refresh and never extends, so that enforcement reaching existing
      credentials (this check's rollout, an organization enforcing SSO, a
      member joining one) doesn't sign anyone out at once.
  """
  def refresh_sso_claims(%User{} = user, claims) do
    case sso_requirement(user, UserToken.from_sso_claims(claims)) do
      :ok ->
        {:ok, Map.take(claims, ["sso"])}

      {:sign_in_with, organization} ->
        if linked_sso_identity?(user, organization) do
          {:ok,
           UserToken.sso_claims(%UserToken{
             auth_provider: to_string(organization.sso_provider),
             auth_provider_organization_id: organization.sso_organization_id,
             auth_organization_id: organization.id
           })}
        else
          sso_grace_claims(claims)
        end

      {:error, :conflicting_requirements} ->
        {:error, :sso_required}
    end
  end

  defp sso_grace_claims(claims) do
    now = DateTime.to_unix(Tuist.Time.utc_now())

    case claims["sso_grace_until"] do
      grace_until when is_integer(grace_until) and grace_until > now -> {:ok, %{"sso_grace_until" => grace_until}}
      grace_until when is_integer(grace_until) -> {:error, :sso_required}
      _ -> {:ok, %{"sso_grace_until" => now + @sso_refresh_grace_seconds}}
    end
  end

  defp linked_sso_identity?(%User{id: user_id}, %Organization{} = organization) do
    Repo.exists?(
      from(i in Oauth2Identity,
        where:
          i.user_id == ^user_id and i.provider == ^organization.sso_provider and
            i.provider_organization_id == ^organization.sso_organization_id
      )
    )
  end

  @doc """
  Returns true when at least one organization on this instance has an Okta or
  generic OAuth2 SSO provider configured. Drives whether the login page surfaces
  the SSO entry point: the generic login form has no email yet, so it can't
  resolve a single organization and instead asks whether SSO is reachable on the
  instance at all.

  Scoped to `:okta`/`:oauth2` because those are the providers the email-based
  `/users/log_in/sso` flow resolves by domain. Google SSO logs in through the
  regular Google button instead, so it must not surface a dead-end SSO entry.
  """
  def sso_configured? do
    Repo.exists?(from(o in Organization, where: o.sso_provider in [:okta, :oauth2]))
  end

  @doc """
  Returns true when `user` is a Tuist operator: in dev, or an account whose
  email belongs to the operator email domain
  (`Tuist.Environment.operator_email_domain/0`).

  On tuist-hosted (tuist.dev) the domain match alone isn't enough: operators
  sign into the org-restricted Tuist Google Workspace, so we additionally
  require the Google hosted-domain (`hd`) match. A self-hosted instance has no
  Tuist Google Workspace — operators there are whoever the instance configures
  via the operator email domain — so the Google check is skipped, not the whole
  operator concept. A self-hosted instance has operators only once it sets the
  domain explicitly, and only accounts that proved control of their address
  (`email_verified_at`) qualify: an instance that auto-confirms sign-ups would
  otherwise let anyone register an address in the domain.

  This is an eligibility heuristic, not an authorization boundary: it
  decides whether a non-member is routed to the ops.tuist.dev reason
  form instead of getting a 404. The actual authorization is the
  signed grant minted there (and verified offline). Replaces the old
  static `ops_user_handles` allowlist.
  """
  def tuist_operator?(%User{} = user) do
    Environment.dev?() or operator_email?(user)
  end

  def tuist_operator?(_), do: false

  @doc """
  Whether a `tuist_operator?/1` user's browser `session` may open the internal
  `/ops` panel. On Tuist-hosted it must itself have been signed in through the
  operator domain's Google Workspace (the hosted-domain claim of that sign-in):
  the account having a Workspace identity proves only that some earlier session
  did, so a password, passkey or other provider session does not qualify.
  """
  def operator_session?(session) do
    Environment.dev?() or not Environment.tuist_hosted?() or google_workspace_session?(session)
  end

  defp google_workspace_session?(%UserToken{auth_provider: "google", auth_provider_organization_id: domain})
       when is_binary(domain), do: domain == Environment.operator_email_domain()

  defp google_workspace_session?(_session), do: false

  @doc """
  Whether `email` belongs to the operator email domain. Holding such an address
  is one of the conditions of `tuist_operator?/1`, so code that lets a third
  party set a user's email must not assign one.
  """
  def operator_domain_email?(email) when is_binary(email) do
    operator_domain_email?(email, Environment.operator_email_domain())
  end

  defp operator_email?(%User{email: email} = user) when is_binary(email) do
    domain = Environment.operator_email_domain()

    operator_domain_email?(email, domain) and
      if Environment.tuist_hosted?(),
        do: google_workspace_member?(user, domain),
        else: Environment.operator_email_domain_configured?() and not is_nil(user.email_verified_at)
  end

  defp operator_email?(_), do: false

  @doc """
  Returns true when the address alone makes its account a Tuist operator, which
  is the case on self-hosted instances. Organizations must not assign such
  addresses (for example through SCIM), or an organization admin could mint an
  operator.
  """
  def operator_email_address?(email) when is_binary(email) do
    not Environment.tuist_hosted?() and operator_domain_email?(email, Environment.operator_email_domain())
  end

  defp operator_domain_email?(email, domain), do: String.ends_with?(String.downcase(email), "@" <> domain)

  # Only enforced on tuist-hosted. Operators authenticate through Google
  # Workspace SSO — our preferred, org-restricted sign-in. We verify membership
  # the same way org SSO does: Google's hosted-domain (`hd`) claim, captured at
  # sign-in as the identity's `provider_organization_id`. Matching it against
  # the operator domain proves the account belongs to our Workspace rather than
  # inferring it from the email string. A password account or a non-Google OAuth
  # provider does not qualify a hosted operator.
  defp google_workspace_member?(%User{id: id}, domain) do
    Repo.exists?(
      from(o in Oauth2Identity,
        where: o.user_id == ^id and o.provider == :google and o.provider_organization_id == ^domain
      )
    )
  end

  defp user_has_sso_enforced_organization?(user) do
    user
    |> get_user_organization_accounts()
    |> Enum.any?(fn %{organization: organization} -> organization.sso_enforced end)
  end

  defp email_domain_has_sso_enforced_organization?(email) do
    case email_domain(email) do
      nil ->
        false

      domain ->
        email_domain_has_enforced_provider?(domain)
    end
  end

  defp email_domain_has_enforced_provider?(domain) do
    instance_trust? = not Environment.sso_require_login_domain_verification?()

    Repo.exists?(
      from(o in Organization,
        where: o.sso_enforced == true and o.sso_provider in [:okta, :oauth2],
        where: o.sso_login_domain == ^domain and (^instance_trust? or not is_nil(o.sso_login_domain_verified_at))
      )
    )
  end

  def organization_admin?(%User{} = user, %Organization{} = organization) do
    holds_organization_role?(user, organization, "admin")
  end

  def organization_user?(%User{} = user, %Organization{} = organization) do
    holds_organization_role?(user, organization, "user") or
      holds_sso_enrollment_role?(user, organization, "user")
  end

  def organization_viewer?(%User{} = user, %Organization{} = organization) do
    holds_organization_role?(user, organization, "viewer") or
      holds_sso_enrollment_role?(user, organization, "viewer")
  end

  @doc """
  The role a member gets when SSO automatic enrollment adds them to the
  organization. Defaults to `user`, and can be set to `viewer` so that an
  organization can open SSO up to everyone without handing out write access.
  Never `admin`: see `Tuist.Accounts.Organization`.
  """
  def sso_default_role(%Organization{sso_default_role: role}) when role in ["user", "viewer"], do: role
  def sso_default_role(%Organization{}), do: "user"

  defp sso_enrollment_role(%Organization{} = organization) do
    organization |> sso_default_role() |> String.to_existing_atom()
  end

  # SSO automatic enrollment resolves a role for members that have no role row
  # of their own, which is how a user signing in through SSO gets access before
  # anything has been written for them. A stored role always wins, so promoting
  # or demoting a member is not undone by their next login.
  defp holds_sso_enrollment_role?(%User{} = user, %Organization{} = organization, name) do
    organization.sso_automatic_enrollment and sso_default_role(organization) == name and
      not holds_any_stored_organization_role?(user, organization) and
      belongs_to_sso_organization?(user, organization) and
      sso_automatically_enrolls?(organization, user)
  end

  defp holds_any_stored_organization_role?(%User{organization_roles: roles}, %Organization{id: organization_id})
       when is_map(roles) do
    Map.get(roles, organization_id, []) != []
  end

  defp holds_any_stored_organization_role?(%User{id: user_id}, %Organization{id: organization_id}) do
    Repo.exists?(membership_query(user_id, organization_id))
  end

  @doc """
  The role names an organization membership can hold.
  """
  defdelegate organization_role_names(), to: Role, as: :names

  # A role row's permissions, or NULL when they equal its preset's defaults,
  # so a user in thousands of organizations decodes only the roles an admin
  # edited. Rows store their keys sorted (`OrganizationRole` keeps them so), so
  # an ordered comparison suffices; a row stored in another order is decoded,
  # which is slower but still correct. Callers treat NULL as the defaults, as
  # they treat a missing row.
  defmacrop edited_permissions(name, permissions) do
    quote do
      fragment(
        "CASE ? WHEN 'admin' THEN NULLIF(?, ?::text[]) WHEN 'user' THEN NULLIF(?, ?::text[]) WHEN 'viewer' THEN NULLIF(?, ?::text[]) END",
        unquote(name),
        unquote(permissions),
        type(^Enum.sort(Permissions.for_preset(:admin)), {:array, :string}),
        unquote(permissions),
        type(^Enum.sort(Permissions.for_preset(:user)), {:array, :string}),
        unquote(permissions),
        type(^Enum.sort(Permissions.for_preset(:viewer)), {:array, :string})
      )
    end
  end

  @doc """
  The organization's role rows, Admin first, then User and Viewer. Seeds the
  three preset rows for an organization created before roles had rows.
  """
  def organization_roles(%Organization{id: organization_id}) do
    query = from(o in OrganizationRole, where: o.organization_id == ^organization_id)

    if not Repo.exists?(query) do
      Repo.insert_all(OrganizationRole, OrganizationRole.preset_entries(organization_id), on_conflict: :nothing)
    end

    query |> Repo.all() |> Enum.sort_by(&Enum.find_index([:admin, :user, :viewer], fn p -> p == &1.preset end))
  end

  @doc """
  Changes what a role grants. See `OrganizationRole.update_changeset/2`.

  Records the permissions added and removed in the audit log, attributed to
  `:actor` and `:source`. The row is locked and read again first, so two admins
  saving at once each record the change they made.
  """
  def update_organization_role(%OrganizationRole{id: id}, attrs, opts \\ []) do
    Repo.transaction(fn ->
      role = Repo.one!(from(o in OrganizationRole, where: o.id == ^id, lock: "FOR UPDATE", preload: :organization))

      case role |> OrganizationRole.update_changeset(attrs) |> Repo.update() do
        {:ok, updated} ->
          record_permissions_change!(role.organization, role, updated.permissions, opts)
          updated

        {:error, changeset} ->
          Repo.rollback(changeset)
      end
    end)
  end

  defp record_permissions_change!(organization, %OrganizationRole{} = role, permissions, opts) do
    added = permissions -- role.permissions
    removed = role.permissions -- permissions

    if added != [] or removed != [] do
      insert_role_event!(organization, :role_permissions_changed,
        role: Atom.to_string(role.preset),
        permissions_added: added,
        permissions_removed: removed,
        actor: Keyword.get(opts, :actor),
        source: Keyword.get(opts, :source, :system)
      )

      account = Repo.preload(organization, :account).account

      Audit.record!(account.id, "updated", "organization_role", role.id, opts[:actor], %{
        "name" => Atom.to_string(role.preset),
        "permissions_added" => added,
        "permissions_removed" => removed,
        "source" => to_string(Keyword.get(opts, :source, :system))
      })
    end
  end

  @doc """
  Resolves every organization role the user holds in one query and attaches it
  to the user, so that subsequent membership checks answer from memory.

  Callers that check the same user against many organizations should do this
  first. Without it each check is its own query, which is what made resolving
  cache grants scale with the number of projects an account owns.
  """
  def put_organization_roles(%User{id: user_id} = user) do
    rows =
      Repo.all(
        from(u in UserRole,
          join: r in Role,
          on: u.role_id == r.id,
          left_join: o in OrganizationRole,
          on: o.organization_id == r.resource_id and type(o.preset, :string) == r.name,
          where: u.user_id == ^user_id and r.resource_type == "Organization",
          select: {r.resource_id, r.name, edited_permissions(r.name, o.permissions)}
        )
      )

    %{
      user
      | organization_roles: Enum.group_by(rows, &elem(&1, 0), &elem(&1, 1)),
        organization_role_permissions:
          Map.new(rows, fn {organization_id, name, permissions} -> {{organization_id, name}, permissions} end)
    }
  end

  @doc """
  The role the user holds in the organization, as `{name, permissions}`, or
  `nil` when they hold none. `name` is `"admin"`, `"user"` or `"viewer"`, and
  `permissions` the keys the organization's row for that role grants, or `nil`
  when the organization has no row for it.

  A stored role wins; without one, SSO automatic enrollment may resolve the
  organization's default role, as `organization_user?/2` and
  `organization_viewer?/2` do. Answers from `put_organization_roles/1` when the
  user carries it, and otherwise with a single query (two for an SSO-enrolled
  member). `Tuist.Authorization.Access` is the only caller that turns this into
  decisions.
  """
  def organization_role(%User{} = user, %Organization{} = organization) do
    case stored_organization_roles(user, organization) do
      [] ->
        case sso_enrollment_role_name(user, organization) do
          nil -> nil
          name -> {name, organization_role_permissions(organization, name)}
        end

      roles ->
        name = Enum.find(Role.names_by_precedence(), &List.keymember?(roles, &1, 0))
        List.keyfind(roles, name, 0)
    end
  end

  defp stored_organization_roles(
         %User{organization_roles: roles, organization_role_permissions: permissions},
         %Organization{id: organization_id}
       )
       when is_map(roles) and is_map(permissions) do
    roles
    |> Map.get(organization_id, [])
    |> Enum.map(&{&1, Map.get(permissions, {organization_id, &1})})
  end

  defp stored_organization_roles(%User{id: user_id}, %Organization{id: organization_id}) do
    Repo.all(
      from([_u, r] in membership_query(user_id, organization_id),
        left_join: o in OrganizationRole,
        on: o.organization_id == r.resource_id and type(o.preset, :string) == r.name,
        select: {r.name, edited_permissions(r.name, o.permissions)}
      )
    )
  end

  defp organization_role_permissions(%Organization{id: organization_id}, name) do
    Repo.one(
      from(o in OrganizationRole,
        where: o.organization_id == ^organization_id and type(o.preset, :string) == ^name,
        select: o.permissions
      )
    )
  end

  defp sso_enrollment_role_name(%User{} = user, %Organization{} = organization) do
    if organization.sso_automatic_enrollment and belongs_to_sso_organization?(user, organization) and
         sso_automatically_enrolls?(organization, user) do
      sso_default_role(organization)
    end
  end

  defp holds_organization_role?(%User{organization_roles: roles}, %Organization{id: organization_id}, name)
       when is_map(roles) do
    name in Map.get(roles, organization_id, [])
  end

  defp holds_organization_role?(%User{id: user_id}, %Organization{id: organization_id}, name) do
    Repo.exists?(from([_u, r] in membership_query(user_id, organization_id), where: r.name == ^name))
  end

  def get_invitation_by_id(id) do
    Repo.get(Invitation, id)
  end

  def get_invitation_by_invitee_email_and_organization(invitee_email, %Organization{id: organization_id}) do
    Repo.one(
      from(i in Invitation,
        where: i.invitee_email == ^invitee_email,
        where: i.organization_id == ^organization_id
      )
    )
  end

  def get_pending_invitations_by_email(invitee_email) do
    validity_days = Invitation.validity_days()

    Repo.all(
      from(i in Invitation,
        where: i.invitee_email == ^invitee_email,
        where: i.updated_at > ago(^validity_days, "day"),
        order_by: [desc: i.created_at]
      )
    )
  end

  def cancel_invitation(%Invitation{} = invitation) do
    {:ok, _} = Repo.delete(invitation)
    :ok
  end

  def get_role_by_id(id) do
    Repo.get(Role, id)
  end

  def update_user_preferred_locale(%User{} = user, preferred_locale) do
    user
    |> User.preferred_locale_changeset(%{preferred_locale: preferred_locale})
    |> Repo.update()
  end

  def update_last_visited_project(%User{} = user, last_visited_project_id) do
    {:ok, user} =
      user
      |> Changeset.change(last_visited_project_id: last_visited_project_id)
      |> Repo.update()

    user
  end

  @doc """
  Records that a user authenticated, so account inactivity can be measured.

  Called from every path that resolves a request to a `User`, including token
  and OAuth authentication, not just interactive log-ins. Writes are throttled
  to at most one per user per `@last_sign_in_touch_interval_seconds` because
  the caller sits on the hot path of every authenticated request, and day
  granularity is all the dormancy thresholds need.
  """
  def touch_last_sign_in(%User{} = user) do
    now = NaiveDateTime.truncate(Tuist.Time.naive_utc_now(), :second)

    if last_sign_in_stale?(user.last_sign_in_at, now) do
      # The staleness test is repeated in the WHERE clause rather than trusted
      # from the struct the caller is holding. Concurrent requests all read the
      # same stale row, so an in-memory check alone lets every one of them
      # write; re-asserting it in SQL makes them serialize on the row and all
      # but the first find the condition no longer true.
      stale_before = NaiveDateTime.add(now, -@last_sign_in_touch_interval_seconds, :second)

      Repo.update_all(
        from(u in User,
          where: u.id == ^user.id,
          where: is_nil(u.last_sign_in_at) or u.last_sign_in_at <= ^stale_before
        ),
        set: [last_sign_in_at: now]
      )

      %{user | last_sign_in_at: now}
    else
      user
    end
  end

  def touch_last_sign_in(other), do: other

  # A key counts as its person's activity when they made it on their own account,
  # even one they share. On any other organization it counts only for a sole
  # member who created it. Never credit a former member, a teammate or an agent.
  def touch_token_creator(%AccountToken{account: account, created_by_user_id: id, creator_kind: "user"})
      when is_integer(id), do: touch_creator(account, id)

  def touch_token_creator(%AccountToken{account: account, creator_kind: nil, created_by_account_id: creator})
      when not is_nil(account.user_id) and creator in [nil, account.id], do: touch_creator(account, account.user_id)

  def touch_token_creator(_token), do: :ok

  defp touch_creator(%Account{user_id: id} = account, id) do
    account |> Repo.preload(:user) |> Map.fetch!(:user) |> touch_last_sign_in()
  end

  defp touch_creator(%Account{organization_id: organization_id}, id) when not is_nil(organization_id) do
    members =
      from(ur in UserRole,
        join: r in Role,
        on: ur.role_id == r.id,
        join: u in User,
        on: u.id == ur.user_id,
        where: r.resource_type == "Organization" and r.resource_id == ^organization_id,
        select: struct(u, [:id, :last_sign_in_at]),
        limit: 2
      )

    case Repo.all(members) do
      [%User{id: ^id} = user] -> touch_last_sign_in(user)
      _ -> :ok
    end
  end

  defp touch_creator(_, _), do: :ok

  defp last_sign_in_stale?(nil, _now), do: true

  defp last_sign_in_stale?(last_sign_in_at, now) do
    NaiveDateTime.diff(now, last_sign_in_at, :second) >= @last_sign_in_touch_interval_seconds
  end

  ## Database getters

  @doc """
  Gets a user by email and password.

  ## Examples

      iex> get_user_by_email_and_password("foo@example.com", "correct_password")
      %User{}

      iex> get_user_by_email_and_password("foo@example.com", "invalid_password")
      nil

  """
  def get_user_by_email_and_password(email, password) when is_binary(email) and is_binary(password) do
    user =
      Repo.one(from(u in User, where: u.email == ^email, preload: [:account]))

    if User.valid_password?(user, password) do
      cond do
        is_nil(user.confirmed_at) ->
          {:error, :not_confirmed}

        not user.active ->
          {:error, :invalid_email_or_password}

        true ->
          {:ok, user}
      end
    else
      {:error, :invalid_email_or_password}
    end
  end

  @doc """
  Gets a single user.

  Raises `Ecto.NoResultsError` if the User does not exist.

  ## Examples

      iex> get_user!(123)
      %User{}

      iex> get_user!(456)
      ** (Ecto.NoResultsError)

  """
  def get_user!(id, opts \\ []) do
    preload = Keyword.get(opts, :preload, [])

    User
    |> Repo.get!(id)
    |> Repo.preload(preload)
  end

  ## Settings

  @doc """
  Returns an `%Ecto.Changeset{}` for changing the user password.

  ## Examples

      iex> change_user_password(user)
      %Ecto.Changeset{data: %User{}}

  """
  def change_user_password(user, attrs \\ %{}) do
    User.password_changeset(user, attrs)
  end

  ## Session

  @doc """
  Generates a session token.
  """
  def generate_user_session_token(user, auth \\ %{}) do
    {:ok, token} =
      issue_user_credential(user, fn ->
        {token, user_token} = UserToken.build_session_token(user, auth)
        Repo.insert!(user_token)
        {:ok, token}
      end)

    token
  end

  @doc """
  Runs `fun`, which issues a credential for `user` and returns `{:ok, _}` or
  `{:error, _}`, while the account's row is share-locked and still has the
  password and revocation timestamp `user` was read with. Returns what `fun`
  returns, or `{:error, :credentials_revoked}` without running it when either
  changed. `fun` should also check again, under the lock, any evidence it issues
  against, such as a device code or refresh token.

  A mailbox proof or reset that revokes the account's credentials changes its
  password in the same transaction, so this orders the two: either the
  revocation commits first and the stale `user` is refused, or `fun`'s
  credential commits first and the revocation, which waits for the lock,
  revokes it.
  """
  def issue_user_credential(%User{} = user, fun) do
    {:ok, result} =
      Repo.transaction(fn ->
        if hold_user_credentials(user), do: fun.(), else: {:error, :credentials_revoked}
      end)

    result
  end

  @doc """
  Runs `fun`, which gives something other than the user standing access to an
  account, such as an account token or a trust policy, for `subject`, as
  `issue_user_credential/2` does. An error `fun` returns also rolls back, so
  `fun` may write in transactions of its own and fail on a constraint.
  """
  def issue_account_access(%AuthenticatedAccount{issued_by: %User{} = user}, fun), do: issue_account_access(user, fun)

  # An account token, such as one an agent registration was given. Revoking it
  # deletes its row, which waits for this lock.
  def issue_account_access(%AuthenticatedAccount{account: account, token_id: token_id}, fun) when not is_nil(token_id) do
    query = from(t in AccountToken, where: t.id == ^token_id and t.account_id == ^account.id, lock: "FOR SHARE")

    issue_while_held(fn -> account_token_state(Repo.one(query)) == :active end, fun)
  end

  # A short-lived credential without a user or a row of its own.
  def issue_account_access(%AuthenticatedAccount{}, fun), do: fun.()

  def issue_account_access(%User{} = user, fun), do: issue_while_held(fn -> hold_user_credentials(user) end, fun)

  defp issue_while_held(hold, fun) do
    Repo.transact(fn ->
      if hold.(), do: fun.(), else: {:error, :credentials_revoked}
    end)
  end

  # Bulk revocation leaves the password unchanged. Compare the locked row
  # with the credentials the request authenticated against.
  defp hold_user_credentials(%User{} = user) do
    current =
      Repo.one(
        from(u in User,
          where: u.id == ^user.id and u.encrypted_password == ^user.encrypted_password,
          select: {u.id, u.credentials_revoked_at},
          lock: "FOR SHARE"
        )
      )

    current == {user.id, user.credentials_revoked_at}
  end

  @doc """
  Updates the account's name.
  """
  def update_account(%Account{} = account, attrs) do
    account
    |> Account.update_changeset(attrs)
    |> Changeset.validate_change(:name, fn :name, name ->
      if String.downcase(name) == String.downcase(account.name) or Identity.rename_allowed?(account) do
        []
      else
        [name: "cannot be changed until the cache supports account renames"]
      end
    end)
    |> Repo.update()
  end

  @doc """
  Marks the account's non-admin dashboards as readable by signed-out
  visitors, or takes them back private. Operator-only.
  """
  def update_account_visibility(%Account{} = account, visibility) do
    account
    |> Account.visibility_changeset(%{visibility: visibility})
    |> Repo.update()
  end

  @doc """
  Gets the user with the given signed token.
  """
  def get_user_by_session_token(token, opts \\ []) do
    case get_user_session(token, opts) do
      nil -> nil
      session -> session.user
    end
  end

  @doc """
  Loads authoritative browser-session state. Only user-initiated requests
  and LiveView events touch activity; checks, heartbeats and async work do not.
  """
  def get_user_session(token, opts \\ []) do
    preload = Keyword.get(opts, :preload, [])

    session =
      Repo.one(
        from session in UserToken.valid_session_query(token),
          join: user in assoc(session, :user),
          left_join: factor in UserMFA,
          on: factor.user_id == user.id,
          where: user.active,
          where: is_nil(factor.confirmed_at) or session.mfa_verified_at >= factor.confirmed_at,
          preload: [user: user]
      )

    case session do
      nil -> nil
      session -> session |> Repo.preload(user: preload) |> maybe_touch_user_session(opts)
    end
  end

  defp maybe_touch_user_session(session, opts) do
    now = DateTime.truncate(Tuist.Time.utc_now(), :second)
    checkpoint_before = DateTime.add(now, -60)

    if Keyword.get(opts, :touch, false) and
         (is_nil(session.last_active_at) or DateTime.compare(session.last_active_at, checkpoint_before) != :gt) do
      # Recheck both deadlines and the checkpoint age in the write: a concurrent
      # request must never resurrect an expired/revoked session, write twice in
      # one minute, or move a newer checkpoint backwards.
      query =
        from s in UserToken.valid_session_query(session.token),
          where: is_nil(s.last_active_at) or s.last_active_at <= ^checkpoint_before

      case Repo.update_all(query, set: [last_active_at: now]) do
        {1, _} ->
          %{session | last_active_at: now}

        {0, _} ->
          # Another request checkpointed first, or the session ended meanwhile.
          case Repo.one(UserToken.valid_session_query(session.token)) do
            nil -> nil
            current -> %{session | last_active_at: current.last_active_at}
          end
      end
    else
      session
    end
  end

  @doc """
  Deletes the signed token with the given context.
  """
  def delete_user_session_token(token) do
    Repo.delete_all(UserToken.by_token_and_context_query(token, "session"))
    :ok
  end

  ## Confirmation

  @doc ~S"""
  Queues the confirmation email instructions for the given user.

  ## Examples

      iex> deliver_user_confirmation_instructions(user, &url(~p"/users/confirm/#{&1}"))
      :ok

      iex> deliver_user_confirmation_instructions(confirmed_user, &url(~p"/users/confirm/#{&1}"))
      {:error, :already_confirmed}

  """
  def deliver_user_confirmation_instructions(%{user: user, confirmation_url: confirmation_url})
      when is_function(confirmation_url, 1) do
    cond do
      user.confirmed_at ->
        {:error, :already_confirmed}

      recently_sent_confirmation_instructions?(user) ->
        :ok

      true ->
        fn ->
          Repo.delete_all(UserToken.by_user_and_contexts_query(user, ["confirm"]))

          {encoded_token, user_token} = UserToken.build_email_token(user, "confirm")
          Repo.insert!(user_token)

          user.id
          |> DeliverConfirmationInstructionsWorker.new_confirmation_instructions(confirmation_url.(encoded_token))
          |> Oban.insert()
          |> case do
            {:ok, _job} -> :ok
            {:error, reason} -> Repo.rollback(reason)
          end
        end
        |> Repo.transaction()
        |> case do
          {:ok, :ok} -> :ok
          {:error, reason} -> {:error, reason}
        end
    end
  end

  defp recently_sent_confirmation_instructions?(%User{id: user_id}) do
    Repo.exists?(
      from(t in UserToken,
        where:
          t.user_id == ^user_id and
            t.context == "confirm" and
            t.inserted_at > ago(@confirmation_delivery_cooldown_in_minutes, "minute")
      )
    )
  end

  @doc """
  Records that someone proved control of `user`'s address other than through
  the confirmation link, such as by signing in with an instance-configured
  provider or entering a one-time code, and confirms the account.

  The first proof clears a password nobody proved the mailbox for, and ends the
  sessions, CLI credentials, passkeys and other access set up before it: on an
  unconfirmed account, on an account an organization's SCIM created for an
  address outside its trusted login domain, or, on a self-hosted instance, on
  an account in the operator domain without proof, since such an instance may
  have confirmed sign-ups automatically. Those came from whoever registered
  the address, who may not own it.

  On the account SCIM created, that proof also ends the membership in the
  organization that created it, which the owner never agreed to. It stays when
  the proof is a sign-in through the organization's own Google Workspace, and
  while the user is its only member.

  The proof applies only while the account still has the address it proved;
  if the address changed meanwhile, nothing is recorded.
  """
  def record_mailbox_proof(%User{} = user), do: prove_mailbox(user, records_mailbox_proof?(user))

  @doc """
  Records a mailbox proof (`record_mailbox_proof/1`) made by a sign-in through
  an identity the account already had. Someone SCIM renamed, whose provider now
  reports the new address, is still the person who set the account up, so they
  keep what they set up.
  """
  def record_returning_mailbox_proof(%User{} = user), do: record_mailbox_proof(%{user | scim_address_unproven: false})

  # Confirms `user` on a proof of its address, ending the credentials nobody
  # proved it for, and records the proof when `record?`. `identity` is the one
  # whose sign-in proved it, if any.
  defp prove_mailbox(user, record?, identity \\ %{})

  defp prove_mailbox(%User{confirmed_at: confirmed_at, email_verified_at: verified_at} = user, record?, identity)
       when is_nil(confirmed_at) or is_nil(verified_at) do
    unclaimed? = unclaimed_scim_account?(user)

    proof =
      [
        confirmed_at: confirmed_at || NaiveDateTime.truncate(NaiveDateTime.utc_now(), :second),
        scim_address_unproven: false
      ] ++
        if(record? or unclaimed?,
          do: [email_verified_at: verified_at || DateTime.truncate(DateTime.utc_now(), :second)],
          else: []
        )

    query = from(u in User, where: u.id == ^user.id and u.email == ^user.email)

    if unclaimed? or unproven_password?(user) do
      # A reset that proved the address meanwhile set a password worth keeping.
      write_mailbox_proof(
        user,
        from(u in query, where: is_nil(u.email_verified_at)),
        proof ++ [encrypted_password: User.unset_password_hash()],
        fn updated ->
          ids = revoke_unproven_credentials(user, unclaimed?, identity)
          # The owner's new credentials are issued in this same second. The lock
          # rejects stale issuers, so keep the previous second as the JWT cutoff.
          cutoff = advance_user_cutoff(user, DateTime.add(DateTime.utc_now(:second), -1))
          {%{updated | credentials_revoked_at: cutoff}, ids}
        end
      )
    else
      write_mailbox_proof(user, query, proof, fn updated -> {updated, []} end)
    end
  end

  defp prove_mailbox(%User{} = user, _record?, _identity), do: {:ok, user}

  # Ends the membership in the organization whose SCIM created `user`, whose
  # owner just claimed the account. Whoever could sign in to it before could
  # also accept an invitation, so how the membership was granted doesn't
  # matter. Callers checked `unclaimed_scim_account?/1`, which leaves out an
  # organization trusted for the address, and hold the user row, which SCIM
  # locks before it adds a member.
  #
  # An organization keeps its only member, or nobody could reach it. Being its
  # only admin isn't enough: SCIM can demote the others to hold on to a user,
  # and can name another admin. Automatic
  # enrollment may add the user back when they sign in through the
  # organization's provider themselves, so this leaves no deprovisioning marker.
  defp end_provisioned_membership(%User{provisioned_by_organization_id: nil}, _identity), do: :ok

  defp end_provisioned_membership(%User{provisioned_by_organization_id: organization_id} = user, identity) do
    with %Organization{} = organization <- Repo.get(Organization, organization_id),
         false <- issued_by_organization?(identity, organization),
         true <- other_members?(user, organization) do
      remove_user_from_organization(user, organization,
        enforce_last_admin: false,
        may_change_admins: true,
        actor: user,
        source: :account_claim
      )
    end

    :ok
  end

  defp other_members?(%User{id: user_id}, %Organization{id: organization_id}) do
    Repo.exists?(
      from(u in UserRole,
        join: r in Role,
        on: u.role_id == r.id,
        where: u.user_id != ^user_id and r.resource_type == "Organization" and r.resource_id == ^organization_id
      )
    )
  end

  defp issued_by_organization?(identity, %Organization{sso_provider: provider, sso_organization_id: issuer}) do
    is_binary(issuer) and {identity[:provider], identity[:provider_organization_id]} == {provider, issuer}
  end

  defp unproven_password?(%User{email_verified_at: nil, confirmed_at: nil}), do: true

  # A self-hosted instance may have confirmed sign-ups automatically, so an
  # account that could become an operator holds credentials nobody proved the
  # mailbox for until its first proof. Other accounts keep theirs: nothing
  # they hold grants operator access.
  defp unproven_password?(%User{email_verified_at: nil} = user),
    do: not Environment.tuist_hosted?() and records_mailbox_proof?(user)

  defp unproven_password?(_user), do: false

  # SCIM creates accounts confirmed, for any address the organization names,
  # and lets the organization's provider sign in to them. Until someone proves
  # the address, whatever the account holds may be the organization's rather
  # than the owner's. An organization trusted for the address's domain already
  # speaks for it, so its members keep what they set up.
  #
  # A password (only a reset sets one) or an identity at an instance provider
  # (linked only by the address) shows that the owner claimed the account
  # before proofs were recorded, so what it holds since may be the owner's.
  # An identity shows nothing once SCIM renamed the account, since it was
  # linked by the earlier address. SCIM can't rename one with a password.
  #
  # Where this holds, the proof is recorded on self-hosted instances too, or
  # every later proof would end the owner's own credentials again. That keeps
  # to the rule of `records_mailbox_proof?/1`: this proof ends the credentials
  # set up before it.
  defp unclaimed_scim_account?(%User{email_verified_at: nil} = user) do
    (not is_nil(user.provisioned_by_organization_id) or user.scim_address_unproven) and
      not provisioned_by_trusted_organization?(user) and
      not User.password_set?(user) and
      (user.scim_address_unproven or
         not Repo.exists?(
           from(i in Oauth2Identity, where: i.user_id == ^user.id and i.provider in [:github, :google, :apple])
         ))
  end

  defp unclaimed_scim_account?(_user), do: false

  defp provisioned_by_trusted_organization?(%User{provisioned_by_organization_id: nil}), do: false

  defp provisioned_by_trusted_organization?(%User{provisioned_by_organization_id: organization_id, email: email}) do
    case Repo.get(Organization, organization_id) do
      %Organization{} = organization -> SSOLoginDomainTrust.trusted_for_email?(organization, email)
      nil -> false
    end
  end

  # On a self-hosted instance the proof is recorded only for an address in the
  # operator domain, where it grants operator access, so the proof that grants
  # it is always the one that ends the credentials set up before it. Recorded
  # elsewhere, a domain configured later would make the account an operator
  # with those credentials in place.
  defp records_mailbox_proof?(%User{email: email}),
    do: Environment.tuist_hosted?() or (Environment.operator_email_domain_configured?() and operator_domain_email?(email))

  # Browser sessions, API credentials (see `revoke_user_api_credentials/1`),
  # passkeys, SSH keys, organization sign-in identities and access granted to
  # the personal account while the password was unproven are as unproven as
  # the password, so they end with it. What issues a credential for a
  # signed-in user does it under the user row lock, checking the sign-in again
  # (`issue_user_credential/2`, `issue_account_access/2`,
  # `Tuist.Accounts.UserMFA.lock_user/1`), so a request already under way can't add one afterwards.
  # On an unclaimed SCIM account, the membership in the organization that
  # created it ends too, unless `identity` is that organization's own.
  # Returns the live socket ids of the ended browser sessions to disconnect.
  defp revoke_unproven_credentials(%User{id: user_id} = user, unclaimed_scim_account?, identity \\ %{}) do
    if unclaimed_scim_account?, do: end_provisioned_membership(user, identity)
    live_socket_ids = revoke_stored_credentials(user)
    # A passkey signs in on its own.
    Repo.delete_all(from(p in Tuist.Accounts.UserPasskey, where: p.user_id == ^user_id))
    # So does an identity at an organization's own provider, which a signed-in
    # user can link without the provider asserting this address. Identities at
    # instance providers are linked only by the address, so they are the owner's,
    # unless SCIM changed the address since.
    identities = from(i in Oauth2Identity, where: i.user_id == ^user_id)

    Repo.delete_all(
      if(user.scim_address_unproven, do: identities, else: from(i in identities, where: i.provider in [:okta, :oauth2]))
    )

    # An authenticator app signs nobody in, but every sign-in asks for it, so
    # one the organization set up would lock the owner out. An account that
    # could become a self-hosted operator keeps its app: it may be the
    # operator's own, which control of the mailbox alone must not remove.
    if unclaimed_scim_account? and (Environment.tuist_hosted?() or not records_mailbox_proof?(user)) do
      Repo.delete_all(from(f in UserMFA, where: f.user_id == ^user_id))
    end

    # A GitHub connection made meanwhile is as unproven as the session that made it.
    Repo.delete_all(from(c in UserGitHubConnection, where: c.user_id == ^user_id))
    # An SSH key signs in to `ssh tuist.run`, and an approved request adds one.
    Repo.delete_all(from(r in SSHKeyRequest, where: r.user_id == ^user_id))
    Repo.delete_all(from(k in UserSSHKey, where: k.user_id == ^user_id))
    # A claimed agent registration keeps minting tokens for the account.
    Repo.update_all(from(r in AgentRegistration, where: r.claimed_by_user_id == ^user_id and r.status == :claimed),
      set: [status: :revoked, revoked_at: DateTime.truncate(DateTime.utc_now(), :second)]
    )

    revoke_personal_account_access(user)
    live_socket_ids
  end

  defp revoke_personal_account_access(%User{id: user_id} = user) do
    account = Account |> Repo.get_by(user_id: user_id) |> Repo.preload(:organization)

    if account do
      if account.organization, do: revoke_organization_access(account.organization, user)

      # The second before, for the reason `prove_mailbox/2` gives: an agent
      # claim issues the owner's account token right after the proof.
      revoked_at = DateTime.add(DateTime.truncate(DateTime.utc_now(), :second), -1)
      CredentialRevocation.revoke_account_credentials(account.id, revoked_at)

      # A repository linked through one of the installations exchanges its CI
      # identity for account tokens, and the runner connections run its jobs
      # here. A cache endpoint serves the owner's builds artifacts.
      for schema <- [
            OIDCTrustPolicy,
            AmpWorkspaceConnection,
            SelfHostedClient,
            WebhookEndpoint,
            AccountCacheEndpoint,
            GitHubAppInstallation,
            Tuist.Origin.Installation,
            Tuist.Entire.Installation,
            Tuist.Runners.Buildkite.Installation,
            Tuist.Runners.Bitrise.Connection
          ] do
        Repo.delete_all(from(row in schema, where: row.account_id == ^account.id))
      end

      # The poller hands back the jobs waiting on a disabled connection, then
      # deletes it. Connecting the same instance before that reuses the row, and
      # keeps an API token the form leaves blank.
      Repo.update_all(from(c in Tuist.Runners.GitLab.Connection, where: c.account_id == ^account.id),
        set: [enabled: false, api_token: nil]
      )

      # Sessions of these exchange their provider's identity for account access.
      # Sandboxes refer to them, so they are disabled rather than deleted; the
      # owner can connect their own. A repository setup holds no credential.
      {:ok, _} = DevinIntegrations.revoke(account.id)
      {:ok, _} = AmpIntegrations.revoke(account.id)

      Repo.update_all(
        from(e in AgentEnvironment, where: e.account_id == ^account.id and e.kind != :repository_setup),
        set: [enabled: false]
      )

      # A sandbox port's access token is bound to its viewer, who stays the
      # same user, so only a new generation ends it.
      Repo.update_all(
        from(p in ExposedPort, join: s in assoc(p, :sandbox), where: s.account_id == ^account.id),
        inc: [token_generation: 1]
      )
    end
  end

  # Whoever held the account before its owner proved the address could let others
  # into its organization, or make its sign-in depend on a provider they control.
  # The audit entries name the owner, whose claim ends that access.
  defp revoke_organization_access(%Organization{id: organization_id} = organization, owner) do
    attribution = [actor: owner, source: :account_claim]
    Repo.delete_all(from(i in Invitation, where: i.organization_id == ^organization_id))

    for member <- get_organization_members(organization), member.id != owner.id do
      opts = [enforce_last_admin: false, may_change_admins: true] ++ attribution
      :ok = remove_user_from_organization(member, organization, opts)
    end

    Repo.update_all(from(o in Organization, where: o.id == ^organization_id),
      set: [
        sso_provider: nil,
        sso_organization_id: nil,
        sso_enforced: false,
        sso_login_domain: nil,
        sso_login_domain_verification_token: nil,
        sso_login_domain_verified_at: nil,
        sso_login_domain_last_verified_at: nil,
        sso_automatic_enrollment: false,
        sso_default_role: "user",
        oauth2_client_id: nil,
        oauth2_client_authentication_method: :client_secret_basic,
        oauth2_encrypted_client_secret: nil,
        oauth2_authorize_url: nil,
        oauth2_token_url: nil,
        oauth2_user_info_url: nil
      ]
    )

    # An admin decides what the other roles allow, so those return to the defaults.
    defaults = OrganizationRole.preset_entries(organization_id)
    {_, replaced} = Repo.delete_all(from(r in OrganizationRole, where: r.organization_id == ^organization_id, select: r))
    Repo.insert_all(OrganizationRole, defaults)

    for role <- replaced do
      %{permissions: permissions} = Enum.find(defaults, &(&1.preset == role.preset))
      record_permissions_change!(organization, role, permissions, attribution)
    end

    # Agents send code to these providers. Models and routes go with them.
    Repo.delete_all(from(c in OrganizationAIConnection, where: c.organization_id == ^organization_id))
  end

  defp write_mailbox_proof(user, query, changes, on_write) do
    result =
      Repo.transaction(fn ->
        case Repo.update_all(query, set: changes) do
          {1, _} -> on_write.(struct(user, changes))
          {0, _} -> {user, []}
        end
      end)

    with {:ok, {user, live_socket_ids}} <- result do
      disconnect_sessions(live_socket_ids)
      {:ok, user}
    end
  end

  # A revoked session's live socket is told to disconnect once the revocation
  # is committed; a reconnect before that would still find the session. Inside
  # a caller's transaction, the caller calls `disconnect_revoked_sessions/0`
  # after it.
  defp disconnect_sessions(live_socket_ids, redirecting_transport \\ nil) do
    if Repo.in_transaction?() do
      Process.put(@revoked_sessions_key, Process.get(@revoked_sessions_key, []) ++ live_socket_ids)
    else
      # Let the initiating LiveView deliver its redirect before the browser
      # closes that transport. Every other tab must disconnect immediately.
      Enum.each(live_socket_ids, fn id ->
        if redirecting_transport,
          do: Tuist.Web.endpoint().broadcast_from(redirecting_transport, id, "disconnect", %{}),
          else: Tuist.Web.endpoint().broadcast(id, "disconnect", %{})
      end)
    end
  end

  @doc """
  Disconnects the live sockets of sessions that a mailbox proof made inside
  the caller's transaction revoked. Call it after that transaction.
  """
  def disconnect_revoked_sessions do
    disconnect_sessions(Process.delete(@revoked_sessions_key) || [])
  end

  @doc """
  Whether `provider` is configured by the instance, so that its verified emails
  prove control of the address. Organization-configured providers (Okta and
  custom OAuth2) are not.
  """
  def instance_email_provider?(provider), do: provider in [:google, :github, :apple]

  @doc """
  Confirms a user by the given token.

  If the token matches, the user account is marked as confirmed
  and the token is deleted.
  """
  def confirm_user(token) do
    result =
      Repo.transact(fn ->
        user = lock_email_token_user(token, "confirm")
        changeset = User.confirm_changeset(user)

        changeset =
          if records_mailbox_proof?(user), do: changeset, else: Changeset.delete_change(changeset, :email_verified_at)

        Repo.delete_all(UserToken.by_user_and_contexts_query(user, ["confirm"]))
        Repo.update(changeset)
      end)

    case result do
      {:ok, user} -> {:ok, user}
      {:error, _} -> :error
    end
  end

  ## Reset password

  @doc ~S"""
  Delivers the reset password email to the given user.

  ## Examples

      iex> deliver_user_reset_password_instructions(user, &url(~p"/users/reset_password/#{&1}"))
      {:ok, %{to: ..., body: ...}}

  """
  def deliver_user_reset_password_instructions(%{user: %User{} = user, reset_password_url: reset_password_url})
      when is_function(reset_password_url, 1) do
    # Serialize issuance and consumption across replicas. Mail delivery stays
    # outside the transaction so a slow provider does not hold a database lock.
    {:ok, issued} =
      Repo.transaction(fn ->
        Repo.one!(from(u in User, where: u.id == ^user.id, lock: "FOR UPDATE", select: u.id))

        if not recently_sent_reset_password_instructions?(user) do
          Repo.delete_all(UserToken.by_user_and_contexts_query(user, ["reset_password"]))
          {encoded_token, user_token} = UserToken.build_email_token(user, "reset_password")
          {encoded_token, Repo.insert!(user_token)}
        end
      end)

    case issued do
      nil ->
        :ok

      {encoded_token, user_token} ->
        case UserNotifier.deliver_reset_password_instructions(%{
               user: user,
               reset_password_url: reset_password_url.(encoded_token)
             }) do
          {:ok, email} ->
            email

          {:error, _reason} ->
            # Do not let an undelivered token suppress retries during the cooldown.
            Repo.delete!(user_token, allow_stale: true)
            # Bamboo API errors may include the recipient and reset URL.
            Logger.error("Password reset email delivery failed")
            {:error, :delivery_failed}
        end
    end
  end

  @doc """
  Gets the user by reset password token.

  ## Examples

      iex> get_user_by_reset_password_token("validtoken")
      %User{}

      iex> get_user_by_reset_password_token("invalidtoken")
      nil

  """
  def get_user_by_reset_password_token(token), do: email_token_user(token, "reset_password")

  defp email_token_user(token, context) do
    case UserToken.verify_email_token_query(token, context) do
      {:ok, query} -> Repo.one(query)
      :error -> nil
    end
  end

  defp lock_email_token_user(token, context) do
    user = email_token_user(token, context) || Repo.rollback(:invalid_token)
    Repo.one(from(u in User, where: u.id == ^user.id, lock: "FOR UPDATE")) || Repo.rollback(:invalid_token)
    # The link may have expired, been consumed or changed mailbox while we waited.
    email_token_user(token, context) || Repo.rollback(:invalid_token)
  end

  @doc """
  Resets the user password using a currently valid reset token.

  ## Examples

      iex> reset_user_password(token, %{password: "new long password", password_confirmation: "new long password"})
      {:ok, %{user: %User{}, revoked_session_live_socket_ids: []}}

      iex> reset_user_password(token, %{password: "valid", password_confirmation: "not the same"})
      {:error, %Ecto.Changeset{}}

  """
  def reset_user_password(token, attrs) when is_binary(token) do
    Repo.transaction(fn ->
      user = lock_email_token_user(token, "reset_password")
      unclaimed? = unclaimed_scim_account?(user)
      unproven? = unclaimed? or unproven_password?(user)

      changeset = reset_password_changeset(user, attrs, unclaimed? or records_mailbox_proof?(user))

      updated_user =
        case Repo.update(changeset) do
          {:ok, user} -> user
          {:error, changeset} -> Repo.rollback(changeset)
        end

      revoked_session_live_socket_ids =
        if unproven? do
          revoke_unproven_credentials(user, unclaimed?)
        else
          revoke_stored_credentials(user)
        end

      cutoff = advance_user_cutoff(user, DateTime.utc_now(:second))

      %{
        user: %{updated_user | credentials_revoked_at: cutoff},
        revoked_session_live_socket_ids: revoked_session_live_socket_ids
      }
    end)
  end

  # The link proves the mailbox, so it confirms the account too.
  defp reset_password_changeset(user, attrs, record_proof?) do
    changeset =
      user
      |> User.password_changeset(attrs)
      |> Changeset.put_change(
        :confirmed_at,
        user.confirmed_at || NaiveDateTime.truncate(NaiveDateTime.utc_now(), :second)
      )
      |> Changeset.put_change(:scim_address_unproven, false)

    if record_proof?,
      do: Changeset.put_change(changeset, :email_verified_at, DateTime.truncate(DateTime.utc_now(), :second)),
      else: changeset
  end

  @doc """
  Revokes the credentials that act for the user and outlive browser sessions:
  CLI, app, OAuth and agent tokens, and device codes.

  `credentials_revoked_at` rejects every user-issued JWT authenticated at or
  before now (see `credentials_revoked?/2`), including access tokens, which are
  not stored, and tokens a refresh racing this call mints from a revoked one.
  The stored refresh tokens and OAuth grants are also deleted or revoked so
  they stop rotating. Account tokens share `guardian_tokens` with an account
  ID as `sub`, which can equal a user ID, so they are excluded by their `type`
  claim. Callers hold the user row lock.
  """
  def revoke_user_api_credentials(%User{} = user) do
    advance_user_cutoff(user, DateTime.utc_now(:second))
    revoke_stored_api_credentials(user)
  end

  defp advance_user_cutoff(user, at) do
    query = from(u in User, where: u.id == ^user.id, select: u.credentials_revoked_at)
    {1, [cutoff]} = CredentialRevocation.advance_cutoff(query, at)
    cutoff
  end

  defp revoke_stored_credentials(user) do
    session_tokens = Repo.all(UserToken.by_user_and_contexts_query(user, ["session"]))
    Repo.delete_all(UserToken.by_user_and_contexts_query(user, :all))
    revoke_stored_api_credentials(user)
    Enum.map(session_tokens, &UserToken.live_socket_id/1)
  end

  defp revoke_stored_api_credentials(%User{id: id}) do
    sub = to_string(id)

    Repo.delete_all(
      from(t in "guardian_tokens",
        where: t.sub == ^sub and fragment("coalesce(?->>'type', '') <> 'account'", t.claims)
      )
    )

    CredentialRevocation.revoke_oauth_tokens(from(t in Boruta.Ecto.Token, where: t.sub == ^sub), DateTime.utc_now())
    Repo.delete_all(from(d in DeviceCode, where: d.user_id == ^id))
    :ok
  end

  @doc """
  Whether `claims` were authenticated at or before the user or account's last credential
  revocation. Refreshed tokens carry the `auth_time` of the token they replace,
  so refreshing cannot move a credential past a revocation.
  """
  def credentials_revoked?(%{credentials_revoked_at: nil}, _claims), do: false

  def credentials_revoked?(%{credentials_revoked_at: revoked_at}, claims) do
    case Map.get(claims, "auth_time") || Map.get(claims, "iat") do
      authenticated_at when is_integer(authenticated_at) -> authenticated_at <= DateTime.to_unix(revoked_at)
      _ -> true
    end
  end

  defp recently_sent_reset_password_instructions?(%User{id: user_id}) do
    Repo.exists?(
      from(t in UserToken,
        where:
          t.user_id == ^user_id and
            t.context == "reset_password" and
            t.inserted_at > ago(@reset_password_delivery_cooldown_in_minutes, "minute")
      )
    )
  end

  defp generate_random_string(length) do
    length
    |> :crypto.strong_rand_bytes()
    |> Base.url_encode64(padding: false)
    |> binary_part(0, length)
  end

  # Older deletion paths only understand the account link. Unlinked users
  # have no such fallback, even if issuance is subsequently paused.
  def token_creator(%User{account: account} = user, kind) do
    if is_nil(account) or Environment.identity_readers_ready?(), do: {user.id, kind}, else: {nil, nil}
  end

  def token_creator(nil, kind), do: {nil, kind}

  @doc """
  Creates a new account token with fine-grained permissions.

  ## Parameters
  - `account` - The account that owns the token
  - `scopes` - List of scope strings (e.g., ["project:cache:read", "account:members:read"])
  - `created_by_account` - Optional account that created this token (for tracking)
  - `created_by_user` - Authenticated creator, independent of the owning organization
  - `creator_kind` - Issuance path, never taken from the request body
  - `name` - Optional friendly name for the token
  - `expires_at` - Optional expiration datetime
  - `all_projects` - When true, token has access to all projects (default: false)
  - `project_ids` - List of project IDs to restrict access to (only used when all_projects is false)
  """
  def create_account_token(%{account: %Account{} = account, scopes: scopes} = params, opts \\ []) do
    preload = Keyword.get(opts, :preload, [])
    token_hash = Base64.encode(:crypto.strong_rand_bytes(20))

    # The bcrypt hash stays alongside the digest so that a rollback to a
    # release that only knows bcrypt still verifies this token.
    encrypted_token_hash =
      Bcrypt.hash_pwd_salt(token_hash <> Environment.secret_key_password())

    creator = Map.get(params, :created_by_user)
    created_by_account = if creator, do: creator.account, else: Map.get(params, :created_by_account)
    {creator_id, kind} = token_creator(creator, Map.get(params, :creator_kind, if(creator, do: "user")))
    name = Map.get(params, :name)
    expires_at = Map.get(params, :expires_at)
    all_projects = Map.get(params, :all_projects, false)
    project_ids = Map.get(params, :project_ids, [])

    token_changeset =
      AccountToken.create_changeset(%{
        account_id: account.id,
        created_by_account_id: created_by_account && created_by_account.id,
        created_by_user_id: creator_id,
        creator_kind: kind,
        encrypted_token_hash: encrypted_token_hash,
        token_digest: account_token_digest(token_hash),
        scopes: scopes,
        name: name,
        expires_at: expires_at,
        all_projects: all_projects
      })

    result =
      Multi.new()
      |> Multi.insert(:token, token_changeset)
      |> Multi.run(:project_associations, fn _repo, %{token: token} ->
        Enum.each(project_ids, fn project_id ->
          %{account_token_id: token.id, project_id: project_id}
          |> AccountTokenProject.create_changeset()
          |> Repo.insert!()
        end)

        {:ok, :created}
      end)
      |> Multi.run(:audit, fn _repo, %{token: token} ->
        audit_account_token_creation(account, token, creator || created_by_account)
        {:ok, :ok}
      end)
      |> Repo.transaction()

    case result do
      {:ok, %{token: token}} ->
        token = Repo.preload(token, preload)
        {:ok, {token, "tuist_#{token.id}_#{token_hash}"}}

      {:error, :token, changeset, _changes} ->
        {:error, changeset}
    end
  end

  # Remote builds also mint short-lived project credentials without an issuer.
  defp audit_account_token_creation(account, token, issuer) do
    if issuer ||
         Enum.any?(token.scopes, &(&1 in ~w(account:secrets:read account:secrets:write account:audit_log:read))) do
      actor =
        case issuer do
          %Account{user_id: id} when not is_nil(id) -> %User{id: id}
          other -> other
        end

      Audit.record!(account.id, "created", "account_token", token.id, actor, %{
        "name" => token.name,
        "scopes" => token.scopes,
        "all_projects" => token.all_projects
      })
    end
  end

  @doc """
  Retrieves and validates an account token from its full token string.

  Returns `{:ok, token}` if valid, or `{:error, reason}` where reason is one of:
  - `:not_found` - Token does not exist
  - `:expired` - Token has expired
  - `:invalid_token` - Token format is invalid or hash doesn't match
  """
  def account_token(full_token, opts \\ []) do
    preload = Keyword.get(opts, :preload, []) ++ [:account_token_projects]

    with [_audience, token_id, token_hash] <- String.split(full_token, "_"),
         {:ok, _} <- UUIDv7.cast(token_id),
         token = AccountToken |> Repo.get(token_id) |> Repo.preload(preload),
         :active <- account_token_state(token),
         true <- verify_pass(token, token_hash) do
      {:ok, token}
    else
      state when state in [:not_found, :expired, :inactive_user] -> {:error, state}
      _ -> {:error, :invalid_token}
    end
  end

  defp account_token_state(nil), do: :not_found

  defp account_token_state(%AccountToken{} = token) do
    if account_token_expired?(token) do
      :expired
    else
      token = Repo.preload(token, account: :user, created_by_account: :user)

      if account_owner_inactive?(token.account) or creator_inactive?(token),
        do: :inactive_user,
        else: :active
    end
  end

  @doc """
  Whether the account's tokens stopped working because its person was
  deactivated. An organization other people belong to keeps its tokens.
  Expects `account.user` to be preloaded.
  """
  def account_owner_inactive?(%Account{user: %User{active: false} = user, organization_id: organization_id}) do
    is_nil(organization_id) or not organization_shared?(%Organization{id: organization_id}, user)
  end

  def account_owner_inactive?(_account), do: false

  defp creator_inactive?(%AccountToken{created_by_account: %Account{user: %User{active: false}}}), do: true

  # Unclassified tokens retain the legacy check above. Never infer system issuance from a missing user.
  defp creator_inactive?(%AccountToken{created_by_user_id: nil, creator_kind: kind}),
    do: kind not in [nil, "remote_build", "scim"]

  # Reuse the loaded user while linked, denying conflicting provenance.
  defp creator_inactive?(%AccountToken{created_by_account: %Account{user: %User{id: linked}}, created_by_user_id: id}),
    do: linked != id

  defp creator_inactive?(%AccountToken{created_by_user_id: id}) do
    not Repo.exists?(from(u in User, where: u.id == ^id and u.active))
  end

  @doc """
  Lists account tokens for a given account with pagination support via Flop.
  """
  def list_account_tokens(%Account{} = account, attrs \\ %{}) do
    base_query =
      from(t in AccountToken,
        where: t.account_id == ^account.id,
        preload: [:projects, :created_by_account]
      )

    Flop.validate_and_run!(base_query, attrs, for: AccountToken)
  end

  @doc """
  Gets a specific account token by ID for a given account.
  """
  def get_account_token(%Account{} = account, token_id, opts \\ []) do
    preload = Keyword.get(opts, :preload, [:projects, :created_by_account])

    case UUIDv7.cast(token_id) do
      {:ok, token_id} ->
        case Repo.one(
               from(t in AccountToken,
                 where: t.id == ^token_id and t.account_id == ^account.id,
                 preload: ^preload
               )
             ) do
          nil -> {:error, :not_found}
          token -> {:ok, token}
        end

      _ ->
        {:error, :not_found}
    end
  end

  @doc """
  Gets a specific account token by name for a given account.
  """
  def get_account_token_by_name(%Account{} = account, token_name, opts \\ []) do
    preload = Keyword.get(opts, :preload, [:projects, :created_by_account])

    case Repo.one(
           from(t in AccountToken,
             where: t.name == ^token_name and t.account_id == ^account.id,
             preload: ^preload
           )
         ) do
      nil -> {:error, :not_found}
      token -> {:ok, token}
    end
  end

  @doc """
  Deletes (revokes) an account token.
  """
  def delete_account_token(%AccountToken{} = token) do
    Repo.delete(token, allow_stale: true)
  end

  def live_account_tokens do
    from(t in AccountToken, where: is_nil(t.expires_at) or t.expires_at > ^DateTime.utc_now())
  end

  @doc """
  Checks if the token has expired.
  """
  def account_token_expired?(%AccountToken{expires_at: nil}), do: false

  def account_token_expired?(%AccountToken{expires_at: expires_at}) do
    DateTime.compare(expires_at, DateTime.utc_now()) != :gt
  end

  # The secret is 20 random bytes, so a keyed SHA-256 digest resists guessing
  # as well as bcrypt does and takes microseconds instead of the 0.3 s or more
  # bcrypt costs a server pod on every cache miss. A token created before
  # digests existed is checked with bcrypt once and gets its digest then.
  defp verify_pass(%AccountToken{token_digest: digest}, token_hash) when is_binary(digest) do
    Plug.Crypto.secure_compare(account_token_digest(token_hash), digest)
  end

  defp verify_pass(%AccountToken{} = token, token_hash) do
    verified =
      TokenVerificationCache.verify_pass(
        token_hash <> Environment.secret_key_password(),
        token.encrypted_token_hash
      )

    if verified do
      Repo.update_all(from(t in AccountToken, where: t.id == ^token.id and is_nil(t.token_digest)),
        set: [token_digest: account_token_digest(token_hash)]
      )
    end

    verified
  end

  defp account_token_digest(token_hash) do
    key = :crypto.mac(:hmac, :sha256, Environment.secret_key_password(), "tuist account token")
    :crypto.mac(:hmac, :sha256, key, token_hash)
  end

  def avatar_color(nil), do: "gray"

  def avatar_color(%Account{name: name}) do
    index = :erlang.phash2(name, Enum.count(available_avatar_colors()))

    Enum.at(available_avatar_colors(), index)
  end

  defp available_avatar_colors do
    ~w(gray red orange yellow azure blue purple pink)
  end

  @okta_authorize_path "/oauth2/v1/authorize"
  @okta_token_path "/oauth2/v1/token"
  @okta_userinfo_path "/oauth2/v1/userinfo"

  @entra_authority "https://login.microsoftonline.com"
  @entra_user_info_url "https://graph.microsoft.com/oidc/userinfo"
  @entra_tenant_regex ~r/\A[a-zA-Z0-9][a-zA-Z0-9._-]*\z/

  def oauth2_config_for_organization(
        %Organization{
          sso_provider: provider,
          sso_organization_id: sso_organization_id,
          oauth2_client_id: client_id,
          oauth2_authorize_url: authorize_url,
          oauth2_token_url: token_url,
          oauth2_user_info_url: user_info_url
        } = organization
      )
      when provider in [:okta, :oauth2] and not is_nil(sso_organization_id) and not is_nil(client_id) and
             not is_nil(authorize_url) and not is_nil(token_url) and not is_nil(user_info_url) do
    with {:ok, client_authentication} <- oauth2_client_authentication(organization) do
      site = if provider == :okta, do: "https://#{sso_organization_id}", else: sso_organization_id

      {:ok,
       %{
         site: site,
         provider_organization_id: sso_organization_id,
         client_id: client_id,
         client_authentication: client_authentication,
         fallback_client_secret: fallback_client_secret(organization),
         authorize_url: authorize_url,
         token_url: token_url,
         user_info_url: user_info_url
       }}
    end
  end

  def oauth2_config_for_organization(_organization) do
    {:error, :oauth2_not_configured}
  end

  defp oauth2_client_authentication(%Organization{oauth2_client_authentication_method: :private_key_jwt}),
    do: {:ok, :private_key_jwt}

  defp oauth2_client_authentication(%Organization{oauth2_encrypted_client_secret: secret}) when is_binary(secret),
    do: {:ok, {:client_secret_basic, secret}}

  defp oauth2_client_authentication(_organization), do: {:error, :oauth2_not_configured}

  # The secret an organization stored before switching to `private_key_jwt`,
  # used only when its provider rejects Tuist's key, until the key first works.
  defp fallback_client_secret(%Organization{
         oauth2_client_authentication_method: :private_key_jwt,
         oauth2_encrypted_client_secret: secret
       })
       when is_binary(secret), do: secret

  defp fallback_client_secret(_organization), do: nil

  @doc """
  Deletes the client secret an organization kept after switching to
  `private_key_jwt`, once its provider has accepted Tuist's key. Does nothing
  if the organization switched back to a client secret in the meantime.
  """
  def delete_oauth2_client_secret_after_key_sign_in(%Organization{id: id}) do
    {count, _} =
      Repo.update_all(
        from(o in Organization,
          where:
            o.id == ^id and o.oauth2_client_authentication_method == :private_key_jwt and
              not is_nil(o.oauth2_encrypted_client_secret)
        ),
        set: [oauth2_encrypted_client_secret: nil, updated_at: NaiveDateTime.utc_now()]
      )

    count
  end

  def okta_authorize_url(domain), do: "https://#{domain}#{@okta_authorize_path}"
  def okta_token_url(domain), do: "https://#{domain}#{@okta_token_path}"
  def okta_userinfo_url(domain), do: "https://#{domain}#{@okta_userinfo_path}"

  @doc """
  Microsoft Entra ID is a standards-compliant OpenID Connect provider, so it is
  stored as a `:oauth2` organization. These helpers derive the endpoints from
  the directory (tenant) identifier so administrators enter one value instead
  of three URLs. The site is the `iss` value Entra puts in its v2.0 tokens.
  """
  def entra_site_url(tenant), do: "#{@entra_authority}/#{tenant}/v2.0"
  def entra_authorize_url(tenant), do: "#{@entra_authority}/#{tenant}/oauth2/v2.0/authorize"
  def entra_token_url(tenant), do: "#{@entra_authority}/#{tenant}/oauth2/v2.0/token"
  def entra_userinfo_url, do: @entra_user_info_url

  def valid_entra_tenant?(tenant) when is_binary(tenant), do: Regex.match?(@entra_tenant_regex, tenant)
  def valid_entra_tenant?(_tenant), do: false

  @doc """
  Returns the directory (tenant) identifier when the organization's stored
  configuration is exactly what `entra_*_url/1` would generate, and `nil`
  otherwise.

  The match has to be exact. An organization that points at Entra through
  hand-entered endpoints keeps the generic form, because rewriting its stored
  URLs would change `sso_organization_id` — the issuer that linked identities
  are keyed on — and strand every existing member.
  """
  def entra_tenant(%Organization{sso_provider: :oauth2} = organization) do
    with tenant when is_binary(tenant) <- entra_tenant_from_site(organization.sso_organization_id),
         true <- organization.oauth2_authorize_url == entra_authorize_url(tenant),
         true <- organization.oauth2_token_url == entra_token_url(tenant),
         true <- organization.oauth2_user_info_url == entra_userinfo_url() do
      tenant
    else
      _ -> nil
    end
  end

  def entra_tenant(_organization), do: nil

  defp entra_tenant_from_site(site) when is_binary(site) do
    case String.split(site, "/") do
      ["https:", "", "login.microsoftonline.com", tenant, "v2.0"] ->
        if valid_entra_tenant?(tenant), do: tenant

      _ ->
        nil
    end
  end

  defp entra_tenant_from_site(_site), do: nil

  def sso_organization_for_user_email(email) do
    with {:ok, user} <- get_user_by_email(email),
         organization when not is_nil(organization) <- user_sso_organization(user) do
      {:ok, organization}
    else
      _ ->
        sso_organization_for_email_domain(email)
    end
  end

  defp sso_organization_for_email_domain(email) do
    case SSOLoginDomainTrust.discover(email_domain(email)) do
      :unbound -> unbound_sso_organization_for_email_domain(email)
      result -> result
    end
  end

  defp unbound_sso_organization_for_email_domain(email) do
    case email_domain(email) do
      nil ->
        {:error, :not_found}

      domain ->
        verified_organization =
          Repo.one(
            from(o in Organization,
              where: o.sso_provider in [:okta, :oauth2],
              where: o.sso_login_domain == ^domain and not is_nil(o.sso_login_domain_verified_at),
              limit: 1
            )
          )

        case verified_organization do
          %Organization{} = organization -> {:ok, organization}
          nil -> {:error, :not_found}
        end
    end
  end

  def sso_automatic_enrollment_allowed?(%Organization{sso_automatic_enrollment: false}, _email), do: false

  def sso_automatic_enrollment_allowed?(%Organization{sso_provider: :google}, _email), do: true

  def sso_automatic_enrollment_allowed?(%Organization{} = organization, email) do
    SSOLoginDomainTrust.trusted_for_email?(organization, email)
  end

  @doc """
  Whether automatic enrollment admits `user` to `organization`: it allows
  their email, and the organization's SCIM provisioning hasn't deprovisioned
  them since an explicit grant last added them.
  """
  def sso_automatically_enrolls?(%Organization{} = organization, %User{} = user) do
    sso_automatic_enrollment_allowed?(organization, user.email) and
      not Repo.exists?(scim_deprovision_query(organization.id, user.id))
  end

  @doc """
  Records that `organization`'s SCIM provisioning deprovisioned `user`, so
  automatic enrollment skips them until an explicit grant adds them back.
  """
  def record_scim_deprovision(%User{id: user_id}, %Organization{id: organization_id}) do
    Repo.insert_all("organization_scim_deprovisions", [%{organization_id: organization_id, user_id: user_id}],
      on_conflict: :nothing
    )

    :ok
  end

  defp scim_deprovision_query(organization_id, user_id) do
    from(d in "organization_scim_deprovisions",
      where: d.organization_id == ^organization_id and d.user_id == ^user_id,
      select: 1
    )
  end

  defp sso_enrollment_predicate(%Organization{sso_automatic_enrollment: false}), do: fn _email -> false end
  defp sso_enrollment_predicate(%Organization{sso_provider: :google}), do: fn _email -> true end

  # Resolve shared trust once for member-list filtering, not once per member.
  # This closure is request-local and never caches an authorization decision.
  defp sso_enrollment_predicate(organization) do
    trusted? = SSOLoginDomainTrust.trusted?(organization)
    domain = organization.sso_login_domain

    fn email ->
      trusted? and email_domain(email) == domain
    end
  end

  def sso_new_user_enrollment_allowed?(%Organization{} = organization, email, invitation?) when is_boolean(invitation?) do
    trusted_email_domain? = sso_identity_linking_allowed?(organization, email)

    trusted_email_domain? and
      (sso_automatic_enrollment_allowed?(organization, email) or invitation?)
  end

  def sso_new_user_enrollment_allowed?(_organization, _email, _invitation?), do: false

  # DNS control or explicit self-hosted instance policy establishes domain trust:
  # https://workos.com/docs/authkit/identity-linking#domain-verification
  def sso_identity_linking_allowed?(%Organization{} = organization, email) do
    SSOLoginDomainTrust.trusted_for_email?(organization, email)
  end

  defp email_domain(email) when is_binary(email) do
    case String.split(email, "@") do
      [_username, domain] -> normalize_sso_login_domain(domain)
      _ -> nil
    end
  end

  defp email_domain(_email), do: nil

  defp user_sso_organization(user) do
    user_organizations = get_user_organization_accounts(user)

    Enum.find_value(user_organizations, fn %{organization: organization} ->
      if organization.sso_provider in [:okta, :oauth2] && organization.sso_organization_id do
        organization
      end
    end)
  end

  def delete_account!(%Account{} = account) do
    cond do
      user?(account) ->
        case get_user_by_id(account.user_id) do
          %User{account: %Account{} = current} = user when current.id == account.id and current.name == account.name ->
            delete_user(user)

          _ ->
            {:error, :stale_identity}
        end

      organization?(account) ->
        {:ok, account_organization} = get_organization_by_id(account.organization_id)
        delete_organization!(account_organization)
    end
  end

  # Runs before the deletion, not after it like the storage purges: the
  # `kura_servers` rows cascade with the account, and the reconciler needs them
  # to reach the cluster. Destroying afterwards would find nothing to destroy
  # and leave the instance running forever.
  defp destroy_account_kura_servers(account) do
    Kura.destroy_servers_for_account(account.id)
    :ok
  rescue
    e ->
      Logger.warning(
        "failed to destroy Kura servers on account deletion (account_id=#{account.id}): #{Exception.message(e)}"
      )

      :ok
  end

  # The rows have cascaded away and handle-based sweeps cannot find these
  # account-ID prefixes. Attempt each purge even if another store is down.
  defp purge_account_storage(account) do
    purges = [
      volume_masters: fn ->
        Tuist.Storage.delete_all_objects(Tuist.Runners.volume_master_object_prefix(account.id), account)
      end,
      actions_cache: fn -> Tuist.Runners.ActionsCache.purge_account(account) end,
      gitlab_cache: fn -> Tuist.Storage.delete_all_objects(GitLabCache.account_prefix(account), account) end,
      sandbox_archives: fn -> SandboxArchives.purge_account(account) end,
      simulator_artifacts: fn -> SimulatorArtifacts.purge_account(account) end,
      remote_build_sources: fn -> Tuist.Storage.delete_all_objects(RemoteBuilds.source_prefix(account.id), account) end,
      saved_simulators: fn ->
        Tuist.Storage.delete_all_objects(Tuist.Sandboxes.Simulators.saved_prefix(account.id), account)
      end
    ]

    Enum.each(purges, fn {family, purge} ->
      try do
        purge.()
      rescue
        e ->
          Logger.warning(
            "failed to purge #{family} on account deletion (account_id=#{account.id}): #{inspect(e.__struct__)}"
          )
      end
    end)
  end

  def organization?(account), do: !is_nil(account.organization_id)
  def user?(account), do: !is_nil(account.user_id)

  @doc """
  Whether a person deleted the organization on their account. What is left is
  their username and authorship: nobody holds a permission on it, so nothing
  can be created there, and only the person's own settings open for it.
  """
  def organization_deleted?(%Account{organization_deleted_at: deleted_at}), do: not is_nil(deleted_at)

  @doc """
  The account a user lands on: their own, or the first organization they belong
  to once they deleted theirs. Nil when they belong to none.
  """
  def home_account(%User{account: account} = user) do
    if is_nil(account) or organization_deleted?(account) do
      user |> get_user_organization_accounts() |> Enum.map(& &1.account) |> List.first()
    else
      account
    end
  end

  @doc """
  Lists all account cache endpoints for the given account and cache technology.
  """
  def list_account_cache_endpoints(%Account{} = account, technology \\ :default) do
    Repo.all(
      from(e in AccountCacheEndpoint,
        where: e.account_id == ^account.id and e.technology == ^technology
      )
    )
  end

  @doc """
  Returns whether custom cache endpoints are available for the given account.
  """
  def custom_cache_endpoints_available?(%Account{} = account) do
    if Environment.tuist_hosted?() do
      case Billing.get_current_active_subscription(account) do
        %{plan: :enterprise} -> true
        _ -> false
      end
    else
      false
    end
  end

  @doc """
  The cache endpoints for an account handle, plus whether a dedicated instance
  is expected to start serving shortly.

  `technology` is how the client is routed:

  - `:kura`, the default, for clients that no longer send the `kura` client
    feature flag. They get the account's Kura endpoints and never the
    Tuist-hosted legacy cache nodes: while no instance is serving, a
    lifecycle-managed account gets no endpoints, and an account that has never
    routed through Kura gets only its own custom endpoints.
  - `:kura_with_legacy_fallback` for earlier clients that send the `kura` client
    feature flag. They get the account's Kura endpoints, and the Tuist-hosted
    legacy cache nodes while no instance is serving.
  - `:legacy` for earlier clients that do not. They get the account's custom
    endpoints, or the Tuist-hosted legacy cache nodes.

  With the `legacy_cache_clients_on_kura` flag, both earlier routings get the
  account's stable Kura hostname instead, unless the account uses custom or
  self-hosted endpoints.

  Custom endpoints are only returned when:
  - The account exists
  - The account is on the enterprise plan when Tuist-hosted
  - The account has `custom_cache_endpoints_enabled` set to `true`
  - The account has at least one custom cache endpoint configured

  Preview environments use the same routing as production: a `kura_servers`
  row per account points at the preview's `KuraInstance`, and the Lua hook
  enforces tenant matching strictly.

  `provisioning` is true when the account is under the demand-driven Kura
  lifecycle and has no Kura endpoint right now: archived and just asked for by
  this very request, still rolling out, or draining. Clients use it to decide
  how long to cache the answer, because caching a transient absence for the
  usual interval leaves a build on the wrong lane long after its instance is
  back.

  It is deliberately not true for an account that has no instance and is not
  getting one, so a region at capacity does not turn every refused account into
  a poller.
  """
  def get_cache_resolution_for_handle(account_handle, technology \\ :kura, origin \\ nil) do
    cond do
      not Environment.tuist_hosted?() ->
        %{endpoints: CacheEndpoints.active_endpoint_urls(), provisioning: false}

      url = technology != :kura and legacy_client_kura_url(account_handle) ->
        %{endpoints: [url], provisioning: false}

      technology == :legacy ->
        %{endpoints: legacy_cache_endpoint_urls(account_handle), provisioning: false}

      is_binary(account_handle) ->
        hosted_kura_resolution(account_handle, technology, origin)

      technology == :kura ->
        %{endpoints: [], provisioning: false}

      true ->
        %{endpoints: CacheEndpoints.active_endpoint_urls(), provisioning: false}
    end
  end

  # Resolved in one pass so `provisioning` is derived from the same Kura
  # endpoint lookup that produced `endpoints`, rather than a second query that
  # could disagree with it.
  defp hosted_kura_resolution(account_handle, technology, origin) do
    case get_account_by_handle(account_handle) do
      %Account{} = account ->
        # A Kura client asking where to send cache traffic is the request
        # boundary the demand-driven lifecycle measures: it covers the Xcode,
        # Module, and Gradle lanes uniformly, and it is the same call whether
        # the client is a developer machine or a runner. The write is buffered
        # in memory and flushed periodically, so this stays one ETS insert,
        # except for the request this node acts on: the job placing that
        # instance may run on another node, so the origin it places from is
        # written through first.
        #
        # Acting is claimed rather than done on every request. Every client of
        # an account with nothing serving asks, and asks again every
        # `@provisioning_cache_max_age` seconds, so without the claim a CI
        # fleet — or an account its region keeps refusing, which never stops
        # asking — would pay a write-through and a unique job insert per
        # request forever, to schedule work that is deduplicated anyway.
        urls = kura_cache_endpoint_urls(account, Origins.value(origin))
        provisioning? = urls == [] and kura_instance_coming?(account)
        kick? = provisioning? and Demand.claim_provision_kick(account.id)
        Demand.record(account.id, origin, persist_origin: kick?)
        if kick?, do: {:ok, _job} = ProvisionOnDemandWorker.enqueue(account)

        case urls do
          [] -> %{endpoints: absent_kura_endpoint_urls(account, technology), provisioning: provisioning?}
          urls -> %{endpoints: urls, provisioning: false}
        end

      _ ->
        endpoints = if technology == :kura, do: [], else: CacheEndpoints.active_endpoint_urls()
        %{endpoints: endpoints, provisioning: false}
    end
  end

  # Clients routed to the legacy cache nodes, moved by the
  # `legacy_cache_clients_on_kura` flag to the stable hostname 4.209.0 and later
  # derive themselves. It is the only answer: these clients hold it for an hour,
  # and the activation gateway behind it wakes an archived instance and
  # provisions a missing one, so it never goes stale the way a regional URL
  # would, and the client never gets an empty list, which these versions treat
  # as an error. Accounts the gateway refuses (custom endpoints, self-hosted
  # nodes) keep their routing.
  defp legacy_client_kura_url(account_handle) when is_binary(account_handle) do
    with %Account{} = account <- get_account_by_handle(account_handle),
         false <- account.custom_cache_endpoints_enabled,
         host when is_binary(host) <- StableEndpoint.host(account),
         true <- FeatureFlags.legacy_cache_clients_on_kura_enabled?(account),
         [] <- Registrations.list_endpoints(account) do
      "https://#{host}"
    else
      _ -> nil
    end
  end

  defp legacy_client_kura_url(_account_handle), do: nil

  defp legacy_cache_endpoint_urls(account_handle) when is_binary(account_handle) do
    case get_account_by_handle(account_handle) do
      %Account{} = account -> custom_cache_endpoint_urls(account)
      _ -> CacheEndpoints.active_endpoint_urls()
    end
  end

  defp legacy_cache_endpoint_urls(_account_handle), do: CacheEndpoints.active_endpoint_urls()

  # What to answer while the account has no Kura instance serving: archived,
  # provisioning, draining, or refused for capacity. For an account under the
  # demand-driven lifecycle that is not the account's own custom endpoints:
  # routing archived accounts down the custom-endpoint path would make archival
  # the thing that keeps that path alive. Accounts that have never routed
  # through Kura keep the custom-endpoint behaviour.
  #
  # Earlier clients with the `kura` flag get the Tuist-hosted legacy lane
  # instead, a different content store from the account's Kura instance, so an
  # archived account gets cold misses there rather than its own artifacts.
  # `:kura` clients never get that lane: they build locally while they wait for
  # the instance.
  # An instance held as `:idle` is not brought back by a resolution, so the
  # client is not told one is coming: it would re-resolve on the provisioning
  # answer's short max age for the whole hold.
  defp kura_instance_coming?(%Account{} = account) do
    Demand.instance_expected?(account) and not Demand.idle_hold?(account)
  end

  defp absent_kura_endpoint_urls(%Account{} = account, technology) do
    case {Demand.lifecycle_managed?(account), technology} do
      {true, :kura} -> []
      {true, :kura_with_legacy_fallback} -> CacheEndpoints.active_endpoint_urls()
      {false, :kura} -> account |> custom_cache_endpoints() |> Enum.map(& &1.url)
      {false, :kura_with_legacy_fallback} -> custom_cache_endpoint_urls(account)
    end
  end

  defp custom_cache_endpoint_urls(%Account{} = account) do
    account
    |> custom_cache_endpoints()
    |> case do
      [] -> CacheEndpoints.active_endpoint_urls()
      endpoints -> Enum.map(endpoints, & &1.url)
    end
  end

  defp custom_cache_endpoints(%Account{custom_cache_endpoints_enabled: true} = account) do
    if custom_cache_endpoints_available?(account) do
      list_account_cache_endpoints(account)
    else
      []
    end
  end

  defp custom_cache_endpoints(_), do: []

  @doc """
  The Kura cache endpoint URLs the CLI resolves for this account.

  Sources are read from the record that owns them: Tuist-managed instances
  from `kura_servers`, and enrolled self-hosted nodes from their registration
  heartbeats. Stable hostname hand-out also preserves eligible custom URLs.
  Whether these are handed to the CLI at all is decided upstream by
  how the client is routed, so provisioning is the only server-side gate.

  Public so runner dispatch (`Tuist.Kura.runner_cache_endpoint_url/2`) derives
  its in-cluster fallback from these, rather than a parallel query that could
  drift.
  """
  def kura_cache_endpoint_urls(%Account{} = account, origin \\ nil) do
    servers = Kura.managed_cache_endpoints(account, origin)
    managed_urls = StableEndpoint.resolve(account, Enum.uniq(Enum.map(servers, & &1.url)), servers)
    registered_urls = registered_kura_endpoint_urls(account)
    stable_host = StableEndpoint.host(account)

    custom_urls =
      if stable_host != nil and "https://#{stable_host}" in managed_urls do
        account |> custom_cache_endpoints() |> Enum.map(& &1.url)
      else
        []
      end

    Enum.uniq(managed_urls ++ registered_urls ++ custom_urls)
  end

  # Client-facing URLs from registration heartbeats: customer-owned nodes that
  # report a live, ready advertised endpoint. Lease-gated, so a node that stops
  # heartbeating drops out.
  defp registered_kura_endpoint_urls(%Account{} = account) do
    # Self-hosting is Enterprise-only, so do not surface a downgraded account's
    # registered node addresses to the CLI even while their leases are still live.
    if Billing.Entitlements.allows?(account, :self_hosted_cache) do
      Registrations.active_advertised_urls(account)
    else
      []
    end
  end

  @doc """
  Creates a custom cache endpoint for the given account.
  """
  def create_account_cache_endpoint(%Account{} = account, attrs) do
    %AccountCacheEndpoint{}
    |> AccountCacheEndpoint.create_changeset(Map.put(attrs, :account_id, account.id))
    |> Repo.insert()
  end

  @doc """
  Deletes a custom cache endpoint.
  """
  def delete_account_cache_endpoint(%AccountCacheEndpoint{} = endpoint) do
    Repo.delete(endpoint)
  end

  @doc """
  Gets a custom cache endpoint by its ID.
  """
  def get_account_cache_endpoint!(id) do
    Repo.get!(AccountCacheEndpoint, id)
  end

  @doc """
  Gets a custom cache endpoint by ID, scoped to the given account.
  Returns `nil` if the endpoint doesn't exist or doesn't belong to the account.
  """
  def get_account_cache_endpoint(%Account{} = account, id) do
    Repo.get_by(AccountCacheEndpoint, id: id, account_id: account.id)
  end

  defp default_confirmed_at do
    if Environment.skip_email_confirmation?() do
      NaiveDateTime.utc_now()
    end
  end
end
