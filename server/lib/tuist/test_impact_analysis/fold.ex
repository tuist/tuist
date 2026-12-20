defmodule Tuist.TestImpactAnalysis.Fold do
  @moduledoc """
  What a commit's fold (`Tuist.Tests.Coverage.Commits.recompute/3`) records
  for coverage-based test selection and coverage carry, from its clean,
  instrumented runs whose results are processed and whose evidence is still
  whole:

  - every such run records its content-addressed evidence
    (`Tuist.TestImpactAnalysis.TestEvidence.record/2`), oldest first, so a
    confirmation's status is the newest run's;
  - the full runs of each scope (repository, scheme, platform) make the
    commit a baseline of it (`Tuist.TestImpactAnalysis.Baseline`): a run
    that skipped tests, by filter or through its impact run, isn't full,
    since it doesn't say which tests exist.

  A run from a checkout with uncommitted changes records evidence like any
  other: a version is keyed by the blobs the run executed, its working
  tree's, so it matches wherever those contents come back, committed or not.
  Its confirmations sit at its checkout key (`Checkout.key/3`), so they only
  count where its uncommitted tracked files are the baseline's. It makes a
  baseline when its client sent its whole uncommitted list, which selection
  lays over later diffs (`Checkout.overlay/2`), as a CI job regenerating a
  lock file needs; runs at one commit with different working trees make
  different baselines. A dirty run of an older client, which didn't send the
  list, makes none and confirms at a key no baseline matches.

  The evidence expires two days after its report
  (`Tuist.Tests.Coverage.Evidence.retention_days/0`), so a run close to that
  age records nothing: a commit folded again days later keeps what it has.
  """
  import Ecto.Query

  alias Tuist.ClickHouseRepo
  alias Tuist.Projects.Project
  alias Tuist.Repo
  alias Tuist.TestImpactAnalysis.Baseline
  alias Tuist.TestImpactAnalysis.Checkout
  alias Tuist.TestImpactAnalysis.RunPolicy
  alias Tuist.TestImpactAnalysis.Storage
  alias Tuist.TestImpactAnalysis.TestEvidence
  alias Tuist.TestImpactAnalysis.TrackedFiles
  alias Tuist.Tests.Coverage
  alias Tuist.Tests.Coverage.Evidence
  alias Tuist.Tests.Coverage.Instrumentation
  alias Tuist.Tests.Test
  alias Tuist.Tests.TestCaseRun

  @retention_days 31
  @no_details %{platform: "", test_impact_run_id: nil, git_ref: "", shard_plan_id: nil}
  # How long before its evidence starts expiring a run stops being recorded.
  @evidence_margin_seconds 3_600

  @doc "Records the evidence and baselines of a commit's runs (`Tuist.Tests.Coverage.Commits.runs/2`)."
  def record(%Project{} = project, runs) do
    runs = Enum.filter(runs, &(Map.get(&1, :git_repository_id) not in [nil, 0] and fresh?(&1.ran_at)))
    processed = processed(project.id, Enum.map(runs, & &1.test_run_id))
    runs = Enum.filter(runs, &MapSet.member?(processed, &1.test_run_id))

    if runs != [] do
      uninstrumented = Instrumentation.uninstrumented_runs(project.id, runs)
      runs = Enum.reject(runs, &MapSet.member?(uninstrumented, &1.test_run_id))
      details = details(project.id, Enum.map(runs, & &1.test_run_id))
      runs = Enum.map(runs, &Map.merge(&1, Map.get(details, &1.test_run_id, @no_details)))
      runs = with_selection_skips(project.id, runs)
      whole = whole_evidence(project.id, runs)
      runs = Enum.filter(runs, &MapSet.member?(whole, &1.test_run_id))
      runs = with_checkouts(project, runs)

      TestEvidence.record(project, Enum.sort_by(runs, & &1.ran_at, NaiveDateTime))

      runs
      |> Enum.filter(&(Map.get(&1, :partial) == false and Map.get(&1, :checkout_state) != :unknown))
      |> Enum.group_by(&{scope(&1), &1.checkout_state})
      |> Enum.each(fn {{scope, _state}, scope_runs} -> insert_baseline(project, scope, scope_runs) end)

      Repo.delete_all(from(b in Baseline, where: b.project_id == ^project.id and b.expires_at <= ^DateTime.utc_now()))
    end

    :ok
  end

  # One row per scope and set of runs: the id is derived from them, so a fold
  # that repeats writes nothing, and a later full run adds a newer row. A new
  # row keeps what the run policy reads (`RunPolicy`): its measured files,
  # counted once here rather than at every decision, and whether a run
  # recorded test-level evidence.
  defp insert_baseline(project, scope, runs) do
    run_ids = runs |> Enum.map(& &1.test_run_id) |> Enum.sort()
    id = snapshot_id(["baseline", project.id | Tuple.to_list(scope)] ++ run_ids)

    if not Repo.exists?(from(b in Baseline, where: b.id == ^id)),
      do: insert_baseline(project, scope, runs, run_ids, id)
  end

  defp insert_baseline(project, {repository_id, commit_sha, scheme, platform}, runs, run_ids, id) do
    ran_at = runs |> Enum.map(&utc(&1.ran_at)) |> Enum.max(DateTime)
    # A later run of the commit that didn't record doesn't make the recording newer.
    recorded = Enum.filter(runs, &(Map.get(&1, :coverage_evidence_status) == "collected"))
    recorded_at = if recorded != [], do: recorded |> Enum.map(&utc(&1.ran_at)) |> Enum.max(DateTime)

    Repo.insert_all(
      Baseline,
      [
        %{
          id: id,
          project_id: project.id,
          repository_id: repository_id,
          commit_sha: commit_sha,
          scheme: scheme,
          platform: platform || "",
          git_branch: Map.get(List.first(runs), :git_branch) || "",
          test_run_ids: run_ids,
          dirty_impact_run_id: Map.get(List.first(runs), :dirty_impact_run_id),
          measured_files: RunPolicy.measured_files(project.id, run_ids),
          evidence_collected: recorded != [],
          recorded_at: recorded_at,
          ran_at: ran_at,
          expires_at: expires_at(ran_at),
          inserted_at: DateTime.truncate(DateTime.utc_now(), :second)
        }
      ],
      on_conflict: :nothing
    )
  end

  # Each run's checkout: a clean one confirms at its commit, its state "";
  # a dirty one whose impact run holds its whole uncommitted list confirms at
  # its checkout key and makes baselines of its working-tree state, keeping
  # that impact run; any other dirty one confirms at a key nothing matches,
  # its state `:unknown`.
  defp with_checkouts(project, runs) do
    dirty = Enum.filter(runs, &(Map.get(&1, :git_dirty) == true))

    checkouts =
      Storage.checkouts(project.id, for(run <- dirty, run.test_impact_run_id, uniq: true, do: run.test_impact_run_id))

    Enum.map(runs, fn run ->
      cond do
        Map.get(run, :git_dirty) != true ->
          Map.merge(run, %{checkout_state: "", dirty_impact_run_id: nil})

        match?(%{complete: true}, Map.get(checkouts, run.test_impact_run_id)) ->
          %{files: files, tracked_files: patterns, paths: paths} = Map.fetch!(checkouts, run.test_impact_run_id)
          matcher = TrackedFiles.matcher(project, patterns, paths)

          Map.merge(run, %{
            checkout_state: Checkout.state(files),
            checkout_key: Checkout.key(run.git_commit_sha, files, matcher),
            dirty_impact_run_id: run.test_impact_run_id
          })

        true ->
          Map.merge(run, %{checkout_state: :unknown, checkout_key: "#{run.git_commit_sha}~unknown"})
      end
    end)
  end

  defp scope(run), do: {run.git_repository_id, run.git_commit_sha, run.scheme || "", run.platform}

  # A run left out what its impact run skipped, whatever its coverage says:
  # Xcode clients report a run whose only skips are the single tests
  # selection removed in the test process as full, which would make it a
  # baseline without those tests. Such a run is partial, as Mix reports
  # it, and `selection_skips` says whether its decision skipped single tests.
  defp with_selection_skips(project_id, runs) do
    impact_run_ids = for run <- runs, run.test_impact_run_id, uniq: true, do: run.test_impact_run_id
    skips = Storage.skips(project_id, impact_run_ids)

    Enum.map(runs, fn run ->
      case Map.get(skips, run.test_impact_run_id) do
        nil -> run
        skipped -> Map.merge(run, %{partial: true, selection_skips: skipped})
      end
    end)
  end

  # The runs whose evidence is still whole. Evidence expires
  # `Evidence.retention_days/0` after its report was inserted (the
  # `coverage_files` time-to-live), deleted part by part as merges reach it,
  # so a run past that age may have lost any of it, and a snapshot built from
  # what's left would read its tests as without evidence or with fewer files.
  # A report's rows share one `inserted_at`, which the run's ledger row pins
  # (`coverage_reports.report_inserted_at`) and outlives the evidence, so a
  # run's oldest pinned report is read there; a run whose totals pin none counts
  # from when it ran. The margin covers a write's minutes and the clocks.
  defp whole_evidence(project_id, runs) do
    cutoff = DateTime.add(DateTime.utc_now(), @evidence_margin_seconds - Evidence.retention_days() * 86_400, :second)

    reported =
      for {id, %{report_inserted_at: [_ | _] = ats}} <- Coverage.reports(project_id, Enum.map(runs, & &1.test_run_id)),
          into: %{},
          do: {id, Enum.min(ats, DateTime)}

    for run <- runs,
        reported_at = Map.get(reported, run.test_run_id, run.ran_at),
        DateTime.after?(utc(reported_at), cutoff),
        into: MapSet.new(),
        do: run.test_run_id
  end

  # The runs whose results are processed: they have test case runs, written
  # after their evidence. A fold can run before, at the run's creation, and a
  # snapshot it wrote would hold none of the run's tests, while its id, derived
  # from the runs, would keep the fold after processing from writing another.
  defp processed(_project_id, []), do: MapSet.new()

  defp processed(project_id, run_ids) do
    run_ids
    |> Coverage.id_chunks(1)
    |> Enum.flat_map(fn ids ->
      ClickHouseRepo.all(
        from(r in TestCaseRun,
          where: r.project_id == ^project_id and r.test_run_id in ^ids,
          distinct: true,
          select: r.test_run_id
        )
      )
    end)
    |> MapSet.new()
  end

  defp details(_project_id, []), do: %{}

  defp details(project_id, run_ids) do
    platforms = project_id |> Coverage.reports(run_ids) |> Map.new(fn {id, report} -> {id, report.platform} end)

    tests =
      run_ids
      |> Coverage.id_chunks(1)
      |> Enum.flat_map(fn ids ->
        ClickHouseRepo.all(
          from(t in Test,
            where: t.project_id == ^project_id and t.id in ^ids,
            group_by: t.id,
            select:
              {t.id,
               %{
                 test_impact_run_id: fragment("toString(argMax(?, ?))", t.test_impact_run_id, t.inserted_at),
                 git_ref: fragment("argMax(?, ?)", t.git_ref, t.inserted_at),
                 shard_plan_id: fragment("toString(argMax(?, ?))", t.shard_plan_id, t.inserted_at)
               }}
          )
        )
      end)
      |> Map.new(fn {id, test} ->
        {id,
         %{
           test_impact_run_id: blank_nil(test.test_impact_run_id),
           git_ref: test.git_ref || "",
           shard_plan_id: blank_nil(test.shard_plan_id)
         }}
      end)

    Map.new(run_ids, fn id ->
      {id, Map.merge(@no_details, Map.put(Map.get(tests, id, %{}), :platform, Map.get(platforms, id, "")))}
    end)
  end

  defp blank_nil(value) when value in [nil, ""], do: nil
  defp blank_nil(value), do: value

  defp snapshot_id(parts) do
    <<a::binary-6, _::4, b::bits-12, _::2, c::bits-62, _::binary>> =
      :crypto.hash(:sha256, Enum.map_join(parts, <<0>>, &to_string/1))

    Ecto.UUID.load!(<<a::binary, 5::4, b::bits, 2::2, c::bits>>)
  end

  defp fresh?(ran_at), do: DateTime.after?(expires_at(ran_at), DateTime.utc_now())

  defp expires_at(ran_at), do: ran_at |> utc() |> DateTime.add(@retention_days * 86_400, :second)

  defp utc(%DateTime{} = at), do: at
  defp utc(%NaiveDateTime{} = at), do: DateTime.from_naive!(at, "Etc/UTC")
end
