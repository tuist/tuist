defmodule Tuist.Tasks do
  @moduledoc false

  alias Tuist.Observability

  require Logger
  require OpenTelemetry.Tracer

  @task_timeout 60_000

  # Tasks run under a supervisor started right after Oban, so a shutdown waits
  # for them (up to 5 s) before Oban stops. Unsupervised, they outlived the
  # whole tree, and the jobs they enqueued raised and were lost.
  #
  # Stopping before Oban means the supervisor is gone while Oban still lets
  # running jobs finish. A caller in that window (a job writing a test run)
  # runs the work itself: it is alive, so Oban is still up for what the work
  # enqueues, and a failure is logged as a task's would be instead of
  # crashing the caller.
  def run_async(fun, supervisor \\ Tuist.Tasks.Supervisor) do
    snapshot = Observability.snapshot()

    if __MODULE__.sync?() do
      Observability.with_snapshot(snapshot, fun)
      {:ok, self()}
    else
      task = fn ->
        Observability.attach(snapshot)

        OpenTelemetry.Tracer.with_span "tuist.task" do
          Observability.refresh()
          fun.()
        end
      end

      try do
        Task.Supervisor.start_child(supervisor, task)
      catch
        :exit, {reason, {GenServer, :call, _}} when reason in [:noproc, :shutdown] ->
          run_in_caller(snapshot, fun)
      end
    end
  end

  defp run_in_caller(snapshot, fun) do
    Observability.with_snapshot(snapshot, fun)
    {:ok, self()}
  catch
    kind, reason ->
      Logger.error("Task run in its caller during shutdown failed:\n" <> Exception.format(kind, reason, __STACKTRACE__))
      {:ok, self()}
  end

  def parallel_tasks(queries, opts \\ []) do
    max_concurrency = Keyword.get(opts, :max_concurrency, 3)
    snapshot = Observability.snapshot()

    queries
    |> Task.async_stream(
      fn fun ->
        Observability.attach(snapshot)

        OpenTelemetry.Tracer.with_span "tuist.task" do
          Observability.refresh()
          fun.()
        end
      end,
      max_concurrency: max_concurrency,
      timeout: @task_timeout
    )
    |> Enum.map(fn
      {:ok, result} -> result
      {:exit, {exception, stacktrace}} when is_exception(exception) -> reraise(exception, stacktrace)
      {:exit, reason} -> exit(reason)
    end)
  end

  # Called remotely above so tests can stub it.
  @doc false
  def sync? do
    :tuist
    |> Application.get_env(__MODULE__, [])
    |> Keyword.get(:sync, false)
  end
end
