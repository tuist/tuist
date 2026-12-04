defmodule Tuist.Runners.ImageCandidates do
  @moduledoc """
  How the jobs routed to a runner image candidate pool ended, split by the
  image that ran them, for the production deploy's promotion gate
  (`.github/scripts/runner-image-candidates.sh`).

  Jobs routed to `<pool>-candidate` (accounts on
  `runner_image_candidate_rollout`) run on whichever image has a runner free
  first: the candidate's own runners or the line's (`Catalog.claimable_fleet_names/1`).
  Both groups are the same accounts' jobs, routed the same way over the same
  window, so the line's share is the candidate's control: the rate those jobs
  fail at on the image everyone runs today.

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

  @doc """
  `%{candidate: %{jobs: n, failures: n}, control: %{jobs: n, failures: n}}`
  for the jobs routed to `candidate_pool` whose sessions started at or after
  `since`.
  """
  def outcomes(candidate_pool, %DateTime{} = since) when is_binary(candidate_pool) do
    line_pool = String.replace_suffix(candidate_pool, "-candidate", "")
    candidate_prefix = candidate_pool <> "-runner-"
    line_prefix = line_pool <> "-runner-"

    rows =
      Repo.all(
        from(s in RunnerSession,
          join: j in WorkflowJob,
          on: j.workflow_job_id == s.executed_workflow_job_id and j.account_id == s.account_id,
          where:
            s.fleet_name == ^candidate_pool and s.started_at >= ^since and j.status == "completed" and
              j.conclusion in ["success", "failure"],
          group_by: 1,
          select: {
            fragment(
              "CASE WHEN starts_with(?, ?) THEN 'candidate' WHEN starts_with(?, ?) THEN 'control' END",
              s.pod_name,
              ^candidate_prefix,
              s.pod_name,
              ^line_prefix
            ),
            count(j.workflow_job_id, :distinct),
            fragment("count(DISTINCT ?) FILTER (WHERE ? = 'failure')", j.workflow_job_id, j.conclusion)
          }
        )
      )

    empty = %{jobs: 0, failures: 0}

    Enum.reduce(rows, %{candidate: empty, control: empty}, fn
      {"candidate", jobs, failures}, acc -> %{acc | candidate: %{jobs: jobs, failures: failures}}
      {"control", jobs, failures}, acc -> %{acc | control: %{jobs: jobs, failures: failures}}
      {nil, _jobs, _failures}, acc -> acc
    end)
  end
end
