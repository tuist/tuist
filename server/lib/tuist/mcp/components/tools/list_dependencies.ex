defmodule Tuist.MCP.Components.Tools.ListDependencies do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "list_dependencies",
    title: "List Build Dependencies",
    read_only_hint: true,
    authorize: [action: :read, category: :build],
    schema: %{
      "type" => "object",
      "properties" => %{
        "account_handle" => %{"type" => "string", "description" => "The account handle (organization or user)."},
        "project_handle" => %{"type" => "string", "description" => "The project handle."},
        "build_system" => %{
          "type" => "string",
          "enum" => ~w(xcode cargo mix gradle bazel once),
          "description" => "Defaults to the project's build system. Use once for Struo."
        },
        "build_id" => %{"type" => "string", "minLength" => 1, "description" => "The native build, invocation or run ID."},
        "page" => %{"type" => "integer", "minimum" => 1, "maximum" => 100_000, "default" => 1}
      },
      "required" => ~w(account_handle project_handle build_id),
      "additionalProperties" => false
    },
    output_schema: %{
      "type" => "object",
      "properties" => %{
        "build_system" => %{"type" => "string"},
        "build_id" => %{"type" => "string"},
        "status" => %{"type" => "string", "enum" => ~w(not_reported partial complete)},
        "has_more" => %{"type" => "boolean"},
        "dependencies" => %{
          "type" => "array",
          "maxItems" => 50,
          "items" => %{
            "type" => "object",
            "properties" => Map.new(~w(scope namespace name version revision), &{&1, %{"type" => "string"}}),
            "required" => ~w(scope namespace name version revision),
            "additionalProperties" => false
          }
        }
      },
      "required" => ~w(build_system build_id status has_more dependencies),
      "additionalProperties" => false
    }

  alias Tuist.Dependencies
  alias Tuist.MCP.Tool

  @impl EMCP.Tool
  def description do
    "List dependencies reported for one build, 50 per page. Status indicates whether the inventory is complete, partial or not_reported. Use has_more to check for another page."
  end

  def execute(_conn, %{"build_id" => build_id} = args, project) do
    build_system = Map.get(args, "build_system", to_string(project.build_system))
    {:ok, Dependencies.list(project.id, build_system, build_id, Tool.page(args))}
  end
end
