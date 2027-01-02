defmodule Tuist.Tests.Coverage.Evidence do
  @moduledoc """
  Which files each test of a run executed: the evidence test selection plans
  over (a test is a candidate when a file it covered changed) and what says
  how much of a suite has evidence at all.

  The client's coverage observer records the coverage counters each test
  moved and reduces them to source files; the run reports them as
  `coverage_evidence` (`paths` once, and scopes referring to them by index).
  They are stored in `coverage_files`, apart from the run's own coverage
  (`coverage_run_files`), told apart by the scope:

  - `test`: what one test executed, `scope_id` the module, the suite (empty
    for a test outside any) and the name: the fields a test case's stable id
    is made of (`Tuist.Tests.generate_test_case_id/4`), joined by a unit
    separator so that any of them may hold a slash;
  - `suite`: what ran around a suite's tests and belongs to none (class
    `setUp`, a one-time bootstrap), `scope_id` the module and the suite; every
    test of the suite may depend on it.

  Older clients also send a `target` scope, everything a module's processes
  executed; it's dropped. What ran outside every test and suite (an app's
  launch, an application's boot) is in no scope, so a change to it selects
  no test, as a change to any file no evidence holds.

  Evidence rows hold a path and, when the client could tell them, the lines
  the scope ran in it (`line_numbers`, with `covered_lines` their count; an
  empty list means only the file is known). They hold no execution counts and
  no blob, which is read off the run's own row for the path or
  the commit's listing. No reader of coverage reads them, so these rows
  never reach a total. Like the run's coverage, a report replaces the shard's
  earlier one: readers use each shard's latest.

  The rows are only what a commit's fold records its content-addressed
  evidence from (`Tuist.TestImpactAnalysis.TestEvidence`), seconds after the
  run reports, so
  they expire `retention_days/0` after they were inserted, long before the
  run's own rows.
  """
  alias Ch.RowBinary
  alias Tuist.IngestRepo
  alias Tuist.Projects
  alias Tuist.Tests.Coverage
  alias Tuist.Tests.Coverage.Receipts
  alias Tuist.Tests.Coverage.Scope
  alias Tuist.Tests.CoverageFile
  alias Tuist.Tests.Workers.PublishCoverageWorker
  alias TuistCommon.Ingestion.Bufferable

  require Logger

  # Joins a scope id's parts. A unit separator, because a slash would not
  # survive a Bazel label (`//app/core:tests`) or a test name that holds one.
  @separator "\x1F"
  @chunk_bytes 1_048_576
  @max_buffer_bytes 64 * 1_048_576
  @report_fields [:test_run_id, :project_id, :build_system, :shard_index, :git_commit_sha, :inserted_at]
  @fields @report_fields ++ [:id, :scope_kind, :scope_id, :path, :covered_lines, :line_numbers]
  @scopes ~w(test suite)
  # What the server reads of an uploaded scope.
  @scope_fields ~w(kind module suite name files lines evidence)
  # The lines a report's ranges may expand to, over all its scopes and files.
  # Ranges cost the client a few bytes whatever they span, so past this a
  # file's evidence keeps only that the scope ran it.
  @line_budget 10_000_000
  # An uploaded file is read inside the request that creates the run: at
  # most this much compressed (the signed URL takes any size, so an object
  # past it is refused before it is fetched), at most this much inflated, no
  # scope larger than the whole inline request may be, and no more paths or
  # scopes than the inline form accepts. Evidence compresses at least 4x even
  # with unrelated paths in every scope, so a file within the inflated limit
  # is within the compressed one.
  @upload_max_compressed_bytes 250_000_000
  @upload_max_inflated_bytes 1_000_000_000
  @upload_max_line_bytes 50_000_000
  @upload_max_paths 200_000
  @upload_max_scopes 500_000
  # In words, 16 MB. Batches of rows hold binaries past the default threshold
  # (370 KB), which makes nearly every row collect garbage and a large report
  # take several times longer. Higher values cost memory and gain nothing.
  @upload_min_bin_vheap_size 2_000_000
  @retention_days 2

  @doc """
  How many days evidence rows are kept after they were inserted: the
  `coverage_files` time-to-live for every scope but `run`.
  """
  def retention_days, do: @retention_days

  @doc """
  Stores a run's evidence. `evidence` is the request's `coverage_evidence`,
  atom or string keyed; nil, or coverage turned off for the project, stores
  nothing. `:line_budget` caps the lines the report's ranges expand to; a file
  whose lines would exceed what is left keeps only its path. `:paths` is the
  project's coverage scope (`Tuist.Tests.Coverage.Scope`): files outside it
  are not stored, so no test map or file set ever holds them.
  """
  def record(test, evidence, shard_index \\ nil, opts \\ [])
  def record(%{reporting_version: 1}, _evidence, _shard_index, _opts), do: :skipped
  def record(_test, nil, _shard_index, _opts), do: :ok

  def record(%{id: test_run_id, project_id: project_id} = test, evidence, shard_index, opts) do
    paths = evidence |> value(:paths, []) |> List.to_tuple()
    scopes = value(evidence, :scopes, [])
    in_scope = in_scope(paths, Scope.new(Keyword.get(opts, :paths)))

    if Coverage.enabled_for_project?(project_id) and tuple_size(paths) > 0 and scopes != [] do
      # Encode the report columns once. The remaining run-only columns take
      # their table defaults, including empty execution and function arrays.
      inserted_at = NaiveDateTime.utc_now()

      report = [
        test_run_id,
        project_id,
        to_string(Map.get(test, :build_system) || "xcode"),
        shard_index || 0,
        Map.get(test, :git_commit_sha) || "",
        inserted_at
      ]

      %{fields: fields, types: types, insert_opts: insert_opts} = Bufferable.compile_time_prepare(CoverageFile)
      by_field = Map.new(Enum.zip(fields, types))
      types = Enum.map(@fields, &Map.fetch!(by_field, &1))
      %{header: header, insert_sql: sql} = Bufferable.insert_statement(CoverageFile.__schema__(:source), @fields, types)
      prefix = report |> RowBinary.encode_row(Enum.take(types, length(@report_fields))) |> IO.iodata_to_binary()

      chunks =
        scopes
        |> Stream.transform(Keyword.get(opts, :line_budget, @line_budget), &rows(&1, {paths, in_scope}, prefix, &2))
        |> Stream.chunk_while({[], 0}, &chunk_row/2, fn
          {[], 0} -> {:cont, nil}
          {rows, _} -> {:cont, Enum.reverse(rows), nil}
        end)

      if body = prepare_body(chunks) do
        IngestRepo.with_retry(fn ->
          IngestRepo.query!(
            sql,
            Stream.concat([header], body),
            Keyword.put(insert_opts, :timeout, Coverage.insert_timeout())
          )
        end)

        Receipts.put_report(project_id, test_run_id, shard_index, "coverage_files", inserted_at)
      end
    end

    :ok
  end

  @doc """
  What the run's test case runs and status record of `evidence` once
  `record/4` returned `result`: `{status, states}`, `status/1` and
  `test_states/2` when the evidence was stored. An insert that failed
  (`:error`) stored at best part of the report, so no test is recorded as
  having evidence of its own (`own`) or none in the repository (`external`),
  which the fold reads as the only tests it builds versions for, and a run
  that collected evidence is `failed`.
  Overlapped tests had none either way.
  """
  def stored(project_id, evidence, :error) do
    status = if status(evidence) == "collected", do: "failed", else: status(evidence)
    {status, project_id |> overlapped_tests(evidence) |> Map.new(&{&1, "overlapped"})}
  end

  def stored(project_id, evidence, _result), do: {status(evidence), test_states(project_id, evidence)}

  @doc """
  Calls `fun` with the run's attributes, `coverage_evidence` read from object
  storage first when the client uploaded it (`storage_key`, see
  `Tuist.Tests.Coverage.evidence_storage_key/2`) rather than sending `paths`
  and `scopes` inline. The upload is DEFLATE-compressed NDJSON, one scope per
  line naming its files by path. It is downloaded to a temporary file,
  inflated and decoded once as it is read, and replaced by a compressed file
  of the decoded scopes, file indices in place of paths. `record/4` and
  `test_states/2` stream that file in the inline shape, so neither parses the
  upload again and the scopes never sit in memory, or uncompressed on disk,
  whole. The file is removed once `fun` returns.

  An upload over #{div(@upload_max_compressed_bytes, 1_000_000)} MB is not
  downloaded, and the download stops there should the object have been
  replaced since its size was read. The file is held to the inline form's limits: an upload that
  inflates past #{div(@upload_max_inflated_bytes, 1_000_000)} MB, has a scope larger than
  #{div(@upload_max_line_bytes, 1_000_000)} MB, or names more paths or scopes
  than the inline form accepts isn't read.

  An upload that can't be downloaded or read leaves the run without
  evidence, its status `failed`: evidence enriches a run and never fails it.
  A network-trusted run, which stores no evidence, has nothing downloaded.
  """
  def with_uploaded(attrs, fun) do
    case Map.get(attrs, :coverage_evidence) do
      %{storage_key: key} = evidence when is_binary(key) ->
        if Map.get(attrs, :submission_auth) == "network_trusted" do
          fun.(Map.put(attrs, :coverage_evidence, Map.delete(evidence, :storage_key)))
        else
          read_uploaded(attrs, evidence, key, fun)
        end

      _ ->
        fun.(attrs)
    end
  end

  defp read_uploaded(attrs, evidence, key, fun) do
    # `Tuist.Processor.XCResultTempDirs` sweeps this file by name when a killed
    # job leaves it, so the name is never reused, even after a restart.
    compressed = Path.join(System.tmp_dir!(), "coverage_evidence_#{UUIDv7.generate()}.deflate")
    staged = compressed <> ".scopes"
    evidence = Map.delete(evidence, :storage_key)
    min_bin_vheap_size = Process.flag(:min_bin_vheap_size, @upload_min_bin_vheap_size)

    try do
      evidence =
        with %{account: account} <- Projects.get_project_by_id(Map.get(attrs, :project_id)),
             :ok <- PublishCoverageWorker.download(key, compressed, account, @upload_max_compressed_bytes),
             {:ok, paths} <- stage_scopes(compressed, staged) do
          File.rm!(compressed)
          Map.merge(evidence, %{paths: paths, scopes: staged_scopes(staged)})
        else
          problem ->
            Logger.warning(
              "The coverage evidence uploaded for test run #{Map.get(attrs, :id)} could not be read: #{inspect(problem)}"
            )

            Map.merge(evidence, %{paths: [], scopes: [], status: "failed"})
        end

      fun.(Map.put(attrs, :coverage_evidence, evidence))
    after
      Process.flag(:min_bin_vheap_size, min_bin_vheap_size)
      File.rm(compressed)
      File.rm(staged)
    end
  end

  # Decodes the upload once, writing its scopes to `staged` with file indices
  # in place of paths. Returns every path the scopes name, once, in the order
  # they first appear; an error when a line isn't a JSON object or the file is
  # past the limits.
  defp stage_scopes(compressed, staged) do
    File.open!(staged, [:raw, :binary, :write, :exclusive], fn file ->
      compressed
      |> uploaded_lines()
      |> Enum.reduce_while({%{}, [], 0, <<>>}, fn
        {:error, reason}, _acc ->
          {:halt, {:error, reason}}

        _line, {_index, _paths, @upload_max_scopes, _batch} ->
          {:halt, {:error, :too_many_scopes}}

        line, {index, paths, count, batch} ->
          with {:ok, %{} = scope} <- JSON.decode(line),
               {:ok, files, index, paths} <- index_files(List.wrap(scope["files"]), index, paths, []) do
            scope = scope |> Map.take(@scope_fields) |> Map.put("files", files)
            {:cont, {index, paths, count + 1, stage_scope(file, scope, batch)}}
          else
            {:error, :too_many_paths} -> {:halt, {:error, :too_many_paths}}
            _ -> {:halt, {:error, :invalid_coverage_evidence}}
          end
      end)
      |> case do
        {:error, reason} ->
          {:error, reason}

        {_index, paths, _count, batch} ->
          write_scopes(file, batch)
          {:ok, Enum.reverse(paths)}
      end
    end)
  end

  # A file that isn't a path keeps its place as -1, which no path has, so the
  # lines after it still line up.
  defp index_files([], index, paths, files), do: {:ok, Enum.reverse(files), index, paths}

  defp index_files([file | rest], index, paths, files) do
    case index do
      %{^file => i} ->
        index_files(rest, index, paths, [i | files])

      _ when not is_binary(file) ->
        index_files(rest, index, paths, [-1 | files])

      _ when map_size(index) == @upload_max_paths ->
        {:error, :too_many_paths}

      _ ->
        # A decoded string is a slice that keeps its whole line in memory.
        file = :binary.copy(file)
        i = map_size(index)
        index_files(rest, Map.put(index, file, i), [file | paths], [i | files])
    end
  end

  # Serialized at once, so that the decoded lists don't outlive their scope,
  # and batched so that small scopes compress together.
  defp stage_scope(file, scope, batch) do
    term = :erlang.term_to_binary(scope)
    batch = <<batch::binary, byte_size(term)::32, term::binary>>

    if byte_size(batch) >= @chunk_bytes do
      write_scopes(file, batch)
      <<>>
    else
      batch
    end
  end

  defp write_scopes(_file, <<>>), do: :ok

  defp write_scopes(file, batch) do
    frame = :zstd.compress(batch, %{compressionLevel: 1})
    :ok = :file.write(file, [<<IO.iodata_length(frame)::32>>, frame])
  end

  # The scopes as the inline form holds them, read again on each pass.
  defp staged_scopes(path) do
    Stream.resource(fn -> {File.open!(path, [:raw, :binary, :read]), <<>>} end, &next_scope/1, fn {file, _batch} ->
      File.close(file)
    end)
  end

  defp next_scope({file, <<size::32, term::binary-size(size), batch::binary>>}),
    do: {[:erlang.binary_to_term(term)], {file, batch}}

  defp next_scope({file, <<>>}) do
    case :file.read(file, 4) do
      {:ok, <<size::32>>} ->
        {:ok, frame} = :file.read(file, size)
        {[], {file, frame |> :zstd.decompress() |> IO.iodata_to_binary()}}

      :eof ->
        {:halt, {file, <<>>}}
    end
  end

  # The upload's non-empty lines, inflated a chunk at a time rather than to
  # disk. `{:error, reason}` ends the stream when the upload isn't whole DEFLATE, inflates past `@upload_max_inflated_bytes`, or has a
  # line past `@upload_max_line_bytes`, which is never held as one binary.
  defp uploaded_lines(path) do
    path
    |> inflated_chunks()
    |> Stream.transform(fn -> {[], 0} end, &split_lines/2, &last_line/1, fn _acc -> :ok end)
    |> Stream.reject(&(&1 == ""))
  end

  defp inflated_chunks(path) do
    Stream.resource(
      fn ->
        z = :zlib.open()
        :ok = :zlib.inflateInit(z, -15)
        %{z: z, file: File.open!(path, [:read, :binary]), size: 0, continue: false, done: false}
      end,
      &next_inflated/1,
      fn %{z: z, file: file} ->
        File.close(file)
        :zlib.close(z)
      end
    )
  end

  defp next_inflated(%{done: true} = state), do: {:halt, state}

  # One `safeInflate` output at a time, so that a chunk inflating to far more
  # than itself is never in memory whole.
  defp next_inflated(%{z: z} = state) do
    case inflate_step(state) do
      :eof ->
        # `inflateEnd` is what fails on a stream that was cut off.
        :zlib.inflateEnd(z)
        {:halt, state}

      {status, output} ->
        output = IO.iodata_to_binary(output)
        size = state.size + byte_size(output)

        if size > @upload_max_inflated_bytes,
          do: {[{:error, :inflates_too_large}], %{state | done: true}},
          else: {[output], %{state | size: size, continue: status == :continue}}
    end
  rescue
    ErlangError -> {[{:error, :invalid_deflate}], %{state | done: true}}
  end

  defp inflate_step(%{continue: true, z: z}), do: :zlib.safeInflate(z, [])

  defp inflate_step(%{z: z, file: file}) do
    case IO.binread(file, 65_536) do
      data when is_binary(data) -> :zlib.safeInflate(z, data)
      _eof -> :eof
    end
  end

  defp split_lines(_chunk, :ended), do: {:halt, :ended}
  defp split_lines({:error, _reason} = error, _acc), do: {[error], :ended}

  defp split_lines(chunk, {parts, size}) do
    case :binary.split(chunk, "\n", [:global]) do
      [partial] ->
        pending(parts, size, partial, [])

      [first | rest] ->
        {complete, [partial]} = Enum.split(rest, -1)

        if size + byte_size(first) > @upload_max_line_bytes,
          do: {[{:error, :scope_too_large}], :ended},
          else: pending([], 0, partial, [IO.iodata_to_binary(Enum.reverse([first | parts])) | complete])
    end
  end

  defp pending(parts, size, partial, lines) do
    if size + byte_size(partial) > @upload_max_line_bytes,
      do: {lines ++ [{:error, :scope_too_large}], :ended},
      else: {lines, {[partial | parts], size + byte_size(partial)}}
  end

  defp last_line(:ended), do: {[], :ended}
  defp last_line({parts, _size}), do: {[IO.iodata_to_binary(Enum.reverse(parts))], {[], 0}}

  @doc """
  Evidence by `{name, module_name, suite_name}`. A test with a reported
  file wins over an explicit `external` observation, which in turn wins
  over `overlapped`, regardless of scope order. Only a client that measured
  every reachable repository target can mark an empty scope `external`.
  An unmarked empty scope says nothing.
  """
  def test_states(_project_id, nil), do: %{}

  def test_states(project_id, evidence) do
    overlapped = project_id |> overlapped_tests(evidence) |> Map.new(&{&1, "overlapped"})
    scopes = value(evidence, :scopes, [])

    if scopes != [] and Coverage.enabled_for_project?(project_id) do
      paths_count = evidence |> value(:paths, []) |> length()

      # Each traversal reads the whole upload again.
      Enum.reduce(scopes, overlapped, &record_state(&1, &2, paths_count))
    else
      overlapped
    end
  end

  defp record_state(scope, states, paths_count) do
    name = value(scope, :name, "")
    module_name = value(scope, :module, "")
    key = {name, module_name, value(scope, :suite, "") || ""}
    files = value(scope, :files, [])

    cond do
      value(scope, :kind, "") != "test" or "" in [name, module_name] ->
        states

      Enum.any?(files, &valid_file_index?(&1, paths_count)) ->
        Map.put(states, key, "own")

      files == [] and value(scope, :evidence, "") == "external" and states[key] != "own" ->
        Map.put(states, key, "external")

      true ->
        states
    end
  end

  @doc """
  The tests the report recorded only as overlapping another test of their
  process (Swift Testing running in parallel), so nothing could be attributed
  to them, as `{name, module_name, suite_name}`. Empty when coverage is off
  for the project.
  """
  def overlapped_tests(_project_id, nil), do: MapSet.new()

  def overlapped_tests(project_id, evidence) do
    tests = value(evidence, :overlapped_tests, []) || []

    if is_list(tests) and tests != [] and Coverage.enabled_for_project?(project_id) do
      tests
      |> Enum.filter(&is_map/1)
      |> Enum.map(&{value(&1, :name, ""), value(&1, :module, ""), value(&1, :suite, "") || ""})
      |> Enum.reject(fn {name, module_name, _suite} -> name in [nil, ""] or module_name in [nil, ""] end)
      |> MapSet.new()
    else
      MapSet.new()
    end
  end

  defp valid_file_index?(index, paths_count), do: is_integer(index) and index >= 0 and index < paths_count

  @doc false
  def test_scope_id(module_name, suite_name, name), do: Enum.join([module_name, suite_name, name], @separator)

  @doc false
  def suite_scope_id(module_name, suite_name), do: Enum.join([module_name, suite_name], @separator)

  @doc "Line numbers as `[first, last]` runs of consecutive lines, ascending."
  def line_ranges(line_numbers) do
    line_numbers
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.reduce([], fn
      line, [[first, last] | rest] when line == last + 1 -> [[first, line] | rest]
      line, ranges -> [[line, line] | ranges]
    end)
    |> Enum.reverse()
  end

  @doc "The line numbers of `line_ranges/1`'s runs, ascending."
  def range_lines(ranges), do: Enum.flat_map(ranges, fn [first, last] -> first..last//1 end)

  # The indices of the report's paths inside the scope, or nil when every path is.
  defp in_scope(_paths, nil), do: nil

  defp in_scope(paths, scope) do
    paths
    |> Tuple.to_list()
    |> Enum.with_index()
    |> Enum.flat_map(fn {path, index} -> if Scope.in_scope?(scope, path), do: [index], else: [] end)
    |> MapSet.new()
  end

  # Expand and encode before checking out a write connection. Keep compressed
  # chunks so a retry replays the same bytes without retaining the raw report.
  # Bound the raw work too: repeating a long scope name for every file can
  # expand a small upload many times over before the query timeout starts.
  # For exceptionally large inputs fall back to the original streaming path:
  # scopes are either a list or a replayable stream from the downloaded file.
  defp prepare_body(chunks) do
    chunks
    |> Enum.reduce_while({[], 0, 0}, fn chunk, {acc, bytes, raw} ->
      binary = IO.iodata_to_binary(chunk)
      frame = :zstd.compress(binary, %{compressionLevel: 1})
      bytes = bytes + IO.iodata_length(frame)
      raw = raw + byte_size(binary)

      if bytes > @max_buffer_bytes or raw > @upload_max_inflated_bytes,
        do: {:halt, :stream},
        else: {:cont, {[frame | acc], bytes, raw}}
    end)
    |> case do
      {[], 0, 0} -> nil
      :stream -> chunks
      {frames, _, _} -> frames |> Enum.reverse() |> Stream.map(&:zstd.decompress/1)
    end
  end

  defp chunk_row(row, {rows, bytes}) do
    bytes = bytes + IO.iodata_length(row)
    if bytes >= @chunk_bytes, do: {:cont, Enum.reverse([row | rows]), {[], 0}}, else: {:cont, {[row | rows], bytes}}
  end

  defp rows(scope, {paths, in_scope}, prefix, budget) do
    kind = value(scope, :kind, "")
    module_name = value(scope, :module, "")
    suite_name = value(scope, :suite, "")
    name = value(scope, :name, "")

    with true <- kind in @scopes and module_name != "",
         scope_id when is_binary(scope_id) <- scope_id(kind, module_name, suite_name, name) do
      files = value(scope, :files, [])
      lines = value(scope, :lines, nil) || []
      scope = [RowBinary.encode(:string, kind), RowBinary.encode(:string, scope_id)]

      files
      |> with_lines(lines)
      |> Enum.filter(fn {index, _ranges} ->
        valid_file_index?(index, tuple_size(paths)) and (is_nil(in_scope) or MapSet.member?(in_scope, index))
      end)
      |> Enum.uniq_by(&elem(&1, 0))
      |> Enum.map_reduce(budget, fn {index, ranges}, budget ->
        {count, merged, budget} = normalized_lines(ranges, budget)
        path = elem(paths, index)

        row = [
          prefix,
          RowBinary.encode(:uuid, UUIDv7.bingenerate()),
          scope,
          RowBinary.encode(:string, path),
          RowBinary.encode(:u32, count),
          RowBinary.encode(:varint, count),
          encode_lines(merged)
        ]

        {row, budget}
      end)
    else
      _ -> {[], budget}
    end
  end

  # Each file with its ranges, `[]` past the last one reported.
  defp with_lines([], _lines), do: []
  defp with_lines([file | files], [ranges | lines]), do: [{file, ranges} | with_lines(files, lines)]
  defp with_lines(files, []), do: Enum.map(files, &{&1, []})

  defp encode_lines(merged) do
    for {first, last} <- merged, line <- first..last, into: <<>>, do: <<line::little-32>>
  end

  # Inclusive ranges flattened: `[3, 5, 9, 9]` is lines 3 to 5 and line 9.
  # Overlapping ranges are merged before anything is expanded, so repeating a
  # range adds nothing.
  defp normalized_lines([], budget), do: {0, [], budget}
  defp normalized_lines(_, 0), do: {0, [], 0}

  defp normalized_lines(ranges, budget) when is_list(ranges) do
    {count, merged} = ordered_ranges(ranges, 0, 0, []) || merge_ranges(ranges)
    if count <= budget, do: {count, merged, budget - count}, else: {0, [], budget}
  end

  defp normalized_lines(_ranges, budget), do: {0, [], budget}

  # Clients report ranges ascending and apart, which needs no sorting. Nil
  # when a range is invalid, out of order, or touches the one before it.
  defp ordered_ranges([first, last | rest], next, count, acc)
       when is_integer(first) and is_integer(last) and first > next and last >= first and last - first < 100_000 do
    ordered_ranges(rest, last + 1, count + last - first + 1, [{first, last} | acc])
  end

  defp ordered_ranges([_, _ | _], _next, _count, _acc), do: nil
  defp ordered_ranges(_, _next, count, acc), do: {count, Enum.reverse(acc)}

  defp merge_ranges(ranges) do
    merged =
      ranges
      |> Enum.chunk_every(2, 2, :discard)
      |> Enum.filter(fn [first, last] ->
        is_integer(first) and is_integer(last) and first > 0 and last >= first and last - first < 100_000
      end)
      |> Enum.sort()
      |> Enum.reduce([], fn
        [first, last], [{merged_first, merged_last} | rest] when first <= merged_last + 1 ->
          [{merged_first, max(last, merged_last)} | rest]

        [first, last], merged ->
          [{first, last} | merged]
      end)
      |> Enum.reverse()

    {Enum.sum_by(merged, fn {first, last} -> last - first + 1 end), merged}
  end

  defp scope_id("test", _module_name, _suite_name, ""), do: nil
  defp scope_id("test", module_name, suite_name, name), do: test_scope_id(module_name, suite_name, name)
  defp scope_id("suite", _module_name, "", _name), do: nil
  defp scope_id("suite", module_name, suite_name, _name), do: suite_scope_id(module_name, suite_name)

  # Strongest first: a run collected evidence when any of its shards did.
  @statuses ~w(collected failed not_linked)

  @doc """
  Whether the run collected evidence, from the request's `coverage_evidence`:
  `collected`, `not_linked` (asked for, but no test process recorded any: no
  target links TestCoverageAttribution), `failed`, or `""` when the run didn't
  ask for any.
  """
  def status(nil), do: ""

  def status(evidence) do
    status = evidence |> value(:status, "") |> to_string()
    if status in @statuses, do: status, else: ""
  end

  @doc "A sharded run's status from two of its shards': the strongest of the two."
  def merge_status(current, incoming) do
    Enum.find(@statuses, "", &(&1 in [current, incoming]))
  end

  defp value(map, key, default) do
    case Map.get(map, key) do
      nil -> Map.get(map, Atom.to_string(key)) || default
      found -> found
    end
  end
end
