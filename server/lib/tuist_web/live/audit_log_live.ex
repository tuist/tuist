defmodule TuistWeb.AuditLogLive do
  @moduledoc "Who changed the account's settings (`Tuist.Accounts.Audit`)."
  use TuistWeb, :live_view
  use Noora

  import Noora.Filter
  import TuistWeb.AppComponents, only: [page_pagination: 1]

  alias Noora.Filter
  alias Tuist.Accounts.Audit
  alias Tuist.Authorization
  alias Tuist.Utilities.DateFormatter
  alias TuistWeb.Utilities.Query
  alias TuistWeb.VaultComponents

  @impl true
  def mount(_params, _uri, %{assigns: %{selected_account: account}} = socket) do
    {:ok, assign(socket, :head_title, "#{dgettext("dashboard_account", "Audit log")} · #{account.name} · Tuist")}
  end

  @impl true
  def handle_params(_params, uri, %{assigns: %{selected_account: account, current_user: user}} = socket) do
    # Here rather than in mount, since the role may change while the page is open.
    if Authorization.authorize(:audit_log_read, user, account) != :ok do
      raise TuistWeb.Errors.UnauthorizedError,
            dgettext("dashboard_account", "You are not authorized to perform this action.")
    end

    params = Query.query_params(uri)
    available_filters = filters()
    active_filters = Filter.Operations.decode_filters_from_query(params, available_filters)
    page = Query.positive_integer(params["page"])
    {events, has_next_page} = Audit.list_page(account, page, conditions(active_filters))

    {:noreply,
     assign(socket,
       events: events,
       actor_names: Audit.actor_names(events),
       page: page,
       has_next_page: has_next_page,
       uri: URI.new!("?" <> URI.encode_query(params)),
       available_filters: available_filters,
       active_filters: active_filters
     )}
  end

  @impl true
  def handle_event(event, params, %{assigns: %{selected_account: account}} = socket)
      when event in ["add_filter", "update_filter"],
      do: VaultComponents.filter_events(event, params, socket, ~p"/#{account.name}/settings/audit-log")

  defp conditions(filters) do
    for %{field: field, operator: operator, value: value} <- filters, value not in [nil, ""], do: {field, operator, value}
  end

  defp filters do
    [
      option_filter("event", :action, dgettext("dashboard_account", "Event"), actions()),
      option_filter("resource", :resource_type, dgettext("dashboard_account", "Resource"), resource_types())
    ]
  end

  defp option_filter(id, field, name, labels) do
    %Filter.Filter{
      id: id,
      field: field,
      display_name: name,
      type: :option,
      options: Enum.map(labels, &elem(&1, 0)),
      options_display_names: Map.new(labels),
      operator: :==,
      value: nil
    }
  end

  defp actions do
    [
      {"created", dgettext("dashboard_account", "Created")},
      {"registered", dgettext("dashboard_account", "Registered")},
      {"updated", dgettext("dashboard_account", "Updated")},
      {"deleted", dgettext("dashboard_account", "Deleted")},
      {"connected", dgettext("dashboard_account", "Connected")},
      {"disconnected", dgettext("dashboard_account", "Disconnected")},
      {"secret_rotated", dgettext("dashboard_account", "Signing secret rotated")},
      {"build_requested", dgettext("dashboard_account", "Build requested")}
    ]
  end

  defp resource_types do
    [
      {"vault", dgettext("dashboard_account", "Vault")},
      {"vault_secret", dgettext("dashboard_account", "Secret")},
      {"webhook_endpoint", dgettext("dashboard_account", "Webhook")},
      {"oidc_trust_policy", dgettext("dashboard_account", "Trust policy")},
      {"amp_workspace_connection", dgettext("dashboard_account", "Amp workspace")},
      {"account_image", dgettext("dashboard_account", "Image")}
    ]
  end

  # What a later release records, a rolling deploy can already show.
  defp label(labels, key), do: labels |> Map.new() |> Map.get(key, Phoenix.Naming.humanize(key))

  defp action_color("deleted"), do: "destructive"
  defp action_color(_action), do: "neutral"

  defp resource_name(%{metadata: metadata, resource_id: id}),
    do: metadata["name"] || get_in(metadata, ["after", "name"]) || metadata["workspace_id"] || id

  defp resource_description(%{resource_type: "vault_secret", metadata: %{"vault_name" => vault}}),
    do: dgettext("dashboard_account", "Secret in %{vault}", vault: vault)

  defp resource_description(%{resource_type: "vault", metadata: %{"project" => "*"}}),
    do: dgettext("dashboard_account", "Vault, all projects")

  defp resource_description(%{resource_type: "vault", metadata: %{"project" => project}}),
    do: dgettext("dashboard_account", "Vault, project %{project}", project: project)

  defp resource_description(%{resource_type: type}), do: label(resource_types(), type)

  defp actor_label(%{"type" => "user", "id" => id}, names),
    do: names[{"user", id}] || dgettext("dashboard_account", "Deleted user")

  defp actor_label(%{"type" => "project", "id" => id}, names),
    do: names[{"project", id}] || dgettext("dashboard_account", "Deleted project")

  defp actor_label(%{"type" => "account_token"} = actor, names),
    do: names[{"account_token", actor["token_id"]}] || names[{"user", actor["issued_by_user_id"]}] || "—"

  defp actor_label(%{"type" => "system"}, _names), do: "Tuist"
  defp actor_label(_actor, _names), do: "—"

  defp actor_description(%{"type" => "user"}), do: dgettext("dashboard_account", "User")
  defp actor_description(%{"type" => "project"}), do: dgettext("dashboard_account", "Project token")

  defp actor_description(%{"connection" => %{"type" => "oauth_grant"}}),
    do: dgettext("dashboard_account", "Connected app")

  defp actor_description(%{"connection" => _}), do: dgettext("dashboard_account", "Agent")
  defp actor_description(%{"workload_subject" => _}), do: dgettext("dashboard_account", "Agent")
  defp actor_description(%{"type" => "account_token"}), do: dgettext("dashboard_account", "Account token")
  defp actor_description(_actor), do: dgettext("dashboard_account", "Automatic")

  @impl true
  def render(assigns) do
    ~H"""
    <div id="account-audit-log">
      <h1 data-part="title">{dgettext("dashboard_account", "Settings")}</h1>
      <TuistWeb.AppLayoutComponents.settings_tab_menu
        selected_account={@selected_account}
        current_path={@current_path}
        current_user={@current_user}
      />

      <.card_section data-part="audit-log-card">
        <div data-part="header">
          <span data-part="title">{dgettext("dashboard_account", "Audit log")}</span>
          <span data-part="subtitle">
            {dgettext(
              "dashboard_account",
              "Who changed the account's vaults, webhooks, trust policies, images and Amp connections, newest first."
            )}
          </span>
        </div>
        <div data-part="audit-log-table">
          <div data-part="filters">
            <.filter_dropdown
              id="audit-log-filter-dropdown"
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
          <.table id="audit-log-table" rows={@events}>
            <:col :let={event} label={dgettext("dashboard_account", "Event")}>
              <.badge_cell
                label={label(actions(), event.action)}
                color={action_color(event.action)}
                style="light-fill"
              />
            </:col>
            <:col :let={event} label={dgettext("dashboard_account", "Resource")}>
              <.text_and_description_cell
                label={resource_name(event)}
                description={resource_description(event)}
              />
            </:col>
            <:col :let={event} label={dgettext("dashboard_account", "By")}>
              <.text_and_description_cell
                label={actor_label(event.actor, @actor_names)}
                description={actor_description(event.actor)}
              />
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
                  dgettext("dashboard_account", "Changes to the account's settings show up here.")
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
            id="audit-log-pagination"
            page={@page}
            has_next_page={@has_next_page}
            page_patch={&"?#{Query.put(@uri.query, "page", to_string(&1))}"}
          />
        </div>
      </.card_section>
    </div>
    """
  end
end
