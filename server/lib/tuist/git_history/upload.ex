defmodule Tuist.GitHistory.Upload do
  @moduledoc """
  A commit's files as a client uploads them to object storage
  (`TuistWeb.API.GitHistoryController`): Git's own output, raw-DEFLATE
  compressed, either the whole tree (`git ls-tree -r -z --full-tree <sha>`)
  or the change from a base commit the server offered
  (`git diff --raw -z --no-renames --no-abbrev <base> <sha>`). The upload
  goes under the project's run artifacts, so one whose request never came is
  swept with them.

  The upload is downloaded to a temporary file and inflated and parsed as it
  is read, so neither it nor its entries are ever in memory whole. Only
  blobs count, as in a listing: a submodule's entry is a commit, so a diff
  that turns a file into a submodule deletes the file, and the reverse adds
  it.
  """

  alias Tuist.Tests.Workers.PublishCoverageWorker

  # The same bounds as an uploaded run's coverage evidence.
  @max_compressed_bytes 500_000_000
  @max_inflated_bytes 1_000_000_000
  @max_record_bytes 65_536

  @gitlink 0o160000

  @doc "Where the next upload of a commit's files goes for the project."
  def storage_key(%{account: %{name: account}, name: project}) do
    "#{account}/#{project}/runs/#{UUIDv7.generate()}/commit-files.deflate"
  end

  @doc "Whether `key` is one `storage_key/1` gives the project."
  def storage_key?(%{account: %{name: account}, name: project}, key) when is_binary(key) do
    case String.split(key, "/") do
      [^account, ^project, "runs", id, "commit-files.deflate"] -> match?({:ok, _}, Ecto.UUID.cast(id))
      _ -> false
    end
  end

  def storage_key?(_project, _key), do: false

  @doc """
  Calls `fun` with the upload's entries, a stream read once: for a tree
  (`:tree`), maps with `path`, `git_blob_id` and `mode`; for a diff (`:diff`),
  with `status` (`A`, `M` or `D`) too, `git_blob_id` empty for a deleted
  path. A stream that meets a malformed record or passes the size limits
  raises `ArgumentError`. Returns `fun`'s result, or `{:error, reason}` when
  the upload can't be downloaded. The object is deleted once `fun` returns,
  unless it returns `{:keep, result}`, when it is kept, for a job to read it
  again (`Tuist.GitHistory.CommitUpload`), and `result` is returned.
  """
  def with_entries(key, account, kind, fun) when kind in [:tree, :diff] do
    path = temporary_path()

    try do
      with :ok <- download(key, account, path) do
        case path |> read(kind) |> fun.() do
          {:keep, result} ->
            result

          result ->
            Tuist.Storage.delete_object(key, account)
            result
        end
      end
    after
      File.rm(path)
    end
  end

  @doc "A path in the temporary directory to download an upload to."
  def temporary_path, do: Path.join(System.tmp_dir!(), "commit_files_#{System.unique_integer([:positive])}.deflate")

  @doc "Downloads the object at `key` to `path`, within the upload's size limit."
  def download(key, account, path), do: PublishCoverageWorker.download(key, path, account, @max_compressed_bytes)

  @doc "The entries of an upload downloaded to `path`, as `with_entries/4` passes them."
  def read(path, kind) when kind in [:tree, :diff], do: path |> records() |> entries(kind)

  @doc """
  A whole tree's `files` (maps with `path`, `git_blob_id` and `mode`) as an
  upload of it: what the server stages an inline listing's request as, so
  every staged object reads the same way.
  """
  def encode_tree(files) do
    z = :zlib.open()
    :ok = :zlib.deflateInit(z, :default, :deflated, -15, 8, :default)

    records =
      Enum.map(files, fn file ->
        mode = Integer.to_string(Map.get(file, :mode) || 0, 8)
        [mode, " blob ", Map.get(file, :git_blob_id) || "", ?\t, file.path, 0]
      end)

    compressed = :zlib.deflate(z, records, :finish)
    :zlib.deflateEnd(z)
    :zlib.close(z)
    IO.iodata_to_binary(compressed)
  end

  @doc false
  def entries(records, :tree), do: Stream.flat_map(records, &tree_entry/1)

  def entries(records, :diff) do
    records
    |> Stream.chunk_every(2)
    |> Stream.flat_map(fn
      [meta, path] -> diff_entry(meta, path)
      _ -> raise ArgumentError, "the diff ends inside a record"
    end)
  end

  # `<mode> <type> <object>\t<path>`
  defp tree_entry(record) do
    with [meta, path] when path != "" <- :binary.split(record, "\t"),
         [mode, type, object] <- String.split(meta, " "),
         {mode, ""} <- Integer.parse(mode, 8) do
      if type == "blob", do: [%{path: path, git_blob_id: object, mode: mode}], else: []
    else
      _ -> raise ArgumentError, "not a tree entry"
    end
  end

  # `:<source mode> <mode> <source object> <object> <status>` and the path.
  defp diff_entry(":" <> meta, path) when path != "" do
    with [src_mode, dst_mode, _src, dst, status] <- String.split(meta, " "),
         {src_mode, ""} <- Integer.parse(src_mode, 8),
         {dst_mode, ""} <- Integer.parse(dst_mode, 8) do
      src? = src_mode not in [0, @gitlink]
      dst? = dst_mode not in [0, @gitlink]

      case {String.first(status), src?, dst?} do
        {_status, false, false} -> []
        {_status, false, true} -> [%{path: path, status: "A", git_blob_id: dst, mode: dst_mode}]
        {_status, true, false} -> [%{path: path, status: "D", git_blob_id: "", mode: 0}]
        {status, true, true} when status in ["M", "T"] -> [%{path: path, status: "M", git_blob_id: dst, mode: dst_mode}]
        _ -> raise ArgumentError, "not a diff entry"
      end
    else
      _ -> raise ArgumentError, "not a diff entry"
    end
  end

  defp diff_entry(_meta, _path), do: raise(ArgumentError, "not a diff entry")

  # The upload's NUL-terminated records, inflated a chunk at a time.
  defp records(path) do
    path
    |> inflated()
    |> Stream.transform(
      fn -> "" end,
      fn chunk, pending ->
        [partial | complete] = (pending <> chunk) |> :binary.split(<<0>>, [:global]) |> Enum.reverse()

        if byte_size(partial) > @max_record_bytes,
          do: raise(ArgumentError, "a record is too long"),
          else: {Enum.reverse(complete), partial}
      end,
      fn
        "" -> {[], ""}
        _partial -> raise ArgumentError, "the upload ends inside a record"
      end,
      fn _pending -> :ok end
    )
  end

  defp inflated(path) do
    Stream.resource(
      fn ->
        z = :zlib.open()
        :ok = :zlib.inflateInit(z, -15)
        %{z: z, file: File.open!(path, [:read, :binary]), size: 0, continue: false}
      end,
      &inflate_step/1,
      fn %{z: z, file: file} ->
        File.close(file)
        :zlib.close(z)
      end
    )
  end

  # One `safeInflate` output at a time, so that a chunk inflating to far more
  # than itself is never in memory whole.
  defp inflate_step(state) do
    step =
      case state do
        %{continue: true, z: z} ->
          :zlib.safeInflate(z, [])

        %{z: z, file: file} ->
          with data when is_binary(data) <- IO.binread(file, 65_536), do: :zlib.safeInflate(z, data)
      end

    case step do
      {status, output} ->
        output = IO.iodata_to_binary(output)
        size = state.size + byte_size(output)
        if size > @max_inflated_bytes, do: raise(ArgumentError, "the upload inflates past the limit")
        {[output], %{state | size: size, continue: status == :continue}}

      _eof ->
        # `inflateEnd` is what fails on a stream that was cut off.
        :zlib.inflateEnd(state.z)
        {:halt, state}
    end
  rescue
    ErlangError -> reraise ArgumentError, "the upload isn't whole DEFLATE", __STACKTRACE__
  end
end
