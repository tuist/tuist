defmodule TuistWeb.Internal.CheckPlansController do
  @moduledoc """
  Receives the plan of a check run from its planning job. The bearer token
  names the run and is only good for this (`Tuist.Checks.receive_plan/2`).
  """
  use TuistWeb, :controller

  alias Tuist.Checks

  def create(conn, _params) do
    with ["Bearer " <> token] <- get_req_header(conn, "authorization"),
         {:ok, _run} <- Checks.receive_plan(token, conn.body_params) do
      send_resp(conn, :no_content, "")
    else
      {:error, :not_found} -> conn |> put_status(:not_found) |> json(%{message: "The run no longer exists."})
      _ -> conn |> put_status(:unauthorized) |> json(%{message: "The plan token is invalid or expired."})
    end
  end
end
