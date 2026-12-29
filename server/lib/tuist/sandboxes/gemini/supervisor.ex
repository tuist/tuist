defmodule Tuist.Sandboxes.Gemini.Supervisor do
  @moduledoc """
  Supervision tree for the Gemini Managed Agents pollers: the task supervisor
  dispatches run on, the dynamic supervisor holding the `Poller`s this replica
  started, and the manager that reconciles the cluster's pollers against the
  database.
  """
  use Supervisor

  alias Tuist.Sandboxes.Gemini.Manager

  @task_supervisor Tuist.Sandboxes.Gemini.TaskSupervisor
  @poller_supervisor Tuist.Sandboxes.Gemini.PollerSupervisor

  def start_link(opts) do
    Supervisor.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  def task_supervisor, do: @task_supervisor
  def poller_supervisor, do: @poller_supervisor

  @impl Supervisor
  def init(_opts) do
    children = [
      {Task.Supervisor, name: @task_supervisor},
      {DynamicSupervisor, name: @poller_supervisor, strategy: :one_for_one},
      Manager
    ]

    Supervisor.init(children, strategy: :rest_for_one)
  end
end
