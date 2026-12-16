defmodule Tuist.MCP.Components.Tools.GetGeneration do
  @moduledoc """
  Get detailed information about a specific generation run. The generation_id can also be a Tuist dashboard URL, e.g. https://tuist.dev/{account}/{project}/runs/{id}.
  """

  use Tuist.MCP.Tool,
    name: "get_generation",
    title: "Get Project Generation",
    read_only_hint: true,
    schema: %{
      "type" => "object",
      "properties" => %{
        "generation_id" => %{
          "type" => "string",
          "description" => "The ID of the generation, or a Tuist dashboard URL."
        }
      },
      "required" => ["generation_id"]
    },
    output_schema: %{
      "type" => "object",
      "properties" => %{
        "id" => %{"type" => "string"},
        "duration" => %{"type" => "integer"},
        "status" => %{"type" => "string"},
        "tuist_version" => %{"type" => "string"},
        "swift_version" => %{"type" => "string"},
        "macos_version" => %{"type" => "string"},
        "is_ci" => %{"type" => "boolean"},
        "git_branch" => %{"type" => ["string", "null"]},
        "git_commit_sha" => %{"type" => ["string", "null"]},
        "git_ref" => %{"type" => ["string", "null"]},
        "command_arguments" => %{"type" => ["string", "null"]},
        "cacheable_targets" => %{"type" => "array", "items" => %{"type" => "string"}},
        "local_cache_target_hits" => %{"type" => "array", "items" => %{"type" => "string"}},
        "remote_cache_target_hits" => %{"type" => "array", "items" => %{"type" => "string"}},
        "ran_at" => %{"type" => "string"},
        "session_url" => %{"type" => ["string", "null"]}
      },
      "required" => [
        "id",
        "duration",
        "status",
        "tuist_version",
        "swift_version",
        "macos_version",
        "is_ci",
        "git_branch",
        "git_commit_sha",
        "git_ref",
        "command_arguments",
        "cacheable_targets",
        "local_cache_target_hits",
        "remote_cache_target_hits",
        "ran_at",
        "session_url"
      ],
      "additionalProperties" => false
    }

  alias Tuist.CommandEvents
  alias Tuist.MCP.Authorization
  alias Tuist.MCP.Formatter
  alias Tuist.MCP.Tool, as: MCPTool
  alias Tuist.Storage

  # As in `get_cache_run`: the URL rides along with metadata, so it expires soon.
  @session_url_expires_in 900

  @impl EMCP.Tool
  def description,
    do:
      "Get detailed information about a specific generation run, including a temporary download URL (valid for 15 minutes) " <>
        "for its session archive, the CLI's logs of the run. The URL is presigned and not checked for existence: a " <>
        "run whose session was never uploaded, or has since been pruned, answers 404 on download. The generation_id " <>
        "can also be a Tuist dashboard URL, e.g. #{Tuist.Environment.app_url()}/{account}/{project}/runs/{id}. " <>
        "It is null for callers who are not members of the project, such as visitors of a public project."

  def execute(conn, %{"generation_id" => generation_id}) do
    generation_id = MCPTool.resource_id(generation_id)

    with {:ok, event, project} <-
           MCPTool.load_and_authorize(
             get_generation(generation_id),
             conn.assigns,
             :read,
             :run,
             "Generation not found: #{generation_id}"
           ) do
      {:ok,
       %{
         id: event.id,
         duration: event.duration,
         status: status_to_string(event.status),
         tuist_version: event.tuist_version,
         swift_version: event.swift_version,
         macos_version: event.macos_version,
         is_ci: event.is_ci,
         git_branch: event.git_branch,
         git_commit_sha: event.git_commit_sha,
         git_ref: event.git_ref,
         command_arguments: event.command_arguments,
         cacheable_targets: event.cacheable_targets,
         local_cache_target_hits: event.local_cache_target_hits,
         remote_cache_target_hits: event.remote_cache_target_hits,
         ran_at: Formatter.iso8601(event.created_at, naive: :utc),
         session_url: session_url(conn.assigns, event, project)
       }}
    end
  end

  defp session_url(assigns, event, project) do
    if Authorization.authorize_request(assigns, :read_session, project, :run) do
      object_key = CommandEvents.get_session_key(event.id, project)

      Storage.generate_download_url(object_key, project.account,
        expires_in: @session_url_expires_in,
        content_disposition: ~s(attachment; filename="session.zip")
      )
    end
  end

  defp get_generation(id) do
    case CommandEvents.get_command_event_by_id(id) do
      {:ok, event} when event.name == "generate" -> {:ok, event}
      {:ok, _event} -> {:error, :not_found}
      error -> error
    end
  end

  defp status_to_string(0), do: "success"
  defp status_to_string(1), do: "failure"
  defp status_to_string(nil), do: "success"
  defp status_to_string(status) when is_atom(status), do: Atom.to_string(status)
  defp status_to_string(status), do: to_string(status)
end
