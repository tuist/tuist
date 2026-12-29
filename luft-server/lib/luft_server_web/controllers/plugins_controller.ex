defmodule LuftServerWeb.PluginsController do
  use LuftServerWeb, :controller

  alias LuftServer.Plugins
  alias LuftServer.Plugins.Events
  alias LuftServer.Plugins.Live
  alias LuftServer.Tuist.Scope

  # Every open client polls this for its sidebar, so only the rest is logged.
  def index(conn, params) do
    respond(conn, params, nil, fn scope ->
      with {:ok, plugins} <- Plugins.list(scope), do: {:ok, %{plugins: plugins}}
    end)
  end

  def show(conn, params), do: respond(conn, params, :open, &Live.open(&1, params["id"]))

  def query(conn, params) do
    options = Map.take(params, ~w(where search sort offset limit))
    respond(conn, params, :query, &Live.query(&1, params["id"], params["collection"], options))
  end

  def act(conn, params) do
    respond(
      conn,
      params,
      :act,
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

  defp respond(conn, %{"account_handle" => handle} = params, event, fun) do
    conn = put_resp_header(conn, "cache-control", "no-store")
    scope = Scope.load(conn.assigns.session, handle)
    result = with {:ok, scope} <- scope, do: fun.(scope)
    if event, do: log(event, result, scope, conn.assigns.session, params)

    case result do
      {:ok, result} ->
        json(conn, result)

      {:error, {:invalid, message}} ->
        conn |> put_status(:unprocessable_entity) |> json(%{code: :invalid, message: message})

      {:error, reason} ->
        conn |> put_status(status(reason)) |> json(%{code: reason})
    end
  end

  defp log(event, result, scope, session, params) do
    Events.log(event, result, scope,
      user_sub: session.user_sub,
      session_id: session.id,
      account: params["account_handle"],
      plugin: params["id"],
      plugin_collection: params["collection"],
      plugin_action: params["action"]
    )
  end

  defp status(:unauthorized), do: :unauthorized
  defp status(:forbidden), do: :forbidden
  defp status(:not_found), do: :not_found
  defp status(:revision_conflict), do: :conflict
  defp status(:busy), do: :too_many_requests
  defp status(_), do: :service_unavailable
end
