defmodule Tuist.Tests.Coverage.XcodeTest do
  use TuistTestSupport.Cases.DataCase, async: false

  alias Tuist.IngestRepo
  alias Tuist.Tests.Coverage.Xcode
  alias Tuist.Tests.TestModuleRun
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.CommandEventsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistTestSupport.Fixtures.XcodeFixtures

  setup do
    account = AccountsFixtures.user_fixture(preload: [:account]).account
    project = ProjectsFixtures.project_fixture(account_id: account.id)
    %{project: project}
  end

  test "names the repository targets a run took from the cache without counters", %{
    project: project
  } do
    run_id = UUIDv7.generate()
    event = CommandEventsFixtures.command_event_fixture(project_id: project.id, name: "test", test_run_id: run_id)
    target = fn opts -> XcodeFixtures.xcode_target_fixture([command_event_id: event.id] ++ opts) end

    target.(name: "Core", binary_cache_hit: :local)
    target.(name: "Counted", binary_cache_hit: :remote, binary_cache_instrumented: true)
    target.(name: "Alamofire", binary_cache_hit: :remote, external_hash: "alamofire-revision")
    target.(name: "KitResources", product: "bundle", binary_cache_hit: :local)
    target.(name: "KitMacros", product: "macro", binary_cache_hit: :local)
    target.(name: "Kit", binary_cache_hit: :miss)

    assert Xcode.uninstrumented_targets(project.id, [run_id]) == %{run_id => ["Core"]}
  end

  test "a hit above a miss was built from source, not taken from the cache", %{project: project} do
    run_id = UUIDv7.generate()
    event = CommandEventsFixtures.command_event_fixture(project_id: project.id, name: "test", test_run_id: run_id)
    target = fn opts -> XcodeFixtures.xcode_target_fixture([command_event_id: event.id] ++ opts) end

    target.(name: "HTTP", binary_cache_hit: :miss)
    target.(name: "REAPI", binary_cache_hit: :remote, dependencies: ["HTTP"])
    target.(name: "Server", binary_cache_hit: :remote, dependencies: ["REAPI"])
    target.(name: "Unreported", binary_cache_hit: :local, dependencies: ["NoBinary"])
    target.(name: "Alamofire", binary_cache_hit: :remote, external_hash: "alamofire-revision")
    target.(name: "Counted", binary_cache_hit: :remote, binary_cache_instrumented: true)
    target.(name: "Core", binary_cache_hit: :local, dependencies: ["Alamofire", "Counted"])

    assert Xcode.uninstrumented_targets(project.id, [run_id]) == %{run_id => ["Core"]}
  end

  test "a run that took nothing from the cache without counters has no entry", %{project: project} do
    run_id = UUIDv7.generate()
    event = CommandEventsFixtures.command_event_fixture(project_id: project.id, name: "test", test_run_id: run_id)
    XcodeFixtures.xcode_target_fixture(command_event_id: event.id, name: "Core", binary_cache_hit: :miss)

    assert Xcode.uninstrumented_targets(project.id, [run_id]) == %{}
  end

  test "leaves out targets another project reported with the run's command event id", %{project: project} do
    run_id = UUIDv7.generate()
    event = CommandEventsFixtures.command_event_fixture(project_id: project.id, name: "test", test_run_id: run_id)
    target = fn opts -> XcodeFixtures.xcode_target_fixture([command_event_id: event.id] ++ opts) end
    other_project = ProjectsFixtures.project_fixture()

    target.(name: "App", binary_cache_hit: :miss)
    target.(name: "Core", binary_cache_hit: :local)

    target.(name: "AppTests", selective_testing_hash: "hash", selective_testing_hit: :local, dependencies: ["App"])

    target.(project_id: other_project.id, name: "OtherCore", binary_cache_hit: :local)

    target.(
      project_id: other_project.id,
      name: "OtherTests",
      selective_testing_hash: "other-hash",
      dependencies: ["App"]
    )

    assert Xcode.uninstrumented_targets(project.id, [run_id]) == %{run_id => ["Core"]}
    assert [%{name: "AppTests"}] = Xcode.selective_testing_hashes(project.id, [run_id])

    run = %{test_run_id: run_id, scheme: "App"}
    unchanged? = Xcode.unchanged_since_run(project.id, run, [{"App", "AppTests", "hash"}], fn _name -> false end)
    assert unchanged?.(["App.app"])
  end

  test "leaves out modules another project reported with the run's id", %{project: project} do
    run_id = UUIDv7.generate()
    event = CommandEventsFixtures.command_event_fixture(project_id: project.id, name: "test", test_run_id: run_id)
    target = fn opts -> XcodeFixtures.xcode_target_fixture([command_event_id: event.id] ++ opts) end

    target.(name: "App")
    target.(name: "AppTests", selective_testing_hash: "hash", dependencies: ["App"])

    for {project_id, name} <- [{project.id, "AppTests"}, {ProjectsFixtures.project_fixture().id, "OtherTests"}] do
      IngestRepo.insert_all(TestModuleRun, [
        %{
          id: UUIDv7.generate(),
          test_run_id: run_id,
          project_id: project_id,
          name: name,
          status: "success",
          duration: 1,
          test_case_count: 1,
          inserted_at: NaiveDateTime.utc_now()
        }
      ])
    end

    runs = [%{test_run_id: run_id, scheme: "App"}]
    assert Xcode.skipped_unchanged(project.id, runs, [{"App", "AppTests", "hash"}]).(["App.app"])
  end
end
