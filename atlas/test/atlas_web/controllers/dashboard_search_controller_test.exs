defmodule AtlasWeb.DashboardSearchControllerTest do
  use AtlasWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias Atlas.Repo
  alias Atlas.Tasks.Task

  test "returns uncached results to a signed-in user", %{conn: conn} do
    {conn, user} = log_in_user(conn)
    title = "Renew certificate #{System.unique_integer([:positive])}"
    task = Repo.insert!(%Task{title: title, assignee_id: user.id})

    conn = post(conn, ~p"/dashboard-search", %{query: title})

    assert %{"results" => [result], "unavailable" => []} = json_response(conn, 200)
    assert result["id"] == task.id
    assert result["subtitle"] == user.name
    assert get_resp_header(conn, "cache-control") == ["private, no-store"]
  end

  test "explains an unavailable filter and refuses signed-out requests", %{conn: conn} do
    {signed_in, _user} = log_in_user(conn)

    assert %{"error" => error} = signed_in |> post(~p"/dashboard-search", %{query: "is:document"}) |> json_response(422)
    assert error =~ "filter"
    assert conn |> post(~p"/dashboard-search", %{query: "x"}) |> json_response(401)
  end

  test "the dashboard and account settings offer search for what the user can open", %{conn: conn} do
    {conn, _user} = log_in_user(conn, %{scopes: ["documents:read"]})

    for path <- [~p"/tasks", ~p"/settings"] do
      {:ok, view, html} = live(conn, path)
      assert has_element?(view, ".noora-sidebar button.dashboard-search-trigger", "Search")
      [palette] = html |> LazyHTML.from_document() |> LazyHTML.query("#dashboard-search") |> Enum.to_list()
      paths = palette |> LazyHTML.attribute("data-pages") |> hd() |> JSON.decode!() |> Enum.map(& &1["path"])
      types = palette |> LazyHTML.attribute("data-types") |> hd() |> JSON.decode!()

      assert "/library/documents" in paths and "document" in types
      refute "/admin/audit" in paths or "memory" in types
    end
  end
end
