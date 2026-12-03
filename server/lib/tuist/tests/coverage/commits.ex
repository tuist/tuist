defmodule Tuist.Tests.Coverage.Commits do
  @moduledoc """
  A commit's coverage within a project: the union of every run that measured
  the commit (`Tuist.Tests.CoverageCommit`).

  A run is one measurement of a commit and a scheme is which slice of the
  code it measured, so the commit's figure merges them the way a run merges
  its shards: per path, a line is covered when any run covered it, and a file
  counts once however many schemes compiled it. Runs from a dirty checkout
  measured code that is not the commit's and never contribute; a scheme only
  they measured leaves the figure a lower bound. Partial runs do contribute:
  what they observed is real; they only keep the scheme from counting as
  fully measured.

  Whether the commit's coverage pipeline has finished cannot be read off the
  data (it depends on the pipeline and on what the changed files trigger), so
  the client says so with `signal_complete/2`, which pull request gates wait
  for. Totals are republished (`recompute/2`) a few seconds after each run
  reports and on the signal, rewriting the commit's row one version up. A
  complete commit's per-file figures are then stored as deltas
  (`Tuist.Tests.Coverage.Deltas`).

  The row lives in PostgreSQL beside the commit graph. Folding a commit also
  advances the refs its runs reported (`Tuist.GitHistory.advance_ref/5`):
  the branch a push ran on, or the pull request, so the commit takes its
  place on the first-parent tree and the row a copy of it.
  """

  import Ecto.Query

  alias Tuist.ClickHouseRepo
  alias Tuist.GitHistory
  alias Tuist.Projects.Project
  alias Tuist.Repo
  alias Tuist.TestImpactAnalysis.Fold
  alias Tuist.Tests.Coverage
  alias Tuist.Tests.Coverage.Deltas
  alias Tuist.Tests.Coverage.ExcludedPaths
  alias Tuist.Tests.Coverage.GapReasons
  alias Tuist.Tests.Coverage.Instrumentation
  alias Tuist.Tests.Coverage.Reported
  alias Tuist.Tests.Coverage.RunInputs
  alias Tuist.Tests.Coverage.Workers.CommitWorker
  alias Tuist.Tests.CoverageCommit
  alias Tuist.Tests.Test
  alias Tuist.VCS

  @doc """
  Schedules the commit's totals to be republished after a run reported
  coverage for it. Nothing is scheduled for a run without a commit. A run
  from a dirty checkout schedules a fold too: it never counts, but a commit
  only dirty runs measured is published as a lower bound, and a scheme only
  dirty CI runs measured leaves the commit's figure one, whichever of the
  commit's runs lands last.
  """
  def enqueue_recompute(%Test{git_commit_sha: sha} = test) do
    if is_binary(sha) and sha != "",
      do: enqueue_recompute(test.project_id, sha),
      else: :skipped
  end

  @doc """
  Whether the commit measured nothing itself and its coverage is entirely
  carried forward: every scheme was skipped whole and every skipped test's
  coverage still applied. Its figure is the ancestor's, so it compares with
  whatever that ancestor measured rather than with an empty measured set.
  """
  def fully_carried?(%{reported_kind: "reported", schemes: []}), do: true
  def fully_carried?(_row), do: false

  @doc """
  Whether the commit's figure is incomplete, a lower bound (`reported_kind`
  `partial`, `gap_reasons` saying why): the coverage of some skipped tests
  could not be determined, a scheme's runs executed only the tests their
  caller selected, or a scheme's coverage only came from CI runs on a dirty
  checkout (every scheme's, for a commit only dirty runs, local or CI, measured, whose
  figure has no measured line). The fold decides it, so the actual coverage
  may be higher. A figure whose
  skipped tests were all carried forward is complete, as is one nothing
  skipped in.
  """
  def incomplete?(%{reported_kind: kind}), do: kind == "partial"
  def incomplete?(_row), do: false

  @doc "Why the commit's figure is a lower bound (`Tuist.Tests.Coverage.GapReasons`), none when it is whole."
  def gap_reasons(row), do: GapReasons.decode(Map.get(row, :gap_reasons) || 0)

  @doc "Narrows a query over `CoverageCommit` to the commits whose figure is complete (`incomplete?/1`)."
  def complete_figures(query), do: where(query, [c], c.reported_kind != "partial")

  @doc """
  A commit's status on a branch: `:not_measured` when no run gave it a figure
  (`measured: false` in a branch's commit list), `:in_progress` until its
  pipeline signals completion, then `:incomplete` when its figure is a lower
  bound (`incomplete?/1`) and `:complete` otherwise. Only complete commits join
  the trend and have a change.
  """
  def status(%{measured: false}), do: :not_measured
  def status(%{complete: true} = row), do: if(incomplete?(row), do: :incomplete, else: :complete)
  def status(_row), do: :in_progress

  @doc "Whether the commit already has a published coverage row."
  def measured?(_project_id, sha) when sha in [nil, ""], do: false

  def measured?(project_id, sha), do: not is_nil(summary(project_id, sha))

  def enqueue_recompute(_project_id, sha) when sha in [nil, ""], do: :skipped
  def enqueue_recompute(project_id, sha), do: CommitWorker.enqueue(project_id, sha)

  @publish_attempts 3
  @pending_completions "coverage_commit_completions"
  @signal_wait_ms 15_000

  @doc """
  Republishes the commit's totals from its runs' retained reports and
  returns the row published, or nil when no run measured the commit.
  `complete:` and `completeness:` set the completion state; without them the
  state already published is kept. `incomplete: true` is for a fold that
  went ahead without some of its runs' data (`Tuist.Tests.Coverage.RunInputs`):
  its figure is published as a lower bound (`run_data_unavailable`), and
  nothing is derived from the runs' tests: no test maps, which a later fold
  over all of it writes and no fold rewrites.

  `gated_at:` is when the caller's gate saw every input of the commit's runs
  on every replica (`Tuist.Tests.Coverage.RunInputs.status/2`). A run whose
  report was declared after it may be among the runs the fold read without
  its other rows having replicated, so the fold then publishes nothing and
  returns `:wait`, for the caller to gate again.
  """
  def recompute(%Project{} = project, sha, opts \\ []) do
    case fold_and_publish(project, sha, opts, @publish_attempts) do
      :wait -> :wait
      {row, runs} -> derive(project, sha, row, runs, opts)
    end
  end

  defp derive(project, sha, row, runs, opts) do
    # Outside the commit's lock: advancing a ref takes the repository's.
    if row do
      advance_refs(project, sha, runs)

      # The place was read before the row existed, so an advance that moved
      # the commit in between (its child's fold advancing the branch through
      # it) synced no row, and this commit's own advance, observed earlier
      # than that one or finding the branch already holds it, moves nothing.
      if row.git_repository_id > 0, do: GitHistory.sync_coverage_places(row.git_repository_id, [sha])

      # The evidence coverage-based test selection and coverage carry read
      # is recorded, for every project with coverage, but not from a fold
      # that read part of a run, nor from the completion signal's
      # (`record_evidence: false`).
      if not Keyword.get(opts, :incomplete, false) and Keyword.get(opts, :record_evidence, true),
        do: Fold.record(project, runs)

      summary = summary(project.id, sha)
      if Deltas.complete?(summary), do: Deltas.enqueue(project.id, sha)

      # The pull request comment reports a commit's coverage once complete.
      VCS.enqueue_coverage_pull_request_comment(project, summary)

      summary
    end
  end

  # A fold reads the published row, spends seconds computing reported
  # coverage on a large suite, and writes it back. Two folds of the same
  # commit at once (the completion signal and a run's scheduled fold, on any
  # node) would each write what they read, and the later one wins: the
  # signal's `complete` was lost exactly that way. The fold runs outside any
  # transaction, and its write, under the commit's lock, goes through only
  # when the row is still the version it read; otherwise it folds again over
  # what the other one wrote. Past the last attempt it folds under the lock,
  # so it always ends up reading what the previous write left.
  defp fold_and_publish(project, sha, opts, attempts) when attempts > 1 do
    previous = summary(project.id, sha)

    with {row, runs} <- gated_fold(project, sha, previous, opts) do
      case publish_unless_changed(project, sha, previous && previous.version, row, opts) do
        :changed -> fold_and_publish(project, sha, opts, attempts - 1)
        published -> {published, runs}
      end
    end
  end

  defp fold_and_publish(project, sha, opts, _attempts) do
    with_commit_lock(
      project,
      sha,
      fn ->
        with {row, runs} <- gated_fold(project, sha, summary(project.id, sha), opts),
             do: {write(project, sha, row, opts), runs}
      end,
      timeout: to_timeout(minute: 5)
    )
  end

  defp publish_unless_changed(project, sha, version, row, opts) do
    if is_nil(row) and not Keyword.get(opts, :complete, false) do
      nil
    else
      with_commit_lock(project, sha, fn ->
        if published_version(project.id, sha) == version, do: write(project, sha, row, opts), else: :changed
      end)
    end
  end

  # The signal usually lands before any run of the commit folded (remote
  # processing and the runs' buffer both lag behind a final CI job), so with
  # nothing to publish it is kept for the commit's first fold (`publish/1`).
  defp write(project, sha, nil, opts) do
    if Keyword.get(opts, :complete, false) do
      Repo.insert_all(
        @pending_completions,
        [%{project_id: project.id, git_commit_sha: sha, inserted_at: DateTime.utc_now()}],
        on_conflict: :nothing
      )
    end

    nil
  end

  defp write(_project, _sha, row, _opts), do: publish(row)

  defp pending_completion(project_id, sha),
    do: from(c in @pending_completions, where: c.project_id == ^project_id and c.git_commit_sha == ^sha)

  defp with_commit_lock(project, sha, fun, opts \\ []) do
    {:ok, result} =
      Repo.transaction(
        fn ->
          Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", ["coverage_commit:#{project.id}:#{sha}"])
          fun.()
        end,
        opts
      )

    result
  end

  defp published_version(project_id, sha) do
    Repo.one(
      from(c in CoverageCommit, where: c.project_id == ^project_id and c.git_commit_sha == ^sha, select: c.version)
    )
  end

  # The refs the commit's runs reported move to it: a pull request's under
  # `pull/<number>`, a push's under its branch, each forking from the default
  # branch. Each move is observed at the newest run that reported the ref, so
  # neither a late fold of an older commit nor a refold (after the excluded
  # paths changed, say) moves a ref back, and a commit the graph does not
  # know yet names no head.
  defp advance_refs(project, sha, runs) do
    runs
    |> Enum.filter(&(&1.git_repository_id > 0))
    |> Enum.group_by(&{&1.git_repository_id, ref_name(&1)}, & &1.ran_at)
    |> Enum.reject(fn {{repository_id, ref}, _ran_at} -> is_nil(ref) or not GitHistory.known?(repository_id, sha) end)
    |> Enum.each(fn {{repository_id, ref}, ran_at} ->
      parent = if ref == project.default_branch, do: nil, else: project.default_branch
      observed_at = Enum.max(ran_at, NaiveDateTime)

      GitHistory.advance_ref(repository_id, ref, parent, sha,
        only_forward: true,
        observed_at: observed_at,
        root: ref == project.default_branch
      )
    end)
  end

  defp ref_name(%{is_pull_request: true, pull_request_number: number}) when number > 0,
    do: GitHistory.pull_request_ref(number)

  defp ref_name(%{git_branch: branch}) when branch not in [nil, ""], do: branch
  defp ref_name(_run), do: nil

  # The figure of a commit no counted run measured: nothing, a lower bound.
  @nothing_reported %{
    covered_lines: 0,
    executable_lines: 0,
    kind: "partial",
    skipped_tests_count: 0,
    carried_tests_count: 0,
    gap_files_count: 0,
    gap_reasons: 0,
    carried_from: []
  }

  # The row the commit's runs make, unwritten, or nil when there is none,
  # with the runs that count. The row holds the reported coverage's carry
  # plan under `:carry`, which `publish/1` stores beside it.
  defp fold(project, sha, previous, opts) do
    runs = runs(project.id, sha)
    computed = Reported.compute(project, sha, runs: runs)
    {row, runs} = fold(project, sha, previous, {runs, without_files(computed)}, opts)
    {row && Map.put(row, :carry, computed && computed.carry), runs}
  end

  defp fold(project, sha, previous, {runs, reported}, opts) do
    dirty = dirty_runs(project.id, sha)
    dirty_ci = Enum.filter(dirty, & &1.is_ci)

    cond do
      # Every scheme was skipped whole, so no run measured the commit, but
      # its coverage is still known: all of it carried forward. The row is
      # written with nothing measured and the reported figure filled in, so
      # the commit is comparable and its pipeline can signal completion. A
      # commit whose runs carried nothing either (no ancestor ran what those
      # schemes skipped) has no coverage to publish and keeps none.
      runs == [] and not is_nil(reported) and reported.executable_lines > 0 ->
        clean = clean_runs(project.id, sha)
        source = clean_source(project.id, sha, previous)

        {project |> carried_row(sha, previous, reported, clean, source, opts) |> lower_bound(project.id, sha, dirty_ci),
         clean}

      # Only runs from a dirty checkout, local or CI, gathered coverage. None
      # of them counts, so the commit is what a scheme only they measured
      # makes it (`lower_bound/4`), for every scheme: a lower bound, here of
      # nothing, labelled with where those runs ran. Their runs are not the commit's,
      # so they move no ref and are no carry source.
      runs == [] and dirty != [] ->
        {dirty_only_row(project, sha, previous, dirty, opts), []}

      runs == [] ->
        {nil, []}

      true ->
        {project |> measured_row(sha, runs, previous, reported, opts) |> lower_bound(project.id, sha, dirty_ci), runs}
    end
  end

  # The fold, unless a run's report was declared after the caller's gate: the
  # run may be among those it read, with rows the gate never counted. A
  # report declares its rows before it publishes the coverage the fold finds
  # it by, so any run the fold read is declared by now.
  defp gated_fold(project, sha, previous, opts) do
    folded = project |> fold(sha, previous, opts) |> unavailable(opts)
    gated_at = Keyword.get(opts, :gated_at)
    if gated_at && RunInputs.declared_since?(project.id, sha, gated_at), do: :wait, else: folded
  end

  # A figure folded without some of its runs' data is a lower bound.
  defp unavailable({row, runs}, opts) do
    if row && Keyword.get(opts, :incomplete, false) do
      reasons = GapReasons.decode(row.gap_reasons) ++ [:run_data_unavailable]
      {%{row | reported_kind: "partial", gap_reasons: GapReasons.encode(reasons)}, runs}
    else
      {row, runs}
    end
  end

  # The figure without its files and carry plan.
  defp without_files(nil), do: nil
  defp without_files(reported), do: Map.drop(reported, [:files, :carry])

  # Where a carried commit's clean runs name its repository and build system.
  defp clean_source(project_id, sha, previous) do
    %{
      repository_id: Reported.repository_id(project_id, sha),
      build_system: Reported.build_system(project_id, sha),
      ran_at: previous && previous.ran_at
    }
  end

  # A commit only runs from a dirty checkout measured: a lower bound of
  # nothing, named and placed by those runs.
  defp dirty_only_row(project, sha, previous, dirty, opts) do
    reported = %{@nothing_reported | gap_reasons: GapReasons.encode([:dirty_run_excluded])}
    newest = List.last(dirty)

    source = %{
      repository_id: dirty |> Enum.map(& &1.git_repository_id) |> Enum.max(),
      build_system: newest.build_system,
      ran_at: utc(newest.ran_at)
    }

    carried_row(project, sha, previous, reported, dirty, source, opts)
  end

  # Besides the gaps `Reported` finds, the figure is a lower bound when a
  # scheme's runs all left tests out and nothing names what Tuist skipped, or
  # when a scheme's coverage only came from CI runs on a dirty checkout: the
  # pipeline set out to measure it, and no clean run of it did, not even one
  # skipped whole. A local dirty run never does this, so a developer trying a
  # new scheme can't turn a commit incomplete. Settled on the built row, so the unmeasured files are
  # still read the way the coverage was reached.
  defp lower_bound(row, project_id, sha, dirty) do
    row =
      if row.reported_kind == "measured" and row.partial_schemes != [],
        do: %{row | reported_kind: "partial"},
        else: row

    if dirty_only_scheme?(project_id, sha, dirty) do
      reasons = GapReasons.decode(row.gap_reasons) ++ [:dirty_run_excluded]
      %{row | reported_kind: "partial", gap_reasons: GapReasons.encode(reasons)}
    else
      row
    end
  end

  defp dirty_only_scheme?(_project_id, _sha, []), do: false

  defp dirty_only_scheme?(project_id, sha, dirty) do
    clean = project_id |> clean_runs(sha) |> MapSet.new(& &1.scheme)
    Enum.any?(dirty, &(not MapSet.member?(clean, &1.scheme)))
  end

  # The commit's runs from a dirty checkout that gathered coverage, oldest
  # first, with where they ran. Read from `test_runs` itself rather than
  # `Test.query/0`: grouping by run already takes each run's latest row, and
  # the view's `FINAL` reads every part's whole range of the project, since
  # UUIDs don't sort by time, where the SHA's bloom index reads a few
  # granules. The view's other half, immutable reports, gathers no coverage.
  defp dirty_runs(project_id, sha) do
    covered = from(c in subquery(Coverage.run_totals_query(project_id, shas: [sha])), select: c.test_run_id)

    ClickHouseRepo.all(
      from(t in Test,
        where: t.project_id == ^project_id and t.git_commit_sha == ^sha and t.id in subquery(covered),
        group_by: t.id,
        having:
          fragment("argMax(?, ?)", t.git_dirty, t.inserted_at) == true and
            fragment("argMax(?, ?)", t.submission_auth, t.inserted_at) != "network_trusted",
        order_by: [asc: min(t.ran_at)],
        select: %{
          scheme: fragment("argMax(?, ?)", t.scheme, t.inserted_at),
          git_branch: fragment("any(?)", t.git_branch),
          is_pull_request: fragment("argMax(?, ?)", t.is_pull_request, t.inserted_at),
          pull_request_number: fragment("argMax(?, ?)", t.pull_request_number, t.inserted_at),
          base_branch: fragment("argMax(?, ?)", t.base_branch, t.inserted_at),
          is_ci: fragment("argMax(?, ?)", t.is_ci, t.inserted_at),
          git_repository_id: fragment("argMax(?, ?)", t.git_repository_id, t.inserted_at),
          build_system: fragment("argMax(?, ?)", t.build_system, t.inserted_at),
          ran_at: min(t.ran_at)
        }
      ),
      settings: [select_sequential_consistency: 1]
    )
  end

  # `clean` labels the row and `source` names its repository, build system
  # and when it ran: the clean runs', or, for a commit only dirty runs
  # measured, its dirty runs', so that row is placed on its ref like any other.
  defp carried_row(project, sha, previous, reported, clean, source, opts) do
    %{repository_id: repository_id, build_system: build_system, ran_at: ran_at} = source

    unmeasured =
      unmeasured_paths(
        project,
        %{
          git_repository_id: repository_id,
          git_commit_sha: sha,
          test_run_ids: [],
          schemes: [],
          reported_kind: reported.kind
        },
        ExcludedPaths.pattern_for_project(project)
      )

    project
    |> base_row(sha, previous, reported, opts)
    |> Map.merge(if(clean == [], do: %{}, else: labels(clean)))
    |> Map.merge(%{
      repository_id: positive(repository_id),
      build_system: build_system,
      covered_lines: 0,
      executable_lines: 0,
      measured_files_count: 0,
      unmeasured_files_count: length(unmeasured),
      schemes: [],
      partial_schemes: [],
      test_run_ids: []
    })
    |> Map.merge(place(repository_id, sha, ran_at))
  end

  defp measured_row(project, sha, runs, previous, reported, opts) do
    excluded = ExcludedPaths.pattern_for_project(project)
    run_ids = Enum.map(runs, & &1.test_run_id)
    totals = totals(project.id, run_ids, excluded)
    schemes = runs |> Enum.map(& &1.scheme) |> Enum.uniq() |> Enum.sort()

    partial_schemes =
      runs
      |> Enum.group_by(& &1.scheme, & &1.partial)
      |> Enum.filter(fn {_scheme, partials} -> Enum.all?(partials) end)
      |> Enum.map(&elem(&1, 0))
      |> Enum.sort()

    repository_id = runs |> Enum.map(& &1.git_repository_id) |> Enum.max()
    newest = List.last(runs)

    unmeasured =
      unmeasured_paths(
        project,
        %{
          git_repository_id: repository_id,
          git_commit_sha: sha,
          test_run_ids: run_ids,
          schemes: schemes,
          reported_kind: reported.kind
        },
        excluded
      )

    project
    |> base_row(sha, previous, reported, opts)
    |> Map.merge(labels(runs))
    |> Map.merge(%{
      repository_id: positive(repository_id),
      build_system: runs |> hd() |> Map.fetch!(:build_system),
      covered_lines: totals.covered_lines,
      executable_lines: totals.executable_lines,
      measured_files_count: totals.measured_files_count,
      unmeasured_files_count: length(unmeasured),
      schemes: schemes,
      partial_schemes: partial_schemes,
      test_run_ids: run_ids
    })
    |> Map.merge(place(repository_id, sha, utc(newest.ran_at)))
  end

  @doc """
  The `having` condition a run of `test_runs`, grouped by id, meets when it
  belongs to its commit's coverage whether or not it measured anything: from
  a clean checkout, not a network-trusted submission, and set up to collect
  coverage, or not saying. A run not set up to collect it, such as another
  pipeline's test job on the same commit, says nothing about what the
  coverage skipped. `Reported` reads a scheme skipped whole by it;
  `run_cursor_page/3` lists a run that measured nothing only when it also
  said it was set up to collect coverage.
  """
  def clean_run_condition do
    dynamic(
      [t],
      fragment("argMax(?, ?)", t.git_dirty, t.inserted_at) == false and
        fragment("argMax(?, ?)", t.submission_auth, t.inserted_at) != "network_trusted" and
        fragment("ifNull(argMax(?, ?), true)", t.coverage_enabled, t.inserted_at)
    )
  end

  # A commit's runs from a clean checkout, measured or not, oldest first, with
  # what they reported about where the commit is: what labels a commit whose
  # every scheme was skipped whole and moves its refs.
  defp clean_runs(project_id, sha) do
    ClickHouseRepo.all(
      from(t in Test.query(),
        where: t.project_id == ^project_id and t.git_commit_sha == ^sha,
        group_by: t.id,
        having: ^clean_run_condition(),
        order_by: [asc: min(t.ran_at)],
        select: %{
          test_run_id: t.id,
          scheme: fragment("argMax(?, ?)", t.scheme, t.inserted_at),
          git_repository_id: fragment("argMax(?, ?)", t.git_repository_id, t.inserted_at),
          git_branch: fragment("any(?)", t.git_branch),
          is_pull_request: fragment("argMax(?, ?)", t.is_pull_request, t.inserted_at),
          pull_request_number: fragment("argMax(?, ?)", t.pull_request_number, t.inserted_at),
          base_branch: fragment("argMax(?, ?)", t.base_branch, t.inserted_at),
          ran_at: min(t.ran_at)
        }
      ),
      settings: [select_sequential_consistency: 1]
    )
  end

  # What the runs reported: the newest one's branch, and the pull request of
  # the newest pull request run.
  defp labels(runs) do
    newest = List.last(runs)
    pull_request = runs |> Enum.filter(&(&1.is_pull_request and &1.pull_request_number > 0)) |> List.last()

    %{
      git_branch: newest.git_branch || "",
      pull_request_number: if(pull_request, do: pull_request.pull_request_number, else: 0),
      base_branch: if(pull_request, do: pull_request.base_branch, else: newest.base_branch) || ""
    }
  end

  # Where the commit stands in the graph, copied onto its row: its ref and
  # position when a ref owns it, and when it was committed (or, for a commit
  # the graph does not know, first measured).
  defp place(repository_id, sha, ran_at) do
    ran_at = usec(ran_at || DateTime.utc_now())

    case positive(repository_id) &&
           Repo.one(
             from(c in Tuist.GitHistory.Commit,
               where: c.repository_id == ^repository_id and c.sha == ^sha,
               select: c.committed_at
             )
           ) do
      nil ->
        %{ref_id: nil, position: nil, committed_at: ran_at, ran_at: ran_at}

      committed_at ->
        {ref_id, position} = GitHistory.position(repository_id, sha) || {nil, nil}

        %{
          ref_id: ref_id,
          position: position,
          committed_at: usec(committed_at),
          ran_at: ran_at
        }
    end
  end

  defp positive(id) when is_integer(id) and id > 0, do: id
  defp positive(_id), do: nil

  defp usec(%DateTime{microsecond: {value, _precision}} = at), do: %{at | microsecond: {value, 6}}

  defp utc(nil), do: nil
  defp utc(%NaiveDateTime{} = at), do: DateTime.from_naive!(at, "Etc/UTC")
  defp utc(%DateTime{} = at), do: at

  # Under the commit's lock, so a signal kept for it is applied exactly once.
  # An exact figure's carry plan is stored under the version it publishes,
  # which a file's page reads instead of folding the commit again
  # (`Reported.file/4`).
  defp publish(row) do
    {carry, row} = Map.pop(row, :carry)
    now = DateTime.truncate(DateTime.utc_now(), :second)
    row = Map.merge(row, %{inserted_at: now, updated_at: now})

    row =
      case Repo.delete_all(pending_completion(row.project_id, row.git_commit_sha)) do
        {0, _} -> row
        _ -> %{row | complete: true, completeness: "signal"}
      end

    Repo.insert_all(CoverageCommit, [row],
      on_conflict: {:replace_all_except, [:project_id, :git_commit_sha, :inserted_at]},
      conflict_target: [:project_id, :git_commit_sha]
    )

    if carry && row.reported_kind == "reported",
      do: Reported.store_carry(row.project_id, row.git_commit_sha, row.version, carry)

    summary(row.project_id, row.git_commit_sha)
  end

  defp base_row(project, sha, nil, reported, opts),
    do: base_row(project, sha, %{git_branch: "", pull_request_number: 0, base_branch: "", version: 0}, reported, opts)

  defp base_row(project, sha, previous, reported, opts) do
    %{
      project_id: project.id,
      git_commit_sha: sha,
      reported_covered_lines: reported.covered_lines,
      reported_executable_lines: reported.executable_lines,
      reported_kind: reported.kind,
      skipped_tests_count: reported.skipped_tests_count,
      carried_tests_count: reported.carried_tests_count,
      gap_files_count: reported.gap_files_count,
      gap_reasons: reported.gap_reasons,
      carried_from: reported.carried_from,
      git_branch: previous.git_branch,
      pull_request_number: previous.pull_request_number,
      base_branch: previous.base_branch,
      complete: Keyword.get(opts, :complete, Map.get(previous, :complete, false)),
      completeness: Keyword.get(opts, :completeness, Map.get(previous, :completeness, "")),
      version: previous.version + 1
    }
  end

  @doc """
  Records that the commit's coverage pipeline finished, republishing its
  totals as complete. Returns the row, or nil when no run measured the
  commit yet: the signal is then kept and the commit's first fold publishes
  it complete.

  The signal usually follows the last runs by seconds, so it waits briefly
  for what their fold reads to reach every replica
  (`Tuist.Tests.Coverage.RunInputs`). Past that it keeps the signal for the
  fold it schedules, and returns nil too. `wait_ms:` sets how long it waits.

  It records no test evidence: every run's report schedules a fold of the
  commit (`CommitWorker`) that records it, and recording a large suite's
  runs takes minutes, which the CI job waiting on the signal must not.
  """
  def signal_complete(%Project{} = project, sha, opts \\ []) do
    gated_at = RunInputs.gated_at()

    with status when status != :wait <- RunInputs.await(project.id, sha, Keyword.get(opts, :wait_ms, @signal_wait_ms)),
         opts = [
           complete: true,
           completeness: "signal",
           incomplete: status != :ready,
           gated_at: gated_at,
           record_evidence: false
         ],
         summary when summary != :wait <- recompute(project, sha, opts) do
      with {:incomplete, missing} <- status, do: CommitWorker.enqueue_follow_up(project.id, sha, missing)
      summary
    else
      :wait ->
        with_commit_lock(project, sha, fn -> write(project, sha, nil, complete: true) end)
        CommitWorker.enqueue(project.id, sha)
        nil
    end
  end

  @doc "The published totals of a commit, with the measured set, or nil."
  def summary(_project_id, sha) when sha in [nil, ""], do: nil

  def summary(project_id, sha) do
    CoverageCommit
    |> where([c], c.project_id == ^project_id and c.git_commit_sha == ^sha)
    |> Repo.one()
    |> row()
  end

  @doc """
  The published commits of a project among `shas`, keyed by SHA: those with a
  comparable figure (`comparable/1`), what the history and the baselines
  read, or with `listed: true` the ones a commit list shows (`listed/1`).
  """
  def by_shas(project_id, shas, opts \\ [])

  def by_shas(_project_id, [], _opts), do: %{}

  def by_shas(project_id, shas, opts) do
    CoverageCommit
    |> where([c], c.project_id == ^project_id and c.git_commit_sha in ^shas)
    |> figures(opts)
    |> Repo.all()
    |> Map.new(&{&1.git_commit_sha, row(&1)})
  end

  @doc """
  The project's published commits with a comparable figure (`comparable/1`)
  matching a query refinement (`fun` receives the base query), each as
  `summary/2` returns it. `listed: true` reads the listed ones instead
  (`listed/1`).
  """
  def all(project_id, fun \\ & &1, opts \\ []) do
    CoverageCommit
    |> where([c], c.project_id == ^project_id)
    |> figures(opts)
    |> fun.()
    |> Repo.all()
    |> Enum.map(&row/1)
  end

  defp figures(query, opts), do: if(Keyword.get(opts, :listed, false), do: listed(query), else: comparable(query))

  @doc """
  Narrows a query over `CoverageCommit` to the commits a history compares:
  those with measured lines, and those that measured nothing but carried all
  of their coverage forward (`fully_carried?/1`), whose figure is the
  reported one.
  """
  def comparable(query) do
    where(
      query,
      [c],
      c.executable_lines > 0 or (c.reported_kind == "reported" and c.reported_executable_lines > 0)
    )
  end

  @doc """
  Narrows a query over `CoverageCommit` to the commits a list shows: those
  with a comparable figure, and the `partial` ones with no measured line,
  whose figure is a lower bound of nothing: their runs' product code all came
  from the binary cache without counters (`uninstrumented_code`), and the
  gap, not a missing run, is what the list has to say. Trends, baselines,
  changes and a branch's head figure need a percentage to compare and keep to
  `comparable/1`.
  """
  def listed(query) do
    where(
      query,
      [c],
      c.executable_lines > 0 or (c.reported_kind == "reported" and c.reported_executable_lines > 0) or
        c.reported_kind == "partial"
    )
  end

  @doc """
  The nearest published commit with measured lines among a commit's
  ancestors, merged-in ones included, the commit itself left out, that
  measured at least one of `schemes`, as `{sha, distance}`, or nil: what a
  commit's runs of those schemes read the files they did not build from.

  The first-parent tree bounds the walk: the nearest such commit on the
  commit's first parents is `distance` away along the refs' segments, so a
  closer one merged in is within that depth and the walk goes no deeper.
  Only when no first parent within the window qualifies does the walk cover
  the window.
  """
  def nearest_measured_ancestor(_project_id, _repository_id, _sha, []), do: nil

  def nearest_measured_ancestor(project_id, repository_id, sha, schemes) do
    measured =
      from(c in CoverageCommit,
        where:
          c.project_id == ^project_id and c.executable_lines > 0 and c.git_commit_sha != ^sha and
            fragment("? && ?", c.schemes, type(^schemes, {:array, :string}))
      )

    nearest =
      case nearest_first_parent_in(measured, repository_id, sha) do
        nil ->
          nil

        {_sha, distance} ->
          ancestors = repository_id |> GitHistory.ancestors(sha, max_depth: distance) |> Enum.reject(&(elem(&1, 1) == 0))
          found = shas_in(measured, Enum.map(ancestors, &elem(&1, 0)))
          Enum.find(ancestors, fn {ancestor, _depth} -> MapSet.member?(found, ancestor) end)
      end

    nearest || GitHistory.nearest_ancestor(repository_id, sha, Repo.all(select(measured, [c], c.git_commit_sha)))
  end

  @doc """
  The nearest commit matching `query` (a query over `CoverageCommit`) on a
  commit's first-parent chain, the commit itself included at distance 0, as
  `{sha, distance}`, or nil when none does. The chain is the commits no ref
  placed yet, then the refs' segments down from where it meets them (each
  ref's commits up to its fork, then its parent's), so it follows the branch
  the commit sits on and never a branch merged into it.
  """
  def nearest_first_parent_in(query, repository_id, sha) do
    {unowned, owned} = repository_id |> GitHistory.first_parents_to_segment(sha) |> Enum.split_with(&is_nil(&1.ref_id))
    found = shas_in(query, Enum.map(unowned, & &1.sha))

    case Enum.find(unowned, &MapSet.member?(found, &1.sha)) do
      %{sha: nearest, depth: depth} ->
        {nearest, depth}

      nil ->
        with [%{depth: depth, ref_id: ref_id, position: position}] <- owned,
             {nearest, distance} <- segments_nearest_in(query, ref_id, position, 0) do
          {nearest, depth + distance}
        else
          _ -> nil
        end
    end
  end

  defp segments_nearest_in(_query, nil, _position, _distance), do: nil

  defp segments_nearest_in(query, ref_id, position, distance) do
    nearest =
      query
      |> where([c], c.ref_id == ^ref_id and c.position <= ^position)
      |> order_by([c], desc: c.position)
      |> limit(1)
      |> select([c], {c.git_commit_sha, c.position})
      |> Repo.one()

    case nearest do
      nil ->
        case GitHistory.get_ref(ref_id) do
          %{parent_ref_id: parent_id, fork_position: fork} when not is_nil(parent_id) ->
            segments_nearest_in(query, parent_id, fork, distance + position - fork)

          _ ->
            nil
        end

      {sha, found} ->
        {sha, distance + position - found}
    end
  end

  defp shas_in(_measured, []), do: MapSet.new()

  defp shas_in(measured, shas) do
    measured |> where([c], c.git_commit_sha in ^shas) |> select([c], c.git_commit_sha) |> Repo.all() |> MapSet.new()
  end

  @doc """
  Drops the commits' coverage past its retention
  (`Tuist.Environment.coverage_commit_retention_days/1`), by when the commit
  was made: a pull request's own commits after `pull_requests` days, every
  other commit after `commits` days, and completion signals no run ever
  followed after `pull_requests` days. Returns how many commits went.
  """
  def prune(retention \\ Tuist.Environment.coverage_commit_retention_days()) do
    now = DateTime.utc_now()
    commits_cutoff = DateTime.add(now, -retention.commits, :day)
    pull_requests_cutoff = DateTime.add(now, -retention.pull_requests, :day)

    {count, _} =
      Repo.delete_all(
        from(c in CoverageCommit,
          as: :commit,
          where:
            c.committed_at < ^commits_cutoff or
              (c.committed_at < ^pull_requests_cutoff and c.pull_request_number > 0 and
                 (is_nil(c.ref_id) or
                    exists(
                      from(r in Tuist.GitHistory.Ref,
                        where: r.id == parent_as(:commit).ref_id and not is_nil(r.parent_ref_id)
                      )
                    )))
        )
      )

    Repo.delete_all(from(c in @pending_completions, where: c.inserted_at < ^pull_requests_cutoff))

    count
  end

  defp row(nil), do: nil

  defp row(%CoverageCommit{} = commit) do
    commit
    |> Map.from_struct()
    |> Map.delete(:__meta__)
    |> Map.put(:git_repository_id, commit.repository_id || 0)
    |> with_percentages()
  end

  @doc """
  The row with `coverage`, the observed percentage, and `reported_coverage`,
  what the commit is covered by once the tests its runs skipped are carried
  forward (`Tuist.Tests.Coverage.Reported`); the same as `coverage` for a
  commit published before reported coverage existed.
  """
  def with_percentages(row) do
    reported =
      if Map.get(row, :reported_kind, "") == "",
        do: Coverage.percentage(row.covered_lines, row.executable_lines),
        else: Coverage.percentage(row.reported_covered_lines, row.reported_executable_lines)

    row
    |> Map.put(:coverage, Coverage.percentage(row.covered_lines, row.executable_lines))
    |> Map.put(:reported_coverage, reported)
  end

  @doc """
  What a published commit is covered by once the tests its runs skipped are
  carried forward (`Tuist.Tests.Coverage.Reported`), as the comparison, the
  API and the pages show it; nil for a commit published before reported
  coverage existed.
  """
  def reported_figure(%{reported_kind: kind} = summary) when kind not in [nil, ""] do
    %{
      kind: kind,
      coverage: Coverage.percentage(summary.reported_covered_lines, summary.reported_executable_lines),
      covered_lines: summary.reported_covered_lines,
      executable_lines: summary.reported_executable_lines,
      skipped_tests_count: summary.skipped_tests_count,
      carried_tests_count: summary.carried_tests_count,
      gap_files_count: summary.gap_files_count,
      carried_from: summary.carried_from,
      gap_reasons: summary |> gap_reasons() |> Enum.map(&Atom.to_string/1)
    }
  end

  def reported_figure(_summary), do: nil

  @max_measured_run_ids 900

  @doc """
  The signed runs of a published commit (`summary/2`), as a query over
  `Tuist.Tests.Test.query/0` that reads those runs rather than the project's
  history. The view reads `test_runs` with `FINAL`, under which the commit
  SHA's skip index narrows nothing (its granules are expanded back to whole
  key ranges), so the runs are found by the table's partition (`inserted_at`,
  from a day before the commit was made or first folded, whichever is
  earlier) and by the run ids the fold recorded, the primary key, falling
  back to the SHA when it recorded none or too many to bind.
  """
  def measured_runs_query(%{project_id: project_id} = summary) do
    since =
      [summary.committed_at, summary.inserted_at]
      |> Enum.reject(&is_nil/1)
      |> Enum.min(DateTime, fn -> DateTime.utc_now() end)
      |> DateTime.add(-1, :day)

    query =
      from(t in Test.query(),
        where: t.project_id == ^project_id and t.inserted_at >= ^since and t.submission_auth != "network_trusted"
      )

    case summary.test_run_ids do
      ids when ids != [] and length(ids) <= @max_measured_run_ids -> where(query, [t], t.id in ^ids)
      _ids -> where(query, [t], t.git_commit_sha == ^summary.git_commit_sha)
    end
  end

  @doc """
  The runs that measured the commit and count towards it: one row per run
  with its scheme, whether it was partial, its repository, and the impact
  run that selected its tests, if any. Runs from a dirty checkout are left
  out.
  """
  def runs(project_id, sha) when is_binary(sha), do: runs(project_id, [sha])

  def runs(_project_id, []), do: []

  def runs(project_id, shas) when is_list(shas) do
    # The ancestor window is thousands of commits wide, and ClickHouse binds one
    # HTTP form field per parameter, so the shas are read in chunks and the
    # ordering is restored here rather than by the query.
    shas
    |> Coverage.id_chunks()
    |> Enum.flat_map(&runs_chunk(project_id, &1))
    |> Enum.sort_by(& &1.ran_at, NaiveDateTime)
  end

  # The commits' runs are found through their coverage totals, which carry
  # the SHA under an index, and joined to the runs by id: grouping every run
  # of the project first made each commit read cost the project's history.
  defp runs_chunk(project_id, shas) do
    totals = Coverage.run_totals_query(project_id, shas: shas)

    runs =
      from(t in Test.query(),
        where:
          t.project_id == ^project_id and t.git_commit_sha in ^shas and
            t.id in subquery(from(c in subquery(totals), select: c.test_run_id)),
        group_by: t.id,
        having: fragment("argMax(?, ?)", t.submission_auth, t.inserted_at) != "network_trusted",
        select: %{
          id: t.id,
          scheme: fragment("argMax(?, ?)", t.scheme, t.inserted_at),
          build_system: fragment("any(?)", t.build_system),
          git_commit_sha: fragment("any(?)", t.git_commit_sha),
          git_repository_id: fragment("argMax(?, ?)", t.git_repository_id, t.inserted_at),
          git_dirty: fragment("argMax(?, ?)", t.git_dirty, t.inserted_at),
          git_branch: fragment("any(?)", t.git_branch),
          is_pull_request: fragment("argMax(?, ?)", t.is_pull_request, t.inserted_at),
          pull_request_number: fragment("argMax(?, ?)", t.pull_request_number, t.inserted_at),
          base_branch: fragment("argMax(?, ?)", t.base_branch, t.inserted_at),
          coverage_evidence_status: fragment("argMax(?, ?)", t.coverage_evidence_status, t.inserted_at),
          only_test_identifiers: fragment("argMax(?, ?)", t.only_test_identifiers, t.inserted_at),
          skip_test_identifiers: fragment("argMax(?, ?)", t.skip_test_identifiers, t.inserted_at),
          test_impact_run_id: fragment("toString(argMax(?, ?))", t.test_impact_run_id, t.inserted_at),
          ran_at: min(t.ran_at)
        }
      )

    ClickHouseRepo.all(
      from(c in subquery(totals),
        join: t in subquery(runs),
        on: t.id == c.test_run_id,
        where: t.git_dirty == false,
        select: %{
          test_run_id: c.test_run_id,
          # The run's, not the published totals': a client that processed the bundle itself
          # publishes its coverage with the run's creation, before the processor has read the
          # scheme off the bundle, and the recompute that follows the processing reads it here.
          # The run's rows are read by their latest version for the same reason: the row the
          # creation wrote carries no scheme, and `any` could pick it.
          scheme: t.scheme,
          build_system: c.build_system,
          partial: c.partial,
          git_commit_sha: t.git_commit_sha,
          git_repository_id: t.git_repository_id,
          git_branch: t.git_branch,
          is_pull_request: t.is_pull_request,
          pull_request_number: t.pull_request_number,
          base_branch: t.base_branch,
          coverage_evidence_status: t.coverage_evidence_status,
          only_test_identifiers: t.only_test_identifiers,
          skip_test_identifiers: t.skip_test_identifiers,
          test_impact_run_id: t.test_impact_run_id,
          ran_at: t.ran_at,
          covered_lines: c.covered_lines,
          executable_lines: c.executable_lines
        },
        order_by: [asc: t.ran_at]
      ),
      settings: [select_sequential_consistency: 1]
    )
  end

  @newest_run_first [desc: :ran_at, desc: :id]

  @doc """
  One page of the runs behind a subject's coverage, newest first: a commit's
  (`{:commit, sha}`), or those that named a branch (`{:branch, name}`) or a
  pull request (`{:pull_request, number}`), run between `since` and `until`.
  These are the runs that gathered coverage and the unmeasured ones
  (`partial: true` with no lines): a run of the commit's coverage
  (`clean_run_condition/0`) that gathered none because selective testing
  skipped every test, which it says by reporting `coverage_enabled` true; a
  run with coverage off, or that didn't say, is left out. Runs from a dirty
  checkout are left out, as `runs/2` does, unless `dirty: true` lists the
  ones that gathered coverage too, with `git_dirty` set, to show why a
  scheme is missing from a figure.

  `search` keeps the schemes containing it, ignoring case; `scheme` as
  `{:== | :!=, name}` and `kind` as `{:== | :!=, :full | :partial}` narrow
  them further, an unmeasured run being partial. Pages
  are read from a cursor (`after`, `before`) of `page_size` runs (20 by
  default) along the order `test_runs` is stored in, so a page costs the same
  however long the period.
  """
  def run_cursor_page(project_id, scope, opts \\ []) do
    size = Keyword.get(opts, :page_size, 20)
    cursor = run_cursor(opts)
    read = fn keyset, order, limit -> read_run_page(project_id, scope, opts, keyset, order, limit) end
    {rows, more?} = cursor |> run_page_rows(read, size + 1) |> Enum.split(size)
    rows = if match?({:newer, _}, cursor), do: Enum.reverse(rows), else: rows
    {newest, oldest} = {List.first(rows), List.last(rows)}

    exists? = fn
      nil, _side -> false
      row, side -> read.(side.(run_key(row)), @newest_run_first, 1) != []
    end

    %{
      runs: with_run_totals(project_id, rows),
      has_next_page?: older_runs?(cursor, more? != [], fn -> exists?.(oldest, &older_run/1) end),
      has_previous_page?: newer_runs?(cursor, more? != [], fn -> exists?.(newest, &newer_run/1) end),
      start_cursor: newest && encode_run_cursor(run_key(newest)),
      end_cursor: oldest && encode_run_cursor(run_key(oldest))
    }
  end

  defp run_page_rows({:older, key}, read, limit), do: read.(older_run(key), @newest_run_first, limit)
  defp run_page_rows({:newer, key}, read, limit), do: read.(newer_run(key), [asc: :ran_at, asc: :id], limit)
  defp run_page_rows(nil, read, limit), do: read.(dynamic(true), @newest_run_first, limit)

  # Reading older: more below when the page overflowed. Reading newer: more
  # above when it overflowed, and below whatever the page came from.
  defp older_runs?({:newer, _}, _more?, below?), do: below?.()
  defp older_runs?(_cursor, more?, _below?), do: more?

  defp newer_runs?({:newer, _}, more?, _above?), do: more?
  defp newer_runs?({:older, _}, _more?, above?), do: above?.()
  defp newer_runs?(nil, _more?, _above?), do: false

  defp read_run_page(project_id, scope, opts, keyset, order, limit) do
    ClickHouseRepo.all(
      from(r in subquery(run_page_query(project_id, scope, opts)),
        where: ^keyset,
        order_by: ^order,
        limit: ^limit
      ),
      settings: [select_sequential_consistency: 1]
    )
  end

  @doc """
  The schemes of the runs `run_cursor_page/3` lists for the subject with the
  same `since`, `until` and `dirty`, whatever the search and filters, sorted:
  what its Scheme filter offers, the schemes of runs skipped whole included.
  """
  def run_schemes(project_id, scope, opts \\ []) do
    query = run_page_query(project_id, scope, Keyword.drop(opts, [:search, :scheme, :kind]))

    ClickHouseRepo.all(
      from(r in subquery(query), where: r.scheme != "", distinct: true, select: r.scheme, order_by: r.scheme),
      settings: [select_sequential_consistency: 1]
    )
  end

  # One row per run, however many times it was written; the period and the
  # subject narrow the rows before they are grouped, along the table's order.
  # A run is listed when it gathered coverage or, measured or not, when it
  # belongs to its commit's coverage (`clean_run_condition/0`) and said it
  # collected coverage: a run selective testing skipped whole has no coverage
  # row at all, and only its `coverage_enabled` tells it from a run with
  # coverage off. That condition reads the grouped run, so it is selected
  # and filtered on above the grouping, where the set the run is in can be
  # read too.
  defp run_page_query(project_id, scope, opts) do
    gathered = gathered_run_ids(project_id, scope, opts)

    runs =
      from(t in Test.query(),
        where: t.project_id == ^project_id,
        group_by: t.id,
        select: %{
          id: t.id,
          ran_at: min(t.ran_at),
          git_dirty: fragment("argMax(?, ?)", t.git_dirty, t.inserted_at),
          scheme: fragment("argMax(?, ?)", t.scheme, t.inserted_at),
          build_system: fragment("any(?)", t.build_system),
          git_commit_sha: fragment("any(?)", t.git_commit_sha)
        }
      )
      |> select_merge(^%{collecting: collecting_run_condition()})
      |> run_kind(gathered, Keyword.get(opts, :kind))
      |> run_scope(scope)
      |> run_period(opts)
      |> run_scheme(Keyword.get(opts, :search, ""), Keyword.get(opts, :scheme))

    from(r in subquery(runs), where: ^listed_run(gathered, Keyword.get(opts, :dirty, false)))
  end

  # The runs that gathered coverage (`Coverage.gathered_runs_query/1`, the
  # rule `runs/2` reads them by), published no earlier than the period
  # starts, since a run's coverage lands after it.
  defp gathered_run_ids(project_id, scope, opts) do
    query = project_id |> Coverage.gathered_runs_query() |> select([c], c.test_run_id)

    case {scope, Keyword.get(opts, :since)} do
      {{:commit, sha}, _since} -> where(query, [c], c.git_commit_sha == ^sha)
      {_scope, nil} -> query
      {_scope, since} -> where(query, [c], c.inserted_at >= ^since)
    end
  end

  defp collecting_run_condition do
    dynamic(
      [t],
      ^clean_run_condition() and fragment("ifNull(argMax(?, ?), false)", t.coverage_enabled, t.inserted_at)
    )
  end

  defp listed_run(gathered, true), do: dynamic([r], r.collecting or r.id in subquery(gathered))

  defp listed_run(gathered, false),
    do: dynamic([r], r.collecting or (r.id in subquery(gathered) and r.git_dirty == false))

  # A listed run is full when its totals say so and partial otherwise, an
  # unmeasured run included, so both kinds read the one set of full runs.
  defp run_kind(query, _gathered, nil), do: query

  defp run_kind(query, gathered, {operator, kind}) do
    full = having(gathered, [c], fragment("argMax(?, ?)", c.partial, c.version) == false)

    if operator == :== == (kind == :full),
      do: where(query, [t], t.id in subquery(full)),
      else: where(query, [t], t.id not in subquery(full))
  end

  defp run_scope(query, {:commit, sha}), do: where(query, [t], t.git_commit_sha == ^sha)
  defp run_scope(query, {:branch, branch}), do: where(query, [t], t.git_branch == ^branch)
  defp run_scope(query, {:pull_request, number}), do: where(query, [t], t.pull_request_number == ^number)

  defp run_period(query, opts) do
    query = if since = Keyword.get(opts, :since), do: where(query, [t], t.ran_at >= ^since), else: query
    if until = Keyword.get(opts, :until), do: where(query, [t], t.ran_at <= ^until), else: query
  end

  defp run_scheme(query, search, scheme) do
    query =
      if search == "",
        do: query,
        else: where(query, [t], fragment("positionCaseInsensitiveUTF8(?, ?) > 0", t.scheme, ^search))

    case scheme do
      {:==, name} -> where(query, [t], t.scheme == ^name)
      {:!=, name} -> where(query, [t], t.scheme != ^name)
      nil -> query
    end
  end

  defp older_run({at, id}), do: dynamic([r], r.ran_at < ^at or (r.ran_at == ^at and r.id < ^id))
  defp newer_run({at, id}), do: dynamic([r], r.ran_at > ^at or (r.ran_at == ^at and r.id > ^id))

  defp run_key(row), do: {row.ran_at, row.id}

  defp run_cursor(opts) do
    case {Keyword.get(opts, :after), Keyword.get(opts, :before)} do
      {value, _} when value not in [nil, ""] -> decode_run_cursor(:older, value)
      {_, value} when value not in [nil, ""] -> decode_run_cursor(:newer, value)
      _ -> nil
    end
  end

  defp encode_run_cursor({at, id}), do: "#{at |> DateTime.from_naive!("Etc/UTC") |> DateTime.to_unix(:microsecond)}-#{id}"

  defp decode_run_cursor(direction, value) do
    with [micros, id] <- String.split(value, "-", parts: 2),
         {micros, ""} <- Integer.parse(micros),
         {:ok, at} <- DateTime.from_unix(micros, :microsecond),
         {:ok, id} <- Ecto.UUID.cast(id) do
      {direction, {DateTime.to_naive(at), id}}
    else
      _ -> nil
    end
  end

  # The page's runs with their totals, read by run id along the totals'
  # order. A run without totals gathered no coverage: selective testing
  # skipped every test, so it is unmeasured and partial.
  defp with_run_totals(_project_id, []), do: []

  defp with_run_totals(project_id, rows) do
    ids = Enum.map(rows, & &1.id)

    totals =
      project_id
      |> Coverage.run_totals_query()
      |> where([c], c.test_run_id in ^ids)
      |> ClickHouseRepo.all(settings: [select_sequential_consistency: 1])
      |> Map.new(&{&1.test_run_id, &1})

    Enum.map(rows, fn row ->
      case Map.get(totals, row.id) do
        nil ->
          row
          |> Map.take([:scheme, :build_system, :git_commit_sha, :ran_at, :git_dirty])
          |> Map.merge(%{test_run_id: row.id, covered_lines: 0, executable_lines: 0, partial: true})

        total ->
          Map.merge(total, %{ran_at: row.ran_at, git_dirty: row.git_dirty})
      end
    end)
  end

  @doc "The ids of the runs that count towards the commit."
  def run_ids(project_id, sha), do: project_id |> runs(sha) |> Enum.map(& &1.test_run_id)

  defp totals(project_id, run_ids, excluded) do
    ClickHouseRepo.one(
      from(f in subquery(Coverage.merged_files_query_for_runs(project_id, run_ids, excluded)),
        select: %{
          covered_lines: fragment("toUInt64(sum(?))", f.covered_lines),
          executable_lines: fragment("toUInt64(sum(?))", f.executable_lines),
          measured_files_count: fragment("toUInt32(count(?))", f.path)
        }
      ),
      settings: [select_sequential_consistency: 1]
    ) || %{covered_lines: 0, executable_lines: 0, measured_files_count: 0}
  end

  # Build manifests are source files no product compiles, so a listing entry
  # for one is not a gap in the project's coverage. They are named, not
  # guessed: these are Tuist's own manifests and SwiftPM's.
  @manifest_globs [
    "Project.swift",
    "Workspace.swift",
    "Tuist.swift",
    "Package.swift",
    "**/Project.swift",
    "**/Workspace.swift",
    "**/Package.swift",
    "Tuist/**",
    "**/Tuist/**"
  ]

  # A listed file counts as unmeasured only when it shares an extension with
  # something the runs did measure: the listing holds the whole repository,
  # and a language no scheme compiles is not a gap in this project's coverage.
  defp unmeasured_paths(_project, %{git_repository_id: repository_id}, _excluded) when repository_id in [nil, 0], do: []

  defp unmeasured_paths(project, %{git_repository_id: repository_id, git_commit_sha: sha} = commit, excluded) do
    if GitHistory.listing_complete?(repository_id, sha) do
      measured = project.id |> report_paths(commit.test_run_ids) |> MapSet.new()
      measured = MapSet.union(measured, MapSet.new(Reported.unbuilt_paths(project, commit, measured, excluded)))

      extensions =
        measured
        |> Enum.map(&Path.extname/1)
        |> Enum.reject(&(&1 == ""))
        |> Enum.uniq()

      if extensions == [] do
        []
      else
        pattern = ExcludedPaths.pattern(Enum.map(extensions, &("**/*" <> &1)))
        listed = repository_id |> GitHistory.commit_files(sha, match: pattern) |> Enum.map(& &1.path)
        excluded_regex = ExcludedPaths.compile(excluded)
        manifests = ExcludedPaths.compile(ExcludedPaths.pattern(@manifest_globs))

        Enum.filter(listed, fn path ->
          not MapSet.member?(measured, path) and not ExcludedPaths.excluded?(manifests, path) and
            not ExcludedPaths.excluded?(excluded_regex, path)
        end)
      end
    else
      []
    end
  end

  # Every path the runs reported, product and test code alike: a test file
  # in the listing is not an unmeasured product file.
  defp report_paths(_project_id, []), do: []

  defp report_paths(project_id, run_ids) do
    ClickHouseRepo.all(
      from(f in Coverage.report_files_for_runs(project_id, run_ids, lines: false), distinct: true, select: f.path),
      settings: [select_sequential_consistency: 1]
    )
  end

  @doc "The commit's files with the runs' reports merged, without line data, by path."
  def merged_files(project_id, sha, opts \\ []) do
    settings = if Keyword.get(opts, :consistent, false), do: [settings: [select_sequential_consistency: 1]], else: []

    case run_ids(project_id, sha) do
      [] -> []
      ids -> ClickHouseRepo.all(from(f in subquery(merged_query(project_id, ids, opts)), order_by: f.path), settings)
    end
  end

  defp merged_query(project_id, ids, opts),
    do: Coverage.merged_files_query_for_runs(project_id, ids, Coverage.excluded(project_id, opts))

  @doc """
  The targets the commit's runs took from the binary cache without coverage
  counters and no run of their scheme measured
  (`Tuist.Tests.Coverage.Instrumentation.incomplete_targets/2`), by name:
  what the Targets tab lists as not measured beside the measured ones.
  """
  def unmeasured_targets(project_id, sha) do
    project_id
    |> Instrumentation.incomplete_targets(runs(project_id, sha))
    |> Map.values()
    |> List.flatten()
    |> Enum.uniq()
    |> Enum.sort()
  end

  @doc """
  The commit's targets with their file count and line totals, least covered
  first. On a commit whose skipped tests were all carried forward they are
  over its reported coverage, as its files are (`measured: true` keeps to
  what its runs measured). A complete commit's are read as stored
  (`Tuist.Tests.Coverage.Deltas.targets/2`) when they are current.
  """
  def targets(project_id, sha, opts \\ []) do
    with true <- deltas?(project_id, opts),
         targets when is_list(targets) <- Deltas.targets(project_id, sha) do
      targets
    else
      _ ->
        case carried_files(project_id, sha, opts) do
          nil -> measured_targets(project_id, sha, opts)
          files -> targets_of(files)
        end
    end
  end

  # A complete commit's figures are stored (`Tuist.Tests.Coverage.Deltas`)
  # as the pages show them: carried coverage applied, the project's excluded
  # paths left out. Other readings, commits whose stored figures are not
  # current, and `stored: false` read the runs' rows.
  defp deltas?(project_id, opts),
    do:
      Keyword.get(opts, :stored, true) and not Keyword.get(opts, :measured, false) and
        Coverage.excluded(project_id, opts) == ExcludedPaths.pattern_for_project(project_id)

  @doc false
  def targets_of(files) do
    files
    |> Enum.flat_map(fn file -> Enum.map(file.targets, &{&1, file}) end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.map(fn {name, target_files} ->
      %{
        name: name,
        files_count: length(target_files),
        covered_lines: target_files |> Enum.map(& &1.covered_lines) |> Enum.sum(),
        executable_lines: target_files |> Enum.map(& &1.executable_lines) |> Enum.sum()
      }
    end)
    |> Enum.sort_by(&{&1.covered_lines / max(&1.executable_lines, 1), &1.name})
  end

  defp measured_targets(project_id, sha, opts) do
    case run_ids(project_id, sha) do
      [] ->
        []

      ids ->
        ClickHouseRepo.all(
          from(f in subquery(Coverage.merged_files_query_for_runs(project_id, ids, Coverage.excluded(project_id, opts))),
            group_by: fragment("arrayJoin(?)", f.targets),
            select: %{
              name: fragment("arrayJoin(?)", f.targets),
              files_count: count(f.path),
              covered_lines: sum(f.covered_lines),
              executable_lines: sum(f.executable_lines)
            },
            order_by: [
              asc: fragment("sum(?) / greatest(sum(?), 1)", f.covered_lines, f.executable_lines),
              asc: fragment("arrayJoin(?)", f.targets)
            ]
          )
        )
    end
  end

  @doc """
  One page of the commit's files and the number of files; over its reported
  coverage on a commit whose skipped tests were all carried forward, as
  `targets/3`. `search:` keeps the paths containing it, ignoring case, and
  `sort:` orders them as `{:coverage | :path, :asc | :desc}`, least covered
  first by default. A complete commit's files are read from their stored
  deltas (`Tuist.Tests.Coverage.Deltas.list_files/5`) when they are current.
  """
  def list_files(project_id, sha, page, page_size, opts \\ []) do
    with true <- deltas?(project_id, opts),
         {_files, _count} = listed <- Deltas.list_files(project_id, sha, page, page_size, opts) do
      listed
    else
      _ -> list_raw_files(project_id, sha, page, page_size, opts)
    end
  end

  defp list_raw_files(project_id, sha, page, page_size, opts) do
    case carried_files(project_id, sha, opts) do
      nil ->
        list_measured_files(project_id, sha, page, page_size, opts)

      files ->
        files = Enum.filter(files, &path_matches?(&1.path, Keyword.get(opts, :search, "")))
        {files |> sort_files(files_sort(opts)) |> Enum.slice((page - 1) * page_size, page_size), length(files)}
    end
  end

  @doc """
  The files whose coverage moved most from `from_sha` to `to_sha`, at most
  `count`: those with executable lines at both commits whose percentage
  changed, the biggest change in percentage points first and, among equal
  ones, the bigger change in covered lines. Each carries its figures at
  `to_sha`, its figures at `from_sha` (`previous_covered_lines`,
  `previous_executable_lines`) and `change`, in percentage points. Read as
  `list_files/5` reads a commit's files: in ClickHouse, keeping only the
  top of the list, unless coverage was carried into either commit, whose
  files are then compared here. Two complete commits whose stored deltas are
  current are compared over those instead
  (`Tuist.Tests.Coverage.Deltas.changed_files/4`), carried coverage included.
  """
  def changed_files(project_id, from_sha, to_sha, count, opts \\ []) do
    with true <- deltas?(project_id, opts),
         changed when is_list(changed) <- Deltas.changed_files(project_id, from_sha, to_sha, count) do
      changed
    else
      _ -> raw_changed_files(project_id, from_sha, to_sha, count, opts)
    end
  end

  defp raw_changed_files(project_id, from_sha, to_sha, count, opts) do
    excluded = Coverage.excluded(project_id, opts)
    opts = Keyword.put(opts, :excluded, excluded)

    if carried_commit?(project_id, from_sha, opts) or carried_commit?(project_id, to_sha, opts) do
      before = Map.new(final_files(project_id, from_sha, opts), &{&1.path, &1})

      project_id
      |> final_files(to_sha, opts)
      |> Enum.flat_map(fn file ->
        case Map.get(before, file.path) do
          %{executable_lines: executable} = previous when executable > 0 and file.executable_lines > 0 ->
            [file_change(file, previous.covered_lines, previous.executable_lines)]

          _ ->
            []
        end
      end)
      |> Enum.reject(&(&1.change == 0.0))
      |> Enum.sort_by(&{-abs(&1.change), -abs(&1.covered_lines - &1.previous_covered_lines), &1.path})
      |> Enum.take(count)
    else
      measured_changed_files(project_id, run_ids(project_id, from_sha), run_ids(project_id, to_sha), count, excluded)
    end
  end

  @doc """
  The targets whose coverage moved most from `from_sha` to `to_sha`, at most
  `count`, as `changed_files/5` ranks files: those with executable lines at
  both commits, each as `targets/3` gives it at `to_sha`, with its figures at
  `from_sha` (`previous_covered_lines`, `previous_executable_lines`) and
  `change`, in percentage points. A commit has tens of targets, hundreds at
  most, so both are read whole and compared here.
  """
  def changed_targets(project_id, from_sha, to_sha, count, opts \\ []) do
    opts = Keyword.put(opts, :excluded, Coverage.excluded(project_id, opts))

    [before, current] =
      Tuist.Tasks.parallel_tasks([
        fn -> targets(project_id, from_sha, opts) end,
        fn -> targets(project_id, to_sha, opts) end
      ])

    before = Map.new(before, &{&1.name, &1})

    current
    |> Enum.flat_map(fn target ->
      case Map.get(before, target.name) do
        %{executable_lines: executable} = previous when executable > 0 and target.executable_lines > 0 ->
          [
            Map.merge(target, %{
              previous_covered_lines: previous.covered_lines,
              previous_executable_lines: executable,
              change: change(target, previous.covered_lines, executable)
            })
          ]

        _ ->
          []
      end
    end)
    |> Enum.reject(&(&1.change == 0.0))
    |> Enum.sort_by(&{-abs(&1.change), -abs(&1.covered_lines - &1.previous_covered_lines), &1.name})
    |> Enum.take(count)
  end

  defp carried_commit?(project_id, sha, opts) do
    not Keyword.get(opts, :measured, false) and
      case summary(project_id, sha) do
        nil -> false
        summary -> carried?(summary)
      end
  end

  @doc """
  The commit's files as its pages show them, by path: what its runs measured
  or, when coverage was carried into it (`carried?/1`), with that coverage
  applied, as `list_files/5` reads them. `consistent: true` reads the runs'
  rows as of every write so far (`select_sequential_consistency`).
  """
  def final_files(project_id, sha, opts \\ []),
    do:
      carried_files(project_id, sha, opts) || merged_files(project_id, sha, Keyword.take(opts, [:excluded, :consistent]))

  defp measured_changed_files(_project_id, [], _to_ids, _count, _excluded), do: []
  defp measured_changed_files(_project_id, _from_ids, [], _count, _excluded), do: []

  defp measured_changed_files(project_id, from_ids, to_ids, count, excluded) do
    from(n in subquery(Coverage.merged_files_query_for_runs(project_id, to_ids, excluded)),
      join: o in subquery(Coverage.merged_files_query_for_runs(project_id, from_ids, excluded)),
      on: o.path == n.path,
      where: n.executable_lines > 0 and o.executable_lines > 0,
      where:
        fragment(
          "round(? / ? * 100, 1) != round(? / ? * 100, 1)",
          n.covered_lines,
          n.executable_lines,
          o.covered_lines,
          o.executable_lines
        ),
      order_by: [
        desc: fragment("abs(? / ? - ? / ?)", n.covered_lines, n.executable_lines, o.covered_lines, o.executable_lines),
        desc: fragment("abs(toInt64(?) - toInt64(?))", n.covered_lines, o.covered_lines),
        asc: n.path
      ],
      limit: ^count,
      select: %{
        path: n.path,
        covered_lines: n.covered_lines,
        executable_lines: n.executable_lines,
        previous_covered_lines: o.covered_lines,
        previous_executable_lines: o.executable_lines
      }
    )
    |> ClickHouseRepo.all()
    |> Enum.map(&file_change(&1, &1.previous_covered_lines, &1.previous_executable_lines))
  end

  defp file_change(file, previous_covered, previous_executable) do
    %{
      path: file.path,
      covered_lines: file.covered_lines,
      executable_lines: file.executable_lines,
      previous_covered_lines: previous_covered,
      previous_executable_lines: previous_executable,
      change: change(file, previous_covered, previous_executable)
    }
  end

  defp change(row, previous_covered, previous_executable),
    do:
      Float.round(
        Coverage.percentage(row.covered_lines, row.executable_lines) -
          Coverage.percentage(previous_covered, previous_executable),
        1
      )

  # The files of a commit whose reported coverage is exact, or nil: what the
  # lists read instead of the measured files, so a file only a skipped test
  # covers is not listed as uncovered.
  defp carried_files(project_id, sha, opts) do
    with false <- Keyword.get(opts, :measured, false),
         %{} = summary <- summary(project_id, sha),
         true <- carried?(summary),
         %Project{} = project <- Tuist.Projects.get_project_by_id(project_id) do
      excluded = Coverage.excluded(project_id, opts)

      # The settled reported coverage holds every file with its targets, so
      # the runs' rows are merged again only when it is not exact.
      Reported.files(project, sha, excluded: excluded) ||
        merged_files(project_id, sha, excluded: excluded, consistent: Keyword.get(opts, :consistent, false))
    else
      _ -> nil
    end
  end

  @doc """
  Whether coverage was carried into the commit's exact figure: a run skipped
  tests, a scheme was skipped whole, or files no run compiled were kept from
  an ancestor. Its files are then read with what was carried into them
  (`file_detail/4`), not only with what its runs measured, so its lists add
  up to its figure.
  """
  def carried?(%{reported_kind: "reported"} = summary) do
    summary.partial_schemes != [] or Map.get(summary, :carried_tests_count, 0) > 0 or
      {summary.reported_covered_lines, summary.reported_executable_lines} !=
        {summary.covered_lines, summary.executable_lines}
  end

  def carried?(_summary), do: false

  defp files_sort(opts), do: Keyword.get(opts, :sort, {:coverage, :asc})

  defp path_matches?(_path, ""), do: true
  defp path_matches?(path, search), do: path |> String.downcase() |> String.contains?(String.downcase(search))

  defp sort_files(files, {:path, direction}), do: Enum.sort_by(files, & &1.path, direction)

  defp sort_files(files, {:coverage, direction}),
    do: Enum.sort_by(files, &{&1.covered_lines / max(&1.executable_lines, 1), &1.path}, direction)

  defp list_measured_files(project_id, sha, page, page_size, opts) do
    case run_ids(project_id, sha) do
      [] ->
        {[], 0}

      ids ->
        excluded = Coverage.excluded(project_id, opts)
        search = Keyword.get(opts, :search, "")

        files_query =
          project_id
          |> Coverage.merged_files_query_for_runs(ids, excluded)
          |> subquery()
          |> search_paths(search)

        # The merged files are the product paths, which the count reads off the
        # rows without their layouts.
        paths_query =
          project_id
          |> Coverage.report_files_for_runs(ids, lines: false)
          |> Coverage.without_excluded(excluded)
          |> where([f], not f.is_test and f.executable_lines > 0)
          |> search_paths(search)

        [files, count] =
          Tuist.Tasks.parallel_tasks([
            fn ->
              ClickHouseRepo.all(
                from(f in files_query,
                  order_by: ^files_order(files_sort(opts)),
                  limit: ^page_size,
                  offset: ^((page - 1) * page_size)
                )
              )
            end,
            fn -> ClickHouseRepo.one(from(f in paths_query, select: fragment("uniqExact(?)", f.path))) || 0 end
          ])

        {files, count}
    end
  end

  @doc false
  def search_paths(query, ""), do: from(f in query)

  def search_paths(query, search),
    do: from(f in query, where: fragment("positionCaseInsensitiveUTF8(?, ?) > 0", f.path, ^search))

  @doc false
  def files_order({:path, direction}), do: [{direction, dynamic([f], f.path)}]

  def files_order({:coverage, direction}),
    do: [
      {direction, dynamic([f], fragment("? / greatest(?, 1)", f.covered_lines, f.executable_lines))},
      {direction, dynamic([f], f.path)}
    ]

  @doc """
  One file's merged coverage at the commit (`Tuist.Tests.Coverage.detail/2`
  over its runs' rows), or nil. On a commit
  whose skipped tests were all carried forward, `carried_lines` lists the
  lines that count as covered through a skipped test alone (their count stays
  0: no run here executed them), and a file no run at the commit compiled is
  read from the run its lines were carried from.
  """
  def file_detail(project_id, sha, path, opts \\ []) do
    carried = carried_file(project_id, sha, path, opts)
    ids = run_ids(project_id, sha)

    case file_rows(project_id, ids, path) do
      [] when is_nil(carried) -> nil
      [] -> carried.source_run_ids |> unbuilt_rows(project_id, path) |> detail_with_carried(path, carried)
      rows -> detail_with_carried(rows, path, carried)
    end
  end

  @doc """
  The rows the given runs' latest reports hold for a product file, newest
  first: what `Tuist.Tests.Coverage.detail/2` merges. The runs are read in
  chunks, since each one binds a parameter twice.
  """
  def file_rows(_project_id, [], _path), do: []

  def file_rows(project_id, ids, path) do
    ids
    |> Coverage.id_chunks(div(900, 2))
    |> Enum.flat_map(fn chunk ->
      ClickHouseRepo.all(
        from(f in Coverage.report_files_for_runs(project_id, chunk),
          where: f.path == ^path and not f.is_test,
          order_by: [desc: f.inserted_at]
        )
      )
    end)
  end

  # Nothing at the commit executed a file it did not compile.
  defp unbuilt_rows(source_run_ids, project_id, path) do
    project_id
    |> file_rows(source_run_ids, path)
    |> Enum.map(&%{&1 | execution_counts: Enum.map(&1.execution_counts, fn _ -> 0 end), covered_lines: 0})
  end

  defp carried_file(project_id, sha, path, opts) do
    with false <- Keyword.get(opts, :measured, false),
         %{} = summary <- summary(project_id, sha),
         true <- carried?(summary),
         %Project{} = project <- Tuist.Projects.get_project_by_id(project_id) do
      Reported.file(project, sha, path)
    else
      _ -> nil
    end
  end

  defp detail_with_carried([], _path, _carried), do: nil
  defp detail_with_carried(rows, path, nil), do: Coverage.detail(path, rows)

  defp detail_with_carried(rows, path, carried) do
    detail = Coverage.detail(path, rows)
    carried_set = MapSet.new(carried.carried_lines)
    only_carried = for {line, 0} <- detail.lines, MapSet.member?(carried_set, line), do: line
    effective = Enum.map(detail.lines, fn {line, count} -> {line, if(line in only_carried, do: 1, else: count)} end)

    Map.merge(detail, %{
      carried_lines: only_carried,
      covered_lines: Enum.count(effective, fn {_line, count} -> count > 0 end),
      functions: Coverage.cover_functions(detail.functions, effective)
    })
  end
end
