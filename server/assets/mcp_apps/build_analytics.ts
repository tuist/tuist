/**
 * Builds card for `get_build_analytics`, following the Builds page's analytics
 * card (`TuistWeb.XcodeBuildsLive`): total builds, success rate, failed builds
 * and build duration with their trends, each selecting its chart below, and
 * 7, 30 and 90 day periods that call the tool again from the card.
 */
import "./base.css";
import { buttonGroup, card, cardSection } from "./noora";
import { axes, mountChart } from "./chart";
import {
  caption,
  chartTooltip,
  el,
  explain,
  formatDuration,
  mountCard,
  nooraColor,
  pageHeader,
  toolErrorText,
  widget,
  widgetRow,
  type Card,
} from "./shared";

interface Analytics {
  account_handle: string;
  project_handle: string;
  build_system: string;
  period: string;
  environment: string;
  dashboard_url: string;
  summary: {
    avg_duration_ms: number;
    p50_duration_ms: number | null;
    p90_duration_ms: number | null;
    p99_duration_ms: number | null;
    avg_trend: number | null;
    p50_trend: number | null;
    p90_trend: number | null;
    p99_trend: number | null;
  };
  trend_label: string;
  builds: {
    total: number;
    total_trend: number | null;
    failed: number;
    failed_trend: number | null;
    success_rate: number;
    success_rate_trend: number | null;
    dates: string[];
    total_values: number[];
    failed_values: number[];
    success_rate_values: number[];
  };
  points: { date: string; avg_ms: number; p50_ms: number; p90_ms: number; p99_ms: number }[];
}

type Selected = "builds" | "success" | "failed" | "duration";

const PERIODS = [
  { label: "7 days", value: "7d" },
  { label: "30 days", value: "30d" },
  { label: "90 days", value: "90d" },
];

const shortDate = (d: string) => new Date(d).toLocaleDateString(undefined, { day: "numeric", month: "short" });
const longDate = (d: string) =>
  new Date(d).toLocaleDateString(undefined, { day: "numeric", month: "short", year: "numeric" });
const ms = (v: number | null) => (v === null ? "–" : formatDuration(v));

// The Builds page's chart for each widget: one line for a count or rate, four for the durations.
function chart(selected: Selected, data: Analytics) {
  const line = (name: string, values: number[], token: string) => ({ name, values, token, color: nooraColor(token) });
  const lines =
    selected === "duration"
      ? [
          line(
            "Average",
            data.points.map((p) => p.avg_ms),
            "noora-chart-secondary",
          ),
          line(
            "p99",
            data.points.map((p) => p.p99_ms),
            "noora-chart-p99",
          ),
          line(
            "p90",
            data.points.map((p) => p.p90_ms),
            "noora-chart-p90",
          ),
          line(
            "p50",
            data.points.map((p) => p.p50_ms),
            "noora-chart-p50",
          ),
        ]
      : selected === "builds"
        ? [line("Builds", data.builds.total_values, "noora-chart-primary")]
        : selected === "failed"
          ? [line("Failed builds", data.builds.failed_values, "noora-chart-destructive")]
          : [line("Success rate", data.builds.success_rate_values, "noora-chart-primary")];
  const dates = selected === "duration" ? data.points.map((p) => p.date) : data.builds.dates;
  const format =
    selected === "duration"
      ? (v: number) => formatDuration(v)
      : selected === "success"
        ? (v: number) => `${v}%`
        : (v: number) => `${v}`;
  return {
    lines,
    option: {
      ...axes({ dates, formatValue: format, formatDate: shortDate, max: selected === "success" ? 100 : undefined }),
      tooltip: {
        trigger: "axis",
        formatter: (params: { dataIndex: number }[]) =>
          chartTooltip(
            longDate(dates[params[0].dataIndex]),
            lines.map((l) => ({ color: l.color, label: l.name, value: format(l.values[params[0].dataIndex]) })),
          ),
      },
      series: lines.map((l) => ({
        name: l.name,
        type: "line",
        data: l.values,
        color: l.color,
        showSymbol: false,
        smooth: 0.1,
        lineStyle: { width: 2 },
      })),
    },
  };
}

