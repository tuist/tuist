defmodule Tuist.Automations.Workers.SlackNotificationWorker do
  @moduledoc false
  use Oban.Worker, queue: :automation_notifications, max_attempts: 10

  alias Tuist.Automations
  alias Tuist.Automations.AccountRules
  alias Tuist.Automations.Alerts.Alert
  alias Tuist.Projects
  alias Tuist.Repo
  alias Tuist.Slack
  alias Tuist.Slack.Client
  alias Tuist.Slack.Installation

  # Slack errors from a token refresh that mean the installation itself is gone.
  @revoked_installation_errors ~w(invalid_refresh_token invalid_auth token_revoked account_inactive)

  @impl Oban.Worker
  def timeout(_job), do: to_timeout(minute: 1)

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"account_rule_id" => id, "account_id" => account_id} = args}) do
    case Repo.get_by(AccountRules, id: id, account_id: account_id, monitor_type: "spend", enabled: true) do
      nil -> :ok
      rule -> deliver_current(rule, rule.trigger_actions, args["action"], args["blocks"])
    end
  end

  def perform(%Oban.Job{args: %{"alert_id" => id, "action" => action, "blocks" => blocks}}) do
    case Automations.get_alert(id) do
      {:ok, %Alert{enabled: true} = alert} ->
        # Cancel queued messages whose destination or template has been removed.
        # Actions match by webhook URL rather than ciphertext, which changes when
        # `Tuist.Vault.Reencryption` moves it to a new key, so re-encrypting an
        # alert does not cancel what it queued. That needs the queued copy to be
        # readable, which is why a rotation drains these jobs before dropping the
        # old key; the alert's own copy is the one delivered.
        actions =
          if alert.recovery_enabled, do: alert.trigger_actions ++ alert.recovery_actions, else: alert.trigger_actions

        deliver_current(alert, actions, action, blocks)

      _ ->
        :ok
    end
  end

  defp deliver_current(owner, actions, action, blocks) do
    case Enum.find(actions, &same_action?(&1, action)) do
      nil -> :ok
      current -> deliver(owner, current, blocks)
    end
  end

  defp same_action?(action, action), do: true

  defp same_action?(a, b) do
    Automations.redact_action(a) == Automations.redact_action(b) and
      match?({:ok, _}, webhook_url(a)) and webhook_url(a) == webhook_url(b)
  end

  defp webhook_url(action), do: action |> Map.get("webhook_url_encrypted") |> Slack.decrypt_webhook_url()

  defp deliver(_alert, %{"webhook_url_encrypted" => encrypted}, blocks) when is_binary(encrypted) and encrypted != "" do
    case Slack.decrypt_webhook_url(encrypted) do
      {:ok, url} -> Client.deliver_once({:webhook, url}, blocks)
      _ -> {:discard, :invalid_webhook}
    end
  end

  defp deliver(owner, %{"channel" => channel}, blocks) do
    account_id =
      case owner do
        %AccountRules{} -> owner.account_id
        %Alert{} -> Projects.get_project_by_id(owner.project_id).account_id
      end

    case Repo.get_by(Installation, account_id: account_id) do
      %Installation{} = installation ->
        case Slack.installation_access_token(installation) do
          {:ok, token} -> Client.deliver_once({:channel, token, channel}, blocks)
          {:error, error} when error in @revoked_installation_errors -> {:discard, :slack_rejected}
          {:error, _reason} -> {:error, :slack_token_refresh_failed}
        end

      _ ->
        {:discard, :missing_credentials}
    end
  end
end
