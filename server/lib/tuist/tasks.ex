defmodule Tuist.Tasks do
  @moduledoc false

  alias Tuist.Observability

  require OpenTelemetry.Tracer

  @task_timeout 60_000

  # Tasks run under a supervisor started right after Oban, so a shutdown waits
  # for them (up to 5 s) before Oban stops. Unsupervised, they outlived the
  # whole tree, and the jobs they enqueued raised and were lost.
  def run_async(fun, supervisor \\ Tuist.Tasks.Supervisor) do
    snapshot = Observability.snapshot()

    if sync?() do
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

      Task.Supervisor.start_child(supervisor, task)
    end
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

  defp sync? do
    :tuist
    |> Application.get_env(__MODULE__, [])
    |> Keyword.get(:sync, false)
  end
end
