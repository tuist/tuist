defmodule TuistWeb.CheckGraph.Groups do
  @moduledoc """
  What `TuistWeb.CheckGraph` draws of a check job's targets.

  A real build has hundreds of targets, and nearly all are generated: Struo
  turns each third-party package into targets of its own. A graph of more than
  40 targets draws those as one group for each declared target that generated
  them. If that still leaves too many, the targets furthest from the requested
  one are grouped by folder. A group stands for all its targets, so none are
  left out.
  """

  alias TuistWeb.CheckGraph.Layout

  @max_single 40

  @doc """
  Returns the nodes and the ID of the node that stands for each target. A node
  of one target is the target with `members: nil`; a group's `members` are its
  targets.
  """
  def build(targets, max_single \\ @max_single)

  def build(targets, max_single) when length(targets) <= max_single,
    do: {Enum.map(targets, &single/1), Map.new(targets, &{&1.target_id, &1.target_id})}

  def build(targets, max_single) do
    depths = Layout.depths(targets)
    {generated, declared} = split_generated(targets, depths)
    {near, far} = split_far(declared, depths, max_single)

    folders = Enum.group_by(far, &folder(&1.target_id))
    groups = Enum.reject(Map.merge(generated, folders), fn {_id, members} -> match?([_], members) end)
    grouped = for {_id, members} <- groups, target <- members, into: MapSet.new(), do: target.target_id
    singles = Enum.reject(near ++ far ++ Enum.concat(Map.values(generated)), &(&1.target_id in grouped))

    node_ids =
      Map.merge(
        Map.new(singles, &{&1.target_id, &1.target_id}),
        for({id, members} <- groups, target <- members, into: %{}, do: {target.target_id, id})
      )

    nodes = Enum.map(singles, &single/1) ++ Enum.map(groups, fn {id, members} -> group(id, members) end)
    {connect(nodes, node_ids, depths), node_ids}
  end

  # By the declared target that generated them, which joins its group: it only
  # collects them. The targets generated along with a requested one are what
  # the job is about, as in a repository whose package manifest declares all
  # its targets, so they stay.
  defp split_generated(targets, depths) do
    owners = for %{generated_by: owner} <- targets, is_binary(owner), into: MapSet.new(), do: owner
    owner = fn target -> target.generated_by || if(target.target_id in owners, do: target.target_id) end
    requested = for target <- targets, depths[target.target_id] == 0, into: MapSet.new(), do: owner.(target)

    {generated, declared} =
      Enum.split_with(targets, fn target ->
        owner = owner.(target)
        owner != nil and owner not in requested
      end)

    {Enum.group_by(generated, &"generated:#{owner.(&1)}"), declared}
  end

  defp split_far(targets, _depths, max) when length(targets) <= max, do: {targets, []}

  # Whole steps, so that a group never holds a few of the targets drawn next to
  # it. What failed stays in view.
  defp split_far(targets, depths, max) do
    {failed, rest} = Enum.split_with(targets, &(&1.status == :failed))
    {failed, more_failed} = Enum.split(failed, max)

    {near, far, _full?} =
      rest
      |> Enum.group_by(&depths[&1.target_id])
      |> Enum.sort()
      |> Enum.reduce({failed, more_failed, false}, fn {_depth, step}, {near, far, full?} ->
        if full? or length(near) + length(step) > max,
          do: {near, step ++ far, true},
          else: {step ++ near, far, false}
      end)

    {near, far}
  end

  # `server/lib/core` and `//server/lib:core` are both in server.
  defp folder(id) do
    case id |> String.trim_leading("/") |> String.split(["/", ":"], parts: 2) do
      [folder, _rest] -> "folder:#{folder}"
      [_name] -> "folder:"
    end
  end

  defp single(target), do: target |> Map.from_struct() |> Map.put(:members, nil)

  defp group(id, members) do
    %{
      target_id: id,
      kind: nil,
      deps: Enum.flat_map(members, & &1.deps),
      status: group_status(MapSet.new(members, & &1.status)),
      started_at: nil,
      finished_at: nil,
      members: members
    }
  end

  defp group_status(statuses) do
    cond do
      :failed in statuses -> :failed
      :not_run in statuses -> :not_run
      MapSet.equal?(statuses, MapSet.new([:queued])) -> :queued
      :running in statuses or :queued in statuses -> :running
      :passed in statuses -> :passed
      true -> :cached
    end
  end

  # Groups can wait for each other, which their targets can't. A group is as
  # far from the requested target as its furthest target, and only waits for
  # what is further.
  defp connect(nodes, node_ids, depths) do
    furthest =
      Enum.reduce(depths, %{}, fn {id, depth}, furthest -> Map.update(furthest, node_ids[id], depth, &max(&1, depth)) end)

    for node <- nodes do
      deps =
        for dep <- node.deps, id = node_ids[dep], furthest[id] > furthest[node.target_id], uniq: true, do: id

      %{node | deps: deps}
    end
  end
end
