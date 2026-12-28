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

  @doc """
  Queues the alert for a wrong authenticator code after a correct password,
  with the source address and time. One alert per user every five minutes:
  the code's attempt budget allows five guesses in that window, so a run of
  guesses sends one email per window instead of one per guess.
  """
  def enqueue_wrong_code(user, step, ip) do
    %{
      "user_id" => user.id,
      "event" => "wrong_code",
      "step" => step,
      "ip" => ip,
      "at" => Tuist.Time.utc_now() |> DateTime.truncate(:second) |> Calendar.strftime("%Y-%m-%d %H:%M:%S UTC")
    }
    |> new(unique: [period: 300, keys: [:user_id, :event]])
    |> Oban.insert!()
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"user_id" => id, "event" => event} = args}) do
    if user = Accounts.get_user_by_id(id) do
      case deliver_notification(user, event, args) do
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

  defp deliver_notification(user, "wrong_code", args), do: UserNotifier.deliver_wrong_code_notification(user, args)

  defp deliver_notification(user, event, _args) do
    {fun, arg} = Map.fetch!(@notifications, event)
    apply(UserNotifier, fun, [user, arg])
  end
end
