/**
 * Tuist preview install card. Renders the structured result of `get_preview`
 * (a preview) or `get_latest_preview` (`{ preview: preview | null }`), laid
 * out like the dashboard's preview page (`TuistWeb.PreviewLive`).
 */
import { App, type McpUiHostContext } from "@modelcontextprotocol/ext-apps/app-with-deps";
import qrcode from "qrcode-generator";
import "./preview.css";
import { button, badge, card, cardSection, icon, tag } from "./noora";
import appIconPlaceholderSvg from "../../priv/static/app/images/app-icon-placeholder.svg";

// SVGs load as text for the Noora icons, so the placeholder becomes a data URL here.
const appIconPlaceholder = `data:image/svg+xml,${encodeURIComponent(appIconPlaceholderSvg)}`;

interface Preview {
  id: string;
  url: string;
  icon_url: string;
  version: string | null;
  bundle_identifier: string | null;
  display_name: string | null;
  git_commit_sha: string | null;
  git_branch: string | null;
  track: string | null;
  supported_platforms: string[];
  inserted_at: string;
  created_from_ci: boolean;
  created_by: { id: number; handle: string } | null;
  builds: { build_version: string | null }[];
}

// `Tuist.AppBuilds.platform_string/1` and `TuistWeb.Previews.PlatformIcon`.
const PLATFORMS: Record<string, { label: string; icon: string }> = {
  ios: { label: "iOS", icon: "device-mobile" },
  ios_simulator: { label: "iOS Simulator", icon: "device-mobile-share" },
  tvos: { label: "tvOS", icon: "device-desktop" },
  tvos_simulator: { label: "tvOS Simulator", icon: "device-desktop-share" },
  watchos: { label: "watchOS", icon: "device-watch" },
  watchos_simulator: { label: "watchOS Simulator", icon: "device-watch-share" },
  visionos: { label: "visionOS", icon: "device-vision-pro" },
  visionos_simulator: { label: "visionOS Simulator", icon: "device-vision-pro-share" },
  macos: { label: "macOS", icon: "device-laptop" },
  android: { label: "Android", icon: "brand-android" },
  linux: { label: "Linux", icon: "device-laptop" },
};

const root = document.getElementById("tuist-preview")!;
const app = new App({ name: "Tuist preview", version: "0.2.0" });

function el<K extends keyof HTMLElementTagNameMap>(
  tagName: K,
  attrs: Record<string, string> = {},
  children: (Node | string)[] = [],
): HTMLElementTagNameMap[K] {
  const node = document.createElement(tagName);
  for (const [key, value] of Object.entries(attrs)) node.setAttribute(key, value);
  node.append(...children);
  return node;
}

function qrSvg(text: string): string {
  const qr = qrcode(0, "M");
  qr.addData(text);
  qr.make();
  return qr.createSvgTag({ cellSize: 4, margin: 0, scalable: true });
}

function metadata(title: string, value: Node): HTMLElement {
  return el("div", { "data-part": "metadata" }, [el("div", { "data-part": "title" }, [title]), value]);
}

function label(text: string, iconName?: string): HTMLElement {
  return el("span", { "data-part": "label" }, iconName ? [icon(iconName), text] : [text]);
}

function header(preview: Preview, name: string): HTMLElement {
  const appIcon = el("img", { "data-part": "icon", alt: `${name} icon`, src: preview.icon_url });
  appIcon.onerror = () => (appIcon.src = appIconPlaceholder);

  const android = preview.supported_platforms.length === 1 && preview.supported_platforms[0] === "android";
  const identity = el("div", { "data-part": "identity" }, [el("h1", { "data-part": "title" }, [name])]);
  if (preview.version) {
    identity.append(
      el("div", { "data-part": "version" }, [
        icon(android ? "device-mobile" : "brand-apple"),
        el("span", {}, [`V ${preview.version}`]),
      ]),
    );
  }

  const open = button({ label: "Open in Tuist", variant: "secondary", icon: "external-link" });
  open.onclick = () => app.openLink({ url: preview.url });

  return el("div", { "data-part": "header" }, [appIcon, identity, el("div", { "data-part": "actions" }, [open])]);
}

