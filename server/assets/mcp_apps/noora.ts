/**
 * DOM builders that produce the markup Noora's Phoenix components render
 * (`noora/lib/noora/*.ex`), so `noora.css` styles them exactly as on the
 * dashboard. Keep them in sync with those templates.
 */
import brand_android from "noora/icons/brand-android.svg";
import brand_apple from "noora/icons/brand-apple.svg";
import device_desktop from "noora/icons/device-desktop.svg";
import device_desktop_share from "noora/icons/device-desktop-share.svg";
import device_laptop from "noora/icons/device-laptop.svg";
import device_mobile from "noora/icons/device-mobile.svg";
import device_mobile_share from "noora/icons/device-mobile-share.svg";
import device_vision_pro from "noora/icons/device-vision-pro.svg";
import device_vision_pro_share from "noora/icons/device-vision-pro-share.svg";
import device_watch from "noora/icons/device-watch.svg";
import device_watch_share from "noora/icons/device-watch-share.svg";
import devices from "noora/icons/devices.svg";
import devices_down from "noora/icons/devices-down.svg";
import external_link from "noora/icons/external-link.svg";
import git_branch from "noora/icons/git-branch.svg";
import settings from "noora/icons/settings.svg";
import user from "noora/icons/user.svg";
import alert_circle from "noora/icons/alert-circle.svg";
import alert_triangle from "noora/icons/alert-triangle.svg";
import circle_check from "noora/icons/circle-check.svg";
import circle_x from "noora/icons/circle-x.svg";
import clock_hour_4 from "noora/icons/clock-hour-4.svg";
import git_commit from "noora/icons/git-commit.svg";
import history from "noora/icons/history.svg";
import package_icon from "noora/icons/package.svg";
import player_pause from "noora/icons/player-pause.svg";
import stack_2 from "noora/icons/stack-2.svg";
import timeline_event from "noora/icons/timeline-event.svg";
import trending_up from "noora/icons/trending-up.svg";
import trending_down from "noora/icons/trending-down.svg";
import hammer from "noora/icons/hammer.svg";
import chart_column from "noora/icons/chart-column.svg";
import file from "noora/icons/file.svg";
import download from "noora/icons/download.svg";
import chart_donut_4 from "noora/icons/chart_donut_4.svg";
import chart_arcs from "noora/icons/chart-arcs.svg";
import player_play from "noora/icons/player-play.svg";
import volume_3 from "noora/icons/volume-3.svg";
import player_track_next from "noora/icons/player-track-next.svg";
import bulb from "noora/icons/bulb.svg";
import alert_hexagon from "noora/icons/alert-hexagon.svg";
import cancel from "noora/icons/cancel.svg";
import brand_tuist from "noora/icons/brand-tuist.svg";
import filter_icon from "noora/icons/filter.svg";
import database from "noora/icons/database.svg";

// The same SVG files `Noora.Icon` compiles in. Import only what the card
// uses: the full set is 300 KB.
const iconsByName: Record<string, string> = {
  "brand-android": brand_android,
  "brand-apple": brand_apple,
  "device-desktop": device_desktop,
  "device-desktop-share": device_desktop_share,
  "device-laptop": device_laptop,
  "device-mobile": device_mobile,
  "device-mobile-share": device_mobile_share,
  "device-vision-pro": device_vision_pro,
  "device-vision-pro-share": device_vision_pro_share,
  "device-watch": device_watch,
  "device-watch-share": device_watch_share,
  devices: devices,
  "devices-down": devices_down,
  "external-link": external_link,
  "git-branch": git_branch,
  settings: settings,
  user: user,
  "alert-circle": alert_circle,
  "alert-triangle": alert_triangle,
  "circle-check": circle_check,
  "circle-x": circle_x,
  "clock-hour-4": clock_hour_4,
  "git-commit": git_commit,
  history: history,
  package: package_icon,
  "player-pause": player_pause,
  "stack-2": stack_2,
  "timeline-event": timeline_event,
  "trending-up": trending_up,
  "trending-down": trending_down,
  hammer: hammer,
  "chart-column": chart_column,
  file: file,
  download: download,
  "chart-donut-4": chart_donut_4,
  "chart-arcs": chart_arcs,
  "player-play": player_play,
  "volume-3": volume_3,
  "player-track-next": player_track_next,
  bulb: bulb,
  "alert-hexagon": alert_hexagon,
  cancel: cancel,
  "brand-tuist": brand_tuist,
  filter: filter_icon,
  database: database,
};

