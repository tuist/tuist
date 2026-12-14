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

  defp platform(nil), do: {:ok, :macos}
  defp platform("macos"), do: {:ok, :macos}
  defp platform("linux"), do: {:ok, :linux}
  defp platform(_platform), do: {:error, :invalid_platform}
end
