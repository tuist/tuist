defmodule TuistWeb.API.BuildReleasesController do
  use OpenApiSpex.ControllerSpecs
  use TuistWeb, :controller

  alias OpenApiSpex.Schema
  alias Tuist.BuildReleases
  alias TuistWeb.API.Authorization.AuthorizationPlug
  alias TuistWeb.API.Responses
  alias TuistWeb.API.Schemas.BuildRelease
  alias TuistWeb.API.Schemas.Error
  alias TuistWeb.API.Schemas.RecordBuildRelease

  plug(TuistWeb.Plugs.CastAndValidate, json_render_error_v2: true, render_error: TuistWeb.RenderAPIErrorPlug)
  plug(TuistWeb.Plugs.LoaderPlug)
  plug(:authorize_release)

  tags ["Builds"]

  @project [
    account_handle: [in: :path, type: :string, required: true],
    project_handle: [in: :path, type: :string, required: true]
  ]
  @errors %{
    bad_request: {"Invalid release parameters", "application/json", Error},
    unauthorized: {"Authentication required", "application/json", Error},
    forbidden: {"Access denied", "application/json", Error},
    not_found: {"Project or build not found", "application/json", Error},
    too_many_requests: Responses.authorization_throttled()
  }

  operation(:create,
    summary: "Record an existing build's release to a channel without distributing it.",
    operation_id: "recordBuildRelease",
    parameters: @project ++ [build_id: [in: :path, type: :string, required: true]],
    request_body: {"Release details", "application/json", RecordBuildRelease, required: true},
    responses:
      Map.merge(@errors, %{
        ok: {"Recorded release", "application/json", BuildRelease},
        conflict: {"A different release already exists for this build and channel", "application/json", Error}
      })
  )

  def create(conn, %{build_id: id}) do
    attrs = conn.body_params |> Map.take([:version, :channel, :released_at]) |> Map.put(:build_id, id)
    respond(conn, BuildReleases.record(conn.assigns.selected_project, attrs))
  end

  operation(:index,
    summary: "List project releases, newest first, 50 per page.",
    operation_id: "listBuildReleases",
    parameters:
      @project ++
        [
          build_id: [in: :query, type: :string],
          version: [in: :query, type: :string],
          channel: [in: :query, type: :string],
          page: [in: :query, type: %Schema{type: :integer, minimum: 1}]
        ],
    responses:
      Map.put(
        @errors,
        :ok,
        {"Release history", "application/json",
         %Schema{
           title: "BuildReleaseList",
           type: :object,
           required: [:releases, :has_more],
           properties: %{releases: %Schema{type: :array, items: BuildRelease}, has_more: %Schema{type: :boolean}}
         }}
      )
  )

  def index(conn, params), do: respond(conn, BuildReleases.list(conn.assigns.selected_project, params))

  defp authorize_release(conn, _) do
    action = if action_name(conn) == :create, do: :create, else: :read
    AuthorizationPlug.authorize_project(conn, :build, action: action)
  end

  defp respond(conn, {:ok, result}), do: json(conn, result)

  defp respond(conn, {:error, :invalid}),
    do: conn |> put_status(:bad_request) |> json(%{message: "Invalid release parameters."})

  defp respond(conn, {:error, :not_found}),
    do: conn |> put_status(:not_found) |> json(%{message: "Build not found in this project."})

  defp respond(conn, {:error, :conflict}),
    do: conn |> put_status(:conflict) |> json(%{message: "This build already has a different release on this channel."})
end
