defmodule Tuist.MCP.Components.Tools.AutomationAlertTools do
  @moduledoc false

  alias Tuist.Automations
  alias Tuist.MCP.Formatter

  def alert_schema do
    %{
      "type" => "object",
      "properties" => %{
        "id" => %{"type" => "string"},
        "name" => %{"type" => "string"},
        "enabled" => %{"type" => "boolean"},
        "monitor_type" => %{"type" => "string"},
        "trigger_config" => %{"type" => "object"},
        "cadence" => %{"type" => "string"},
        "trigger_actions" => %{"type" => "array", "items" => %{"type" => "object"}},
        "recovery_enabled" => %{"type" => "boolean"},
        "recovery_config" => %{"type" => "object"},
        "recovery_actions" => %{"type" => "array", "items" => %{"type" => "object"}}
      },
      "required" => [
        "id",
        "name",
        "enabled",
        "monitor_type",
        "trigger_config",
        "cadence",
        "trigger_actions",
        "recovery_enabled",
        "recovery_config",
        "recovery_actions"
      ],
      "additionalProperties" => false
    }
  end

  def serialize(alert) do
    %{
      id: alert.id,
      name: alert.name,
      enabled: alert.enabled,
      monitor_type: alert.monitor_type,
      trigger_config: alert.trigger_config,
      cadence: alert.cadence,
      trigger_actions: Enum.map(alert.trigger_actions, &Automations.redact_action/1),
      recovery_enabled: alert.recovery_enabled,
      recovery_config: alert.recovery_config,
      recovery_actions: Enum.map(alert.recovery_actions, &Automations.redact_action/1)
    }
  end

  def revision_schema do
    %{
      "type" => "object",
      "properties" => %{
        "id" => %{"type" => "string"},
        "event" => %{"type" => "string", "enum" => ["created", "updated"]},
        "source" => %{"type" => "string"},
        "actor" => %{
          "type" => ["object", "null"],
          "properties" => %{
            "id" => %{"type" => "integer"},
            "name" => %{"type" => "string"},
            "email" => %{"type" => "string"}
          },
          "required" => ["id", "name", "email"],
          "additionalProperties" => false
        },
        "changes" => %{"type" => "object"},
        "snapshot" => %{"type" => "object"},
        "inserted_at" => %{"type" => "string"}
      },
      "required" => ["id", "event", "source", "actor", "changes", "snapshot", "inserted_at"],
      "additionalProperties" => false
    }
  end

  def serialize_revision(revision) do
    revision
    |> Automations.redact_revision()
    |> Map.update!(:inserted_at, &Formatter.iso8601/1)
  end
end

defmodule Tuist.MCP.Components.Tools.ListAutomationAlerts do
  @moduledoc """
  List automation alerts for a project.
  """

  use Tuist.MCP.Tool,
    name: "list_automation_alerts",
    title: "List Automation Alerts",
    read_only_hint: true,
    authorize: [action: :read, category: :automation_alert],
    schema: %{
      "type" => "object",
      "properties" => %{
        "account_handle" => %{
          "type" => "string",
          "description" => "The account handle (organization or user)."
        },
        "project_handle" => %{
          "type" => "string",
          "description" => "Project segment of the dashboard path /{account_handle}/{project_handle}."
        }
      },
      "required" => ["account_handle", "project_handle"],
      "additionalProperties" => false
    },
    output_schema: %{
      "type" => "object",
      "properties" => %{
        "alerts" => %{
          "type" => "array",
          "items" => Tuist.MCP.Components.Tools.AutomationAlertTools.alert_schema()
        }
      },
      "required" => ["alerts"],
      "additionalProperties" => false
    }

  alias Tuist.Automations
  alias Tuist.MCP.Components.Tools.AutomationAlertTools

  @impl EMCP.Tool
  def description,
    do:
      "List project automation rules, including automatic quarantine for recurring flaky tests. Muted or skipped tests don't establish that a rule is enabled. An access error leaves configuration unknown."

  def execute(_conn, _args, project) do
    {:ok,
     %{
       alerts:
         project.id
         |> Automations.list_alerts()
         |> Enum.map(&AutomationAlertTools.serialize/1)
     }}
  end
