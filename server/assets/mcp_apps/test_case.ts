/**
 * Test case card for `get_test_case`, a compact version of the test case page
 * (`TuistWeb.TestCaseLive`): its header with the state and Flaky badges, and
 * its Analytics widgets for the last 30 days with their trends, each selecting
 * the chart below. The page's tables stay behind Open in Tuist. Quarantine
 * calls `update_test_case` through the host, which asks the user to approve it.
 */
import "./test_case.css";
import { alert, badge, button, card, cardSection, icon } from "./noora";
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
} from "./shared";
import type { App } from "@modelcontextprotocol/ext-apps/app-with-deps";

type Values = (number | null)[];

interface Analytics {
  trend_label: string;
  runs: { total: number; failed: number; flaky: number; trend: number | null };
  flakiness_rate: { value: number; trend: number | null };
  reliability: { value: number | null; trend: number | null };
  duration: { avg: number; p50: number; p90: number; p99: number; trend: number | null };
  series: {
    dates: string[];
    successful: number[];
    failed: number[];
    flaky: number[];
    quarantined: number[];
    skipped: number[];
    flakiness_rates: Values;
    reliability_rates: Values;
    avg_durations: Values;
    p50_durations: Values;
    p90_durations: Values;
    p99_durations: Values;
  };
}

interface TestCase {
  id: string;
  name: string;
  module_name: string;
  suite_name: string;
  is_flaky: boolean;
  state: string;
  last_status: string;
  dashboard_url: string;
  analytics: Analytics;
}

type Selected = "runs" | "flakiness" | "reliability" | "duration";

// `state_label`, `state_color` and `state_icon` in `TuistWeb.TestCaseLive`.
function stateBadge(state: string) {
  const [label, iconName, color] =
    state === "muted"
      ? ["Muted", "volume-3", "neutral"]
      : state === "skipped"
        ? ["Skipped", "player-track-next", "neutral"]
        : ["Enabled", "player-play", "success"];
  return badge({ label, icon: iconName, color, style: "light-fill", size: "medium" });
}

function lastStatusIcon(status: string) {
  const node = icon(status === "success" ? "circle-check" : "alert-circle");
  node.setAttribute("data-part", "status-icon");
  node.classList.add(status === "success" ? "icon-success" : status === "failure" ? "icon-destructive" : "icon-muted");
  return node;
}

const shortDate = (d: string) => new Date(d).toLocaleDateString(undefined, { day: "numeric", month: "short" });
const longDate = (d: string) =>
  new Date(d).toLocaleDateString(undefined, { day: "numeric", month: "short", year: "numeric" });
const percent = (v: number) => `${Math.round(v * 10) / 10}%`;

const tooltip = (rows: (i: number) => { color: string; label: string; value: string }[], dates: string[]) => ({
  trigger: "axis",
  formatter: (params: { dataIndex: number }[]) =>
    chartTooltip(longDate(dates[params[0].dataIndex]), rows(params[0].dataIndex)),
});

