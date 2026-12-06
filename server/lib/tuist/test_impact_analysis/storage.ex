defmodule Tuist.TestImpactAnalysis.Storage do
  @moduledoc """
  Writes and reads coverage-based test selection's diffs and impact runs.
  What a run decided per test is stored as its selected tests
  (`Tuist.TestImpactAnalysis.Decision`). Like shard plans, they are written to and read back from
  `IngestRepo`, with its retries: the client creates an impact run and asks for
  a shard plan pointing to it seconds apart, and `IngestRepo` is the
  deployment that took the write.
  """
  import Ecto.Query

  alias Tuist.IngestRepo
  alias Tuist.TestImpactAnalysis.BuildSystem
  alias Tuist.TestImpactAnalysis.Diff
  alias Tuist.TestImpactAnalysis.Run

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
  Records an impact run. `rule_trace` entries are maps with `rule`,
  `selected`, `skipped` and `verdict`; `build_context` keeps only the keys
  the server knows, each value capped in length.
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
      {:ok, _} = IngestRepo.insert(run)
      # Like a run read back, which doesn't load the files.
      {:ok, run |> with_rule_trace_maps() |> Map.merge(%{dirty_files: [], dirty_head_blobs: []})}
    end
  end

  @doc """
  The uncommitted changes a run from a dirty checkout stored (`Run.dirty_files`),
  as `%{path, status, blob}` maps: empty for any other run, for a client that
  didn't mark them, and once they expired.
  """
  def dirty_files(project_id, id) do
    query =
      from(r in Run,
        where: r.project_id == ^project_id and r.id == ^id,
        select: r.dirty_files,
        limit: 1
      )

    Enum.map(IngestRepo.with_retry(fn -> IngestRepo.one(query) end) || [], fn {path, status, blob} ->
      %{path: path, status: status, blob: blob}
    end)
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
    query =
      from(r in Run,
        where: r.project_id == ^project_id and r.id in ^ids and r.dirty,
        select: {r.id, r.dirty_files, r.dirty_head_blobs, r.tracked_files, r.paths}
      )

    query
    |> then(&IngestRepo.with_retry(fn -> IngestRepo.all(&1) end))
    |> Map.new(fn {id, files, heads, tracked_files, paths} ->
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
    query = from(r in Run, where: r.project_id == ^project_id and r.id == ^id, limit: 1)

    case IngestRepo.with_retry(fn -> IngestRepo.one(query) end) do
      nil -> {:error, :not_found}
      run -> {:ok, with_rule_trace_maps(run)}
    end
  end

  @doc """
  The tracked-file patterns and coverage paths the project configured at a
  commit, as the newest of its runs' impact runs `ids` sent them from that
  checkout, as `{tracked_files, paths}`; empty when there are none.
  """
  def tracked_files(_project_id, []), do: {[], []}

  def tracked_files(project_id, ids) do
    query =
      from(r in Run,
        where: r.project_id == ^project_id and r.id in ^ids,
        order_by: [desc: r.inserted_at],
        limit: 1,
        select: {r.tracked_files, r.paths}
      )

    IngestRepo.with_retry(fn -> IngestRepo.one(query) end) || {[], []}
  end

  @doc """
  What the project's impact runs among `ids` skipped, for those that skipped
  anything: `:tests` when their decision skipped single tests, `:modules`
  when only modules hashing found unchanged were skipped. Read off the run's
  counts rather than its stored decision, which can be incomplete: its
  `skipped_count` holds the tests of `skipped_modules` and those the
  decision skipped.
  """
  def skips(_project_id, []), do: %{}

  def skips(project_id, ids) do
    query =
      from(r in Run,
        where: r.project_id == ^project_id and r.id in ^ids,
        group_by: r.id,
        having: max(r.skipped_count) > 0,
        select: {r.id, fragment("max(?) > max(arraySum(mapValues(?)))", r.skipped_count, r.skipped_modules)}
      )

    fn -> IngestRepo.all(query) end
    |> IngestRepo.with_retry()
    |> Map.new(fn {id, tests?} -> {id, if(tests? in [true, 1], do: :tests, else: :modules)} end)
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
