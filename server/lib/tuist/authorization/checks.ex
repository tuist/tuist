defmodule Tuist.Authorization.Checks do
  @moduledoc ~S"""
  This module contains check functions for the authorization of users and projects.
  """
  alias Tuist.Accounts
  alias Tuist.Accounts.Account
  alias Tuist.Accounts.AccountToken
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Accounts.User
  alias Tuist.Authorization.Access
  alias Tuist.Projects
  alias Tuist.Projects.Project
  alias Tuist.Runners.RemoteBuilds
  alias Tuist.VCS

  @ci_clean_ends_at ~U[2027-01-04 08:00:00Z]

  @doc """
  Whether tokens that may only write the cache can still clean it. Customers who
  clean from CI were told it stops on this date. Cache tokens issued just before
  it keep the permission until they expire, about half an hour later. Delete this
  check and the two rules that use it once the date has passed.
  """
  def ci_may_still_clean(_subject, _object), do: DateTime.before?(Tuist.Time.utc_now(), @ci_clean_ends_at)

  @doc """
  Whether the subject is a user whose access to the object's account holds the
  permission `key` (`Tuist.Authorization.Permissions`). Credentials without a
  user are checked by their scopes instead, so they never pass this check.
  """
  def permits(%User{} = user, object, key) when is_binary(key) do
    user |> Access.for(object) |> Access.permits?(key)
  end

  def permits(_subject, _object, _key), do: false

  @doc "Whether the user holds the Admin role in the object's account. Only for rules no permission key can grant."
  def administers(%User{} = user, object), do: user |> Access.for(object) |> Access.admin?()
  def administers(_subject, _object), do: false

  @doc """
  Whether the user a credential was issued to (an OAuth grant or a claimed agent
  credential) administers the object's account. Account tokens have no issuer
  and can only be minted by a member allowed to manage them, so their scopes
  alone decide.
  """
  def issuer_administers(%AuthenticatedAccount{issued_by: %User{} = user}, object), do: administers(user, object)
  def issuer_administers(%AuthenticatedAccount{issued_by: nil}, _object), do: true
  def issuer_administers(_, _), do: false

  def covers_all_projects(%AuthenticatedAccount{all_projects: true}, _object), do: true
  def covers_all_projects(_, _), do: false

  def authenticated_as_user(%User{}, _) do
    true
  end

  def authenticated_as_user(_, _) do
    false
  end

  def authenticated_as_project(%Project{}, _) do
    true
  end

  def authenticated_as_project(_, _) do
    false
  end

  def authenticated_as_account(%AuthenticatedAccount{}, _) do
    true
  end

  def authenticated_as_account(_, _) do
    false
  end

  def accounts_match(%AuthenticatedAccount{issued_by: %User{} = user}, %Account{} = account) do
    user |> Access.for(account) |> Access.contributes?()
  end

  def accounts_match(%AuthenticatedAccount{account: %Account{} = authenticated_account}, %Account{} = account) do
    authenticated_account.id == account.id
  end

  def accounts_match(%Project{account: %Account{} = project_account}, %Account{} = account) do
    project_account.id == account.id
  end

  def accounts_match(_, _) do
    false
  end

  @doc """
  Whether a credential's scopes, and the role of the user it was issued to,
  permit an action on the object.

  Takes the scope the credential needs, in the role permission format (e.g.,
  "project:cache:read"). The issuer's role must grant the permission of the
  same name in the object's account. Pass `{scope, permission}` when the names
  differ, such as a write scope that also reads. Credentials without an issuer
  have no role, so their scopes and account decide.

  Scope groups (e.g., "ci") are expanded to their component scopes. A credential
  limited to some projects only reaches those.

  The role is resolved once, and only after the scope matches.
  """
  def scopes_permit(subject, object, scope) when is_binary(scope), do: scopes_permit(subject, object, {scope, scope})

  def scopes_permit(%AuthenticatedAccount{scopes: scopes} = subject, object, {scope, permission}) do
    scope in expand_scopes(scopes) and reaches?(subject, object) and issuer_permits?(subject, object, permission)
  end

  def scopes_permit(_, _, _), do: false

  # Whether the credential covers the object, leaving the issuer's role to
  # `issuer_permits?/3`: an issuer's credential for all projects follows them
  # across their accounts.
  defp reaches?(%AuthenticatedAccount{issued_by: %User{}}, %Account{}), do: true
  defp reaches?(%AuthenticatedAccount{account: %Account{id: id}}, %Account{id: id}), do: true
  defp reaches?(%AuthenticatedAccount{issued_by: %User{}, all_projects: true}, %Project{}), do: true
  defp reaches?(%AuthenticatedAccount{} = subject, %Project{} = project), do: project_access_permitted(subject, project)
  defp reaches?(_, _), do: false

  defp issuer_permits?(%AuthenticatedAccount{issued_by: %User{} = user}, object, permission) do
    access = Access.for(user, object)
    Access.contributes?(access) and Access.permits?(access, permission)
  end

  defp issuer_permits?(%AuthenticatedAccount{}, _object, _permission), do: true

  @doc """
  Like `scopes_permit/3`, for a scope someone must have granted on purpose. The
  token must name it, not hold a group such as `ci` that expands to it, and must
  be a stored account token or one a user authorized. A token issued by an
  exchange (CI, agents, sandbox commands) never qualifies, whatever it names:
  narrowing one can replace `ci` with the scopes it expands to. Nor does the
  token Tuist stores for a remote build, which runs code nobody has reviewed.
  """
  def scopes_granted(%AuthenticatedAccount{token_id: nil, issued_by: nil}, _object, _scope), do: false

  def scopes_granted(%AuthenticatedAccount{scopes: scopes} = subject, object, scope) do
    scope in scopes and scopes_permit(subject, object, scope) and
      is_nil(RemoteBuilds.preview_upload(subject))
  end

  def scopes_granted(_, _, _), do: false

  @doc """
  Whether the token was exchanged for a GitHub Actions run of the default
  branch of the project's connected repository, so its workflow is the one on
  that branch.

  The ref alone doesn't tell: `pull_request_target`, `workflow_run`, comment and
  merged pull request events also run with the default branch as their ref, and
  can act on what a pull request supplies. The default branch is GitHub's
  answer, not `project.default_branch`, which can name a branch the repository
  lacks and anyone who can push could create. Refused when GitHub can't answer.
  """
  def default_branch_run(
        %AuthenticatedAccount{
          token_id: nil,
          issued_by: nil,
          github_run: %{"event_name" => event, "ref" => "refs/heads/" <> branch, "repository_id" => repository_id}
        },
        %Project{} = project
      )
      when event in ["push", "schedule", "workflow_dispatch"] do
    VCS.github_default_branch(project, repository_id) == {:ok, branch}
  end

  def default_branch_run(_, _), do: false

  def cache_write_policy_permits_subject(%User{}, resource) do
    cache_write_policy_permits_members?(resource)
  end

  def cache_write_policy_permits_subject(%AuthenticatedAccount{issued_by: %User{}}, resource) do
    cache_write_policy_permits_members?(resource)
  end

  def cache_write_policy_permits_subject(_, _) do
    true
  end

  def expand_scopes(scopes) do
    AccountToken.expand_scopes(scopes)
  end

  @doc """
  Checks if the authenticated account has access to the specified project.

  When `all_projects` is true, the token has access to all projects under the account.
  When `all_projects` is false, access is restricted to projects in `project_ids`.
  """
  def project_access_permitted(%AuthenticatedAccount{issued_by: %User{} = user, all_projects: true}, %Project{} = project) do
    user |> Access.for(%{id: project.account_id}) |> Access.contributes?()
  end

  def project_access_permitted(%AuthenticatedAccount{account: %Account{id: account_id}, all_projects: true}, %Project{
        account_id: project_account_id
      }) do
    account_id == project_account_id
  end

  def project_access_permitted(%AuthenticatedAccount{all_projects: false, project_ids: nil}, _project) do
    false
  end

  def project_access_permitted(%AuthenticatedAccount{all_projects: false, project_ids: []}, _project) do
    false
  end

  def project_access_permitted(
        %AuthenticatedAccount{account: %Account{id: account_id}, all_projects: false, project_ids: project_ids},
        %Project{id: project_id, account_id: project_account_id}
      ) do
    account_id == project_account_id and project_id in project_ids
  end

  def project_access_permitted(_, _) do
    false
  end

  def project_cache_scope_permits_account(%AuthenticatedAccount{scopes: scopes} = subject, %Account{id: account_id}) do
    scopes = expand_scopes(scopes)

    ("project:cache:read" in scopes or "project:cache:write" in scopes) and
      Enum.any?(Projects.list_accessible_projects(subject, preload: []), &(&1.account_id == account_id))
  end

  def project_cache_scope_permits_account(_, _), do: false

  defp cache_write_policy_permits_members?(resource) do
    case resource_account(resource) do
      %Account{cache_write_policy: :tokens_only} -> false
      %Account{} -> true
      _ -> false
    end
  end

  defp resource_account(%Account{} = account), do: account
  defp resource_account(%Project{account: %Account{} = account}), do: account

  defp resource_account(%Project{account_id: account_id}) when not is_nil(account_id) do
    case Accounts.get_account_by_id(account_id) do
      {:ok, account} -> account
      _ -> nil
    end
  end

  defp resource_account(_), do: nil

  def projects_match(%User{}, %Project{}) do
    false
  end

  def projects_match(%Project{} = authenticated_project, %Project{} = project) do
    authenticated_project.id == project.id
  end

  def projects_match(_, _) do
    false
  end

  def public_project(_, %Project{visibility: :public}) do
    true
  end

  def public_project(_, %Project{visibility: :private}) do
    false
  end

  def public_project(_, %Project{}) do
    false
  end

  def public_account(_, %Account{visibility: :public}) do
    true
  end

  def public_account(_, %Account{}) do
    false
  end

  def public_account(_, _) do
    false
  end

  @doc """
  Whether the account has billing to manage: Tuist-hosted and not on the
  open-source plan. Who may manage it is the `account:billing:*` permission.
  """
  def billing_available(%User{}, %Account{} = account) do
    subscription = Tuist.Billing.get_current_active_subscription(account)

    Tuist.Environment.tuist_hosted?() and (is_nil(subscription) or subscription.plan != :open_source)
  end

  def billing_available(_, _), do: false

  @doc """
  Gates the INTERNAL ops admin panel (`/ops`, the `:ops` policy
  object). Unlike `ops_access/2` this is not tied to a customer
  account and is not grant-based — it's the "is this person Tuist
  staff" check. The object is ignored (the panel passes `nil`/`:ops`).
  """
  def internal_ops_access(%User{} = user, _object) do
    Accounts.tuist_operator?(user)
  end

  def internal_ops_access(_, _), do: false

  @doc """
  Operator READ access to a customer's data. Granted only by an
  active, unexpired operator grant (minted at ops.tuist.dev, verified
  offline, attached to `user.operator_grant`) that covers the object's
  account. Fail-closed: no grant, wrong account, wrong tier, expired,
  or unknown object shape → false.
  """
  def ops_access(%User{} = user, object) do
    operator_grant_covers?(user, object, [:read, :admin])
  end

  def ops_access(_, _), do: false

  @doc """
  Operator ADMIN access to a customer's data ("sign in as admins").
  Requires an `:admin`-tier grant (which only exists after a Slack
  approval), covering the object's account.
  """
  def ops_write_access(%User{} = user, object) do
    operator_grant_covers?(user, object, [:admin])
  end

  def ops_write_access(_, _), do: false

  defp operator_grant_covers?(%User{operator_grant: %{} = grant} = user, object, allowed_tiers) do
    account_id = object_account_id(object)

    # The grant binds to the operator it was minted for: the current user
    # must be a confirmed Tuist operator AND the one named in `sub`. This
    # is the authorization-side half of the bearer-token guard in
    # `TuistWeb.OperatorGrant` (defence in depth — a grant that somehow
    # lands on the wrong session still authorizes nothing).
    Accounts.tuist_operator?(user) and
      operator_grant_subject_matches?(user, grant) and
      not is_nil(account_id) and
      grant[:account_id] == account_id and
      grant[:tier] in allowed_tiers and
      not grant_expired?(grant)
  end

  defp operator_grant_covers?(_user, _object, _allowed_tiers), do: false

  defp operator_grant_subject_matches?(%User{email: email}, %{sub: sub}) when is_binary(email) and is_binary(sub) do
    String.downcase(email) == String.downcase(sub)
  end

  defp operator_grant_subject_matches?(_, _), do: false

  defp grant_expired?(%{exp: exp}) when is_integer(exp), do: exp <= System.system_time(:second)
  defp grant_expired?(_), do: true

  @doc """
  Resolves any object passed to ops_access/ops_write_access to the customer
  account id it belongs to (mirrors user_role/3's object handling). Unknown
  shapes return nil so the grant check fails closed.
  """
  def object_account_id(%Project{account_id: account_id}), do: account_id
  def object_account_id(%Account{id: id}), do: id
  def object_account_id(%{project: %Project{account_id: account_id}}), do: account_id
  def object_account_id(%{account: %Account{id: id}}), do: id

  def object_account_id(%{project_id: project_id}) when not is_nil(project_id) do
    case Projects.get_project_by_id(project_id) do
      %Project{account_id: account_id} -> account_id
      _ -> nil
    end
  end

  def object_account_id(_), do: nil

  def project_command_event_access(%User{} = user, %{project: %Project{} = project}) do
    project_reader?(user, project)
  end

  def project_command_event_access(%User{} = user, command_event) when is_struct(command_event) do
    case Map.get(command_event, :project_id) do
      project_id when not is_nil(project_id) ->
        project = Projects.get_project_by_id(project_id)
        project_reader?(user, project)

      _ ->
        false
    end
  end

  def project_command_event_access(nil, command_event) when is_struct(command_event) do
    case Map.get(command_event, :project) do
      %Project{} = project ->
        public_project(nil, project)

      _ ->
        case Map.get(command_event, :project_id) do
          project_id when not is_nil(project_id) ->
            project = Projects.get_project_by_id(project_id)
            public_project(nil, project)

          _ ->
            false
        end
    end
  end

  def project_command_event_access(_, _) do
    false
  end

  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  def command_event_project_access(user_or_nil, command_event) when is_struct(command_event) do
    project =
      case Map.get(command_event, :project) do
        %Project{} = project ->
          project

        _ ->
          case Map.get(command_event, :project_id) do
            project_id when not is_nil(project_id) ->
              Projects.get_project_by_id(project_id)

            _ ->
              nil
          end
      end

    case project do
      %Project{} = project ->
        if public_project(user_or_nil, project) do
          true
        else
          case user_or_nil do
            %User{} = user ->
              project_reader?(user, project)

            _ ->
              false
          end
        end

      _ ->
        false
    end
  end

  def command_event_project_access(_, _) do
    false
  end

  defp project_reader?(user, project) do
    permits(user, project, "project:dashboard:read")
  end
end
