defmodule Tuist.TestImpactAnalysis.Storage do
  @moduledoc """
  Writes and reads coverage-based test selection's diffs and impact runs.

  An impact run and the decision it made (`Tuist.TestImpactAnalysis.Decision`)
  are one PostgreSQL row (`Tuist.TestImpactAnalysis.RunRecord`): the client
  asks for a shard plan pointing to the run a few hundred milliseconds after
  creating it, and its shards and the fold read it again later, so it's
  read back where a committed write is visible to every reader. The runs
  written to ClickHouse before (`test_impact_runs`, `test_impact_run_selected`)
  were copied over once (`Tuist.TestImpactAnalysis.RunsBackfill`); nothing
  reads or writes those tables any more.

  Diffs are PostgreSQL rows too (`Tuist.TestImpactAnalysis.DiffRecord`):
  the Changed files tab, the fold's carry and the listings request read a
  run's diff back. ClickHouse's `test_impact_diffs` gets a best-effort copy
  for servers still on the release before, and its rows were copied over
  once (`Tuist.TestImpactAnalysis.DiffsBackfill`); nothing reads it.
  """
  import Ecto.Query

  alias Tuist.IngestRepo
  alias Tuist.Repo
  alias Tuist.TestImpactAnalysis.BuildSystem
  alias Tuist.TestImpactAnalysis.Diff
  alias Tuist.TestImpactAnalysis.DiffRecord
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
  Stores the diff between a baseline and the checked-out commit, replacing
  one stored before under the same key. `changed_files` are maps with
  `path`, `status`, `blob` (absent for deleted files) and
  `affected_modules`, all of them: released clients send at most the first
  5,000 of a larger diff, and `changed_files_count`, which defaults to how
  many were given, keeps its total size.
  """
  def put_diff(%{project_id: project_id, commit_sha: commit_sha, baseline_sha: baseline_sha} = attrs) do
    changed_files =
      attrs
      |> Map.get(:changed_files, [])
      |> Enum.map(&{&1.path, &1.status, Map.get(&1, :blob) || "", Map.get(&1, :affected_modules) || []})

    count = Map.get(attrs, :changed_files_count) || length(changed_files)

    Repo.insert_all(
      DiffRecord,
      [
        %{
          project_id: project_id,
          commit_sha: commit_sha,
          baseline_sha: baseline_sha,
          changed_files: encode_files(changed_files),
          changed_files_count: count,
          inserted_at: DateTime.utc_now()
        }
      ],
      on_conflict: {:replace, [:changed_files, :changed_files_count, :inserted_at]},
      conflict_target: [:project_id, :commit_sha, :baseline_sha]
    )

    copy_diff(%{
      project_id: project_id,
      commit_sha: commit_sha,
      baseline_sha: baseline_sha,
      changed_files: changed_files,
      changed_files_count: count,
      inserted_at: NaiveDateTime.utc_now()
    })

    :ok
  end

  # Servers still on the release before read diffs from ClickHouse. Best
  # effort: PostgreSQL holds the diff, and the backfill copies what they
  # write there.
  defp copy_diff(row) do
    IngestRepo.insert_all(Diff, [row])
  rescue
    error -> Logger.warning("Copying a diff to ClickHouse failed: #{Exception.message(error)}")
  end

  @doc """
  The stored diff between `baseline_sha` and the checked-out `commit_sha`,
  with its changed files as maps.
  """
  def get_diff(project_id, commit_sha, baseline_sha) do
    case Repo.get_by(DiffRecord, project_id: project_id, commit_sha: commit_sha, baseline_sha: baseline_sha) do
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
    from(d in DiffRecord, where: d.project_id == ^project_id and d.commit_sha in ^commit_shas)
    |> Repo.all()
    |> Enum.map(&with_changed_files/1)
  end

  @doc """
  A diff's changed files, `{path, status, blob, affected_modules}` tuples,
  as `DiffRecord.changed_files` stores them.
  """
  def encode_files(changed_files), do: :erlang.term_to_binary(changed_files, compressed: 6)

  defp with_changed_files(%DiffRecord{} = diff) do
    changed_files =
      diff.changed_files
      |> :erlang.binary_to_term([:safe])
      |> Enum.map(fn {path, status, blob, affected_modules} ->
        %{path: path, status: status, blob: blob, affected_modules: affected_modules}
      end)

    %{
      commit_sha: diff.commit_sha,
      baseline_sha: diff.baseline_sha,
      changed_files: changed_files,
      changed_files_count: diff.changed_files_count
    }
  end

  @doc """
  Drops the diffs past the files' retention
  (`Tuist.Environment.coverage_retention_days/1`), as ClickHouse's
  time-to-live does with its copy. Returns how many went.
  """
  def prune_diffs(retention \\ Tuist.Environment.coverage_retention_days()) do
    cutoff = DateTime.add(DateTime.utc_now(), -retention.files, :day)
    {count, _} = Repo.delete_all(from(d in DiffRecord, where: d.inserted_at < ^cutoff))
    count
  end

  @doc """
  Records an impact run in PostgreSQL, with its decision when `attrs` has
  one (`Decision.encode/1`). `rule_trace` entries are maps with `rule`,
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
      decision = Map.take(attrs, [:decision, :universe_count, :universe_digest])
      {:ok, _} = run |> record(decision) |> Repo.insert()
      # Like a run read back, which doesn't load the files.
      {:ok, run |> with_rule_trace_maps() |> Map.merge(decision) |> Map.merge(%{dirty_files: [], dirty_head_blobs: []})}
    end
  end

  @doc """
  The PostgreSQL row (`RunRecord`) of `run`, a `Run` with its uncommitted
  files and rule trace as tuples, as `create_run/1` builds it, with
  `decision`'s fields (`Decision.encode/1`).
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

  @doc """
  A run PostgreSQL holds as a `Run`: rule trace entries as maps, without its
  uncommitted files (`dirty_files/2`, `checkouts/2`).
  """
  def to_run(%RunRecord{} = record) do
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
        dirty_head_blobs: []
      })
    )
  end

  # The project's runs among `ids`, ids that aren't UUIDs left out.
  defp runs_query(project_id, ids) do
    ids = for id <- ids, {:ok, id} <- [Ecto.UUID.cast(id)], uniq: true, do: id
    from(r in RunRecord, where: r.project_id == ^project_id and r.id in ^ids)
  end

  @doc """
  The uncommitted changes a run from a dirty checkout stored, as
  `%{path, status, blob}` maps: empty for any other run, for a client that
  didn't mark them, and once they expired (`prune/1`).
  """
  def dirty_files(project_id, id) do
    project_id
    |> runs_query([id])
    |> select([r], [r.dirty_paths, r.dirty_statuses, r.dirty_blobs])
    |> Repo.all()
    |> Enum.flat_map(&Enum.zip_with(&1, fn [path, status, blob] -> %{path: path, status: status, blob: blob} end))
  end

  @doc """
  The checkouts of the project's dirty impact runs among `ids`, by run id:
  `files` the uncommitted files as `%{path, status, blob, head_blob}`,
  `tracked_files` and `paths` the tracked-file patterns and coverage paths
  the run sent, and `complete` whether the client sent its whole
  uncommitted list (`uncommitted_files`), which a dirty baseline needs.
  Runs that weren't dirty are left out.
  """
  def checkouts(_project_id, []), do: %{}

  def checkouts(project_id, ids) do
    project_id
    |> runs_query(ids)
    |> where([r], r.dirty)
    |> select([r], {r.id, r.dirty_paths, r.dirty_statuses, r.dirty_blobs, r.dirty_head_blobs, r.tracked_files, r.paths})
    |> Repo.all()
    |> Map.new(fn {id, paths, statuses, blobs, heads, tracked_files, scope} ->
      complete = paths != [] and length(heads) == length(paths)
      heads = if complete, do: heads, else: List.duplicate("", length(paths))

      files =
        Enum.zip_with([paths, statuses, blobs, heads], fn [path, status, blob, head] ->
          %{path: path, status: status, blob: blob, head_blob: head}
        end)

      {id, %{files: files, tracked_files: tracked_files, paths: scope, complete: complete}}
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
    project_id |> runs_query(ids) |> Repo.all() |> Map.new(&{&1.id, to_run(&1)})
  end

  @doc """
  The tracked-file patterns and coverage paths the project configured at a
  commit, as the newest of its runs' impact runs `ids` sent them from that
  build system.
  """
  def tracked_files(_project_id, []), do: {[], []}

  def tracked_files(project_id, ids) do
    project_id
    |> runs_query(ids)
    |> order_by([r], desc: r.inserted_at)
    |> limit(1)
    |> select([r], {r.tracked_files, r.paths})
    |> Repo.one()
    |> Kernel.||({[], []})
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
    |> runs_query(ids)
    |> where([r], r.skipped_count > 0)
    |> select([r], {r.id, r.skipped_count, r.skipped_modules})
    |> Repo.all()
    |> Map.new(fn {id, skipped, modules} ->
      {id, if(skipped > Enum.sum(Map.values(modules)), do: :tests, else: :modules)}
    end)
  end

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
