defmodule LuftServer.Home.PruneWorker do
  @moduledoc "Removes expired generated text and dormant personal-home state in bounded batches."
  use Oban.Worker, queue: :homes, max_attempts: 3, unique: [period: 60, states: :incomplete]

  import Ecto.Query

  alias LuftServer.Home.Snapshot
  alias LuftServer.Home.State
  alias LuftServer.Repo

  @impl Oban.Worker
  def perform(_) do
    now = DateTime.utc_now(:second)
    expired = from s in Snapshot, where: s.expires_at <= ^now, select: s.id, limit: 500

    dormant =
      from s in State,
        where: s.updated_at < ^DateTime.add(now, -30, :day),
        select: s.id,
        limit: 500

    {snapshots, _} = Repo.delete_all(from s in Snapshot, where: s.id in subquery(expired))
    {states, _} = Repo.delete_all(from s in State, where: s.id in subquery(dormant))
    if snapshots == 500 or states == 500, do: {:snooze, 1}, else: :ok
  end
end