end

defmodule Tuist.MCP.Components.Tools.GetAutomationAlert do
  @moduledoc """
  Get an automation alert.
  """

  use Tuist.MCP.Tool,
    name: "get_automation_alert",
    title: "Get Automation Alert",
    read_only_hint: true,
    schema: %{
      "type" => "object",
      "properties" => %{
        "alert_id" => %{
          "type" => "string",
          "description" => "The alert ID, or a Tuist dashboard URL."
        }
      },
      "required" => ["alert_id"],
      "additionalProperties" => false
    },
    output_schema: Tuist.MCP.Components.Tools.AutomationAlertTools.alert_schema()

  alias Tuist.Automations
  alias Tuist.MCP.Components.Tools.AutomationAlertTools
  alias Tuist.MCP.Tool, as: MCPTool

  @impl EMCP.Tool
  def description,
    do:
      "Get an automation alert. The alert_id can also be a Tuist dashboard URL, e.g. #{Tuist.Environment.app_url()}/{account}/automations/rules/{id}."

  @impl EMCP.Tool
  def call(conn, %{"alert_id" => alert_id}) do
    alert_id = MCPTool.resource_id(alert_id)

    case MCPTool.load_and_authorize(
           Automations.get_alert(alert_id),
           conn.assigns,
           :read,
           :automation_alert,
           "Automation alert not found: #{alert_id}"
         ) do
      {:ok, alert, _project} -> MCPTool.json_response(AutomationAlertTools.serialize(alert), __MODULE__)
      {:error, message} -> EMCP.Tool.error(message)
    end
  end
end

defmodule Tuist.MCP.Components.Tools.ListAutomationAlertRevisions do
  @moduledoc """
  List an automation alert's revision history.
  """

  use Tuist.MCP.Tool,
    name: "list_automation_alert_revisions",
    title: "List Automation Alert Revisions",
    read_only_hint: true,
    schema: %{
      "type" => "object",
      "properties" => %{
        "alert_id" => %{"type" => "string", "description" => "The alert ID, or a Tuist dashboard URL."},
        "before" => %{"type" => "string", "description" => "The revision ID to continue before."},
        "page_size" => %{"type" => "integer", "description" => "Results per page, up to 100."}
      },
      "required" => ["alert_id"],
      "additionalProperties" => false
    },
    output_schema: %{
      "type" => "object",
      "properties" => %{
        "revisions" => %{
          "type" => "array",
          "items" => Tuist.MCP.Components.Tools.AutomationAlertTools.revision_schema()
        },
        "next_before" => %{"type" => ["string", "null"]}
      },
      "required" => ["revisions", "next_before"],
      "additionalProperties" => false
    }

  alias Tuist.Automations
  alias Tuist.MCP.Components.Tools.AutomationAlertTools
  alias Tuist.MCP.Tool, as: MCPTool

  @impl EMCP.Tool
  def description, do: "List an automation alert's revision history."

  @impl EMCP.Tool
  def call(conn, %{"alert_id" => alert_id} = arguments) do
    alert_id = MCPTool.resource_id(alert_id)

    with {:ok, alert, _project} <-
           MCPTool.load_and_authorize(
             Automations.get_alert(alert_id),
             conn.assigns,
             :read,
             :automation_alert,
             "Automation alert not found: #{alert_id}"
           ),
         {:ok, before} <- revision_cursor(alert.id, Map.get(arguments, "before")) do
      page_size = arguments |> Map.get("page_size", 20) |> max(1) |> min(100)
      revisions = Automations.list_alert_revisions(alert.id, before: before, limit: page_size + 1)
      {page, remaining} = Enum.split(revisions, page_size)

      MCPTool.json_response(
        %{
          revisions: Enum.map(page, &AutomationAlertTools.serialize_revision/1),
          next_before: if(remaining == [], do: nil, else: List.last(page).id)
        },
        __MODULE__
      )
    else
      {:error, :not_found} -> EMCP.Tool.error("Automation alert revision not found.")
      {:error, message} -> EMCP.Tool.error(message)
    end
  end

  def call(_conn, _arguments), do: EMCP.Tool.error("Provide alert_id.")

  defp revision_cursor(_alert_id, nil), do: {:ok, nil}
  defp revision_cursor(alert_id, revision_id), do: Automations.get_alert_revision(alert_id, revision_id)
