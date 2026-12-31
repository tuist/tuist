defmodule Tuist.Sandboxes.PricingTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  import TuistTestSupport.Fixtures.AccountsFixtures
  import TuistTestSupport.Fixtures.SandboxesFixtures

  alias Tuist.Billing
  alias Tuist.Environment
  alias Tuist.RemoteExecution.Usage, as: RemoteExecutionUsage
  alias Tuist.Repo
  alias Tuist.Runners.Allowance
  alias Tuist.Runners.Billing, as: RunnerBilling
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.AmpFreeAllowances
  alias Tuist.Sandboxes.Capacity
  alias Tuist.Sandboxes.FreeCompute
  alias Tuist.Sandboxes.Nodes
  alias Tuist.Sandboxes.Pricing
  alias Tuist.Sandboxes.Query
  alias Tuist.Sandboxes.SandboxEvent
  alias Tuist.Sandboxes.Workers.CaptureAmpCreatorWorker

  @period {~U[2026-10-01 00:00:00Z], ~U[2026-11-01 00:00:00Z]}

  setup do
    stub(Environment, :sandboxes_billing_starts_at, fn -> ~U[2026-09-01 00:00:00Z] end)
    stub(RunnerBilling, :compute_units_by_platform, fn _account_id, _from, _to -> [] end)
    %{account: account_fixture()}
  end

  # A nil end leaves the run open through the meter reading.
  defp ran(account, platform, {vcpus, memory_mb}, from, to, source \\ "api", template \\ "") do
    sandbox_id = Ecto.UUID.generate()

    SandboxEvent.Buffer.insert_all(
      for {event, at} <- [{"started", from}, {"paused", to}], not is_nil(at) do
        %{
          id: UUIDv7.generate(),
          account_id: account.id,
          sandbox_id: sandbox_id,
          event: event,
          source: source,
          vcpus: vcpus,
          memory_mb: memory_mb,
          workspace_gb: 10,
          boot_source: "",
          duration_ms: 0,
          wait_ms: 0,
          guaranteed_cpu_milli: vcpus * 1000,
          error_message: "",
          node_name: "",
          template: template,
          platform: platform,
          repository: "",
          inserted_at: %{DateTime.to_naive(at) | microsecond: {0, 6}}
        }
      end
    )
  end

  # A simulator host's simulator events, and its own deletion.
  defp host(account, platform, events) do
    sandbox_id = Ecto.UUID.generate()

    SandboxEvent.Buffer.insert_all(
      for {event, at} <- events do
        %{
          id: UUIDv7.generate(),
          account_id: account.id,
          sandbox_id: sandbox_id,
          event: event,
          source: "simulator",
          vcpus: 8,
          memory_mb: 24_576,
          workspace_gb: 10,
          boot_source: "",
          duration_ms: 0,
          wait_ms: 0,
          guaranteed_cpu_milli: 8000,
          error_message: "",
          node_name: "",
          template: "",
          platform: platform,
          repository: "",
          inserted_at: %{DateTime.to_naive(at) | microsecond: {0, 6}}
        }
      end
    )
  end

  defp runner_minutes(by_platform) do
    stub(RunnerBilling, :compute_units_by_platform, fn _account_id, _from, _to ->
      for {platform, minutes} <- by_platform, do: %{platform: platform, total_units: minutes * 60_000}
    end)
  end

  describe "metered_units/3" do
    test "counts a Mac's minutes whatever its shape, and a Linux sandbox's value in baseline minutes", %{
      account: account
    } do
      # An hour on the smallest Mac and one on the largest are both an hour.
      ran(account, "darwin", {8, 8192}, ~U[2026-10-05 10:00:00Z], ~U[2026-10-05 11:00:00Z])
      # Events from before the platform was recorded carry none: a Mac's
      # shape, never bursting, tells it apart.
      ran(account, "", {8, 24_576}, ~U[2026-10-05 10:00:00Z], ~U[2026-10-05 11:00:00Z])
      # 10 hours on 4 vCPUs and 8 GiB: 40 vCPU-hours ($1.92) and 80 GiB-hours
      # ($0.48) are $2.40, 1,000 minutes of the $0.0024 Linux baseline.
      ran(account, "linux", {4, 8192}, ~U[2026-10-06 00:00:00Z], ~U[2026-10-06 10:00:00Z])

      {from, to} = @period

      assert Pricing.metered_units(account.id, from, to) == %{macos: 120 * 60_000, linux: 1_000 * 60_000}
    end

    test "leaves out Linux VMs on Macs, which are unpriced", %{account: account} do
      ran(account, "darwin", {8, 8192}, ~U[2026-10-05 10:00:00Z], ~U[2026-10-05 11:00:00Z], "api", "macos")
      ran(account, "darwin", {8, 8192}, ~U[2026-10-05 10:00:00Z], ~U[2026-10-05 12:00:00Z], "api", "linux-arm64")
      {from, to} = @period

      assert Pricing.metered_units(account.id, from, to) == %{macos: 60 * 60_000}
    end

    test "counts nothing before billing starts, and nothing at all while it is unset", %{account: account} do
      ran(account, "darwin", {8, 8192}, ~U[2026-10-05 10:00:00Z], ~U[2026-10-05 11:00:00Z])
      {from, to} = @period

      stub(Environment, :sandboxes_billing_starts_at, fn -> ~U[2026-10-05 10:45:00Z] end)
      assert Pricing.metered_units(account.id, from, to) == %{macos: 15 * 60_000}

      stub(Environment, :sandboxes_billing_starts_at, fn -> nil end)
      assert Pricing.metered_units(account.id, from, to) == %{}
    end

    test "bills each simulator's and emulator's minutes at $0.02, never their host's, once simulators are billed", %{
      account: account
    } do
      # A Mac's own hour, billed as a Mac.
      ran(account, "darwin", {8, 24_576}, ~U[2026-10-05 10:00:00Z], ~U[2026-10-05 11:00:00Z])
      # A simulator Mac up 41 minutes runs one simulator 10:00-10:10, two
      # 10:10-10:30 and one 10:30-10:40: 60 simulator minutes, $1.20, which
      # is 24 macOS minutes. Its own 41 minutes bill nothing.
      ran(account, "darwin", {8, 24_576}, ~U[2026-10-05 10:00:00Z], ~U[2026-10-05 10:41:00Z], "simulator")

      host(account, "darwin", [
        {"simulator_started", ~U[2026-10-05 10:00:00Z]},
        {"simulator_started", ~U[2026-10-05 10:10:00Z]},
        {"simulator_stopped", ~U[2026-10-05 10:30:00Z]},
        {"simulator_stopped", ~U[2026-10-05 10:40:00Z]},
        {"deleted", ~U[2026-10-05 10:41:00Z]}
      ])

      # An emulator whose host was deleted under it, so it never stopped:
      # 6 minutes, $0.12, which is 50 minutes of the $0.0024 Linux baseline.
      host(account, "linux", [
        {"simulator_started", ~U[2026-10-05 11:00:00Z]},
        {"deleted", ~U[2026-10-05 11:06:00Z]}
      ])

      {from, to} = @period

      stub(Environment, :simulators_billing_starts_at, fn -> nil end)
      assert Pricing.metered_units(account.id, from, to) == %{macos: 60 * 60_000}

      stub(Environment, :simulators_billing_starts_at, fn -> ~U[2026-10-01 00:00:00Z] end)
      assert Pricing.metered_units(account.id, from, to) == %{macos: 84 * 60_000, linux: 50 * 60_000}

      # From 10:20: 20 minutes of two simulators and 10 of one, 12 macOS minutes.
      stub(Environment, :simulators_billing_starts_at, fn -> ~U[2026-10-05 10:20:00Z] end)
      assert Pricing.metered_units(account.id, from, to) == %{macos: 72 * 60_000, linux: 50 * 60_000}
    end

    test "bills sleeping persistent sandboxes' archives beyond 10 GiB at $0.03 per GiB-month, once per interval", %{
      account: account
    } do
      # 34 + 16 GiB held 73 hours, less the account's 10 free GiB, is 2,920
      # GiB-hours, 4 GiB-months: $0.12, 50 minutes of the $0.144-an-hour
      # Linux baseline. Applying the allowance to each sandbox would bill 30.
      stub(DateTime, :utc_now, fn -> ~U[2026-10-10 01:00:00.000000Z] end)

      asleep =
        sandbox_fixture(
          account: account,
          state: :archived,
          persistent: true,
          node_name: nil,
          archived_at: ~U[2026-10-07 00:00:00Z],
          archive_bytes: 34 * 1024 * 1024 * 1024
        )

      sandbox_fixture(
        account: account,
        state: :archived,
        persistent: true,
        node_name: nil,
        archived_at: ~U[2026-10-07 00:00:00Z],
        archive_bytes: 16 * 1024 * 1024 * 1024
      )

      # Neither a sandbox with a lifetime nor a paused persistent one is billed.
      sandbox_fixture(
        account: account,
        state: :archived,
        node_name: nil,
        archived_at: ~U[2026-10-07 00:00:00Z],
        archive_bytes: 144 * 1024 * 1024 * 1024
      )

      sandbox_fixture(account: account, state: :paused, persistent: true, archive_bytes: 144 * 1024 * 1024 * 1024)

      Sandboxes.meter_storage()
      # A second run in the same second bills nothing more.
      Sandboxes.meter_storage()
      {from, to} = @period

      assert Pricing.metered_units(account.id, from, to) == %{linux: 50 * 60_000}
      assert Repo.reload!(asleep).storage_metered_at == ~U[2026-10-10 01:00:00Z]
    end

    test "bills nothing while an account's sleeping archives fit in its free 10 GiB", %{account: account} do
      stub(DateTime, :utc_now, fn -> ~U[2026-10-10 01:00:00.000000Z] end)

      for gib <- [6, 4] do
        sandbox_fixture(
          account: account,
          state: :archived,
          persistent: true,
          node_name: nil,
          archived_at: ~U[2026-10-07 00:00:00Z],
          archive_bytes: gib * 1024 * 1024 * 1024
        )
      end

      Sandboxes.meter_storage()
      {from, to} = @period

      assert Pricing.metered_units(account.id, from, to) == %{}
    end

    test "rides on the runner meters' values", %{account: account} do
      runner_minutes(macos: 10)
      ran(account, "darwin", {8, 16_384}, ~U[2026-10-05 10:00:00Z], ~U[2026-10-05 10:30:00Z])
      {from, to} = @period

      assert RemoteExecutionUsage.metered_units_by_platform(account.id, from, to) == [
               %{platform: :macos, total_units: 40 * 60_000}
             ]
    end
  end

  describe "Allowance.sandbox_charges/3" do
    setup do
      stub(Billing, :current_billing_period, fn _account -> nil end)
      :ok
    end

    test "sandboxes spend the free minutes runners left", %{account: account} do
      # 80 of the 100 free macOS minutes went on runners: the Mac's hour uses
      # the other 20 and bills 40 at $0.05. 2,000 of the 2,500 free Linux
      # minutes went on runners: the Linux sandbox's 1,000 minutes bill 500
      # at $0.0024.
      runner_minutes(macos: 80, linux: 2_000)
      ran(account, "darwin", {8, 8192}, ~U[2026-10-05 10:00:00Z], ~U[2026-10-05 11:00:00Z])
      ran(account, "linux", {4, 8192}, ~U[2026-10-06 00:00:00Z], ~U[2026-10-06 10:00:00Z])
      {from, to} = @period

      assert %{
               macos: %{billed: macos_billed, trial_covered: macos_trial},
               linux: %{billed: linux_billed}
             } = Allowance.sandbox_charges(account, @period, Pricing.metered_units(account.id, from, to))

      assert macos_billed == Money.new(200, :USD)
      assert macos_trial == Money.new(0, :USD)
      assert linux_billed == Money.new(120, :USD)
    end

    test "a runner trial covers them", %{account: account} do
      runner_minutes(macos: 200)
      ran(account, "darwin", {8, 8192}, ~U[2026-10-05 10:00:00Z], ~U[2026-10-05 11:00:00Z])
      {from, to} = @period

      account =
        account
        |> Ecto.Changeset.change(runner_trial_started_at: ~U[2026-09-20 00:00:00Z])
        |> Repo.update!()

      units = Pricing.metered_units(account.id, from, to)

      assert %{macos: %{billed: billed, trial_covered: trial_covered}} =
               Allowance.sandbox_charges(account, @period, units)

      assert billed == Money.new(0, :USD)
      assert trial_covered == Money.new(300, :USD)
    end

    test "a partial trial cannot cover more than the period recorded", %{account: account} do
      account = %{account | runner_trial_started_at: ~U[2026-10-05 00:00:00Z]}
      stub(Pricing, :metered_units, fn _, _, _ -> %{macos: 61 * 60_000, linux: 10 * 60_000} end)

      charges = Allowance.sandbox_charges(account, @period, %{macos: 60 * 60_000, linux: 3_010 * 60_000})

      assert charges.macos.trial_covered == Money.new(300, :USD)
      assert charges.macos.billed == Money.new(0, :USD)
      assert charges.linux.billed == Money.new(120, :USD)
    end
  end

  describe "period_breakdown/2" do
    test "splits a period across early access, the free minutes and what is billed", %{account: account} do
      stub(DateTime, :utc_now, fn -> ~U[2026-11-02 00:00:00.000000Z] end)
      stub(Billing, :current_billing_period, fn _account -> nil end)
      stub(Environment, :sandboxes_billing_starts_at, fn -> ~U[2026-10-10 00:00:00Z] end)
      runner_minutes(macos: 60)

      # Before billing started: covered during early access.
      ran(account, "darwin", {8, 8192}, ~U[2026-10-05 10:00:00Z], ~U[2026-10-05 12:00:00Z])
      # After: 40 of the 100 free minutes are left, the other 20 bill $1.00.
      ran(account, "darwin", {8, 8192}, ~U[2026-10-12 10:00:00Z], ~U[2026-10-12 11:00:00Z])

      # A later meter reading must not change the charge for the recorded hour.
      stub(Pricing, :metered_units, fn _, _, _ -> %{macos: 60 * 60_000 - 2785} end)

      breakdown = Pricing.period_breakdown(account, @period)
      macos = Enum.find(breakdown.platforms, &(&1.platform == :macos))

      assert macos.minutes == 180
      assert macos.gross == Money.new(900, :USD)
      assert macos.early_access_credit == Money.new(600, :USD)
      assert macos.included_credit == Money.new(200, :USD)
      assert macos.billed == Money.new(100, :USD)
      assert breakdown.billed == Money.new(100, :USD)
    end

    test "splits a meter between sandboxes and simulators by what each adds to it", %{account: account} do
      stub(DateTime, :utc_now, fn -> ~U[2026-11-02 00:00:00.000000Z] end)
      stub(Billing, :current_billing_period, fn _account -> nil end)
      stub(Environment, :sandboxes_billing_starts_at, fn -> ~U[2026-10-10 00:00:00Z] end)
      stub(Environment, :simulators_billing_starts_at, fn -> ~U[2026-10-01 00:00:00Z] end)
      runner_minutes(macos: 60)

      # 50 simulator minutes before sandbox billing started: $1.00 of early access.
      host(account, "darwin", [
        {"simulator_started", ~U[2026-10-05 10:00:00Z]},
        {"simulator_stopped", ~U[2026-10-05 10:50:00Z]}
      ])

      # After: a Mac's hour, $3.00 or 60 macOS minutes, and 100 simulator
      # minutes, $2.00 or 40. The 40 free minutes left after runners cover
      # 2/5 of the $5.00, so the simulators get $0.80 of them and $1.20 of the
      # $3.00 billed, and the Mac the other $1.20 and $1.80.
      ran(account, "darwin", {8, 8192}, ~U[2026-10-12 10:00:00Z], ~U[2026-10-12 11:00:00Z])

      host(account, "darwin", [
        {"simulator_started", ~U[2026-10-12 10:00:00Z]},
        {"simulator_started", ~U[2026-10-12 10:00:00Z]},
        {"simulator_stopped", ~U[2026-10-12 10:50:00Z]},
        {"simulator_stopped", ~U[2026-10-12 10:50:00Z]}
      ])

      breakdown = Pricing.period_breakdown(account, @period)
      [mac, _linux] = breakdown.sandboxes.platforms
      [ios, android] = breakdown.simulators.platforms

      assert breakdown.billed == Money.new(300, :USD)

      assert {mac.gross, mac.early_access_credit, mac.included_credit, mac.billed} ==
               {Money.new(300, :USD), Money.new(0, :USD), Money.new(120, :USD), Money.new(180, :USD)}

      # The simulators' card starts with their billing: the 50 minutes before
      # it are the meter's early access, on neither card.
      assert ios.minutes == 100
      assert breakdown.platforms |> hd() |> Map.fetch!(:early_access_credit) == Money.new(100, :USD)

      assert {ios.gross, ios.included_credit, ios.billed} ==
               {Money.new(200, :USD), Money.new(80, :USD), Money.new(120, :USD)}

      assert android.gross == Money.new(0, :USD)
      assert breakdown.sandboxes.billed == Money.new(180, :USD)
      assert breakdown.simulators.billed == Money.new(120, :USD)
      assert breakdown.sandboxes.used? and breakdown.simulators.used?

      assert Enum.map(breakdown.simulators.days, &{&1.date, &1.ios, &1.android}) == [
               {~D[2026-10-12], 2.0, 0.0}
             ]

      assert Enum.map(breakdown.sandboxes.days, &{&1.date, &1.dollars}) == [{~D[2026-10-12], 3.0}]
    end
  end

  test "a running Mac is paused at 100 minutes, not a second before" do
    stub(DateTime, :utc_now, fn -> ~U[2026-10-20 12:00:00.000000Z] end)
    stub(Billing, :effective_plan, fn _ -> :air end)

    [spent, under] =
      for start <- [~U[2026-10-20 10:20:00Z], ~U[2026-10-20 10:20:01Z]] do
        account = account_fixture()
        ran(account, "darwin", {8, 8192}, start, nil)
        sandbox_fixture(account: account, platform: :darwin, node_name: "mac")
      end

    expect(Nodes, :call, fn "mac", "pause", %{sandbox_id: id, force: true}, _ ->
      assert id == spent.id
      {:ok, %{}}
    end)

    Sandboxes.pause_spent_sandboxes()
    assert Repo.reload!(spent).state == :paused
    assert Repo.reload!(under).state == :running
  end

  test "a verified creator can't move free Orbs to another account, however old, even after deleting the first Orb", %{
    account: account
  } do
    stub(Environment, :tuist_hosted?, fn -> true end)
    stub(Billing, :effective_plan, fn _ -> :air end)
    # Years older than any new-account window: the allowance is per creator.
    other = account_fixture() |> Ecto.Changeset.change(created_at: ~N[2023-01-01 00:00:00]) |> Repo.update!()
    boundary = ~U[2026-10-31 23:59:59.000000Z]
    stub(DateTime, :utc_now, fn -> boundary end)

    orb = fn owner, creator ->
      [account: owner, amp_orb_id: "amp-#{Ecto.UUID.generate()}", node_name: "node-a"]
      |> sandbox_fixture()
      |> Ecto.Changeset.change(amp_creator_user_id: creator)
      |> Repo.update!()
    end

    first = orb.(account, "creator")
    Sandboxes.enforce_amp_allowance(first)
    Repo.delete!(first)
    second = orb.(other, "creator")
    neighbor = orb.(other, "another-creator")
    same = orb.(account, "creator")

    expect(Nodes, :call, fn "node-a", "pause", %{sandbox_id: id}, _ ->
      assert id == second.id
      {:ok, %{}}
    end)

    Sandboxes.pause_spent_sandboxes()
    assert Repo.reload!(neighbor).state == :running
    assert Repo.reload!(same).state == :running
    paused = Repo.reload!(second)
    assert paused.state == :paused
    assert {:error, :allowance_exhausted} = Sandboxes.resume(paused)

    stub(DateTime, :utc_now, fn -> DateTime.add(boundary, 1) end)
    stub(Capacity, :admit, fn _, _ -> {:error, :no_capacity} end)
    assert {:error, :no_capacity} = Sandboxes.resume(paused)

    stub(DateTime, :utc_now, fn -> boundary end)
    stub(Billing, :effective_plan, fn _ -> :pro end)
    stub(Capacity, :admit, fn sandbox, _opts -> {:ok, sandbox} end)
    expect(Nodes, :call, fn "node-a", "resume", _, _ -> {:ok, %{}} end)
    assert {:ok, %{state: :running}} = Sandboxes.resume(paused)
  end

  describe "FreeCompute.state/3" do
    setup do
      stub(Environment, :tuist_hosted?, fn -> true end)
      stub(DateTime, :utc_now, fn -> ~U[2026-10-20 12:00:00.000000Z] end)
      stub(Billing, :effective_plan, fn _ -> :air end)
      stub(Billing, :current_billing_period, fn _account -> nil end)
      :ok
    end

    defp orb(account, creator, state \\ :running) do
      [account: account, amp_orb_id: "amp-#{Ecto.UUID.generate()}", node_name: "node-a", state: state]
      |> sandbox_fixture()
      |> Ecto.Changeset.change(amp_creator_user_id: creator)
      |> Repo.update!()
    end

    test "places each account and Orb in the first state that holds", %{account: account} do
      holder = account_fixture()
      FreeCompute.state(holder, orb(holder, "creator"), :claim)
      claimed = orb(account, "creator")

      assert FreeCompute.state(holder, orb(holder, "creator"), :check) == :free
      assert FreeCompute.state(account, claimed, :check) == :claimed_elsewhere
      assert FreeCompute.state(account, orb(account, "someone-else"), :check) == :free

      stub(Billing, :effective_plan, fn _ -> :pro end)
      assert FreeCompute.state(account, claimed, :check) == :billed

      stub(Billing, :effective_plan, fn _ -> :air end)

      trial =
        account_fixture() |> Ecto.Changeset.change(runner_trial_started_at: ~U[2026-10-19 12:00:00Z]) |> Repo.update!()

      assert FreeCompute.state(trial, orb(trial, "creator"), :check) == :trial

      # Its own spent minutes come first, even with the creator's month unclaimed.
      spent = account_fixture()
      ran(spent, "darwin", {8, 8192}, ~U[2026-10-05 10:00:00Z], ~U[2026-10-05 11:40:00Z])
      assert FreeCompute.state(spent, orb(spent, "someone-else"), :check) == :spent

      stub(Environment, :sandboxes_billing_starts_at, fn -> nil end)
      assert FreeCompute.state(account, claimed, :check) == :not_billed

      assert Enum.filter(
               [:not_billed, :trial, :billed, :spent, :unverified, :claimed_elsewhere, :free],
               &FreeCompute.refused?/1
             ) == [:spent, :unverified, :claimed_elsewhere]
    end

    test "an unverified Orb loses free compute exactly one hour after creation", %{account: account} do
      paused = orb(account, nil, :paused)
      now = DateTime.utc_now()
      assert FreeCompute.state(account, %{paused | inserted_at: DateTime.add(now, -3599)}, :check) == :free
      assert FreeCompute.state(account, %{paused | inserted_at: DateTime.add(now, -3600)}, :check) == :unverified
    end

    test "a create or resume only reads the allowance, so a refused one claims nothing", %{account: account} do
      paused = orb(account, "creator", :paused)
      stub(Capacity, :admit, fn _, _ -> {:error, :no_capacity} end)

      assert {:error, :no_capacity} = Sandboxes.resume(paused)
      assert AmpFreeAllowances.state(account, paused) == :unclaimed

      # The account that runs an Orb first holds the month; the paused one
      # is then refused instead.
      other = account_fixture()
      FreeCompute.state(other, orb(other, "creator"), :claim)
      assert {:error, :allowance_exhausted} = Sandboxes.resume(paused)
      assert AmpFreeAllowances.state(account, paused) == :claimed_elsewhere
    end
  end

  test "failed creator verification pauses a free Orb and a resume cannot renew its grace period", %{account: account} do
    stub(Environment, :tuist_hosted?, fn -> true end)
    stub(Billing, :effective_plan, fn _ -> :air end)
    old = DateTime.add(DateTime.utc_now(), -61, :minute)

    orb =
      sandbox_fixture(account: account, amp_orb_id: "amp-#{Ecto.UUID.generate()}", node_name: "node-a", inserted_at: old)

    stub(Sandboxes, :exec_running, fn _, command, _ ->
      assert command == ["/usr/local/bin/amp", "orb", "id-token", "--audience", "https://tuist.dev"]
      {:ok, %{exit_code: 1}}
    end)

    stub(Sentry, :capture_message, fn _, _ -> {:ok, "event"} end)
    expect(Nodes, :call, fn "node-a", "pause", _, _ -> {:ok, %{}} end)

    assert {:cancel, {:creator_command_failed, 1}} =
             perform_job(CaptureAmpCreatorWorker, %{sandbox_id: orb.id}, inserted_at: old)

    paused = Repo.reload!(orb)
    assert paused.state == :paused
    assert {:error, :allowance_exhausted} = Sandboxes.resume(paused)
  end

  test "rejected proof pauses only unverified hosted free Orbs", %{account: account} do
    stub(Sandboxes, :exec_running, fn _, _, _ -> {:ok, %{exit_code: 0, stdout: "invalid"}} end)
    stub(Tuist.OIDC, :amp_creator, fn _, _ -> {:error, :invalid_token} end)
    stub(Sentry, :capture_message, fn _, _ -> {:ok, "event"} end)
    expect(Nodes, :call, fn "node-a", "pause", _, _ -> {:ok, %{}} end)

    for {hosted, plan, creator, state} <- [
          {true, :air, nil, :paused},
          {true, :air, "verified", :running},
          {true, :pro, nil, :running},
          {false, :air, nil, :running}
        ] do
      stub(Environment, :tuist_hosted?, fn -> hosted end)
      stub(Billing, :effective_plan, fn _ -> plan end)

      orb =
        [account: account, amp_orb_id: "amp-#{Ecto.UUID.generate()}", node_name: "node-a"]
        |> sandbox_fixture()
        |> Ecto.Changeset.change(amp_creator_user_id: creator)
        |> Repo.update!()

      assert {:cancel, :invalid_creator_proof} = perform_job(CaptureAmpCreatorWorker, %{sandbox_id: orb.id})
      assert Repo.reload!(orb).state == state
    end
  end

  test "the sweep enforces verification per Orb even if capture never ran", %{account: account} do
    stub(Environment, :tuist_hosted?, fn -> true end)
    stub(Billing, :effective_plan, fn _ -> :air end)
    old = DateTime.add(DateTime.utc_now(), -61, :minute)

    expired =
      sandbox_fixture(account: account, amp_orb_id: "amp-#{Ecto.UUID.generate()}", node_name: "node-a", inserted_at: old)

    booting = sandbox_fixture(account: account, amp_orb_id: "amp-#{Ecto.UUID.generate()}")
    plain = sandbox_fixture(account: account, inserted_at: old)

    expect(Nodes, :call, fn "node-a", "pause", %{sandbox_id: id}, _ ->
      assert id == expired.id
      {:ok, %{}}
    end)

    Sandboxes.pause_spent_sandboxes()
    assert Repo.reload!(expired).state == :paused
    assert Repo.reload!(booting).state == :running
    assert Repo.reload!(plain).state == :running
  end

  describe "the free tier" do
    setup %{account: account} do
      stub(DateTime, :utc_now, fn -> ~U[2026-10-20 12:00:00.000000Z] end)
      stub(Billing, :effective_plan, fn _account -> :air end)
      stub(Billing, :current_billing_period, fn _account -> nil end)
      # 40 free macOS minutes left after runners; the Mac's hour spends them.
      runner_minutes(macos: 60)
      ran(account, "darwin", {8, 8192}, ~U[2026-10-05 10:00:00Z], ~U[2026-10-05 11:00:00Z])
      :ok
    end

    test "a free account's Macs spend the runners' allowance and then refuse new sandboxes", %{account: account} do
      assert Allowance.exhausted?(account)
      reject(&Capacity.place/1)

      assert {:error, :allowance_exhausted} = Sandboxes.create_sandbox(account, %{})
      assert Sandboxes.list_sandboxes(account) == []
      assert %{status: :forbidden, code: "allowance_exhausted"} = Query.error(:allowance_exhausted)
    end

    test "a free account past its minutes cannot resume, and its sandboxes stay as they were", %{account: account} do
      paused = sandbox_fixture(account: account, state: :paused, node_name: "node-a")
      archived = sandbox_fixture(account: account, state: :archived, node_name: nil, archive_key: "k")
      running = sandbox_fixture(account: account, state: :running, node_name: "node-a")
      reject(&Nodes.call/4)
      reject(&Capacity.place/1)

      for sandbox <- [paused, archived] do
        assert {:error, :allowance_exhausted} = Sandboxes.resume(sandbox)
        assert {:error, :allowance_exhausted} = Sandboxes.ensure_running(sandbox)
        assert {:error, :allowance_exhausted} = Sandboxes.prepare_shared_residency(sandbox, "turn")
        assert Repo.reload!(sandbox).state == sandbox.state
      end

      assert {:ok, %{state: :running}} = Sandboxes.ensure_running(running)
    end

    test "the sweep pauses spent runs but leaves simulator hosts, execution VMs and trial accounts alone", %{
      account: account
    } do
      running = sandbox_fixture(account: account, node_name: "node-a", residency_work_id: "turn")
      host = sandbox_fixture(account: account, simulator_host: true)
      executor = sandbox_fixture(account: account, purpose: :remote_execution)

      trial =
        account_fixture() |> Ecto.Changeset.change(runner_trial_started_at: ~U[2026-10-19 12:00:00Z]) |> Repo.update!()

      covered = sandbox_fixture(account: trial)

      expect(Nodes, :call, fn "node-a", "pause", %{sandbox_id: id}, _ ->
        assert id == running.id
        {:ok, %{}}
      end)

      Sandboxes.pause_spent_sandboxes()
      assert %{state: :paused, residency_work_id: nil} = Repo.reload!(running)
      for sandbox <- [host, executor, covered], do: assert(Repo.reload!(sandbox).state == :running)
    end

    test "a paid account past the free minutes still resumes", %{account: account} do
      stub(Billing, :effective_plan, fn _account -> :pro end)
      paused = sandbox_fixture(account: account, state: :paused, node_name: "node-a")
      stub(Capacity, :admit, fn sandbox, _opts -> {:ok, sandbox} end)
      expect(Nodes, :call, fn "node-a", "resume", _args, _opts -> {:ok, %{}} end)

      assert {:ok, %{state: :running}} = Sandboxes.resume(paused)
    end

    test "simulator hosts are not refused until simulators are billed", %{account: account} do
      stub(Environment, :simulators_billing_starts_at, fn -> nil end)
      stub(Capacity, :place, fn _sandbox -> {:error, :no_capacity} end)

      assert {:error, :no_capacity} = Sandboxes.create_sandbox(account, %{}, simulator_host: true)
      assert {:error, :allowance_exhausted} = Sandboxes.create_sandbox(account, %{})
    end

    test "sandbox usage before billing starts spends none of it", %{account: account} do
      stub(Environment, :sandboxes_billing_starts_at, fn -> ~U[2026-12-01 00:00:00Z] end)

      refute Allowance.exhausted?(account)
    end
  end
end
