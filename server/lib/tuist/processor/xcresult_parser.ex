defmodule Tuist.Processor.XCResultParser do
  @moduledoc """
  Opens uploaded result bundles by running the Swift `xcresult-worker`
  executable that ships in the macOS release's `priv/native`.

  A bundle is a customer's file, and reading one takes Apple's archive and
  image code and `xcresulttool`. None of that runs in the BEAM, which holds the
  server's credentials. `xcresult-worker isolate` runs it under an account of
  its own, with an empty environment and in a sandbox without network that
  reaches only the job's directory (see `Isolation.swift`).

  What comes back is therefore untrusted too: the paths in a result are
  checked before the caller, which can read everything, opens them.

  Build the executable with: `cd server/native/xcresult_nif && ./build.sh`
  (the macOS release pipeline does this as part of the build). It has no Linux
  build, because `xcresulttool` has no Linux equivalent.
  """

  require Logger

  @executable "xcresult-worker"

  # The supervisor stops the worker after this, past the worker's own deadlines
  # (16 minutes in `ParseCommand.swift`) and below `ProcessXcresultWorker`'s
  # 25-minute job timeout. It then needs a moment to end the account's processes
  # and take the job's directory back, so waiting for it ends later.
  @timeout_seconds 17 * 60
  @supervisor_timeout to_timeout(minute: 19)
  @delay_to_sigkill to_timeout(second: 20)

  # `Isolation.Status`
  @refused 69
  @timed_out 124
  @crashed 125

  # Bounds on what a taken over worker can make the BEAM hold. Decoded, JSON
  # takes up to 24 times its size. Coverage is bounded only per line, and its
  # readers hold up to 2,000 lines at a time.
  @max_output_bytes 512 * 1024 * 1024
  @max_failure_bytes 1024 * 1024
  @max_decoded_bytes 3 * 1024 * 1024 * 1024
  @max_coverage_line_bytes 16 * 1024 * 1024
  @chunk_bytes 1024 * 1024
  @log_bytes 2000

  @doc """
  Parses the bundle at `xcresult_path` and returns the test data as a map.

  `job_directory` holds the bundle and receives the attachments and coverage
  the result names. Nothing else may be in it: the worker can read and write
  all of it.
  """
  def parse(xcresult_path, job_directory) do
    with {:ok, json} <- run(job_directory, ["parse", xcresult_path, job_directory]),
         {:ok, parsed_data} <- decode(json, @max_decoded_bytes) do
      if paths_inside?(parsed_data, job_directory) do
        {:ok, drop_unusable_coverage(parsed_data)}
      else
        {:error, "xcresult-worker named something other than a file in the job's directory"}
      end
    else
      {:error, :undecodable} -> {:error, "xcresult-worker wrote an unusable result"}
      {:error, _failure} = error -> error
    end
  end

  @doc """
  Decodes JSON that came with a customer's bundle, in a process of its own
  that the BEAM ends when its heap passes `max_bytes`: a small file can decode
  to 24 times its size.
  """
  def decode(json, max_bytes) do
    limit = %{size: div(max_bytes, :erlang.system_info(:wordsize)), kill: true, error_logger: false}

    {_pid, reference} =
      spawn_monitor(fn ->
        Process.flag(:max_heap_size, limit)
        exit({:decoded, JSON.decode(json)})
      end)

    receive do
      {:DOWN, ^reference, :process, _pid, {:decoded, {:ok, decoded}}} -> {:ok, decoded}
      {:DOWN, ^reference, :process, _pid, _reason} -> {:error, :undecodable}
    end
  end

  @doc """
  Extracts the AppleArchive (.aar) at `source_path` into `destination_dir`,
  whose parent is the job's directory. The archive is moved there, as the
  worker reads nothing outside it. PKZIP archives are not handled here.

  Fails with a JSON `archive_too_large` code, without writing the entry, once
  the extraction would pass `max_bytes` bytes of file data or `max_entries`
  entries.
  """
  def decompress_archive(source_path, destination_dir, max_bytes, max_entries) do
    job_directory = Path.dirname(destination_dir)
    archive_path = Path.join(job_directory, "upload.aar")

    with :ok <- File.rename(source_path, archive_path),
         {:ok, _json} <-
           run(job_directory, [
             "decompress",
             archive_path,
             destination_dir,
             to_string(max_bytes),
             to_string(max_entries)
           ]) do
      File.rm(archive_path)
      :ok
    end
  end

  defp run(job_directory, command) do
    output_path = Path.join(job_directory, "#{@executable}.json")
    File.rm(output_path)

    with {:ok, executable} <- executable_path() do
      # As in `XCActivityLogParser`: MuonTrap ends the supervisor when this
      # task ends, and the supervisor then ends everything it started.
      task =
        Task.async(fn ->
          System.cmd(
            MuonTrap.muontrap_path(),
            ["--delay-to-sigkill", to_string(@delay_to_sigkill), "--", executable, "isolate", job_directory] ++
              [to_string(@timeout_seconds) | command] ++ [output_path],
            env: for({name, _} <- System.get_env(), do: {name, nil}),
            stderr_to_stdout: true
          )
        end)

      case Task.yield(task, @supervisor_timeout) || Task.shutdown(task, :brutal_kill) do
        {:ok, {output, status}} ->
          result(status, output, output_path, job_directory)

        nil ->
          abandon(job_directory)
          {:error, ~s({"code":"parse_timeout","error":"xcresult-worker did not stop in time"})}
      end
    end
  end

  defp result(0, _output, output_path, _job_directory), do: read_output(output_path, @max_output_bytes)

  # The worker describes a failure it recognized in the same file.
  defp result(1, _output, output_path, _job_directory) do
    with {:ok, failure} <- read_output(output_path, @max_failure_bytes), do: {:error, failure}
  end

  defp result(@timed_out, _output, _output_path, _job_directory) do
    {:error, ~s({"code":"parse_timeout","error":"xcresult-worker did not finish in time"})}
  end

  defp result(@crashed, _output, _output_path, job_directory) do
    Logger.error("xcresult-worker crashed: #{log_excerpt(job_directory)}")
    {:error, "xcresult-worker crashed"}
  end

  defp result(@refused, output, _output_path, _job_directory) do
    Logger.error("xcresult-worker could not isolate the job: #{String.slice(output, 0, @log_bytes)}")
    {:error, "xcresult-worker could not isolate the job"}
  end

  defp result(status, output, _output_path, job_directory) do
    abandon(job_directory)
    Logger.error("xcresult-worker lost control of the job (#{status}): #{String.slice(output, 0, @log_bytes)}")
    {:error, "xcresult-worker lost control of the job"}
  end

  # The supervisor did not say that it ended the worker, which could swap a
  # directory for a link while the caller, as root, deletes the job's. Under
  # another name the directory is out of the sandbox's reach, and
  # `XCResultTempDirs` sweeps it once it is old.
  defp abandon(job_directory), do: File.rename(job_directory, job_directory <> ".abandoned")

  defp read_output(path, max_bytes) do
    case File.lstat(path) do
      {:ok, %File.Stat{type: :regular, size: size}} when size <= max_bytes -> File.read(path)
      {:ok, %File.Stat{}} -> {:error, "xcresult-worker wrote an unusable result"}
      {:error, _reason} -> {:error, "xcresult-worker wrote no result"}
    end
  end

  # The end of the log, where the supervisor adds how the worker ended.
  defp log_excerpt(job_directory) do
    path = Path.join(job_directory, "#{@executable}.log")

    with {:ok, %File.Stat{size: size}} <- File.stat(path),
         {:ok, {:ok, excerpt}} <-
           File.open(path, [:read, :binary], &:file.pread(&1, max(size - @log_bytes, 0), @log_bytes)) do
      inspect(excerpt)
    else
      _ -> "no output"
    end
  end

  # The tests' results stand without it, as when the bundle holds none that can
  # be read.
  defp drop_unusable_coverage(parsed_data) do
    if lines_bounded?(parsed_data["coverage_path"]) do
      parsed_data
    else
      Logger.warning("xcresult-worker wrote an unusable coverage file")
      Map.drop(parsed_data, ["coverage_path", "coverage_partial", "coverage_file_count"])
    end
  end

  defp lines_bounded?(nil), do: true

  defp lines_bounded?(path) do
    path
    |> File.stream!(@chunk_bytes)
    |> Enum.reduce_while(0, fn chunk, length ->
      [head | rest] = :binary.split(chunk, "\n")

      cond do
        length + byte_size(head) > @max_coverage_line_bytes -> {:halt, :too_long}
        rest == [] -> {:cont, length + byte_size(head)}
        true -> {:cont, chunk |> :binary.split("\n", [:global]) |> List.last() |> byte_size()}
      end
    end)
    |> is_integer()
  end

  # The supervisor has removed every link from the job's directory by now, so a
  # path that stays inside it by name stays inside it on disk.
  defp paths_inside?(%{} = parsed_data, job_directory) do
    attachment_paths =
      for module <- parsed_data["test_modules"] || [],
          test_case <- module["test_cases"] || [],
          attachment <- test_case["attachments"] || [],
          do: attachment["file_path"]

    Enum.all?([parsed_data["coverage_path"] | attachment_paths], &(is_nil(&1) or inside?(&1, job_directory)))
  end

  defp paths_inside?(_parsed_data, _job_directory), do: false

  defp inside?(path, job_directory) when is_binary(path) do
    String.starts_with?(path, job_directory <> "/") and Path.expand(path) == path and
      match?({:ok, %File.Stat{type: :regular}}, File.lstat(path))
  end

  defp inside?(_path, _job_directory), do: false

  defp executable_path do
    path = Path.join([:code.priv_dir(:tuist), "native", @executable])
    if File.exists?(path), do: {:ok, path}, else: {:error, "#{@executable} is not at #{path}"}
  end
end
