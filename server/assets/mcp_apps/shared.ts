/**
 * What every Tuist MCP Apps card shares: connecting to the host, following its
 * theme, the empty and error states, and the dashboard's formatters.
 */
import { App, type McpUiHostContext } from "@modelcontextprotocol/ext-apps/app-with-deps";
import type { CallToolResult } from "@modelcontextprotocol/client";
import { badge, button, card, cardSection, icon } from "./noora";

export type { CallToolResult };

export function el<K extends keyof HTMLElementTagNameMap>(
  tagName: K,
  attrs: Record<string, string> = {},
  children: (Node | string)[] = [],
): HTMLElementTagNameMap[K] {
  const node = document.createElement(tagName);
  for (const [key, value] of Object.entries(attrs)) node.setAttribute(key, value);
  node.append(...children);
  return node;
}

// Noora switches themes through `color-scheme` and `data-theme` on <html>.
function applyTheme(theme: "light" | "dark") {
  document.documentElement.dataset.theme = theme;
  document.documentElement.style.colorScheme = theme;
  themeListeners.forEach((listener) => listener());
}

const themeListeners: (() => void)[] = [];

/** Runs `listener` after the host switches between light and dark, such as to redraw a chart. */
export function onThemeChange(listener: () => void) {
  themeListeners.push(listener);
}

export interface Card {
  app: App;
  root: HTMLElement;
}

/**
 * Connects the card to the host and renders each tool result with `render`.
 * A failed tool call shows `errorTitle` with the tool's message.
 */
export function mountCard(opts: {
  name: string;
  errorTitle: string;
  render: (result: CallToolResult, card: Card) => void;
}): Card {
  const root = document.querySelector<HTMLElement>(".tuist-app")!;
  const app = new App({ name: opts.name, version: "0.3.0" });
  const handle = { app, root };

  applyTheme(matchMedia("(prefers-color-scheme: dark)").matches ? "dark" : "light");

  app.ontoolresult = (result) => {
    if (result.isError) {
      explain(root, opts.errorTitle, toolErrorText(result));
    } else {
      opts.render(result, handle);
    }
  };
  app.onhostcontextchanged = (ctx: McpUiHostContext) => {
    if (ctx.theme) applyTheme(ctx.theme);
  };
  app.onerror = console.error;
  app.connect().then(() => {
    const theme = app.getHostContext()?.theme;
    if (theme) applyTheme(theme);
  });

  return handle;
}

export function toolErrorText(result: CallToolResult): string {
  const text = result.content?.find((c) => c.type === "text");
  return text && "text" in text ? text.text : "The tool call failed.";
}

/** The dashboard's "nothing to show" explanation, used for empty and error states. */
export function explain(root: HTMLElement, title: string, subtitle: string, iconName = "alert-circle") {
  root.dataset.state = "empty";
  root.replaceChildren(
    card({ icon: iconName, title: "Tuist" }, [
      cardSection({}, [
        el("div", { "data-part": "explanation" }, [
          el("h2", { "data-part": "title" }, [title]),
          el("span", { "data-part": "subtitle" }, [subtitle]),
        ]),
      ]),
    ]),
  );
}

/**
 * The page header every card opens with, like the dashboard's detail pages:
 * a title, a line of context below it, and an Open in Tuist button.
 */
export function pageHeader(
  app: App,
  opts: {
    title: string;
    leading?: Node;
    subtitle?: (Node | string)[];
    badges?: Node[];
    actions?: Node[];
    url?: string;
  },
): HTMLElement {
  const titleRow = el("div", { "data-part": "title-row" }, [
    ...(opts.leading ? [opts.leading] : []),
    el("h1", { "data-part": "title" }, [opts.title]),
    ...(opts.badges ?? []),
  ]);
  const identity = el("div", { "data-part": "identity" }, [titleRow]);
  if (opts.subtitle?.length) identity.append(el("div", { "data-part": "subtitle" }, opts.subtitle));

  const header = el("div", { "data-part": "header" }, [identity]);
  const actions: Node[] = [...(opts.actions ?? [])];
  if (opts.url) {
    const open = button({ label: "Open in Tuist", variant: "secondary", icon: "external-link" });
    open.onclick = () => app.openLink({ url: opts.url! });
    actions.push(open);
  }
  if (actions.length) header.append(el("div", { "data-part": "actions" }, actions));
  return header;
}

