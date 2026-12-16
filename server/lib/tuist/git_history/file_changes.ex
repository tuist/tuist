defmodule Tuist.GitHistory.FileChanges do
  @moduledoc """
  A listed commit's files, stored as the paths it changed
  (`Tuist.GitHistory.FileChange`, in PostgreSQL) rather than as its whole
  listing.

  A commit takes part once its listing is stored whole (not truncated) and a
  ref owns it; one no branch or pull request owns is given a detached ref
  when it is written (`Tuist.GitHistory.detach/3`), forking where its first
  parents reach a commit a ref owns. Its rows are keyed by its place on the
  first-parent tree and read along its **chain**
  (`Tuist.GitHistory.chain/2`): its ref up to its position, then each ref it
  forks from up to the fork, the nearer ref winning for a path. A commit's
  files are each path's newest row along its chain, without the paths whose
  newest row has no blob. A row holds the path's number in the
  repository's paths (`Tuist.GitHistory.Path`), not the path.

  The rows a commit writes are what its files change from what the chain
  holds just below it: a row per path whose blob or mode differs, and a row
  without a blob per path below it the commit no longer has. The first
  written commit of a chain writes every file.

  Listings arrive in any order, and a commit written below others would
  change what they read. So every write that adds or removes rows first
  gives the written commits right above the place (`above/3`) a row of their
  own for each path involved, holding what they read until then. Their
  files stay what their listings said, and the paths between two commits'
  rows are at least the paths that differ between them.

  A commit's files come from an object staged in the account's storage
  (`Tuist.GitHistory.CommitUpload`): the client's upload, the whole tree or
  the change from a commit whose file changes are current, or one the server
  wrote for each request of an inline listing. The request that stores them
  writes them too, so a selection right after reads them; a job
  (`Tuist.GitHistory.Workers.FileChangesWorker`) finishes what it couldn't,
  reading the object again. An inline diff from a runs request
  (`write_from_diff/5`) is written from the request alone.

  The place a commit's rows were written for is kept on its listing
  (`changes_ref_id`, `changes_position`), with how many rows it holds
  (`changes_count`): what a ref's commits add up to since some position is
  what reading its files from there costs. The rows at a place are those of
  the listing that names it; a write that finds another's there removes
  them and clears that listing's place. A commit whose place changed (a
  fast-forward, a rebuild of the refs) is queued again and written at the
  new place from its staged files, or, once they are gone, from the rows it
  left at the old one. Only rows that would move up their own ref (a
  rebuild placed a commit below them) are not copied but retired: every
  commit above would be copied onto the rows of the next, so those commits'
  files are unknown until they are listed again.

  The rows of a ref that forks from none are kept. Any other ref's rows
  expire together, since a commit's files read every row below it:
  `changes_expires_at` on the listing says until when. That is the file
  retention after the ref was last renewed: a write on a ref whose rows have
  less than half of it left gives them all of it again, so a branch that
  keeps receiving commits (a development or release branch) keeps its rows.
  Expired rows are deleted daily (`delete_expired/0`), and below the lowest
  place anything still reads on a ref, a path keeps only its newest row
  (`compact/1`; none on a ref that forks from none once that row deletes
  it), so a kept ref's rows follow its tree rather than its
  history.

  One repository's writes run one at a time, under its ref lock, each in one
  transaction with the listing's place, so a reader sees a commit's rows
  together with the place that names them, or neither.
  """

  import Ecto.Query

  alias Ecto.Adapters.SQL
  alias Tuist.Accounts.Account
  alias Tuist.Environment
  alias Tuist.GitHistory
  alias Tuist.GitHistory.Commit
  alias Tuist.GitHistory.CommitListing
  alias Tuist.GitHistory.CommitUpload
  alias Tuist.GitHistory.Ref
  alias Tuist.GitHistory.Repository
  alias Tuist.GitHistory.Upload
  alias Tuist.GitHistory.Workers.FileChangesWorker
  alias Tuist.Repo

  require Logger

  @kept ~U[2100-01-01 00:00:00Z]
  @regular_file 0o100644
  @delete_batch 50_000
  @analyzed_rows 1_000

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

  @doc """
  Writes the commit's file changes at the place it holds, from its staged
  files, retiring the rows it left at a place it no longer holds. Returns
  `:written`; `:moved` when the rows were copied from its old place, or
  `:deferred` while a commit below it is queued to move first; `:current`
  when they are already there; `:pending` while the commit has no place (its
  first parents reach no commit a ref owns); `:unavailable` when its
  staged files don't add up to its file count; `:rejected` when the diff it
  was staged as no longer applies to its base's files (the commit counts as
  missing again); or `:skipped` when it has nothing to write from, or would
  be copied above a commit that is not going to move, or up its own ref
  (its rows are retired), or is placed below a compaction floor (`compact/1`).
  """
  # The staged objects are downloaded before the ref lock is taken, so
  # neither the lock nor a connection is held over a download.
  def write(repository_id, sha) do
    uploads = uploads(repository_id, sha)
    files = Enum.map(uploads, fn _upload -> Upload.temporary_path() end)

    try do
      source =
        case download(repository_id, uploads, files) do
          :ok when uploads != [] -> {:files, upload_kind(uploads), files}
          _missing -> :none
        end

      result =
        GitHistory.with_refs_lock(repository_id, fn ->
          listing = Repo.one(from(l in CommitListing, where: l.repository_id == ^repository_id and l.sha == ^sha))

          if listing && not listing.truncated,
            do: write_at_place(listing, commit(repository_id, sha) || detached(listing), source),
            else: :skipped
        end)

      if result == :rejected, do: discard_uploads(repository_id, uploads)
      result
    after
      Enum.each(files, &File.rm/1)
    end
  end

  defp uploads(repository_id, sha) do
    Repo.all(from(u in CommitUpload, where: u.repository_id == ^repository_id and u.sha == ^sha, order_by: u.id))
  end

  defp upload_kind([%CommitUpload{base_sha: base_sha} | _]) when is_binary(base_sha), do: {:diff, base_sha}
  defp upload_kind(_uploads), do: :tree

  defp download(_repository_id, [], _files), do: :ok

  defp download(repository_id, uploads, files) do
    account = account(repository_id)

    uploads
    |> Enum.zip(files)
    |> Enum.reduce_while(:ok, fn {upload, file}, :ok ->
      case Upload.download(upload.storage_key, account, file) do
        :ok ->
          {:cont, :ok}

        {:error, reason} ->
          Logger.warning("The staged files of #{upload.sha} could not be downloaded: #{inspect(reason)}")
          {:halt, :missing}
      end
    end)
  end

  defp account(repository_id) do
    Repo.one!(
      from(r in Repository, join: a in Account, on: a.id == r.account_id, where: r.id == ^repository_id, select: a)
    )
  end

  # The objects of a staging that no longer applies or was replaced. Those
  # of a written commit are kept for the listing retention, as a listing
  # is, so a commit that moves is written again from its files.
  defp discard_uploads(_repository_id, []), do: :ok

  defp discard_uploads(repository_id, uploads) do
    Repo.delete_all(from(u in CommitUpload, where: u.id in ^Enum.map(uploads, & &1.id)))
    account = account(repository_id)
    Tuist.Storage.delete_objects(Enum.map(uploads, & &1.storage_key), account)
  rescue
    error -> Logger.warning("Deleting staged commit files failed: #{Exception.message(error)}")
  end

  @doc """
  Stores a commit's files as a client uploaded them (`entries`, read once:
  the whole tree with `base_sha` nil, or the change from `base_sha`) and
  writes its file changes in the same request. `storage_key` is the upload's
  object, kept (`Tuist.GitHistory.CommitUpload`) when the write can't finish
  now, so the job can read it again. Returns `:written`, `:queued` or
  `:rejected`, as `Tuist.GitHistory.record_upload/5`.
  """
  def record_upload(repository_id, sha, entries, base_sha, storage_key) do
    kind = if base_sha, do: {:diff, base_sha}, else: :tree

    result =
      GitHistory.with_refs_lock(repository_id, fn ->
        # The upload replaces whatever staging the commit had.
        discard_uploads(repository_id, uploads(repository_id, sha))
        count = load(repository_id, entries)
        listing = stage_listing(repository_id, sha, base_sha, count)

        if storage_key do
          Repo.insert_all(CommitUpload, [
            %{
              repository_id: repository_id,
              sha: sha,
              storage_key: storage_key,
              base_sha: base_sha,
              entries_count: count,
              inserted_at: DateTime.utc_now()
            }
          ])
        end

        write_at_place(listing, commit(repository_id, sha) || detached(listing), {:loaded, kind})
      end)

    case result do
      written when written in [:written, :current] ->
        :written

      :rejected ->
        discard_uploads(repository_id, uploads(repository_id, sha))
        :rejected

      _queued ->
        enqueue(repository_id, sha)
        :queued
    end
  end

  # The listing row of a commit whose files are staged: replaced unless it
  # is stored (`Tuist.GitHistory.missing_listings/2`), as an upload is.
  defp stage_listing(repository_id, sha, base_sha, count) do
    now = DateTime.truncate(DateTime.utc_now(), :second)
    files_count = if base_sha, do: 0, else: count
    diff_count = if base_sha, do: count

    CommitListing
    |> Repo.insert_all(
      [
        %{
          repository_id: repository_id,
          sha: sha,
          files_count: files_count,
          truncated: false,
          base_sha: base_sha,
          diff_count: diff_count,
          inserted_at: now
        }
      ],
      on_conflict:
        from(l in CommitListing,
          where: ^dynamic(not (^GitHistory.stored_listing())),
          update: [
            set: [
              files_count: ^files_count,
              truncated: false,
              staged: true,
              base_sha: ^base_sha,
              diff_count: ^diff_count,
              inserted_at: ^now
            ]
          ]
        ),
      conflict_target: [:repository_id, :sha],
      returning: true
    )
    |> case do
      {1, [listing]} -> listing
      # A stored listing, left as it is.
      {0, []} -> Repo.one!(from(l in CommitListing, where: l.repository_id == ^repository_id and l.sha == ^sha))
    end
  end

  @doc """
  Stages one request of a commit's inline listing (`files`, maps with
  `path`, `git_blob_id` and `mode`) as an object of its own
  (`Tuist.GitHistory.Upload.encode_tree/1`), its listing's part.
  """
  def stage_listing_part(_repository_id, _sha, []), do: :ok

  def stage_listing_part(repository_id, sha, files) do
    key = "git-history/#{repository_id}/commit-files/#{sha}/#{UUIDv7.generate()}.deflate"
    :ok = Tuist.Storage.put_object(key, Upload.encode_tree(files), account(repository_id))

    Repo.insert_all(CommitUpload, [
      %{
        repository_id: repository_id,
        sha: sha,
        storage_key: key,
        entries_count: length(files),
        inserted_at: DateTime.utc_now()
      }
    ])

    :ok
  end

  @doc "The files the commit's staged uploads hold."
  def staged_count(repository_id, sha) do
    Repo.one(
      from(u in CommitUpload, where: u.repository_id == ^repository_id and u.sha == ^sha, select: sum(u.entries_count))
    ) || 0
  end

  @doc """
  Writes the file changes of a commit no listing is stored for from a diff
  against `base_sha`, whose file changes are current: the base's files with
  `diff` applied (maps with `path`, `status` and `blob`, empty or nil for a
  deleted path). The diff carries no mode, so a path keeps the base's and an
  added one is a regular file. Its listing row is stored with the rows and
  their place, in the same transaction, without staged files
  (`staged: false`): the commit is no longer missing a listing
  (`Tuist.GitHistory.missing_listings/2`) while its file changes are current.

  Returns `:written`. Otherwise it writes nothing and returns `:listed` when
  the commit has a listing row; `:no_base` when the base's file changes are
  not current; `:mismatch` when the diff does not apply to the base's files
  (it adds a path the base has, or changes or deletes one it lacks, as a
  submodule's); `:too_many_files` past `file_limit`; `:pending` while the
  commit has no place (it is not in the graph yet, or its first parents
  reach no commit a ref owns, or it is placed below a compaction floor,
  `compact/1`); or `:busy` when another write holds the
  repository's ref lock, which this one does not wait for.
  """
  def write_from_diff(repository_id, sha, base_sha, diff, file_limit) do
    with :ok <- unlisted(repository_id, sha),
         {:ok, entries} <- entries(diff) do
      GitHistory.with_refs_lock(
        repository_id,
        fn -> write_inline_diff(repository_id, sha, base_sha, entries, file_limit) end,
        wait: false
      )
    end
  end

  defp write_inline_diff(repository_id, sha, base_sha, entries, file_limit) do
    with :ok <- unlisted(repository_id, sha),
         {:ok, base} <- written_base(repository_id, base_sha),
         _count = load(repository_id, entries),
         {:ok, files_count} <- applied(repository_id, base),
         :ok <- if(files_count <= file_limit, do: :ok, else: :too_many_files),
         {:ok, listing} <- insert_listing(repository_id, sha, files_count),
         %{} = commit <- placed_commit(repository_id, sha),
         false <- below_floor?(commit.place) && :pending do
      write_rows(listing, commit, {:diff, base})
    else
      reason -> Repo.rollback(reason)
    end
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

  # A selection diff's entries as staged ones: an added or changed path has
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
    commit(repository_id, sha) || (detach(repository_id, sha) && commit(repository_id, sha)) || :pending
  end

  # A commit whose first parents reach no commit a ref owns gets a detached
  # ref that forks from none, so its files are known from the start.
  defp detach(repository_id, sha), do: GitHistory.detach(repository_id, sha, root: true)

  # A commit no ref owns gets a ref of its own to be written on, while there
  # is something to write there: its staged files, or the rows it left at a
  # place it was released from.
  defp detached(listing) do
    if (staged?(listing) or written(listing)) && detach(listing.repository_id, listing.sha),
      do: commit(listing.repository_id, listing.sha)
  end

  # A place on a ref below its compaction floor, or on one that forks from a
  # ref below that ref's floor: its chain reads where compaction left each
  # path only its newest row.
  defp below_floor?(place), do: Enum.any?(GitHistory.chain(place, :at), &(&1.hi < &1.floor))

  defp commit(repository_id, sha) do
    Repo.one(
      from(c in Commit,
        where: c.repository_id == ^repository_id and c.sha == ^sha and not is_nil(c.ref_id),
        select: %{place: {c.ref_id, c.position}, generation: c.generation}
      )
    )
  end

  defp write_at_place(listing, commit, source) do
    place = commit && commit.place
    written = written(listing)

    cond do
      place && written == place ->
        :current

      is_nil(place) ->
        unplace(listing, written, :pending)

      # What it would read below it was compacted away (`compact/1`).
      below_floor?(place) ->
        unplace(listing, written, :skipped)

      staged?(listing) ->
        write_staged(listing, commit, written, source)

      written ->
        move(listing, commit, written)

      true ->
        :skipped
    end
  end

  # The commit has no place it can be written at: the rows it left at the
  # one it had are retired.
  defp unplace(listing, written, status) do
    if written, do: retire(listing, written)
    mark(listing, nil, nil, nil)
    status
  end

  defp written(%CommitListing{changes_ref_id: ref_id, changes_position: position, changes_expires_at: expires_at})
       when is_integer(ref_id) and is_integer(position) do
    if DateTime.after?(expires_at, DateTime.utc_now()), do: {ref_id, position}
  end

  defp written(_listing), do: nil

  defp staged?(listing), do: listing.staged and DateTime.after?(listing.inserted_at, staged_since(DateTime.utc_now()))

  # A day early: the staged objects are deleted after the retention.
  defp staged_since(now), do: DateTime.add(now, -(GitHistory.listing_retention_days() - 1), :day)

  defp unstage(listing) do
    Repo.update_all(
      from(l in CommitListing, where: l.repository_id == ^listing.repository_id and l.sha == ^listing.sha),
      set: [staged: false]
    )
  end

  # Its files are gone (staged before the repository's file changes moved
  # here, or the objects were lost): missing again, so the next upload
  # replaces them.
  defp write_staged(listing, commit, written, :none) do
    unstage(listing)
    if written, do: move(listing, commit, written), else: :skipped
  end

  defp write_staged(listing, commit, written, {:files, kind, files}) do
    load(listing.repository_id, Stream.flat_map(files, &Upload.read(&1, entry_kind(kind))))
    write_staged(listing, commit, written, {:loaded, kind})
  end

  defp write_staged(listing, commit, written, {:loaded, :tree}) do
    # A listing an inline request staged without its count (`files_count`
    # 0) is whatever its parts hold.
    case staged_count() do
      count when count == listing.files_count or (listing.files_count == 0 and count > 0) ->
        if count != listing.files_count, do: set_files_count(listing, count)
        if written, do: retire(listing, written)
        write_rows(%{listing | files_count: count}, commit, :tree)

      _count ->
        :unavailable
    end
  end

  # A commit uploaded as a diff from a written base: the base's files with
  # the diff applied. A diff that no longer applies (the base's file changes
  # expired, or it adds a path the base has) is unstaged, so the commit
  # counts as missing again and its next upload replaces it.
  defp write_staged(listing, commit, written, {:loaded, {:diff, base_sha}}) do
    with {:ok, base} <- written_base(listing.repository_id, base_sha),
         {:ok, files_count} <- applied(listing.repository_id, base) do
      if written, do: retire(listing, written)
      set_files_count(listing, files_count)
      write_rows(%{listing | files_count: files_count}, commit, {:diff, base})
    else
      _no_longer_applies ->
        unstage(listing)
        if written, do: move(listing, commit, written), else: :rejected
    end
  end

  defp entry_kind({:diff, _base_sha}), do: :diff
  defp entry_kind(:tree), do: :tree

  defp set_files_count(listing, files_count) do
    Repo.update_all(
      from(l in CommitListing, where: l.repository_id == ^listing.repository_id and l.sha == ^listing.sha),
      set: [files_count: files_count]
    )
  end

  # Loads staged entries (maps with `path`, `git_blob_id`, `mode` and, for a
  # diff, `status`) into the transaction's `git_staged` table, each path
  # once (the last entry for it), with its number in the repository's paths,
  # which it adds. Returns how many entries there were. Copied, not bound,
  # so a 500,000-file tree is one stream rather than as many parameters.
  defp load(repository_id, entries) do
    Repo.query!("DROP TABLE IF EXISTS git_staged_raw, git_staged_ids, git_staged")

    Repo.query!("""
    CREATE TEMP TABLE git_staged_raw (seq bigserial, path text NOT NULL, status text NOT NULL, blob bytea,
      mode integer NOT NULL) ON COMMIT DROP
    """)

    copy = SQL.stream(Repo, "COPY git_staged_raw (path, status, blob, mode) FROM STDIN", [])
    counter = :counters.new(1, [])

    entries
    |> Stream.map(fn entry ->
      :counters.add(counter, 1, 1)
      copy_line(entry)
    end)
    |> Stream.chunk_every(2_000)
    |> Stream.into(copy)
    |> Stream.run()

    count = :counters.get(counter, 1)
    if count >= @analyzed_rows, do: Repo.query!("ANALYZE git_staged_raw")

    # Each path's id: those it adds as they are added, the others through
    # the MD5 index, whatever the statistics of the paths just added say
    # (`path_ids_sql/1`).
    Repo.query!("CREATE TEMP TABLE git_staged_ids (path text NOT NULL, id bigint NOT NULL) ON COMMIT DROP")

    %{num_rows: added} =
      Repo.query!(
        """
        WITH added AS (
          INSERT INTO git_paths (repository_id, path) SELECT DISTINCT $1::bigint, path FROM git_staged_raw
          ON CONFLICT DO NOTHING RETURNING id, path
        )
        INSERT INTO git_staged_ids SELECT path, id FROM added
        """,
        [repository_id]
      )

    if added >= @analyzed_rows, do: Repo.query!("ANALYZE git_staged_ids")

    %{num_rows: staged} =
      Repo.query!(
        """
        CREATE TEMP TABLE git_staged ON COMMIT DROP AS
        SELECT DISTINCT ON (r.path) coalesce(i.id, p.id) AS path_id, r.status, r.blob, r.mode
        FROM git_staged_raw r
        LEFT JOIN git_staged_ids i ON i.path = r.path
        LEFT JOIN LATERAL (
          SELECT id FROM git_paths
          WHERE i.id IS NULL AND repository_id = $1 AND md5(path) = md5(r.path) AND path = r.path LIMIT 1
        ) p ON TRUE
        ORDER BY r.path, r.seq DESC
        """,
        [repository_id]
      )

    Repo.query!("CREATE UNIQUE INDEX ON git_staged (path_id)")
    if staged >= @analyzed_rows, do: Repo.query!("ANALYZE git_staged")
    count
  end

  # A blob id as stored (`copy_blob/1`, for the rows a write copies in) and
  # read back (`blob_text/1`): an id Git prints (40 or 64 lowercase hex
  # characters) as its 20 or 32 bytes, empty as null (a deleted path), and
  # any other text as its own bytes, so it reads back as it was sent. Such a
  # text of exactly 20 or 32 bytes gets a NUL appended, which no text holds,
  # so it is never read as an id.
  defp copy_blob(""), do: "\\N"

  defp copy_blob(blob) when byte_size(blob) in [40, 64] do
    case Base.decode16(blob, case: :lower) do
      {:ok, _bytes} -> ["\\\\x", blob]
      :error -> ["\\\\x", Base.encode16(blob, case: :lower)]
    end
  end

  defp copy_blob(blob) when byte_size(blob) in [20, 32], do: ["\\\\x", Base.encode16(blob <> <<0>>, case: :lower)]
  defp copy_blob(blob), do: ["\\\\x", Base.encode16(blob, case: :lower)]

  defp blob_text(nil), do: nil
  defp blob_text(blob) when byte_size(blob) in [20, 32], do: Base.encode16(blob, case: :lower)
  defp blob_text(blob), do: String.trim_trailing(blob, <<0>>)

  defp copy_line(entry) do
    [
      copy_text(entry.path),
      ?\t,
      Map.get(entry, :status) || "A",
      ?\t,
      copy_blob(Map.get(entry, :git_blob_id) || ""),
      ?\t,
      Integer.to_string(Map.get(entry, :mode) || 0),
      ?\n
    ]
  end

  # COPY's text format: a backslash, tab, newline or carriage return in a
  # value is escaped.
  defp copy_text(text) do
    if String.contains?(text, ["\\", "\t", "\n", "\r"]),
      do: String.replace(text, ["\\", "\t", "\n", "\r"], &copy_escape/1),
      else: text
  end

  defp copy_escape("\\"), do: "\\\\"
  defp copy_escape("\t"), do: "\\t"
  defp copy_escape("\n"), do: "\\n"
  defp copy_escape("\r"), do: "\\r"

  defp staged_count do
    %{rows: [[count]]} = Repo.query!("SELECT count(*) FROM git_staged WHERE blob IS NOT NULL")
    count
  end

  # How many files the commit has once the staged diff is applied to the
  # base's. `:mismatch` when the diff does not apply: it adds a path the base
  # has, or changes or deletes one it lacks.
  defp applied(repository_id, base) do
    at_base = ids_state_sql(chain(base.place, :at), "SELECT path_id AS id FROM git_staged")

    %{rows: [[mismatched, added, deleted]]} =
      Repo.query!(
        """
        SELECT count(*) FILTER (WHERE (s.status = 'A') = (b.path_id IS NOT NULL)),
          count(*) FILTER (WHERE s.status = 'A'), count(*) FILTER (WHERE s.status = 'D')
        FROM git_staged s LEFT JOIN (#{at_base}) b ON b.path_id = s.path_id
        """,
        [repository_id]
      )

    if mismatched > 0, do: :mismatch, else: {:ok, base.files_count + added - deleted}
  end

  # Writes the commit's rows at its place from the staged files (`:tree`,
  # its whole tree) or a staged diff from a written base (`{:diff, base}`),
  # in the transaction that holds the ref lock, and marks the listing.
  defp write_rows(listing, %{place: {ref_id, position} = place}, source) do
    repository_id = listing.repository_id
    expires_at = expires_at(repository_id, place)
    claim(repository_id, ref_id, expires_at)
    vacate(listing, place)
    above = above(repository_id, place, listing.sha)
    below = chain(place, :below)

    old = build_files(repository_id, source, below)

    temp!(
      "git_changes",
      """
      SELECT coalesce(n.path_id, o.path_id) AS path_id, n.blob, coalesce(n.mode, 0) AS mode,
        o.blob AS old_blob, coalesce(o.mode, 0) AS old_mode
      FROM git_new n FULL OUTER JOIN #{old} o ON o.path_id = n.path_id
      WHERE (n.blob, n.mode) IS DISTINCT FROM (o.blob, o.mode)
      """,
      []
    )

    compensate_above(repository_id, place, above)

    %{num_rows: rows} =
      Repo.query!(
        """
        INSERT INTO git_file_changes (repository_id, ref_id, path_id, position, blob, mode)
        SELECT $1, $2, path_id, $3, blob, mode FROM git_changes
        ON CONFLICT (repository_id, ref_id, path_id, position)
          DO UPDATE SET blob = EXCLUDED.blob, mode = EXCLUDED.mode
        """,
        [repository_id, ref_id, position]
      )

    mark(listing, place, expires_at, count(listing, place, above, rows))
    :written
  end

  defp temp!(name, select, params) do
    params = if String.contains?(select, "$1"), do: params, else: []
    Repo.query!("DROP TABLE IF EXISTS #{name}")
    %{num_rows: rows} = Repo.query!("CREATE TEMP TABLE #{name} ON COMMIT DROP AS #{select}", params)
    # Every temp table is read by path: indexed, a lookup into it stays one
    # probe even when the planner, misled by rows just written to
    # `git_file_changes`, puts it inside a nested loop. Analyzed when large:
    # unanalyzed, the planner takes a table for about ten pages, which only
    # misleads it about a larger one.
    Repo.query!("CREATE INDEX ON #{name} (path_id)")
    if rows >= @analyzed_rows, do: Repo.query!("ANALYZE #{name}")
  end

  # `git_new`: the commit's files over the paths that can differ from what
  # is below it, and `git_old`: what its chain holds below it over the same
  # paths. For a whole tree, every path; for a diff, the diff's paths and
  # those with a row on the base's chain and not on the one below the
  # commit, or the other way round: when the base is the nearest written
  # commit below, the diff's alone.
  defp build_files(repository_id, :tree, below) do
    temp!(
      "git_new",
      "SELECT path_id, blob, CASE WHEN mode = 0 THEN #{@regular_file} ELSE mode END AS mode FROM git_staged WHERE blob IS NOT NULL",
      []
    )

    temp!("git_old", state_sql(below, "TRUE"), [repository_id])
    "git_old"
  end

  defp build_files(repository_id, {:diff, base}, below) do
    base_chain = chain(base.place, :at)
    ranges = between(base_chain, below)

    # With nothing between the base and the place (the base is the nearest
    # written commit below, as for a parent's diff), the candidates are the
    # diff's paths and what lies below them is what the base holds.
    candidates =
      case ranges do
        [] ->
          "SELECT path_id AS id FROM git_staged"

        ranges ->
          temp!(
            "git_candidates",
            """
            SELECT path_id FROM git_staged
            UNION
            SELECT f.path_id FROM git_file_changes f WHERE f.repository_id = $1 AND (#{ranges_sql(ranges)})
            """,
            [repository_id]
          )

          "SELECT path_id AS id FROM git_candidates"
      end

    temp!("git_base", ids_state_sql(base_chain, candidates), [repository_id])

    temp!(
      "git_new",
      """
      SELECT b.path_id, b.blob, b.mode FROM git_base b WHERE b.path_id NOT IN (SELECT path_id FROM git_staged)
      UNION ALL
      SELECT s.path_id, s.blob,
        CASE WHEN s.mode <> 0 THEN s.mode WHEN coalesce(b.mode, 0) <> 0 THEN b.mode ELSE #{@regular_file} END
      FROM git_staged s LEFT JOIN git_base b ON b.path_id = s.path_id
      WHERE s.blob IS NOT NULL
      """,
      []
    )

    if ranges == [] and same_chain?(base_chain, below) do
      "git_base"
    else
      temp!("git_old", ids_state_sql(below, candidates), [repository_id])
      "git_old"
    end
  end

  defp same_chain?(chain, other), do: Enum.map(chain, &{&1.ref_id, &1.hi}) == Enum.map(other, &{&1.ref_id, &1.hi})

  # A commit written below written ones changes what they read: each of them
  # gets, for every path the commit changes and it reads from below the
  # commit, a row holding what was there. It reads a path from below when
  # neither it nor anything between the two has a row for it: rows of commits
  # still to move up the ref may lie between.
  defp compensate_above(_repository_id, _place, []), do: :ok

  defp compensate_above(repository_id, place, above) do
    indexed = Enum.with_index(above)

    targets =
      Enum.map_join(indexed, ", ", fn {%{place: {ref_id, position}}, index} ->
        "(#{index}, #{ref_id}::bigint, #{position}::integer)"
      end)

    reads =
      Enum.map_join(indexed, ", ", fn {commit, index} ->
        commit.place
        |> read_above(place)
        |> Enum.map_join(", ", fn {ref_id, low, high} -> "(#{index}, #{ref_id}::bigint, #{low}, #{high})" end)
      end)

    %{rows: added} =
      Repo.query!(
        """
        WITH targets (idx, ref_id, position) AS (VALUES #{targets}),
          reads (idx, ref_id, lo, hi) AS (VALUES #{reads}),
          added AS (
            INSERT INTO git_file_changes (repository_id, ref_id, path_id, position, blob, mode)
            SELECT $1, t.ref_id, c.path_id, t.position, c.old_blob, c.old_mode
            FROM git_changes c CROSS JOIN targets t
            WHERE NOT EXISTS (
              SELECT 1 FROM reads r
              JOIN git_file_changes f ON f.repository_id = $1 AND f.ref_id = r.ref_id AND f.path_id = c.path_id
                AND f.position > r.lo AND f.position <= r.hi
              WHERE r.idx = t.idx
            )
            ON CONFLICT (repository_id, ref_id, path_id, position)
              DO UPDATE SET blob = EXCLUDED.blob, mode = EXCLUDED.mode
            RETURNING ref_id, position
          )
        SELECT count(*) FROM added
        """,
        [repository_id]
      )

    added
  end

  # Where a commit above the place reads from before it reaches the place:
  # its own place and its chain down to the place, as `{ref, above, up to}`.
  defp read_above(above, {ref_id, position}) do
    above
    |> chain(:at)
    |> Enum.reduce_while([], fn
      %{ref_id: ^ref_id, hi: high}, ranges -> {:halt, [{ref_id, position, high} | ranges]}
      %{ref_id: other, lo: low, hi: high}, ranges -> {:cont, [{other, low, high} | ranges]}
    end)
  end

  defp held_sql(places) do
    Enum.map_join(places, " OR ", fn {ref_id, position} ->
      "(ref_id = #{ref_id} AND position = #{position} AND position > 0)"
    end)
  end

  # How many rows the commit's place holds, and each commit above with it.
  defp count(_listing, _place, [], rows), do: rows

  defp count(listing, place, above, _rows) do
    counted =
      Map.new(
        Repo.query!(
          """
          SELECT ref_id, position, count(*) FROM git_file_changes
          WHERE repository_id = $1 AND (#{held_sql([place | Enum.map(above, & &1.place)])})
          GROUP BY ref_id, position
          """,
          [listing.repository_id]
        ).rows,
        fn [ref_id, position, count] -> {{ref_id, position}, count} end
      )

    for commit <- above do
      Repo.update_all(
        from(l in CommitListing, where: l.repository_id == ^listing.repository_id and l.sha == ^commit.sha),
        set: [changes_count: Map.get(counted, commit.place, 0)]
      )
    end

    Map.get(counted, place, 0)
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

  # The commit's place moved but its staged files are gone: the rows it
  # stored at its old place are kept as they were, compared with what was
  # below it there.
  defp copy(listing, %{place: {ref_id, position} = place}, {old_ref_id, old_position} = written) do
    expires_at = expires_at(listing.repository_id, place)
    claim(listing.repository_id, ref_id, expires_at)
    vacate(listing, place)

    %{num_rows: count} =
      Repo.query!(
        """
        INSERT INTO git_file_changes (repository_id, ref_id, path_id, position, blob, mode)
        SELECT repository_id, $2, path_id, $3, blob, mode FROM git_file_changes
        WHERE repository_id = $1 AND ref_id = $4 AND position = $5 AND position > 0
        ON CONFLICT (repository_id, ref_id, path_id, position)
          DO UPDATE SET blob = EXCLUDED.blob, mode = EXCLUDED.mode
        """,
        [listing.repository_id, ref_id, position, old_ref_id, old_position]
      )

    preserve_above(listing, place, :below)
    retire(listing, written)
    mark(listing, place, expires_at, count)
  end

  # Retires the rows the commit left at a place it no longer holds.
  defp retire(listing, place) do
    preserve_above(listing, place, :at)
    delete_place(listing.repository_id, place)
  end

  # Each place has one owner at a time: what another commit left at this one
  # (a branch rewritten, the refs rebuilt) goes before the commit's own rows,
  # and the listing that named it no longer does.
  defp vacate(listing, {ref_id, position} = place) do
    if rows_at?(listing.repository_id, place) do
      preserve_above(listing, place, :at)
      delete_place(listing.repository_id, place)

      Repo.update_all(
        from(l in CommitListing,
          where: l.repository_id == ^listing.repository_id and l.sha != ^listing.sha,
          where: l.changes_ref_id == ^ref_id and l.changes_position == ^position
        ),
        set: [changes_ref_id: nil, changes_position: nil, changes_expires_at: nil, changes_count: nil]
      )
    end
  end

  defp rows_at?(repository_id, {ref_id, position}) do
    Repo.exists?(
      from(f in "git_file_changes",
        where: f.repository_id == ^repository_id and f.ref_id == ^ref_id and f.position == ^position and f.position > 0,
        select: 1
      )
    )
  end

  defp delete_place(repository_id, {ref_id, position}) do
    Repo.query!(
      "DELETE FROM git_file_changes WHERE repository_id = $1 AND ref_id = $2 AND position = $3 AND position > 0",
      [repository_id, ref_id, position]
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

      at =
        "SELECT path_id FROM git_file_changes WHERE repository_id = $1 AND ref_id = $2 AND position = $3 AND position > 0"

      read = "f.path_id IN (#{at})"
      read = if which == :at, do: read, else: "#{read} AND NOT (f.ref_id = $2 AND f.position = $3)"

      %{num_rows: added} =
        Repo.query!(
          """
          INSERT INTO git_file_changes (repository_id, ref_id, path_id, position, blob, mode)
          SELECT $1, $4, p.path_id, $5, s.blob, coalesce(s.mode, 0)
          FROM (#{at}) AS p
          LEFT JOIN (#{state_sql(chain(commit.place, :below), read)}) AS s ON s.path_id = p.path_id
          WHERE NOT EXISTS (
            SELECT 1 FROM git_file_changes x
            WHERE x.repository_id = $1 AND x.ref_id = $4 AND x.position = $5 AND x.path_id = p.path_id
          )
          ON CONFLICT (repository_id, ref_id, path_id, position)
            DO UPDATE SET blob = EXCLUDED.blob, mode = EXCLUDED.mode
          """,
          [listing.repository_id, ref_id, position, above_ref_id, above_position]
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
    # A detached ref that forks from none expires like any other.
    roots = Repo.all(from(r in Ref, where: r.id in ^refs and is_nil(r.parent_ref_id) and not r.detached, select: r.id))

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

  defp renew(_repository_id, [], _expires_at), do: :ok

  defp renew(repository_id, ref_ids, expires_at) do
    Repo.update_all(
      from(r in Ref,
        where: r.repository_id == ^repository_id and r.id in ^ref_ids,
        where: r.file_changes_expires_at > ^DateTime.utc_now() and r.file_changes_expires_at < ^expires_at
      ),
      set: [file_changes_expires_at: expires_at]
    )

    Repo.update_all(
      from(l in CommitListing,
        where: l.repository_id == ^repository_id and l.changes_ref_id in ^ref_ids,
        where: l.changes_expires_at > ^DateTime.utc_now()
      ),
      set: [changes_expires_at: expires_at]
    )
  end

  # The ref is written to until `expires_at` at least. A ref whose rows
  # expired and that is written to again (a branch that stopped and resumed)
  # loses them first: a chain reads a ref's rows only while it is live, and
  # renewing it would bring them back.
  defp claim(repository_id, ref_id, expires_at) do
    Repo.query!(
      """
      WITH old AS (SELECT file_changes_expires_at AS expires_at FROM git_refs WHERE id = $2),
        purged AS (
          DELETE FROM git_file_changes
          WHERE repository_id = $1 AND ref_id = $2 AND (SELECT expires_at FROM old) <= now()
        )
      UPDATE git_refs SET file_changes_expires_at = $3
      WHERE id = $2 AND (file_changes_expires_at IS NULL OR file_changes_expires_at <= now()
        OR file_changes_expires_at < $3)
      """,
      [repository_id, ref_id, expires_at]
    )
  end

  defp within(segments) do
    Enum.reduce(segments, dynamic(false), fn %{ref_id: ref_id, hi: hi}, acc ->
      dynamic([l], ^acc or (l.changes_ref_id == ^ref_id and l.changes_position <= ^hi))
    end)
  end

  defp mark(listing, place, expires_at, count) do
    {ref_id, position} = place || {nil, nil}

    Repo.update_all(
      from(l in CommitListing, where: l.repository_id == ^listing.repository_id and l.sha == ^listing.sha),
      set: [changes_ref_id: ref_id, changes_position: position, changes_expires_at: expires_at, changes_count: count]
    )
  end

  @doc """
  The files of the commit at `place` with their blobs, as
  `%{path:, git_blob_id:}`: all of them, or those `:match` (a pattern from
  `Tuist.Tests.Coverage.ExcludedPaths.pattern/1`) matches, those directly
  inside `:directories` (as `Path.dirname/1` names them), or `:paths`.
  """
  def files(repository_id, place, opts \\ []) do
    chain = chain(place, :at)

    {sql, params} =
      case narrowed_sql(opts) do
        {ids, params} -> {ids_state_sql(chain, ids), params}
        nil -> {state_sql(chain, "TRUE"), []}
      end

    Enum.map(
      Repo.query!("SELECT p.path, s.blob FROM (#{sql}) s JOIN git_paths p ON p.id = s.path_id", [
        repository_id | params
      ]).rows,
      fn [path, blob] -> %{path: path, git_blob_id: blob_text(blob)} end
    )
  end

  @doc "The blob of each of `paths` at `place`, by path; a path the commit lacks is absent."
  def blobs(repository_id, place, paths) do
    repository_id |> files(place, paths: paths) |> Map.new(&{&1.path, &1.git_blob_id})
  end

  @doc """
  The files that differ between the commits at two places, by path, as
  `%{path:, from:, to:}` with the blob at each, nil where the commit lacks
  the path, narrowed as `files/3` is. Only the paths with a row on one
  commit's chain and not the other's are compared, in one query: each
  chain's newest row for those paths, side by side.
  """
  # Only the paths with a row on one chain and not the other can differ:
  # they are gathered first, narrowed by their text (a pattern runs over
  # those paths alone, not the repository's every path), and each is looked
  # up on both chains by the primary key (`ids_state_sql/2`).
  def changed(repository_id, from_place, to_place, opts \\ []) do
    from_chain = chain(from_place, :at)
    to_chain = chain(to_place, :at)

    case between(from_chain, to_chain) do
      [] ->
        []

      ranges ->
        {condition, params} = path_condition(opts)

        Enum.map(
          Repo.query!(
            """
            WITH candidates AS MATERIALIZED (
              SELECT DISTINCT f.path_id FROM git_file_changes f
              WHERE f.repository_id = $1 AND (#{ranges_sql(ranges)})
            ),
            narrowed AS MATERIALIZED (
              SELECT p.id FROM candidates c JOIN git_paths p ON p.id = c.path_id WHERE #{condition}
            )
            SELECT p.path, a.blob, b.blob
            FROM (#{ids_state_sql(from_chain, "SELECT id FROM narrowed")}) a
            FULL OUTER JOIN (#{ids_state_sql(to_chain, "SELECT id FROM narrowed")}) b ON b.path_id = a.path_id
            JOIN git_paths p ON p.id = coalesce(a.path_id, b.path_id)
            WHERE a.blob IS DISTINCT FROM b.blob
            ORDER BY p.path
            """,
            [repository_id | params]
          ).rows,
          fn [path, from, to] -> %{path: path, from: blob_text(from), to: blob_text(to)} end
        )
    end
  end

  # `narrowed_sql/1`'s narrowing as a condition on a path's text, `p.path`.
  defp path_condition(opts) do
    case Enum.find(opts, fn {key, _value} -> key in [:match, :directories, :paths] end) do
      {:match, pattern} when is_binary(pattern) -> {"p.path ~ $2", [pattern]}
      {:directories, directories} -> {"#{dirname_sql("p.path")} = ANY($2::text[])", [Enum.uniq(directories)]}
      {:paths, paths} -> {"p.path = ANY($2::text[])", [Enum.uniq(paths)]}
      _ -> {"TRUE", []}
    end
  end

  defp dirname_sql(path),
    do: "CASE WHEN position('/' in #{path}) > 0 THEN regexp_replace(#{path}, '/[^/]*$', '') ELSE '.' END"

  # The ids (as `id`) of the repository's paths a pattern matches, directly
  # inside directories, or among paths, with its parameters (`$2`); nil when
  # not narrowed. Looked up by path along a chain (`ids_state_sql/2`), not
  # as a condition on the chain's rows: planned before a new repository's
  # rows are analyzed, that condition is checked against every path for
  # each row.
  defp narrowed_sql(opts) do
    paths = "SELECT id FROM git_paths WHERE repository_id = $1"

    case Enum.find(opts, fn {key, _value} -> key in [:match, :directories, :paths] end) do
      {:match, pattern} when is_binary(pattern) -> {"#{paths} AND path ~ $2", [pattern]}
      {:directories, directories} -> {"#{paths} AND #{dirname_sql("path")} = ANY($2::text[])", [Enum.uniq(directories)]}
      {:paths, paths} -> {path_ids_sql("$2"), [Enum.uniq(paths)]}
      _ -> nil
    end
  end

  # The ids of the paths in the text array `param`: one lookup per path in
  # the paths' MD5 index. The `LIMIT` keeps the planner from turning it into
  # a join, which, before a new repository's paths are analyzed, it plans as
  # a scan of every path per requested one.
  defp path_ids_sql(param) do
    """
    SELECT p.id FROM unnest(#{param}::text[]) AS x (path)
    CROSS JOIN LATERAL (
      SELECT id FROM git_paths WHERE repository_id = $1 AND md5(path) = md5(x.path) AND path = x.path LIMIT 1
    ) p
    """
  end

  # The positions on one chain and not the other, per ref.
  defp between(from_chain, to_chain) do
    from = Map.new(from_chain, &{&1.ref_id, &1})
    to = Map.new(to_chain, &{&1.ref_id, &1})

    for ref_id <- Enum.uniq(Map.keys(from) ++ Map.keys(to)),
        segment = from[ref_id] || to[ref_id],
        [lo, hi] = Enum.sort([hi_on(from, ref_id, segment.lo), hi_on(to, ref_id, segment.lo)]),
        lo < hi,
        do: %{ref_id: ref_id, lo: lo, hi: hi}
  end

  # How far a chain reads a ref: from its fork when it doesn't read it.
  defp hi_on(chain, ref_id, lo), do: max(lo, (chain[ref_id] || %{hi: lo}).hi)

  defp ranges_sql(ranges) do
    Enum.map_join(ranges, " OR ", fn %{ref_id: ref_id, lo: lo, hi: hi} ->
      "(f.ref_id = #{ref_id} AND f.position > #{lo} AND f.position <= #{hi} AND f.position > 0)"
    end)
  end

  # Each path's newest row along the chain, the nearest ref first, without
  # the paths that row says are gone: `path_id`, `blob`, `mode`. `$1` is the
  # repository; the chain's integers are inlined.
  defp state_sql(chain, condition) do
    values = chain_values(chain)

    """
    SELECT path_id, blob, mode FROM (
      SELECT DISTINCT ON (f.path_id) f.path_id, f.blob, f.mode
      FROM (VALUES #{values}) AS ch (ref_id, lo, hi, idx)
      JOIN git_file_changes f ON f.repository_id = $1 AND f.ref_id = ch.ref_id AND f.position > ch.lo
        AND f.position <= ch.hi
      WHERE #{condition}
      ORDER BY f.path_id, ch.idx, f.position DESC
    ) newest
    WHERE blob IS NOT NULL
    """
  end

  # `state_sql/2` for the path ids `ids` selects (as `id`), driven from them:
  # each path's newest row on each ref of the chain is one backward probe of
  # the primary key (`ORDER BY position DESC LIMIT 1`), and the nearest ref's
  # wins, so a lookup costs the same however often the path changed. Started
  # from the rows instead, a planner whose statistics predate the rows a
  # write just added (a new repository, a first tree) scans the whole chain
  # for a handful of paths. The chain's `OFFSET 0` keeps its bounds columns
  # rather than constants: the planner then cannot prove `position > 0`,
  # which the `(repository_id, ref_id, position)` index is partial on, so it
  # never picks that index and filters a ref's every row by path for each
  # path. Queries by place or position range say `position > 0` to use it.
  defp ids_state_sql(chain, ids) do
    """
    SELECT ids.id AS path_id, r.blob, r.mode
    FROM (#{ids}) ids
    CROSS JOIN LATERAL (
      SELECT s.blob, s.mode
      FROM (SELECT * FROM (VALUES #{chain_values(chain)}) AS v (ref_id, lo, hi, idx) OFFSET 0) ch
      CROSS JOIN LATERAL (
        SELECT f.blob, f.mode FROM git_file_changes f
        WHERE f.repository_id = $1 AND f.ref_id = ch.ref_id AND f.path_id = ids.id
          AND f.position > ch.lo AND f.position <= ch.hi
        ORDER BY f.position DESC
        LIMIT 1
      ) s
      ORDER BY ch.idx
      LIMIT 1
    ) r
    WHERE r.blob IS NOT NULL
    """
  end

  # A place's chain as `GitHistory.chain/2` gives it, without the refs whose
  # file changes expired (or were never written): their rows are no longer
  # read, until the daily `delete_expired/0` removes them.
  defp chain(place, which) do
    now = DateTime.utc_now()
    Enum.filter(GitHistory.chain(place, which), &(&1.expires_at && DateTime.after?(&1.expires_at, now)))
  end

  # A chain with no live ref matches no row.
  defp chain_values([]), do: "(0::bigint, 0, 0, 0)"

  defp chain_values(chain) do
    chain
    |> Enum.with_index()
    |> Enum.map_join(", ", fn {segment, index} ->
      "(#{segment.ref_id}::bigint, #{Map.get(segment, :lo, 0)}, #{segment.hi}, #{index})"
    end)
  end

  @doc """
  Compacts every repository's file changes (`compact/1`). Returns how many
  rows were deleted. Run daily by `Tuist.Tests.Coverage.Workers.RetentionWorker`.
  """
  def compact do
    from(r in Ref, where: not is_nil(r.file_changes_expires_at), distinct: true, select: r.repository_id)
    |> Repo.all()
    |> Enum.reduce(0, &(&2 + compact(&1)))
  end

  @doc """
  Deletes the rows of the repository's refs that nothing can read any more,
  so a ref that keeps its rows (the default branch's) holds each path's
  newest rows rather than its whole history. Returns how many were deleted;
  0 when another write holds the repository's ref lock (the next day's run
  catches up).

  A ref's **floor** is the lowest position anything can still read or write
  on it: its lowest commit the graph still holds (a commit past the graph's
  window is never placed again), its lowest listing written on it whose
  commit the graph holds (a moved commit is copied from its old place), and
  the lowest fork of a ref forking from it above position 0 (one forking at
  0 reads none of its rows). Every read is at or above the
  floor, so below it a path needs only its newest row, and the older ones
  go: a read at or above the floor finds the same newest row. The floor only
  rises, is raised under the ref lock, and is kept on the ref
  (`git_refs.file_changes_floor`), where `write/2` refuses a place below it.
  Nothing writes below it once it is kept, so the deletes then run in
  batches of positions outside the lock, driven by the rows between the
  floor of the previous run (`file_changes_compacted`) and the new one: each
  deletes the older rows of its path, and, on a ref that forks from none,
  the row itself when it deletes the path, since nothing lies below it.
  """
  def compact(repository_id) do
    case GitHistory.with_refs_lock(repository_id, fn -> raise_floors(repository_id) end, wait: false) do
      :busy ->
        0

      refs ->
        Enum.reduce(refs, 0, fn [ref_id, root?, lo, floor], total ->
          total + compact_ref(repository_id, {ref_id, root?}, lo, floor)
        end)
    end
  end

  # Each probe reads the first entry of an index: the ref's commits by
  # position, its written listings by position (from the current floor up:
  # below it none is read), the refs forking from it by fork. Refs nothing
  # reads keep their floor.
  defp raise_floors(repository_id) do
    Repo.query!(
      """
      UPDATE git_refs r SET file_changes_floor = f.floor
      FROM (
        SELECT r.id, LEAST(
          (SELECT c.position FROM git_commits c WHERE c.ref_id = r.id ORDER BY c.position LIMIT 1),
          (
            SELECT l.changes_position FROM git_commit_listings l
            WHERE l.changes_ref_id = r.id AND l.changes_position >= r.file_changes_floor
              AND l.repository_id = $1 AND l.changes_expires_at > now()
              AND EXISTS (SELECT 1 FROM git_commits c WHERE c.repository_id = $1 AND c.sha = l.sha)
            ORDER BY l.changes_position
            LIMIT 1
          ),
          (
            SELECT k.fork_position FROM git_refs k
            WHERE k.parent_ref_id = r.id AND k.fork_position > 0
            ORDER BY k.fork_position
            LIMIT 1
          )
        ) AS floor
        FROM git_refs r
        WHERE r.repository_id = $1 AND r.file_changes_expires_at IS NOT NULL
      ) f
      WHERE r.id = f.id AND f.floor > r.file_changes_floor
      """,
      [repository_id]
    )

    Repo.query!(
      """
      SELECT id, parent_ref_id IS NULL, file_changes_compacted, file_changes_floor FROM git_refs
      WHERE repository_id = $1 AND file_changes_compacted < file_changes_floor
      """,
      [repository_id]
    ).rows
  end

  @compact_positions 500

  defp compact_ref(repository_id, {ref_id, root?} = ref, lo, floor) when lo < floor do
    to = min(lo + @compact_positions, floor)

    {:ok, deleted} =
      Repo.transaction(
        fn ->
          %{num_rows: deleted} =
            Repo.query!(
              """
              DELETE FROM git_file_changes WHERE ctid = ANY(ARRAY(
                SELECT o.ctid
                FROM (
                  SELECT path_id, max(position) AS top FROM git_file_changes
                  WHERE repository_id = $1 AND ref_id = $2 AND position >= $3 AND position < $4 AND position > 0
                  GROUP BY path_id
                ) n
                CROSS JOIN LATERAL (
                  SELECT f.ctid FROM git_file_changes f
                  WHERE f.repository_id = $1 AND f.ref_id = $2 AND f.path_id = n.path_id AND f.position < n.top
                  OFFSET 0
                ) o
              ))
              """,
              [repository_id, ref_id, lo, to],
              timeout: to_timeout(minute: 5)
            )

          Repo.update_all(from(r in Ref, where: r.id == ^ref_id), set: [file_changes_compacted: to])
          deleted + drop_deleted_paths(repository_id, ref_id, root?, lo, to)
        end,
        timeout: to_timeout(minute: 5)
      )

    deleted + compact_ref(repository_id, ref, to, floor)
  end

  defp compact_ref(_repository_id, _ref, _from, _floor), do: 0

  # Once the chunk's older rows are gone, a path a commit below the floor
  # deleted keeps only its empty row, which reads like no row: on a ref that
  # forks from none nothing lies below it, so it goes too. On a forking ref
  # it hides the parent's row for the path, and stays.
  defp drop_deleted_paths(_repository_id, _ref_id, false, _lo, _to), do: 0

  defp drop_deleted_paths(repository_id, ref_id, true, lo, to) do
    %{num_rows: deleted} =
      Repo.query!(
        """
        DELETE FROM git_file_changes
        WHERE repository_id = $1 AND ref_id = $2 AND position >= $3 AND position < $4 AND position > 0
          AND blob IS NULL
        """,
        [repository_id, ref_id, lo, to],
        timeout: to_timeout(minute: 5)
      )

    deleted
  end

  @doc """
  Deletes the file changes that expired and the staged uploads past the
  listing retention with their objects. Returns how many rows were deleted.
  Run daily by `Tuist.Tests.Coverage.Workers.RetentionWorker`.

  A ref's rows go once the ref expired or no longer exists, and no listing
  whose changes are kept still names it: a commit whose ref was dropped
  (a detached ref taken over, the refs rebuilt) is copied from its old place
  until then.
  """
  def delete_expired do
    deleted =
      Enum.reduce(expired_refs(), 0, fn [repository_id, ref_id], total ->
        total + delete_ref_rows(repository_id, ref_id, 0)
      end)

    cutoff = DateTime.add(DateTime.utc_now(), -GitHistory.listing_retention_days(), :day)

    from(u in CommitUpload, where: u.inserted_at < ^cutoff)
    |> Repo.all()
    |> Enum.group_by(& &1.repository_id)
    |> Enum.each(fn {repository_id, uploads} -> discard_uploads(repository_id, uploads) end)

    deleted
  end

  # Every ref the table holds rows for, found by skipping along the primary
  # key (one probe per ref rather than a scan of every row), less the live
  # ones and those a kept listing names.
  defp expired_refs do
    Repo.query!(
      """
      WITH RECURSIVE held (repository_id, ref_id) AS (
        (SELECT repository_id, ref_id FROM git_file_changes ORDER BY repository_id, ref_id LIMIT 1)
        UNION ALL
        SELECT n.repository_id, n.ref_id FROM held h
        CROSS JOIN LATERAL (
          SELECT f.repository_id, f.ref_id FROM git_file_changes f
          WHERE (f.repository_id, f.ref_id) > (h.repository_id, h.ref_id)
          ORDER BY f.repository_id, f.ref_id
          LIMIT 1
        ) n
      )
      SELECT h.repository_id, h.ref_id FROM held h
      WHERE NOT EXISTS (SELECT 1 FROM git_refs r WHERE r.id = h.ref_id AND r.file_changes_expires_at > now())
        AND NOT EXISTS (
          SELECT 1 FROM git_commit_listings l
          WHERE l.changes_ref_id = h.ref_id AND l.repository_id = h.repository_id AND l.changes_expires_at > now()
        )
      """,
      [],
      timeout: :infinity
    ).rows
  end

  defp delete_ref_rows(repository_id, ref_id, total) do
    %{num_rows: deleted} =
      Repo.query!(
        """
        DELETE FROM git_file_changes WHERE ctid = ANY(ARRAY(
          SELECT ctid FROM git_file_changes WHERE repository_id = $1 AND ref_id = $2 LIMIT $3
        ))
        """,
        [repository_id, ref_id, @delete_batch]
      )

    if deleted == @delete_batch,
      do: delete_ref_rows(repository_id, ref_id, total + deleted),
      else: total + deleted
  end
end
