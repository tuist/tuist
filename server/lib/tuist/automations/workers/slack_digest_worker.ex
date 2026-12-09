defmodule Tuist.Automations.Workers.SlackDigestWorker do
  @moduledoc """
  Sends the daily Slack digest of automations whose Slack action has
  `"delivery" => "daily_digest"`.

  Runs hourly. At 09:00 in a project's report timezone (UTC when unset), it
  turns the project's pending `SlackDigestEntry` rows into one message per
  channel, with a section per automation and its tests grouped by module.
  The message is queued for `SlackNotificationWorker`, which owns delivery,
  and the entries are deleted in the same transaction. Entries whose
  automation is disabled or no longer sends a digest to that channel are
  dropped.
  """
  use Oban.Worker, queue: :automation_notifications, max_attempts: 3, unique: [period: 60 * 50]

  import Ecto.Query

  alias Tuist.Automations.Actions.SendSlackAction
  alias Tuist.Automations.SlackDigestEntry
  alias Tuist.Automations.Workers.SlackNotificationWorker
  alias Tuist.Environment
  alias Tuist.Repo

  @digest_hour 9
  # Slack rejects messages with more than 50 blocks or a section text longer
  # than 3000 characters.
  @max_blocks 50
  @max_text_length 3000

  @impl Oban.Worker
  def perform(%Oban.Job{scheduled_at: now}) do
    from(e in SlackDigestEntry, order_by: [asc: e.inserted_at], preload: [alert: [project: :account]])
    |> Repo.all()
    |> Enum.group_by(& &1.alert.project_id)
    |> Enum.each(fn {_project_id, [%{alert: %{project: project}} | _] = entries} ->
      if due?(project, now), do: send_digests(project, entries)
    end)

    :ok
  end

  defp due?(project, now) do
    case Timex.Timezone.convert(now, project.report_timezone || "Etc/UTC") do
      %DateTime{hour: hour} -> hour == @digest_hour
      _invalid_timezone -> now.hour == @digest_hour
    end
  end

  defp send_digests(project, entries) do
    Repo.transaction(fn ->
      entries
      |> Enum.flat_map(fn entry ->
        case digest_action(entry) do
          nil -> []
          action -> [{entry, action}]
        end
      end)
      |> Enum.group_by(fn {entry, _action} -> entry.channel end)
      |> Enum.each(fn {_channel, [{%{alert: alert}, action} | _] = deliverable} ->
        blocks = build_blocks(project, deliverable)
        Oban.insert!(SlackNotificationWorker.new(%{alert_id: alert.id, action: action, blocks: blocks}))
      end)

      ids = Enum.map(entries, & &1.id)
      Repo.delete_all(from(e in SlackDigestEntry, where: e.id in ^ids))
    end)
  end

  defp digest_action(%{alert: %{enabled: false}}), do: nil

  defp digest_action(%{alert: alert, phase: phase, channel: channel}) do
    actions =
      case phase do
        "triggered" -> alert.trigger_actions
        "recovered" when alert.recovery_enabled -> alert.recovery_actions
        _ -> []
      end

    Enum.find(actions, &match?(%{"type" => "send_slack", "delivery" => "daily_digest", "channel" => ^channel}, &1))
  end

  defp build_blocks(project, deliverable) do
    project_url = "#{Environment.app_url()}/#{project.account.name}/#{project.name}"

    sections =
      deliverable
      # Sorted by automation, with its triggered tests before its recovered ones.
      |> Enum.group_by(fn {entry, _action} -> {entry.alert.name, entry.alert.id, entry.phase == "recovered"} end)
      |> Enum.sort_by(fn {key, _deliverable} -> key end)
      |> Enum.flat_map(fn {{_name, _id, recovered?}, [{%{alert: alert}, action} | _] = section} ->
        section_blocks(alert, action, recovered?, Enum.map(section, &elem(&1, 0)), project)
      end)

    header = [
      {:header, %{type: "header", text: %{type: "plain_text", text: ":robot_face: Daily automation digest"}}},
      {:header,
       %{
         type: "context",
         elements: [%{type: "mrkdwn", text: "<#{project_url}|#{project.account.name}/#{project.name}>"}]
       }}
    ]

    fit_blocks(header ++ sections, project_url)
  end

  defp section_blocks(alert, action, recovered?, entries, project) do
    # One row per test, with every event it went through in order.
    tests =
      entries
      |> Enum.group_by(& &1.test_case_id)
      |> Enum.map(fn {_id, [first | _] = test_entries} ->
        events = test_entries |> Enum.map(&event_phrase(&1.event || "triggered", alert.monitor_type)) |> Enum.uniq()
        {first, events}
      end)

    event_counts = tests |> Enum.flat_map(&elem(&1, 1)) |> Enum.frequencies()
    mixed? = map_size(event_counts) > 1

    modules =
      tests
      |> Enum.group_by(fn {test, _events} -> test.module_name end)
      |> Enum.sort_by(fn {module_name, module_tests} -> {-length(module_tests), module_name} end)
      |> Enum.map(fn {module_name, module_tests} ->
        {:module, module_block(module_name, module_tests, line_renderer(alert, action, project, mixed?))}
      end)

    title = "*#{escape(alert.name)}* · #{tests_label(length(tests))}"
    summary = events_summary(event_counts) <> actions_summary(alert, recovered?)

    [
      {:title, %{type: "divider"}},
      {:title, mrkdwn_section(title <> "\n" <> summary)}
      | modules
    ]
  end

  defp module_block(module_name, tests, render_line) do
    heading = "*#{escape(module_name)}* · #{tests_label(length(tests))}"

    lines =
      tests
      |> Enum.sort_by(fn {test, _events} -> test.test_case_name end)
      |> Enum.map(fn {test, events} -> "• " <> render_line.(test, events) end)

    mrkdwn_section(fit_lines(heading, lines))
  end

  # Renders a test's line from the action's `digest_message` template, which
  # takes the immediate message's variables plus `{{event}}`. When a section
  # mixes events and the template leaves `{{event}}` out, the line ends with
  # the test's events.
  defp line_renderer(alert, action, project, mixed?) do
    template =
      case action["digest_message"] do
        message when is_binary(message) and message != "" -> message
        _ -> SendSlackAction.default_digest_message()
      end

    append_events? = mixed? and not String.contains?(template, "{{event}}")

    fn test, events ->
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

      if append_events?, do: line <> " · " <> Enum.join(events, ", "), else: line
    end
  end

  # "Detected as flaky" when every test went through the same event, and
  # "2 marked flaky · 1 muted" when they differ.
  defp events_summary(event_counts) when map_size(event_counts) == 1 do
    [{event, _count}] = Map.to_list(event_counts)
    String.capitalize(event)
  end

  defp events_summary(event_counts) do
    event_counts
    |> Enum.sort_by(fn {event, count} -> {-count, event} end)
    |> Enum.map_join(" · ", fn {event, count} -> "#{count} #{event}" end)
  end

  # The test changes the automation applied along with the digest, read from
  # its current actions.
  defp actions_summary(alert, recovered?) do
    actions = if recovered?, do: alert.recovery_actions, else: alert.trigger_actions

    case Enum.flat_map(actions, &action_phrase/1) do
      [] -> ""
      phrases -> " · Actions taken: " <> Enum.join(phrases, ", ")
    end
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

  defp action_phrase(%{"type" => "change_state", "state" => state}), do: ["state changed to #{state}"]
  defp action_phrase(%{"type" => "add_label", "label" => "flaky"}), do: ["marked as flaky"]
  defp action_phrase(%{"type" => "remove_label", "label" => "flaky"}), do: ["unmarked as flaky"]
  defp action_phrase(%{"type" => "add_label", "label" => label}), do: ["labeled #{escape(label)}"]
  defp action_phrase(%{"type" => "remove_label", "label" => label}), do: ["unlabeled #{escape(label)}"]
  defp action_phrase(_action), do: []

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

  defp tests_label(1), do: "1 test"
  defp tests_label(count), do: "#{count} tests"

  defp escape(value), do: SendSlackAction.escape_mrkdwn(value)
end
