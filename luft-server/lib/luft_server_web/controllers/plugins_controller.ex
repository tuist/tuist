defmodule LuftServerWeb.PluginsController do
  use LuftServerWeb, :controller

  alias LuftServer.Plugins
  alias LuftServer.Plugins.Live
  alias LuftServer.Tuist.Scope

  def index(conn, params) do
    respond(conn, params, fn scope ->
      with {:ok, plugins} <- Plugins.list(scope), do: {:ok, %{plugins: plugins}}
    end)
  end

  def show(conn, params), do: respond(conn, params, &Live.open(&1, params["id"]))

  def query(conn, params) do
    options = Map.take(params, ~w(where search sort offset limit))
    respond(conn, params, &Live.query(&1, params["id"], params["collection"], options))
  end

  def act(conn, params) do
    respond(
      conn,
      params,
      &Live.act(
        &1,
        params["id"],
        params["action"],
        params["request_id"],
        params["input"] || %{},
        params["version"]
      )
    )
  end

  defp respond(conn, %{"account_handle" => handle}, fun) do
    conn = put_resp_header(conn, "cache-control", "no-store")

    with {:ok, scope} <- Scope.load(conn.assigns.session, handle),
         {:ok, result} <- fun.(scope) do
      json(conn, result)
    else
      {:error, {:invalid, message}} ->
        conn |> put_status(:unprocessable_entity) |> json(%{code: :invalid, message: message})

      {:error, reason} ->
        conn |> put_status(status(reason)) |> json(%{code: reason})
    end
  end

  defp status(:unauthorized), do: :unauthorized
  defp status(:forbidden), do: :forbidden
  defp status(:not_found), do: :not_found
  defp status(:revision_conflict), do: :conflict
  defp status(:busy), do: :too_many_requests
  defp status(_), do: :service_unavailable
end
