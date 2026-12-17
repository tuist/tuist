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
  "devices": devices,
  "devices-down": devices_down,
  "external-link": external_link,
  "git-branch": git_branch,
  "settings": settings,
  "user": user,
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

/** `Noora.Card.card/1` */
export function card(opts: { icon: string; title: string }, children: Node[]): HTMLElement {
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
