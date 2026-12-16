defmodule Tuist.Tests.Selections do
  @moduledoc """
  The reads behind coverage-based test selection's pages. Each `tuist test`
  invocation that asked for a selection has an impact run
  (`Tuist.TestImpactAnalysis.Run`): the diff it used against its baseline,
  the nearest ancestor whose full run recorded per-test coverage evidence,
  the outcome (`selected`, or `fallback` when it continued as default
  selective testing), the trace of the rules that decided it and the
  counts. What it decided for each test in the requested modules is stored
  as its decision (`Tuist.TestImpactAnalysis.Decision`): the selected
  tests, each with its reason and the changed file that matched; the
  baseline runs' other tests in the requested modules are the skipped ones. A
  fallback that found its baseline decides no test: its tests, like those
  of the modules hashing skipped, are the baseline run's. The test runs an
  invocation reported point to its impact run (`test_impact_run_id`).

  These back the Test Selection page and the Selective Testing tabs of a
  test run and a test case run.
  """
  import Ecto.Query

  alias Tuist.ClickHouseRepo
  alias Tuist.Repo
  alias Tuist.Shards.ShardPlan
  alias Tuist.Shards.ShardPlanModule
  alias Tuist.Shards.ShardPlanTestSuite
  alias Tuist.TestImpactAnalysis.Decision
  alias Tuist.TestImpactAnalysis.Run
  alias Tuist.TestImpactAnalysis.RunRecord
  alias Tuist.TestImpactAnalysis.Runs
  alias Tuist.TestImpactAnalysis.Storage
  alias Tuist.TestImpactAnalysis.TrackedFiles
  alias Tuist.Tests.Coverage.Scope
  alias Tuist.Tests.CoverageReport
  alias Tuist.Tests.RunSelections
  alias Tuist.Tests.Test
  alias Tuist.Tests.TestCaseRun

  @selected_reasons ~w(test_file_changed failed_last_run no_evidence impacted undecided)
  @skipped_reasons ~w(unaffected module_skipped)
  @zero_uuid "00000000-0000-0000-0000-000000000000"
  @fallback_reasons ~w(no_baseline baseline_too_old no_baseline_evidence history_unavailable tracked_file_changed dirty_checkout diff_too_large diff_unavailable commit_files_pending commit_files_unavailable history_unknown)

  @doc "Why an impact run selects a test (its decision's `reason`), in the rules' order."
  def selected_reasons, do: @selected_reasons

  @doc "Why an impact run skips a test."
  def skipped_reasons, do: @skipped_reasons

  @doc "Why coverage evidence wasn't applied to an impact run (`Run.reason`): on a fallback, or a selection of nothing without a baseline."
  def fallback_reasons, do: @fallback_reasons

  @doc "Whether the impact run fell back to default selective testing."
  def fallback?(%{outcome: outcome}), do: outcome == "fallback"

  @doc "Whether the server confirmed an impact run's baseline: only then does it store `baseline_sha`."
  def has_baseline?(%Run{baseline_sha: baseline}), do: baseline not in [nil, ""]

  @doc """
  Whether an impact run reads by module rather than by test: one without a
  baseline, which has no tests to count. One with a baseline counts the
  tests in the modules hashing skipped and reads like any selection.
  """
  def counted_by_module?(%Run{} = run), do: not has_baseline?(run) and module_counts(run).total > 0

  @doc """
  Whether an impact run fell back to default selective testing after finding
  its baseline: coverage decided no test, every test in the modules hashing
  left ran, and the run reads like a selection, its tests derived from the
  baseline.
  """
  def counted_fallback?(%Run{} = run), do: fallback?(run) and has_baseline?(run)

  @doc "Whether an impact run shows as a selection: one with a baseline, whatever its reason."
  def selection?(%Run{} = run), do: has_baseline?(run)

  @doc """
  The test modules an impact run ran out of those requested: the ones hashing
  left, out of those plus the ones it skipped. What a fallback to default
  selective testing is measured by, since it decides no test.
  """
  def module_counts(%Run{requested_modules: requested, skipped_modules: skipped}),
    do: %{ran: length(requested), total: length(requested) + map_size(skipped)}

  @doc "The share of an impact run's test modules hashing skipped."
  def module_skip_rate(%Run{} = run) do
    %{ran: ran, total: total} = module_counts(run)
    skip_rate(ran, total - ran)
  end

  @max_points 40
  @sum_keys ~w(runs fallbacks scope_tests avoided_tests module_hash_avoided coverage_avoided module_hash_duration coverage_duration)a

  # What a set of runs adds up to (`period_sums/5`'s rows, added together):
  # their skip rate and the estimated time their skipped tests saved, in
  # milliseconds, each split into what hashing and coverage skipped. The
  # skip rate is the runs' avoided tests over their tests in scope, pooled
  # (`Tuist.Tests.RunSelections`): the same measure as the dashboards'; a
  # run without its selection recorded yet adds nothing to it.
  defp selection_sums(rows) do
    sums = Map.new(@sum_keys, fn key -> {key, rows |> Enum.map(&Map.fetch!(&1, key)) |> Enum.sum()} end)

    rate = fn key ->
      if sums.scope_tests == 0, do: 0.0, else: Float.round(Map.fetch!(sums, key) / sums.scope_tests * 100, 1)
    end

    %{
      runs: sums.runs,
      fallbacks: sums.fallbacks,
      skip_rate: rate.(:avoided_tests),
      module_hash_skip_rate: rate.(:module_hash_avoided),
      coverage_skip_rate: rate.(:coverage_avoided),
      time_saved: sums.module_hash_duration + sums.coverage_duration,
      module_hash_time_saved: sums.module_hash_duration,
      coverage_time_saved: sums.coverage_duration
    }
  end

  @doc """
  The project's impact runs over a period, counting only those a test run
  reported: totals, their trend against the period before, and series of
  runs, skip rate and estimated time saved, oldest first and at most
  #{@max_points} points, one per hour, day, week or month (in UTC), the finest
  that fits the period (`grouping`); past #{@max_points} months only the most
  recent #{@max_points}. The skip rate is the dashboards' test selection
  effectiveness over the same runs: their avoided tests over their tests in
  scope, pooled, as the test runs' selections recorded them
  (`Tuist.Tests.RunSelections`), so a run without its selection recorded yet
  adds nothing to it. The time saved is the skipped tests' baseline
  durations, in milliseconds. Both are also split into what hashing
  (`module_hash_*`) and coverage (`coverage_*`) skipped, and `split?` tells
  whether hashing skipped anything in the period: an Xcode project's runs
  skip modules by hash before coverage decides, other build systems' don't.
  The end is carried to the close of its second, as the date picker's
  periods are in whole seconds. Options: `:is_ci` (`true` or `false`) counts
  only the runs that test runs on CI, or off it, reported.
  """
  def analytics(project_id, {start_datetime, end_datetime}, opts \\ []) do
    until = DateTime.add(end_datetime, 1, :second)
    grouping = grouping(start_datetime, end_datetime)
    span = DateTime.diff(end_datetime, start_datetime, :second)
    previous_start = DateTime.add(start_datetime, -span, :second)
    is_ci = Keyword.get(opts, :is_ci)

    rows = period_sums(project_id, start_datetime, until, is_ci, grouping)
    previous_rows = period_sums(project_id, previous_start, start_datetime, is_ci, grouping)

    by_bucket = Map.new(rows, &{&1.period, &1})

    points =
      start_datetime
      |> buckets(end_datetime, grouping)
      |> Enum.take(-@max_points)
      |> Enum.map(fn {date, key} ->
        by_bucket |> Map.get(key) |> List.wrap() |> selection_sums() |> Map.put(:date, date)
      end)

    current = selection_sums(rows)
    previous = selection_sums(previous_rows)

    series =
      ~w(runs skip_rate module_hash_skip_rate coverage_skip_rate time_saved module_hash_time_saved coverage_time_saved)a

    Map.merge(
      Map.new(series, fn key -> {key, Enum.map(points, &Map.fetch!(&1, key))} end),
      %{
        totals: current,
        split?: current.module_hash_skip_rate > 0 or current.module_hash_time_saved > 0,
        trends: Map.new(~w(runs skip_rate time_saved)a, &{&1, trend(Map.get(previous, &1), Map.get(current, &1))}),
        grouping: grouping,
        dates: Enum.map(points, & &1.date)
      }
    )
  end

  # The sums of the impact runs selected in [start, until) that a test run
  # reported, per `grouping` bucket of when they were selected: `period`
  # (the bucket's start), `runs`, `fallbacks` and what their test runs'
  # selections recorded (`RunSelections.by_impact_run/2`), zero until it's
  # recorded. The impact runs are in PostgreSQL and their test runs and
  # selections in ClickHouse: one ClickHouse read returns every reported
  # run's selection as columns, each a comma-separated string, which one
  # PostgreSQL read joins to the runs of the period and adds up per bucket.
  # No id list is sent to ClickHouse, the runs pass through as a few binaries
  # rather than terms, and only the buckets come back.
  defp period_sums(project_id, start_datetime, until, is_ci, grouping) do
    selections = RunSelections.by_impact_run(project_id, DateTime.add(start_datetime, -1, :day))

    columns =
      ClickHouseRepo.one(
        from(
          r in subquery(
            select(reported_query(project_id, start_datetime, until, is_ci), [t], %{
              id: fragment("assumeNotNull(?)", t.test_impact_run_id)
            })
          ),
          left_join: s in subquery(selections),
          on: s.test_impact_run_id == r.id,
          select: %{
            ids: fragment("arrayStringConcat(groupArray(toString(?)), ',')", r.id),
            scope_tests: fragment("arrayStringConcat(groupArray(toString(toInt64(?))), ',')", s.scope_tests),
            avoided_tests: fragment("arrayStringConcat(groupArray(toString(toInt64(?))), ',')", s.avoided_tests),
            module_hash_avoided:
              fragment("arrayStringConcat(groupArray(toString(toInt64(?))), ',')", s.module_hash_avoided),
            coverage_avoided: fragment("arrayStringConcat(groupArray(toString(toInt64(?))), ',')", s.coverage_avoided),
            module_hash_duration:
              fragment("arrayStringConcat(groupArray(toString(toInt64(?))), ',')", s.module_hash_duration),
            coverage_duration: fragment("arrayStringConcat(groupArray(toString(toInt64(?))), ',')", s.coverage_duration)
          }
        )
      )

    case columns do
      %{ids: ""} ->
        []

      columns ->
        project_id
        |> bucket_sums(start_datetime, until, grouping, columns)
        |> Repo.all()
        |> Enum.map(&%{&1 | period: DateTime.truncate(&1.period, :second)})
    end
  end

  defp bucket_sums(project_id, start_datetime, until, grouping, columns) do
    select_merge(
      from(r in RunRecord,
        join:
          s in fragment(
            """
            SELECT * FROM unnest(
              string_to_array(?, ',')::uuid[],
              string_to_array(?, ',')::bigint[],
              string_to_array(?, ',')::bigint[],
              string_to_array(?, ',')::bigint[],
              string_to_array(?, ',')::bigint[],
              string_to_array(?, ',')::bigint[],
              string_to_array(?, ',')::bigint[]
            ) AS s(id, scope_tests, avoided_tests, module_hash_avoided, coverage_avoided, module_hash_duration, coverage_duration)
            """,
            ^columns.ids,
            ^columns.scope_tests,
            ^columns.avoided_tests,
            ^columns.module_hash_avoided,
            ^columns.coverage_avoided,
            ^columns.module_hash_duration,
            ^columns.coverage_duration
          ),
        on: s.id == r.id,
        where: r.project_id == ^project_id,
        where: r.inserted_at >= ^start_datetime and r.inserted_at < ^until,
        group_by: ^bucket(grouping),
        select: %{
          runs: count(),
          fallbacks: filter(count(), r.outcome == "fallback"),
          scope_tests: type(sum(s.scope_tests), :integer),
          avoided_tests: type(sum(s.avoided_tests), :integer),
          module_hash_avoided: type(sum(s.module_hash_avoided), :integer),
          coverage_avoided: type(sum(s.coverage_avoided), :integer),
          module_hash_duration: type(sum(s.module_hash_duration), :integer),
          coverage_duration: type(sum(s.coverage_duration), :integer)
        }
      ),
      ^%{period: bucket(grouping)}
    )
  end

  defp bucket(:hour), do: dynamic([r], fragment("date_trunc('hour', ?, 'UTC')", r.inserted_at))
  defp bucket(:day), do: dynamic([r], fragment("date_trunc('day', ?, 'UTC')", r.inserted_at))
  defp bucket(:week), do: dynamic([r], fragment("date_trunc('week', ?, 'UTC')", r.inserted_at))
  defp bucket(:month), do: dynamic([r], fragment("date_trunc('month', ?, 'UTC')", r.inserted_at))

  @doc "The share of tests that were skipped, as a percentage with one decimal."
  def skip_rate(selected, skipped) do
    case selected + skipped do
      0 -> 0.0
      total -> Float.round(skipped / total * 100, 1)
    end
  end

  @doc """
  An impact run's skip rate: its skipped tests, those in the modules hashing
  skipped included, out of its requested ones, and the share of modules
  hashing skipped for a run without a baseline.
  """
  def skip_rate(%Run{} = run) do
    if counted_by_module?(run),
      do: module_skip_rate(run),
      else: skip_rate(run.selected_count, run.skipped_count)
  end

  @doc "The tests coverage skipped in the modules hashing left: the `unaffected` rule's skips."
  def unaffected_count(%Run{rule_trace: trace}) do
    Enum.find_value(trace, 0, fn entry -> if entry.rule == "unaffected", do: entry.skipped end)
  end

  @doc "The tests skipped because hashing found their module not changed."
  def module_skipped_count(%Run{skipped_modules: modules}), do: modules |> Map.values() |> Enum.sum()

  @doc """
  The modules hashing found not changed, each with its number of tests in the
  baseline, the largest first.
  """
  def skipped_modules(%Run{skipped_modules: modules}) do
    modules
    |> Enum.map(fn {module_name, tests} -> %{module_name: module_name, tests: tests} end)
    |> Enum.sort_by(&{-&1.tests, &1.module_name})
  end

  defp trend(previous, current) when previous in [0, +0.0] or current in [0, +0.0], do: 0.0
  defp trend(previous, current), do: Float.round((current - previous) / previous * 100, 1)

  # The finest of hours, days, weeks and months whose buckets over the
  # period number 40 (`@max_points`) or fewer; months otherwise.
  defp grouping(start_datetime, end_datetime) do
    Enum.find(~w(hour day week)a, :month, &(bucket_count(start_datetime, end_datetime, &1) <= @max_points))
  end

  defp bucket_count(start_datetime, end_datetime, :hour),
    do: div(DateTime.diff(end_datetime, hour_start(start_datetime), :second), 3600) + 1

  defp bucket_count(start_datetime, end_datetime, grouping),
    do: start_datetime |> buckets(end_datetime, grouping) |> length()

  # Every bucket of the period, oldest first, as `{date, key}`: the date the
  # chart shows (the hour, or the day the day, week or month starts on) and
  # the start of the bucket in UTC, as `period_sums/5` names it.
  defp buckets(start_datetime, end_datetime, :hour) do
    first = hour_start(start_datetime)

    for offset <- 0..(bucket_count(start_datetime, end_datetime, :hour) - 1)//1 do
      datetime = DateTime.add(first, offset, :hour)
      {datetime, datetime}
    end
  end

  defp buckets(start_datetime, end_datetime, grouping) do
    last = DateTime.to_date(end_datetime)

    start_datetime
    |> DateTime.to_date()
    |> bucket_start(grouping)
    |> Stream.iterate(&next_bucket(&1, grouping))
    |> Enum.take_while(&(Date.compare(&1, last) != :gt))
    |> Enum.map(&{&1, DateTime.new!(&1, ~T[00:00:00])})
  end

  defp hour_start(datetime), do: %{DateTime.truncate(datetime, :second) | minute: 0, second: 0}

  defp bucket_start(date, :day), do: date
  defp bucket_start(date, :week), do: Date.beginning_of_week(date)
  defp bucket_start(date, :month), do: Date.beginning_of_month(date)

  defp next_bucket(date, :day), do: Date.add(date, 1)
  defp next_bucket(date, :week), do: Date.add(date, 7)
  defp next_bucket(date, :month), do: Date.shift(date, month: 1)

  @doc """
  A page of the project's impact runs selected in `period` (`{start, end}`)
  that a test run reported, newest first, each with the id of the latest test
  run that reported it (`test_run_id`). Options: `:search` (a commit SHA
  prefix, or part of a branch, scheme or test plan name), `:is_ci` (`true`
  or `false`: only the runs test runs on CI, or off it, reported), `:page`
  and `:page_size`. Returns
  `{rows, %{current_page, total_pages, total_count}}`.
  """
  def list_runs(project_id, {start_datetime, end_datetime}, opts \\ []) do
    until = DateTime.add(end_datetime, 1, :second)
    reported = reported_test_runs(project_id, start_datetime, until, Keyword.get(opts, :is_ci))
    page = max(Keyword.get(opts, :page, 1), 1)
    page_size = Keyword.get(opts, :page_size, 20)

    query =
      filter_run_search(
        from(r in RunRecord,
          where: r.project_id == ^project_id and r.id in ^Map.keys(reported),
          where: r.inserted_at >= ^start_datetime and r.inserted_at < ^until
        ),
        Keyword.get(opts, :search)
      )

    total_count = Repo.aggregate(query, :count)

    rows =
      query
      |> order_by([r], desc: r.inserted_at, desc: r.id)
      |> limit(^page_size)
      |> offset(^((page - 1) * page_size))
      |> Repo.all()
      |> Enum.map(&(&1 |> Storage.to_run() |> Map.put(:test_run_id, Map.fetch!(reported, &1.id))))

    {rows, %{current_page: page, total_pages: max(ceil_div(total_count, page_size), 1), total_count: total_count}}
  end

  # The latest test run pointing to each impact run, by impact run id, among
  # test runs written from `start` on, as one is written after its impact
  # run, with a day's margin past `until` for runs that finished after the
  # period ended: an impact run whose client gave up waiting is still
  # written, but no test run points to it. With `is_ci` true or false, only
  # the test runs on CI, or off it.
  defp reported_test_runs(project_id, start_datetime, until, is_ci) do
    project_id
    |> reported_query(start_datetime, until, is_ci)
    |> select([t], {
      fragment("toString(assumeNotNull(?))", t.test_impact_run_id),
      fragment("toString(argMax(?, ?))", t.id, t.ran_at)
    })
    |> ClickHouseRepo.all()
    |> Map.new()
  end

  # Those test runs grouped by impact run.
  defp reported_query(project_id, start_datetime, until, is_ci) do
    filter_ci(
      from(t in Test,
        where: t.project_id == ^project_id and not is_nil(t.test_impact_run_id),
        where: t.inserted_at >= ^start_datetime and t.inserted_at < ^DateTime.add(until, 1, :day),
        group_by: t.test_impact_run_id
      ),
      is_ci
    )
  end

  defp filter_ci(query, is_ci) when is_boolean(is_ci), do: where(query, [t], t.is_ci == ^is_ci)
  defp filter_ci(query, nil), do: query

  defp filter_run_search(query, search) when search in [nil, ""], do: query

  defp filter_run_search(query, search) do
    term = String.trim(search)
    prefix = escape_like(String.downcase(term)) <> "%"
    contains = "%" <> escape_like(term) <> "%"

    where(
      query,
      [r],
      like(r.commit_sha, ^prefix) or like(r.head_sha, ^prefix) or ilike(r.git_branch, ^contains) or
        ilike(fragment("?->>'scheme'", r.build_context), ^contains) or
        ilike(fragment("?->>'test_plan'", r.build_context), ^contains)
    )
  end

  defp escape_like(term), do: String.replace(term, ["\\", "%", "_"], &("\\" <> &1))

  @doc "An impact run of the project, by its id."
  def get_run(project_id, id) do
    case Ecto.UUID.cast(id) do
      {:ok, id} -> Storage.get_run(project_id, id)
      _ -> {:error, :not_found}
    end
  end

  @doc """
  The impact run a test run points to: `{:ok, run}`, `{:error, :expired}`
  when it points to one past retention, or `{:error, :none}`.
  """
  def run_for_test_run(_project_id, %{test_impact_run_id: nil}), do: {:error, :none}

  def run_for_test_run(project_id, %{test_impact_run_id: id}) do
    case Storage.get_run(project_id, id) do
      {:ok, run} -> {:ok, run}
      {:error, :not_found} -> {:error, :expired}
    end
  end

  @doc """
  The diff an impact run used, or `nil` when it had no baseline or its diff
  expired. A dirty checkout's diff, or one from a dirty baseline, is its own
  (`Runs.diff_sha/1`), and the
  files it changed in the working tree, which the run keeps, are marked
  `dirty: true`; a dirty run that fell back before dirty checkouts selected
  stored no diff, so its uncommitted changes alone are returned.
  """
  def get_diff(%Run{baseline_sha: baseline}) when baseline in [nil, ""], do: nil

  def get_diff(%Run{dirty: true, project_id: project_id, id: id} = run) do
    uncommitted = Storage.dirty_files(project_id, id)
    paths = MapSet.new(uncommitted, & &1.path)

    case stored_or_server_diff(run) do
      {:ok, diff} ->
        %{diff | changed_files: Enum.map(diff.changed_files, &Map.put(&1, :dirty, MapSet.member?(paths, &1.path)))}

      {:error, :not_found} when uncommitted != [] ->
        %{
          changed_files: Enum.map(uncommitted, &Map.merge(&1, %{affected_modules: nil, dirty: true})),
          changed_files_count: length(uncommitted)
        }

      {:error, :not_found} ->
        nil
    end
  end

  def get_diff(%Run{} = run) do
    case stored_or_server_diff(run) do
      {:ok, diff} -> diff
      {:error, :not_found} -> nil
    end
  end

  # A diff the server took from Git file state is stored like a client's,
  # except by runs recorded while it wasn't; theirs is taken from there again.
  defp stored_or_server_diff(%Run{project_id: project_id, baseline_sha: baseline_sha} = run) do
    with {:error, :not_found} <- Storage.get_diff(project_id, Runs.diff_sha(run), baseline_sha) do
      case Runs.server_diff(run) do
        nil -> {:error, :not_found}
        diff -> {:ok, diff}
      end
    end
  end

  @doc """
  Whether a `tracked_file_changed` fallback's pattern is one of its build
  system's defaults rather than one its project configured. Nil when the
  run recorded no pattern.
  """
  def matched_pattern_default?(%Run{matched_pattern: ""}), do: nil

  def matched_pattern_default?(%Run{matched_pattern: pattern, tracked_files: tracked_files}),
    do: pattern not in tracked_files

  @doc """
  A page of the run's tracked-file patterns, a change to a file one matches
  making selection fall back: its build system's defaults and the patterns
  its project configured, as `%{pattern, default}`, excludes last with their
  `!`. The pattern a fallback matched comes first. Options: `:page` and
  `:page_size`.
  """
  def tracked_patterns(project, %Run{} = run, opts \\ []) do
    project
    |> tracked_matcher(run)
    |> TrackedFiles.patterns()
    |> Enum.sort_by(&(&1.pattern != run.matched_pattern))
    |> paginate_list(opts)
  end

  @doc """
  A page of a diff's changed files, each with whether it's a tracked file,
  the pattern that tracks it (`matched_pattern`, nil when it isn't), and how
  many of the run's selected tests it selected. Options: `:search` (part of
  the path), `:tracked` (`true` for tracked files only), `:in_paths`
  (`true` for the files inside the run's coverage paths only, the ones
  selection considered), `:page` and `:page_size`. The files that selected
  the most tests come first.
  """
  def changed_files(project, %Run{} = run, diff, opts \\ []) do
    tracked = tracked_matcher(project, run)
    counts = selected_counts_by_path(run)
    search = opts |> Keyword.get(:search, "") |> to_string() |> String.trim() |> String.downcase()

    diff.changed_files
    |> in_paths(run, Keyword.get(opts, :in_paths) == true)
    |> Enum.map(fn file ->
      match = TrackedFiles.match(tracked, file.path)

      Map.merge(file, %{
        tracked: not is_nil(match),
        matched_pattern: match && match.pattern,
        selected_tests_count: selected_tests_count(run, counts, file.path, match)
      })
    end)
    |> Enum.filter(
      &((search == "" or String.contains?(String.downcase(&1.path), search)) and
          (Keyword.get(opts, :tracked) != true or &1.tracked))
    )
    |> Enum.sort_by(&{-&1.selected_tests_count, &1.path})
    |> paginate_list(opts)
  end

  @doc """
  How many of the diff's changed files are inside the run's coverage paths:
  the diff's whole count when the run configured none. Only the files the
  diff stores are checked, so a diff capped by its client counts those.
  """
  def changed_files_count(%Run{paths: []}, diff), do: diff.changed_files_count
  def changed_files_count(%Run{} = run, diff), do: diff.changed_files |> in_paths(run, true) |> length()

  # A run without coverage paths covers the whole repository.
  defp in_paths(files, _run, false), do: files
  defp in_paths(files, %Run{paths: paths}, true), do: Scope.filter(Scope.new(paths), files)

  @doc "The diff's changed files among `paths`, keyed by path."
  def changed_files_by_path(nil, _paths), do: %{}

  def changed_files_by_path(diff, paths) do
    paths = MapSet.new(paths)
    for file <- diff.changed_files, MapSet.member?(paths, file.path), into: %{}, do: {file.path, file}
  end

  defp tracked_matcher(project, run), do: TrackedFiles.matcher(project, run.tracked_files, run.paths)

  # A tracked-file fallback decides no test, so it stores no decision rows to
  # count: every test it ran is down to its tracked files, any one of which
  # alone runs them all (the run records only the first, in path order).
  defp selected_tests_count(%Run{reason: "tracked_file_changed"} = run, _counts, path, match)
       when not is_nil(match) or path == run.matched_path, do: run.selected_count

  defp selected_tests_count(_run, counts, path, _match), do: Map.get(counts, path, 0)

  # Read off the decision's selected tests, keyed by the path that selected them.
  defp selected_counts_by_path(%Run{} = run) do
    case with_selected(run).selected_tests do
      :error ->
        %{}

      groups ->
        for {reason, path, positions} <- groups, path != "", reason != "unaffected", reduce: %{} do
          counts -> Map.update(counts, path, length(positions), &(&1 + length(positions)))
        end
    end
  end

  @doc """
  The run with the groups its decision stored, read once
  (`Tuist.TestImpactAnalysis.Decision.stored_groups/1`), for the functions
  here that read them.
  """
  def with_selected(%Run{selected_tests: nil} = run), do: %{run | selected_tests: Decision.stored_groups(run)}
  def with_selected(%Run{} = run), do: run

  @doc """
  What an impact run's tests add up to: requested, selected and skipped
  tests, the skipped tests' estimated duration from the baseline, and
  whether `test_run_id` is there to report the selected tests' results.
  """
  def run_summary(%Run{} = run, test_run_id) do
    skipped_duration = run |> skipped_durations() |> Map.values() |> Enum.sum()

    %{
      reported: not is_nil(test_run_id),
      requested: run.requested_count,
      selected: run.selected_count,
      skipped: run.skipped_count,
      unaffected: unaffected_count(run),
      module_skipped: module_skipped_count(run),
      skipped_modules: map_size(run.skipped_modules),
      modules: length(run.requested_modules) + map_size(run.skipped_modules),
      skip_rate: skip_rate(run),
      skipped_duration: skipped_duration
    }
  end

  @doc """
  A page of an impact run's tests, as its decision selected and skipped
  them (those of the modules hashing skipped, and those of a fallback that
  found its baseline, derived from the baseline), with their outcome in
  `test_run_id` (`nil` when it reported none for the test) and the shard
  they were planned on. A run without a complete decision lists none that
  coverage decided.
  Options: `:search` (part of the module, suite or test name), `:decision`
  (`selected` or `skipped`), `:reason`, `:shard`,
  `:sort_by` (`decision`, `name`, `shard` or `duration`), `:sort_order`,
  `:page` and `:page_size`.
  """
  def run_tests(%Run{} = run, test_run_id, opts \\ []) do
    plan = shard_plan(run)

    query =
      run
      |> tests_query(plan, test_run_id, opts)
      |> filter_shard(Keyword.get(opts, :shard), plan)
      |> sort_tests(Keyword.get(opts, :sort_by, "decision"), Keyword.get(opts, :sort_order, "asc"), plan)

    {rows, meta} = paginate(query, opts)
    {Enum.map(rows, &normalize_test/1), meta}
  end

  @doc "One of an impact run's tests, by its test case id, with its outcome in `test_run_id`."
  def get_run_test(%Run{} = run, test_run_id, test_case_id) do
    with {:ok, test_case_id} <- Ecto.UUID.cast(test_case_id),
         row when not is_nil(row) <-
           run
           |> tests_query(shard_plan(run), test_run_id, test_case_id: test_case_id)
           |> limit(1)
           |> ClickHouseRepo.one() do
      {:ok, normalize_test(row)}
    else
      _ -> {:error, :not_found}
    end
  end

  # The tests the run's stored decision kept (`Tuist.TestImpactAnalysis.Decision.groups/1`),
  # as rows ClickHouse reads from parameters: each group's reason and path
  # once, its positions in the universe as the gaps between them (the
  # decision's own encoding), comma-separated, which ClickHouse adds back up.
  # Groups too long for one parameter are split, each part starting from
  # position -1, and the parts packed into parameters under the field size
  # limit.
  defp selected_rows(groups) do
    groups
    |> Enum.flat_map(fn {reason, path, positions} -> Enum.map(slices(positions), &{reason, path, &1}) end)
    |> chunk_rows()
    |> Enum.map(fn rows ->
      from(
        s in fragment(
          """
          SELECT g.1 AS reason, g.2 AS matched_path,
            arrayJoin(arrayMap(x -> toUInt32(x - 1), arrayCumSum(arrayMap(v -> toUInt64(v) + 1, splitByChar(',', g.3))))) AS position
          FROM (SELECT arrayJoin(arrayZip(splitByChar(char(0), ?), splitByChar(char(0), ?), splitByChar(char(1), ?))) AS g)
          """,
          ^Enum.map_join(rows, <<0>>, &elem(&1, 0)),
          ^Enum.map_join(rows, <<0>>, &elem(&1, 1)),
          ^Enum.map_join(rows, <<1>>, &elem(&1, 2))
        ),
        select: %{position: s.position, reason: s.reason, matched_path: s.matched_path}
      )
    end)
    |> case do
      [] -> no_selected_rows()
      [first | rest] -> Enum.reduce(rest, first, &union_all(&2, ^&1))
    end
  end

  defp no_selected_rows do
    from(s in fragment("SELECT toUInt32(0) AS position, '' AS reason, '' AS matched_path WHERE 0"),
      select: %{position: s.position, reason: s.reason, matched_path: s.matched_path}
    )
  end

  @param_bytes 60_000

  # A group's positions as gap strings of at most `@param_bytes` each.
  defp slices(positions) do
    Enum.chunk_while(
      positions,
      {[], -1, 0},
      fn position, {gaps, previous, bytes} ->
        gap = Integer.to_string(position - previous - 1)

        if gaps != [] and bytes + byte_size(gap) + 1 > @param_bytes,
          do:
            {:cont, gaps |> Enum.reverse() |> Enum.join(","), {[Integer.to_string(position)], position, byte_size(gap)}},
          else: {:cont, {[gap | gaps], position, bytes + byte_size(gap) + 1}}
      end,
      fn
        {[], _, _} -> {:cont, {[], -1, 0}}
        {gaps, _, _} -> {:cont, gaps |> Enum.reverse() |> Enum.join(","), {[], -1, 0}}
      end
    )
  end

  defp chunk_rows(rows) do
    Enum.chunk_while(
      rows,
      {[], 0},
      fn {reason, path, gaps} = row, {chunk, bytes} ->
        size = byte_size(reason) + byte_size(path) + byte_size(gaps) + 3

        if chunk != [] and bytes + size > @param_bytes,
          do: {:cont, Enum.reverse(chunk), {[row], size}},
          else: {:cont, {[row | chunk], bytes + size}}
      end,
      fn
        {[], _} -> {:cont, {[], 0}}
        {chunk, _} -> {:cont, Enum.reverse(chunk), {[], 0}}
      end
    )
  end

  # Whether the run's stored decision can be read: its universe is still the
  # one it decided.
  defp complete_decision?(%Run{} = run), do: is_list(with_selected(run).selected_tests)

  # The tests of the run's decision, one row each: the baseline runs' tests
  # in the requested modules, selected when the decision stored them and
  # skipped as `unaffected` otherwise, timed by the baseline. Only a run
  # with a baseline and a readable decision has them.
  defp decided_tests_query(%Run{} = run) do
    run = with_selected(run)
    complete = is_list(run.selected_tests)
    selected = selected_rows(if(complete, do: run.selected_tests, else: []))

    from(b in decided_baseline_query(run),
      left_join: s in subquery(selected),
      on: s.position == b.position,
      where: fragment("?", ^complete),
      select: %{
        test_case_id: b.test_case_id,
        module_name: b.module_name,
        suite_name: b.suite_name,
        name: b.name,
        decision: fragment("if(? IN ('', 'unaffected'), 'skipped', 'selected')", s.reason),
        reason: fragment("if(? = '', 'unaffected', ?)", s.reason, s.reason),
        # A skipped test's path only marks a module that gained a file
        # (`Tuist.TestImpactAnalysis.Decision.decide/4`); nothing matched it.
        matched_path: fragment("if(? IN ('', 'unaffected'), '', ?)", s.reason, s.matched_path),
        duration: b.duration
      }
    )
  end

  # The baseline run's tests in `modules` (by default the requested ones),
  # with their average duration there.
  defp baseline_tests_query(%Run{project_id: project_id} = run, modules \\ nil, run_ids \\ nil) do
    query =
      from(c in TestCaseRun,
        where: c.project_id == ^project_id and not is_nil(c.test_case_id),
        group_by: fragment("assumeNotNull(?)", c.test_case_id),
        select: %{
          # Typed so derived rows carry the UUID string, whichever branch of a
          # union comes first.
          test_case_id: type(fragment("assumeNotNull(?)", c.test_case_id), Ecto.UUID),
          module_name: fragment("any(?)", c.module_name),
          suite_name: fragment("any(?)", c.suite_name),
          name: fragment("any(?)", c.name),
          duration: fragment("toInt64(avg(?))", c.duration)
        }
      )

    query = where(query, [c], c.module_name in ^(modules || run.requested_modules))

    if run_ids,
      do: where(query, [c], c.test_run_id in ^run_ids),
      else: where(query, [c], c.test_run_id in ^baseline_test_runs(run))
  end

  # The tests the decision read: those of its baseline runs
  # (`baseline_run_ids`), or, for a run that recorded none, the baseline's.
  # Each test is numbered by its place among them sorted by id, as the
  # decision numbers its universe (`Decision.groups/1`).
  defp decided_baseline_query(%Run{baseline_run_ids: [_ | _] = run_ids} = run),
    do: numbered(baseline_tests_query(run, nil, run_ids))

  defp decided_baseline_query(run), do: numbered(baseline_tests_query(run))

  defp numbered(query) do
    numbered =
      from(c in subquery(query),
        select_merge: %{position: fragment("toUInt32(row_number() OVER (ORDER BY toString(?)) - 1)", c.test_case_id)}
      )

    from(c in subquery(numbered))
  end

  # The baseline commit's runs with coverage, from the ledger.
  defp baseline_test_runs(%Run{project_id: project_id, baseline_sha: baseline_sha, build_context: context}) do
    query =
      from(r in CoverageReport,
        where: r.project_id == ^project_id and r.git_commit_sha == ^baseline_sha,
        select: r.test_run_id
      )

    case_result =
      case Map.get(context || %{}, "scheme", "") do
        "" -> query
        scheme -> where(query, [r], r.scheme == ^scheme)
      end

    Repo.all(case_result)
  end

  @doc """
  The estimated duration, in milliseconds, of the tests an impact run
  skipped, by why: `module_hash` for those in the modules hashing skipped,
  `coverage` for those its decision skipped, each timed by its average
  duration in the baseline. A fallback skips none by coverage, and a run
  without a baseline has no tests to time. The decision is kept for a month
  (and wasn't stored before 17 November 2026), so without it coverage's
  skipped tests are derived: the baseline's tests in the requested modules
  that none of the impact run's test runs executed.
  """
  def skipped_durations(%Run{} = run) do
    if has_baseline?(run) do
      %{"module_hash" => module_skipped_duration(run), "coverage" => coverage_skipped_duration(run)}
    else
      %{}
    end
  end

  defp module_skipped_duration(%Run{skipped_modules: modules}) when modules == %{}, do: 0
  defp module_skipped_duration(run), do: sum_duration(module_skipped_query(run, []))

  defp coverage_skipped_duration(run) do
    cond do
      fallback?(run) -> 0
      complete_decision?(run) -> sum_duration(decided_query(run, ["skipped"], []))
      true -> sum_duration(unexecuted_baseline_tests_query(run))
    end
  end

  defp sum_duration(query),
    do: from(t in subquery(query), select: sum(t.duration)) |> ClickHouseRepo.one() |> to_integer()

  defp unexecuted_baseline_tests_query(%Run{project_id: project_id} = run) do
    test_runs =
      from(t in Test,
        where: t.project_id == ^project_id and t.test_impact_run_id == ^run.id,
        where: t.inserted_at >= ^run.inserted_at and t.inserted_at < ^NaiveDateTime.add(run.inserted_at, 1, :day),
        select: t.id
      )

    executed =
      from(c in TestCaseRun,
        where: c.project_id == ^project_id and c.test_run_id in subquery(test_runs) and not is_nil(c.test_case_id),
        select: fragment("assumeNotNull(?)", c.test_case_id)
      )

    from(b in subquery(baseline_tests_query(run)), where: b.test_case_id not in subquery(executed))
  end

  # The requested modules' baseline tests a fallback that found its baseline
  # ran, under its reason.
  defp fallback_selected_query(run, filters) do
    from(b in subquery(baseline_tests_query(run)))
    |> filter_branch(filters)
    |> select([b], %{
      test_case_id: b.test_case_id,
      module_name: b.module_name,
      suite_name: b.suite_name,
      name: b.name,
      decision: fragment("'selected'"),
      reason: fragment("?", ^run.reason),
      matched_path: fragment("?", ^run.matched_path),
      duration: b.duration
    })
  end

  # The tests the run's decision selected or skipped (`decisions`): the
  # selected ones under the rule that selected them, the skipped ones as
  # `unaffected`.
  defp decided_query(run, decisions, filters) do
    from(t in subquery(decided_tests_query(run)), where: t.decision in ^decisions)
    |> filter_branch(filters)
    |> select([t], %{
      test_case_id: t.test_case_id,
      module_name: t.module_name,
      suite_name: t.suite_name,
      name: t.name,
      decision: t.decision,
      reason: t.reason,
      matched_path: t.matched_path,
      duration: t.duration
    })
  end

  # The baseline tests of the modules selective testing skipped by hash.
  defp module_skipped_query(run, filters) do
    from(b in subquery(baseline_tests_query(run, Map.keys(run.skipped_modules))))
    |> filter_branch(filters)
    |> select([b], %{
      test_case_id: b.test_case_id,
      module_name: b.module_name,
      suite_name: b.suite_name,
      name: b.name,
      decision: fragment("'skipped'"),
      reason: fragment("'module_skipped'"),
      matched_path: fragment("''"),
      duration: b.duration
    })
  end

  # No rows, in the branches' shape, read from nothing, so a run without a
  # baseline needs none.
  defp empty_query do
    from(s in exclude(no_selected_rows(), :select),
      select: %{
        test_case_id: type(fragment("toUUID(?)", ^@zero_uuid), Ecto.UUID),
        module_name: s.matched_path,
        suite_name: s.matched_path,
        name: s.matched_path,
        decision: s.reason,
        reason: s.reason,
        matched_path: s.matched_path,
        duration: fragment("toInt64(0)")
      }
    )
  end

  # Filters apply inside each branch of the union: ClickHouse fails to push
  # an outer filter into the skipped branch's subqueries.
  defp requested_query(run, opts) do
    reason = Keyword.get(opts, :reason)
    filters = Keyword.take(opts, [:search, :test_case_id])
    filters = if reason in [nil, "", "any"], do: filters, else: [{:reason, reason} | filters]

    branches = for {included?, branch} <- branches(run, opts, filters), included?, do: branch.()

    case branches do
      [] -> empty_query()
      [first | rest] -> Enum.reduce(rest, first, &union_all(&2, ^&1))
    end
  end

  # Each branch of the union, whether the options include it, and how to
  # build it. `filters` holds the reason asked for, which only the decision's
  # branch has several of.
  defp branches(run, opts, filters) do
    decisions =
      Enum.concat(
        if(selected_branch?(opts) and not counted_fallback?(run), do: ["selected"], else: []),
        if(skipped_branch?(run, opts, "unaffected") and not fallback?(run), do: ["skipped"], else: [])
      )

    others = Keyword.delete(filters, :reason)

    [
      {has_baseline?(run) and decisions != [], fn -> decided_query(run, decisions, filters) end},
      {counted_fallback?(run) and fallback_selected_branch?(run, opts), fn -> fallback_selected_query(run, others) end},
      {skipped_branch?(run, opts, "module_skipped") and run.skipped_modules != %{} and
         Keyword.get(opts, :module_skipped, true), fn -> module_skipped_query(run, others) end}
    ]
  end

  defp selected_branch?(opts),
    do:
      Keyword.get(opts, :decision) in [nil, "", "any", "selected"] and Keyword.get(opts, :reason) not in @skipped_reasons

  # Skipped tests never ran, so they sit on no shard.
  defp fallback_selected_branch?(run, opts) do
    Keyword.get(opts, :decision) in [nil, "", "any", "selected"] and
      Keyword.get(opts, :reason) in [nil, "", "any", run.reason] and not is_integer(Keyword.get(opts, :shard))
  end

  defp skipped_branch?(run, opts, reason) do
    has_baseline?(run) and Keyword.get(opts, :decision) in [nil, "", "any", "skipped"] and
      Keyword.get(opts, :reason) in [nil, "", "any", reason] and
      not is_integer(Keyword.get(opts, :shard))
  end

  defp filter_branch(query, filters) do
    Enum.reduce(filters, query, fn
      {:search, search}, query -> filter_test_search(query, search)
      {:test_case_id, id}, query -> where(query, [x], x.test_case_id == ^id)
      {:reason, reason}, query -> where(query, [x], x.reason == ^reason)
    end)
  end

  defp tests_query(run, plan, test_run_id, opts) do
    from(t in subquery(requested_query(run, opts)))
    |> join_outcomes(run, test_run_id)
    |> join_shards(plan)
  end

  defp join_outcomes(query, run, test_run_id) do
    from(t in query,
      left_join: o in subquery(outcomes_query(run.project_id, test_run_id)),
      on: o.test_case_id == t.test_case_id
    )
  end

  defp join_shards(query, nil),
    do: select(query, [t, o], %{test: t, status: o.status, test_case_run_id: o.test_case_run_id, shard_index: nil})

  # A plan that distributes modules (Mix's) puts a test on its module's shard.
  defp join_shards(query, %ShardPlan{granularity: "module"} = plan) do
    from([t, o] in query,
      left_join: s in subquery(shard_modules_query(plan)),
      on: s.module_name == t.module_name,
      select: %{test: t, status: o.status, test_case_run_id: o.test_case_run_id, shard_index: s.shard_index}
    )
  end

  defp join_shards(query, plan) do
    from([t, o] in query,
      left_join: s in subquery(shard_suites_query(plan)),
      on: s.module_name == t.module_name and s.test_suite_name == t.suite_name,
      select: %{test: t, status: o.status, test_case_run_id: o.test_case_run_id, shard_index: s.shard_index}
    )
  end

  # A test's outcome in the run: failed if any of its attempts failed,
  # passed if one passed, skipped otherwise.
  defp outcomes_query(project_id, test_run_id) do
    from(c in TestCaseRun,
      where: c.project_id == ^project_id and c.test_run_id == ^test_run_id and not is_nil(c.test_case_id),
      group_by: fragment("assumeNotNull(?)", c.test_case_id),
      select: %{
        test_case_id: fragment("assumeNotNull(?)", c.test_case_id),
        status:
          fragment(
            "multiIf(countIf(? = 'failure') > 0, 'failure', countIf(? = 'success') > 0, 'success', 'skipped')",
            c.status,
            c.status
          ),
        test_case_run_id: fragment("toString(argMax(?, ?))", c.id, c.ran_at)
      }
    )
  end

  defp normalize_test(%{test: test, status: status, test_case_run_id: test_case_run_id, shard_index: shard_index}) do
    status = if status in [nil, ""], do: nil, else: status

    Map.merge(test, %{
      outcome: status,
      test_case_run_id: if(status, do: test_case_run_id),
      shard_index: if(test.decision == "selected", do: shard_index)
    })
  end

  defp filter_shard(query, shard, %ShardPlan{}) when is_integer(shard),
    do: where(query, [t, o, s], s.shard_index == ^shard)

  defp filter_shard(query, _shard, _plan), do: query

  defp sort_tests(query, "name", "desc", _plan),
    do: order_by(query, [t], desc: t.module_name, desc: t.suite_name, desc: t.name)

  defp sort_tests(query, "name", _order, _plan),
    do: order_by(query, [t], asc: t.module_name, asc: t.suite_name, asc: t.name)

  defp sort_tests(query, "duration", "asc", _plan),
    do: order_by(query, [t], asc: t.duration, asc: t.module_name, asc: t.name)

  defp sort_tests(query, "duration", _order, _plan),
    do: order_by(query, [t], desc: t.duration, asc: t.module_name, asc: t.name)

  defp sort_tests(query, "shard", order, %ShardPlan{}) do
    direction = if order == "desc", do: :desc, else: :asc
    order_by(query, [t, o, s], [{:asc, t.decision}, {^direction, s.shard_index}, {:asc, t.module_name}, {:asc, t.name}])
  end

  # Selected first: what the invocation executes is what a reader checks
  # first.
  defp sort_tests(query, _decision, "desc", _plan),
    do: order_by(query, [t], desc: t.decision, asc: t.module_name, asc: t.suite_name, asc: t.name)

  defp sort_tests(query, _decision, _order, _plan),
    do: order_by(query, [t], asc: t.decision, asc: t.module_name, asc: t.suite_name, asc: t.name)

  @doc "The latest shard plan that distributes the impact run's selected tests, or `nil`."
  def shard_plan(%Run{id: id, project_id: project_id}) do
    ClickHouseRepo.one(
      from(p in ShardPlan,
        where: p.project_id == ^project_id and p.test_impact_run_id == ^id,
        order_by: [desc: p.inserted_at],
        limit: 1
      )
    )
  end

  defp shard_modules_query(%ShardPlan{id: id, project_id: project_id}) do
    from(s in ShardPlanModule,
      where: s.project_id == ^project_id and s.shard_plan_id == ^id,
      select: %{module_name: s.module_name, shard_index: s.shard_index}
    )
  end

  defp shard_suites_query(%ShardPlan{id: id, project_id: project_id}) do
    from(s in ShardPlanTestSuite,
      where: s.project_id == ^project_id and s.shard_plan_id == ^id,
      select: %{module_name: s.module_name, test_suite_name: s.test_suite_name, shard_index: s.shard_index}
    )
  end

  @doc """
  An impact run's tests per module: requested, selected and skipped, the
  skipped tests' estimated duration and why the selected ones run, most
  selected first.
  """
  def run_targets(%Run{} = run) do
    from(t in subquery(requested_query(run, module_skipped: false)),
      group_by: t.module_name,
      select: %{
        module_name: t.module_name,
        requested: count(),
        selected: fragment("countIf(? = 'selected')", t.decision),
        skipped: fragment("countIf(? = 'skipped')", t.decision),
        estimated_skipped_duration: fragment("sumIf(?, ? = 'skipped')", t.duration, t.decision),
        reasons: fragment("groupUniqArrayIf(?, ? = 'selected')", t.reason, t.decision)
      }
    )
    |> ClickHouseRepo.all()
    |> Enum.map(fn row ->
      %{
        row
        | requested: to_integer(row.requested),
          selected: to_integer(row.selected),
          skipped: to_integer(row.skipped),
          estimated_skipped_duration: to_integer(row.estimated_skipped_duration)
      }
    end)
    |> Enum.sort_by(&{-&1.selected, &1.module_name})
  end

  @doc """
  The repository files a test depends on at its impact run's baseline, in
  path order: what it, its suite's setup and its suite's test files
  executed, as the file set of the version its baseline runs confirmed
  (`Tuist.TestImpactAnalysis.TestEvidence`), or of its newest version when
  they confirmed none.
  """
  def baseline_covered_paths(%Run{baseline_sha: baseline_sha} = run, %{test_case_id: test_case_id})
      when baseline_sha not in [nil, ""] do
    """
    SELECT paths FROM test_evidence_filesets FINAL
    WHERE project_id = {project_id:Int64} AND fileset_id = (
      SELECT fileset_id FROM (
        SELECT fileset_id, 1 AS rank, recorded_at AS at FROM test_evidence_confirmations FINAL
        WHERE project_id = {project_id:Int64} AND test_case_id = {test_case_id:UUID}
          AND test_run_id IN {run_ids:Array(UUID)}
        UNION ALL
        SELECT fileset_id, 2 AS rank, created_at AS at FROM test_evidence_versions FINAL
        WHERE project_id = {project_id:Int64} AND test_case_id = {test_case_id:UUID}
      )
      ORDER BY rank, at DESC
      LIMIT 1
    )
    LIMIT 1
    """
    |> ClickHouseRepo.query!(%{project_id: run.project_id, test_case_id: test_case_id, run_ids: run.baseline_run_ids})
    |> Map.fetch!(:rows)
    |> case do
      [[paths]] -> Enum.sort(paths)
      _ -> []
    end
  end

  def baseline_covered_paths(_run, _test), do: []

  @doc "Whether any test run of the commit reported coverage."
  def coverage?(_project_id, sha) when sha in [nil, ""], do: false

  def coverage?(project_id, sha) do
    Repo.exists?(from(r in CoverageReport, where: r.project_id == ^project_id and r.git_commit_sha == ^sha))
  end

  defp filter_test_search(query, search) when search in [nil, ""], do: query

  defp filter_test_search(query, search) do
    term = String.trim(search)

    where(
      query,
      [t],
      fragment("positionCaseInsensitive(?, ?) > 0", t.module_name, ^term) or
        fragment("positionCaseInsensitive(?, ?) > 0", t.suite_name, ^term) or
        fragment("positionCaseInsensitive(?, ?) > 0", t.name, ^term)
    )
  end

  defp paginate(query, opts) do
    page = max(Keyword.get(opts, :page, 1), 1)
    page_size = Keyword.get(opts, :page_size, 20)

    total_count =
      query
      |> exclude(:order_by)
      |> exclude(:select)
      |> select([x], count())
      |> ClickHouseRepo.one()
      |> to_integer()

    rows =
      query
      |> limit(^page_size)
      |> offset(^((page - 1) * page_size))
      |> ClickHouseRepo.all()

    {rows, %{current_page: page, total_pages: max(ceil_div(total_count, page_size), 1), total_count: total_count}}
  end

  defp paginate_list(rows, opts) do
    page = max(Keyword.get(opts, :page, 1), 1)
    page_size = Keyword.get(opts, :page_size, 20)
    total_count = length(rows)

    {Enum.slice(rows, (page - 1) * page_size, page_size),
     %{current_page: page, total_pages: max(ceil_div(total_count, page_size), 1), total_count: total_count}}
  end

  defp ceil_div(count, size), do: div(count + size - 1, size)

  defp to_integer(nil), do: 0
  defp to_integer(%Decimal{} = value), do: Decimal.to_integer(value)
  defp to_integer(value) when is_integer(value), do: value
  defp to_integer(value) when is_float(value), do: round(value)
  defp to_integer(value) when is_binary(value), do: String.to_integer(value)
end
