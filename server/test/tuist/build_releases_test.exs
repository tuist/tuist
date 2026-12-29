defmodule Tuist.BuildReleasesTest do
  use TuistTestSupport.Cases.DataCase, async: true

  alias Tuist.Bazel
  alias Tuist.BuildReleases
  alias Tuist.Cargo
  alias Tuist.Mix
  alias Tuist.OnceEvents
  alias Tuist.Projects
  alias Tuist.Repo
  alias TuistTestSupport.Fixtures.GradleFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  test "uses each project's native build identity" do
    for system <- [:gradle, :mix, :cargo, :once, :bazel] do
      project = ProjectsFixtures.project_fixture(build_system: system)
      id = build(system, project)

      assert {:ok, %{build_id: ^id, build_system: name}} =
               BuildReleases.record(project, %{build_id: String.upcase(id), version: "1"})

      assert name == Atom.to_string(system)
      assert {:ok, %{releases: [%{build_id: ^id}]}} = BuildReleases.list(project, %{build_id: id})
    end
  end

  for {system, command} <- [bazel: "query", once: "test"] do
    test "rejects #{system} #{command} without creating a release" do
      project = ProjectsFixtures.project_fixture(build_system: unquote(system))
      id = run(unquote(system), project, unquote(command))
      assert {:error, :not_found} = BuildReleases.record(project, %{build_id: id, version: "1"})
      assert {:ok, %{releases: []}} = BuildReleases.list(project, %{})
    end
  end

  test "history uses the recorded system's ID rules after a project changes systems" do
    project = ProjectsFixtures.project_fixture(build_system: :bazel)
    opaque = build(:bazel, project)
    assert {:ok, bazel} = BuildReleases.record(project, %{build_id: opaque, version: "1"})
    {:ok, project} = Projects.update_project(project, %{build_system: :gradle})
    assert {:ok, %{releases: [^bazel]}} = BuildReleases.list(project, %{build_id: opaque})
    assert {:ok, %{releases: []}} = BuildReleases.list(project, %{build_id: String.downcase(opaque)})

    uuid = build(:gradle, project)
    assert {:ok, gradle} = BuildReleases.record(project, %{build_id: uuid, version: "2"})
    {:ok, project} = Projects.update_project(project, %{build_system: :once})
    assert {:ok, %{releases: [^gradle]}} = BuildReleases.list(project, %{build_id: String.upcase(uuid)})
  end

  test "after build retention, only an exact replay of an existing channel succeeds" do
    project = ProjectsFixtures.project_fixture(build_system: :once)
    attrs = %{build_id: build(:once, project), version: "1", channel: "beta"}
    assert {:ok, release} = BuildReleases.record(project, attrs)
    Repo.delete!(OnceEvents.get_run(project.id, attrs.build_id))

    assert {:error, :conflict} = BuildReleases.record(project, %{attrs | version: "2"})
    assert {:error, :not_found} = BuildReleases.record(project, %{attrs | channel: "production"})
    assert {:ok, ^release} = BuildReleases.record(project, attrs)
    assert {:ok, %{releases: [^release]}} = BuildReleases.list(project, %{})
  end

  test "concurrent reports agree on one release, with stable pages for equal release times" do
    project = ProjectsFixtures.project_fixture(build_system: :once)
    attrs = %{build_id: build(:once, project), version: "1", released_at: "2026-01-01T12:00:00Z"}

    results = 1..4 |> Task.async_stream(fn _ -> BuildReleases.record(project, attrs) end) |> Enum.uniq()
    assert [{:ok, {:ok, %{channel: "production"}}}] = results
    for n <- 1..50, do: assert({:ok, _} = BuildReleases.record(project, Map.put(attrs, :channel, "test-#{n}")))
    assert {:ok, %{releases: first, has_more: true}} = BuildReleases.list(project, %{})
    assert Enum.map(first, & &1.channel) == Enum.map(50..1//-1, &"test-#{&1}")
    assert {:ok, %{releases: [%{channel: "production"}], has_more: false}} = BuildReleases.list(project, %{page: 2})
  end

  defp build(:gradle, project), do: GradleFixtures.build_fixture(project_id: project.id, account_id: project.account_id)

  defp build(system, project) when system in [:mix, :cargo] do
    attrs = %{
      id: UUIDv7.generate(),
      project_id: project.id,
      account_id: project.account_id,
      duration_ms: 500,
      status: "success"
    }

    case system do
      :mix ->
        {:ok, _} = Mix.create_build(attrs)
        Mix.Build.Buffer.flush()

      :cargo ->
        {:ok, _} = Cargo.create_build(Map.merge(attrs, %{command: "build", rust_version: "rustc 1.97.1"}))
        Cargo.Build.Buffer.flush()
    end

    attrs.id
  end

  defp build(system, project), do: run(system, project, "build")

  defp run(:once, project, kind) do
    {:ok, _} =
      OnceEvents.upsert_run(%{
        project_id: project.id,
        run_id: "RUN-A",
        kind: kind,
        finalization: "finalized",
        exit_status: 0,
        finalized_at: DateTime.utc_now()
      })

    "RUN-A"
  end

  defp run(:bazel, project, command) do
    Bazel.create_invocations([
      %{
        project_id: project.id,
        account_handle: project.account.name,
        project_handle: project.name,
        invocation_id: "BEP-A",
        command: command,
        status: "success",
        exit_code: 0,
        started_at: ~N[2026-01-01 00:00:00],
        finished_at: ~N[2026-01-01 00:00:01],
        duration_ms: 1000,
        cache_endpoint: "cache.tuist.dev"
      }
    ])

    "BEP-A"
  end
end
