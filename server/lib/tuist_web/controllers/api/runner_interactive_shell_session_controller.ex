defmodule TuistWeb.API.RunnerInteractiveShellSessionController do
  use OpenApiSpex.ControllerSpecs
  use TuistWeb, :controller

  alias OpenApiSpex.Schema
  alias Tuist.Accounts
  alias Tuist.Accounts.User
  alias Tuist.Authorization
  alias Tuist.Environment
  alias Tuist.Runners.InteractiveSessions
  alias Tuist.Runners.Jobs
  alias TuistWeb.API.Schemas.Error
  alias TuistWeb.Authentication

  tags(["Runners"])

  operation(:create,
    summary: "Create a runner shell session.",
    description: "Creates an interactive shell session for a running runner job.",
    operation_id: "createRunnerShellSession",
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
        {"Runner shell session", "application/json",
         %Schema{
           title: "RunnerShellSession",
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
             session_id: %Schema{type: :integer, description: "The runner shell session ID."},
             workflow_job_id: %Schema{type: :integer, description: "The GitHub Actions workflow job ID."},
             state: %Schema{type: :string, description: "The current runner shell session state."},
             expires_at: %Schema{type: :string, format: :"date-time", description: "When the session expires."},
             websocket_url: %Schema{type: :string, description: "The WebSocket URL to connect to."},
             websocket_protocol: %Schema{type: :string, description: "The WebSocket subprotocol token."}
           }
         }},
      bad_request: {"The job reference is missing", "application/json", Error},
      unauthorized: {"The request is not authenticated", "application/json", Error},
      forbidden: {"The authenticated subject is not authorized", "application/json", Error},
      not_found: {"The runner job was not found", "application/json", Error},
      unprocessable_entity: {"Shell access is unavailable for the runner job", "application/json", Error}
    }
  )

  def create(conn, %{"job_ref" => job_ref}) when is_binary(job_ref) and job_ref != "" do
    current_user = Authentication.current_user(conn)

    with %User{} <- current_user,
         {:ok, job} <- resolve_job(job_ref),
         {:ok, account} <- Accounts.get_account_by_id(job.account_id),
         :ok <- Authorization.authorize(:runners_interactive_access, current_user, account),
         {:ok, session} <- InteractiveSessions.request_shell(job, account, current_user) do
      json(conn, %{
        session_id: session.id,
        workflow_job_id: session.workflow_job_id,
        state: Atom.to_string(session.state),
        expires_at: DateTime.to_iso8601(session.expires_at),
        websocket_url: websocket_url("/api/runners/interactive/shell/connect"),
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
        |> json(%{message: "Shell access is not available for this runner platform."})

      {:error, :secrets_access_required} ->
        conn |> put_status(:forbidden) |> json(%{message: InteractiveSessions.secrets_message()})

      {:error, :job_not_running} ->
        conn
        |> put_status(:unprocessable_entity)
        |> json(%{message: "Shell access is only available while the runner job is running."})

      {:error, :pod_unavailable} ->
        conn |> put_status(:unprocessable_entity) |> json(%{message: "The runner pod is not available for shell access."})

      _ ->
        conn
        |> put_status(:forbidden)
        |> json(%{message: "The authenticated subject is not authorized to perform this action."})
    end
  end

  def create(conn, _params) do
    conn |> put_status(:bad_request) |> json(%{message: "A non-empty job_ref is required."})
  end

  @doc false
  def resolve_job(job_ref) do
    case parse_dashboard_job_url(job_ref) do
      {:ok, account_handle, workflow_run_id, workflow_job_id} ->
        with account when not is_nil(account) <- Accounts.get_account_by_handle(account_handle),
             {:ok, %{workflow_run_id: ^workflow_run_id} = job} <- Jobs.get_for_account(account.id, workflow_job_id) do
          {:ok, job}
        else
          _ -> {:error, :not_found}
        end

      :error ->
        case parse_github_job_url(job_ref) do
          {:ok, repository, workflow_run_id, workflow_job_id} ->
            case Jobs.get(workflow_job_id) do
              {:ok, %{repository: ^repository, workflow_run_id: ^workflow_run_id} = job} -> {:ok, job}
              _ -> {:error, :not_found}
            end

          :error ->
            case Integer.parse(job_ref) do
              {workflow_job_id, ""} -> Jobs.get(workflow_job_id)
              _ -> {:error, :not_found}
            end
        end
    end
  end

  defp parse_dashboard_job_url(job_ref) do
    path =
      case URI.parse(job_ref) do
        %URI{path: path} when is_binary(path) -> path
        _ -> job_ref
      end

    case Regex.run(~r{^/([^/]+)/runners/runs/(\d+)/jobs/(\d+)$}, path) do
      [_, account_handle, workflow_run_id, workflow_job_id] ->
        with {workflow_run_id, ""} <- Integer.parse(workflow_run_id),
             {workflow_job_id, ""} <- Integer.parse(workflow_job_id) do
          {:ok, account_handle, workflow_run_id, workflow_job_id}
        else
          _ -> :error
        end

      _ ->
        :error
    end
  end

  defp parse_github_job_url(job_ref) do
    path =
      case URI.parse(job_ref) do
        %URI{path: path} when is_binary(path) -> path
        _ -> job_ref
      end

    case Regex.run(~r{^/([^/]+/[^/]+)/actions/runs/(\d+)/job/(\d+)$}, path) do
      [_, repository, workflow_run_id, workflow_job_id] ->
        with {workflow_run_id, ""} <- Integer.parse(workflow_run_id),
             {workflow_job_id, ""} <- Integer.parse(workflow_job_id) do
          {:ok, repository, workflow_run_id, workflow_job_id}
        else
          _ -> :error
        end

      _ ->
        :error
    end
  end

  @doc false
  def websocket_url(path) do
    uri = URI.parse(Environment.app_url(path: path, route_type: :app))
    scheme = if uri.scheme == "https", do: "wss", else: "ws"

    URI.to_string(%{uri | scheme: scheme})
  end
end
