defmodule Tuist.Sandboxes.SimulatorDevices do
  @moduledoc """
  The iOS devices an account is likely to ask for next, which picks the spares
  on its simulator Mac (`Tuist.Sandboxes.Simulators.refill_warm/0`).

  The devices of its simulators of the last 14 days come first, then those of
  its test runs, each most-used first. An account's most-used test device of
  two weeks was on average 66% of its test runs in the next two, and its two
  most-used 75%, against 17% for the most common device of all accounts (682
  accounts, production, December 2026).
  """
  import Ecto.Query

  alias Tuist.ClickHouseRepo
  alias Tuist.Projects.Project
  alias Tuist.Repo

  @history_days 14
  # Bounds the read for accounts with tens of thousands of runs.
  @max_test_runs 1000

  @creates_query """
  SELECT device_type
  FROM simulator_creates
  WHERE platform = 'ios'
    AND account_id = {account_id:Int64}
    AND outcome = 'ready'
    AND NOT probe
    AND device_type IN {devices:Array(String)}
    AND inserted_at >= now() - toIntervalDay({history_days:UInt32})
  GROUP BY device_type
  ORDER BY count() DESC, max(inserted_at) DESC
  """

  @test_runs_query """
  SELECT name
  FROM test_run_destinations
  WHERE platform = 'ios_simulator'
    AND name IN {devices:Array(String)}
    AND test_run_id IN (
      SELECT id
      FROM test_runs
      WHERE project_id IN {project_ids:Array(Int64)}
        AND ran_at >= now() - toIntervalDay({history_days:UInt32})
      ORDER BY ran_at DESC
      LIMIT {max_test_runs:UInt32}
    )
  GROUP BY name
  ORDER BY uniqExact(test_run_id) DESC, name
  """

  @doc """
  The account's devices among `devices`, likeliest first, or an error when
  ClickHouse did not answer. A test run can name a device the Macs lack, such
  as one a customer named, so only `devices` count.
  """
  def for_account(account_id, devices) do
    project_ids = Repo.all(from(p in Project, where: p.account_id == ^account_id, select: p.id))
    params = %{devices: devices, history_days: @history_days}

    with {:ok, created} <- names(@creates_query, Map.put(params, :account_id, account_id)),
         {:ok, tested} <-
           names(@test_runs_query, Map.merge(params, %{project_ids: project_ids, max_test_runs: @max_test_runs})) do
      {:ok, Enum.uniq(created ++ tested)}
    end
  end

  defp names(query, params) do
    with {:ok, %{rows: rows}} <- ClickHouseRepo.query(query, params), do: {:ok, List.flatten(rows)}
  end
end
