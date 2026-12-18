/**
 * Build timeline card for `get_build_trace`, following the Build Timeline card
 * of the build page (`TuistWeb.Components.BuildTimeline`): its summary and
 * Download trace action, the CPU track, the steps in lanes colored by the
 * dashboard's own step kinds, and the longest steps, which the page shows in
 * its inspector.
 */
import "./build_timeline.css";
import { button, card, cardSection, table, textCell } from "./noora";
import { chartTooltip, el, explain, formatDuration, mountCard, nooraColor } from "./shared";
// The dashboard's own mapping from a step's category to its color group.
import { categoryFor } from "../app/js/BuildTimelineModel.mjs";

interface Step {
  name: string;
  target: string | null;
  category: string;
  status: string | null;
  start_ms: number;
  duration_ms: number;
  lane: number;
}

interface Trace {
  trace_url: string;
  build_system: string;
  timeline: { duration_ms: number; step_count: number; lane_count: number; steps: Step[]; cpu: [number, number][] };
}

const MAX_LANES = 8;

function lanes(timeline: Trace["timeline"], source: string): HTMLElement {
  const total = Math.max(timeline.duration_ms, 1);
  const shown = Math.min(timeline.lane_count, MAX_LANES);
  const rows = Array.from({ length: shown }, () => el("div", { "data-part": "lane" }));
  const stepsByBar = new Map<Element, Step>();

  for (const step of timeline.steps) {
    if (step.lane >= shown) continue;
    const bar = el("div", {
      "data-part": "step",
      "data-kind": kindOf(step, source),
      style: `left:${(step.start_ms / total) * 100}%;width:max(2px, ${(step.duration_ms / total) * 100}%)`,
    });
    stepsByBar.set(bar, step);
    rows[step.lane].append(bar);
  }

  // The page's step tooltip: the step, its kind and timing, kept inside the card.
  const lanesEl = el("div", { "data-part": "lanes" }, rows);
  const tip = el("div", { "data-part": "step-tooltip" });
  const labels = Object.fromEntries(groups(source));
  lanesEl.onmousemove = (event) => {
    const bar = (event.target as Element).closest('[data-part="step"]');
    const step = bar && stepsByBar.get(bar);
    if (!step) {
      tip.hidden = true;
      return;
    }
    bar!.setAttribute("data-hovered", "");
    lanesEl.querySelectorAll("[data-hovered]").forEach((n) => n !== bar && n.removeAttribute("data-hovered"));
    const kind = kindOf(step, source);
    tip.innerHTML = chartTooltip(step.name, [
      ...(step.target ? [{ color: "transparent", label: "Target", value: step.target }] : []),
      { color: nooraColor(kindToken(kind)), label: labels[kind] ?? "Other", value: formatDuration(step.duration_ms) },
      { color: "transparent", label: "Starts at", value: formatDuration(step.start_ms) },
    ]);
    tip.hidden = false;
    const box = lanesEl.getBoundingClientRect();
    const x = event.clientX - box.left;
    const y = event.clientY - box.top;
    const left = Math.min(Math.max(x + 12, 0), box.width - tip.offsetWidth);
    tip.style.left = `${Math.max(left, 0)}px`;
    tip.style.top = `${y + 16}px`;
  };
  lanesEl.onmouseleave = () => {
    tip.hidden = true;
    lanesEl.querySelectorAll("[data-hovered]").forEach((n) => n.removeAttribute("data-hovered"));
  };
  tip.hidden = true;
  lanesEl.append(tip);

  // The page's machine metrics sit above the tracks.
  const children: Node[] = [];
  if (timeline.cpu.length > 1) children.push(cpuSparkline(timeline.cpu, total));
  children.push(lanesEl);
  if (timeline.lane_count > shown) {
    children.push(el("span", { "data-part": "note" }, [`${timeline.lane_count - shown} more lanes in the full trace`]));
  }
  children.push(
    el("div", { "data-part": "axis" }, [
      el("span", {}, ["0s"]),
      el("span", {}, [formatDuration(total / 2)]),
      el("span", {}, [formatDuration(total)]),
    ]),
  );
  return el("div", { "data-part": "timeline" }, children);
}

function cpuSparkline(cpu: [number, number][], total: number): HTMLElement {
  const points = cpu.map(
    ([t, v]) => `${((t / total) * 1000).toFixed(1)},${(40 - (Math.min(v, 100) / 100) * 40).toFixed(1)}`,
  );
  const svg = `<svg viewBox="0 0 1000 40" preserveAspectRatio="none"><polyline points="${points.join(" ")}" /></svg>`;
  const wrapper = el("div", { "data-part": "cpu" }, [el("span", { "data-part": "note" }, ["CPU"])]);
  const graph = el("div", { "data-part": "cpu-graph" });
  graph.innerHTML = svg;
  wrapper.append(graph);
  return wrapper;
}

