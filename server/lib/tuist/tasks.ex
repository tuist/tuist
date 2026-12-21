defmodule Tuist.Tasks do
  @moduledoc false

  alias Tuist.Observability

  require OpenTelemetry.Tracer

  @task_timeout 60_000

  # Under a `supervisor`, a shutdown waits for the task instead of killing it.
  def run_async(fun, supervisor \\ nil) do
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

      if supervisor, do: Task.Supervisor.start_child(supervisor, task), else: Task.start(task)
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