// The dashboard's Install and Details cards in one: the QR code beside the
// metadata grid, so neither half is mostly empty in a chat-width frame.
function installCard(preview: Preview): HTMLElement {
  const android = preview.supported_platforms.length === 1 && preview.supported_platforms[0] === "android";
  const qr = el("div", { "data-part": "qr-code", role: "img", "aria-label": "QR code" });
  qr.innerHTML = qrSvg(preview.url);

  const platforms = el(
    "div",
    { "data-part": "supported-platforms" },
    [...preview.supported_platforms]
      .sort()
      .map((p) => tag({ label: PLATFORMS[p]?.label ?? p, icon: PLATFORMS[p]?.icon ?? "devices" })),
  );
  // `TuistWeb.Previews.RanByBadge`, through `badge_cell`, which defaults to medium.
  const createdBy =
    preview.created_from_ci || !preview.created_by
      ? badge({ label: "CI", icon: "settings", color: "information", style: "light-fill", size: "medium" })
      : badge({
          label: preview.created_by.handle,
          icon: "user",
          color: "primary",
          style: "light-fill",
          size: "medium",
        });
  const ranAt = new Intl.DateTimeFormat(undefined, { dateStyle: "medium", timeStyle: "short" }).format(
    new Date(preview.inserted_at),
  );

  const grid = el("div", { "data-part": "metadata-grid" }, [
    metadata("Supported platforms", platforms),
    metadata("Created by", createdBy),
    metadata("Branch", label(preview.git_branch || "None", "git-branch")),
    metadata("Commit SHA", label(preview.git_commit_sha ? preview.git_commit_sha.slice(0, 7) : "None")),
  ]);
  if (preview.bundle_identifier) {
    grid.append(metadata(android ? "Package name" : "Bundle identifier", label(preview.bundle_identifier)));
  }
  grid.append(metadata("Ran at", label(ranAt)));
  if (preview.track) grid.append(metadata("Track", label(preview.track)));

  return card({ icon: "devices-down", title: "Install" }, [
    cardSection({ "data-part": "install-card-section" }, [el("div", { "data-part": "scan-qr-code" }, [qr]), grid]),
  ]);
}

function renderPreview(preview: Preview) {
  const name = preview.display_name || preview.bundle_identifier || "Preview";
  root.dataset.state = "preview";
  root.replaceChildren(header(preview, name), installCard(preview));
}

function renderExplanation(title: string, subtitle: string) {
  root.dataset.state = "empty";
  root.replaceChildren(
    card({ icon: "devices-down", title: "Preview" }, [
      cardSection({}, [
        el("div", { "data-part": "explanation" }, [
          el("h2", { "data-part": "title" }, [title]),
          el("span", { "data-part": "subtitle" }, [subtitle]),
        ]),
      ]),
    ]),
  );
}

function render(structured: unknown) {
  const data = structured as Partial<Preview> & { preview?: Preview | null };
  if (data && "preview" in data) {
    if (data.preview) renderPreview(data.preview);
    else renderExplanation("You're on the latest preview", "No newer build exists on this track.");
  } else if (data && typeof data.id === "string") {
    renderPreview(data as Preview);
  } else {
    renderExplanation("No preview", "The tool returned no preview.");
  }
}

// Noora switches themes through `color-scheme` and `data-theme` on <html>.
function applyTheme(theme: "light" | "dark") {
  document.documentElement.dataset.theme = theme;
  document.documentElement.style.colorScheme = theme;
}

applyTheme(matchMedia("(prefers-color-scheme: dark)").matches ? "dark" : "light");

app.ontoolresult = (result) => {
  if (result.isError) {
    const text = result.content?.find((c) => c.type === "text");
    renderExplanation("Couldn't load the preview", text && "text" in text ? text.text : "The tool call failed.");
  } else {
    render(result.structuredContent);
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