function fromHTML(html: string): Element {
  const template = document.createElement("template");
  template.innerHTML = html.trim();
  return template.content.firstElementChild!;
}

/** `<.icon name="..." />`, by file name (`device-mobile`, not `device_mobile`). */
export function icon(name: string): Element {
  const svg = iconsByName[name];
  if (!svg) throw new Error(`Unknown Noora icon: ${name}`);
  return fromHTML(svg);
}

function iconPart(name: string): HTMLElement {
  const wrapper = document.createElement("div");
  wrapper.dataset.part = "icon";
  wrapper.append(icon(name));
  return wrapper;
}

/** `Noora.Button.button/1` with an `icon_left` slot. */
export function button(opts: {
  label: string;
  variant?: "primary" | "secondary" | "destructive";
  size?: "small" | "medium" | "large";
  icon?: string;
}): HTMLButtonElement {
  const node = document.createElement("button");
  node.type = "button";
  node.className = "noora-button";
  node.dataset.variant = opts.variant ?? "primary";
  node.dataset.size = opts.size ?? "medium";
  if (opts.icon) node.append(icon(opts.icon));
  const text = document.createElement("span");
  text.textContent = opts.label;
  node.append(text);
  return node;
}

/** `Noora.Tag.tag/1` */
export function tag(opts: { label: string; icon?: string }): HTMLElement {
  const node = document.createElement("div");
  node.className = "noora-tag";
  if (opts.icon) node.append(iconPart(opts.icon));
  const text = document.createElement("span");
  text.dataset.part = "label";
  text.textContent = opts.label;
  node.append(text);
  return node;
}

/** `Noora.Badge.badge/1` with an `icon` slot. */
export function badge(opts: {
  label: string;
  icon?: string;
  color?: string;
  style?: "fill" | "light-fill";
  size?: "small" | "medium" | "large";
}): HTMLElement {
  const node = document.createElement("span");
  node.className = "noora-badge";
  node.dataset.style = opts.style ?? "fill";
  node.dataset.color = opts.color ?? "neutral";
  node.dataset.size = opts.size ?? "small";
  // Phoenix renders `data-icon={true}` as a bare attribute and omits false.
  if (opts.icon) {
    node.setAttribute("data-icon", "");
    node.append(iconPart(opts.icon));
  }
  const text = document.createElement("span");
  text.textContent = opts.label;
  node.append(text);
  return node;
}

/** `Noora.Card.card/1`, with its `actions` slot. */
export function card(opts: { icon: string; title: string; actions?: Node[] }, children: Node[]): HTMLElement {
  const node = document.createElement("div");
  node.className = "noora-card";
  const title = document.createElement("span");
  title.dataset.part = "title";
  title.textContent = opts.title;
  const iconWithTitle = document.createElement("div");
  iconWithTitle.dataset.part = "icon-with-title";
  iconWithTitle.append(iconPart(opts.icon), title);
  const header = document.createElement("div");
  header.dataset.part = "header";
  header.append(iconWithTitle);
  if (opts.actions?.length) {
    const actions = document.createElement("div");
    actions.dataset.part = "actions";
    actions.append(...opts.actions);
    header.append(actions);
  }
  node.append(header, ...children);
  return node;
}

/** `Noora.Card.card_section/1` */
export function cardSection(attrs: Record<string, string>, children: Node[]): HTMLElement {
  const node = document.createElement("div");
  node.className = "noora-card__section";
  for (const [key, value] of Object.entries(attrs)) node.setAttribute(key, value);
  node.append(...children);
  return node;
}

