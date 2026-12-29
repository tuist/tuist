/**
 * Flaky tests card for `get_flaky_tests`, a compact version of the Flaky Tests
 * page (`TuistWeb.FlakyTestsLive`): its three widgets with their trends, each
 * selecting the chart below, and the flakiest test cases with a Quarantine
 * button each, which calls `update_test_case` through the host.
 */
import "./flaky_tests.css";
import { alert, badge, button, buttonGroup, card, cardSection } from "./noora";
import { mountLineChart } from "./chart";
import {
  PERIODS,
  caption,
  el,
  explain,
  fromNow,
  mountCard,
  pageHeader,
  recall,
  toolErrorText,
  widget,
  widgetRow,
  type Card,
} from "./shared";

interface Metric {
  count: number;
  trend: number | null;
  dates: string[];
  values: number[];
}

interface FlakyTestCase {
  id: string;
  name: string;
  module_name: string;
  suite_name: string | null;
  state: string;
  flaky_runs_count: number;
  marked_flaky_at: string | null;
  last_flaky_at: string | null;
  dashboard_url: string;
}

interface FlakyTests {
  account_handle: string;
  project_handle: string;
  period: string;
  environment: string;
  dashboard_url: string;
  trend_label: string;
  flagged_test_cases: Metric;
  flaky_test_case_runs: Metric;
  flaky_test_runs: Metric;
  total_count: number;
  test_cases: FlakyTestCase[];
}

type Selected = "flagged_test_cases" | "flaky_test_case_runs" | "flaky_test_runs";

// The page's widgets, in its order, with its legend colors.
const WIDGETS: { key: Selected; title: string; legend: string }[] = [
  { key: "flagged_test_cases", title: "Flagged flaky test cases", legend: "flaky" },
  { key: "flaky_test_case_runs", title: "Flaky test case runs", legend: "primary" },
  { key: "flaky_test_runs", title: "Flaky test runs", legend: "tertiary" },
];

function quarantineButton(handle: Card, testCase: FlakyTestCase, onChange: (state: string) => void) {
  const next = testCase.state === "muted" ? "enabled" : "muted";
  const action = button({
    label: next === "muted" ? "Quarantine" : "Enable",
    variant: "secondary",
    size: "small",
    icon: next === "muted" ? "volume-3" : "player-play",
  });
  action.title =
    next === "muted"
      ? "Mute the test: it still runs, but its failures no longer fail CI."
      : "Let the test's failures fail CI again.";
  action.onclick = async (event) => {
    event.stopPropagation();
    action.disabled = true;
    const row = action.closest<HTMLElement>('[data-part="row"]')!;
    row.querySelector('[data-part="action-error"]')?.remove();
    const fail = (message: string) => {
      row.append(el("div", { "data-part": "action-error" }, [alert(message)]));
      action.disabled = false;
    };
    try {
      const result = await handle.app.callServerTool({
        name: "update_test_case",
        arguments: { test_case_id: testCase.id, state: next },
      });
      if (result.isError) return fail(`Couldn't update the test: ${toolErrorText(result)}`);
      onChange(next);
      await handle.app.updateModelContext({
        content: [
          {
            type: "text",
            text: `The user set test case ${testCase.module_name}/${testCase.name} to ${next} from the flaky tests card.`,
          },
        ],
      });
    } catch (error) {
      fail(`Couldn't update the test: ${error}`);
    }
  };
  return action;
}

function testCaseRow(handle: Card, testCase: FlakyTestCase, rerender: () => void): HTMLElement {
  const title = el("div", { "data-part": "row-title" }, [testCase.name]);
  if (testCase.state === "muted")
    title.append(badge({ label: "Quarantined", icon: "volume-3", color: "warning", style: "light-fill" }));

  const detail = [
    [testCase.module_name, testCase.suite_name].filter(Boolean).join(" • "),
    `${testCase.flaky_runs_count.toLocaleString()} flaky ${testCase.flaky_runs_count === 1 ? "run" : "runs"}`,
    testCase.last_flaky_at ? `last ${fromNow(testCase.last_flaky_at)}` : null,
  ].filter(Boolean);

  const open = el("a", { href: testCase.dashboard_url, "data-part": "row-link" }, [
    title,
    el("span", { "data-part": "row-detail" }, [detail.join(" · ")]),
  ]);
  open.onclick = (event) => {
    event.preventDefault();
    handle.app.openLink({ url: testCase.dashboard_url });
  };

  return el("div", { "data-part": "row" }, [
    el("div", { "data-part": "row-line" }, [
      open,
      quarantineButton(handle, testCase, (state) => {
        testCase.state = state;
        rerender();
      }),
    ]),
  ]);
}

function render(data: FlakyTests, handle: Card, selected: Selected = "flagged_test_cases") {
  const { app, root } = handle;
  const rerender = () => render(data, handle, selected);
  const metric = data[selected];
  const chartEl = el("div", { "data-part": "chart" });
  const widgetFor = WIDGETS.find((w) => w.key === selected)!;

  const sections: HTMLElement[] = [
    pageHeader(app, {
      title: "Flaky Tests",
      subtitle: [el("span", { "data-part": "meta" }, [`${data.account_handle}/${data.project_handle}`])],
      actions: [
        buttonGroup(PERIODS, data.period, (period) =>
          recall<FlakyTests>(
            handle,
            "get_flaky_tests",
            {
              account_handle: data.account_handle,
              project_handle: data.project_handle,
              period,
              environment: data.environment,
            },
            "Couldn't load flaky tests",
            (next) => render(next, handle, selected),
          ),
        ),
      ],
      url: data.dashboard_url,
    }),
    card(
      {
        icon: "chart-arcs",
        title: `Last ${data.period.replace("d", "")} days`,
        actions: [caption(`Trends ${data.trend_label}`)],
      },
      [
        widgetRow(
          WIDGETS.map(({ key, title, legend }) =>
            widget({
              title,
              legend,
              value: data[key].count.toLocaleString(),
              trend: data[key].trend,
              trendType: "inverse",
              selected: selected === key,
              onSelect: () => render(data, handle, key),
            }),
          ),
        ),
        cardSection({ "data-part": "analytics-chart" }, [chartEl]),
      ],
    ),
  ];

  if (data.test_cases.length > 0) {
    const more = data.total_count - data.test_cases.length;
    const children: Node[] = [
      el(
        "div",
        { "data-part": "rows" },
        data.test_cases.map((tc) => testCaseRow(handle, tc, rerender)),
      ),
    ];
    if (more > 0) children.push(el("span", { "data-part": "more" }, [`${more} more flaky tests in Tuist`]));
    sections.push(card({ icon: "alert-triangle", title: "Flakiest tests" }, [cardSection({}, children)]));
  }

  root.dataset.state = "ready";
  root.replaceChildren(...sections);
  mountLineChart(chartEl, {
    name: widgetFor.title,
    dates: metric.dates,
    values: metric.values,
    token: `noora-chart-${widgetFor.legend}`,
    format: (v) => `${v}`,
  });
}

mountCard({
  name: "Tuist flaky tests",
  errorTitle: "Couldn't load flaky tests",
  render(result, handle) {
    const data = result.structuredContent as unknown as FlakyTests;
    if (!data?.flagged_test_cases) return explain(handle.root, "No flaky tests", "The tool returned no data.");
    if (data.total_count === 0 && data.flaky_test_case_runs.count === 0) {
      return explain(
        handle.root,
        "No flaky tests",
        "Tuist hasn't flagged any test in this project as flaky in this period.",
        "circle-check",
      );
    }
    render(data, handle);
  },
});
