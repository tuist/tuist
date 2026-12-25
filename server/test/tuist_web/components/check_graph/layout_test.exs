defmodule TuistWeb.CheckGraph.LayoutTest do
  use ExUnit.Case, async: true

  alias Tuist.Checks.Target
  alias TuistWeb.CheckGraph.Layout

  defp target(id, deps, status \\ :queued), do: %Target{target_id: id, deps: deps, status: status}
  defp positions(layout), do: Map.new(layout.nodes, &{&1.target.target_id, {&1.x, &1.y}})
  defp edges(layout), do: layout.edges |> Enum.map(&{&1.from, &1.to}) |> Enum.sort()

  test "runs left to right without edges a longer path implies" do
    layout =
      Layout.build([
        target("app", ["ui", "net", "core"]),
        target("ui", ["core"]),
        target("net", []),
        target("core", [])
      ])

    positions = positions(layout)
    x = fn id -> positions |> Map.fetch!(id) |> elem(0) end
    assert x.("core") < x.("ui")
    assert x.("ui") < x.("app")
    # Next to what waits for it, not at the start.
    assert x.("net") == x.("ui")
    assert edges(layout) == [{"core", "ui"}, {"net", "app"}, {"ui", "app"}]
    assert layout.width == x.("app") + Layout.node_width()
  end

  test "no two targets overlap, and all are on the canvas" do
    leaves = for n <- 1..15, do: "leaf#{n}"
    middle = for n <- 1..7, do: target("middle#{n}", Enum.filter(leaves, &(:erlang.phash2({n, &1}, 3) == 0)))

    layout =
      Layout.build(
        [target("app", Enum.map(middle, & &1.target_id) ++ ["leaf1"])] ++ middle ++ Enum.map(leaves, &target(&1, []))
      )

    assert length(layout.nodes) == 23

    for {_x, column} <- Enum.group_by(layout.nodes, & &1.x, & &1.y),
        [upper, lower] <- column |> Enum.sort() |> Enum.chunk_every(2, 1, :discard) do
      assert lower - upper >= Layout.node_height()
    end

    assert Enum.all?(layout.nodes, &(&1.y >= 0 and &1.y + Layout.node_height() <= layout.height))
    assert Enum.all?(layout.nodes, &(&1.x >= 0 and &1.x + Layout.node_width() <= layout.width))
  end

  test "a large graph keeps what failed and what is nearest the requested target" do
    chain = for n <- 1..9, do: target("t#{n}", ["t#{n + 1}"], if(n == 8, do: :failed, else: :passed))
    layout = Layout.build(chain ++ [target("t10", [], :passed)], 4)

    assert layout |> positions() |> Map.keys() |> Enum.sort() == ["t1", "t2", "t3", "t8"]
    assert layout.hidden == 6
  end

  test "draws targets whose reported dependencies are unknown or form a cycle" do
    layout = Layout.build([target("a", ["b"]), target("b", ["a", "gone"]), target("c", ["c"])])
    assert layout |> positions() |> Map.keys() |> Enum.sort() == ["a", "b", "c"]

    assert %{nodes: [], edges: [], height: 0} = Layout.build([])
  end
end
