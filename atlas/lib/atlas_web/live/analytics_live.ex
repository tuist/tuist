defmodule AtlasWeb.AnalyticsLive do
  use AtlasWeb, :live_view
  use Noora

  import AtlasWeb.Components.EmptyCardSection
  import AtlasWeb.Components.Skeleton, only: [skeleton_chart: 1]
  import AtlasWeb.CoreComponents, only: []
  import AtlasWeb.Widget

  alias Atlas.TuistMCPAnalytics
  alias Atlas.TuistOverview
  alias Atlas.WebJourneys
  alias Atlas.WebTraffic
  alias AtlasWeb.WebReports
  alias Phoenix.LiveView.JS

  defp title(:mcp), do: gettext("Tuist MCP analytics")
  defp title(:website), do: gettext("Website traffic")
  defp title(:journeys), do: gettext("Visitor journeys")

  defp description(:mcp), do: gettext("Calls to Tuist MCP tools by UTC day.")

  defp description(:website),
    do:
      gettext(
        "Visits count entrances. Visitor-days count each estimated visitor once per site per UTC day. Bot filtering uses heuristics and Cloudflare verification."
      )

  defp description(:journeys),
    do:
      gettext(
        "Visits end after 30 minutes of inactivity or at midnight UTC. Rankings require at least five visits. Bot filtering uses heuristics and Cloudflare verification."
      )

  def handle_params(params, _url, socket) do
    {preset, days, last} = window(params)
    first = Date.add(last, 1 - days)
    action = socket.assigns.live_action
    tool = if action == :mcp and TuistMCPAnalytics.valid_tool?(params["tool"]), do: params["tool"]
    site = if action != :mcp and params["site"] in WebTraffic.sites(), do: params["site"]

    range =
      if preset == "custom",
        do: %{range: preset, start: Date.to_iso8601(first), end: Date.to_iso8601(last)},
        else: %{range: preset}

    metrics = metrics(action)
    metric = Enum.find(metrics, List.first(metrics), &(to_string(&1.key) == params["widget"]))
    query = {action, {first, last}, tool || site}
    changed? = socket.assigns[:query] != query

    socket =
      assign(socket,
        page_title: title(action),
        query: query,
        site: site,
        metrics: metrics,
        days: days,
        tool: tool,
        metric: metric,
        params: Map.merge(range, %{action: action, site: site, tool: tool, widget: metric && metric.key}),
        period: {DateTime.new!(first, ~T[00:00:00]), DateTime.new!(last, ~T[23:59:59])}
      )

    {:noreply, if(changed?, do: load_report(socket), else: socket)}
  end

  defp load_report(socket) do
    query = socket.assigns.query

    assign_async(
      socket,
      :report,
      fn ->
        with {:ok, report} <- fetch(query), do: {:ok, %{report: report}}
      end,
      reset: true
    )
  end

  defp fetch({:mcp, {first, last}, tool}), do: TuistMCPAnalytics.report(Date.diff(last, first) + 1, tool, last)
  defp fetch({:journeys, range, site}), do: WebJourneys.report(range, site: site)

  defp fetch({:website, range, site}) do
    with {:ok, report} <- WebTraffic.report(range, site: site), do: {:ok, WebReports.traffic(report, range)}
  end

  def handle_event("retry", _, socket), do: {:noreply, load_report(socket)}

  def handle_event("select_widget", %{"widget" => widget}, socket) when is_binary(widget) do
    {:noreply, push_patch(socket, to: report_path(socket.assigns.params, %{widget: widget}))}
  end

  def handle_event("range_changed", %{"preset" => "custom", "value" => %{"start" => first, "end" => last}}, socket)
      when is_binary(first) and is_binary(last) do
    {:noreply, push_patch(socket, to: report_path(socket.assigns.params, %{range: "custom", start: first, end: last}))}
  end

  def handle_event("range_changed", %{"preset" => preset}, socket) when is_binary(preset) do
    {:noreply, push_patch(socket, to: report_path(socket.assigns.params, %{range: preset, start: nil, end: nil}))}
  end

  defp report_path(params, changes) do
    query = params |> Map.merge(changes) |> Map.delete(:action) |> Map.reject(fn {_, value} -> is_nil(value) end)

    case params.action do
      :mcp -> ~p"/tuist/mcp?#{query}"
      :website -> ~p"/analytics/website?#{query}"
      :journeys -> ~p"/analytics/journeys?#{query}"
    end
  end

  defp window(%{"range" => "custom", "start" => first, "end" => last}) when is_binary(first) and is_binary(last) do
    with {:ok, first} <- Date.from_iso8601(String.slice(first, 0, 10)),
         {:ok, last} <- Date.from_iso8601(String.slice(last, 0, 10)),
         age when age in 0..364 <- Date.diff(Date.utc_today(), last),
         days when days > 0 <- Date.diff(last, first) + 1 do
      {"custom", min(days, 365 - age), last}
    else
      _ -> window(%{})
    end
  end

  defp window(params) do
    preset = TuistOverview.preset(params["range"]) || TuistOverview.preset(TuistOverview.default_preset())
    {preset.id, preset.days, Date.utc_today()}
  end

  defp presets do
    Enum.map(TuistOverview.presets(), fn preset ->
      %{id: preset.id, label: preset.label, period: {preset.days, :day}}
    end) ++ [%{id: "custom", label: gettext("Custom")}]
  end

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <div id={"#{@live_action}-analytics"} data-page="analytics">
        <div data-part="header">
          <div data-part="text">
            <h1 data-part="title">{@page_title}</h1>
            <p data-part="description">{description(@live_action)}</p>
          </div>
        </div>
        <div data-part="filters">
          <.dropdown
            :if={@live_action != :mcp}
            id="analytics-site"
            label={@site || gettext("All sites")}
            secondary_text={gettext("Site:")}
          >
            <.menu_item
              :for={site <- [nil | WebTraffic.sites()]}
              value={site || "all"}
              label={site || gettext("All sites")}
              patch={report_path(@params, %{site: site})}
              selected={@site == site}
            />
          </.dropdown>
          <.link_button
            :if={@tool}
            id="mcp-all-tools"
            patch={report_path(@params, %{tool: nil})}
            label={gettext("All tools")}
          />
          <strong :if={@tool} id="mcp-selected-tool">{@tool}</strong>
          <.date_picker
            id={"#{@live_action}-date-range-picker"}
            name={"#{@live_action}-date-range"}
            typed_ranges={false}
            presets={presets()}
            selected_preset={@params.range}
            period={@period}
            on_period_change="range_changed"
            min={Date.add(Date.utc_today(), -364)}
            max={Date.utc_today()}
          >
            <:actions>
              <.button
                label={gettext("Apply")}
                phx-click={
                  JS.dispatch("phx:date-picker-apply",
                    detail: %{id: "#{@live_action}-date-range-picker"}
                  )
                }
              />
            </:actions>
          </.date_picker>
        </div>
        <.card
          id={"#{@live_action}-usage"}
          title={gettext("Analytics")}
          icon="chart_arcs"
          aria-busy={to_string(!!@report.loading)}
        >
          <%= cond do %>
            <% @report.failed -> %>
              <.card_section data-part="analytics-error">
                <p id={"#{@live_action}-error"} role="alert">
                  {gettext("%{report} could not be loaded.", report: @page_title)}
                </p>
                <.button
                  id={"#{@live_action}-retry"}
                  label={gettext("Retry")}
                  variant="secondary"
                  size="small"
                  phx-click="retry"
                />
              </.card_section>
            <% @live_action == :journeys -> %>
              <WebReports.summary report={@report.result} />
            <% true -> %>
              <.usage
                action={@live_action}
                metrics={@metrics}
                report={@report.result}
                metric={@metric}
                days={@days}
              />
          <% end %>
        </.card>
        <WebReports.rankings
          :if={@live_action != :mcp and @report.ok?}
          action={@live_action}
          report={@report.result}
        />
        <%= if @live_action == :mcp and @report.ok? do %>
          <% report = @report.result %>
          <.tools
            :if={!@tool && report.metrics.tools != []}
            tools={report.metrics.tools}
            params={@params}
          />
          <.details :if={report.calls > 0} metrics={report.metrics} />
          <.behavior :if={!@tool && report.calls > 0} behavior={report.metrics.behavior} />
          <.global_metrics metrics={report.metrics} />
        <% end %>
      </div>
    </Layouts.app>
    """
  end

  defp metrics(:journeys), do: []

  defp metrics(:website) do
    [
      %{key: :pageviews, title: gettext("Pageviews"), color: "primary"},
      %{key: :visits, title: gettext("Visits"), color: "secondary"},
      %{key: :visitors, title: gettext("Visitor-days"), color: "tertiary"}
    ]
  end

  defp metrics(:mcp) do
    [
      %{key: :calls, title: gettext("Calls"), color: "primary"},
      %{key: :errors, title: gettext("Errors"), color: "secondary"},
      %{key: :error_rate_pct, title: gettext("Error rate"), color: "tertiary"},
      %{key: :active_tools, title: gettext("Active tools"), color: "quaternary"}
    ]
  end

  defp usage(assigns) do
    assigns = assign(assigns, :empty, not is_nil(assigns.report) and assigns.report[hd(assigns.metrics).key] == 0)

    ~H"""
    <div data-part="analytics-content">
      <div data-part="widgets" style={"--metric-count: #{length(@metrics)}"}>
        <.widget
          :for={metric <- @metrics}
          id={"#{@action}-widget-#{metric.key}"}
          variant="analytics"
          title={metric.title}
          legend_color={metric.color}
          loading={is_nil(@report)}
          empty={@empty}
          value={if @report, do: metric_value(@report, metric.key)}
          trend_value={if @report, do: trend(@report, metric.key)}
          trend_type={if metric.key in [:errors, :error_rate_pct], do: :inverse, else: :regular}
          trend_label={gettext("vs previous %{days} days", days: @days)}
          phx_click="select_widget"
          phx_value_widget={to_string(metric.key)}
          selected={@metric.key == metric.key}
        />
      </div>
      <.card_section :if={
        @action == :website && @report && !@empty && @report.visitor_coverage != :full
      }>
        <p id="visitor-coverage">
          {if @report.visitor_coverage == :partial,
            do:
              gettext(
                "Partial coverage: visitor-day totals include only the sites and dates with tracking."
              ),
            else: gettext("Visitor tracking was unavailable for this period.")}
        </p>
      </.card_section>
      <%= cond do %>
        <% is_nil(@report) -> %>
          <.card_section data-chart-frame="compact">
            <div data-part="analytics-chart" id={"#{@action}-loading"}>
              <.skeleton_chart height="200px" />
            </div>
          </.card_section>
        <% @empty or (@metric.key == :visitors and is_nil(@report.visitors)) -> %>
          <.empty_card_section
            id={"#{@action}-empty"}
            title={
              cond do
                @action == :mcp -> gettext("No tool calls in this period")
                @empty -> gettext("No pageviews in this period")
                true -> gettext("No visitor-day data")
              end
            }
            data-chart-frame="compact"
          >
            <:image>
              <img
                :for={theme <- ~w(light dark)}
                src={"/images/empty_line_chart_#{theme}.png"}
                data-theme={theme}
                alt=""
              />
            </:image>
          </.empty_card_section>
        <% true -> %>
          <.card_section data-chart-frame="compact">
            <div data-part="analytics-chart" id={"#{@action}-chart-#{@metric.key}"}>
              <.chart
                id={"#{@action}-daily-chart"}
                data-part="daily-chart"
                type="line"
                labels={Enum.map(@report.daily, & &1.date)}
                series={[
                  %{
                    name: @metric.title,
                    data: Enum.map(@report.daily, &Map.fetch!(&1, @metric.key)),
                    color: "var:noora-chart-#{@metric.color}",
                    smooth: 0.1,
                    connectNulls: false,
                    symbol:
                      if(@days == 1 or @metric.key == :error_rate_pct, do: "circle", else: "none")
                  }
                ]}
                y_axis_min={0}
                y_axis_max={if @metric.key == :error_rate_pct, do: 100}
                show_legend={false}
                extra_options={chart_options(@metric.key, @report.daily)}
              />
            </div>
          </.card_section>
      <% end %>
    </div>
    """
  end

  defp metric_value(report, :error_rate_pct), do: percent(report.error_rate_pct) || "—"
  defp metric_value(report, key), do: number(Map.fetch!(report, key))

  defp trend(report, key) do
    current = report[key]
    previous = report.previous && report.previous[key]
    if is_number(current) and is_number(previous) and previous > 0, do: (current - previous) / previous * 100
  end

  defp chart_options(key, points) do
    format = if key == :error_rate_pct, do: "{value}%", else: "{value}"

    %{
      grid: %{width: "93%", left: "0.4%", right: "7%", height: "88%", top: "5%"},
      xAxis: %{
        boundaryGap: false,
        type: "category",
        axisLabel: %{
          formatter: "fn:atlasUTCDate",
          interval: 0,
          customValues: [hd(points).date, List.last(points).date],
          padding: [10, 0, 0, 0]
        }
      },
      yAxis: %{minInterval: if(key == :error_rate_pct, do: 0, else: 1), axisLabel: %{formatter: format}},
      tooltip: %{valueFormat: format, dateFormat: "day"}
    }
  end

  defp tools(assigns) do
    ~H"""
    <.card title={gettext("Tools")} icon="server">
      <.card_section data-part="tool-rows">
        <.table
          id="mcp-tool-table"
          rows={@tools}
          row_key={& &1.tool}
        >
          <:col :let={row} label={gettext("Tool")}>
            <div data-part="cell" data-type="link_button">
              <.link_button patch={report_path(@params, %{tool: row.tool})} label={row.tool} />
            </div>
          </:col>
          <:col :let={row} label={gettext("Calls")}><.text_cell label={number(row.calls)} /></:col>
          <:col :let={row} label={gettext("Errors")}>
            <.text_cell label={number(row.errors)} />
          </:col>
          <:col :let={row} label={gettext("P95 (ms)")}>
            <.text_cell label={number(row.p95_ms)} />
          </:col>
          <:col :let={row} label={gettext("Est. tokens")}>
            <.text_cell label={number(row.estimated_tokens)} />
          </:col>
          <:col :let={row} label={gettext("Empty results")}>
            <.text_cell label={number(row.empty_results)} />
          </:col>
        </.table>
      </.card_section>
    </.card>
    """
  end

  defp details(assigns) do
    ~H"""
    <.card id="mcp-reliability" title={gettext("Reliability")} icon="checkup_list">
      <.card_section>
        <.stats items={[
          {gettext("P50 latency (ms)"), @metrics.p50_ms},
          {gettext("P95 latency (ms)"), @metrics.p95_ms},
          {gettext("P99 latency (ms)"), @metrics.p99_ms},
          {gettext("Unknown tool calls"), @metrics.unknown_calls}
        ]} />
      </.card_section>
      <.card_section :if={@metrics.error_categories != []}>
        <h2>{gettext("Errors by category")}</h2>
        <.stats items={Enum.map(@metrics.error_categories, &{&1.name, &1.count})} />
      </.card_section>
      <.card_section>
        <h2>{gettext("Calls by client")}</h2>
        <.stats items={Enum.map(@metrics.clients, &{&1.name, &1.count})} />
      </.card_section>
    </.card>
    <.card id="mcp-efficiency" title={gettext("Efficiency")} icon="chart_arcs">
      <.card_section>
        <.stats items={[
          {gettext("Input bytes"), @metrics.input_bytes},
          {gettext("Output bytes"), @metrics.output_bytes},
          {gettext("Estimated tokens"), @metrics.estimated_tokens},
          {gettext("Tokens per call"), @metrics.tokens_per_call},
          {gettext("Empty results"), @metrics.empty_results},
          {gettext("Empty rate"), percent(@metrics.empty_rate_pct)}
        ]} />
        <p>
          {gettext(
            "Tokens assume four JSON bytes per token. Empty rate estimates the share of successful calls that returned no data."
          )}
        </p>
      </.card_section>
    </.card>
    """
  end

  defp global_metrics(assigns) do
    ~H"""
    <.card id="mcp-discovery" title={gettext("Discovery · All tools")} icon="search">
      <.card_section>
        <.stats items={[
          {gettext("Catalog requests"), @metrics.discoveries},
          {gettext("Avg. catalog tools"),
           if(@metrics.discoveries > 0, do: @metrics.avg_catalog_tools)},
          {gettext("Avg. catalog tokens"),
           if(@metrics.discoveries > 0, do: @metrics.avg_catalog_tokens)}
        ]} />
      </.card_section>
      <.card_section>
        <details>
          <summary>
            {gettext("Unused tools (%{count})", count: length(@metrics.unused_tools))}
          </summary>
          <ul>
            <li :for={name <- @metrics.unused_tools}>{name}</li>
          </ul>
        </details>
      </.card_section>
    </.card>
    """
  end

  defp behavior(assigns) do
    ~H"""
    <.card id="mcp-behavior" title={gettext("Behavioral signals")} icon="chart_arcs">
      <.card_section>
        <p>
          {gettext(
            "Only linked calls within the last 30 days count here. Sessions end after 30 minutes of inactivity or at midnight UTC. A retry is an immediate repeat after an error. An error at the end of a session suggests abandonment."
          )}
        </p>
        <%= cond do %>
          <% is_nil(@behavior) -> %>
            <p>{gettext("Session analytics are unavailable.")}</p>
          <% @behavior.sessions == 0 -> %>
            <p>{gettext("No linked calls in this period.")}</p>
          <% true -> %>
            <.stats items={[
              {gettext("Sessions"), @behavior.sessions},
              {gettext("Linked calls"), @behavior.calls},
              {gettext("Calls per session"), @behavior.calls_per_session},
              {gettext("Repeats"), @behavior.repeats},
              {gettext("Changed inputs"), @behavior.changed_inputs},
              {gettext("Retries"), @behavior.retries},
              {gettext("Errors retried"), percent(@behavior.retry_rate_pct)},
              {gettext("Recovered"), @behavior.recovered},
              {gettext("Successful retries"), percent(@behavior.recovery_rate_pct)},
              {gettext("Abandoned"), @behavior.abandoned},
              {gettext("Repeat searches"), @behavior.repeat_searches},
              {gettext("Narrower responses"), @behavior.narrower_responses}
            ]} />
        <% end %>
      </.card_section>
      <.card_section :if={@behavior && @behavior.sequences != []}>
        <h2>{gettext("Tool sequences")}</h2>
        <.table id="mcp-sequences" rows={@behavior.sequences} row_key={&"#{&1.first}-#{&1.second}"}>
          <:col :let={row} label={gettext("First tool")}><.text_cell label={row.first} /></:col>
          <:col :let={row} label={gettext("Next tool")}><.text_cell label={row.second} /></:col>
          <:col :let={row} label={gettext("Occurrences")}>
            <.text_cell label={number(row.count)} />
          </:col>
        </.table>
      </.card_section>
    </.card>
    """
  end

  defp stats(assigns) do
    ~H"""
    <dl :if={@items != []} data-part="stats">
      <div :for={{label, value} <- @items}>
        <dt>{label}</dt>
        <dd>{number(value)}</dd>
      </div>
    </dl>
    """
  end

  defp number(nil), do: "—"

  defp number(value) when is_integer(value),
    do: value |> Integer.to_string() |> String.replace(~r/\B(?=(\d{3})+(?!\d))/, ",")

  defp number(value) when is_float(value), do: to_string(Float.round(value, 1))
  defp number(value), do: to_string(value)

  defp percent(nil), do: nil
  defp percent(value), do: "#{number(value)}%"
end
