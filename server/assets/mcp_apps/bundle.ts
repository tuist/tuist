/**
 * Bundle card for `get_bundle`, a compact version of the bundle page
 * (`TuistWeb.BundleLive`): its sizes, with the install size against the
 * previous bundle, and its Bundle Size Analysis sunburst colored by artifact
 * type, which the card loads with `get_bundle_artifact_tree`.
 */
import "./bundle.css";
import { card, cardSection, table, textCell } from "./noora";
import { mountChart } from "./chart";
import {
  chartTooltip,
  el,
  explain,
  formatBytes,
  formatDate,
  meta,
  mountCard,
  nooraColor,
  pageHeader,
  widget,
  widgetRow,
} from "./shared";
import type { App } from "@modelcontextprotocol/ext-apps/app-with-deps";

interface Bundle {
  id: string;
  name: string;
  app_bundle_id: string;
  version: string;
  type: string;
  supported_platforms: string[];
  install_size: number;
  download_size: number | null;
  git_branch: string | null;
  git_commit_sha: string | null;
  inserted_at: string;
  dashboard_url: string;
  previous_bundle: {
    id: string;
    install_size: number;
    install_size_change: number;
    download_size_change: number | null;
    dashboard_url: string;
  } | null;
}

interface Artifact {
  artifact_type: string;
  path: string;
  size: number;
}

interface Node {
  name: string;
  value: number;
  path: string;
  type: string;
  itemStyle?: { color: string };
  children?: Node[];
}

// `artifact_to_node/2` in `TuistWeb.BundleLive`, and the legend above its chart.
const TYPES: Record<string, { label: string; token: string }> = {
  directory: { label: "Directory", token: "noora-sunburst-directory" },
  binary: { label: "Binaries", token: "noora-sunburst-binaries" },
  localization: { label: "Localizations", token: "noora-sunburst-localizations" },
  font: { label: "Fonts", token: "noora-sunburst-fonts" },
  asset: { label: "Assets", token: "noora-sunburst-assets" },
  video: { label: "Videos", token: "noora-sunburst-videos" },
  file: { label: "File", token: "noora-sunburst-files" },
  unknown: { label: "Unknown", token: "noora-sunburst-unknown" },
};
const typeOf = (artifactType: string) => TYPES[artifactType] ?? TYPES.unknown;

// The artifact list is flat: rebuild the tree from paths. Directories report
// size 0, so each directory's value is the sum of the files under it.
function tree(artifacts: Artifact[]): Node[] {
  const types = new Map(artifacts.map((a) => [a.path, a.artifact_type]));
  const root: Node = { name: "", value: 0, path: "", type: "directory", children: [] };
  for (const artifact of artifacts) {
    if (artifact.artifact_type === "directory" || artifact.size <= 0) continue;
    let node = root;
    const parts = artifact.path.split("/");
    parts.forEach((part, index) => {
      node.value += artifact.size;
      const path = parts.slice(0, index + 1).join("/");
      let child = node.children!.find((c) => c.name === part);
      if (!child) {
        child = { name: part, value: 0, path, type: types.get(path) ?? "directory", children: [] };
        node.children!.push(child);
      }
      node = child;
    });
    node.value += artifact.size;
  }
  const top = root.children ?? [];
  // The page starts inside the single .app wrapper.
  return top.length === 1 && top[0].children?.length ? top[0].children : top;
}

function colorize(nodes: Node[], colors: Record<string, string>): Node[] {
  return nodes.map((node) => ({
    ...node,
    itemStyle: { color: colors[typeOf(node.type).token] },
    children: node.children?.length ? colorize(node.children, colors) : undefined,
  }));
}

