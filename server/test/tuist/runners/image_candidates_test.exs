defmodule Tuist.Runners.ImageCandidatesTest do
  use TuistTestSupport.Cases.DataCase, async: true

  import TuistTestSupport.Fixtures.AccountsFixtures

  alias Tuist.Repo
  alias Tuist.Runners.ImageCandidates
  alias Tuist.Runners.RunnerSession
  alias Tuist.Runners.WorkflowJob

  @line "pool-line"
  @candidate "pool-line-candidate"

  setup do
    %{account: account_fixture(), since: DateTime.add(DateTime.utc_now(), -3600, :second)}
  end

  defp job(account, routed_to, pod_pool, conclusion, opts \\ []) do
    id = System.unique_integer([:positive])
    now = DateTime.utc_now()
    started_at = Keyword.get(opts, :started_at, now)

    Repo.insert!(%WorkflowJob{
      workflow_job_id: id,
      account_id: account.id,
      fleet_name: routed_to,
      status: Keyword.get(opts, :status, "completed"),
      conclusion: conclusion,
      platform: "macos",
      enqueued_at: started_at
    })

    Repo.insert!(%RunnerSession{
      account_id: account.id,
      workflow_job_id: id,
      executed_workflow_job_id: if(Keyword.get(opts, :bound, true), do: id),
      fleet_name: routed_to,
      pod_name: "#{pod_pool}-runner-#{id}",
      started_at: started_at,
      inserted_at: DateTime.truncate(now, :second),
      updated_at: DateTime.truncate(now, :second)
    })
  end

  test "splits candidate-routed jobs by the pool whose runner ran them, not the pool they were routed to",
       %{account: account, since: since} do
    # Routed to the candidate, run by the candidate's runners: one of three fails.
    job(account, @candidate, @candidate, "success")
    job(account, @candidate, @candidate, "success")
    job(account, @candidate, @candidate, "failure")
    # Routed to the candidate, run by the line's runners: the control.
    job(account, @candidate, @line, "success")
    job(account, @candidate, @line, "failure")
    job(account, @candidate, @line, "failure")
    # The line's own jobs belong to neither group.
    job(account, @line, @line, "failure")

    assert ImageCandidates.outcomes(@candidate, since) == %{
             candidate: %{jobs: 3, failures: 1},
             control: %{jobs: 3, failures: 2}
           }
  end

  test "leaves out cancelled, unfinished, unbound and earlier jobs", %{account: account, since: since} do
    job(account, @candidate, @candidate, "cancelled")
    job(account, @candidate, @candidate, nil, status: "running")
    job(account, @candidate, @candidate, "failure", bound: false)
    job(account, @candidate, @candidate, "failure", started_at: DateTime.add(since, -60, :second))
    job(account, @candidate, @candidate, "success")

    assert ImageCandidates.outcomes(@candidate, since) == %{
             candidate: %{jobs: 1, failures: 0},
             control: %{jobs: 0, failures: 0}
           }
  end
end
