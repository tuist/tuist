defmodule Tuist.Runners.WarmSimulatorsTest do
  use TuistTestSupport.Cases.DataCase, async: false
  use Mimic

  alias Tuist.Environment
  alias Tuist.IngestRepo
  alias Tuist.Kubernetes.Client
  alias Tuist.Runners.Job
  alias Tuist.Runners.WarmSimulators
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistTestSupport.Fixtures.RunsFixtures

  @prefix "tuist-tuist-runner-pool-macos-ber1-"

  setup do
    stub(Environment, :runners_namespace, fn -> "tuist-runners" end)
    stub(Environment, :runner_macos_bundles, fn -> [%{name: "bundle-27"}] end)
    :ok
  end

  defp job(run_id, fleet, enqueued_at \\ DateTime.utc_now()) do
    IngestRepo.insert_all(Job, [
      %{
        workflow_job_id: run_id * 10,
        account_id: 1,
        fleet_name: fleet,
        repository: "acme/app",
        platform: "macos",
        workflow_run_id: run_id,
        status: "completed",
        enqueued_at: DateTime.add(enqueued_at, -60, :second),
        updated_at: enqueued_at
      }
    ])
  end

  defp test_run(project, run_id, destinations, attrs \\ []) do
    RunsFixtures.test_fixture(
      Keyword.merge(
        [
          project_id: project.id,
          account_id: project.account_id,
          is_ci: true,
          ci_provider: "github",
          ci_run_id: Integer.to_string(run_id),
          run_destinations:
            Enum.map(destinations, fn {name, os} -> %{name: name, platform: "ios_simulator", os_version: os} end)
        ],
        attrs
      )
    )
  end

  defp entries(list), do: String.split(list, ";")

  test "ranks each bundle's devices by the runs that used them, merging its pools" do
    project_a = ProjectsFixtures.project_fixture()
    project_b = ProjectsFixtures.project_fixture(account_id: AccountsFixtures.organization_fixture().account.id)

    base = System.unique_integer([:positive]) * 100

    # bundle-26: iPhone 17e in three runs of one account, Pro Max in two runs of
    # another. A run that reports the same device twice counts once.
    for i <- 1..3, do: job(base + i, @prefix <> "bundle-26")
    for i <- 1..3, do: test_run(project_a, base + i, [{"iPhone 17e", "26.5"}])
    test_run(project_a, base + 1, [{"iPhone 17e", "26.5"}])
    job(base + 4, @prefix <> "bundle-26-16vcpu-48gb")
    job(base + 5, @prefix <> "bundle-26-candidate")
    test_run(project_b, base + 4, [{"iPhone 17 Pro Max", "26.5"}])
    test_run(project_b, base + 5, [{"iPhone 17 Pro Max", "26.5.1"}])

    # bundle-27 on Tahoe and Golden Gate pools: iPhone 17 has two runs from two
    # accounts, iPhone 18 Pro two from one, so accounts break the tie.
    job(base + 6, @prefix <> "bundle-27")
    job(base + 7, @prefix <> "b27-macos-27")
    job(base + 8, @prefix <> "b27-macos-27")
    test_run(project_a, base + 6, [{"iPhone 18 Pro", "27.2"}, {"iPhone 17", "27.2"}])
    test_run(project_b, base + 7, [{"iPhone 17", "27.2"}])
    test_run(project_a, base + 8, [{"iPhone 18 Pro", "27.2"}])

    # Not counted: a single-Xcode pool, a local run, another CI provider, a
    # macOS destination, and a job outside the window.
    job(base + 9, @prefix <> "27-2")
    test_run(project_a, base + 9, [{"iPhone SE (3rd generation)", "27.2"}])
    job(base + 10, @prefix <> "bundle-27")
    test_run(project_a, base + 10, [{"iPhone Air", "27.2"}], is_ci: false)
    job(base + 11, @prefix <> "bundle-27")
    test_run(project_a, base + 11, [{"iPhone Air", "27.2"}], ci_provider: "gitlab")
    job(base + 12, @prefix <> "bundle-27")

    RunsFixtures.test_fixture(
      project_id: project_a.id,
      account_id: project_a.account_id,
      is_ci: true,
      ci_provider: "github",
      ci_run_id: Integer.to_string(base + 12),
      run_destinations: [%{name: "My Mac", platform: "macos", os_version: "26.0"}]
    )

    job(base + 13, @prefix <> "bundle-27", DateTime.add(DateTime.utc_now(), -20, :day))
    test_run(project_a, base + 13, [{"iPad Air 11-inch (M3)", "27.2"}])

    sets = WarmSimulators.sets()

    assert entries(sets["bundle-26"]) == ["iOS-26-5|iPhone 17e", "iOS-26-5|iPhone 17 Pro Max"]
    assert entries(sets["bundle-27"]) == ["iOS-27-2|iPhone 17", "iOS-27-2|iPhone 18 Pro"]
    assert Map.keys(sets) -- ["bundle-26", "bundle-27"] == []
  end

  test "sync applies the lists as the whole ConfigMap" do
    project = ProjectsFixtures.project_fixture()
    run_id = System.unique_integer([:positive]) * 100
    job(run_id, @prefix <> "bundle-26")
    test_run(project, run_id, [{"iPhone 17e", "26.5"}])

    expect(Client, :apply, fn manifest ->
      assert %{
               "kind" => "ConfigMap",
               "metadata" => %{"name" => "tuist-runner-warm-simulators", "namespace" => "tuist-runners"},
               "data" => %{"bundle-26" => list}
             } = manifest

      assert "iOS-26-5|iPhone 17e" in entries(list)
      {:ok, manifest}
    end)

    assert :ok = WarmSimulators.sync()
  end

  test "sync leaves the ConfigMap alone on a cluster without macOS bundles" do
    stub(Environment, :runner_macos_bundles, fn -> [] end)
    reject(Client, :apply, 1)

    assert :ok = WarmSimulators.sync()
  end
end
