defmodule AtlasWeb.Admin.DomainSecurityLiveTest do
  use AtlasWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias Atlas.DomainSecurity

  # Modal forms are portaled, so their events go through `render_hook`.
  @params %{
    "name" => "Example.dev",
    "profile" => "parked",
    "auto_renew" => "false",
    "expires" => "2030-01-02",
    "selectors" => "one, two",
    "dispute" => "Case 1",
    "enabled" => "true"
  }

  test "adds a domain once and edits it without losing the manual registrar fields", %{conn: conn} do
    {conn, _} = log_in_user(conn, %{role: :executive})
    {:ok, view, _} = live(conn, ~p"/admin/domain-security")

    render_hook(view, "save", %{"monitor" => @params})
    assert [domain] = DomainSecurity.list()
    assert %{name: "example.dev", auto_renew: false, expires: ~D[2030-01-02], selectors: ["one", "two"]} = domain
    assert_redirect(view, ~p"/admin/domain-security/#{domain.id}")

    {:ok, view, _} = live(conn, ~p"/admin/domain-security")
    assert render_hook(view, "save", %{"monitor" => %{@params | "dispute" => ""}}) =~ "is already monitored"
    assert [%{dispute: "Case 1"}] = DomainSecurity.list()

    {:ok, view, _} = live(conn, ~p"/admin/domain-security/#{domain.id}")
    edited = @params |> Map.delete("name") |> Map.put("auto_renew", "unknown")
    render_hook(view, "save", %{"monitor" => edited})
    assert has_element?(view, "#flash-info", "Monitor updated.")
    assert has_element?(view, "h1", "example.dev")
    assert [%{auto_renew: nil, dispute: "Case 1", selectors: ["one", "two"]}] = DomainSecurity.list()
  end

  test "filters and searches the portfolio", %{conn: conn} do
    {conn, _} = log_in_user(conn, %{scopes: ["admin:read"]})
    {:ok, parked} = DomainSecurity.save(%{"name" => "parked.dev", "profile" => "parked"})
    {:ok, watched} = DomainSecurity.save(%{"name" => "watched.dev", "profile" => "watch"})

    {:ok, view, _} = live(conn, ~p"/admin/domain-security?filter_profile_op===&filter_profile_val=watch")
    assert has_element?(view, "#domain-#{watched.id}")
    refute has_element?(view, "#domain-#{parked.id}")

    {:ok, view, _} = live(conn, ~p"/admin/domain-security")
    view |> form("#domain-security-search-form", search: %{query: "parked"}) |> render_change()
    assert has_element?(view, "#domain-#{parked.id}")
    refute has_element?(view, "#domain-#{watched.id}")
  end

  test "sorts the portfolio from the headers and keeps the search", %{conn: conn} do
    {conn, _} = log_in_user(conn, %{scopes: ["admin:read"]})

    for {name, profile} <- [{"b.dev", "mail"}, {"a.dev", "watch"}, {"c.dev", "parked"}, {"other.com", "web"}],
        do: {:ok, _} = DomainSecurity.save(%{"name" => name, "profile" => profile})

    {:ok, view, _} = live(conn, ~p"/admin/domain-security?q=.dev")
    assert shown(view) == ~w(a.dev b.dev c.dev)

    view |> element("#domain-security-table th a", "Domain") |> render_click()
    assert shown(view) == ~w(c.dev b.dev a.dev)

    view |> element("#domain-security-table th a", "Profile") |> render_click()
    assert shown(view) == ~w(b.dev c.dev a.dev)

    view |> element("#domain-security-table th a", "Profile") |> render_click()
    assert shown(view) == ~w(a.dev c.dev b.dev)
  end

  defp shown(view) do
    html = view |> element("#domain-security-table") |> render()
    for [_, name] <- Regex.scan(~r/>\s*([a-z]+\.(?:dev|com))\s*</, html), do: name
  end

  test "read-only admin cannot submit a forged watch event", %{conn: conn} do
    {conn, _} = log_in_user(conn, %{scopes: ["admin:read"]})
    {:ok, view, _} = live(conn, ~p"/admin/domain-security")
    refute has_element?(view, "#monitor-modal")
    render_hook(view, "watch", %{"watch" => %{"brand" => "example"}})
    assert DomainSecurity.list() == []
  end
end
