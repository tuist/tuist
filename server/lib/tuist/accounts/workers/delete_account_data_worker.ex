defmodule Tuist.Accounts.Workers.DeleteAccountDataWorker do
  @moduledoc """
  Delete command events only after the account deletion commits. ClickHouse
  mutations cannot be rolled back with the PostgreSQL transaction.
  """
  use Oban.Worker, queue: :storage_retention

  alias Tuist.CommandEvents

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"project_ids" => ids}}), do: CommandEvents.delete_events_for_project_ids(ids)
end
