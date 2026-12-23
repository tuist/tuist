defmodule Tuist.Sandboxes.Workers.PruneEgressChangesWorker do
  @moduledoc "Deletes egress change records (`Tuist.Sandboxes.EgressChange`) older than a year."

  use Oban.Worker, queue: :default, max_attempts: 3

  import Ecto.Query

  alias Tuist.Repo
  alias Tuist.Sandboxes.EgressChange

  @retention_days 365

  @impl Oban.Worker
  def perform(_job) do
    cutoff = DateTime.add(DateTime.utc_now(), -@retention_days, :day)
    old = from change in EgressChange, where: change.inserted_at < ^cutoff, select: change.id, limit: 1_000
    {deleted, _} = Repo.delete_all(from change in EgressChange, where: change.id in subquery(old))
    if deleted == 1_000, do: {:snooze, 1}, else: :ok
  end
end
