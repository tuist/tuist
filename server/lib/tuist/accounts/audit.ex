defmodule Tuist.Accounts.Audit do
  @moduledoc """
  Records who changed an account's trust policies, Amp connections, webhook endpoints,
  account images and vaults (`account_audit_events`), which Settings > Audit log shows.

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

  @doc """
  Inserts an audit event, raising on failure so a change and its record commit
  or roll back together when called inside the change's transaction.
  """
  def record!(account_id, action, resource_type, resource_id, actor, metadata \\ %{}) do
    actor = describe(actor)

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
  A page of the account's log, newest first, as `{events, has_next_page?}`.
  `conditions` are `{field, operator, value}`, where the field is `:action` or
  `:resource_type` and the operator `:==` or `:!=`.
  """
  def list_page(%Account{id: account_id}, page, conditions \\ []) do
    query =
      from e in AuditEvent,
        where: e.account_id == ^account_id,
        order_by: [desc: e.id],
        limit: ^(@page_size + 1),
        offset: ^((page - 1) * @page_size)

    {events, rest} =
      conditions
      |> Enum.reduce(query, fn
        {name, :==, value}, query -> where(query, [e], field(e, ^name) == ^value)
        {name, :!=, value}, query -> where(query, [e], field(e, ^name) != ^value)
      end)
      |> Repo.all()
      |> Enum.split(@page_size)

    {events, rest != []}
  end

  @doc """
  What to call the people, tokens and projects behind the events, as a map of
  `{type, id}` to name. Those deleted since are missing.
  """
  def actor_names(events) do
    ids = fn key, type ->
      for %{actor: actor} <- events, type in [nil, actor["type"]], id = actor[key], uniq: true, do: id
    end

    users =
      from a in Account,
        where: a.user_id in ^Enum.uniq(ids.("id", "user") ++ ids.("issued_by_user_id", nil)),
        select: {{"user", a.user_id}, a.name}

    tokens = from t in AccountToken, where: t.id in ^ids.("token_id", nil), select: {{"account_token", t.id}, t.name}
    projects = from p in Project, where: p.id in ^ids.("id", "project"), select: {{"project", p.id}, p.name}

    Map.new(Enum.flat_map([users, tokens, projects], &Repo.all/1))
  end
end
