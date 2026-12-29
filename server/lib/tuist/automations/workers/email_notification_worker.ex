defmodule Tuist.Automations.Workers.EmailNotificationWorker do
  @moduledoc false
  use Oban.Worker, queue: :automation_notifications, max_attempts: 10
  use Gettext, backend: TuistWeb.Gettext

  alias Tuist.Accounts.UserNotifier
  alias Tuist.Automations
  alias Tuist.Automations.AccountRules
  alias Tuist.Automations.Actions.SendEmailAction
  alias Tuist.Environment
  alias Tuist.Projects
  alias Tuist.Repo
  alias Tuist.Tests

  @impl Oban.Worker
  def timeout(_job), do: to_timeout(minute: 1)

  @impl Oban.Worker
  def perform(%Oban.Job{args: args}) do
    with {rule, project} <- current_rule(args),
         true <- configured?(rule, args["phase"], args["recipient"]),
         email when is_binary(email) <- SendEmailAction.address(args["account_id"], rule.monitor_type, args["recipient"]),
         {paragraphs, button} <- content(args, rule, project) do
      case UserNotifier.deliver_automation_notification(email, args["phase"], rule.name, paragraphs, button) do
        {:ok, _} -> :ok
        {:error, _} -> {:error, :email_delivery_failed}
      end
    else
      _ -> :ok
    end
  end

  defp current_rule(%{"account_rule_id" => id, "account_id" => account_id}) do
    if rule = Repo.get_by(AccountRules, id: id, account_id: account_id, monitor_type: "spend", enabled: true) do
      {rule, nil}
    end
  end

  defp current_rule(%{"alert_id" => id, "account_id" => account_id}) do
    with {:ok, %{enabled: true} = alert} <- Automations.get_alert(id),
         %{account_id: ^account_id} = project <- Projects.get_project_by_id(alert.project_id) do
      {alert, project}
    else
      _ -> nil
    end
  end

  defp configured?(rule, phase, recipient) do
    actions =
      case phase do
        "triggered" -> rule.trigger_actions
        "recovered" -> if rule.recovery_enabled, do: rule.recovery_actions, else: []
      end

    Enum.any?(actions, &(&1["type"] == "send_email" and &1["recipient"] == recipient))
  end

  defp content(%{"data" => data}, _rule, nil) do
    product =
      if data["product"] == "all",
        do: dgettext("dashboard_projects", "All products"),
        else: data["product"] |> String.replace("_", " ") |> String.capitalize()

    measure =
      if data["measure"] == "actual",
        do: dgettext("dashboard_projects", "Actual spend"),
        else: dgettext("dashboard_projects", "Projected spend")

    amount = Money.to_string(Money.new(data["amount_cents"], :USD))
    threshold = Money.to_string(Money.new(data["threshold_cents"], :USD))

    summary =
      dgettext("dashboard_projects", "%{measure} of %{amount} exceeds your %{threshold} threshold.",
        measure: measure,
        amount: amount,
        threshold: threshold
      )

    paragraphs = ["#{data["account_name"]} · #{product}", summary, "#{data["period_start"]} – #{data["period_end"]}"]

    {paragraphs,
     {dgettext("dashboard_projects", "View usage"), Environment.app_url(path: "/#{data["account_name"]}/usage")}}
  end

  defp content(%{"entity" => %{"type" => "test_case", "id" => id} = entity}, _rule, project) do
    case Tests.get_test_case_by_id(id) do
      {:ok, test} when test.project_id == project.id ->
        details = Enum.reject([test.module_name, test.suite_name, test.name, entity["event"]], &is_nil/1)
        path = "/#{project.account.name}/#{project.name}/tests/test-cases/#{id}"

        {["#{project.account.name}/#{project.name}", Enum.join(details, " · ")],
         {dgettext("dashboard_projects", "View test case"), Environment.app_url(path: path)}}

      _ ->
        nil
    end
  end

  defp content(%{"entity" => %{"type" => "project", "data" => data}}, rule, project) do
    {path, label} = Automations.project_notification_link(project, rule, data)

    {["#{project.account.name}/#{project.name}", rule.monitor_type |> String.replace("_", " ") |> String.capitalize()],
     {label, Environment.app_url(path: "/#{project.account.name}/#{path}")}}
  end
end
