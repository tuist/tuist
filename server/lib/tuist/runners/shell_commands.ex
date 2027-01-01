defmodule Tuist.Runners.ShellCommands do
  @moduledoc """
  Runs one script in a claimed or running runner job through the interactive
  shell tunnel, for agents that cannot hold a terminal (the MCP tool
  `run_runner_job_command`, `Tuist.MCP.Components.Tools.RunRunnerJobCommand`).

  It opens its own shell session as the dashboard terminal does
  (`InteractiveSessions.request_shell/3`), so `runner-shell-agent` in the VM
  discovers it and spawns the job user's login shell on a PTY. This process
  then takes the client side of `InteractiveShellBroker`:

    1. The script, wrapped in `/bin/bash`, is base64-encoded and typed into
       the shell in short lines that append to a file under `/tmp`. Each line
       prints an acknowledgement, and the next line waits for it, so the PTY
       never buffers more than one short line: a line typed before the shell
       reads its input sits in the terminal's canonical-mode queue, which
       macOS caps at 1024 bytes.
    2. A last line runs the file. The wrapper prints a begin marker, the
       script's output (stdout and stderr, through a pipe so nothing pages or
       truncates to the terminal width), and an end marker with its exit
       status.
    3. The client side then disconnects, as a closed terminal page does: the
       agent drops the tunnel and hangs up the shell, and the session is
       closed. The shell is not told to `exit`, because the agent may report
       its exit before the last output.

  Every marker is split in the typed text (`__TUIST_ ACK_...`) or only
  appears base64-encoded, so the shell's echo of the input never matches one,
  and each run has its own random nonce.

  A job has one open shell session at a time, and a person's comes first. A
  person attached to the job's shell keeps it: the run is refused with
  `:shell_in_use`. A session nobody is attached to may be a terminal page
  that is reconnecting, so the run waits out its reconnect grace
  (`InteractiveSessions.disconnect_grace_seconds/0`, counted from its last
  disconnect): a person who reconnects keeps it and the run is refused, and
  otherwise the session is closed and its bridge released, as the grace's own
  close would, before the run starts.
  """
  alias Tuist.Runners.InteractiveSession
  alias Tuist.Runners.InteractiveSessions
  alias Tuist.Runners.InteractiveShellBroker

  @connect_timeout_ms 30_000
  @reconnect_poll_ms 250
  @ack_timeout_ms 15_000
  # Base64 characters per typed line; with the command around them each line
  # stays well under the 1024-byte canonical-mode queue.
  @chunk_size 720
  @marker_prefix "__TUIST_"
  # Before the begin marker only the prompt and the echo arrive; keep enough
  # to find a marker split across reads.
  @preamble_bytes 65_536

  @doc """
  Runs `script` with `/bin/bash` in the job, as the job's user, with stdin
  from `/dev/null`. Options:

    * `:timeout_ms` (required) — how long the script may run. When it passes,
      the script is interrupted and the result has `timed_out: true`.
    * `:max_output_bytes` (required) — the output kept, from its end.
    * `:reconnect_grace_ms` — how long a session nobody is attached to is left
      for its person to reconnect. Defaults to the interactive sessions' grace.
    * `:on_start` — called with the session once the runner connected and
      before anything is typed, such as to log the action.

  Returns `{:ok, %{exit_status, output, output_truncated, timed_out}}`.
  """
  def run(job, account, user, script, opts) when is_binary(script) do
    grace_ms = Keyword.get(opts, :reconnect_grace_ms, InteractiveSessions.disconnect_grace_seconds() * 1000)

    # Authorized first: releasing closes someone else's idle session.
    with :ok <- InteractiveSessions.authorize_secrets(job.workflow_job_id, account, user),
         :ok <- release_unattended_session(job, grace_ms),
         {:ok, session} <- InteractiveSessions.request_shell(job, account, user) do
      connection_id = Ecto.UUID.generate()
      :ok = InteractiveShellBroker.subscribe_client(session.id)

      # The agent subscribes before it marks the session ready and then
      # announces itself, so a session already ready had its agent connect
      # before this process subscribed.
      runner_ready? =
        match?(%{state: :ready}, InteractiveSessions.current_for_job(job.account_id, job.workflow_job_id, :shell))

      try do
        with {:ok, session} <- InteractiveSessions.mark_active(session, connection_id),
             :ok <- if(runner_ready?, do: :ok, else: await_runner()) do
          if on_start = opts[:on_start], do: on_start.(session)
          drive(session, script, opts)
        end
      after
        finish(session, connection_id)
      end
    end
  end

  defp release_unattended_session(job, grace_ms) do
    case InteractiveSessions.current_for_job(job.account_id, job.workflow_job_id, :shell) do
      nil -> :ok
      %InteractiveSession{} = session -> release(session, InteractiveSessions.unattended_since(session), job, grace_ms)
    end
  end

  defp release(_session, :attached, _job, _grace_ms), do: {:error, :shell_in_use}

  defp release(session, since, job, grace_ms) do
    if DateTime.diff(DateTime.utc_now(), since, :millisecond) >= grace_ms do
      :ok = InteractiveShellBroker.broadcast_to_runner(session.id, :client_disconnected)
      with {:ok, _closed} <- InteractiveSessions.close(session, "superseded"), do: :ok
    else
      # Read again: the person may reconnect, or the grace's own close may
      # land first.
      Process.sleep(@reconnect_poll_ms)
      release_unattended_session(job, grace_ms)
    end
  end

  defp await_runner do
    receive do
      {:runner_shell, :runner_connected} -> :ok
    after
      @connect_timeout_ms -> {:error, :runner_unreachable}
    end
  end

  defp drive(session, script, opts) do
    nonce = 12 |> :crypto.strong_rand_bytes() |> Base.encode16(case: :lower)
    path = "/tmp/tuist-mcp-#{nonce}"
    lines = path |> upload_lines(wrapper(script, nonce), nonce) |> Enum.with_index()

    with {:ok, buffer} <- upload(session, lines, nonce, "") do
      type(session, " /bin/bash -c \"$(base64 --decode < #{path})\"; rm -f #{path}\n")
      deadline = deadline(Keyword.fetch!(opts, :timeout_ms))

      with {:ok, rest} <- await_marker(buffer, "#{@marker_prefix}BEGIN_#{nonce}\n", deadline) do
        collect(session, rest, nonce, Keyword.fetch!(opts, :max_output_bytes), false, deadline)
      end
    end
  end

  defp wrapper(script, nonce) do
    """
    printf '%s\\n' '#{@marker_prefix}BEGIN_#{nonce}'
    /bin/bash -c "$(#{decode(script)})" </dev/null 2>&1 | cat
    status=${PIPESTATUS[0]}
    printf '\\n%s %s\\n' '#{@marker_prefix}END_#{nonce}' "$status"
    """
  end

  defp decode(text), do: "printf %s '#{Base.encode64(text)}' | base64 --decode"

  defp upload_lines(path, wrapper, nonce) do
    wrapper
    |> Base.encode64()
    |> chunks()
    |> Enum.with_index()
    |> Enum.map(fn {chunk, index} ->
      " (umask 077; printf %s '#{chunk}' >> #{path}); printf '%s%s\\n' #{@marker_prefix} ACK_#{nonce}_#{index}\n"
    end)
  end

  defp chunks(<<chunk::binary-size(@chunk_size), rest::binary>>) when rest != "", do: [chunk | chunks(rest)]
  defp chunks(rest), do: [rest]

  defp upload(_session, [], _nonce, buffer), do: {:ok, buffer}

  defp upload(session, [{line, index} | lines], nonce, buffer) do
    type(session, line)

    with {:ok, rest} <- await_marker(buffer, "#{@marker_prefix}ACK_#{nonce}_#{index}\n", deadline(@ack_timeout_ms)) do
      upload(session, lines, nonce, rest)
    end
  end

  defp type(session, text), do: :ok = InteractiveShellBroker.broadcast_to_runner(session.id, {:stdin, text})

  # The PTY turns each `\n` into `\r\n`, so markers are matched on output
  # with carriage returns removed.
  defp await_marker(buffer, marker, deadline) do
    clean = String.replace(buffer, "\r", "")

    case :binary.match(clean, marker) do
      {position, length} ->
        {:ok, binary_part(clean, position + length, byte_size(clean) - position - length)}

      :nomatch ->
        with {:ok, data} <- next_output(deadline),
             do: await_marker(tail(clean <> data, @preamble_bytes), marker, deadline)
    end
  end

  defp collect(session, output, nonce, max_bytes, truncated, deadline) do
    case Regex.run(~r/\r?\n#{@marker_prefix}END_#{nonce} (\d+)\r?\n/, output, return: :index) do
      [{position, _length}, {status_position, status_length}] ->
        status = output |> binary_part(status_position, status_length) |> String.to_integer()
        {:ok, result(binary_part(output, 0, position), status, max_bytes, truncated, false)}

      nil ->
        case next_output(deadline) do
          {:ok, data} ->
            output = output <> data
            # The end marker is short, so a little slack past the limit keeps it whole.
            truncated = truncated or byte_size(output) > max_bytes + 1024
            collect(session, tail(output, max_bytes + 1024), nonce, max_bytes, truncated, deadline)

          {:error, :timeout} ->
            type(session, "\x03")
            {:ok, result(output, nil, max_bytes, truncated, true)}

          {:error, _reason} = error ->
            error
        end
    end
  end

  defp result(output, status, max_bytes, truncated, timed_out) do
    output = String.replace(output, "\r\n", "\n")
    truncated = truncated or byte_size(output) > max_bytes

    %{
      exit_status: status,
      output: output |> tail(max_bytes) |> String.replace_invalid(),
      output_truncated: truncated,
      timed_out: timed_out
    }
  end

  defp next_output(deadline) do
    receive do
      {:runner_shell, {:stdout, data}} when is_binary(data) -> {:ok, data}
      {:runner_shell, {:runner_exit, _status}} -> {:error, :shell_exited}
      {:runner_shell, :runner_disconnected} -> {:error, :runner_disconnected}
    after
      max(deadline - System.monotonic_time(:millisecond), 0) -> {:error, :timeout}
    end
  end

  defp deadline(timeout_ms), do: System.monotonic_time(:millisecond) + timeout_ms

  defp tail(binary, max_bytes) when byte_size(binary) > max_bytes,
    do: binary_part(binary, byte_size(binary) - max_bytes, max_bytes)

  defp tail(binary, _max_bytes), do: binary

  defp finish(session, connection_id) do
    :ok = InteractiveShellBroker.broadcast_to_runner(session.id, :client_disconnected)
    if InteractiveSessions.open?(session.id), do: InteractiveSessions.close(session, "mcp")
    _ = InteractiveSessions.close_disconnected_connection(session, connection_id)
    InteractiveShellBroker.unsubscribe_client(session.id)
    flush()
  end

  defp flush do
    receive do
      {:runner_shell, _message} -> flush()
    after
      0 -> :ok
    end
  end
end
