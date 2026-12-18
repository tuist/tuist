defmodule Tuist.Automations.Workers.SlackDigestWorkerTest do
  use TuistTestSupport.Cases.DataCase, async: true

  alias Tuist.Automations.SlackDigestEntry
  alias Tuist.Automations.Workers.SlackDigestWorker
  alias Tuist.Automations.Workers.SlackNotificationWorker
  alias TuistTestSupport.Fixtures.AutomationsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  defp grouped_action(channel, delivery \\ "grouped") do
    %{"type" => "send_slack", "channel" => channel, "message" => "unused", "delivery" => delivery}
  end

  defp entry(alert, channel, module_name, name, opts \\ []) do
    Repo.insert!(%SlackDigestEntry{
      alert_id: alert.id,
      channel: channel,
      phase: Keyword.get(opts, :phase, "triggered"),
      event: Keyword.get(opts, :event, "triggered"),
      test_case_id: Keyword.get(opts, :test_case_id, Ecto.UUID.generate()),
      test_case_name: name,
      module_name: module_name,
      suite_name: "Suite"
    })
  end

  # Without a delivery, as sends scheduled before daily delivery existed.
  defp run(alert, channel),
    do: SlackDigestWorker.perform(%Oban.Job{args: %{"alert_id" => alert.id, "channel" => channel}})

  defp run(alert, channel, delivery),
    do:
      SlackDigestWorker.perform(%Oban.Job{args: %{"alert_id" => alert.id, "channel" => channel, "delivery" => delivery}})

  defp texts(blocks), do: blocks |> Enum.map(&get_in(&1, ["text", "text"])) |> Enum.reject(&is_nil/1)

  test "sends one message with the automation's pending tests for the channel, grouped by module" do
    project = ProjectsFixtures.project_fixture()

    flaky =
      AutomationsFixtures.automation_alert_fixture(
        project: project,
        name: "Flaky tests",
        trigger_actions: [
          %{"type" => "change_state", "state" => "skipped"},
          grouped_action("C1"),
          grouped_action("C2")
        ]
      )

    other = AutomationsFixtures.automation_alert_fixture(project: project, trigger_actions: [grouped_action("C1")])

    repeated_id = Ecto.UUID.generate()
    entry(flaky, "C1", "WalletTests", "testPay", test_case_id: repeated_id)
    entry(flaky, "C1", "WalletTests", "testPay", test_case_id: repeated_id)
    entry(flaky, "C1", "WalletTests", "testRefund")
    entry(flaky, "C1", "ShippingTests", "testAddress")
    other_channel = entry(flaky, "C2", "WalletTests", "testOtherChannel")
    other_alert = entry(other, "C1", "WalletTests", "testOtherAlert")

    assert :ok = run(flaky, "C1")

    assert [job] = all_enqueued(worker: SlackNotificationWorker)
    assert job.args["alert_id"] == flaky.id
    assert job.args["action"]["channel"] == "C1"

    project_url = "#{Tuist.Environment.app_url()}/#{project.account.name}/#{project.name}"

    assert [
             %{"type" => "header", "text" => %{"text" => "Automation: Flaky tests"}},
             %{"type" => "context", "elements" => [%{"text" => context}]}
             | modules
           ] = job.args["blocks"]

    assert context == "Project: <#{project_url}|#{project.account.name}/#{project.name}>"

    assert [wallet, shipping] = texts(modules)
    assert wallet =~ ~r/\A\*WalletTests\*\n• .*testPay>.*\n• .*testRefund>/
    assert shipping =~ ~r/\A\*ShippingTests\*\n• \*<[^|]+\|testAddress>\*  has been detected as flaky\z/

    text = Enum.join([wallet, shipping], "\n")
    assert length(Regex.scan(~r/testPay/, text)) == 1
    refute text =~ ~r/\d tests?\b/
    refute text =~ "testOtherChannel"
    refute text =~ "testOtherAlert"

    assert Enum.sort([other_channel.id, other_alert.id]) ==
             SlackDigestEntry |> Repo.all() |> Enum.map(& &1.id) |> Enum.sort()
  end

  test "says what happened to each test when the tests changed in different ways" do
    project = ProjectsFixtures.project_fixture()

    alert =
      AutomationsFixtures.automation_alert_fixture(
        project: project,
        name: "Test changes",
        monitor_type: "test_updated",
        trigger_config: %{"events" => ["marked_flaky", "state_changed_to_muted"]},
        trigger_actions: [grouped_action("C1")]
      )

    entry(alert, "C1", "WalletTests", "testPay()", event: "marked_flaky")
    entry(alert, "C1", "WalletTests", "testRefund()", event: "marked_flaky")
    entry(alert, "C1", "ShippingTests", "testLabel()", event: "state_changed_to_muted")

    assert :ok = run(alert, "C1")

    assert [job] = all_enqueued(worker: SlackNotificationWorker)
    text = job.args["blocks"] |> texts() |> Enum.join("\n")

    refute text =~ "3 tests"
    assert text =~ ~r/\|testPay\(\)>\*  has been marked flaky\n/
    assert text =~ ~r/\|testLabel\(\)>\*  has been muted\z/
  end

  test "lists recovered tests with the others under their module, using the recovery action's template" do
    project = ProjectsFixtures.project_fixture()

    alert =
      AutomationsFixtures.automation_alert_fixture(
        project: project,
        trigger_actions: [grouped_action("C1")],
        recovery_enabled: true,
        recovery_config: %{"window_type" => "last_days", "window" => "14d"},
        recovery_actions: [
          %{"type" => "remove_label", "label" => "flaky"},
          Map.put(grouped_action("C1"), "digest_message", "{{test_case.name}} is back ({{event}})")
        ]
      )

    entry(alert, "C1", "WalletTests", "testPay()")
    entry(alert, "C1", "WalletTests", "testBalance()", phase: "recovered", event: "recovered")
    entry(alert, "C1", "ShippingTests", "testLabel()", phase: "recovered", event: "recovered")

    assert :ok = run(alert, "C1")

    assert [job] = all_enqueued(worker: SlackNotificationWorker)
    assert [_header, _project | modules] = job.args["blocks"]
    refute Enum.any?(modules, &(&1["type"] == "divider"))

    assert [wallet, shipping] = texts(modules)

    assert wallet =~
             ~r/\A\*WalletTests\*\n• testBalance\(\) is back \(recovered\)\n• .*testPay\(\)>\*  has been detected as flaky\z/

    assert shipping == "*ShippingTests*\n• testLabel() is back (recovered)"
    refute Enum.join([wallet, shipping]) =~ "Recovered"
  end

  test "renders each test with the action's line template" do
    project = ProjectsFixtures.project_fixture()

    action =
      Map.put(
        grouped_action("C1"),
        "digest_message",
        "{{test_case.suite_name}}.{{test_case.name}} in {{test_case.module_name}}: {{event}} (<{{test_case.url}}|open>, {{automation.name}})"
      )

    alert =
      AutomationsFixtures.automation_alert_fixture(
        project: project,
        name: "Test changes",
        monitor_type: "test_updated",
        trigger_config: %{"events" => ["marked_flaky", "state_changed_to_muted"]},
        trigger_actions: [action]
      )

    pay = entry(alert, "C1", "WalletTests", "testPay<1>()", event: "marked_flaky")
    entry(alert, "C1", "ShippingTests", "testLabel()", event: "state_changed_to_muted")

    assert :ok = run(alert, "C1")

    assert [job] = all_enqueued(worker: SlackNotificationWorker)
    text = job.args["blocks"] |> texts() |> Enum.join("\n")

    assert text =~
             "• Suite.testPay&lt;1&gt;() in WalletTests: marked flaky (<#{Tuist.Environment.app_url()}/#{project.account.name}/#{project.name}/tests/test-cases/#{pay.test_case_id}|open>, Test changes)"

    assert text =~ "• Suite.testLabel() in ShippingTests: muted ("
    refute text =~ "Test changes) · "
  end

  test "drops the pending tests when the automation is disabled or no longer sends to that channel" do
    project = ProjectsFixtures.project_fixture()

    disabled =
      AutomationsFixtures.automation_alert_fixture(
        project: project,
        enabled: false,
        trigger_actions: [grouped_action("C1")]
      )

    moved = AutomationsFixtures.automation_alert_fixture(project: project, trigger_actions: [grouped_action("C2")])

    entry(disabled, "C1", "WalletTests", "testPay")
    entry(moved, "C1", "WalletTests", "testPay")
    entry(moved, "C2", "WalletTests", "testPay", phase: "recovered", event: "recovered")

    for {alert, channel} <- [{disabled, "C1"}, {moved, "C1"}, {moved, "C2"}] do
      assert :ok = run(alert, channel)
    end

    assert all_enqueued(worker: SlackNotificationWorker) == []
    assert Repo.all(SlackDigestEntry) == []
  end

  test "a send takes only the tests whose action has its delivery and schedules the other delivery's send" do
    project = ProjectsFixtures.project_fixture()

    alert =
      AutomationsFixtures.automation_alert_fixture(
        project: project,
        trigger_actions: [grouped_action("C1")],
        recovery_enabled: true,
        recovery_config: %{"window_type" => "last_days", "window" => "14d"},
        recovery_actions: [grouped_action("C1", "daily")]
      )

    entry(alert, "C1", "WalletTests", "testFlaky()")
    entry(alert, "C1", "WalletTests", "testBack()", phase: "recovered", event: "recovered")

    assert :ok = run(alert, "C1", "grouped")

    assert [job] = all_enqueued(worker: SlackNotificationWorker)
    text = job.args["blocks"] |> texts() |> Enum.join("\n")
    assert text =~ "testFlaky()"
    refute text =~ "testBack()"

    assert [%{test_case_name: "testBack()"}] = Repo.all(SlackDigestEntry)
    assert [daily] = all_enqueued(worker: SlackDigestWorker)
    assert daily.args == %{"alert_id" => alert.id, "channel" => "C1", "delivery" => "daily"}
    assert DateTime.diff(daily.scheduled_at, DateTime.utc_now(), :second) > 0
  end

  test "carries pending tests over to the action's new delivery" do
    project = ProjectsFixtures.project_fixture()

    # Matched while the action sent daily, which is now grouped: the daily
    # send hands them to a grouped send instead of dropping them.
    switched = AutomationsFixtures.automation_alert_fixture(project: project, trigger_actions: [grouped_action("C1")])
    entry(switched, "C1", "WalletTests", "testPay()")

    assert :ok = run(switched, "C1", "daily")
    assert all_enqueued(worker: SlackNotificationWorker) == []
    assert [grouped] = all_enqueued(worker: SlackDigestWorker)
    assert grouped.args == %{"alert_id" => switched.id, "channel" => "C1", "delivery" => "grouped"}
    assert DateTime.diff(grouped.scheduled_at, DateTime.utc_now(), :second) in 290..300

    assert :ok = run(switched, "C1", "grouped")
    assert [job] = all_enqueued(worker: SlackNotificationWorker)
    assert job.args["blocks"] |> texts() |> Enum.join() =~ "testPay()"

    # Matched while grouped, now sent immediately: the waiting send posts them.
    immediate =
      AutomationsFixtures.automation_alert_fixture(project: project, trigger_actions: [grouped_action("C2", "immediate")])

    entry(immediate, "C2", "ShippingTests", "testLabel()")

    assert :ok = run(immediate, "C2")

    assert [_, %{args: %{"alert_id" => alert_id, "blocks" => blocks}}] =
             Enum.sort_by(all_enqueued(worker: SlackNotificationWorker), & &1.id)

    assert alert_id == immediate.id
    assert blocks |> texts() |> Enum.join() =~ "testLabel()"
    assert Repo.all(SlackDigestEntry) == []
  end

  test "keeps a large message within Slack's block limits and says how many tests it left out" do
    project = ProjectsFixtures.project_fixture()
    alert = AutomationsFixtures.automation_alert_fixture(project: project, trigger_actions: [grouped_action("C1")])

    for i <- 1..120, do: entry(alert, "C1", "WalletTests", "test#{String.duplicate("Long", 10)}#{i}")
    for i <- 1..60, do: entry(alert, "C1", "Module#{i}Tests", "testOne")

    assert :ok = run(alert, "C1")

    assert [job] = all_enqueued(worker: SlackNotificationWorker)
    blocks = job.args["blocks"]
    assert length(blocks) <= 50
    assert Enum.all?(texts(blocks), &(String.length(&1) <= 3000))

    text = blocks |> texts() |> Enum.join("\n")
    assert text =~ ~r/WalletTests/
    assert text =~ ~r/and \d+ more tests/
    assert text =~ ~r/and \d+ more modules/
  end
end
