defmodule TuistWeb.API.RunnerInteractiveVNCSessionController do
  use OpenApiSpex.ControllerSpecs
  use TuistWeb, :controller

  alias OpenApiSpex.Schema
  alias Tuist.Accounts
  alias Tuist.Accounts.User
  alias Tuist.Authorization
  alias Tuist.Environment
  alias Tuist.Runners.InteractiveSessions
  alias TuistWeb.API.RunnerInteractiveShellSessionController
  alias TuistWeb.API.Schemas.Error
  alias TuistWeb.Authentication

  tags(["Runners"])

  operation(:create,
    summary: "Create a runner VNC session.",
    description:
      "Creates a VNC session for a running macOS runner job and asks its host to open a relay. Connect to the returned WebSocket URL, which carries the VNC connection's bytes as binary frames, once the relay is ready; until then it answers 425.",
    operation_id: "createRunnerVNCSession",
    parameters: [
      job_ref: [
        in: :query,
        type: :string,
        required: true,
        description: "A dashboard job URL, GitHub Actions job URL, or workflow job ID."
      ]
    ],
    responses: %{
      ok:
        {"Runner VNC session", "application/json",
         %Schema{
           title: "RunnerVNCSession",
           type: :object,
           required: [
             :session_id,
             :workflow_job_id,
             :state,
             :expires_at,
             :websocket_url,
             :websocket_protocol
           ],
           properties: %{
             session_id: %Schema{type: :integer, description: "The runner VNC session ID."},
             workflow_job_id: %Schema{type: :integer, description: "The GitHub Actions workflow job ID."},
             state: %Schema{type: :string, description: "The current runner VNC session state."},
             expires_at: %Schema{type: :string, format: :"date-time", description: "When the session expires."},
             websocket_url: %Schema{type: :string, description: "The WebSocket URL to connect to."},
             websocket_protocol: %Schema{type: :string, description: "The session token to connect with."}
           }
         }},
      bad_request: {"The job reference is missing", "application/json", Error},
      unauthorized: {"The request is not authenticated", "application/json", Error},
      forbidden: {"The authenticated subject is not authorized", "application/json", Error},
      not_found: {"The runner job was not found", "application/json", Error},
      unprocessable_entity: {"VNC access is unavailable for the runner job", "application/json", Error}
    }
  )

  def create(conn, %{"job_ref" => job_ref}) when is_binary(job_ref) and job_ref != "" do
    current_user = Authentication.current_user(conn)

    with %User{} <- current_user,
         {:ok, job} <- RunnerInteractiveShellSessionController.resolve_job(job_ref),
         {:ok, account} <- Accounts.get_account_by_id(job.account_id),
         :ok <- Authorization.authorize(:runners_interactive_access, current_user, account),
         {:ok, session} <- InteractiveSessions.request_vnc(job, account, current_user),
         {:ok, session} <- request_relay(session) do
      json(conn, %{
        session_id: session.id,
        workflow_job_id: session.workflow_job_id,
        state: Atom.to_string(session.state),
        expires_at: DateTime.to_iso8601(session.expires_at),
        websocket_url: RunnerInteractiveShellSessionController.websocket_url("/api/runners/interactive/vnc/connect"),
        websocket_protocol: session.token
      })
    else
      nil ->
        conn |> put_status(:unauthorized) |> json(%{message: "You need to be authenticated to access this resource."})

      {:error, :not_found} ->
        conn |> put_status(:not_found) |> json(%{message: "The runner job was not found."})

      {:error, :unsupported_platform} ->
        conn
        |> put_status(:unprocessable_entity)
        |> json(%{message: "VNC access is only available for macOS runner jobs."})

      {:error, :secrets_access_required} ->
        conn |> put_status(:forbidden) |> json(%{message: InteractiveSessions.secrets_message()})

      {:error, :job_not_running} ->
        conn
        |> put_status(:unprocessable_entity)
        |> json(%{message: "VNC access is only available while the runner job is running."})

      {:error, :pod_unavailable} ->
        conn |> put_status(:unprocessable_entity) |> json(%{message: "The runner pod is not available for VNC access."})

      _ ->
        conn
        |> put_status(:forbidden)
        |> json(%{message: "The authenticated subject is not authorized to perform this action."})
    end
  end

  def create(conn, _params) do
    conn |> put_status(:bad_request) |> json(%{message: "A non-empty job_ref is required."})
  end

  # Development has no runner hosts, so the dashboard points a session at a VNC server on the developer's own
  # loopback (`RunnerJobLive`'s placeholder); this does the same so the CLI can be tried against a local server.
  defp request_relay(session) do
    if Environment.dev?() do
      InteractiveSessions.mark_vnc_relay_ready(session, "127.0.0.1", 5900)
    else
      with :ok <- InteractiveSessions.request_vnc_relay(session), do: {:ok, session}
    end
  end
end