// `timeline_groups/1` in `TuistWeb.Components.BuildTimeline`.
function groups(source: string): [string, string][] {
  const base: [string, string][] = [
    ["compile", "Compilation"],
    ["link", "Linking"],
    ["script", "Scripts"],
  ];
  const tail: [string, string][] = [
    ["other", "Other"],
    ["failure", "Failed"],
  ];
  if (source === "mix")
    return [
      ["compile", "Compilation"],
      ["setup", "Type checking"],
      ["resource", "Writing to disk"],
      ["script", "Other compilers"],
      ...tail,
    ];
  if (source === "bazel")
    return [...base, ["resource", "File preparation"], ["fetch", "Fetching"], ["setup", "Analysis/setup"], ...tail];
  if (source === "gradle")
    return [
      ...base,
      ["resource", "Resources"],
      ["test", "Testing"],
      ["package", "Packaging"],
      ["setup", "Configuration"],
      ["transform", "Artifact transforms"],
      ...tail,
    ];
  return [...base, ["resource", "Resources"], ...tail];
}

// The kind's color token, as `build_timeline.css` assigns it.
const KIND_TOKENS: Record<string, string> = {
  compile: "noora-chart-primary",
  link: "noora-chart-secondary",
  package: "noora-chart-secondary",
  script: "noora-chart-tertiary",
  resource: "noora-chart-quaternary",
  failure: "noora-chart-destructive",
  fetch: "noora-orange-500",
  transform: "noora-orange-500",
  setup: "noora-yellow-500",
  test: "noora-pink-500",
};
const kindToken = (kind: string) => KIND_TOKENS[kind] ?? "noora-surface-label-tertiary";

const failed = (step: Step) => step.status === "failure" || step.status === "failed";
const kindOf = (step: Step, source: string) => (failed(step) ? "failure" : categoryFor(step.category, source));

mountCard({
  name: "Tuist build timeline",
  errorTitle: "Couldn't load the build timeline",
  render(result, { app, root }) {
    const trace = result.structuredContent as unknown as Trace;
    const timeline = trace?.timeline;
    if (!timeline) return explain(root, "No timeline", "The tool returned no timeline.");
    if (timeline.steps.length === 0) {
      return explain(root, "No steps recorded", "Tuist has no timeline steps for this build.", "timeline-event");
    }

    const source = trace.build_system;
    const download = button({ label: "Download trace", variant: "secondary", size: "medium", icon: "download" });
    download.onclick = () => app.openLink({ url: trace.trace_url });
    const targets = new Set(timeline.steps.map((s) => s.target).filter(Boolean)).size;
    const summary = el("span", { "data-part": "summary" }, [
      el("span", {}, [`${formatDuration(timeline.duration_ms)} elapsed`]),
      el("span", {}, [`${timeline.step_count.toLocaleString()} steps`]),
      ...(targets ? [el("span", {}, [`${targets} targets`])] : []),
    ]);

    const present = new Set(timeline.steps.map((s) => kindOf(s, source)));
    const legend = el(
      "div",
      { "data-part": "kinds" },
      groups(source)
        .filter(([kind]) => present.has(kind))
        .map(([kind, label]) => el("span", { "data-kind": kind }, [label])),
    );

    const longest = [...timeline.steps].sort((a, b) => b.duration_ms - a.duration_ms).slice(0, 3);
    const labels = Object.fromEntries(groups(source));

    root.dataset.state = "ready";
    root.replaceChildren(
      card({ icon: "timeline-event", title: "Build Timeline", actions: [summary, download] }, [
        cardSection({ "data-part": "timeline-section" }, [
          legend,
          lanes(timeline, source),
          el("span", { "data-part": "note" }, [
            timeline.step_count > timeline.steps.length
              ? `The ${timeline.steps.length} longest of ${timeline.step_count.toLocaleString()} steps.`
              : `All ${timeline.step_count} steps.`,
          ]),
        ]),
        cardSection({ "data-part": "longest" }, [
          table(
            ["Longest steps", "Kind", "Starts at", "Duration"],
            longest.map((step) => [
              textCell(step.name, { sublabel: step.target ?? undefined }),
              el("span", { "data-kind": kindOf(step, source), "data-part": "kind" }, [
                labels[kindOf(step, source)] ?? "Other",
              ]),
              textCell(formatDuration(step.start_ms)),
              textCell(formatDuration(step.duration_ms)),
            ]),
          ),
        ]),
      ]),
    );
  },
});
