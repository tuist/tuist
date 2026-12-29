defmodule TuistWeb.Coverage.Components do
  @moduledoc """
  The cells and words the coverage pages share: a file's coverage as a bar,
  a difference in percentage points, and
  the labels that word a commit's completeness, a gate's verdict and the
  reasons a comparison could not be made.
  """
  use TuistWeb, :html
  use Noora

  import TuistWeb.Components.EmptyCardSection

  alias Tuist.Tests.Coverage
  alias Tuist.Tests.Coverage.Commits
  alias TuistWeb.Helpers.TestLabels
  alias TuistWeb.Utilities.Query

  attr :branch, :string, required: true
  attr :branches, :list, required: true, doc: "The branches to pick among (`History.branches/2`)."
  attr :uri, URI, required: true
  attr :preset, :string, required: true
  attr :period, :any, required: true

  @doc """
  The branch dropdown and the period picker the Code Coverage page leads
  with. Picking a branch keeps the rest of the query but
  its cursor, which only means something within one branch; the period
  picker sends `coverage_period_changed`.
  """
  def coverage_filters(assigns) do
    ~H"""
    <div data-part="filters">
      <.dropdown
        id="coverage-branch-dropdown"
        label={@branch}
        secondary_text={dgettext("dashboard_tests", "Branch:")}
      >
        <:search>
          <input
            type="text"
            placeholder={dgettext("dashboard_tests", "Search...")}
            data-part="search-input"
          />
        </:search>
        <.menu_item
          :for={branch <- @branches}
          value={branch}
          label={branch}
          patch={"?#{@uri.query |> Query.put("branch", branch) |> Query.drop("after") |> Query.drop("before")}"}
          selected={@branch == branch}
        />
      </.dropdown>
      <.coverage_period_picker
        id="coverage-date-range-picker"
        selected_preset={@preset}
        period={@period}
      />
    </div>
    """
  end

  @doc """
  `path` with the query the Code Coverage page and a file's page share: the
  branch and the period, so moving between them keeps both.
  """
  def with_shared_query(path, params) do
    case Map.filter(params, fn {key, _value} -> key == "branch" or String.starts_with?(key, "coverage-") end) do
      shared when map_size(shared) == 0 -> path
      shared -> path <> "?" <> URI.encode_query(shared)
    end
  end

  @doc "The branch a page describes: the one `branch` names, or the project's default branch."
  def selected_branch(branch, _project) when is_binary(branch) and branch != "", do: branch
  def selected_branch(_branch, project), do: project.default_branch

  attr :files, :list,
    required: true,
    doc:
      "The files that moved most, `%{name, detail, covered_lines, executable_lines, change}`, with an `href` when they open a page; more than four stacks the rest."

  attr :targets, :list, required: true, doc: "The targets that moved most, as `files`."
  attr :files_href, :string, required: true, doc: "Where the files' View more leads."
  attr :targets_href, :string, required: true, doc: "Where the targets' View more leads."
  attr :targets_title, :string, required: true, doc: "What the project's build system calls the targets."
  attr :empty_title, :string, required: true
  attr :rest, :global

  @doc """
  The files and targets whose coverage moved most, side by side as the Tests
  page's Test Cases card lays out its two lists: up to four cards each, led
  by the umbrella coloured by direction, the edges of more stacked behind
  the last when there are more.
  """
  def coverage_changes_card(assigns) do
    ~H"""
    <.card title={dgettext("dashboard_tests", "Coverage Changes")} icon="umbrella" {@rest}>
      <div :if={@files != [] or @targets != []} data-part="changes-sections">
        <.card_section
          :for={
            {side, title, items, href} <- [
              {"files", dgettext("dashboard_tests", "Files"), @files, @files_href},
              {"targets", @targets_title, @targets, @targets_href}
            ]
          }
          data-part="changes-section"
          data-side={side}
        >
          <div data-part="header">
            <span data-part="title">{title}</span>
            <.button
              :if={items != []}
              variant="secondary"
              label={dgettext("dashboard_tests", "View more")}
              size="small"
              navigate={href}
              data-part="view-more"
            />
          </div>
          <div :if={items != []} data-part="changes-list">
            <%= for item <- Enum.take(items, 4) do %>
              <.link
                :if={Map.get(item, :href)}
                navigate={item.href}
                class="coverage-change-card"
                data-direction={direction(item.change)}
              >
                <.change_item item={item} />
              </.link>
              <div
                :if={is_nil(Map.get(item, :href))}
                class="coverage-change-card"
                data-direction={direction(item.change)}
              >
                <.change_item item={item} />
              </div>
            <% end %>
            <div :if={length(items) > 4} data-part="more-card" data-index="two"></div>
            <div :if={length(items) > 4} data-part="more-card" data-index="one"></div>
          </div>
          <span :if={items == []} data-part="empty">
            {dgettext("dashboard_tests", "No coverage change")}
          </span>
        </.card_section>
      </div>
      <.coverage_empty
        :if={@files == [] and @targets == []}
        title={@empty_title}
        image="table"
        data-part="empty-changes"
      />
    </.card>
    """
  end

  defp direction(change) when change < 0, do: "down"
  defp direction(_change), do: "up"

  attr :item, :map, required: true

  defp change_item(assigns) do
    ~H"""
    <div data-part="header">
      <div data-part="icon">
        <.icon name="umbrella" />
      </div>
      <div data-part="title-and-subtitle">
        <h3 data-part="title">{@item.name}</h3>
        <span :if={@item.detail} data-part="subtitle">{@item.detail}</span>
      </div>
      <span data-part="coverage">
        {Coverage.percentage(@item.covered_lines, @item.executable_lines)}%
      </span>
      <.badge
        label={"#{signed(@item.change)}%"}
        color={change_color(@item.change)}
        style="light-fill"
        size="small"
        data-part="change"
      />
    </div>
    """
  end

  attr :title, :string, required: true
  attr :description, :string, default: nil
  attr :get_started_href, :string, default: nil
  attr :image, :string, default: "line_chart", values: ~w(line_chart table)
  attr :rest, :global
  slot :actions

  def coverage_empty(assigns) do
    assigns = assign(assigns, :artwork, empty_artwork(assigns.image))

    ~H"""
    <.empty_card_section
      title={@title}
      description={@description}
      get_started_href={@get_started_href}
      {@rest}
    >
      <:actions>{render_slot(@actions)}</:actions>
      <:image>
        <img src={@artwork.light} data-theme="light" loading="lazy" decoding="async" />
        <img src={@artwork.dark} data-theme="dark" loading="lazy" decoding="async" />
      </:image>
    </.empty_card_section>
    """
  end

  def empty_artwork("table"), do: %{light: ~p"/images/empty_table_light.png", dark: ~p"/images/empty_table_dark.png"}

  def empty_artwork(_image),
    do: %{light: ~p"/images/empty_line_chart_light.png", dark: ~p"/images/empty_line_chart_dark.png"}

  defp change_color(delta) when delta < 0, do: "destructive"
  defp change_color(delta) when delta > 0, do: "success"
  defp change_color(_delta), do: "neutral"

  defp signed(delta) when delta > 0, do: "+#{delta}"
  defp signed(delta), do: "#{delta}"

  attr :delta, :float, default: nil, doc: "Percentage points moved since the complete commit before, or nil for none."

  @doc "How far a commit moved coverage, coloured by direction; a dash when there is nothing to compare with."
  def change_cell(assigns) do
    ~H"""
    <.badge_cell
      :if={@delta}
      style="light-fill"
      color={change_color(@delta)}
      label={"#{signed(@delta)}%"}
    />
    <.text_cell :if={is_nil(@delta)} label="—" />
    """
  end

  attr :covered, :integer, required: true
  attr :executable, :integer, required: true

  def coverage_cell(assigns) do
    ~H"""
    <div data-part="cell" data-type="text">
      <div data-part="coverage-cell">
        <.progress_bar value={@covered} max={max(@executable, 1)} />
        <span data-part="percentage">{Coverage.percentage(@covered, @executable)}%</span>
      </div>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :partial, :boolean, default: nil
  attr :dirty, :boolean, default: false

  @doc """
  Whether a run measured every test (Full) or selective testing left some or
  all of them out (Partial), nil for no run, and, for a run whose checkout
  had uncommitted changes, an Uncommitted label beside it.
  """
  def run_kind_cell(assigns) do
    ~H"""
    <div :if={not is_nil(@partial)} data-part="coverage-run-kind">
      <.tooltip_badge_cell
        id={@id}
        label={
          if @partial,
            do: dgettext("dashboard_tests", "Partial"),
            else: dgettext("dashboard_tests", "Full")
        }
        color="neutral"
        description={
          if @partial,
            do:
              dgettext(
                "dashboard_tests",
                "Selective testing, or a filter, left some or all of the run's tests out, so it measured part of the scheme or none of it. Its coverage is only what it ran; the commit's figure carries what it skipped from earlier runs."
              ),
            else:
              dgettext(
                "dashboard_tests",
                "Every test of the run's scheme ran, so it measured the scheme in full."
              )
        }
      />
      <.tooltip_badge_cell
        :if={@dirty}
        id={"#{@id}-uncommitted"}
        label={dgettext("dashboard_tests", "Uncommitted")}
        color="information"
        description={
          dgettext(
            "dashboard_tests",
            "The run's checkout had uncommitted changes. Its coverage counts like any other run's, for the files' contents it ran."
          )
        }
      />
    </div>
    <.text_cell :if={is_nil(@partial)} label="—" />
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :color, :string, required: true
  attr :description, :string, required: true

  @doc """
  A table's badge cell with a tooltip that says what the badge means, titled
  by the badge. The tooltip wraps the badge only, not the cell, so it opens
  over the badge and right against it.
  """
  def tooltip_badge_cell(assigns) do
    ~H"""
    <div data-part="cell" data-type="badge">
      <.tooltip id={@id} size="large" title={@label} description={@description}>
        <:trigger :let={attrs}>
          <span {attrs} tabindex="0">
            <.badge label={@label} color={@color} style="light-fill" size="medium" />
          </span>
        </:trigger>
      </.tooltip>
    </div>
    """
  end

  @doc """
  Where a coverage page's back button leads when it was opened from another
  coverage page (the `from` parameter the links out of a branch, a pull
  request or a commit carry): that page, named for what it is. Nil when
  `from` is missing or points anywhere but the project's coverage pages.
  """
  def back_to(nil, _account_name, _project_name), do: nil

  def back_to(from, account_name, project_name) do
    base = "/#{account_name}/#{project_name}/tests/coverage"
    %URI{path: path, scheme: scheme, host: host} = URI.parse(from)

    if is_nil(scheme) and is_nil(host) and is_binary(path) and (path == base or String.starts_with?(path, base <> "/")) and
         not String.contains?(from, ["//", "\\"]) do
      %{label: path |> String.replace_prefix(base, "") |> String.split("/", trim: true) |> back_label(), href: from}
    end
  end

  defp back_label(["branches" | branch]) when branch != [],
    do: dgettext("dashboard_tests", "Branch %{name}", name: Enum.map_join(branch, "/", &URI.decode/1))

  defp back_label(["commits", sha]), do: dgettext("dashboard_tests", "Commit %{name}", name: short_sha(sha))
  defp back_label(["pulls", number]), do: dgettext("dashboard_tests", "Pull request #%{number}", number: number)
  defp back_label(["commits"]), do: dgettext("dashboard_tests", "Recent Commits")
  defp back_label(_path), do: dgettext("dashboard_tests", "Code Coverage")

  @doc false
  def short_sha(sha), do: String.slice(sha || "", 0, 7)

  @doc """
  The figure a commit is shown with: its reported coverage once its runs
  skipped tests, what a full run would measure when every one of them was
  carried forward and the confirmed part of it otherwise (the lines known to
  be covered among those that could be counted), and what the runs measured
  when nothing was skipped.
  """
  def displayed_coverage(%{reported: %{kind: kind, coverage: coverage}}) when kind in ~w(reported partial), do: coverage
  def displayed_coverage(%{coverage: coverage}), do: coverage

  @doc "The line totals behind `displayed_coverage/1`, from a commit's published summary (nil when there is none)."
  def displayed_lines(%{reported_kind: kind, reported_covered_lines: covered, reported_executable_lines: executable})
      when kind in ~w(reported partial), do: %{covered_lines: covered, executable_lines: executable}

  def displayed_lines(%{covered_lines: covered, executable_lines: executable}),
    do: %{covered_lines: covered, executable_lines: executable}

  def displayed_lines(_summary), do: %{covered_lines: 0, executable_lines: 0}

  @doc """
  What the page says about a commit whose figure is incomplete
  (`Tuist.Tests.Coverage.Commits.incomplete?/1`).
  """
  def incomplete_title(commit) do
    reasons = Commits.gap_reasons(commit)

    cond do
      :dirty_run_excluded in reasons ->
        dgettext(
          "dashboard_tests",
          "Some coverage only came from runs on a checkout with uncommitted changes, which don't count, so the actual coverage may be higher."
        )

      :missing_schemes in reasons ->
        dgettext(
          "dashboard_tests",
          "This commit has no coverage from a scheme that recent commits had, and its pipeline never signalled it finished, so a test job may not have reported and the actual coverage may be higher."
        )

      :run_data_unavailable in reasons ->
        dgettext(
          "dashboard_tests",
          "Some of the runs' data couldn't be read in time, so their coverage may be missing and the actual coverage may be higher."
        )

      :uninstrumented_code in reasons ->
        dgettext(
          "dashboard_tests",
          "Some of the code the tests ran came from the binary cache as binaries built without coverage counters, so what they covered in it is unknown and the actual coverage may be higher. The Targets tab lists them as not measured."
        )

      true ->
        skipped_title(commit)
    end
  end

  defp skipped_title(%{reported_kind: "partial", skipped_tests_count: skipped, carried_tests_count: carried})
       when skipped > carried do
    dngettext(
      "dashboard_tests",
      "Some tests were skipped, and the coverage of %{count} of them couldn't be determined, so the actual coverage may be higher.",
      "Some tests were skipped, and the coverage of %{count} of them couldn't be determined, so the actual coverage may be higher.",
      skipped - carried,
      count: skipped - carried
    )
  end

  defp skipped_title(_commit),
    do:
      dgettext(
        "dashboard_tests",
        "Some tests were skipped, and their coverage couldn't be fully determined, so the actual coverage may be higher."
      )

  @doc """
  What a group of gap reasons (`Tuist.Tests.Coverage.Commits.gap_groups/1`)
  is called on a commit's Gaps tab, what it means, and what fixes it.
  """
  def gap_group_title(:missing_schemes), do: dgettext("dashboard_tests", "A scheme didn't report")
  def gap_group_title(:uninstrumented), do: dgettext("dashboard_tests", "Code reused from the binary cache")
  def gap_group_title(:caller_selected), do: dgettext("dashboard_tests", "Only some tests were asked for")
  def gap_group_title(:no_evidence), do: dgettext("dashboard_tests", "Skipped tests with no recorded coverage")
  def gap_group_title(:evidence_without_lines), do: dgettext("dashboard_tests", "Recorded coverage without line numbers")
  def gap_group_title(:evidence_expired), do: dgettext("dashboard_tests", "Recorded coverage expired")
  def gap_group_title(:changed), do: dgettext("dashboard_tests", "Skipped tests whose recorded coverage is out of date")
  def gap_group_title(:unidentified_tests), do: dgettext("dashboard_tests", "Some skipped tests couldn't be identified")
  def gap_group_title(:unbuilt_files), do: dgettext("dashboard_tests", "Files no run compiled")
  def gap_group_title(:no_history), do: dgettext("dashboard_tests", "No earlier full run to compare with")
  def gap_group_title(:test_failed), do: dgettext("dashboard_tests", "Skipped tests that failed last time")
  def gap_group_title(:run_data), do: dgettext("dashboard_tests", "Run data arrived late")
  def gap_group_title(:dirty), do: dgettext("dashboard_tests", "Runs with uncommitted changes")
  def gap_group_title(:partial_schemes), do: dgettext("dashboard_tests", "Every run skipped tests")

  @doc false
  def gap_group_description(:missing_schemes, _project),
    do:
      dgettext(
        "dashboard_tests",
        "Recent commits all had coverage from a scheme this one doesn't have. This commit's pipeline never signalled it finished, so Tuist completed it two hours after its last upload and can't tell whether the scheme's job failed or wasn't meant to run."
      )

  def gap_group_description(:uninstrumented, project),
    do:
      dgettext(
        "dashboard_tests",
        "Some code came from the binary cache as binaries without coverage data, so Tuist can't tell which of their lines the tests ran. The %{tab} tab lists them as Not measured.",
        tab: TestLabels.coverage_targets_label(project)
      )

  def gap_group_description(:caller_selected, _project),
    do:
      dgettext(
        "dashboard_tests",
        "Every run of a scheme ran only the tests passed to it, for example with -only-testing, so the coverage of the other tests is unknown."
      )

  def gap_group_description(:no_evidence, _project),
    do:
      dgettext(
        "dashboard_tests",
        "Tuist carries a skipped test's coverage forward from what an earlier run recorded for it. No run recorded coverage for these tests, which happens when tests run in parallel in one process or the test target doesn't link TestCoverageAttribution."
      )

  def gap_group_description(:evidence_without_lines, _project),
    do:
      dgettext(
        "dashboard_tests",
        "For some skipped tests, the last full run recorded which files they ran but not which lines, so their coverage can't be reused."
      )

  def gap_group_description(:evidence_expired, _project),
    do:
      dgettext(
        "dashboard_tests",
        "Tuist keeps per-test coverage for a limited time, and the run that recorded it for some skipped tests has expired."
      )

  def gap_group_description(:changed, _project),
    do:
      dgettext(
        "dashboard_tests",
        "Tuist carries a skipped test's coverage forward from what an earlier run recorded for it. For these tests, a file they ran has changed since that run, so the recording no longer applies."
      )

  def gap_group_description(:unidentified_tests, _project),
    do:
      dgettext(
        "dashboard_tests",
        "Tuist couldn't tell which tests selective testing skipped: a tracked file changed, a skipped target's test files changed, or a skipped target never ran in the last full run. Their coverage is unknown, and the Tests bar on the Overview doesn't count them."
      )

  def gap_group_description(:unbuilt_files, _project),
    do:
      dgettext(
        "dashboard_tests",
        "No run at this commit compiled some files. Tuist reuses an earlier run's coverage for such a file only when the file is unchanged and every test that covered it was carried forward, which wasn't the case for these."
      )

  def gap_group_description(:no_history, _project),
    do:
      dgettext(
        "dashboard_tests",
        "Tuist found no earlier full run, or no list of the files at one of the commits, so it can't tell which coverage still applies."
      )

  def gap_group_description(:test_failed, _project),
    do:
      dgettext(
        "dashboard_tests",
        "Some skipped tests failed in the run their coverage would come from, so it isn't reused."
      )

  def gap_group_description(:run_data, _project),
    do: dgettext("dashboard_tests", "Some of the runs' data couldn't be read yet when this figure was computed.")

  def gap_group_description(:dirty, _project),
    do:
      dgettext(
        "dashboard_tests",
        "Some coverage came only from runs with uncommitted changes, which didn't count when this figure was computed."
      )

  def gap_group_description(:partial_schemes, _project),
    do:
      dgettext(
        "dashboard_tests",
        "Every run of a scheme skipped some tests without saying which, so their coverage is unknown."
      )

  @doc false
  def gap_group_fix(:missing_schemes),
    do:
      dgettext(
        "dashboard_tests",
        "Run the missing test job again, or signal completion from your pipeline if the scheme isn't meant to run on this commit."
      )

  def gap_group_fix(:uninstrumented), do: dgettext("dashboard_tests", "Run the tests once without the binary cache.")

  def gap_group_fix(:caller_selected),
    do: dgettext("dashboard_tests", "Run the whole scheme at least once on this commit.")

  def gap_group_fix(:no_evidence),
    do:
      dgettext(
        "dashboard_tests",
        "Link TestCoverageAttribution to the test targets, then run all tests on the default branch."
      )

  def gap_group_fix(:evidence_without_lines),
    do: dgettext("dashboard_tests", "Run all tests with an up-to-date Tuist CLI.")

  def gap_group_fix(:evidence_expired), do: dgettext("dashboard_tests", "Run all tests on the default branch more often.")

  def gap_group_fix(:changed),
    do:
      dgettext(
        "dashboard_tests",
        "Running all tests on the default branch more often, for example after each merge, keeps the recordings current."
      )

  def gap_group_fix(:unidentified_tests),
    do:
      dgettext(
        "dashboard_tests",
        "Run all tests on the default branch, so the next commits have a full run to compare with."
      )

  def gap_group_fix(:unbuilt_files),
    do:
      dgettext("dashboard_tests", "Running all tests on the default branch more often keeps more files carried forward.")

  def gap_group_fix(:no_history),
    do: dgettext("dashboard_tests", "Run all tests on the default branch from a clean checkout.")

  def gap_group_fix(:test_failed), do: dgettext("dashboard_tests", "Fix those tests and run them again.")

  def gap_group_fix(:run_data),
    do: dgettext("dashboard_tests", "Nothing: Tuist computes the figure again once the data arrives.")

  def gap_group_fix(:dirty), do: dgettext("dashboard_tests", "Run the tests again: those runs count now.")

  def gap_group_fix(:partial_schemes),
    do: dgettext("dashboard_tests", "Run the whole scheme at least once on this commit.")

  @doc """
  What a commit's Gaps tab opens with: the figure is a floor (the title),
  and how many skipped tests' coverage couldn't be determined, when that is
  known (the description).
  """
  def gaps_summary_title(summary),
    do: dgettext("dashboard_tests", "Coverage is at least %{coverage}%", coverage: displayed_coverage(summary))

  @doc false
  def gaps_summary_description(%{skipped_tests_count: skipped, carried_tests_count: carried}) when skipped > carried do
    dngettext(
      "dashboard_tests",
      "The coverage of %{number} skipped test couldn't be determined, so the real figure may be higher.",
      "The coverage of %{number} skipped tests couldn't be determined, so the real figure may be higher.",
      skipped - carried,
      number: TuistWeb.CldrHelpers.format_count(skipped - carried)
    )
  end

  def gaps_summary_description(_summary),
    do: dgettext("dashboard_tests", "Some of the coverage couldn't be determined, so the real figure may be higher.")

  @doc """
  A commit's status (`Tuist.Tests.Coverage.Commits.status/1`), in a list or
  on its own page: `Not measured`, `In Progress`, `Incomplete` or `Complete`.
  """
  def commit_status_label(commit) do
    case Commits.status(commit) do
      :not_measured -> dgettext("dashboard_tests", "Not measured")
      :in_progress -> dgettext("dashboard_tests", "In Progress")
      :incomplete -> dgettext("dashboard_tests", "Incomplete")
      :complete -> dgettext("dashboard_tests", "Complete")
    end
  end

  @doc "What a commit's status means, for the status's tooltip."
  def commit_status_title(commit) do
    case Commits.status(commit) do
      :not_measured ->
        dgettext("dashboard_tests", "No run of this commit gathered coverage, so it has no figure of its own.")

      :in_progress ->
        dgettext(
          "dashboard_tests",
          "This commit's coverage pipeline has not signalled completion yet, so more runs may still land and its gates wait. Without a signal, it completes two hours after its last upload."
        )

      :incomplete ->
        incomplete_title(commit)

      :complete ->
        dgettext(
          "dashboard_tests",
          "This commit's coverage pipeline signalled it finished, or no run reported for two hours, so its figure is final and its gates are decided."
        )
    end
  end

  def commit_status_color(commit) do
    case Commits.status(commit) do
      :in_progress -> "information"
      :complete -> "success"
      _status -> "neutral"
    end
  end

  @doc """
  When a point of a coverage series happened, for the chart's axis: the start
  of the day, week or month it stands for when grouped, otherwise the commit's
  own time.
  """
  def point_time(point) do
    case Map.get(point, :period) || point.committed_at do
      %DateTime{} = at -> DateTime.to_iso8601(at)
      at -> NaiveDateTime.to_iso8601(at)
    end
  end

  @doc """
  How far coverage moved from a series' first point to its last, in
  percentage points: no change for a single point, nil for no point at all.
  """
  def period_trend([]), do: nil

  def period_trend([first | _] = series) do
    last = List.last(series)
    if is_number(first.coverage) and is_number(last.coverage), do: Float.round(last.coverage - first.coverage, 1)
  end

  @doc """
  How much a count moved from a series' first point to its last, as a
  percentage of the first: no change for a single point or a count that
  stayed at zero, and the whole of it (100%) for one that grew from zero,
  which has no share of zero to read; nil for no point at all.
  """
  def count_trend([], _field), do: nil

  def count_trend([first | _] = series, field) do
    from = Map.get(first, field) || 0
    to = Map.get(List.last(series), field) || 0

    cond do
      from > 0 -> Float.round((to - from) / from * 100, 1)
      to > 0 -> 100.0
      true -> 0.0
    end
  end

  @doc "The directory a file sits in, or nil for one at the repository's root."
  def parent_dir(path) do
    case Path.dirname(path) do
      "." -> nil
      dir -> dir
    end
  end

  @doc """
  Where a file's own page lives, on `branch` over the period the `params`
  carry (their `coverage-*` keys), leading back to `from`.
  """
  def coverage_file_href(account_name, project_name, path, {:commit, sha}, from) do
    "/#{account_name}/#{project_name}/tests/coverage/files/#{encode_path(path)}?" <>
      URI.encode_query(%{"commit" => sha, "from" => from})
  end

  def coverage_file_href(account_name, project_name, path, branch, params, from) do
    period = Map.filter(params, fn {key, _value} -> String.starts_with?(key, "coverage-") end)

    "/#{account_name}/#{project_name}/tests/coverage/files/#{encode_path(path)}?" <>
      URI.encode_query(Map.merge(period, %{"branch" => branch, "from" => from}))
  end

  @doc false
  def encode_path(path), do: path |> String.split("/") |> Enum.map_join("/", &encode_segment/1)

  defp encode_segment(segment), do: URI.encode(segment, &URI.char_unreserved?/1)

  attr :file, :map, required: true, doc: "A file's detail, from `Commits.file_detail/4`."
  attr :branch, :string, default: nil

  attr :trend, :map,
    default: nil,
    doc: """
    On a branch, the file's figures at its latest complete commit in the
    period and its coverage over the period: `latest`, `points`, `grouping`,
    `trends` and `selected_widget`, as `coverage_analytics_card/1` takes
    them; nil at one commit, which shows its figures alone.
    """

  @doc """
  One file's coverage, on a branch over a period (its figures and trend) or
  at one commit (its figures), with the lines skipped tests' coverage was
  carried into. Its page lists the functions under it.
  """
  def coverage_file_view(%{trend: nil} = assigns) do
    assigns = assign(assigns, :functions, Map.get(assigns.file, :functions, []))

    ~H"""
    <.card
      title={dgettext("dashboard_tests", "Analytics")}
      icon="chart_arcs"
      data-part="file-summary-card"
    >
      <.card_section data-part="file-summary-section">
        <div data-part="widgets">
          <.widget
            id="widget-coverage-file-percentage"
            title={dgettext("dashboard_tests", "Code Coverage")}
            description={
              dgettext(
                "dashboard_tests",
                "Share of the file's executable lines the tests ran at least once."
              )
            }
            value={"#{Coverage.percentage(@file.covered_lines, @file.executable_lines)}%"}
          />
          <.widget
            id="widget-coverage-file-lines"
            title={dgettext("dashboard_tests", "Covered lines")}
            description={
              with_note(
                dgettext("dashboard_tests", "Executable lines the tests ran at least once."),
                outside_functions_note(@file)
              )
            }
            value={"#{format_number(@file.covered_lines)} / #{format_number(@file.executable_lines)}"}
          />
          <.widget
            :if={@functions != []}
            id="widget-coverage-file-functions"
            title={dgettext("dashboard_tests", "Functions")}
            description={
              dgettext("dashboard_tests", "Functions the compiler instrumented in the file.")
            }
            value={format_number(length(@functions))}
          />
        </div>
      </.card_section>
    </.card>
    """
  end

  def coverage_file_view(assigns) do
    ~H"""
    <.coverage_analytics_card
      branch={@branch}
      latest={@trend.latest}
      trends={@trend.trends}
      points={@trend.points}
      grouping={@trend.grouping}
      selected_widget={@trend.selected_widget}
      covered_lines_note={outside_functions_note(@file)}
    />
    """
  end

  # The covered lines no listed function owns, such as code a macro generates
  # on its own line, as a sentence for the covered lines' description: nil
  # when the functions account for them all, or while a function's own
  # covered lines are unknown.
  defp outside_functions_note(file) do
    functions = Map.get(file, :functions, [])

    with [_ | _] <- functions,
         true <- Enum.all?(functions, &is_integer(&1.covered_lines)),
         count when count > 0 <- file.covered_lines - (functions |> Enum.map(& &1.covered_lines) |> Enum.sum()) do
      dngettext(
        "dashboard_tests",
        "%{count} of them belongs to no function, such as code a macro generates.",
        "%{count} of them belong to no function, such as code a macro generates.",
        count
      )
    else
      _ -> nil
    end
  end

  defp with_note(description, nil), do: description
  defp with_note(description, note), do: description <> " " <> note

  attr :id, :string, default: "coverage-files-table"

  attr :rows, :list, required: true, doc: "Files with `path`, `covered_lines` and `executable_lines`."

  attr :file_href, :any, default: nil, doc: "A file's page, from its path; nil when the files open nothing."
  attr :meta, :map, required: true, doc: "`current_page` and `total_pages`."
  attr :page_patch, :any, required: true
  attr :sort_by, :string, required: true, doc: "The column the files are sorted by: `path` or `coverage`."
  attr :sort_order, :string, required: true
  attr :sort_patch, :any, required: true, doc: "The patch that sorts by a column."

  @doc """
  A list of files, each opening on its own page with its coverage.
  """
  def coverage_files_table(assigns) do
    ~H"""
    <div data-part="files-table">
      <.table
        id={@id}
        rows={@rows}
        row_navigate={if @file_href, do: fn file -> @file_href.(file.path) end}
      >
        <:col
          :let={file}
          label={dgettext("dashboard_tests", "File")}
          patch={@sort_by == "path" && @sort_patch.("path")}
          sort_order={@sort_by == "path" && @sort_order}
        >
          <.text_and_description_cell
            label={Path.basename(file.path)}
            description={parent_dir(file.path)}
          />
        </:col>
        <:col
          :let={file}
          label={dgettext("dashboard_tests", "File coverage")}
          patch={@sort_by == "coverage" && @sort_patch.("coverage")}
          sort_order={@sort_by == "coverage" && @sort_order}
        >
          <.coverage_cell covered={file.covered_lines} executable={file.executable_lines} />
        </:col>
        <:empty_state>
          <.table_empty_state
            icon="file"
            title={dgettext("dashboard_tests", "No file matches this search")}
            subtitle={dgettext("dashboard_tests", "Try updating your search")}
          />
        </:empty_state>
      </.table>
      <.pagination_group
        :if={@meta.total_pages > 1}
        current_page={@meta.current_page}
        number_of_pages={@meta.total_pages}
        page_patch={@page_patch}
      />
    </div>
    """
  end

  attr :id, :string, required: true
  attr :selected_preset, :string, required: true
  attr :period, :any, required: true

  @doc """
  The period a coverage page's figures cover, for the header of each card
  that depends on it; every picker on a page sets the same period.
  """
  def coverage_period_picker(assigns) do
    ~H"""
    <.date_picker
      id={@id}
      name="coverage-date-range"
      presets={[
        %{id: "last-7-days", label: dgettext("dashboard_tests", "Last 7 days"), period: {7, :day}},
        %{id: "last-30-days", label: dgettext("dashboard_tests", "Last 30 days"), period: {30, :day}},
        %{
          id: "last-12-months",
          label: dgettext("dashboard_tests", "Last 12 months"),
          period: {12, :month}
        },
        %{id: "custom", label: dgettext("dashboard_tests", "Custom")}
      ]}
      selected_preset={@selected_preset}
      period={@period}
      on_period_change="coverage_period_changed"
      max={Date.utc_today()}
    >
      <:actions>
        <.button
          label={dgettext("dashboard_tests", "Apply")}
          phx-click={JS.dispatch("phx:date-picker-apply", detail: %{id: @id})}
        />
      </:actions>
    </.date_picker>
    """
  end

  attr :branch, :string, required: true
  attr :latest, :map, default: nil, doc: "The branch's latest measured point in the period, or nil."
  attr :trends, :map, required: true
  attr :points, :list, required: true
  attr :selected_widget, :string, required: true

  attr :grouping, :atom,
    required: true,
    doc: "What each point stands for (`History.trend_points/3`): a commit, or a day, week or month; the tooltip names it."

  attr :point_href, :any, default: nil, doc: "The page a chart point opens, from the point; nil when points open nothing."
  attr :covered_lines_note, :string, default: nil, doc: "A sentence the covered lines' description ends with."
  attr :empty_description, :string, default: nil, doc: "A sentence under the empty state's title."

  slot :actions
  slot :details, doc: "Figures shown under the chart."
  slot :empty_actions, doc: "Links under the empty state's title."

  @doc """
  A branch's coverage over the period: its latest measured commit's figure,
  covered and executable lines, each with its change over the period, and the
  chart the selected one switches to. The Code Coverage page shows it for the
  default branch, and a branch's page for its own.
  """
  def coverage_analytics_card(assigns) do
    ~H"""
    <.card
      title={dgettext("dashboard_tests", "Analytics")}
      icon="chart_arcs"
      data-part="analytics"
    >
      <:actions>{render_slot(@actions)}</:actions>
      <div data-part="analytics-content">
        <div :if={@latest} data-part="widgets">
          <.widget
            id="widget-coverage"
            title={dgettext("dashboard_tests", "Code Coverage")}
            description={
              dgettext(
                "dashboard_tests",
                "Share of executable lines covered at the latest measured commit of %{branch}, %{sha}, pooled over the schemes that measured it.",
                branch: @branch,
                sha: short_sha(@latest.git_commit_sha)
              )
            }
            value={"#{@latest.coverage}%"}
            legend_color="primary"
            trend_value={@trends["coverage"]}
            trend_label={dgettext("dashboard_tests", "over the period")}
            phx_click="select_widget"
            phx_value_widget="coverage"
            selected={@selected_widget == "coverage"}
          />
          <.widget
            id="widget-coverage-covered-lines"
            title={dgettext("dashboard_tests", "Covered lines")}
            description={
              with_note(
                dgettext("dashboard_tests", "Lines that commit's tests ran at least once."),
                @covered_lines_note
              )
            }
            value={format_number(@latest.covered_lines)}
            legend_color="secondary"
            trend_value={@trends["covered_lines"]}
            trend_label={dgettext("dashboard_tests", "over the period")}
            phx_click="select_widget"
            phx_value_widget="covered_lines"
            selected={@selected_widget == "covered_lines"}
          />
          <.widget
            id="widget-coverage-executable-lines"
            title={dgettext("dashboard_tests", "Executable lines")}
            description={
              dgettext(
                "dashboard_tests",
                "Lines the compiler instrumented for coverage at that commit."
              )
            }
            value={format_number(@latest.executable_lines)}
            legend_color="tertiary"
            trend_value={@trends["executable_lines"]}
            trend_type={:neutral}
            trend_label={dgettext("dashboard_tests", "over the period")}
            phx_click="select_widget"
            phx_value_widget="executable_lines"
            selected={@selected_widget == "executable_lines"}
          />
        </div>
        <.card_section :if={@latest}>
          <div data-part="analytics-chart">
            <.coverage_trend_chart
              id="coverage-chart"
              points={@points}
              metric={@selected_widget}
              grouping={@grouping}
              point_href={@point_href}
            />
          </div>
        </.card_section>
        <.card_section :if={@details != []} data-part="analytics-details">
          {render_slot(@details)}
        </.card_section>
        <.coverage_empty
          :if={is_nil(@latest)}
          title={
            dgettext("dashboard_tests", "No complete commit on %{branch} in this period",
              branch: @branch
            )
          }
          description={@empty_description}
          get_started_href="https://tuist.dev/en/docs/guides/features/test-code-coverage"
          data-part="empty-analytics"
        >
          <:actions>{render_slot(@empty_actions)}</:actions>
        </.coverage_empty>
      </div>
    </.card>
    """
  end

  attr :id, :string, required: true
  attr :points, :list, required: true, doc: "The trend's points, oldest first (`History.trend_points/3`)."

  attr :grouping, :atom, required: true, doc: "What each point stands for."
  attr :point_href, :any, default: nil, doc: "The page a point opens when clicked, from the point."

  attr :metric, :string,
    default: "coverage",
    values: ~w(coverage covered_lines executable_lines),
    doc: "What the chart plots: the coverage percentage, or one of the counts behind it."

  @doc """
  A branch's coverage over time, one point per chained commit: the chart the
  Code Coverage page and a branch's page lead with. Their widgets switch it
  to one of the counts behind the figure.
  """
  def coverage_trend_chart(assigns) do
    assigns =
      assigns
      |> assign(:unit, if(assigns.metric == "coverage", do: "%", else: ""))
      |> assign(:series_name, metric_label(assigns.metric))
      |> assign(:color, metric_color(assigns.metric))

    ~H"""
    <.chart
      id={@id}
      type="line"
      extra_options={
        %{
          # The last date's label centres on the last point, so the plot
          # leaves room on its right for half of it, as much as the y axis's
          # labels take on the left.
          grid: %{left: "0.4%", right: "24px", height: "88%", top: "5%"},
          # One category per point, in order: commits can share a timestamp
          # (a rebase or cherry-pick commits several in one second), and
          # points keyed by their time would share a category, which the
          # axis tooltip then lists all of. Points address it by index.
          xAxis: %{
            boundaryGap: false,
            type: "category",
            data: Enum.map(@points, &point_time/1),
            axisLabel: %{
              color: "var:noora-surface-label-secondary",
              formatter: "fn:toLocaleDate",
              customValues: [0, length(@points) - 1],
              padding: [10, 0, 0, 0]
            }
          },
          yAxis: %{
            splitNumber: 4,
            splitLine: %{lineStyle: %{color: "var:noora-chart-lines"}},
            axisLabel: %{
              color: "var:noora-surface-label-secondary",
              formatter: "{value}" <> @unit
            }
          },
          legend: %{show: false},
          tooltip: %{valueFormat: "{value}" <> @unit, dateFormat: date_format(@grouping)}
        }
      }
      series={[
        %{
          color: @color,
          data: @points |> Enum.with_index() |> Enum.map(&chart_point(&1, @metric, @point_href)),
          name: @series_name,
          type: "line",
          smooth: 0.1,
          symbol: "circle",
          symbolSize: 4
        }
      ]}
      y_axis_min={0}
      y_axis_max={if @metric == "coverage", do: 100}
    />
    """
  end

  defp chart_point({point, index}, metric, nil), do: [index, metric_value(point, metric)]

  defp chart_point({point, index}, metric, href), do: %{value: [index, metric_value(point, metric)], url: href.(point)}

  defp date_format(:commit), do: "minute"
  defp date_format(grouping) when grouping in [:day, :week, :month], do: Atom.to_string(grouping)

  defp metric_value(point, "coverage"), do: point.coverage
  defp metric_value(point, "covered_lines"), do: point.covered_lines
  defp metric_value(point, "executable_lines"), do: point.executable_lines

  defp metric_label("coverage"), do: dgettext("dashboard_tests", "Code Coverage")
  defp metric_label("covered_lines"), do: dgettext("dashboard_tests", "Covered lines")
  defp metric_label("executable_lines"), do: dgettext("dashboard_tests", "Executable lines")

  # Each metric keeps the colour of its widget on the Code Coverage page.
  defp metric_color("coverage"), do: "var:noora-chart-primary"
  defp metric_color("covered_lines"), do: "var:noora-chart-secondary"
  defp metric_color("executable_lines"), do: "var:noora-chart-tertiary"
end
