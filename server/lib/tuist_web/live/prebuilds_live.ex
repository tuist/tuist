defmodule TuistWeb.PrebuildsLive do
  @moduledoc false
  use TuistWeb, :live_view
  use Noora

  import Noora.Filter
  import TuistWeb.Components.Skeleton
  import TuistWeb.PercentileDropdownWidget
  import TuistWeb.Widget

  alias Noora.Filter
  alias Tuist.Authorization
  alias Tuist.Sandboxes.Analytics
  alias Tuist.Sandboxes.Query
  alias Tuist.Sandboxes.RepositorySnapshotBuild
  alias Tuist.Utilities.DateFormatter
  alias TuistWeb.Errors.NotFoundError
  alias TuistWeb.Helpers.DatePicker
  alias TuistWeb.SandboxesLive
  alias TuistWeb.Utilities.Query, as: URLQuery

  @refresh_interval 5_000
  @widgets ["builds", "success_rate", "build_duration"]
  @page_size 20
  # Lines the Logs tab shows before "Load earlier lines".
  @output_page 2_000
  @sorts ["started", "duration"]
  @states ~w(ready failed building cancelled)

  @impl true
  def mount(_params, _session, socket) do
    authorize!(socket)
    if connected?(socket), do: Process.send_after(self(), :refresh, @refresh_interval)
    {:ok, assign(socket, head_title: dgettext("dashboard_sandboxes", "Prebuilds"))}
  end

  @impl true
  def handle_params(params, uri, %{assigns: %{selected_account: account}} = socket) do
    socket =
      socket
      |> assign(
        build_id: params["prebuild_id"],
        uri: URI.parse(uri),
        tab: if(params["tab"] == "logs", do: "logs", else: "overview"),
        output_search: String.slice(params["logs-search"] || "", 0, 200),
        output_limit: @output_page
      )
      |> assign(table_params(params, account))
      |> load()

    if params["prebuild_id"] do
      {:noreply, socket}
    else
      %{preset: preset, period: {start_datetime, end_datetime} = period} =
        DatePicker.date_picker_params(params, "analytics")

      {:noreply,
       socket
       |> assign(
         analytics_preset: preset,
         analytics_period: period,
         analytics_trend_label: SandboxesLive.trend_label(preset),
         analytics_selected_widget: if(params["widget"] in @widgets, do: params["widget"], else: "builds"),
         build_duration_percentile: params["build-duration"] || "p50"
       )
       |> assign_async(:analytics, fn ->
         {:ok,
          %{
            analytics: Analytics.prebuilds(account.id, start_datetime: start_datetime, end_datetime: end_datetime)
          }}
       end)}
    end
  end

  defp table_params(params, account) do
    available_filters = available_filters(account)
    sort_by = if params["sort_by"] in @sorts, do: params["sort_by"], else: "started"

    page =
      case Integer.parse(params["page"] || "1") do
        {page, ""} when page in 1..100_000 -> page
        _ -> 1
      end

    [
      page: page,
      search: String.slice(params["search"] || "", 0, 200),
      available_filters: available_filters,
      active_filters: Filter.Operations.decode_filters_from_query(params, available_filters),
      sort_by: sort_by,
      sort_order: if(params["sort_order"] in ["asc", "desc"], do: params["sort_order"], else: "desc")
    ]
  end

  @impl true
  def handle_info(:refresh, socket) do
    Process.send_after(self(), :refresh, @refresh_interval)
    {:noreply, load(socket)}
  end

  @impl true
  def handle_event("select_widget", %{"widget" => widget}, socket),
    do: {:noreply, patch_with_param(socket, "widget", widget)}

  def handle_event("search_output", %{"search" => search}, socket) do
    query = socket.assigns.uri.query |> URLQuery.put("tab", "logs") |> URLQuery.put("logs-search", search)
    {:noreply, push_patch(socket, to: "#{socket.assigns.uri.path}?#{query}")}
  end

  def handle_event("load_earlier_output", _params, socket),
    do: {:noreply, update(socket, :output_limit, &(&1 + @output_page))}

  def handle_event("search", %{"search" => search}, socket),
    do:
      {:noreply,
       push_patch(socket,
         to: list_path(socket, socket.assigns.uri.query |> URLQuery.put("search", search) |> URLQuery.drop("page"))
       )}

  def handle_event("add_filter", %{"value" => filter_id}, socket) do
    params = Filter.Operations.add_filter_to_query(filter_id, socket, decoded_query(socket))

    {:noreply,
     socket
     |> push_patch(to: list_path(socket, params |> Map.delete("page") |> URI.encode_query()))
     |> push_event("open-dropdown", %{id: "filter-#{filter_id}-value-dropdown"})
     |> push_event("open-popover", %{id: "filter-#{filter_id}-value-popover"})}
  end

  def handle_event("update_filter", params, socket) do
    params = Filter.Operations.update_filters_in_query(params, socket, decoded_query(socket))

    {:noreply,
     socket
     |> push_patch(to: list_path(socket, params |> Map.delete("page") |> URI.encode_query()))
     |> push_event("close-dropdown", %{id: "all", all: true})
     |> push_event("close-popover", %{id: "all", all: true})}
  end

  def handle_event("select_build_duration_percentile", %{"type" => type}, socket),
    do: {:noreply, patch_with_param(socket, "build-duration", type)}

  def handle_event(
        "analytics_period_changed",
        %{"value" => %{"start" => start_date, "end" => end_date}, "preset" => preset},
        socket
      ) do
    query =
      if preset == "custom" do
        socket.assigns.uri.query
        |> URLQuery.put("analytics-date-range", "custom")
        |> URLQuery.put("analytics-start-date", start_date)
        |> URLQuery.put("analytics-end-date", end_date)
      else
        URLQuery.put(socket.assigns.uri.query, "analytics-date-range", preset)
      end

    {:noreply, push_patch(socket, to: "/#{socket.assigns.selected_account.name}/sandboxes/prebuilds?#{query}")}
  end

  # `Filter.Operations` decodes `uri.query` itself, which raises on a URL
  # without one.
  defp decoded_query(%{assigns: %{uri: %URI{query: nil}}}), do: %{}
  defp decoded_query(%{assigns: %{uri: %URI{query: query}}}), do: URI.decode_query(query)

  defp list_path(socket, ""), do: "/#{socket.assigns.selected_account.name}/sandboxes/prebuilds"
  defp list_path(socket, query), do: "/#{socket.assigns.selected_account.name}/sandboxes/prebuilds?#{query}"

  defp patch_with_param(socket, key, value) do
    query = URLQuery.put(socket.assigns.uri.query, key, value)
    push_patch(socket, to: "/#{socket.assigns.selected_account.name}/sandboxes/prebuilds?#{query}")
  end

  defp authorize!(socket) do
    %{selected_account: account, current_user: user} = socket.assigns
    SandboxesLive.ensure_available!(user, account)
    if Authorization.authorize(:account_sandbox_settings_update, user, account) != :ok, do: raise(NotFoundError)
  end

  defp load(socket) do
    authorize!(socket)
    account = socket.assigns.selected_account

    if id = socket.assigns.build_id do
      case Query.run(:show_prebuild, account, %{"prebuild_id" => id}) do
        {:ok, build} -> assign(socket, build: build, output: output_lines(build))
        {:error, _} -> raise NotFoundError
      end
    else
      opts =
        [
          search: socket.assigns.search,
          sort_by: String.to_existing_atom(socket.assigns.sort_by),
          sort_order: String.to_existing_atom(socket.assigns.sort_order)
        ] ++ filter_opts(socket.assigns.active_filters)

      {builds, count} = RepositorySnapshotBuild.list(account, socket.assigns.page, @page_size, opts)

      assign(socket,
        builds: builds,
        total_pages: max(1, ceil(count / @page_size)),
        build: nil
      )
    end
  end

  defp filter_opts(filters) do
    for %{id: id, operator: operator, value: value} <- filters,
        operator in [:==, :!=],
        is_binary(value),
        do: {String.to_existing_atom(id), {operator, value}}
  end

  defp available_filters(account) do
    repositories = RepositorySnapshotBuild.repositories(account)

    [
      %Filter.Filter{
        id: "state",
        field: :state,
        display_name: dgettext("dashboard_sandboxes", "Status"),
        searchable: false,
        type: :option,
        options: @states,
        options_display_names: Map.new(@states, &{&1, state_label(&1)}),
        operator: :==,
        value: nil
      },
      %Filter.Filter{
        id: "repository",
        field: :repository,
        display_name: dgettext("dashboard_sandboxes", "Repository"),
        type: :option,
        options: repositories,
        options_display_names: Map.new(repositories, &{&1, &1}),
        operator: :==,
        value: nil
      }
    ]
  end

  def sort_options do
    [
      {"started", dgettext("dashboard_sandboxes", "Started")},
      {"duration", dgettext("dashboard_sandboxes", "Duration")}
    ]
  end

  def sort_label(sort_by), do: sort_options() |> List.keyfind(sort_by, 0) |> elem(1)

  def sort_patch(assigns, column) do
    order =
      if assigns.sort_by == column and assigns.sort_order == "desc", do: "asc", else: "desc"

    "?" <>
      (assigns.uri.query
       |> URLQuery.put("sort_by", column)
       |> URLQuery.put("sort_order", order)
       |> URLQuery.drop("page"))
  end

  def page_patch(uri, page), do: "?" <> URLQuery.put(uri.query, "page", Integer.to_string(page))

  @doc """
  The build's output as numbered lines, stdout and then stderr (the two
  streams are captured separately, so their interleaving is unknown).
  """
  def output_lines(build) do
    stdout = split_lines(build.stdout, "stdout")
    stderr = split_lines(build.stderr, "stderr")

    (stdout ++ stderr)
    |> Enum.with_index(1)
    |> Enum.map(fn {line, number} -> Map.put(line, :number, number) end)
  end

  defp split_lines(text, stream) when is_binary(text) and text != "" do
    text |> String.trim_trailing("\n") |> String.split("\n") |> Enum.map(&%{message: &1, stream: stream})
  end

  defp split_lines(_text, _stream), do: []

  attr :line, :map, required: true

  def output_line(assigns) do
    ~H"""
    <div
      data-part="log-line"
      data-annotation={Tuist.Runners.LogFormatter.annotation(@line.message)}
    >
      <span data-part="log-ln">{@line.number}</span>
      <span data-part="log-message">{Tuist.Runners.LogFormatter.render_message(@line.message)}</span>
    </div>
    """
  end

  def output_empty_message(%{logs_available: false, state: "building"}),
    do: dgettext("dashboard_sandboxes", "Logs appear here once the builder Mac starts running the prebuild script.")

  def output_empty_message(%{logs_available: false}),
    do: dgettext("dashboard_sandboxes", "No logs were collected: the builder Mac could not be reached.")

  def output_empty_message(_build), do: dgettext("dashboard_sandboxes", "The prebuild script printed nothing.")

  @doc "What the Logs tab shows: the matches of `search`, or the last `limit` lines."
  def visible_output(lines, search, _limit) when search != "" do
    needle = String.downcase(search)
    Enum.filter(lines, &String.contains?(String.downcase(&1.message), needle))
  end

  def visible_output(lines, _search, limit), do: Enum.take(lines, -limit)

  def state_status("ready"), do: "success"
  def state_status("failed"), do: "error"
  def state_status("building"), do: "in_progress"
  def state_status(_), do: "warning"

  def state_label("ready"), do: dgettext("dashboard_sandboxes", "Ready")
  def state_label("failed"), do: dgettext("dashboard_sandboxes", "Failed")
  def state_label("building"), do: dgettext("dashboard_sandboxes", "Building")
  def state_label(_), do: dgettext("dashboard_sandboxes", "Cancelled")

  def duration(%{started_at: nil}), do: "—"

  def duration(build) do
    DateFormatter.format_duration_from_milliseconds(
      DateTime.diff(build.finished_at || DateTime.utc_now(), build.started_at, :millisecond)
    )
  end

  def relative(nil), do: "—"
  def relative(datetime), do: DateFormatter.from_now(datetime)

  def platform_label("darwin"), do: "macOS"
  def platform_label(_), do: "Linux"

  # The same colours as the Platform column on the Runners pages.
  def platform_badge_color("darwin"), do: "information"
  def platform_badge_color(_), do: "attention"

  @doc """
  The Prebuilds bar chart's options: the shared sandboxes bar layout, with
  only the first and last dates labelled, as the line charts do, so a long
  range doesn't print a label under every bar.
  """
  def builds_chart_options(dates, analytics_preset) do
    put_in(
      SandboxesLive.concurrency_chart_options(analytics_preset),
      [:xAxis, :axisLabel, :customValues],
      [List.first(dates), List.last(dates)]
    )
  end

  def success_rate_series(analytics) do
    [
      %{
        color: "var:noora-chart-primary",
        data: analytics.dates |> Enum.zip(analytics.success_rate.values) |> Enum.map(&Tuple.to_list/1),
        name: dgettext("dashboard_sandboxes", "Success rate"),
        type: "line",
        smooth: 0.1,
        connectNulls: true,
        symbol: "none"
      }
    ]
  end

  @bar_radius 2

  @doc """
  The Prebuilds chart's stacked Ready and Failed bars. Each segment rounds
  only the ends that are the stack's own, so where Failed sits on Ready
  their touching corners stay square instead of leaving notches.
  """
  def builds_series(analytics) do
    ready = analytics.builds.ready_values
    failed = analytics.builds.failed_values
    r = @bar_radius

    for {name, values, other, color, own_end} <- [
          {dgettext("dashboard_sandboxes", "Ready"), ready, failed, "var:noora-chart-primary", :bottom},
          {dgettext("dashboard_sandboxes", "Failed"), failed, ready, "var:noora-chart-destructive", :top}
        ] do
      %{
        color: color,
        data:
          [analytics.dates, values, other]
          |> Enum.zip()
          |> Enum.map(fn {date, value, other_value} ->
            # [top-left, top-right, bottom-right, bottom-left]
            radius =
              cond do
                other_value == 0 -> [r, r, r, r]
                own_end == :bottom -> [0, 0, r, r]
                true -> [r, r, 0, 0]
              end

            %{value: [date, value], itemStyle: %{borderRadius: radius}}
          end),
        name: name,
        type: "bar",
        stack: "builds"
      }
    end
  end
end
