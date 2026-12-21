/**
 * Selective testing card for `list_selective_testing_tests`, a compact version
 * of the test run page's Selective Testing tab (`TuistWeb.TestSelection.RunTab`):
 * its fallback alert, its widgets and the tests the agent asked about, each
 * with its decision and the reason the tab gives for it.
 */
import "./selective_testing.css";
import { alert, badge, card, cardSection } from "./noora";
import { el, explain, formatDuration, mountCard, pageHeader, widget, widgetRow } from "./shared";

interface Test {
  test_case_id: string;
  module_name: string;
  suite_name: string;
  name: string;
  decision: "selected" | "skipped";
  reason: string;
  matched_path: string | null;
  outcome: string | null;
}

interface Summary {
  requested: number;
  selected: number;
  skipped: number;
  skip_rate: number;
  skipped_modules: number;
  modules: number;
  skipped_duration_ms: number;
  fallback_reason: string | null;
  baseline_sha: string | null;
  dashboard_url: string;
}

interface Selection {
  tests: Test[];
  pagination_metadata: { total_count: number };
  summary: Summary | null;
}

// `TuistWeb.TestSelection.Components.reason_label/1` and `fallback_label/1`.
const REASONS: Record<string, string> = {
  test_file_changed: "Test file changed",
  failed_last_run: "Failed last run",
  no_evidence: "No evidence",
  impacted: "Executed a changed file",
  owned_without_evidence: "Uncovered file changed",
  undecided: "Undecided",
  unaffected: "No executed file changed",
  module_skipped: "Module skipped",
  no_baseline: "No baseline",
  baseline_too_old: "Baseline too far back",
  no_baseline_evidence: "No baseline evidence",
  history_unavailable: "History too shallow",
  tracked_file_changed: "Tracked file changed",
  dirty_checkout: "Uncommitted changes",
  diff_too_large: "Diff too large",
  diff_unavailable: "Diff unavailable",
  commit_files_pending: "Commit files pending",
  commit_files_unavailable: "Commit files not uploaded",
  history_unknown: "Commit unknown",
};

const reasonLabel = (reason: string) => REASONS[reason] ?? reason;

// The tab's `decision_badge`: primary with a play icon when selected, neutral with a skip icon when skipped.
const decisionBadge = (decision: Test["decision"]) =>
  badge({
    label: decision === "selected" ? "Selected" : "Skipped",
    icon: decision === "selected" ? "player-play" : "player-track-next",
    color: decision === "selected" ? "primary" : "neutral",
    style: "light-fill",
  });

function testRow(test: Test): HTMLElement {
  const location = [test.module_name, test.suite_name].filter(Boolean).join(" • ");
  const why = test.matched_path ? `${reasonLabel(test.reason)}: ${test.matched_path}` : reasonLabel(test.reason);
  return el("div", { "data-part": "row" }, [
    el("div", { "data-part": "row-title" }, [decisionBadge(test.decision), test.name]),
    el("span", { "data-part": "row-detail" }, [`${location} · ${why}`]),
  ]);
}

mountCard({
  name: "Tuist selective testing",
  errorTitle: "Couldn't load the test selection",
  render(result, { app, root }) {
    const data = result.structuredContent as unknown as Selection;
    const summary = data?.summary;
    if (!summary) {
      return explain(
        root,
        "No coverage selection",
        "This test run didn't use coverage-based selective testing, so Tuist has no per-test decisions for it.",
        "filter",
      );
    }

    const sections: HTMLElement[] = [
      pageHeader(app, {
        title: "Selective Testing",
        subtitle: [
          el("span", { "data-part": "meta" }, [
            summary.baseline_sha ? `Baseline ${summary.baseline_sha.slice(0, 7)}` : "No baseline",
          ]),
        ],
        url: summary.dashboard_url,
      }),
    ];

    if (summary.fallback_reason) {
      sections.push(
        alert(
          `Coverage not applied: ${reasonLabel(summary.fallback_reason)}. Every test in the modules selective testing left ran.`,
          "warning",
        ),
      );
    }

    sections.push(
      widgetRow([
        widget({
          title: "Selected tests",
          legend: "primary",
          value: `${summary.selected.toLocaleString()} / ${summary.requested.toLocaleString()}`,
        }),
        widget({ title: "Skipped tests", legend: "secondary", value: summary.skipped.toLocaleString() }),
        widget({ title: "Skip rate", legend: "tertiary", value: `${summary.skip_rate}%` }),
        widget({ title: "Est. time saved", legend: "p50", value: formatDuration(summary.skipped_duration_ms) }),
      ]),
    );

    if (data.tests.length > 0) {
      const shown = data.tests.slice(0, 8);
      const more = data.pagination_metadata.total_count - shown.length;
      const children: Node[] = [el("div", { "data-part": "rows" }, shown.map(testRow))];
      if (more > 0)
        children.push(el("span", { "data-part": "more" }, [`${more.toLocaleString()} more tests in Tuist`]));
      sections.push(
        card({ icon: "filter", title: `Tests (${data.pagination_metadata.total_count.toLocaleString()})` }, [
          cardSection({}, children),
        ]),
      );
    }

    root.dataset.state = "ready";
    root.replaceChildren(...sections);
  },
});
