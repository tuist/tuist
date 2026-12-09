defmodule Tuist.Automations.Workers.SlackDigestWorkerTest do
  use TuistTestSupport.Cases.DataCase, async: true

  alias Tuist.Automations.SlackDigestEntry
  alias Tuist.Automations.Workers.SlackDigestWorker
  alias Tuist.Automations.Workers.SlackNotificationWorker
  alias TuistTestSupport.Fixtures.AutomationsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  @nine_utc ~U[2026-12-09 09:00:00Z]

  defp digest_action(channel, delivery \\ "daily_digest") do
    %{"type" => "send_slack", "channel" => channel, "message" => "unused", "delivery" => delivery}
  end

  defp entry(alert, channel, module_name, name, opts \\ []) do
    Repo.insert!(%SlackDigestEntry{
      alert_id: alert.id,
      channel: channel,
      phase: Keyword.get(opts, :phase, "triggered"),
      test_case_id: Keyword.get(opts, :test_case_id, Ecto.UUID.generate()),
      test_case_name: name,
      module_name: module_name,
      suite_name: "Suite"
    })
  end

  defp run(at), do: SlackDigestWorker.perform(%Oban.Job{args: %{}, scheduled_at: at})

  defp texts(blocks), do: blocks |> Enum.map(&get_in(&1, ["text", "text"])) |> Enum.reject(&is_nil/1)

  test "sends one message per channel with every automation's tests grouped by module" do
    project = ProjectsFixtures.project_fixture()

    flaky =
      AutomationsFixtures.automation_alert_fixture(
        project: project,
        name: "Flaky tests",
        trigger_actions: [digest_action("C1")]
      )

    slow =
      AutomationsFixtures.automation_alert_fixture(
        project: project,
        name: "Slow tests",
        monitor_type: "test_duration",
        trigger_config: %{"statistic" => "p50", "threshold" => 10_000, "window_type" => "last_days", "window" => "30d"},
        trigger_actions: [digest_action("C1")]
      )

    repeated_id = Ecto.UUID.generate()
    entry(flaky, "C1", "WalletTests", "testPay", test_case_id: repeated_id)
    entry(flaky, "C1", "WalletTests", "testPay", test_case_id: repeated_id)
    entry(flaky, "C1", "WalletTests", "testRefund")
    entry(flaky, "C1", "ShippingTests", "testAddress")
    entry(slow, "C1", "ShippingTests", "testLabel")

    assert :ok = run(@nine_utc)

    assert [job] = all_enqueued(worker: SlackNotificationWorker)
    assert job.args["alert_id"] in [flaky.id, slow.id]
    assert job.args["action"]["channel"] == "C1"

    text = job.args["blocks"] |> texts() |> Enum.join("\n")

    assert text =~ "Flaky tests"
    assert text =~ "Slow tests"
    [flaky_part, slow_part] = String.split(text, "Slow tests", parts: 2)

    assert flaky_part =~ ~r/WalletTests.*2 tests.*testPay.*testRefund/s
    assert flaky_part =~ ~r/ShippingTests.*1 test\b.*testAddress/s
    assert length(Regex.scan(~r/testPay/, flaky_part)) == 1
    refute flaky_part =~ "testLabel"
    assert slow_part =~ ~r/ShippingTests.*testLabel/s
    refute slow_part =~ "testAddress"

    assert Repo.all(SlackDigestEntry) == []
  end

  test "waits for 09:00 in the project's report timezone" do
    project = ProjectsFixtures.project_fixture()
    project |> Ecto.Changeset.change(report_timezone: "Europe/Vilnius") |> Repo.update!()
    alert = AutomationsFixtures.automation_alert_fixture(project: project, trigger_actions: [digest_action("C1")])
    entry(alert, "C1", "WalletTests", "testPay")

    assert :ok = run(@nine_utc)
    assert all_enqueued(worker: SlackNotificationWorker) == []
    assert [_entry] = Repo.all(SlackDigestEntry)

    assert :ok = run(~U[2026-12-09 07:00:00Z])
    assert [_job] = all_enqueued(worker: SlackNotificationWorker)
    assert Repo.all(SlackDigestEntry) == []
  end

  test "drops entries whose automation is disabled or no longer sends a digest to that channel" do
    project = ProjectsFixtures.project_fixture()

    disabled =
      AutomationsFixtures.automation_alert_fixture(
        project: project,
        enabled: false,
        trigger_actions: [digest_action("C1")]
      )

    immediate =
      AutomationsFixtures.automation_alert_fixture(project: project, trigger_actions: [digest_action("C1", "immediate")])

    moved = AutomationsFixtures.automation_alert_fixture(project: project, trigger_actions: [digest_action("C2")])

    entry(disabled, "C1", "WalletTests", "testPay")
    entry(immediate, "C1", "WalletTests", "testPay")
    entry(moved, "C1", "WalletTests", "testPay")
    entry(moved, "C2", "WalletTests", "testPay", phase: "recovered")

    assert :ok = run(@nine_utc)

    assert all_enqueued(worker: SlackNotificationWorker) == []
    assert Repo.all(SlackDigestEntry) == []
  end

  test "keeps a large digest within Slack's block limits and says how many tests it left out" do
    project = ProjectsFixtures.project_fixture()
    alert = AutomationsFixtures.automation_alert_fixture(project: project, trigger_actions: [digest_action("C1")])

    for i <- 1..120, do: entry(alert, "C1", "WalletTests", "test#{String.duplicate("Long", 10)}#{i}")
    for i <- 1..60, do: entry(alert, "C1", "Module#{i}Tests", "testOne")

    assert :ok = run(@nine_utc)

    assert [job] = all_enqueued(worker: SlackNotificationWorker)
    blocks = job.args["blocks"]
    assert length(blocks) <= 50
    assert Enum.all?(texts(blocks), &(String.length(&1) <= 3000))

    text = blocks |> texts() |> Enum.join("\n")
    assert text =~ ~r/WalletTests.*120 tests/s
    assert text =~ ~r/and \d+ more tests/
    assert text =~ ~r/and \d+ more modules/
  end
end
