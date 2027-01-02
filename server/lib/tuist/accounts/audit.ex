defmodule Tuist.Accounts.Audit do
  @moduledoc """
  Records who changed an account's trust policies, Amp connections, webhook endpoints,
  account images, roles, tokens and vaults, who connected to jobs that may hold
  secrets, and who reran or cancelled check runs (`account_audit_events`), which
  Settings > Audit log shows.

  The actor is described, never authenticated, here: callers pass the subject
  they already authorized. Only identifiers are stored; never tokens, grants,
  signing secrets or request bodies.
  """
  import Ecto.Query

  alias Tuist.Accounts.Account
  alias Tuist.Accounts.AccountToken
  alias Tuist.Accounts.AuditEvent
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Accounts.User
  alias Tuist.Projects.Project
  alias Tuist.Repo

  require Logger

  @page_size 20

  @actions ~w(created registered updated deleted connected disconnected secret_rotated build_requested rerun cancelled)
  @resource_types ~w(vault vault_secret webhook_endpoint oidc_trust_policy amp_workspace_connection account_image check_run)

  @doc "What can happen to a resource, as events name it."
  def actions, do: @actions

  @doc "What the log covers, as events name it."
  def resource_types, do: @resource_types

  @doc """
  Inserts an audit event, raising on failure so a change and its record commit
  or roll back together when called inside the change's transaction.
  """
  def record!(account_id, action, resource_type, resource_id, actor, metadata \\ %{}) do
    actor = describe(actor)
    actor = if metadata["source"] == "mcp", do: Map.put(actor, "source", "mcp"), else: actor

    event =
      %{
        account_id: account_id,
        action: action,
        resource_type: resource_type,
        resource_id: to_string(resource_id),
        actor: actor,
        metadata: metadata
      }
      |> AuditEvent.changeset()
      |> Repo.insert!()

    Logger.info("Account audit: #{action} #{resource_type} #{resource_id} on account #{account_id} by #{inspect(actor)}")

    event
  end

  @doc "A secret-free description of the subject that made a change."
  def describe(%User{id: id}), do: %{"type" => "user", "id" => id}
  def describe(%Project{id: id}), do: %{"type" => "project", "id" => id}

  def describe(%AuthenticatedAccount{} = subject) do
    Map.reject(
      %{
        "type" => "account_token",
        "account_id" => subject.account && subject.account.id,
        "token_id" => subject.token_id,
        "issued_by_user_id" => subject.issued_by && subject.issued_by.id,
        "client_id" => subject.client_id,
        "connection" => AuthenticatedAccount.connection_identity(subject),
        "agent_registration_id" => subject.agent_registration_id,
        "workload_issuer" => subject.workload_issuer,
        "workload_subject" => subject.workload_subject,
        "oidc_trust_policy_id" => subject.oidc_trust_policy_id
      },
      fn {_key, value} -> is_nil(value) end
    )
  end

  def describe(%Account{id: id}), do: %{"type" => "account", "id" => id}
  def describe(nil), do: %{"type" => "system"}
  def describe(%{"type" => _} = actor), do: actor
  def describe(_other), do: %{"type" => "unknown"}

  def list(%Account{id: account_id}) do
    Repo.all(from e in AuditEvent, where: e.account_id == ^account_id, order_by: [desc: e.id])
  end

  @doc """
  A page of the account's log, newest first, as `{events, next_cursor}`, whose
  cursor is nil on the last page.

  Takes `:page_size`, and either the `:page` or the cursor to read `:after`.
  `:conditions` are `{field, operator, value}`, where the field is `:action` or
  `:resource_type` and the operator `:==` or `:!=`.
  """
  def list_page(%Account{id: account_id}, opts \\ []) do
    page_size = min(opts[:page_size] || @page_size, 100)

    query =
      from e in AuditEvent,
        where: e.account_id == ^account_id,
        order_by: [desc: e.id],
        limit: ^(page_size + 1),
        offset: ^(((opts[:page] || 1) - 1) * page_size)

    query = if cursor = opts[:after], do: where(query, [e], e.id < ^cursor), else: query

    {events, rest} =
      opts
      |> Keyword.get(:conditions, [])
      |> Enum.reduce(query, fn
        {name, :==, value}, query -> where(query, [e], field(e, ^name) == ^value)
        {name, :!=, value}, query -> where(query, [e], field(e, ^name) != ^value)
      end)
      |> Repo.all()
      |> Enum.split(page_size)

    {events, if(rest != [], do: List.last(events).id)}
  end

  @doc """
  The events as the API returns them. The metadata stays out, since it
  holds the resource's whole configuration, such as webhook URLs.
  """
  def serialize(events) do
    names = actor_names(events)

    Enum.map(events, fn event ->
      event
      |> Map.take([:id, :action, :resource_type, :resource_id, :inserted_at])
      |> Map.merge(%{
        resource_name: resource_name(event),
        vault_name: event.metadata["vault_name"],
        project: event.metadata["project"],
        actor_type: actor_type(event.actor),
        actor_name: actor_name(event.actor, names)
      })
    end)
  end

  @doc "What the resource was called at the time, or nil."
  def resource_name(%{metadata: metadata}),
    do: metadata["name"] || get_in(metadata, ["after", "name"]) || metadata["workspace_id"]

  @doc """
  Who acted: a `user`, a `project_token`, an `account_token`, an app a user
  connected (`connected_app`), an `agent`, Tuist itself (`system`) or `unknown`.
  """
  def actor_type(%{"type" => "project"}), do: "project_token"
  def actor_type(%{"connection" => %{"type" => "oauth_grant"}}), do: "connected_app"
  def actor_type(%{"source" => "mcp"}), do: "agent"
  def actor_type(%{"connection" => _}), do: "agent"
  def actor_type(%{"workload_subject" => _}), do: "agent"
  def actor_type(%{"type" => type}) when type in ["user", "account_token", "system"], do: type
  def actor_type(_actor), do: "unknown"

  @doc "The actor's name, given `actor_names/1`, or nil once it is deleted."
  def actor_name(%{"type" => type, "id" => id}, names) when type in ["user", "project"], do: names[{type, id}]

  def actor_name(%{"type" => "account_token"} = actor, names),
    do: names[{"account_token", actor["token_id"]}] || names[{"user", actor["issued_by_user_id"]}]

  def actor_name(_actor, _names), do: nil

  @doc """
  What to call the people, tokens and projects behind the events, as a map of
  `{type, id}` to name. Those deleted since are missing.
  """
  def actor_names(events) do
    ids = fn key, type ->
      for %{actor: actor} <- events, type in [nil, actor["type"]], id = actor[key], uniq: true, do: id
    end

    users =
      from u in User,
        left_join: a in Account,
        on: a.user_id == u.id,
        where: u.id in ^Enum.uniq(ids.("id", "user") ++ ids.("issued_by_user_id", nil)),
        select: {{"user", u.id}, coalesce(a.name, fragment("'User #' || ?", u.id))}

    tokens = from t in AccountToken, where: t.id in ^ids.("token_id", nil), select: {{"account_token", t.id}, t.name}
    projects = from p in Project, where: p.id in ^ids.("id", "project"), select: {{"project", p.id}, p.name}

    Map.new(Enum.flat_map([users, tokens, projects], &Repo.all/1))
  end
end
