defmodule Tuist.Automations.Workers.SlackDigestWorker do
  @moduledoc """
  Sends the grouped Slack message of a send_slack action whose `delivery` is
  `"grouped"` or `"daily"`.

  `SendSlackAction` stores each matching test as a `SlackDigestEntry` and
  schedules this worker for the automation and channel: five minutes after the
  first match for `"grouped"`, and at the next 09:00 in the project's Slack
  report timezone (UTC when it has none) for `"daily"`. The worker turns those
  entries into one message with the automation's tests grouped by module,
  queues it for `SlackNotificationWorker`, which owns delivery, and deletes
  the entries in the same transaction. Entries whose automation is disabled or
  no longer groups messages for that channel are dropped.
  """
  use Oban.Worker, queue: :automation_notifications, max_attempts: 3

  import Ecto.Query

  alias Tuist.Automations.Actions.SendSlackAction
  alias Tuist.Automations.SlackDigestEntry
  alias Tuist.Automations.Workers.SlackNotificationWorker
  alias Tuist.Environment
  alias Tuist.Projects
  alias Tuist.Repo

  @group_delay_seconds 5 * 60
  @daily_send_time ~T[09:00:00]
  @grouped_deliveries ["grouped", "daily"]
  # Slack rejects messages with more than 50 blocks or a section text longer
  # than 3000 characters.
  @max_blocks 50
  @max_text_length 3000

  @doc """
  Schedules the grouped message of `alert` for `channel` and `delivery`
  (`"grouped"` or `"daily"`), unless one is already waiting. A send that is
  already running doesn't count, so tests that match while it runs get their
  own message.
  """
  def schedule(alert, channel, delivery) when delivery in @grouped_deliveries do
    %{alert_id: alert.id, channel: channel}
    |> new(
      scheduled_at: send_at(alert, delivery),
      unique: [period: :infinity, keys: [:alert_id, :channel], states: [:available, :scheduled, :retryable]]
    )
    |> Oban.insert()
  end

  defp send_at(_alert, "grouped"), do: DateTime.add(DateTime.utc_now(), @group_delay_seconds)

  defp send_at(alert, "daily") do
    timezone =
      case Projects.get_project_by_id(alert.project_id) do
        %{report_timezone: timezone} when is_binary(timezone) and timezone != "" -> timezone
        _ -> "Etc/UTC"
      end

    case DateTime.shift_zone(DateTime.utc_now(), timezone, Tzdata.TimeZoneDatabase) do
      {:ok, now} -> next_daily_send(now)
      {:error, _reason} -> next_daily_send(DateTime.utc_now())
    end
  end

  # The first 09:00 in `now`'s timezone after `now`, in UTC.
  defp next_daily_send(now) do
    today = DateTime.to_date(now)
    send_today = local_send_time(today, now.time_zone)

    send_at =
      if DateTime.after?(send_today, now), do: send_today, else: local_send_time(Date.add(today, 1), now.time_zone)

    DateTime.shift_zone!(send_at, "Etc/UTC", Tzdata.TimeZoneDatabase)
  end

  defp local_send_time(date, timezone) do
    case DateTime.new(date, @daily_send_time, timezone, Tzdata.TimeZoneDatabase) do
      {:ok, datetime} -> datetime
      {:ambiguous, first, _second} -> first
      {:gap, _before, just_after} -> just_after
    end
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"alert_id" => alert_id, "channel" => channel}}) do
    {:ok, _deleted} =
      Repo.transaction(fn ->
        entries =
          Repo.all(
            from(e in SlackDigestEntry,
              where: e.alert_id == ^alert_id and e.channel == ^channel,
              order_by: [asc: e.inserted_at],
              lock: "FOR UPDATE",
              preload: [alert: [project: :account]]
            )
          )

        deliverable =
          Enum.flat_map(entries, fn entry ->
            case grouped_action(entry) do
              nil -> []
              action -> [{entry, action}]
            end
          end)

        with [{%{alert: alert}, action} | _] <- deliverable do
          blocks = build_blocks(alert, deliverable)
          Oban.insert!(SlackNotificationWorker.new(%{alert_id: alert.id, action: action, blocks: blocks}))
        end

        ids = Enum.map(entries, & &1.id)
        Repo.delete_all(from(e in SlackDigestEntry, where: e.id in ^ids))
      end)

    :ok
  end

  defp grouped_action(%{alert: %{enabled: false}}), do: nil

  defp grouped_action(%{alert: alert, phase: phase, channel: channel}) do
    actions =
      case phase do
        "triggered" -> alert.trigger_actions
        "recovered" when alert.recovery_enabled -> alert.recovery_actions
        _ -> []
      end

    Enum.find(actions, fn action ->
      match?(%{"type" => "send_slack", "channel" => ^channel}, action) and action["delivery"] in @grouped_deliveries
    end)
  end

  defp build_blocks(%{project: project} = alert, deliverable) do
    project_url = "#{Environment.app_url()}/#{project.account.name}/#{project.name}"

    header = [
      {:header, %{type: "header", text: %{type: "plain_text", text: "Automation: #{alert.name}"}}},
      {:header,
       %{
         type: "context",
         elements: [
           %{type: "mrkdwn", text: "Project: <#{project_url}|#{project.account.name}/#{project.name}>"}
         ]
       }}
    ]

    fit_blocks(header ++ module_blocks(alert, deliverable, project), project_url)
  end

  # Triggered and recovered tests share the module groups. Each test is one
  # line with every event it went through in order, rendered with the
  # template of the action (trigger or recovery) of its latest event.
  defp module_blocks(alert, deliverable, project) do
    tests =
      deliverable
      |> Enum.group_by(fn {entry, _action} -> entry.test_case_id end)
      |> Enum.map(fn {_id, [{first, _action} | _] = test_deliverable} ->
        {_latest, action} = List.last(test_deliverable)

        events =
          test_deliverable
          |> Enum.map(fn {entry, _action} -> event_phrase(entry.event || entry.phase, alert.monitor_type) end)
          |> Enum.uniq()

        {first, action, events}
      end)

    tests
    |> Enum.group_by(fn {test, _action, _events} -> test.module_name end)
    |> Enum.sort_by(fn {module_name, module_tests} -> {-length(module_tests), module_name} end)
    |> Enum.map(fn {module_name, module_tests} ->
      {:module, module_block(module_name, module_tests, alert, project)}
    end)
  end

  defp module_block(module_name, tests, alert, project) do
    heading = "*#{escape(module_name)}*"

    lines =
      tests
      |> Enum.sort_by(fn {test, _action, _events} -> test.test_case_name end)
      |> Enum.map(fn {test, action, events} -> "• " <> render_line(alert, action, project, test, events) end)

    mrkdwn_section(fit_lines(heading, lines))
  end

  # Renders a test's line from the action's `digest_message` template, which
  # takes the immediate message's variables plus `{{event}}`. When the
  # template leaves `{{event}}` out, the line ends with the test's events.
  defp render_line(alert, action, project, test, events) do
    template =
      case action["digest_message"] do
        message when is_binary(message) and message != "" -> message
        _ -> SendSlackAction.default_digest_message()
      end

    test_case = %{
      id: test.test_case_id,
      name: test.test_case_name,
      module_name: test.module_name,
      suite_name: test.suite_name
    }

    line =
      template
      |> SendSlackAction.interpolate(alert, project, test_case)
      |> String.replace("{{event}}", Enum.join(events, ", "))

    if String.contains?(template, "{{event}}"), do: line, else: line <> " · " <> Enum.join(events, ", ")
  end

  defp event_phrase("triggered", monitor_type) when monitor_type in ["flaky_run_count", "flakiness_rate"],
    do: "detected as flaky"

  defp event_phrase("triggered", "test_duration"), do: "slower than the threshold"
  defp event_phrase("triggered", "reliability_rate"), do: "matched the reliability threshold"
  defp event_phrase("recovered", _monitor_type), do: "recovered"
  defp event_phrase("marked_flaky", _monitor_type), do: "marked flaky"
  defp event_phrase("unmarked_flaky", _monitor_type), do: "unmarked flaky"
  defp event_phrase("state_changed_to_muted", _monitor_type), do: "muted"
  defp event_phrase("state_changed_to_skipped", _monitor_type), do: "skipped"
  defp event_phrase("state_changed_to_enabled", _monitor_type), do: "re-enabled"
  defp event_phrase(_event, _monitor_type), do: "matched"

  # Keeps as many test lines as fit in one section, reserving room for the
  # line that counts the rest.
  defp fit_lines(heading, lines) do
    {kept, _size} =
      Enum.reduce_while(lines, {[], String.length(heading)}, fn line, {kept, size} ->
        new_size = size + 1 + String.length(line)

        if new_size <= @max_text_length - 40,
          do: {:cont, {[line | kept], new_size}},
          else: {:halt, {kept, size}}
      end)

    omitted = length(lines) - length(kept)
    more = if omitted > 0, do: ["…and #{omitted} more #{if omitted == 1, do: "test", else: "tests"}"], else: []

    Enum.join([heading | Enum.reverse(kept)] ++ more, "\n")
  end

  # Keeps the message within Slack's block limit, ending with a line that
  # counts the modules left out.
  defp fit_blocks(blocks, _project_url) when length(blocks) <= @max_blocks, do: Enum.map(blocks, &elem(&1, 1))

  defp fit_blocks(blocks, project_url) do
    {kept, dropped} = Enum.split(blocks, @max_blocks - 1)
    omitted = Enum.count(dropped, &match?({:module, _}, &1))

    footer =
      mrkdwn_section(
        "…and #{omitted} more #{if omitted == 1, do: "module", else: "modules"}. <#{project_url}/tests/test-cases|View test cases in Tuist>"
      )

    Enum.map(kept, &elem(&1, 1)) ++ [footer]
  end

  defp mrkdwn_section(text), do: %{type: "section", text: %{type: "mrkdwn", text: text}}

  defp escape(value), do: SendSlackAction.escape_mrkdwn(value)
end
