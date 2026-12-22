defmodule LuftServerWeb.PluginsController do
  use LuftServerWeb, :controller

  alias LuftServer.Plugins
  alias LuftServer.Tuist.Scope

  def index(conn, %{"account_handle" => handle}) do
    conn = put_resp_header(conn, "cache-control", "no-store")

    with {:ok, scope} <- Scope.load(conn.assigns.session, handle),
         {:ok, plugins} <- Plugins.list(scope) do
      json(conn, %{plugins: plugins})
    else
      {:error, reason} ->
        status =
          case reason do
            :unauthorized -> :unauthorized
            :not_found -> :not_found
            _ -> :service_unavailable
          end

        conn |> put_status(status) |> json(%{code: reason})
    end
  end
end
