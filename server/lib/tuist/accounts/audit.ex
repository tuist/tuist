defmodule Tuist.Accounts.Audit do
  @moduledoc """
  Records who changed an account's trust policies, Amp connections, webhook endpoints and
  account images (`account_audit_events`).

  The actor is described, never authenticated, here: callers pass the subject
  they already authorized. Only identifiers are stored; never tokens, grants,
  signing secrets or request bodies.
  """
  import Ecto.Query

  alias Tuist.Accounts.Account
  alias Tuist.Accounts.AuditEvent
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Accounts.User
  alias Tuist.Projects.Project
  alias Tuist.Repo

  require Logger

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
end
