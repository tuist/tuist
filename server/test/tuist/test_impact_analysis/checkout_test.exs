defmodule Tuist.TestImpactAnalysis.CheckoutTest do
  use ExUnit.Case, async: true

  alias Tuist.Projects.Project
  alias Tuist.TestImpactAnalysis.Checkout
  alias Tuist.TestImpactAnalysis.TrackedFiles

  defp file(path, blob, head_blob), do: %{path: path, status: "M", blob: blob, head_blob: head_blob}

  describe "overlay/2" do
    test "drops a path the checkout holds at the baseline's working-tree blob, from the diff or the commit" do
      baseline = [file("Package.resolved", "lock-ci", "lock-c1"), file("Gen.swift", "gen", "gen-c1")]
      changed = [%{path: "Package.resolved", status: "M", blob: "lock-ci", affected_modules: nil}]

      # Gen.swift isn't in the diff: the checkout holds the commit's "gen-c1".
      assert [%{path: "Gen.swift", status: "M", blob: "gen-c1"}] = Checkout.overlay(changed, baseline)

      assert Checkout.overlay([%{path: "Gen.swift", status: "M", blob: "gen"}], [file("Gen.swift", "gen", "gen-c1")]) ==
               []
    end

    test "keeps the checkout's blob, nil when unknown, and names deletions and additions from the baseline's tree" do
      baseline = [
        file("Package.resolved", "lock-ci", ""),
        file("Added.swift", "added", ""),
        %{path: "Removed.swift", status: "D", blob: "", head_blob: "removed-c1"}
      ]

      changed = [
        %{path: "Package.resolved", status: "M", blob: nil, affected_modules: ["App"]},
        %{path: "Sources/Math.swift", status: "M", blob: "new", affected_modules: ["App"]}
      ]

      assert Checkout.overlay(changed, baseline) == [
               %{path: "Added.swift", status: "D", blob: nil, affected_modules: nil},
               %{path: "Package.resolved", status: "M", blob: nil, affected_modules: ["App"]},
               %{path: "Removed.swift", status: "A", blob: "removed-c1", affected_modules: nil},
               %{path: "Sources/Math.swift", status: "M", blob: "new", affected_modules: ["App"]}
             ]
    end

    test "leaves a clean baseline's diff alone" do
      changed = [%{path: "A.swift", status: "M", blob: "a"}]
      assert Checkout.overlay(changed, []) == changed
    end
  end

  describe "key/3" do
    test "is the commit unless an uncommitted file is tracked, and the digest ignores untracked files and order" do
      matcher = TrackedFiles.matcher(%Project{})
      lock = file("Package.resolved", "lock-ci", "lock-c1")
      source = file("Sources/A.swift", "a", "a-c1")

      assert Checkout.key("c1", [source], matcher) == "c1"
      key = Checkout.key("c1", [source, lock], matcher)
      assert key == Checkout.key("c1", [lock], matcher)
      assert {"c1", digest} = Checkout.split(key)
      assert digest == Checkout.tracked_digest([lock, source], matcher)
      refute Checkout.key("c1", [%{lock | blob: "lock-other"}], matcher) == key
      assert Checkout.split("c1") == {"c1", ""}

      # Outside the coverage paths the lock file isn't tracked.
      scoped = TrackedFiles.matcher(%Project{}, [], ["Sources/**"])
      assert Checkout.key("c1", [source, lock], scoped) == "c1"
    end
  end
end
