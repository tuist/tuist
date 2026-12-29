/**
 * Test run card for `get_test_run`, a compact version of the test run page
 * (`TuistWeb.TestRunLive`): who ran it where in the header, its counts, and the
 * first failing tests with their first failure.
 */
import "./test_run.css";
import { badge, card, cardSection, icon } from "./noora";
import { el, explain, formatDate, formatDuration, meta, mountCard, pageHeader, widget, widgetRow } from "./shared";

interface Failure {
  test_case_run_id: string;
  module_name: string;
  suite_name: string | null;
  name: string;
  is_flaky: boolean;
  message: string | null;
  path: string | null;
  line_number: number | null;
}

interface TestRun {
  id: string;
  status: string;
  duration: number;
  is_ci: boolean;
  is_flaky: boolean;
  scheme: string;
  git_branch: string;
  git_commit_sha: string;
  ran_at: string;
  total_test_count: number;
  failed_test_count: number;
  flaky_test_count: number;
  avg_test_duration: number;
  actor?: { name: string | null; verified_account_handle: string | null };
  dashboard_url: string;
  failures: Failure[];
}

// The page's status icon before the title.
const STATUS: Record<string, { icon: string; tone: string }> = {
  success: { icon: "circle-check", tone: "icon-success" },
  failure: { icon: "alert-circle", tone: "icon-destructive" },
  in_progress: { icon: "clock-hour-4", tone: "icon-muted" },
  skipped: { icon: "alert-hexagon", tone: "icon-warning" },
};

function statusIcon(status: string) {
  const { icon: name, tone } = STATUS[status] ?? STATUS.in_progress;
  const node = icon(name);
  node.setAttribute("data-part", "status-icon");
  node.classList.add(tone);
  return node;
}

function failureRow(failure: Failure): HTMLElement {
  const marker = icon("alert-circle");
  marker.classList.add("icon-destructive");
  const title = el("div", { "data-part": "row-title" }, [marker, failure.name]);
  if (failure.is_flaky) title.append(badge({ label: "Flaky", color: "attention", style: "light-fill", size: "small" }));

  const row = el("div", { "data-part": "row" }, [title]);
  const location = failure.path ? `${failure.path}${failure.line_number ? `:${failure.line_number}` : ""}` : null;
  row.append(
    el("span", { "data-part": "row-detail" }, [
      [failure.module_name, failure.suite_name, location].filter(Boolean).join(" • "),
    ]),
  );
  if (failure.message) row.append(el("pre", { "data-part": "code" }, [failure.message]));
  return row;
}

mountCard({
  name: "Tuist test run",
  errorTitle: "Couldn't load the test run",
  render(result, { app, root }) {
    const run = result.structuredContent as unknown as TestRun;
    if (!run || typeof run.id !== "string") return explain(root, "No test run", "The tool returned no test run.");

    const ranBy = run.actor?.verified_account_handle ?? (run.is_ci ? "CI" : (run.actor?.name ?? "Unknown"));

    const sections: HTMLElement[] = [
      pageHeader(app, {
        title: run.scheme || "Test run",
        leading: statusIcon(run.status),
        badges: run.is_flaky
          ? [badge({ label: "Flaky", color: "attention", style: "light-fill", size: "medium" })]
          : [],
        subtitle: [
          meta(ranBy, run.is_ci ? "settings" : "user"),
          meta(run.git_branch || "No branch", "git-branch"),
          meta(run.git_commit_sha ? run.git_commit_sha.slice(0, 7) : "No commit", "git-commit"),
          meta(formatDate(run.ran_at), "history"),
        ],
        url: run.dashboard_url,
      }),
      widgetRow([
        widget({ title: "Duration", value: formatDuration(run.duration) }),
        widget({ title: "Test cases", value: run.total_test_count.toLocaleString() }),
        widget({ title: "Failed", value: run.failed_test_count.toLocaleString() }),
        widget({ title: "Flaky", value: run.flaky_test_count.toLocaleString() }),
      ]),
    ];

    if (run.failures.length > 0) {
      const shown = run.failures.slice(0, 5);
      const more = run.failed_test_count - shown.length;
      const children: Node[] = [el("div", { "data-part": "rows" }, shown.map(failureRow))];
      if (more > 0) {
        children.push(
          el("span", { "data-part": "more" }, [`${more} more failing ${more === 1 ? "test" : "tests"} in Tuist`]),
        );
      }
      sections.push(card({ icon: "alert-circle", title: "Test Failures" }, [cardSection({}, children)]));
    }

    root.dataset.state = "ready";
    root.replaceChildren(...sections);
  },
});