function render(data: Analytics, { app, root }: Card, selected: Selected = "duration") {
  const reload = async (period: string) => {
    root.style.opacity = "0.6";
    try {
      const result = await app.callServerTool({
        name: "get_build_analytics",
        arguments: {
          account_handle: data.account_handle,
          project_handle: data.project_handle,
          period,
          environment: data.environment,
        },
      });
      if (result.isError) explain(root, "Couldn't load build analytics", toolErrorText(result));
      else render(result.structuredContent as unknown as Analytics, { app, root }, selected);
    } catch (error) {
      explain(root, "Couldn't load build analytics", String(error));
    } finally {
      root.style.opacity = "";
    }
  };

  const select = (next: Selected) => render(data, { app, root }, next);
  const b = data.builds;
  const label = data.trend_label;
  const environment = { any: "CI and local", ci: "CI", local: "Local" }[data.environment] ?? data.environment;
  const { lines } = chart(selected, data);
  const chartEl = el("div", { "data-part": "chart" });

  root.dataset.state = "ready";
  root.replaceChildren(
    pageHeader(app, {
      title: "Builds",
      subtitle: [
        el("span", { "data-part": "meta" }, [`${data.account_handle}/${data.project_handle} · ${environment} builds`]),
      ],
      actions: [buttonGroup(PERIODS, data.period, reload)],
      url: data.dashboard_url,
    }),
    card(
      { icon: "chart-arcs", title: `Last ${data.period.replace("d", "")} days`, actions: [caption(`Trends ${label}`)] },
      [
        widgetRow([
          widget({
            title: "Total builds",
            legend: "primary",
            value: b.total.toLocaleString(),
            trend: b.total_trend,
            trendType: "neutral",
            selected: selected === "builds",
            onSelect: () => select("builds"),
          }),
          widget({
            title: "Build success rate",
            legend: "primary",
            value: `${b.success_rate}%`,
            trend: b.success_rate_trend,
            selected: selected === "success",
            onSelect: () => select("success"),
          }),
          widget({
            title: "Failed builds",
            legend: "destructive",
            value: b.failed.toLocaleString(),
            trend: b.failed_trend,
            trendType: "inverse",
            selected: selected === "failed",
            onSelect: () => select("failed"),
          }),
          widget({
            title: "Avg. build duration",
            legend: "secondary",
            value: ms(data.summary.avg_duration_ms),
            trend: data.summary.avg_trend,
            trendType: "inverse",
            selected: selected === "duration",
            onSelect: () => select("duration"),
          }),
        ]),
        cardSection({ "data-part": "analytics-chart" }, [
          ...(lines.length > 1
            ? [
                el(
                  "div",
                  { "data-part": "legend" },
                  lines.map((l) =>
                    el("span", { "data-part": "item", style: `--color: var(--${l.token})` }, [
                      el("span", { "data-part": "dot" }),
                      selected === "duration" && l.name !== "Average"
                        ? `${l.name} · ${ms(data.summary[`${l.name}_duration_ms` as "p50_duration_ms"])}`
                        : l.name,
                    ]),
                  ),
                ),
              ]
            : []),
          chartEl,
        ]),
      ],
    ),
  );
  mountChart(chartEl, () => chart(selected, data).option);
}

mountCard({
  name: "Tuist build analytics",
  errorTitle: "Couldn't load build analytics",
  render(result, handle) {
    const data = result.structuredContent as unknown as Analytics;
    if (!data?.points) return explain(handle.root, "No build analytics", "The tool returned no data.");
    if (data.builds.total === 0) {
      return explain(
        handle.root,
        "No builds in this period",
        "Tuist has no builds for this project in the selected period.",
        "chart-column",
      );
    }
    render(data, handle);
  },
});
