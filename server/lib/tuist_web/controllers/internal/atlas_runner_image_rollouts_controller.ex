defmodule TuistWeb.Internal.AtlasRunnerImageRolloutsController do
  @moduledoc false
  use TuistWeb, :controller

  alias Tuist.Ops.RunnerImageRollouts

  def show(conn, params) do
    with {:ok, platform} <- platform(params["platform"]),
         {:ok, result} <- RunnerImageRollouts.get(params["id"], platform) do
      json(conn, result)
    else
      {:error, :invalid_platform} ->
        conn |> put_status(:unprocessable_entity) |> json(%{error: "platform must be macos or linux"})

      {:error, :resource_not_found} ->
        conn |> put_status(:not_found) |> json(%{error: "resource_not_found"})
    end
  end

  def rollback(conn, %{"line" => line}) do
    respond(conn, RunnerImageRollouts.rollback(line, conn.body_params))
  end

  def lift(conn, %{"line" => line}) do
    respond(conn, RunnerImageRollouts.lift(line, conn.body_params))
  end

  defp respond(conn, {:ok, hold}), do: json(conn, %{hold: hold})

  defp respond(conn, {:error, reason}) when reason in [:already_held, :not_held] do
    conn |> put_status(:conflict) |> json(%{error: Atom.to_string(reason)})
  end

  defp respond(conn, {:error, reason}) when reason in [:invalid_request, :invalid_line, :unknown_line, :not_in_history] do
    conn |> put_status(:unprocessable_entity) |> json(%{error: Atom.to_string(reason)})
  end

  # The cluster refused to tell the line's image.
  defp respond(conn, {:error, _reason}) do
    conn |> put_status(:service_unavailable) |> json(%{error: "cluster_unavailable"})
  end

  defp platform(nil), do: {:ok, :macos}
  defp platform("macos"), do: {:ok, :macos}
  defp platform("linux"), do: {:ok, :linux}
  defp platform(_platform), do: {:error, :invalid_platform}
end
