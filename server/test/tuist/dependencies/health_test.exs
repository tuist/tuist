defmodule Tuist.Dependencies.HealthTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  alias Tuist.AdvisoryIndex
  alias Tuist.Dependencies
  alias Tuist.Dependencies.Health
  alias Tuist.ReleaseIndex
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  @start ~U[2026-02-01 00:00:00Z]

  test "native summaries use local evidence across the whole snapshot, never querying private names" do
    stub(Req, :get, fn _, _ -> flunk("unexpected external release lookup") end)
    stub(Req, :post, fn _, _ -> flunk("unexpected external advisory lookup") end)
    cutoff = DateTime.to_unix(@start)

    for {system, namespace, index} <- [
          {:cargo, "cargo", "cargo"},
          {:gradle, "maven", "maven"},
          {:mix, "hex", "hex"},
          {:bazel, "bzlmod", "bazel"}
        ] do
      project = ProjectsFixtures.project_fixture(build_system: system)
      system = to_string(system)
      assert is_nil(Health.snapshot(project.id, system, "Build", @start))
      rows = for i <- 1..51, do: %{namespace: namespace, name: "internal-#{i}", version: "1.0.0"}
      name = if namespace == "maven", do: "org:z", else: "z"
      row = %{namespace: namespace <> ".public", name: name, version: "1.0.0"}

      rows = [
        row,
        %{row | namespace: namespace},
        %{row | namespace: namespace <> ".other"},
        Map.put(row, :revision, String.duplicate("a", 40)) | rows
      ]

      :ok = Dependencies.put(project, system, "Build", %{version: 1, scope: "test", dependencies: rows})
      ReleaseIndex.publish(index, [{name, %{"1.0.0" => 1, "1.1.0" => cutoff, "2.0.0" => cutoff + 1}}], "feed")

      assert %{summary: %{total: 55, checked: 1, minor: 1, major: 0, scanned: 0}} =
               Health.snapshot(project.id, system, "Build", @start)

      future = DateTime.add(DateTime.utc_now(), 1, :day)
      assert %{summary: %{checked: 0}} = Health.snapshot(project.id, system, "Build", future)

      if system == "mix" do
        ReleaseIndex.invalidate_hex([name], "new")
        assert %{summary: %{checked: 0}} = Health.snapshot(project.id, system, "Build", @start)
      end

      assert %{summary: %{checked: 0}} = Health.snapshot(project.id, system, "Build", nil)
      if system == "bazel", do: assert(is_nil(Health.snapshot(project.id, system, "build", @start)))
    end
  end

  test "legacy and alternate registry rows never inherit same-name public results" do
    for {system, namespace, ecosystem, name} <- [
          {:gradle, "maven", "Maven", "org:widget"},
          {:cargo, "cargo", "crates.io", "widget"},
          {:mix, "hex", "Hex", "widget"}
        ] do
      project = ProjectsFixtures.project_fixture(build_system: system)
      rows = for ns <- [namespace, namespace <> ".other"], do: %{namespace: ns, name: name, version: "1.0.0"}
      :ok = Dependencies.put(project, to_string(system), "id", %{version: 1, scope: "test", dependencies: rows})
      ReleaseIndex.publish(namespace, [{name, %{"1.0.0" => 1, "2.0.0" => 2}}], "head")
      coordinate = %{"ecosystem" => ecosystem, "name" => name, "version" => "1.0.0"}
      AdvisoryIndex.store(coordinate, [%{"id" => "DEMO-1"}], DateTime.utc_now(:second))

      assert %{summary: %{total: 2, checked: 0, scanned: 0, affected: 0}} =
               Health.snapshot(project.id, to_string(system), "id", @start)
    end
  end

  test "Bazel compares short numeric releases and keeps the registry spelling" do
    project = ProjectsFixtures.project_fixture(build_system: :bazel)
    rows = for v <- ["1.0", "1.9.0"], do: %{namespace: "bzlmod.public", name: "rules", version: v}
    :ok = Dependencies.put(project, "bazel", "id", %{version: 1, scope: "test", dependencies: rows})
    ReleaseIndex.publish("bazel", [{"rules", %{"1.0" => 1, "1.9.0" => 2, "1.10" => 3, "2.0-rc" => 4}}], "head")
    assert %{summary: %{minor: 2}, rows: results} = Health.snapshot(project.id, "bazel", "id", @start)
    assert Enum.all?(results, &(&1.latest_version == "1.10"))
  end

  test "Swift matches scoped registry identities or exact tag revisions and rejects ambiguous forks" do
    project = ProjectsFixtures.project_fixture(build_system: :xcode)
    package = %{namespace: "swiftpm", name: "example", version: "1.0.0", revision: "abc"}
    rows = [package, %{package | name: "org.example", revision: ""}, %{package | revision: "other"}]
    :ok = Dependencies.put(project, "xcode", "ABC", %{version: 1, scope: "pins", dependencies: rows})
    ReleaseIndex.observe_swift("Org/Example", ["1.0.0", "1.0.1"], 1, [["1.0.0", "abc"]])
    assert %{summary: %{checked: 0}} = Health.snapshot(project.id, "xcode", "abc", @start)
    ReleaseIndex.observe_swift("Org/Example", ["1.0.0", "1.0.1"], DateTime.to_unix(@start), [["1.0.0", "abc"]])
    assert %{summary: %{total: 3, checked: 2, patch: 2}} = Health.snapshot(project.id, "xcode", "abc", @start)
    ReleaseIndex.observe_swift("Fork/Example", ["1.0.0", "2.0.0"], 1, [["1.0.0", "abc"]])
    assert %{summary: %{checked: 1, patch: 1}} = Health.snapshot(project.id, "xcode", "abc", @start)

    hash = "c7092b128ef18910da5a1eace9015bdc75953afed4e402e6603c624a59b85c6d"
    pins = for source <- [hash, "bad", String.duplicate("0", 64)], do: %{package | namespace: "swiftpm.github:" <> source}
    :ok = Dependencies.put(project, "xcode", "DEF", %{version: 1, scope: "pins", dependencies: pins})
    assert %{summary: %{checked: 1, patch: 1, major: 0}} = Health.snapshot(project.id, "xcode", "def", @start)
  end

  test "public advisory evidence requires the exact ecosystem and version; stale negatives don't count" do
    project = ProjectsFixtures.project_fixture(build_system: :mix)
    package = %{namespace: "hex.public", name: "example", version: "1.0.0"}
    rows = [package, %{package | namespace: "hex"}, %{package | namespace: "git"}, %{package | version: "2.0.0"}]
    :ok = Dependencies.put(project, "mix", "id", %{version: 1, scope: "test", dependencies: rows})
    now = DateTime.utc_now(:second)
    coordinate = %{"ecosystem" => "Hex", "name" => "example", "version" => "1.0.0"}
    AdvisoryIndex.store(coordinate, [], DateTime.add(now, -25, :hour))
    AdvisoryIndex.store(%{coordinate | "ecosystem" => "Maven"}, [%{"id" => "other"}], now)
    assert %{summary: %{scanned: 0, affected: 0}} = Health.snapshot(project.id, "mix", "id", @start)
    AdvisoryIndex.store(coordinate, [%{"id" => "DEMO-1"}], now)
    AdvisoryIndex.store(coordinate, [], DateTime.add(now, -60))
    AdvisoryIndex.store(coordinate, [], now)
    assert %{summary: %{scanned: 1, affected: 1}} = Health.snapshot(project.id, "mix", "id", @start)
  end
end