async function sizeAnalysis(app: App, bundle: Bundle, section: HTMLElement) {
  try {
    const result = await app.callServerTool({ name: "get_bundle_artifact_tree", arguments: { bundle_id: bundle.id } });
    const artifacts = (result.structuredContent as { artifacts?: Artifact[] })?.artifacts ?? [];
    const data = tree(artifacts);
    if (result.isError || data.length === 0) {
      section.replaceChildren(
        el("span", { "data-part": "row-detail" }, ["Tuist has no artifact list for this bundle."]),
      );
      return;
    }

    const present = new Set<string>();
    const collect = (nodes: Node[]) =>
      nodes.forEach((n) => {
        present.add(typeOf(n.type).token);
        if (n.children) collect(n.children);
      });
    collect(data);
    const legend = el(
      "div",
      { "data-part": "legend" },
      Object.values(TYPES)
        .filter((t) => present.has(t.token))
        .map((t) =>
          el("span", { "data-part": "item", style: `--color: var(--${t.token})` }, [
            el("span", { "data-part": "dot" }),
            t.label,
          ]),
        ),
    );

    const contents = [...data].sort((a, b) => b.value - a.value).slice(0, 3);
    const total = Math.max(bundle.install_size, 1);
    const chartEl = el("div", { "data-part": "chart", style: "height: 160px" });
    section.replaceChildren(
      legend,
      el("div", { "data-part": "analysis" }, [
        chartEl,
        table(
          ["Name", "Type", "Size"],
          contents.map((node) => [
            textCell(node.name),
            textCell(typeOf(node.type).label),
            textCell(formatBytes(node.value), { sublabel: `${((node.value / total) * 100).toFixed(1)}%` }),
          ]),
        ),
      ]),
    );

    mountChart(chartEl, () => {
      const colors = Object.fromEntries(Object.values(TYPES).map((t) => [t.token, nooraColor(t.token)]));
      return {
        tooltip: {
          formatter: (p: { data: Node; color: string }) =>
            chartTooltip(p.data.path, [
              { color: p.color, label: typeOf(p.data.type).label, value: formatBytes(p.data.value) },
            ]),
        },
        series: [
          {
            type: "sunburst",
            data: colorize(data, colors),
            radius: [48, "92%"],
            emphasis: { focus: "ancestor" },
            levels: [
              {},
              { itemStyle: { opacity: 1 } },
              { itemStyle: { opacity: 0.8 } },
              { itemStyle: { opacity: 0.6 } },
              { itemStyle: { opacity: 0.4 } },
            ],
            nodeClick: false,
            label: { show: false },
            itemStyle: { borderWidth: 1, borderColor: nooraColor("noora-surface-background-primary"), opacity: 1 },
          },
        ],
      };
    });
  } catch (error) {
    section.replaceChildren(el("span", { "data-part": "row-detail" }, [`Couldn't load the artifacts: ${error}`]));
  }
}

const BUNDLE_TYPES: Record<string, string> = {
  app: "App bundle",
  ipa: "IPA",
  xcarchive: "XCArchive",
  aab: "AAB",
  apk: "APK",
};
const PLATFORMS: Record<string, string> = {
  ios: "iOS",
  ios_simulator: "iOS Simulator",
  macos: "macOS",
  tvos: "tvOS",
  watchos: "watchOS",
  visionos: "visionOS",
  android: "Android",
};

mountCard({
  name: "Tuist bundle",
  errorTitle: "Couldn't load the bundle",
  render(result, { app, root }) {
    const bundle = result.structuredContent as unknown as Bundle;
    if (!bundle || typeof bundle.id !== "string") return explain(root, "No bundle", "The tool returned no bundle.");

    const section = cardSection({ "data-part": "analysis-section" }, [
      el("span", { "data-part": "row-detail" }, ["Loading artifacts…"]),
    ]);
    const platform = bundle.supported_platforms[0];
    root.dataset.state = "ready";
    root.replaceChildren(
      pageHeader(app, {
        title: bundle.name,
        subtitle: [
          meta(
            `${bundle.version} · ${PLATFORMS[platform] ?? platform ?? "Unknown"} · ${BUNDLE_TYPES[bundle.type] ?? bundle.type}`,
            "package",
          ),
          meta(bundle.git_branch || "No branch", "git-branch"),
          meta(formatDate(bundle.inserted_at), "history"),
        ],
        url: bundle.dashboard_url,
      }),
      widgetRow([
        widget({
          title: "Install size",
          value: formatBytes(bundle.install_size),
          trend: bundle.previous_bundle?.install_size_change,
          trendType: "inverse",
          trendLabel: bundle.previous_bundle ? "vs. last bundle" : undefined,
        }),
        widget({
          title: "Download size",
          value: bundle.download_size === null ? null : formatBytes(bundle.download_size),
          emptyLabel: "Not available",
          trend: bundle.previous_bundle?.download_size_change,
          trendType: "inverse",
          trendLabel: typeof bundle.previous_bundle?.download_size_change === "number" ? "vs. last bundle" : undefined,
        }),
      ]),
      card({ icon: "chart-donut-4", title: "Bundle Size Analysis" }, [section]),
    );
    sizeAnalysis(app, bundle, section);
  },
});
