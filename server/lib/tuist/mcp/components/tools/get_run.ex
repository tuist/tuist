defmodule Tuist.MCP.Components.Tools.GetRun do
  @moduledoc """
  Get a CLI run (command event) of any command, with a download URL for its session archive. The run_id can also be a Tuist dashboard URL, e.g. https://tuist.dev/{account}/{project}/runs/{id}.
  """

  use Tuist.MCP.Tool,
    name: "get_run",
    title: "Get Run",
    read_only_hint: true,
    schema: %{
      "type" => "object",
      "properties" => %{
        "run_id" => %{
          "type" => "string",
          "description" => "The ID of the run, or a Tuist dashboard URL."
        }
      },
      "required" => ["run_id"]
    },
    output_schema: %{
      "type" => "object",
      "properties" => %{
        "id" => %{"type" => "string"},
        "name" => %{"type" => "string"},
        "subcommand" => %{"type" => ["string", "null"]},
        "command_arguments" => %{"type" => ["string", "null"]},
        "duration" => %{"type" => "integer"},
        "status" => %{"type" => "string"},
        "tuist_version" => %{"type" => "string"},
        "is_ci" => %{"type" => "boolean"},
        "git_branch" => %{"type" => ["string", "null"]},
        "git_commit_sha" => %{"type" => ["string", "null"]},
        "git_ref" => %{"type" => ["string", "null"]},
        "test_run_id" => %{"type" => ["string", "null"]},
        "build_run_id" => %{"type" => ["string", "null"]},
        "ran_at" => %{"type" => "string"},
        "session_url" => %{"type" => ["string", "null"]}
      },
      "required" => [
        "id",
        "name",
        "subcommand",
        "command_arguments",
        "duration",
        "status",
        "tuist_version",
        "is_ci",
        "git_branch",
        "git_commit_sha",
        "git_ref",
        "test_run_id",
        "build_run_id",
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
      "Get a CLI run of any Tuist command (e.g. build, test, cache, generate), including a temporary download URL " <>
        "(valid for 15 minutes) for its session archive, the CLI's logs of the run. Use it for runs no other tool " <>
        "reaches, such as a `tuist test` run without a linked test run. The URL is presigned and not checked for " <>
        "existence: a run whose session was never uploaded, or has since been pruned, answers 404 on download. The " <>
        "run_id can also be a Tuist dashboard URL, e.g. #{Tuist.Environment.app_url()}/{account}/{project}/runs/{id}. " <>
        "It is null for callers who are not members of the project, such as visitors of a public project."

  def execute(conn, %{"run_id" => run_id}) do
    run_id = MCPTool.resource_id(run_id)

    with {:ok, event, project} <-
           MCPTool.load_and_authorize(
             CommandEvents.get_command_event_by_id(run_id),
             conn.assigns,
             :read,
             :run,
             "Run not found: #{run_id}"
           ) do
      {:ok,
       %{
         id: event.id,
         name: event.name,
         subcommand: event.subcommand,
         command_arguments: event.command_arguments,
         duration: event.duration,
         status: status_to_string(event.status),
         tuist_version: event.tuist_version,
         is_ci: event.is_ci,
         git_branch: event.git_branch,
         git_commit_sha: event.git_commit_sha,
         git_ref: event.git_ref,
         test_run_id: event.test_run_id,
         build_run_id: event.build_run_id,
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

  defp status_to_string(0), do: "success"
  defp status_to_string(1), do: "failure"
  defp status_to_string(nil), do: "success"
  defp status_to_string(status) when is_atom(status), do: Atom.to_string(status)
  defp status_to_string(status), do: to_string(status)
end
