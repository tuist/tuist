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

  operation :expose,
    summary: "Expose a port over HTTPS.",
    description:
      "Idempotent for one sandbox and port. HTTP and WebSockets are supported. The CLI need not remain running. Viewers must sign in with guest access; URLs are not public share links. Only running macOS sandboxes are reachable. Exposing a port does not start an application or keep the sandbox alive.",
    operation_id: "exposeSandboxPort",
    parameters: @parameters ++ @port_parameter,
    responses: Map.put(@errors, :ok, {"Exposed port", "application/json", @port_schema})

  def expose(conn, _params) do
    with_sandbox(conn, fn sandbox ->
      case Ports.expose(sandbox, conn.params.port) do
        {:ok, port} -> json(conn, Ports.serialize(port))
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
    with_sandbox(conn, &json(conn, %{ports: Enum.map(Ports.list(&1), fn port -> Ports.serialize(port) end)}))
  end

  operation :delete,
    summary: "Unexpose a port.",
    description: "Revokes the port's members-only HTTPS URL and its browser sessions.",
    operation_id: "unexposeSandboxPort",
    parameters: @parameters ++ @port_parameter,
    responses: Map.put(@errors, :no_content, "Revoked; existing streams close within 30 seconds plus authorization time.")

  def delete(conn, _params) do
    with_sandbox(conn, fn sandbox ->
      :ok = Ports.unexpose(sandbox, conn.params.port)
      send_resp(conn, :no_content, "")
    end)
  end

  defp with_sandbox(conn, action) do
    with {:ok, sandbox} <- Sandboxes.get_sandbox(conn.assigns.selected_account, conn.params.sandbox_id),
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
