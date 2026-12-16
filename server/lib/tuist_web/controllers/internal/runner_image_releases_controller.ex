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
        |> json(%{
          id: rollout.id,
          release: rollout.release,
          platform: rollout.platform,
          mode: rollout.mode,
          status: rollout.status,
          current_wave: rollout.current_wave,
          wave_started: rollout.wave_started_at != nil,
          lines: Enum.map(ImageReleases.lines(rollout), &line_json/1)
        })

      {:error, :unauthorized} ->
        conn |> put_status(:unauthorized) |> json(%{error: "unauthorized"})

      {:error, :invalid, reason} ->
        conn |> put_status(:unprocessable_entity) |> json(%{error: reason})

      {:error, :unavailable, reason} ->
        conn |> put_status(:service_unavailable) |> json(%{error: reason})
    end
  end

  @doc """
  `POST /api/internal/runners/image-releases/probes`: the line probe workflow
  reports how each line's probe on its candidate pool ended.
  """
  def probes(conn, params) do
    case ImageReleases.report_probes(bearer_token(conn), params) do
      {:ok, recorded} -> json(conn, %{recorded: recorded})
      {:error, :unauthorized} -> conn |> put_status(:unauthorized) |> json(%{error: "unauthorized"})
      {:error, :invalid, reason} -> conn |> put_status(:unprocessable_entity) |> json(%{error: reason})
    end
  end

  # The release workflow dispatches the line probes once every line's
  # candidate pool is open.
  defp line_json(line) do
    %{
      line: line.line,
      candidate_pool: line.candidate_pool,
      target_image: line.target_image,
      staged: line.staged_at != nil,
      candidate_open: line.candidate_opened_at != nil and line.candidate_closed_at == nil,
      skipped: line.skipped_reason != nil,
      probe_status: line.probe_status
    }
  end

  defp bearer_token(conn) do
    case get_req_header(conn, "authorization") do
      ["Bearer " <> token] -> token
      _ -> nil
    end
  end
end
