defmodule Tuist.GitHistory do
  @moduledoc """
  A repository's commit graph, as far back as the history window reaches,
  and the file listing of the commits that were measured.

  Coverage is a property of a commit, so comparisons need to know how commits
  relate, not only which commit a run ran on: a commit's coverage is compared
  with an ancestor of its merge base with the base branch, never with an
  unrelated commit, and a branch's history is the first-parent walk from its
  head. The graph is what proves that ancestry.

  The graph belongs to a **repository** (`Tuist.GitHistory.Repository`), the
  normalized remote a run reports, scoped to the account: several projects
  can share one, and a project's runs may come from more than one. Rows come
  from two sources. The client uploads the commits it can see in its checkout
  (`missing_shas/2` tells it which ones the server lacks, so uploads only add
  what is new and repeating one changes nothing), and the VCS provider fills
  what the client could not send. Both write the same tables.

  Every walk is bounded by the project's settings (`settings/1`): a window in
  days and commits, applied to what is stored and to how far a walk goes.
  Generation numbers (Git's commit-graph ones, computed on write) let a walk
  looking for one of a set of commits stop descending below the lowest of
  them.

  The parent edges are the source of truth: merge bases, ancestry and every
  walk read them. A ref's `ref_id`/`position` on its commits is an index of
  the first-parent tree, derived from the edges and the refs' heads, that
  makes a branch's history and a commit's nearest measured ancestor range
  queries; `rebuild_refs/1` recomputes it from the edges alone. Commit
  coverage keeps copies of a commit's place so trends outlive the graph's
  window; past it those copies are a snapshot that nothing can rebuild.

  A commit's file listing is uploaded once per commit by the first clean
  checkout that measured it (`Tuist.GitHistory.CommitUpload`), and answers
  what files exist at the commit, which of them the project tracks
  (`tracked_files/3`), what blob a path had at an ancestor, and what differs
  between two commits (`changed_files/4`). It is stored as the paths it
  changed on the commit's ref (`Tuist.GitHistory.FileChanges`) and read
  only from there: until that write, the commit's files are not known. A
  listed commit no branch or pull request owns is given a detached ref for
  that (`detach/3`).
  """

  import Ecto.Query

  alias Tuist.Environment
  alias Tuist.GitHistory.Commit
  alias Tuist.GitHistory.CommitListing
  alias Tuist.GitHistory.CommitParent
  alias Tuist.GitHistory.CommitUpload
  alias Tuist.GitHistory.FileChanges
  alias Tuist.GitHistory.Ref
  alias Tuist.GitHistory.Repository
  alias Tuist.Leases
  alias Tuist.Projects.Project
  alias Tuist.Repo
  alias Tuist.Tests.Coverage.Deltas
  alias Tuist.Tests.Coverage.ExcludedPaths

  @defaults %{
    window_days: 365,
    window_commits: 5_000,
    deepen_budget_seconds: 60,
    upload_batch_size: 500,
    commit_file_limit: 200_000
  }

  # The inputs, per build system, that change what tests do without changing
  # a source they compile: dependency pins and manifests, project and build
  # settings, test plans, and the toolchain version. A build system without
  # its own list tracks Xcode's, as every project did before.
  @tracked_file_globs %{
    xcode: [
      "**/Package.resolved",
      "**/Package.swift",
      "**/Project.swift",
      "**/Workspace.swift",
      "**/Tuist.swift",
      "**/Tuist/**",
      "**/*.xcconfig",
      "**/*.xctestplan",
      "**/project.pbxproj",
      "**/Podfile.lock",
      "**/Cartfile.resolved",
      ".xcode-version"
    ],
    mix: [
      "**/mix.exs",
      "**/mix.lock",
      "**/config/**",
      "**/test_helper.exs",
      # A migration changes the schema every database test runs against
      # without its lines showing in a test's coverage.
      "**/priv/repo/migrations/**",
      "**/.tool-versions",
      "**/mise.toml",
      "**/.mise.toml"
    ],
    # The module and workspace files, every package's build file and the
    # Starlark it loads, the flags and Bazel's own version.
    bazel: [
      "MODULE.bazel",
      "MODULE.bazel.lock",
      "WORKSPACE",
      "WORKSPACE.bazel",
      "WORKSPACE.bzlmod",
      "**/BUILD",
      "**/BUILD.bazel",
      "**/*.bzl",
      "**/.bazelrc",
      ".bazelversion",
      "**/.tool-versions",
      "**/mise.toml",
      "**/.mise.toml"
    ],
    cargo: [
      "**/Cargo.toml",
      "**/Cargo.lock",
      "**/build.rs",
      "**/.cargo/config",
      "**/.cargo/config.toml",
      "**/.config/nextest.toml",
      "**/rust-toolchain",
      "**/rust-toolchain.toml",
      "**/.tool-versions",
      "**/mise.toml",
      "**/.mise.toml"
    ],
    # Struo's graph/rules and the Go collector's build inputs. Other adapters
    # retain graph selection until they supply compatible evidence.
    once: [
      "**/struo.toml",
      "**/once.toml",
      "**/*.star",
      "**/go.mod",
      "**/go.sum",
      "**/go.work",
      "**/go.work.sum",
      "**/.tool-versions",
      "**/mise.toml",
      "**/.mise.toml"
    ],
    # Build scripts and their logic, version catalogs, properties, dependency
    # locks, the wrapper's Gradle version and the JDK pins.
    gradle: [
      "**/*.gradle",
      "**/*.gradle.kts",
      "**/gradle.properties",
      "**/*.versions.toml",
      "**/gradle.lockfile",
      "**/gradle-wrapper.properties",
      "**/buildSrc/**",
      "**/build-logic/**",
      "**/.java-version",
      "**/.sdkmanrc",
      "**/.tool-versions",
      "**/mise.toml",
      "**/.mise.toml"
    ]
  }

  @insert_chunk_size 5_000

  # The commits with the place commit coverage follows: none for a detached
  # ref's commits.
  # What a detached ref's name starts with (`detach/3`). Git refuses a colon
  # in a branch name, so no branch or pull request shares it.
  @detached_prefix "detached:"

  @placed_commits """
  SELECT c.repository_id, c.sha, r.id AS ref_id, CASE WHEN r.id IS NULL THEN NULL ELSE c.position END AS position
  FROM git_commits c
  LEFT JOIN git_refs r ON r.id = c.ref_id AND NOT r.detached
  """

  # A listing is only where the commit's file changes are written from.
  @listing_retention_days 2

  @doc "How many days a commit's uploaded listing (`Tuist.GitHistory.CommitUpload`) is kept."
  def listing_retention_days, do: @listing_retention_days

  @doc """
  The history settings in effect for a project: the server defaults (from
  configuration, see `Tuist.Environment.git_history_defaults/1`) with the
  project's own overrides on top.

  - `window_days` and `window_commits`: how far back history is kept, uploaded
    and walked, whichever bound is hit first;
  - `deepen_budget_seconds`: how long a client may spend deepening a shallow
    clone;
  - `upload_batch_size`: commits per upload request;
  - `tracked_file_globs`: the files, beyond the sources a test compiles, whose
    identity a commit's evidence depends on, read off the commit's file
    listing: any change to one refuses carrying evidence forward at that
    commit. Chosen by the project's build system, Xcode's when it has none.
    These are the defaults: a project adds its own, or excludes a default,
    through `Tuist.TestImpactAnalysis.TrackedFiles`;
  - `commit_file_limit`: how many files of a commit's tree a client lists
    before marking the listing truncated.
  """
  def settings(%Project{} = project) do
    defaults = defaults(project.build_system)

    overrides =
      %{
        window_days: project.git_history_window_days,
        window_commits: project.git_history_window_commits
      }
      |> Enum.reject(fn {_key, value} -> is_nil(value) end)
      |> Map.new()

    Map.merge(defaults, overrides)
  end

  def settings(nil), do: defaults(nil)

  defp defaults(build_system) do
    @defaults
    |> Map.put(:tracked_file_globs, Map.get(@tracked_file_globs, build_system, @tracked_file_globs.xcode))
    |> Map.merge(Environment.git_history_defaults())
  end

  @doc """
  The key a remote URL identifies a repository by: host, owner and name,
  lowercased, without the scheme, credentials, port or `.git`. Nil for
  anything that is not a remote (a local path, an empty string).

      iex> Tuist.GitHistory.repository_key("git@github.com:Tuist/tuist.git")
      "github.com/tuist/tuist"
      iex> Tuist.GitHistory.repository_key("https://x-token@github.com/tuist/tuist/")
      "github.com/tuist/tuist"
  """
  def repository_key(url) when is_binary(url) do
    url = String.trim(url)

    uri =
      case Regex.run(~r/^(?:[^@\/]+@)?([^:\/]+):(?!\/\/)(.+)$/, url) do
        [_, host, path] -> %URI{host: host, path: "/" <> path}
        _ -> URI.parse(url)
      end

    with %URI{host: host, path: path} when is_binary(host) and host != "" and is_binary(path) <- uri,
         path = path |> String.trim("/") |> String.replace_suffix(".git", "") |> String.trim("/"),
         true <- path != "" do
      String.downcase("#{host}/#{path}")
    else
      _ -> nil
    end
  end

  def repository_key(_url), do: nil

  @doc """
  The id of the account's repository for a remote URL when one exists,
  without creating it: a repository nothing recorded has no graph to read.
  """
  def existing_repository_id(account_id, url) do
    case repository_key(url) do
      nil -> nil
      key -> Repo.one(from(r in Repository, where: r.account_id == ^account_id and r.key == ^key, select: r.id))
    end
  end

  @doc """
  The id of the account's repository for a remote URL, created on first
  sight, or nil when the URL names no repository.
  """
  def repository_id(account_id, url) do
    case repository_key(url) do
      nil ->
        nil

      key ->
        now = DateTime.truncate(DateTime.utc_now(), :second)

        Repo.insert_all(
          Repository,
          [%{account_id: account_id, key: key, inserted_at: now, updated_at: now}],
          on_conflict: :nothing,
          conflict_target: [:account_id, :key]
        )

        Repo.one!(from(r in Repository, where: r.account_id == ^account_id and r.key == ^key, select: r.id))
    end
  end

  @doc """
  Of the given SHAs, the ones the repository has no commit for, or has one
  for without any parent: a shallow clone lists its boundary commit as a
  root, so it is asked for again until a deeper checkout sends its parents
  (a real root is sent again for nothing).
  """
  def missing_shas(_repository_id, []), do: []

  def missing_shas(repository_id, shas) do
    shas = Enum.uniq(shas)

    known =
      Repo.all(
        from(c in Commit,
          as: :commit,
          where: c.repository_id == ^repository_id and c.sha in ^shas,
          where:
            exists(
              from(p in CommitParent,
                where: p.repository_id == ^repository_id and p.child_sha == parent_as(:commit).sha,
                select: 1
              )
            ),
          select: c.sha
        )
      )

    shas -- known
  end

  @doc """
  Stores commits and their parent edges. Each commit is a map with `sha`,
  `parents` (SHAs, first parent first) and `committed_at`. Commits already
  stored are left as they are, so an upload can be repeated. Generation
  numbers are computed from the parents stored so far and from the batch
  itself, parents first whatever order and dates the batch has, and a
  commit stored before one of its ancestors has its generation, and its
  descendants', raised when the ancestor arrives; a parent that is never
  stored counts as generation 0.
  """
  def record_commits(_repository_id, _object_format, []), do: :ok

  def record_commits(repository_id, object_format, commits) do
    commits = commits |> Enum.uniq_by(& &1.sha) |> Enum.sort_by(& &1.committed_at, DateTime) |> parents_first()
    shas = commits |> Enum.flat_map(&[&1.sha | &1.parents]) |> Enum.uniq()

    known_generations =
      from(c in Commit,
        where: c.repository_id == ^repository_id and c.sha in ^shas,
        select: {c.sha, c.generation}
      )
      |> Repo.all()
      |> Map.new()

    {rows, _generations} =
      Enum.map_reduce(commits, known_generations, fn commit, generations ->
        generation = generation(commit.parents, generations, Map.get(known_generations, commit.sha, 0))
        now = DateTime.truncate(DateTime.utc_now(), :second)

        row = %{
          repository_id: repository_id,
          sha: commit.sha,
          object_format: object_format,
          committed_at: DateTime.truncate(commit.committed_at, :second),
          generation: generation,
          inserted_at: now,
          updated_at: now
        }

        {row, Map.put(generations, commit.sha, generation)}
      end)

    edges =
      Enum.flat_map(commits, fn commit ->
        commit.parents
        |> Enum.with_index()
        |> Enum.map(fn {parent, position} ->
          %{repository_id: repository_id, child_sha: commit.sha, parent_sha: parent, position: position}
        end)
      end)

    # Commits sent again with nothing new below them keep their generation,
    # and so do their descendants.
    renumbered = for row <- rows, row.generation > Map.get(known_generations, row.sha, 0), do: row.sha

    {:ok, :ok} =
      Repo.transaction(fn ->
        rows |> Enum.chunk_every(500) |> Enum.each(&Repo.insert_all(Commit, &1, on_conflict: :nothing))
        edges |> Enum.chunk_every(1_000) |> Enum.each(&Repo.insert_all(CommitParent, &1, on_conflict: :nothing))
        raise_generations(repository_id, renumbered)
        :ok
      end)

    :ok
  end

  # Kahn's algorithm over the batch's own edges, keeping the given order among
  # commits that are ready together. A cycle, which Git cannot produce, leaves
  # its commits at the end in the given order.
  defp parents_first(commits) do
    shas = MapSet.new(commits, & &1.sha)
    batch_parents = fn commit -> commit.parents |> Enum.uniq() |> Enum.filter(&(&1 != commit.sha and &1 in shas)) end

    pending = Map.new(commits, &{&1.sha, length(batch_parents.(&1))})

    children =
      commits
      |> Enum.flat_map(fn commit -> Enum.map(batch_parents.(commit), &{&1, commit}) end)
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    ordered = kahn(Enum.filter(commits, &(pending[&1.sha] == 0)), children, pending, [])
    placed = MapSet.new(ordered, & &1.sha)
    ordered ++ Enum.reject(commits, &MapSet.member?(placed, &1.sha))
  end

  defp kahn([], _children, _pending, ordered), do: Enum.reverse(ordered)

  defp kahn([commit | ready], children, pending, ordered) do
    {unblocked, pending} =
      children
      |> Map.get(commit.sha, [])
      |> Enum.reduce({[], pending}, fn child, {unblocked, pending} ->
        pending = Map.update!(pending, child.sha, &(&1 - 1))
        if pending[child.sha] == 0, do: {[child | unblocked], pending}, else: {unblocked, pending}
      end)

    kahn(Enum.reverse(unblocked, ready), children, pending, [commit | ordered])
  end

  # Git's generation number: one above the highest of the parents' (a parent
  # not stored counts as 0), and never below the generation already stored.
  defp generation(parents, generations, floor) do
    max(floor, 1 + Enum.reduce(parents, 0, &max(Map.get(generations, &1, 0), &2)))
  end

  # A commit stored before one of its ancestors was numbered as if the
  # ancestor were generation 0, and so were its descendants. Given the SHAs
  # whose generation this upload set or raised, renumber their stored
  # descendants until each is above its parents again.
  #
  # The walk collects the descendants as a set, visiting each commit once
  # whatever the number of paths to it, and the new generations are worked
  # out parents first over that set, each parent outside it at its stored
  # generation. Only the commits whose generation went up are written.
  defp raise_generations(_repository_id, []), do: :ok

  defp raise_generations(repository_id, shas) do
    %{rows: rows} =
      Repo.query!(
        """
        WITH RECURSIVE descendants (sha) AS (
          SELECT unnest($2::varchar[])
          UNION
          SELECT p.child_sha
          FROM descendants d
          JOIN git_commit_parents p ON p.repository_id = $1 AND p.parent_sha = d.sha
        )
        SELECT c.sha, c.generation,
          ARRAY(SELECT p.parent_sha FROM git_commit_parents p WHERE p.repository_id = $1 AND p.child_sha = c.sha)
        FROM descendants d
        JOIN git_commits c ON c.repository_id = $1 AND c.sha = d.sha
        """,
        [repository_id, shas]
      )

    descendants = Enum.map(rows, fn [sha, _generation, parents] -> %{sha: sha, parents: parents} end)
    stored = Map.new(rows, fn [sha, generation, _parents] -> {sha, generation} end)

    outside_parents =
      descendants |> Enum.flat_map(& &1.parents) |> Enum.uniq() |> Enum.reject(&Map.has_key?(stored, &1))

    known_generations =
      from(c in Commit,
        where: c.repository_id == ^repository_id and c.sha in ^outside_parents,
        select: {c.sha, c.generation}
      )
      |> Repo.all()
      |> Map.new()
      |> Map.merge(stored)

    {raised, _generations} =
      descendants
      |> parents_first()
      |> Enum.flat_map_reduce(known_generations, fn commit, generations ->
        generation = generation(commit.parents, generations, stored[commit.sha])
        raised = if generation > stored[commit.sha], do: [{commit.sha, generation}], else: []
        {raised, Map.put(generations, commit.sha, generation)}
      end)

    raised
    |> Enum.chunk_every(1_000)
    |> Enum.each(fn chunk ->
      Repo.query!(
        """
        UPDATE git_commits c SET generation = v.generation
        FROM unnest($2::varchar[], $3::integer[]) AS v (sha, generation)
        WHERE c.repository_id = $1 AND c.sha = v.sha AND c.generation < v.generation
        """,
        [repository_id, Enum.map(chunk, &elem(&1, 0)), Enum.map(chunk, &elem(&1, 1))]
      )
    end)
  end

  @doc """
  Records the newest commit seen on a branch, advancing the branch's ref to
  it (`advance_ref/5`): the default branch as the root of the repository's
  first-parent tree, any other branch as forking from it. The head is the
  checkout's commit, and a re-run of an older commit's job checks out that
  commit, so a head the branch already holds leaves it where it is.
  `observed_at` is when the client saw the head (now when it does not say),
  never later than now: a client clock running ahead would otherwise hold
  the ref against every honest observation.
  """
  def record_branch_head(repository_id, branch, sha, default_branch, observed_at \\ nil)

  def record_branch_head(repository_id, branch, sha, default_branch, observed_at)
      when is_binary(branch) and branch != "" and is_binary(sha) and sha != "" do
    parent = if branch == default_branch or default_branch in [nil, ""], do: nil, else: default_branch
    now = DateTime.utc_now()
    observed_at = if observed_at && DateTime.before?(observed_at, now), do: observed_at, else: now

    advance_ref(repository_id, branch, parent, sha,
      only_forward: true,
      observed_at: observed_at,
      root: branch == default_branch
    )
  end

  def record_branch_head(_repository_id, _branch, _sha, _default_branch, _observed_at), do: :ok

  @doc """
  Records the branch heads one run reported (`record_branch_head/5`), the
  default branch's first so the commits it reached are owned when the others
  are placed.

  A pull request's run names its base branch's head beside its own branch's
  (the only kind that does: a push knows no base branch). On a merge
  checkout (`refs/pull/N/merge`) the client reports the checkout's merge
  commit (older clients only when they could not read HEAD^2), which exists
  only in CI and is on no branch: its first parent is the base branch's tip and its
  second the branch's head. Such a head moves the branch to its second
  parent, so the merge commit stays with the pull request's ref (the fold
  places it on `pull/<number>`) and the branch keeps the commits it has. A
  branch's own merge commit (the base merged into it) has the branch's
  previous commit as its first parent and is recorded as it is.
  """
  def record_branch_heads(repository_id, heads, default_branch) do
    {defaults, others} = Enum.split_with(heads, &(&1.branch == default_branch))
    pull_request? = length(Enum.uniq_by(heads, & &1.branch)) > 1

    for head <- defaults ++ others do
      sha = if pull_request?, do: branch_tip(repository_id, head, heads), else: head.sha
      record_branch_head(repository_id, head.branch, sha, default_branch, Map.get(head, :observed_at))
    end

    :ok
  end

  # The second parent of a merge commit whose first parent is another
  # reported branch's head or a commit another branch's ref owns.
  defp branch_tip(repository_id, %{branch: branch, sha: sha}, heads) when is_binary(sha) and sha != "" do
    with [first, second | _] <- parents(repository_id, sha),
         true <- base_commit?(repository_id, first, branch, heads) do
      second
    else
      _ -> sha
    end
  end

  defp branch_tip(_repository_id, head, _heads), do: head.sha

  defp base_commit?(repository_id, sha, branch, heads) do
    Enum.any?(heads, &(&1.branch != branch and &1.sha == sha)) or
      case position(repository_id, sha) do
        {ref_id, _position} -> get_ref(ref_id).name != branch
        nil -> false
      end
  end

  @doc "The ref of a repository by name (a branch, or `pull/<number>`), or nil."
  def ref(repository_id, name), do: Repo.one(from(r in Ref, where: r.repository_id == ^repository_id and r.name == ^name))

  @doc "The ref with the id, or nil."
  def get_ref(nil), do: nil
  def get_ref(ref_id), do: Repo.get(Ref, ref_id)

  @doc "The name of a pull request's ref."
  def pull_request_ref(number), do: "pull/#{number}"

  @doc """
  Where a commit sits on the first-parent tree: `{ref_id, position}` on the
  segment of the branch or pull request that owns it, or nil when none does
  (a detached ref's commit included).
  """
  def position(repository_id, sha) do
    Repo.one(
      from(c in Commit,
        join: r in Ref,
        on: r.id == c.ref_id and not r.detached,
        where: c.repository_id == ^repository_id and c.sha == ^sha,
        select: {c.ref_id, c.position}
      )
    )
  end

  @doc "Whether any of the account's repositories has `default_branch` placed on its graph."
  def default_branch_known?(_account_id, default_branch) when default_branch in [nil, ""], do: false

  def default_branch_known?(account_id, default_branch) do
    Repo.exists?(
      from(r in Ref,
        join: g in Repository,
        on: g.id == r.repository_id,
        where: g.account_id == ^account_id and r.name == ^default_branch and not is_nil(r.head_sha)
      )
    )
  end

  @doc """
  Of `shas`, the ones on `default_branch`'s first-parent history in any of the
  account's repositories. A commit is there once a run sees the branch at it
  or at a descendant, which is also how a merge queue's commit lands: the
  queue moves the branch to the commit it tested.
  """
  def default_branch_shas(_account_id, _default_branch, []), do: []

  def default_branch_shas(_account_id, default_branch, _shas) when default_branch in [nil, ""], do: []

  def default_branch_shas(account_id, default_branch, shas) do
    shas
    |> Enum.uniq()
    |> Enum.chunk_every(@insert_chunk_size)
    |> Enum.flat_map(fn chunk ->
      Repo.all(
        from(c in Commit,
          join: r in Ref,
          on: r.id == c.ref_id,
          join: g in Repository,
          on: g.id == r.repository_id and g.id == c.repository_id,
          where: g.account_id == ^account_id and r.name == ^default_branch and c.sha in ^chunk,
          distinct: true,
          select: c.sha
        )
      )
    end)
  end

  @doc """
  The first-parent chain of a commit down to the first commit a ref owns, as
  `%{sha, depth, ref_id, position}` nearest first: the commits no ref placed
  yet, then the one the chain goes on from along the refs' segments, absent
  when there is none within `:max_depth` (the default `window_commits`). A
  commit a ref owns is its own chain. A detached ref's commits count as
  placed by no ref.
  """
  def first_parents_to_segment(repository_id, sha, opts \\ []) do
    max_depth = Keyword.get(opts, :max_depth) || settings(nil).window_commits

    repository_id
    |> walk(sha, false, [], max_depth)
    |> Enum.map(fn
      %{detached: true} = row -> %{sha: row.sha, depth: row.depth, ref_id: nil, position: nil}
      row -> Map.delete(row, :detached)
    end)
  end

  @doc """
  The commits a ref owns, newest first, as `{sha, position, committed_at}`:
  the default branch's first-parent history, or what another ref added above
  its fork. `:limit` caps them (200 by default); `:at_or_below`, `:below` and
  `:above` bound the positions and `:since`/`:until` when the commits were
  made (`DateTime`); `order: :asc` reads them oldest first. `:refine`
  narrows the query further, and such a read is planned for its own values
  each time (`prepare: :unnamed`): how many of the ref's commits a
  refinement keeps varies by project, and a cached generic plan, which
  can't know it, reads every commit in the period to sort them.
  """
  def ref_commits(ref_id, opts \\ []) do
    ref_id
    |> ref_commits_query(opts)
    |> order_by([c], [{^Keyword.get(opts, :order, :desc), c.position}])
    |> limit(^Keyword.get(opts, :limit, 200))
    |> select([c], {c.sha, c.position, c.committed_at})
    |> Repo.all(ref_commits_repo_opts(opts))
  end

  @doc "Whether the ref owns a commit within the bounds `ref_commits/2` takes."
  def ref_commits?(ref_id, opts), do: ref_id |> ref_commits_query(opts) |> Repo.exists?(ref_commits_repo_opts(opts))

  defp ref_commits_repo_opts(opts), do: if(is_function(Keyword.get(opts, :refine), 1), do: [prepare: :unnamed], else: [])

  defp ref_commits_query(ref_id, opts) do
    Enum.reduce(opts, from(c in Commit, as: :ref_commit, where: c.ref_id == ^ref_id), fn
      {:at_or_below, position}, query -> where(query, [c], c.position <= ^position)
      {:below, position}, query -> where(query, [c], c.position < ^position)
      {:above, position}, query -> where(query, [c], c.position > ^position)
      {:since, nil}, query -> query
      {:since, since}, query -> where(query, [c], c.committed_at >= ^since)
      {:until, nil}, query -> query
      {:until, until}, query -> where(query, [c], c.committed_at <= ^until)
      {:refine, refine}, query when is_function(refine, 1) -> refine.(query)
      _option, query -> query
    end)
  end

  @doc """
  Advances a ref to a new head, keeping every commit's place on the
  first-parent tree: the head's first-parent chain is walked back to the
  first commit the ref, or the ref it forks from, already owns.

  - The ref's own commit: an append. What the ref held above it was
    rewritten (a force-push) and is released; the new commits follow it.
    When a merge on that chain brings the released commits in through
    another parent (a branch that merged the ref into itself and was then
    pushed onto it), the ref follows that parent instead and keeps them.
  - Its parent's commit: a fork, or a rebase. The ref's commits are released
    and it forks there.
  - Nothing: how the head connects to the ref is unknown (a shallow clone's
    boundary commit, or history beyond the window). A ref that owns nothing
    yet numbers the walked history from the oldest commit; one that does
    keeps it, and the new commits go above it.

  Only the default branch takes over commits another ref owns (a
  fast-forward merge): that ref is released and advanced again from its own
  head, forking above them. Any other ref stops at the first commit some ref
  owns, so two refs never trade commits back and forth; one that stops on a
  sibling's commit forks where the sibling does and owns only what it added.
  Every ref takes over the commits a detached ref holds (`detach/3`), and a
  detached ref that lost commits, or whose fork was released, is dropped.

  `parent` names the ref this one forks from (nil for the default branch,
  with `root: true`; nil without it leaves the parent as it is). A ref
  whose parent changes, a branch that became the default one included, is
  released and placed again at its current head under the new parent before
  it moves, so it no longer forks from a ref it does not belong to.
  With `only_forward: true` a head the ref already owns, or an ancestor of
  its current head, leaves it as it is: a late report of an older commit
  does not move the ref back, even once another ref took that commit over.

  `:observed_at` is when the head was seen on the ref: a run's time for a
  fold, the client's for a branch head. An observation older than the one
  that last moved the ref leaves it as it is, so neither a late report of a
  commit a force-push rewrote (which is no ancestor of the new head) nor a
  refold of an old commit moves the ref back. The walk is bounded by
  `:max_depth` (the default `window_commits`). A head the graph does not
  know yet is recorded without positions.
  """
  def advance_ref(repository_id, name, parent, head_sha, opts \\ [])

  # A detached ref is the server's to place: a client naming one would move
  # it, or make a ref `detach/3` then takes for its own.
  def advance_ref(_repository_id, @detached_prefix <> _sha, _parent, _head_sha, _opts), do: :ok

  def advance_ref(repository_id, name, parent, head_sha, opts) do
    observed_at = opts |> Keyword.get(:observed_at) |> utc_usec()

    {:ok, :ok} =
      refs_transaction(
        repository_id,
        fn ->
          parent_id = parent && upsert_ref(repository_id, parent).id
          ref = upsert_ref(repository_id, name, parent_id)

          if not stale?(ref, observed_at) do
            {ref, replaced} = reparent(repository_id, ref, parent_id, head_sha, opts)

            touched =
              cond do
                not known?(repository_id, head_sha) ->
                  Repo.update_all(from(r in Ref, where: r.id == ^ref.id), set: [head_sha: head_sha, updated_at: now()])
                  observe(ref, observed_at)
                  []

                Keyword.get(opts, :only_forward, false) and behind?(repository_id, ref, head_sha) ->
                  []

                true ->
                  touched = advance(repository_id, ref, head_sha, is_nil(ref.parent_ref_id), opts)
                  observe(ref, observed_at)
                  touched
              end

            moved = replaced ++ touched
            sync_coverage(repository_id, moved)
            FileChanges.enqueue_moved(repository_id, moved)
          end

          :ok
        end,
        timeout: to_timeout(minute: 2)
      )

    :ok
  end

  @doc """
  Recomputes every ref's commits and positions from the parent edges and the
  refs' heads, the index `advance_ref/5` keeps as heads move: every position
  is released and each ref is advanced again to its head through the same
  path, the default branch first (it takes over what its first parents
  reach) and then the other refs in the order they were created, which is
  the order they first claimed commits in. The copies commit coverage keeps
  follow. Returns how many refs were placed and how many commits they own.

  For repairing the index after a bug or a change to how refs are placed,
  in a release with `bin/tuist eval "Tuist.GitHistory.rebuild_refs(<repository id>)"`.
  A ref that kept its commits through a merge's other parent (see
  `advance_ref/5`) is first advanced to the commit it held below each such
  merge, oldest first, so it follows the merges again.
  """
  def rebuild_refs(repository_id, opts \\ []) do
    {:ok, result} =
      refs_transaction(
        repository_id,
        fn ->
          via = merge_followed(repository_id)

          Repo.update_all(from(c in Commit, where: c.repository_id == ^repository_id and not is_nil(c.ref_id)),
            set: [ref_id: nil, position: nil]
          )

          # Their commits are placed again as their file changes are written.
          Repo.delete_all(from(r in Ref, where: r.repository_id == ^repository_id and r.detached))
          Repo.update_all(from(r in Ref, where: r.repository_id == ^repository_id), set: [fork_position: 0])

          refs =
            Repo.all(
              from(r in Ref,
                where: r.repository_id == ^repository_id and not is_nil(r.head_sha),
                order_by: [asc: not is_nil(r.parent_ref_id), asc: r.id],
                select: r.id
              )
            )

          placed =
            Enum.count(refs, fn ref_id ->
              ref = get_ref(ref_id)

              if known?(repository_id, ref.head_sha) do
                # Through the commits it held below each merge it followed, so
                # it follows them again rather than its head's first parents.
                replay(repository_id, ref, Map.get(via, ref_id, []) ++ [ref.head_sha], opts)
                true
              end
            end)

          sync_coverage(repository_id)
          FileChanges.enqueue_moved(repository_id)

          owned =
            Repo.aggregate(from(c in Commit, where: c.repository_id == ^repository_id and not is_nil(c.ref_id)), :count)

          %{refs: placed, commits: owned}
        end,
        timeout: Keyword.get(opts, :timeout, to_timeout(minute: 10))
      )

    result
  end

  defp replay(repository_id, %Ref{id: ref_id, parent_ref_id: parent_id}, heads, opts),
    do: Enum.each(heads, &advance(repository_id, get_ref(ref_id), &1, is_nil(parent_id), opts))

  # Per ref, oldest first, each commit it holds that the commit right above
  # it on the ref reaches as a merge's other parent rather than its first:
  # where the ref followed a merge (`follow_held/7`).
  defp merge_followed(repository_id) do
    %{rows: rows} =
      Repo.query!(
        """
        SELECT ref_id, below_sha FROM (
          SELECT c.ref_id, c.sha, c.position,
                 LAG(c.sha) OVER w AS below_sha, LAG(c.position) OVER w AS below_position
          FROM git_commits c
          JOIN git_refs r ON r.id = c.ref_id AND NOT r.detached
          WHERE c.repository_id = $1
          WINDOW w AS (PARTITION BY c.ref_id ORDER BY c.position)
        ) held
        WHERE below_position = position - 1
          AND EXISTS (
            SELECT 1 FROM git_commit_parents p
            WHERE p.repository_id = $1 AND p.child_sha = held.sha AND p.position > 0 AND p.parent_sha = held.below_sha
          )
          AND NOT EXISTS (
            SELECT 1 FROM git_commit_parents p
            WHERE p.repository_id = $1 AND p.child_sha = held.sha AND p.position = 0 AND p.parent_sha = held.below_sha
          )
        ORDER BY ref_id, position
        """,
        [repository_id]
      )

    Enum.group_by(rows, fn [ref_id, _sha] -> ref_id end, fn [_ref_id, sha] -> sha end)
  end

  @refs_lease_ttl to_timeout(second: 15)

  # Runs `fun` in a transaction holding the repository's ref lease
  # (`Tuist.Leases`, key `git_refs:<id>`), returning what `Repo.transaction/2`
  # returns. The lease is taken before the transaction opens and released
  # after it ends, so a writer waiting for another (polling, up to
  # `:timeout`) holds no transaction or connection, and a holder that dies
  # leaves a lease that expires rather than a lock. The work keeps its own
  # transaction: positions, rows and listing markers still commit together.
  #
  # The lease's last renewal is the transaction's last statement: a holder
  # that lost its lease (it ran past the lease's time without renewing, and
  # another took it) raises there and rolls back instead of committing over
  # the new holder's moves. With `wait: false` it returns `{:error, :busy}`
  # at once when another holds the lease; waiting past `:timeout` raises.
  #
  # A holder that takes the lock again (a ref move syncing coverage) joins
  # its own transaction. The lock must be the outermost transaction: released
  # before an outer one commits, it would let another writer interleave.
  defp refs_transaction(repository_id, fun, opts) do
    timeout = Keyword.fetch!(opts, :timeout)
    held = {__MODULE__, :refs_lease, repository_id}

    if Process.get(held) do
      Repo.transaction(fun, timeout: timeout)
    else
      if Repo.in_transaction?(),
        do: raise(ArgumentError, "the ref lock of repository #{repository_id} must not be taken inside a transaction")

      key = "git_refs:#{repository_id}"
      wait? = Keyword.get(opts, :wait, true)

      key
      |> Leases.with_lease(
        fn holder ->
          Process.put(held, holder)

          try do
            Repo.transaction(
              fn ->
                result = fun.()

                if Leases.renew(key, holder, @refs_lease_ttl) == :lost,
                  do: raise("The ref lease of repository #{repository_id} was lost before its work committed")

                result
              end,
              timeout: timeout
            )
          after
            Process.delete(held)
          end
        end,
        ttl: @refs_lease_ttl,
        wait: if(wait?, do: timeout, else: 0)
      )
      |> case do
        :busy when wait? -> raise "Timed out waiting for the ref lease of repository #{repository_id}"
        :busy -> {:error, :busy}
        result -> result
      end
    end
  end

  @doc """
  Runs `fun` holding the repository's ref lock, so no commit changes place
  meanwhile, in a transaction of its own. With `wait: false` it returns
  `:busy` at once when another holds the lock. A `Repo.rollback/1` in `fun`
  returns its value. The lock is a lease (`refs_transaction/3`): waiting for
  it holds no connection.
  """
  def with_refs_lock(repository_id, fun, opts \\ []) do
    case refs_transaction(repository_id, fun, Keyword.put(opts, :timeout, to_timeout(minute: 5))) do
      {:ok, result} -> result
      {:error, reason} -> reason
    end
  end

  @doc """
  A place's chain as ranges of positions per ref, nearest first: its ref up
  to the position (`:at`) or just below it (`:below`), then each ref it
  forks from up to the fork, each above its own fork (`lo`, 0 for a ref that
  forks from none). Each segment also says when the ref's file
  changes expire (`expires_at`, nil when none were written on it) and the
  ref's compaction floor (`floor`, `Tuist.GitHistory.FileChanges.compact/1`):
  below it a path keeps only its newest row, so nothing reads there.
  """
  def chain({ref_id, position}, which) do
    hi = if which == :at, do: position, else: position - 1

    # The ref and its ancestors in one query; a ref met twice (a cycle, which
    # no write makes) ends the chain, as does the depth bound.
    %{rows: rows} =
      Repo.query!(
        """
        WITH RECURSIVE up (id, parent_ref_id, fork_position, expires_at, floor, depth) AS (
          SELECT id, parent_ref_id, fork_position, file_changes_expires_at, file_changes_floor, 0
          FROM git_refs WHERE id = $1
          UNION ALL
          SELECT r.id, r.parent_ref_id, r.fork_position, r.file_changes_expires_at, r.file_changes_floor, up.depth + 1
          FROM up JOIN git_refs r ON r.id = up.parent_ref_id
          WHERE up.depth < 1000
        )
        SELECT id, parent_ref_id IS NOT NULL, fork_position, expires_at, floor FROM up ORDER BY depth
        """,
        [ref_id]
      )

    case rows do
      [] ->
        [%{ref_id: ref_id, lo: 0, hi: hi, expires_at: nil, floor: 0}]

      [[_id, forks?, fork, expires_at, floor] | parents] ->
        own = %{ref_id: ref_id, lo: lo(forks?, fork), hi: hi, expires_at: expires_at, floor: floor}

        {segments, _seen, _hi} =
          Enum.reduce_while(parents, {[own], MapSet.new([ref_id]), fork}, fn
            [id, parent_forks?, parent_fork, parent_expires, parent_floor], {acc, seen, child_fork} ->
              segment = %{
                ref_id: id,
                lo: lo(parent_forks?, parent_fork),
                hi: child_fork,
                expires_at: parent_expires,
                floor: parent_floor
              }

              if MapSet.member?(seen, id),
                do: {:halt, {acc, seen, child_fork}},
                else: {:cont, {[segment | acc], MapSet.put(seen, id), parent_fork}}
          end)

        Enum.reverse(segments)
    end
  end

  # A forking ref's commits all sit above its fork, so its rows at or below
  # it belong to none of them: a former root's, once it forks (`adopt/2`),
  # or rows its compaction kept. They are never read over its parent's.
  defp lo(true, fork), do: fork
  defp lo(false, _fork), do: 0

  defp stale?(%Ref{head_observed_at: %DateTime{} = current}, %DateTime{} = observed_at),
    do: DateTime.before?(observed_at, current)

  defp stale?(_ref, _observed_at), do: false

  defp observe(_ref, nil), do: :ok

  defp observe(ref, observed_at),
    do: Repo.update_all(from(r in Ref, where: r.id == ^ref.id), set: [head_observed_at: observed_at])

  defp utc_usec(nil), do: nil
  defp utc_usec(%DateTime{} = at), do: at |> DateTime.shift_zone!("Etc/UTC") |> usec()
  defp utc_usec(%NaiveDateTime{} = at), do: at |> DateTime.from_naive!("Etc/UTC") |> usec()

  defp usec(%DateTime{microsecond: {value, _precision}} = at), do: %{at | microsecond: {value, 6}}

  # The ref already holds the commit, or had it in its history before
  # another ref took it over (a fast-forward of the default branch).
  defp behind?(repository_id, ref, head_sha) do
    position_ref(repository_id, head_sha) == ref.id or
      (is_binary(ref.head_sha) and ref.head_sha != head_sha and
         not is_nil(nearest_ancestor(repository_id, ref.head_sha, [head_sha])))
  end

  defp position_ref(repository_id, sha) do
    case position(repository_id, sha) do
      {ref_id, _position} -> ref_id
      nil -> nil
    end
  end

  # A new ref is created with the parent; an existing one keeps its own
  # (`reparent/5` moves it). A ref named as someone's parent is created as a
  # root until it is advanced with a parent of its own.
  defp upsert_ref(repository_id, name, parent_ref_id \\ nil) do
    now = now()

    Repo.insert_all(
      Ref,
      [
        %{
          repository_id: repository_id,
          name: name,
          parent_ref_id: parent_ref_id,
          fork_position: 0,
          inserted_at: now,
          updated_at: now
        }
      ],
      on_conflict: :nothing,
      conflict_target: [:repository_id, :name]
    )

    ref(repository_id, name)
  end

  # Moves the ref under the parent (none with `root: true`) when it forks
  # from another: its commits were placed against the old parent, so they are
  # released and the ref is placed again at its current head, taking over its
  # history as the default branch does when it becomes the root.
  defp reparent(repository_id, ref, parent_id, head_sha, opts) do
    if move?(repository_id, ref, parent_id, head_sha, Keyword.get(opts, :root, false)),
      do: move(repository_id, ref, parent_id, opts),
      else: {ref, []}
  end

  defp move?(_repository_id, %Ref{parent_ref_id: parent_id}, parent_id, _head_sha, _root?), do: false
  defp move?(_repository_id, %Ref{id: id}, id, _head_sha, _root?), do: false
  defp move?(_repository_id, _ref, nil, _head_sha, false), do: false
  defp move?(repository_id, ref, nil, head_sha, true), do: rootable?(repository_id, ref, head_sha)
  defp move?(_repository_id, ref, parent_id, _head_sha, _root?), do: not forks_from?(parent_id, ref.id, MapSet.new())

  # A ref becomes the root only when the history of every other root it
  # replaces is part of its own: the root's head is an ancestor of the new
  # head (the newer ref wins at the same head, as after a rename). Two
  # projects naming different default branches for one repository then
  # settle on one root instead of handing it back and forth.
  defp rootable?(repository_id, ref, head_sha) do
    from(r in Ref,
      where:
        r.repository_id == ^repository_id and is_nil(r.parent_ref_id) and not r.detached and
          not is_nil(r.head_sha) and r.id != ^ref.id,
      select: {r.id, r.head_sha}
    )
    |> Repo.all()
    |> Enum.all?(fn
      {id, ^head_sha} -> id < ref.id
      {_id, root_head} -> not is_nil(nearest_ancestor(repository_id, head_sha, [root_head]))
    end)
  end

  # Whether the ref forks, directly or not, from the other: moving that one
  # under this one would make a cycle.
  defp forks_from?(nil, _ancestor_id, _seen), do: false
  defp forks_from?(ancestor_id, ancestor_id, _seen), do: true

  defp forks_from?(ref_id, ancestor_id, seen) do
    if MapSet.member?(seen, ref_id),
      do: false,
      else:
        forks_from?(
          Repo.one(from(r in Ref, where: r.id == ^ref_id, select: r.parent_ref_id)),
          ancestor_id,
          MapSet.put(seen, ref_id)
        )
  end

  defp move(repository_id, ref, parent_id, opts) do
    Repo.update_all(from(r in Ref, where: r.id == ^ref.id), set: [parent_ref_id: parent_id])
    ref = %{ref | parent_ref_id: parent_id}
    released = release(ref.id)

    placed =
      if is_binary(ref.head_sha) and known?(repository_id, ref.head_sha),
        do: advance(repository_id, ref, ref.head_sha, is_nil(parent_id), opts),
        else: []

    {get_ref(ref.id), released ++ placed}
  end

  # The SHAs whose place changed: the ones it numbered and the ones it
  # released, its re-forked losers' included.
  defp advance(repository_id, %Ref{} = ref, head_sha, takeover?, opts) do
    max_depth = Keyword.get(opts, :max_depth) || settings(nil).window_commits
    anchor_ref_ids = Enum.reject([ref.id, ref.parent_ref_id], &is_nil/1)
    walk = walk(repository_id, head_sha, takeover?, anchor_ref_ids, max_depth)
    anchor = Enum.find(walk, &anchored?(&1, ref, takeover?))
    {walk, anchor} = follow_held(repository_id, ref, takeover?, anchor_ref_ids, max_depth, walk, anchor)
    anchor_depth = if anchor, do: anchor.depth, else: length(walk)

    {base, fork, held, released} = settle(ref, anchor)

    orphans = orphans(ref, held, released)

    new = Enum.filter(walk, &(&1.depth < anchor_depth))

    {detached, losers} =
      new
      |> Enum.reject(&(is_nil(&1.ref_id) or &1.ref_id == ref.id))
      |> Enum.uniq_by(& &1.ref_id)
      |> Enum.split_with(& &1.detached)

    losers = Enum.map(losers, & &1.ref_id)
    adopted = if takeover?, do: adopt(ref, losers), else: []
    losers = Enum.uniq(losers ++ adopted ++ orphans)
    lost = Enum.flat_map(losers, &release/1) ++ drop_detached(Enum.map(detached, & &1.ref_id))
    number(repository_id, ref.id, new, base + anchor_depth)

    Repo.update_all(from(r in Ref, where: r.id == ^ref.id),
      set: [head_sha: head_sha, fork_position: fork, updated_at: now()]
    )

    # A ref that lost commits to a fast-forward forks again above them, and
    # one whose fork was released forks again below. A re-fork never takes
    # commits over, so the re-forks end.
    reforked =
      for %Ref{head_sha: loser_head} = loser <- Enum.map(losers, &get_ref/1), loser_head do
        advance(repository_id, loser, loser_head, false, opts)
      end

    Enum.concat([released, lost, Enum.map(new, & &1.sha) | reforked])
  end

  # A head whose first parents reach the ref below commits it holds would
  # release them, as a force-push does. When a merge on the way brings those
  # commits in through another parent instead (a branch that merged the ref
  # into itself and was then pushed onto it), the ref follows that parent and
  # keeps them, as if the merge had been made on the ref. The topmost such
  # merge whose parent reaches the highest held commit wins; a head that no
  # longer reaches the held commits through any merge releases them as before.
  defp follow_held(repository_id, %Ref{id: ref_id} = ref, takeover?, anchor_ref_ids, max_depth, walk, anchor) do
    with %{ref_id: ^ref_id, position: position, depth: anchor_depth} <- anchor,
         top when is_integer(top) and top > position <-
           Repo.one(from(c in Commit, where: c.ref_id == ^ref_id, select: max(c.position))),
         {merge_depth, sub, sub_anchor} <-
           repository_id
           |> merge_parents(Enum.filter(walk, &(&1.depth < anchor_depth)))
           |> Enum.reduce_while(nil, fn {merge_depth, parent_sha}, best ->
             sub = walk(repository_id, parent_sha, takeover?, anchor_ref_ids, max_depth - merge_depth - 1)

             case Enum.find(sub, &anchored?(&1, ref, takeover?)) do
               %{ref_id: ^ref_id, position: ^top} = found ->
                 {:halt, {merge_depth, sub, found}}

               %{ref_id: ^ref_id, position: p} = found when p > position ->
                 {:cont, higher(best, {merge_depth, sub, found})}

               _ ->
                 {:cont, best}
             end
           end) do
      shift = &%{&1 | depth: &1.depth + merge_depth + 1}
      {Enum.filter(walk, &(&1.depth <= merge_depth)) ++ Enum.map(sub, shift), shift.(sub_anchor)}
    else
      _ -> {walk, anchor}
    end
  end

  # The candidate reaching the higher held commit; the topmost merge on a tie.
  defp higher({_, _, %{position: kept}} = best, {_, _, %{position: found}}) when kept >= found, do: best
  defp higher(_best, candidate), do: candidate

  # The walked merges' parents other than the first, as `{merge depth, parent
  # sha}`, the topmost merge first.
  defp merge_parents(_repository_id, []), do: []

  defp merge_parents(repository_id, walked) do
    depths = Map.new(walked, &{&1.sha, &1.depth})

    from(p in CommitParent,
      where: p.repository_id == ^repository_id and p.child_sha in ^Map.keys(depths) and p.position > 0,
      select: {p.child_sha, p.position, p.parent_sha}
    )
    |> Repo.all()
    |> Enum.sort_by(fn {child, position, _parent} -> {depths[child], position} end)
    |> Enum.map(fn {child, _position, parent} -> {depths[child], parent} end)
  end

  # The refs forking above what the ref still holds (a force-push released
  # the commits they fork from), which fork again like the losers, in the
  # order they were created. Only a release can leave a fork above it.
  defp orphans(_ref, _held, []), do: []

  defp orphans(ref, held, _released) do
    Repo.all(
      from(r in Ref,
        where: r.parent_ref_id == ^ref.id and not r.detached and r.fork_position > ^held and not is_nil(r.head_sha),
        order_by: r.id,
        select: r.id
      )
    )
  end

  # A root whose commits the root took over (the default branch changed) is
  # no root any more: it forks from the root, and so do the refs that forked
  # from it, which fork again with it rather than from a ref that now holds
  # nothing. Returns those refs.
  defp adopt(_ref, []), do: []

  defp adopt(ref, loser_ids) do
    roots = Repo.all(from(r in Ref, where: r.id in ^loser_ids and is_nil(r.parent_ref_id), select: r.id))

    if roots == [] do
      []
    else
      {_count, children} =
        Repo.update_all(from(r in Ref, where: r.parent_ref_id in ^roots and not r.detached, select: r.id),
          set: [parent_ref_id: ref.id]
        )

      Repo.update_all(from(r in Ref, where: r.id in ^roots), set: [parent_ref_id: ref.id])
      Enum.sort(children)
    end
  end

  # Where the ref's new commits start, where it forks, and the position it
  # still holds up to, from the commit the walk stopped at, releasing what the
  # ref no longer holds.
  defp settle(ref, nil) do
    case Repo.one(from(c in Commit, where: c.ref_id == ^ref.id, select: max(c.position))) do
      nil -> {0, 0, 0, []}
      top -> {top, ref.fork_position, top, []}
    end
  end

  defp settle(%{id: ref_id} = ref, %{ref_id: ref_id, position: position}) do
    {position, ref.fork_position, position, release(ref_id, position)}
  end

  defp settle(%{parent_ref_id: parent_id} = ref, %{ref_id: parent_id, position: position}) do
    {position, position, 0, release(ref.id)}
  end

  # A sibling's commit: fork where the sibling forked.
  defp settle(ref, anchor) do
    released = release(ref.id)
    sibling = get_ref(anchor.ref_id)
    fork = if sibling.parent_ref_id == ref.parent_ref_id, do: sibling.fork_position, else: 0
    {fork, fork, 0, released}
  end

  # The default branch walks through other refs' commits, taking them over,
  # until it reaches its own; any other ref stops at the first owned commit.
  defp anchored?(%{ref_id: nil}, _ref, _takeover?), do: false
  defp anchored?(%{detached: true}, _ref, _takeover?), do: false
  defp anchored?(%{ref_id: ref_id}, ref, true), do: ref_id in [ref.id, ref.parent_ref_id]
  defp anchored?(_row, _ref, false), do: true

  # The first-parent chain of `head_sha` down to the first commit a ref owns,
  # or, with `takeover?`, the first one one of `anchor_ref_ids` owns. A
  # detached ref's commits are passed like unowned ones, unless the walk is
  # for a detached ref, which forks from any ref.
  defp walk(repository_id, head_sha, takeover?, anchor_ref_ids, max_depth, through_detached? \\ true) do
    %{rows: rows} =
      Repo.query!(
        """
        WITH RECURSIVE chain (sha, depth, ref_id, position, detached) AS (
          SELECT c.sha, 0, c.ref_id, c.position, COALESCE(r.detached, false)
          FROM git_commits c
          LEFT JOIN git_refs r ON r.id = c.ref_id
          WHERE c.repository_id = $1 AND c.sha = $2
          UNION ALL
          SELECT p.parent_sha, ch.depth + 1, c.ref_id, c.position, COALESCE(r.detached, false)
          FROM chain ch
          JOIN git_commit_parents p ON p.repository_id = $1 AND p.child_sha = ch.sha AND p.position = 0
          JOIN git_commits c ON c.repository_id = $1 AND c.sha = p.parent_sha
          LEFT JOIN git_refs r ON r.id = c.ref_id
          WHERE ch.depth < $3
            AND (ch.ref_id IS NULL OR ($6 AND ch.detached) OR ($4 AND ch.ref_id <> ALL ($5::bigint[])))
        )
        SELECT sha, depth, ref_id, position, detached FROM chain ORDER BY depth
        """,
        [repository_id, head_sha, max_depth, takeover?, anchor_ref_ids, through_detached?]
      )

    Enum.map(rows, fn [sha, depth, ref_id, position, detached] ->
      %{sha: sha, depth: depth, ref_id: ref_id, position: position, detached: detached}
    end)
  end

  # Numbers the walked commits on the ref, the one at depth 0 at `top`.
  defp number(repository_id, ref_id, commits, top) do
    Repo.query!(
      """
      UPDATE git_commits c SET ref_id = $2, position = v.position
      FROM unnest($3::varchar[], $4::integer[]) AS v (sha, position)
      WHERE c.repository_id = $1 AND c.sha = v.sha
      """,
      [repository_id, ref_id, Enum.map(commits, & &1.sha), Enum.map(commits, &(top - &1.depth))]
    )
  end

  # Releases the ref's commits above the position, and drops the detached
  # refs that fork from it above there: the place they fork at is gone.
  defp release(ref_id, position \\ 0) do
    {_count, shas} =
      Repo.update_all(from(c in Commit, where: c.ref_id == ^ref_id and c.position > ^position, select: c.sha),
        set: [ref_id: nil, position: nil]
      )

    forks =
      Repo.all(
        from(r in Ref,
          where: r.parent_ref_id == ^ref_id and r.detached and r.fork_position > ^position,
          select: r.id
        )
      )

    shas ++ drop_detached(forks)
  end

  # Deletes the detached refs and the detached refs that fork from them,
  # releasing their commits: the ones still listed are placed again when
  # their file changes are written.
  defp drop_detached([]), do: []

  defp drop_detached(ref_ids) do
    %{rows: rows} =
      Repo.query!(
        """
        WITH RECURSIVE dropped (id) AS (
          SELECT unnest($1::bigint[])
          UNION
          SELECT r.id FROM dropped d JOIN git_refs r ON r.parent_ref_id = d.id AND r.detached
        )
        SELECT id FROM dropped
        """,
        [ref_ids]
      )

    ids = List.flatten(rows)

    {_count, shas} =
      Repo.update_all(from(c in Commit, where: c.ref_id in ^ids, select: c.sha), set: [ref_id: nil, position: nil])

    Repo.delete_all(from(r in Ref, where: r.id in ^ids))
    shas
  end

  @doc """
  Gives a commit no ref owns a place for its file changes
  (`Tuist.GitHistory.FileChanges`): a detached ref
  (`Tuist.GitHistory.Ref`) that forks where the commit's first-parent chain
  reaches a commit a ref owns, holding the commit and the unowned ones in
  between, as a branch advanced to it would. Returns whether it did: not
  when a ref owns the commit, or when the chain reaches no owned commit
  within `:max_depth` (the default `window_commits`), unless `root: true`,
  when the detached ref forks from none and holds the chain from its first
  commit within the window (Git file changes in PostgreSQL, whose detached
  rows expire whatever they fork from). To be called holding the
  repository's ref lock (`with_refs_lock/2`).

  The place is the file changes' alone: `position/2`,
  `first_parents_to_segment/3` and commit coverage see the commit as owned
  by no ref. A branch or pull request advanced through the commit takes it
  over, and the detached ref is dropped then, when the place it forks at is
  released, on `rebuild_refs/1`, and by `prune/2` once its file changes
  expired. The listed commits it held are queued to be written again, which
  places them.
  """
  def detach(repository_id, sha, opts \\ []) do
    unowned? =
      Repo.exists?(from(c in Commit, where: c.repository_id == ^repository_id and c.sha == ^sha and is_nil(c.ref_id)))

    unowned? && detach_unowned(repository_id, sha, opts)
  end

  defp detach_unowned(repository_id, sha, opts) do
    max_depth = Keyword.get(opts, :max_depth) || settings(nil).window_commits
    name = @detached_prefix <> sha

    # Left by a commit that was pruned and uploaded again.
    stale = Repo.all(from(r in Ref, where: r.repository_id == ^repository_id and r.name == ^name, select: r.id))
    released = drop_detached(stale)
    {unowned, owned} = repository_id |> walk(sha, false, [], max_depth, false) |> Enum.split_while(&is_nil(&1.ref_id))
    root? = owned == [] and unowned != [] and Keyword.get(opts, :root, false)
    detached? = match?([_anchor | _], owned) or root?

    if detached?, do: insert_detached(repository_id, name, sha, unowned, owned)

    moved = if detached?, do: released ++ Enum.map(unowned, & &1.sha), else: released
    FileChanges.enqueue_moved(repository_id, List.delete(moved, sha))
    detached?
  end

  # The detached ref forks where the walk reached an owned commit, or from
  # none (a root) below the unowned commits.
  defp insert_detached(repository_id, name, sha, unowned, owned) do
    anchor =
      case owned do
        [anchor | _] -> anchor
        [] -> %{ref_id: nil, position: 0, depth: List.last(unowned).depth + 1}
      end

    now = now()

    {1, [ref]} =
      Repo.insert_all(
        Ref,
        [
          %{
            repository_id: repository_id,
            name: name,
            parent_ref_id: anchor.ref_id,
            fork_position: anchor.position,
            head_sha: sha,
            detached: true,
            inserted_at: now,
            updated_at: now
          }
        ],
        returning: [:id]
      )

    number(repository_id, ref.id, unowned, anchor.position + anchor.depth)
  end

  # A commit's coverage keeps a copy of its place, so a branch's history
  # outlives the graph's window; it follows every move while the commit is in
  # the graph. Only the commits an advance touched can have moved; a rebuild
  # may have moved any of them. A complete commit that moved has its file
  # deltas moved with it (`Tuist.Tests.Coverage.Deltas`).
  defp sync_coverage(repository_id) do
    %{rows: moved} =
      Repo.query!(
        """
        UPDATE coverage_commits cc SET ref_id = c.ref_id, position = c.position
        FROM (#{@placed_commits}) c
        WHERE cc.repository_id = $1 AND c.repository_id = $1 AND c.sha = cc.git_commit_sha
          AND (cc.ref_id IS DISTINCT FROM c.ref_id OR cc.position IS DISTINCT FROM c.position)
        RETURNING cc.project_id, cc.git_commit_sha, cc.complete
        """,
        [repository_id]
      )

    move_deltas(moved)
  end

  @doc """
  Copies the commits' current places onto their coverage rows, under the
  repository's ref lock: an advance that moved one of them either committed
  before (and is read here) or runs after, when the row exists for it to sync.
  """
  def sync_coverage_places(repository_id, shas) do
    {:ok, _result} =
      refs_transaction(repository_id, fn -> sync_coverage(repository_id, shas) end, timeout: to_timeout(minute: 1))

    :ok
  end

  defp sync_coverage(_repository_id, []), do: :ok

  defp sync_coverage(repository_id, shas) do
    %{rows: moved} =
      Repo.query!(
        """
        UPDATE coverage_commits cc SET ref_id = c.ref_id, position = c.position
        FROM (#{@placed_commits}) c
        WHERE cc.repository_id = $1 AND cc.git_commit_sha = ANY ($2::varchar[])
          AND c.repository_id = $1 AND c.sha = cc.git_commit_sha
          AND (cc.ref_id IS DISTINCT FROM c.ref_id OR cc.position IS DISTINCT FROM c.position)
        RETURNING cc.project_id, cc.git_commit_sha, cc.complete
        """,
        [repository_id, Enum.uniq(shas)]
      )

    move_deltas(moved)
  end

  defp move_deltas(moved) do
    for [project_id, sha, true] <- moved, do: Deltas.enqueue(project_id, sha)
    :ok
  end

  defp now, do: DateTime.truncate(DateTime.utc_now(), :second)

  @doc "Whether the repository has a commit stored for the SHA."
  def known?(repository_id, sha) do
    Repo.exists?(from(c in Commit, where: c.repository_id == ^repository_id and c.sha == ^sha))
  end

  @doc "The commit's parents in Git's order, as far as their edges are stored."
  def parents(repository_id, sha) do
    Repo.all(
      from(p in CommitParent,
        where: p.repository_id == ^repository_id and p.child_sha == ^sha,
        order_by: p.position,
        select: p.parent_sha
      )
    )
  end

  @doc """
  The ancestors of a commit, itself included at depth 0, as `{sha, depth}`
  with the shortest depth per SHA. Bounded by `:max_depth` (the default
  `window_commits`) and, when `:min_generation` is given, to commits at or
  above that generation.
  """
  def ancestors(repository_id, sha, opts \\ []) do
    max_depth = Keyword.get(opts, :max_depth) || settings(nil).window_commits
    min_generation = Keyword.get(opts, :min_generation, 0)

    repository_id
    |> reached(sha, min_generation, max_depth, max_depth + 2)
    |> Enum.filter(fn {_sha, depth} -> depth <= max_depth end)
    |> Enum.sort_by(fn {sha, depth} -> {depth, sha} end)
  end

  # The walk produces each edge once and stops at a commit it reached before,
  # so a commit is expanded once per child rather than once per path, and each
  # iteration adds the edges one depth further. `limit` cuts it after whole
  # depths and part of the next one, and the depths counted over what it
  # reached are exact up to the last whole one. A walk cut before `max_depth`
  # runs again with room for as many edges per depth as it saw.
  defp reached(repository_id, sha, min_generation, max_depth, limit) do
    %{rows: rows} =
      Repo.query!(
        """
        WITH RECURSIVE walk (sha, child) AS (
          SELECT $2::varchar, NULL::varchar
          UNION
          SELECT p.parent_sha, p.child_sha
          FROM walk w
          JOIN git_commit_parents p ON p.repository_id = $1 AND p.child_sha = w.sha
          JOIN git_commits c ON c.repository_id = $1 AND c.sha = p.parent_sha
          WHERE c.generation >= $3
        )
        SELECT sha, child FROM walk LIMIT $4
        """,
        [repository_id, sha, min_generation, limit]
      )

    parents = Enum.group_by(rows, fn [_parent, child] -> child end, fn [parent, _child] -> parent end)
    depths = depths(parents, [sha], 0, %{})
    deepest = depths |> Map.values() |> Enum.max()

    if length(rows) < limit or deepest > max_depth do
      depths
    else
      per_depth = div(length(rows), max(deepest, 1)) + 1
      reached(repository_id, sha, min_generation, max_depth, max(limit * 2, (max_depth + 2) * per_depth * 2))
    end
  end

  defp depths(_parents, [], _depth, depths), do: depths

  defp depths(parents, frontier, depth, depths) do
    depths = Enum.reduce(frontier, depths, &Map.put(&2, &1, depth))

    next =
      frontier
      |> Enum.flat_map(&Map.get(parents, &1, []))
      |> Enum.uniq()
      |> Enum.reject(&Map.has_key?(depths, &1))

    depths(parents, next, depth + 1, depths)
  end

  @doc """
  Of `candidates`, the one closest to `sha` along its ancestry (the commit
  itself counts, at distance 0), as `{sha, distance}`, or nil when none is an
  ancestor within the walk bounds. The walk never descends below the lowest
  candidate generation, and does not start when the graph knows none of them.
  """
  def nearest_ancestor(repository_id, sha, candidates, opts \\ [])

  def nearest_ancestor(_repository_id, _sha, [], _opts), do: nil

  def nearest_ancestor(repository_id, sha, candidates, opts) do
    candidates = MapSet.new(candidates)

    min_generation =
      Repo.one(
        from(c in Commit,
          where: c.repository_id == ^repository_id and c.sha in ^MapSet.to_list(candidates),
          select: min(c.generation)
        )
      )

    cond do
      MapSet.member?(candidates, sha) ->
        {sha, 0}

      is_nil(min_generation) ->
        nil

      true ->
        repository_id
        |> ancestors(sha, Keyword.put(opts, :min_generation, min_generation))
        |> Enum.find(fn {ancestor, _depth} -> MapSet.member?(candidates, ancestor) end)
    end
  end

  @doc """
  The merge base of two commits from the stored graph: the common ancestor
  with the smallest combined distance, or nil when the graph does not connect
  them within the walk bounds. Best effort; the client's `git merge-base` is
  authoritative when it can run.
  """
  def merge_base(repository_id, sha_a, sha_b, opts \\ []) do
    ancestors_b = Map.new(ancestors(repository_id, sha_b, opts))

    repository_id
    |> ancestors(sha_a, opts)
    |> Enum.filter(fn {sha, _depth} -> Map.has_key?(ancestors_b, sha) end)
    |> Enum.min_by(fn {sha, depth} -> depth + Map.fetch!(ancestors_b, sha) end, fn -> nil end)
    |> case do
      nil -> nil
      {sha, _depth} -> sha
    end
  end

  @doc """
  Drops commits older than `window_days`, with their parent edges. Edges
  pointing at a dropped commit are kept: they mark where the window ends.
  Detached refs (`detach/3`) whose file changes expired go too.
  """
  def prune(repository_id, window_days) do
    cutoff = DateTime.add(DateTime.utc_now(), -window_days * 86_400, :second)
    with_refs_lock(repository_id, fn -> drop_expired_detached(repository_id) end)

    Repo.transaction(fn ->
      expired =
        from(c in Commit, where: c.repository_id == ^repository_id and c.committed_at < ^cutoff, select: c.sha)

      Repo.delete_all(
        from(p in CommitParent, where: p.repository_id == ^repository_id and p.child_sha in subquery(expired))
      )

      {count, _} =
        Repo.delete_all(from(c in Commit, where: c.repository_id == ^repository_id and c.committed_at < ^cutoff))

      count
    end)
  end

  # A detached ref goes once no commit has file changes kept on it and no
  # ref forks from it, so the refs of a stack go from the top. One made
  # within a day may still be waiting for its write.
  defp drop_expired_detached(repository_id) do
    now = DateTime.utc_now()

    expired =
      Repo.all(
        from(r in Ref,
          as: :ref,
          where: r.repository_id == ^repository_id and r.detached and r.updated_at < ^DateTime.add(now, -1, :day),
          where:
            not exists(
              from(l in CommitListing,
                where: l.repository_id == parent_as(:ref).repository_id and l.changes_ref_id == parent_as(:ref).id,
                where: l.changes_expires_at > ^now
              )
            ),
          where: not exists(from(f in Ref, where: f.parent_ref_id == parent_as(:ref).id)),
          select: r.id
        )
      )

    if expired != [] do
      drop_detached(expired)
      drop_expired_detached(repository_id)
    end
  end

  @doc """
  Of the given SHAs, the ones whose file listing the repository lacks: it
  has none, or one whose files expired before the commit's file changes
  were written from it, or whose file changes expired since. A commit whose
  file changes are current (`Tuist.GitHistory.FileChanges.current/2`) is
  not missing either way: one written from a selection diff has no staged
  files. A truncated listing is not missing while the coverage file detail
  is kept: uploading it again would stop at the same limit.
  """
  def missing_listings(_repository_id, []), do: []

  def missing_listings(repository_id, shas) do
    shas = Enum.uniq(shas)

    stored =
      Repo.all(
        from(l in CommitListing,
          where: l.repository_id == ^repository_id and l.sha in ^shas,
          where: ^stored_listing(),
          select: l.sha
        )
      )

    missing = shas -- stored
    missing -- FileChanges.current_among(repository_id, missing)
  end

  @doc """
  Those of `shas` whose files a client uploaded as a diff
  (`record_upload/4`) that can't be read yet: the write from it is queued
  (another write held the repository's lock, a part is still missing), so
  `missing_listings/2` leaves them out, but no read of their files finds
  them until the job writes them.
  """
  def pending_files(_repository_id, []), do: []

  def pending_files(repository_id, shas) do
    staged =
      Repo.all(
        from(u in CommitUpload,
          where: u.repository_id == ^repository_id and u.sha in ^shas,
          distinct: true,
          select: u.sha
        )
      )

    staged -- FileChanges.current_among(repository_id, staged)
  end

  @doc false
  def stored_listing do
    now = DateTime.utc_now()
    truncated_cutoff = DateTime.add(now, -(Environment.coverage_retention_days().files - 1), :day)

    dynamic(
      [l],
      l.staged and
        (l.inserted_at >= ^listing_cutoff() or (not is_nil(l.changes_expires_at) and l.changes_expires_at > ^now) or
           (l.truncated and l.inserted_at >= ^truncated_cutoff))
    )
  end

  @doc """
  Whether the commit's whole file listing is known, so a path missing from
  it is not in the commit: its file changes are written where it sits
  (`Tuist.GitHistory.FileChanges`). Not when the client stopped at the file
  limit (`truncated`), which writes none.
  """
  def listing_complete?(repository_id, sha), do: complete_listings(repository_id, [sha]) != []

  @doc "Those of `shas` whose whole file listing is known (`listing_complete?/2`)."
  def complete_listings(repository_id, shas), do: FileChanges.current_among(repository_id, shas)

  # A day early: a listing's parts are inserted before the row that marks it
  # stored, and each part expires on its own.
  defp listing_cutoff, do: DateTime.add(DateTime.utc_now(), -(@listing_retention_days - 1), :day)

  @doc """
  Stores part of a commit's file listing: `files` are maps with `path`,
  `git_blob_id` and `mode`. The client sends a large listing in several
  requests and marks the last with `complete: true`, which records the
  listing as stored (`truncated:` when the client stopped at the limit).
  Repeating a request changes nothing: rows replace their equals and the
  listing row is written once, and again only once it is no longer stored
  (`missing_listings/2`) or when it was written from a selection diff,
  without staged files.
  """
  def record_listing(repository_id, sha, files, opts \\ []) do
    # A stored listing is not asked for again; an upload repeated anyway
    # stages nothing more, once its parts add up to its file count.
    if listing_staged?(repository_id, sha) do
      :ok
    else
      files =
        Enum.map(
          files,
          &%{path: Map.fetch!(&1, :path), git_blob_id: Map.get(&1, :git_blob_id) || "", mode: Map.get(&1, :mode) || 0}
        )

      FileChanges.stage_listing_part(repository_id, sha, files)

      if Keyword.get(opts, :complete, true) do
        files_count = Keyword.get_lazy(opts, :files_count, fn -> FileChanges.staged_count(repository_id, sha) end)
        mark_listed(repository_id, sha, files_count, opts)
      end
    end

    :ok
  end

  defp listing_staged?(repository_id, sha) do
    files_count =
      Repo.one(
        from(l in CommitListing,
          where: l.repository_id == ^repository_id and l.sha == ^sha,
          where: ^stored_listing(),
          select: l.files_count
        )
      )

    not is_nil(files_count) and FileChanges.staged_count(repository_id, sha) >= files_count
  end

  defp mark_listed(repository_id, sha, files_count, opts) do
    Repo.insert_all(
      CommitListing,
      [
        %{
          repository_id: repository_id,
          sha: sha,
          files_count: files_count,
          truncated: Keyword.get(opts, :truncated, false),
          inserted_at: DateTime.truncate(DateTime.utc_now(), :second)
        }
      ],
      on_conflict:
        from(l in CommitListing,
          where: ^dynamic(not (^stored_listing())),
          update: [
            set: [
              files_count: fragment("EXCLUDED.files_count"),
              truncated: fragment("EXCLUDED.truncated"),
              staged: true,
              base_sha: nil,
              diff_count: nil,
              inserted_at: fragment("EXCLUDED.inserted_at")
            ]
          ]
        ),
      conflict_target: [:repository_id, :sha]
    )

    if not Keyword.get(opts, :truncated, false), do: FileChanges.enqueue(repository_id, sha)
  end

  @doc """
  Stores a commit's files as a client uploaded them
  (`Tuist.GitHistory.Upload`) and writes its file changes: the whole tree
  (`base_sha` nil, `entries` maps with `path`, `git_blob_id` and `mode`), or
  the change from `base_sha`, a commit whose file changes are current
  (`Tuist.GitHistory.FileChanges.bases/4`; `entries` with `status` too).
  `entries` is read once, in bounded parts. Returns `:written` once the
  commit's files can be read; `:queued` when the write could not finish now
  (another write of the repository, a part still missing, a commit
  no ref owns yet), which a job finishes; or `:rejected` when the diff no
  longer applies to the base's files (its file changes expired, or it adds
  a path the base has), and the client uploads the tree instead.

  A commit whose files are already known (`missing_listings/2` leaves it
  out) is left as it is: `:written`, or, when an earlier diff's write is
  still queued (`pending_files/2`), that write is tried again.
  """
  def record_upload(repository_id, sha, entries, base_sha \\ nil, storage_key \\ nil) do
    if missing_listings(repository_id, [sha]) == [],
      do: known(repository_id, sha),
      else: FileChanges.record_upload(repository_id, sha, entries, base_sha, storage_key)
  end

  @doc """
  Whether the upload at `storage_key` is staged for a commit
  (`Tuist.GitHistory.CommitUpload`): its object is kept until the listing
  retention, since a commit that moves is written again from it.
  """
  def upload_staged?(repository_id, storage_key) do
    Repo.exists?(from(u in CommitUpload, where: u.repository_id == ^repository_id and u.storage_key == ^storage_key))
  end

  defp known(repository_id, sha) do
    if pending_files(repository_id, [sha]) == [], do: :written, else: write_uploaded(repository_id, sha)
  end

  # The request writes the commit's files itself, so a selection right after
  # finds them; whatever it couldn't finish goes to the job.
  defp write_uploaded(repository_id, sha) do
    case FileChanges.write(repository_id, sha) do
      result when result in [:written, :current] ->
        :written

      :rejected ->
        :rejected

      _other ->
        FileChanges.enqueue(repository_id, sha)
        :queued
    end
  end

  @doc """
  The files of a commit with their blobs, by path, optionally narrowed to
  the paths one glob pattern matches (`match:` a pattern from
  `Tuist.Tests.Coverage.ExcludedPaths.pattern/1`), read from its file
  changes once they are written where it sits
  (`Tuist.GitHistory.FileChanges.current/2`); empty until then.
  """
  def commit_files(repository_id, sha, opts \\ []) do
    case FileChanges.current(repository_id, sha) do
      nil -> []
      place -> repository_id |> FileChanges.files(place, Keyword.take(opts, [:match])) |> Enum.sort_by(& &1.path)
    end
  end

  @doc """
  The files of a commit directly inside any of `directories`, as
  `Path.dirname/1` names them (`.` for the root), with their blobs.
  """
  def files_in(_repository_id, _sha, []), do: []

  def files_in(repository_id, sha, directories) do
    case FileChanges.current(repository_id, sha) do
      nil -> []
      place -> FileChanges.files(repository_id, place, directories: directories)
    end
  end

  @doc """
  The tracked files of a commit for a project: the paths in the commit's
  listing that the tracked globs (`settings/1`) match, with their blobs.
  Empty when the project tracks nothing or the commit's files are not known.
  """
  def tracked_files(%Project{} = project, repository_id, sha) do
    case settings(project).tracked_file_globs do
      [] -> []
      globs -> commit_files(repository_id, sha, match: ExcludedPaths.pattern(globs))
    end
  end

  @doc """
  The blob of each of `paths` at a commit, keyed by path; a path the commit
  lacks is absent, and every path while the commit's files are not known.
  """
  def blobs_at(_repository_id, _sha, []), do: %{}

  def blobs_at(repository_id, sha, paths) do
    case FileChanges.current(repository_id, sha) do
      nil -> %{}
      place -> FileChanges.blobs(repository_id, place, paths)
    end
  end

  @doc """
  The files that differ between two commits, by path, as
  `%{path:, from:, to:}` with the blob at each commit, nil where it lacks
  the path, or `:unknown` unless both commits' whole listings are known
  (`listing_complete?/2`). Narrowed to the paths `:match` (a pattern from
  `Tuist.Tests.Coverage.ExcludedPaths.pattern/1`) matches, to the files
  directly inside `:directories`, or to `:paths`. Only the paths with a row
  on one commit's chain and not the other's are read.
  """
  def changed_files(repository_id, from_sha, to_sha, opts \\ []) do
    case {FileChanges.current(repository_id, from_sha), FileChanges.current(repository_id, to_sha)} do
      {from, to} when not is_nil(from) and not is_nil(to) -> FileChanges.changed(repository_id, from, to, opts)
      _places -> :unknown
    end
  end
end
