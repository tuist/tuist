defmodule TuistWeb.CheckGraph.Steps do
  @moduledoc """
  The one graph of a check run, from the targets its machines report.

  A run has a `Tuist.Checks.Job` for each target its triggers ask for, on a
  machine of its own. Those machines often need the same dependencies, so a
  target several of them report is one step. A target built for two systems is
  two, as those are two results, and then every step names its system.

  A step is a `Tuist.Checks.Target` as a map, with:

  - `target_id`: the step's ID, which the page and its address use.
  - `target`: what the machine reported, or nil when it reported nothing.
  - `job`: the machine whose result the step shows.
  - `requested_by`: the jobs that asked for it, or none for a dependency.
  - `note`: `:waiting` for a machine or `:preparing` one.

  Each target a trigger asks for is drawn from the start, also when its machine
  never reports anything, as for a repository without a connected project.
  """

  alias Tuist.Checks.Job
  alias Tuist.Checks.Target
  alias TuistWeb.CheckGraph

  @done [:passed, :cached]
  @affected "affected:"

  @doc "The steps of `jobs`, whose targets are in `targets` by job ID."
  def build(jobs, targets) do
    several_systems? = jobs |> Enum.uniq_by(&system/1) |> length() > 1

    jobs
    |> Enum.flat_map(fn job ->
      name = if several_systems?, do: &"#{&1} (#{system(job)})", else: & &1
      job |> steps(Map.get(targets, job.id, [])) |> Enum.map(&rename(&1, name))
    end)
    |> Enum.group_by(& &1.target_id)
    |> Enum.sort()
    |> Enum.map(fn {_id, steps} -> merge(steps) end)
  end

  @doc "Whether the ID is of the tests a change affects, before a machine says which those are."
  def affected?(id), do: String.starts_with?(id, @affected)

  @doc "Splits a step's ID into the target's and its system, which is nil when the run has only one."
  def split_system(id) do
    case Regex.run(~r/\A(.*) \(([^()]*)\)\z/s, id) do
      [_, target_id, system] -> {target_id, system}
      nil -> {id, nil}
    end
  end

  @doc "The name of the system a job builds for, with what else its configuration sets."
  def system(%Job{configuration: configuration}) do
    flags = for {name, value} <- Enum.sort(configuration["flags"] || %{}), do: "#{name}=#{value}"

    [os(configuration["os"]), configuration["platform"] | (configuration["tokens"] || []) ++ flags]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(", ")
    # What would read as part of the target's path, or end the name early.
    |> String.replace(~r"[/:()]+", "-")
  end

  def macos?(%Job{configuration: %{"os" => os}}), do: os in ["macos", "darwin"]

  defp os(os) when os in ["macos", "darwin"], do: "macOS"
  defp os("linux"), do: "Linux"
  defp os(os), do: os

  defp steps(job, targets) do
    requested = job.target || @affected <> job.id
    steps = reported(job, targets, requested)

    # A machine can fail without a target that did, such as when it is lost or
    # a script it runs before Struo fails. The requested target then says so.
    unexplained? = job.status == "failed" and not Enum.any?(steps, &(&1.status == :failed))

    steps =
      if missing?(job, steps, requested, unexplained?),
        do: [missing(requested, job, steps) | steps],
        else: steps

    asked_for = if job.target, do: [], else: roots(steps)

    Enum.map(steps, fn step ->
      cond do
        step.target_id == requested -> %{step | requested_by: [job], status: requested_status(step, job, unexplained?)}
        step.target_id in asked_for -> %{step | requested_by: [job]}
        true -> step
      end
    end)
  end

  defp reported(job, targets, requested) do
    {found, others} = Enum.split_with(targets, &(&1.target_id == requested))
    targets = Enum.map(found, &wait_for_roots(&1, others)) ++ others
    resolved = CheckGraph.resolve(targets, Job.finished?(job))
    for {target, shown} <- Enum.zip(targets, resolved), do: %{step(shown, job) | target: target}
  end

  defp missing?(job, steps, requested, unexplained?) do
    not Enum.any?(steps, &(&1.target_id == requested)) and (job.target != nil or steps == [] or unexplained?)
  end

  defp step(target, job) do
    target
    |> Map.take([:target_id, :kind, :deps, :generated_by, :status, :started_at, :finished_at, :log_bytes])
    |> Map.merge(%{target: nil, job: job, requested_by: [], note: nil})
  end

  # What `struo run` starts isn't in the plan of what it needs first.
  defp wait_for_roots(%{deps: []} = target, others), do: %{target | deps: roots(others)}
  defp wait_for_roots(target, _others), do: target

  defp roots(targets) do
    waiting = targets |> Enum.flat_map(& &1.deps) |> MapSet.new()
    for %{target_id: id} <- targets, id not in waiting, do: id
  end

  defp missing(id, job, steps) do
    {status, note} = missing_status(job)

    %Target{
      target_id: id,
      deps: roots(steps),
      status: status,
      started_at: if(is_nil(note), do: job.started_at),
      finished_at: job.finished_at
    }
    |> step(job)
    |> Map.put(:note, note)
  end

  defp missing_status(%Job{status: "queued"}), do: {:queued, :waiting}
  # Only a job with a token can report, so another one is never heard from.
  defp missing_status(%Job{status: "running", token_id: nil}), do: {:running, nil}
  defp missing_status(%Job{status: "running"}), do: {:queued, :preparing}
  defp missing_status(%Job{status: "passed"}), do: {:passed, nil}
  defp missing_status(%Job{status: "failed"}), do: {:failed, nil}
  defp missing_status(%Job{}), do: {:not_run, nil}

  defp requested_status(_step, _job, true), do: :failed
  # The machine says it passed, so only its last events were lost.
  defp requested_status(%{status: :not_run}, %Job{status: "passed"}, _unexplained?), do: :passed
  defp requested_status(%{status: status}, _job, _unexplained?), do: status

  defp rename(step, name) do
    %{
      step
      | target_id: name.(step.target_id),
        deps: Enum.map(step.deps, name),
        generated_by: step.generated_by && name.(step.generated_by)
    }
  end

  defp merge([step]), do: step

  defp merge(steps) do
    %{
      Enum.min_by(steps, &rank/1)
      | deps: steps |> Enum.flat_map(& &1.deps) |> Enum.uniq(),
        kind: Enum.find_value(steps, & &1.kind),
        generated_by: Enum.find_value(steps, & &1.generated_by),
        requested_by: Enum.flat_map(steps, & &1.requested_by)
    }
  end

  # A dependency is done once one machine has it. What two jobs asked for, such
  # as to build and to test it, is done when both are.
  defp rank(%{status: :failed}), do: 0
  defp rank(%{status: :running}), do: 1
  defp rank(%{status: :queued, requested_by: [_ | _]}), do: 2
  defp rank(%{status: :not_run, requested_by: [_ | _]}), do: 3
  defp rank(%{status: status}) when status in @done, do: if(status == :passed, do: 4, else: 5)
  defp rank(%{status: :queued}), do: 6
  defp rank(%{status: :not_run}), do: 7
end
