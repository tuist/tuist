defmodule TuistWeb.VaultComponents do
  @moduledoc "What the list of an account's vaults and the page of one share: the log and the names of connections."
  use TuistWeb, :html
  use Noora

  import Noora.Filter
  import Phoenix.LiveView, only: [push_event: 3, push_patch: 2]
  import TuistWeb.AppComponents, only: [page_pagination: 1]

  alias Noora.Filter
  alias Tuist.Accounts.Account
  alias Tuist.Secrets
  alias Tuist.Secrets.Event
  alias Tuist.Utilities.DateFormatter
  alias TuistWeb.Utilities.Query

  @doc "Loads the log for the page's filter and page number. `opts` limit it, as in `Tuist.Secrets.list_events/2`."
  def assign_events(%{assigns: %{selected_account: account}} = socket, uri, opts \\ []) do
    params = Query.query_params(uri)
    available_filters = event_filters()
    active_filters = Filter.Operations.decode_filters_from_query(params, available_filters)
    page = Query.positive_integer(params["page"])
    {events, next} = Secrets.list_events(account, [type: filtered_types(active_filters), page: page] ++ opts)

    assign(socket,
      events: events,
      page: page,
      has_next_page: next != nil,
      uri: URI.new!("?" <> URI.encode_query(params)),
      available_filters: available_filters,
      active_filters: active_filters
    )
  end

  @doc "Handles what the log's filter sends the page at `path`."
  def filter_events("add_filter", %{"value" => id}, socket, path) do
    params = id |> Filter.Operations.add_filter_to_query(socket) |> Map.delete("page")

    {:noreply,
     socket
     |> push_patch(to: path <> "?" <> URI.encode_query(params))
     |> push_event("open-dropdown", %{id: "filter-#{id}-value-dropdown"})
     |> push_event("open-popover", %{id: "filter-#{id}-value-popover"})}
  end

  def filter_events("update_filter", params, socket, path) do
    params = params |> Filter.Operations.update_filters_in_query(socket) |> Map.delete("page")

    {:noreply,
     socket
     |> push_patch(to: path <> "?" <> URI.encode_query(params))
     |> push_event("close-dropdown", %{all: true})
     |> push_event("close-popover", %{all: true})}
  end

  defp filtered_types(active_filters) do
    case active_filters do
      [%{value: value}] when value in [nil, ""] -> nil
      [%{operator: :!=, value: value}] -> Event.types() -- [value]
      [%{value: value}] -> value
      [] -> nil
    end
  end

  defp event_filters do
    [
      %Filter.Filter{
        id: "type",
        field: "type",
        display_name: dgettext("dashboard_account", "Event"),
        type: :option,
        options: Event.types(),
        options_display_names: Map.new(Event.types(), &{&1, type_label(&1)}),
        operator: :==,
        value: nil
      }
    ]
  end

  attr :account, Account, required: true
  attr :events, :list, required: true
  attr :page, :integer, required: true
  attr :has_next_page, :boolean, required: true
  attr :uri, URI, required: true
  attr :available_filters, :list, required: true
  attr :active_filters, :list, required: true
  attr :show_vault, :boolean, default: false, doc: "Whether to name the vault of each entry."

  def vault_events_table(assigns) do
    ~H"""
    <div data-part="filters">
      <.filter_dropdown
        id="vault-events-filter-dropdown"
        label={dgettext("dashboard_account", "Filter")}
        all_used_label={dgettext("dashboard_account", "All filters in use")}
        available_filters={@available_filters}
        active_filters={@active_filters}
      />
    </div>
    <div :if={Enum.any?(@active_filters)} data-part="active-filters">
      <.active_filter :for={filter <- @active_filters} filter={filter} />
      <.clear_filters
        active_filters={@active_filters}
        label={dgettext("dashboard_account", "Clear filters")}
      />
    </div>
    <.table
      id="vault-events-table"
      rows={@events}
      row_navigate={&job_path(@account, &1)}
    >
      <:col :let={event} label={dgettext("dashboard_account", "Event")}>
        <.badge_cell
          label={type_label(event.type)}
          color={type_color(event.type)}
          style="light-fill"
        />
      </:col>
      <:col :let={event} :if={@show_vault} label={dgettext("dashboard_account", "Vault")}>
        <.text_cell label={event.vault_name} />
      </:col>
      <:col :let={event} label={dgettext("dashboard_account", "Secret")}>
        <.text_cell label={event.secret_name || "—"} />
      </:col>
      <:col :let={event} label={dgettext("dashboard_account", "Connection")}>
        <.text_and_description_cell
          :if={event.feature}
          label={
            target_label(if event.feature == "workflows", do: event.repository, else: event.project)
          }
          description={feature_label(event.feature)}
        />
        <.text_cell :if={!event.feature} label="—" />
      </:col>
      <:col :let={event} label={dgettext("dashboard_account", "By")}>
        <.text_and_description_cell
          :if={source_label(event.source)}
          label={actor_label(event)}
          description={source_label(event.source)}
        />
        <.text_cell :if={!source_label(event.source)} label={actor_label(event)} />
      </:col>
      <:col :let={event} label={dgettext("dashboard_account", "Time")}>
        <.text_cell
          label={DateFormatter.from_now(event.inserted_at)}
          title={Calendar.strftime(event.inserted_at, "%Y-%m-%d %H:%M:%S UTC")}
        />
      </:col>
      <:empty_state>
        <.table_empty_state
          :if={@active_filters == []}
          title={dgettext("dashboard_account", "No activity yet")}
          subtitle={
            dgettext(
              "dashboard_account",
              "Changes to vaults and the jobs that receive their secrets show up here."
            )
          }
        />
        <.table_empty_state
          :if={@active_filters != []}
          title={dgettext("dashboard_account", "No events found")}
          subtitle={dgettext("dashboard_account", "Try changing or clearing your filters.")}
        />
      </:empty_state>
    </.table>
    <.page_pagination
      id="vault-events-pagination"
      page={@page}
      has_next_page={@has_next_page}
      page_patch={&"?#{Query.put(@uri.query, "page", to_string(&1))}"}
    />
    """
  end

  def last_used_label(nil), do: dgettext("dashboard_account", "Never")
  def last_used_label(%DateTime{} = at), do: DateFormatter.from_now(at)

  # An API job is its own workflow run (`Tuist.Runners.APIJobs`).
  defp job_path(account, %Event{workflow_job_id: id}) when is_integer(id),
    do: ~p"/#{account.name}/runners/runs/#{id}/jobs/#{id}"

  defp job_path(_account, _event), do: nil

  defp type_label("vault_created"), do: dgettext("dashboard_account", "Vault created")
  defp type_label("vault_deleted"), do: dgettext("dashboard_account", "Vault deleted")
  defp type_label("connected"), do: dgettext("dashboard_account", "Connected")
  defp type_label("disconnected"), do: dgettext("dashboard_account", "Disconnected")
  defp type_label("secret_created"), do: dgettext("dashboard_account", "Secret added")
  defp type_label("value_changed"), do: dgettext("dashboard_account", "Value changed")
  defp type_label("secret_deleted"), do: dgettext("dashboard_account", "Secret deleted")
  defp type_label("delivered"), do: dgettext("dashboard_account", "Received")
  defp type_label("refused"), do: dgettext("dashboard_account", "Refused")

  defp type_color("delivered"), do: "success"
  defp type_color("refused"), do: "warning"
  defp type_color(type) when type in ~w(vault_deleted secret_deleted), do: "destructive"
  defp type_color(_type), do: "neutral"

  defp actor_label(event), do: Secrets.user_name(event) || event.token_name || "—"

  defp source_label("dashboard"), do: dgettext("dashboard_account", "Dashboard")
  defp source_label("cli"), do: "CLI"
  defp source_label("api"), do: "API"
  defp source_label("mcp"), do: "MCP"
  defp source_label("system"), do: "Tuist"
  defp source_label(_source), do: nil

  @doc "What a connection names (`Tuist.Secrets.connection_target/1`)."
  def target_label("*"), do: dgettext("dashboard_account", "All projects")
  def target_label(target), do: target

  def feature_label("remote_builds"), do: dgettext("dashboard_account", "Remote builds")
  def feature_label("workflows"), do: dgettext("dashboard_account", "Workflows")
end
