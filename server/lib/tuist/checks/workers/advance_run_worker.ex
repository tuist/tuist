defmodule Tuist.Checks.Workers.AdvanceRunWorker do
  @moduledoc """
  Takes a check run's next step (`Tuist.Checks.advance/1`). It has no
  Oban `unique` option: a duplicate only finds nothing to do, while dropping
  one that another transaction still holds could lose the last step.
  """
  use Oban.Worker, queue: :checks, max_attempts: 10

  alias Tuist.Checks

  @impl Oban.Worker
  def backoff(%Oban.Job{attempt: attempt}), do: Checks.retry_delay(attempt)

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"run_id" => run_id}, attempt: attempt, max_attempts: max_attempts}) do
    last? = attempt >= max_attempts

    # Nothing else would ever finish a run that can't start.
    with {:error, reason} = error <- Checks.advance(run_id) do
      if last?, do: Checks.fail_run(run_id, Checks.error_message(reason))
      error
    end
  rescue
    error ->
      if attempt >= max_attempts, do: Checks.fail_run(run_id, "Tuist could not start the run's jobs.")
      reraise error, __STACKTRACE__
  end
end
