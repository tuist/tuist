defmodule AtlasWeb.DashboardSearchController do
  use AtlasWeb, :controller

  alias Atlas.DashboardSearch
  alias Atlas.Users.User

  def search(%{assigns: %{current_user: %User{} = user}} = conn, params) do
    conn = put_resp_header(conn, "cache-control", "private, no-store")

    case DashboardSearch.search(user, params["query"]) do
      {:ok, result} ->
        json(conn, result)

      {:error, :invalid_query} ->
        conn
        |> put_status(:unprocessable_entity)
        |> json(%{
          error: gettext("That search is not available. Use one filter with a suggested type, such as is:task.")
        })
    end
  end

  def search(conn, _params), do: conn |> put_status(:unauthorized) |> json(%{error: gettext("Sign in to search.")})
end
