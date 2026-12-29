defmodule Tuist.Sandboxes.Commands do
  @moduledoc """
  Commands that outlive one request, in the shape other sandbox providers
  use: start returns an ID at once, then the caller streams or polls the
  output, writes to stdin, lists, waits for and cancels its commands.

  The command runs detached in the guest, in a session of its own (`setsid`
  through perl, present on both guest images), so the node's exec fence does
  not kill it when the starting exec returns. Its output, stdin, pid and exit
  code live in a directory under the guest's `$HOME`; a `sandbox_commands`
  row records what was started and how it ended (never its environment).

  While any command runs, the sandbox holds the shared `commands` residency
  (and, on macOS, the host hold of the same name), so idle pauses, capacity
  reclaim and host idle eviction leave it alone. Commands share it, so a
  sandbox runs several at once; an agent turn holding the sandbox refuses
  them with `:busy`. The residency ends when the last command does, except
  on macOS: there it is the session's lease and lasts until the sandbox has
  been idle for ten minutes (`end_lease/1`), with the host hold
  set to expire a little later in case the server never ends it. An agent
  thinks between commands for longer than the host's idle eviction, and a
  checkpointed VM can only come back on its own Mac, so without the lease
  most commands waited for that Mac to leave CI. The lease holds the VM's
  CI slot and the account's quota; `Sandboxes.pause/1` gives both back at
  once. A sandbox the account API creates or resumes takes it too (`keep/1`).
  `Tuist.Sandboxes.Workers.CommandWatchWorker` enforces each timeout and
  records commands nobody reads again.
  """

  import Bitwise
  import Ecto.Query

  alias Tuist.Repo
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.CommandCredentials
  alias Tuist.Sandboxes.Events
  alias Tuist.Sandboxes.RepositoryBoot
  alias Tuist.Sandboxes.Sandbox
  alias Tuist.Sandboxes.SandboxCommand
  alias Tuist.Sandboxes.Simulators
  alias Tuist.Sandboxes.Workers.CommandWatchWorker
  alias Tuist.Sandboxes.Workers.EndLeaseWorker
  alias Tuist.Tasks

  require Logger

  @residency "commands"
  # A background command's `deadline_at`: it has none, and released CLIs
  # require one.
  @no_deadline ~U[9999-12-31 23:59:59Z]
  @lease_seconds 600
  @host_hold_slack_seconds 120
  @host_wait_ms 25_000
  @host_poll_ms 1_000
  @default_timeout_ms to_timeout(hour: 1)
  @max_timeout_ms to_timeout(hour: 6)
  @max_wait_seconds 50
  @chunk_bytes 512 * 1024
  @max_collect_seconds 10
  @max_stdin_bytes 256 * 1024
  # Linux caps each environment string at 128 KiB (MAX_ARG_STRLEN), so the
  # base64 of a stdin write travels in parts of at most this many bytes.
  @stdin_env_part_bytes 64 * 1024
  @missing_exit_code 44
  @stdin_closed_exit_code 45
  @stdin_offset_exit_code 47
  @invalid_cwd_exit_code 46
  @list_limit 100
  @finished_retention_days 7
  # A start this slow logs how long each of its steps took.
  @slow_start_ms 500
  @steps {__MODULE__, :steps}
  @db {__MODULE__, :db}
  @env_name ~r/\A[A-Za-z_][A-Za-z0-9_]*\z/

  # How long a start with a wait blocks on the command's exit before the
  # read's polling takes over.
  @launch_wait_ms 1_000

  @dir ~S|d="$HOME/.cache/tuist/commands/$TUIST_COMMAND_ID"|

  @kill_script @dir <>
                 """

                 [ -d "$d" ] || exit #{@missing_exit_code}
                 """ <>
                 ~S"""
                 [ -e "$d/exit_code" ] && exit 0
                 # Readers take the command as running, not lost, until it is marked.
                 : > "$d/killing"
                 mark() { [ -s "$d/killed" ] || printf '%s' "$TUIST_REASON" > "$d/killed"; }
                 # A note goes to the command's stderr once nothing else writes
                 # it, and the command reads as ended only after it.
                 [ -n "${TUIST_NOTE-}" ] || mark
                 : > "$d/stdin_closed"
                 pid=$(cat "$d/pid")
                 if kill -TERM -- -"$pid" 2> /dev/null; then
                   i=0
                   while kill -0 -- -"$pid" 2> /dev/null && [ "$i" -lt 50 ]; do i=$((i + 1)); sleep 0.1; done
                   kill -KILL -- -"$pid" 2> /dev/null || true
                 fi
                 if [ -n "${TUIST_NOTE-}" ]; then printf '\n%s\n' "$TUIST_NOTE" >> "$d/stderr"; mark; fi
                 exit 0
                 """

  # The feeder copies what `write_stdin/4` appends to `stdin` into the
  # command, and ends its stdin once `stdin_closed` exists and everything is
  # copied (at once when stdin is not attached).
  #
  # `launch.pl` forks a child that calls setsid and runs the command, and
  # returns once the child's exec closes a close-on-exec pipe: a macOS guest
  # kills the exec's process group as the exec returns, so the child must
  # have left it by then. It writes the child's pid, the session to kill.
  # With `launch_wait_ms` it then waits for the command's shell to exit, up
  # to that long: a timed sleep in a macOS guest overshoots by up to 150 ms,
  # so a short command's exit wakes the start instead of a poll noticing it.
  # The wait follows the shell, not file descriptors, so a daemon the
  # command leaves behind does not hold it.
  #
  # The script enters the command's working directory itself: the guest
  # agent refuses to start any process in a missing directory, which would
  # otherwise surface as a node failure instead of the caller's mistake.
  #
  # mise's shims come first, so a repository's pinned tools win; the macOS
  # image's preinstalled Tuist (`/opt/tuist/cli/bin`) comes last and serves a
  # repository that pins none (infra/runner-image/AGENTS.md).
  @start_script @dir <>
                  """

                  if [ -n "${TUIST_CWD-}" ]; then cd -- "$TUIST_CWD" 2> /dev/null || exit #{@invalid_cwd_exit_code}; fi
                  """ <>
                  ~S"""
                  set -eu
                  mkdir -p "$d"
                  printf 'export PATH="$HOME/.local/share/mise/shims:$PATH:/opt/tuist/cli/bin"\n%s' "$TUIST_COMMAND" > "$d/command"
                  : > "$d/stdout"
                  : > "$d/stderr"
                  : > "$d/stdin"
                  [ "$TUIST_STDIN" = 1 ] || : > "$d/stdin_closed"
                  cat > "$d/feed.pl" <<'FEED'
                  $SIG{PIPE} = 'IGNORE';
                  my $d = shift;
                  open(my $in, '<', "$d/stdin") or exit 0;
                  binmode $in; binmode STDOUT;
                  sub drain { while (my $n = sysread($in, my $buf, 65536)) { defined(syswrite(STDOUT, $buf)) or exit 0 } }
                  while (1) {
                    drain();
                    if (-e "$d/stdin_closed" || -e "$d/exit_code") { drain(); exit 0 }
                    select(undef, undef, undef, 0.1);
                  }
                  FEED
                  timeout_ms=${TUIST_TIMEOUT_MS-}
                  timeout_note=${TUIST_TIMEOUT_NOTE-}
                  unset TUIST_COMMAND TUIST_STDIN TUIST_CWD TUIST_TIMEOUT_MS TUIST_TIMEOUT_NOTE
                  # Everything started below inherits the pipe, empty once the
                  # command has read it, and never the variable.
                  if [ -n "${TUIST_COMMAND_SECRETS+x}" ]; then
                    exec 3< <(printf '%s' "$TUIST_COMMAND_SECRETS")
                    unset TUIST_COMMAND_SECRETS
                  fi
                  # Both clients append progress here (`read/3` returns the last line).
                  : "${STRUO_PROGRESS:=$d/struo-progress.jsonl}"
                  : "${ONCE_PROGRESS:=$d/struo-progress.jsonl}"
                  export STRUO_PROGRESS ONCE_PROGRESS
                  cat > "$d/launch.pl" <<'LAUNCH'
                  use POSIX ();
                  use Time::HiRes ();
                  my ($pid_file, $wait_ms) = splice(@ARGV, 0, 2);
                  pipe(my $r, my $w) or die "pipe: $!\n";
                  defined(my $pid = fork) or die "fork: $!\n";
                  if (!$pid) {
                    close $r;
                    my $fail = sub { syswrite($w, "$_[0]: $!"); POSIX::_exit(127) };
                    POSIX::setsid() or $fail->("setsid");
                    open(STDIN, '<', '/dev/null') && open(STDOUT, '>', '/dev/null') && open(STDERR, '>&', \*STDOUT) or $fail->("open");
                    exec(@ARGV) or $fail->("exec");
                  }
                  close $w;
                  # Close-on-exec closes the pipe once the child runs the program.
                  if (sysread($r, my $error, 4096)) { waitpid($pid, 0); die "$error\n" }
                  open(my $out, '>', "$pid_file.tmp") or die "$pid_file: $!\n";
                  print $out "$pid\n";
                  close $out or die "$pid_file: $!\n";
                  rename("$pid_file.tmp", $pid_file) or die "$pid_file: $!\n";
                  exit 0 unless $wait_ms > 0;
                  eval {
                    local $SIG{ALRM} = sub { die "wait\n" };
                    Time::HiRes::alarm($wait_ms / 1000);
                    waitpid($pid, 0);
                    Time::HiRes::alarm(0);
                  };
                  exit 0;
                  LAUNCH
                  perl "$d/launch.pl" "$d/pid" "${launch_wait_ms:-0}" \
                    /bin/bash -c 'perl "$1/feed.pl" "$1" | /bin/bash -l "$1/command" > "$1/stdout" 2> "$1/stderr"; echo $? > "$1/exit_code.tmp"; mv "$1/exit_code.tmp" "$1/exit_code"' _ "$d" \
                    || { echo "the command did not start" >&2; exit 1; }
                  if [ -n "$timeout_ms" ]; then
                  cat > "$d/kill.sh" <<'KILL'
                  """ <>
                  @kill_script <>
                  ~S"""
                  KILL
                  cat > "$d/watch.pl" <<'WATCH'
                  use Time::HiRes qw(time sleep);
                  my ($d, $ms) = @ARGV;
                  my $end = time + $ms / 1000;
                  while (!-e "$d/exit_code") {
                    my $left = $end - time;
                    if ($left <= 0) { exec "/bin/bash", "$d/kill.sh" or exit 1 }
                    sleep($left < 1 ? $left : 1);
                  }
                  WATCH
                  # If the watchdog does not start, the server's watcher still
                  # kills the command, only later.
                  TUIST_REASON=timeout TUIST_NOTE="$timeout_note" \
                    perl "$d/launch.pl" "$d/watch_pid" 0 perl "$d/watch.pl" "$d" "$timeout_ms" || true
                  fi
                  """

  # Prints `<state> <exit code or -> <stdout size> <stderr size> <reason or ->
  # <progress or ->` on the first line, then the stdout chunk; the stderr chunk
  # goes to stderr. Progress is the base64 of the last line Struo appended to
  # the command's `STRUO_PROGRESS` file, its build or test run so far.
  # The exit code is checked before the sizes are taken, so a finished
  # command's last read holds all of its output.
  @read_script @dir <>
                 """

                 [ -d "$d" ] || exit #{@missing_exit_code}
                 """ <>
                 ~S"""
                 end=$(( $(date +%s) + TUIST_WAIT ))
                 polls=0
                 while :; do
                   state=running
                   if [ -e "$d/exit_code" ]; then
                     state=exited
                   elif ! kill -0 "$(cat "$d/pid" 2> /dev/null)" 2> /dev/null; then
                     if [ -e "$d/exit_code" ]; then
                       state=exited
                     # A kill in progress (the guest's timeout watchdog runs
                     # beside readers) ends the command; it is not lost.
                     elif [ -e "$d/killing" ] && [ ! -s "$d/killed" ]; then
                       :
                     else
                       state=lost
                     fi
                   fi
                   so=$(( $(wc -c < "$d/stdout") ))
                   se=$(( $(wc -c < "$d/stderr") ))
                   [ "$state" != running ] && break
                   # With TUIST_UNTIL_EXIT, only a full chunk ends the wait before the exit.
                   if [ "${TUIST_UNTIL_EXIT-}" = 1 ]; then
                     [ $(( so - TUIST_STDOUT_OFFSET )) -ge "$TUIST_CHUNK" ] || [ $(( se - TUIST_STDERR_OFFSET )) -ge "$TUIST_CHUNK" ] && break
                   else
                     [ "$so" -gt "$TUIST_STDOUT_OFFSET" ] || [ "$se" -gt "$TUIST_STDERR_OFFSET" ] && break
                   fi
                   [ "$(date +%s)" -ge "$end" ] && break
                   # Every 0.1 s for the first two seconds, so a short command's
                   # exit reaches the caller at once, then every 0.5 s.
                   polls=$((polls + 1))
                   if [ "$polls" -le 20 ]; then sleep 0.1; else sleep 0.5; fi
                 done
                 # Killing the session also kills the shell that writes exit_code.
                 [ "$state" = lost ] && [ -s "$d/killed" ] && state=exited
                 code=-
                 [ -e "$d/exit_code" ] && code=$(cat "$d/exit_code")
                 reason=-
                 [ -s "$d/killed" ] && reason=$(cat "$d/killed")
                 progress=-
                 progress_file="$d/struo-progress.jsonl"
                 [ -s "$progress_file" ] || progress_file="$d/once-progress.jsonl"
                 if [ -s "$progress_file" ]; then
                   progress=$(tail -n 1 "$progress_file" | head -c 8192 | base64 | tr -d '\n')
                   [ -n "$progress" ] || progress=-
                 fi
                 echo "$state $code $so $se $reason $progress"
                 n=$(( so - TUIST_STDOUT_OFFSET )); [ "$n" -gt "$TUIST_CHUNK" ] && n=$TUIST_CHUNK
                 [ "$n" -gt 0 ] && tail -c +$((TUIST_STDOUT_OFFSET + 1)) "$d/stdout" | head -c "$n"
                 n=$(( se - TUIST_STDERR_OFFSET )); [ "$n" -gt "$TUIST_CHUNK" ] && n=$TUIST_CHUNK
                 [ "$n" -gt 0 ] && tail -c +$((TUIST_STDERR_OFFSET + 1)) "$d/stderr" | head -c "$n" >&2
                 exit 0
                 """

  # With TUIST_STDIN_OFFSET, the bytes stdin had before this write, a write
  # sent again lands once: one whose bytes are already there succeeds without
  # appending them, and one that does not continue stdin fails. The lock
  # covers a second attempt arriving while the first still runs.
  @stdin_script @dir <>
                  """

                  [ -d "$d" ] || exit #{@missing_exit_code}
                  closed_code=#{@stdin_closed_exit_code}
                  offset_code=#{@stdin_offset_exit_code}
                  """ <>
                  ~S"""
                  perl -MMIME::Base64 -MFcntl=:flock -e '
                    my ($stdin, $closed, $exited, $closed_code, $offset_code) = @ARGV;
                    open(my $f, ">>", $stdin) or die "$!\n"; binmode $f; flock($f, LOCK_EX) or die "$!\n";
                    my $data = decode_base64(join "", map { $ENV{"TUIST_STDIN_DATA_$_"} } 0 .. $ENV{TUIST_STDIN_PARTS} - 1);
                    my $offset = $ENV{TUIST_STDIN_OFFSET} // "";
                    my $size = (stat $f)[7];
                    exit 0 if $offset ne "" && $size == $offset + length $data;
                    exit $closed_code if -e $closed || ($offset ne "" && -e $exited);
                    exit $offset_code if $offset ne "" && $size != $offset;
                    print $f $data; close $f or die "$!\n"' \
                    "$d/stdin" "$d/stdin_closed" "$d/exit_code" "$closed_code" "$offset_code" || exit $?
                  [ "$TUIST_STDIN_CLOSE" = 1 ] && : > "$d/stdin_closed"
                  exit 0
                  """

  # Signals the command's session (its pid is the group id), then kills
  # what is left after five seconds. The first reason recorded wins.
  def residency, do: @residency
  def max_stdin_bytes, do: @max_stdin_bytes

  @doc """
  Starts a command in the sandbox, resuming it first, and answers at once.

  Params: `:command` (a shell command, or the program when `:args` is given),
  `:args` (run `command` with these arguments and no shell interpretation),
  `:residency` (a residency the caller already holds on the sandbox, such
  as a thread's run, for the command to run under instead of the shared
  `commands` one; it outlives the command and its holder ends it),
  `:env`, `:cwd` (default the workspace), `:timeout_ms` (default one hour,
  pushed back to the new expiry whenever the sandbox is extended, see
  `Tuist.Sandboxes.extend/2`; at most six hours when given), `:stdin` (`true` to keep stdin open for `write_stdin/5`;
  otherwise the command reads an empty stdin), `:id` (a UUID the client
  chose, so that sending the request again answers the command it started
  instead of starting another), `:await_setup` (`false` to start without
  waiting for a Mac's repository setup, see `Tuist.Sandboxes.RepositoryBoot`)
  and `:started_by` (the API caller: in a
  member sandbox the command then also gets the Tuist environment and a
  credential no broader than the caller's cache access, see
  `Tuist.Sandboxes.CommandCredentials`; `:env` overrides it) and `:secrets`
  (variables only one step of the command needs, each value a single line:
  the command reads them once from file descriptor 3, as `NAME=value` lines.
  Unlike `:env`, which every process around the command keeps in its
  `/proc/<pid>/environ` until it ends, they are gone once read).

  While CI holds the sandbox's host, admission refuses the resume of a
  paused sandbox; a running one needs no grant. The start then tries again every second for up to
  #{div(@host_wait_ms, 1000)} seconds before it answers the refusal, so the
  command starts as soon as the host frees instead of after the client's
  next retry.
  """
  def start(%Sandbox{} = sandbox, params) do
    with :ok <- background_allowed(sandbox, params),
         {:ok, script} <- script(params),
         {:ok, env} <- validate_env(Map.get(params, :env) || %{}),
         {:ok, secrets} <- validate_env(Map.get(params, :secrets) || %{}),
         env = Map.merge(env, secrets_env(params, secrets)),
         {:ok, id} <- command_id(Map.get(params, :id)) do
      started = System.monotonic_time(:millisecond)
      Process.put(@steps, [])
      Process.put(@db, {0, 0})

      # A request sent again with the same `id`, such as after a gateway
      # error hid the answer, gets the command the first one started.
      result =
        case id && step(:lookup, fn -> get(sandbox, id) end) do
          {:ok, command} ->
            {:ok, serialize(command)}

          _ ->
            deadline = System.monotonic_time(:millisecond) + @host_wait_ms
            start_admitted(sandbox, id || Ecto.UUID.generate(), params, script, env, deadline)
        end

      Process.delete(@db)
      log_slow_start(sandbox, started, Process.delete(@steps))
      result
    end
  end

  # Times one step of a start, for `log_slow_start/3`, with the time its
  # queries waited for a connection and spent in the database.
  defp step(name, fun) do
    started = System.monotonic_time(:millisecond)
    db_before = Process.get(@db, {0, 0})
    result = fun.()

    with steps when is_list(steps) <- Process.get(@steps) do
      {queue, query} = Process.get(@db, {0, 0})
      {queue_before, query_before} = db_before
      db = {ms(queue - queue_before), ms(query - query_before)}
      Process.put(@steps, [{name, System.monotonic_time(:millisecond) - started, db} | steps])
    end

    result
  end

  defp ms(native), do: System.convert_time_unit(native, :native, :millisecond)

  @doc false
  # Attached to `[:tuist, :repo, :query]` at boot. Queries run in the caller's
  # process, so a start being timed sums its own queries' times.
  def handle_query(_event, measurements, _metadata, _config) do
    with {queue, query} <- Process.get(@db) do
      Process.put(
        @db,
        {queue + (measurements[:queue_time] || 0),
         query + (measurements[:query_time] || 0) + (measurements[:decode_time] || 0)}
      )
    end

    :ok
  end

  def attach_query_timing do
    :telemetry.attach({__MODULE__, :query_timing}, [:tuist, :repo, :query], &__MODULE__.handle_query/4, nil)
  end

  # Slow starts showed up only as a total in the ingress logs (Sydney,
  # December 2026), with no way to tell a slow query from a slow Mac.
  defp log_slow_start(sandbox, started, steps) do
    duration_ms = System.monotonic_time(:millisecond) - started

    if duration_ms >= @slow_start_ms do
      steps = steps |> Enum.reverse() |> Enum.map_join(" ", &format_step/1)

      Logger.info("sandboxes: slow command start #{steps}",
        sandbox_id: sandbox.id,
        node: sandbox.node_name,
        duration_ms: duration_ms
      )
    end
  end

  # A step's queue and database time show only when it waited on either, so
  # a slow insert reads as pool wait, database time, or time outside both.
  defp format_step({name, ms, {0, 0}}), do: "#{name}_ms=#{ms}"
  defp format_step({name, ms, {queue, query}}), do: "#{name}_ms=#{ms} #{name}_queue_ms=#{queue} #{name}_db_ms=#{query}"

  defp host_poll_ms, do: :tuist |> Application.get_env(__MODULE__, []) |> Keyword.get(:host_poll_ms, @host_poll_ms)

  # A background command keeps nothing awake, so only a sandbox that sleeps
  # and wakes on its own, a persistent one, may run one: any other would
  # lose it to its lifetime. It has no timeout, which would kill the server
  # it runs.
  defp background_allowed(sandbox, %{background: true} = params) do
    cond do
      not sandbox.persistent -> {:error, :background_requires_persistent}
      Map.has_key?(params, :timeout_ms) or Map.has_key?(params, :residency) -> {:error, :invalid_parameters}
      true -> :ok
    end
  end

  defp background_allowed(_sandbox, _params), do: :ok

  defp background?(params), do: Map.get(params, :background) == true

  defp command_id(nil), do: {:ok, nil}

  defp command_id(id) do
    case Ecto.UUID.cast(id) do
      {:ok, uuid} -> {:ok, uuid}
      :error -> {:error, :invalid_command}
    end
  end

  defp start_admitted(sandbox, id, params, script, env, deadline) do
    case start_new(sandbox, id, params, script, env) do
      {:error, reason} = error ->
        poll_ms = host_poll_ms()

        if host_busy?(reason) and System.monotonic_time(:millisecond) + poll_ms < deadline do
          Process.sleep(poll_ms)

          case Sandboxes.get_sandbox_by_id(sandbox.id) do
            %Sandbox{} = fresh -> start_admitted(fresh, id, params, script, env, deadline)
            nil -> {:error, :not_found}
          end
        else
          error
        end

      result ->
        result
    end
  end

  # `{:host_busy, why}` is a resume its own Mac refused; a replaced Mac
  # never takes it back, and an archived image a Mac is pulling or has no
  # room for, or a restore held after one failed, takes 10 minutes or more,
  # so polling for it only repeats the restore.
  defp host_busy?(:no_capacity), do: true

  defp host_busy?({:host_busy, why}),
    do: why not in [:replaced, :archived_image_pulling, :archived_image_room, :archive_restore_failed]

  defp host_busy?(_reason), do: false

  defp start_new(sandbox, id, params, script, env) do
    with {:ok, running} <- step(:ensure_running, fn -> Sandboxes.ensure_running(sandbox) end) do
      timeout_ms = params |> Map.get(:timeout_ms, @default_timeout_ms) |> max(1) |> min(@max_timeout_ms)
      step(:prune, fn -> prune_finished(running) end)

      case start_on(running, id, params, script, env, timeout_ms) do
        # The pause can also land on the row first, such as a new Mac's idle
        # pause, scheduled with no grace, between its create and this start.
        {:error, reason} = error ->
          if reason == {:invalid_state, :paused} or Sandboxes.interrupted_by_pause?(reason),
            do: start_after_pause(running, id, params, script, env, timeout_ms),
            else: error

        result ->
          result
      end
    end
  end

  # An idle sandbox's pause can reach the node before the row says paused, or
  # the pause's caller can die before recording it. Like `Sandboxes.exec/3`,
  # wait for it and start on the resumed sandbox.
  defp start_after_pause(running, id, params, script, env, timeout_ms) do
    with {:ok, resumed} <- Sandboxes.await_pause(running),
         do: start_on(resumed, id, params, script, env, timeout_ms)
  end

  defp start_on(sandbox, id, params, script, env, timeout_ms) do
    # The row exists before the sandbox is held, so a command finishing
    # concurrently sees it and keeps the residency.
    %SandboxCommand{
      id: id,
      sandbox_id: sandbox.id,
      account_id: sandbox.account_id,
      command: script,
      cwd: Map.get(params, :cwd),
      stdin: Map.get(params, :stdin) == true,
      track_activation: Map.get(params, :track_activation) == true,
      default_timeout: is_nil(Map.get(params, :timeout_ms)) and not background?(params),
      background: background?(params),
      deadline_at:
        if(background?(params),
          do: @no_deadline,
          else: DateTime.add(DateTime.utc_now(:second), div(timeout_ms, 1000) + 1)
        )
    }
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.unique_constraint(:id, name: :sandbox_commands_pkey)
    |> then(&step(:insert, fn -> Repo.insert(&1) end))
    |> case do
      {:ok, command} ->
        launch_started(sandbox, command, env, params)

      # A start with the same id raced this one past `get/2`: answer with
      # its command, as a start sent again does. An id another sandbox's
      # command holds is refused.
      {:error, _changeset} ->
        case get(sandbox, id) do
          {:ok, command} -> {:ok, serialize(command)}
          {:error, :not_found} -> {:error, :command_id_taken}
        end
    end
  end

  defp launch_started(sandbox, command, env, params) do
    case hold_and_launch(sandbox, command, env, params) do
      {:ok, held, read} ->
        # A command the start's own read saw end needs no watcher, nor does
        # a background one: it has no deadline, and the watcher records a
        # command of a sleeping sandbox as lost, while its process resumes
        # with the sandbox. Reading it records how it ended.
        if not command.background and (is_nil(read) or read.status == :running) do
          {:ok, _job} =
            %{
              sandbox_id: held.id,
              command_id: command.id,
              deadline_ms: DateTime.to_unix(command.deadline_at, :millisecond)
            }
            |> CommandWatchWorker.new(schedule_in: 15)
            |> then(&step(:watch, fn -> Oban.insert(&1) end))
        end

        step(:record, fn -> with_read(held, command, read) end)

      {:error, reason} ->
        # A delete of the sandbox that made the start fail may have removed
        # the command with it (StaleEntryError, production, 2026-12-24).
        Repo.delete_all(from(c in SandboxCommand, where: c.id == ^command.id and c.sandbox_id == ^sandbox.id))
        # A start that failed does not begin a session, but it leaves one
        # that was already leased alone.
        release_if_idle(sandbox, lease: sandbox.residency_work_id == @residency)
        {:error, reason}
    end
  end

  # Without the residency the sandbox sleeps around the command; without the
  # credential no token outlives the commands that exchange it, since a
  # background command never ends on its own.
  defp hold_and_launch(sandbox, %SandboxCommand{background: true} = command, env, params) do
    with {:ok, read} <-
           launch(sandbox, command, Map.merge(env, deadline_env(params)), false, inline_wait(params), nil),
         do: {:ok, sandbox, read}
  end

  defp hold_and_launch(sandbox, command, env, params) do
    residency = Map.get(params, :residency) || @residency

    # A host whose hello sets `exec_holds` takes the hold with the exec,
    # which saves a round trip to the Mac.
    with {:ok, held} <- step(:residency, fn -> Sandboxes.begin_shared_residency(sandbox, residency) end),
         exec_hold = if(Sandboxes.exec_holds?(held), do: residency),
         :ok <- if(exec_hold, do: :ok, else: step(:hold, fn -> Sandboxes.hold_host_residency(held, residency) end)),
         command_env = step(:credentials, fn -> tuist_env(held, command, params) end),
         {:ok, read} <-
           launch(
             held,
             command,
             command_env |> Map.merge(env) |> Map.merge(deadline_env(params)),
             await_setup?(held, command, params),
             inline_wait(params),
             exec_hold
           ) do
      {:ok, held, read}
    end
  end

  # `:wait_seconds` makes the start's own exec read the command until it ends,
  # so a short command costs one guest call instead of a start and a read:
  # each is a round trip from the server to the node and an exec in the guest.
  defp inline_wait(%{wait_seconds: wait}) when is_integer(wait) and wait > 0, do: min(wait, @max_collect_seconds)
  defp inline_wait(_params), do: nil

  defp with_read(_sandbox, command, nil), do: {:ok, serialize(command)}

  defp with_read(sandbox, command, read) do
    with %SandboxCommand{} = updated <- record(sandbox, command, read.status, read.exit_code) do
      {:ok, Map.merge(serialize(updated), Map.drop(read, [:status, :exit_code]))}
    end
  end

  # A timeout the caller gave is also enforced in the guest: a watchdog in a
  # session of its own runs the kill script at the deadline, since
  # `CommandWatchWorker` checks only every 15 seconds and let a 1.5 s
  # timeout run 12 s and exit 0 (staging, December 2026). A command without
  # one is left to the watcher: `Sandboxes.extend/2` moves its deadline,
  # which a guest deadline would not follow. Always set, so a caller's own
  # variables of these names never arm a watchdog.
  defp deadline_env(%{timeout_ms: timeout_ms}) when is_integer(timeout_ms) do
    %{
      "TUIST_TIMEOUT_MS" => timeout_ms |> max(1) |> min(@max_timeout_ms) |> Integer.to_string(),
      "TUIST_TIMEOUT_NOTE" => CommandWatchWorker.timeout_note()
    }
  end

  defp deadline_env(_params), do: %{"TUIST_TIMEOUT_MS" => "", "TUIST_TIMEOUT_NOTE" => ""}

  # Minted at each launch, on the node the sandbox runs on now, so a command
  # never gets a stale credential or another site's cache. The caller's own
  # variables win.
  defp tuist_env(sandbox, command, %{started_by: subject}), do: CommandCredentials.env(subject, sandbox, command)
  defp tuist_env(_sandbox, _command, _params), do: %{}

  # A Mac's commands wait for its repository setup and run its `boot` first
  # (`Tuist.Sandboxes.RepositoryBoot`), except the setup command itself,
  # which has the sandbox's ID, and the ones started with `await_setup:
  # false`.
  defp await_setup?(%Sandbox{platform: :darwin, id: id}, %SandboxCommand{id: command_id}, params),
    do: command_id != id and Map.get(params, :await_setup) != false

  defp await_setup?(_sandbox, _command, _params), do: false

  defp launch(sandbox, command, env, await_setup?, wait, exec_hold) do
    script = if await_setup?, do: RepositoryBoot.wait_script(sandbox) <> command.command, else: command.command

    {guest_script, timeout_ms} = guest_script(wait)

    exec_opts = [
      env:
        Map.merge(env, %{
          "TUIST_COMMAND_ID" => command.id,
          "TUIST_COMMAND" => script,
          "TUIST_CWD" => command.cwd || "",
          "TUIST_STDIN" => if(command.stdin, do: "1", else: "0")
        }),
      timeout_ms: timeout_ms,
      raw_output: wait != nil,
      hold: exec_hold
    ]

    case step(:exec, fn -> Sandboxes.exec_running(sandbox, ["/bin/bash", "-c", guest_script], exec_opts) end) do
      {:ok, %{exit_code: 0}} when is_nil(wait) -> {:ok, nil}
      # The command started either way; a read that fails leaves its output to `GET .../logs`.
      {:ok, %{exit_code: 0} = result} -> {:ok, with_ok(parse(result, 0, 0))}
      {:ok, %{exit_code: @invalid_cwd_exit_code}} -> {:error, {:invalid_cwd, command.cwd}}
      {:ok, %{stderr: stderr}} -> {:error, String.trim("could not start the command: " <> stderr)}
      {:error, reason} -> {:error, reason}
    end
  end

  # With a wait, the start's exec reads the command after launching it. The
  # read's settings are plain shell variables, not the exec's environment, so
  # the detached command does not inherit them.
  defp guest_script(nil), do: {@start_script, 30_000}

  defp guest_script(wait) do
    {"launch_wait_ms=#{@launch_wait_ms}\n" <>
       @start_script <>
       """
       set +eu
       TUIST_WAIT=#{wait} TUIST_STDOUT_OFFSET=0 TUIST_STDERR_OFFSET=0 TUIST_CHUNK=#{@chunk_bytes} TUIST_UNTIL_EXIT=1
       """ <> @read_script, 30_000 + wait * 1000}
  end

  defp with_ok({:ok, read}), do: read
  defp with_ok(_error), do: nil

  defp script(%{command: command} = params) when is_binary(command) and command != "" do
    case Map.get(params, :args) do
      nil ->
        {:ok, command}

      args when is_list(args) ->
        if(Enum.all?(args, &is_binary/1),
          do: {:ok, "exec " <> Enum.map_join([command | args], " ", &shell_quote/1)},
          else: {:error, :invalid_command}
        )

      _ ->
        {:error, :invalid_command}
    end
  end

  defp script(_params), do: {:error, :invalid_command}

  defp shell_quote(value), do: "'" <> String.replace(value, "'", ~S('\'')) <> "'"

  defp validate_env(env) when is_map(env) do
    if Enum.all?(env, fn {key, value} -> is_binary(key) and is_binary(value) and Regex.match?(@env_name, key) end),
      do: {:ok, env},
      else: {:error, :invalid_command}
  end

  defp validate_env(_env), do: {:error, :invalid_command}

  defp secrets_env(%{secrets: _secrets}, secrets),
    do: %{"TUIST_COMMAND_SECRETS" => Enum.map_join(secrets, fn {name, value} -> "#{name}=#{value}\n" end)}

  defp secrets_env(_params, _secrets), do: %{}

  @doc """
  The sandbox's commands, newest first.
  """
  def list(%Sandbox{id: sandbox_id}) do
    from(c in SandboxCommand, where: c.sandbox_id == ^sandbox_id, order_by: [desc: c.inserted_at], limit: @list_limit)
    |> Repo.all()
    |> Enum.map(&serialize/1)
  end

  @doc """
  Reads the command's state and the output past the given byte offsets,
  waiting up to `:wait_seconds` (default 0, at most #{@max_wait_seconds}) for
  new output or the exit. Each stream returns at most `:max_bytes` (default
  and at most #{@chunk_bytes}) bytes, cut at a UTF-8 boundary; `*_offset` in
  the answer is where the next read starts, and `*_size` how much the stream
  holds. The first read that sees the command gone records how it ended.
  """
  def read(%Sandbox{} = sandbox, id, opts \\ []) do
    wait = opts |> Keyword.get(:wait_seconds, 0) |> max(0) |> min(@max_wait_seconds)
    stdout_offset = max(Keyword.get(opts, :stdout_offset, 0), 0)
    stderr_offset = max(Keyword.get(opts, :stderr_offset, 0), 0)

    env = %{
      "TUIST_COMMAND_ID" => id,
      "TUIST_WAIT" => Integer.to_string(wait),
      "TUIST_STDOUT_OFFSET" => Integer.to_string(stdout_offset),
      "TUIST_STDERR_OFFSET" => Integer.to_string(stderr_offset),
      "TUIST_CHUNK" =>
        opts |> Keyword.get(:max_bytes, @chunk_bytes) |> max(0) |> min(@chunk_bytes) |> Integer.to_string(),
      "TUIST_UNTIL_EXIT" => if(Keyword.get(opts, :until_exit), do: "1", else: "0")
    }

    with {:ok, command} <- get(sandbox, id) do
      # A log stream holds the sandbox it loaded when it started, which may
      # have expired and paused since (canary, 2026-12-10).
      sandbox = Sandboxes.get_sandbox_by_id(sandbox.id) || sandbox

      if expired_and_ended?(sandbox, command),
        do: {:ok, Map.merge(serialize(command), empty_read(stdout_offset, stderr_offset))},
        else: read_guest(sandbox, command, env, wait, stdout_offset, stderr_offset)
    end
  end

  # Reading a command that ended in a sandbox whose lifetime ended would
  # resume the sandbox, and with it a new lifetime, only to read output.
  defp expired_and_ended?(%Sandbox{state: state, expires_at: %DateTime{} = at}, %SandboxCommand{status: status}),
    do: state != :running and status != :running and not DateTime.after?(at, DateTime.utc_now())

  defp expired_and_ended?(_sandbox, _command), do: false

  defp read_guest(sandbox, command, env, wait, stdout_offset, stderr_offset) do
    exec_opts = [env: env, timeout_ms: wait * 1000 + 30_000, raw_output: true]

    case Sandboxes.exec(sandbox, ["/bin/bash", "-c", @read_script], exec_opts) do
      {:ok, result} ->
        case parse(result, stdout_offset, stderr_offset) do
          {:ok, read} ->
            with_read(sandbox, command, read)

          {:error, :not_found} ->
            # The guest lost the directory, such as a sandbox created again.
            with_read(
              sandbox,
              command,
              Map.merge(empty_read(stdout_offset, stderr_offset), %{status: :lost, exit_code: nil})
            )

          {:error, reason} ->
            {:error, reason}
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Reads the command's output from the start until it ends, for up to
  `wait_seconds` (at most #{@max_collect_seconds}) and #{@chunk_bytes} bytes
  per stream, so a short command's start answers with all of it: from New
  Zealand a second request cost about 0.3 s. The answer is `read/3`'s, with
  the output joined; when `complete` is false the caller streams the rest
  from the offsets.
  """
  def collect(%Sandbox{} = sandbox, id, wait_seconds) do
    deadline = System.monotonic_time(:millisecond) + min(max(wait_seconds, 0), @max_collect_seconds) * 1000
    collect(sandbox, id, deadline, {"", ""}, {0, 0})
  end

  defp collect(sandbox, id, deadline, {out, err}, {stdout_offset, stderr_offset}) do
    left = deadline - System.monotonic_time(:millisecond)

    with {:ok, read} <-
           read(sandbox, id,
             stdout_offset: stdout_offset,
             stderr_offset: stderr_offset,
             wait_seconds: max(div(left + 999, 1000), 1),
             # One guest read for a short command that prints, instead of one
             # for its output and another for its exit: each costs 0.1 s or more.
             until_exit: true
           ) do
      read = %{read | stdout: out <> read.stdout, stderr: err <> read.stderr}
      full? = byte_size(read.stdout) >= @chunk_bytes or byte_size(read.stderr) >= @chunk_bytes

      # A read answers as soon as output arrives, which can be before the exit.
      if read.complete or full? or System.monotonic_time(:millisecond) >= deadline,
        do: {:ok, read},
        else: collect(sandbox, id, deadline, {read.stdout, read.stderr}, {read.stdout_offset, read.stderr_offset})
    end
  end

  # Offsets past any output make `read/3` wait for the exit alone.
  @past_end 1 <<< 62

  @doc """
  The command's state, waiting up to `wait_seconds` (at most #{@max_wait_seconds})
  for it to end.
  """
  def wait(%Sandbox{} = sandbox, id, wait_seconds) do
    with {:ok, read} <- read(sandbox, id, wait_seconds: wait_seconds, stdout_offset: @past_end, stderr_offset: @past_end) do
      {:ok, Map.take(read, [:id, :command, :cwd, :stdin, :status, :exit_code, :deadline_at, :finished_at, :started_at])}
    end
  end

  defp empty_read(stdout_offset, stderr_offset),
    do: %{
      stdout: "",
      stderr: "",
      stdout_offset: stdout_offset,
      stderr_offset: stderr_offset,
      stdout_size: stdout_offset,
      stderr_size: stderr_offset,
      complete: true
    }

  @doc """
  Appends `data` to the command's stdin and, with `close`, ends it. With
  `offset`, the number of bytes written to stdin before this write, sending
  the same write again appends it only once.
  """
  def write_stdin(%Sandbox{} = sandbox, id, data, close?, offset \\ nil) when is_binary(data) do
    with {:ok, command} <- get(sandbox, id),
         :ok <- writable(command, data, offset) do
      env = stdin_env(command, data, close?, offset)

      case Sandboxes.exec(sandbox, ["/bin/bash", "-c", @stdin_script], env: env, timeout_ms: 30_000) do
        {:ok, %{exit_code: 0}} -> {:ok, serialize(command)}
        {:ok, %{exit_code: @missing_exit_code}} -> {:error, :not_found}
        {:ok, %{exit_code: @stdin_closed_exit_code}} -> {:error, :stdin_closed}
        {:ok, %{exit_code: @stdin_offset_exit_code}} -> {:error, :stdin_offset_mismatch}
        {:ok, %{stderr: stderr}} -> {:error, "could not write to stdin: " <> String.trim(stderr)}
        {:error, reason} -> {:error, reason}
      end
    end
  end

  defp stdin_env(command, data, close?, offset) do
    encoded = Base.encode64(data)

    parts =
      for at <- 0..(byte_size(encoded) - 1)//@stdin_env_part_bytes do
        binary_part(encoded, at, min(@stdin_env_part_bytes, byte_size(encoded) - at))
      end

    parts
    |> Enum.with_index(fn part, index -> {"TUIST_STDIN_DATA_#{index}", part} end)
    |> Map.new()
    |> Map.merge(%{
      "TUIST_COMMAND_ID" => command.id,
      "TUIST_STDIN_PARTS" => Integer.to_string(length(parts)),
      "TUIST_STDIN_CLOSE" => if(close?, do: "1", else: "0"),
      "TUIST_STDIN_OFFSET" => if(offset, do: Integer.to_string(offset), else: "")
    })
  end

  defp writable(%SandboxCommand{stdin: false}, _data, _offset), do: {:error, :stdin_not_attached}
  # A write with an offset may be one that reached the command before it
  # ended, so the guest, which knows what stdin holds, answers it.
  defp writable(%SandboxCommand{status: status}, _data, nil) when status != :running, do: {:error, :stdin_closed}
  defp writable(_command, data, _offset) when byte_size(data) > @max_stdin_bytes, do: {:error, :invalid_command}
  defp writable(_command, _data, _offset), do: :ok

  @doc """
  Stops the command (SIGTERM to its session, SIGKILL after five seconds) and
  answers its state.
  """
  def cancel(%Sandbox{} = sandbox, id) do
    with {:ok, command} <- get(sandbox, id) do
      case kill(sandbox, command.id, "cancelled", &Sandboxes.exec/3) do
        result when result in [:ok, {:error, :not_found}] -> wait(sandbox, command.id, 0)
        error -> error
      end
    end
  end

  @doc """
  Cancels every command running in a sandbox whose lifetime ended, without
  resuming it, leaving `note` at the end of each one's stderr, and records
  them `cancelled`. Leaves the residency to the pause that follows.
  """
  # Background commands are spared: only persistent sandboxes run them, which
  # never expire, and the 24-hour run cap pauses the sandbox, which the
  # process survives.
  def cancel_expired(%Sandbox{} = sandbox, note) do
    from(c in SandboxCommand, where: c.sandbox_id == ^sandbox.id)
    |> holding()
    |> Repo.all()
    |> Enum.each(fn command ->
      _ = kill(sandbox, command.id, "cancelled", &Sandboxes.exec_running/3, note)

      now = DateTime.utc_now(:second)

      # A watcher may have already recorded the exit while cancellation ran.
      Repo.update_all(running_command(sandbox, command),
        set: [status: :cancelled, finished_at: now, updated_at: now]
      )
    end)
  end

  @doc false
  def kill(sandbox, id, reason, exec \\ &Sandboxes.exec_running/3, note \\ nil) do
    env = %{"TUIST_COMMAND_ID" => id, "TUIST_REASON" => reason}
    env = if note, do: Map.put(env, "TUIST_NOTE", note), else: env

    case exec.(sandbox, ["/bin/bash", "-c", @kill_script], env: env, timeout_ms: 30_000) do
      {:ok, %{exit_code: 0}} -> :ok
      {:ok, %{exit_code: @missing_exit_code}} -> {:error, :not_found}
      {:ok, %{stderr: stderr}} -> {:error, "could not stop the command: " <> String.trim(stderr)}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc false
  # The guest's view of a command without waking the sandbox, for the watcher.
  def probe(sandbox, id) do
    env = %{
      "TUIST_COMMAND_ID" => id,
      "TUIST_WAIT" => "0",
      "TUIST_STDOUT_OFFSET" => "0",
      "TUIST_STDERR_OFFSET" => "0",
      "TUIST_CHUNK" => "0"
    }

    with {:ok, result} <-
           Sandboxes.exec_running(sandbox, ["/bin/bash", "-c", @read_script],
             env: env,
             timeout_ms: 30_000,
             raw_output: true
           ),
         {:ok, read} <- parse(result, 0, 0) do
      {:ok, read.status, read.exit_code}
    end
  end

  @doc """
  Records how a running command ended (a finished one keeps its outcome) and
  gives the sandbox back once no command runs.
  """
  def record(sandbox, %SandboxCommand{status: :running} = command, status, exit_code) when status != :running do
    now = DateTime.utc_now(:second)

    query = select(running_command(sandbox, command), [c], c)

    # The watcher and a reader can both see the same exit with a stale running row.
    case Repo.update_all(query, set: [status: status, exit_code: exit_code, finished_at: now, updated_at: now]) do
      {1, [updated]} ->
        after_record(sandbox, fn -> activate_and_release(sandbox, updated) end)
        updated

      {0, []} ->
        with {:ok, current} <- get(sandbox, command.id), do: current
    end
  end

  def record(_sandbox, command, _status, _exit_code), do: command

  defp running_command(sandbox, command) do
    from(c in SandboxCommand, where: c.id == ^command.id and c.sandbox_id == ^sandbox.id and c.status == :running)
  end

  # A Mac's release only renews the session's lease, which nothing reading
  # the command waits for, so it runs after the reply: under database load
  # it took up to 0.5 s of a start's time (Sydney, December 2026). A Linux
  # release ends the residency, which a caller's next request can see.
  defp after_record(%Sandbox{platform: :darwin}, fun) do
    {:ok, _pid} = Tasks.run_async(fun, Tuist.Sandboxes.Tasks)
    :ok
  end

  defp after_record(_sandbox, fun), do: fun.()

  defp activate_and_release(sandbox, %SandboxCommand{} = command) do
    if command.track_activation and command.status == :exited and command.exit_code == 0 do
      step(:activation, fn -> record_api_success(sandbox) end)
    end

    step(:release, fn -> release_if_idle(sandbox) end)
  end

  @doc "Records a successful explicit API execution on a plain sandbox."
  def record_api_success(%Sandbox{} = sandbox) do
    if Sandboxes.member_sandbox?(sandbox), do: Events.record(sandbox, "api_command_succeeded"), else: :ok
  end

  @doc """
  Ends the shared residency, and releases the macOS host hold, once none of
  the sandbox's commands runs; on macOS it leases the sandbox to the
  session instead (`lease: false` ends it there too). The check and the
  release happen under the sandbox row's lock. `start/2` inserts its
  running row before it holds the sandbox, so a release either sees that
  row and keeps the residency, or ends it first and the start takes it
  again.
  """
  def release_if_idle(%Sandbox{id: sandbox_id}, opts \\ []) do
    lease? = Keyword.get(opts, :lease, true)

    sandbox_id
    |> when_idle(fn
      %Sandbox{platform: :darwin} = sandbox when lease? -> {:lease, sandbox}
      sandbox -> end_commands_residency(sandbox)
    end)
    |> after_idle()
  end

  @doc """
  Leases a macOS sandbox the account API just created or resumed to the
  session, as its commands do, so the agent's first command after it does
  not wait to resume it. Linux sandboxes are answered as they are.
  """
  def keep(%Sandbox{platform: :darwin} = sandbox) do
    with {:ok, held} <- Sandboxes.prepare_shared_residency(sandbox, @residency) do
      lease(held)
      {:ok, held}
    end
  end

  def keep(%Sandbox{} = sandbox), do: {:ok, sandbox}

  @doc """
  Ends the session's lease once the sandbox has been idle for its length,
  which lets the sandbox pause. A command running, newer activity or
  another residency keeps it; activity moves the check to when the lease
  would end after it.
  """
  def end_lease(sandbox_id) do
    sandbox_id
    |> when_idle(fn sandbox ->
      if DateTime.after?(lease_ends_at(sandbox), DateTime.utc_now()),
        do: {:later, sandbox},
        else: end_commands_residency(sandbox)
    end)
    |> after_idle()
  end

  # Runs `fun` under the sandbox row's lock when the commands residency
  # holds the sandbox and none of its commands runs.
  defp when_idle(sandbox_id, fun) do
    {:ok, outcome} =
      Repo.transaction(fn ->
        sandbox = Repo.one(from(s in Sandbox, where: s.id == ^sandbox_id, lock: "FOR UPDATE"))
        running = Repo.exists?(holding(from(c in SandboxCommand, where: c.sandbox_id == ^sandbox_id)))
        if match?(%Sandbox{residency_work_id: @residency}, sandbox) and not running, do: fun.(sandbox)
      end)

    outcome
  end

  defp end_commands_residency(%Sandbox{} = sandbox) do
    {:ok, _} = ensure_ended(Sandboxes.end_residency(sandbox.id, @residency))
    {:released, sandbox}
  end

  defp after_idle({:lease, sandbox}), do: lease(sandbox)
  defp after_idle({:later, sandbox}), do: schedule_lease_end(sandbox, lease_ends_at(sandbox))

  # The lease's hold replaced the one that keeps a simulator Mac running, so
  # holding the Mac again ends the lease's.
  defp after_idle({:released, %Sandbox{node_name: node, simulator_host: true} = sandbox}) when is_binary(node),
    do: Simulators.hold_host(sandbox)

  defp after_idle({:released, %Sandbox{node_name: node} = sandbox}) when is_binary(node) do
    _ = Sandboxes.release_host_residency(sandbox, @residency)
    :ok
  end

  defp after_idle(_outcome), do: :ok

  # The host hold runs a little past the lease, so it only ends on its own
  # when the server never ended the lease. A host that orders holds by their
  # issue time (`exec_holds`) gets it off the request path: arriving after
  # the next command's hold, it is dropped instead of putting an expiry on
  # that command's hold.
  defp lease(%Sandbox{} = sandbox) do
    hold_ms = (@lease_seconds + @host_hold_slack_seconds) * 1000

    if Sandboxes.exec_holds?(sandbox) do
      issued_at_ms = System.system_time(:millisecond)
      Tasks.run_async(fn -> Sandboxes.hold_host_residency(sandbox, @residency, hold_ms, issued_at_ms) end)
    else
      _ = Sandboxes.hold_host_residency(sandbox, @residency, hold_ms)
    end

    schedule_lease_end(sandbox, DateTime.add(DateTime.utc_now(), @lease_seconds))
  end

  defp lease_ends_at(%Sandbox{last_active_at: %DateTime{} = at}), do: DateTime.add(at, @lease_seconds)
  defp lease_ends_at(%Sandbox{}), do: DateTime.utc_now()

  defp schedule_lease_end(%Sandbox{id: id}, at) do
    {:ok, _job} =
      %{sandbox_id: id}
      |> EndLeaseWorker.new(scheduled_at: at, replace: [scheduled: [:scheduled_at], available: [:scheduled_at]])
      |> Oban.insert()

    :ok
  end

  defp ensure_ended({:ok, sandbox}), do: {:ok, sandbox}
  defp ensure_ended(:ok), do: {:ok, nil}

  defp get(%Sandbox{id: sandbox_id}, id) do
    with {:ok, uuid} <- Ecto.UUID.cast(id),
         %SandboxCommand{} = command <- Repo.get_by(SandboxCommand, id: uuid, sandbox_id: sandbox_id) do
      {:ok, command}
    else
      _ -> {:error, :not_found}
    end
  end

  defp prune_finished(%Sandbox{id: sandbox_id}) do
    cutoff = DateTime.add(DateTime.utc_now(), -@finished_retention_days, :day)

    Repo.delete_all(
      from(c in SandboxCommand,
        where: c.sandbox_id == ^sandbox_id and c.status != :running and c.finished_at < ^cutoff
      )
    )
  end

  @doc """
  Narrows `query` to the running commands that hold their sandbox: every one
  but background commands, which keep it from neither the idle pause nor
  the residency's end.
  """
  def holding(query), do: from(c in query, where: c.status == :running and not c.background)

  # Released CLIs reject keys they don't know, so only a background command,
  # which only newer clients start, carries `background`.
  def serialize(%SandboxCommand{} = command) do
    command
    |> Map.take([:id, :command, :cwd, :stdin, :status, :exit_code, :deadline_at, :finished_at, :inserted_at])
    |> Map.update!(:status, &Atom.to_string/1)
    |> Map.put(:started_at, command.inserted_at)
    |> Map.delete(:inserted_at)
    |> then(&if(command.background, do: Map.put(&1, :background, true), else: &1))
  end

  defp parse(%{exit_code: @missing_exit_code}, _so, _se), do: {:error, :not_found}

  defp parse(%{exit_code: 0, stdout: stdout, stderr: stderr}, stdout_offset, stderr_offset) do
    with [header, out] <- String.split(stdout, "\n", parts: 2),
         [state, code, stdout_size, stderr_size, reason | progress] when length(progress) <= 1 <-
           String.split(header, " "),
         {stdout_size, ""} <- Integer.parse(stdout_size),
         {stderr_size, ""} <- Integer.parse(stderr_size) do
      {out, out_bytes} = utf8_prefix(out)
      {err, err_bytes} = utf8_prefix(stderr)

      {:ok,
       %{
         status: status(state, reason),
         exit_code: exit_code(code),
         stdout: out,
         stderr: err,
         stdout_offset: stdout_offset + out_bytes,
         stderr_offset: stderr_offset + err_bytes,
         stdout_size: stdout_size,
         stderr_size: stderr_size,
         progress: progress(progress),
         complete:
           state != "running" and stdout_offset + out_bytes >= stdout_size and
             stderr_offset + err_bytes >= stderr_size
       }}
    else
      _ -> {:error, "unexpected command state from the guest"}
    end
  end

  defp parse(%{stderr: stderr}, _so, _se), do: {:error, "could not read the command: " <> String.trim(stderr)}

  # The latest snapshot a Once run in the command reported, or nil. Guest
  # output: anything that is not a JSON object is ignored.
  defp progress([encoded]) when encoded != "-" do
    with {:ok, line} <- Base.decode64(encoded),
         {:ok, %{} = snapshot} <- JSON.decode(line) do
      snapshot
    else
      _ -> nil
    end
  end

  defp progress(_none), do: nil

  defp status("running", _reason), do: :running
  defp status("lost", _reason), do: :lost
  defp status("exited", "timeout"), do: :timed_out
  defp status("exited", "cancelled"), do: :cancelled
  defp status("exited", _reason), do: :exited

  defp exit_code("-"), do: nil

  defp exit_code(code) do
    case Integer.parse(code) do
      {value, _rest} -> value
      :error -> nil
    end
  end

  # A chunk can end inside a multi-byte character. Keep the longest valid
  # prefix that drops at most three trailing bytes, so the next read starts
  # on the character; output that is not UTF-8 at all is returned with
  # replacements and consumed whole.
  defp utf8_prefix(chunk) do
    size = byte_size(chunk)

    0..min(3, size)
    |> Enum.find_value(fn drop ->
      prefix = binary_part(chunk, 0, size - drop)
      if String.valid?(prefix), do: {prefix, size - drop}
    end)
    |> case do
      nil -> {String.replace_invalid(chunk), size}
      found -> found
    end
  end
end
