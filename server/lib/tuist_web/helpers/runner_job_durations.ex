defmodule TuistWeb.Helpers.RunnerJobDurations do
  @moduledoc """
  Durations shown for a runner job on the job page, the CI context card,
  and the job lists.

  Only a job that is still in the matching phase gets a live value
  (now minus the phase's start). A terminal job (`completed` or
  `cancelled`) is measured between its recorded timestamps, and a phase
  it never reached, such as the claim of a job GitHub skipped or
  cancelled before a runner picked it up, measures as 0.
  """
  alias Tuist.Utilities.DateFormatter

  @doc """
  Time the job waited for a runner. It starts when GitHub created the job
  (`github_created_at`), falling back to when its webhook reached us
  (`enqueued_at`) for other providers and older rows, so a late `queued`
  delivery still counts. It is live while `queued`, then ends at the
  start of the runner that ran the job (`executor_claimed_at`), and is 0
  for a job that was never claimed. `claimed_at` moves when GitHub's
  `in_progress` webhook arrives, so it ends the wait only until the
  runner is known.
  """
  def queued_ms(job), do: queued_ms(job, Map.get(job, :github_created_at) || Map.get(job, :enqueued_at))

  defp queued_ms(%{status: "queued"}, %DateTime{} = queued_from), do: DateFormatter.ms_since(queued_from)

  defp queued_ms(%{executor_claimed_at: %DateTime{} = runner_claimed}, %DateTime{} = queued_from),
    do: elapsed_ms(queued_from, runner_claimed)

  defp queued_ms(%{claimed_at: %DateTime{} = claimed}, %DateTime{} = queued_from), do: elapsed_ms(queued_from, claimed)

  defp queued_ms(_job, _queued_from), do: 0

  @doc """
  Time the runner executed the job: live while `running`,
  `completed_at - started_at` once finished, and 0 for a job that never
  started.
  """
  def run_ms(%{status: "running", started_at: started}), do: DateFormatter.ms_since(started)

  def run_ms(%{started_at: %DateTime{} = started, completed_at: %DateTime{} = completed}),
    do: elapsed_ms(started, completed)

  def run_ms(_), do: 0

  @doc """
  The most informative duration for a job list row: the queue wait while
  `queued`, the time since the claim while `claimed`, and the run time
  otherwise.
  """
  def list_ms(%{status: "claimed", claimed_at: claimed}), do: DateFormatter.ms_since(claimed)
  def list_ms(%{status: "queued"} = job), do: queued_ms(job)
  def list_ms(job), do: run_ms(job)

  defp elapsed_ms(from, to), do: max(DateTime.diff(to, from, :millisecond), 0)
end
