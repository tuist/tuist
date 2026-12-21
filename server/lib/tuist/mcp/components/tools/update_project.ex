defmodule Tuist.MCP.Components.Tools.UpdateProject do
  @moduledoc "Updates a project's settings."

  use Tuist.MCP.Tool,
    name: "update_project",
    title: "Update Project",
    read_only_hint: false,
    destructive_hint: false,
    authorize: [action: :update, category: :project],
    schema: %{
      "type" => "object",
      "properties" => %{
        "account_handle" => %{"type" => "string", "description" => "The account that owns the project."},
        "project_handle" => %{"type" => "string", "description" => "The project handle."},
        "default_branch" => %{"type" => "string", "description" => "The default branch. Omit to leave unchanged."},
        "visibility" => %{"type" => "string", "enum" => ["private", "public"]},
        "sandbox_prebuild_interval_hours" => %{
          "type" => "integer",
          "enum" => [0 | Tuist.Projects.Project.sandbox_prebuild_intervals()],
          "description" =>
            "Prebuild schedule: 6 hours, 24 (daily), 168 (weekly), or 0 to disable. Omit to leave unchanged."
        }
      },
      "required" => ["account_handle", "project_handle"],
      "additionalProperties" => false
    },
    output_schema: %{
      "type" => "object",
      "properties" => %{
        "full_handle" => %{"type" => "string"},
        "default_branch" => %{"type" => "string"},
        "visibility" => %{"type" => "string"},
        "sandbox_prebuild_interval_hours" => %{"type" => ["integer", "null"]}
      },
      "required" => ["full_handle", "default_branch", "visibility", "sandbox_prebuild_interval_hours"],
      "additionalProperties" => false
    }

  alias Tuist.MCP.Formatter
  alias Tuist.Projects

  @impl EMCP.Tool
  def description,
    do:
      "Update a project's default branch, visibility, or sandbox prebuild schedule. Omitted settings stay unchanged. " <>
        "Scheduled prebuilds incur sandbox usage charges and apply to the connected repository's Linux and macOS prebuilds. " <>
        "Requires project update permission. Use get_project to read the current settings."

  def execute(_conn, args, project) do
    attrs = Map.take(args, ["default_branch", "visibility", "sandbox_prebuild_interval_hours"])

    attrs =
      if attrs["sandbox_prebuild_interval_hours"] == 0,
        do: Map.put(attrs, "sandbox_prebuild_interval_hours", nil),
        else: attrs

    case Projects.update_project(project, attrs) do
      {:ok, updated} ->
        {:ok,
         %{
           full_handle: "#{project.account.name}/#{updated.name}",
           default_branch: updated.default_branch,
           visibility: to_string(updated.visibility),
           sandbox_prebuild_interval_hours: updated.sandbox_prebuild_interval_hours
         }}

      {:error, changeset} ->
        {:error, Formatter.changeset_errors(changeset)}
    end
  end
end
