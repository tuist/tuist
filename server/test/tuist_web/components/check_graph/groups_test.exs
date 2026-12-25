defmodule TuistWeb.CheckGraph.GroupsTest do
  use ExUnit.Case, async: true

  alias Tuist.Checks.Target
  alias TuistWeb.CheckGraph.Groups

  defp target(id, deps, opts \\ []), do: struct!(%Target{target_id: id, deps: deps, status: :passed}, opts)
  defp nodes({nodes, _node_ids}), do: Map.new(nodes, &{&1.target_id, &1})

  # An app of two libraries, whose package manager `cargo` made ten crates.
  defp workspace(opts \\ []) do
    crates = for n <- 1..10, do: target("crate#{n}", if(n < 10, do: ["crate#{n + 1}"], else: []), generated_by: "cargo")

    [
      target("app", ["lib/ui", "lib/core", "cargo"], opts),
      target("lib/ui", ["lib/core", "crate2"]),
      target("lib/core", ["cargo"]),
      target("cargo", Enum.map(crates, & &1.target_id)) | crates
    ]
  end

  test "a graph that fits is drawn as it is" do
    {nodes, node_ids} = Groups.build(workspace(), 14)
    assert length(nodes) == 14
    assert Enum.all?(nodes, &is_nil(&1.members))
    assert node_ids["crate3"] == "crate3"
  end

  test "generated targets are one group with the target that generated them" do
    {_nodes, node_ids} = built = Groups.build(workspace(), 5)
    nodes = nodes(built)

    assert nodes |> Map.keys() |> Enum.sort() == ["app", "generated:cargo", "lib/core", "lib/ui"]
    assert length(nodes["generated:cargo"].members) == 11
    assert nodes["generated:cargo"].deps == []
    assert Enum.sort(nodes["lib/ui"].deps) == ["generated:cargo", "lib/core"]
    assert node_ids["crate3"] == "generated:cargo"
    assert node_ids["cargo"] == "generated:cargo"
  end

  test "targets generated along with the requested one are not hidden in a group" do
    targets = [
      target("app", ["core", "package"], generated_by: "package"),
      target("core", ["dep1", "dep2"], generated_by: "package"),
      target("package", []),
      target("dep1", [], generated_by: "registry"),
      target("dep2", [], generated_by: "registry")
    ]

    nodes = targets |> Groups.build(4) |> nodes()
    assert nodes |> Map.keys() |> Enum.sort() == ["app", "core", "generated:registry", "package"]
  end

  test "too many declared targets are grouped by folder, far from the requested one first" do
    far = for folder <- ["a", "b"], n <- 1..4, do: target("#{folder}/t#{n}", [])
    # Folders can wait for each other.
    far = [target("a/x", ["b/t1"]), target("b/y", ["a/t1"]) | far]
    nodes = [target("app", Enum.map(far, & &1.target_id)) | far] |> Groups.build(3) |> nodes()

    # Even though two more would fit, none of a folder is drawn next to its group.
    assert nodes |> Map.keys() |> Enum.sort() == ["app", "folder:a", "folder:b"]
    assert length(nodes["folder:a"].members) == 5
    assert length(nodes["folder:b"].members) == 5
    refute "folder:b" in nodes["folder:a"].deps and "folder:a" in nodes["folder:b"].deps
  end

  test "a target that failed is drawn on its own, however far it is" do
    libs = for n <- 1..5, do: target("lib/t#{n}", [], status: if(n == 4, do: :failed, else: :passed))
    nodes = [target("app", Enum.map(libs, & &1.target_id)) | libs] |> Groups.build(3) |> nodes()

    assert nodes |> Map.keys() |> Enum.sort() == ["app", "folder:lib", "lib/t4"]
  end

  test "a group shows a failure, then work, before what is done" do
    status = fn statuses ->
      crates =
        for {status, n} <- Enum.with_index(statuses), do: target("c#{n}", [], generated_by: "cargo", status: status)

      nodes = [target("app", Enum.map(crates, & &1.target_id)) | crates] |> Groups.build(1) |> nodes()
      nodes["generated:cargo"].status
    end

    assert status.([:passed, :failed, :running]) == :failed
    assert status.([:passed, :not_run]) == :not_run
    assert status.([:passed, :queued]) == :running
    assert status.([:queued, :queued]) == :queued
    assert status.([:cached, :passed]) == :passed
    assert status.([:cached, :cached]) == :cached
  end
end
