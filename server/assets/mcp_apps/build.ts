/**
 * Build card for `get_xcode_build`, a compact version of the build page
 * (`TuistWeb.BuildRunLive`): who built what in the header, its duration and
 * cache summary, and its first errors and warnings, which the card loads
 * itself with `list_xcode_build_issues`.
 */
import "./base.css";
import { card, cardSection, icon } from "./noora";
import {
  el,
  explain,
  formatBytes,
  formatDate,
  formatDuration,
  meta,
  mountCard,
  pageHeader,
  widget,
  widgetRow,
} from "./shared";
import type { App } from "@modelcontextprotocol/ext-apps/app-with-deps";

interface Build {
  id: string;
  duration: number;
  status: string;
  category: string | null;
  scheme: string;
  configuration: string;
  xcode_version: string;
  is_ci: boolean;
  git_branch: string;
  git_commit_sha: string;
  cacheable_tasks_count: number;
  cacheable_task_local_hits_count: number;
  cacheable_task_remote_hits_count: number;
  cas_output_download_bytes: number;
  inserted_at: string;
  actor?: { name: string | null; verified_account_handle: string | null };
  dashboard_url: string;
}

interface Issue {
  type: "error" | "warning";
  title: string;
  message: string | null;
  target: string | null;
  path: string | null;
  starting_line: number | null;
}

async function issues(app: App, build: Build, container: HTMLElement) {
  try {
    const result = await app.callServerTool({ name: "list_xcode_build_issues", arguments: { build_run_id: build.id } });
    const list = ((result.structuredContent as { issues?: Issue[] })?.issues ?? []).sort((a, b) =>
      a.type === b.type ? 0 : a.type === "error" ? -1 : 1,
    );
    if (result.isError || list.length === 0) {
      container.remove();
      return;
    }
    const shown = list.slice(0, 5);
    container.replaceWith(
      card({ icon: "alert-triangle", title: "Errors and Warnings" }, [
        cardSection({}, [
          el(
            "div",
            { "data-part": "rows" },
            shown.map((issue) => {
              const marker = icon(issue.type === "error" ? "circle-x" : "alert-triangle");
              marker.classList.add(issue.type === "error" ? "icon-destructive" : "icon-warning");
              const location = issue.path
                ? `${issue.path}${issue.starting_line ? `:${issue.starting_line}` : ""}`
                : null;
              const row = el("div", { "data-part": "row" }, [
                el("div", { "data-part": "row-title" }, [marker, issue.title]),
              ]);
              const detail = [issue.target, location].filter(Boolean).join(" · ");
              if (detail) row.append(el("span", { "data-part": "row-detail" }, [detail]));
              return row;
            }),
          ),
        ]),
      ]),
    );
  } catch {
    container.remove();
  }
}

const STATUS: Record<string, { icon: string; tone: string }> = {
  success: { icon: "circle-check", tone: "icon-success" },
  failure: { icon: "alert-circle", tone: "icon-destructive" },
};

mountCard({
  name: "Tuist build",
  errorTitle: "Couldn't load the build",
  render(result, { app, root }) {
    const build = result.structuredContent as unknown as Build;
    if (!build || typeof build.id !== "string") return explain(root, "No build", "The tool returned no build.");

    const status = STATUS[build.status] ?? { icon: "alert-hexagon", tone: "icon-warning" };
    const leading = icon(status.icon);
    leading.setAttribute("data-part", "status-icon");
    leading.classList.add(status.tone);
    const builtBy = build.actor?.verified_account_handle ?? (build.is_ci ? "CI" : (build.actor?.name ?? "Unknown"));
    const category = build.category ? `${build.category[0].toUpperCase()}${build.category.slice(1)} build` : "";

    const hits = build.cacheable_task_local_hits_count + build.cacheable_task_remote_hits_count;
    const widgets = [widget({ title: "Duration", value: formatDuration(build.duration) })];
    // The Cache Summary of the page's Xcode Cache tab, when the build had cacheable tasks.
    if (build.cacheable_tasks_count > 0) {
      widgets.push(
        widget({ title: "Cache hit rate", value: `${Math.round((hits / build.cacheable_tasks_count) * 1000) / 10}%` }),
        widget({ title: "Task misses", value: (build.cacheable_tasks_count - hits).toLocaleString() }),
        widget({ title: "Cache downloads", value: formatBytes(build.cas_output_download_bytes) }),
      );
    }

    const sections: HTMLElement[] = [
      pageHeader(app, {
        title: build.scheme || "Build",
        leading,
        subtitle: [
          meta(builtBy, build.is_ci ? "settings" : "user"),
          meta(build.git_branch || "No branch", "git-branch"),
          meta(
            [category, build.configuration, build.xcode_version && `Xcode ${build.xcode_version}`]
              .filter(Boolean)
              .join(" · "),
          ),
          meta(formatDate(build.inserted_at), "history"),
        ],
        url: build.dashboard_url,
      }),
      widgetRow(widgets),
    ];

    const placeholder = el("div");
    sections.push(placeholder);
    root.dataset.state = "ready";
    root.replaceChildren(...sections);
    issues(app, build, placeholder);
  },
});
