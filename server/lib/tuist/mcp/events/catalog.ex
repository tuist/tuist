defmodule Tuist.MCP.Events.Catalog do
  @moduledoc false

  alias Tuist.Signals

  @project_events [
    Signals.test_mcp_event(:marked_flaky),
    "build.failed",
    "test_run.failed",
    "dependency.vulnerability_reported"
  ]
  @account_events ["ci_job.failed", "pulse_symptom.opened"]

  def automation_resource_ids, do: ~w(test_case_id test_run_id build_id preview_id)

  def supported?(name), do: not is_nil(target(name))

  def target("build.failed"), do: {:project, :build}
  def target("dependency.vulnerability_reported"), do: {:project, :build}
  def target(name) when name in @project_events, do: {:project, :test}
  def target("ci_job.failed"), do: {:account, :runners}
  def target("pulse_symptom.opened"), do: {:account, :pulse}

  def target(name) do
    if name in Signals.automation_events(), do: {:project, :automation_alert}
  end

  def list do
    %{
      "events" => [
        automation_descriptor(Signals.automation_event(:triggered), "The selected automation triggered."),
        automation_descriptor(Signals.automation_event(:recovered), "The selected automation recovered."),
        descriptor(
          Signals.test_mcp_event(:marked_flaky),
          "A test case in the selected project was marked flaky.",
          project_schema(),
          [
            "test_case_id"
          ]
        ),
        descriptor("build.failed", "A build in the selected project failed.", project_schema(), [
          "build_id",
          "build_system",
          "is_ci",
          "git_branch"
        ]),
        descriptor("test_run.failed", "A test run in the selected project failed.", project_schema(), [
          "test_run_id",
          "is_ci",
          "git_branch"
        ]),
        descriptor(
          "dependency.vulnerability_reported",
          "A Struo run recorded a new dependency advisory in the selected project.",
          project_schema(),
          ["build_id", "build_system", "finding_id"]
        ),
        descriptor(
          "ci_job.failed",
          "A continuous integration runner job in the selected account failed.",
          account_schema(),
          ["workflow_job_id", "workflow_run_id"]
        ),
        descriptor(
          "pulse_symptom.opened",
          "Pulse opened or reopened a symptom at board or page tier in the selected account.",
          account_schema(),
          ["symptom_id", "tier", "service", "kind", "key"]
        )
      ]
    }
  end

  defp project_schema do
    %{
      "type" => "object",
      "properties" => %{
        "account_handle" => %{"type" => "string"},
        "project_handle" => %{"type" => "string"}
      },
      "required" => ["account_handle", "project_handle"],
      "additionalProperties" => false
    }
  end

  defp automation_descriptor(name, description) do
    input =
      project_schema()
      |> put_in(["properties", "automation_id"], %{"type" => "string", "format" => "uuid"})
      |> Map.put("required", ~w(account_handle project_handle automation_id))

    optional = Map.new(automation_resource_ids(), &{&1, %{"type" => "string"}})

    name
    |> descriptor(description, input, ["automation_id"])
    |> update_in(["payloadSchema"], fn schema ->
      schema
      |> Map.put("maxProperties", length(schema["required"]) + 1)
      |> Map.update!("properties", &Map.merge(&1, optional))
    end)
  end

  defp account_schema do
    %{
      "type" => "object",
      "properties" => %{"account_handle" => %{"type" => "string"}},
      "required" => ["account_handle"],
      "additionalProperties" => false
    }
  end

  defp descriptor(name, description, input_schema, fields) do
    properties =
      fields
      |> Enum.reduce(%{"account_handle" => %{"type" => "string"}, "url" => %{"type" => "string"}}, fn
        field, acc ->
          Map.put(acc, field, %{
            "type" =>
              cond do
                field in ["workflow_job_id", "workflow_run_id"] -> "integer"
                field == "is_ci" -> "boolean"
                true -> "string"
              end
          })
      end)
      |> then(fn props ->
        if name in @account_events, do: props, else: Map.put(props, "project_handle", %{"type" => "string"})
      end)
      |> then(fn props ->
        if name == "pulse_symptom.opened" do
          props
          |> Map.drop(~w(service kind key))
          |> Map.put("untrusted", %{
            "type" => "object",
            "properties" => %{
              "type" => %{"const" => "untrusted_json"},
              "value" => %{
                "type" => "object",
                "properties" => Map.new(~w(service kind key), &{&1, %{"type" => "string", "maxLength" => 200}}),
                "required" => ~w(service kind key),
                "additionalProperties" => false
              }
            },
            "required" => ["type", "value"],
            "additionalProperties" => false
          })
        else
          props
        end
      end)

    %{
      "name" => name,
      "description" => description,
      "delivery" => ["webhook"],
      "inputSchema" => input_schema,
      "payloadSchema" => %{
        "type" => "object",
        "properties" => properties,
        "required" => Map.keys(properties),
        "additionalProperties" => false
      }
    }
  end
end
