defmodule Tuist.Runners.ImageCandidates do
  @moduledoc """
  How the jobs routed to a runner image candidate pool ended, split by the
  image that ran them, for the runner image rollouts' gate
  (`Tuist.Runners.ImageRollouts`).

  Jobs routed to `<pool>-candidate` (accounts on
  `runner_image_candidate_rollout`) run on whichever image has a runner free
  first: the candidate's own runners or the line's (`Catalog.claimable_fleet_names/1`).
  A rollout routes only a few accounts for well under an hour, too few jobs
  to compare against the line's share of them alone, so the control reaches
  back over the same accounts' jobs on the line before the rollout: the rate
  those accounts fail at on the image everyone runs today.

  A job is attributed by the Pod that executed it (its session's `pod_name`,
  `<pool>-runner-<hex>`), never by the job row's `fleet_name`, which names
  the pool it was routed to. GitHub hands a runner whichever of the account's
  queued jobs it likes, so the claim is not the execution either; the session
  is bound to the executed job by GitHub's `in_progress` webhook. Jobs without
  that binding, and cancelled or skipped ones, are left out.
  """
  import Ecto.Query

  alias Tuist.Repo
  alias Tuist.Runners.RunnerSession
  alias Tuist.Runners.WorkflowJob

  # The control's look-back before the candidate opened: long enough that
  # even a line's quiet accounts give it dozens of jobs.
  @baseline_days 7

  @doc """
  `%{candidate: %{jobs: n, failures: n}, control: %{jobs: n, failures: n}}`
  for `candidate_pool`. The candidate is the jobs its own runners ran from
  `since`. The control is the same accounts' jobs the line's runners ran
  from #{@baseline_days} days before `since` on, whether routed to the line
  or to the candidate: those accounts' rate on the image everyone runs.
  """
  def outcomes(candidate_pool, %DateTime{} = since) when is_binary(candidate_pool) do
    line_pool = String.replace_suffix(candidate_pool, "-candidate", "")

    candidate =
      where(
        finished_sessions(),
        [s],
        s.fleet_name == ^candidate_pool and s.started_at >= ^since and
          fragment("starts_with(?, ?)", s.pod_name, ^(candidate_pool <> "-runner-"))
      )

    accounts = candidate |> select([s], s.account_id) |> distinct(true)

    control =
      where(
        finished_sessions(),
        [s],
        s.fleet_name in ^[line_pool, candidate_pool] and
          s.started_at >= ^DateTime.add(since, -@baseline_days, :day) and
          fragment("starts_with(?, ?)", s.pod_name, ^(line_pool <> "-runner-")) and
          s.account_id in subquery(accounts)
      )

    %{candidate: tally(candidate), control: tally(control)}
  end

  @doc """
  The same comparison after a line was promoted, for the post-promotion
  check: the candidate is every job a runner on `target_image` ran from
  `promoted_at` on, whichever pool and shape, attributed by the image the
  session recorded at dispatch (a promoted line's idle Pods keep their old
  image for a while). The control is those accounts' jobs on the line in
  the #{@baseline_days} days before `staged_at`: sessions that recorded
  `baseline_image`, or, from before sessions recorded their image, those on
  the line's own default-shape runners.
  """
  def promoted_outcomes(line_pool, baseline_image, target_image, %DateTime{} = staged_at, %DateTime{} = promoted_at)
      when is_binary(line_pool) and is_binary(target_image) do
    candidate = where(finished_sessions(), [s], s.image == ^target_image and s.started_at >= ^promoted_at)
    accounts = candidate |> select([s], s.account_id) |> distinct(true)

    control =
      finished_sessions()
      |> where(
        [s],
        s.started_at >= ^DateTime.add(staged_at, -@baseline_days, :day) and s.started_at < ^staged_at and
          s.account_id in subquery(accounts)
      )
      |> where_baseline(line_pool, baseline_image)

    %{candidate: tally(candidate), control: tally(control)}
  end

  defp where_baseline(query, line_pool, nil),
    do: where(query, [s], is_nil(s.image) and fragment("starts_with(?, ?)", s.pod_name, ^(line_pool <> "-runner-")))

  defp where_baseline(query, line_pool, baseline_image) do
    where(
      query,
      [s],
      s.image == ^baseline_image or
        (is_nil(s.image) and fragment("starts_with(?, ?)", s.pod_name, ^(line_pool <> "-runner-")))
    )
  end

  defp finished_sessions do
    from(s in RunnerSession,
      join: j in WorkflowJob,
      as: :job,
      on: j.workflow_job_id == s.executed_workflow_job_id and j.account_id == s.account_id,
      where: j.status == "completed" and j.conclusion in ["success", "failure"]
    )
  end

  defp tally(query) do
    {jobs, failures} =
      query
      |> select([job: j], {
        count(j.workflow_job_id, :distinct),
        fragment("count(DISTINCT ?) FILTER (WHERE ? = 'failure')", j.workflow_job_id, j.conclusion)
      })
      |> Repo.one()

    %{jobs: jobs, failures: failures}
  end
end
