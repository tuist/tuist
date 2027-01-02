defmodule Tuist.TestImpactAnalysis.Runs do
  @moduledoc """
  Creates impact runs and derives what they skip.

  `create/2` is the runs request: with a baseline it stores or reuses the
  diff, finds the baseline's runs (`Tuist.TestImpactAnalysis.Baselines`),
  decides the tests of the modules left to decide from content-addressed
  evidence (`Tuist.TestImpactAnalysis.Decision`), stores the selected tests
  and records the run. Without a baseline, or when selection can't happen (no
  diff, a diff too large, a changed tracked file), it records a fallback with
  the reason, after which the client runs default selective testing.

  A dirty checkout selects like a clean one: evidence is matched by blob, so
  its uncommitted changes, with their working-tree blobs, are changed files
  like the committed ones, tracked-file rules included. Its diff is the
  checkout's, not the commit's, so it's stored under the run (`diff_sha/1`),
  where no clean run of the commit reuses it, and never written as the
  commit's file changes. The files it changed are kept on the run
  (`dirty_files`).
  When hashing skipped every module, it records a selection of nothing,
  without a diff, so a run never runs more than hashing left.

  A clean checkout's whole diff against a baseline whose file changes are
  written also gives the checked-out commit's files, which it writes as file
  changes when the commit is in the graph
  (`Tuist.GitHistory.FileChanges.write_from_diff/5`), so the client isn't
  asked for the commit's listing. The commit usually reaches the graph only
  after the request, so the listings endpoint tries again from the stored
  diff before the client uploads (`write_file_changes/3`). Either is best
  effort and never fails its request.

  The request lists every test module in scope, each `skipped` or not, and
  the counts cover all of them: once the baseline is confirmed, the
  baseline runs' tests in skipped modules count as requested and skipped, and
  a fallback counts the tests of the modules left as selected. Runs that end
  before the baseline is confirmed record zeros and no `baseline_sha`, with
  the reason there's none, even a selection of nothing.

  The decision is stored with the run, in one PostgreSQL row
  (`Tuist.TestImpactAnalysis.Storage`), so a run's skip lists, shard plans
  and coverage carry read it whole (`Decision.stored/2`). A test the decision
  would skip but that has no name can't be listed, so it's selected as
  `undecided`.
  """
  import Ecto.Query

  alias Tuist.ClickHouseRepo
  alias Tuist.GitHistory
  alias Tuist.GitHistory.FileChanges
  alias Tuist.Projects.Project
  alias Tuist.TestImpactAnalysis
  alias Tuist.TestImpactAnalysis.Baselines
  alias Tuist.TestImpactAnalysis.BuildSystem
  alias Tuist.TestImpactAnalysis.Checkout
  alias Tuist.TestImpactAnalysis.Decision
  alias Tuist.TestImpactAnalysis.Run
  alias Tuist.TestImpactAnalysis.RunPolicy
  alias Tuist.TestImpactAnalysis.Storage
  alias Tuist.TestImpactAnalysis.TrackedFiles
  alias Tuist.Tests.Coverage
  alias Tuist.Tests.Coverage.Scope
  alias Tuist.Tests.TestCase

  require Logger

  @changed_files_limit 5_000
  @default_test_duration_ms 1_000

  @doc """
  Decides and records an impact run for the runs request's `params` (the
  `CreateTestImpactRunParams` fields, atom keys). Returns `{:ok, %{run:,
  skipped_tests:}}`, `skipped_tests` being nil on a fallback. When the
  server was to diff the stored files (`resolve_baseline`) and can't, either
  commit's files not being stored, it records a fallback with the reason the
  client gave for its files (`fallback_reason`) or `diff_unavailable`.
  `keeps_hash_skips` says the client keeps its module-hash skips on a run the
  policy runs in full, as Xcode CLIs did before they could undo them.
  `actor` is who the request authenticated as (`auth_subject`,
  `actor_account_id`, `auth_token_id`), recorded on the run.
  """
  def create(%Project{} = project, params, actor \\ %{}) do
    commit_sha = Map.get(params, :commit_sha) || params.head_sha
    params = server_diff(project, params, commit_sha)
    {decided, skipped} = split_modules(params)
    create_run(project, params, commit_sha, decided, skipped, actor)
  end

  defp create_run(project, params, commit_sha, decided, skipped, actor) do
    id = UUIDv7.generate()
    params = Map.merge(params, %{decided_modules: decided, skipped_modules: skipped, run_id: id})

    attrs =
      project
      |> run_attrs(params, commit_sha)
      |> Map.merge(Map.take(actor, [:auth_subject, :actor_account_id, :actor_user_id, :auth_token_id]))
      |> Map.put(:id, id)

    {decided, policy} = decide_with_policy(project, params, commit_sha)
    attrs = Map.put(attrs, :policy, policy)

    case decided do
      {:nothing_left, extra} ->
        attrs = attrs |> Map.put(:outcome, "selected") |> Map.merge(extra)

        with {:ok, run} <- Storage.create_run(attrs) do
          {:ok, %{run: run, skipped_tests: []}}
        end

      {:fallback, reason, extra} ->
        attrs =
          attrs
          |> Map.merge(%{outcome: "fallback", reason: to_string(reason)})
          |> Map.merge(extra)
          |> unskip_hashed(reason, keeps_hash_skips?(params))

        with {:ok, run} <- Storage.create_run(attrs) do
          {:ok, %{run: run, skipped_tests: nil}}
        end

      {:selected, baseline, decisions, skipped_modules} ->
        record_selection(Map.put(attrs, :skipped_modules, skipped_modules), baseline, decisions)
    end
  end

  # A run the policy runs in full doesn't skip the modules hashing would
  # have: the client drops those skips on this reason, so they're requested
  # like the rest and nothing counts as skipped by hash. A client that keeps
  # them anyway (`keeps_hash_skips`) has them recorded as skipped.
  defp unskip_hashed(attrs, :run_policy_all_tests, false),
    do: %{attrs | requested_modules: attrs.requested_modules ++ Map.keys(attrs.skipped_modules), skipped_modules: %{}}

  defp unskip_hashed(attrs, _reason, _keeps_hash_skips?), do: attrs

  defp keeps_hash_skips?(params), do: Map.get(params, :keeps_hash_skips, false)

  # Every run of a project the policy is enabled for (`RunPolicy.enabled?/1`)
  # follows it, and no other: the first
  # branch rule matching the run's branch picks a mode. A run of every test
  # records a fallback (`run_policy_all_tests`) without diffing or deciding,
  # which clients of any version run without selecting; the Xcode CLI drops
  # its module-hash skips too, except versions that keep them
  # (`keeps_hash_skips`). `auto` asks whether the scope needs fresh evidence
  # before selecting: then it runs every test instead of letting selection
  # fall back for the same reason (`tracked_file_changed`, no usable
  # baseline), which would keep module-hash skips and make no full run. The
  # coverage level is never the client's: its own override wins on its side.
  # The run keeps the rules it was decided by and the answer.
  @evidence_fallbacks ~w(tracked_file_changed no_baseline baseline_too_old no_baseline_evidence)

  defp decide_with_policy(project, params, commit_sha) do
    if RunPolicy.enabled?(project),
      do: apply_policy(project, params, commit_sha),
      else: {decide(project, params, commit_sha), nil}
  end

  defp apply_policy(project, params, commit_sha) do
    policy = RunPolicy.get(project)
    branch = Map.get(params, :git_branch) || ""
    match = RunPolicy.match(policy, branch, project.default_branch)

    {tests, coverage, reason, facts} =
      RunPolicy.resolve(match.rule.mode, fn -> evidence_needed(project, params, commit_sha) end)

    {decided, coverage, reason} =
      if tests == "all" do
        {{:fallback, :run_policy_all_tests, policy_counts(project, params, commit_sha)}, coverage, reason}
      else
        case decide(project, params, commit_sha) do
          {:fallback, fallback, _extra} = decided ->
            if match.rule.mode == "auto" and to_string(fallback) in @evidence_fallbacks,
              do:
                {{:fallback, :run_policy_all_tests, policy_counts(project, params, commit_sha)}, "test",
                 to_string(fallback)},
              else: {decided, coverage, reason}

          decided ->
            {decided, coverage, reason}
        end
      end

    {decided,
     %{
       "long_lived_branches" => policy.long_lived_branches,
       "rules" => Enum.map(policy.rules, &%{"branches" => &1.branches, "mode" => &1.mode}),
       "position" => match.position,
       "long_lived" => match.long_lived,
       "mode" => match.rule.mode,
       "tests" => if(match?({:fallback, _, _}, decided), do: "all", else: tests),
       "coverage" => coverage,
       "reason" => reason,
       "measured_files" => facts[:measured_files],
       "diff_files" => facts[:diff_files],
       "changed_files" => facts[:changed_files],
       "recorded_at" => facts[:recorded_at] && DateTime.to_iso8601(facts[:recorded_at]),
       "reach_path" => facts[:reach_path],
       "reach_tests" => facts[:reach_tests],
       "evidence_tests" => facts[:evidence_tests]
     }}
  end

  # Why the run's scope needs fresh evidence, or nil, and what the checks
  # read (`RunPolicy.evidence_needed/6`).
  defp evidence_needed(project, params, commit_sha) do
    baseline = policy_baseline(project, params, commit_sha)
    changed_paths = changed_paths(params)

    RunPolicy.evidence_needed(
      baseline,
      tracked_changed?(project, params),
      fn -> RunPolicy.changed_share(project.id, baseline, changed_paths) end,
      fn -> RunPolicy.last_recorded_at(project.id, baseline) end,
      fn -> RunPolicy.widest_reach(project.id, baseline, changed_paths) end
    )
  end

  # The paths of the run's diff from the baseline inside the coverage paths;
  # none when the server couldn't diff.
  defp changed_paths(params) do
    case Map.get(params, :changed_files) do
      [_ | _] = files -> params |> paths() |> Scope.new() |> Scope.filter(files) |> Enum.map(& &1.path)
      _none -> []
    end
  end

  # Whether the run's diff from the baseline, the client's or the server's,
  # changes a tracked file inside the coverage paths.
  defp tracked_changed?(project, params) do
    case Map.get(params, :changed_files) do
      [_ | _] = files ->
        files = Scope.filter(Scope.new(paths(params)), files)
        Decision.tracked_path(project, files, tracked_files(params), paths(params)) != nil

      _none ->
        false
    end
  end

  # A run the policy runs in full counts its tests like a rule fallback, all
  # selected, against the baseline it found: the hash-skipped modules too,
  # since `unskip_hashed/3` requests them, unless the client keeps those
  # skips. Without a baseline it has nothing to count them from and keeps
  # zeros.
  defp policy_counts(project, params, commit_sha) do
    case policy_baseline(project, params, commit_sha) do
      nil ->
        %{}

      baseline ->
        counts = Decision.module_counts(project.id, baseline.record, params.decided_modules ++ params.skipped_modules)
        skipped_modules = Map.take(counts, params.skipped_modules)
        requested = total(counts)
        module_skipped = if keeps_hash_skips?(params), do: total(skipped_modules), else: 0

        %{
          baseline_run_ids: baseline.run_ids,
          skipped_modules: skipped_modules,
          requested_count: requested,
          selected_count: requested - module_skipped,
          skipped_count: module_skipped
        }
    end
  end

  # The baseline `auto` reads: the one the server resolved, or the one the
  # client diffed against; nil without one.
  defp policy_baseline(project, params, commit_sha) do
    case {Map.get(params, :resolved_baseline), Map.get(params, :baseline_sha)} do
      {%{} = baseline, _sha} ->
        baseline

      {nil, sha} when is_binary(sha) and sha != "" ->
        case Baselines.resolve(project, scope(params, commit_sha), baseline_sha: sha) do
          {:ok, baseline} -> baseline
          {:error, _reason} -> nil
        end

      _none ->
        nil
    end
  end

  # A client that asks the server to resolve the baseline (`resolve_baseline`)
  # sends no diff: the server takes it from both commits' stored files
  # (`Tuist.GitHistory.changed_files/4`), whole, once the walk found the
  # baseline. Without the checkout's files the run records
  # `diff_unavailable`. A dirty checkout's client sends only its uncommitted
  # changes, which go over the commit's (`with_uncommitted/3`).
  defp server_diff(project, params, commit_sha) do
    if Map.get(params, :resolve_baseline) == true and is_nil(Map.get(params, :baseline_sha)) do
      case Baselines.resolve(project, scope(params, commit_sha)) do
        {:ok, baseline} ->
          params
          |> Map.merge(%{baseline_sha: baseline.sha, resolved_baseline: baseline})
          |> put_server_diff(baseline, commit_sha)

        {:error, reason} ->
          Map.put(params, :fallback_reason, reason)
      end
    else
      params
    end
  end

  defp put_server_diff(params, baseline, commit_sha) do
    case GitHistory.changed_files(baseline.repository_id, baseline.sha, commit_sha) do
      :unknown ->
        params |> Map.put(:changed_files, nil) |> Map.put(:server_diff, :unavailable)

      files ->
        changed_files = with_uncommitted(Enum.map(files, &server_diff_entry/1), files, uncommitted(params))

        params
        |> Map.merge(%{changed_files: changed_files, changed_files_count: length(changed_files)})
        |> Map.put(:server_diff, true)
    end
  end

  # A run whose diff the server took, which `server_diff/1` can take again
  # for a run recorded while such diffs weren't stored. It's whole only when
  # the client sent its uncommitted list (`uncommitted_files`): an older
  # client's changed files marked `dirty` lose those back to the baseline's
  # content.
  defp rebuilt_diff?(params) do
    Map.get(params, :server_diff) == true and
      (Map.get(params, :dirty) != true or match?([_ | _], Map.get(params, :uncommitted_files)))
  end

  @doc """
  The diff a run took from Git file state (`server_diff: true`), taken
  again: the commits' changed files between its baseline and its commit,
  with its uncommitted files over them, as it decided from. `nil` when
  either commit's files are no longer known (their file changes expired) or
  no baseline of the project holds the repository anymore.
  """
  def server_diff(%Run{server_diff: true, baseline_sha: baseline_sha} = run) when baseline_sha not in [nil, ""] do
    with repository_id when not is_nil(repository_id) <- Baselines.repository_id(run.project_id, baseline_sha),
         files when is_list(files) <- GitHistory.changed_files(repository_id, baseline_sha, run.commit_sha) do
      uncommitted = if run.dirty, do: Storage.dirty_files(run.project_id, run.id), else: []
      uncommitted = Enum.map(uncommitted, &Map.put(&1, :dirty, true))
      changed_files = with_uncommitted(Enum.map(files, &server_diff_entry/1), files, uncommitted)
      %{changed_files: changed_files, changed_files_count: length(changed_files)}
    else
      _unknown -> nil
    end
  end

  def server_diff(%Run{}), do: nil

  defp server_diff_entry(%{path: path, from: nil, to: to}), do: %{path: path, status: "A", blob: to, affected_modules: []}
  defp server_diff_entry(%{path: path, to: nil}), do: %{path: path, status: "D", blob: nil, affected_modules: []}
  defp server_diff_entry(%{path: path, to: to}), do: %{path: path, status: "M", blob: to, affected_modules: []}

  # A dirty checkout's uncommitted changes against the checked-out commit:
  # its whole list (`uncommitted_files`), or, from an older client, the
  # changed files it marked `dirty`.
  defp uncommitted(%{uncommitted_files: [_ | _] = files}),
    do: Enum.map(files, &%{path: &1.path, status: &1.status, blob: Map.get(&1, :blob), dirty: true})

  defp uncommitted(params),
    do: params |> Map.get(:changed_files) |> List.wrap() |> Enum.filter(&(Map.get(&1, :dirty) == true))

  # The uncommitted changes a client sent against the checked-out commit,
  # each replacing its path's committed change and compared with the
  # baseline's blob (`from`, or the commit's, the same, for a path the commits
  # didn't change): a file back to the baseline's content drops out.
  defp with_uncommitted(entries, _files, []), do: entries

  defp with_uncommitted(entries, files, uncommitted) do
    baseline_blobs = Map.new(files, &{&1.path, &1.from})
    overlay = Map.new(uncommitted, &{&1.path, uncommitted_entry(&1, baseline_blobs)})

    entries
    |> Enum.reject(&Map.has_key?(overlay, &1.path))
    |> Kernel.++(overlay |> Map.values() |> Enum.reject(&is_nil/1))
    |> Enum.sort_by(& &1.path)
  end

  # Nil when the file's working-tree blob is the baseline's.
  defp uncommitted_entry(file, baseline_blobs) do
    blob = if file.status == "D", do: nil, else: Map.get(file, :blob)
    base = baseline_blob(file, baseline_blobs)

    if blob != base do
      status = if(is_nil(base), do: "A", else: if(is_nil(blob), do: "D", else: "M"))

      %{
        path: file.path,
        status: status,
        blob: blob,
        affected_modules: Map.get(file, :affected_modules) || [],
        dirty: true
      }
    end
  end

  # The path's blob at the baseline: the commits' change's source, or, for a
  # path they didn't change, the commit's (`:commit`, never a working-tree
  # blob), absent for a file the working tree added.
  defp baseline_blob(%{path: path}, baseline_blobs) when is_map_key(baseline_blobs, path), do: baseline_blobs[path]
  defp baseline_blob(%{status: "A"}, _baseline_blobs), do: nil
  defp baseline_blob(_file, _baseline_blobs), do: :commit

  defp split_modules(params) do
    {skipped, decided} = params |> Map.get(:modules, []) |> Enum.split_with(&Map.get(&1, :skipped, false))
    {Enum.map(decided, & &1.name), Enum.map(skipped, & &1.name)}
  end

  defp run_attrs(project, params, commit_sha) do
    %{
      project_id: project.id,
      head_sha: params.head_sha,
      commit_sha: commit_sha,
      baseline_sha: Map.get(params, :baseline_sha),
      git_branch: Map.get(params, :git_branch) || "",
      dirty: Map.get(params, :dirty) || false,
      strategy: "coverage",
      build_system: params.build_system,
      platform: Map.get(params, :platform) || "",
      build_context: BuildSystem.context(params),
      requested_modules: params.decided_modules,
      skipped_modules: Map.new(params.skipped_modules, &{&1, 0}),
      tracked_files: tracked_files(params),
      paths: paths(params),
      dirty_files: dirty_files(params),
      server_diff: rebuilt_diff?(params),
      rules_version: TestImpactAnalysis.rules_version()
    }
  end

  # The run's uncommitted files: the complete list a client sends as
  # `uncommitted_files`, with each path's committed blob, which lets the run
  # become a baseline (`Tuist.TestImpactAnalysis.Checkout`); else, from older
  # clients, the changed files marked `dirty`, kept only to show them.
  defp dirty_files(params) do
    cond do
      Map.get(params, :dirty) != true ->
        []

      is_list(Map.get(params, :uncommitted_files)) and params.uncommitted_files != [] ->
        Enum.map(params.uncommitted_files, fn file ->
          %{
            path: file.path,
            status: file.status,
            blob: Map.get(file, :blob) || "",
            head_blob: Map.get(file, :head_blob) || "",
            complete: true
          }
        end)

      true ->
        uncommitted(params)
    end
  end

  @doc """
  The checked-out commit the impact run's diff is stored under
  (`Tuist.TestImpactAnalysis.DiffRecord`): its commit's, or one of its own when the diff isn't
  the commit's, its checkout or its baseline having uncommitted changes, so
  clean runs of the commit never reuse it.
  """
  def diff_sha(%{baseline_dirty: true, commit_sha: commit_sha, id: id}), do: "#{commit_sha}:#{id}:overlay"
  def diff_sha(%{dirty: true, commit_sha: commit_sha, id: id}), do: "#{commit_sha}:#{id}"
  def diff_sha(%{commit_sha: commit_sha}), do: commit_sha

  defp tracked_files(params), do: params |> Map.get(:tracked_files) |> List.wrap() |> Enum.uniq()
  defp paths(params), do: params |> Map.get(:paths) |> Scope.patterns()

  defp decide(project, params, commit_sha) do
    baseline_sha = Map.get(params, :baseline_sha)

    cond do
      params.decided_modules == [] ->
        {:nothing_left, nothing_left_attrs(project, params, commit_sha, baseline_sha)}

      is_nil(baseline_sha) ->
        {:fallback, Map.get(params, :fallback_reason) || :no_baseline, %{}}

      true ->
        select(project, params, commit_sha, baseline_sha)
    end
  end

  # Nothing to decide, so no diff and no rules: only what hashing skipped,
  # counted once the baseline is confirmed.
  defp nothing_left_attrs(_project, params, _commit_sha, nil),
    do: %{reason: to_string(Map.get(params, :fallback_reason) || :no_baseline)}

  defp nothing_left_attrs(project, params, commit_sha, baseline_sha) do
    case resolve(project, scope(params, commit_sha), baseline_sha) do
      {:ok, baseline} ->
        skipped_modules = skipped_modules(project, params, baseline)
        module_skipped = total(skipped_modules)

        %{
          baseline_run_ids: baseline.run_ids,
          skipped_modules: skipped_modules,
          requested_count: module_skipped,
          skipped_count: module_skipped
        }

      {:fallback, reason, extra} ->
        Map.put(extra, :reason, to_string(reason))
    end
  end

  # The baseline runs' tests in each module the client skipped because its
  # hash matched. No rule decides them, so they're counted, never listed.
  defp skipped_modules(project, params, baseline) do
    Decision.module_counts(project.id, baseline.record, params.skipped_modules)
  end

  defp total(skipped_modules), do: skipped_modules |> Map.values() |> Enum.sum()

  defp scope(params, commit_sha) do
    %{
      commit_sha: commit_sha,
      parent_shas: Map.get(params, :parent_shas) || [],
      ancestor_shas: Map.get(params, :ancestor_shas) || [],
      platform: Map.get(params, :platform),
      scheme: BuildSystem.scheme(params)
    }
  end

  defp select(project, params, commit_sha, baseline_sha) do
    dirty? = Map.get(params, :dirty) == true
    diff_sha = diff_sha(%{dirty: dirty?, commit_sha: commit_sha, id: params.run_id})

    with {:ok, committed_files, changed_files_count} <- changed_files(project, params, diff_sha, baseline_sha),
         :ok <- within_diff_limit(changed_files_count, Map.get(params, :server_diff) == true),
         {:ok, baseline} <- resolve(project, scope(params, commit_sha), baseline_sha) do
      {changed_files, _diff_sha, baseline_checkout} =
        over_baseline_checkout(project, params, baseline, committed_files, changed_files_count, diff_sha)

      # A dirty checkout's diff isn't the commit's files.
      if not dirty?,
        do:
          write_file_changes(
            project,
            baseline.repository_id,
            commit_sha,
            baseline_sha,
            committed_files,
            changed_files_count
          )

      skipped_modules = skipped_modules(project, params, baseline)

      # Changed files outside the project's coverage paths neither fall back
      # nor select a test. The diff the decision matches against stays whole:
      # evidence outside the paths was never stored, so no file set holds them.
      diff = changed_files
      changed_files = Scope.filter(Scope.new(paths(params)), changed_files)

      case Decision.tracked_path(project, changed_files, tracked_files(params), paths(params)) do
        nil ->
          request = %{
            commit_sha: commit_sha,
            diff: diff,
            baseline_tracked_digest: baseline_checkout.tracked_digest,
            git_branch: Map.get(params, :git_branch) || "",
            scheme: BuildSystem.scheme(params),
            platform: Map.get(params, :platform) || "",
            requested_modules: params.decided_modules,
            tracked_files: tracked_files(params),
            paths: paths(params),
            before: DateTime.utc_now()
          }

          {:selected, Map.put(baseline, :dirty, baseline_checkout.dirty),
           Decision.decide(project, request, baseline.record, changed_files), skipped_modules}

        # Default selective testing runs every test of the modules left.
        %{path: path, pattern: pattern} ->
          extra =
            project
            |> fallback_counts(params, baseline, skipped_modules)
            |> Map.merge(%{
              baseline_dirty: baseline_checkout.dirty,
              matched_path: path,
              matched_pattern: pattern,
              rules_version: TestImpactAnalysis.rules_version(),
              rule_trace: TestImpactAnalysis.tracked_trace()
            })

          {:fallback, :tracked_file_changed, extra}
      end
    else
      {:diff_fallback, reason} -> {:fallback, reason, diff_fallback_attrs(project, params, commit_sha, baseline_sha)}
      fallback -> fallback
    end
  end

  # A baseline whose runs came from a dirty checkout: its uncommitted files
  # are laid over the diff from its commit (`Checkout.overlay/2`), and the
  # result, which isn't the commit's diff, is stored under the run, apart
  # from the diff from the commit a dirty checkout already stored there,
  # since a diff is read by key alone. Its tracked digest is what
  # confirmations must match (`TestEvidence`).
  defp over_baseline_checkout(project, params, baseline, changed_files, count, diff_sha) do
    with id when is_binary(id) <- Map.get(baseline.record, :dirty_impact_run_id),
         %{complete: true, files: files, tracked_files: patterns, paths: paths} <-
           Map.get(Storage.checkouts(project.id, [id]), id) do
      overlaid = Checkout.overlay(changed_files, files)

      run_sha =
        diff_sha(%{baseline_dirty: true, commit_sha: Map.get(params, :commit_sha) || params.head_sha, id: params.run_id})

      matcher = TrackedFiles.matcher(project, patterns, paths)

      :ok =
        Storage.put_diff(%{
          project_id: project.id,
          commit_sha: run_sha,
          baseline_sha: baseline.sha,
          changed_files: overlaid,
          changed_files_count: count - length(changed_files) + length(overlaid)
        })

      {overlaid, run_sha, %{dirty: true, tracked_digest: Checkout.tracked_digest(files, matcher)}}
    else
      _ -> {changed_files, diff_sha, %{dirty: false, tracked_digest: ""}}
    end
  end

  # Without a diff the rules can't run, so every test of the modules left
  # runs: counted like a rule fallback once the baseline is confirmed.
  defp diff_fallback_attrs(project, params, commit_sha, baseline_sha) do
    case resolve(project, scope(params, commit_sha), baseline_sha) do
      {:ok, baseline} -> fallback_counts(project, params, baseline, skipped_modules(project, params, baseline))
      {:fallback, _reason, extra} -> extra
    end
  end

  defp fallback_counts(project, params, baseline, skipped_modules) do
    module_skipped = total(skipped_modules)
    requested = project.id |> Decision.module_counts(baseline.record, params.decided_modules) |> total()

    %{
      baseline_run_ids: baseline.run_ids,
      skipped_modules: skipped_modules,
      requested_count: requested + module_skipped,
      selected_count: requested,
      skipped_count: module_skipped
    }
  end

  # The client sends the diff only when the baseline request said it isn't
  # stored. `diff_sha` is what it's stored under (`diff_sha/1`). A server
  # diff that couldn't be taken records why the client's files weren't
  # stored, when it says so. One that was is stored like a client's, since
  # the commits' file changes it came from can be rewritten or expire, and
  # carry reads the checkout's blobs from stored diffs.
  defp changed_files(_project, %{server_diff: :unavailable} = params, _diff_sha, _baseline_sha),
    do: {:diff_fallback, Map.get(params, :fallback_reason) || :diff_unavailable}

  defp changed_files(project, params, commit_sha, baseline_sha) do
    case Map.get(params, :changed_files) do
      nil ->
        case Storage.get_diff(project.id, commit_sha, baseline_sha) do
          {:ok, diff} -> {:ok, diff.changed_files, diff.changed_files_count}
          {:error, :not_found} -> {:diff_fallback, :diff_unavailable}
        end

      files ->
        files =
          Enum.map(
            files,
            &Map.merge(%{blob: nil, affected_modules: nil}, Map.take(&1, [:path, :status, :blob, :affected_modules]))
          )

        # The client's count can only say the list was cut short.
        count = max(Map.get(params, :changed_files_count) || 0, length(files))

        :ok =
          Storage.put_diff(%{
            project_id: project.id,
            commit_sha: commit_sha,
            baseline_sha: baseline_sha,
            changed_files: files,
            changed_files_count: count
          })

        {:ok, files, count}
    end
  end

  # Only a client's inline diff is capped: released clients send at most the
  # first 5,000 files. The server's own diff is stored and decided whole.
  defp within_diff_limit(count, false) when count > @changed_files_limit, do: {:diff_fallback, :diff_too_large}
  defp within_diff_limit(_count, _server_diff?), do: :ok

  @doc """
  Writes the file changes of those of `shas` that have a stored diff from
  the project's runs requests, against a baseline whose file changes are
  written, so the client isn't asked to upload their listings. Returns the
  SHAs written.
  """
  def write_file_changes(project, repository_id, shas) do
    project.id
    |> stored_diffs(shas)
    |> Enum.group_by(& &1.commit_sha)
    |> Enum.filter(fn {sha, diffs} ->
      Enum.any?(diffs, fn diff ->
        write_file_changes(project, repository_id, sha, diff.baseline_sha, diff.changed_files, diff.changed_files_count) ==
          :written
      end)
    end)
    |> Enum.map(&elem(&1, 0))
  end

  defp stored_diffs(project_id, shas), do: best_effort(shas, [], fn -> Storage.list_diffs(project_id, shas) end)

  # A clean checkout's whole diff against a baseline whose file changes are
  # written gives the commit's files (`Tuist.GitHistory.FileChanges.write_from_diff/5`).
  # Best effort: when it doesn't apply or fails, the client uploads the
  # commit's listing as it would otherwise.
  defp write_file_changes(project, repository_id, sha, baseline_sha, changed_files, changed_files_count) do
    best_effort(sha, :failed, fn ->
      if changed_files_count == length(changed_files) do
        limit = GitHistory.settings(project).commit_file_limit
        FileChanges.write_from_diff(repository_id, sha, baseline_sha, changed_files, limit)
      else
        :incomplete
      end
    end)
  end

  defp best_effort(shas, failed, fun) do
    fun.()
  rescue
    error ->
      Logger.warning(
        "Writing the file changes of #{inspect(shas)} from a selection diff failed: #{Exception.message(error)}"
      )

      failed
  end

  defp resolve(project, scope, baseline_sha) do
    case Baselines.resolve(project, scope, baseline_sha: baseline_sha) do
      {:ok, baseline} -> {:ok, baseline}
      {:error, reason} -> {:fallback, reason, %{baseline_sha: nil}}
    end
  end

  defp record_selection(attrs, baseline, decisions) do
    decisions = with_names(decisions)

    module_skipped = total(attrs.skipped_modules)
    {selected, skipped} = decisions |> Map.values() |> Enum.split_with(&(&1.decision == :selected))

    attrs =
      attrs
      |> Map.merge(Decision.encode(decisions))
      |> Map.merge(%{
        outcome: "selected",
        baseline_run_ids: baseline.run_ids,
        baseline_dirty: Map.get(baseline, :dirty, false),
        rule_trace: TestImpactAnalysis.rule_trace(decisions),
        requested_count: map_size(decisions) + module_skipped,
        selected_count: length(selected),
        skipped_count: length(skipped) + module_skipped
      })

    with {:ok, run} <- Storage.create_run(attrs) do
      skipped_tests = skip_entries(selected ++ skipped, MapSet.new(selected, & &1.test_case_id), whole_modules?(run))
      {:ok, %{run: run, skipped_tests: skipped_tests}}
    end
  end

  # A skipped test without a name can't go on a skip list, so it runs.
  defp with_names(decisions) do
    Map.new(decisions, fn
      {id, %{decision: :skipped, name: name} = test} when name in [nil, ""] ->
        {id, %{test | decision: :selected, reason: :undecided, matched_path: nil}}

      entry ->
        entry
    end)
  end

  @doc """
  The skip list of an unsharded run: the tests in scope not selected, as
  `%{module, suite, name}`. With `whole_modules?` (`whole_modules?/1`), a
  module none of whose tests is selected and that gained no file is one
  `%{module}` instead. A test the baseline didn't run isn't in scope, so it's
  never on the list and runs.
  """
  def skip_entries(tests, selected_ids, whole_modules? \\ true) do
    tests
    |> Enum.group_by(& &1.module_name)
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.flat_map(fn {module, tests} ->
      {selected, skipped} = Enum.split_with(tests, &MapSet.member?(selected_ids, &1.test_case_id))

      cond do
        skipped == [] -> []
        whole_modules? and selected == [] and not added?(skipped) -> [%{module: module}]
        true -> test_entries(skipped)
      end
    end)
  end

  @doc """
  Whether the run's skip list may skip a module whole, a `%{module}` entry
  for a module none of whose tests is selected. Only when the server knows
  that module gained no file, since a file it gained can add tests the
  server has never seen, which a module entry would skip too:

  - a client's diff names the modules each added file belongs to
    (`affected_modules`), and `Decision.decide/4` keeps a matched path on
    the skipped tests of a module that gained one (`added?/1`);
  - on Mix a module is defined in one file, so a new file defines a new
    module, which no entry names, and a test added to an existing module
    changes its file, which selects it.

  A diff the server took from stored commit files (`server_diff`) names no
  modules, so on any other build system each skipped test is listed.
  """
  def whole_modules?(%{build_system: "mix"}), do: true
  def whole_modules?(%{server_diff: true}), do: false
  def whole_modules?(_run), do: true

  @doc """
  The skip list of one shard of a plan that distributes the impact run
  `run_id`:

  - a regular shard runs `own_suites` (`{module, suite}`) with
    `-only-testing`, so its list is the tests in them not selected;
  - the catch-all shard, given the suites the other shards own
    (`other_suites`), runs every suite but those. Its list skips the modules
    none of whose tests is selected (when `whole_modules?/1` allows it), the
    other shards' suites (`%{module, suite}`), and the tests not selected in
    every other suite.

  Nil when the run doesn't exist or isn't a selection.
  """
  def shard_skip(project_id, run_id, own_suites, other_suites \\ nil) do
    case named_decision(project_id, run_id) do
      {tests, selected_ids, whole_modules?} ->
        case other_suites do
          nil ->
            tests
            |> Enum.filter(&MapSet.member?(own_suites, {&1.module_name, &1.suite_name}))
            |> Enum.reject(&MapSet.member?(selected_ids, &1.test_case_id))
            |> test_entries()

          other_suites ->
            catch_all_skip(tests, selected_ids, other_suites, whole_modules?)
        end

      nil ->
        nil
    end
  end

  @doc """
  The skip list of the impact run `run_id`, as the runs request returned it
  (`skip_entries/2`): what a shard of a plan that distributes the selection
  by module reads, keeping the entries of the tests it runs. Nil when the run
  doesn't exist or isn't a selection.
  """
  def skipped_tests(project_id, run_id) do
    case named_decision(project_id, run_id) do
      {tests, selected_ids, whole_modules?} -> skip_entries(tests, selected_ids, whole_modules?)
      nil -> nil
    end
  end

  # The stored decision's tests, the skipped ones named, the ids of the
  # selected ones, and whether its list may skip modules whole. A skipped test
  # without a name can't be listed, so it runs.
  defp named_decision(project_id, run_id) do
    with {:ok, %{outcome: "selected"} = run} <- Storage.get_run(project_id, run_id),
         %{tests: tests} <- Decision.stored(project_id, run_id) do
      tests = Enum.map(tests, &named/1)
      selected_ids = for %{decision: :selected} = test <- tests, into: MapSet.new(), do: test.test_case_id
      {tests, selected_ids, whole_modules?(run)}
    else
      _ -> nil
    end
  end

  defp named(%{decision: :skipped, name: name} = test) when name in [nil, ""], do: %{test | decision: :selected}
  defp named(test), do: test

  defp catch_all_skip(tests, selected_ids, other_suites, whole_modules?) do
    other_by_module = Enum.group_by(other_suites, &elem(&1, 0), &elem(&1, 1))

    tests
    |> Enum.group_by(& &1.module_name)
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.flat_map(fn {module, tests} ->
      {selected, skipped} = Enum.split_with(tests, &MapSet.member?(selected_ids, &1.test_case_id))

      if whole_modules? and selected == [] and not added?(skipped) do
        if skipped == [], do: [], else: [%{module: module}]
      else
        suites = for suite <- other_by_module |> Map.get(module, []) |> Enum.sort(), do: %{module: module, suite: suite}

        suites ++ test_entries(Enum.reject(skipped, &MapSet.member?(other_suites, {module, &1.suite_name})))
      end
    end)
  end

  # A skipped test with a matched path is in a module that gained a file
  # (`Decision.decide/4`): the module is never skipped whole, so a test the
  # file adds runs.
  defp added?(skipped), do: Enum.any?(skipped, &(Map.get(&1, :matched_path) not in [nil, ""]))

  defp test_entries(tests) do
    tests
    |> Enum.sort_by(&{&1.module_name, &1.suite_name, &1.name})
    |> Enum.map(&%{module: &1.module_name, suite: &1.suite_name, name: &1.name})
  end

  @doc """
  What a shard plan for the impact run `run_id` balances: its suites with
  selected tests, as `Module/Suite`, each priced at its selected tests'
  average durations (`test_cases.avg_duration`; a test without one counts as
  the median of those with one). `{:ok, %{run_id, granularity: "suite",
  durations}}`, or `{:error, :not_selected}` when the run stored no decision
  (a fallback, or nothing left to select). `{:error, :unavailable}` when the
  run, or the decision of a run that selected tests, can't be read: the id
  names no run of the project, or the run's baseline tests expired. A build system
  whose plans distribute a selection by module
  (`BuildSystem.shard_granularity/1`) gets `{:ok, %{run_id, granularity:
  "module"}}` for any run that exists, whatever its outcome: its
  plan balances the modules the client sends, as without a selection, and
  its shards, which learn the run only from the plan, report it.
  """
  def shard_units(project_id, run_id) do
    case Storage.get_run(project_id, run_id) do
      {:ok, %{build_system: build_system} = run} ->
        case BuildSystem.shard_granularity(build_system) do
          "module" -> {:ok, %{run_id: run_id, granularity: "module"}}
          "suite" -> suite_units(project_id, run)
        end

      {:error, :not_found} ->
        {:error, :unavailable}
    end
  end

  # `Decision.stored/2` is nil for a run without a decision, and for one
  # whose universe changed since.
  defp suite_units(project_id, %{id: run_id} = run) do
    decided? = match?(%{outcome: "selected", baseline_run_ids: [_ | _], requested_modules: [_ | _]}, run)

    case Decision.stored(project_id, run_id) do
      %{tests: tests} ->
        tests = Enum.filter(tests, &(&1.decision == :selected and &1.suite_name != ""))
        known = test_durations(project_id, Enum.map(tests, & &1.test_case_id))
        default = known |> Map.values() |> median(@default_test_duration_ms)

        durations =
          tests
          |> Enum.group_by(&"#{&1.module_name}/#{&1.suite_name}", &Map.get(known, &1.test_case_id, default))
          |> Map.new(fn {unit, durations} -> {unit, Enum.sum(durations)} end)

        {:ok, %{run_id: run_id, granularity: "suite", durations: durations}}

      nil when decided? ->
        {:error, :unavailable}

      nil ->
        {:error, :not_selected}
    end
  end

  defp test_durations(_project_id, []), do: %{}

  defp test_durations(project_id, test_case_ids) do
    test_case_ids
    |> Enum.uniq()
    |> Coverage.id_chunks(1)
    |> Enum.flat_map(fn ids ->
      ClickHouseRepo.all(
        from(t in TestCase,
          where: t.project_id == ^project_id and t.id in ^ids,
          group_by: t.id,
          select: {fragment("toString(?)", t.id), fragment("argMax(?, ?)", t.avg_duration, t.inserted_at)}
        )
      )
    end)
    |> Enum.filter(fn {_id, duration} -> duration > 0 end)
    |> Map.new()
  end

  defp median([], default), do: default

  defp median(values, _default) do
    sorted = Enum.sort(values)
    Enum.at(sorted, div(length(sorted), 2))
  end
end
