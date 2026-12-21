defmodule Tuist.Bundles.Workers.BundleThresholdWorker do
  @moduledoc false

  use Oban.Worker

  import Ecto.Query

  alias Tuist.Bundles
  alias Tuist.Bundles.Bundle
  alias Tuist.Bundles.BundleThreshold
  alias Tuist.Environment
  alias Tuist.GitHub.Client
  alias Tuist.Oban.Run
  alias Tuist.Projects
  alias Tuist.Repo
  alias Tuist.Utilities.ByteFormatter
  alias Tuist.VCS

  @check_name "tuist/bundle-size"

  # Bounds the fallback in `resolve_bundle/1` that still reads the bundle back.
  @not_found_snooze_seconds 5
  @not_found_max_runs 5

  @impl Oban.Worker
  def perform(%Oban.Job{id: job_id, args: %{"project_id" => project_id, "git_commit_sha" => git_commit_sha} = args} = job) do
    # Runs, snoozes included (`Tuist.Oban.Run`): a snooze spends no attempt.
    run = Run.number(job)
    cancel_competing_jobs(job_id, args)

    with {:ok, bundle} <- resolve_bundle(args),
         true <- should_run?(bundle),
         project = Projects.get_project_by_id(project_id),
         true <- project != nil,
         project = Repo.preload(project, [:account, vcs_connection: :github_app_installation]),
         true <- Projects.has_vcs_connection?(project),
         %{} <- VCS.github_app_credentials(project.vcs_connection.github_app_installation) do
      thresholds = Bundles.get_project_bundle_thresholds(project)

      if Enum.empty?(thresholds) do
        :ok
      else
        result = Bundles.evaluate_project_thresholds(project, bundle)
        head_sha = resolve_head_sha(project, bundle, git_commit_sha)
        post_check_run(project, bundle, head_sha, result)
      end
    else
      {:error, :not_found} when run < @not_found_max_runs ->
        {:snooze, @not_found_snooze_seconds}

      _ ->
        :ok
    end
  end

  # The bundle is written through `Tuist.IngestRepo` and read back through
  # `Tuist.ClickHouseRepo`, a separate connection that does not always see the
  # row by the time this job runs. The upload already holds every field the
  # check reads, so it carries them on the job rather than reading them back.
  # Only those fields are populated here. `custom_tags` was the last field to be
  # carried, so a job that has it also carries `type` and `supported_platforms`.
  defp resolve_bundle(
         %{
           "bundle_id" => id,
           "bundle_name" => name,
           "git_commit_sha" => git_commit_sha,
           "git_ref" => git_ref,
           "install_size" => install_size,
           "download_size" => download_size,
           "custom_tags" => custom_tags
         } = args
       ) do
    {:ok,
     %Bundle{
       id: id,
       name: name,
       git_commit_sha: git_commit_sha,
       git_ref: git_ref,
       install_size: install_size,
       download_size: download_size,
       type: args["type"],
       supported_platforms: args["supported_platforms"],
       custom_tags: custom_tags
     }}
  end

  # Jobs enqueued before the bundle fields, or before its tags, were carried on
  # the job. Reading the bundle back gives tag-scoped thresholds the bundle's
  # tags instead of skipping them.
  defp resolve_bundle(%{"bundle_id" => id}), do: Bundles.get_bundle(id)

  defp should_run?(bundle) do
    bundle.git_commit_sha != nil &&
      bundle.git_ref != nil &&
      String.starts_with?(bundle.git_ref, "refs/pull/")
  end

  defp resolve_head_sha(project, bundle, fallback_sha) do
    with pr_number when is_integer(pr_number) <- VCS.pull_request_number_from_git_ref(bundle.git_ref),
         {:ok, %{"head" => %{"sha" => head_sha}}} <-
           Client.get_pull_request(%{
             repository_full_handle: project.vcs_connection.repository_full_handle,
             installation: project.vcs_connection.github_app_installation,
             pr_number: pr_number
           }) do
      head_sha
    else
      _ -> fallback_sha
    end
  end

  defp post_check_run(
         %{
           vcs_connection: %{github_app_installation: installation, repository_full_handle: repo_handle},
           account: %{name: account_name},
           name: project_name
         },
         bundle,
         git_commit_sha,
         result
       ) do
    bundle_url =
      Environment.app_url(path: "/#{account_name}/#{project_name}/bundles/#{bundle.id}")

    {conclusion, output} = build_check_run_output(result, bundle_url)

    params = %{
      repository_full_handle: repo_handle,
      installation: installation,
      name: @check_name,
      head_sha: git_commit_sha,
      status: "completed",
      conclusion: conclusion,
      output: output,
      details_url: bundle_url,
      # Ties the check run back to its bundle so the `requested_action`
      # webhook can resolve the project it belongs to. A repository can back
      # several Tuist projects, so the repository handle alone is ambiguous.
      external_id: bundle.id
    }

    params =
      if conclusion == "action_required" do
        Map.put(params, :actions, [
          %{
            label: "Accept",
            description: "Accept the bundle size increase",
            identifier: "accept_bundle_size"
          }
        ])
      else
        params
      end

    case Client.create_check_run(params) do
      {:ok, _} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  defp build_check_run_output(:ok, _bundle_url) do
    {"success",
     %{
       title: "Bundle size check passed",
       summary: "All bundle size thresholds are within acceptable limits."
     }}
  end

  defp build_check_run_output(
         {:violated, threshold, %{current_size: current_size, baseline_size: baseline_size, deviation: deviation}},
         bundle_url
       ) do
    metric_label =
      case threshold.metric do
        :install_size -> "Install size"
        :download_size -> "Download size"
      end

    change =
      if is_integer(threshold.deviation_bytes) do
        "+#{BundleThreshold.megabytes(current_size - baseline_size)} MB"
      else
        "+#{Float.round(deviation, 2)}%"
      end

    summary = """
    Bundle size threshold **#{threshold.name}** was exceeded.

    | Metric | Baseline | Current | Change |
    |--------|----------|---------|--------|
    | #{metric_label} | #{format_size(baseline_size, threshold)} | #{format_size(current_size, threshold)} | #{change} |

    **Threshold:** #{BundleThreshold.limit_label(threshold)} on `#{threshold.baseline_branch}`#{threshold_scope(threshold)}

    [View bundle details](#{bundle_url})
    """

    {"action_required",
     %{
       title: "Bundle size threshold exceeded",
       summary: String.trim(summary)
     }}
  end

  defp threshold_scope(threshold) do
    scopes =
      Enum.reject(
        [
          threshold.bundle_name && "bundle: #{threshold.bundle_name}",
          threshold.tag && "tag: #{threshold.tag}"
        ],
        &is_nil/1
      )

    if scopes == [], do: "", else: " (#{Enum.join(scopes, ", ")})"
  end

  defp format_size(size, %{deviation_bytes: bytes}) when is_integer(bytes), do: "#{BundleThreshold.megabytes(size)} MB"
  defp format_size(size, _threshold), do: ByteFormatter.format_bytes(size)

  defp cancel_competing_jobs(current_job_id, args) do
    worker = inspect(__MODULE__, structs: false)

    debounce_args = Map.take(args, ["project_id", "git_commit_sha"])

    competing_jobs =
      Oban.Job
      |> where([j], j.worker == ^worker)
      |> where([j], j.state == "executing")
      |> where([j], j.id != ^current_job_id)
      |> Repo.all()
      |> Enum.filter(fn job ->
        Map.take(job.args, ["project_id", "git_commit_sha"]) == debounce_args
      end)

    Enum.each(competing_jobs, fn job ->
      Oban.cancel_job(job.id)
    end)
  end
end
