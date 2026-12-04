defmodule LuftServer.Home.Worker do
  @moduledoc "Durable home regeneration; repeated and superseded jobs cannot replace newer output."
  use Oban.Worker, queue: :homes, max_attempts: 1

  @impl Oban.Worker
  def perform(%Oban.Job{args: args}), do: LuftServer.Home.generate(args)

  @impl Oban.Worker
  def timeout(_job), do: :timer.minutes(2)
end
