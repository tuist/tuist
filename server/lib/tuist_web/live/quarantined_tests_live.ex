defmodule TuistWeb.QuarantinedTestsLive do
  @moduledoc false
  use TuistWeb, :live_view
  use Noora

  import Noora.Filter
  import TuistWeb.Components.EmptyCardSection
  import TuistWeb.Components.Skeleton
  import TuistWeb.Helpers.TestLabels

  alias Noora.Filter
  alias Tuist.Tests
  alias Tuist.Tests.Analytics
  alias TuistWeb.Helpers.DatePicker
  alias TuistWeb.Helpers.OpenGraph
  alias TuistWeb.Utilities.Query

  @allowed_sort_fields ~w(name last_ran_at quarantined_at)
  @default_sort_field "last_ran_at"

  def mount(_params, _session, %{assigns: %{selected_project: project, selected_account: account}} = socket) do
    slug = "#{account.name}/#{project.name}"

    socket =
      socket
      |> assign(:head_title, "#{dgettext("dashboard_tests", "Quarantined Tests")} · #{slug} · Tuist")
      |> assign(
        OpenGraph.project_image_assigns(project,
          title: dgettext("dashboard_tests", "Quarantined Tests"),
          subtitle: dgettext("dashboard_tests", "Tests")
        )
      )
      |> assign(:available_filters, define_filters(project))

    if connected?(socket) do
      Tuist.PubSub.subscribe("#{account.name}/#{project.name}")
    end

    {:ok, socket}
  end

  defp define_filters(project) do
    # Get users who have manually quarantined tests
    quarantine_actors = Tests.get_quarantine_actors(project.id)

    base_filters = [
      %Filter.Filter{
        id: "module_name",
        field: "module_name",
        display_name: module_label(project),
        placeholder: module_placeholder(project),
        type: :text,
        operator: :=~,
        value: ""
      },
      %Filter.Filter{
        id: "suite_name",
        field: "suite_name",
        display_name: suite_label(project),
        placeholder: suite_placeholder(project),
        type: :text,
        operator: :=~,
        value: ""
      },
      %Filter.Filter{
        id: "state",
        field: "state",
        display_name: dgettext("dashboard_tests", "Mode"),
        searchable: false,
        type: :option,
        options: ["muted", "skipped"],
        options_display_names: %{
          "muted" => dgettext("dashboard_tests", "Muted"),
          "skipped" => dgettext("dashboard_tests", "Skipped")
        },
        operator: :==,
        value: nil
      }
    ]

    # Build quarantined_by filter with Tuist + actual users
    quarantined_by_filter = %Filter.Filter{
      id: "quarantined_by",
      field: "quarantined_by",
      display_name: dgettext("dashboard_tests", "Quarantined by"),
      type: :option,
      options: [:tuist | Enum.map(quarantine_actors, & &1.id)],
      options_display_names:
        Map.merge(
          %{tuist: dgettext("dashboard_tests", "Tuist")},
          Map.new(quarantine_actors, fn account -> {account.id, account.name} end)
        ),
      operator: :==,
      value: nil
    }

    base_filters ++ [quarantined_by_filter]
  end

  def handle_params(_params, uri, socket) do
    params = Query.query_params(uri)
    uri = URI.new!("?" <> URI.encode_query(params))

    {
      :noreply,
      socket
      |> assign(:current_params, params)
      |> assign(:uri, uri)
      |> assign_analytics(params)
      |> assign_quarantined_tests(params)
    }
  end

  def handle_event("add_filter", %{"value" => filter_id}, socket) do
    updated_params =
      filter_id
      |> Filter.Operations.add_filter_to_query(socket)
      |> Map.put("page", "1")

    {:noreply,
     socket
     |> push_patch(
       to:
         ~p"/#{socket.assigns.selected_project.account.name}/#{socket.assigns.selected_project.name}/tests/quarantined-tests?#{updated_params}"
     )
     |> push_event("open-dropdown", %{id: "filter-#{filter_id}-value-dropdown"})
     |> push_event("open-popover", %{id: "filter-#{filter_id}-value-popover"})}
  end

  def handle_event("update_filter", params, socket) do
    updated_query_params =
      params
      |> Filter.Operations.update_filters_in_query(socket)
      |> Map.put("page", "1")

    {:noreply,
     socket
     |> push_patch(
       to:
         ~p"/#{socket.assigns.selected_project.account.name}/#{socket.assigns.selected_project.name}/tests/quarantined-tests?#{updated_query_params}"
     )
     |> push_event("close-dropdown", %{all: true})
     |> push_event("close-popover", %{all: true})}
  end

  def handle_event(
        "search-quarantined-tests",
        %{"search" => search},
        %{assigns: %{selected_account: selected_account, selected_project: selected_project, uri: uri}} = socket
      ) do
    query =
      uri.query
      |> Query.put("search", search)
      |> Query.drop("page")

    socket =
      push_patch(
        socket,
        to: "/#{selected_account.name}/#{selected_project.name}/tests/quarantined-tests?#{query}",
        replace: true
      )

    {:noreply, socket}
  end

  def handle_event("select_widget", %{"widget" => widget}, socket) do
    query = Query.put(socket.assigns.uri.query, "analytics-selected-widget", widget)
    uri = URI.new!("?" <> query)

    socket =
      socket
      |> assign(:analytics_selected_widget, widget)
      |> assign(:uri, uri)
      |> push_event("replace-url", %{url: "?" <> query})

    {:noreply, socket}
  end

  def handle_event(
        "analytics_period_changed",
        %{"value" => %{"start" => start_date, "end" => end_date}, "preset" => preset},
        %{assigns: %{selected_account: selected_account, selected_project: selected_project}} = socket
      ) do
    query_params =
      if preset == "custom" do
        socket.assigns.uri.query
        |> Query.put("analytics-date-range", "custom")
        |> Query.put("analytics-start-date", start_date)
        |> Query.put("analytics-end-date", end_date)
      else
        Query.put(socket.assigns.uri.query, "analytics-date-range", preset)
      end

    query_params = Query.drop(query_params, "page")

    {:noreply,
     push_patch(socket, to: "/#{selected_account.name}/#{selected_project.name}/tests/quarantined-tests?#{query_params}")}
  end

  def handle_info({:test_created, %{name: "test"}}, socket) do
    if Query.has_pagination_params?(socket.assigns.uri.query) do
      {:noreply, socket}
    else
      {:noreply,
       socket
       |> assign_analytics(socket.assigns.current_params)
       |> assign_quarantined_tests(socket.assigns.current_params)}
    end
  end

  def handle_info(_event, socket) do
    {:noreply, socket}
  end

  defp assign_quarantined_tests(%{assigns: %{selected_project: project}} = socket, params) do
    filters = TuistWeb.RunFilters.decode(params, socket.assigns.available_filters)

    page = parse_page(params["page"])
    sort_by = validate_sort_by(params["sort_by"])
    sort_order = params["sort_order"] || "desc"
    search = params["search"] || ""

    flop_filters = build_flop_filters(filters, search)

    order_by = [String.to_existing_atom(sort_by)]
    order_directions = [String.to_existing_atom(sort_order)]

    options = %{
      filters: flop_filters,
      order_by: order_by,
      order_directions: order_directions,
      page: page,
      page_size: 20
    }

    {quarantined_tests, quarantined_tests_meta} = Tests.list_quarantined_test_cases(project.id, options)

    socket
    |> assign(:active_filters, filters)
    |> assign(:quarantined_tests, quarantined_tests)
    |> assign(:quarantined_tests_meta, quarantined_tests_meta)
    |> assign(:quarantined_tests_page, page)
    |> assign(:quarantined_tests_sort_by, sort_by)
    |> assign(:quarantined_tests_sort_order, sort_order)
    |> assign(:quarantined_tests_filter, search)
  end

  defp parse_page(nil), do: 1
  defp parse_page(page) when is_binary(page), do: String.to_integer(page)
  defp parse_page(page) when is_integer(page), do: page

  defp validate_sort_by(nil), do: @default_sort_field
  defp validate_sort_by(field) when field in @allowed_sort_fields, do: field
  defp validate_sort_by(_invalid), do: @default_sort_field

  defp build_flop_filters(filters, search) do
    flop_filters =
      Enum.flat_map(filters, fn
        %{id: "quarantined_by", value: id, operator: op, options_display_names: names} when is_integer(id) ->
          # A current account option selects only its own actions. An old bookmark
          # with no corresponding option selects the account recorded on the event.
          value = if Map.has_key?(names, id), do: id, else: {:historical_account, id}
          [%{field: :quarantined_by, op: op, value: value}]

        filter ->
          Filter.Operations.to_flop_filter(filter)
      end)

    if search == "" do
      flop_filters
    else
      flop_filters ++ [%{field: :name, op: :ilike_and, value: search}]
    end
  end

  defp assign_analytics(%{assigns: %{selected_project: project}} = socket, params) do
    %{preset: preset, period: {start_datetime, end_datetime} = period} =
      DatePicker.date_picker_params(params, "analytics")

    opts = [start_datetime: start_datetime, end_datetime: end_datetime]

    socket
    |> assign(:analytics_preset, preset)
    |> assign(:analytics_period, period)
    |> assign(:analytics_trend_label, analytics_trend_label(preset))
    |> assign(:analytics_selected_widget, normalize_selected_widget(params["analytics-selected-widget"]))
    |> assign_async(:quarantined_analytics, fn ->
      {:ok, %{quarantined_analytics: Analytics.quarantined_tests_analytics(project.id, opts)}}
    end)
  end

  defp normalize_selected_widget(widget) when widget in ["quarantined", "muted", "skipped"], do: widget
  defp normalize_selected_widget(_), do: "quarantined"

  defp analytics_trend_label("last-24-hours"), do: dgettext("dashboard_tests", "since yesterday")
  defp analytics_trend_label("last-7-days"), do: dgettext("dashboard_tests", "since last week")
  defp analytics_trend_label("last-12-months"), do: dgettext("dashboard_tests", "since last year")
  defp analytics_trend_label("custom"), do: dgettext("dashboard_tests", "since last period")

  defp analytics_trend_label(preset) when preset in [nil, "last-30-days"],
    do: dgettext("dashboard_tests", "since last month")

  defp analytics_trend_label(_), do: dgettext("dashboard_tests", "since last period")

  defp selected_count(%{count: count}, "quarantined"), do: count
  defp selected_count(%{muted_count: count}, "muted"), do: count
  defp selected_count(%{skipped_count: count}, "skipped"), do: count

  defp selected_values(%{values: values}, "quarantined"), do: values
  defp selected_values(%{muted_values: values}, "muted"), do: values
  defp selected_values(%{skipped_values: values}, "skipped"), do: values

  defp toggle_sort_order("asc"), do: "desc"
  defp toggle_sort_order("desc"), do: "asc"

  defp column_sort_patch(assigns, column) do
    new_order =
      if assigns.quarantined_tests_sort_by == column do
        toggle_sort_order(assigns.quarantined_tests_sort_order)
      else
        "desc"
      end

    "?#{assigns.uri.query |> Query.put("sort_by", column) |> Query.put("sort_order", new_order) |> Query.drop("page")}"
  end

  defp sort_by_patch(uri, sort_by) do
    "?#{uri.query |> Query.put("sort_by", sort_by) |> Query.drop("page")}"
  end
end
