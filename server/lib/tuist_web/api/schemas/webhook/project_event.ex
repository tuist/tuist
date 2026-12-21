defmodule TuistWeb.API.Schemas.Webhook.ProjectEvent do
  @moduledoc false
  alias OpenApiSpex.Schema
  alias TuistWeb.API.Schemas.Webhook.TestCase

  @project %{project_id: %Schema{type: :integer}}
  @failure Map.merge(@project, %{
             is_ci: %Schema{type: :boolean},
             git_branch: %Schema{type: :string, description: "Empty when the branch is unknown."}
           })
  @objects %{
    "build.failed" =>
      Map.merge(@failure, %{
        build_id: %Schema{type: :string, description: "Build ID or Bazel invocation ID."},
        build_system: %Schema{type: :string, description: "Currently xcode, gradle or bazel."}
      }),
    "test_run.failed" => Map.put(@failure, :test_run_id, %Schema{type: :string}),
    "preview.published" => Map.put(@project, :preview_id, %Schema{type: :string, format: :uuid})
  }

  def envelope(title, event) do
    %{
      title: title,
      type: :object,
      required: [:id, :type, :created, :object],
      properties: %{
        id: %Schema{type: :string, format: :uuid, description: "Delivery ID, unchanged across retries."},
        type: %Schema{type: :string, enum: [event]},
        created: %Schema{type: :integer, format: :int64, description: "Unix timestamp in seconds."},
        object: snapshot(event)
      }
    }
  end

  def automation_object(extra \\ []) do
    regression = %Schema{
      type: :object,
      required: [:project_id, :category, :current, :previous, :deviation],
      properties:
        Map.merge(@project, %{
          category: %Schema{type: :string},
          current: %Schema{type: :number},
          previous: %Schema{type: :number},
          deviation: %Schema{type: :number}
        }),
      additionalProperties: true
    }

    %Schema{oneOf: [TestCase, regression | Enum.map(Tuist.Signals.project_events(), &snapshot/1)] ++ extra}
  end

  defp snapshot(event) do
    fields = Map.fetch!(@objects, event)
    %Schema{type: :object, properties: fields, required: Map.keys(fields)}
  end
end
