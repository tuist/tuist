defmodule Tuist.Automations.Actions.SpendDeliveryTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic
  use Bamboo.Test

  alias Tuist.Automations.AccountRules
  alias Tuist.Automations.ActionExecutor
  alias Tuist.Automations.Actions.SendSlackAction
  alias Tuist.Automations.Actions.SendWebhookAction
  alias Tuist.Automations.Workers.EmailNotificationWorker
  alias Tuist.Automations.Workers.SlackNotificationWorker
  alias Tuist.Slack
  alias Tuist.Slack.Client
  alias Tuist.Webhooks
  alias Tuist.Webhooks.Workers.DeliveryWorker
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.SlackFixtures

  setup do
    account = AccountsFixtures.account_fixture()
    action = %{"type" => "send_slack", "channel" => "C123", "message" => "Budget {{automation.name}} {{event}}"}

    rule =
      Repo.insert!(%AccountRules{
        account_id: account.id,
        all_projects: false,
        name: "A<&>",
        monitor_type: "spend",
        trigger_actions: [action]
      })

    data = %{
      "account_name" => account.name,
      "product" => "remote_execution",
      "measure" => "projected",
      "amount_cents" => 12_305,
      "threshold_cents" => 10_000,
      "currency" => "USD",
      "period_start" => "2026-01-01",
      "period_end" => "2026-02-01"
    }

    %{rule: rule, entity: %{type: :spend, data: data}, action: action}
  end

  test "emails the billing contact the amount, threshold and usage link", %{rule: rule, entity: entity} do
    action = %{"type" => "send_email", "recipient" => "billing"}
    rule = Repo.update!(Ecto.Changeset.change(rule, trigger_actions: [action]))
    account = Repo.get!(Tuist.Accounts.Account, rule.account_id)
    Repo.update!(Ecto.Changeset.change(account, billing_email: "finance@example.com"))
    assert :ok = ActionExecutor.execute_actions([action], rule, entity)
    assert [job] = all_enqueued(worker: EmailNotificationWorker)
    assert :ok = EmailNotificationWorker.perform(job)
    assert_delivered_email_matches(%{to: [{_, "finance@example.com"}], text_body: text})
    assert text =~ "Projected spend of $123.05 exceeds your $100.00 threshold."
    assert text =~ "/#{account.name}/usage"
  end

  test "queues the spend summary and resolves credentials only at delivery", %{rule: rule, entity: entity, action: action} do
    assert :ok = SendSlackAction.execute(rule, entity, action, :triggered)
    assert [job] = all_enqueued(worker: SlackNotificationWorker)
    assert job.args["account_rule_id"] == rule.id
    [_, section] = job.args["blocks"]
    message = section["text"]["text"]
    assert message =~ "Budget A&lt;&amp;&gt; triggered"
    assert message =~ "Projected spend"
    assert message =~ "Remote execution"
    assert message =~ "$123.05 (threshold: $100.00)"
    assert message =~ "2026-01-01 – 2026-02-01"
    assert message =~ "/#{entity.data["account_name"]}/usage|View Usage>"

    installation = SlackFixtures.slack_installation_fixture(account_id: rule.account_id)

    expect(Client, :deliver_once, fn {:channel, token, "C123"}, blocks ->
      assert token == installation.access_token
      assert blocks == job.args["blocks"]
      {:snooze, 30}
    end)

    assert {:snooze, 30} = SlackNotificationWorker.perform(job)
  end

  test "keeps Slack URLs encrypted and cancels stale or foreign jobs", %{rule: rule, entity: entity, action: action} do
    url = "https://hooks.slack.com/services/test"
    {:ok, encrypted} = Slack.encrypt_webhook_url(url)
    action = Map.put(action, "webhook_url_encrypted", encrypted)
    rule = Repo.update!(Ecto.Changeset.change(rule, trigger_actions: [action]))
    assert :ok = SendSlackAction.execute(rule, entity, action, :triggered)
    assert [job] = all_enqueued(worker: SlackNotificationWorker)
    refute inspect(job.args) =~ url
    expect(Client, :deliver_once, fn {:webhook, ^url}, _ -> {:error, :slack_transport_error} end)
    assert {:error, :slack_transport_error} = SlackNotificationWorker.perform(job)
    assert :ok = SlackNotificationWorker.perform(put_in(job.args["account_id"], AccountsFixtures.account_fixture().id))
    rule = Repo.update!(Ecto.Changeset.change(rule, enabled: false))
    assert :ok = SlackNotificationWorker.perform(job)
    rule = Repo.update!(Ecto.Changeset.change(rule, enabled: true, trigger_actions: []))
    assert :ok = SlackNotificationWorker.perform(job)
    Repo.delete!(rule)
    assert :ok = SlackNotificationWorker.perform(job)
  end

  test "targets only the account's selected automation.triggered subscriber", %{rule: rule, entity: entity} do
    target = webhook(rule.account_id, "automation.triggered")
    foreign = webhook(AccountsFixtures.account_fixture().id, "automation.triggered")
    recovery = webhook(rule.account_id, "automation.recovered")

    for action <- [foreign, recovery] do
      assert {:ok, :skipped} = SendWebhookAction.execute(rule, entity, action, :triggered)
    end

    assert :ok = SendWebhookAction.execute(rule, entity, target, :triggered)
    assert [job] = all_enqueued(worker: DeliveryWorker)
    assert job.args["webhook_endpoint_id"] == target["webhook_endpoint_id"]
    payload = job.meta["payload"]
    assert payload["type"] == "automation.triggered"
    assert payload["object"] == entity.data
    assert payload["automation"] == %{"id" => rule.id, "name" => rule.name, "monitor_type" => "spend"}
  end

  test "both jobs roll back with the caller's transaction", %{rule: rule, entity: entity, action: action} do
    target = webhook(rule.account_id, "automation.triggered")

    assert {:error, :abort} =
             Repo.transact(fn ->
               assert :ok = SendSlackAction.execute(rule, entity, action, :triggered)
               assert :ok = SendWebhookAction.execute(rule, entity, target, :triggered)
               assert_enqueued(worker: SlackNotificationWorker)
               assert_enqueued(worker: DeliveryWorker)
               {:error, :abort}
             end)

    refute_enqueued(worker: SlackNotificationWorker)
    refute_enqueued(worker: DeliveryWorker)
  end

  defp webhook(account_id, event) do
    {:ok, endpoint, _} =
      Webhooks.create_endpoint(account_id, %{
        "name" => "Spend",
        "url" => "https://example.com/spend",
        "event_types" => [event]
      })

    %{"type" => "send_webhook", "webhook_endpoint_id" => endpoint.id}
  end
end