end

defmodule Tuist.MCP.Components.Tools.AutomationAlertWriteTools do
  @moduledoc false

  alias Tuist.Automations.Alerts.Alert
  alias Tuist.MCP.Components.Tools.AutomationAlertTools
  alias Tuist.MCP.Tool, as: MCPTool

  @fields ~w(name enabled monitor_type trigger_config cadence trigger_actions recovery_enabled recovery_config recovery_actions)

  def properties do
    action = %{
      "type" => "object",
      "properties" => %{
        "type" => %{
          "type" => "string",
          "enum" => ["change_state", "add_label", "remove_label", "send_slack", "send_email", "send_webhook"]
        },
        "recipient" => %{
          "type" => "string",
          "description" => "For send_email: a member's @handle. Sends one email per match."
        },
        "state" => %{"type" => "string", "enum" => ["enabled", "muted", "skipped"], "description" => "For change_state."},
        "label" => %{"type" => "string", "description" => "For add_label and remove_label."},
        "channel" => %{"type" => "string", "description" => "Slack channel ID, for send_slack."},
        "channel_name" => %{"type" => "string"},
        "message" => %{
          "type" => "string",
          "description" => "Message template with {{variable}} interpolation, for send_slack."
        },
        "webhook_endpoint_id" => %{
          "type" => "string",
          "description" =>
            "For send_webhook: an endpoint of the project's account (create_webhook_endpoint, list_webhook_endpoints). Trigger actions send automation.triggered and recovery actions automation.recovered, so the endpoint must subscribe to that event."
        },
        "webhook_endpoint_name" => %{"type" => "string"}
      },
      "required" => ["type"]
    }

    %{
      "account_handle" => %{"type" => "string", "description" => "The account handle."},
      "project_handle" => %{
        "type" => "string",
        "description" => "Project segment of the dashboard path /{account_handle}/{project_handle}."
      },
      "name" => %{"type" => "string"},
      "enabled" => %{"type" => "boolean"},
      "monitor_type" => %{
        "type" => "string",
        "enum" => Alert.monitor_types(),
        "description" =>
          "What the automation watches. Use an empty trigger_config for build_failed, test_run_failed and preview_published. For regressions set metric, deviation_percentage and rolling_window_size (except bundles). These project signals support immediate send_slack, send_email and send_webhook only."
      },
      "trigger_config" => %{
        "type" => "object",
        "description" =>
          ~s(Monitor parameters, e.g. {"threshold": 3, "window": "30d", "window_type": "last_days"} for flaky_run_count. Set apply_actions_to_existing_matches: true to also run the actions once for tests that already match.)
      },
      "cadence" => %{"type" => "string", "description" => "Evaluation cadence, e.g. \"5m\"."},
      "trigger_actions" => %{"type" => "array", "items" => action},
      "recovery_enabled" => %{"type" => "boolean"},
      "recovery_config" => %{
        "type" => "object",
        "description" => ~s(Recovery parameters, e.g. {"window": "14d", "window_type": "last_days"}.)
      },
      "recovery_actions" => %{"type" => "array", "items" => action}
    }
  end

  def attrs(arguments), do: Map.take(arguments, @fields)

  def options(conn), do: [actor: conn.assigns[:current_user], source: "integration"]

  def respond({:ok, alert}, module), do: MCPTool.json_response(AutomationAlertTools.serialize(alert), module)
  def respond({:error, :not_found}, _module), do: EMCP.Tool.error("Automation alert not found.")
  def respond({:error, :revision}, _module), do: EMCP.Tool.error("Could not record automation history.")
  def respond({:error, :account_managed}, _module), do: EMCP.Tool.error("Manage this automation at the account level.")

  def respond({:error, %Ecto.Changeset{} = changeset}, _module) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {message, opts} ->
      Regex.replace(~r"%{(\w+)}", message, fn _, key ->
        opts |> Keyword.get(String.to_existing_atom(key), key) |> to_string()
      end)
    end)
    |> Enum.map_join(", ", fn {field, errors} -> "#{field}: #{inspect(errors)}" end)
    |> EMCP.Tool.error()
  end

  def respond({:error, message}, _module) when is_binary(message), do: EMCP.Tool.error(message)
