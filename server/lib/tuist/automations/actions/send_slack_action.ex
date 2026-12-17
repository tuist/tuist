defmodule Tuist.Automations.Actions.SendSlackAction do
  @moduledoc false
  alias Tuist.Automations.AccountRules
  alias Tuist.Automations.SlackDigestEntry
  alias Tuist.Automations.Workers.SlackDigestWorker
  alias Tuist.Automations.Workers.SlackNotificationWorker
  alias Tuist.Environment
  alias Tuist.Projects
  alias Tuist.Repo
  alias Tuist.Tests

  require Logger

  @default_digest_message "*<{{test_case.url}}|{{test_case.name}}>*  has been {{event}}"

  @doc """
  The template a grouped message uses for each test's line when the action has
  no `digest_message`.
  """
  def default_digest_message, do: @default_digest_message

  @doc """
  Sends the Slack message for `test_case`, or, for an action whose `delivery`
  is `"grouped"`, records the test case and schedules `SlackDigestWorker`,
  which sends the automation's matches for the channel in one message.
  `phase` is `:triggered` or `:recovered`.
  """
  def execute(automation, entity, action, phase \\ :triggered)

  def execute(%AccountRules{monitor_type: "spend"} = rule, %{type: :spend, data: data}, action, :triggered) do
    message =
      (action["message"] || "")
      |> String.replace("{{event}}", "triggered")
      |> String.replace("{{automation.name}}", escape_mrkdwn(rule.name))

    product =
      case data["product"] do
        "all" -> "All products"
        product -> product |> String.replace("_", " ") |> String.capitalize()
      end

    usage = "#{Environment.app_url()}/#{URI.encode_www_form(data["account_name"])}/usage"

    details = """
    #{message}
    *#{String.capitalize(data["measure"])} spend* for #{escape_mrkdwn(data["account_name"])} · #{product}
    #{usd(data["amount_cents"])} (threshold: #{usd(data["threshold_cents"])})
    #{data["period_start"]} – #{data["period_end"]} · <#{usage}|View Usage>
    """

    enqueue(rule, action, String.trim(details))
  end

  def execute(automation, %{type: :project, data: data}, action, phase) do
    project = automation.project_id |> Projects.get_project_by_id() |> Repo.preload(:account)
    base = "#{Environment.app_url()}/#{project.account.name}"

    message =
      action["message"]
      |> String.replace("{{event}}", Atom.to_string(phase))
      |> String.replace("{{automation.name}}", escape_mrkdwn(automation.name))

    {path, label} =
      case data do
        %{"build_system" => "bazel", "build_id" => id} ->
          {"#{project.name}/builds/invocations/#{URI.encode_www_form(id)}", "View invocation"}

        %{"build_id" => id} ->
          {"#{project.name}/builds/build-runs/#{URI.encode_www_form(id)}", "View build"}

        %{"test_run_id" => id} ->
          {"#{project.name}/tests/test-runs/#{URI.encode_www_form(id)}", "View test run"}

        %{"preview_id" => id} ->
          {"#{project.name}/previews/#{id}", "View preview"}

        %{"metric" => metric, "previous" => previous, "current" => current, "deviation" => deviation} ->
          {"automations/rules/#{automation.id}", "#{metric}: #{previous} → #{current} (#{deviation}%)"}
      end

    enqueue(automation, action, "#{message}\n<#{base}/#{path}|#{label}>")
  end

  def execute(automation, %{type: :test_case, id: test_case_id} = entity, %{"delivery" => "grouped"} = action, phase) do
    case Tests.get_test_case_by_id(test_case_id) do
      {:ok, test_case} ->
        %SlackDigestEntry{
          alert_id: automation.id,
          channel: action["channel"],
          phase: Atom.to_string(phase),
          event: Map.get(entity, :event, Atom.to_string(phase)),
          test_case_id: test_case.id,
          test_case_name: test_case.name,
          module_name: test_case.module_name,
          suite_name: test_case.suite_name
        }
        |> Repo.insert()
        |> case do
          {:ok, _entry} ->
            case SlackDigestWorker.schedule(automation.id, action["channel"]) do
              {:ok, _job} -> :ok
              {:error, reason} -> {:error, reason}
            end

          {:error, reason} ->
            {:error, reason}
        end

      {:error, :not_found} ->
        Logger.warning("Automation #{automation.id} send_slack skipped: test case #{test_case_id} not found")
        :ok
    end
  end

  def execute(automation, %{type: :test_case, id: test_case_id}, action, _phase) do
    with {:ok, test_case} <- Tests.get_test_case_by_id(test_case_id),
         project = Projects.get_project_by_id(automation.project_id),
         false <- is_nil(project) do
      project = Repo.preload(project, :account)
      message = interpolate(action["message"], automation, project, test_case)
      enqueue(automation, action, message)
    else
      {:error, :not_found} ->
        Logger.warning("Automation #{automation.id} send_slack skipped: test case #{test_case_id} not found")
        :ok

      true ->
        Logger.warning("Automation #{automation.id} send_slack skipped: project #{automation.project_id} not found")

        :ok
    end
  end

  @doc """
  Fills a message template's `{{test_case.*}}` and `{{automation.name}}`
  variables, escaping their values for Slack mrkdwn. `test_case` needs `id`,
  `name`, `module_name` and `suite_name`; `project` needs its account loaded.
  """
  def interpolate(template, automation, project, test_case) do
    base_url = Environment.app_url()
    account_name = project.account.name
    project_name = project.name
    test_case_url = "#{base_url}/#{account_name}/#{project_name}/tests/test-cases/#{test_case.id}"

    template
    |> String.replace("{{test_case.name}}", escape_mrkdwn(test_case.name))
    |> String.replace("{{test_case.module_name}}", escape_mrkdwn(test_case.module_name))
    |> String.replace("{{test_case.suite_name}}", escape_mrkdwn(test_case.suite_name))
    |> String.replace("{{test_case.url}}", test_case_url)
    |> String.replace("{{automation.name}}", escape_mrkdwn(automation.name))
  end

  # Escape `&`, `<`, `>` per Slack mrkdwn rules so user-controlled test-case
  # names, module names, and automation names can't break out of the message
  # envelope or inject <@channel>-style mentions.
  # https://api.slack.com/reference/surfaces/formatting#escaping
  @doc false
  def escape_mrkdwn(nil), do: ""

  def escape_mrkdwn(value) when is_binary(value) do
    value
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
  end

  defp usd(cents), do: Money.to_string(Money.new(cents, :USD))

  defp enqueue(automation, action, message) do
    owner =
      case automation do
        %AccountRules{} -> %{account_rule_id: automation.id, account_id: automation.account_id}
        _ -> %{alert_id: automation.id}
      end

    args = Map.merge(owner, %{action: action, blocks: build_blocks(automation, message)})

    case Oban.insert(SlackNotificationWorker.new(args)) do
      {:ok, _job} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  defp build_blocks(automation, message) do
    [
      %{
        type: "header",
        # Header uses plain_text (Slack renders it literally), so only the
        # emoji prefix needs to be preserved; automation.name cannot leak
        # mrkdwn from this block.
        text: %{type: "plain_text", text: ":robot_face: #{automation.name || ""}"}
      },
      %{
        type: "section",
        text: %{type: "mrkdwn", text: message}
      }
    ]
  end
end
