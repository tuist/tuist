defmodule Tuist.Accounts.Workers.SecurityNotificationWorker do
  @moduledoc """
  Security notifications are queued in the same transaction as the account
  change or recovery-code consumption, so delivery failures can be retried.
  Job arguments never contain credentials or recovery codes.
  """
  use Oban.Worker, queue: :default, max_attempts: 10

  alias Tuist.Accounts
  alias Tuist.Accounts.UserNotifier

  def enqueue(user, event) do
    %{"user_id" => user.id, "event" => to_string(event)}
    |> new()
    |> Oban.insert!()
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"user_id" => id, "event" => event}}) do
    if user = Accounts.get_user_by_id(id) do
      case deliver_notification(user, event) do
        {:ok, _email} -> :ok
        {:error, reason} -> {:error, reason}
      end
    else
      :ok
    end
  end

  @notifications %{
    "mfa_enabled" => {:deliver_mfa_change_notification, true},
    "mfa_disabled" => {:deliver_mfa_change_notification, false},
    "passkey_added" => {:deliver_passkey_change_notification, true},
    "passkey_removed" => {:deliver_passkey_change_notification, false},
    "ssh_key_added" => {:deliver_ssh_key_change_notification, true},
    "ssh_key_removed" => {:deliver_ssh_key_change_notification, false},
    "github_connected" => {:deliver_github_connection_notification, true},
    "github_disconnected" => {:deliver_github_connection_notification, false},
    "recovery_used" => {:deliver_recovery_notification, :used},
    "recovery_regenerated" => {:deliver_recovery_notification, :regenerated}
  }

  defp deliver_notification(user, event) do
    {fun, arg} = Map.fetch!(@notifications, event)
    apply(UserNotifier, fun, [user, arg])
  end
end
