defmodule TuistTestSupport.Fixtures.CoverageFixtures do
  @moduledoc """
  Test runs with code coverage, and the repository graph they sit in, for
  the tests of the coverage surfaces.
  """

  import Ecto.Query

  alias Tuist.ClickHouseRepo
  alias Tuist.GitHistory
  alias Tuist.GitHistory.CommitListing
  alias Tuist.GitHistory.CommitParent
  alias Tuist.GitHistory.CommitUpload
  alias Tuist.GitHistory.FileChanges
  alias Tuist.GitHistory.Ref
  alias Tuist.GitHistory.Repository, as: GitRepository
  alias Tuist.GitHistory.Workers.FileChangesWorker
  alias Tuist.IngestRepo
  alias Tuist.Projects
  alias Tuist.Repo
  alias Tuist.Tests
  alias Tuist.Tests.Coverage
  alias Tuist.Tests.Coverage.Commits
  alias Tuist.Tests.CoverageCommit
  alias Tuist.Tests.CoverageFile

  @remote_url "https://github.com/tuist/app"

  @doc "The remote every fixture run reports, so they share one repository per account."
  def remote_url, do: @remote_url

  @doc "The account's repository for the fixture remote, created on first use."
  def repository_id(account, url \\ @remote_url), do: GitHistory.repository_id(account.id, url)

  @doc """
  A commit for `seed_history/2`: `minutes` after an epoch, so a list reads
  oldest to newest. The epoch is fixed unless given; a test that reads a page
  over its default period (the last 30 days) passes one relative to now.
  """
  def commit(sha, parents, minutes, epoch \\ ~U[2026-09-01 00:00:00Z]) do
    %{sha: sha, parents: parents, committed_at: DateTime.add(epoch, minutes * 60, :second)}
  end

  @doc "Stores commits (`commit/3`) in the account's fixture repository and returns its id."
  def seed_history(account, commits, opts \\ []) do
    repository_id = repository_id(account)
    GitHistory.record_commits(repository_id, Keyword.get(opts, :object_format, "sha1"), commits)

    for {branch, sha} <- Keyword.get(opts, :branch_heads, []) do
      GitHistory.record_branch_head(repository_id, branch, sha, "main")
    end

    repository_id
  end

  @doc """
  Stores a commit's file listing in the account's fixture repository, as the
  CLI uploads it from a clean checkout: what the unmeasured files are read
  against. `truncated: true` stores it as cut at the file limit. The file
  changes' write the listing queues runs before it returns.
  """
  def seed_listing(account, sha, paths, opts \\ []) do
    repository_id = repository_id(account)

    GitHistory.record_listing(
      repository_id,
      sha,
      Enum.map(paths, &%{path: &1, git_blob_id: "blob-" <> &1, mode: 0o100644}),
      files_count: length(paths),
      truncated: Keyword.get(opts, :truncated, false)
    )

    write_file_changes(repository_id, sha)
    repository_id
  end

  @doc """
  Runs the file changes' write a stored listing queued
  (`Tuist.GitHistory.Workers.FileChangesWorker`), as the queue would.
  """
  def write_file_changes(repository_id, sha) do
    FileChanges.write(repository_id, sha)
    settle_file_changes(repository_id)
    :ok
  end

  @doc """
  Forgets a commit's stored listing and the place its file changes were
  written at, as when it expired, so a listing recorded again replaces it.
  """
  def forget_listing(repository_id, sha) do
    Repo.delete_all(from(u in CommitUpload, where: u.repository_id == ^repository_id and u.sha == ^sha))
    Repo.delete_all(from(l in CommitListing, where: l.repository_id == ^repository_id and l.sha == ^sha))
    :ok
  end

  @doc "Runs `settle_file_changes/1` for each of the account's repositories."
  def settle_account_file_changes(account_id) do
    from(r in GitRepository, where: r.account_id == ^account_id, select: r.id)
    |> Repo.all()
    |> Enum.each(&settle_file_changes/1)
  end

  @doc """
  Runs the repository's queued file changes' writes
  (`Tuist.GitHistory.Workers.FileChangesWorker`), and those they queue, as the
  queue would.
  """
  def settle_file_changes(repository_id, rounds \\ 50)
  def settle_file_changes(_repository_id, 0), do: raise("file changes' writes keep queueing more")

  def settle_file_changes(repository_id, rounds) do
    jobs =
      Repo.all(
        from(j in Oban.Job,
          where: j.worker == ^Oban.Worker.to_string(FileChangesWorker),
          where: j.state in ["available", "scheduled"],
          where: fragment("(?->>'repository_id')::bigint = ?", j.args, ^repository_id),
          order_by: j.id
        )
      )

    if jobs != [] do
      Repo.delete_all(from(j in Oban.Job, where: j.id in ^Enum.map(jobs, & &1.id)))
      Enum.each(jobs, &FileChangesWorker.perform/1)
      settle_file_changes(repository_id, rounds - 1)
    end

    :ok
  end

  @doc """
  A covered source file for an `xcode_coverage` block: `counts` are the
  execution counts of lines 1..n.
  """
  def file(path, counts, opts \\ []) do
    %{
      path: path,
      git_blob_id: Keyword.get(opts, :git_blob_id, "blob-" <> path),
      targets: Keyword.get(opts, :targets, ["App"]),
      is_test: Keyword.get(opts, :is_test, false),
      covered_lines: Enum.count(counts, &(&1 > 0)),
      executable_lines: length(counts),
      line_numbers: Enum.to_list(1..length(counts)//1),
      execution_counts: counts,
      functions: []
    }
  end

  @doc """
  Creates a test run carrying coverage for `files` and returns it as stored.
  `attrs` override the run's fields; `:partial` marks the coverage partial,
  and `:platform` names the platform it ran on.
  The run reports the fixture remote unless `git_remote_url_origin` says
  otherwise, and its commit's coverage is republished at once, as the
  `CommitWorker` would (`recompute: false` leaves that out).
  """
  def run_with_coverage(project, account, files, attrs \\ %{}) do
    {partial, attrs} = Map.pop(attrs, :partial, false)
    {recompute, attrs} = Map.pop(attrs, :recompute, true)
    {platform, attrs} = Map.pop(attrs, :platform)

    {:ok, run} =
      Tests.create_test(
        Map.merge(
          %{
            id: UUIDv7.generate(),
            project_id: project.id,
            account_id: account.id,
            duration: 1000,
            status: "success",
            scheme: "App",
            git_branch: "main",
            git_commit_sha: "abc123",
            git_remote_url_origin: @remote_url,
            ran_at: NaiveDateTime.utc_now(),
            is_ci: true,
            test_modules: [],
            xcode_coverage:
              Map.merge(%{partial: partial, files: files}, if(platform, do: %{platform: platform}, else: %{}))
          },
          attrs
        )
      )

    {:ok, run} = Tests.get_test(run.id)
    # The run's branch may have taken over commits written at another place.
    settle_account_file_changes(account.id)
    if recompute, do: recompute_commit(run)
    run
  end

  @doc "Republishes the run's commit coverage, as the `CommitWorker` does after a run reports."
  def recompute_commit(run) do
    if run.git_commit_sha not in [nil, ""] do
      project = Projects.get_project_by_id(run.project_id)
      Commits.recompute(project, run.git_commit_sha)
      settle_account_file_changes(project.account_id)
    end
  end

  @doc """
  A run's coverage as its shards' latest reports merge it: line totals over
  its product files, and whether a report was partial. Nil when it measured
  nothing.
  """
  def run_summary(project_id, test_run_id, opts \\ []) do
    totals =
      ClickHouseRepo.one(
        from(f in subquery(merged_files(project_id, test_run_id, opts)),
          select: %{covered_lines: sum(f.covered_lines), executable_lines: sum(f.executable_lines)}
        )
      )

    case totals do
      %{executable_lines: executable} when is_integer(executable) and executable > 0 ->
        partial_rows =
          ClickHouseRepo.one(
            from(f in Coverage.report_files_for_runs(project_id, [test_run_id]),
              select: fragment("countIf(?)", f.partial)
            )
          )

        Map.put(totals, :partial, (partial_rows || 0) > 0)

      _ ->
        nil
    end
  end

  @doc "A run's targets with their line totals, least covered first."
  def targets_for_run(project_id, test_run_id, opts \\ []) do
    ClickHouseRepo.all(
      from(f in subquery(merged_files(project_id, test_run_id, opts)),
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

  defp merged_files(project_id, test_run_id, opts),
    do: Coverage.merged_files_query_for_runs(project_id, [test_run_id], Coverage.excluded(project_id, opts))

  @doc "The run's evidence rows (test, suite and target scopes), in scope and path order."
  def evidence_rows(%{id: test_run_id, project_id: project_id}) do
    ClickHouseRepo.all(
      from(f in CoverageFile,
        where: f.project_id == ^project_id and f.test_run_id == ^test_run_id and f.scope_kind != "run",
        order_by: [f.scope_kind, f.scope_id, f.path],
        select: %{
          shard_index: f.shard_index,
          scope_kind: f.scope_kind,
          scope_id: f.scope_id,
          path: f.path,
          covered_lines: f.covered_lines,
          line_numbers: f.line_numbers,
          inserted_at: f.inserted_at
        }
      )
    )
  end

  @doc "The commit a ref's head is at, or nil."
  def branch_head(repository_id, name) do
    Repo.one(from(r in Ref, where: r.repository_id == ^repository_id and r.name == ^name, select: r.head_sha))
  end

  @doc "The stored listing of a commit (its file count and whether it was truncated), or nil."
  def listing(repository_id, sha) do
    Repo.one(from(l in CommitListing, where: l.repository_id == ^repository_id and l.sha == ^sha))
  end

  @doc "A commit's first parent, or nil."
  def first_parent(repository_id, sha) do
    Repo.one(
      from(p in CommitParent,
        where: p.repository_id == ^repository_id and p.child_sha == ^sha and p.position == 0,
        select: p.parent_sha
      )
    )
  end

  @doc """
  Publishes run totals as `Tuist.Tests.Coverage.Workers.TotalsWorker` does:
  the `coverage_reports` ledger row readers find a run's coverage through.
  Missing fields take defaults; the run ran when its totals were recorded.
  """
  def coverage_reports(rows) do
    rows =
      Enum.map(rows, fn row ->
        Map.merge(
          %{
            build_system: "xcode",
            coverage_tool: "",
            coverage_tool_version: "",
            git_object_format: "",
            scheme: "",
            platform: "",
            paths: [],
            git_commit_sha: "",
            partial: false,
            files: 0,
            report_shards: [],
            report_inserted_at: [],
            ran_at: row[:inserted_at],
            git_branch: "",
            pull_request_number: 0,
            git_dirty: false
          },
          row
        )
      end)

    Coverage.record_reports(rows)
    :ok
  end

  @doc """
  Stores a commit's coverage as its fold would leave it, without going
  through ingestion: the measured set, one `coverage_reports` row per entry of
  `:runs` (each a keyword list of `id`, `scheme`, `platform` and `partial`;
  by default a whole run of App on iOS) and, for runs with `evidence: true`
  (the default), a test-scoped `coverage_files` row. `:partial_schemes` sets
  the measured set's. The commit gets a complete file listing, which a
  selection baseline needs, unless `:listing` is `:truncated` or `:none`.
  Returns the run ids.
  """
  def commit_coverage(project, repository_id, sha, opts \\ []) do
    runs =
      for run <- Keyword.get(opts, :runs, [[]]) do
        Keyword.merge([id: UUIDv7.generate(), scheme: "App", platform: "ios", partial: false, evidence: true], run)
      end

    case Keyword.get(opts, :listing, :complete) do
      :none ->
        :ok

      listing ->
        GitHistory.record_listing(repository_id, sha, [], files_count: 0, truncated: listing == :truncated)
        write_file_changes(repository_id, sha)
    end

    Repo.insert!(%CoverageCommit{
      project_id: project.id,
      git_commit_sha: sha,
      repository_id: repository_id,
      committed_at: ~U[2026-09-01 00:00:00.000000Z],
      ran_at: ~U[2026-09-01 00:00:00.000000Z],
      covered_lines: 1,
      executable_lines: 1,
      schemes: runs |> Enum.map(& &1[:scheme]) |> Enum.uniq(),
      partial_schemes: Keyword.get(opts, :partial_schemes, []),
      test_run_ids: Enum.map(runs, & &1[:id])
    })

    now = NaiveDateTime.utc_now()

    coverage_reports(
      for run <- runs do
        %{
          project_id: project.id,
          test_run_id: run[:id],
          scheme: run[:scheme],
          platform: run[:platform],
          git_commit_sha: sha,
          covered_lines: 1,
          executable_lines: 1,
          partial: run[:partial],
          files: 1,
          version: 1,
          inserted_at: now
        }
      end
    )

    evidenced = Enum.filter(runs, & &1[:evidence])

    if evidenced != [] do
      IngestRepo.insert_all(
        CoverageFile,
        for run <- evidenced do
          %{
            project_id: project.id,
            test_run_id: run[:id],
            scope_kind: "test",
            scope_id: "AppTests/CartTests/testAdd()",
            path: "App/Cart.swift",
            git_blob_id: "blob",
            targets: ["App"],
            git_commit_sha: sha,
            covered_lines: 1,
            executable_lines: 1,
            line_numbers: [1],
            execution_counts: [1],
            branch_line_numbers: [],
            branch_covered: [],
            branch_total: [],
            function_names: [],
            function_line_numbers: [],
            function_execution_counts: [],
            function_covered_lines: [],
            function_executable_lines: [],
            inserted_at: now
          }
        end
      )
    end

    Enum.map(runs, & &1[:id])
  end
end
