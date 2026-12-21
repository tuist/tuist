defmodule Tuist.Automations.Actions.SendWebhookAction do
  @moduledoc false
  alias Tuist.Automations.AccountRules
  alias Tuist.Tests
  alias Tuist.Webhooks.Dispatcher

  require Logger

  def execute(
        %AccountRules{monitor_type: "spend"} = rule,
        %{type: :spend, data: data},
        %{"webhook_endpoint_id" => endpoint_id},
        :triggered
      ) do
    Dispatcher.dispatch_spend_automation_event(rule, data, endpoint_id)
  end

  def execute(automation, %{type: :project, data: data}, %{"webhook_endpoint_id" => endpoint_id}, phase) do
    case Dispatcher.dispatch_project_automation_event(automation, data, endpoint_id, phase) do
      {:ok, :skipped} -> :ok
      result -> result
    end
  end

  def execute(automation, %{type: :test_case, id: test_case_id}, %{"webhook_endpoint_id" => endpoint_id}, phase) do
    with {:ok, test_case} <- Tests.get_test_case_by_id(test_case_id),
         {:ok, :skipped} <- Dispatcher.dispatch_automation_event(automation, test_case, endpoint_id, phase) do
      Logger.warning(
        "Automation #{automation.id} send_webhook skipped: endpoint #{endpoint_id} is missing, in another account, or not subscribed to automation.#{phase}"
      )

      :ok
    else
      {:error, :not_found} ->
        Logger.warning("Automation #{automation.id} send_webhook skipped: test case #{test_case_id} not found")
        :ok

      other ->
        other
    end
  end
end
