defmodule Tuist.Snapshots.Workers.CommitChangedWorker do
  @moduledoc """
  Sends the `snapshot.changed` webhook event for a default-branch commit that
  changed or removed snapshots. `Tuist.Snapshots.refresh_commit/2` schedules
  it, moving it back while the commit's shards and sets still report, so one
  event covers them all.
  """
  use Oban.Worker,
    queue: :automation_notifications,
    max_attempts: 5,
    replace: [scheduled: [:scheduled_at]],
    unique: [
      keys: [:project_id, :git_commit_sha],
      states: [:available, :scheduled, :executing, :retryable, :completed],
      period: :infinity
    ]

  alias Tuist.Projects.Project
  alias Tuist.Repo
  alias Tuist.Snapshots
  alias Tuist.Webhooks
  alias Tuist.Webhooks.Dispatcher

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"project_id" => project_id, "git_commit_sha" => sha}}) do
    with %Project{} = project <- Repo.get(Project, project_id),
         # Checks for subscribers first: finding the commit's thread asks GitHub.
         [_ | _] <- Webhooks.list_endpoints_subscribed_to(project.account_id, "snapshot.changed"),
         {:ok, commit} <- Snapshots.get_commit(project, sha) do
      notify(Repo.preload(project, :account), commit)
    else
      _ -> :ok
    end
  end

  # A rerun started since: its result decides what the commit changed.
  defp notify(_project, %{status: "processing"}), do: {:snooze, 60}

  defp notify(project, commit) when commit.changed_count + commit.removed_count > 0 do
    thread_id = Snapshots.amp_thread_id(project, commit.git_commit_sha)
    Dispatcher.dispatch_snapshot_changed(project.account_id, Snapshots.webhook_object(project, commit, thread_id))
  end

  defp notify(_project, _commit), do: :ok
end
