defmodule Tuist.Sandboxes.SimulatorDevicesTest do
  use TuistTestSupport.Cases.DataCase, async: true

  alias Tuist.Sandboxes.SimulatorCreate
  alias Tuist.Sandboxes.SimulatorDevices
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistTestSupport.Fixtures.RunsFixtures

  @devices ["iPhone 18 Pro", "iPhone 17", "iPhone 17 Pro", "iPhone 17e", "iPhone Air"]

  setup do
    account = AccountsFixtures.organization_fixture().account
    %{account: account, project: ProjectsFixtures.project_fixture(account_id: account.id)}
  end

  test "ranks the devices of the account's simulators before those of its test runs, most used first", context do
    %{account: account, project: project} = context
    for _ <- 1..3, do: test_run(project, ["iPhone 17"])
    # A run counts a device once, and one it lacks here not at all.
    test_run(project, ["iPhone 17e", "iPhone 17e"])
    test_run(project, ["iPhone 17 Pro", "Our CI iPhone"])
    test_run(project, ["iPhone 17 Pro"])
    create(account, "iPhone Air")

    assert SimulatorDevices.for_account(account.id, @devices) ==
             {:ok, ["iPhone Air", "iPhone 17", "iPhone 17 Pro", "iPhone 17e"]}
  end

  test "counts only the account's own ready creates and simulator test runs of the last 14 days", context do
    %{account: account, project: project} = context
    other = ProjectsFixtures.project_fixture(account_id: AccountsFixtures.organization_fixture().account.id)
    long_ago = NaiveDateTime.add(NaiveDateTime.utc_now(), -15, :day)

    test_run(other, ["iPhone 17"])
    test_run(project, ["iPhone 17"], ran_at: long_ago)

    RunsFixtures.test_fixture(
      project_id: project.id,
      account_id: account.id,
      run_destinations: [%{name: "iPhone 17", platform: "ios", os_version: "27.2"}]
    )

    create(account, "iPhone 17", probe: true)
    create(account, "iPhone 17", outcome: "failed")
    create(account, "iPhone 17", inserted_at: long_ago)
    create(%{id: other.account_id}, "iPhone 17")
    assert SimulatorDevices.for_account(account.id, @devices) == {:ok, []}

    create(account, "iPhone 17e")
    assert SimulatorDevices.for_account(account.id, @devices) == {:ok, ["iPhone 17e"]}
  end

  defp test_run(project, names, attrs \\ []) do
    destinations = Enum.map(names, &%{name: &1, platform: "ios_simulator", os_version: "27.2"})

    RunsFixtures.test_fixture(
      [project_id: project.id, account_id: project.account_id, run_destinations: destinations] ++ attrs
    )
  end

  defp create(account, device, attrs \\ []) do
    SimulatorCreate.Buffer.insert(
      Map.merge(
        %{
          id: UUIDv7.generate(),
          account_id: account.id,
          simulator_id: Ecto.UUID.generate(),
          sandbox_id: Ecto.UUID.generate(),
          platform: "ios",
          boot_source: "warm",
          outcome: "ready",
          error_code: "",
          error_message: "",
          device_type: device,
          runtime: "iOS 27.3",
          duration_ms: 30,
          host_simulators: 1,
          probe: false,
          inserted_at: NaiveDateTime.utc_now()
        },
        Map.new(attrs)
      )
    )

    SimulatorCreate.Buffer.flush()
  end
end