/** `Noora.ButtonGroup.button_group/1` without its animated indicator, which needs Noora's JavaScript. */
export function buttonGroup(
  items: { label: string; value: string }[],
  selected: string,
  onSelect: (value: string) => void,
): HTMLElement {
  const group = document.createElement("div");
  group.className = "noora-button-group";
  group.dataset.size = "small";
  for (const item of items) {
    const node = document.createElement("button");
    node.type = "button";
    node.className = "noora-button-group-item";
    if (item.value === selected) node.setAttribute("data-selected", "");
    const text = document.createElement("span");
    text.dataset.part = "label";
    text.textContent = item.label;
    node.append(text);
    node.onclick = () => {
      group.querySelectorAll("[data-selected]").forEach((n) => n.removeAttribute("data-selected"));
      node.setAttribute("data-selected", "");
      onSelect(item.value);
    };
    group.append(node);
  }
  return group;
}

/** `Noora.Badge.status_badge/1` with its status icon. */
export function statusBadge(status: "success" | "error" | "warning" | "attention" | "disabled", label: string) {
  const icons = {
    success: "circle-check",
    error: "alert-circle",
    warning: "alert-hexagon",
    attention: "alert-triangle",
    disabled: "cancel",
  };
  const node = document.createElement("span");
  node.className = "noora-status-badge";
  node.dataset.status = status;
  node.dataset.type = "icon";
  const iconWrapper = document.createElement("span");
  iconWrapper.dataset.part = "icon";
  iconWrapper.append(icon(icons[status]));
  const text = document.createElement("span");
  text.dataset.part = "label";
  text.textContent = label;
  node.append(iconWrapper, text);
  return node;
}

/** `Noora.Table.status_badge_cell/1` */
export function statusBadgeCell(status: Parameters<typeof statusBadge>[0], label: string): HTMLElement {
  const node = document.createElement("div");
  node.dataset.part = "cell";
  node.dataset.type = "status_badge";
  node.append(statusBadge(status, label));
  return node;
}

/** `Noora.Table.text_cell/1` */
export function textCell(label: string, opts: { icon?: string; sublabel?: string } = {}): HTMLElement {
  const node = document.createElement("div");
  node.dataset.part = "cell";
  node.dataset.type = "text";
  if (opts.icon) node.append(iconPart(opts.icon));
  const text = document.createElement("span");
  text.dataset.part = "label";
  text.textContent = label;
  node.append(text);
  if (opts.sublabel) {
    const sub = document.createElement("span");
    sub.dataset.part = "sublabel";
    sub.textContent = opts.sublabel;
    node.append(sub);
  }
  return node;
}

/** `Noora.Table.table/1` without sorting, paging or its scrollbar hook. Each cell is a `*_cell` builder's node. */
export function table(columns: string[], rows: Node[][]): HTMLElement {
  const node = document.createElement("div");
  node.className = "noora-table";
  const scroll = document.createElement("div");
  scroll.dataset.part = "scroll-container";
  const tableEl = document.createElement("table");
  const head = document.createElement("thead");
  const headRow = document.createElement("tr");
  for (const label of columns) {
    const th = document.createElement("th");
    const span = document.createElement("span");
    span.textContent = label;
    th.append(span);
    headRow.append(th);
  }
  head.append(headRow);
  const body = document.createElement("tbody");
  for (const cells of rows) {
    const tr = document.createElement("tr");
    for (const cell of cells) {
      const td = document.createElement("td");
      td.append(cell);
      tr.append(td);
    }
    body.append(tr);
  }
  tableEl.append(head, body);
  scroll.append(tableEl);
  node.append(scroll);
  return node;
}

/** `Noora.Alert.alert/1` at size medium, for the error status unless `status` says otherwise. */
export function alert(title: string, status: "error" | "warning" = "error"): HTMLElement {
  const node = document.createElement("div");
  node.className = "noora-alert";
  node.dataset.type = "secondary";
  node.dataset.status = status;
  node.dataset.size = "medium";
  const text = document.createElement("span");
  text.dataset.part = "title";
  text.textContent = title;
  node.append(iconPart(status === "error" ? "alert-circle" : "alert-triangle"), text);
  return node;
}
