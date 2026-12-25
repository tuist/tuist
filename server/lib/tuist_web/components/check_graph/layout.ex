defmodule TuistWeb.CheckGraph.Layout do
  @moduledoc """
  Places a check job's targets for `TuistWeb.CheckGraph`: one column per step,
  what runs first on the left and the requested target on the right.

  It is a layered drawing. A dependency sits one column before the nearest
  target that waits for it, an edge a longer path already implies is left out,
  edges that cross a column get their own lane through it, and each column is
  ordered and shifted towards its neighbors to keep edges short.
  """

  @max_nodes 120
  @node_width 192
  @node_height 52
  @lane_height 12
  @column_gap 56
  @row_gap 16
  @sweeps 8

  def node_width, do: @node_width
  def node_height, do: @node_height

  @doc """
  Returns `nodes` (`%{target:, x:, y:}`), `edges` (`%{from:, to:, path:}`, from
  a dependency to what waits for it), `width`, `height` and `hidden`, the number of
  targets left out. A graph above #{@max_nodes} targets draws the failed ones and those
  nearest the requested target.
  """
  def build(targets, max_nodes \\ @max_nodes) do
    drawn = select(targets, max_nodes)
    {order, depths} = graph_depths(graph(drawn))
    deps = drawn |> graph() |> forward_only(depths) |> reduce()
    {columns, before, next, lanes} = columns(order, depths, deps)
    centers = columns |> arrange(before, next) |> centers(before, next)

    last = length(columns) - 1
    x = fn depth -> (last - depth) * (@node_width + @column_gap) end

    nodes =
      for target <- drawn do
        depth = depths[target.target_id]
        %{target: target, x: x.(depth), y: round(centers[target.target_id] - @node_height / 2)}
      end

    edges =
      for id <- order, dep <- deps[id] do
        stops = for lane <- Map.get(lanes, {id, dep}, []), do: {x.(elem(lane, 3)), round(centers[lane])}
        from = {x.(depths[dep]) + @node_width, round(centers[dep])}
        %{from: dep, to: id, path: path(from, Enum.reverse(stops), {x.(depths[id]), round(centers[id])})}
      end

    %{
      nodes: nodes,
      edges: edges,
      width: max(last, 0) * (@node_width + @column_gap) + @node_width,
      height: nodes |> Enum.map(&(&1.y + @node_height)) |> Enum.max(fn -> 0 end),
      hidden: length(targets) - length(drawn)
    }
  end

  @doc "How many steps each target is from the last one, by ID."
  def depths(targets) do
    {_order, depths} = targets |> graph() |> graph_depths()
    depths
  end

  defp select(targets, max_nodes) when length(targets) <= max_nodes, do: targets

  defp select(targets, max_nodes) do
    depths = depths(targets)

    targets
    |> Enum.sort_by(&{&1.status != :failed, depths[&1.target_id], &1.target_id})
    |> Enum.take(max_nodes)
    |> Enum.sort_by(& &1.target_id)
  end

  defp graph(targets) do
    ids = MapSet.new(targets, & &1.target_id)
    Map.new(targets, &{&1.target_id, Enum.filter(&1.deps, fn dep -> dep in ids and dep != &1.target_id end)})
  end

  # How many steps each target is from the last one, with an order that lists
  # every target before its dependencies. Clients report the graph, so it can
  # have a cycle, whose targets start over at the end.
  defp graph_depths(graph) do
    waiting = graph |> Map.values() |> List.flatten() |> Enum.frequencies()
    roots = graph |> Map.keys() |> Enum.reject(&Map.has_key?(waiting, &1)) |> Enum.sort()
    {order, depths} = walk(roots, graph, waiting, [], Map.new(roots, &{&1, 0}))
    placed = MapSet.new(order)
    cyclic = graph |> Map.keys() |> Enum.reject(&(&1 in placed)) |> Enum.sort()
    {Enum.reverse(order, cyclic), Map.merge(depths, Map.new(cyclic, &{&1, Map.get(depths, &1, 0)}))}
  end

  defp walk([], _graph, _waiting, order, depths), do: {order, depths}

  defp walk([id | rest], graph, waiting, order, depths) do
    {ready, waiting, depths} =
      Enum.reduce(graph[id], {[], waiting, depths}, fn dep, {ready, waiting, depths} ->
        depths = Map.update(depths, dep, depths[id] + 1, &max(&1, depths[id] + 1))
        waiting = Map.update!(waiting, dep, &(&1 - 1))
        {if(waiting[dep] == 0, do: [dep | ready], else: ready), waiting, depths}
      end)

    walk(rest ++ Enum.reverse(ready), graph, waiting, [id | order], depths)
  end

  defp forward_only(graph, depths),
    do: Map.new(graph, fn {id, deps} -> {id, Enum.filter(deps, &(depths[&1] > depths[id]))} end)

  defp reduce(graph) do
    {kept, _reach} =
      graph
      |> Map.keys()
      |> Enum.reduce({%{}, %{}}, fn id, {kept, reach} ->
        reach = reach(id, graph, reach)
        implied = Enum.reduce(graph[id], MapSet.new(), &MapSet.union(&2, reach[&1]))
        {Map.put(kept, id, Enum.reject(graph[id], &(&1 in implied))), reach}
      end)

    kept
  end

  defp reach(id, _graph, reach) when is_map_key(reach, id), do: reach

  defp reach(id, graph, reach) do
    reach = Enum.reduce(graph[id], reach, &reach(&1, graph, &2))
    all = Enum.reduce(graph[id], MapSet.new(graph[id]), &MapSet.union(&2, reach[&1]))
    Map.put(reach, id, all)
  end

  # Each column's items, targets and the lanes edges take through it, and each
  # item's neighbors in the columns next to it.
  defp columns(order, depths, deps) do
    lanes =
      for id <- order, dep <- deps[id], depths[dep] - depths[id] > 1, into: %{} do
        {{id, dep}, for(depth <- (depths[id] + 1)..(depths[dep] - 1), do: {:lane, id, dep, depth})}
      end

    links =
      for id <- order,
          dep <- deps[id],
          link <- Enum.chunk_every([id | Map.get(lanes, {id, dep}, [])] ++ [dep], 2, 1, :discard) do
        List.to_tuple(link)
      end

    items = Enum.map(order, &{depths[&1], &1}) ++ for {_edge, lane} <- lanes, item <- lane, do: {elem(item, 3), item}
    by_depth = Enum.group_by(items, &elem(&1, 0), &elem(&1, 1))
    columns = for depth <- by_depth |> Map.keys() |> Enum.sort(), do: by_depth[depth]

    {columns, Enum.group_by(links, &elem(&1, 1), &elem(&1, 0)), Enum.group_by(links, &elem(&1, 0), &elem(&1, 1)), lanes}
  end

  # Orders each column by where its neighbors are, back and forth.
  defp arrange(columns, before, next) do
    Enum.reduce(1..@sweeps, columns, fn sweep, columns ->
      if rem(sweep, 2) == 1,
        do: sort_columns(columns, before),
        else: columns |> Enum.reverse() |> sort_columns(next) |> Enum.reverse()
    end)
  end

  defp sort_columns(columns, neighbors) do
    {columns, _positions} =
      Enum.map_reduce(columns, %{}, fn column, positions ->
        column =
          column
          |> Enum.with_index()
          |> Enum.sort_by(fn {item, index} -> {mean(neighbors[item], positions, index), index} end)
          |> Enum.map(&elem(&1, 0))

        {column, column |> Enum.with_index() |> Map.new()}
      end)

    columns
  end

  defp mean(nil, _positions, default), do: default

  defp mean(neighbors, positions, default) do
    case for(neighbor <- neighbors, position = positions[neighbor], do: position) do
      [] -> default
      found -> Enum.sum(found) / length(found)
    end
  end

  defp centers(columns, before, next) do
    centers = columns |> Enum.flat_map(&stack(&1, fn _item -> 0 end)) |> Map.new()

    centers =
      Enum.reduce(1..@sweeps, centers, fn sweep, centers ->
        {columns, neighbors} = if rem(sweep, 2) == 1, do: {columns, before}, else: {Enum.reverse(columns), next}

        Enum.reduce(columns, centers, fn column, centers ->
          Map.merge(centers, Map.new(stack(column, &mean(neighbors[&1], centers, centers[&1]))))
        end)
      end)

    top = columns |> List.flatten() |> Enum.map(&(centers[&1] - height(&1) / 2)) |> Enum.min(fn -> 0 end)
    Map.new(centers, fn {item, center} -> {item, center - top} end)
  end

  # As near to where each item wants to be as their order and height allow.
  defp stack(column, wanted) do
    {placed, _previous} =
      Enum.map_reduce(column, nil, fn item, previous ->
        want = wanted.(item)

        center =
          case previous do
            nil -> want
            {other, at} -> max(want, at + (height(other) + height(item)) / 2 + @row_gap)
          end

        {{item, center, want}, {item, center}}
      end)

    shift = Enum.sum_by(placed, fn {_item, center, want} -> want - center end) / length(placed)
    Enum.map(placed, fn {item, center, _want} -> {item, center + shift} end)
  end

  defp height({:lane, _id, _dep, _depth}), do: @lane_height
  defp height(_id), do: @node_height

  defp path({x, y}, stops, to) do
    {segments, last} =
      Enum.map_reduce(stops, {x, y}, fn {lane_x, lane_y} = lane, from ->
        {[curve(from, lane), " H #{lane_x + @node_width}"], {lane_x + @node_width, lane_y}}
      end)

    IO.iodata_to_binary(["M #{x} #{y}", segments, curve(last, to)])
  end

  defp curve({x1, y}, {x2, y}), do: if(x1 == x2, do: "", else: " H #{x2}")

  defp curve({x1, y1}, {x2, y2}) do
    middle = div(x1 + x2, 2)
    " C #{middle} #{y1}, #{middle} #{y2}, #{x2} #{y2}"
  end
end
