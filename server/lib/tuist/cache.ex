defmodule Tuist.Cache do
  @moduledoc """
  The cache context.
  """

  alias Tuist.Accounts
  alias Tuist.Accounts.Account
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Accounts.User
  alias Tuist.Authorization
  alias Tuist.Billing
  alias Tuist.Cache.CASEvent
  alias Tuist.CacheGuardian
  alias Tuist.ClickHouseRepo
  alias Tuist.Environment
  alias Tuist.KeyValueStore
  alias Tuist.Projects
  alias Tuist.Projects.Project
  alias Tuist.Repo

  @short_cache_ttl to_timeout(second: 10)

  @cache_token_type "cache"
  @cache_token_ttl_seconds 1800

  @doc """
  What `/api/cache/access` answers for an opaque credential that a cache node
  cannot read for itself.

  `cache_grants` carries the action each project allows and is what a node
  authorizes from. `projects` predates it and carries no action, so nodes that
  still read only it treat every handle as writable. It therefore lists only
  the projects whose cache the subject may read: narrowing it to writes would
  cut those nodes off from reads they are entitled to.
  """
  def accessible_handles(resource, opts \\ []) do
    resource = with_resolved_membership(resource)
    grants = cache_grants_for(resource, accessible_accounts(resource), accessible_projects(resource, opts))

    Map.merge(
      %{
        accounts: accessible_account_handles(resource),
        projects: grants["project"]["read"],
        cache_grants: grants
      },
      billing_refusals(resource)
    )
  end

  @doc """
  Account handles the subject reaches but whose free tier is exhausted.

  Blocking is expressed as absence from the grants, which on its own is
  indistinguishable from never having had access. A cache node reads this to
  tell the two apart and answer the caller with something actionable.
  """
  def payment_required_handles(resource), do: billing_refusals(resource).payment_required

  @doc """
  The handles of `payment_required_handles/1` under `:payment_required`, and
  under `:payment_failed` the subset of them whose paid plan lapsed because
  Stripe gave up collecting a subscription payment. A cache node tells the
  second apart so the caller is told to settle the payment, not to upgrade.
  """
  def billing_refusals(resource) do
    accounts =
      resource
      |> with_resolved_membership()
      |> billing_accounts()

    blocked_ids = Billing.cache_blocked_account_ids(accounts)
    blocked = Enum.filter(accounts, &MapSet.member?(blocked_ids, &1.id))
    failed_ids = Billing.payment_failed_account_ids(MapSet.to_list(blocked_ids))

    %{
      payment_required: account_handles(blocked),
      payment_failed: blocked |> Enum.filter(&MapSet.member?(failed_ids, &1.id)) |> account_handles()
    }
  end

  # A project credential may explain its owner's billing refusal without
  # gaining the account-wide cache grants deliberately excluded below.
  defp billing_accounts(%Project{} = project), do: [Repo.preload(project, :account).account]
  defp billing_accounts(resource), do: resolve_accessible_accounts(resource)

  defp billing_refusal_claims(resource) do
    %{payment_required: required, payment_failed: failed} = billing_refusals(resource)
    %{"cache_payment_required" => required, "cache_payment_failed" => failed}
  end

  def cache_grants(resource, opts \\ []) do
    resource = with_resolved_membership(resource)
    cache_grants_for(resource, accessible_accounts(resource), accessible_projects(resource, opts))
  end

  # `clean` says whether the subject may clean the caches it may write to. It is
  # a flag rather than a third list of handles because the answer depends on the
  # credential and never differs between those caches, and because a list would
  # grow a token that travels in a request header.
  #
  # Cache nodes read its absence as permission, since servers older than the
  # flag let every writer clean. Every place that builds or narrows grants has to
  # carry it.
  #
  # The accessible account and project lists are resolved by the caller and
  # shared across all four buckets. Resolving them per bucket used to run the
  # project query (and, under `:recent`, the last-interaction lookup) once per
  # bucket for the same answer.
  defp cache_grants_for(resource, accounts, projects) do
    %{
      "account" => %{
        "read" => account_cache_handles(resource, accounts, :read),
        "write" => account_cache_handles(resource, accounts, :write),
        "clean" => cleans?(:account, resource, accounts)
      },
      "project" => project_cache_grants(resource, projects)
    }
  end

  defp project_cache_grants(resource, projects) do
    %{
      "read" => project_cache_handles(resource, projects, :read),
      "write" => project_cache_handles(resource, projects, :write),
      "clean" => cleans?(:project, resource, projects)
    }
  end

  # One writable cache answers for all of them, which keeps the token lookup
  # behind the check from running once per project.
  defp cleans?(category, resource, caches) do
    case Enum.find(caches, &authorized?(category, cache_action(:write), resource, &1)) do
      nil -> false
      cache -> authorized?(category, :cache_clean, resource, cache)
    end
  end

  @doc """
  Mints a short-lived token that proves the subject's cache access on its own.

  Cache nodes verify it locally and authorize from the grants it carries, with
  no call back here. It exists for subjects holding an opaque credential, such
  as a CI project token: a cache node cannot verify those itself, so every
  authorization that misses its local cache costs a round-trip to introspection.
  A node reads this one for itself only where a dedicated keypair is configured
  and its public half has reached the node; otherwise it introspects this too.
  A project token reaches exactly one project, so the grants stay small enough
  to ride in a request header.

  The lifetime is deliberately short. The grants are a snapshot taken at minting
  time, so it bounds how long a revoked or narrowed credential keeps working.
  """
  def issue_cache_token(subject, opts \\ []) do
    ttl = Keyword.get(opts, :ttl, @cache_token_ttl_seconds)

    grants =
      subject
      |> cache_grants(opts)
      |> scope_grants(Keyword.get(opts, :scope))

    cache_token_signer().encode_and_sign(
      subject,
      subject
      |> billing_refusal_claims()
      |> Map.put("cache_grants", grants)
      |> Map.put("cache_origin", Keyword.get(opts, :origin))
      |> Map.reject(fn {_key, value} -> is_nil(value) end),
      token_type: @cache_token_type,
      ttl: {ttl, :second}
    )
  end

  # Signed with the dedicated keypair once issuance is switched on, because a
  # cache node holds its public half and can then read the token where the
  # request lands. Until then the API-token key signs it, which no node is
  # given, so those tokens are answered through introspection instead.
  #
  # `signing?` rather than `configured?`: holding the key comes first and by
  # itself changes nothing a client sees, which is what lets every replica
  # learn to verify before any replica starts issuing.
  defp cache_token_signer do
    if CacheGuardian.signing?(), do: CacheGuardian, else: Tuist.Guardian
  end

  # Narrows the grants to the one project the caller is about to use. An
  # account-wide credential reaches every project its account owns, so an
  # unscoped token hands a cache node everything that credential can reach and
  # grows with the account at roughly seventy bytes a project. Nearly every
  # account has one or two, where none of this matters; the largest has enough
  # for a claim in the thousands of bytes. This bounds both regardless.
  defp scope_grants(grants, nil), do: grants

  # A blank scope is no scope. `?full_handle=` — an unset shell variable
  # interpolated into a URL — would otherwise reach the clause below and filter
  # every handle away, minting a well-formed token that grants nothing and
  # failing on the cache node instead of here.
  defp scope_grants(grants, scope) when is_binary(scope) do
    case String.trim(scope) do
      "" -> grants
      trimmed -> scope_grants_to_project(grants, trimmed)
    end
  end

  defp scope_grants_to_project(grants, scope) do
    project = String.downcase(scope)

    # The account buckets go empty rather than being filtered to the project's
    # own account. A cache node picks the bucket by what the request asks for
    # and never falls back between them, so a request naming no project is
    # authorized against the account bucket alone. Keeping it would leave a
    # token minted for one project holding its account's cache too, which is
    # the access scoping exists to drop.
    %{
      "account" => %{"read" => [], "write" => [], "clean" => false},
      "project" => %{
        "read" => only(grants["project"]["read"], project),
        "write" => only(grants["project"]["write"], project),
        "clean" => grants["project"]["clean"]
      }
    }
  end

  defp only(handles, wanted), do: Enum.filter(handles, &(String.downcase(&1) == wanted))

  def cache_token_ttl_seconds, do: @cache_token_ttl_seconds

  def embedded_cache_claims(resource, opts \\ [])

  def embedded_cache_claims(%User{} = user, opts) do
    project_only_embedded_cache_claims(with_resolved_membership(user), opts)
  end

  def embedded_cache_claims(%AuthenticatedAccount{issued_by: %User{}} = subject, opts) do
    project_only_embedded_cache_claims(with_resolved_membership(subject), opts)
  end

  def embedded_cache_claims(resource, opts) do
    resource = with_resolved_membership(resource)
    projects = accessible_projects(resource, opts)

    Map.merge(
      %{
        "accounts" => accessible_account_handles(resource),
        "projects" => project_handles(projects),
        "cache_grants" => cache_grants_for(resource, accessible_accounts(resource), projects)
      },
      billing_refusal_claims(resource)
    )
  end

  def accessible_account_handles(%User{} = user) do
    user
    |> accessible_accounts()
    |> Enum.map(& &1.name)
    |> Enum.uniq()
    |> Enum.sort()
  end

  def accessible_account_handles(%Account{} = account) do
    if Billing.cache_access_blocked?(account), do: [], else: [account.name]
  end

  def accessible_account_handles(%AuthenticatedAccount{issued_by: %User{} = user, all_projects: true}) do
    accessible_account_handles(user)
  end

  def accessible_account_handles(%AuthenticatedAccount{account: %Account{} = account, all_projects: true}) do
    accessible_account_handles(account)
  end

  def accessible_account_handles(%AuthenticatedAccount{}), do: []

  def accessible_account_handles(%Project{}), do: []
  def accessible_account_handles(_), do: []

  @doc """
  Creates multiple CAS analytics events in a batch.

  ## Examples

      iex> create_cas_events([%{action: "upload", size: 1024, cas_id: "abc123", project_id: 1}, ...])
      {:ok, 2}
  """
  def create_cas_events(events) when is_list(events) do
    now = NaiveDateTime.truncate(NaiveDateTime.utc_now(), :second)

    entries =
      Enum.map(events, fn event ->
        %{
          # A producer-supplied event_id becomes the row's identity; falls
          # back to server-minted for an older Kura that has not started
          # emitting event_id yet. See Tuist.Gradle for the shared rationale.
          id: Map.get(event, :event_id) || UUIDv7.generate(),
          action: event.action,
          size: event.size,
          cas_id: event.cas_id,
          project_id: event.project_id,
          cache_endpoint: event.cache_endpoint,
          # A producer-supplied observed_at_ms becomes `inserted_at` so a
          # retried batch keeps the original observation time.
          inserted_at: observed_at(event, now)
        }
      end)

    # Xcode CAS analytics land in a shared buffered ingest path
    # (CASEvent.Buffer). insert_deduplication_token requires a stable INSERT
    # block per producer batch, and the buffer mixes rows from concurrent
    # callers, so INSERT-level dedup is not applied on this path yet. That
    # is a follow-up PR: either bypass the buffer for webhook batches or
    # thread a batch token through the flush. Producer identity (event_id +
    # observed_at_ms) landing here is still the prerequisite for that work.
    CASEvent.Buffer.insert_all(entries)
  end

  defp observed_at(event, fallback) do
    case Map.get(event, :observed_at_ms) do
      value when is_integer(value) and value >= 0 ->
        case DateTime.from_unix(value, :millisecond) do
          {:ok, dt} -> dt |> DateTime.to_naive() |> NaiveDateTime.truncate(:second)
          _ -> fallback
        end

      _ ->
        fallback
    end
  end

  def last_24h_artifacts_count do
    cached_count(:last_24h_artifacts_count, &last_24h_artifacts_count_query/0)
  end

  defp last_24h_artifacts_count_query do
    yesterday = Date.to_string(Date.add(Date.utc_today(), -1))

    case ClickHouseRepo.query(
           "SELECT sum(event_count) FROM cas_events_daily_stats WHERE date >= {since:Date}",
           %{"since" => yesterday}
         ) do
      {:ok, %{rows: [[count]]}} when not is_nil(count) -> count
      _ -> 0
    end
  end

  defp cached_count(key, fun) do
    if Environment.test?() do
      fun.()
    else
      KeyValueStore.get_or_update([:cache, key], [ttl: @short_cache_ttl], fun)
    end
  end

  # Resolving grants checks the subject's membership once per accessible
  # project, so the memberships are resolved up front and carried on the
  # subject instead of being read back for each check.
  defp with_resolved_membership(%User{} = user), do: Accounts.put_organization_roles(user)

  defp with_resolved_membership(%AuthenticatedAccount{issued_by: %User{} = user} = subject) do
    %{subject | issued_by: Accounts.put_organization_roles(user)}
  end

  defp with_resolved_membership(resource), do: resource

  # An account that has exhausted the free tier reaches no cache at all, so it
  # is dropped here rather than at each of the four callers that turn these
  # into handles, grants or token claims.
  defp accessible_accounts(resource) do
    accounts = resolve_accessible_accounts(resource)
    blocked = Billing.cache_blocked_account_ids(accounts)

    Enum.reject(accounts, &MapSet.member?(blocked, &1.id))
  end

  defp resolve_accessible_accounts(%User{} = user) do
    personal_account = Accounts.get_account_from_user(user)

    organization_accounts =
      user
      |> Accounts.get_user_organization_accounts()
      |> Enum.map(& &1.account)

    [personal_account | organization_accounts]
    |> Enum.reject(&(is_nil(&1) or Accounts.organization_deleted?(&1)))
    |> Enum.uniq_by(& &1.id)
  end

  defp resolve_accessible_accounts(%AuthenticatedAccount{issued_by: %User{} = user, all_projects: true}),
    do: resolve_accessible_accounts(user)

  defp resolve_accessible_accounts(%AuthenticatedAccount{account: %Account{} = account, all_projects: true}),
    do: [account]

  defp resolve_accessible_accounts(%AuthenticatedAccount{account: %Account{} = account}), do: [account]
  defp resolve_accessible_accounts(%AuthenticatedAccount{}), do: []
  defp resolve_accessible_accounts(%Project{}), do: []
  defp resolve_accessible_accounts(_), do: []

  defp account_handles(accounts) do
    accounts
    |> Enum.map(& &1.name)
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp project_only_embedded_cache_claims(resource, opts) do
    projects = accessible_projects(resource, opts)

    Map.merge(
      %{
        "projects" => project_handles(projects),
        "cache_grants" => %{
          "account" => %{"read" => [], "write" => [], "clean" => false},
          "project" => project_cache_grants(resource, projects)
        }
      },
      billing_refusal_claims(resource)
    )
  end

  # The organization is preloaded alongside the account because the cache
  # policies ask whether the subject belongs to (or administers) each project's
  # account. Preloading it batches that into the project query instead of one
  # account read per project.
  defp accessible_projects(resource, opts) do
    resource
    |> Projects.list_accessible_projects(Keyword.put_new(opts, :preload, account: :organization))
    |> reject_projects_of_blocked_accounts()
  end

  # Plans are resolved for every distinct account in one query, so the cost stays
  # flat in both the number of projects and the number of accounts.
  defp reject_projects_of_blocked_accounts(projects) do
    blocked =
      projects
      |> Enum.uniq_by(& &1.account_id)
      |> Enum.map(& &1.account)
      |> Billing.cache_blocked_account_ids()

    Enum.reject(projects, &MapSet.member?(blocked, &1.account_id))
  end

  defp account_cache_handles(resource, accounts, action) do
    accounts
    |> Enum.filter(&authorized?(:account, cache_action(action), resource, &1))
    |> account_handles()
  end

  defp project_cache_handles(resource, projects, action) do
    projects
    |> Enum.filter(&authorized?(:project, cache_action(action), resource, &1))
    |> project_handles()
  end

  defp project_handles(projects) do
    projects
    |> Enum.map(&project_handle/1)
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp project_handle(%Project{account: %Account{name: account_name}, name: project_name}) do
    "#{account_name}/#{project_name}"
  end

  defp authorized?(category, action, subject, resource) do
    category
    |> authorization_action(action)
    |> Authorization.authorize(subject, resource)
    |> Kernel.==(:ok)
  end

  defp authorization_action(category, action), do: :"#{category}_#{action}"

  defp cache_action(:read), do: :cache_read
  defp cache_action(:write), do: :cache_create
end
