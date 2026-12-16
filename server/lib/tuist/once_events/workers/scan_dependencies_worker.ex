defmodule Tuist.OnceEvents.Workers.ScanDependenciesWorker do
  @moduledoc "Refreshes due OSV evidence independently of build ingestion."

  use Oban.Worker,
    queue: :dependency_scans,
    max_attempts: 1,
    unique: [period: :infinity, states: [:available, :executing, :scheduled]]

  import Ecto.Query

  alias Tuist.OnceEvents
  alias Tuist.OnceEvents.DependencyScan
  alias Tuist.OnceEvents.OSV
  alias Tuist.OnceEvents.Run
  alias Tuist.Repo

  @batch_size 64
  @concurrency 8
  @lookup_timeout to_timeout(second: 25)
  @advisory_limit 200

  @impl Oban.Worker
  def timeout(_job), do: to_timeout(minute: 4)

  @impl Oban.Worker
  def perform(_job) do
    now = DateTime.utc_now(:second)

    scans =
      Repo.all(
        from s in DependencyScan,
          join: r in Run,
          on: r.id == s.once_run_id,
          where: s.next_scan_at <= ^now,
          order_by: [s.next_scan_at, s.id],
          limit: @batch_size,
          select: {s, r.project_id, r.run_id}
      )

    scans
    |> Task.async_stream(fn {scan, _, _} -> OSV.lookup(scan.coordinate) end,
      max_concurrency: @concurrency,
      timeout: @lookup_timeout,
      on_timeout: :kill_task
    )
    |> Stream.zip(scans)
    |> Enum.map(&store_result/1)
    |> Enum.uniq()
    |> Enum.each(fn
      {project_id, run_id} -> OnceEvents.notify_inventory_updated(project_id, run_id)
      nil -> :ok
    end)
  end

  defp store_result({result, {scan, project_id, run_id}}) do
    {status, found} =
      case result do
        {:ok, evidence} -> evidence
        {:exit, _reason} -> {:failed, %{}}
      end

    now = DateTime.utc_now(:second)

    {advisories, retry_seconds} =
      if status == :ok do
        {found, 86_400}
      else
        # Failure cannot retract earlier findings. Bound evidence accumulated across partial responses.
        previous = Map.new(scan.advisories, &{&1["id"], &1})

        additional =
          found |> Map.drop(Map.keys(previous)) |> Enum.sort() |> Enum.take(@advisory_limit - map_size(previous))

        {Map.merge(previous, Map.new(additional)), 3_600}
      end

    {updated, _} =
      Repo.update_all(from(s in DependencyScan, where: s.id == ^scan.id and s.next_scan_at == ^scan.next_scan_at),
        set: [
          status: if(status == :ok, do: "succeeded", else: "failed"),
          advisories: advisories |> Map.values() |> Enum.sort_by(& &1["id"]),
          database: OSV.database(),
          scanned_at: now,
          next_scan_at: DateTime.add(now, retry_seconds, :second)
        ]
      )

    if updated > 0, do: {project_id, run_id}
  end
end
