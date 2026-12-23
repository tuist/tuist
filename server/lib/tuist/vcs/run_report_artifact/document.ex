defmodule Tuist.VCS.RunReportArtifact.Document do
  @moduledoc """
  The run report as one self-contained HTML document, built from Noora's
  components and the markup of the dashboard's test run page.

  GitHub renders it outside Tuist, so the stylesheet and fonts are inlined
  (`assets/mcp_apps/run_report.css`, bundled into `priv/mcp_apps`), and there
  are no scripts: `<details>` replaces the dashboard's collapsibles, and the
  theme follows the reader's color scheme. Test names, messages and source
  lines are uploaded text, so they are only ever interpolated by HEEx, which
  escapes them.
  """
  use Phoenix.Component
  use Noora

  alias Phoenix.HTML.Safe
  alias Tuist.AppBuilds
  alias Tuist.Cargo
  alias Tuist.Environment
  alias Tuist.Projects.Project
  alias Tuist.Tests.Coverage
  alias Tuist.Utilities.ByteFormatter
  alias Tuist.Utilities.DateFormatter

  @max_message_lines 10
  @max_message_line_length 200
  @max_coverage_rows 10

  @doc "Renders the report with `stylesheet/0` inlined."
  def render(report, stylesheet) do
    body = %{report: report, __changed__: nil} |> document() |> Safe.to_iodata()

    IO.iodata_to_binary([
      ~s(<!doctype html><html lang="en"><head><meta charset="utf-8">),
      ~s(<meta name="viewport" content="width=device-width, initial-scale=1">),
      "<title>Tuist Run Report</title><style>",
      stylesheet,
      "</style></head><body>",
      body,
      "</body></html>"
    ])
  end

  def stylesheet, do: File.read!(Application.app_dir(:tuist, ["priv", "mcp_apps", "run_report.css"]))

  defp document(assigns) do
    ~H"""
    <main id="test-run-detail">
      <div data-part="brand"><.tuist_logo /><span>Tuist Run Report</span></div>
      <.headline report={@report} />
      <.summary report={@report} />
      <.failures :if={@report.failed_tests != []} report={@report} />
      <.flaky :if={@report.flaky_tests != []} report={@report} />
      <.uncovered :if={@report.snippets != []} report={@report} />
      <.previews :if={@report.previews != []} report={@report} />
      <.details report={@report} />
      <.test_runs :if={@report.test_runs != []} report={@report} />
      <.builds :if={@report.builds != [] or @report.gradle_builds != []} report={@report} />
      <.bundles :if={@report.bundles != []} report={@report} />
      <.coverage_modules report={@report} />
      <.coverage_files report={@report} />
      <footer>
        Reported by <a
          data-part="test-case-link"
          href="https://tuist.dev"
          target="_blank"
          rel="noopener"
        >Tuist</a>, faster builds and reliable tests for Xcode, Gradle, Bazel, and more.
      </footer>
    </main>
    """
  end

  defp headline(assigns) do
    {kind, text} = verdict(assigns.report)
    assigns = assign(assigns, kind: kind, text: text)

    ~H"""
    <header data-part="header">
      <div data-part="title-group">
        <div data-part="title">
          <div data-part={"badge-#{@kind}"}>
            <div data-part="icon">
              <.icon name={verdict_icon(@kind)} />
            </div>
          </div>
          <h1 data-part="label">{@text}</h1>
        </div>
      </div>
    </header>
    """
  end

  # Failures first, then runs still going, then how many cards ask for attention.
  defp verdict(report) do
    failed_builds = Enum.count(report.builds ++ report.gradle_builds, &(&1.status == "failure"))

    cond do
      report.failed_count > 0 -> {"failure", "#{count(report.failed_count, "test")} failed"}
      failed_builds > 0 -> {"failure", "#{count(failed_builds, "build")} failed"}
      Enum.any?(report.test_runs, &(&1.status == "failure")) -> {"failure", "A test run failed"}
      Enum.any?(report.test_runs, &running?/1) -> {"flaky", "Tests are still running"}
      Enum.any?(report.test_runs, &(&1.status == "failed_processing")) -> {"flaky", "A test run couldn't be processed"}
      true -> verdict_without_failures(report)
    end
  end

  defp verdict_without_failures(report) do
    looks = Enum.count([report.flaky_tests, report.snippets], &(&1 != []))

    cond do
      looks > 0 -> {"flaky", "Nothing failed, #{if looks == 1, do: "one thing", else: "two things"} to look at"}
      report.test_runs == [] -> {"success", "Nothing failed"}
      unneeded?(report) -> {"success", "No tests needed to run"}
      report.test_counts.passed == 0 -> {"success", "Nothing failed, no tests ran"}
      true -> {"success", "Everything passed"}
    end
  end

  defp verdict_icon("failure"), do: "alert_circle"
  defp verdict_icon("flaky"), do: "alert_triangle"
  defp verdict_icon("success"), do: "circle_check"

  defp running?(test_run), do: test_run.status in ["in_progress", "processing"]

  # Selective testing skipped every module of every run.
  defp unneeded?(%{test_counts: %{passed: 0, failed: 0, skipped: 0}} = report) do
    Enum.all?(report.test_runs, fn run ->
      match?(
        %{has_selective_testing_data: true, ran_test_modules: 0, skipped_test_modules: skipped} when skipped > 0,
        report.test_run_metrics[run.id]
      )
    end)
  end

  defp unneeded?(_report), do: false

  defp summary(assigns) do
    assigns = assign(assigns, :widgets, widgets(assigns.report))

    ~H"""
    <.card :if={@widgets != []} icon="chart_arcs" title="Summary" data-part="summary-card">
      <div data-part="widgets">
        <div :for={widget <- @widgets} class="noora-card__section tuist-widget">
          <div data-part="header">
            <div data-part="title"><span data-part="label">{widget.title}</span></div>
          </div>
          <span data-part="value">{widget.value}</span>
          <div data-part="trend">
            <.badge
              :for={{label, color} <- Map.get(widget, :badges, [])}
              label={label}
              color={color}
              style="light-fill"
              size="medium"
            />
            <span :if={widget[:label]} data-part="label">{widget.label}</span>
          </div>
        </div>
      </div>
    </.card>
    """
  end

  defp widgets(report) do
    Enum.reject(
      [tests_widget(report), patch_widget(report.coverage), coverage_widget(report.coverage), build_widget(report)],
      &is_nil/1
    )
  end

  defp tests_widget(%{test_runs: []}), do: nil

  defp tests_widget(%{test_counts: counts} = report) do
    badges =
      if(report.failed_count > 0, do: [{"#{report.failed_count} failed", "destructive"}], else: []) ++
        if report.flaky_count > 0, do: [{"#{report.flaky_count} flaky", "attention"}], else: []

    label =
      cond do
        badges != [] -> nil
        Enum.any?(report.test_runs, &running?/1) -> "Still running"
        counts.skipped > 0 -> "#{number(counts.skipped)} skipped"
        unneeded?(report) -> "Skipped by selective testing"
        counts.passed == 0 -> "No results reported"
        true -> "All passed"
      end

    %{title: "Tests run", value: number(counts.passed + counts.failed), badges: badges, label: label}
  end

  defp patch_widget(%{status: :complete, patch: %{executable_lines: lines} = patch}) when lines > 0 do
    %{
      title: "Changed lines covered",
      value: "#{patch.coverage}%",
      label: "#{number(patch.covered_lines)} of #{number(lines)} lines"
    }
  end

  defp patch_widget(_coverage), do: nil

  defp coverage_widget(nil), do: nil
  defp coverage_widget(%{status: :in_progress}), do: %{title: "Coverage", value: "-", label: "Still being collected"}

  defp coverage_widget(%{status: :incomplete, head: head}),
    do: %{title: "Coverage", value: "#{head.coverage}%", label: "At least; some results are missing"}

  defp coverage_widget(%{status: :complete, head: head, change: change}) do
    label =
      cond do
        is_nil(change) -> "Change unknown"
        change == 0 -> "No change from base"
        true -> "#{signed(change)} from base"
      end

    %{title: "Coverage", value: "#{head.coverage}%", label: label}
  end

  defp build_widget(report) do
    case Enum.map(report.builds, &{&1.duration, &1.status}) ++
           Enum.map(report.gradle_builds, &{&1.duration_ms, &1.status}) do
      [] ->
        nil

      builds ->
        failed = Enum.count(builds, fn {_duration, status} -> status == "failure" end)
        duration = builds |> Enum.map(&elem(&1, 0)) |> Enum.max()

        %{
          title: "Longest build",
          value: DateFormatter.format_duration_from_milliseconds(duration),
          badges: if(failed > 0, do: [{"#{failed} failed", "destructive"}], else: []),
          label: if(failed == 0, do: "#{count(length(builds), "build")} reported")
        }
    end
  end

  defp failures(assigns) do
    {test_run, _runs, _count} = hd(assigns.report.failed_tests_by_run)
    assigns = assign(assigns, :href, "#{test_run_url(assigns.report, test_run)}?tab=failures")

    ~H"""
    <.card icon="alert_circle" title="Test failures" data-part="failures-overview-card">
      <.card_section data-part="failures-overview-card-section">
        <.list_header
          title="Test failures"
          shown={length(@report.failed_tests)}
          total={@report.failed_count}
          href={@href}
        />
        <div data-part="failures-list">
          <div :for={test <- @report.failed_tests} class="test-failure-card">
            <details data-part="root" open>
              <summary data-part="trigger">
                <div data-part="header">
                  <div data-part="icon"><.icon name="alert_circle" /></div>
                  <.test_title test={test} report={@report} />
                </div>
                <.chevrons />
              </summary>
              <div data-part="content">
                <div data-part="repetitions">
                  <.repetition
                    label="Failed"
                    color="destructive"
                    name={failure_history(@report.history[test.test_case_id])}
                    failure={List.first(test.failures)}
                  />
                </div>
              </div>
            </details>
          </div>
        </div>
      </.card_section>
    </.card>
    """
  end

  defp failure_history(%{total: total, passed: total}) when total > 0,
    do:
      "Passed in #{if total == 1, do: "the only other CI run", else: "all #{number(total)} other CI runs"} of the last 30 days"

  defp failure_history(%{total: total, passed: passed}) when total > 0,
    do: "Passed in #{number(passed)} of #{number(total)} other CI runs of the last 30 days"

  defp failure_history(_history), do: "No other CI runs in the last 30 days"

  defp flaky(assigns) do
    {test_run, _tests} = hd(assigns.report.flaky_tests_by_run)
    assigns = assign(assigns, :href, "#{test_run_url(assigns.report, test_run)}?tab=flaky-runs")

    ~H"""
    <.card icon="alert_triangle" title="Flaky tests" data-part="flaky-runs-card">
      <.card_section data-part="flaky-runs-section">
        <.list_header
          title="Failed and passed on the same commit"
          shown={length(@report.flaky_tests)}
          total={@report.flaky_count}
          href={@href}
        />
        <div data-part="flaky-runs-list">
          <div :for={test <- @report.flaky_tests} data-part="collapsible">
            <details data-part="root" open={length(@report.flaky_tests) == 1}>
              <summary data-part="header-row">
                <.test_title test={test} report={@report} />
                <div data-part="stats">
                  <div data-part="passed-count">
                    <.icon name="circle_check" /><span data-part="label">{test.passed_count}</span>
                  </div>
                  <div data-part="failed-count">
                    <.icon name="circle_x" /><span data-part="label">{test.failed_count}</span>
                  </div>
                </div>
                <.chevrons />
              </summary>
              <div data-part="content">
                <span data-part="reason">{flaky_history(@report.history[test.test_case_id])}</span>
                <div
                  :for={run <- Enum.take(test.runs, 3)}
                  data-part="flaky-run-item-wrapper"
                >
                  <div data-part="flaky-run-item">
                    <div data-part="run-header">
                      <.outcome_badge status={run.status} />
                      <span data-part="run-date">{date(run.ran_at)}</span>
                      <div :if={run.git_branch != ""} data-part="run-metadata">
                        <span data-part="branch-info"><.icon name="git_branch" />{run.git_branch}</span>
                      </div>
                    </div>
                    <div data-part="repetitions">
                      <%= if run.repetitions == [] do %>
                        <.repetition
                          :for={failure <- Enum.take(run.failures, 1)}
                          label="Failed"
                          color="destructive"
                          name={run.scheme}
                          failure={failure}
                        />
                      <% else %>
                        <.repetition
                          :for={
                            {repetition, index} <-
                              run.repetitions |> Enum.take(5) |> Enum.with_index()
                          }
                          label={if repetition.status == "failure", do: "Failed", else: "Passed"}
                          color={
                            if repetition.status == "failure", do: "destructive", else: "success"
                          }
                          name={repetition.name}
                          duration={repetition.duration}
                          failure={
                            if index == 0 and repetition.status == "failure",
                              do: List.first(run.failures)
                          }
                        />
                      <% end %>
                    </div>
                  </div>
                </div>
              </div>
            </details>
          </div>
        </div>
      </.card_section>
      <.card_section :if={@report.timeline}>
        <.timeline timeline={@report.timeline} />
      </.card_section>
    </.card>
    """
  end

  defp flaky_history(%{flaky: flaky, last_flaked_at: last}) when flaky > 0,
    do: "Flaked in #{count(flaky, "other CI run")} in the last 30 days, most recently on #{date(last)}"

  defp flaky_history(_history), do: "Didn't flake in any other CI run in the last 30 days"

  @bar_width 5
  @bar_gap 2

  # A static stand-in for the dashboard's bar chart, in its series colors.
  defp timeline(assigns) do
    runs = assigns.timeline.runs
    counts = Enum.frequencies_by(runs, & &1.outcome)

    legend =
      for {outcome, label} <- [{"success", "passed"}, {"flaky", "flaky"}, {"failure", "failed"}, {"skipped", "skipped"}],
          counts[outcome],
          do: {outcome, "#{counts[outcome]} #{label}"}

    assigns =
      assign(assigns,
        runs: runs,
        legend: legend,
        title: if(assigns.timeline.since_previous_flake?, do: "CI runs since the previous flake", else: "Latest CI runs"),
        step: @bar_width + @bar_gap,
        bar_width: @bar_width,
        width: length(runs) * (@bar_width + @bar_gap) - @bar_gap
      )

    ~H"""
    <div data-part="history">
      <div data-part="history-header">
        <h3 data-part="title">{@title}</h3>
        <div class="tuist-widget" data-part="legend">
          <div :for={{outcome, label} <- @legend} data-part="breakdown-item">
            <div data-part="dot" data-color={outcome}></div>
            <span data-part="label">{label}</span>
          </div>
        </div>
      </div>
      <svg
        viewBox={"0 0 #{@width} 32"}
        role="img"
        preserveAspectRatio="none"
        aria-label={"#{@title}: #{Enum.map_join(@legend, ", ", &elem(&1, 1))}"}
      >
        <rect
          :for={{run, index} <- Enum.with_index(@runs)}
          data-color={run.outcome}
          x={index * @step}
          width={@bar_width}
          height="32"
          rx="1"
        />
      </svg>
      <div data-part="axis">
        <span>{date(hd(@runs).ran_at)}</span><span>{date(List.last(@runs).ran_at)}</span>
      </div>
    </div>
    """
  end

  defp uncovered(assigns) do
    ~H"""
    <.card icon="umbrella" title="Changed lines without a test" data-part="uncovered-card">
      <:actions>
        <.external_button label="View coverage" href={coverage_url(@report)} />
      </:actions>
      <.card_section>
        <div :for={snippet <- @report.snippets} class="argument-collapsible">
          <div data-part="argument-header">
            <.badge label="Not covered" color="warning" style="light-fill" size="medium" />
            <span data-part="argument-name">
              <a
                data-part="test-case-link"
                href={blob_url(@report, snippet)}
                title={snippet.path}
                target="_blank"
                rel="noopener"
              >{Path.basename(snippet.path)}:{snippet.line}</a>
            </span>
          </div>
          <div data-part="argument-body">
            <span :if={snippet.more > 0} data-part="reason">
              And {count(snippet.more, "more place")} in this file
            </span>
            <code data-part="code" tabindex="0"><span
              :for={line <- snippet.lines}
              data-part="line"
              data-uncovered={line.missing?}
            ><span data-part="number">{line.number}</span><span>{line.text}</span></span></code>
          </div>
        </div>
      </.card_section>
    </.card>
    """
  end

  defp previews(assigns) do
    ~H"""
    <.card icon="devices" title="Previews" data-part="previews-card">
      <.card_section>
        <div data-part="previews">
          <div :for={preview <- @report.previews} class="tuist-app-preview">
            <div data-part="metadata">
              <span data-part="title">{preview.display_name}</span>
              <div data-part="extra-metadata">
                <.badge
                  :for={platform <- AppBuilds.supported_platforms_case_values(preview)}
                  label={platform}
                  color="neutral"
                  style="light-fill"
                  size="small"
                />
              </div>
            </div>
            <.external_button
              label="Open"
              href={@report.urls.preview_url.(%{project: @report.project, preview: preview})}
              data-part="run-button"
            />
          </div>
        </div>
        <div :for={preview <- @report.previews} :if={executable?(preview)} class="tuist-terminal">
          <div data-part="header"><span data-part="title">{preview.display_name}</span></div>
          <div data-part="body">
            <span data-part="label">
              tuist run {@report.urls.preview_url.(%{project: @report.project, preview: preview})}
            </span>
          </div>
        </div>
      </.card_section>
    </.card>
    """
  end

  defp executable?(preview), do: Enum.any?(preview.app_builds, &(&1.type == :executable))

  defp details(assigns) do
    report = assigns.report
    newest = Enum.max_by(report.test_runs ++ report.builds, & &1.inserted_at, NaiveDateTime, fn -> nil end)
    sha = commit_sha(report, newest)

    assigns =
      assign(assigns,
        branch: newest && newest.git_branch,
        sha: sha,
        base: report.coverage && Map.get(report.coverage, :base),
        ran_at: newest && newest.inserted_at
      )

    ~H"""
    <.card :if={@sha} icon="git_commit" title="Run details" data-part="test-details">
      <.card_section data-part="test-details-section">
        <div data-part="metadata-grid">
          <div data-part="metadata-row">
            <.metadata :if={@branch not in [nil, ""]} title="Branch">
              <.icon name="git_branch" /><span>{@branch}</span>
            </.metadata>
            <.metadata title="Commit"><.commit sha={@sha} report={@report} /></.metadata>
            <.metadata :if={@base} title="Compared with">
              <.commit sha={@base.git_commit_sha} report={@report} />
            </.metadata>
            <.metadata :if={@ran_at} title="Reported on">{date(@ran_at)}</.metadata>
          </div>
        </div>
      </.card_section>
    </.card>
    """
  end

  defp commit_sha(report, nil) do
    case report.previews ++ report.gradle_builds ++ Enum.map(report.bundles, &elem(&1, 0)) do
      [%{git_commit_sha: sha} | _] when sha not in [nil, ""] -> sha
      _ -> nil
    end
  end

  defp commit_sha(_report, %{git_commit_sha: sha}), do: if(sha not in [nil, ""], do: sha)

  attr :title, :string, required: true
  slot :inner_block, required: true

  defp metadata(assigns) do
    ~H"""
    <div data-part="metadata">
      <div data-part="title">{@title}</div>
      <span data-part="value">{render_slot(@inner_block)}</span>
    </div>
    """
  end

  # The SHA is uploaded, so only a hexadecimal one becomes a link.
  defp commit(assigns) do
    ~H"""
    <%= if @report.repository_url && @sha =~ ~r/\A[0-9a-f]+\z/i do %>
      <.link_button
        label={String.slice(@sha, 0, 9)}
        href={"#{@report.repository_url}/commit/#{@sha}"}
        variant="secondary"
        size="large"
        underline
        target="_blank"
        rel="noopener"
      />
    <% else %>
      {String.slice(@sha, 0, 9)}
    <% end %>
    """
  end

  defp test_runs(assigns) do
    ~H"""
    <.folded_card icon="subtask" title="Test runs" note={outcomes(@report.test_runs, "run")}>
      <.table id="test-runs" rows={@report.test_runs}>
        <:col :let={run} label="Scheme">
          <.link_cell label={test_run_name(run)} href={test_run_url(@report, run)} />
        </:col>
        <:col :let={run} label="Status">
          <.status_badge_cell status={status(run).status} label={status(run).label} />
        </:col>
        <:col :let={run} label="Tests">
          <.text_cell label={number(metric(@report, run, :ran_tests))} />
        </:col>
        <:col :let={run} label="Modules run">
          <.text_cell label={modules(@report.test_run_metrics[run.id])} />
        </:col>
        <:col :let={run} label="Duration">
          <.text_cell label={DateFormatter.format_duration_from_milliseconds(run.duration)} />
        </:col>
      </.table>
    </.folded_card>
    """
  end

  defp metric(report, run, key), do: report.test_run_metrics |> Map.get(run.id, %{}) |> Map.get(key, 0)

  defp modules(%{has_selective_testing_data: true, ran_test_modules: ran, skipped_test_modules: skipped}),
    do: "#{ran} of #{ran + skipped}"

  defp modules(%{ran_test_modules: ran}), do: "#{ran}"
  defp modules(_metrics), do: "-"

  defp test_run_name(%{build_system: "cargo", scheme: scheme}), do: Cargo.test_run_label(scheme)
  defp test_run_name(%{scheme: scheme}) when scheme in [nil, ""], do: "Unknown"
  defp test_run_name(%{scheme: scheme}), do: scheme

  defp builds(assigns) do
    report = assigns.report

    rows =
      Enum.map(report.builds, &%{id: &1.id, name: &1.scheme, detail: nil, status: &1.status, duration: &1.duration}) ++
        Enum.map(
          report.gradle_builds,
          &%{
            id: &1.id,
            name: &1.root_project_name,
            detail: Enum.join(&1.requested_tasks, " "),
            status: &1.status,
            duration: &1.duration_ms
          }
        )

    assigns = assign(assigns, :rows, rows)

    ~H"""
    <.folded_card icon="hammer" title="Builds" note={outcomes(@rows, "build")}>
      <.table id="builds" rows={@rows}>
        <:col :let={build} label="Build">
          <.link_cell
            label={build.name}
            description={build.detail}
            href={@report.urls.build_url.(%{project: @report.project, build: build})}
          />
        </:col>
        <:col :let={build} label="Status">
          <.status_badge_cell status={status(build).status} label={status(build).label} />
        </:col>
        <:col :let={build} label="Duration">
          <.text_cell label={DateFormatter.format_duration_from_milliseconds(build.duration)} />
        </:col>
      </.table>
    </.folded_card>
    """
  end

  defp bundles(assigns) do
    assigns =
      assign(
        assigns,
        :rows,
        Enum.map(assigns.report.bundles, fn {bundle, last} -> %{id: bundle.id, bundle: bundle, last: last} end)
      )

    ~H"""
    <.folded_card icon="chart_donut_4" title="Bundles" note={count(length(@rows), "bundle")}>
      <.table id="bundles" rows={@rows}>
        <:col :let={row} label="Bundle">
          <.link_cell
            label={row.bundle.name}
            href={@report.urls.bundle_url.(%{project: @report.project, bundle: row.bundle})}
          />
        </:col>
        <:col :let={row} label="Install size">
          <.text_cell label={size(row.bundle.install_size)} />
        </:col>
        <:col :let={row} label="Change">
          <.text_cell label={size_change(row.bundle.install_size, row.last && row.last.install_size)} />
        </:col>
        <:col :let={row} label="Download size">
          <.text_cell label={size(row.bundle.download_size)} />
        </:col>
      </.table>
    </.folded_card>
    """
  end

  defp size(nil), do: "Unknown"
  defp size(bytes), do: ByteFormatter.format_bytes(bytes)

  defp size_change(_size, nil), do: "-"
  defp size_change(size, size), do: "None"
  defp size_change(size, last) when size > last, do: "+#{ByteFormatter.format_bytes(size - last)}"
  defp size_change(size, last), do: "-#{ByteFormatter.format_bytes(last - size)}"

  # A project of one module has the summary's figures.
  defp coverage_modules(%{report: %{coverage: %{status: :complete, targets: [_, _ | _] = targets}}} = assigns) do
    {edited, others} = Enum.split_with(targets, & &1.patch)

    assigns =
      assign(assigns,
        label: module_label(assigns.report.project),
        edited: most_changed(edited, & &1.name),
        others: others |> Enum.reject(&(&1.change in [nil, 0.0])) |> most_changed(& &1.name)
      )

    ~H"""
    <.folded_card
      :if={@edited != [] or @others != []}
      icon="apps"
      title={"Coverage by #{String.downcase(@label)}"}
      note={"#{length(@edited)} edited, #{length(@others)} others"}
    >
      <.group :if={@edited != []} title="Edited in this pull request">
        <.table id="edited-modules" rows={@edited} row_key={&"edited-#{&1.name}"}>
          <:col :let={row} label={@label}><.text_cell label={row.name} /></:col>
          <:col :let={row} label="Coverage"><.coverage_cell coverage={row.coverage} /></:col>
          <:col :let={row} label="Change"><.change_cell change={row.change} /></:col>
          <:col :let={row} label="Changed lines covered">
            <.text_cell label={"#{number(row.patch.covered_lines)} of #{number(row.patch.executable_lines)}"} />
          </:col>
        </.table>
      </.group>
      <.group :if={@others != []} title="Changed without an edit here">
        <.table id="other-modules" rows={@others} row_key={&"other-#{&1.name}"}>
          <:col :let={row} label={@label}><.text_cell label={row.name} /></:col>
          <:col :let={row} label="Coverage"><.coverage_cell coverage={row.coverage} /></:col>
          <:col :let={row} label="Change"><.change_cell change={row.change} /></:col>
        </.table>
      </.group>
    </.folded_card>
    """
  end

  defp coverage_modules(assigns), do: ~H""

  defp coverage_files(%{report: %{coverage: %{status: :complete, changed_files: [_ | _] = files} = coverage}} = assigns) do
    edited_paths = MapSet.new(if(coverage.patch, do: coverage.patch.files, else: []), & &1.path)

    rows =
      Enum.map(files, &Map.put(&1, :coverage, Coverage.percentage(&1.covered_lines, &1.executable_lines)))

    {edited, others} = Enum.split_with(rows, &MapSet.member?(edited_paths, &1.path))
    assigns = assign(assigns, groups: [{"Edited in this pull request", edited}, {"Changed without an edit here", others}])

    ~H"""
    <.folded_card
      icon="file"
      title="Coverage by file"
      note={"#{@groups |> Enum.map(&length(elem(&1, 1))) |> Enum.sum()} largest changes"}
    >
      <.group :for={{title, rows} <- @groups} :if={rows != []} title={title}>
        <.table id={title} rows={rows} row_key={& &1.path}>
          <:col :let={row} label="File">
            <.text_and_description_cell
              label={Path.basename(row.path)}
              description={Path.dirname(row.path)}
              title={row.path}
            />
          </:col>
          <:col :let={row} label="Coverage"><.coverage_cell coverage={row.coverage} /></:col>
          <:col :let={row} label="Change"><.change_cell change={row.change} /></:col>
        </.table>
      </.group>
    </.folded_card>
    """
  end

  defp coverage_files(assigns), do: ~H""

  defp most_changed(rows, name),
    do: rows |> Enum.sort_by(&{-abs(&1.change || 0.0), &1.coverage, name.(&1)}) |> Enum.take(@max_coverage_rows)

  defp module_label(%Project{build_system: :mix}), do: "Application"
  defp module_label(%Project{build_system: :cargo}), do: "Package"
  defp module_label(_project), do: "Module"

  attr :title, :string, required: true
  slot :inner_block, required: true

  defp group(assigns) do
    ~H"""
    <h3 data-part="group-title">{@title}</h3>
    {render_slot(@inner_block)}
    """
  end

  defp coverage_cell(assigns) do
    ~H"""
    <div data-part="cell" data-type="text">
      <div data-part="coverage-cell">
        <.progress_bar value={@coverage} max={100} />
        <span data-part="percentage">{@coverage}%</span>
      </div>
    </div>
    """
  end

  defp change_cell(%{change: nil} = assigns), do: ~H|<.text_cell label="-" />|

  defp change_cell(assigns) do
    ~H"""
    <.badge_cell
      label={signed(@change)}
      color={
        cond do
          @change > 0 -> "success"
          @change < 0 -> "destructive"
          true -> "neutral"
        end
      }
      style="light-fill"
    />
    """
  end

  attr :label, :string, required: true
  attr :href, :string, required: true
  attr :description, :string, default: nil

  defp link_cell(assigns) do
    ~H"""
    <div data-part="cell" data-type="text">
      <a data-part="test-case-link" href={@href} title={@description} target="_blank" rel="noopener">{@label}</a>
    </div>
    """
  end

  # A Noora card that starts folded, with a `<summary>` for its header.
  attr :icon, :string, required: true
  attr :title, :string, required: true
  attr :note, :string, required: true
  slot :inner_block, required: true

  defp folded_card(assigns) do
    ~H"""
    <details class="noora-card" data-part="folded-card">
      <summary data-part="header">
        <div data-part="icon-with-title">
          <div data-part="icon"><.icon name={@icon} /></div>
          <span data-part="title">{@title}</span>
        </div>
        <div data-part="actions"><span data-part="note">{@note}</span><.chevrons /></div>
      </summary>
      <.card_section>{render_slot(@inner_block)}</.card_section>
    </details>
    """
  end

  defp chevrons(assigns) do
    ~H"""
    <span class="noora-ghost-button" data-variant="secondary" data-size="medium" data-part="trigger">
      <span data-part="icon-closed"><.icon name="chevron_down" /></span>
      <span data-part="icon-open"><.icon name="chevron_up" /></span>
    </span>
    """
  end

  defp list_header(assigns) do
    ~H"""
    <div data-part="header">
      <span data-part="title">{@title}</span>
      <span data-part="dot">•</span>
      <span data-part="count">{if @shown < @total, do: "#{@shown} of #{@total}", else: @total}</span>
      <.external_button label="View run" href={@href} />
    </div>
    """
  end

  defp test_title(assigns) do
    ~H"""
    <div data-part="title-and-subtitle">
      <h3 data-part="title">
        <a
          data-part="test-case-link"
          href={test_case_url(@report, @test)}
          target="_blank"
          rel="noopener"
        >{@test.name}</a>
      </h3>
      <span data-part="subtitle">
        {[@test.module_name, @test.suite_name] |> Enum.reject(&(&1 in [nil, ""])) |> Enum.join(" • ")}
      </span>
    </div>
    """
  end

  attr :label, :string, required: true
  attr :color, :string, required: true
  attr :name, :string, required: true
  attr :duration, :integer, default: nil
  attr :failure, :any, default: nil

  defp repetition(assigns) do
    ~H"""
    <div data-part="repetition-wrapper">
      <div data-part="repetition-item">
        <.badge label={@label} color={@color} style="light-fill" size="small" />
        <span data-part="repetition-name">{@name}</span>
        <span :if={@duration} data-part="repetition-duration">
          <.icon name="history" />{DateFormatter.format_duration_from_milliseconds(@duration)}
        </span>
      </div>
      <span :if={message(@failure)} data-part="repetition-failure">{message(@failure)}</span>
    </div>
    """
  end

  defp message(nil), do: nil

  defp message(failure) do
    location = if failure.path not in [nil, ""], do: "#{failure.path}:#{failure.line_number}"

    lines =
      (failure.message || "")
      |> String.trim()
      |> String.split(~r/\r\n|\r|\n/, trim: true)

    shown = lines |> Enum.take(@max_message_lines) |> Enum.map(&truncate/1)
    shown = if length(lines) > @max_message_lines, do: shown ++ ["…"], else: shown

    case Enum.reject([location | shown], &is_nil/1) do
      [] -> nil
      text -> Enum.join(text, "\n")
    end
  end

  defp truncate(line) do
    if String.length(line) > @max_message_line_length,
      do: String.slice(line, 0, @max_message_line_length) <> "…",
      else: line
  end

  defp outcome_badge(assigns) do
    ~H"""
    <.badge
      label={status(assigns).label}
      color={if @status == "failure", do: "destructive", else: "success"}
      style="light-fill"
      size="small"
    />
    """
  end

  attr :label, :string, required: true
  attr :href, :string, required: true
  attr :rest, :global

  defp external_button(assigns) do
    ~H"""
    <.button
      label={@label}
      href={@href}
      variant="secondary"
      size="medium"
      target="_blank"
      rel="noopener"
      {@rest}
    />
    """
  end

  defp status(%{status: "success"}), do: %{status: "success", label: "Passed"}
  defp status(%{status: "failure"}), do: %{status: "error", label: "Failed"}
  defp status(%{status: "failed_processing"}), do: %{status: "warning", label: "Couldn't be processed"}
  defp status(%{status: "skipped"}), do: %{status: "disabled", label: "Skipped"}
  defp status(%{status: "cancelled"}), do: %{status: "disabled", label: "Cancelled"}

  defp status(%{status: status}) when status in ["in_progress", "processing"],
    do: %{status: "in_progress", label: "Running"}

  defp status(_run), do: %{status: "disabled", label: "Unknown"}

  defp outcomes(runs, noun) do
    failed = Enum.count(runs, &(&1.status == "failure"))
    if failed > 0, do: "#{failed} of #{count(length(runs), noun)} failed", else: count(length(runs), noun)
  end

  defp test_run_url(report, test_run), do: report.urls.test_run_url.(%{project: report.project, test_run: test_run})

  defp test_case_url(%{project: project}, test),
    do: Environment.app_url(path: "/#{project.account.name}/#{project.name}/tests/test-cases/#{test.test_case_id}")

  defp coverage_url(report),
    do:
      report.urls.coverage_url.(%{
        project: report.project,
        sha: report.coverage_sha,
        pull_request_number: report.pull_request_number
      })

  defp blob_url(report, snippet) do
    path = URI.encode(snippet.path, &(&1 == ?/ or URI.char_unreserved?(&1)))
    "#{report.repository_url}/blob/#{report.coverage_sha}/#{path}#L#{snippet.line}"
  end

  defp count(1, noun), do: "1 #{noun}"
  defp count(count, noun), do: "#{number(count)} #{noun}s"

  defp number(number), do: number |> Integer.to_string() |> String.replace(~r/\B(?=(\d{3})+$)/, ",")

  defp signed(change) when change > 0, do: "+#{change}%"
  defp signed(change), do: "#{change}%"

  defp date(datetime), do: Calendar.strftime(datetime, "%-d %B %Y")
end
