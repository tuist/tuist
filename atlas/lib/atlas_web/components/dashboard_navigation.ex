defmodule AtlasWeb.DashboardNavigation do
  @moduledoc """
  The dashboard's sections, shared by the sidebar and the search palette so a
  section added here appears in both.

  Entries the user's scopes do not open are left out.
  """

  use AtlasWeb, :verified_routes
  use Gettext, backend: AtlasWeb.Gettext

  @doc "The sidebar's groups, with the entries that `scopes` open."
  def groups(scopes) do
    visible(
      [
        group("sidebar-overview", gettext("Overview"), "chart_dots", nil, [
          item(gettext("Tasks"), "circle_check", ~p"/tasks"),
          item(gettext("My approvals"), "checkup_list", ~p"/approvals", id: "approvals-link"),
          item(gettext("Orbit"), "message_circle", ~p"/orbit")
        ]),
        group("sidebar-analytics", gettext("Analytics"), "chart_dots", nil, [
          item(gettext("Overview"), "chart_dots", ~p"/"),
          item(gettext("Acquisition"), "filter", ~p"/commercial/gtm/acquisition"),
          item(gettext("Website"), "world", ~p"/analytics/website", scope: "tuist_data:read"),
          item(gettext("Journeys"), "trending_up", ~p"/analytics/journeys", scope: "tuist_data:read"),
          item(gettext("MCP"), "chart_arcs", ~p"/tuist/mcp", scope: "tuist_data:read", id: "mcp-analytics-link")
        ]),
        group("sidebar-commercial", gettext("Commercial"), "briefcase", nil, [
          group("sidebar-sales", gettext("Sales"), "trending_up", ~p"/commercial/sales", [
            item(
              gettext("Accounts"),
              "building",
              ~p"/commercial/sales/accounts?#{%{"filter_lifecycle_op" => "==", "filter_lifecycle_val" => "prospect"}}"
            ),
            item(gettext("Feature interest"), "message_circle", ~p"/commercial/sales/feature-interests"),
            item(gettext("Unverified mail"), "mail", ~p"/commercial/sales/unverified-mail", scope: "accounts:read"),
            item(gettext("Licenses"), "lock", ~p"/commercial/sales/licenses", scope: "licenses:read")
          ]),
          group(
            "sidebar-finance",
            gettext("Finance"),
            "chart_donut_4",
            ~p"/commercial/finance",
            [item(gettext("Vendor costs"), "building", ~p"/commercial/finance/vendors")],
            scope: "finance:read"
          ),
          group("sidebar-gtm", gettext("GTM"), "bulb", nil, [
            item(gettext("Content"), "file_text", ~p"/commercial/gtm/content"),
            item(gettext("Outreach"), "trending_up", ~p"/commercial/gtm/outreach"),
            item(gettext("Social"), "message_circle", ~p"/commercial/gtm/social"),
            item(gettext("Publishing"), "calendar_week", ~p"/commercial/gtm/social/publishing"),
            item(gettext("Post performance"), "chart_column", ~p"/commercial/gtm/social/performance")
          ]),
          item(gettext("Support"), "message_circle", ~p"/commercial/support")
        ]),
        group("sidebar-outbound", gettext("Outbound"), "send", nil, [
          item(gettext("Email"), "mail", ~p"/outbound/email"),
          item(gettext("Postal"), "mail", ~p"/outbound/postal", scope: "letters:read")
        ]),
        group("sidebar-engineering", gettext("Engineering"), "code", nil, [
          item(gettext("Projects"), "folder", ~p"/engineering/projects"),
          item(gettext("Domains"), "list_tree", ~p"/engineering/domains"),
          item(gettext("Errors"), "alert_circle", ~p"/engineering/errors"),
          item(gettext("Postmortems"), "file_text", ~p"/engineering/postmortems"),
          item(gettext("Specs"), "schema", ~p"/engineering/specs")
        ]),
        group("sidebar-people", gettext("People"), "users", nil, [
          item(gettext("Directory"), "users", ~p"/people", id: "sidebar-people-directory"),
          item(gettext("Time off"), "calendar_week", ~p"/people/time-off", id: "sidebar-time-off")
        ]),
        group(
          "sidebar-operations",
          gettext("Operations"),
          "server",
          nil,
          [
            group("sidebar-hardware", gettext("Hardware"), "server", ~p"/operations/hardware", [
              item(gettext("Data centers"), "building", ~p"/operations/hardware/data-centers"),
              item(gettext("Insurance"), "lock", ~p"/operations/hardware/insurance", scope: "insurance:read"),
              item(gettext("Financings"), "credit_card", ~p"/operations/hardware/financings")
            ])
          ],
          scope: "assets:read"
        ),
        group(
          "sidebar-automation",
          gettext("Automation"),
          "schema",
          nil,
          [
            item(gettext("Workflows"), "schema", ~p"/automation/workflows"),
            item(gettext("Behaviors"), "devices_code", ~p"/automation/behaviors"),
            item(gettext("Executions"), "history", ~p"/automation/executions"),
            item(gettext("Schedules"), "calendar_week", ~p"/automation/schedules"),
            item(gettext("Webhooks"), "webhook", ~p"/automation/webhooks"),
            item(gettext("Approvals"), "circle_check", ~p"/automation/approvals")
          ],
          scope: "automation:read"
        ),
        group("sidebar-library", gettext("Library"), "book", nil, [
          item(gettext("Documents"), "file", ~p"/library/documents", scope: "documents:read"),
          item(gettext("Notes"), "file_text", ~p"/library/notes"),
          item(gettext("Moodboard"), "photo", ~p"/library/moodboard")
        ]),
        group(
          "sidebar-admin",
          gettext("Admin"),
          "settings",
          nil,
          [
            item(gettext("Audit"), "history", ~p"/admin/audit"),
            item(gettext("Domain security"), "world", ~p"/admin/domain-security"),
            item(gettext("Users"), "users", ~p"/admin/users"),
            item(gettext("Roles"), "lock", ~p"/admin/roles"),
            item(gettext("MCPs"), "server", ~p"/admin/mcps"),
            item(gettext("Sessions"), "message_circle", ~p"/admin/sessions"),
            item(gettext("Memory"), "search", ~p"/admin/memory"),
            item(gettext("Inference"), "lock", ~p"/admin/inference")
          ],
          scope: "admin:read"
        )
      ],
      scopes
    )
  end

  @doc """
  Every page the palette can open: the sidebar's, then the ones reached from tabs,
  page headers and the account menu.
  """
  def pages(groups, scopes) do
    Enum.flat_map(groups, &flatten(&1, [])) ++
      (scopes |> unlisted_pages() |> Enum.map(&page(&1, [&1.parent])))
  end

  @doc "The path of the entry to highlight for `current_path`: the most specific one that contains it."
  def selected_path(groups, current_path) do
    groups
    |> Enum.flat_map(&paths/1)
    |> Enum.filter(fn {kind, path} ->
      path == current_path or (kind == :item and String.starts_with?(current_path, path <> "/"))
    end)
    |> Enum.map(&elem(&1, 1))
    |> Enum.max_by(&String.length/1, fn -> nil end)
  end

  @doc "Whether the page at `current_path` belongs to `group`, so the sidebar shows it open."
  def open?(group, selected_path, current_path) do
    Enum.any?(paths(group), fn {_kind, path} -> path == selected_path end) or
      (is_binary(group.path) and String.starts_with?(current_path, group.path <> "/"))
  end

  @doc "An entry's path without the default filters its link carries."
  def pathname(%{path: path}), do: URI.parse(path).path

  defp paths(%{items: items} = group) do
    own = if group.path, do: [{:group, pathname(group)}], else: []
    own ++ Enum.flat_map(items, &paths/1)
  end

  defp paths(item), do: [{:item, pathname(item)}]

  defp unlisted_pages(scopes) do
    visible(
      [
        item(gettext("POCs"), "checkup_list", ~p"/commercial/sales/pocs",
          parent: gettext("Sales"),
          keywords: gettext("proof of concept")
        ),
        item(gettext("Channels"), "filter", ~p"/commercial/gtm/acquisition/channels", parent: gettext("Acquisition")),
        item(gettext("Inbox"), "mail", ~p"/outbound/email/inbox", parent: gettext("Email")),
        item(gettext("Outbox"), "mail", ~p"/outbound/email/outbox", parent: gettext("Email")),
        item(gettext("Settings"), "settings", ~p"/people/time-off/settings", parent: gettext("Time off")),
        item(gettext("Providers"), "server", ~p"/admin/inference/providers",
          parent: gettext("Inference"),
          scope: "admin:read"
        ),
        item(gettext("General"), "user", ~p"/settings", parent: gettext("Account settings")),
        item(gettext("AI accounts"), "lock", ~p"/settings/llm-providers", parent: gettext("Account settings")),
        item(gettext("Connections"), "server", ~p"/settings/connections", parent: gettext("Account settings")),
        item(gettext("Coding"), "brand_github", ~p"/settings/coding", parent: gettext("Account settings"))
      ],
      scopes
    )
  end

  defp flatten(%{items: items} = group, parents) do
    own = if group.path, do: [page(group, parents)], else: []
    own ++ Enum.flat_map(items, &flatten(&1, parents ++ [group.title]))
  end

  defp flatten(item, parents), do: [page(item, parents)]

  defp page(entry, parents) do
    %{
      title: entry.title,
      path: entry.path,
      icon: entry.icon,
      hierarchy: List.last(parents),
      keywords: Enum.join(parents ++ List.wrap(entry[:keywords]), " ")
    }
  end

  defp group(id, title, icon, path, items, opts \\ []) do
    %{id: id, title: title, icon: icon, path: path, items: items, scope: opts[:scope]}
  end

  defp item(title, icon, path, opts \\ []) do
    Map.merge(%{id: nil, title: title, icon: icon, path: path, scope: nil}, Map.new(opts))
  end

  defp visible(entries, scopes) do
    for entry <- entries, is_nil(entry.scope) or entry.scope in scopes do
      if entry[:items], do: %{entry | items: visible(entry.items, scopes)}, else: entry
    end
  end
end
