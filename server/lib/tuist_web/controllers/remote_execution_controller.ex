defmodule TuistWeb.RemoteExecutionController do
  @moduledoc false
  use TuistWeb, :controller

  alias Tuist.RemoteExecution

  plug(:authorize)

  @allowance_exhausted "The account's free compute minutes for this month are used up, so remote execution is paused. Upgrade to Tuist Pro in the account's billing settings to keep building remotely, or run tuist bazel setup without --remote-execution to build locally."

  def capabilities(conn, params) do
    account_id = conn.assigns.execution_project.account_id

    case RemoteExecution.available_settings(account_id) do
      {:ok, settings} ->
        RemoteExecution.place_near_compute(account_id)

        capabilities = %{
          image: settings.setup_image,
          endpoint: settings.executor_endpoint,
          cas_endpoint: settings.cas_endpoint,
          client_cas_endpoint: settings.client_cas_endpoint,
          execution_root: "/workspace/action",
          max_concurrency: settings.max_concurrency,
          leases: true
        }

        # Actions the gateway sends to the scheduler rather than a leased VM.
        # Up to 2,000 keys, so only the gateway asks for them: Struo clients
        # read these capabilities too and refuse a response over 64 KiB.
        json(
          conn,
          if(params["sized_keys"] == "1",
            do: Map.put(capabilities, :sized_keys, RemoteExecution.sized_keys(conn.assigns.execution_project)),
            else: capabilities
          )
        )

      {:error, _} ->
        conn
        |> put_status(:service_unavailable)
        |> json(%{message: "no execution capacity is available"})
    end
  end

  def create(conn, params) do
    case RemoteExecution.submit(conn.assigns.execution_project, params) do
      {:ok, operation} ->
        conn |> put_status(:accepted) |> json(operation)

      {:error, :invalid_request} ->
        conn |> put_status(:bad_request) |> json(%{message: "invalid execution request"})

      {:error, :allowance_exhausted} ->
        conn |> put_status(:payment_required) |> json(%{message: @allowance_exhausted})

      {:error, :fleet_full} ->
        conn
        |> put_status(:too_many_requests)
        |> json(%{
          message: "Remote execution is at capacity and is not starting new builds right now. Retry in a few minutes."
        })

      {:error, :macos_unavailable} ->
        conn
        |> put_status(:forbidden)
        |> json(%{message: "macOS remote execution is not enabled for this account."})

      {:error, :queue_full} ->
        conn |> put_status(:too_many_requests) |> json(%{message: "execution queue is full"})

      {:error, _} ->
        conn |> put_status(:service_unavailable) |> json(%{message: "execution unavailable"})
    end
  end

  def lease(conn, _params) do
    case RemoteExecution.lease(conn.assigns.execution_project) do
      {:ok, nil} ->
        send_resp(conn, :no_content, "")

      {:ok, lease} ->
        json(conn, lease)

      {:error, :allowance_exhausted} ->
        conn |> put_status(:payment_required) |> json(%{message: @allowance_exhausted})

      {:error, :unsupported} ->
        conn |> put_status(:not_found) |> json(%{message: "direct execution is not available"})

      {:error, _} ->
        conn |> put_status(:service_unavailable) |> json(%{message: "execution unavailable"})
    end
  end

  def show(conn, %{"id" => id} = params) do
    case RemoteExecution.await(conn.assigns.execution_project, id, params["after"]) do
      {:ok, operation} ->
        json(conn, operation)

      {:error, _} ->
        conn |> put_status(:not_found) |> json(%{message: "operation not found"})
    end
  end

  defp authorize(conn, _opts) do
    conn = put_resp_header(conn, "cache-control", "private, no-store")
    opts = [require_enabled: action_name(conn) != :show]

    with ["Bearer " <> token] when byte_size(token) in 1..16_384 <-
           get_req_header(conn, "authorization"),
         %{"account" => account, "project" => project} <- conn.path_params,
         {:ok, project} <- RemoteExecution.authorize(token, account, project, opts) do
      assign(conn, :execution_project, project)
    else
      _ ->
        conn |> put_status(:forbidden) |> json(%{message: "execution not authorized"}) |> halt()
    end
  end
end
