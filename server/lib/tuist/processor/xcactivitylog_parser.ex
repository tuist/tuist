defmodule Tuist.Processor.XCActivityLogParser do
  @moduledoc """
  Parses xcactivitylog files by running the Swift `xcactivitylog-parser`
  executable that ships in the release's `priv/native`.

  The parse runs in its own OS process. Swift aborts the process on a runtime
  trap — an out-of-range integer conversion on a malformed log, say — and there
  is no way to catch that from the calling code. In-process, that killed the
  BEAM and every job the pod had in flight; out of process it costs the one job
  and comes back as `{:error, {:parser_crashed, status, output}}`.

  Build the executable with: `cd server/native/xcactivitylog_nif && ./build.sh`
  (the server Dockerfile does this as part of the image build).
  """

  @executable "xcactivitylog-parser"

  # Below `ProcessBuildWorker`'s 5 minute wall-time limit so a wedged parse
  # returns a structured error before Oban kills the job.
  @timeout to_timeout(minute: 4)
  @delay_to_sigkill to_timeout(second: 5)

  # Must match the exit code in `XCActivityLogParserCommand.swift`.
  @corrupt_log_status 3

  # The parser reads files customers upload, so it starts without the server's
  # environment, which holds its credentials. That keeps them out of its own
  # memory and crash reports. It runs as the same user, so it is no sandbox:
  # what a compromised parser can reach is what the pod holds.
  @inherited_env ~w(PATH HOME TMPDIR LANG LC_ALL LD_LIBRARY_PATH)

  @doc """
  Parses an xcactivitylog file and invokes `consume` with structured build data.
  The `build_steps` enumerable must be consumed inside the callback: its temporary
  JSONL file is removed when the callback returns or raises.

  ## Parameters

    * `xcactivitylog_path` - Path to the .xcactivitylog file
    * `cas_analytics_db_path` - Path to the CAS analytics SQLite database
    * `legacy_cas_metadata_path` - Path to the legacy CAS metadata directory (for backward compatibility)
    * `xcode_cache_upload_enabled` - When `false`, drops `upload` CAS outputs and task `write_duration` values that Xcode's log still emits against the shared machine-wide CAS analytics DB
    * `consume` - Ingests the summary and lazy step enumerable before temporary-file cleanup

  ## Returns

    * The return value of `consume` on successful parsing
    * `{:error, :corrupt_activity_log}` - If the log's compressed data is truncated or damaged
    * `{:error, reason}` - If parsing fails for any other reason
  """
  def parse(xcactivitylog_path, cas_analytics_db_path, legacy_cas_metadata_path, xcode_cache_upload_enabled, consume) do
    output_path = Path.join(System.tmp_dir!(), "xcactivitylog_#{System.unique_integer([:positive])}.json")

    steps_path = output_path <> ".steps.jsonl"

    try do
      result =
        :telemetry.span([:tuist, :processor, :build, :parse], %{}, fn ->
          result =
            parse_data(xcactivitylog_path, cas_analytics_db_path, legacy_cas_metadata_path, output_path, steps_path)

          status = if match?({:ok, _}, result), do: :ok, else: :error
          {result, %{status: status}}
        end)

      with {:ok, parsed} <- result do
        parsed = drop_disabled_uploads(parsed, xcode_cache_upload_enabled)
        steps = steps_path |> File.stream!() |> Stream.map(&JSON.decode!/1)
        consume.(Map.put(parsed, "build_steps", steps))
      end
    after
      File.rm(output_path)
      File.rm(steps_path)
    end
  end

  defp drop_disabled_uploads(parsed, true), do: parsed

  defp drop_disabled_uploads(parsed, _disabled) do
    {upload_outputs, kept_outputs} =
      parsed
      |> Map.get("cas_outputs")
      |> case do
        outputs when is_list(outputs) -> Enum.split_with(outputs, &(&1["operation"] == "upload"))
        _ -> {[], nil}
      end

    upload_only_node_ids =
      if is_list(kept_outputs) do
        upload_ids = MapSet.new(upload_outputs, & &1["node_id"])
        kept_ids = MapSet.new(kept_outputs, & &1["node_id"])
        MapSet.difference(upload_ids, kept_ids)
      else
        MapSet.new()
      end

    parsed
    |> then(fn data ->
      if is_list(kept_outputs), do: Map.put(data, "cas_outputs", kept_outputs), else: data
    end)
    |> then(fn data ->
      case Map.get(data, "cacheable_tasks") do
        tasks when is_list(tasks) ->
          Map.put(data, "cacheable_tasks", Enum.map(tasks, &strip_task_upload(&1, upload_only_node_ids)))

        _ ->
          data
      end
    end)
  end

  defp strip_task_upload(task, upload_only_node_ids) do
    task =
      if Map.has_key?(task, "write_duration") do
        Map.put(task, "write_duration", nil)
      else
        task
      end

    case Map.get(task, "cas_output_node_ids") do
      node_ids when is_list(node_ids) ->
        if MapSet.size(upload_only_node_ids) == 0 do
          task
        else
          Map.put(task, "cas_output_node_ids", Enum.reject(node_ids, &MapSet.member?(upload_only_node_ids, &1)))
        end

      _ ->
        task
    end
  end

  defp parse_data(log, cas, metadata, output, steps) do
    with {:ok, executable} <- executable_path(),
         :ok <- run(executable, [log, cas, metadata, output, steps]),
         {:ok, json} <- File.read(output) do
      JSON.decode(json)
    end
  end

  defp run(executable, arguments) do
    # MuonTrap.cmd acknowledges output over stdin, which can exit the caller
    # with :epipe when the parser exits before the acknowledgement is written.
    # The wrapper leaves stderr inherited without capture flags, so System.cmd
    # can collect diagnostics directly while MuonTrap still owns child cleanup.
    task =
      Task.async(fn ->
        System.cmd(
          MuonTrap.muontrap_path(),
          ["--delay-to-sigkill", to_string(@delay_to_sigkill), "--", executable | arguments],
          env: for({name, _} <- System.get_env(), name not in @inherited_env, do: {name, nil}),
          stderr_to_stdout: true
        )
      end)

    case Task.yield(task, @timeout) || Task.shutdown(task, :brutal_kill) do
      {:ok, {_output, 0}} ->
        :ok

      nil ->
        {:error, :parse_timeout}

      # muontrap reports a child killed by a signal as 128 + signum, so a Swift
      # trap (SIGILL) arrives here as 132. Keep it distinguishable from an
      # error the parser reported itself: a crash means a build we cannot parse
      # until the trap is fixed, not a transient failure worth retrying.
      {:ok, {output, status}} when status > 128 ->
        {:error, {:parser_crashed, status, String.trim(output)}}

      {:ok, {_output, @corrupt_log_status}} ->
        {:error, :corrupt_activity_log}

      {:ok, {output, _status}} ->
        {:error, String.trim(output)}
    end
  end

  defp executable_path do
    path = Path.join([:code.priv_dir(:tuist), "native", @executable])

    if File.exists?(path) do
      {:ok, path}
    else
      {:error, {:parser_not_found, path}}
    end
  end
end
