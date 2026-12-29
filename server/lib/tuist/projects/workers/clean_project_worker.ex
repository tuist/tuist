defmodule Tuist.Projects.Workers.CleanProjectWorker do
  @moduledoc false
  # We need to make sure that when there's a cleaning already happening for a given project
  # we don't schedule another one. Otherwise we might end up with a race condition.
  use Oban.Worker, unique: [keys: [:project_id], states: [:scheduled]]

  alias Tuist.CacheActionItems
  alias Tuist.Storage

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"project_id" => project_id}} = _job) do
    project = Tuist.Projects.get_project_by_id(project_id)

    if is_nil(project) do
      :ok
    else
      project_slug = "#{project.account.name}/#{project.name}"

      prefixes =
        for family <- ~w(cas builds tests) do
          Task.async(fn -> Storage.delete_all_objects("#{project_slug}/#{family}", project.account) end)
        end

      items = Task.async(fn -> CacheActionItems.delete_all_action_items(%{project: project}) end)
      results = Task.await_many([items | prefixes], :infinity)
      if Enum.any?(results, &match?({:error, _}, &1)), do: {:error, :incomplete_cleanup}, else: :ok
    end
  end
end
