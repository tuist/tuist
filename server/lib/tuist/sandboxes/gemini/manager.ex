defmodule Tuist.Sandboxes.Gemini.Manager do
  @moduledoc """
  Keeps one `Tuist.Sandboxes.Gemini.Poller` running per enabled Gemini Managed
  Agents environment across the cluster. Mirrors
  `Tuist.Sandboxes.Anthropic.Manager`.
  """
  use GenServer

  alias Tuist.FeatureFlags
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.Gemini.Poller

  require Logger

  @poller_supervisor Tuist.Sandboxes.Gemini.PollerSupervisor
  @interval to_timeout(second: 30)
  @stop_timeout to_timeout(second: 5)

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  def reconcile(server \\ __MODULE__), do: GenServer.call(server, :reconcile)

  def notify_changed(server \\ __MODULE__) do
    if Process.whereis(server), do: GenServer.cast(server, :reconcile)
    :ok
  end

  @impl GenServer
  def init(opts) do
    send(self(), :reconcile)
    {:ok, %{interval: Keyword.get(opts, :interval, @interval)}}
  end

  @impl GenServer
  def handle_cast(:reconcile, state) do
    do_reconcile()
    {:noreply, state}
  end

  @impl GenServer
  def handle_info(:reconcile, state) do
    do_reconcile()
    Process.send_after(self(), :reconcile, state.interval)
    {:noreply, state}
  end

  def handle_info(_message, state), do: {:noreply, state}

  @impl GenServer
  def handle_call(:reconcile, _from, state) do
    do_reconcile()
    {:reply, :ok, state}
  end

  defp do_reconcile do
    enabled =
      :gemini_managed_agents
      |> Sandboxes.list_enabled_agent_environments()
      |> Enum.filter(&FeatureFlags.sandboxes_enabled?(&1.account))
      |> Enum.map(& &1.id)

    Enum.each(enabled, &start_poller/1)

    Poller.running_agent_environment_ids()
    |> Enum.reject(&(&1 in enabled))
    |> Enum.each(&stop_poller/1)
  rescue
    error ->
      Logger.error("sandboxes: gemini poller reconciliation failed", reason: Exception.message(error))
  end

  defp start_poller(agent_environment_id) do
    case DynamicSupervisor.start_child(@poller_supervisor, {Poller, agent_environment_id: agent_environment_id}) do
      {:ok, _pid} ->
        :ok

      :ignore ->
        :ok

      {:error, {:already_started, _pid}} ->
        :ok

      {:error, reason} ->
        Logger.error("sandboxes: failed to start gemini poller",
          agent_environment_id: agent_environment_id,
          reason: inspect(reason)
        )
    end
  end

  defp stop_poller(agent_environment_id) do
    case Poller.whereis(agent_environment_id) do
      nil -> :ok
      pid -> stop(pid)
    end
  end

  defp stop(pid) do
    GenServer.stop(pid, :normal, @stop_timeout)
  catch
    :exit, _reason -> :ok
  end
end
