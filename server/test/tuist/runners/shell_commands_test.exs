defmodule Tuist.Runners.ShellCommandsTest do
  use TuistTestSupport.Cases.DataCase, async: true

  import Ecto.Query
  import TuistTestSupport.Fixtures.AccountsFixtures

  alias Tuist.Runners.InteractiveSession
  alias Tuist.Runners.InteractiveSessionConnection
  alias Tuist.Runners.InteractiveSessions
  alias Tuist.Runners.InteractiveShellBroker
  alias Tuist.Runners.ShellCommands

  @opts [timeout_ms: 10_000, max_output_bytes: 65_536]

  setup do
    account = account_fixture()

    job = %{
      account_id: account.id,
      workflow_job_id: System.unique_integer([:positive]),
      fleet_name: "linux-amd64",
      status: "running",
      pod_name: "tuist-linux-runner-#{System.unique_integer([:positive])}"
    }

    %{account: account, user: user_fixture(), job: job}
  end

  test "runs the script in the job's shell and returns its output and exit status", context do
    agent = start_agent(context.job)
    # Longer than one typed line, so the script goes up in several.
    long = String.duplicate("abcdefgh", 400)

    script = """
    printf '%s\\n' "it's \\$HOME"
    printf '%s' '#{long}' | wc -c | tr -d ' '
    printf '%s\\n' "a\\"b"
    echo oops >&2
    exit 3
    """

    assert {:ok, result} =
             ShellCommands.run(context.job, context.account, context.user, script, @opts)

    assert result == %{
             exit_status: 3,
             output: "it's $HOME\n3200\na\"b\noops\n",
             output_truncated: false,
             timed_out: false
           }

    session_id = Task.await(agent)
    refute InteractiveSessions.open?(session_id)
  end

  test "keeps the end of long output", context do
    agent = start_agent(context.job)

    assert {:ok, %{exit_status: 0, output_truncated: true, output: output}} =
             ShellCommands.run(
               context.job,
               context.account,
               context.user,
               "seq 1 20000",
               Keyword.put(@opts, :max_output_bytes, 12)
             )

    assert output == "19999\n20000\n"
    Task.await(agent)
  end

  test "interrupts a script that outlives its timeout", context do
    agent = start_agent(context.job)

    assert {:ok, %{timed_out: true, exit_status: nil}} =
             ShellCommands.run(
               context.job,
               context.account,
               context.user,
               "echo started; sleep 2",
               Keyword.put(@opts, :timeout_ms, 300)
             )

    session_id = Task.await(agent)
    refute InteractiveSessions.open?(session_id)
  end

  test "refuses while someone is attached to the job's shell", context do
    {:ok, session} = InteractiveSessions.request_shell(context.job, context.account, context.user)
    {:ok, _active} = InteractiveSessions.mark_active(session)

    assert {:error, :shell_in_use} =
             ShellCommands.run(context.job, context.account, context.user, "true", @opts)

    assert InteractiveSessions.open?(session.id)
  end

  test "waits out a closed terminal's reconnect grace, then replaces its session", context do
    stale = disconnected_session(context)
    agent = start_agent(context.job, after_id: stale.id)
    started_at = System.monotonic_time(:millisecond)

    assert {:ok, %{exit_status: 0, output: "ok\n"}} =
             ShellCommands.run(
               context.job,
               context.account,
               context.user,
               "echo ok",
               Keyword.put(@opts, :reconnect_grace_ms, 1500)
             )

    # Disconnect times are stored to the second, so up to a second of the
    # grace may have passed already.
    assert System.monotonic_time(:millisecond) - started_at >= 400
    assert Repo.get!(InteractiveSession, stale.id).close_reason == "superseded"
    Task.await(agent)
  end

  test "keeps the session of a person who reconnects within the grace", context do
    stale = disconnected_session(context)

    Task.start(fn ->
      Process.sleep(300)
      InteractiveSessions.mark_active(stale)
    end)

    assert {:error, :shell_in_use} =
             ShellCommands.run(
               context.job,
               context.account,
               context.user,
               "true",
               Keyword.put(@opts, :reconnect_grace_ms, 10_000)
             )

    assert InteractiveSessions.open?(stale.id)
  end

  # A terminal page that was attached and has just closed.
  defp disconnected_session(context) do
    {:ok, session} = InteractiveSessions.request_shell(context.job, context.account, context.user)
    {:ok, _active} = InteractiveSessions.mark_active(session)

    Repo.update_all(
      from(c in InteractiveSessionConnection, where: c.interactive_session_id == ^session.id),
      set: [disconnected_at: DateTime.truncate(DateTime.utc_now(), :second)]
    )

    session
  end

  # Plays `runner-shell-agent`: connects to the job's new session, echoes
  # what is typed as a terminal does, feeds it to a real bash and sends its
  # output back with the PTY's line endings, until the client disconnects.
  defp start_agent(job, opts \\ []) do
    Task.async(fn ->
      session = await_session(job, Keyword.get(opts, :after_id, 0))
      :ok = InteractiveShellBroker.subscribe_runner(session.id)
      {:ok, _ready} = InteractiveSessions.mark_shell_ready(session)
      :ok = InteractiveShellBroker.broadcast_to_client(session.id, :runner_connected)
      port = Port.open({:spawn_executable, "/bin/bash"}, [:binary, :stderr_to_stdout, :exit_status])
      agent_loop(session, port)
      session.id
    end)
  end

  defp await_session(job, after_id) do
    case InteractiveSessions.current_for_job(job.account_id, job.workflow_job_id, :shell) do
      %InteractiveSession{id: id} = session when id > after_id ->
        session

      _ ->
        Process.sleep(5)
        await_session(job, after_id)
    end
  end

  defp agent_loop(session, port) do
    receive do
      {:runner_shell, {:stdin, data}} ->
        stdout(session, data)
        Port.command(port, data)
        agent_loop(session, port)

      {^port, {:data, data}} ->
        stdout(session, data)
        agent_loop(session, port)

      {:runner_shell, :client_disconnected} ->
        Port.close(port)

      {:runner_shell, _other} ->
        agent_loop(session, port)
    after
      15_000 -> flunk("the client never disconnected")
    end
  end

  defp stdout(session, data) do
    InteractiveShellBroker.broadcast_to_client(session.id, {:stdout, String.replace(data, "\n", "\r\n")})
  end
end
