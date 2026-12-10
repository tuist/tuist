defmodule Tuist.Runners.WarmSimulators do
  @moduledoc """
  The iOS simulators customer CI uses on each macOS runner image, ranked, so
  a Layer 1 bundle build warms the ones that are used
  (`infra/macos-xcode-image/warm-simulators.sh`).

  `sync/0` counts the iOS simulator destinations of the last
  14 days' test runs that ran on our macOS runners, per bundle, and writes
  them to the `tuist-runner-warm-simulators` ConfigMap in the runners
  namespace. Each bundle is a key (`bundle-27`), and its value lists devices
  most-used first as `<runtime>|<device name>` entries separated by `;`
  (`iOS-26-5|iPhone 17e;iOS-26-5|iPhone 17 Pro Max`), the format
  `warm-simulators.sh` takes. A run counts a device once however many test
  runs it reported on it, since only a job's first boot of a device is cold.
  Ties go to the device more accounts use.

  A test run belongs to a bundle through the RunnerPool its job ran on: the
  Tahoe pools are named `…-bundle-27…` and other macOS releases' `…-b27-macos-27…`
  (`Tuist.Runners.Catalog.pool_name/1`). Both are the `bundle-27` image tag
  and hold the same Xcodes and runtimes, so they share one list.

  The list holds more devices than a build warms. The build takes the first
  ones its image holds, up to its disk budget, so a device on a runtime the
  image lacks or with a name a customer gave it is skipped.
  """
  import Ecto.Query

  alias Tuist.ClickHouseRepo
  alias Tuist.Environment
  alias Tuist.Kubernetes.Client
  alias Tuist.Runners.Job
  alias Tuist.Tests.Test
  alias Tuist.Tests.TestRunDestination

  require Logger

  @config_map "tuist-runner-warm-simulators"
  @window_days 14
  @devices_per_bundle 12

  def config_map_name, do: @config_map

  @doc """
  Writes the ConfigMap from current usage. Leaves it as it is when no bundle
  has usage, so an empty window or a query failure never clears the lists.
  """
  def sync do
    case Environment.runner_macos_bundles() do
      [] ->
        :ok

      _bundles ->
        case sets() do
          sets when map_size(sets) == 0 -> :ok
          sets -> record(Environment.runners_namespace(), sets)
        end
    end
  end

  @doc "Each bundle's devices, most-used first, encoded as the ConfigMap holds them."
  def sets do
    since = DateTime.add(DateTime.utc_now(), -@window_days, :day)

    jobs =
      from(j in Job,
        where: j.platform == "macos" and j.workflow_run_id != 0 and j.enqueued_at > ^since,
        distinct: true,
        select: %{run_id: fragment("toString(?)", j.workflow_run_id), fleet_name: j.fleet_name}
      )

    from(t in Test,
      join: j in subquery(jobs),
      on: j.run_id == t.ci_run_id,
      join: d in TestRunDestination,
      on: d.test_run_id == t.id,
      where:
        t.is_ci and t.ci_provider == "github" and t.build_system == "xcode" and t.ran_at > ^since and
          d.platform == "ios_simulator",
      group_by: [j.fleet_name, d.name, d.os_version],
      select: %{
        fleet_name: j.fleet_name,
        name: d.name,
        os_version: d.os_version,
        run_ids: fragment("groupUniqArray(?)", t.ci_run_id),
        account_ids: fragment("groupUniqArray(?)", t.account_id)
      }
    )
    |> ClickHouseRepo.all()
    |> rank()
  end

  @doc false
  # Rows are per pool, device and OS version; a bundle merges its pools'
  # rows, so a run on two pools of a bundle (a re-run) counts once.
  def rank(rows) do
    rows
    |> Enum.flat_map(fn row ->
      with bundle when is_binary(bundle) <- bundle(row.fleet_name),
           runtime when is_binary(runtime) <- runtime(row.os_version),
           true <- entry_name?(row.name) do
        [{bundle, {runtime, row.name}, row.run_ids, row.account_ids}]
      else
        _ -> []
      end
    end)
    |> Enum.group_by(&elem(&1, 0))
    |> Map.new(fn {bundle, entries} ->
      devices =
        entries
        |> Enum.group_by(&elem(&1, 1))
        |> Enum.map(fn {{runtime, name}, device_entries} ->
          runs = device_entries |> Enum.flat_map(&elem(&1, 2)) |> MapSet.new() |> MapSet.size()
          accounts = device_entries |> Enum.flat_map(&elem(&1, 3)) |> MapSet.new() |> MapSet.size()
          {runtime, name, runs, accounts}
        end)
        |> Enum.sort_by(fn {runtime, name, runs, accounts} -> {-runs, -accounts, runtime, name} end)
        |> Enum.take(@devices_per_bundle)

      {bundle, Enum.map_join(devices, ";", fn {runtime, name, _, _} -> "#{runtime}|#{name}" end)}
    end)
  end

  # `…-bundle-27`, `…-bundle-27-16vcpu-48gb`, `…-bundle-27-candidate` and
  # `…-b27-macos-27` are all bundle-27. Single-Xcode pools (`…-27-2`) are none.
  defp bundle(fleet_name) do
    case Regex.run(~r/-(?:bundle-([a-z0-9]+)|b([0-9]+)-macos-[0-9]+)(?:-|$)/, fleet_name) do
      [_, name] -> "bundle-" <> name
      [_, "", major] -> "bundle-" <> major
      _ -> nil
    end
  end

  # Simulator runtimes are per minor version: iOS 26.5 is `iOS-26-5`.
  defp runtime(os_version) do
    case Regex.run(~r/^([0-9]+)\.([0-9]+)(?:\.[0-9]+)?$/, os_version) do
      [_, major, minor] -> "iOS-#{major}-#{minor}"
      _ -> nil
    end
  end

  # The list separates entries with `;` and runtime from name with `|`.
  defp entry_name?(name), do: name != "" and not String.contains?(name, [";", "|", "\n"])

  # A server-side apply of the whole data map drops the keys of bundles that
  # no longer have usage.
  defp record(namespace, sets) do
    case Client.apply(%{
           "apiVersion" => "v1",
           "kind" => "ConfigMap",
           "metadata" => %{
             "name" => @config_map,
             "namespace" => namespace,
             "labels" => %{"tuist.dev/managed-by" => "server"}
           },
           "data" => sets
         }) do
      {:ok, _} ->
        :ok

      {:error, reason} = error ->
        Logger.warning("Could not write #{@config_map}: #{inspect(reason)}")
        error
    end
  end
end
