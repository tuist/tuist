defmodule LuftServer.Home.PruneWorker do
  @moduledoc "Removes dormant personal-home state, and its snapshot, in bounded batches."
  use Oban.Worker, queue: :homes, max_attempts: 3, unique: [period: 60, states: :incomplete]

  import Ecto.Query

  alias LuftServer.Home.State
  alias LuftServer.Repo

  @impl Oban.Worker
  def perform(_) do
    dormant =
      from s in State,
        where: s.updated_at < ^DateTime.add(DateTime.utc_now(:second), -30, :day),
        select: s.id,
        limit: 500

    {states, _} = Repo.delete_all(from s in State, where: s.id in subquery(dormant))
    if states == 500, do: {:snooze, 1}, else: :ok
  end
end
