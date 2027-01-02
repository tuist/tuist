defmodule Tuist.Automations.Actions.SendEmailAction do
  @moduledoc false
  alias Tuist.Accounts
  alias Tuist.Accounts.User
  alias Tuist.Automations.Workers.EmailNotificationWorker
  alias Tuist.Projects

  def address(account_id, "spend", "billing") do
    with {:ok, account} <- Accounts.get_account_by_id(account_id),
         email when is_binary(email) <- account.billing_email,
         true <- User.email_valid?(email) do
      email
    else
      _ -> nil
    end
  end

  def address(account_id, _monitor, "@user:" <> value) do
    with {:ok, %{organization_id: org}} when is_integer(org) <- Accounts.get_account_by_id(account_id),
         %User{confirmed_at: confirmed} = user when not is_nil(confirmed) <-
           Accounts.resolve_member(%Tuist.Accounts.Organization{id: org}, "user:" <> value) do
      user.email
    else
      _ -> nil
    end
  end

  def address(account_id, _monitor, "@" <> handle) do
    with %{user_id: id} when is_integer(id) <- Accounts.get_account_by_handle(handle),
         %User{confirmed_at: confirmed} = user when not is_nil(confirmed) <- Accounts.get_user_by_id(id),
         true <- Accounts.owns_account_or_is_member_of_account_organization?(user, %{id: account_id}) do
      user.email
    else
      _ -> nil
    end
  end

  def address(_, _, _), do: nil

  def execute(rule, %{type: :spend, data: data}, action, :triggered) do
    if address(rule.account_id, "spend", action["recipient"]) do
      enqueue(%{account_rule_id: rule.id, account_id: rule.account_id, data: data}, action, :triggered)
    else
      {:ok, :skipped}
    end
  end

  def execute(alert, entity, action, phase) do
    project = Projects.get_project_by_id(alert.project_id)
    args = %{alert_id: alert.id, account_id: project.account_id, entity: Map.take(entity, [:type, :data, :id, :event])}
    enqueue(args, action, phase)
  end

  defp enqueue(args, action, phase) do
    args = Map.merge(args, %{recipient: action["recipient"], phase: phase})

    case Oban.insert(EmailNotificationWorker.new(args)) do
      {:ok, _job} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end
end
