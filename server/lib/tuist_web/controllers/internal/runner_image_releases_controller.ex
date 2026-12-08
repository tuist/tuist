defmodule TuistWeb.Internal.RunnerImageReleasesController do
  @moduledoc """
  `POST /api/internal/runners/image-releases`: the runner image release
  workflow reports a release, which starts its rollout
  (`Tuist.Runners.ImageReleases`). Authenticated by a GitHub Actions OIDC
  token in `Authorization: Bearer`.
  """
  use TuistWeb, :controller

  alias Tuist.Runners.ImageReleases

  def create(conn, params) do
    case ImageReleases.report(bearer_token(conn), params) do
      {:ok, rollout, created_or_existing} ->
        conn
        |> put_status(if(created_or_existing == :created, do: :created, else: :ok))
        |> json(%{id: rollout.id, release: rollout.release, mode: rollout.mode, status: rollout.status})

      {:error, :unauthorized} ->
        conn |> put_status(:unauthorized) |> json(%{error: "unauthorized"})

      {:error, :invalid, reason} ->
        conn |> put_status(:unprocessable_entity) |> json(%{error: reason})

      {:error, :unavailable, reason} ->
        conn |> put_status(:service_unavailable) |> json(%{error: reason})
    end
  end

  defp bearer_token(conn) do
    case get_req_header(conn, "authorization") do
      ["Bearer " <> token] -> token
      _ -> nil
    end
  end
end
