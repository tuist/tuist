defmodule AtlasWeb.Admin.DomainSecurityLive do
  use AtlasWeb, :live_view
  use Noora

  import AtlasWeb.CodeBlock
  import AtlasWeb.CoreComponents, only: []
  import Noora.Filter

  alias Atlas.DomainSecurity
  alias Atlas.DomainSecurity.Monitor
  alias Atlas.Users
  alias AtlasWeb.Utilities.Query
  alias Noora.Filter

  @profiles ~w(parked mail web watch)
  @statuses ~w(review clear pending paused)
  @sort_fields ~w(name profile status findings checked)

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, gettext("Domain security"))
     |> assign(:can_manage?, Users.admin?(socket.assigns.current_user))
     |> assign(:available_filters, define_filters())
     |> assign(:domain, nil)
     |> assign_form()}
  end

  @impl true
  def handle_params(params, uri, socket) do
    {:noreply,
     socket
     |> assign(:uri, URI.parse("?" <> URI.encode_query(Query.query_params(uri))))
     |> apply_action(socket.assigns.live_action, params)}
  end

  defp apply_action(socket, :index, params) do
    query = Query.present_string(params["q"]) || ""
    active_filters = Filter.Operations.decode_filters_from_query(params, socket.assigns.available_filters)
    sort_by = if params["sort-by"] in @sort_fields, do: params["sort-by"], else: "name"
    sort_order = if params["sort-order"] in ~w(asc desc), do: params["sort-order"], else: default_sort_order(sort_by)

    socket
    |> assign(sort_by: sort_by, sort_order: sort_order)
    |> assign(:active_filters, active_filters)
    |> assign(:query, query)
    |> assign(:search_form, to_form(%{"query" => query}, as: :search))
    |> load_domains()
  end

  defp apply_action(socket, :show, %{"id" => id} = params) do
    case DomainSecurity.get(id) do
      %Monitor{} = domain ->
        {history, meta} = DomainSecurity.history(domain.id, Query.parse_page(params["page"]))

        socket
        |> assign(:page_title, domain.name)
        |> assign(:domain, domain)
        |> assign(:history, history)
        |> assign(:history_meta, meta)
        |> assign_form()

      nil ->
        socket
        |> put_flash(:error, gettext("Domain not found."))
        |> push_navigate(to: ~p"/admin/domain-security")
    end
  end

  defp load_domains(socket) do
    domains = DomainSecurity.list()
    search = String.downcase(socket.assigns.query)

    visible =
      domains
      |> Enum.filter(fn domain ->
        String.contains?(domain.name, search) and
          Enum.all?(socket.assigns.active_filters, &matches_filter?(domain, &1))
      end)
      |> Enum.sort_by(& &1.name)
      |> Enum.sort_by(
        &sort_value(&1, socket.assigns.sort_by),
        if(socket.assigns.sort_order == "asc", do: :asc, else: :desc)
      )

    assign(socket,
      domains: visible,
      portfolio_empty?: domains == [],
      review_count: Enum.count(visible, &(status(&1) == "review"))
    )
  end

  @impl true
  def handle_event("search", %{"search" => %{"query" => query}}, socket) do
    params =
      socket
      |> current_query_params()
      |> Map.delete("q")
      |> Query.put_present("q", Query.present_string(query))

    {:noreply, push_patch(socket, to: ~p"/admin/domain-security?#{params}", replace: true)}
  end

  def handle_event("add_filter", %{"value" => filter_id}, socket) do
    params = Filter.Operations.add_filter_to_query(filter_id, socket, current_query_params(socket))

    {:noreply,
     socket
     |> push_patch(to: ~p"/admin/domain-security?#{params}")
     |> push_event("open-dropdown", %{id: "filter-#{filter_id}-value-dropdown"})
     |> push_event("open-popover", %{id: "filter-#{filter_id}-value-popover"})}
  end

  def handle_event("update_filter", params, socket) do
    params = Filter.Operations.update_filters_in_query(params, socket, current_query_params(socket))

    {:noreply,
     socket
     |> push_patch(to: ~p"/admin/domain-security?#{params}")
     |> push_event("close-dropdown", %{id: "all", all: true})
     |> push_event("close-popover", %{id: "all", all: true})}
  end

  def handle_event("validate", %{"monitor" => params}, socket) do
    changeset = DomainSecurity.change(socket.assigns.domain || %Monitor{}, monitor_attrs(params))
    {:noreply, assign_form(socket, Map.put(changeset, :action, :validate))}
  end

  def handle_event("save", %{"monitor" => params}, %{assigns: %{domain: nil}} = socket) do
    case DomainSecurity.create(monitor_attrs(params)) do
      {:ok, domain} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("Domain added."))
         |> push_event("close-modal", %{id: "monitor-modal"})
         |> push_navigate(to: ~p"/admin/domain-security/#{domain.id}")}

      {:error, changeset} ->
        {:noreply, assign_form(socket, changeset)}
    end
  end

  def handle_event("save", %{"monitor" => params}, %{assigns: %{domain: domain}} = socket) do
    params
    |> monitor_attrs()
    |> Map.put("name", domain.name)
    |> DomainSecurity.save()
    |> case do
      {:ok, domain} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("Monitor updated."))
         |> assign(:domain, domain)
         |> assign_form()
         |> push_event("close-modal", %{id: "monitor-modal"})}

      {:error, changeset} ->
        {:noreply, assign_form(socket, changeset)}
    end
  end

  def handle_event("close_monitor_modal", _params, socket) do
    {:noreply, socket |> assign_form() |> push_event("close-modal", %{id: "monitor-modal"})}
  end

  def handle_event("watch", %{"watch" => %{"brand" => brand}}, socket) do
    case DomainSecurity.watch_brand(brand) do
      {:ok, names} ->
        {:noreply,
         socket
         |> put_flash(:info, ngettext("%{count} domain added.", "%{count} domains added.", length(names)))
         |> assign_form()
         |> load_domains()
         |> push_event("close-modal", %{id: "watch-brand-modal"})}

      {:error, _reason} ->
        error = {gettext("Enter one brand without a domain suffix."), []}
        {:noreply, assign(socket, :watch_form, to_form(%{"brand" => brand}, as: :watch, errors: [brand: error]))}
    end
  end

  def handle_event("close_watch_modal", _params, socket) do
    {:noreply, socket |> assign_form() |> push_event("close-modal", %{id: "watch-brand-modal"})}
  end

  def handle_event("scan", _params, socket) do
    case DomainSecurity.rescan(socket.assigns.domain.id) do
      :ok -> {:noreply, put_flash(socket, :info, gettext("Check queued. Refresh to see the result."))}
      _ -> {:noreply, put_flash(socket, :error, gettext("This monitor is paused."))}
    end
  end

  defp assign_form(socket) do
    socket
    |> assign(:watch_form, to_form(%{"brand" => ""}, as: :watch))
    |> assign_form(DomainSecurity.change(socket.assigns.domain || %Monitor{profile: "parked"}, %{}))
  end

  defp assign_form(socket, changeset), do: assign(socket, :form, to_form(changeset, as: :monitor))

  defp monitor_attrs(params) do
    params
    |> Map.update("selectors", [], &String.split(&1, ~r/[,\s]+/, trim: true))
    |> Map.update("auto_renew", nil, &if(&1 != "unknown", do: &1))
  end

  defp current_query_params(socket), do: URI.decode_query(socket.assigns.uri.query || "")

  defp sort_patch(assigns, field) do
    order =
      case {assigns.sort_by == field, assigns.sort_order} do
        {true, "asc"} -> "desc"
        {true, "desc"} -> "asc"
        _ -> default_sort_order(field)
      end

    "?" <> (assigns.uri.query |> Query.put("sort-by", field) |> Query.put("sort-order", order))
  end

  defp default_sort_order(field) when field in ~w(name profile), do: "asc"
  defp default_sort_order(_field), do: "desc"

  defp sort_value(domain, "name"), do: domain.name
  defp sort_value(domain, "profile"), do: profile_label(domain.profile)
  defp sort_value(domain, "status"), do: status(domain)
  defp sort_value(domain, "findings"), do: length(findings(domain))
  defp sort_value(%{checked_at: nil}, "checked"), do: 0
  defp sort_value(domain, "checked"), do: DateTime.to_unix(domain.checked_at, :microsecond)

  defp sort_fields, do: @sort_fields

  defp sort_label("name"), do: gettext("Domain")
  defp sort_label("profile"), do: gettext("Profile")
  defp sort_label("status"), do: gettext("Status")
  defp sort_label("findings"), do: gettext("Findings")
  defp sort_label("checked"), do: gettext("Last checked")

  defp define_filters do
    [
      option_filter("status", gettext("Status"), @statuses, &status_label/1),
      option_filter("profile", gettext("Profile"), @profiles, &profile_label/1)
    ]
  end

  defp option_filter(id, display_name, options, formatter) do
    %Filter.Filter{
      id: id,
      display_name: display_name,
      type: :option,
      options: options,
      options_display_names: Map.new(options, &{&1, formatter.(&1)}),
      operator: :==,
      value: nil
    }
  end

  defp matches_filter?(_domain, %{value: value}) when value in [nil, ""], do: true

  defp matches_filter?(domain, %{id: id, operator: operator, value: value}) do
    actual = if id == "status", do: status(domain), else: domain.profile
    if operator == :!=, do: actual != value, else: actual == value
  end

  @impl true
  def render(%{live_action: :index} = assigns) do
    ~H"""
    <div id="domain-security">
      <div data-part="header">
        <div data-part="text">
          <h1 data-part="title">{gettext("Domain security")}</h1>
          <p data-part="description">
            {gettext(
              "Daily checks on owned domains and lookalikes, covering mail policy, DNSSEC, redirects, expiry and certificates."
            )}
          </p>
        </div>
        <div :if={@can_manage?} data-part="actions">
          <.watch_modal form={@watch_form} />
          <.monitor_modal form={@form} domain={nil} />
        </div>
      </div>

      <.messages flash={@flash} />

      <.card title={gettext("Domains")} icon="world" data-part="domains-card">
        <.card_section data-part="table-section">
          <div data-part="table-toolbar">
            <.form
              id="domain-security-search-form"
              for={@search_form}
              phx-change="search"
              phx-submit="search"
            >
              <.text_input
                id="domain-security-search"
                field={@search_form[:query]}
                type="search"
                show_suffix={false}
                placeholder={gettext("Search...")}
                aria-label={gettext("Search domains")}
                phx-debounce="200"
              />
            </.form>
            <.dropdown
              id="domain-security-sort-by"
              label={sort_label(@sort_by)}
              secondary_text={gettext("Sort by:")}
            >
              <.menu_item
                :for={field <- sort_fields()}
                value={field}
                label={sort_label(field)}
                patch={sort_patch(assigns, field)}
                selected={@sort_by == field}
              />
            </.dropdown>
            <.filter_dropdown
              id="domain-security-filters-dropdown"
              label={gettext("Filter")}
              available_filters={@available_filters}
              active_filters={@active_filters}
            />
          </div>

          <div :if={@active_filters != []} data-part="active-filters">
            <.active_filter :for={filter <- @active_filters} filter={filter} />
            <.clear_filters active_filters={@active_filters} label={gettext("Clear filters")} />
          </div>

          <.table
            id="domain-security-table"
            rows={@domains}
            row_key={&"domain-#{&1.id}"}
            row_navigate={&~p"/admin/domain-security/#{&1.id}"}
          >
            <:col
              :let={domain}
              label={gettext("Domain")}
              patch={sort_patch(assigns, "name")}
              sort_order={@sort_by == "name" && @sort_order}
            >
              <.text_cell label={domain.name} />
            </:col>
            <:col
              :let={domain}
              label={gettext("Profile")}
              patch={sort_patch(assigns, "profile")}
              sort_order={@sort_by == "profile" && @sort_order}
            >
              <.badge_cell label={profile_label(domain.profile)} color="neutral" style="light-fill" />
            </:col>
            <:col
              :let={domain}
              label={gettext("Status")}
              patch={sort_patch(assigns, "status")}
              sort_order={@sort_by == "status" && @sort_order}
            >
              <.badge_cell
                label={status_label(status(domain))}
                color={status_color(status(domain))}
                style="light-fill"
              />
            </:col>
            <:col
              :let={domain}
              label={gettext("Findings")}
              patch={sort_patch(assigns, "findings")}
              sort_order={@sort_by == "findings" && @sort_order}
            >
              <.text_cell label={findings_label(domain)} />
            </:col>
            <:col
              :let={domain}
              label={gettext("Last checked")}
              patch={sort_patch(assigns, "checked")}
              sort_order={@sort_by == "checked" && @sort_order}
            >
              <.text_cell
                label={format_date(domain.checked_at)}
                sublabel={format_time(domain.checked_at)}
              />
            </:col>
            <:empty_state>
              <.table_empty_state
                :if={@portfolio_empty?}
                icon="world"
                title={gettext("No domains monitored")}
                subtitle={
                  gettext("Add the domains you own first, then watch a brand for lookalikes.")
                }
              />
              <.table_empty_state
                :if={!@portfolio_empty?}
                icon="world"
                title={gettext("No domains found")}
                subtitle={gettext("Try changing the search or filters.")}
              />
            </:empty_state>
          </.table>

          <div data-part="table-footer">
            <span id="domain-security-count" data-part="count">
              {ngettext("%{count} domain", "%{count} domains", length(@domains))} · {gettext(
                "%{count} to review",
                count: @review_count
              )}
            </span>
          </div>
        </.card_section>
      </.card>
    </div>
    """
  end

  def render(%{domain: nil} = assigns), do: ~H""

  def render(assigns) do
    ~H"""
    <div id="domain-security">
      <div data-part="header">
        <div data-part="text">
          <.breadcrumbs data-part="breadcrumbs">
            <.breadcrumb
              id="domain-security-breadcrumb-list"
              label={gettext("Domain security")}
              phx-click={JS.navigate(~p"/admin/domain-security")}
            />
            <.breadcrumb id="domain-security-breadcrumb-current" label={@domain.name} />
          </.breadcrumbs>
          <h1 data-part="title">{@domain.name}</h1>
          <p data-part="description">{profile_description(@domain.profile)}</p>
          <div data-part="summary">
            <.badge
              id="domain-security-status"
              label={status_label(status(@domain))}
              color={status_color(status(@domain))}
              style="light-fill"
            />
          </div>
        </div>
        <div :if={@can_manage?} data-part="actions">
          <.button
            :if={@domain.enabled}
            id="domain-security-scan"
            phx-click="scan"
            label={gettext("Check now")}
            variant="secondary"
            size="medium"
          />
          <.monitor_modal form={@form} domain={@domain} />
        </div>
      </div>

      <.messages flash={@flash} />

      <.alert
        :if={findings(@domain) != []}
        id="domain-security-findings"
        status="warning"
        type="secondary"
        size="large"
        title={
          ngettext(
            "%{count} finding to review",
            "%{count} findings to review",
            length(findings(@domain))
          )
        }
      >
        <ul data-part="findings">
          <li :for={finding <- findings(@domain)}>{finding}</li>
        </ul>
        <span :if={@domain.profile == "watch"}>
          {gettext("A registration or certificate alone does not establish misuse.")}
        </span>
      </.alert>

      <.card title={gettext("Details")} icon="file" data-part="details-card">
        <.card_section>
          <dl data-part="details">
            <div :for={{label, value} <- details(@domain)} data-part="detail">
              <dt>{label}</dt>
              <dd>{value}</dd>
            </div>
          </dl>
        </.card_section>
      </.card>

      <.card title={gettext("Latest checks")} icon="checkup_list" data-part="checks-card">
        <.card_section>
          <.table id="domain-security-checks-table" rows={checks(@domain)} row_key={&check_key/1}>
            <:col :let={{check, _result}} label={gettext("Check")}>
              <.text_cell label={check} />
            </:col>
            <:col :let={{_check, result}} label={gettext("Result")}>
              <.badge_cell
                label={result_label(result)}
                color={result_color(result)}
                style="light-fill"
              />
            </:col>
            <:empty_state>
              <.table_empty_state
                icon="checkup_list"
                title={gettext("No checks yet")}
                subtitle={gettext("Results show up here after the first check.")}
              />
            </:empty_state>
          </.table>
        </.card_section>
      </.card>

      <.card title={gettext("Evidence history")} icon="history" data-part="history-card">
        <.card_section data-part="table-section">
          <.table
            id="domain-security-history-table"
            rows={@history}
            row_key={&"observation-#{&1.id}"}
            row_expandable={fn _observation -> true end}
            expand_label={gettext("Show evidence")}
          >
            <:col :let={observation} label={gettext("Captured")}>
              <.text_cell
                label={format_date(observation.inserted_at)}
                sublabel={format_time(observation.inserted_at)}
              />
            </:col>
            <:col :let={observation} label={gettext("Changes")}>
              <.text_cell label={events_label(observation.events)} />
            </:col>
            <:expanded_content :let={observation}>
              <div data-part="evidence">
                <.code_block source={Jason.encode!(observation.snapshot, pretty: true)} />
              </div>
            </:expanded_content>
            <:empty_state>
              <.table_empty_state
                icon="history"
                title={gettext("No evidence captured")}
                subtitle={gettext("Each check stores a snapshot here.")}
              />
            </:empty_state>
          </.table>

          <div :if={@history_meta.total_pages > 1} data-part="table-footer">
            <span data-part="count">
              {ngettext("%{count} snapshot", "%{count} snapshots", @history_meta.total_count)}
            </span>
            <.pagination_group
              id="domain-security-history-pagination"
              current_page={@history_meta.current_page}
              number_of_pages={@history_meta.total_pages}
              page_patch={fn page -> "?#{Query.put(@uri.query, "page", page)}" end}
            />
          </div>
        </.card_section>
      </.card>
    </div>
    """
  end

  attr :flash, :map, required: true

  # The dashboard layout has no flash area, so results report here.
  defp messages(assigns) do
    ~H"""
    <.alert
      :for={{kind, status} <- [info: "success", error: "error"]}
      :if={Phoenix.Flash.get(@flash, kind)}
      id={"flash-#{kind}"}
      type="secondary"
      status={status}
      size="small"
      title={Phoenix.Flash.get(@flash, kind)}
    />
    """
  end

  attr :form, :any, required: true
  attr :domain, :any, required: true

  defp monitor_modal(assigns) do
    ~H"""
    <.modal
      id="monitor-modal"
      title={if @domain, do: gettext("Edit monitor"), else: gettext("Add domain")}
      description={
        gettext("Atlas only reads public records. It never changes DNS or registrar settings.")
      }
      header_type="icon"
      header_size="large"
      on_dismiss="close_monitor_modal"
    >
      <:header_icon><.world /></:header_icon>
      <:trigger :let={attrs}>
        <.button
          :if={@domain}
          label={gettext("Edit")}
          size="medium"
          variant="secondary"
          type="button"
          {attrs}
        />
        <.button
          :if={!@domain}
          label={gettext("Add domain")}
          size="medium"
          type="button"
          {attrs}
        >
          <:icon_left><.circle_plus /></:icon_left>
        </.button>
      </:trigger>

      <.form id="monitor-form" for={@form} phx-change="validate" phx-submit="save">
        <div data-part="domain-security-form-grid">
          <.text_input
            id="monitor-name"
            field={@form[:name]}
            label={gettext("Domain")}
            placeholder="example.com"
            disabled={not is_nil(@domain)}
            required
            show_required
            show_suffix={false}
          />
          <div data-part="labeled-select">
            <.label label={gettext("Profile")} required />
            <.select id="monitor-profile" field={@form[:profile]} label={gettext("Select a profile")}>
              <:item value="parked" label={gettext("Parked, no mail")} />
              <:item value="mail" label={gettext("Mail")} />
              <:item value="web" label={gettext("Website")} />
              <:item value="watch" label={gettext("Watch, third party")} />
            </.select>
          </div>
          <.text_input
            id="monitor-target"
            field={@form[:target]}
            label={gettext("Redirects to")}
            placeholder="example.dev"
            show_suffix={false}
          />
          <.text_input
            id="monitor-selectors"
            field={@form[:selectors]}
            value={Enum.join(@form[:selectors].value || [], ", ")}
            label={gettext("DKIM selectors")}
            placeholder="google, resend"
            show_suffix={false}
          />
          <.text_input
            id="monitor-expires"
            field={@form[:expires]}
            input_type="date"
            label={gettext("Expiry date")}
            hint={gettext("Used when the registry has no data.")}
            show_suffix={false}
          />
          <div data-part="labeled-select">
            <.label label={gettext("Auto-renewal")} />
            <.select
              id="monitor-auto-renew"
              field={@form[:auto_renew]}
              value={auto_renew_value(@form[:auto_renew].value)}
              label={gettext("Auto-renewal")}
              hint={gettext("As set at the registrar.")}
            >
              <:item value="unknown" label={gettext("Unknown")} />
              <:item value="true" label={gettext("Enabled")} />
              <:item value="false" label={gettext("Disabled")} />
            </.select>
          </div>
          <.text_input
            id="monitor-trademark"
            field={@form[:trademark]}
            label={gettext("Trademark reference")}
            show_suffix={false}
          />
          <.text_input
            id="monitor-dispute"
            field={@form[:dispute]}
            label={gettext("Dispute status")}
            show_suffix={false}
          />
          <div data-part="labeled-select">
            <.label label={gettext("Monitoring")} />
            <.select
              id="monitor-enabled"
              field={@form[:enabled]}
              value={to_string(@form[:enabled].value)}
              label={gettext("Monitoring")}
            >
              <:item value="true" label={gettext("Active")} />
              <:item value="false" label={gettext("Paused")} />
            </.select>
          </div>
        </div>
      </.form>

      <:footer>
        <.modal_footer>
          <:action>
            <.button
              label={gettext("Cancel")}
              variant="secondary"
              size="medium"
              type="button"
              phx-click="close_monitor_modal"
            />
          </:action>
          <:action>
            <.button
              id="monitor-submit"
              label={if @domain, do: gettext("Save changes"), else: gettext("Add domain")}
              size="medium"
              type="submit"
              form="monitor-form"
            />
          </:action>
        </.modal_footer>
      </:footer>
    </.modal>
    """
  end

  attr :form, :any, required: true

  defp watch_modal(assigns) do
    ~H"""
    <.modal
      id="watch-brand-modal"
      title={gettext("Watch brand")}
      description={
        gettext(
          "Monitor up to 32 spelling and suffix variants. Domains already listed stay unchanged."
        )
      }
      header_type="icon"
      header_size="large"
      on_dismiss="close_watch_modal"
    >
      <:header_icon><.eye /></:header_icon>
      <:trigger :let={attrs}>
        <.button
          label={gettext("Watch brand")}
          size="medium"
          variant="secondary"
          type="button"
          {attrs}
        />
      </:trigger>

      <.form id="watch-brand-form" for={@form} phx-submit="watch">
        <.text_input
          id="watch-brand-name"
          field={@form[:brand]}
          label={gettext("Brand")}
          placeholder="tuist"
          hint={gettext("One word, without a domain suffix.")}
          required
          show_required
          show_suffix={false}
        />
      </.form>

      <:footer>
        <.modal_footer>
          <:action>
            <.button
              label={gettext("Cancel")}
              variant="secondary"
              size="medium"
              type="button"
              phx-click="close_watch_modal"
            />
          </:action>
          <:action>
            <.button
              id="watch-brand-submit"
              label={gettext("Watch brand")}
              size="medium"
              type="submit"
              form="watch-brand-form"
            />
          </:action>
        </.modal_footer>
      </:footer>
    </.modal>
    """
  end

  defp auto_renew_value(nil), do: "unknown"
  defp auto_renew_value(value), do: to_string(value)

  defp status(%{enabled: false}), do: "paused"
  defp status(%{checked_at: nil}), do: "pending"
  defp status(%{result: %{"alerts" => []}}), do: "clear"
  defp status(_domain), do: "review"

  defp status_label("paused"), do: gettext("Paused")
  defp status_label("pending"), do: gettext("Pending")
  defp status_label("clear"), do: gettext("Clear")
  defp status_label("review"), do: gettext("Review")

  defp status_color("clear"), do: "success"
  defp status_color("review"), do: "warning"
  defp status_color(_status), do: "neutral"

  defp profile_label("parked"), do: gettext("Parked")
  defp profile_label("mail"), do: gettext("Mail")
  defp profile_label("web"), do: gettext("Website")
  defp profile_label("watch"), do: gettext("Watch")

  defp profile_description("parked"), do: gettext("Parked domain that must not send or receive mail.")
  defp profile_description("mail"), do: gettext("Owned domain with active mailboxes.")
  defp profile_description("web"), do: gettext("Owned domain that serves a website.")
  defp profile_description("watch"), do: gettext("Third-party domain watched for brand misuse.")

  defp findings(domain), do: domain.result["alerts"] || []

  defp findings_label(domain) do
    case findings(domain) do
      [] -> "-"
      [finding] -> finding
      findings -> ngettext("%{count} finding", "%{count} findings", length(findings))
    end
  end

  defp details(domain) do
    [
      {gettext("Last checked"), format_datetime(domain.checked_at)},
      {gettext("Redirects to"), domain.target},
      {gettext("DKIM selectors"), Enum.join(domain.selectors, ", ")},
      {gettext("Trademark reference"), domain.trademark},
      {gettext("Dispute status"), domain.dispute}
    ]
    |> Enum.map(fn {label, value} -> {label, Query.present_string(value) || "-"} end)
  end

  defp checks(domain), do: Enum.sort(domain.result["checks"] || %{})
  defp check_key({check, _result}), do: "check-" <> String.replace(check, ~r/[^a-zA-Z0-9]+/, "-")

  defp result_label(result) do
    case Date.from_iso8601(result) do
      {:ok, date} -> format_date(date)
      _ -> String.capitalize(result)
    end
  end

  defp result_color(result) when result in ~w(pass enabled), do: "success"
  defp result_color(result) when result in ~w(weak missing duplicate invalid mismatch error disabled), do: "destructive"
  defp result_color(result) when result in ~w(unvalidated unavailable registered logged reachable), do: "warning"
  defp result_color(_result), do: "neutral"

  defp events_label(events) when map_size(events) == 0, do: gettext("No changes")
  defp events_label(events), do: events |> Map.values() |> Enum.sort() |> Enum.map_join(", ", &event_label/1)

  defp event_label("threat"), do: gettext("New lookalike activity")
  defp event_label("expiry"), do: gettext("Expiry approaching")
  defp event_label("dns_changed"), do: gettext("DNS changed")
  defp event_label("check_failed"), do: gettext("Check failed")
  defp event_label("recovered"), do: gettext("Recovered")

  defp format_date(nil), do: "-"
  defp format_date(date), do: Calendar.strftime(date, "%b %-d, %Y")

  defp format_time(nil), do: nil
  defp format_time(datetime), do: Calendar.strftime(datetime, "%H:%M UTC")

  defp format_datetime(nil), do: nil
  defp format_datetime(datetime), do: Calendar.strftime(datetime, "%b %-d, %Y at %H:%M UTC")
end
