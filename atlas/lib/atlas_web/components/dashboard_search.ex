defmodule AtlasWeb.DashboardSearch do
  @moduledoc """
  The search palette and the buttons that open it, adapted from Tuist's
  `TuistWeb.Components.DashboardSearch` so both dashboards search alike.

  The `DashboardSearch` hook matches pages in the browser and asks
  `AtlasWeb.DashboardSearchController` for records.
  """

  use AtlasWeb, :html
  use Noora

  import AtlasWeb.CoreComponents, only: []

  alias Phoenix.LiveView.JS

  @doc "The search button at the top of a sidebar."
  def trigger(assigns) do
    ~H"""
    <button
      type="button"
      class="dashboard-search-trigger"
      phx-click={JS.dispatch("dashboard-search:open")}
      aria-label={gettext("Search Atlas")}
      aria-haspopup="dialog"
      aria-controls="dashboard-search-dialog"
    >
      <.search />
      <span>{gettext("Search")}</span>
      <kbd data-search-shortcut>⌘ K</kbd>
    </button>
    """
  end

  @doc "The icon button for narrow screens, where the sidebar is not in view."
  def compact_trigger(assigns) do
    ~H"""
    <button
      type="button"
      class="dashboard-search-trigger"
      data-compact
      phx-click={JS.dispatch("dashboard-search:open")}
      aria-label={gettext("Search Atlas")}
      aria-haspopup="dialog"
      aria-controls="dashboard-search-dialog"
    >
      <.search />
    </button>
    """
  end

  attr :user, :map, required: true
  attr :pages, :list, required: true, doc: "The pages from `AtlasWeb.DashboardNavigation.pages/2`."
  attr :types, :list, required: true, doc: "The record types the user can search."

  def palette(assigns) do
    assigns =
      assign(assigns,
        labels: Map.new(assigns.types, &{&1, type_label(&1)}),
        icons: assigns.pages |> Enum.map(& &1.icon) |> Enum.uniq()
      )

    ~H"""
    <div
      id="dashboard-search"
      phx-hook="DashboardSearch"
      data-endpoint={~p"/dashboard-search"}
      data-recent-key={"atlas:dashboard-pages:#{@user.id}"}
      data-documentation={~p"/docs"}
      data-pages={JSON.encode!(@pages)}
      data-types={JSON.encode!(@types)}
      data-labels={
        JSON.encode!(
          Map.merge(@labels, %{
            page: gettext("Pages"),
            recent: gettext("Recent"),
            help: gettext("Help"),
            filter: gettext("Suggested filters"),
            filter_description: gettext("Type of result"),
            loading: gettext("Searching…"),
            empty: gettext("No results."),
            empty_title: gettext("No results for “%{query}”", query: "%{query}"),
            unavailable: gettext("Some results are unavailable. You can still navigate to pages."),
            documentation: gettext("Documentation")
          })
        )
      }
    >
      <template :for={icon <- @icons} data-icon={icon}><.icon name={icon} /></template>
      <template :for={type <- @types} data-icon={"type-#{type}"}>
        <.icon name={type_icon(type)} />
      </template>
      <template data-icon="type-help"><.book /></template>
      <template data-icon="type-filter"><.filter /></template>
      <%!-- Tabler corner-down-left, which Noora does not ship. --%>
      <template data-enter-icon>
        <svg
          viewBox="0 0 24 24"
          fill="none"
          stroke="currentColor"
          stroke-width="1.5"
          stroke-linecap="round"
          stroke-linejoin="round"
        >
          <path d="M18 6v6a3 3 0 0 1 -3 3h-10l4 -4m0 8l-4 -4" />
        </svg>
      </template>
      <dialog id="dashboard-search-dialog" aria-label={gettext("Search Atlas")} phx-update="ignore">
        <div data-part="search-row">
          <.search />
          <input
            id="dashboard-search-input"
            type="search"
            role="combobox"
            aria-expanded="true"
            aria-autocomplete="list"
            aria-controls="dashboard-search-results"
            aria-label={gettext("Search Atlas")}
            placeholder={gettext("Search accounts, tasks, notes, and pages…")}
            autocomplete="off"
            maxlength="160"
          />
          <button type="button" data-close aria-label={gettext("Close search")}>
            <.close />
          </button>
        </div>
        <p data-part="search-validation" role="alert" hidden></p>
        <p data-part="search-status" role="status" aria-live="polite"></p>
        <div id="dashboard-search-results" role="listbox" aria-label={gettext("Search results")}>
        </div>
        <div data-part="search-empty" aria-hidden="true" hidden>
          <.table_empty_state
            icon="search"
            title={gettext("No results")}
            subtitle={
              gettext("Search matches names, not contents. Narrow it with a filter like is:task.")
            }
          />
        </div>
        <div data-part="search-error" hidden>
          <span role="status" aria-live="polite"></span>
          <button type="button" data-retry>{gettext("Retry")}</button>
        </div>
        <footer>
          <span><kbd>↑</kbd><kbd>↓</kbd> {gettext("Navigate")}</span>
          <span><kbd>esc</kbd> {gettext("to close")}</span>
        </footer>
      </dialog>
    </div>
    """
  end

  defp type_label("account"), do: gettext("Accounts")
  defp type_label("contact"), do: gettext("Contacts")
  defp type_label("task"), do: gettext("Tasks")
  defp type_label("thread"), do: gettext("Orbit")
  defp type_label("poc"), do: gettext("POCs")
  defp type_label("feature-interest"), do: gettext("Feature interest")
  defp type_label("license"), do: gettext("Licenses")
  defp type_label("transaction"), do: gettext("Transactions")
  defp type_label("support"), do: gettext("Support")
  defp type_label("content"), do: gettext("Content")
  defp type_label("social"), do: gettext("Social")
  defp type_label("publication"), do: gettext("Publishing")
  defp type_label("audience"), do: gettext("Audiences")
  defp type_label("letter"), do: gettext("Postal")
  defp type_label("project"), do: gettext("Projects")
  defp type_label("domain"), do: gettext("Domains")
  defp type_label("error"), do: gettext("Errors")
  defp type_label("postmortem"), do: gettext("Postmortems")
  defp type_label("spec"), do: gettext("Specs")
  defp type_label("person"), do: gettext("People")
  defp type_label("hardware"), do: gettext("Hardware")
  defp type_label("data-center"), do: gettext("Data centers")
  defp type_label("financing"), do: gettext("Financings")
  defp type_label("insurance"), do: gettext("Insurance")
  defp type_label("document"), do: gettext("Documents")
  defp type_label("note"), do: gettext("Notes")
  defp type_label("moodboard"), do: gettext("Moodboard")
  defp type_label("workflow"), do: gettext("Workflows")
  defp type_label("behavior"), do: gettext("Behaviors")
  defp type_label("schedule"), do: gettext("Schedules")
  defp type_label("webhook"), do: gettext("Webhooks")
  defp type_label("domain-security"), do: gettext("Domain security")
  defp type_label("role"), do: gettext("Roles")
  defp type_label("session"), do: gettext("Sessions")
  defp type_label("memory"), do: gettext("Memory")
  defp type_label("inference-profile"), do: gettext("Inference")

  # The icon each type's section has in the sidebar.
  defp type_icon(type) when type in ~w(account data-center), do: "building"
  defp type_icon(type) when type in ~w(contact person), do: "users"
  defp type_icon("task"), do: "circle_check"
  defp type_icon(type) when type in ~w(thread feature-interest support social session), do: "message_circle"
  defp type_icon("poc"), do: "checkup_list"
  defp type_icon(type) when type in ~w(license insurance role inference-profile), do: "lock"
  defp type_icon("transaction"), do: "chart_donut_4"
  defp type_icon(type) when type in ~w(content note postmortem), do: "file_text"
  defp type_icon(type) when type in ~w(publication schedule), do: "calendar_week"
  defp type_icon(type) when type in ~w(audience letter), do: "mail"
  defp type_icon("project"), do: "folder"
  defp type_icon("domain"), do: "list_tree"
  defp type_icon("error"), do: "alert_circle"
  defp type_icon(type) when type in ~w(spec workflow), do: "schema"
  defp type_icon("hardware"), do: "server"
  defp type_icon("financing"), do: "credit_card"
  defp type_icon("document"), do: "file"
  defp type_icon("moodboard"), do: "photo"
  defp type_icon("behavior"), do: "devices_code"
  defp type_icon("webhook"), do: "webhook"
  defp type_icon("domain-security"), do: "world"
  defp type_icon("memory"), do: "search"
end