// The test case page's three charts: runs stacked by outcome, one rate line, and the duration percentiles.
function chartOption(selected: Selected, a: Analytics) {
  const s = a.series;
  const line = (name: string, data: Values, color: string) => ({
    name,
    type: "line",
    data,
    color,
    connectNulls: true,
    smooth: 0.1,
    symbol: "circle",
    symbolSize: 5,
    lineStyle: { width: 2 },
  });

  if (selected === "runs") {
    const segments = [
      { name: "Successful", data: s.successful, token: "noora-chart-tertiary" },
      { name: "Failed", data: s.failed, token: "noora-chart-destructive" },
      { name: "Flaky", data: s.flaky, token: "noora-chart-flaky" },
      { name: "Quarantined", data: s.quarantined, token: "noora-chart-quaternary" },
      { name: "Skipped", data: s.skipped, token: "noora-chart-legend-secondary" },
    ]
      .filter((segment) => segment.data.some((count) => count > 0))
      .map((segment) => ({ ...segment, color: nooraColor(segment.token) }));
    return {
      legend: segments,
      option: {
        ...axes({ dates: s.dates, formatValue: (v) => `${v}`, formatDate: shortDate, bars: true }),
        tooltip: tooltip(
          (i) => segments.map((seg) => ({ color: seg.color, label: seg.name, value: `${seg.data[i]}` })),
          s.dates,
        ),
        series: segments.map((seg) => ({
          name: seg.name,
          type: "bar",
          stack: "runs",
          data: seg.data,
          color: seg.color,
          barMaxWidth: 16,
        })),
      },
    };
  }

  if (selected === "duration") {
    const lines = [
      { name: "Average", data: s.avg_durations, token: "noora-chart-secondary" },
      { name: "p99", data: s.p99_durations, token: "noora-chart-p99" },
      { name: "p90", data: s.p90_durations, token: "noora-chart-p90" },
      { name: "p50", data: s.p50_durations, token: "noora-chart-p50" },
    ].map((l) => ({ ...l, color: nooraColor(l.token) }));
    return {
      legend: lines,
      option: {
        ...axes({ dates: s.dates, formatValue: (v) => formatDuration(v), formatDate: shortDate }),
        tooltip: tooltip(
          (i) =>
            lines.map((l) => ({
              color: l.color,
              label: l.name,
              value: l.data[i] === null ? "–" : formatDuration(l.data[i]!),
            })),
          s.dates,
        ),
        series: lines.map((l) => line(l.name, l.data, l.color)),
      },
    };
  }

  const rate =
    selected === "flakiness"
      ? { name: "Flakiness rate", data: s.flakiness_rates, token: "noora-chart-flaky" }
      : { name: "Test reliability", data: s.reliability_rates, token: "noora-chart-tertiary" };
  const color = nooraColor(rate.token);
  return {
    legend: [],
    option: {
      ...axes({ dates: s.dates, formatValue: (v) => `${v}%`, formatDate: shortDate, max: 100 }),
      tooltip: tooltip(
        (i) => [{ color, label: rate.name, value: rate.data[i] === null ? "–" : percent(rate.data[i]!) }],
        s.dates,
      ),
      series: [line(rate.name, rate.data, color)],
    },
  };
}

function analyticsCard(a: Analytics, selected: Selected, onSelect: (selected: Selected) => void): HTMLElement {
  const noRuns = a.runs.total === 0;
  const widgets = widgetRow([
    widget({
      title: "Runs",
      legend: "primary",
      value: noRuns ? null : a.runs.total.toLocaleString(),
      trend: a.runs.trend,
      trendType: "neutral",
      selected: selected === "runs",
      onSelect: () => onSelect("runs"),
    }),
    widget({
      title: "Flakiness rate",
      legend: "flaky",
      value: noRuns ? null : percent(a.flakiness_rate.value),
      trend: a.flakiness_rate.trend,
      trendType: "inverse",
      emptyLabel: "No data",
      selected: selected === "flakiness",
      onSelect: () => onSelect("flakiness"),
    }),
    widget({
      title: "Reliability",
      legend: "tertiary",
      value: a.reliability.value === null ? null : percent(a.reliability.value),
      trend: a.reliability.trend,
      trendType: "regular",
      emptyLabel: "No data",
      selected: selected === "reliability",
      onSelect: () => onSelect("reliability"),
    }),
    widget({
      title: "Avg. duration",
      legend: "secondary",
      value: noRuns ? null : formatDuration(a.duration.avg),
      trend: a.duration.trend,
      trendType: "inverse",
      emptyLabel: "No data",
      selected: selected === "duration",
      onSelect: () => onSelect("duration"),
    }),
  ]);

  const section = cardSection({ "data-part": "analytics-body" }, [widgets]);
  if (!noRuns) {
    const chartEl = el("div", { "data-part": "chart" });
    const { legend } = chartOption(selected, a);
    const chart = el("div", { "data-part": "analytics-chart" }, [chartEl]);
    if (legend.length) {
      chart.append(
        el(
          "div",
          { "data-part": "legend" },
          legend.map((item) =>
            el("span", { "data-part": "item", style: `--color: var(--${item.token})` }, [
              el("span", { "data-part": "dot" }),
              item.name,
            ]),
          ),
        ),
      );
    }
    section.append(chart);
    mountChart(chartEl, () => chartOption(selected, a).option);
  }
  return card({ icon: "chart-arcs", title: "Last 30 days", actions: [caption(`Trends ${a.trend_label}`)] }, [section]);
}

