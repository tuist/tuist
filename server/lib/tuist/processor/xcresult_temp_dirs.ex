defmodule Tuist.Processor.XCResultTempDirs do
  @moduledoc """
  Owns the directories xcresult jobs download and extract uploads into, and
  sweeps the coverage files those jobs leave beside them.

  A job removes its directory when it ends, but a job that Oban kills at its
  timeout never runs that cleanup, and a removal can fail. Started where the
  `process_xcresult` queue runs, this process sweeps directories older than
  any running job could be, once at start and then periodically, so an
  uploader cannot fill the processor's disk across retries.

  Each directory's name carries its creation time, so the sweep never relies
  on a modification time the extracted archive could have set. The coverage
  files are ones the server writes itself, so their modification time is when
  a job last wrote them.
  """
  use GenServer

  require Logger

  @prefix "tuist_xcresult_processor_"

  # What a job keeps outside its directories while it stores a run: the parsed
  # coverage (`Tuist.Processor.XCResultProcessor`), its encoded rows
  # (`Tuist.Tests.Coverage`) and downloaded evidence
  # (`Tuist.Tests.Coverage.Evidence`).
  @coverage_files ["tuist-coverage-*.{ndjson,rowbinary}", "coverage_evidence_*.deflate"]

  # Well past `ProcessXcresultWorker`'s 25-minute job timeout, so no running
  # job's directory is old enough to sweep, even after a wall-clock step.
  @max_age_ms to_timeout(minute: 45)
  @sweep_interval_ms to_timeout(minute: 10)

  def max_age_ms, do: @max_age_ms

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @doc "Creates a new extraction directory under the system temp directory."
  def create!(root \\ System.tmp_dir!()) do
    path = Path.join(root, "#{@prefix}#{System.os_time(:millisecond)}_#{:erlang.unique_integer([:positive])}")
    File.mkdir_p!(path)
    path
  end

  @doc """
  Removes `path` and everything under it. When an entry keeps its owner from
  listing or deleting it, restores the owner's permissions and tries again.
  """
  def remove(path) do
    case File.rm_rf(path) do
      {:ok, _} ->
        :ok

      {:error, _reason, _file} = error ->
        # Arguments, never a shell string: the tree holds names from uploads.
        # A failure here must not raise, since callers run in `after` blocks.
        if :os.type() == {:unix, :darwin}, do: safe_cmd("/usr/bin/chflags", ["-RP", "0", path])
        safe_cmd("/bin/chmod", ["-R", "u+rwX", path])
        # Unlike `File.rm_rf/1`, this also deletes a tree deeper than the
        # longest path the system accepts.
        safe_cmd("/bin/rm", ["-rf", path])
        if match?({:error, :enoent}, File.lstat(path)), do: :ok, else: error
    end
  end

  defp safe_cmd(command, arguments) do
    System.cmd(command, arguments, stderr_to_stdout: true)
  rescue
    error -> {Exception.message(error), 1}
  end

  @doc """
  Removes the extraction directories under `root` created more than
  `max_age_ms` before `now_ms`, and the coverage files last written before
  then. Returns how many it removed.
  """
  def sweep(root \\ System.tmp_dir!(), now_ms \\ System.os_time(:millisecond), max_age_ms \\ @max_age_ms) do
    cutoff_ms = now_ms - max_age_ms
    directories = root |> Path.join(@prefix <> "*") |> Path.wildcard() |> Enum.filter(&stale?(&1, cutoff_ms))

    coverage_files =
      @coverage_files
      |> Enum.flat_map(&Path.wildcard(Path.join(root, &1)))
      |> Enum.filter(&stale_file?(&1, cutoff_ms))

    Enum.count(directories ++ coverage_files, fn path ->
      case remove(path) do
        :ok ->
          true

        {:error, reason, file} ->
          Logger.error("could not sweep #{inspect(file)}: #{inspect(reason)}")
          false
      end
    end)
  end

  defp stale?(path, cutoff_ms) do
    created_ms =
      case path |> Path.basename() |> String.replace_prefix(@prefix, "") |> String.split("_") do
        [created, _unique] -> parse_ms(created)
        _ -> nil
      end

    # Directories from before names carried a time fall back to their mtime.
    created_ms = created_ms || mtime_ms(path)
    is_integer(created_ms) and created_ms < cutoff_ms and match?({:ok, %File.Stat{type: :directory}}, File.lstat(path))
  end

  defp stale_file?(path, cutoff_ms) do
    case File.lstat(path, time: :posix) do
      {:ok, %File.Stat{type: :regular, mtime: mtime}} -> mtime * 1000 < cutoff_ms
      _ -> false
    end
  end

  defp parse_ms(value) do
    case Integer.parse(value) do
      {ms, ""} -> ms
      _ -> nil
    end
  end

  defp mtime_ms(path) do
    case File.lstat(path, time: :posix) do
      {:ok, %File.Stat{mtime: mtime}} -> mtime * 1000
      _ -> nil
    end
  end

  @impl true
  def init(opts) do
    state = %{
      root: Keyword.get(opts, :root, System.tmp_dir!()),
      interval: Keyword.get(opts, :interval, @sweep_interval_ms)
    }

    {:ok, state, {:continue, :sweep}}
  end

  @impl true
  def handle_continue(:sweep, state), do: {:noreply, sweep_and_schedule(state)}

  @impl true
  def handle_info(:sweep, state), do: {:noreply, sweep_and_schedule(state)}

  defp sweep_and_schedule(state) do
    removed = sweep(state.root)
    if removed > 0, do: Logger.warning("swept #{removed} stale xcresult extraction directories and coverage files")
    Process.send_after(self(), :sweep, state.interval)
    state
  end
end
