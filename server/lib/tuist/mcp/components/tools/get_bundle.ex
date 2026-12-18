defmodule Tuist.MCP.Components.Tools.GetBundle do
  @moduledoc """
  Get detailed information about a specific bundle. Use get_bundle_artifact_tree to get the full artifact list. The bundle_id can also be a Tuist dashboard URL, e.g. https://tuist.dev/{account}/{project}/bundles/{id}.
  """

  use Tuist.MCP.Tool,
    name: "get_bundle",
    title: "Get App Bundle",
    read_only_hint: true,
    ui_resource_uri: Tuist.MCP.Components.Resources.BundleApp.uri(),
    schema: %{
      "type" => "object",
      "properties" => %{
        "bundle_id" => %{
          "type" => "string",
          "description" => "The ID of the bundle, or a Tuist dashboard URL."
        }
      },
      "required" => ["bundle_id"]
    },
    output_schema: %{
      "type" => "object",
      "properties" => %{
        "id" => %{"type" => "string"},
        "name" => %{"type" => "string"},
        "app_bundle_id" => %{"type" => "string"},
        "version" => %{"type" => "string"},
        "type" => %{"type" => "string"},
        "supported_platforms" => %{"type" => "array", "items" => %{"type" => "string"}},
        "install_size" => %{"type" => "integer"},
        "download_size" => %{"type" => ["integer", "null"]},
        "git_branch" => %{"type" => ["string", "null"]},
        "git_commit_sha" => %{"type" => ["string", "null"]},
        "git_ref" => %{"type" => ["string", "null"]},
        "custom_metadata" => %{
          "type" => "object",
          "properties" => %{"tags" => %{"type" => "array", "items" => %{"type" => "string"}}},
          "required" => ["tags"],
          "additionalProperties" => false
        },
        "inserted_at" => %{"type" => "string"},
        "dashboard_url" => %{"type" => "string"},
        "previous_bundle" => %{
          "type" => ["object", "null"],
          "description" =>
            "The previous bundle of the same app on the default branch, which the dashboard compares this one against, " <>
              "with the change in install and download size as percentages.",
          "properties" => %{
            "id" => %{"type" => "string"},
            "install_size" => %{"type" => "integer"},
            "install_size_change" => %{"type" => "number"},
            "download_size_change" => %{
              "type" => ["number", "null"],
              "description" => "The change in download size as a percentage; null when either bundle has none."
            },
            "dashboard_url" => %{"type" => "string"}
          },
          "required" => ["id", "install_size", "install_size_change", "dashboard_url"],
          "additionalProperties" => false
        }
      },
      "required" => [
        "id",
        "name",
        "app_bundle_id",
        "version",
        "type",
        "supported_platforms",
        "install_size",
        "download_size",
        "git_branch",
        "git_commit_sha",
        "git_ref",
        "inserted_at",
        "dashboard_url",
        "previous_bundle"
      ],
      "additionalProperties" => false
    }

  alias Tuist.Bundles
  alias Tuist.MCP.Formatter
  alias Tuist.MCP.Tool, as: MCPTool

  @impl EMCP.Tool
  def description,
    do:
      "Get detailed information about a specific bundle. Use get_bundle_artifact_tree to get the full artifact list. The bundle_id can also be a Tuist dashboard URL, e.g. #{Tuist.Environment.app_url()}/{account}/{project}/bundles/{id}. " <>
        "Hosts that support MCP Apps show the result as a card with the bundle's sizes and a map of its largest artifacts, " <>
        "so call it when the user asks how big the app is or what takes up space, and still answer in text."

  def execute(conn, %{"bundle_id" => bundle_id}) do
    bundle_id = MCPTool.resource_id(bundle_id)

    with {:ok, bundle, project} <-
           MCPTool.load_and_authorize(
             Bundles.get_bundle(bundle_id),
             conn.assigns,
             :read,
             :bundle,
             "Bundle not found: #{bundle_id}"
           ) do
      {:ok,
       %{
         id: bundle.id,
         name: bundle.name,
         app_bundle_id: bundle.app_bundle_id,
         version: bundle.version,
         type: to_string(bundle.type),
         supported_platforms: Enum.map(bundle.supported_platforms || [], &to_string/1),
         install_size: bundle.install_size,
         download_size: bundle.download_size,
         git_branch: bundle.git_branch,
         git_commit_sha: bundle.git_commit_sha,
         git_ref: bundle.git_ref,
         custom_metadata: %{tags: bundle.custom_tags},
         inserted_at: Formatter.iso8601(bundle.inserted_at),
         dashboard_url: bundle_url(project, bundle),
         previous_bundle: previous_bundle(bundle, project)
       }}
    end
  end

  defp previous_bundle(bundle, project) do
    case Bundles.last_project_bundle(project, git_branch: project.default_branch, bundle: bundle) do
      nil ->
        nil

      previous ->
        %{
          id: previous.id,
          install_size: previous.install_size,
          install_size_change: Float.round(Bundles.install_size_deviation(bundle, previous) * 100, 1),
          download_size_change: download_size_change(bundle, previous),
          dashboard_url: bundle_url(project, previous)
        }
    end
  end

  defp download_size_change(%{download_size: current}, %{download_size: previous})
       when is_integer(current) and is_integer(previous) and previous > 0,
       do: Float.round((current / previous - 1) * 100, 1)

  defp download_size_change(_bundle, _previous), do: nil

  defp bundle_url(project, bundle),
    do: Tuist.Environment.app_url(path: "/#{project.account.name}/#{project.name}/bundles/#{bundle.id}")
end