/** A labelled value with an optional icon, for the header's context line. */
export function meta(text: string, iconName?: string): HTMLElement {
  return el("span", { "data-part": "meta" }, iconName ? [icon(iconName), text] : [text]);
}

export type TrendType = "regular" | "inverse" | "neutral";

/** `TuistWeb.Components.TrendBadge`: the change in percent, green when it is good for `type`. */
export function trendBadge(value: number, type: TrendType = "regular"): HTMLElement {
  const rounded = Math.round(value * 10) / 10;
  const formatted =
    Math.abs(rounded) < 0.1 && rounded !== 0 ? "0.0" : rounded.toFixed(Math.abs(rounded) >= 1000 ? 0 : 1);
  const color =
    type === "neutral" || value === 0 ? "neutral" : value > 0 === (type === "regular") ? "success" : "destructive";
  return badge({
    label: value === 0 ? "No change" : value > 0 ? `+${formatted}%` : `${formatted}%`,
    icon: value === 0 ? undefined : value > 0 ? "trending-up" : "trending-down",
    color,
    style: "light-fill",
    size: "medium",
  });
}

/**
 * `TuistWeb.Widget.widget/1`: a legend, a title, a large value and the trend
 * since the previous period, styled by the dashboard's own `widget.css`. With
 * `onSelect`, it is a selectable widget that switches the chart below it.
 */
export function widget(opts: {
  title: string;
  value: string | null;
  legend?: string;
  trend?: number | null;
  trendType?: TrendType;
  trendLabel?: string;
  emptyLabel?: string;
  selected?: boolean;
  onSelect?: () => void;
}): HTMLElement {
  const section = el("div", { class: "noora-card__section tuist-widget" });
  const header = el("div", { "data-part": "header" });
  if (opts.legend) header.append(el("div", { "data-color": opts.legend, "data-part": "legend" }));
  header.append(el("div", { "data-part": "title" }, [el("span", { "data-part": "label" }, [opts.title])]));
  section.append(header);

  if (opts.value === null) {
    section.dataset.empty = "true";
    section.append(el("span", { "data-part": "empty-label" }, [opts.emptyLabel ?? "No data yet"]));
  } else {
    section.append(el("span", { "data-part": "value" }, [opts.value]));
    if (typeof opts.trend === "number" && Number.isFinite(opts.trend)) {
      section.append(
        el("div", { "data-part": "trend" }, [
          trendBadge(opts.trend, opts.trendType),
          ...(opts.trendLabel ? [el("span", { "data-part": "label" }, [opts.trendLabel])] : []),
        ]),
      );
    }
  }

  if (!opts.onSelect) return section;
  const link = el("div", { role: "button", tabindex: "0", class: "tuist-widget-link" }, [section]);
  if (opts.selected) link.setAttribute("data-selected", "");
  const select = opts.onSelect;
  link.onclick = select;
  link.onkeydown = (event) => {
    if (event.key === "Enter") select();
  };
  return link;
}

/** The comparison a card's trends make, said once in its header instead of under every widget. */
export function caption(text: string): HTMLElement {
  return el("span", { "data-part": "caption" }, [text]);
}

/** A row of widgets, as on the dashboard's analytics cards. */
export function widgetRow(items: HTMLElement[]): HTMLElement {
  return el("div", { "data-part": "widgets" }, items);
}

