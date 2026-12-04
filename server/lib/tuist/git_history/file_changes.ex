defmodule Tuist.GitHistory.FileChanges do
  @moduledoc """
  A listed commit's files, stored as the paths it changed
  (`Tuist.GitHistory.FileChange`) rather than as its whole listing.

  A commit takes part once its listing is stored whole (not truncated) and a
  ref owns it; one no branch or pull request owns is given a detached ref
  when it is written (`Tuist.GitHistory.detach/3`), forking where its first
  parents reach a commit a ref owns. Its rows are keyed by its place on the
  first-parent tree and read along its **chain**
  (`Tuist.GitHistory.chain/2`): its ref up to its position, then each ref it
  forks from up to the fork, the nearer ref winning for a path. A commit's
  files are each path's newest row along its chain, without the paths whose
  newest row has no blob.

  The rows a commit writes are what its listing changes from what the chain
  holds just below it: a row per path whose blob or mode differs, and a row
  without a blob per path below it the listing no longer has. The first
  listed commit of a chain writes every file.

  Listings arrive in any order, and a commit written below others would
  change what they read. So every write that adds or removes rows first
  gives the written commits right above the place (`above/3`) a row of their
  own for each path involved, holding what they read until then. Their
  files stay what their listings said, and the paths between two commits'
  rows are at least the paths that differ between them.

  The place a commit's rows were written for is kept on its listing
  (`changes_ref_id`, `changes_position`), with how many rows it holds
  (`changes_count`): what a ref's commits add up to since some position is
  what reading its files from there costs. A commit whose place changed (a
  fast-forward, a rebuild of the refs) is queued again and written at the
  new place from its listing, or, once the listing expired, from the rows it
  left at the old one. Only rows that would move up their own ref (a rebuild
  placed a commit below them) are not copied but retired: every commit above
  would be copied onto the rows of the next, so those commits' files are
  unknown until they are listed again. The listing is kept for days
  (`Tuist.GitHistory.listing_retention_days/0`): a commit not written by
  then is listed again by its next run.

  The rows of a ref that forks from none are kept. Any other ref's rows
  expire together, since a commit's files read every row below it:
  `changes_expires_at` on the listing says until when. That is the file
  retention after the ref was last renewed: a write on a ref whose rows have
  less than half of it left gives them all of it again, so a branch that
  keeps receiving commits (a development or release branch) keeps its rows.

  One repository's writes run one at a time, under its ref lock, so a
  commit's place holds while its rows are written against what is stored
  below it.
  """

  import Ecto.Query

  alias Tuist.ClickHouseRepo
  alias Tuist.Environment
  alias Tuist.GitHistory
  alias Tuist.GitHistory.Commit
  alias Tuist.GitHistory.CommitDiff
  alias Tuist.GitHistory.CommitFile
  alias Tuist.GitHistory.CommitListing
  alias Tuist.GitHistory.FileChange
  alias Tuist.GitHistory.Ref
  alias Tuist.GitHistory.Workers.FileChangesWorker
  alias Tuist.IngestRepo
  alias Tuist.Repo

  # A write reads back the rows of the statement before it, on whichever
  # replica it reaches, so each statement returns once the replicas have its
  # rows: `auto` is a majority, which is all of them up to two replicas. With
  # one of them away the statement fails and the job comes back.
  #
  # A statement also reads the listing twice, its files and their count
  # (`@complete`), and the count only vouches for the files when both read
  # the same parts. A server whose `compatibility` is older than 25.12 takes a
  # snapshot per subquery, so a listing part landing between the two (a
  # replica still fetching the last part of an upload) passed the count while
  # the files lacked it, and the write recorded a partial listing as whole.
  @one_snapshot [enable_shared_storage_snapshot_in_query: 1]
  @replicated [insert_quorum: "auto", insert_quorum_timeout: 10_000, select_sequential_consistency: 1] ++ @one_snapshot
  @changed "(l.git_blob_id != s.git_blob_id OR l.mode != s.mode)"
  @complete """
  (
    SELECT uniqExact(path) FROM git_commit_files WHERE repository_id = {repository_id:Int64} AND sha = {sha:String}
  ) = {files_count:UInt64}
  """
  @kept ~U[2100-01-01 00:00:00Z]
  @regular_file 0o100644
  # A statement names the commits above it writes for, and ClickHouse bounds
  # its syntax tree (`max_ast_elements`, 50,000): each takes about 90 of
  # them, and more the further up a chain of forks it sits.
  @above_chunk 200
  @columns "repository_id, ref_id, position, generation, sha, path, git_blob_id, mode, expires_at, row_version, is_deleted"

  @doc "Queues the commit's file changes to be written at its place."
  def enqueue(repository_id, sha), do: FileChangesWorker.enqueue(repository_id, sha)

  @doc """
  Queues the listed commits whose file changes are not written at the place
  they hold, lowest position first and those no ref owns last (they fork
  from the others), the newest of them first, so it takes the ones below it
  along on its detached ref: all of the repository's, or those among `shas`.
  """
  def enqueue_moved(repository_id, shas \\ nil)

  def enqueue_moved(_repository_id, []), do: :ok

  def enqueue_moved(repository_id, shas) do
    query =
      from(l in CommitListing,
        join: c in Commit,
        on: c.repository_id == l.repository_id and c.sha == l.sha,
        where: l.repository_id == ^repository_id and not l.truncated,
        where: fragment("(?, ?) IS DISTINCT FROM (?, ?)", l.changes_ref_id, l.changes_position, c.ref_id, c.position),
        order_by: [asc_nulls_last: c.position, desc: c.generation],
        select: l.sha
      )

    query = if shas, do: where(query, [l], l.sha in ^Enum.uniq(shas)), else: query
    query |> Repo.all() |> Enum.each(&enqueue(repository_id, &1))
  end

  @doc """
  Queues, in every repository, the listed commits whose file changes are not
  written at the place they hold although they can be: a commit whose
  listing is still stored, and one with rows kept at a place it no longer
  holds. Their write was lost (its job failed every attempt, or never ran),
  since one that is queued is folded into its job. Returns how many were
  queued.

  A commit no ref owns is among them: its write gives it a detached ref,
  unless its first parents still reach no commit a ref owns.
  """
  def enqueue_unwritten do
    now = DateTime.utc_now()

    unwritten =
      Repo.all(
        from(l in CommitListing,
          join: c in Commit,
          on: c.repository_id == l.repository_id and c.sha == l.sha,
          where: not l.truncated,
          where:
            is_nil(c.ref_id) or
              fragment("(?, ?) IS DISTINCT FROM (?, ?)", l.changes_ref_id, l.changes_position, c.ref_id, c.position),
          where: (l.staged and l.inserted_at > ^staged_since(now)) or l.changes_expires_at > ^now,
          order_by: [l.repository_id, asc_nulls_last: c.position, desc: c.generation],
          select: {l.repository_id, l.sha}
        )
      )

    Enum.each(unwritten, fn {repository_id, sha} -> enqueue(repository_id, sha) end)
    length(unwritten)
  end

  @doc """
  Writes the commit's file changes at the place it holds, retiring the rows
  it left at a place it no longer holds. Returns `:written`; `:moved` when
  the rows were copied from its old place, or `:deferred` while a commit
  below it is queued to move first; `:current` when they are already there;
  `:pending` while the commit has no place (its first parents reach no
  commit a ref owns); `:unavailable` when its listing's
  rows do not add up to its file count; or `:skipped` when it has no whole
  listing to write from, or would be copied above a commit that is not
  going to move, or up its own ref (its rows are retired).
  """
  def write(repository_id, sha) do
    GitHistory.with_refs_lock(repository_id, fn ->
      listing = Repo.one(from(l in CommitListing, where: l.repository_id == ^repository_id and l.sha == ^sha))

      if listing && not listing.truncated,
        do: write_at_place(listing, commit(repository_id, sha) || detached(listing)),
        else: :skipped
    end)
  end

  @doc """
  Writes the file changes of a commit no listing is stored for from a diff
  against `base_sha`, whose file changes are current: the base's files with
  `diff` applied (maps with `path`, `status` and `blob`, empty or nil for a
  deleted path). The diff carries no mode, so a path keeps the base's and an
  added one is a regular file. The diff is staged in `git_commit_diffs`
  first (`stage_diff/4`) and written from there, as an uploaded one is, so
  its size bounds no query parameter. Its listing row is stored with the
  rows and their marker, in the same transaction, without staged files
  (`staged: false`): the commit is no longer missing a listing
  (`Tuist.GitHistory.missing_listings/2`) while its file changes are current.

  Returns `:written`. Otherwise it writes nothing and returns `:listed` when
  the commit has a listing row; `:no_base` when the base's file changes are
  not current; `:mismatch` when the diff does not apply to the base's files
  (it adds a path the base has, or changes or deletes one it lacks, as a
  submodule's); `:too_many_files` past `file_limit`; `:unavailable` when the
  staged diff has not all reached the replica the write reads; `:pending`
  while the commit has no place (it is not in the graph yet, or its first
  parents reach no commit a ref owns); or `:busy` when another write holds
  the repository's ref lock, which this one does not wait for.
  """
  def write_from_diff(repository_id, sha, base_sha, diff, file_limit) do
    with :ok <- unlisted(repository_id, sha),
         {:ok, entries} <- entries(diff) do
      staging = stage_diff(repository_id, sha, base_sha, entries)

      GitHistory.with_refs_lock(
        repository_id,
        fn -> write_staging(repository_id, sha, base_sha, staging, file_limit) end,
        wait: false
      )
    end
  end

  defp write_staging(repository_id, sha, base_sha, staging, file_limit) do
    with :ok <- unlisted(repository_id, sha),
         {:ok, base} <- written_base(repository_id, base_sha),
         {:ok, files_count} <- applied(repository_id, sha, staging, base),
         :ok <- if(files_count <= file_limit, do: :ok, else: :too_many_files),
         {:ok, listing} <- insert_listing(repository_id, sha, files_count),
         %{} = commit <- placed_commit(repository_id, sha),
         :written <- write_diff(listing, commit, staging, base) do
      :written
    else
      reason -> Repo.rollback(reason)
    end
  end

  # Batched inserts, each acknowledged by a majority of replicas, so the
  # write that reads them back (with sequential consistency) sees them all.
  @stage_chunk 5_000
  @staged_quorum [insert_quorum: "auto", insert_quorum_timeout: 10_000]

  @doc """
  Stages a commit's diff against `base_sha` in `git_commit_diffs`: `entries`
  (any enumerable, read once) are maps with `path`, `status` (`A`, `M` or
  `D`), `git_blob_id` (empty for a deleted path) and `mode` (0 when unknown,
  which keeps the base's). Returns the staging, `%{base_sha, count,
  staged_at}`: its rows share `staged_at`, which tells them from those of an
  earlier attempt for the same commit and base.
  """
  def stage_diff(repository_id, sha, base_sha, entries) do
    now = NaiveDateTime.utc_now()

    entries
    |> Stream.map(&Map.merge(&1, %{repository_id: repository_id, sha: sha, base_sha: base_sha, inserted_at: now}))
    |> Stream.chunk_every(@stage_chunk)
    |> Enum.reduce(0, fn rows, count ->
      IngestRepo.insert_all(CommitDiff, rows, settings: @staged_quorum)
      count + length(rows)
    end)
    |> then(&%{base_sha: base_sha, count: &1, staged_at: now})
  end

  defp unlisted(repository_id, sha) do
    if Repo.exists?(from(l in CommitListing, where: l.repository_id == ^repository_id and l.sha == ^sha)),
      do: :listed,
      else: :ok
  end

  defp written_base(repository_id, sha) do
    base =
      Repo.one(
        from([l, c] in placed(repository_id),
          where: l.sha == ^sha,
          select: %{place: {c.ref_id, c.position}, files_count: l.files_count}
        )
      )

    if base, do: {:ok, base}, else: :no_base
  end

  # A selection diff's entries as staged rows: an added or changed path has
  # a blob and a deleted one none, each path once.
  defp entries(diff) do
    entries =
      Enum.map(diff, fn %{path: path, status: status} = file ->
        status = if status in ["A", "D"], do: status, else: "M"
        %{path: path, status: status, git_blob_id: Map.get(file, :blob) || "", mode: 0}
      end)

    valid? = Enum.all?(entries, &(&1.status == "D" == (&1.git_blob_id == "")))

    if valid? and length(Enum.uniq_by(entries, & &1.path)) == length(entries), do: {:ok, entries}, else: :mismatch
  end

  @staged_where """
  repository_id = {repository_id:Int64} AND sha = {sha:String} AND base_sha = {base_sha:String} \
  AND inserted_at = {staged_at:DateTime64(6)}\
  """

  # Each staged path once, its newest row.
  defp staged_sql do
    """
    SELECT path, argMax(status, inserted_at) AS status, argMax(git_blob_id, inserted_at) AS git_blob_id,
      argMax(mode, inserted_at) AS mode
    FROM git_commit_diffs
    WHERE #{@staged_where}
    GROUP BY path
    """
  end

  # How many files the commit has once the staged diff is applied to the
  # base's, read on a replica that holds every staged row (`:unavailable`
  # otherwise, as for a listing). `:mismatch` when the diff does not apply:
  # it adds a path the base has, or changes or deletes one it lacks.
  defp applied(repository_id, sha, staging, base) do
    at_base =
      state_sql(GitHistory.chain(base.place, :at), "path IN (SELECT path FROM git_commit_diffs WHERE #{@staged_where})")

    %{rows: [[entries, mismatched, added, deleted]]} =
      ClickHouseRepo.query!(
        """
        SELECT count(), countIf((d.status = 'A') = (b.path != '')), countIf(d.status = 'A'), countIf(d.status = 'D')
        FROM (#{staged_sql()}) AS d
        LEFT JOIN (#{at_base}) AS b ON b.path = d.path
        """,
        Map.merge(staging_params(staging), %{repository_id: repository_id, sha: sha}),
        settings: [select_sequential_consistency: 1] ++ @one_snapshot
      )

    cond do
      entries != staging.count -> :unavailable
      mismatched > 0 -> :mismatch
      true -> {:ok, base.files_count + added - deleted}
    end
  end

  # A listing row inserted by an upload meanwhile wins: the upload writes its
  # file changes.
  defp insert_listing(repository_id, sha, files_count) do
    listing = %{
      repository_id: repository_id,
      sha: sha,
      files_count: files_count,
      truncated: false,
      staged: false,
      inserted_at: DateTime.truncate(DateTime.utc_now(), :second)
    }

    case Repo.insert_all(CommitListing, [listing], on_conflict: :nothing, conflict_target: [:repository_id, :sha]) do
      {1, _} -> {:ok, struct(CommitListing, listing)}
      {0, _} -> :listed
    end
  end

  defp placed_commit(repository_id, sha) do
    commit(repository_id, sha) || (GitHistory.detach(repository_id, sha) && commit(repository_id, sha)) || :pending
  end

  # Writes a commit's file changes at its place from a staged diff against a
  # written base. Nothing written counts only when a replica that holds the
  # whole diff says the commit changed nothing.
  defp write_diff(listing, commit, staging, base) do
    files = diffed_files(staging, base, commit)
    vacate(listing, commit.place)
    expires_at = expires_at(listing.repository_id, commit.place)
    above = above(listing.repository_id, commit.place, listing.sha)
    rows = insert_changes(listing, commit, expires_at, above, files)

    if rows > 0 or unchanged?(listing, commit, files) do
      mark(listing, commit.place, expires_at, count(listing, commit.place, above, rows))
      :written
    else
      :unavailable
    end
  end

  # The commit's files read from the base's state with the staged diff's
  # paths in place. Only the diff's paths and those with a row on the base's
  # chain and not on the one below the commit, or the other way round, can
  # differ from what is below the commit: when the base is the nearest
  # written commit below, those are the diff's alone.
  defp diffed_files(staging, base, commit) do
    base_chain = GitHistory.chain(base.place, :at)
    diffed = "(SELECT path FROM git_commit_diffs WHERE #{@staged_where})"

    staged = """
    SELECT d.path AS path, d.git_blob_id AS git_blob_id,
      if(d.mode != 0, d.mode, if(b.mode != 0, b.mode, #{@regular_file})) AS mode
    FROM (#{staged_sql()}) AS d
    LEFT JOIN (#{state_sql(base_chain, "path IN #{diffed}")}) AS b ON b.path = d.path
    WHERE d.git_blob_id != ''
    """

    # With nothing between the base and the commit, the diff's paths are
    # the only ones to read, and none of the base's others.
    {paths, listed} =
      case between(base_chain, GitHistory.chain(commit.place, :below)) do
        [] ->
          {"path IN #{diffed}", staged}

        ranges ->
          paths = """
          (path IN #{diffed} OR path IN (
            SELECT path FROM git_file_changes FINAL
            WHERE repository_id = {repository_id:Int64} AND expires_at > now() AND (#{ranges_sql(ranges)})
          ))
          """

          {paths,
           """
           SELECT path, git_blob_id, mode FROM (#{state_sql(base_chain, paths)}) WHERE path NOT IN #{diffed}
           UNION ALL
           #{staged}
           """}
      end

    %{
      listed: "SELECT path, git_blob_id, mode, 1 AS listed FROM (#{listed})",
      paths: paths,
      complete: "(SELECT uniqExact(path) FROM git_commit_diffs WHERE #{@staged_where}) = {diff_count:UInt64}",
      params: staging_params(staging)
    }
  end

  defp staging_params(staging), do: %{base_sha: staging.base_sha, diff_count: staging.count, staged_at: staging.staged_at}

  defp ranges_sql(ranges) do
    Enum.map_join(ranges, " OR ", fn %{ref_id: ref_id, lo: lo, hi: hi} ->
      "(ref_id = #{ref_id} AND position > #{lo} AND position <= #{hi})"
    end)
  end

  # A commit no ref owns gets a ref of its own to be written on, while there
  # is something to write there: its listing, or the rows it left at a place
  # it was released from.
  defp detached(listing) do
    if (staged?(listing) or written(listing)) && GitHistory.detach(listing.repository_id, listing.sha),
      do: commit(listing.repository_id, listing.sha)
  end

  defp commit(repository_id, sha) do
    Repo.one(
      from(c in Commit,
        where: c.repository_id == ^repository_id and c.sha == ^sha and not is_nil(c.ref_id),
        select: %{place: {c.ref_id, c.position}, generation: c.generation}
      )
    )
  end

  defp write_at_place(listing, commit) do
    place = commit && commit.place
    written = written(listing)

    cond do
      place && written == place ->
        :current

      is_nil(place) ->
        if written, do: retire(listing, written)
        mark(listing, nil, nil, nil)
        :pending

      staged?(listing) ->
        write_staged(listing, commit, written)

      written ->
        move(listing, commit, written)

      true ->
        :skipped
    end
  end

  defp write_staged(%CommitListing{base_sha: base_sha, diff_staged_at: %DateTime{}} = listing, commit, written)
       when is_binary(base_sha), do: write_staged_diff(listing, commit, written)

  defp write_staged(listing, commit, written), do: write_listing(listing, commit, written)

  defp written(%CommitListing{changes_ref_id: ref_id, changes_position: position, changes_expires_at: expires_at})
       when is_integer(ref_id) and is_integer(position) do
    if DateTime.after?(expires_at, DateTime.utc_now()), do: {ref_id, position}
  end

  defp written(_listing), do: nil

  defp staged?(listing), do: listing.staged and DateTime.after?(listing.inserted_at, staged_since(DateTime.utc_now()))

  # A day early: the listing's files expire on their own, part by part.
  defp staged_since(now), do: DateTime.add(now, -(GitHistory.listing_retention_days() - 1), :day)

  defp write_listing(listing, commit, written) do
    if listed_files(listing) == listing.files_count do
      if written, do: retire(listing, written)
      vacate(listing, commit.place)
      expires_at = expires_at(listing.repository_id, commit.place)
      above = above(listing.repository_id, commit.place, listing.sha)
      files = staged_files(listing)
      rows = insert_changes(listing, commit, expires_at, above, files)

      if rows > 0 or unchanged?(listing, commit, files) do
        mark(listing, commit.place, expires_at, count(listing, commit.place, above, rows))
        :written
      else
        # The rows the marker names were retired above.
        if written, do: mark(listing, nil, nil, nil)
        :unavailable
      end
    else
      :unavailable
    end
  end

  # Spares an attempt that would find the listing incomplete the statements
  # before the one that decides it.
  defp listed_files(listing) do
    ClickHouseRepo.one(
      from(f in CommitFile,
        where: f.repository_id == ^listing.repository_id and f.sha == ^listing.sha,
        select: fragment("uniqExact(?)", f.path)
      )
    ) || 0
  end

  # A write over a partial read of the listing (a lagging replica, a part
  # that expired) would record every file it missed as gone. The statement
  # that reads the listing counts it too, on the replica it reads it from,
  # and writes nothing unless the files add up.
  defp insert_changes(listing, %{place: {ref_id, position}} = commit, expires_at, [], files) do
    insert(
      """
      SELECT {repository_id:Int64}, {ref_id:Int64}, {position:UInt32}, {generation:UInt32}, {sha:String},
        if(l.listed = 1, l.path, s.path), l.git_blob_id, l.mode, {expires_at:DateTime},
        #{version_sql({ref_id, position})}, 0
      #{compared_sql(commit, files)}
      WHERE #{@changed} AND #{files.complete}
      """,
      Map.merge(files.params, %{
        repository_id: listing.repository_id,
        ref_id: ref_id,
        position: position,
        generation: commit.generation,
        sha: listing.sha,
        expires_at: expires_at
      })
    )
  end

  # A commit written below written ones changes what they read: each of them
  # gets, for every path the commit changes and it reads from below the
  # commit, a row holding what was there. It reads a path from below when
  # neither it nor anything between the two has a row for it: rows of commits
  # still to move up the ref may lie between. The commit's own rows go in
  # the last statement, with or after every row of the commits above: until
  # then those rows hold what the commits read anyway, so an attempt that
  # stops between two statements changes no commit's files, and the next one
  # passes over the commits that have theirs. A path the commit already has a
  # row for is from an earlier attempt that finished: a commit written since
  # reads that row.
  defp insert_changes(listing, commit, expires_at, above, files) do
    {before, [last]} = above |> Enum.chunk_every(@above_chunk) |> Enum.split(-1)
    Enum.each(before, &insert_with_above(listing, commit, expires_at, &1, files, false))
    insert_with_above(listing, commit, expires_at, last, files, true)
  end

  defp insert_with_above(listing, %{place: {ref_id, position} = place} = commit, expires_at, above, files, own?) do
    held = held_sql([place | Enum.map(above, & &1.place)])
    read = Enum.map(above, &read_above(&1.place, place))

    reads =
      Enum.map_join([[{ref_id, position - 1, position}] | read], " OR ", fn ranges ->
        Enum.map_join(ranges, " OR ", fn {ref_id, low, high} ->
          "(ref_id = #{ref_id} AND position > #{low} AND position <= #{high})"
        end)
      end)

    targets =
      above
      |> Enum.zip(read)
      |> Enum.with_index(1)
      |> Enum.map_join(", ", fn {{%{place: {above_ref_id, above_position}, generation: generation}, ranges}, index} ->
        ranges =
          Enum.map_join(ranges, ", ", fn {ref_id, low, high} ->
            "(toInt64(#{ref_id}), toUInt32(#{low}), toUInt32(#{high}))"
          end)

        "(toInt64(#{above_ref_id}), toUInt32(#{above_position}), toUInt32(#{generation}), " <>
          "{above_shas:Array(String)}[#{index}], toDateTime({above_expires_at:Array(UInt32)}[#{index}]), [#{ranges}])"
      end)

    compensated = """
    arrayMap(
      a -> (a.1, a.2, a.3, a.4, c.below_blob_id, c.below_mode, a.5),
      arrayFilter(
        a -> h.own = 0 AND NOT arrayExists(
          row -> arrayExists(r -> row.1 = r.1 AND row.2 > r.2 AND row.2 <= r.3, a.6), h.places
        ),
        [#{targets}]
      )
    )
    """

    # A statement before the last fails on a listing that does not add up
    # where it reads it, rather than write nothing: the last one, reading it
    # whole on another replica, would write the commit's rows without the
    # rows this one owed the commits above.
    complete = if own?, do: files.complete, else: "(SELECT throwIf(NOT (#{files.complete}), 'listing incomplete')) = 0"

    written =
      if own? do
        """
        arrayConcat(
          [(toInt64({ref_id:Int64}), toUInt32({position:UInt32}), toUInt32({generation:UInt32}), {sha:String},
            c.git_blob_id, c.mode, {expires_at:DateTime})],
          #{compensated}
        )
        """
      else
        compensated
      end

    insert(
      """
      WITH greatest(#{System.os_time(:microsecond)}, (
        SELECT max(row_version) + 1 FROM git_file_changes WHERE repository_id = {repository_id:Int64} AND (#{held})
      )) AS version
      SELECT {repository_id:Int64}, t.1, t.2, t.3, t.4, path, t.5, t.6, t.7, version, 0
      FROM (
        SELECT c.path AS path, #{written} AS targets
        FROM (
          SELECT if(l.listed = 1, l.path, s.path) AS path, l.git_blob_id AS git_blob_id, l.mode AS mode,
            s.git_blob_id AS below_blob_id, s.mode AS below_mode
          #{compared_sql(commit, files)}
          WHERE #{@changed} AND #{complete}
        ) AS c
        LEFT JOIN (
          SELECT path, groupArray((ref_id, position)) AS places,
            max(ref_id = {ref_id:Int64} AND position = {position:UInt32} AND sha = {sha:String}) AS own
          FROM git_file_changes FINAL
          WHERE repository_id = {repository_id:Int64} AND expires_at > now() AND (#{reads})
          GROUP BY path
        ) AS h ON h.path = c.path
      ) ARRAY JOIN targets AS t
      """,
      Map.merge(files.params, %{
        repository_id: listing.repository_id,
        ref_id: ref_id,
        position: position,
        generation: commit.generation,
        sha: listing.sha,
        expires_at: expires_at,
        above_shas: Enum.map(above, & &1.sha),
        above_expires_at: Enum.map(above, &DateTime.to_unix(&1.expires_at))
      })
    )
  end

  # Where a commit above the place reads from before it reaches the place:
  # its own place and its chain down to the place, as `{ref, above, up to}`.
  defp read_above(above, {ref_id, position}) do
    above
    |> GitHistory.chain(:at)
    |> Enum.reduce_while([], fn
      %{ref_id: ^ref_id, hi: high}, ranges -> {:halt, [{ref_id, position, high} | ranges]}
      %{ref_id: other, hi: high}, ranges -> {:cont, [{other, 0, high} | ranges]}
    end)
  end

  defp held_sql(places) do
    Enum.map_join(places, " OR ", fn {ref_id, position} -> "(ref_id = #{ref_id} AND position = #{position})" end)
  end

  # How many rows the commit's place holds, and each commit above with it.
  defp count(_listing, _place, [], rows), do: rows

  defp count(listing, place, above, _rows) do
    counted =
      [place | Enum.map(above, & &1.place)]
      |> Enum.chunk_every(@above_chunk)
      |> Enum.flat_map(fn places ->
        ClickHouseRepo.query!(
          """
          SELECT ref_id, position, count() FROM git_file_changes FINAL
          WHERE repository_id = {repository_id:Int64} AND expires_at > now() AND (#{held_sql(places)})
          GROUP BY ref_id, position
          """,
          %{repository_id: listing.repository_id}
        ).rows
      end)
      |> Map.new(fn [ref_id, position, count] -> {{ref_id, position}, count} end)

    for commit <- above do
      Repo.update_all(
        from(l in CommitListing, where: l.repository_id == ^listing.repository_id and l.sha == ^commit.sha),
        set: [changes_count: Map.get(counted, commit.place, 0)]
      )
    end

    Map.get(counted, place, 0)
  end

  # Nothing written is a commit that changed nothing only when a replica
  # that has all of its files says so.
  defp unchanged?(listing, commit, files) do
    %{rows: [[unchanged]]} =
      ClickHouseRepo.query!(
        "SELECT countIf(#{@changed}) = 0 AND #{files.complete} #{compared_sql(commit, files)}",
        Map.merge(files.params, %{repository_id: listing.repository_id, sha: listing.sha}),
        settings: @one_snapshot
      )

    unchanged == 1
  end

  # A commit uploaded as a diff from a written base: the base's files with
  # the diff applied. A diff that no longer applies (the base's file changes
  # expired, or it adds a path the base has) is unstaged, so the commit
  # counts as missing again and its next upload replaces it.
  defp write_staged_diff(listing, commit, written) do
    staging = %{
      base_sha: listing.base_sha,
      count: listing.diff_count,
      staged_at: DateTime.to_naive(listing.diff_staged_at)
    }

    with {:ok, base} <- written_base(listing.repository_id, listing.base_sha),
         {:ok, files_count} <- applied(listing.repository_id, listing.sha, staging, base) do
      if written, do: retire(listing, written)

      Repo.update_all(
        from(l in CommitListing, where: l.repository_id == ^listing.repository_id and l.sha == ^listing.sha),
        set: [files_count: files_count]
      )

      case write_diff(%{listing | files_count: files_count}, commit, staging, base) do
        :written ->
          :written

        :unavailable ->
          # The rows the marker names were retired above.
          if written, do: mark(listing, nil, nil, nil)
          :unavailable
      end
    else
      :unavailable ->
        :unavailable

      _no_longer_applies ->
        Repo.update_all(
          from(l in CommitListing, where: l.repository_id == ^listing.repository_id and l.sha == ^listing.sha),
          set: [staged: false]
        )

        if written, do: move(listing, commit, written), else: :rejected
    end
  end

  # The commit's files (`l`) beside the ones below it (`s`), over the paths
  # that can differ between the two.
  defp compared_sql(commit, files) do
    """
    FROM (#{files.listed}) AS l
    FULL OUTER JOIN (#{state_sql(GitHistory.chain(commit.place, :below), files.paths)}) AS s ON s.path = l.path
    """
  end

  # Where a write reads the commit's files from: `listed` selects them, over
  # the `paths` condition, and `complete` says, in the statement that reads
  # them, whether they are whole. Here, its staged listing, checked against
  # its file count.
  defp staged_files(listing) do
    %{
      listed: """
      SELECT path, argMax(git_blob_id, inserted_at) AS git_blob_id, argMax(mode, inserted_at) AS mode, 1 AS listed
      FROM git_commit_files
      WHERE repository_id = {repository_id:Int64} AND sha = {sha:String}
      GROUP BY path
      HAVING git_blob_id != ''
      """,
      paths: "1",
      complete: @complete,
      params: %{files_count: listing.files_count}
    }
  end

  # Rows that move up their own ref (a rebuild placed a commit below them)
  # cannot be copied a commit at a time: they would land on, or be read
  # over, the rows the commits above are still to copy. Retired, they leave
  # the commit's files unknown rather than another commit's.
  defp move(listing, %{place: {ref_id, position}}, {ref_id, old_position} = written) when position > old_position do
    retire(listing, written)
    mark(listing, nil, nil, nil)
    :skipped
  end

  defp move(listing, commit, written) do
    case moving_below(listing.repository_id, commit.place) do
      [] ->
        copy(listing, commit, written)
        :moved

      shas ->
        if FileChangesWorker.queued?(listing.repository_id, shas), do: :deferred, else: :skipped
    end
  end

  # The commits below the place that are still to move there. Rows copied
  # above one of them would be read over a chain that lacks it, and stay
  # wrong once it lands.
  defp moving_below(repository_id, place) do
    below =
      place
      |> GitHistory.chain(:below)
      |> Enum.reduce(dynamic(false), fn %{ref_id: ref_id, hi: hi}, acc ->
        dynamic([l, c], ^acc or (c.ref_id == ^ref_id and c.position <= ^hi))
      end)

    Repo.all(
      from(l in CommitListing,
        join: c in Commit,
        on: c.repository_id == l.repository_id and c.sha == l.sha,
        where: l.repository_id == ^repository_id and not l.truncated and l.changes_expires_at > ^DateTime.utc_now(),
        where: fragment("(?, ?) IS DISTINCT FROM (?, ?)", l.changes_ref_id, l.changes_position, c.ref_id, c.position),
        where: ^below,
        select: l.sha
      )
    )
  end

  # The commit's place moved but its listing is gone: the rows it stored at
  # its old place are kept as they were, compared with what was below it
  # there.
  defp copy(listing, %{place: {ref_id, position} = place} = commit, {old_ref_id, old_position} = written) do
    vacate(listing, place)
    expires_at = expires_at(listing.repository_id, place)

    count =
      insert(
        """
          SELECT repository_id, {ref_id:Int64}, {position:UInt32}, {generation:UInt32}, sha, path, git_blob_id, mode,
          {expires_at:DateTime}, #{version_sql(place)}, 0
        FROM git_file_changes FINAL
        WHERE repository_id = {repository_id:Int64} AND ref_id = {old_ref_id:Int64} AND position = {old_position:UInt32}
          AND sha = {sha:String} AND expires_at > now()
        """,
        %{
          repository_id: listing.repository_id,
          ref_id: ref_id,
          position: position,
          generation: commit.generation,
          sha: listing.sha,
          expires_at: expires_at,
          old_ref_id: old_ref_id,
          old_position: old_position
        }
      )

    preserve_above(listing, place, :below)
    retire(listing, written)
    mark(listing, place, expires_at, count)
  end

  # Retires the rows the commit left at a place it no longer holds.
  defp retire(listing, place) do
    preserve_above(listing, place, :at)
    delete(listing.repository_id, place, "sha = {sha:String}", %{sha: listing.sha})
  end

  # Each place has one owner at a time: what another commit left at this one
  # (a branch rewritten, the refs rebuilt) goes before the commit's own rows.
  defp vacate(listing, {ref_id, position} = place) do
    left =
      from(c in FileChange,
        hints: ["FINAL"],
        where: c.repository_id == ^listing.repository_id and c.ref_id == ^ref_id and c.position == ^position,
        where: c.sha != ^listing.sha
      )

    if ClickHouseRepo.exists?(left) do
      preserve_above(listing, place, :at)
      delete(listing.repository_id, place, "sha != {sha:String}", %{sha: listing.sha})
    end
  end

  defp delete(repository_id, {ref_id, position}, condition, params) do
    insert(
      """
      SELECT repository_id, ref_id, position, generation, sha, path, git_blob_id, mode, expires_at, row_version + 1, 1
      FROM git_file_changes FINAL
      WHERE repository_id = {repository_id:Int64} AND ref_id = {ref_id:Int64} AND position = {position:UInt32}
        AND #{condition}
      """,
      Map.merge(params, %{repository_id: repository_id, ref_id: ref_id, position: position})
    )
  end

  # Gives each written commit right above the place a row for every path the
  # place has rows for and it has none, holding what it read so far: with
  # the place's rows before they are retired (`:at`), or without them after
  # rows were added to it (`:below`). Read along the commit's own chain, not
  # the place's: rows of commits still to move up the ref may lie between.
  defp preserve_above(listing, {ref_id, position} = place, which) do
    for commit <- above(listing.repository_id, place, listing.sha) do
      {above_ref_id, above_position} = commit.place
      at = "repository_id = {repository_id:Int64} AND ref_id = {ref_id:Int64} AND position = {position:UInt32}"
      paths = "path IN (SELECT path FROM git_file_changes FINAL WHERE #{at})"

      read =
        if which == :at, do: paths, else: "#{paths} AND NOT (ref_id = {ref_id:Int64} AND position = {position:UInt32})"

      added =
        insert(
          """
          SELECT {repository_id:Int64}, {above_ref_id:Int64}, {above_position:UInt32}, {generation:UInt32}, {sha:String},
            p.path, s.git_blob_id, s.mode, {expires_at:DateTime}, #{version_sql(commit.place)}, 0
          FROM (SELECT DISTINCT path FROM git_file_changes FINAL WHERE #{at} AND expires_at > now()) AS p
          LEFT JOIN (
            #{state_sql(GitHistory.chain(commit.place, :below), read)}
          ) AS s ON s.path = p.path
          WHERE p.path NOT IN (
            SELECT path FROM git_file_changes FINAL
            WHERE repository_id = {repository_id:Int64} AND ref_id = {above_ref_id:Int64}
              AND position = {above_position:UInt32} AND expires_at > now()
          )
          """,
          %{
            repository_id: listing.repository_id,
            ref_id: ref_id,
            position: position,
            above_ref_id: above_ref_id,
            above_position: above_position,
            generation: commit.generation,
            sha: commit.sha,
            expires_at: commit.expires_at
          }
        )

      if added > 0 do
        Repo.update_all(
          from(l in CommitListing, where: l.repository_id == ^listing.repository_id and l.sha == ^commit.sha),
          inc: [changes_count: added]
        )
      end
    end
  end

  # The commits whose rows were written over what the place holds: the next
  # written commit above it on its ref, and the first written commit of each
  # ref that forks from it at or above the place and below that one, through
  # the forks that have none of their own. Only commits written where they
  # sit: one that is still to move reads nothing at its old place. The forks
  # are read in one query: a default branch has a ref per pull request.
  defp above(repository_id, {ref_id, position}, sha) do
    now = DateTime.utc_now()

    next =
      Repo.one(
        from(l in CommitListing,
          join: c in Commit,
          on: c.repository_id == l.repository_id and c.sha == l.sha,
          where: l.repository_id == ^repository_id and l.sha != ^sha and l.changes_expires_at > ^now,
          where: l.changes_ref_id == ^ref_id and l.changes_position > ^position,
          where: c.ref_id == l.changes_ref_id and c.position == l.changes_position,
          order_by: [asc: l.changes_position],
          limit: 1,
          select: %{
            sha: l.sha,
            place: {l.changes_ref_id, l.changes_position},
            expires_at: l.changes_expires_at,
            generation: c.generation
          }
        )
      )

    first_written = """
    LEFT JOIN LATERAL (
      SELECT l.sha, l.changes_position, l.changes_expires_at, c.generation
      FROM git_commit_listings l
      JOIN git_commits c ON c.repository_id = l.repository_id AND c.sha = l.sha
        AND c.ref_id = l.changes_ref_id AND c.position = l.changes_position
      WHERE l.repository_id = $1 AND l.changes_ref_id = r.id AND l.changes_expires_at > $2 AND l.sha <> $3
      ORDER BY l.changes_position
      LIMIT 1
    ) f ON true
    """

    %{rows: forks} =
      Repo.query!(
        """
        WITH RECURSIVE forks (ref_id, sha, position, expires_at, generation) AS (
          SELECT r.id, f.sha, f.changes_position, f.changes_expires_at, f.generation
          FROM git_refs r
          #{first_written}
          WHERE r.parent_ref_id = $4 AND r.fork_position >= $5 AND ($6::integer IS NULL OR r.fork_position < $6)
          UNION
          SELECT r.id, f.sha, f.changes_position, f.changes_expires_at, f.generation
          FROM forks x
          JOIN git_refs r ON r.parent_ref_id = x.ref_id AND r.id <> $4
            AND (x.position IS NULL OR r.fork_position < x.position)
          #{first_written}
        )
        SELECT sha, ref_id, position, expires_at, generation FROM forks WHERE sha IS NOT NULL
        """,
        [repository_id, now, sha, ref_id, position, next && elem(next.place, 1)]
      )

    List.wrap(next) ++
      for [sha, ref_id, position, expires_at, generation] <- forks do
        %{sha: sha, place: {ref_id, position}, expires_at: DateTime.truncate(expires_at, :second), generation: generation}
      end
  end

  # Kept on a ref that forks from none. On any other, no later than the rows
  # below it on the refs of its chain that fork: its files read them all. A
  # ref among those whose rows have less than half the retention left is
  # renewed first, as far as the other refs of the chain allow, so a ref
  # that keeps receiving commits keeps its rows, and one that stops loses
  # them together.
  defp expires_at(repository_id, place) do
    chain = GitHistory.chain(place, :below)
    refs = Enum.map(chain, & &1.ref_id)
    roots = Repo.all(from(r in Ref, where: r.id in ^refs and is_nil(r.parent_ref_id), select: r.id))

    case Enum.reject(chain, &(&1.ref_id in roots)) do
      [] ->
        @kept

      forked ->
        now = DateTime.truncate(DateTime.utc_now(), :second)
        days = Environment.coverage_retention_days().files
        own = DateTime.add(now, days, :day)
        renewable = DateTime.add(now, div(days * 86_400, 2), :second)

        below =
          Repo.all(
            from(l in CommitListing,
              where: l.repository_id == ^repository_id and l.changes_expires_at > ^now,
              where: ^within(forked),
              group_by: l.changes_ref_id,
              select: {l.changes_ref_id, min(l.changes_expires_at)}
            )
          )

        {renewed, kept} = Enum.split_with(below, fn {_ref_id, expires_at} -> DateTime.before?(expires_at, renewable) end)
        expires_at = Enum.min([own | Enum.map(kept, &elem(&1, 1))], DateTime)
        renew(repository_id, Enum.map(renewed, &elem(&1, 0)), expires_at)
        expires_at
    end
  end

  # Extending is the safe direction: whichever version of a row a merge
  # keeps, none of them expires before the rows that read it.
  defp renew(_repository_id, [], _expires_at), do: :ok

  defp renew(repository_id, ref_ids, expires_at) do
    insert(
      """
      SELECT repository_id, ref_id, position, generation, sha, path, git_blob_id, mode, {expires_at:DateTime},
        row_version + 1, 0
      FROM git_file_changes FINAL
      WHERE repository_id = {repository_id:Int64} AND ref_id IN {ref_ids:Array(Int64)} AND expires_at > now()
      """,
      %{repository_id: repository_id, ref_ids: ref_ids, expires_at: expires_at}
    )

    Repo.update_all(
      from(l in CommitListing,
        where: l.repository_id == ^repository_id and l.changes_ref_id in ^ref_ids,
        where: l.changes_expires_at > ^DateTime.utc_now()
      ),
      set: [changes_expires_at: expires_at]
    )
  end

  defp within(segments) do
    Enum.reduce(segments, dynamic(false), fn %{ref_id: ref_id, hi: hi}, acc ->
      dynamic([l], ^acc or (l.changes_ref_id == ^ref_id and l.changes_position <= ^hi))
    end)
  end

  @doc """
  Where the commit's files can be read: its place when its file changes are
  written there and kept, or nil.
  """
  def current(repository_id, sha) do
    Repo.one(from([l, c] in placed(repository_id), where: l.sha == ^sha, select: {c.ref_id, c.position}))
  end

  @doc """
  The commits a client can upload `sha`'s files as a diff from: up to
  `limit` whose file changes are current, nearest first. Its ancestors come
  first, by distance, then commits that share a parent with it: a pull
  request's merge checkout is a new commit on every push and every move of
  the base branch, and the previous one shares its base-branch tip or its
  head, so its diff from there is the push, not the whole pull request.
  A commit the graph doesn't know yet is placed by `parent_shas`.

  Options: `:limit` (8) and `:history`, the commits the client's own history
  lists, nearest first, which come last: a client that sends its commits
  with the files in one request (`TuistWeb.API.GitHistoryController`'s
  combined endpoints) has a head whose parents the graph may not have yet.
  """
  def bases(repository_id, sha, parent_shas \\ [], opts \\ []) do
    limit = Keyword.get(opts, :limit, 8)
    history = Keyword.get(opts, :history, [])
    parents = Enum.uniq(GitHistory.parents(repository_id, sha) ++ parent_shas)
    starts = if GitHistory.known?(repository_id, sha), do: [sha], else: parents

    ancestors =
      starts
      |> Enum.flat_map(&GitHistory.ancestors(repository_id, &1, max_depth: 256))
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
      |> Enum.map(fn {ancestor, depths} -> {Enum.min(depths), ancestor} end)
      |> Enum.sort()
      |> Enum.map(&elem(&1, 1))
      |> List.delete(sha)

    siblings =
      if parents == [] do
        []
      else
        Repo.all(
          from(p in Tuist.GitHistory.CommitParent,
            where: p.repository_id == ^repository_id and p.parent_sha in ^parents and p.child_sha != ^sha,
            distinct: true,
            select: p.child_sha
          )
        )
      end

    candidates = Enum.uniq(ancestors ++ siblings ++ List.delete(history, sha))
    current = MapSet.new(current_among(repository_id, candidates))
    candidates |> Enum.filter(&MapSet.member?(current, &1)) |> Enum.take(limit)
  end

  @doc "Those of `shas` whose files can be read from their file changes (`current/2`)."
  def current_among(_repository_id, []), do: []

  def current_among(repository_id, shas) do
    Repo.all(from([l, c] in placed(repository_id), where: l.sha in ^shas, select: l.sha))
  end

  defp placed(repository_id) do
    from(l in CommitListing,
      join: c in Commit,
      on: c.repository_id == l.repository_id and c.sha == l.sha,
      where: l.repository_id == ^repository_id and not l.truncated,
      where: l.changes_ref_id == c.ref_id and l.changes_position == c.position,
      where: l.changes_expires_at > ^DateTime.utc_now()
    )
  end

  # An `in` list is bound as one array parameter, which ClickHouse refuses
  # past 128 KiB: a chunk holds this many values at most, and fewer when
  # they are long.
  @bound_paths 900
  @bound_bytes 100_000

  @doc """
  The files of the commit at `place` with their blobs, as
  `%{path:, git_blob_id:}`: all of them, or those `:match` (a pattern from
  `Tuist.Tests.Coverage.ExcludedPaths.pattern/1`) matches, those directly
  inside `:directories` (as `Path.dirname/1` names them), or `:paths`.
  """
  def files(repository_id, place, opts \\ []) do
    query = state_query(repository_id, GitHistory.chain(place, :at))
    opts |> narrowed() |> Enum.flat_map(&ClickHouseRepo.all(&1.(query)))
  end

  @doc "The blob of each of `paths` at `place`, by path; a path the commit lacks is absent."
  def blobs(repository_id, place, paths), do: blobs_along(repository_id, GitHistory.chain(place, :at), paths)

  # One query whatever the number of paths: they go in the request's body,
  # an array parameter per chunk, rather than one query per chunk or a read
  # of the whole state.
  defp blobs_along(repository_id, chain, paths) do
    {condition, params} = narrowed_sql(paths: paths)

    repository_id
    |> state_rows(chain, condition, params)
    |> Map.new(fn [path, blob, _mode] -> {path, blob} end)
  end

  defp state_rows(repository_id, chain, condition, params) do
    ClickHouseRepo.query!(state_sql(chain, condition), Map.put(params, :repository_id, repository_id)).rows
  end

  @doc """
  The files that differ between the commits at two places, by path, as
  `%{path:, from:, to:}` with the blob at each, nil where the commit lacks
  the path, narrowed as `files/3` is. Only the paths with a row on one
  commit's chain and not the other's are compared, in one query: each
  chain's newest row for those paths, side by side.
  """
  def changed(repository_id, from_place, to_place, opts \\ []) do
    from_chain = GitHistory.chain(from_place, :at)
    to_chain = GitHistory.chain(to_place, :at)

    case between(from_chain, to_chain) do
      [] ->
        []

      ranges ->
        {condition, params} = narrowed_sql(opts)

        paths = """
        path IN (
          SELECT DISTINCT path FROM git_file_changes FINAL
          WHERE repository_id = {repository_id:Int64} AND expires_at > now() AND (#{ranges_sql(ranges)}) AND #{condition}
        )
        """

        Enum.map(
          ClickHouseRepo.query!(
            """
            SELECT path, f.git_blob_id, t.git_blob_id
            FROM (#{state_sql(from_chain, paths)}) AS f
            FULL OUTER JOIN (#{state_sql(to_chain, paths)}) AS t USING (path)
            WHERE f.git_blob_id != t.git_blob_id
            ORDER BY path
            """,
            Map.put(params, :repository_id, repository_id)
          ).rows,
          fn [path, from, to] -> %{path: path, from: blob(from), to: blob(to)} end
        )
    end
  end

  defp blob(""), do: nil
  defp blob(blob), do: blob

  # `narrowed/1` as a condition on `path` for raw SQL, with its parameters:
  # a pattern, or the paths or directories as one array parameter per chunk
  # of `bound/1`, which every request carries in its body.
  defp narrowed_sql(opts) do
    case Enum.find(opts, fn {key, _value} -> key in [:match, :directories, :paths] end) do
      {:match, pattern} when is_binary(pattern) ->
        {"match(path, {pattern:String})", %{pattern: pattern}}

      {:directories, directories} ->
        {set, params} = array_set(directories, "directories")
        {"if(position(path, '/') > 0, replaceRegexpOne(path, '/[^/]*$', ''), '.') IN #{set}", params}

      {:paths, paths} ->
        {set, params} = array_set(paths, "paths")
        {"path IN #{set}", params}

      _ ->
        {"1", %{}}
    end
  end

  defp array_set(values, name) do
    chunks = values |> bound() |> Enum.with_index()
    params = Map.new(chunks, fn {chunk, index} -> {"#{name}_#{index}", chunk} end)
    arrays = Enum.map(chunks, fn {_chunk, index} -> ", {#{name}_#{index}:Array(String)}" end)
    {"(SELECT arrayJoin(arrayConcat(CAST([], 'Array(String)')#{arrays})))", params}
  end

  # The positions on one chain and not the other, per ref.
  defp between(from_chain, to_chain) do
    from = Map.new(from_chain, &{&1.ref_id, &1.hi})
    to = Map.new(to_chain, &{&1.ref_id, &1.hi})

    for ref_id <- Enum.uniq(Map.keys(from) ++ Map.keys(to)),
        [lo, hi] = Enum.sort([Map.get(from, ref_id, 0), Map.get(to, ref_id, 0)]),
        lo < hi,
        do: %{ref_id: ref_id, lo: lo, hi: hi}
  end

  defp narrowed(opts) do
    case Enum.find(opts, fn {key, _value} -> key in [:match, :directories, :paths] end) do
      {:match, pattern} when is_binary(pattern) ->
        [&where(&1, [c], fragment("match(?, ?)", c.path, ^pattern))]

      {:directories, directories} ->
        for chunk <- bound(directories),
            do:
              &where(
                &1,
                [c],
                fragment("if(position(?, '/') > 0, replaceRegexpOne(?, '/[^/]*$', ''), '.')", c.path, c.path) in ^chunk
              )

      {:paths, paths} ->
        for chunk <- bound(paths), do: &where(&1, [c], c.path in ^chunk)

      _ ->
        [& &1]
    end
  end

  defp bound(values, key \\ & &1) do
    values
    |> Enum.uniq()
    |> Enum.chunk_while(
      {[], 0, 0},
      fn value, {chunk, count, bytes} ->
        size = byte_size(key.(value)) + 3

        if count == @bound_paths or (count > 0 and bytes + size > @bound_bytes),
          do: {:cont, chunk, {[value], 1, size}},
          else: {:cont, {[value | chunk], count + 1, bytes + size}}
      end,
      fn
        {[], _count, _bytes} = acc -> {:cont, acc}
        {chunk, _count, _bytes} = acc -> {:cont, chunk, acc}
      end
    )
  end

  # Each path's newest row along the chain, the nearest ref first, without
  # the paths that row says are gone.
  defp state_query(repository_id, chain) do
    refs = Enum.map(chain, & &1.ref_id)

    from(c in FileChange,
      hints: ["FINAL"],
      where: c.repository_id == ^repository_id and c.expires_at > fragment("now()"),
      where: ^rows_within(chain),
      group_by: c.path,
      having:
        fragment(
          "argMax(?, (-toInt64(indexOf(?, ?)), ?)) != ''",
          c.git_blob_id,
          type(^refs, {:array, :integer}),
          c.ref_id,
          c.position
        ),
      select: %{
        path: c.path,
        git_blob_id:
          fragment(
            "argMax(?, (-toInt64(indexOf(?, ?)), ?))",
            c.git_blob_id,
            type(^refs, {:array, :integer}),
            c.ref_id,
            c.position
          )
      }
    )
  end

  defp rows_within(segments) do
    Enum.reduce(segments, dynamic(false), fn %{ref_id: ref_id, hi: hi} = segment, acc ->
      lo = Map.get(segment, :lo, 0)
      dynamic([c], ^acc or (c.ref_id == ^ref_id and c.position > ^lo and c.position <= ^hi))
    end)
  end

  defp mark(listing, place, expires_at, count) do
    {ref_id, position} = place || {nil, nil}

    Repo.update_all(
      from(l in CommitListing, where: l.repository_id == ^listing.repository_id and l.sha == ^listing.sha),
      set: [changes_ref_id: ref_id, changes_position: position, changes_expires_at: expires_at, changes_count: count]
    )
  end

  # Each path's newest row along the chain, the nearest ref first, without
  # the paths that row says are gone.
  defp state_sql(chain, condition) do
    refs = Enum.map_join(chain, ", ", & &1.ref_id)
    newest = "(-toInt64(indexOf([#{refs}], ref_id)), position)"

    segments =
      Enum.map_join(chain, " OR ", fn %{ref_id: ref_id, hi: hi} -> "(ref_id = #{ref_id} AND position <= #{hi})" end)

    """
    SELECT path, argMax(git_blob_id, #{newest}) AS git_blob_id, argMax(mode, #{newest}) AS mode
    FROM git_file_changes FINAL
    WHERE repository_id = {repository_id:Int64} AND expires_at > now() AND (#{segments}) AND #{condition}
    GROUP BY path
    HAVING git_blob_id != ''
    """
  end

  # Newer than every row the place ever held, whichever node's clock wrote it.
  defp version_sql({ref_id, position}) do
    """
    greatest(#{System.os_time(:microsecond)}, (
      SELECT max(row_version) + 1 FROM git_file_changes
      WHERE repository_id = {repository_id:Int64} AND ref_id = #{ref_id} AND position = #{position}
    ))
    """
  end

  # Returns how many rows were written.
  defp insert(select, params) do
    IngestRepo.query!("INSERT INTO git_file_changes (#{@columns}) #{select}", params, settings: @replicated).num_rows ||
      0
  end
end
