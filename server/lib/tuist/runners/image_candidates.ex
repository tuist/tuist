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
  # How many jobs of the accounts' pooled rate an account's own baseline
  # rate is blended with, so an account with a handful of baseline jobs
  # does not set its expected rate alone.
  @prior_jobs 20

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
  `promoted_at` on, attributed by the image the session recorded at dispatch
  (a promoted line's idle Pods keep their old image for a while). The
  control is those accounts' jobs on the line in the #{@baseline_days} days
  before `staged_at`: sessions that recorded `baseline_image`, or, from
  before sessions recorded their image, those on the line's own
  default-shape runners.

  A macOS line's image is its own, so its jobs are found by image in any of
  the line's pools. Every Linux shape runs the same image, so a Linux line
  counts only its own pool's and its candidate's runners; otherwise one
  verdict on the whole fleet reverted all nine shapes on 2026-12-31.

  The control's rate is what these candidate jobs would fail at on the
  baseline, account by account: each account's baseline rate, shrunk toward
  the accounts' pooled rate by #{@prior_jobs} jobs (an account new to the line
  gets the pooled rate), weighted by the account's candidate jobs. Pooling the control alone weights it by each account's
  baseline volume, so an account with most of the week's jobs and few since
  promotion sets the rate: on 2026-12-31 that made 24 failures in 942 jobs
  look like a regression against 1.2% when the same accounts' own rates
  expected about 2.4%.
  """
  def promoted_outcomes(
        line_pool,
        baseline_image,
        target_image,
        %DateTime{} = staged_at,
        %DateTime{} = promoted_at,
        platform
      )
      when is_binary(line_pool) and is_binary(target_image) and platform in [:macos, :linux] do
    candidate =
      finished_sessions()
      |> where([s], s.image == ^target_image and s.started_at >= ^promoted_at)
      |> where_line(line_pool, platform)

    control =
      finished_sessions()
      |> where([s], s.started_at >= ^DateTime.add(staged_at, -@baseline_days, :day) and s.started_at < ^staged_at)
      |> where_baseline(line_pool, baseline_image)
      |> where_line(line_pool, platform)

    candidate = by_account(candidate)
    control = control |> by_account() |> Map.new() |> Map.take(Enum.map(candidate, &elem(&1, 0)))

    pooled = control |> Map.values() |> sum()
    pooled_rate = (pooled.failures + 1) / (pooled.jobs + 2)
    jobs = candidate |> Enum.map(&elem(&1, 1)) |> sum()

    expected =
      Enum.reduce(candidate, 0.0, fn {account, %{jobs: cj}}, acc ->
        %{jobs: kj, failures: kf} = Map.get(control, account, %{jobs: 0, failures: 0})
        acc + cj * (kf + @prior_jobs * pooled_rate) / (kj + @prior_jobs)
      end)

    %{
      candidate: jobs,
      control: Map.put(pooled, :expected_rate, if(jobs.jobs > 0, do: expected / jobs.jobs, else: pooled_rate))
    }
  end

  defp where_line(query, _line_pool, :macos), do: query

  defp where_line(query, line_pool, :linux) do
    where(
      query,
      [s],
      fragment("starts_with(?, ?)", s.pod_name, ^(line_pool <> "-runner-")) or
        fragment("starts_with(?, ?)", s.pod_name, ^(line_pool <> "-candidate-runner-"))
    )
  end

  defp by_account(query) do
    query
    |> group_by([s], s.account_id)
    |> select([s, job: j], {
      s.account_id,
      %{
        jobs: count(j.workflow_job_id, :distinct),
        failures: fragment("count(DISTINCT ?) FILTER (WHERE ? = 'failure')", j.workflow_job_id, j.conclusion)
      }
    })
    |> Repo.all()
  end

  defp sum(tallies),
    do: Enum.reduce(tallies, %{jobs: 0, failures: 0}, &%{jobs: &2.jobs + &1.jobs, failures: &2.failures + &1.failures})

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
