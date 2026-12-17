defmodule TuistTestSupport.TestReports do
  @moduledoc """
  For tests posting Mix test reports, which the server answers once stored and
  writes in `Tuist.Tests.Workers.IngestTestReportWorker`: `stub_storage/0`
  keeps the stored reports in memory for the calling test, and `write_all/0`
  runs the jobs enqueued so far, as a node consuming `:test_reports` would.
  """
  import ExUnit.Assertions

  alias Tuist.Storage
  alias Tuist.Tests.Workers.IngestTestReportWorker

  def stub_storage do
    {:ok, objects} = Agent.start_link(fn -> %{} end)

    Mimic.stub(Storage, :put_object, fn key, content, _actor -> Agent.update(objects, &Map.put(&1, key, content)) end)

    Mimic.stub(Storage, :get_object, fn key, _actor ->
      case Agent.get(objects, &Map.get(&1, key)) do
        nil -> {:error, :not_found}
        content -> {:ok, content}
      end
    end)

    Mimic.stub(Storage, :delete_object, fn key, _actor -> Agent.update(objects, &Map.delete(&1, key)) end)

    objects
  end

  def write_all(order \\ & &1) do
    [worker: IngestTestReportWorker]
    |> Keyword.put(:repo, Tuist.Repo)
    |> Oban.Testing.all_enqueued()
    |> order.()
    |> Enum.each(fn job ->
      assert :ok = Oban.Testing.perform_job(IngestTestReportWorker, job.args, meta: job.meta, repo: Tuist.Repo)
      Tuist.Repo.delete!(job)
    end)
  end
end
