defmodule TuistWeb.Internal.AtlasKuraRolloutsController do
  @moduledoc false
  use TuistWeb, :controller

  alias Tuist.Ops.KuraRollouts

  def show(conn, params) do
    case KuraRollouts.get(params["id"]) do
      {:ok, result} -> json(conn, result)
      {:error, :resource_not_found} -> conn |> put_status(:not_found) |> json(%{error: "resource_not_found"})
    end
  end

  def resume(conn, %{"id" => id}) do
    case KuraRollouts.resume(id, conn.body_params) do
      {:ok, result} -> json(conn, result)
      {:error, reason} -> conn |> put_status(error_status(reason)) |> json(%{error: Atom.to_string(reason)})
    end
  end

  defp error_status(:resource_not_found), do: :not_found
  defp error_status(reason) when reason in [:stale_revision, :not_resumable], do: :conflict
  defp error_status(_reason), do: :unprocessable_entity
end
