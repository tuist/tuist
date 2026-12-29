defmodule Tuist.Kura.Workers.ProvisionOnDemandWorker do
  @moduledoc """
  Brings up an account's Kura instance as soon as an authenticated cache
  request reaches the shared activation gateway with no instance serving.

  The activation gateway and legacy cache-endpoint resolution enqueue this
  when there is no serving Kura endpoint. Without it a returning account waited
  for its demand to leave the node's buffer (flushed every minute) and then for the reconciler tick (also
  every minute) before its instance even started coming back. This runs the
  same provisioning rules for that one account at once
  (`Tuist.Kura.Lifecycle.provision_account/2`), applies each instance that is
  coming up (`Tuist.Kura.Reconciler.reconcile_server/1`), and hands each to
  `Tuist.Kura.Workers.AwaitActivationWorker`. The tick stays the authority and
  converges anything this misses.

  At most one job per account runs in any five seconds. Every client of an
  account asks while it has no endpoint, a CI fleet included, and an account
  refused for capacity keeps asking; each extra pass would take the region's
  admission lock only to reach the same answer. That limit is a
  `Tuist.JobClaims` claim rather than Oban's `unique`, because this is
  enqueued from cache requests.
  """
  use Oban.Worker,
    queue: :kura_provisioning,
    max_attempts: 1

  alias Tuist.Accounts.Account
  alias Tuist.Environment
  alias Tuist.JobClaims
  alias Tuist.Kura.Lifecycle
  alias Tuist.Kura.Reconciler
  alias Tuist.Kura.Workers.AwaitActivationWorker

  @doc """
  `traffic: true` for a request that will move bytes (the activation gateway),
  so the provision also stamps the traffic clock that returns an `:idle`
  archival. Endpoint resolution enqueues without it.
  """
  def enqueue(%Account{id: account_id}, opts \\ []) do
    %{
      account_id: account_id,
      requested_at: DateTime.to_iso8601(DateTime.utc_now()),
      traffic: Keyword.get(opts, :traffic, false)
    }
    |> new()
    |> JobClaims.insert("kura_provision_on_demand:#{account_id}", 5)
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"account_id" => account_id, "requested_at" => requested_at} = args}) do
    if Environment.kura_control_plane?() do
      {:ok, requested_at, _offset} = DateTime.from_iso8601(requested_at)
      {:ok, servers} = Lifecycle.provision_account(account_id, requested_at, traffic: Map.get(args, "traffic", false))

      Enum.each(servers, fn server ->
        :ok = Reconciler.reconcile_server(server)
        {:ok, _job} = AwaitActivationWorker.enqueue(server)
      end)
    end

    :ok
  end
end