function quarantineButton(
  app: App,
  testCase: TestCase,
  rerender: (testCase: TestCase) => void,
  showError: (message: string) => void,
): HTMLElement {
  const next = testCase.state === "enabled" ? "muted" : "enabled";
  const action = button({
    label: next === "muted" ? "Quarantine" : "Enable",
    variant: "secondary",
    size: "medium",
    icon: next === "muted" ? "volume-3" : "player-play",
  });
  action.title =
    next === "muted"
      ? "Mute the test: it still runs, but its failures no longer fail CI."
      : "Let the test's failures fail CI again.";
  action.onclick = async () => {
    action.disabled = true;
    try {
      const result = await app.callServerTool({
        name: "update_test_case",
        arguments: { test_case_id: testCase.id, state: next },
      });
      if (result.isError) {
        showError(`Couldn't ${next === "muted" ? "quarantine" : "enable"} the test: ${toolErrorText(result)}`);
        action.disabled = false;
        return;
      }
      rerender({ ...testCase, state: next });
      await app.updateModelContext({
        content: [
          {
            type: "text",
            text: `The user set test case ${testCase.module_name}/${testCase.name} to ${next} from the card.`,
          },
        ],
      });
    } catch (error) {
      showError(`Couldn't update the test case: ${error}`);
      action.disabled = false;
    }
  };
  return action;
}

mountCard({
  name: "Tuist test case",
  errorTitle: "Couldn't load the test case",
  render(result, { app, root }) {
    const testCase = result.structuredContent as unknown as TestCase;
    if (!testCase || typeof testCase.id !== "string")
      return explain(root, "No test case", "The tool returned no test case.");

    let selected: Selected = "runs";
    // The update's error, shown under the header, as the dashboard shows a failed action's flash.
    const errorSlot = el("div", { "data-part": "action-error" });
    const showError = (message: string) => errorSlot.replaceChildren(alert(message));
    const draw = (tc: TestCase) => {
      errorSlot.replaceChildren();
      const badges = [stateBadge(tc.state)];
      if (tc.is_flaky)
        badges.push(
          badge({ label: "Flaky", icon: "alert-triangle", color: "warning", style: "light-fill", size: "medium" }),
        );
      const context = [
        tc.module_name &&
          badge({ label: `Module: ${tc.module_name}`, color: "primary", style: "light-fill", size: "medium" }),
        tc.suite_name &&
          badge({ label: `Suite: ${tc.suite_name}`, color: "primary", style: "light-fill", size: "medium" }),
      ].filter((node): node is HTMLElement => Boolean(node));

      root.dataset.state = "ready";
      root.replaceChildren(
        ...[
          pageHeader(app, {
            title: tc.name,
            leading: lastStatusIcon(tc.last_status),
            badges,
            subtitle: context,
            actions: [quarantineButton(app, tc, draw, showError)],
            url: tc.dashboard_url,
          }),
          errorSlot,
          analyticsCard(tc.analytics, selected, (next) => {
            selected = next;
            draw(tc);
          }),
        ].filter((node): node is HTMLElement => node !== null),
      );
    };
    draw(testCase);
  },
});
