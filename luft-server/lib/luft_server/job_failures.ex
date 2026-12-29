defmodule LuftServer.JobFailures do
  @moduledoc """
  Logs every failed job attempt. Oban does not log by default, so without this
  a failing worker is visible only in `oban_jobs.errors`.

  A line names the failure, never its message: an exception message or an error
  term can quote request, provider or credential data.
  """
  require Logger

  @handler "luft-server-job-failures"

  def attach do
    :telemetry.attach(@handler, [:oban, :job, :exception], &__MODULE__.handle_event/4, nil)
  end

  @doc false
  def handle_event(_event, _measurements, %{job: job} = metadata, _config) do
    Logger.warning(
      "job failed worker=#{job.worker} queue=#{job.queue} id=#{job.id} " <>
        "attempt=#{job.attempt}/#{job.max_attempts} state=#{metadata[:state]} " <>
        "reason=#{reason(metadata[:reason])}"
    )
  end

  defp reason(%Oban.PerformError{reason: {:error, reason}}) when is_atom(reason),
    do: inspect(reason)

  defp reason(%{__exception__: true, __struct__: module}), do: inspect(module)
  defp reason(reason) when is_atom(reason), do: inspect(reason)
  defp reason(_reason), do: "unknown"
end
