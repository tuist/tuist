defmodule Atlas.Orbit.Runs do
  @moduledoc """
  Durable, fenced assistant runs.

  A run is queued in the same transaction as the message that triggered it and
  executed by `Atlas.Orbit.Workers.RunThread`. Only a queued run
  can start, so duplicate or rescued jobs are no-ops.

  ## Attempts and fencing

  Each start of a run is an attempt identified by `resume_count`. Every write
  an attempt makes (tool cards, ratchet, reply, checkpoint, final status) runs
  through `with_attempt/3`, which locks the thread and then the run, the
  order used everywhere, and refuses to write unless the run is still `running`
  under the same attempt. Heartbeats are a single conditional update on that
  attempt. A superseded worker therefore cannot write into its successor,
  finish it, or checkpoint it.

  ## Surviving deploys and lost replicas

  On graceful shutdown the worker checkpoints its attempt: the run goes back to
  `queued` with the next attempt number and a resume job is enqueued for another
  replica. If a replica dies without shutting down, the sweeper finds the stale
  heartbeat, re-checks it under the locks, and does the same. After
  `@max_resumes` checkpoints a run is marked `interrupted`. A crash of the run
  itself (not a shutdown) fails the run with a notice instead of looping. Human
  messages are never lost: they live in the thread log, and any addressed
  after a run's trigger start a follow-up run.

  Resumption restores the latest per-turn Condukt snapshot recorded for the run
  (`Atlas.Orbit.Checkpoints`): the exact protocol messages handed to the
  model at the start of its last turn, including the triggering request and the
  results of tools that completed in earlier turns. The model call that was in
  flight, and any tool calls it requested, are made again. That is safe because
  every thread tool is read-only; write actions will be approval items
  that never execute automatically. When no snapshot exists (the attempt stopped
  before its first model call) or it cannot be decoded, the run restarts from
  the bounded thread transcript, which lists this run's completed tool
  calls with their bounded results. That is a restart with context, not an
  exact continuation.

  Runs prefer the acting person's connected AI accounts, with the explicitly
  configured `orbit` role as fallback. No other person's account or inference
  role is substituted.
  """

  import Ecto.Query

  alias Atlas.Agents.Sessions
  alias Atlas.Environments
  alias Atlas.Environments.Commands
  alias Atlas.Inference
  alias Atlas.LLMs.Runner
  alias Atlas.Orbit
  alias Atlas.Orbit.Access
  alias Atlas.Orbit.Agent
  alias Atlas.Orbit.Checkpoints
  alias Atlas.Orbit.Compactor
  alias Atlas.Orbit.Message
  alias Atlas.Orbit.ModelFence
  alias Atlas.Orbit.Rendering
  alias Atlas.Orbit.Reply
  alias Atlas.Orbit.Run
  alias Atlas.Orbit.Subagents
  alias Atlas.Orbit.Thread
  alias Atlas.Orbit.Tools
  alias Atlas.Orbit.Workers.RunThread
  alias Atlas.Push
  alias Atlas.Repo
  alias Atlas.Users
  alias Atlas.Users.User
  alias Condukt.Compactor.ToolResultPrune
  alias ReqLLM.Error.API.Timeout

  require Logger

  @heartbeat_interval :timer.seconds(5)
  # A lease lasts 60 seconds of database time after the last renewal. A worker
  # stops itself 45 seconds after starting its last successful renewal, so it
  # is gone before the lease can transfer to another replica.
  @stale_after_seconds 60
  @self_fence_after :timer.seconds(45)
  @max_duration :timer.minutes(4)
  @max_turns 8
  @max_tokens 2_048
  @reply_limit 16_000
  @max_resumes 3
  @transcript_messages 40

  def max_resumes, do: @max_resumes
  def stale_after_seconds, do: @stale_after_seconds

  ## Fencing

  @doc """
  Runs `fun.(thread, run)` holding the thread lock and then the run
  lock, only while the run is `running` under `attempt`. Returns `{:ok, value}`,
  `{:error, :stale}`, or `{:error, reason}` when `fun` rolls back.
  """
  def with_attempt(run_id, attempt, fun) when is_function(fun, 2) do
    case thread_id(run_id) do
      nil ->
        {:error, :stale}

      thread_id ->
        Repo.transaction(fn ->
          thread = Orbit.lock!(thread_id)
          run = lock_run!(run_id)

          if run.status == "running" and run.resume_count == attempt,
            do: fun.(thread, run),
            else: Repo.rollback(:stale)
        end)
    end
  end

  defp lock_run!(run_id), do: Repo.one!(from run in Run, where: run.id == ^run_id, lock: "FOR UPDATE")

  ## Execution

  @doc """
  Executes a queued run. `opts[:client_opts]` replaces the model client options
  in tests; production prefers the acting person's AI accounts.
  """
  def execute(run_id, opts \\ []) do
    case start(run_id) do
      {:ok, run} -> supervise(run, opts)
      :skip -> :ok
    end
  end

  defp start(run_id) do
    with thread_id when is_binary(thread_id) <- thread_id(run_id),
         {:ok, result} <- Repo.transaction(fn -> start_locked(thread_id, run_id) end) do
      case result do
        %Run{} = run ->
          Orbit.notify_changed(run.thread_id)
          {:ok, run}

        :finalized ->
          Orbit.notify_changed(thread_id)
          follow_up(thread_id)
          :skip

        :skip ->
          :skip
      end
    else
      _ -> :skip
    end
  end

  defp start_locked(thread_id, run_id) do
    thread = Orbit.lock!(thread_id)
    run = lock_run!(run_id)

    case startable(thread, run) do
      :ok ->
        mark_running!(run)

      :not_queued ->
        :skip

      :cancelled ->
        finalize!(run, "cancelled", nil, "Stopped before the assistant started.", thread)
        :finalized

      :access_changed ->
        finalize!(
          run,
          "cancelled",
          "access_changed",
          "Stopped because access to this thread changed.",
          thread
        )

        :finalized
    end
  end

  defp startable(thread, run) do
    acting_user = run.acting_user_id && Repo.get(User, run.acting_user_id)

    cond do
      run.status != "queued" -> :not_queued
      not is_nil(run.cancel_requested_at) -> :cancelled
      thread.status != "active" or not Access.can_read?(thread, acting_user) -> :access_changed
      not Commands.continuation_allowed?(thread, run.trigger_seq) -> :access_changed
      true -> :ok
    end
  end

  defp mark_running!(run) do
    binding_id =
      case Inference.fetch_atlas_role(:orbit) do
        {:ok, binding, _token} -> binding.id
        _ -> run.model_binding_id
      end

    run =
      run
      |> Ecto.Changeset.change(
        status: "running",
        activity: nil,
        started_at: run.started_at || DateTime.utc_now(),
        session_id: Condukt.SessionID.generate(),
        model_binding_id: binding_id
      )
      |> Repo.update!()

    Repo.update_all(
      from(r in Run, where: r.id == ^run.id, update: [set: [heartbeat_at: fragment("clock_timestamp()")]]),
      []
    )

    run
  end

  defp supervise(run, opts) do
    # The Oban job process traps exits so a deploy's shutdown signal reaches the
    # await loop as a message and the attempt can be checkpointed.
    # The run task is linked to this job process and the model session is linked
    # to the task, so if this worker dies for any reason its model and tool calls
    # die with it: no orphaned session keeps running beside a successor.
    Process.flag(:trap_exit, true)
    Orbit.subscribe_run(run.id)
    parent = self()
    task = Task.Supervisor.async(Atlas.TaskSupervisor, fn -> invoke(run, parent, opts) end)
    Process.send_after(self(), :heartbeat, Keyword.get(opts, :heartbeat_interval, @heartbeat_interval))
    deadline = Process.send_after(self(), :deadline, Keyword.get(opts, :max_duration, @max_duration))

    outcome =
      await(%{
        task: task,
        session: nil,
        run: run,
        timed_out: false,
        opts: opts,
        renewed_at: System.monotonic_time(:millisecond),
        model_processes: MapSet.new(),
        stopping: false
      })

    Process.cancel_timer(deadline)

    case outcome do
      :checkpoint -> checkpoint(run.id, run.resume_count)
      :stale -> :stale
      result -> complete(run.id, run.resume_count, result)
    end

    :ok
  end

  defp await(%{task: %Task{ref: ref}} = state) do
    receive do
      {^ref, result} ->
        Process.demonitor(ref, [:flush])
        if state.timed_out, do: {:error, :timeout}, else: result

      {:DOWN, ^ref, :process, _pid, reason} ->
        task_down(state, reason)

      {:EXIT, from, reason} ->
        exited(state, from, reason)

      {:orbit_session, pid} ->
        await(%{state | session: pid})

      {:thread_model_process, pid} ->
        await(%{state | model_processes: MapSet.put(state.model_processes, pid)})

      :heartbeat ->
        heartbeat_tick(state)

      :cancel ->
        await(stop_session(state))

      :deadline ->
        await(%{stop_session(state) | timed_out: true})
    end
  end

  # Atlas.TaskSupervisor starts after Oban, so during a deploy it shuts down
  # first while the repository and Oban are still available. The session is
  # linked to the run task, so a stop this worker initiated (cancel, deadline,
  # lost access) can also take the task down.
  defp task_down(state, reason) do
    cond do
      state.stopping and state.timed_out -> {:error, :timeout}
      state.stopping -> {:error, :stopped}
      shutdown?(reason) or reason == :killed -> checkpoint_after(stop_session(state))
      true -> crashed(stop_session(state))
    end
  end

  # Exits from processes this worker owns (the run task, the session, model
  # loops it killed) are expected. A shutdown from anywhere else is a deploy.
  defp exited(state, from, reason) do
    cond do
      owned?(state, from) -> await(state)
      shutdown?(reason) -> checkpoint_after(abandon(state))
      true -> await(state)
    end
  end

  defp heartbeat_tick(state) do
    attempted_at = System.monotonic_time(:millisecond)

    case renew(state, attempted_at) do
      :ok ->
        Process.send_after(self(), :heartbeat, Keyword.get(state.opts, :heartbeat_interval, @heartbeat_interval))
        await(%{state | renewed_at: attempted_at})

      :cancel ->
        await(stop_session(state))

      :stale ->
        abandon(state)
        :stale
    end
  end

  # Self-fencing: a worker that has not renewed within the fence window stops
  # without touching the database, before its lease can be taken over.
  defp renew(state, attempted_at) do
    if attempted_at - state.renewed_at > Keyword.get(state.opts, :self_fence_after, @self_fence_after),
      do: :stale,
      else: heartbeat(state.run)
  end

  defp shutdown?(reason), do: reason == :shutdown or match?({:shutdown, _}, reason)

  defp owned?(state, pid), do: pid in [state.task.pid, state.session] or MapSet.member?(state.model_processes, pid)

  # Renews this attempt's heartbeat. `:stale` means another attempt owns the
  # run; `:cancel` means it was cancelled or the acting user lost access.
  defp heartbeat(%Run{id: run_id, resume_count: attempt}) do
    {renewed, _} =
      Repo.update_all(
        from(run in Run,
          where: run.id == ^run_id and run.status == "running" and run.resume_count == ^attempt,
          update: [set: [heartbeat_at: fragment("clock_timestamp()")]]
        ),
        []
      )

    with 1 <- renewed,
         %Run{cancel_requested_at: nil} = run <- Repo.get(Run, run_id),
         %Thread{status: "active"} = thread <- Repo.get(Thread, run.thread_id),
         %User{} = acting_user <- run.acting_user_id && Repo.get(User, run.acting_user_id),
         true <- Access.can_read?(thread, acting_user) do
      :ok
    else
      0 ->
        :stale

      _ ->
        Repo.update_all(from(run in Run, where: run.id == ^run_id and is_nil(run.cancel_requested_at)),
          set: [cancel_requested_at: DateTime.utc_now()]
        )

        :cancel
    end
  end

  # Kills the model loop and the session. Condukt runs the loop in an unlinked
  # process, which `ModelFence` reports on every model request; killing it ends
  # any model or tool call in flight, and Condukt.run in the task then returns a
  # session-exit error.
  defp stop_session(state) do
    Enum.each(state.model_processes, &Process.exit(&1, :kill))
    if is_pid(state.session), do: Process.exit(state.session, :kill)
    %{state | stopping: true}
  end

  defp abandon(state) do
    stop_session(state)
    Process.demonitor(state.task.ref, [:flush])
    Process.exit(state.task.pid, :kill)
    state
  end

  defp checkpoint_after(_state), do: :checkpoint
  defp crashed(_state), do: {:error, :crashed}

  defp invoke(run, parent, opts) do
    thread = Repo.get!(Thread, run.thread_id)
    audience = Access.audience(thread)
    acting_user = run.acting_user_id && Repo.get(User, run.acting_user_id)
    visibility = if thread.kind == "private", do: :private, else: :shared
    description = Users.profile_description_for(acting_user, visibility)

    client_opts =
      opts
      |> Keyword.get_lazy(:client_opts, fn ->
        Runner.orbit_client_opts(acting_user, timeout: @max_duration, model: run.model)
      end)
      |> ModelFence.wrap(run, parent)

    {prompt, images, store_opts, compaction_opts} =
      case Checkpoints.load(run) do
        {:ok, snapshot} ->
          # Condukt 1.14 protects only the newly supplied prompt, not the
          # original request inside a restored snapshot. Keep its images and
          # request intact until that protected boundary can be restored.
          {resume_prompt(), [], [session_store: {Checkpoints.Store, snapshot: snapshot}], legacy_compaction()}

        :none ->
          {prompt, images, snapshot} = Agent.session_input(transcript_messages(thread, run), run, acting_user)

          # Condukt 1.14 counts base64 image bytes as text tokens. Its blocking
          # policy would reject ordinary screenshots before vision inference.
          compaction_opts =
            if images == [], do: Compactor.session_options(client_opts, run.model), else: legacy_compaction()

          {prompt, images, [session_store: {Checkpoints.Store, snapshot: snapshot}], compaction_opts}
      end

    session_opts =
      client_opts ++
        store_opts ++
        compaction_opts ++
        [
          tools: Tools.build(run) ++ [Subagents.tool(run)],
          system_prompt: Agent.system_prompt(thread, audience, description) <> Reply.instructions(),
          load_project_instructions: false,
          max_tokens: @max_tokens
        ]

    # The audited session row stores a label instead of the transcript, and the
    # telemetry handler keeps only tool names and timings for this agent, so
    # thread content never reaches /admin/sessions.
    Sessions.with_session(Agent, "orbit_run:#{run.id}", [id: run.session_id], fn condukt_opts ->
      result =
        Condukt.Session.with_transient(Agent, session_opts ++ condukt_opts, fn pid ->
          # Condukt starts sessions unlinked; the session does not trap exits.
          Process.link(pid)
          send(parent, {:orbit_session, pid})
          Condukt.run(pid, prompt, images: images, max_turns: @max_turns, timeout: @max_duration)
        end)

      Process.put({__MODULE__, :result}, result)

      # Provider errors can echo request content, so the audited session only
      # records the bounded category.
      case result do
        {:ok, _text} -> {:ok, %{"orbit_run_id" => run.id}}
        {:error, reason} -> {:error, error_category(reason)}
      end
    end)

    Process.get({__MODULE__, :result})
  end

  # Image runs rely on the two newest tool results staying whole; batch: 0
  # keeps exactly two instead of eliding them in batches.
  defp legacy_compaction, do: [compactor: {ToolResultPrune, keep_recent: 2, batch: 0, max_size: 4_000}]

  defp resume_prompt do
    "You were interrupted by a server restart while answering. Continue from where you left off and answer the request above."
  end

  # The most recent messages, plus every message addressed to the assistant
  # since this run's trigger, so a run with many tool calls never loses the
  # request it is answering.
  defp transcript_messages(thread, run) do
    recent =
      Message
      |> where([message], message.thread_id == ^thread.id and is_nil(message.recipient_id))
      |> order_by(desc: :position)
      |> limit(@transcript_messages)
      |> Repo.all()

    requests =
      Repo.all(
        from message in Message,
          where:
            message.thread_id == ^thread.id and message.address_agent == true and
              is_nil(message.recipient_id) and
              message.position >= ^run.trigger_seq
      )

    (recent ++ requests)
    |> Enum.uniq_by(& &1.id)
    |> Enum.sort_by(& &1.position)
  end

  ## Completion

  @doc false
  # The caller holds the archived thread's row lock. Finish queued/running work
  # here so a restore before its worker exits cannot restart pre-archive follow-ups.
  def archive!(%Thread{status: "archived"} = thread) do
    Commands.archive!(thread.id)
    if thread.environment_id, do: Environments.stop_hosted!(thread.environment_id)

    from(run in Run,
      where: run.thread_id == ^thread.id and run.status in ^Run.active_statuses(),
      lock: "FOR UPDATE"
    )
    |> Repo.all()
    |> Enum.each(fn run ->
      run = Repo.update!(Ecto.Changeset.change(run, cancel_requested_at: run.cancel_requested_at || DateTime.utc_now()))
      finalize!(run, "cancelled", "archived", nil, thread)
      Orbit.notify_cancel(run.id)
    end)
  end

  @doc """
  Finishes `attempt`. The reply is written only while the attempt still owns
  the run, the run was not cancelled, the thread is active, and the
  acting user can still read it. Readers are recomputed under the thread
  lock from the ratcheted scopes, so the reply reaches only people who hold
  every scope this run's tools required. A superseded attempt writes nothing.
  """
  def complete(run_id, attempt, result) do
    outcome =
      with_attempt(run_id, attempt, fn thread, run ->
        acting_user = run.acting_user_id && Repo.get(User, run.acting_user_id)

        cond do
          not is_nil(run.cancel_requested_at) ->
            finalize!(run, "cancelled", nil, "Stopped. The assistant's reply was discarded.", thread)

          thread.status != "active" or not Access.can_read?(thread, acting_user) or
              not Commands.continuation_allowed?(thread, run.trigger_seq) ->
            finalize!(
              run,
              "cancelled",
              "access_changed",
              "Access to this thread changed, so the assistant's reply was discarded.",
              thread
            )

          true ->
            finish!(run, thread, result)
        end
      end)

    case outcome do
      {:ok, _} ->
        thread_id = thread_id(run_id)
        Orbit.notify_changed(thread_id)
        follow_up(thread_id)
        :ok

      {:error, :stale} ->
        :stale
    end
  end

  defp finish!(run, thread, {:ok, text}) when is_binary(text) do
    case Reply.decode(text) do
      {"", _} -> finalize!(run, "failed", "empty_response", "The assistant did not reply. Try again.", thread)
      {body, suggestions} -> finish!(run, thread, {:reply, body, suggestions})
    end
  end

  defp finish!(run, thread, {:reply, body, suggestions}) do
    message =
      Orbit.append!(thread, %{
        kind: "agent",
        run_id: run.id,
        body: Rendering.truncate(body, @reply_limit),
        suggestions: suggestions,
        author_name: Orbit.agent_name()
      })

    finalize!(run, "succeeded", nil, nil, thread)

    {:ok, _queued} =
      Push.notify_user(run.acting_user_id, "orbit_completed", {"orbit", thread.id},
        message_id: message.id,
        actor_id: run.acting_user_id,
        interface: "worker"
      )

    :ok
  end

  defp finish!(run, thread, {:ok, _empty}) do
    finalize!(run, "failed", "empty_response", "The assistant did not reply. Try again.", thread)
  end

  defp finish!(run, thread, {:error, reason}) do
    category = error_category(reason)
    Logger.error("thread run failed: #{category}")

    provider =
      case run.model do
        "chatgpt:" <> model -> "ChatGPT (#{model}) could not reply. "
        "workspace" -> "The workspace model could not reply. "
        nil -> ""
      end

    finalize!(run, "failed", category, provider <> failure_message(category), thread)
  end

  defp finish!(run, thread, _other), do: finish!(run, thread, {:error, :invalid_result})

  # Terminal statuses drop the cached snapshot; the log is the durable record.
  defp finalize!(run, status, category, notice, thread) do
    if status != "succeeded", do: Commands.cancel_run!(run.id)
    close_running_tools!(run, "The run finished before this tool completed.")

    run
    |> Ecto.Changeset.change(
      status: status,
      activity: nil,
      error_category: category,
      finished_at: DateTime.utc_now(),
      checkpoint: nil,
      checkpoint_turn: nil
    )
    |> Repo.update!()

    Repo.update_all(from(message in Message, where: message.run_id == ^run.id), set: [tool_result: nil])
    if notice, do: Orbit.append!(thread, %{kind: "system", run_id: run.id, body: notice})
    :ok
  end

  ## Checkpoints

  @doc """
  Checkpoints `attempt` so another replica resumes the run. With
  `only_if_expired: true` (the sweeper) it acts only if the lease is still
  expired by the database clock under the locks, so a renewal that landed after
  the sweeper's scan wins. Returns `:requeued`, `:finalized`, `:fresh`, or
  `:stale`.
  """
  def checkpoint(run_id, attempt, opts \\ []) do
    only_if_expired? = Keyword.get(opts, :only_if_expired, false)

    run_id
    |> with_attempt(attempt, &checkpoint_locked(&1, &2, only_if_expired?))
    |> case do
      {:ok, :fresh} ->
        :fresh

      {:ok, :finalized} ->
        thread_id = thread_id(run_id)
        Orbit.notify_changed(thread_id)
        follow_up(thread_id)
        :finalized

      {:ok, result} ->
        Orbit.notify_changed(thread_id(run_id))
        result

      {:error, :stale} ->
        :stale
    end
  end

  defp checkpoint_locked(thread, run, only_if_expired?) do
    if only_if_expired? and not lease_expired?(run.id) do
      :fresh
    else
      close_running_tools!(run)

      cond do
        not is_nil(run.cancel_requested_at) ->
          finalize!(run, "cancelled", nil, "Stopped. The assistant's reply was discarded.", thread)
          :finalized

        run.resume_count >= @max_resumes ->
          finalize!(
            run,
            "interrupted",
            "interrupted",
            "The assistant was interrupted. Ask again to retry.",
            thread
          )

          :finalized

        true ->
          requeue!(run)
      end
    end
  end

  defp lease_expired?(run_id) do
    Repo.exists?(
      from run in Run,
        where:
          run.id == ^run_id and
            (is_nil(run.heartbeat_at) or
               run.heartbeat_at < fragment("clock_timestamp() - make_interval(secs => ?)", ^@stale_after_seconds))
    )
  end

  defp requeue!(run) do
    resume = run.resume_count + 1

    run
    |> Ecto.Changeset.change(status: "queued", activity: nil, resume_count: resume, heartbeat_at: nil, session_id: nil)
    |> Repo.update!()

    {:ok, _job} = %{"run_id" => run.id, "resume" => resume} |> RunThread.new() |> Oban.insert()
    :requeued
  end

  defp close_running_tools!(run, reason \\ "Interrupted by a restart.") do
    Message
    |> where([message], message.run_id == ^run.id and message.tool_status == "running")
    |> Repo.all()
    |> Enum.each(&Orbit.touch!(&1, %{tool_status: "cancelled", tool_output: reason}))
  end

  @doc "Checkpoints running runs whose lease expired, for example after a replica was lost."
  def resume_stale do
    Run
    |> where(
      [run],
      run.status == "running" and
        run.heartbeat_at < fragment("clock_timestamp() - make_interval(secs => ?)", ^@stale_after_seconds)
    )
    |> select([run], {run.id, run.resume_count})
    |> Repo.all()
    |> Enum.each(fn {run_id, attempt} -> checkpoint(run_id, attempt, only_if_expired: true) end)
  end

  @doc """
  Re-enqueues queued runs that have had no pending job for a minute, for
  example when a job was discarded or lost. Duplicate jobs are harmless: only
  one can move a queued run to running.
  """
  def recover_queued do
    pending_jobs =
      from job in Oban.Job,
        where:
          job.worker == "Atlas.Orbit.Workers.RunThread" and
            job.state in ["available", "scheduled", "executing", "retryable", "suspended"] and
            fragment("?->>'run_id'", job.args) == type(parent_as(:run).id, :string)

    from(run in Run, as: :run)
    |> where([run], run.status == "queued" and run.updated_at < fragment("now() - interval '60 seconds'"))
    |> where([run], not exists(pending_jobs))
    |> select([run], {run.id, run.resume_count})
    |> Repo.all()
    |> Enum.each(fn {run_id, resume} ->
      %{"run_id" => run_id, "resume" => resume} |> RunThread.new() |> Oban.insert()
    end)
  end

  ## Follow-ups

  @doc """
  Starts a follow-up run when messages addressed to the assistant arrived after
  the last run's trigger.
  """
  def follow_up(nil), do: :ok

  def follow_up(thread_id) do
    Repo.transaction(fn ->
      thread = Orbit.lock!(thread_id)

      with nil <- Orbit.active_run(thread),
           true <- thread.status == "active",
           %Message{} = pending <- pending_message(thread),
           %User{} = acting_user <- acting_user_for(thread, pending),
           true <- Runner.orbit_configured?(acting_user),
           true <- Access.can_read?(thread, acting_user) do
        initiator = if pending.kind == "human", do: acting_user
        Orbit.start_run!(thread, pending.position, initiator, acting_user)
      else
        _ -> :none
      end
    end)
    |> case do
      {:ok, %Run{thread_id: id}} -> Orbit.notify_changed(id)
      _ -> :ok
    end
  end

  defp pending_message(thread) do
    last_trigger =
      Repo.one(from run in Run, where: run.thread_id == ^thread.id, select: max(run.trigger_seq)) || 0

    Repo.all(
      from message in Message,
        where:
          message.thread_id == ^thread.id and message.address_agent == true and
            message.position > ^last_trigger,
        order_by: [desc: message.position],
        limit: 32
    )
    |> Enum.find(&Commands.continuation_allowed?(thread, &1.position))
  end

  # Human messages act as their author; signal notices act as the owner.
  defp acting_user_for(_thread, %Message{kind: "human", author_id: id}) when is_binary(id), do: Repo.get(User, id)
  defp acting_user_for(%Thread{owner_id: id}, _message) when is_binary(id), do: Repo.get(User, id)
  defp acting_user_for(_thread, _message), do: nil

  defp thread_id(run_id) do
    Repo.one(from run in Run, where: run.id == ^run_id, select: run.thread_id)
  end

  ## Errors

  defp error_category(:timeout), do: "timeout"
  defp error_category(%Timeout{}), do: "timeout"
  defp error_category(%{reason: :timeout}), do: "timeout"
  defp error_category({:error, reason}), do: error_category(reason)
  defp error_category(:crashed), do: "crashed"
  defp error_category({:session_exit, _}), do: "session_exit"
  defp error_category(%{response_body: %{"error" => %{"code" => "model_not_found"}}}), do: "model_not_found"
  defp error_category(%{response_body: %{"error" => %{"code" => "context_length"}}}), do: "context_length"
  defp error_category(%{status: status}) when status in [400, 422], do: "provider_request"
  defp error_category(%{status: status}) when status in [401, 403], do: "provider_auth"
  defp error_category(%{status: 402}), do: "provider_billing"
  defp error_category(%{status: 429}), do: "provider_rate_limited"
  defp error_category(%{status: status}) when status in [408, 504], do: "timeout"
  defp error_category(%{response_body: %{"error" => %{"code" => "not_configured"}}}), do: "not_configured"
  defp error_category(%{status: status}) when is_integer(status) and status >= 500, do: "provider_unavailable"
  defp error_category(%{cause: reason}) when not is_nil(reason), do: error_category(reason)
  defp error_category(_reason), do: "failed"

  defp failure_message("not_configured"),
    do: "Connect an AI account in Settings, or ask an administrator to assign an inference profile to Orbit."

  defp failure_message("timeout"), do: "The assistant took too long and was stopped. Try a narrower question."

  defp failure_message("model_not_found"),
    do:
      "This model is not available to your AI account. Choose another model above the composer, then send your message again. Your conversation is saved."

  defp failure_message("context_length"),
    do:
      "This conversation exceeds the model's context limit. Start a new conversation with the details you need to continue. Your existing conversation is saved."

  defp failure_message("provider_request"),
    do:
      "The AI provider rejected the request. Choose another model and send your message again. If it still fails, ask an administrator to check the provider integration."

  defp failure_message("provider_auth"),
    do:
      "Your AI account needs attention. Reconnect it in Settings → AI accounts, or choose another model, then send your message again."

  defp failure_message("provider_billing"),
    do: "The AI provider requires billing or subscription access. Check your connected AI accounts."

  defp failure_message("provider_rate_limited"),
    do:
      "This AI account's usage limit was reached. Wait and try again, or choose another model. Your conversation is saved."

  defp failure_message("provider_unavailable"),
    do:
      "The AI provider is temporarily unavailable. Try again in a moment, or choose another model. Your conversation is saved."

  defp failure_message(_category), do: "The assistant could not reply. Try again in a moment."
end
