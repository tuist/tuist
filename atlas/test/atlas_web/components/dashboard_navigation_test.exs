defmodule AtlasWeb.DashboardNavigationTest do
  use ExUnit.Case, async: true

  alias Atlas.Authorization
  alias AtlasWeb.DashboardNavigation
  alias AtlasWeb.Router

  # The sidebar and the search palette both read this catalog, so an entry with the
  # wrong scope shows a page that bounces the person who opens it.
  test "lists a page exactly when its route opens for the scopes held" do
    all = pages(Authorization.all_scopes())

    for page <- all do
      scope = route_scope(page.path)
      assert page in pages(held(scope)), "#{page.path} is hidden from someone holding #{inspect(scope)}"
      if scope, do: refute(page in pages(Authorization.all_scopes() -- held(scope)), "#{page.path} needs #{scope}")
    end

    assert Enum.uniq_by(all, & &1.path) == all
  end

  test "highlights the most specific entry and opens its group" do
    groups = DashboardNavigation.groups(Authorization.all_scopes())
    sales = groups |> Enum.flat_map(& &1.items) |> Enum.find(&(&1.id == "sidebar-sales"))

    for {path, selected} <- [
          {"/", "/"},
          {"/commercial/gtm/social/123", "/commercial/gtm/social"},
          {"/commercial/gtm/social/publishing/new", "/commercial/gtm/social/publishing"},
          {"/commercial/sales/accounts/123", "/commercial/sales/accounts"},
          {"/people/time-off/settings", "/people/time-off"},
          {"/commercial/sales/pocs", nil}
        ] do
      assert DashboardNavigation.selected_path(groups, path) == selected
    end

    assert DashboardNavigation.open?(sales, nil, "/commercial/sales/pocs")
    assert DashboardNavigation.open?(sales, "/commercial/sales/accounts", "/commercial/sales/accounts/123")
    refute DashboardNavigation.open?(sales, "/tasks", "/tasks")
  end

  defp pages(scopes), do: scopes |> DashboardNavigation.groups() |> DashboardNavigation.pages(scopes)

  # The operations group also needs `assets:read`, which every hardware page but insurance requires.
  defp held("insurance:read"), do: ["insurance:read", "assets:read"]
  defp held(scope), do: List.wrap(scope)

  defp route_scope(path) do
    %{phoenix_live_view: {_view, _action, _opts, %{extra: %{on_mount: hooks}}}} =
      Phoenix.Router.route_info(Router, "GET", URI.parse(path).path, "localhost")

    Enum.find_value(hooks, fn
      %{id: {AtlasWeb.LayoutLive, {:scope, scope}}} -> scope
      _hook -> nil
    end)
  end
end
