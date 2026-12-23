defmodule Tuist.Tests.Coverage.Gates.Workers.CheckRunWorker do
  @moduledoc """
  Reports a pull request commit's coverage gates (`Tuist.Tests.Coverage.Gates`)
  as a check run on the pull request's head commit, created once per head and
  updated in place after a later fold or an acceptance.

  A failed rule makes the check `action_required`, which blocks a merge that
  requires it, with an Accept button (`TuistWeb.Webhooks.GitHubController`).
  A warning, or a rule that couldn't be decided, makes it `neutral`, which
  doesn't block.

  A commit whose pipeline signalled completion before any run was folded gets
  an in-progress check while its runs may still be on their way, then a
  neutral one, so neither a late run is missed nor a pull request without
  coverage blocked. A commit about to be folded again is in progress too: a
  check that completes is final to GitHub, and a pull request set to merge
  once its checks pass could merge on a result the next fold turns into a
  failure.
  """
  use Oban.Worker,
    max_attempts: 5,
    unique: [keys: [:project_id, :git_commit_sha], states: [:available, :scheduled], period: :infinity]

  import Ecto.Query

  alias Tuist.ClickHouseRepo
  alias Tuist.Environment
  alias Tuist.GitHub.Client
  alias Tuist.Oban.Run
  alias Tuist.Projects
  alias Tuist.Repo
  alias Tuist.Tests.Coverage.Commits
  alias Tuist.Tests.Coverage.Comparison
  alias Tuist.Tests.Coverage.Gates
  alias Tuist.Tests.Coverage.RunInputs
  alias Tuist.Tests.Coverage.Workers.CommitWorker
  alias Tuist.Tests.Test
  alias Tuist.VCS

  @accept_action "accept_coverage"
  @accept %{label: "Accept", description: "Accept the coverage of this commit", identifier: @accept_action}

  @snooze_seconds 20
  @fold_snooze_seconds 5
  # Runs before a commit without coverage is taken to have none: a minute for
  # its runs to arrive, and half an hour while one is known to be processing.
  @grace_runs 4
  @pending_runs 90

  def accept_action, do: @accept_action
  def accept_button, do: @accept

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"project_id" => project_id, "git_commit_sha" => sha}} = job) do
    with %{} = project <- Projects.get_project_by_id(project_id),
         project = Repo.preload(project, [:account, vcs_connection: :github_app_installation]),
         true <- Projects.has_vcs_connection?(project),
         %{} <- VCS.github_app_credentials(project.vcs_connection.github_app_installation) do
      if running_before?(job), do: {:snooze, 5}, else: report(project, sha, job)
    else
      _ -> :ok
    end
  end

  # Two jobs of a commit at once would each create a check run.
  defp running_before?(job) do
    Repo.exists?(
      from(j in Oban.Job,
        where:
          j.worker == ^job.worker and j.state == "executing" and j.id < ^job.id and
            fragment("? @> ?", j.args, ^Map.take(job.args, ["project_id", "git_commit_sha"]))
      )
    )
  end

  defp report(project, sha, job) do
    rules = Gates.active_rules(project)
    summary = Commits.summary(project.id, sha)

    with {:ok, head} <- pull_request_head(project, sha, summary) do
      cond do
        # The gate or its rules were turned off after the check was created.
        rules == [] ->
          if Gates.get_check(project, head.sha),
            do:
              post(
                project,
                head,
                sha,
                completed("neutral", "Coverage gate off", "This project has no coverage rules turned on.")
              ),
            else: :ok

        summary == nil or not summary.complete ->
          unmeasured(project, head, sha, Run.number(job))

        seconds = Run.number(job) < @pending_runs && unsettled(project, sha) ->
          wait(project, head, sha, seconds)

        true ->
          measured(project, rules, head, sha)
      end
    end
  end

  # How long to wait for a measured commit whose result isn't final, or nil.
  defp unsettled(project, sha) do
    cond do
      runs_pending?(project, sha) -> @snooze_seconds
      CommitWorker.pending?(project.id, sha) or Commits.files_moving?(project.id, sha) -> @fold_snooze_seconds
      true -> nil
    end
  end

  defp wait(project, head, sha, seconds) do
    output = %{title: "Waiting for coverage", summary: "The commit's test runs are still being processed."}

    with :ok <- post(project, head, sha, %{status: "in_progress", output: output}), do: {:snooze, seconds}
  end

  defp unmeasured(project, head, sha, run) do
    if run < @grace_runs or (run < @pending_runs and runs_pending?(project, sha)) do
      wait(project, head, sha, @snooze_seconds)
    else
      summary = "The commit's pipeline finished and none of its test runs reported coverage, so no rule was checked."
      post(project, head, sha, completed("neutral", "No coverage reported", summary))
    end
  end

  defp runs_pending?(project, sha) do
    RunInputs.status(project.id, sha) == :wait or
      ClickHouseRepo.exists?(
        from(t in Test.query(),
          where: t.project_id == ^project.id and t.git_commit_sha == ^sha and t.status == "processing"
        )
      )
  end

  defp measured(project, rules, head, sha) do
    comparison = Comparison.compare(project, sha, diff: &VCS.changed_lines(project, &1, &2))
    results = Gates.evaluate(project, rules, comparison)
    check = Gates.get_check(project, head.sha)
    accepted? = not is_nil(check) and not is_nil(check.accepted_at)
    {conclusion, title} = verdict(Gates.status(results), results, accepted?)

    acceptance =
      if accepted? and Gates.status(results) == :fail, do: "Accepted by @#{check.accepted_by_handle}.\n\n", else: ""

    decided? = Enum.any?(results, &(&1.status in [:pass, :warn, :fail]))
    post(project, head, sha, completed(conclusion, title, acceptance <> Gates.table(results)), decided?)
  end

  defp verdict(:fail, _results, true), do: {"success", "Coverage accepted"}
  defp verdict(:fail, results, false), do: {"action_required", "#{count(results, :fail)} failed"}
  defp verdict(:warn, results, _accepted?), do: {"neutral", "Passed with #{count(results, :warn, "warning")}"}
  defp verdict(:unknown, _results, _accepted?), do: {"neutral", "Some coverage rules couldn't be checked"}
  defp verdict(:skipped, _results, _accepted?), do: {"success", "No coverage rule applied"}
  defp verdict(:pass, _results, _accepted?), do: {"success", "Every coverage rule passed"}

  defp count(results, status, noun \\ "coverage rule") do
    case Enum.count(results, &(&1.status == status)) do
      1 -> "1 #{noun}"
      count -> "#{count} #{noun}s"
    end
  end

  defp completed(conclusion, title, summary),
    do: %{status: "completed", conclusion: conclusion, output: %{title: title, summary: summary}}

  defp post(project, head, sha, report, decided? \\ false) do
    check = Gates.ensure_check(project, head.sha, sha)
    url = Environment.app_url(path: "/#{project.account.name}/#{project.name}/tests/coverage/pulls/#{head.number}")

    params =
      report
      |> Map.merge(repository(project))
      |> Map.put(:actions, if(report[:conclusion] == "action_required", do: [@accept], else: []))
      |> update_in([:output, :summary], &(&1 <> "\n\n[View coverage in Tuist](#{url})"))

    result =
      if check.github_check_run_id do
        params |> Map.put(:check_run_id, check.github_check_run_id) |> Client.update_check_run()
      else
        params
        |> Map.merge(%{
          name: Gates.check_name(project),
          head_sha: head.sha,
          details_url: url,
          # What the Accept press is resolved by: a repository can back
          # several projects.
          external_id: check.id
        })
        |> Client.create_check_run()
      end

    case result do
      {:ok, response} ->
        id = check.github_check_run_id || response["id"]
        evaluated_at = check.evaluated_at || if(decided?, do: DateTime.utc_now())

        Gates.update_check(check, %{
          github_check_run_id: id,
          conclusion: report[:conclusion],
          evaluated_at: evaluated_at
        })

        :ok

      {:error, _} = error ->
        rejected(error)
    end
  end

  # What a retry can't change: a commit or repository GitHub doesn't have or
  # the App can't reach, or a missing permission.
  defp rejected({:error, "Unexpected status code: " <> rest = message} = error) do
    permanent? =
      String.starts_with?(rest, ["403", "404"]) or
        (String.starts_with?(rest, "422") and String.contains?(rest, "No commit found for SHA"))

    if permanent?, do: {:cancel, message}, else: error
  end

  defp rejected(error), do: error

  # The pull request's head commit, which its checks go on. A job on GitHub's
  # merge ref measures a merge commit GitHub made, "Merge <head> into <base>".
  # The message tells it from a head that is itself a merge, such as the base
  # branch merged into the pull request's.
  defp pull_request_head(project, sha, summary) do
    case Client.get_git_commit(Map.put(repository(project), :sha, sha)) do
      {:ok, commit} ->
        head_sha = merged_head(commit) || sha

        case summary do
          %{pull_request_number: number} when number > 0 -> {:ok, %{sha: head_sha, number: number}}
          _ -> open_pull_request(project, head_sha)
        end

      error ->
        rejected(error)
    end
  end

  defp merged_head(%{"message" => message, "parents" => [%{"sha" => base}, %{"sha" => head}]}),
    do: if(String.starts_with?(message, "Merge #{head} into #{base}"), do: head)

  defp merged_head(_commit), do: nil

  # A commit without coverage names no pull request, so GitHub is asked; one
  # that heads none (a push to the default branch) gets no check.
  defp open_pull_request(project, head_sha) do
    case Client.list_commit_pull_requests(Map.put(repository(project), :sha, head_sha)) do
      {:ok, pulls} ->
        case Enum.find(pulls, &(&1["state"] == "open" and &1["head"]["sha"] == head_sha)) do
          %{"number" => number} -> {:ok, %{sha: head_sha, number: number}}
          nil -> :ok
        end

      error ->
        rejected(error)
    end
  end

  defp repository(project) do
    %{
      repository_full_handle: project.vcs_connection.repository_full_handle,
      installation: project.vcs_connection.github_app_installation
    }
  end
end
