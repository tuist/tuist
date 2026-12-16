defmodule LuftServerWeb.AttentionHomeController do
  use LuftServerWeb, :controller

  alias LuftServer.Home
  alias LuftServer.Threads
  alias LuftServer.Tuist.Scope

  def show(conn, _params), do: respond(conn, false)
  def refresh(conn, _params), do: respond(conn, true)

  defp respond(conn, force) do
    conn = put_resp_header(conn, "cache-control", "no-store")

    with {:ok, scope} <- Scope.load(conn.assigns.session, conn.path_params["account_handle"]),
         :ok <- Threads.authorize_reader(scope),
         {:ok, home} <-
           Home.fetch(scope, conn.assigns.session, conn.path_params["account_handle"], force) do
      json(conn, home)
    else
      {:error, reason} when reason in [:not_found, :forbidden] ->
        conn |> put_status(:not_found) |> json(%{message: "Not found."})

      {:error, reason} when reason in [:unauthorized, :reauthenticate] ->
        conn |> put_status(:unauthorized) |> json(%{error: "unauthenticated"})

      _ ->
        conn |> put_status(:service_unavailable) |> json(%{message: "Home is unavailable."})
    end
  end
end
