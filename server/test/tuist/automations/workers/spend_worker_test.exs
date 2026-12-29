defmodule Tuist.Automations.Workers.SpendWorkerTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  alias Tuist.Automations.AccountRules
  alias Tuist.Automations.Workers.SlackNotificationWorker
  alias Tuist.Automations.Workers.SpendWorker
  alias Tuist.Billing
  alias Tuist.Billing.Spend
  alias Tuist.Webhooks
  alias Tuist.Webhooks.Workers.DeliveryWorker
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.BillingFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  @attrs %{
    "name" => "Budget",
    "monitor_type" => "spend",
    "trigger_config" => %{"product" => "cache", "measure" => "projected", "threshold_cents" => 1001},
    "trigger_actions" => [%{"type" => "send_slack", "channel" => "C123", "message" => "Budget"}]
  }

  @first {~U[2026-03-12 00:00:00Z], ~U[2026-04-12 00:00:00Z]}
  @second {~U[2026-04-12 00:00:00Z], ~U[2026-05-12 00:00:00Z]}

  setup do
    account = AccountsFixtures.account_fixture()
    BillingFixtures.subscription_fixture(account_id: account.id)
    stub(Billing, :current_billing_period, fn _ -> @first end)
    %{account: account, job: %Oban.Job{args: %{"account_id" => account.id}}}
  end

  test "one evaluation per organization, one notification per cycle even when the forecast dips", %{
    account: account,
    job: job
  } do
    assert {:ok, rule} = AccountRules.create(account.id, :account, @attrs)
    assert {:ok, _} = AccountRules.create(account.id, :account, put_in(@attrs, ["trigger_config", "measure"], "actual"))
    ProjectsFixtures.project_fixture(account: account)
    assert Enum.all?(AccountRules.list(account.id), &(&1.alerts == []))
    assert :ok = SpendWorker.perform(%Oban.Job{args: %{}})
    assert [%{args: %{"account_id" => id}}] = all_enqueued(worker: SpendWorker)
    assert id == account.id

    for projected <- [nil, 1001, 1002, 999, 1003] do
      stub(Spend, :snapshot, fn _, @first -> %{"cache" => %{actual: 1001, projected: projected}} end)
      assert :ok = SpendWorker.perform(job)
      assert length(all_enqueued(worker: SlackNotificationWorker)) == if(projected in [nil, 1001], do: 0, else: 1)
    end

    assert {:ok, rule} = AccountRules.update(rule, :account, put_in(@attrs, ["trigger_config", "threshold_cents"], 999))
    assert :ok = SpendWorker.perform(job)
    assert [_] = all_enqueued(worker: SlackNotificationWorker)
    assert {:ok, _} = AccountRules.update(rule, :account, %{"enabled" => false})
    stub(Billing, :current_billing_period, fn _ -> @second end)
    stub(Spend, :snapshot, fn _, @second -> %{"cache" => %{actual: 1002, projected: 2000}} end)
    assert :ok = SpendWorker.perform(job)
    assert length(all_enqueued(worker: SlackNotificationWorker)) == 2
    stub(Billing, :current_billing_period, fn _ -> @first end)
    assert :ok = SpendWorker.perform(job)
    assert length(all_enqueued(worker: SlackNotificationWorker)) == 2
  end

  test "retries unavailable paid periods without pricing a calendar month and skips free accounts", %{
    account: account,
    job: job
  } do
    {:ok, rule} = AccountRules.create(account.id, :account, @attrs)
    expect(Billing, :current_billing_period, fn _ -> nil end)
    reject(&Spend.snapshot/2)
    assert {:error, :billing_period_unavailable} = SpendWorker.perform(job)
    assert is_nil(Repo.reload!(rule).last_spend_period_start)
    free = AccountsFixtures.account_fixture()
    assert :ok = SpendWorker.perform(%Oban.Job{args: %{"account_id" => free.id}})
  end

  test "late actual usage can notify after the new cycle already fired, once per cycle", %{account: account, job: job} do
    renewal = DateTime.add(DateTime.utc_now(:second), 3600)
    first = {DateTime.add(renewal, -28, :day), renewal}
    second = {renewal, DateTime.add(renewal, 31, :day)}
    attrs = put_in(@attrs, ["trigger_config", "measure"], "actual")
    {:ok, rule} = AccountRules.create(account.id, :account, attrs)
    {:ok, _} = AccountRules.create(account.id, :account, @attrs)
    stub(Billing, :current_billing_period, fn _ -> first end)
    stub(Spend, :snapshot, fn _, ^first -> %{"cache" => %{actual: 1000, projected: nil}} end)
    assert :ok = SpendWorker.perform(job)
    refute_enqueued(worker: SlackNotificationWorker)

    stub(DateTime, :utc_now, fn -> DateTime.add(renewal, 60) end)
    stub(Billing, :current_billing_period, fn _ -> second end)

    stub(Spend, :snapshot, fn
      _, ^first -> %{"cache" => %{actual: 1000, projected: 4000}}
      _, ^second -> %{"cache" => %{actual: 1200, projected: nil}}
    end)

    assert :ok = SpendWorker.perform(job)
    assert [_] = all_enqueued(worker: SlackNotificationWorker)
    {:ok, _} = AccountRules.create(account.id, :account, attrs)

    stub(Spend, :snapshot, fn
      _, ^first -> %{"cache" => %{actual: 1100, projected: 4000}}
      _, ^second -> %{"cache" => %{actual: 950, projected: nil}}
    end)

    assert :ok = SpendWorker.perform(job)
    assert :ok = SpendWorker.perform(job)
    assert [_, _] = jobs = all_enqueued(worker: SlackNotificationWorker)
    assert Enum.all?(jobs, &(&1.args["account_rule_id"] == rule.id))
    assert Repo.reload!(rule).last_spend_period_start == renewal
  end

  for mirror <- [:current, :missing, :expired] do
    test "a rule created in the final hour checks the previous cycle with a #{mirror} mirror" do
      renewal = DateTime.add(DateTime.utc_now(:second), 1800)
      start = DateTime.add(renewal, -31, :day)

      stub(Billing, :current_billing_period, fn account ->
        Mimic.call_original(Billing, :current_billing_period, [account])
      end)

      {from, to} =
        case unquote(mirror) do
          :current -> {start, renewal}
          :missing -> {nil, nil}
          :expired -> {DateTime.add(start, -30, :day), start}
        end

      account = AccountsFixtures.account_fixture()

      subscription =
        BillingFixtures.subscription_fixture(account_id: account.id, current_period_start: from, current_period_end: to)

      if to == renewal do
        reject(Stripe.Subscription, :retrieve, 1)
      else
        expect(Stripe.Subscription, :retrieve, fn id ->
          assert id == subscription.subscription_id
          {:ok, %{current_period_start: DateTime.to_unix(start), current_period_end: DateTime.to_unix(renewal)}}
        end)
      end

      assert_final_hour_notification(account, start, renewal)
    end
  end

  defp assert_final_hour_notification(account, start, renewal) do
    {:ok, rule} = AccountRules.create(account.id, :account, put_in(@attrs, ["trigger_config", "measure"], "actual"))
    stub(DateTime, :utc_now, fn -> DateTime.add(renewal, 60) end)
    stub(Billing, :current_billing_period, fn _ -> {renewal, DateTime.add(renewal, 28, :day)} end)

    stub(Spend, :snapshot, fn
      _, {^start, ^renewal} -> %{"cache" => %{actual: 1002}}
      _, {^renewal, _} -> %{"cache" => %{actual: 0}}
    end)

    job = %Oban.Job{args: %{"account_id" => account.id}}
    assert :ok = SpendWorker.perform(job)
    assert :ok = SpendWorker.perform(job)
    assert [_] = all_enqueued(worker: SlackNotificationWorker)
    assert Repo.reload!(rule).last_spend_period_start == start
  end

  test "only queued destinations consume the claim, including a mixed rule", %{account: account, job: job} do
    {:ok, endpoint, _} =
      Webhooks.create_endpoint(account.id, %{
        "name" => "Budget",
        "url" => "https://example.com/budget",
        "event_types" => ["automation.triggered"]
      })

    webhook = %{"type" => "send_webhook", "webhook_endpoint_id" => endpoint.id}
    {:ok, rule} = AccountRules.create(account.id, :account, %{@attrs | "trigger_actions" => [webhook]})

    {:ok, _} =
      AccountRules.create(account.id, :account, %{@attrs | "trigger_actions" => @attrs["trigger_actions"] ++ [webhook]})

    {:ok, endpoint} = Webhooks.update_endpoint(endpoint, %{"event_types" => ["automation.recovered"]})
    stub(Spend, :snapshot, fn _, @first -> %{"cache" => %{projected: 1500}} end)
    assert :ok = SpendWorker.perform(job)
    assert is_nil(Repo.reload!(rule).last_spend_period_start)
    refute_enqueued(worker: DeliveryWorker)
    {:ok, _} = Webhooks.update_endpoint(endpoint, %{"event_types" => ["automation.triggered"]})
    assert :ok = SpendWorker.perform(job)
    assert :ok = SpendWorker.perform(job)
    assert [_] = all_enqueued(worker: DeliveryWorker)
    assert [_] = all_enqueued(worker: SlackNotificationWorker)
    assert Repo.reload!(rule).last_spend_period_start == elem(@first, 0)
  end

  test "spend requires an account scope, a valid condition and immediate notifications" do
    account = AccountsFixtures.account_fixture()
    assert {:error, _} = AccountRules.create(account.id, :all, @attrs)

    for change <- [
          %{"trigger_config" => %{}},
          %{"recovery_enabled" => true},
          %{"trigger_actions" => [%{"type" => "add_label", "label" => "flaky"}]}
        ] do
      assert {:error, _} = AccountRules.create(account.id, :account, Map.merge(@attrs, change))
    end
  end
end
