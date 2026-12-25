defmodule Tuist.Tests.Coverage.Reported do
  @moduledoc """
  A commit's **reported** coverage: what its runs observed plus the coverage
  carried forward for the tests they skipped.

  A selective run measures less than the commit is covered by: the tests it
  skipped would have covered lines too. The skipped tests are those Tuist
  skipped: every test of a target selective testing skipped (the command
  event names it as a hit, a scheme skipped whole included) and the tests
  the runs' skip identifiers name (`--skip-test-targets`, `-skip-testing`),
  less what another run of their scheme executed at the commit, plus the
  tests the commit's impact runs skipped, as their stored decisions say
  (`Tuist.TestImpactAnalysis.Carry.skipped_tests/2`). A test quarantine
  skipped is outside the suite: the client doesn't report it, so it is
  neither carried nor a gap, and neither is one the commit's baseline
  reported without executing, such as a test disabled in code. A target's
  tests are the ones it executed in the commit's baseline (per scheme and
  platform, the checkpoint coverage-based test selection would decide from at
  the commit). What a caller's `-only-testing` left out was never Tuist's to
  skip: it is not carried, and the figure is a lower bound.

  Where each skipped test's coverage comes from, and its lines, are read
  from coverage-based test selection's content-addressed evidence
  (`Tuist.TestImpactAnalysis.Carry` over
  `Tuist.TestImpactAnalysis.TestEvidence`), never from the runs' per-test
  evidence rows, which expire after days. That coverage is carried forward
  only when it provably still applies:

  - the skipped test carries from the newest confirmation of one of its
    newest versions whose files all match the commit, however it was
    skipped;
  - the test passed in that run;
  - every file the test executed there, and every file its suite's setup
    executed, has the same blob at the commit, and so does every tracked file
    of the project (a file the repository's Git does not track, such as a
    submodule's, has no blob to compare and never counts);
  - the evidence holds lines, not only files, for every file that counts.

  A test of a target selective testing skipped by its hash is checked as
  any other: the hash says the target's inputs match the run that hit, not
  that they match the baseline's.

  A skipped test that fails any of these is a **gap**: nothing is carried for
  it and the figure is a lower bound, which `kind` says (`partial`), and
  `gap_reasons` says why (`Tuist.Tests.Coverage.GapReasons`). Files an
  ancestor measured that no run at the commit compiled keep their executable
  lines when their blob is unchanged, so a run that built half the project is
  compared over the whole of it; one whose blob changed is a gap too. One the
  ancestor covered more of than was carried is a gap as well, unless every
  test target that reaches it was skipped under the hash the ancestor ran it
  with: what ran outside any test, such as an app's launch, then counts.

  A pull request's push also reads what its earlier pushes measured
  (`Commits.earlier_pull_request_runs/4`), since no ancestor knows what the
  pull request itself changed: the tests of a target it changed, from a run
  that executed the target under the hash it was skipped with, and the files
  it added or changed, while their blobs are the same.

  Carried coverage always chains back to a run in which the test really
  executed: evidence rows exist only where tests ran, so an estimate is never
  carried from an estimate.
  """
  import Ecto.Query

  alias Tuist.ClickHouseRepo
  alias Tuist.GitHistory
  alias Tuist.IngestRepo
  alias Tuist.KeyValueStore
  alias Tuist.Projects.Project
  alias Tuist.Repo
  alias Tuist.TestImpactAnalysis.Baseline
  alias Tuist.TestImpactAnalysis.Baselines
  alias Tuist.TestImpactAnalysis.Carry
  alias Tuist.TestImpactAnalysis.Checkout
  alias Tuist.TestImpactAnalysis.Storage
  alias Tuist.TestImpactAnalysis.TestEvidence
  alias Tuist.TestImpactAnalysis.TrackedFiles
  alias Tuist.Tests.Coverage
  alias Tuist.Tests.Coverage.Commits
  alias Tuist.Tests.Coverage.Evidence
  alias Tuist.Tests.Coverage.ExcludedPaths
  alias Tuist.Tests.Coverage.GapReasons
  alias Tuist.Tests.Coverage.Instrumentation
  alias Tuist.Tests.Coverage.Xcode
  alias Tuist.Tests.Test
  alias Tuist.Tests.TestCase
  alias Tuist.Tests.TestCaseRun
  alias Tuist.Tests.TestCaseRunByTestRun
  alias Tuist.Tests.TestModuleRun

  # A lookup scoped to runs binds every run id as a query parameter too, so the
  # run ids are chunked first and each chunk is kept small enough that the ids
  # it is crossed with still have room. See `Coverage.id_chunks/2`.
  @run_id_chunk 200

  @cache_ttl to_timeout(minute: 5)

  @listing_read_paths 900

  @carry_timeout to_timeout(minute: 2)
  # Paths per ClickHouse read, each bound as part of one array parameter.
  @paths_chunk 500

  @doc """
  The commit's reported coverage, or nil when no run measured it.

  `kind` is `measured` when Tuist skipped nothing, `reported` when every
  skipped test was carried and no file is left out, and `partial` when gaps
  remain, including a scheme whose runs reused code they couldn't measure
  (`Tuist.Tests.Coverage.Instrumentation`).
  """
  def compute(%Project{} = project, sha, opts \\ []) do
    runs = Keyword.get_lazy(opts, :runs, fn -> Commits.runs(project.id, sha) end)
    clean = unmeasured_runs(project.id, sha)
    unmeasured = if runs == [], do: clean, else: []

    if runs == [] and unmeasured == [] do
      nil
    else
      excluded = Keyword.get_lazy(opts, :excluded, fn -> ExcludedPaths.pattern_for_project(project) end)
      run_ids = Enum.map(runs, & &1.test_run_id)
      observed = observed_files(project.id, run_ids, excluded)

      repository_id =
        case runs do
          [] -> unmeasured |> Enum.map(& &1.git_repository_id) |> Enum.max()
          _ -> runs |> Enum.map(& &1.git_repository_id) |> Enum.max()
        end

      schemes = runs |> Enum.map(& &1.scheme) |> Enum.uniq()
      # Where a run measured nothing its scheme still says what the commit set
      # out to cover, which is what an ancestor's files are read back over.
      covered_schemes = (schemes ++ Enum.map(unmeasured, & &1.scheme)) |> Enum.reject(&(&1 in [nil, ""])) |> Enum.uniq()

      # A scheme skipped whole measured nothing, and its run's hits are all
      # that say which targets it skipped.
      hits = selective_testing_hits(project.id, repository_id, Enum.uniq(run_ids ++ Enum.map(clean, & &1.test_run_id)))
      {hits, skips} = unexecuted(project.id, runs, hits, runs ++ clean)

      # The patterns the project configured at this commit, which its impact
      # runs sent from its checkout.
      {patterns, paths} = Storage.tracked_files(project.id, impact_run_ids(runs ++ clean))
      tracked = TrackedFiles.matcher(project, patterns, paths)

      context = %{
        project: project,
        repository_id: repository_id,
        sha: sha,
        tracked: tracked,
        tracked_digest: tracked_digest(project, runs ++ clean, tracked),
        scope_runs: runs ++ clean,
        hits: hits,
        earlier: earlier_runs(project.id, sha, runs ++ clean)
      }

      skipping = skipping(context, {runs, hits, skips, clean})
      skipping = %{skipping | gaps: skipping.gaps ++ uninstrumented(project.id, runs)}

      # A commit that skipped only disabled tests still left their targets'
      # code out of its build, so its files are completed like any other's.
      if skipping.skipped_none? and skipping.gaps == [] do
        result(observed, "measured", [], [], {0, []}, [])
      else
        context = Map.merge(context, skipping)
        carry(context, {run_ids, covered_schemes}, observed, excluded)
      end
    end
  end

  # Prebuilt code without coverage counters ran in a scheme no run of which
  # executed every test from sources: what its tests executed there is
  # unknown, so the figure is a lower bound.
  defp uninstrumented(project_id, runs) do
    if Instrumentation.incomplete_schemes(project_id, runs) == [], do: [], else: [:uninstrumented_code]
  end

  @doc """
  The repository the commit's runs reported, and the build system they used,
  for a commit no run measured. Nil and `""` when it has no clean run.
  """
  def repository_id(project_id, sha) do
    project_id |> unmeasured_runs(sha) |> Enum.map(& &1.git_repository_id) |> Enum.max(fn -> nil end)
  end

  def build_system(project_id, sha) do
    case unmeasured_runs(project_id, sha) do
      [run | _] -> run.build_system
      [] -> ""
    end
  end

  # The commit's runs, whether or not they measured
  # anything. A commit every scheme was skipped whole on has only these: no
  # coverage to fold, but proof that the test job ran, which is what separates
  # it from a pipeline that died before reaching the tests and must not have a
  # baseline carried into it. Which runs count is `Commits.clean_run_condition/0`.
  defp unmeasured_runs(project_id, sha) do
    ClickHouseRepo.all(
      from(t in Test.query(),
        where: t.project_id == ^project_id and t.git_commit_sha == ^sha,
        group_by: t.id,
        having: ^Commits.clean_run_condition(),
        select: %{
          test_run_id: t.id,
          scheme: fragment("argMax(?, ?)", t.scheme, t.inserted_at),
          build_system: fragment("any(?)", t.build_system),
          git_repository_id: fragment("argMax(?, ?)", t.git_repository_id, t.inserted_at),
          skip_test_identifiers: fragment("argMax(?, ?)", t.skip_test_identifiers, t.inserted_at),
          test_impact_run_id: fragment("toString(argMax(?, ?))", t.test_impact_run_id, t.inserted_at),
          git_dirty: fragment("argMax(?, ?)", t.git_dirty, t.inserted_at),
          pull_request_number: fragment("argMax(?, ?)", t.pull_request_number, t.inserted_at),
          ran_at: min(t.ran_at)
        }
      )
    )
  end

  # The runs of the pull request's earlier pushes that ran one of the
  # commit's schemes, newest first; none for a commit of no pull request.
  defp earlier_runs(project_id, sha, runs) do
    case runs |> Enum.map(&Map.get(&1, :pull_request_number)) |> Enum.find(&(is_integer(&1) and &1 > 0)) do
      nil ->
        []

      number ->
        schemes = MapSet.new(runs, & &1.scheme)
        before = runs |> Enum.map(& &1.ran_at) |> Enum.min(NaiveDateTime) |> DateTime.from_naive!("Etc/UTC")

        project_id
        |> Commits.earlier_pull_request_runs(number, sha, before)
        |> Enum.filter(&MapSet.member?(schemes, &1.scheme))
    end
  end

  defp carry(%{project: project, repository_id: repository_id, sha: sha} = skipping, runs, observed, excluded) do
    {run_ids, schemes} = runs
    %{skipped: skipped, gaps: run_gaps} = skipping

    context = %{
      project: project,
      repository_id: repository_id,
      sha: sha,
      tracked: skipping.tracked,
      tracked_digest: skipping.tracked_digest,
      observed: observed,
      blobs: run_blobs(project.id, run_ids),
      excluded: ExcludedPaths.compile(excluded),
      baseline: skipping.baseline,
      schemes: schemes,
      impact_run_ids: skipping.impact_run_ids,
      scope_runs: skipping.scope_runs,
      hits: skipping.hits,
      earlier: skipping.earlier
    }

    {units, reasons, plan} = carry_units(context, skipped)
    carried_tests = units |> Enum.flat_map(& &1.tests) |> Enum.uniq_by(& &1.test_case_id)
    carry = %{plan: plan, excluded: excluded}
    basis_runs = unbuilt_basis_runs(context, schemes)
    basis_run_ids = Enum.map(basis_runs || [], & &1.test_run_id)
    {observed, sources, basis_carried} = add_carried_lines(observed, context, {run_ids, basis_run_ids}, carry)

    {files, gap_files, file_reasons} = add_unbuilt_files(observed, context, basis_runs, basis_carried, carry)

    kept = MapSet.new(carried_tests, & &1.test_case_id)
    gaps = Enum.reject(skipped, &MapSet.member?(kept, &1.test_case_id))
    test_reasons = test_gap_reasons(context, gaps, reasons)

    kind = if gaps == [] and gap_files == 0 and run_gaps == [], do: "reported", else: "partial"
    shas = sources |> Enum.map(& &1.sha) |> Enum.uniq() |> Enum.sort()

    files
    |> result(kind, skipped, carried_tests, {gap_files, test_reasons ++ file_reasons ++ run_gaps}, shas)
    |> Map.put(
      :carry,
      Map.merge(carry, %{
        basis_run_ids: basis_run_ids,
        earlier_run_ids: earlier_run_ids(files, context),
        earlier_paths: for({path, %{from_earlier: true}} <- files, do: path)
      })
    )
  end

  # The earlier pushes' runs files were read from, newest first.
  defp earlier_run_ids(files, context) do
    used = for {_path, %{from_earlier: true, source_run_ids: ids}} <- files, id <- ids, into: MapSet.new(), do: id
    for run <- context.earlier, MapSet.member?(used, run.test_run_id), do: run.test_run_id
  end

  # The units carried, from snapshots (`Tuist.TestImpactAnalysis.Carry`), and
  # where their lines are read from (`Carry.plan/1`). The lines themselves
  # stay in ClickHouse: the fold reads only what they change in each file
  # (`add_carried_lines/4`), and a file's page reads that file's
  # (`carried_lines/3`).
  defp carry_units(context, skipped) do
    context =
      Map.merge(context, %{
        validity: &validity(context, &1),
        blobs_now: &blobs_now(context.repository_id, context.sha, &1),
        impact_runs: impact_runs(context),
        scopes: evidence_scopes(context)
      })

    {units, reasons} = Carry.units(context, skipped)
    {units, reasons, Carry.plan(units)}
  end

  # The commit's impact runs that decided against a baseline.
  defp impact_runs(context) do
    for id <- context.impact_run_ids,
        {:ok, %{baseline_run_ids: [_ | _]} = run} <- [Storage.get_run(context.project.id, id)],
        do: run
  end

  # The scopes whose evidence carries: the commit's runs' and its
  # baseline's, which may be of another platform when the scheme has none on
  # the runs' (`baseline/3`).
  defp evidence_scopes(context) do
    runs = context.scope_runs ++ context.baseline
    platforms = platforms(context.project.id, runs |> Enum.map(& &1.test_run_id) |> Enum.uniq())

    runs
    |> Enum.map(&TestEvidence.scope(&1.scheme || "", Map.get(platforms, &1.test_run_id, "")))
    |> Enum.uniq()
  end

  # Whether a commit's own tracked-file change leaves its skipped tests
  # carriable: only when its tracked files match some parent's. Every
  # ancestor's evidence predates such a change, so it is decided before any
  # of it is read. Only
  # an ancestor from before a change this commit undoes would still qualify,
  # which is not worth carrying for. A merge whose tracked files match one
  # parent's can still carry from that side. Without the listings, each
  # source is checked as usual. Committed files only: the runs' uncommitted
  # tracked files are compared with each confirmation's (`validity/2`).
  defp carriable?(%{repository_id: repository_id}) when repository_id in [nil, 0], do: true

  defp carriable?(context) do
    case GitHistory.parents(context.repository_id, context.sha) do
      [] -> true
      parents -> not Enum.all?(parents, &(commit_validity(context, &1) == :tracked_file_changed))
    end
  end

  # Why each skipped test that was not carried is a gap: the check its
  # evidence failed or, without evidence to check, what the ancestor runs
  # collected.
  defp test_gap_reasons(_context, [], _reasons), do: []

  defp test_gap_reasons(context, gaps, reasons) do
    {explained, unexplained} = Enum.split_with(gaps, &Map.has_key?(reasons, &1.test_case_id))
    Enum.map(explained, &Map.fetch!(reasons, &1.test_case_id)) ++ missing_evidence_reasons(context, unexplained)
  end

  defp missing_evidence_reasons(_context, []), do: []

  defp missing_evidence_reasons(%{repository_id: repository_id}, _tests) when repository_id in [nil, 0],
    do: [:no_ancestor]

  defp missing_evidence_reasons(context, tests) do
    source_runs = context.baseline
    collected = Enum.filter(source_runs, &(&1.coverage_evidence_status == "collected"))
    live = live_runs(context.project.id, Enum.map(collected, & &1.test_run_id))

    cond do
      source_runs == [] ->
        [expired_ancestor_reason(context)]

      collected == [] ->
        [:collection_off]

      live == [] ->
        [:evidence_expired]

      true ->
        project_id = context.project.id
        linked = linked_targets(project_id, tests |> Enum.map(& &1.module_name) |> Enum.uniq(), live)
        overlapped = overlapped_tests(project_id, Enum.map(tests, & &1.test_case_id), live)

        # A target whose tests all overlapped records no test evidence either,
        # so the overlap is told first.
        tests
        |> Enum.map(fn test ->
          cond do
            MapSet.member?(overlapped, test.test_case_id) -> :overlapped
            not MapSet.member?(linked, test.module_name) -> :not_linked
            true -> :no_evidence
          end
        end)
        |> Enum.uniq()
    end
  end

  # Why a commit without a baseline has no evidence: none of its
  # ancestors measured its schemes, or the nearest that did is past the test
  # maps' retention, collecting evidence or not.
  defp expired_ancestor_reason(context) do
    case Commits.nearest_measured_ancestor(context.project.id, context.repository_id, context.sha, context.schemes) do
      nil ->
        :no_ancestor

      {ancestor, _depth} ->
        runs = Commits.runs(context.project.id, ancestor)
        if Enum.any?(runs, &(&1.coverage_evidence_status == "collected")), do: :evidence_expired, else: :collection_off
    end
  end

  # The runs whose evidence carry can still read: those a baseline that
  # hasn't expired holds (`Tuist.TestImpactAnalysis.Baseline`).
  defp live_runs(_project_id, []), do: []

  defp live_runs(project_id, run_ids) do
    held =
      from(b in Baseline,
        where: b.project_id == ^project_id and b.expires_at > ^DateTime.utc_now(),
        where: fragment("? && ?::uuid[]", b.test_run_ids, ^Enum.map(run_ids, &Ecto.UUID.dump!/1)),
        select: b.test_run_ids
      )
      |> Repo.all()
      |> Enum.concat()
      |> MapSet.new()

    Enum.filter(run_ids, &MapSet.member?(held, &1))
  end

  # The tests some of the runs recorded only as overlapping another, so nothing
  # could be attributed to them.
  defp overlapped_tests(project_id, test_case_ids, run_ids) do
    test_case_ids = test_case_ids |> Enum.reject(&is_nil/1) |> Enum.uniq()

    for runs <- Enum.chunk_every(run_ids, @run_id_chunk),
        ids <- Enum.chunk_every(test_case_ids, @run_id_chunk),
        id <-
          ClickHouseRepo.all(
            from(r in TestCaseRun,
              where:
                r.project_id == ^project_id and r.test_case_id in ^ids and r.test_run_id in ^runs and
                  r.coverage_evidence == "overlapped",
              distinct: true,
              select: r.test_case_id
            )
          ),
        into: MapSet.new(),
        do: id
  end

  # The targets some of the runs recorded test-level evidence for, a test
  # that executed no repository file (`external`) included: it was observed
  # too. Read from what the test case runs recorded at ingestion
  # (`coverage_evidence`), which outlives the evidence rows themselves.
  defp linked_targets(project_id, modules, run_ids) do
    run_ids
    |> Enum.chunk_every(@run_id_chunk)
    |> Enum.flat_map(fn runs ->
      ClickHouseRepo.all(
        from(r in TestCaseRun,
          where:
            r.project_id == ^project_id and r.test_run_id in ^runs and r.module_name in ^modules and
              r.coverage_evidence in ["own", "external"],
          distinct: true,
          select: r.module_name
        )
      )
    end)
    |> MapSet.new()
  end

  # What the pages read (`files/3`, `file/4`) is the reported coverage
  # the commit's published version settled, cached against that version: on a
  # suite of thousands a compute costs about a second and a page reads it more
  # than once. The settings that change the answer without a new version are
  # part of the key.
  defp settled(project, sha, opts) do
    case Commits.summary(project.id, sha) do
      %{version: version} ->
        excluded = Keyword.get_lazy(opts, :excluded, fn -> ExcludedPaths.pattern_for_project(project) end)
        settings = :erlang.phash2({excluded, GitHistory.settings(project).tracked_file_globs})
        key = [:coverage_reported, project.id, sha, version, settings]

        KeyValueStore.get_or_update(key, [ttl: @cache_ttl, locking: false], fn ->
          compute(project, sha, Keyword.put(opts, :excluded, excluded))
        end)

      nil ->
        compute(project, sha, opts)
    end
  end

  @doc """
  The commit's files with their reported line totals and targets, by path, as
  `Tuist.Tests.Coverage.Commits.merged_files/3` lists the measured ones: what
  the comparison reads when the commit's reported coverage is exact, so its
  targets and files compare as a full run's would. A file only an ancestor
  compiled takes its targets from there. Nil when the commit's reported
  coverage is not exact.
  """
  def files(%Project{} = project, sha, opts \\ []) do
    case settled(project, sha, opts) do
      %{kind: "reported", files: files} ->
        files
        |> Enum.map(fn {path, file} ->
          Map.merge(
            %{path: path, targets: Map.get(file, :targets, [])},
            Map.take(file, [:git_blob_id, :covered_lines, :executable_lines])
          )
        end)
        |> Enum.sort_by(& &1.path)

      _ ->
        nil
    end
  end

  @doc """
  One file of a commit whose skipped tests were all carried forward: the
  lines carried into it (those no run at the commit covered itself), and,
  for a file no run at the commit compiled, the runs its executable lines are
  read from and whether they are the nearest measured ancestor's
  (`from_basis`). Nil when the commit's reported coverage is not exact or the file
  is not part of it.

  It reads the carry plan the commit's published version stored
  (`store_carry/4`), so it neither folds the commit again nor depends on the
  test evidence versions the plan was made from, which a later run can
  prune. A commit folded before plans were stored is computed as before.
  """
  def file(%Project{} = project, sha, path, opts \\ []) do
    case stored_carry(project.id, sha) do
      nil -> computed_file(project, sha, path, opts)
      carry -> stored_file(project, sha, path, carry)
    end
  end

  @doc """
  `file/4` for each of `paths` that has an answer, by path, in one read of
  the carry plan instead of one per file.
  """
  def files_at(%Project{} = project, sha, paths) do
    case stored_carry(project.id, sha) do
      nil -> computed_files(project, sha, paths)
      carry -> stored_files(project, sha, paths, carry)
    end
  end

  @doc """
  Stores the carry plan of a commit's published reported coverage
  (`compute/3`'s `carry`) under the version `version` of its
  `coverage_commits` row, for `file/4`. Only an exact figure's plan is
  stored: a file is read with what was carried into it only then.
  """
  def store_carry(project_id, sha, version, %{plan: plan, excluded: excluded} = carry) do
    # The groups' sets and file sets travel flat, each prefixed with its
    # group's rank, and are regrouped by rank.
    ranked = Enum.with_index(plan)

    {sets, sets_params} =
      Storage.joined_param(
        "sets",
        for({group, rank} <- ranked, {epoch, set} <- group.sets, do: "#{rank}:#{epoch}:#{set}")
      )

    {filesets, filesets_params} =
      Storage.joined_param("filesets", for({group, rank} <- ranked, fileset <- group.filesets, do: "#{rank}:#{fileset}"))

    {earlier_paths, earlier_paths_params} = Storage.strings_param("earlier_paths", Map.get(carry, :earlier_paths, []))

    Storage.query!(
      """
      INSERT INTO coverage_commit_carry
        (project_id, git_commit_sha, commit_version, excluded, basis_run_ids, earlier_run_ids, earlier_paths,
          source_run_ids, sets, filesets, inserted_at)
      SELECT {project_id:Int64}, {sha:String}, {version:Int64}, {excluded:String}, {basis_run_ids:Array(String)},
        {earlier_run_ids:Array(String)}, #{earlier_paths}, {source_run_ids:Array(String)},
        arrayMap(r -> arrayMap(x -> (toDate(splitByChar(':', x)[2]), toUInt64(splitByChar(':', x)[3])),
          arrayFilter(x -> toUInt64(splitByChar(':', x)[1]) = r, s)), range(length({source_run_ids:Array(String)}))),
        arrayMap(r -> arrayMap(x -> toUInt64(splitByChar(':', x)[2]),
          arrayFilter(x -> toUInt64(splitByChar(':', x)[1]) = r, f)), range(length({source_run_ids:Array(String)}))),
        now64(6)
      FROM (SELECT #{sets} AS s, #{filesets} AS f)
      """,
      sets_params
      |> Map.merge(filesets_params)
      |> Map.merge(earlier_paths_params)
      |> Map.merge(%{
        project_id: project_id,
        sha: sha,
        version: version,
        excluded: excluded || "",
        basis_run_ids: Map.get(carry, :basis_run_ids, []),
        earlier_run_ids: Map.get(carry, :earlier_run_ids, []),
        source_run_ids: Enum.map(plan, &(&1.source.run_id || ""))
      })
    )

    :ok
  end

  # The carry plan the commit's published version stored, when its figure is
  # exact.
  defp stored_carry(project_id, sha) do
    with %{reported_kind: "reported", version: version} = summary <- Commits.summary(project_id, sha),
         [[excluded, basis_run_ids, earlier_run_ids, earlier_paths, source_run_ids, sets, filesets]] <-
           """
           SELECT excluded, basis_run_ids, earlier_run_ids, earlier_paths, source_run_ids,
             arrayMap(g -> arrayMap(t -> concat(toString(tupleElement(t, 1)), ':', toString(tupleElement(t, 2))), g), sets),
             filesets
           FROM coverage_commit_carry
           WHERE project_id = {project_id:Int64} AND git_commit_sha = {sha:String} AND commit_version = {version:Int64}
           LIMIT 1
           """
           |> IngestRepo.query!(%{project_id: project_id, sha: sha, version: version})
           |> Map.fetch!(:rows) do
      plan =
        [source_run_ids, sets, filesets]
        |> Enum.zip()
        |> Enum.map(fn {run_id, group_sets, group_filesets} ->
          %{
            sets:
              Enum.map(group_sets, fn set ->
                [epoch, id] = String.split(set, ":")
                {Date.from_iso8601!(epoch), String.to_integer(id)}
              end),
            filesets: group_filesets,
            source: %{run_id: if(run_id == "", do: nil, else: run_id)}
          }
        end)

      %{
        version: version,
        repository_id: Map.get(summary, :git_repository_id),
        plan: plan,
        excluded: if(excluded == "", do: nil, else: excluded),
        basis_run_ids: basis_run_ids,
        earlier_run_ids: earlier_run_ids,
        earlier_paths: MapSet.new(earlier_paths)
      }
    else
      _ -> nil
    end
  end

  defp stored_file(project, sha, path, carry) do
    key = [:coverage_stored_carry_file, project.id, sha, path, carry.version]

    KeyValueStore.get_or_update(key, [ttl: @cache_ttl, locking: false], fn ->
      project |> stored_files(sha, [path], carry) |> Map.get(path)
    end)
  end

  # `files_at/3` from a stored plan: each file's carried lines, and the runs
  # a file no run at the commit compiled is read from, decided as `compute/3`
  # decides it (`add_carried_lines/4`, then `add_unbuilt_files/4`) for these
  # files.
  defp stored_files(project, sha, paths, carry) do
    excluded = carry.excluded && ExcludedPaths.compile(carry.excluded)

    paths = paths |> Enum.uniq() |> Enum.reject(&(excluded && ExcludedPaths.excluded?(excluded, &1)))
    carried = stored_carried_lines(project.id, carry, paths)
    nearest_runs = for {path, {_lines, run}} when is_binary(run) <- carried, into: %{}, do: {path, run}
    sources = unbuilt_sources(project.id, sha, paths, carry, nearest_runs)

    Map.new(paths, fn path ->
      {lines, _run} = Map.get(carried, path, {[], nil})
      {source_run_ids, from} = Map.get(sources, path, {[], nil})

      {path,
       %{
         carried_lines: lines,
         source_run_ids: source_run_ids,
         from_basis: from in [:basis, :earlier],
         from_earlier: from == :earlier
       }}
    end)
  end

  # The files' carried lines, each with the run of the nearest group that
  # carried any.
  defp stored_carried_lines(_project_id, %{plan: []}, _paths), do: %{}
  defp stored_carried_lines(_project_id, _carry, []), do: %{}

  defp stored_carried_lines(project_id, carry, paths) do
    {carried, params} = Carry.lines_sql(project_id, carry.plan, paths: paths, excluded: carry.excluded)

    """
    SELECT path, argMin(source_run, rank), arraySort(arrayDistinct(groupArrayArray(lines))) FROM (#{carried}) GROUP BY path
    """
    |> Storage.query!(params, repo: ClickHouseRepo, timeout: @carry_timeout)
    |> Map.fetch!(:rows)
    |> Map.new(fn [path, run, lines] -> {path, {lines, if(run == "", do: nil, else: run)}} end)
  end

  # A file the basis runs counted is kept from them when its blob is the
  # same at the commit, and dropped when it changed or is gone; with no
  # listing to tell, or when they didn't count it, a file only carried lines
  # reach is read from the nearest source run that reported it. One the basis
  # doesn't keep is first looked for in the earlier pushes' runs the fold read
  # files from (`with_earlier_files/4`). Returns the
  # runs and whether they are the basis's (`:basis`) or an earlier push's
  # (`:earlier`), by path, for the files that have any.
  defp unbuilt_sources(project_id, sha, paths, carry, nearest_runs) do
    basis_blobs = basis_blobs(project_id, carry.basis_run_ids, paths)

    listed? =
      basis_blobs != %{} and carry.repository_id not in [nil, 0] and
        GitHistory.listing_complete?(carry.repository_id, sha)

    {in_basis, rest} = if listed?, do: Enum.split_with(paths, &Map.has_key?(basis_blobs, &1)), else: {[], paths}
    now = if in_basis == [], do: %{}, else: GitHistory.blobs_at(carry.repository_id, sha, in_basis)

    kept =
      for path <- in_basis,
          basis_blobs[path] not in [nil, ""] and now[path] == basis_blobs[path],
          not MapSet.member?(carry.earlier_paths, path),
          into: %{} do
        {path, {carry.basis_run_ids, :basis}}
      end

    nearest =
      for {run, paths} <- nearest_runs |> Map.take(rest) |> Enum.group_by(&elem(&1, 1), &elem(&1, 0)),
          path <- product_paths(project_id, run, paths),
          into: %{},
          do: {path, {[run], nil}}

    kept |> Map.merge(nearest) |> Map.merge(earlier_sources(project_id, sha, paths -- Map.keys(kept), carry))
  end

  defp earlier_sources(_project_id, _sha, _paths, %{earlier_run_ids: []}), do: %{}
  defp earlier_sources(_project_id, _sha, [], _carry), do: %{}

  defp earlier_sources(project_id, sha, paths, carry) do
    observed = project_id |> Commits.run_ids(sha) |> then(&product_paths_of_runs(project_id, &1, paths))
    blobs = GitHistory.blobs_at(carry.repository_id, sha, paths -- observed)

    for %{path: path, run: run} <- newest_reports(project_id, Enum.map(carry.earlier_run_ids, &%{test_run_id: &1}), blobs),
        into: %{},
        do: {path, {[run.test_run_id], :earlier}}
  end

  defp basis_blobs(_project_id, [], _paths), do: %{}

  defp basis_blobs(project_id, basis_run_ids, paths) do
    for chunk <- Enum.chunk_every(paths, @paths_chunk),
        {path, blob} <-
          ClickHouseRepo.all(
            from(f in subquery(Coverage.merged_files_query_for_runs(project_id, basis_run_ids, nil)),
              where: f.path in ^chunk,
              select: {f.path, f.git_blob_id}
            )
          ),
        into: %{},
        do: {path, blob}
  end

  # The files among `paths` the run's report holds as product code.
  defp product_paths(project_id, run_id, paths), do: product_paths_of_runs(project_id, [run_id], paths)

  defp product_paths_of_runs(_project_id, [], _paths), do: []

  defp product_paths_of_runs(project_id, run_ids, paths) do
    paths
    |> Enum.chunk_every(@paths_chunk)
    |> Enum.flat_map(fn chunk ->
      ClickHouseRepo.all(
        from(f in Coverage.report_files_for_runs(project_id, run_ids),
          where: f.path in ^chunk and not f.is_test,
          distinct: true,
          select: f.path
        )
      )
    end)
  end

  # `files_at/3` of a commit folded before plans were stored.
  defp computed_files(project, sha, paths) do
    case settled(project, sha, []) do
      %{kind: "reported", files: files} = reported ->
        files = Map.take(files, paths)
        lines = carried_lines(project, reported, Map.keys(files))

        Map.new(files, fn {path, file} ->
          {path,
           %{
             carried_lines: lines |> Map.get(path, []) |> Evidence.range_lines(),
             source_run_ids: Map.get(file, :source_run_ids, []),
             from_basis: Map.get(file, :from_basis, false),
             from_earlier: Map.get(file, :from_earlier, false)
           }}
        end)

      _ ->
        %{}
    end
  end

  defp computed_file(project, sha, path, opts) do
    case settled(project, sha, opts) do
      %{kind: "reported", files: %{^path => file}} = reported ->
        # Cached like the figure: a page reads the file more than once.
        key = [:coverage_carried_lines, project.id, sha, path, :erlang.phash2(reported.carry, 4_294_967_296)]

        ranges =
          KeyValueStore.get_or_update(key, [ttl: @cache_ttl, locking: false], fn ->
            project |> carried_lines(reported, [path]) |> Map.get(path, [])
          end)

        %{
          carried_lines: Evidence.range_lines(ranges),
          source_run_ids: Map.get(file, :source_run_ids, []),
          from_basis: Map.get(file, :from_basis, false),
          from_earlier: Map.get(file, :from_earlier, false)
        }

      _ ->
        nil
    end
  end

  defp result(files, kind, skipped, carried_tests, {gap_files, gap_reasons}, shas) do
    %{
      files: files,
      carry: nil,
      kind: kind,
      covered_lines: files |> Map.values() |> Enum.map(& &1.covered_lines) |> Enum.sum(),
      executable_lines: files |> Map.values() |> Enum.map(& &1.executable_lines) |> Enum.sum(),
      skipped_tests_count: length(skipped),
      carried_tests_count: length(carried_tests),
      gap_files_count: gap_files,
      gap_reasons: GapReasons.encode(gap_reasons),
      carried_from: shas
    }
  end

  # The files the commit's runs measured, by path, as the commit's own totals
  # count them, with their targets: the pages list them from here
  # (`files/3`) without merging the runs' rows again.
  defp observed_files(project_id, run_ids, excluded) do
    from(f in subquery(Coverage.merged_files_query_for_runs(project_id, run_ids, excluded)),
      select:
        {f.path,
         %{
           git_blob_id: f.git_blob_id,
           targets: f.targets,
           covered_lines: f.covered_lines,
           executable_lines: f.executable_lines
         }}
    )
    |> ClickHouseRepo.all()
    |> Map.new()
  end

  # The blob of every file the commit's runs reported, test code included.
  defp run_blobs(project_id, run_ids) do
    from(f in Coverage.report_files_for_runs(project_id, run_ids),
      where: f.git_blob_id != "",
      group_by: f.path,
      select: {f.path, fragment("argMax(?, ?)", f.git_blob_id, f.inserted_at)}
    )
    |> ClickHouseRepo.all()
    |> Map.new()
  end

  # What Tuist skipped at the commit: every test of a target selective testing
  # hit, the tests the runs' skip identifiers name, and the tests their
  # coverage-based test selection skipped. A target's tests are those it ran
  # at the commit's baseline while its test files are unchanged.
  defp skipping(context, {runs, _hits, _skips, clean} = all) do
    selected = if caller_selected?(runs), do: [:caller_selected_tests], else: []
    impact_run_ids = impact_run_ids(runs ++ clean)
    impact_skipped = Enum.flat_map(impact_run_ids, &impact_skipped(context, &1))
    skipping = tuist_skipped(context, all, impact_skipped)
    Map.merge(skipping, %{gaps: skipping.gaps ++ selected, impact_run_ids: impact_run_ids})
  end

  # What the run's stored decision skipped, read from its bitmaps without
  # listing the baseline's tests. A run without a stored decision skipped
  # nothing carry can name.
  defp impact_skipped(%{project: project}, run_id), do: Carry.skipped_tests(project.id, run_id) || []

  # The uncommitted tracked files the commit's runs had, as the digest their
  # confirmations sit at (`Checkout.tracked_digest/2`): "" when every run was
  # clean or none of their uncommitted files is tracked. Runs that disagree,
  # or a dirty run whose client didn't send its whole uncommitted list, match
  # no confirmation but a clean one's, so nothing carries across them.
  defp tracked_digest(project, runs, tracked) do
    dirty = Enum.filter(runs, &(Map.get(&1, :git_dirty) == true))

    if dirty == [] do
      ""
    else
      checkouts = Storage.checkouts(project.id, impact_run_ids(dirty))

      digests =
        Enum.map(dirty, fn run ->
          case Map.get(checkouts, Map.get(run, :test_impact_run_id)) do
            %{complete: true, files: files} -> Checkout.tracked_digest(files, tracked)
            _ -> "unknown"
          end
        end)

      case Enum.uniq(digests) do
        [digest] when digest != "unknown" -> digest
        _ -> "mixed"
      end
    end
  end

  # The runs' impact runs. The tests they skipped in the modules they decided
  # are left out by the client without naming them, so only the impact run
  # says which.
  defp impact_run_ids(runs) do
    runs |> Enum.map(&Map.get(&1, :test_impact_run_id)) |> Enum.reject(&(&1 in [nil, ""])) |> Enum.uniq()
  end

  defp tuist_skipped(_context, {_runs, [], [], _clean}, []),
    do: %{skipped: [], gaps: [], baseline: [], skipped_none?: true}

  # A commit that changes a tracked file carries nothing.
  defp tuist_skipped(%{repository_id: repository_id, sha: sha} = context, runs, impact_skipped) do
    if carriable?(context),
      do: skipped_tests(context, repository_id, sha, runs, impact_skipped),
      else: %{skipped: [], gaps: [:tracked_file_changed], baseline: [], skipped_none?: false}
  end

  defp skipped_tests(_context, repository_id, _sha, _runs, _impact_skipped) when repository_id in [nil, 0],
    do: %{skipped: [], gaps: [:no_ancestor], baseline: [], skipped_none?: false}

  defp skipped_tests(%{project: project} = context, repository_id, sha, {runs, hits, skips, clean}, impact_skipped) do
    # An identifier naming a test needs no target's tests to resolve it.
    {named, by_target} = Enum.split_with(skips, &match?([_module, _suite, _name], &1))
    modules = Enum.uniq(Enum.map(hits, & &1.name) ++ Enum.map(by_target, &hd/1))
    baseline = baseline(project, sha, runs ++ clean)
    schemes = Map.new(runs ++ clean, &{&1.test_run_id, &1.scheme})
    skipped_in = Enum.group_by(hits, & &1.name, &schemes[&1.test_run_id])
    hashes = Map.new(hits, &{&1.name, &1.hash})

    {listed, list_gaps} =
      baseline_lists(project.id, {repository_id, sha}, baseline, {modules, skipped_in, hashes})

    unlisted = for {module, reason} <- list_gaps, reason != nil, is_map_key(hashes, module), do: module
    earlier = earlier_inventory(context, unlisted, skipped_in, hashes)
    inventory = project.id |> inventory(listed) |> Map.merge(earlier)

    candidates =
      Enum.flat_map(hits, &Map.get(inventory, &1.name, [])) ++
        Enum.flat_map(by_target, fn identifier ->
          inventory |> Map.get(hd(identifier), []) |> Enum.filter(&named?(&1, identifier))
        end) ++ named_tests(project.id, named) ++ impact_skipped

    ran = ran(project.id, Enum.map(runs, & &1.test_run_id))
    skipped = candidates |> Enum.uniq_by(& &1.test_case_id) |> Enum.reject(&MapSet.member?(ran, &1.test_case_id))
    disabled = if skipped == [], do: MapSet.new(), else: disabled(project.id, Enum.map(baseline, & &1.test_run_id))
    # The pull request may have enabled a test the baseline had disabled.
    disabled =
      MapSet.difference(disabled, for({_module, tests} <- earlier, t <- tests, into: MapSet.new(), do: t.test_case_id))

    # A hit target `baseline_lists/4` found without tests leaves no gap.
    unlisted =
      Enum.reject(hits, &(Map.has_key?(inventory, &1.name) or match?({:ok, nil}, Map.fetch(list_gaps, &1.name))))

    %{
      skipped: Enum.reject(skipped, &MapSet.member?(disabled, &1.test_case_id)),
      gaps: unlisted |> Enum.map(&Map.get(list_gaps, &1.name, :target_without_history)) |> Enum.uniq(),
      baseline: baseline,
      skipped_none?: skipped == []
    }
  end

  # The tests of the skipped targets the baseline can't list, by target, from
  # the pull request's newest earlier run that built the target under the
  # hash it was skipped with: the hash covers the target's test files, so it
  # holds the same tests. They are those the run executed and those its
  # coverage-based test selection skipped; a run whose caller left out some of
  # the target's tests, or whose decision isn't stored, can't tell them all.
  # A run that executed none of them has to say so (`ran_none?/3`).
  defp earlier_inventory(%{earlier: []}, _modules, _skipped_in, _hashes), do: %{}
  defp earlier_inventory(_context, [], _skipped_in, _hashes), do: %{}

  defp earlier_inventory(%{project: project, earlier: runs}, modules, skipped_in, hashes) do
    run_ids = Enum.map(runs, & &1.test_run_id)
    executed = project.id |> run_modules(run_ids, modules) |> MapSet.new()
    passed = passed_runs(project.id, run_ids)
    by_id = Map.new(runs, &{&1.test_run_id, &1})

    built =
      for %{hit: hit} = target <- Xcode.selective_testing_hashes(project.id, run_ids),
          hit not in ["local", "remote"] and target.hash == hashes[target.name],
          MapSet.member?(executed, {target.test_run_id, target.name}) or
            ran_none?(by_id[target.test_run_id], target.name, passed),
          into: MapSet.new(),
          do: {target.test_run_id, target.name}

    for module <- modules,
        {run, skipped} <- [Enum.find_value(runs, &whole_run(project.id, &1, module, built, skipped_in))],
        into: %{} do
      ran = ran(project.id, [run.test_run_id])
      tests = Enum.filter(run_tests(project.id, run.test_run_id, [module]), &MapSet.member?(ran, &1.test_case_id))
      {module, Enum.uniq_by(tests ++ Enum.filter(skipped, &(&1.module_name == module)), & &1.test_case_id)}
    end
  end

  # Whether a run that built a target and recorded no test of it had none to
  # run: it passed, since a bundle that crashed at launch records none either,
  # and its caller didn't leave the target out.
  defp ran_none?(run, module, passed) do
    MapSet.member?(passed, run.test_run_id) and run.only_test_identifiers == [] and
      module not in named_targets(run.skip_test_identifiers)
  end

  # The run with the tests its selection skipped, when it says every test of
  # the target.
  defp whole_run(project_id, run, module, built, skipped_in) do
    named = named_targets(run.only_test_identifiers ++ run.skip_test_identifiers)

    if MapSet.member?(built, {run.test_run_id, module}) and run.scheme in Map.get(skipped_in, module, []) and
         module not in named do
      skipped =
        if run.test_impact_run_id in [nil, ""], do: [], else: Carry.skipped_tests(project_id, run.test_impact_run_id)

      skipped && {run, skipped}
    end
  end

  # The commit's baseline: for each scheme and platform its runs ran (a run
  # without a scheme, as Mix's usually are, has the empty one, which any
  # baseline matches, as a selection request without one does), the
  # baseline coverage-based test selection would decide from at this
  # commit (`Baselines.resolve/3`, the nearest ancestor with a live
  # baseline of the scope), with the runs it holds, each with its
  # `depth`. A baseline of the runs' platform is
  # preferred and any platform's taken otherwise: the lines a test covered
  # on another platform are only counted where the commit's runs compiled
  # them as executable. Read once per fold, it is the only history the
  # carry reads: which tests a skipped target holds, the checkpoint a
  # skipped test carries from, and why a test has nothing to carry.
  defp baseline(project, sha, runs) do
    platforms = platforms(project.id, Enum.map(runs, & &1.test_run_id))

    runs
    |> Enum.map(&{&1.scheme || "", Map.get(platforms, &1.test_run_id, "")})
    |> Enum.uniq()
    |> Enum.flat_map(fn {scheme, platform} -> baseline_runs(project, sha, scheme, platform) end)
    |> Enum.uniq_by(& &1.test_run_id)
  end

  defp baseline_runs(project, sha, scheme, platform) do
    scope = %{commit_sha: sha, scheme: scheme}

    with {:error, _reason} <- Baselines.resolve(project, Map.put(scope, :platform, platform), ancestors_only: true),
         {:error, _reason} <- Baselines.resolve(project, Map.put(scope, :platform, :any), ancestors_only: true) do
      []
    else
      {:ok, %{record: record, distance: depth}} ->
        held = MapSet.new(record.test_run_ids)

        project.id
        |> Commits.runs(record.commit_sha)
        |> Enum.filter(&MapSet.member?(held, &1.test_run_id))
        |> Enum.map(&Map.put(&1, :depth, depth))
    end
  end

  # The platform each run's coverage recorded, "" for none.
  defp platforms(_project_id, []), do: %{}

  defp platforms(project_id, run_ids) do
    project_id
    |> Coverage.reports(run_ids)
    |> Map.new(fn {id, report} -> {id, report.platform} end)
  end

  # The baseline run each skipped target's tests are taken from, and why the
  # others have none. The tests a target held at the baseline still hold
  # unless one of its test files changed since, or a file was added beside
  # them; without both commits' listings that can't be told, and they are
  # taken as they were. A target without tests (`empty_targets/5`) has none
  # to list and no reason either (`nil`).
  defp baseline_lists(_project_id, _commit, _baseline, {[], _skipped_in, _hashes}), do: {%{}, %{}}

  defp baseline_lists(_project_id, _commit, [], {modules, _skipped_in, _hashes}),
    do: {%{}, Map.new(modules, &{&1, :no_ancestor})}

  defp baseline_lists(project_id, {repository_id, sha}, baseline, {modules, skipped_in, hashes}) do
    by_id = Map.new(baseline, &{&1.test_run_id, &1})

    # A target in several schemes is taken from the scheme that skipped it.
    executed =
      project_id
      |> run_modules(Map.keys(by_id), modules)
      |> Enum.group_by(&elem(&1, 1), &elem(&1, 0))
      |> Map.new(fn {module, run_ids} ->
        {module, Enum.find(run_ids, hd(run_ids), &(by_id[&1].scheme in Map.get(skipped_in, module, [])))}
      end)

    test_files = test_files(project_id, Map.values(executed), modules)

    # Only the test files' directories are read, not the whole listings.
    changes =
      executed
      |> Enum.group_by(fn {_module, run_id} -> by_id[run_id].git_commit_sha end, fn {module, run_id} ->
        test_files |> Map.get({run_id, module}, []) |> Enum.map(&Path.dirname/1)
      end)
      |> Map.new(fn {from_sha, directories} ->
        {from_sha, changes(repository_id, from_sha, sha, directories |> Enum.concat() |> Enum.uniq())}
      end)

    empty = empty_targets(project_id, by_id, Enum.reject(modules, &Map.has_key?(executed, &1)), skipped_in, hashes)

    Enum.reduce(modules, {%{}, %{}}, fn module, {listed, gaps} ->
      case executed[module] do
        nil ->
          if MapSet.member?(empty, module),
            do: {listed, Map.put(gaps, module, nil)},
            else: {listed, Map.put(gaps, module, :target_without_history)}

        run_id ->
          if changed_tests?(Map.get(test_files, {run_id, module}, []), changes[by_id[run_id].git_commit_sha]),
            do: {listed, Map.put(gaps, module, :test_list_changed)},
            else: {Map.put(listed, module, run_id), gaps}
      end
    end)
  end

  # The skipped targets that hold no tests: a baseline run of a scheme that
  # skipped one built it under the hash it was skipped with, recorded no
  # tests of it and passed. A run that failed may have crashed launching the
  # target's bundle before any test ran, so only a passed run tells an empty
  # target from one whose tests never reported.
  defp empty_targets(_project_id, _by_id, [], _skipped_in, _hashes), do: MapSet.new()

  defp empty_targets(project_id, by_id, modules, skipped_in, hashes) do
    modules = MapSet.new(modules)

    project_id
    |> Xcode.selective_testing_hashes(project_id |> passed_runs(Map.keys(by_id)) |> MapSet.to_list())
    |> Enum.filter(fn %{test_run_id: run_id, name: name, hash: hash, hit: hit} ->
      MapSet.member?(modules, name) and hit not in ["local", "remote"] and hash == hashes[name] and
        by_id[run_id].scheme in Map.get(skipped_in, name, [])
    end)
    |> MapSet.new(& &1.name)
  end

  defp passed_runs(project_id, run_ids) do
    for ids <- Enum.chunk_every(run_ids, @run_id_chunk),
        id <-
          ClickHouseRepo.all(
            from(t in Test.query(),
              where: t.project_id == ^project_id and t.id in ^ids,
              group_by: t.id,
              having: fragment("argMax(?, ?)", t.status, t.inserted_at) == "success",
              select: t.id
            )
          ),
        into: MapSet.new(),
        do: id
  end

  # The test files each of the given runs compiled into the given targets'
  # test bundles.
  defp test_files(_project_id, [], _modules), do: %{}

  defp test_files(project_id, run_ids, modules) do
    modules = MapSet.new(modules)

    from(f in Coverage.report_files_for_runs(project_id, Enum.uniq(run_ids), lines: false),
      where: f.is_test,
      distinct: true,
      select: {fragment("toString(?)", f.test_run_id), f.path, f.targets}
    )
    |> ClickHouseRepo.all()
    |> Enum.flat_map(fn {run_id, path, targets} ->
      for target <- targets, module = Path.rootname(target), MapSet.member?(modules, module), do: {{run_id, module}, path}
    end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  # The paths in the given directories that changed or were added between
  # two commits, or `:unknown` without both commits' complete listings.
  defp changes(_repository_id, _from_sha, _to_sha, []), do: %{changed: MapSet.new(), added: MapSet.new()}

  defp changes(repository_id, from_sha, to_sha, directories) do
    case GitHistory.changed_files(repository_id, from_sha, to_sha, directories: directories) do
      :unknown ->
        :unknown

      files ->
        {added, changed} = Enum.split_with(files, &is_nil(&1.from))
        %{changed: MapSet.new(changed, & &1.path), added: MapSet.new(added, & &1.path)}
    end
  end

  defp changed_tests?(_files, :unknown), do: false
  defp changed_tests?([], _changes), do: false

  defp changed_tests?(files, %{changed: changed, added: added}) do
    directories = MapSet.new(files, &Path.dirname/1)
    Enum.any?(files, &MapSet.member?(changed, &1)) or Enum.any?(added, &MapSet.member?(directories, Path.dirname(&1)))
  end

  # The tests identifiers name by target, suite and test, with or without the
  # parentheses of an XCTest method.
  defp named_tests(_project_id, []), do: []

  defp named_tests(project_id, identifiers) do
    names = Enum.flat_map(identifiers, fn [_module, _suite, name] -> [name, name <> "()"] end)

    from(t in TestCase,
      where:
        t.project_id == ^project_id and t.module_name in ^Enum.map(identifiers, &hd/1) and
          t.suite_name in ^Enum.map(identifiers, &Enum.at(&1, 1)) and t.name in ^names,
      distinct: true,
      select: %{
        test_case_id: fragment("toString(?)", t.id),
        module_name: t.module_name,
        suite_name: t.suite_name,
        name: t.name
      }
    )
    |> ClickHouseRepo.all()
    |> Enum.filter(fn test -> Enum.any?(identifiers, &(hd(&1) == test.module_name and named?(test, &1))) end)
  end

  # The runs' skip identifiers, split into their target, suite and test. A
  # suite or test name that holds a `/` (an ExUnit describe such as
  # `create_order/2`) arrives percent-encoded, as does a `%`.
  defp skip_identifiers(runs) do
    runs
    |> Enum.flat_map(&Map.get(&1, :skip_test_identifiers, []))
    |> Enum.uniq()
    |> Enum.map(fn identifier -> identifier |> String.split("/", parts: 3) |> Enum.map(&decode_part/1) end)
    |> Enum.reject(&(hd(&1) == ""))
  end

  defp decode_part(part) do
    if String.contains?(part, "%"), do: URI.decode(part), else: part
  rescue
    ArgumentError -> part
  end

  # What a run that measured the commit executed is in the commit's figure,
  # whichever other run skipped it, so it is neither carried nor a gap. A
  # target a run executed, and that its `-only-testing` doesn't name, ran
  # whole there, but for the tests that run's own skip identifiers name, which
  # stay skipped. For a target only a run of the same scheme counts: another
  # scheme's test plan can run other tests of the same target. A named test
  # that ran counts in any scheme, as `ran/2` does for the rest. Decided before
  # anything else, so a full run beside a selective one at the commit measures
  # what the selective one skipped whatever the commit changed.
  defp unexecuted(_project_id, [], hits, skipping), do: {hits, skip_identifiers(skipping)}

  defp unexecuted(project_id, runs, hits, skipping) do
    schemes = Map.new(runs ++ skipping, &{&1.test_run_id, &1.scheme})
    skips = skipping |> Enum.flat_map(fn run -> Enum.map(skip_identifiers([run]), &{run.scheme, &1}) end) |> Enum.uniq()
    by_id = Map.new(runs, &{&1.test_run_id, &1})
    modules = Enum.uniq(Enum.map(hits, & &1.name) ++ Enum.map(skips, fn {_scheme, [module | _]} -> module end))
    executed = run_modules(project_id, Map.keys(by_id), modules)

    whole = whole_targets(executed, by_id, [:only_test_identifiers])
    untouched = whole_targets(executed, by_id, [:only_test_identifiers, :skip_test_identifiers])

    {named, by_target} = Enum.split_with(skips, &match?({_scheme, [_module, _suite, _name]}, &1))
    by_target = Enum.reject(by_target, fn {scheme, [module | _]} -> MapSet.member?(untouched, {scheme, module}) end)

    {Enum.reject(hits, &MapSet.member?(whole, {schemes[&1.test_run_id], &1.name})),
     Enum.uniq(Enum.map(by_target, &elem(&1, 1)) ++ unexecuted_named(project_id, named, Map.keys(by_id)))}
  end

  # The targets each run executed, from its module rows: they are keyed by
  # run, so this reads the runs' own rows, not the project's test history. Run
  # ids come from the client, so another project's modules can carry one.
  defp run_modules(project_id, run_ids, modules) do
    for runs <- Enum.chunk_every(run_ids, @run_id_chunk),
        modules <- Coverage.id_chunks(modules, length(runs)),
        pair <-
          ClickHouseRepo.all(
            from(m in TestModuleRun,
              where: m.project_id == ^project_id and m.test_run_id in ^runs,
              where: m.name in ^modules and m.test_case_count > 0,
              distinct: true,
              select: {m.test_run_id, m.name}
            )
          ),
        do: pair
  end

  # The scheme and target of each run's executed targets that none of the
  # given identifiers of that run name.
  defp whole_targets(executed, by_id, fields) do
    for {run_id, module} <- executed,
        run = by_id[run_id],
        module not in Enum.flat_map(fields, &named_targets(Map.get(run, &1, []))),
        into: MapSet.new(),
        do: {run.scheme, module}
  end

  defp named_targets(identifiers), do: Enum.map(identifiers, &(&1 |> String.split("/", parts: 2) |> hd()))

  # The identifiers naming a test none of the runs executed. One that names no
  # known test skips nothing.
  defp unexecuted_named(_project_id, [], _run_ids), do: []

  defp unexecuted_named(project_id, named, run_ids) do
    identifiers = named |> Enum.map(&elem(&1, 1)) |> Enum.uniq()
    tests = named_tests(project_id, identifiers)
    ran = ran(project_id, run_ids, tests |> Enum.map(& &1.test_case_id) |> Enum.uniq())
    unexecuted = Enum.reject(tests, &MapSet.member?(ran, &1.test_case_id))

    Enum.filter(identifiers, fn [module | _] = identifier ->
      Enum.any?(unexecuted, &(&1.module_name == module and named?(&1, identifier)))
    end)
  end

  # `-skip-testing` names an XCTest method with or without its parentheses.
  defp named?(_test, [_module]), do: true

  defp named?(test, [_module, part]),
    do: test.suite_name == part or (test.suite_name == "" and same_name?(test.name, part))

  defp named?(test, [_module, suite, name]), do: test.suite_name == suite and same_name?(test.name, name)

  defp same_name?(name, name), do: true
  defp same_name?(name, given), do: name == given <> "()"

  defp inventory(project_id, sources) do
    sources
    |> Enum.group_by(&elem(&1, 1), &elem(&1, 0))
    |> Enum.flat_map(fn {run_id, run_modules} -> run_tests(project_id, run_id, run_modules) end)
    |> Enum.group_by(& &1.module_name)
  end

  defp run_tests(project_id, run_id, modules) do
    ClickHouseRepo.all(
      from(r in TestCaseRun,
        where:
          r.project_id == ^project_id and r.test_run_id == ^run_id and r.module_name in ^modules and
            not is_nil(r.test_case_id),
        distinct: true,
        select: %{test_case_id: r.test_case_id, module_name: r.module_name, suite_name: r.suite_name, name: r.name}
      )
    )
  end

  # A test a run reported as skipped didn't execute: Swift Testing reports a
  # test coverage-based test selection skipped that way, through the
  # `.coverageAttribution` trait, and it must still be carried.
  defp ran(_project_id, []), do: MapSet.new()

  defp ran(project_id, run_ids) do
    from(r in TestCaseRun,
      where:
        r.project_id == ^project_id and r.test_run_id in ^run_ids and not is_nil(r.test_case_id) and
          r.status != "skipped",
      distinct: true,
      select: r.test_case_id
    )
    |> ClickHouseRepo.all()
    |> MapSet.new()
  end

  # The skipped tests the baseline's runs reported but never executed, such as
  # those disabled in code. The baseline ran every test of its scope, so they
  # wouldn't have run at the commit either: there is no coverage to carry, and
  # none is missing. Read by test run, the sorting key of
  # `test_case_runs_by_test_run`, so it doesn't grow with the project's history.
  defp disabled(_project_id, []), do: MapSet.new()

  defp disabled(project_id, run_ids) do
    from(r in TestCaseRunByTestRun,
      where: r.test_run_id in ^run_ids and r.project_id == ^project_id and not is_nil(r.test_case_id),
      group_by: r.test_case_id,
      having: fragment("countIf(? != 'skipped') = 0", r.status),
      select: r.test_case_id
    )
    |> ClickHouseRepo.all()
    |> MapSet.new()
  end

  # Which of the given tests the runs executed.
  defp ran(project_id, run_ids, test_case_ids) do
    for ids <- Coverage.id_chunks(test_case_ids, length(run_ids)),
        id <-
          ClickHouseRepo.all(
            from(r in TestCaseRun,
              where:
                r.project_id == ^project_id and r.test_run_id in ^run_ids and r.test_case_id in ^ids and
                  r.status != "skipped",
              distinct: true,
              select: r.test_case_id
            )
          ),
        into: MapSet.new(),
        do: id
  end

  # Whether every run of a scheme executed only the tests its caller selected.
  defp caller_selected?(runs) do
    runs
    |> Enum.group_by(& &1.scheme, &(Map.get(&1, :only_test_identifiers, []) != []))
    |> Enum.any?(fn {_scheme, selected} -> Enum.all?(selected) end)
  end

  # The targets selective testing skipped in the commit's runs, with the hash
  # that matched. A target that is merely absent from a run is not a hit.
  defp selective_testing_hits(_project_id, repository_id, _run_ids) when repository_id in [nil, 0], do: []

  defp selective_testing_hits(project_id, _repository_id, run_ids) do
    project_id
    |> Xcode.selective_testing_hashes(run_ids)
    |> Enum.filter(&(&1.hit in ["local", "remote"]))
  end

  # Whether evidence from `sha` holds at the commit as far as the tracked
  # files go (`Tuist.TestImpactAnalysis.TrackedFiles`, the defaults and the
  # patterns the project configured at the commit): none of them differs
  # between the two.
  # A confirmation at a checkout key whose uncommitted tracked files aren't
  # the commit's runs' (`tracked_digest/2`) ran with other tracked files.
  defp validity(context, key) do
    {sha, digest} = Checkout.split(key)
    if digest == context.tracked_digest, do: commit_validity(context, sha), else: :tracked_file_changed
  end

  defp commit_validity(%{tracked: %{include_pattern: nil}}, _sha), do: :ok

  defp commit_validity(%{repository_id: repository_id, tracked: tracked} = context, sha) do
    case GitHistory.changed_files(repository_id, sha, context.sha, match: tracked.include_pattern) do
      :unknown ->
        :listing_missing

      changed ->
        if TrackedFiles.reject_excluded(tracked, changed) == [], do: :ok, else: :tracked_file_changed
    end
  end

  @doc """
  The lines carried into the given files of a commit's reported coverage
  (`compute/3`), or into all of them when `paths` is nil, as ranges
  (`Evidence.line_ranges/1`) by path: those its skipped tests covered, read
  from the snapshots its fold carried from.
  """
  def carried_lines(project, reported, paths \\ nil)

  def carried_lines(_project, %{carry: %{plan: []}}, _paths), do: %{}
  def carried_lines(_project, %{carry: nil}, _paths), do: %{}
  def carried_lines(_project, _reported, []), do: %{}

  def carried_lines(%Project{} = project, %{carry: %{plan: plan, excluded: excluded}}, paths) do
    {carried, params} = Carry.lines_sql(project.id, plan, paths: paths, excluded: excluded)

    """
    SELECT path, arraySort(arrayDistinct(groupArrayArray(lines))) FROM (#{carried}) GROUP BY path
    """
    |> Storage.query!(params, repo: ClickHouseRepo, timeout: @carry_timeout)
    |> Map.fetch!(:rows)
    |> Map.new(fn [path, lines] -> {path, Evidence.line_ranges(lines)} end)
  end

  # What the carried lines add to the files. One query merges each file's
  # carried lines (`Carry.lines_sql/3`) with what the commit's runs executed
  # in it, or, for a file no run at the commit compiled, with the lines its
  # source run reported, and returns counts only: no file's lines reach
  # Elixir. A file's lines come from every source that carried any, and the
  # file from the nearest of them. Returns the files, the sources that were
  # nearest for any file, and, by path, how many carried lines are executable
  # in the basis runs' rows (`add_unbuilt_files/4`) where those hold lines,
  # alone and together with the lines the basis runs covered.
  defp add_carried_lines(files, _context, _run_ids, %{plan: []}), do: {files, [], %{}}

  defp add_carried_lines(files, context, {run_ids, basis_run_ids}, %{plan: plan, excluded: excluded}) do
    project_id = context.project.id
    {carried, params} = Carry.lines_sql(project_id, plan, excluded: excluded)
    source_runs = plan |> Enum.map(& &1.source.run_id) |> Enum.reject(&is_nil/1) |> Enum.uniq()

    observed = Coverage.inline_sql(Coverage.report_files_for_runs(project_id, Enum.uniq(run_ids ++ basis_run_ids)))
    sources = Coverage.inline_sql(Coverage.report_files_for_runs(project_id, source_runs))
    params = Map.merge(params, %{observed_runs: run_ids, basis_runs: basis_run_ids})

    # The carried lines are read once, as the joins' left side: ClickHouse
    # runs a CTE again wherever it is named, and they are the costly part.
    # A source run's file only counts when no run at the commit observed it,
    # which the observed side of the same row tells: filtering the source
    # runs' rows by the observed paths read the commit's runs a second time.
    # The basis runs' lines are read in the same pass as the commit's runs':
    # a join of their own costs another hash table of every file's lines.
    rows =
      """
      SELECT c.path, c.nearest,
        o.observed, length(o.executable),
        length(arrayDistinct(arrayConcat(o.covered, arrayIntersect(c.carried_lines, o.executable)))),
        NOT o.observed AND u.path != '', u.git_blob_id, u.targets, length(u.executable),
        length(arrayIntersect(c.carried_lines, u.executable)),
        length(o.basis_executable), length(arrayIntersect(c.carried_lines, o.basis_executable)),
        length(arrayDistinct(arrayConcat(o.basis_covered, arrayIntersect(c.carried_lines, o.basis_executable))))
      FROM (
        SELECT path, min(rank) AS nearest, argMin(source_run, rank) AS nearest_run,
          arrayDistinct(groupArrayArray(lines)) AS carried_lines
        FROM (#{carried}) GROUP BY path
      ) AS c
      LEFT JOIN (
        SELECT path, countIf(at_commit) > 0 AS observed,
          groupUniqArrayArrayIf(line_numbers, at_commit) AS executable,
          groupUniqArrayArrayIf(arrayFilter((l, c) -> c > 0, line_numbers, execution_counts), at_commit) AS covered,
          groupUniqArrayArrayIf(line_numbers, toString(test_run_id) IN {basis_runs:Array(String)}) AS basis_executable,
          groupUniqArrayArrayIf(arrayFilter((l, c) -> c > 0, line_numbers, execution_counts),
            toString(test_run_id) IN {basis_runs:Array(String)}) AS basis_covered
        FROM (
          SELECT *, toString(test_run_id) IN {observed_runs:Array(String)} AS at_commit FROM (#{observed})
        ) WHERE NOT is_test
        GROUP BY path
      ) AS o ON o.path = c.path
      LEFT JOIN (
        SELECT toString(test_run_id) AS run, path, anyIf(git_blob_id, git_blob_id != '') AS git_blob_id,
          groupUniqArrayArray(targets) AS targets, groupUniqArrayArray(line_numbers) AS executable
        FROM (#{sources})
        GROUP BY test_run_id, path
      ) AS u ON u.path = c.path AND u.run = c.nearest_run
      SETTINGS join_use_nulls = 0
      """
      |> Storage.query!(params,
        repo: ClickHouseRepo,
        timeout: @carry_timeout
      )
      |> Map.fetch!(:rows)

    files =
      Enum.reduce(rows, files, fn
        [path, rank, observed?, executable, covered, unbuilt?, git_blob_id, targets, unbuilt_executable, carried | _],
        files ->
          cond do
            Map.has_key?(files, path) ->
              # A file whose rows hold no lines keeps the counts its report gave it.
              if observed? in [true, 1] and executable > 0,
                do: Map.update!(files, path, &%{&1 | covered_lines: covered}),
                else: files

            unbuilt? in [true, 1] ->
              Map.put(files, path, %{
                git_blob_id: git_blob_id,
                targets: targets,
                source_run_ids: [Enum.at(plan, rank).source.run_id],
                covered_lines: carried,
                executable_lines: unbuilt_executable
              })

            true ->
              files
          end
      end)

    nearest = rows |> Enum.map(&Enum.at(&1, 1)) |> Enum.uniq() |> Enum.map(&Enum.at(plan, &1).source)

    basis_carried =
      for [path | row] <- rows,
          [basis_executable, count, with_basis] = Enum.take(row, -3),
          basis_executable > 0,
          into: %{},
          do: {path, {count, with_basis}}

    {files, nearest, basis_carried}
  end

  # The files the nearest ancestor that measured one of the schemes measured
  # here counted in them, that no run at the commit compiled. Unchanged, they
  # keep their executable lines; what the ancestor covered in them has to have
  # been carried in full, or the file is a gap: some of its coverage came from
  # tests the commit's runs never listed (a target pruned from the workspace)
  # or from code that ran outside any test. Changed, they are a gap; gone from
  # the listing, they are gone. With no such ancestor, what the runs did not
  # build is unknown, which is a gap too. `basis_carried` is how many carried
  # lines each file has among the basis runs' executable lines
  # (`add_carried_lines/4`): a file keeps those lines, so only carried lines
  # among them count. A source run can count other lines in the same version,
  # as Cargo runs whose test binaries instantiated other functions of it do.
  # A file short of what the ancestor covered is still kept whole when every
  # test target that reaches it was skipped under the hash the ancestor's runs
  # executed it with (`Xcode.skipped_unchanged/3`): the same targets would run
  # the same code again, what ran outside any test included.
  # Returns the files and the gap files and their reasons.
  defp add_unbuilt_files(files, _context, nil, _basis_carried, _carry), do: {files, 0, []}
  defp add_unbuilt_files(files, _context, [], _basis_carried, _carry), do: {files, 1, [:unbuilt_file_unknown]}

  defp add_unbuilt_files(files, context, basis_runs, basis_carried, carry) do
    basis_run_ids = Enum.map(basis_runs, & &1.test_run_id)
    skip? = &(Map.has_key?(context.observed, &1) or ExcludedPaths.excluded?(context.excluded, &1))

    unbuilt =
      context.project.id
      |> unbuilt_files(context.repository_id, context.sha, basis_run_ids, skip?)
      |> with_earlier_files(context, basis_runs, skip?)
      |> with_lines(context, files, basis_carried, carry)

    unchanged = unchanged_since(context, unbuilt, basis_runs)
    {unbuilt, unchanged} = with_unchanged_earlier_files(unbuilt, unchanged, context, files, carry)

    unbuilt
    |> Enum.reduce({files, 0, []}, fn
      {_file, :unknown, _lines}, {files, gaps, reasons} ->
        {files, gaps + 1, [:unbuilt_file_unknown | reasons]}

      {file, :gone, _lines}, {files, gaps, reasons} ->
        {Map.delete(files, file.path), gaps, reasons}

      {file, :changed, _lines}, {files, gaps, reasons} ->
        {Map.delete(files, file.path), gaps + 1, [:unbuilt_file_changed | reasons]}

      {file, :kept, {carried, with_basis}}, {files, gaps, reasons} ->
        run = Map.get(file, :run)
        short? = short?(file, {carried, with_basis})
        gap? = short? and not unchanged[run && run.test_run_id].(file.targets)

        files =
          Map.put(files, file.path, %{
            git_blob_id: file.git_blob_id,
            source_run_ids: if(run, do: [run.test_run_id], else: basis_run_ids),
            from_basis: true,
            from_earlier: not is_nil(run),
            targets: file.targets,
            covered_lines: if(short? and not gap?, do: with_basis, else: carried),
            executable_lines: file.executable_lines
          })

        if gap?,
          do: {files, gaps + 1, [:unbuilt_file_uncarried | reasons]},
          else: {files, gaps, reasons}
    end)
    |> then(fn {files, gaps, reasons} -> {files, gaps, Enum.uniq(reasons)} end)
  end

  # Whether what an unbuilt file's source covered in it was not all carried.
  defp short?(%{run: _run}, {carried, with_run}), do: carried < with_run
  defp short?(file, {carried, _with_basis}), do: carried < file.covered_lines

  # Whether the targets that reach a file are unchanged since each run short
  # files were read from, nil for the basis runs. The targets are read only
  # when some file is short.
  defp unchanged_since(context, unbuilt, basis_runs) do
    runs = for {file, :kept, lines} <- unbuilt, short?(file, lines), uniq: true, do: Map.get(file, :run)

    Map.new(runs, fn
      nil -> {nil, skipped_unchanged(context, basis_runs)}
      run -> {run.test_run_id, unchanged_since_run(context, run)}
    end)
  end

  # A file unchanged since the basis runs is still short of what they covered
  # when the pull request changed a target that reaches it. The newest earlier
  # push that compiled it ran that target as it is now, so the file is read
  # from it instead, as one the pull request changed is.
  defp with_unchanged_earlier_files(unbuilt, unchanged, %{earlier: []}, _files, _carry), do: {unbuilt, unchanged}

  defp with_unchanged_earlier_files(unbuilt, unchanged, context, files, carry) do
    gaps =
      for {file, :kept, lines} <- unbuilt,
          not is_map_key(file, :run),
          short?(file, lines) and not unchanged[nil].(file.targets),
          into: %{},
          do: {file.path, file.git_blob_id}

    reports = newest_reports(context.project.id, context.earlier, gaps)

    unchanged =
      for %{run: run} <- Enum.uniq_by(reports, & &1.run.test_run_id),
          not is_map_key(unchanged, run.test_run_id),
          into: unchanged,
          do: {run.test_run_id, unchanged_since_run(context, run)}

    earlier =
      reports
      |> Enum.filter(&unchanged[&1.run.test_run_id].(&1.targets))
      |> Enum.map(&{&1, :kept})
      |> with_lines(context, files, %{}, carry)
      |> Map.new(fn {file, _state, _lines} = kept -> {file.path, kept} end)

    {Enum.map(unbuilt, fn {file, _state, _lines} = own -> Map.get(earlier, file.path, own) end), unchanged}
  end

  # The unbuilt files with those only an earlier push of the pull request
  # compiled as they are at the commit (`:run` is the newest run that did): a
  # file the pull request added, which the basis runs never had, and one it
  # changed since them. Only the files changed since the basis and the
  # baseline are looked up, not the project's.
  defp with_earlier_files(unbuilt, context, basis_runs, skip?) do
    kept = for {file, :kept} <- unbuilt, into: MapSet.new(), do: file.path

    earlier =
      context
      |> earlier_files(basis_runs, &(skip?.(&1) or MapSet.member?(kept, &1)))
      |> Map.new(&{&1.path, {&1, :kept}})

    Enum.reject(unbuilt, fn {file, _state} -> is_map_key(earlier, file.path) end) ++ Map.values(earlier)
  end

  defp earlier_files(%{earlier: []}, _basis_runs, _skip?), do: []

  defp earlier_files(context, basis_runs, skip?) do
    blobs =
      for from <- Enum.uniq(Enum.map(basis_runs ++ context.baseline, & &1.git_commit_sha)),
          files = GitHistory.changed_files(context.repository_id, from, context.sha),
          files != :unknown,
          %{path: path, to: blob} when is_binary(blob) <- files,
          not skip?.(path),
          into: %{},
          do: {path, blob}

    newest_reports(context.project.id, context.earlier, blobs)
  end

  # Each of the paths in `blobs` as the first of `runs` that reported it with
  # that blob as product code did.
  defp newest_reports(_project_id, _runs, blobs) when blobs == %{}, do: []

  defp newest_reports(project_id, runs, blobs) do
    run_ids = Enum.map(runs, & &1.test_run_id)
    order = runs |> Enum.with_index() |> Map.new(fn {run, index} -> {run.test_run_id, {index, run}} end)

    blobs
    |> Map.keys()
    |> Enum.chunk_every(@paths_chunk)
    |> Enum.flat_map(fn paths ->
      ClickHouseRepo.all(
        from(f in Coverage.report_files_for_runs(project_id, run_ids),
          where: f.path in ^paths and not f.is_test and f.executable_lines > 0,
          group_by: [f.test_run_id, f.path],
          select: %{
            test_run_id: fragment("toString(?)", f.test_run_id),
            path: f.path,
            git_blob_id: fragment("argMaxIf(?, ?, ? != '')", f.git_blob_id, f.inserted_at, f.git_blob_id),
            targets: fragment("groupUniqArrayArray(?)", f.targets),
            executable_lines:
              fragment(
                "toUInt64(greatest(max(?), length(groupUniqArrayArray(?))))",
                f.executable_lines,
                f.line_numbers
              ),
            covered_lines:
              fragment(
                "toUInt64(greatest(max(?), length(groupUniqArrayArray(arrayFilter((l, c) -> c > 0, ?, ?)))))",
                f.covered_lines,
                f.line_numbers,
                f.execution_counts
              )
          }
        )
      )
    end)
    |> Enum.filter(&(blobs[&1.path] == &1.git_blob_id))
    |> Enum.group_by(& &1.path)
    |> Enum.map(fn {_path, reports} ->
      report = Enum.min_by(reports, &elem(order[&1.test_run_id], 0))
      Map.put(report, :run, elem(order[report.test_run_id], 1))
    end)
  end

  # The unbuilt files, each with how many of its lines were carried, and how
  # many are with those the runs it is read from covered. Rows without lines
  # hold only counts, which cap the source's.
  defp with_lines(unbuilt, context, files, basis_carried, carry) do
    earlier_carried = earlier_carried(context.project.id, for({%{run: _} = file, :kept} <- unbuilt, do: file), carry)

    Enum.map(unbuilt, fn {file, state} ->
      counted =
        if is_map_key(file, :run),
          do: earlier_carried[{file.run.test_run_id, file.path}],
          else: basis_carried[file.path]

      {file, state, counted || counts(file, files)}
    end)
  end

  defp counts(file, files) do
    carried = min(Map.get(files, file.path, %{covered_lines: 0}).covered_lines, file.executable_lines)
    {carried, max(carried, file.covered_lines)}
  end

  # What `add_carried_lines/4` counts among the basis runs' lines, among those
  # of the earlier push's run each of the files is read from, by run and path.
  # The run may have skipped tests that cover other lines than those it ran,
  # so the counts alone don't tell how many lines both cover.
  defp earlier_carried(_project_id, [], _carry), do: %{}

  defp earlier_carried(project_id, files, %{plan: plan, excluded: excluded}) do
    for {run, files} <- Enum.group_by(files, & &1.run.test_run_id),
        paths <- files |> Enum.map(& &1.path) |> Enum.chunk_every(@paths_chunk),
        [path, carried, with_run] <- earlier_carried_rows(project_id, run, paths, plan, excluded),
        into: %{},
        do: {{run, path}, {carried, with_run}}
  end

  defp earlier_carried_rows(project_id, run, paths, plan, excluded) do
    {carried, params} =
      if plan == [],
        do: {"SELECT '' AS path, emptyArrayUInt32() AS lines WHERE 0", %{}},
        else: Carry.lines_sql(project_id, plan, paths: paths, excluded: excluded)

    reported = Coverage.inline_sql(Coverage.report_files_for_runs(project_id, [run]))

    """
    SELECT r.path, length(arrayIntersect(c.lines, r.executable)),
      length(arrayDistinct(arrayConcat(r.covered, arrayIntersect(c.lines, r.executable))))
    FROM (
      SELECT path, groupUniqArrayArray(line_numbers) AS executable,
        groupUniqArrayArray(arrayFilter((l, c) -> c > 0, line_numbers, execution_counts)) AS covered
      FROM (#{reported}) WHERE NOT is_test AND path IN {earlier_paths:Array(String)}
      GROUP BY path HAVING notEmpty(executable)
    ) AS r
    LEFT JOIN (
      SELECT path, arrayDistinct(groupArrayArray(lines)) AS lines FROM (#{carried}) GROUP BY path
    ) AS c ON c.path = r.path
    SETTINGS join_use_nulls = 0
    """
    |> Storage.query!(Map.put(params, :earlier_paths, paths), repo: ClickHouseRepo, timeout: @carry_timeout)
    |> Map.fetch!(:rows)
  end

  # Nothing holds across a tracked-file change, as for the tests' own lines.
  defp skipped_unchanged(context, basis_runs) do
    hits = scheme_hits(context)

    if same_tracked?(context, basis_runs, hits),
      do: Xcode.skipped_unchanged(context.project.id, basis_runs, hits),
      else: fn _targets -> false end
  end

  defp unchanged_since_run(context, run) do
    hits = scheme_hits(context)

    if same_tracked?(context, [run], hits) do
      passed = passed_runs(context.project.id, [run.test_run_id])
      Xcode.unchanged_since_run(context.project.id, run, hits, &ran_none?(run, &1, passed))
    else
      fn _targets -> false end
    end
  end

  defp scheme_hits(context) do
    schemes = Map.new(context.scope_runs, &{&1.test_run_id, &1.scheme})
    Enum.map(context.hits, &{schemes[&1.test_run_id], &1.name, &1.hash})
  end

  defp same_tracked?(context, [%{git_commit_sha: sha} | _] = runs, hits) do
    hits != [] and context.tracked_digest != "mixed" and
      tracked_digest(context.project, runs, context.tracked) == context.tracked_digest and
      commit_validity(context, sha) == :ok
  end

  # The files the basis runs counted that `skip?` does not rule out, each with
  # what became of it at the commit: `:kept` with the same blob, `:changed`,
  # `:gone` from the listing, or `:unknown` when the commit has no listing.
  defp unbuilt_files(project_id, repository_id, sha, basis_run_ids, skip?) do
    missing =
      from(f in subquery(Coverage.merged_files_query_for_runs(project_id, basis_run_ids, nil)))
      |> ClickHouseRepo.all()
      |> Enum.reject(&skip?.(&1.path))

    if GitHistory.listing_complete?(repository_id, sha) do
      now = blobs_now(repository_id, sha, Enum.map(missing, & &1.path))

      Enum.map(missing, fn file ->
        cond do
          not Map.has_key?(now, file.path) -> {file, :gone}
          now[file.path] != file.git_blob_id or file.git_blob_id == "" -> {file, :changed}
          true -> {file, :kept}
        end
      end)
    else
      Enum.map(missing, &{&1, :unknown})
    end
  end

  # Past one chunk of `GitHistory.blobs_at/3`'s bound paths, reading the whole
  # listing once is cheaper than a lookup per chunk, and the unbuilt files are
  # usually most of the project.
  defp blobs_now(repository_id, sha, paths) when length(paths) > @listing_read_paths do
    repository_id |> GitHistory.commit_files(sha) |> Map.new(&{&1.path, &1.git_blob_id})
  end

  defp blobs_now(repository_id, sha, paths), do: GitHistory.blobs_at(repository_id, sha, paths)

  @doc """
  The files a published commit's reported coverage keeps from an ancestor
  although no run at the commit compiled them: those unchanged since the
  nearest ancestor that measured the commit's schemes. Only a commit whose
  runs skipped tests (`reported_kind` `reported` or `partial`) keeps any.
  `measured` are the paths the commit's runs reported. What
  `unmeasured_files_count` leaves out, so a file the figure counts is not
  also counted as having no coverage data.
  """
  def unbuilt_paths(%Project{} = project, %{reported_kind: kind} = commit, measured, excluded)
      when kind in ["reported", "partial"] and commit.git_repository_id not in [nil, 0] do
    excluded = ExcludedPaths.compile(excluded)
    skip? = &(MapSet.member?(measured, &1) or ExcludedPaths.excluded?(excluded, &1))
    {context, basis_runs} = earlier_context(project, commit)

    if basis_runs == [] do
      []
    else
      basis_run_ids = Enum.map(basis_runs, & &1.test_run_id)

      for {file, :kept} <-
            project.id
            |> unbuilt_files(context.repository_id, context.sha, basis_run_ids, skip?)
            |> with_earlier_files(context, basis_runs, skip?),
          do: file.path
    end
  end

  def unbuilt_paths(_project, _commit, _measured, _excluded), do: []

  @doc """
  Which of `paths` the runs a published commit's unbuilt files are read from
  reported, whatever their content was: `paths`, and `tests` for the test
  code among them.
  """
  def earlier_paths(_project, %{git_repository_id: repository_id}, _paths) when repository_id in [nil, 0],
    do: %{paths: MapSet.new(), tests: MapSet.new()}

  def earlier_paths(%Project{} = project, commit, paths) do
    {context, basis_runs} = earlier_context(project, commit)
    run_ids = Enum.map(basis_runs ++ context.earlier, & &1.test_run_id)

    reported =
      ClickHouseRepo.all(
        from(f in Coverage.report_files_for_runs(project.id, run_ids, lines: false),
          group_by: f.path,
          select: {f.path, fragment("max(?)", f.is_test)}
        )
      )

    changed = MapSet.new(paths)
    tests = for {path, test?} <- reported, test? in [true, 1], MapSet.member?(changed, path), into: MapSet.new(), do: path
    %{paths: MapSet.new(reported, &elem(&1, 0)), tests: tests}
  end

  # What a published commit's unbuilt files are read from: its context for
  # `with_earlier_files/4`, and its basis runs.
  defp earlier_context(project, commit) do
    sha = commit.git_commit_sha
    runs = Commits.runs(project.id, sha) ++ unmeasured_runs(project.id, sha)

    context = %{
      project: project,
      repository_id: commit.git_repository_id,
      sha: sha,
      baseline: [],
      earlier: earlier_runs(project.id, sha, runs)
    }

    {context, basis_runs(context, covered_schemes(project.id, commit))}
  end

  # The schemes `compute/3` reads unbuilt files over: the measured ones, or,
  # for a commit every scheme was skipped whole on, those of its runs.
  defp covered_schemes(project_id, %{schemes: [], git_commit_sha: sha}) do
    project_id |> unmeasured_runs(sha) |> Enum.map(& &1.scheme) |> Enum.reject(&(&1 in [nil, ""])) |> Enum.uniq()
  end

  defp covered_schemes(_project_id, %{schemes: schemes}), do: schemes

  # The runs `add_unbuilt_files/4` reads the files no run at the commit
  # compiled from: nil when it reads none, empty when no ancestor says.
  defp unbuilt_basis_runs(%{repository_id: repository_id}, _schemes) when repository_id in [nil, 0], do: nil
  defp unbuilt_basis_runs(_context, []), do: nil
  defp unbuilt_basis_runs(context, schemes), do: basis_runs(context, schemes)

  defp basis_runs(context, schemes) do
    case Commits.nearest_measured_ancestor(context.project.id, context.repository_id, context.sha, schemes) do
      {basis, _distance} ->
        context.project.id
        |> Commits.runs(basis)
        |> Enum.filter(&(&1.scheme in schemes))

      nil ->
        []
    end
  end
end
