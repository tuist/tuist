defmodule Tuist.MCP.Components.Tools.GetProject do
  @moduledoc """
  Get a project's dashboard configuration.
  """

  use Tuist.MCP.Tool,
    name: "get_project",
    title: "Get Project",
    read_only_hint: true,
    authorize: [action: :read, category: :project],
    schema: %{
      "type" => "object",
      "properties" => %{
        "account_handle" => %{
          "type" => "string",
          "description" => "The account handle (organization or user)."
        },
        "project_handle" => %{
          "type" => "string",
          "description" => "The project handle."
        }
      },
      "required" => ["account_handle", "project_handle"],
      "additionalProperties" => false
    },
    output_schema: %{
      "type" => "object",
      "properties" => %{
        "id" => %{"type" => "integer"},
        "full_handle" => %{"type" => "string"},
        "default_branch" => %{"type" => "string"},
        "sandbox_prebuild_interval_hours" => %{"type" => ["integer", "null"]},
        "visibility" => %{"type" => "string", "enum" => ["private", "public"]},
        "build_system" => %{"type" => "string"},
        "repository_url" => %{"type" => ["string", "null"]},
        "side_quests" => Tuist.MCP.SideQuests.schema()
      },
      "required" => ["id", "full_handle", "default_branch", "visibility", "build_system", "repository_url"],
      "additionalProperties" => false
    }

  alias Tuist.MCP.SideQuests
  alias Tuist.Projects

  @impl EMCP.Tool
  def description,
    do:
      "Get a project's dashboard configuration. The account_handle and project_handle can be extracted from a Tuist dashboard URL: #{Tuist.Environment.app_url()}/{account_handle}/{project_handle}."

  def execute(conn, _args, project) do
    {:ok,
     SideQuests.put_for_project(
       %{
         id: project.id,
         full_handle: "#{project.account.name}/#{project.name}",
         default_branch: project.default_branch,
         sandbox_prebuild_interval_hours: project.sandbox_prebuild_interval_hours,
         visibility: to_string(project.visibility),
         build_system: to_string(project.build_system),
         repository_url: Projects.get_repository_url(project)
       },
       conn.assigns,
       project
     )}
  end
end
