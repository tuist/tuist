defmodule Tuist.OnceEvents.DependencyFreshnessTest do
  use ExUnit.Case, async: true

  alias Tuist.OnceEvents.DependencyFreshness

  test "short numeric releases are eligible only for Bazel" do
    dep = %{namespace: "bazel", name: "rules", version: "1.0"}
    assert {"bazel", "rules"} = DependencyFreshness.package_key(dep)
    versions = %{"1.0" => 1, "2" => 2, "3.0-rc.1" => 3}
    assert {"2", "major"} = DependencyFreshness.compare("1.0", versions, ~U[2026-01-01 00:00:00Z], "bazel")
    assert {nil, "unknown"} = DependencyFreshness.compare("1.0", versions, ~U[2026-01-01 00:00:00Z], "hex")
  end

  test "a revision pin does not inherit a same-version registry release" do
    coordinate = %{"ecosystem" => "crates.io", "name" => "example", "version" => "1.0.0"}
    dep = %{namespace: "cargo", version: "1.0.0", revision: "", osv: coordinate}
    assert {"cargo", "example"} = DependencyFreshness.package_key(dep)
    refute DependencyFreshness.package_key(%{dep | revision: "abc"})
  end

  test "compares stable versions numerically at the inclusive build start" do
    versions =
      for {version, day} <- [{"1.9.0", 1}, {"1.9.2", 2}, {"1.10.0", 3}, {"3.0.0-rc.1", 2}, {"2.0.0", 4}] do
        {version, DateTime.to_unix(~U[2026-01-01 00:00:00Z]) + (day - 1) * 86_400}
      end

    resolved = Version.parse!("1.9.0")
    assert {nil, "unknown"} = DependencyFreshness.compare(resolved, versions, ~U[2025-12-31 23:59:59Z])
    assert {"1.9.0", "current"} = DependencyFreshness.compare(resolved, versions, ~U[2026-01-01 00:00:00Z])
    assert {"1.9.2", "patch"} = DependencyFreshness.compare(resolved, versions, ~U[2026-01-02 00:00:00Z])
    assert {"1.10.0", "minor"} = DependencyFreshness.compare(resolved, versions, ~U[2026-01-03 00:00:00Z])
    assert {"2.0.0", "major"} = DependencyFreshness.compare(resolved, versions, ~U[2026-01-04 00:00:00Z])
  end
end