/** Noora's `formatSeconds`, from milliseconds. */
export function formatDuration(milliseconds: number): string {
  const seconds = milliseconds / 1000;
  if (seconds < 1) return `${Math.round(milliseconds)}ms`;
  if (seconds < 60) return `${Math.round(seconds * 10) / 10}s`;
  if (seconds < 3600) {
    const minutes = Math.floor(seconds / 60);
    const rest = Math.floor(seconds % 60);
    return rest === 0 ? `${minutes}m` : `${minutes}m ${rest}s`;
  }
  const hours = Math.floor(seconds / 3600);
  const minutes = Math.floor((seconds % 3600) / 60);
  return minutes === 0 ? `${hours}h` : `${hours}h ${minutes}m`;
}

export function formatBytes(bytes: number): string {
  if (bytes >= 1_000_000_000) return `${(bytes / 1_000_000_000).toFixed(1)} GB`;
  if (bytes >= 1_000_000) return `${(bytes / 1_000_000).toFixed(1)} MB`;
  if (bytes >= 1_000) return `${(bytes / 1_000).toFixed(0)} KB`;
  return `${bytes} B`;
}

export function formatDate(iso: string): string {
  return new Intl.DateTimeFormat(undefined, { dateStyle: "medium", timeStyle: "short" }).format(new Date(iso));
}

export function formatPercent(value: number): string {
  return `${Math.round(value * 10) / 10}%`;
}

/**
 * Resolves a Noora color token to the hex ECharts needs, for the current
 * theme: through a probe element (which resolves `light-dark()`), then a
 * canvas pixel (which converts `oklch()`).
 */
export function nooraColor(token: string): string {
  const probe = document.createElement("span");
  probe.style.color = `var(--${token})`;
  document.body.append(probe);
  const color = getComputedStyle(probe).color;
  probe.remove();
  const canvas = document.createElement("canvas");
  canvas.width = canvas.height = 1;
  const ctx = canvas.getContext("2d")!;
  ctx.fillStyle = color;
  ctx.fillRect(0, 0, 1, 1);
  const [r, g, b] = ctx.getImageData(0, 0, 1, 1).data;
  return `#${[r, g, b].map((v) => v.toString(16).padStart(2, "0")).join("")}`;
}

/** The dashboard's chart tooltip markup (`noora-chart-tooltip` in Noora's Chart hook). */
export function chartTooltip(title: string, rows: { color: string; label: string; value: string }[]): string {
  const escape = (s: string) => s.replace(/[&<>"]/g, (c) => `&#${c.charCodeAt(0)};`);
  return `<div class="noora-chart-tooltip"><span data-part="title">${escape(title)}</span><div class="noora-content-divider"><div data-part="line"></div></div>${rows
    .map(
      (row) =>
        `<div data-part="series-item"><span data-part="dot" style="--color: ${escape(row.color)}"></span><span data-part="label">${escape(row.label)}</span><span data-part="value">${escape(row.value)}</span></div>`,
    )
    .join("")}</div>`;
}

export const PERIODS = [
  { label: "7 days", value: "7d" },
  { label: "30 days", value: "30d" },
  { label: "90 days", value: "90d" },
];

/** Calls `name` again from the card, such as for another period, dimming the card until its result renders. */
export async function recall<T>(
  { app, root }: Card,
  name: string,
  args: Record<string, unknown>,
  errorTitle: string,
  render: (data: T) => void,
) {
  root.style.opacity = "0.6";
  try {
    const result = await app.callServerTool({ name, arguments: args });
    if (result.isError) explain(root, errorTitle, toolErrorText(result));
    else render(result.structuredContent as unknown as T);
  } catch (error) {
    explain(root, errorTitle, String(error));
  } finally {
    root.style.opacity = "";
  }
}

/** How long ago `iso` was, as the dashboard's `DateFormatter.from_now`. */
export function fromNow(iso: string): string {
  const seconds = (Date.now() - new Date(iso).getTime()) / 1000;
  const format = new Intl.RelativeTimeFormat(undefined, { numeric: "auto" });
  for (const [unit, size] of [
    ["year", 31_536_000],
    ["month", 2_592_000],
    ["day", 86_400],
    ["hour", 3_600],
    ["minute", 60],
  ] as const) {
    if (seconds >= size) return format.format(-Math.floor(seconds / size), unit);
  }
  return "just now";
}
