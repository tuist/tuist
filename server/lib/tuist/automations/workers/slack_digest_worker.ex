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
        blocks = build_blocks(project, Enum.map(deliverable, &elem(&1, 0)))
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

  defp build_blocks(project, entries) do
    project_url = "#{Environment.app_url()}/#{project.account.name}/#{project.name}"

    sections =
      entries
      # Sorted by automation, with its triggered tests before its recovered ones.
      |> Enum.group_by(&{&1.alert.name, &1.alert.id, &1.phase == "recovered"})
      |> Enum.sort_by(fn {key, _entries} -> key end)
      |> Enum.flat_map(fn {{name, _id, recovered?}, section_entries} ->
        section_blocks(name, recovered?, section_entries, project_url)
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

  defp section_blocks(name, recovered?, entries, project_url) do
    tests = Enum.uniq_by(entries, & &1.test_case_id)
    recovered = if recovered?, do: " · recovered", else: ""

    modules =
      tests
      |> Enum.group_by(& &1.module_name)
      |> Enum.sort_by(fn {module_name, module_tests} -> {-length(module_tests), module_name} end)
      |> Enum.map(fn {module_name, module_tests} -> {:module, module_block(module_name, module_tests, project_url)} end)

    [
      {:title, %{type: "divider"}},
      {:title, mrkdwn_section("*#{escape(name)}*#{recovered} · #{tests_label(length(tests))}")}
      | modules
    ]
  end

  defp module_block(module_name, tests, project_url) do
    heading = "*#{escape(module_name)}* · #{tests_label(length(tests))}"

    lines =
      tests
      |> Enum.sort_by(& &1.test_case_name)
      |> Enum.map(&"• <#{project_url}/tests/test-cases/#{&1.test_case_id}|#{escape(&1.test_case_name)}>")

    mrkdwn_section(fit_lines(heading, lines))
  end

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