end

defmodule Tuist.MCP.Components.Tools.CreateAutomationAlert do
  @moduledoc """
  Create an automation alert for a project.
  """

  use Tuist.MCP.Tool,
    name: "create_automation_alert",
    title: "Create Automation Alert",
    read_only_hint: false,
    open_world_hint: true,
    schema: %{
      "type" => "object",
      "properties" => Tuist.MCP.Components.Tools.AutomationAlertWriteTools.properties(),
      "required" => ["account_handle", "project_handle", "name", "monitor_type", "trigger_config", "trigger_actions"],
      "additionalProperties" => false
    },
    output_schema: Tuist.MCP.Components.Tools.AutomationAlertTools.alert_schema()

  alias Tuist.Automations
  alias Tuist.MCP.Components.Tools.AutomationAlertWriteTools
  alias Tuist.MCP.Tool, as: MCPTool

  @impl EMCP.Tool
  def description,
    do:
      "Create an automation for a project's tests, such as marking flaky tests, muting them, or sending a webhook or Slack message when they match. " <>
        "Actions such as change_state mute or skip real tests, so confirm them with the user. Requires project administrator permission."

  @impl EMCP.Tool
  def call(conn, arguments) do
    with :ok <- MCPTool.validate_input(__MODULE__, arguments),
         {:ok, project} <- MCPTool.resolve_and_authorize_project(arguments, conn.assigns, :create, :automation_alert) do
      arguments
      |> AutomationAlertWriteTools.attrs()
      |> Map.put("project_id", project.id)
      |> Automations.create_alert(AutomationAlertWriteTools.options(conn))
      |> AutomationAlertWriteTools.respond(__MODULE__)
    else
      {:error, message} -> EMCP.Tool.error(message)
    end
  end
end

defmodule Tuist.MCP.Components.Tools.UpdateAutomationAlert do
  @moduledoc """
  Update an automation alert.
  """

  use Tuist.MCP.Tool,
    name: "update_automation_alert",
    title: "Update Automation Alert",
    read_only_hint: false,
    open_world_hint: true,
    schema: %{
      "type" => "object",
      "properties" =>
        Tuist.MCP.Components.Tools.AutomationAlertWriteTools.properties()
        |> Map.drop(["account_handle", "project_handle"])
        |> Map.put("alert_id", %{"type" => "string", "description" => "The alert ID, or a Tuist dashboard URL."}),
      "required" => ["alert_id"],
      "additionalProperties" => false
    },
    output_schema: Tuist.MCP.Components.Tools.AutomationAlertTools.alert_schema()

  alias Tuist.Automations
  alias Tuist.MCP.Components.Tools.AutomationAlertWriteTools
  alias Tuist.MCP.Tool, as: MCPTool

  @impl EMCP.Tool
  def description,
    do:
      "Update an automation. Omitted fields keep their values; trigger_actions and recovery_actions replace the whole list, so read the automation first with get_automation_alert. Requires project administrator permission."

  @impl EMCP.Tool
  def call(conn, %{"alert_id" => alert_id} = arguments) do
    alert_id = MCPTool.resource_id(alert_id)

    with :ok <- MCPTool.validate_input(__MODULE__, arguments),
         {:ok, alert, _project} <-
           MCPTool.load_and_authorize(
             Automations.get_alert(alert_id),
             conn.assigns,
             :update,
             :automation_alert,
             "Automation alert not found: #{alert_id}"
           ) do
      alert
      |> Automations.update_alert(AutomationAlertWriteTools.attrs(arguments), AutomationAlertWriteTools.options(conn))
      |> AutomationAlertWriteTools.respond(__MODULE__)
    else
      {:error, message} -> EMCP.Tool.error(message)
    end
  end
end
