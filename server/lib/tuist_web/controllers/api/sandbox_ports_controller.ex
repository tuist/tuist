defmodule TuistWeb.API.SandboxPortsController do
  use OpenApiSpex.ControllerSpecs
  use TuistWeb, :controller

  alias OpenApiSpex.Schema
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.Ports
  alias Tuist.Sandboxes.Query
  alias Tuist.Sandboxes.Schemas
  alias TuistWeb.API.Authorization.AuthorizationPlug
  alias TuistWeb.API.Schemas.SandboxError
  alias TuistWeb.Authentication

  plug TuistWeb.Plugs.LoaderPlug
  plug TuistWeb.Plugs.CastAndValidate, json_render_error_v2: true, render_error: TuistWeb.RenderAPIErrorPlug
  plug AuthorizationPlug, {:account, :sandboxes, :write}
  plug TuistWeb.Plugs.RequireSandboxesPlug

  tags ["Sandbox ports"]

  @parameters [
    account_handle: [in: :path, type: :string, required: true],
    sandbox_id: [in: :path, type: %Schema{type: :string, format: :uuid}, required: true]
  ]
  @port_parameter [port: [in: :path, type: %Schema{type: :integer, minimum: 1, maximum: 65_535}, required: true]]
  @port_schema Schemas.exposed_port()
  @errors %{
    forbidden: {"Not permitted", "application/json", SandboxError},
    not_found: {"Sandbox not found", "application/json", SandboxError},
    bad_request: {"Invalid or unsupported port", "application/json", SandboxError},
    service_unavailable: {"HTTPS ports are not configured", "application/json", SandboxError}
  }

  @expose_parameters [
    visibility: [
      in: :query,
      type: %Schema{type: :string, enum: ["members", "public"]},
      description: "`members` (the default for a new exposure) or `public`; omitted keeps the current one."
    ],
    rotate_token: [
      in: :query,
      type: :boolean,
      description: "Revoke every access token of the exposure and return a new one."
    ],
    wake: [in: :query, type: Schemas.wake_input(), description: Schemas.wake_input().description],
    cross_origin: [in: :query, type: Schemas.cross_origin_input(), description: Schemas.cross_origin_input().description]
  ]

  operation :expose,
    summary: "Expose a port over HTTPS.",
    description:
      "Idempotent for one sandbox and port. HTTP and WebSockets are supported, on macOS and Linux sandboxes. The CLI need not remain running. A `members` URL admits a signed-in browser with guest access, or a program that sends `access_token` as the `X-Tuist-Port-Token` header or the `tuist_port_token` query parameter (`access_url` carries it; a browser that opens it keeps it in a cookie for an hour). Each caller gets their own token, which works only while the caller still has access to the sandbox and, for an OAuth grant, an agent registration, an Amp workspace connection, a Claude Code environment or a workload trust policy, only until that is revoked (an OAuth grant within 30 seconds). Treat both as secrets. A `public` URL admits anyone. Only running sandboxes are reachable. Exposing a port does not start an application or keep the sandbox alive.",
    operation_id: "exposeSandboxPort",
    parameters: @parameters ++ @port_parameter ++ @expose_parameters,
    responses: Map.put(@errors, :ok, {"Exposed port", "application/json", @port_schema})

  def expose(conn, _params) do
    with_sandbox(conn, fn sandbox ->
      viewer = viewer(conn)

      opts = [
        visibility: Map.get(conn.params, :visibility),
        rotate_token: Map.get(conn.params, :rotate_token, false),
        wake: Map.get(conn.params, :wake),
        cross_origin: Map.get(conn.params, :cross_origin),
        by: viewer
      ]

      case Ports.expose(sandbox, conn.params.port, opts) do
        {:ok, port} -> json(conn, Ports.serialize(port, viewer))
        {:error, reason} -> error(conn, reason)
      end
    end)
  end

  operation :index,
    summary: "List exposed ports.",
    operation_id: "listSandboxPorts",
    parameters: @parameters,
    responses: Map.put(@errors, :ok, {"Exposed ports", "application/json", Schemas.response(:list_ports)})

  def index(conn, _params) do
    viewer = viewer(conn)
    with_sandbox(conn, &json(conn, %{ports: Enum.map(Ports.list(&1), fn port -> Ports.serialize(port, viewer) end)}))
  end

  operation :delete,
    summary: "Unexpose a port.",
    description: "Revokes the port's HTTPS URL, its access token and its browser sessions.",
    operation_id: "unexposeSandboxPort",
    parameters: @parameters ++ @port_parameter,
    responses: Map.put(@errors, :no_content, "Revoked; existing streams close within 30 seconds plus authorization time.")

  def delete(conn, _params) do
    with_sandbox(conn, fn sandbox ->
      :ok = Ports.unexpose(sandbox, conn.params.port)
      send_resp(conn, :no_content, "")
    end)
  end

  # Who gets the access tokens, with the OAuth grant they end with.
  defp viewer(conn) do
    Ports.viewer(
      Authentication.authenticated_subject(conn),
      Authentication.get_authorization_token_from_conn(conn)
    )
  end

  defp with_sandbox(conn, action) do
    with {:ok, sandbox} <- Sandboxes.get_sandbox(conn.assigns.selected_account, conn.params.sandbox_id),
         true <- not sandbox.simulator_host || {:error, :simulator_host},
         :ok <- Ports.authorize(Authentication.authenticated_subject(conn), sandbox) do
      Sandboxes.log_guest_action(sandbox, "HTTPS port #{action_name(conn)}", Authentication.authenticated_subject(conn))
      action.(sandbox)
    else
      {:error, reason} -> error(conn, reason)
    end
  end

  defp error(conn, reason) do
    error = Query.error(reason)
    conn |> put_status(error.status) |> json(Map.take(error, [:code, :message]))
  end
end
