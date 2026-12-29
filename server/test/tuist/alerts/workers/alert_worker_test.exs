defmodule Tuist.Alerts.Workers.AlertWorkerTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  import ExUnit.CaptureLog

  alias Tuist.Alerts
  alias Tuist.Alerts.Cutover
  alias Tuist.Alerts.Workers.AlertWorker
  alias Tuist.Automations.Regressions.State
  alias Tuist.Repo
  alias Tuist.Slack
  alias Tuist.Slack.Client
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.AlertsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  setup do
    user = %{account: account} = AccountsFixtures.user_fixture(preload: [:account])
    project = ProjectsFixtures.project_fixture(account_id: account.id)
    %{user: user, project: project, account: account}
  end

  describe "perform/1 with no args (cron mode)" do
    test "enqueues jobs for all alert rules", %{project: project} do
      # Given
      alert_rule = AlertsFixtures.alert_rule_fixture(project: project)

      expect(Oban, :insert!, fn changeset ->
        assert changeset.changes.args == %{alert_rule_id: alert_rule.id}
        %Oban.Job{}
      end)

      # When
      result = AlertWorker.perform(%Oban.Job{args: %{}})

      # Then
      assert result == :ok
    end
  end

  describe "perform/1 with alert_rule_id (job mode)" do
    test "shadow replays the same sample at the cooldown boundary without publishing", %{project: project} do
      now = DateTime.utc_now(:second)
      latest = %{inserted_at: DateTime.add(now, -24, :hour)}
      reject(&Alerts.measure/1)
      reject(&Slack.send_alert/1)

      for category <- [:cache_hit_rate, :test_run_duration, :build_run_duration, :bundle_size] do
        rule =
          AlertsFixtures.alert_rule_fixture(
            project: project,
            category: category,
            git_branch: "main",
            scheme: "App",
            bundle_name: "Demo",
            environment: :ci
          )

        current = if category == :cache_hit_rate, do: 80, else: 120
        sample = {:triggered, %{current: current, previous: 100}}
        assert {:match, :cooldown} = Cutover.shadow(rule, latest, DateTime.add(now, -1), :cooldown, :skipped)
        assert {:match, :triggered} = Cutover.shadow(rule, latest, now, :triggered, sample)
        assert {:match, :no_data} = Cutover.shadow(rule, nil, now, :no_data, :no_data)
        assert {:match, :healthy} = Cutover.shadow(rule, nil, now, :healthy, {:healthy, %{current: 100, previous: 100}})
      end

      assert Repo.all(Alerts.Alert) == []
      assert Repo.all(State) == []
      assert Repo.all(Oban.Job) == []
    end

    test "conversion mismatches and exceptions are observable without leaking credentials or blocking delivery", %{
      project: project
    } do
      rule = AlertsFixtures.alert_rule_fixture(project: project)
      job = %Oban.Job{args: %{"alert_rule_id" => rule.id}}
      expect(Alerts, :measure, 2, fn _ -> {:triggered, %{current: 120, previous: 100, deviation: 20.0}} end)
      expect(Slack, :encrypt_webhook_url, fn _ -> {:error, :invalid_webhook_url} end)
      expect(Slack, :encrypt_webhook_url, fn url -> raise url end)
      expect(Slack, :send_alert, fn _ -> {:error, :transient} end)
      expect(Slack, :send_alert, fn _ -> :ok end)

      log =
        capture_log(fn ->
          assert {:error, :transient} = AlertWorker.perform(job)
          assert :ok = AlertWorker.perform(job)
        end)

      assert log =~ "alert_rule_shadow outcome=mismatch rule_id=#{rule.id}"
      assert log =~ "legacy=triggered migrated=invalid_webhook_url"
      assert log =~ "alert_rule_shadow outcome=error rule_id=#{rule.id}"
      refute log =~ rule.slack_webhook_url
      refute log =~ rule.slack_channel_id
      assert [_] = Repo.all(Alerts.Alert)
    end

    test "sends alert when threshold is exceeded", %{project: project} do
      # Given
      alert_rule =
        AlertsFixtures.alert_rule_fixture(
          project: project,
          slack_webhook_url: "https://hooks.slack.com/services/T0/B0/abc"
        )

      triggered_result = %{current: 1200.0, previous: 1000.0, deviation: 20.0}

      expect(Alerts, :measure, fn _alert_rule -> {:triggered, triggered_result} end)

      expect(Slack, :send_alert, fn alert ->
        assert alert.current_value == 1200.0
        :ok
      end)

      # When
      result = AlertWorker.perform(%Oban.Job{args: %{"alert_rule_id" => alert_rule.id}})

      # Then
      assert result == :ok
      assert [_] = Repo.all(Alerts.Alert)
      assert Repo.all(State) == []
      assert Repo.all(Oban.Job) == []
    end

    test "retries an alert whose Slack delivery failed instead of starting its cooldown", %{project: project} do
      # Given
      alert_rule =
        AlertsFixtures.alert_rule_fixture(
          project: project,
          slack_webhook_url: "https://hooks.slack.com/services/T0/B0/abc"
        )

      stub(Alerts, :measure, fn _alert_rule -> {:triggered, %{current: 1200.0, previous: 1000.0, deviation: 20.0}} end)
      job = %Oban.Job{args: %{"alert_rule_id" => alert_rule.id}, max_attempts: 3}

      for {status, attempt} <- [{429, 1}, {503, 2}] do
        expect(Req, :post, fn _, _ -> {:ok, %Req.Response{status: status}} end)
        assert {:error, _} = AlertWorker.perform(%{job | attempt: attempt})
        assert Repo.all(Alerts.Alert) == []
      end

      expect(Req, :post, fn _, _ -> {:ok, %Req.Response{status: 200}} end)
      assert :ok = AlertWorker.perform(%{job | attempt: 3})
      assert [_delivered] = Repo.all(Alerts.Alert)
    end

    test "starts the cooldown when the last attempt fails, so an unknown failure isn't retried every tick", %{
      project: project
    } do
      # Given
      alert_rule =
        AlertsFixtures.alert_rule_fixture(
          project: project,
          slack_webhook_url: "https://hooks.slack.com/services/T0/B0/abc"
        )

      stub(Alerts, :measure, fn _alert_rule -> {:triggered, %{current: 1200.0, previous: 1000.0, deviation: 20.0}} end)
      expect(Client, :post_to_webhook, fn _url, _blocks -> {:error, "Unexpected status code: 503"} end)

      # When
      result =
        AlertWorker.perform(%Oban.Job{args: %{"alert_rule_id" => alert_rule.id}, attempt: 3, max_attempts: 3})

      # Then
      assert {:discard, _reason} = result
      assert [_cooldown] = Repo.all(Alerts.Alert)
    end

    test "starts the cooldown when Slack rejects the alert for good, so a dead webhook isn't retried", %{
      project: project
    } do
      # Given
      alert_rule =
        AlertsFixtures.alert_rule_fixture(
          project: project,
          slack_webhook_url: "https://hooks.slack.com/services/T0/B0/abc"
        )

      stub(Alerts, :measure, fn _alert_rule -> {:triggered, %{current: 1200.0, previous: 1000.0, deviation: 20.0}} end)
      expect(Client, :post_to_webhook, fn _url, _blocks -> {:error, :webhook_revoked} end)
      job = %Oban.Job{args: %{"alert_rule_id" => alert_rule.id}}

      # When
      assert {:discard, _reason} = AlertWorker.perform(job)
      assert :ok = AlertWorker.perform(job)

      # Then
      assert [_cooldown] = Repo.all(Alerts.Alert)
    end

    test "does not send alert when threshold is not exceeded", %{project: project} do
      # Given
      alert_rule = AlertsFixtures.alert_rule_fixture(project: project)

      expect(Alerts, :measure, fn _alert_rule -> {:healthy, %{current: 100, previous: 100, deviation: 0.0}} end)

      reject(&Client.post_to_webhook/2)

      # When
      result = AlertWorker.perform(%Oban.Job{args: %{"alert_rule_id" => alert_rule.id}})

      # Then
      assert result == :ok
    end

    test "does not send alert when cooldown has not elapsed", %{project: project} do
      # Given
      alert_rule = AlertsFixtures.alert_rule_fixture(project: project)

      AlertsFixtures.alert_fixture(alert_rule: alert_rule, inserted_at: DateTime.utc_now(:second))

      reject(&Alerts.measure/1)
      reject(&Client.post_to_webhook/2)

      # When
      result = AlertWorker.perform(%Oban.Job{args: %{"alert_rule_id" => alert_rule.id}})

      # Then
      assert result == :ok
    end

    test "returns :ok when alert rule has no webhook url" do
      other_user = AccountsFixtures.user_fixture()
      project = ProjectsFixtures.project_fixture(account_id: other_user.account.id)
      alert_rule = AlertsFixtures.alert_rule_fixture(project: project, slack_webhook_url: nil)

      reject(&Alerts.measure/1)
      reject(&Client.post_to_webhook/2)

      result = AlertWorker.perform(%Oban.Job{args: %{"alert_rule_id" => alert_rule.id}})

      assert result == :ok
    end
  end
end
