defmodule Tuist.Sandboxes.SimulatorWarmFloorTest do
  use TuistTestSupport.Cases.DataCase, async: true

  alias Tuist.Sandboxes.SimulatorCreate
  alias Tuist.Sandboxes.SimulatorWarmFloor

  @hour 3600

  test "is the 90th percentile of how many creates needed a Mac within 3 minutes" do
    # Bursts of 3 a day apart: each one's creates count 1, 2 and 3.
    for day <- 0..3, offset <- [0, 80, 170], do: create(@hour + day * 24 * @hour - offset)
    assert SimulatorWarmFloor.for_platform(:ios) == {:ok, 3}
  end

  test "leaves apart creates further apart than a Mac takes to replace" do
    # One clock for all: reading it at each create would shrink the 181 s gaps
    # by however long the previous insert took.
    now = NaiveDateTime.utc_now()
    for n <- 0..5, do: create(0, inserted_at: NaiveDateTime.add(now, -(@hour + n * 181)))
    assert SimulatorWarmFloor.for_platform(:ios) == {:ok, 1}
  end

  test "ignores one large burst among many single creates" do
    for n <- 1..40, do: create(n * @hour)
    for offset <- [1, 2, 3], do: create(@hour + offset)
    assert SimulatorWarmFloor.for_platform(:ios) == {:ok, 1}
  end

  test "times a create by when it was asked for, not by when it got ready" do
    # Ready together, asked for four minutes apart.
    create(@hour, duration_ms: 10)
    create(@hour, duration_ms: 240_000, boot_source: "cold")
    assert SimulatorWarmFloor.for_platform(:ios) == {:ok, 1}
  end

  test "counts only creates that needed a Mac" do
    create(@hour)
    create(@hour, boot_source: "warm_mac")

    for ignored <- [
          [boot_source: "spare"],
          [boot_source: "packed"],
          [boot_source: "refill", account_id: 0],
          [probe: true],
          [platform: "android"],
          [outcome: "refused", boot_source: "cold"]
        ],
        do: create(@hour, ignored)

    assert SimulatorWarmFloor.for_platform(:ios) == {:ok, 2}
  end

  test "drops accounts without a create in 4 days, and is 0 without one in a day" do
    for _ <- 1..5, do: create(5 * 24 * @hour, account_id: 8)
    assert SimulatorWarmFloor.for_platform(:ios) == {:ok, 0}
    create(@hour)
    assert SimulatorWarmFloor.for_platform(:ios) == {:ok, 1}
  end

  test "is 0 once the last create is a day old" do
    create(25 * @hour)
    assert SimulatorWarmFloor.for_platform(:ios) == {:ok, 0}
  end

  test "counts each platform's creates apart, an emulator's within 2 minutes" do
    # 150 s apart: a Mac is still filling, an emulator was replaced.
    for platform <- ["ios", "android"], offset <- [0, 150], do: create(@hour + offset, platform: platform)
    create(@hour + 10, platform: "android")
    create(@hour + 20, platform: "android")
    assert SimulatorWarmFloor.for_platform(:ios) == {:ok, 2}
    assert SimulatorWarmFloor.for_platform(:android) == {:ok, 3}
  end

  test "stops at 8" do
    for _ <- 1..12, do: create(@hour, platform: "android")
    assert SimulatorWarmFloor.for_platform(:android) == {:ok, 8}
  end

  defp create(seconds_ago, attrs \\ []) do
    SimulatorCreate.Buffer.insert(
      Map.merge(
        %{
          id: UUIDv7.generate(),
          account_id: 7,
          simulator_id: Ecto.UUID.generate(),
          sandbox_id: Ecto.UUID.generate(),
          platform: "ios",
          boot_source: "warm",
          outcome: "ready",
          error_code: "",
          error_message: "",
          device_type: "iPhone 18 Pro",
          runtime: "iOS 27.3",
          duration_ms: 30,
          host_simulators: 1,
          probe: false,
          inserted_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -seconds_ago)
        },
        Map.new(attrs)
      )
    )

    SimulatorCreate.Buffer.flush()
  end
end
