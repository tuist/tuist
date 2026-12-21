/**
 * Module cache card for `get_module_cache_analytics`, a compact version of the
 * Module Cache page (`TuistWeb.ModuleCacheLive`): its hit rate, hits and misses
 * widgets with their trends, each selecting the chart below, and the modules
 * that missed most, split into their own changes and changes upstream.
 */
import "./module_cache.css";
import { buttonGroup, card, cardSection } from "./noora";
import { mountLineChart } from "./chart";
import {
  PERIODS,
  caption,
  el,
  explain,
  formatPercent,
  mountCard,
  pageHeader,
  recall,
  widget,
  widgetRow,
  type Card,
} from "./shared";

interface Metric {
  value: number;
  trend: number | null;
  dates: string[];
  values: number[];
}

interface Module {
  name: string;
  misses: number;
  hit_rate: number;
  self_changes: number;
  dependency_induced: number;
  dashboard_url: string;
}

interface ModuleCache {
  account_handle: string;
  project_handle: string;
  period: string;
  environment: string;
  git_branch: string | null;
  dashboard_url: string;
  trend_label: string;
  hit_rate: Metric;
  hits: Metric;
  misses: Metric;
  most_missed: Module[];
}

type Selected = "hit_rate" | "hits" | "misses";

// The page's widgets, with its legend colors and trend directions.
const WIDGETS: { key: Selected; title: string; legend: string; trendType: "regular" | "inverse" }[] = [
  { key: "hit_rate", title: "Cache hit rate", legend: "primary", trendType: "regular" },
  { key: "hits", title: "Cache hits", legend: "secondary", trendType: "regular" },
  { key: "misses", title: "Cache misses", legend: "destructive", trendType: "inverse" },
];

const formatValue = (key: Selected, v: number) => (key === "hit_rate" ? formatPercent(v) : v.toLocaleString());

function moduleRow(handle: Card, module: Module, widest: number): HTMLElement {
  const known = module.self_changes + module.dependency_induced;
  const share = (n: number) => `${(n / Math.max(widest, 1)) * 100}%`;
  const open = el("a", { href: module.dashboard_url, "data-part": "row-link" }, [
    el("div", { "data-part": "row-title" }, [module.name]),
    el("span", { "data-part": "row-detail" }, [
      `${module.misses.toLocaleString()} ${module.misses === 1 ? "miss" : "misses"} · ${formatPercent(module.hit_rate)} hit rate`,
      ...(known > 0 ? [` · ${module.self_changes} own, ${module.dependency_induced} upstream`] : []),
    ]),
  ]);
  open.onclick = (event) => {
    event.preventDefault();
    handle.app.openLink({ url: module.dashboard_url });
  };

  // The misses as a bar, relative to the module that missed most: own changes, then upstream, then the rest.
  const bar = el("div", { "data-part": "miss-bar", title: `${module.misses} misses` }, [
    el("span", { "data-part": "self", style: `width: ${share(module.self_changes)}` }),
    el("span", { "data-part": "upstream", style: `width: ${share(module.dependency_induced)}` }),
    el("span", { "data-part": "other", style: `width: ${share(module.misses - known)}` }),
  ]);

  return el("div", { "data-part": "row" }, [open, bar]);
}

function render(data: ModuleCache, handle: Card, selected: Selected = "hit_rate") {
  const { app, root } = handle;
  const chartEl = el("div", { "data-part": "chart" });
  const selectedWidget = WIDGETS.find((w) => w.key === selected)!;
  const scope = [
    data.environment === "ci" ? "CI" : data.environment === "local" ? "Local" : null,
    data.git_branch,
  ].filter(Boolean);

  const sections: HTMLElement[] = [
    pageHeader(app, {
      title: "Module Cache",
      subtitle: [
        el("span", { "data-part": "meta" }, [[`${data.account_handle}/${data.project_handle}`, ...scope].join(" · ")]),
      ],
      actions: [
        buttonGroup(PERIODS, data.period, (period) =>
          recall<ModuleCache>(
            handle,
            "get_module_cache_analytics",
            {
              account_handle: data.account_handle,
              project_handle: data.project_handle,
              period,
              environment: data.environment,
              ...(data.git_branch ? { git_branch: data.git_branch } : {}),
            },
            "Couldn't load module cache analytics",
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
          WIDGETS.map(({ key, title, legend, trendType }) =>
            widget({
              title,
              legend,
              value: formatValue(key, data[key].value),
              trend: data[key].trend,
              trendType,
              selected: selected === key,
              onSelect: () => render(data, handle, key),
            }),
          ),
        ),
        cardSection({ "data-part": "analytics-chart" }, [chartEl]),
      ],
    ),
  ];

  if (data.most_missed.length > 0) {
    const widest = Math.max(...data.most_missed.map((m) => m.misses));
    sections.push(
      card({ icon: "database", title: "Most missed modules" }, [
        cardSection({}, [
          el("div", { "data-part": "legend" }, [
            el("span", { "data-part": "item", style: "--color: var(--noora-chart-destructive)" }, [
              el("span", { "data-part": "dot" }),
              "Own changes",
            ]),
            el("span", { "data-part": "item", style: "--color: var(--noora-chart-secondary)" }, [
              el("span", { "data-part": "dot" }),
              "Upstream changes",
            ]),
            el("span", { "data-part": "item", style: "--color: var(--noora-surface-label-disabled)" }, [
              el("span", { "data-part": "dot" }),
              "Other",
            ]),
          ]),
          el(
            "div",
            { "data-part": "rows" },
            data.most_missed.map((m) => moduleRow(handle, m, widest)),
          ),
        ]),
      ]),
    );
  }

  root.dataset.state = "ready";
  root.replaceChildren(...sections);
  mountLineChart(chartEl, {
    name: selectedWidget.title,
    dates: data[selected].dates,
    // A day without cacheable modules has no hit rate: a gap, not 0%.
    values:
      selected === "hit_rate"
        ? data.hit_rate.values.map((v, i) => (data.hits.values[i] + data.misses.values[i] === 0 ? null : v))
        : data[selected].values,
    token: `noora-chart-${selectedWidget.legend}`,
    format: (v) => formatValue(selected, v),
    max: selected === "hit_rate" ? 100 : undefined,
  });
}

mountCard({
  name: "Tuist module cache",
  errorTitle: "Couldn't load module cache analytics",
  render(result, handle) {
    const data = result.structuredContent as unknown as ModuleCache;
    if (!data?.hit_rate) return explain(handle.root, "No module cache analytics", "The tool returned no data.");
    if (data.hits.value === 0 && data.misses.value === 0) {
      return explain(
        handle.root,
        "No cached modules in this period",
        "No tuist generate or tuist cache run used the module cache in the selected period.",
        "database",
      );
    }
    render(data, handle);
  },
});
