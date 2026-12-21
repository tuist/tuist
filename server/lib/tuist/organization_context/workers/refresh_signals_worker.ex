defmodule Tuist.OrganizationContext.Workers.RefreshSignalsWorker do
  @moduledoc false
  use Oban.Worker, max_attempts: 3

  alias Tuist.OrganizationContext.Signals

  @impl Oban.Worker
  def perform(_job), do: Signals.refresh()
end
