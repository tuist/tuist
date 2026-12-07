defmodule Tuist.TestImpactAnalysis.Storage do
  @moduledoc """
  Writes and reads coverage-based test selection's diffs and impact runs.

  An impact run and the decision it made (`Tuist.TestImpactAnalysis.Decision`)
  are one PostgreSQL row (`Tuist.TestImpactAnalysis.RunRecord`): the client
  asks for a shard plan pointing to the run a few hundred milliseconds after
  creating it, and its shards and the fold read it again later, so it's
  read back where a committed write is visible to every reader. ClickHouse
  keeps a copy (`test_impact_runs`, and the decision's tests in
  `test_impact_run_selected`) for the selections pages and servers on the
  previous release; a run PostgreSQL doesn't hold, which a server on the
  previous release wrote, is read from there.

  Diffs stay in ClickHouse (`test_impact_diffs`), for the Changed files tab
  and the commit's file changes: nothing decides from a diff read back.
  """
  import Ecto.Query

  alias Tuist.IngestRepo
  alias Tuist.Repo
  alias Tuist.TestImpactAnalysis.BuildSystem
  alias Tuist.TestImpactAnalysis.Diff
  alias Tuist.TestImpactAnalysis.Run
  alias Tuist.TestImpactAnalysis.RunRecord

  require Logger

  @build_context_value_limit 1_024
  @param_bytes Application.compile_env(:tuist, [__MODULE__, :param_bytes], 100_000)

  @doc """
  Runs `sql` with its parameters in the request body (`multipart`) rather
  than the URL, whose 1 MiB limit a list of tests, paths or file sets
  outgrows at scale. The driver names multipart fields from string keys.
  `repo:` picks the repository (`IngestRepo` by default); other options go
  to it.
  """
  def query!(sql, params, opts \\ []) do
    {repo, opts} = Keyword.pop(opts, :repo, IngestRepo)
    repo.query!(sql, Map.new(params, fn {key, value} -> {to_string(key), value} end), Keyword.put(opts, :multipart, true))
  end

  @doc """
  Binds `values` as one array for `query!/3`: `{sql, params}`, where `sql`
  concatenates parameters `name_0`, `name_1`, … of `type` back into the
  array. ClickHouse refuses a field past `http_max_field_value_size` (128 KiB
  by default), which a list of paths and blobs outgrows, so each parameter
  stays under it.
  """
  def array_param(name, type, values) do
    chunks =
      Enum.chunk_while(
        values,
        {[], 0},
        fn value, {chunk, size} ->
          value_size = param_size(value)

          if chunk != [] and size + value_size > @param_bytes,
            do: {:cont, Enum.reverse(chunk), {[value], value_size}},
            else: {:cont, {[value | chunk], size + value_size}}
        end,
        fn
          {[], _size} -> {:cont, {[], 0}}
          {chunk, _size} -> {:cont, Enum.reverse(chunk), {[], 0}}
        end
      )

    chunks = if chunks == [], do: [[]], else: chunks
    names = Enum.map(0..(length(chunks) - 1), &"#{name}_#{&1}")

    {"arrayConcat(#{Enum.map_join(names, ", ", &"{#{&1}:#{type}}")})", names |> Enum.zip(chunks) |> Map.new()}
  end

  @doc """
  Binds `values`, strings without commas, as one `Array(String)` for
  `query!/3`: `{sql, params}`, where `sql` splits parameters `name_0`,
  `name_1`, … of comma-joined values back into the array, leaving out empty
  values. A string is one literal, where ClickHouse holds an array
  parameter's every element as a literal while analysing, so a list of
  hundreds of thousands of line sets is sent this way, each parameter under
  `http_max_field_value_size` as in `array_param/3`.
  """
  def joined_param(name, values) do
    {_sql, params} = array_param(name, "Array(String)", Enum.map(values, &to_string/1))
    parts = Enum.map(0..(map_size(params) - 1), &"#{name}_#{&1}")

    {"arrayFilter(x -> x != '', arrayConcat(#{Enum.map_join(parts, ", ", &"splitByChar(',', {#{&1}:String})")}))",
     Map.new(params, fn {key, chunk} -> {key, Enum.join(chunk, ",")} end)}
  end

  @doc """
  Binds `values`, strings that never hold a NUL byte (Git paths, statuses,
  blob ids), as one `Array(String)` for `query!/3`, empty strings kept:
  `{sql, params}`, where `sql` splits parameters `name_0`, `name_1`, … of
  NUL-joined values back into the array. One string is one literal for
  ClickHouse to analyse, where an array parameter is one per element, so a
  diff of 50,000 paths stays cheap; each parameter stays under
  `http_max_field_value_size` as in `array_param/3`.
  """
  def strings_param(_name, []), do: {"CAST([], 'Array(String)')", %{}}

  def strings_param(name, values) do
    {_sql, params} = array_param(name, "Array(String)", values)
    parts = Enum.map(0..(map_size(params) - 1), &"#{name}_#{&1}")

    {"arrayConcat(#{Enum.map_join(parts, ", ", &"splitByChar('\\0', {#{&1}:String})")})",
     Map.new(params, fn {key, chunk} -> {key, Enum.join(chunk, <<0>>)} end)}
  end

  # The bytes a value takes in the field, with quotes and separators.
  defp param_size(value) when is_binary(value), do: byte_size(value) + 4
  defp param_size(value) when is_tuple(value), do: value |> Tuple.to_list() |> Enum.map(&param_size/1) |> Enum.sum()
  defp param_size(_value), do: 24

  @doc """
  Stores the diff between a baseline and the checked-out commit. `changed_files`
  are maps with `path`, `status`, `blob` (absent for deleted files) and
  `affected_modules`, all of them: released clients send at most the first
  5,000 of a larger diff, and `changed_files_count`, which defaults to how
  many were given, keeps its total size.
  """
  def put_diff(%{project_id: project_id, commit_sha: commit_sha, baseline_sha: baseline_sha} = attrs) do
    changed_files = Map.get(attrs, :changed_files, [])

    IngestRepo.insert_all(Diff, [
      %{
        project_id: project_id,
        commit_sha: commit_sha,
        baseline_sha: baseline_sha,
        changed_files:
          Enum.map(changed_files, &{&1.path, &1.status, Map.get(&1, :blob) || "", Map.get(&1, :affected_modules) || []}),
        changed_files_count: Map.get(attrs, :changed_files_count) || length(changed_files),
        inserted_at: NaiveDateTime.utc_now()
      }
    ])

    :ok
  end

  @doc """
  The stored diff between `baseline_sha` and the checked-out `commit_sha`,
  with its changed files as maps.
  """
  def get_diff(project_id, commit_sha, baseline_sha) do
    query =
      from(d in Diff,
        where: d.project_id == ^project_id and d.commit_sha == ^commit_sha and d.baseline_sha == ^baseline_sha,
        limit: 1
      )

    case IngestRepo.with_retry(fn -> IngestRepo.one(query) end) do
      nil -> {:error, :not_found}
      diff -> {:ok, with_changed_files(diff)}
    end
  end

  @doc """
  The stored diffs of the checked-out `commit_shas`, one per commit and
  baseline, as `get_diff/3` returns them.
  """
  def list_diffs(_project_id, []), do: []

  def list_diffs(project_id, commit_shas) do
    query = from(d in Diff, where: d.project_id == ^project_id and d.commit_sha in ^commit_shas)
    query |> IngestRepo.all() |> Enum.uniq_by(&{&1.commit_sha, &1.baseline_sha}) |> Enum.map(&with_changed_files/1)
  end

  defp with_changed_files(diff) do
    changed_files =
      Enum.map(diff.changed_files, fn {path, status, blob, affected_modules} ->
        %{path: path, status: status, blob: blob, affected_modules: affected_modules}
      end)

    %{diff | changed_files: changed_files}
  end

  @doc """
  Records an impact run in PostgreSQL, with its decision when `attrs` has
  one (`Decision.encode/1`), and copies it to ClickHouse. `rule_trace`
  entries are maps with `rule`, `selected`, `skipped` and `verdict`;
  `build_context` keeps only the keys the server knows, each value capped in
  length.
  """
  def create_run(attrs) do
    attrs =
      attrs
      |> Map.put_new_lazy(:id, &UUIDv7.generate/0)
      |> Map.put(:inserted_at, NaiveDateTime.utc_now())
      |> Map.update(:build_context, %{}, &build_context/1)
      |> Map.update(:rule_trace, [], fn trace ->
        Enum.map(trace, &{&1.rule, &1.selected, &1.skipped, &1.verdict})
      end)
      |> then(fn attrs ->
        files = Map.get(attrs, :dirty_files, [])

        Map.merge(attrs, %{
          dirty_files: Enum.map(files, &{&1.path, &1.status, Map.get(&1, :blob) || ""}),
          # Only a client's complete list (`uncommitted_files`) keeps head
          # blobs: their presence is what lets the run be a baseline.
          dirty_head_blobs:
            if(files != [] and Enum.all?(files, &Map.get(&1, :complete)),
              do: Enum.map(files, &(Map.get(&1, :head_blob) || "")),
              else: []
            )
        })
      end)

    with {:ok, run} <- attrs |> Run.create_changeset() |> Ecto.Changeset.apply_action(:insert) do
      {:ok, _} = run |> record(Map.take(attrs, [:decision, :universe_count, :universe_digest])) |> Repo.insert()
      copy(run.id, fn -> IngestRepo.insert(run) end)
      # Like a run read back, which doesn't load the files.
      {:ok, run |> with_rule_trace_maps() |> Map.merge(%{dirty_files: [], dirty_head_blobs: [], stored_in: :postgres})}
    end
  end

  @doc """
  Copies what `fun` writes of the impact run `id` to ClickHouse. Nothing
  decides from the copy, so a failed write is logged rather than failing
  the runs request.
  """
  def copy(id, fun) do
    fun.()
    :ok
  rescue
    error ->
      Logger.warning("Copying impact run #{id} to ClickHouse failed: #{Exception.message(error)}")
      :error
  end

  @doc """
  The PostgreSQL row (`RunRecord`) of `run`, as `create_run/1` built it,
  with `decision`'s fields (`Decision.encode/1`).
  """
  def record(%Run{} = run, decision) do
    {paths, statuses, blobs} =
      Enum.reduce(Enum.reverse(run.dirty_files), {[], [], []}, fn {path, status, blob}, {paths, statuses, blobs} ->
        {[path | paths], [status | statuses], [blob | blobs]}
      end)

    struct(
      RunRecord,
      run
      |> Map.from_struct()
      |> Map.drop([:__meta__, :dirty_files])
      |> Map.merge(decision)
      |> Map.merge(%{
        inserted_at: DateTime.from_naive!(run.inserted_at, "Etc/UTC"),
        rule_trace:
          Enum.map(run.rule_trace, fn {rule, selected, skipped, verdict} ->
            %{"rule" => rule, "selected" => selected, "skipped" => skipped, "verdict" => verdict}
          end),
        dirty_paths: paths,
        dirty_statuses: statuses,
        dirty_blobs: blobs
      })
    )
  end

  # A run PostgreSQL holds, as ClickHouse's are read: rule trace entries as
  # maps, without its uncommitted files (`dirty_files/2`, `checkouts/2`).
  defp to_run(%RunRecord{} = record) do
    struct(
      Run,
      record
      |> Map.from_struct()
      |> Map.drop([:__meta__, :dirty_paths, :dirty_statuses, :dirty_blobs])
      |> Map.merge(%{
        inserted_at: DateTime.to_naive(record.inserted_at),
        rule_trace:
          Enum.map(record.rule_trace, fn trace ->
            %{rule: trace["rule"], selected: trace["selected"], skipped: trace["skipped"], verdict: trace["verdict"]}
          end),
        dirty_files: [],
        dirty_head_blobs: [],
        stored_in: :postgres
      })
    )
  end

  # `{id, value}` for each of the project's runs among `ids`: `postgres`
  # reads those PostgreSQL holds from a query over their rows, then
  # `clickhouse` those it doesn't from ClickHouse, given their ids. Only a
  # run a server on the previous release wrote is in ClickHouse alone.
  defp read_runs(project_id, ids, postgres, clickhouse) do
    ids = for id <- ids, {:ok, id} <- [Ecto.UUID.cast(id)], uniq: true, do: id
    found = postgres.(from(r in RunRecord, where: r.project_id == ^project_id and r.id in ^ids))

    case ids -- Enum.map(found, &elem(&1, 0)) do
      [] -> found
      left -> found ++ IngestRepo.with_retry(fn -> clickhouse.(left) end)
    end
  end

  @doc """
  The uncommitted changes a run from a dirty checkout stored (`Run.dirty_files`),
  as `%{path, status, blob}` maps: empty for any other run, for a client that
  didn't mark them, and once they expired.
  """
  def dirty_files(project_id, id) do
    project_id
    |> read_runs(
      [id],
      &(&1 |> select([r], {r.id, [r.dirty_paths, r.dirty_statuses, r.dirty_blobs]}) |> Repo.all()),
      fn ids ->
        from(r in Run, where: r.project_id == ^project_id and r.id in ^ids, select: {r.id, r.dirty_files}, limit: 1)
        |> IngestRepo.all()
        |> Enum.map(fn {id, files} -> {id, Enum.map(0..2, fn field -> Enum.map(files, &elem(&1, field)) end)} end)
      end
    )
    |> Enum.flat_map(fn {_id, columns} -> Enum.zip_with(columns, & &1) end)
    |> Enum.map(fn [path, status, blob] -> %{path: path, status: status, blob: blob} end)
  end

  @doc """
  The checkouts of the project's impact runs `ids` that were dirty, by id:
  `%{files, tracked_files, paths, complete}`, `files` each `%{path, status, blob,
  head_blob}`, `tracked_files` and `paths` the tracked-file patterns and coverage paths the run sent, and `complete` whether the
  client sent its whole uncommitted list (`uncommitted_files`), which a dirty
  baseline needs. Runs that weren't dirty are left
  out.
  """
  def checkouts(_project_id, []), do: %{}

  def checkouts(project_id, ids) do
    project_id
    |> read_runs(
      ids,
      fn query ->
        query
        |> select([r], %{
          id: r.id,
          dirty: r.dirty,
          paths: r.dirty_paths,
          statuses: r.dirty_statuses,
          blobs: r.dirty_blobs,
          heads: r.dirty_head_blobs,
          tracked_files: r.tracked_files,
          scope: r.paths
        })
        |> Repo.all()
        |> Enum.map(fn
          %{dirty: true} = run ->
            {run.id, {Enum.zip([run.paths, run.statuses, run.blobs]), run.heads, run.tracked_files, run.scope}}

          run ->
            {run.id, nil}
        end)
      end,
      fn ids ->
        IngestRepo.all(
          from(r in Run,
            where: r.project_id == ^project_id and r.id in ^ids and r.dirty,
            select: {r.id, {r.dirty_files, r.dirty_head_blobs, r.tracked_files, r.paths}}
          )
        )
      end
    )
    |> Enum.reject(&is_nil(elem(&1, 1)))
    |> Map.new(fn {id, {files, heads, tracked_files, paths}} ->
      complete = files != [] and length(heads) == length(files)
      heads = if complete, do: heads, else: List.duplicate("", length(files))

      files =
        files
        |> Enum.zip(heads)
        |> Enum.map(fn {{path, status, blob}, head} -> %{path: path, status: status, blob: blob, head_blob: head} end)

      {id, %{files: files, tracked_files: tracked_files, paths: paths, complete: complete}}
    end)
  end

  @doc """
  The project's impact run with the given id.
  """
  def get_run(project_id, id) do
    case project_id |> get_runs([id]) |> Map.values() do
      [run | _] -> {:ok, run}
      [] -> {:error, :not_found}
    end
  end

  @doc "The project's impact runs among `ids`, by id."
  def get_runs(_project_id, []), do: %{}

  def get_runs(project_id, ids) do
    project_id
    |> read_runs(
      ids,
      &(&1 |> Repo.all() |> Enum.map(fn record -> {record.id, to_run(record)} end)),
      fn ids ->
        from(r in Run, where: r.project_id == ^project_id and r.id in ^ids)
        |> IngestRepo.all()
        |> Enum.map(&{&1.id, with_rule_trace_maps(&1)})
      end
    )
    |> Map.new()
  end

  @doc """
  The tracked-file patterns and coverage paths the project configured at a
  commit, as the newest of its runs' impact runs `ids` sent them from that
  checkout, as `{tracked_files, paths}`; empty when there are none.
  """
  def tracked_files(_project_id, []), do: {[], []}

  def tracked_files(project_id, ids) do
    project_id
    |> read_runs(
      ids,
      fn query ->
        query
        |> select([r], {r.id, {r.inserted_at, r.tracked_files, r.paths}})
        |> Repo.all()
        |> Enum.map(fn {id, {at, tracked_files, paths}} -> {id, {DateTime.to_naive(at), tracked_files, paths}} end)
      end,
      fn ids ->
        IngestRepo.all(
          from(r in Run,
            where: r.project_id == ^project_id and r.id in ^ids,
            select: {r.id, {r.inserted_at, r.tracked_files, r.paths}}
          )
        )
      end
    )
    |> Enum.map(&elem(&1, 1))
    |> Enum.max_by(&elem(&1, 0), NaiveDateTime, fn -> {nil, [], []} end)
    |> Tuple.delete_at(0)
  end

  @doc """
  What the project's impact runs among `ids` skipped, for those that skipped
  anything: `:tests` when their decision skipped single tests, `:modules`
  when only modules hashing found unchanged were skipped. Read off the run's
  counts rather than its stored decision: its `skipped_count` holds the tests
  of `skipped_modules` and those the decision skipped.
  """
  def skips(_project_id, []), do: %{}

  def skips(project_id, ids) do
    project_id
    |> read_runs(
      ids,
      fn query ->
        query
        |> select([r], {r.id, {r.skipped_count, r.skipped_modules}})
        |> Repo.all()
        |> Enum.map(fn {id, {skipped, modules}} -> {id, skip_kind(skipped, skipped > Enum.sum(Map.values(modules)))} end)
      end,
      fn ids ->
        from(r in Run,
          where: r.project_id == ^project_id and r.id in ^ids,
          group_by: r.id,
          select:
            {r.id,
             {max(r.skipped_count), fragment("max(?) > max(arraySum(mapValues(?)))", r.skipped_count, r.skipped_modules)}}
        )
        |> IngestRepo.all()
        |> Enum.map(fn {id, {skipped, tests?}} -> {id, skip_kind(skipped, tests? in [true, 1])} end)
      end
    )
    |> Enum.reject(&is_nil(elem(&1, 1)))
    |> Map.new()
  end

  defp skip_kind(0, _tests?), do: nil
  defp skip_kind(_skipped, true), do: :tests
  defp skip_kind(_skipped, false), do: :modules

  @doc """
  Drops the impact runs past the runs' retention and, past the files'
  retention, the uncommitted files of a dirty run
  (`Tuist.Environment.coverage_retention_days/1`), as ClickHouse's
  time-to-live does with its copy. Returns how many runs went.
  """
  def prune(retention \\ Tuist.Environment.coverage_retention_days()) do
    now = DateTime.utc_now()

    Repo.update_all(
      from(r in RunRecord,
        where: r.inserted_at < ^DateTime.add(now, -retention.files, :day) and fragment("? <> '{}'", r.dirty_paths)
      ),
      set: [dirty_paths: [], dirty_statuses: [], dirty_blobs: [], dirty_head_blobs: []]
    )

    {count, _} = Repo.delete_all(from(r in RunRecord, where: r.inserted_at < ^DateTime.add(now, -retention.runs, :day)))
    count
  end

  defp build_context(context) do
    for {key, value} <- context,
        key = to_string(key),
        key in BuildSystem.context_keys(),
        is_binary(value),
        into: %{},
        do: {key, String.slice(value, 0, @build_context_value_limit)}
  end

  defp with_rule_trace_maps(run) do
    %{
      run
      | rule_trace:
          Enum.map(run.rule_trace, fn {rule, selected, skipped, verdict} ->
            %{rule: rule, selected: selected, skipped: skipped, verdict: verdict}
          end)
    }
  end
end
