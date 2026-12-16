defmodule TuistWeb.API.DependenciesController do
  use OpenApiSpex.ControllerSpecs
  use TuistWeb, :controller

  alias OpenApiSpex.Schema
  alias Tuist.Dependencies
  alias TuistWeb.API.Authorization.AuthorizationPlug
  alias TuistWeb.API.Schemas.Error

  plug TuistWeb.Plugs.CastAndValidate, json_render_error_v2: true, render_error: TuistWeb.RenderAPIErrorPlug
  plug TuistWeb.Plugs.LoaderPlug
  plug AuthorizationPlug, :build when action in [:index, :show]
  plug :authorize_upload when action in [:create, :capabilities]

  defp authorize_upload(conn, _), do: AuthorizationPlug.authorize_project(conn, :build, action: :create)

  tags ["Dependencies"]

  @project [
    account_handle: [in: :path, type: :string, required: true],
    project_handle: [in: :path, type: :string, required: true]
  ]
  @build @project ++
           [
             build_system: [
               in: :path,
               type: :string,
               required: true,
               description: "Native build system. Use once for Struo."
             ],
             inventory_build_id: [in: :path, type: :string, required: true, description: "Native build or invocation ID."]
           ]
  @text %Schema{type: :string, maxLength: 512}
  @fields %{namespace: @text, name: @text, version: @text, revision: @text}

  operation(:capabilities,
    summary: "Discover dependency inventory upload support",
    operation_id: "getDependencyCapabilities",
    parameters: @project,
    responses: %{
      ok:
        {"Supported upload version", "application/json",
         %Schema{
           title: "DependencyCapabilities",
           type: :object,
           properties: %{version: %Schema{type: :integer}},
           required: [:version]
         }},
      forbidden: {"Forbidden", "application/json", Error}
    }
  )

  def capabilities(conn, _), do: conn |> put_resp_header("cache-control", "no-store") |> json(%{version: 1})

  operation(:create,
    summary: "Report observed packages for a native build",
    operation_id: "createDependencyInventory",
    parameters: @build,
    request_body:
      {"Observed packages", "application/json",
       %Schema{
         title: "DependencyInventoryUpload",
         type: :object,
         required: [:version, :scope, :dependencies],
         properties: %{
           version: %Schema{type: :integer},
           scope: @text,
           dependencies: %Schema{
             type: :array,
             maxItems: 5000,
             items: %Schema{
               title: "ReportedPackage",
               type: :object,
               properties: @fields,
               required: [:namespace, :name, :version]
             }
           }
         }
       }, required: true},
    responses: %{
      no_content: "Recorded",
      bad_request: {"Invalid inventory", "application/json", Error},
      conflict: {"Different inventory already recorded", "application/json", Error},
      forbidden: {"Forbidden", "application/json", Error}
    }
  )

  def create(%{assigns: %{selected_project: project}, params: params, body_params: body} = conn, _) do
    case Dependencies.put(project, params.build_system, params.inventory_build_id, body) do
      :ok -> send_resp(conn, 204, "")
      {:error, :invalid} -> conn |> put_status(400) |> json(%{message: "Invalid dependency inventory."})
      {:error, :conflict} -> conn |> put_status(409) |> json(%{message: "A different inventory already exists."})
    end
  end

  @page [in: :query, type: %Schema{type: :integer, minimum: 1, maximum: 100_000, default: 1}]
  @responses %{
    ok:
      {"Build dependencies", "application/json",
       %Schema{
         title: "DependencyInventory",
         type: :object,
         required: [:build_system, :build_id, :status, :has_more, :dependencies],
         properties: %{
           build_system: %Schema{type: :string},
           build_id: %Schema{type: :string},
           status: %Schema{type: :string, description: "not_reported, partial or complete"},
           has_more: %Schema{type: :boolean},
           dependencies: %Schema{
             type: :array,
             items: %Schema{
               title: "InventoryPackage",
               type: :object,
               properties: Map.new(~w(scope namespace name version revision)a, &{&1, %Schema{type: :string}}),
               required: [:scope, :namespace, :name, :version, :revision]
             }
           }
         }
       }},
    forbidden: {"Forbidden", "application/json", Error},
    not_found: {"Project not found", "application/json", Error}
  }

  operation(:index,
    summary: "List observed packages using the project's build system, 50 per page",
    operation_id: "listDependencies",
    parameters:
      @project ++
        [
          build_id: [in: :query, type: %Schema{type: :string, minLength: 1}, required: true],
          build_system: [in: :query, type: :string, description: "Defaults to the project's build system."],
          page: @page
        ],
    responses: @responses
  )

  def index(%{assigns: %{selected_project: project}, params: params} = conn, _) do
    system = Map.get(params, :build_system, to_string(project.build_system))
    json(conn, Dependencies.list(project.id, system, params.build_id, params.page))
  end

  operation(:show,
    summary: "List observed packages for an explicitly specified build system",
    operation_id: "listDependenciesByBuildSystem",
    parameters: @build ++ [page: @page],
    responses: @responses,
    deprecated: true
  )

  def show(%{assigns: %{selected_project: project}, params: params} = conn, _) do
    system = if params.build_system == "auto", do: to_string(project.build_system), else: params.build_system
    json(conn, Dependencies.list(project.id, system, params.inventory_build_id, params.page))
  end
end
