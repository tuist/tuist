defmodule Tuist.VCS.Workers.CommentWorker do
  @moduledoc """
  Background job for generating VCS pull request comments.

  This worker processes VCS comment generation asynchronously to improve
  API response times for the runs endpoint.
  """
  use Oban.Worker,
    queue: :vcs_comments,
    unique: [keys: [:project_id, :git_ref], states: :incomplete, period: :infinity]

  import Ecto.Query

  alias Tuist.EntireTrails
  alias Tuist.Oban.Run
  alias Tuist.Projects
  alias Tuist.Repo
  alias Tuist.Tests.Coverage.Commits
  alias Tuist.VCS

  # The comment has more than coverage in it, so it waits half a minute at
  # most for the files the coverage section reads.
  @files_runs 6
  @files_snooze_seconds 5

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"git_commit_sha" => sha, "project_id" => project_id}} = job) do
    if Run.number(job) < @files_runs and Commits.files_moving?(project_id, sha),
      do: {:snooze, @files_snooze_seconds},
      else: comment(job)
  end

  defp comment(%Oban.Job{
         id: job_id,
         args: %{
           "git_commit_sha" => git_commit_sha,
           "git_ref" => git_ref,
           "git_remote_url_origin" => git_remote_url_origin,
           "project_id" => project_id
         }
       }) do
    # Cancel any other running jobs targeting the same PR to implement debouncing.
    # We match on project_id + git_ref (which identifies the PR) rather than full
    # args, so jobs from different endpoints (builds, tests, analytics, previews,
    # bundles) and different commits properly cancel each other.
    cancel_competing_jobs(job_id, project_id, git_ref)

    if project = Projects.get_project_by_id(project_id) do
      VCS.post_vcs_pull_request_comment(%{
        git_commit_sha: git_commit_sha,
        git_ref: git_ref,
        git_remote_url_origin: git_remote_url_origin,
        project: project,
        preview_url: &preview_url/1,
        preview_qr_code_url: &preview_qr_code_url/1,
        command_run_url: &command_run_url/1,
        test_run_url: &test_run_url/1,
        bundle_url: &bundle_url/1,
        build_url: &build_url/1,
        coverage_url: &coverage_url/1
      })
    end

    # Queued here rather than when this job is enqueued, because processors
    # enqueue it and their database role cannot read Entire connections; this
    # queue runs only on web nodes. Queuing after the comment keeps uploads
    # that arrived while this job was pending or running (deduplicated into
    # it) covered by the report, whose own delay outlasts their buffer flush.
    EntireTrails.enqueue(project_id)

    :ok
  end

  defp preview_url(%{project: %{account: account} = project, preview: preview}) do
    app_url([account.name, project.name, "previews", preview.id])
  end

  defp preview_qr_code_url(%{project: %{account: account} = project, preview: preview}) do
    app_url([account.name, project.name, "previews", preview.id, "qr-code.png"])
  end

  defp command_run_url(%{project: %{account: account} = project, command_event: command_event}) do
    app_url([account.name, project.name, "runs", command_event.id])
  end

  defp test_run_url(%{project: %{account: account} = project, test_run: test_run}) do
    app_url([account.name, project.name, "tests", "test-runs", test_run.id])
  end

  defp bundle_url(%{project: %{account: account} = project, bundle: bundle}) do
    app_url([account.name, project.name, "bundles", bundle.id])
  end

  defp build_url(%{project: %{account: account} = project, build: build}) do
    app_url([account.name, project.name, "builds", "build-runs", build.id])
  end

  defp coverage_url(%{project: %{account: account} = project, pull_request_number: number}) when is_integer(number) do
    app_url([account.name, project.name, "tests", "coverage", "pulls", number])
  end

  defp coverage_url(%{project: %{account: account} = project, sha: sha}) do
    app_url([account.name, project.name, "tests", "coverage", "commits", sha])
  end

  defp app_url(segments) do
    path =
      Enum.map_join(segments, fn segment ->
        "/" <> URI.encode(Phoenix.Param.to_param(segment), &URI.char_unreserved?/1)
      end)

    Phoenix.VerifiedRoutes.unverified_url(Tuist.Web.endpoint(), path)
  end

  defp cancel_competing_jobs(current_job_id, project_id, git_ref) do
    worker = inspect(__MODULE__, structs: false)
    project_id_str = to_string(project_id)

    competing_jobs =
      Oban.Job
      |> where([j], j.worker == ^worker)
      |> where([j], j.state == "executing")
      |> where([j], j.id != ^current_job_id)
      |> where([j], fragment("?->>'project_id' = ?", j.args, ^project_id_str))
      |> where([j], fragment("?->>'git_ref' = ?", j.args, ^git_ref))
      |> Repo.all()

    Enum.each(competing_jobs, fn job ->
      Oban.cancel_job(job.id)
    end)
  end
end
