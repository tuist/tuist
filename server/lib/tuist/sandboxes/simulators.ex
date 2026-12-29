defmodule Tuist.Sandboxes.Simulators do
  @moduledoc """
  Cloud simulators: an agent asks for a simulator and gets one device on a
  host of its own account, without holding the host itself.

  An iOS simulator is a device `Tuist.Sandboxes.Devices.create/3` clones into
  the device set named by the simulator's own `id`, which the agent passes as
  `session` to the device tools. Up to four of one account's iOS simulators
  share a Mac (`max_per_host/1`, see `@max_per_host`). An Android
  emulator is an AVD named by that `id` on a Linux sandbox of the `android`
  template, one to a host (`max_per_host(:android)`). A create past that
  boots another host for the account. Hosts never hold two accounts' simulators: simulators are
  processes of the VM, and the VM is the only boundary between accounts.

  The hosts are ordinary sandboxes of the account (`purpose: :agent`). An
  emulator's host counts against the account's Linux limits. A Mac does not
  count against its macOS limit: the account runs at most
  `simulator_concurrency_limit` iOS simulators at once (`in_use/1`), and a
  create or restore past it answers `{:simulator_limit, limit}` at once.
  Simulators are billed as simulators
  (`Tuist.Sandboxes.Analytics.billable_usage/4`). An iOS simulator idle for
  `idle_seconds/0` is paused (`reap/0`): its device is saved to the
  account's storage and taken off its Mac, and the next action restores it
  on any Mac of the account (`wake/2`) under the same ID. An idle emulator is
  deleted. A host left with no simulator is deleted with its last one.
  """
  import Ecto.Query

  alias Tuist.Accounts.Account
  alias Tuist.Accounts.AccountToken
  alias Tuist.Accounts.User
  alias Tuist.Accounts.UserToken
  alias Tuist.AppBuilds
  alias Tuist.AppBuilds.AppBuild
  alias Tuist.AppBuilds.Preview
  alias Tuist.AppBuilds.RackStorage
  alias Tuist.Environment
  alias Tuist.FeatureFlags
  alias Tuist.Repo
  alias Tuist.Runners.Allowance
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.DeviceFrame
  alias Tuist.Sandboxes.Devices
  alias Tuist.Sandboxes.Events
  alias Tuist.Sandboxes.ExposedPort
  alias Tuist.Sandboxes.Ports
  alias Tuist.Sandboxes.Pricing
  alias Tuist.Sandboxes.Query
  alias Tuist.Sandboxes.Sandbox
  alias Tuist.Sandboxes.Simulator
  alias Tuist.Sandboxes.SimulatorActivity
  alias Tuist.Sandboxes.SimulatorArtifacts
  alias Tuist.Sandboxes.SimulatorCreate
  alias Tuist.Sandboxes.SimulatorDevices
  alias Tuist.Sandboxes.SimulatorHelper
  alias Tuist.Sandboxes.SimulatorRestore
  alias Tuist.Sandboxes.SimulatorWarmFloor
  alias Tuist.Sandboxes.Tasks
  alias Tuist.Sandboxes.Uploads
  alias Tuist.Storage

  require Logger

  # iOS: four per 8 vCPU / 24 GiB VM, so eight per rack host, which runs two
  # such VMs. Devices boot without `Devices`' `@disabled_services`. With four
  # iPhone 18 Pro clones (iOS 27.2) each rendering a canvas animation
  # nonstop, the VM used every core and compressed 11 GB but never swapped,
  # each create took 13-32 s, and describe-ui, tap and screenshot answered in
  # 0.5-2.5 s. A fifth swapped 1.8 GB and its boot took 21 s (2026-12-17).
  # Before the services were disabled, three rendering apps were the most a
  # VM took: a third's create took up to 143 s and a fourth restarted the
  # guest (production, 2026-12-14).
  @max_ios 4
  @max_per_host %{ios: @max_ios, android: 1}
  @idle_seconds 600
  # A macOS host saves a VM to disk 30 s after its last command unless the
  # server holds it, and CI then takes the slot it freed, so the simulator
  # cannot resume (production, 2026-12-21: a Mac evicted 45 s after its
  # first simulator booted). A Mac keeps this hold while it has simulators.
  @host_hold "simulators"
  # A simulator still `creating` after this lost its create task, such as to
  # a server restart.
  @stuck_seconds 300
  @pause_concurrency 8
  # A simulator still `pausing` or `resuming` after this lost its task: the
  # save and the restore each take up to five minutes on the Mac.
  @transition_stuck_seconds 900
  # A restore shows it is alive this often, and one silent for longer than
  # `@restore_silent_seconds` lost its server, so another one takes it over.
  @restore_beat_ms 10_000
  @restore_silent_seconds 30
  # A deploy drops the Mac's connection while its script runs on.
  @restore_resends 2
  # How long an action waits for a paused simulator to be restored. A restore
  # onto the account's running Mac took about 20 s (353 MB: 9 s download, 3 s
  # unpack, 6 s boot, production, 2026-12-22); one that boots a Mac takes
  # longer, and the caller is answered `resuming` meanwhile.
  @resume_wait_ms 45_000
  # How long a restore every Mac refuses for room keeps placing itself. After
  # a deploy the Macs took about 45 s to reconnect to the new servers, and
  # four restores were refused meanwhile (production, 2026-12-24).
  @restore_room_wait_ms 120_000
  @restore_room_poll_ms 2_000
  # A warm emulator is replaced after an hour unclaimed: its command ends six
  # hours after its boot, so a claimed one keeps at least five.
  @warm_max_age_seconds 3600
  # Pinned to Xcode 27.2 on macOS 27 (`macos-bundle-27-macos-27-xcode-27-2`),
  # the image the macOS sandbox warm pools hold (production, 2026-12-14: the
  # Mac came warm in 0.7 s, the first simulator call took 2.4 s, and cloning
  # and booting an iPhone 18 Pro 9 s). Xcode 26.6's image mounts and scans all
  # 16 of its runtimes first, which took 45 to 51 s of every first create.
  # Without an Xcode the Mac takes the sandbox default, which can move; an
  # `os_version` alone keeps the default Xcode, so both are pinned.
  @host_shape %{platform: :darwin, vcpus: 8, memory_mb: 24_576, xcode_version: "27.2", os_version: "macos-27"}
  # Android emulators run on a Linux sandbox of the `android` template, whose
  # KVM guest kernel exposes /dev/kvm (infra/sandbox-kvm-kernel), one
  # emulator to a host. One idle API 34 emulator held 3.6 GiB of an 8 GiB
  # sandbox (staging, 2026-12-14) and 3.9 GiB in production (2026-12-17), so
  # 8 GiB leaves it headroom without leaning on bursting, and the host is
  # guaranteed 2 vCPUs (`Sandbox.guaranteed_cpu_milli/1`). Three to a
  # 16 GiB host needed 4 guaranteed vCPUs on one node, which peak hours in
  # production refused for minutes (2026-12-16 and 17). The workspace holds
  # the AVD: emulator 37.3.10 refuses to start pixel_7 with less than 12 GiB
  # free there ("need 12288.00 MB"; a 12 GB workspace had 11.1 GiB,
  # production 2026-12-17), and a running emulator used 6.2 GB of a 24 GB
  # one, so 16 GB holds it. A larger workspace only raises the host's disk
  # ceiling (production refused a 40 GB one on every node, 2026-12-16).
  @android_host_shape %{platform: :linux, vcpus: 4, memory_mb: 8192, workspace_gb: 16}
  @default_device %{ios: "iPhone 18 Pro", android: "pixel_7"}
  # The iPhones of a warm Mac, most wanted first: two of the default, so an
  # account's second one is instant too, and the other two models most accounts
  # test on (682 accounts, production, December 2026).
  @warm_mix ["iPhone 18 Pro", "iPhone 18 Pro", "iPhone 17", "iPhone 17 Pro"]
  @host_states [:creating, :running, :resuming, :paused]
  # Every create looks for a host under this lock, so two creates do not
  # both take the last slot of a Mac. Booting a new Mac happens outside it.
  @lock_namespace 7304
  # The key of the lock above that counts the fleet's Macs; an account's
  # key is its id, which starts at 1.
  @fleet_lock_key 0
  # The key under which creates of devices the warm pool lacks take a warm
  # Mac, so two at once do not take the last two. Taken after the account's.
  @warm_lock_key -1
  @capacity_wait_ms 25_000
  # How long a create that packed onto a Mac still booting waits for it,
  # past the booting create's own wait for room and its boot. Under the
  # reaper's 5 minutes for a stuck create (`@stuck_seconds`).
  @booting_host_wait_ms 240_000
  @booting_host_poll_ms 500
  # The Mac ports simulators' live views serve on, one each.
  @view_ports 3300..3399
  # The Mac ports simulators' resident helpers take actions on, one each.
  @helper_ports 3400..3499
  @view_watched_seconds 300
  # An account's Mac boots no spare until this long after someone last
  # watched a live view on it: a boot stalled the stream for up to 0.6 s and
  # left 4% of its frames over 50 ms apart, while up to three idle
  # simulators changed nothing (8 vCPU / 24 GiB, iOS 27.3, 2026-12-22). Over
  # the 30 s between the gateway's checks of an open view.
  @unwatched_seconds 60
  # The codes of a create the fleet, the account's limits or its allowance
  # had no room for, which `record_create/4` counts as refused, not failed.
  @refusal_codes ~w(fleet_busy no_node allowance_exhausted account_limit member_limit simulator_limit rate_limited)
  @nil_uuid "00000000-0000-0000-0000-000000000000"
  # Why a free account's simulator is paused once its minutes are spent
  # (`pause_spent/0`), or stays paused (`restore/1`).
  @spent_message "This account has used this month's free minutes, so this simulator is paused. Its apps and data are saved. " <>
                   "An account admin can upgrade the plan in the account's billing settings to keep using it now; otherwise it can be restored next month."

  # The devices the dashboard offers to create, newest first. iOS: the
  # current iPhones and iPads the image's newest runtime supports (iOS 27.3
  # on `macos-bundle-27-macos-27-xcode-27-2`, `simctl list runtimes`,
  # production, 2026-12-21; older ones and iPhone Duo, whose fold the device
  # frame does not draw, are left out). Android: the hardware profiles
  # production booted. The API and CLI still take any device type.
  @device_choices %{
    ios: [
      "iPhone 18 Pro",
      "iPhone 18 Pro Max",
      "iPhone Air",
      "iPhone 17 Pro",
      "iPhone 17 Pro Max",
      "iPhone 17",
      "iPhone 17e",
      "iPhone 16 Pro",
      "iPhone 16",
      "iPhone 16e",
      "iPad Pro 13-inch (M5)",
      "iPad Pro 11-inch (M5)",
      "iPad Air 13-inch (M4)",
      "iPad Air 11-inch (M4)",
      "iPad (A16)",
      "iPad mini (A20 Pro)"
    ],
    android: ["pixel_7"]
  }

  def max_per_host(platform \\ :ios), do: Map.fetch!(@max_per_host, platform)
  def device_choices(platform), do: Map.fetch!(@device_choices, platform)

  @doc """
  The iOS runtimes the dashboard offers, newest first, as the simulator Macs'
  image has them (`macos-bundle-27-macos-27-xcode-27-2`, production,
  2026-12-21). Without one, a create takes the newest. iOS 27.1 is left out:
  it runs one device type there. 27.0, 27.2 and 27.3 have warm devices to
  clone, so a warm type boots in about 30 s and another in about 55 s
  (iOS 27.0, production, 2026-12-21).
  """
  def runtime_choices, do: ["iOS 27.3", "iOS 27.2", "iOS 27.0"]
  def default_device(platform), do: Map.fetch!(@default_device, platform)
  def idle_seconds, do: @idle_seconds
  def view_ports, do: @view_ports

  @doc """
  Creates a simulator of `device_type` on one of the account's hosts of its
  `platform:` (`:ios`, the default, or `:android`) with a free slot, or on a
  new one, and boots it. An iOS `device_type` is a simulator device type
  (`iPhone 18 Pro`), an Android one a hardware profile (`pixel_7`). An iOS
  simulator takes `runtime:` (`iOS 27.2`), else the Mac's newest runtime.

  The simulator's row is inserted first, and placing and booting it run in
  a task of their own, which `wait_ms:` (default: until it ends) waits for.
  A simulator not ready by then is answered `creating`, and the task goes
  on without its caller: waiting for room and booting a host can outlast
  the proxy in front of the server (Cloudflare answers 524 after 100 s,
  production, 2026-12-17), whose caller then saw a failure even when the
  create succeeded. A create that fails while its caller waits deletes the
  row and answers the error; one that fails later keeps the row `failed`
  with the error, which `reap/0` deletes.
  """
  def create(%Account{} = account, device_type, opts \\ []) do
    platform = Keyword.get(opts, :platform, :ios)
    device_type = device_type || default_device(platform)
    opts = Keyword.put(opts, :started_at, System.monotonic_time(:millisecond))

    with :ok <- runtime_supported(platform, opts[:runtime]),
         :ok <- platform_enabled(account, platform),
         :ok <- allowance(account, %Simulator{account_id: account.id, platform: platform, device_type: device_type}, opts) do
      # An iOS simulator takes the spare booted on the account's Mac first,
      # then packs onto that Mac, which boots a device but holds no new slot;
      # a warm Mac comes next, with its iPhone when that is the device asked
      # for. An emulator always has a host of its own.
      with :none <- claim_spare(account, platform, device_type, opts),
           :none <- claim_warm_host(account, platform, device_type, opts),
           :none <- boot_on_warm_mac(account, platform, device_type, opts),
           do: create_cold(account, platform, device_type, opts)
    end
  end

  defp claim_warm_host(account, platform, device_type, opts) do
    if platform == :ios and host_with_slot(account.id, :ios),
      do: :none,
      else: claim_warm(account, platform, device_type, opts)
  end

  defp create_cold(account, platform, device_type, opts) do
    opts = Keyword.put_new_lazy(opts, :started_at, fn -> System.monotonic_time(:millisecond) end)

    simulator = new_simulator(account, platform, device_type, opts)
    with {:ok, simulator} <- insert(account, simulator, opts), do: start(account, simulator, opts)
  end

  defp new_simulator(account, platform, device_type, opts) do
    struct!(
      %Simulator{
        id: Ecto.UUID.generate(),
        account_id: account && account.id,
        platform: platform,
        device_type: device_type,
        last_active_at: now()
      },
      Keyword.take(opts, [:created_by_user_id, :created_by_account_token_id])
    )
  end

  # A warm simulator has no account to count against.
  defp insert(nil, simulator, _opts), do: {:ok, Repo.insert!(simulator)}

  defp insert(account, %Simulator{platform: platform} = simulator, opts) do
    result =
      Repo.transaction(fn ->
        case room(account.id, platform) do
          :ok -> Repo.insert!(simulator)
          {:error, reason} -> Repo.rollback(reason)
        end
      end)

    with {:error, {:simulator_limit, _limit}} <- result do
      record_refusal(account.id, simulator.id)
      record_create(simulator, "", result, opts)
    end

    result
  end

  # The account runs at most `simulator_concurrency_limit` iOS simulators,
  # counted under its create lock, which every simulator of the account
  # takes until its row is inserted or claimed, so racing creates don't both
  # take the last one. Emulators count against the Linux limits through
  # their hosts instead. `except` is a warm simulator being claimed, already
  # moved to the account in the same transaction.
  defp room(account_id, platform, except \\ nil)

  defp room(account_id, :ios, except) do
    Repo.query!("SELECT pg_advisory_xact_lock($1, $2::integer)", [@lock_namespace, account_id])
    limit = Repo.one!(from(a in Account, where: a.id == ^account_id, select: a.simulator_concurrency_limit))
    held = live(account_id)
    held = if except, do: where(held, [s], s.id != ^except), else: held

    if Repo.aggregate(held, :count) < limit, do: :ok, else: {:error, {:simulator_limit, limit}}
  end

  defp room(_account_id, _platform, _except), do: :ok

  # A simulator being saved or restored holds a slot on a Mac, so it counts;
  # a paused one holds none until it is restored, which takes room again.
  defp live(account_id),
    do:
      from(s in Simulator,
        where: s.account_id == ^account_id and s.platform == :ios and s.state in [:creating, :ready, :pausing, :resuming]
      )

  @doc "How many iOS simulators the account runs, as its `simulator_concurrency_limit` counts them."
  def in_use(account_id), do: Repo.aggregate(live(account_id), :count)

  # The demand `Tuist.Sandboxes.ConcurrencySizing` grows the limit for. A
  # refused create leaves nothing to retry, so each one is its own request; a
  # paused simulator refused again on a later action is the same request.
  defp record_refusal(account_id, simulator_id) do
    now = DateTime.utc_now()

    Repo.insert_all(
      "sandbox_limit_refusals",
      [
        %{
          account_id: account_id,
          platform: "simulators",
          request_key: "simulator:" <> simulator_id,
          cpu_milli: 0,
          memory_mb: 0,
          first_refused_at: now,
          refused_at: now
        }
      ],
      on_conflict: [inc: [refusals: 1], set: [refused_at: now]],
      conflict_target: [:account_id, :request_key]
    )
  end

  defp start(account, simulator, opts) do
    task = Task.Supervisor.async_nolink(Tasks, fn -> boot(account, simulator, opts) end)

    case Task.yield(task, Keyword.get(opts, :wait_ms, :infinity)) || Task.ignore(task) do
      {:ok, {:ok, ready}} ->
        {:ok, ready}

      {:ok, {:error, _reason} = error} ->
        Repo.delete_all(from(s in Simulator, where: s.id == ^simulator.id))
        error

      {:exit, reason} ->
        if crashed = Repo.get(Simulator, simulator.id) do
          if crashed.state == :creating,
            do: record_create(crashed, new_host_source(account), {:error, :create_crashed}, opts)

          remove(crashed)
        end

        exit(reason)

      nil ->
        {:ok, simulator}
    end
  end

  # Takes a booted simulator of the warm pool (`refill_warm/0`) with its host,
  # so the create answers in about a second instead of a cold host and
  # device boot (25 s for an emulator, production, 2026-12-17). The device
  # was booted as the session its row's id names, so moving the rows is all
  # a claim does. A claimed Mac is the account's from then on and takes its
  # later simulators. Any refusal, the account's limits included, leaves the
  # create to boot cold, which waits for them and answers them as it always
  # did.
  defp claim_warm(%Account{} = account, platform, device_type, opts) do
    creator = Map.new(Keyword.take(opts, [:created_by_user_id, :created_by_account_token_id]))

    from([s] in warm(platform), where: s.device_type == ^device_type, where: ^runtime_matches(opts[:runtime]))
    |> claimable()
    |> Enum.find_value(:none, fn {warm, host} ->
      case adopt(account, warm, host, creator) do
        {:ok, simulator} ->
          Events.record(%{host | account_id: account.id}, "simulator_started")
          record_create(simulator, "warm", {:ok, simulator}, opts)
          {:ok, simulator}

        # A parallel create of the account may have claimed this Mac first,
        # and its other iPhones are the account's to take.
        {:error, _reason} ->
          with :none <- claim_spare(account, platform, device_type, opts), do: nil
      end
    end)
  end

  # Warm simulators with their hosts. Oldest first, since they have the least
  # time left; a few hosts, since concurrent creates race for the oldest. A
  # Mac holds several, and a claim takes it whole, so one of each.
  defp claimable(warm) do
    from([s, h] in warm,
      where: s.state == :ready and h.state == :running,
      order_by: [asc: s.inserted_at],
      select: {s, h}
    )
    |> Repo.all()
    |> Enum.uniq_by(fn {_warm, host} -> host.id end)
    |> Enum.take(3)
  end

  # Boots a device or runtime the pool does not hold on a warm Mac, which
  # saves the Mac's own boot. The Mac's iPhones become the account's spares.
  # It leaves the last warm Mac: this create waits for a device boot either
  # way, and one of a device the Mac holds would lose an instant start.
  # Tuist's probe asks for such a device to test a cold boot, so it gets one.
  # Any refusal leaves the create to boot cold, as in `claim_warm/4`.
  defp boot_on_warm_mac(account, :ios, device_type, opts) do
    with false <- Keyword.get(opts, :probe, false),
         nil <- host_with_slot(account.id, :ios),
         %Simulator{} = simulator <- adopt_mac(account, new_simulator(account, :ios, device_type, opts)) do
      start(account, simulator, opts)
    else
      _probe_or_no_mac -> :none
    end
  end

  defp boot_on_warm_mac(_account, _platform, _device_type, _opts), do: :none

  defp adopt_mac(account, simulator) do
    creator = Map.take(simulator, [:created_by_user_id, :created_by_account_token_id])

    :ios
    |> warm()
    |> claimable()
    |> Enum.find_value(fn {_warm, host} ->
      case Sandboxes.adopt(account, host, creator, fn -> insert_on(host, account, simulator) end) do
        {:ok, simulator} -> simulator
        {:error, _reason} -> nil
      end
    end)
  end

  # `room/3` takes the account's create lock, under which a parallel create
  # may turn out to have got the account a Mac.
  defp insert_on(host, account, simulator) do
    with :ok <- room(account.id, :ios),
         :ok <- no_slot(account.id, :ios),
         :ok <- another_warm_mac(host.id),
         do: {:ok, Repo.insert!(%{simulator | sandbox_id: host.id, helper_port: free_helper_port(host.id)})}
  end

  defp another_warm_mac(host_id) do
    Repo.query!("SELECT pg_advisory_xact_lock($1, $2::integer)", [@lock_namespace, @warm_lock_key])

    if Repo.exists?(from([s, h] in warm(:ios), where: s.state == :ready and h.state == :running and h.id != ^host_id)),
      do: :ok,
      else: {:error, :last_warm_mac}
  end

  # Takes a spare simulator (`refill_spares/0`) of a Mac the account
  # already has, which costs no Mac and answers at once. Any refusal leaves
  # the create to pack, which answers the account's limit as it always did.
  defp claim_spare(%Account{} = account, :ios, device_type, opts) do
    creator = Map.new(Keyword.take(opts, [:created_by_user_id, :created_by_account_token_id]))

    claimed =
      Repo.transaction(fn ->
        Repo.query!("SELECT pg_advisory_xact_lock($1, $2::integer)", [@lock_namespace, account.id])

        spares =
          Repo.all(
            from(s in Simulator,
              join: h in Sandbox,
              on: h.id == s.sandbox_id,
              where: is_nil(s.account_id) and s.state == :ready and s.device_type == ^device_type,
              where: h.account_id == ^account.id and h.state == :running and is_nil(h.delete_requested_at),
              where: ^runtime_matches(opts[:runtime]),
              order_by: [asc: s.inserted_at],
              select: {s, h}
            )
          )

        with {spare, host} <- Enum.find(spares, :none, fn {_, host} -> owned_on(host.id) < max_per_host(:ios) end),
             {:ok, simulator} <- move_warm(account, spare, creator),
             :ok <- room(account.id, :ios, simulator.id) do
          {simulator, host}
        else
          _none_or_refused -> Repo.rollback(:none)
        end
      end)

    case claimed do
      {:ok, {simulator, host}} ->
        Events.record(host, "simulator_started")
        record_create(simulator, "spare", {:ok, simulator}, opts)
        {:ok, simulator}

      {:error, :none} ->
        :none
    end
  end

  defp claim_spare(_account, _platform, _device_type, _opts), do: :none

  defp owned_on(host_id),
    do: Repo.aggregate(from(s in Simulator, where: s.sandbox_id == ^host_id and not is_nil(s.account_id)), :count)

  # A create that names a runtime takes only a warm simulator on it.
  defp runtime_matches(nil), do: dynamic(true)
  defp runtime_matches(runtime), do: dynamic([s], s.runtime == ^runtime)

  # An emulator boots the image's one system image, so only a simulator
  # takes a runtime, named as simctl names it (`iOS 27.2`). The Mac answers
  # one it lacks.
  defp runtime_supported(_platform, nil), do: :ok

  defp runtime_supported(:ios, runtime) when is_binary(runtime) do
    if Regex.match?(~r/\AiOS \d+(\.\d+){0,2}\z/, runtime),
      do: :ok,
      else: {:error, {:invalid_input, "`runtime` names an iOS runtime, such as `iOS 27.2`."}}
  end

  defp runtime_supported(_platform, _runtime), do: {:error, {:invalid_input, "Only iOS simulators take a `runtime`."}}

  # A claimed simulator counts against the account's limit like a booted
  # one; at the limit the claim rolls back and the create answers it.
  defp adopt(account, warm, host, creator) do
    Sandboxes.adopt(account, host, creator, fn ->
      with {:ok, simulator} <- move_warm(account, warm, creator),
           :ok <- room(account.id, simulator.platform, simulator.id),
           do: {:ok, simulator}
    end)
  end

  defp move_warm(account, warm, creator) do
    moved =
      Repo.update_all(
        from(s in Simulator, where: s.id == ^warm.id and is_nil(s.account_id), select: s),
        set: [
          account_id: account.id,
          created_by_user_id: creator[:created_by_user_id],
          created_by_account_token_id: creator[:created_by_account_token_id],
          last_active_at: now(),
          updated_at: now()
        ]
      )

    case moved do
      {1, [simulator]} -> {:ok, simulator}
      {0, _} -> {:error, :simulator_not_found}
    end
  end

  @doc """
  Keeps at least `Tuist.Environment.simulators_android_warm/0` default
  Android emulators and `Tuist.Environment.simulators_ios_warm/0` Macs, each
  with a default iPhone, booted for `create/3` to claim, and removes ready
  ones past those numbers. Both follow recent demand above their minimum
  (`SimulatorWarmFloor`); a minimum of 0 keeps none. A warm simulator and its host belong to no account until
  claimed (`Sandboxes.create_unowned_sandbox/1`), so nobody reaches the VM,
  the only boundary between accounts, before the account that gets it, and
  Tuist covers the host it holds while it waits. Refills never wait for
  room, so at peak they leave the room to customers' creates, and a warm
  Mac counts toward the Mac cap (`Tuist.Environment.simulators_mac_cap/0`).
  Runs every minute after `reap/0`, which recycles warm simulators older
  than #{div(@warm_max_age_seconds, 60)} minutes. With an iOS pool, every simulator Mac
  also keeps its free slots filled with spare iPhones: a warm one's with
  popular models, an account's with those the account uses
  (`Tuist.Sandboxes.SimulatorDevices`).
  """
  def refill_warm do
    refill_warm(:android, warm_size(:android, Environment.simulators_android_warm()))
    ios_warm = Environment.simulators_ios_warm()
    refill_warm(:ios, warm_size(:ios, ios_warm))
    if ios_warm > 0, do: refill_spares()
    :ok
  end

  # Without an answer the pool keeps the hosts it has, so a ClickHouse outage
  # does not shrink it to its minimum.
  defp warm_size(_platform, 0), do: 0

  defp warm_size(platform, minimum) do
    case SimulatorWarmFloor.for_platform(platform) do
      {:ok, floor} ->
        max(minimum, floor)

      {:error, reason} ->
        Logger.warning("sandboxes: failed to learn the warm #{platform} floor", reason: inspect(reason))

        held = from([s] in warm(platform), where: s.state in [:creating, :ready], select: count(s.sandbox_id, :distinct))
        max(minimum, Repo.one(held))
    end
  end

  defp refill_warm(platform, size) do
    {kept, surplus} =
      from([s] in warm(platform), where: s.state in [:creating, :ready], order_by: [desc: s.inserted_at])
      |> Repo.all()
      # A warm Mac holds spares too, and removing any removes the Mac.
      |> Enum.uniq_by(&(&1.sandbox_id || &1.id))
      |> Enum.split(size)

    for %Simulator{state: :ready} = simulator <- surplus, do: remove(simulator)

    for _ <- 1..(size - length(kept))//1, fleet_room(platform) == :ok do
      create_cold(nil, platform, default_device(platform), wait_ms: 0)
    end

    :ok
  end

  # Fills a Mac's free slots with booted iPhones: a warm Mac's with
  # `@warm_mix`, all together, since nobody watches it yet (three took 40 s,
  # 2026-12-23), and an account's with the devices it uses
  # (`account_devices/1`), one a minute while nobody watches a live view on it
  # (`@unwatched_seconds`). A lower priority does not spare a view the stall
  # of a boot (`taskpolicy`, 2026-12-23). As in `view_encoding/2`, a view
  # counts as watched while its simulator is active, so one an agent uses
  # after its viewer left still waits. A spare has no account until `claim_spare/4`,
  # so it is not billed, listed or counted against the account's limit, and
  # does not keep its Mac (`delete_empty_host/1`). It gives its slot up when
  # the account's own simulators need it.
  defp refill_spares do
    watched_since = DateTime.add(now(), -@unwatched_seconds, :second)

    from(h in macs(),
      join: s in Simulator,
      on: s.sandbox_id == h.id,
      where: h.state == :running,
      group_by: h.id,
      select:
        {h,
         %{
           owned: filter(count(s.id), not is_nil(s.account_id)),
           spares: filter(count(s.id), is_nil(s.account_id)),
           busy: filter(count(s.id), s.state in [:creating, :pausing, :resuming]),
           watched: filter(count(s.id), not is_nil(s.view_port) and s.last_active_at > ^watched_since)
         }}
    )
    |> Repo.all()
    |> Enum.each(fn
      {%Sandbox{account_id: nil} = host, %{busy: 0, spares: held}} ->
        for _ <- 1..(@max_ios - held)//1, do: boot_spare(host, @warm_mix)

      {%Sandbox{account_id: nil}, _booting} ->
        :ok

      {host, %{owned: owned, spares: spares}} when owned + spares > @max_ios ->
        drop_crowding_spare(host.id)

      {host, %{busy: 0, watched: 0, owned: owned, spares: spares}} when owned in 1..(@max_ios - 1)//1 ->
        wanted = account_devices(host.account_id)
        if owned + spares == @max_ios, do: drop_unwanted_spare(host, wanted)
        boot_spare(host, wanted)

      {_host, _booting_or_watched} ->
        :ok
    end)
  end

  # The spares an account's Mac should hold, likeliest first: two of the
  # device it uses most and one of the next. Without history, the warm mix.
  defp account_devices(account_id) do
    used =
      case SimulatorDevices.for_account(account_id, device_choices(:ios)) do
        {:ok, devices} ->
          devices

        {:error, reason} ->
          Logger.warning("sandboxes: failed to read the devices account #{account_id} uses", reason: inspect(reason))
          []
      end

    [first, second | _] = Enum.uniq(used ++ @warm_mix)
    [first, second, first]
  end

  # A claimed Mac comes with the warm mix. When that lacks the device its
  # account uses most, a spare the account is unlikely to take makes way.
  defp drop_unwanted_spare(host, [first | _] = wanted) do
    spares = ready_spares(host.id)
    devices = Enum.map(spares, & &1.device_type)

    with false <- first in devices,
         [device | _] <- devices -- wanted do
      drop_spare(host.id, Enum.find(spares, &(&1.device_type == device)))
    else
      _held_or_all_wanted -> :ok
    end
  end

  # Boots the first of `wanted` the Mac's spares lack.
  defp boot_spare(%Sandbox{} = host, wanted) do
    {:ok, spare} =
      Repo.transaction(fn ->
        if host.account_id,
          do: Repo.query!("SELECT pg_advisory_xact_lock($1, $2::integer)", [@lock_namespace, host.account_id])

        held = Repo.all(from(s in Simulator, where: s.sandbox_id == ^host.id))

        # Nothing is left to boot when another refill filled the Mac meanwhile.
        with [device_type | _] <- wanted -- for(%{account_id: nil, device_type: device} <- held, do: device),
             true <- length(held) in 1..(max_per_host(:ios) - 1),
             true <- Repo.exists?(from(h in macs(), where: h.id == ^host.id)) do
          Repo.insert!(%Simulator{
            platform: :ios,
            device_type: device_type,
            sandbox_id: host.id,
            helper_port: free_helper_port(host.id),
            last_active_at: now()
          })
        else
          _full_or_gone -> nil
        end
      end)

    if spare do
      opts = [started_at: System.monotonic_time(:millisecond)]
      {:ok, _pid} = Task.Supervisor.start_child(Tasks, fn -> boot_on_host(spare, "refill", opts) end)
    end

    :ok
  end

  # The account's simulators come before the spares: one past the Mac's slots
  # takes a spare's place, the one furthest down the warm mix.
  defp drop_crowding_spare(host_id) do
    held = from(s in Simulator, where: s.sandbox_id == ^host_id)

    with true <- Repo.aggregate(held, :count) > max_per_host(:ios),
         [_ | _] = spares <- ready_spares(host_id) do
      drop_spare(
        host_id,
        Enum.max_by(spares, &(Enum.find_index(@warm_mix, fn device -> device == &1.device_type end) || -1))
      )
    else
      _nothing_to_drop -> :ok
    end
  end

  defp ready_spares(host_id),
    do: Repo.all(from(s in Simulator, where: s.sandbox_id == ^host_id and is_nil(s.account_id) and s.state == :ready))

  # The row goes first, so a create claiming the spare meanwhile either keeps
  # it or finds none.
  defp drop_spare(host_id, spare) do
    case Repo.delete_all(from(s in Simulator, where: s.id == ^spare.id and is_nil(s.account_id))) do
      {1, _} -> delete_device(Repo.get!(Sandbox, host_id), spare)
      {0, _} -> :ok
    end
  end

  # The warm pool's simulators of the platform, on hosts no account owns yet,
  # with their hosts while they have one.
  defp warm(platform) do
    from(s in Simulator,
      left_join: h in Sandbox,
      on: h.id == s.sandbox_id,
      where: is_nil(s.account_id) and is_nil(h.account_id) and s.platform == ^platform
    )
  end

  defp boot(account, simulator, opts), do: boot(account, simulator, opts, booting_host_deadline())

  defp booting_host_deadline, do: System.monotonic_time(:millisecond) + @booting_host_wait_ms

  # A create that packed onto a Mac another create of the account is still
  # booting waits for it to run. When that boot fails, it lets the Mac go
  # and places itself again, booting a Mac of its own if it has to.
  defp boot(account, simulator, opts, deadline) do
    case reserve(account, simulator, opts) do
      {:ok, simulator, boot_source} ->
        case await_host(simulator.sandbox_id, deadline) do
          :running ->
            boot_on_host(simulator, boot_source, opts)

          :gone ->
            boot(account, detach(simulator), opts, deadline)

          :timeout ->
            fail(simulator, :no_capacity, boot_source, opts)
            {:error, :no_capacity}
        end

      {:error, reason} = error ->
        fail(simulator, reason, new_host_source(account), opts)
        error
    end
  end

  defp await_host(host_id, deadline) do
    case Repo.get(Sandbox, host_id) do
      %Sandbox{state: state, delete_requested_at: nil} when state in [:running, :paused] ->
        :running

      %Sandbox{state: state, delete_requested_at: nil} when state in [:creating, :resuming] ->
        if System.monotonic_time(:millisecond) + @booting_host_poll_ms < deadline do
          Process.sleep(@booting_host_poll_ms)
          await_host(host_id, deadline)
        else
          :timeout
        end

      _failed_or_gone ->
        :gone
    end
  end

  # Gives back a slot on a Mac whose boot failed, deleting the Mac once its
  # last simulator let it go.
  defp detach(%Simulator{id: id, sandbox_id: host_id} = simulator) do
    Repo.update_all(from(s in Simulator, where: s.id == ^id), set: [sandbox_id: nil, helper_port: nil])
    if host = Repo.get(Sandbox, host_id), do: delete_empty_host(host)
    %{simulator | sandbox_id: nil, helper_port: nil}
  end

  defp boot_on_host(simulator, boot_source, opts) do
    host = Repo.get!(Sandbox, simulator.sandbox_id)
    helper = simulator.helper_port && %{port: simulator.helper_port, token: SimulatorHelper.token(simulator)}

    with {:ok, device} <-
           Devices.create(host, simulator.device_type, simulator.id, helper: helper, runtime: opts[:runtime]),
         hold_host(host),
         {:ok, ready} <-
           transition(simulator.id, :creating, :ready,
             device_id: device.id,
             runtime: device.runtime,
             last_active_at: now(),
             # A Mac whose image predates the helper runs actions as scripts.
             helper_port: if(Map.get(device, :helper), do: simulator.helper_port)
           ) do
      # Billed from here; a warm one or a spare is billed once claimed.
      if ready.account_id, do: Events.record(host, "simulator_started")
      record_create(ready, boot_source, {:ok, ready}, opts)
      {:ok, ready}
    else
      {:error, :stale} ->
        {:error, :simulator_not_found}

      {:error, reason} = error ->
        fail(simulator, reason, boot_source, opts)
        error
    end
  end

  # A create that found no slot on a running host boots a new one; the warm
  # pool's always do (`refill_warm/0`).
  defp new_host_source(nil), do: "refill"
  defp new_host_source(_account), do: "cold"

  # Gives a failed create's slot back, deleting its host when that leaves it
  # empty, and keeps the row with the reason. A create `reap/0` already
  # deleted, and recorded as lost, is not recorded again when its task fails
  # later.
  defp fail(%Simulator{id: id} = simulator, reason, boot_source, opts) do
    %{code: code, message: message} = Query.error(reason)
    host_id = Repo.one(from(s in Simulator, where: s.id == ^id, select: s.sandbox_id))

    failed =
      transition(id, :creating, :failed,
        sandbox_id: nil,
        helper_port: nil,
        error_code: code,
        error_message: message
      )

    if match?({:ok, _}, failed),
      do: record_create(%{simulator | sandbox_id: host_id}, boot_source, {:error, reason}, opts)

    case host_id && Repo.get(Sandbox, host_id) do
      %Sandbox{} = host -> delete_empty_host(host)
      _no_host -> :ok
    end
  end

  @doc """
  Who created the simulator, for display: `%{name: name, kind: kind}`, where
  `kind` is `:user` (the user's account handle), `:token` (an account
  token's name, which names nobody) or `:unknown` (created before creators
  were recorded, or by a deleted user or token, or another identity).
  """
  def creator(%Simulator{created_by_user_id: user_id}) when not is_nil(user_id) do
    query =
      from(u in User,
        join: a in Account,
        on: a.user_id == u.id,
        where: u.id == ^user_id and u.active == true and is_nil(u.disabled_at),
        select: a.name
      )

    case Repo.one(query) do
      nil -> %{name: nil, kind: :unknown}
      name -> %{name: name, kind: :user}
    end
  end

  def creator(%Simulator{created_by_account_token_id: token_id, account_id: account_id}) when not is_nil(token_id) do
    case Repo.one(from(t in AccountToken, where: t.id == ^token_id and t.account_id == ^account_id, select: t.name)) do
      nil -> %{name: nil, kind: :unknown}
      name -> %{name: name, kind: :token}
    end
  end

  def creator(%Simulator{}), do: %{name: nil, kind: :unknown}

  @doc """
  Records that someone did `action` (one `SimulatorActivity` lists) to the
  simulator, for the timeline on its dashboard page, and sends it to
  pages open on it (`subscribe_activity/1`). `opts`: `:source` (`:api`,
  `:cli`, `:mcp` or `:dashboard`), `:user_id` or `:account_token_id`,
  `:details` and, for a failed action, `:error_code`. Keep typed and pasted
  text, clipboard contents and URLs' paths out of `details`.
  """
  def record_activity(%Simulator{id: simulator_id}, action, opts) do
    activity =
      Repo.insert!(%SimulatorActivity{
        simulator_id: simulator_id,
        action: action,
        source: Keyword.fetch!(opts, :source),
        user_id: opts[:user_id],
        account_token_id: opts[:account_token_id],
        # As it reads back from the database, so pages render both alike.
        details: opts |> Keyword.get(:details, %{}) |> JSON.encode!() |> JSON.decode!(),
        error_code: opts[:error_code]
      })

    [activity] = with_actors([activity])
    Phoenix.PubSub.broadcast(Tuist.PubSub, activity_topic(simulator_id), {:simulator_activity, activity})
    {:ok, activity}
  rescue
    # The simulator went (a delete, the reaper) while the action ran.
    Ecto.ConstraintError -> :ok
  end

  @doc "The simulator's latest `limit` activities, newest first, each with its `actor` (as `creator/1` names one)."
  def activity(%Simulator{id: simulator_id}, limit \\ 100) do
    from(a in SimulatorActivity,
      where: a.simulator_id == ^simulator_id,
      order_by: [desc: a.inserted_at, desc: a.id],
      limit: ^limit
    )
    |> Repo.all()
    |> with_actors()
  end

  @doc """
  Subscribes the caller to `{:simulator_activity, activity}` messages for the
  simulator's new activity, `:simulator_pausing` as someone pauses it
  (`pause/2`) and `:simulator_resuming` as it is restored (`resume/1`).
  """
  def subscribe_activity(%Simulator{id: simulator_id}),
    do: Phoenix.PubSub.subscribe(Tuist.PubSub, activity_topic(simulator_id))

  defp activity_topic(simulator_id), do: "simulator_activity:#{simulator_id}"

  defp with_actors(activities) do
    user_ids = activities |> Enum.map(& &1.user_id) |> Enum.reject(&is_nil/1) |> Enum.uniq()
    token_ids = activities |> Enum.map(& &1.account_token_id) |> Enum.reject(&is_nil/1) |> Enum.uniq()

    users =
      Map.new(
        Repo.all(
          from(u in User,
            join: a in Account,
            on: a.user_id == u.id,
            where: u.id in ^user_ids and u.active == true and is_nil(u.disabled_at),
            select: {u.id, a.name}
          )
        )
      )

    tokens = Map.new(Repo.all(from(t in AccountToken, where: t.id in ^token_ids, select: {t.id, t.name})))

    Enum.map(activities, fn activity ->
      actor =
        cond do
          name = users[activity.user_id] -> %{name: name, kind: :user}
          name = tokens[activity.account_token_id] -> %{name: name, kind: :token}
          true -> %{name: nil, kind: :unknown}
        end

      %{activity | actor: actor}
    end)
  end

  @doc "The account's simulators, newest first."
  def list(%Account{id: account_id}) do
    Repo.all(from(s in Simulator, where: s.account_id == ^account_id, order_by: [desc: s.inserted_at, desc: s.id]))
  end

  def get(%Account{id: account_id}, id) do
    with {:ok, uuid} <- Ecto.UUID.cast(id),
         %Simulator{} = simulator <- Repo.get_by(Simulator, id: uuid, account_id: account_id) do
      {:ok, simulator}
    else
      _ -> {:error, :simulator_not_found}
    end
  end

  @doc """
  Deletes the simulator's device, its row, its saved copy, and its host when
  no simulator is left on it. A simulator still `creating`, `pausing` or
  `resuming` is left to finish first: its task would boot a host for a row
  that is gone, or save or restore a device nobody can reach.
  """
  def delete(%Simulator{state: state}) when state in [:creating, :pausing, :resuming],
    do: {:error, {:invalid_state, state}}

  def delete(%Simulator{} = simulator) do
    remove(simulator)
    {:ok, simulator}
  end

  @doc """
  Installs an app on the simulator, and launches it with `launch: true`.
  `source` is `{:preview, id}`, a Preview of one of the account's projects
  that `subject` may read, whose simulator build (an APK for an Android
  emulator) it takes, or `{:upload, id}`, a zipped .app or an APK the caller
  PUT to an `upload/1` URL. Either way the host downloads from a URL the
  server signs for it, a Preview's from the store in its rack once that holds
  a copy (`Tuist.AppBuilds.RackStorage`). `:on_progress` is `Devices.install/3`'s.
  """
  def install(%Simulator{} = simulator, source, opts \\ []) do
    account = Repo.get!(Account, simulator.account_id)

    with :ok <- ready(simulator),
         host = Repo.get!(Sandbox, simulator.sandbox_id),
         {:ok, url} <- source_url(account, host, source, opts[:subject], simulator.platform) do
      touch(host, simulator.id)

      Devices.install(host, url,
        device: simulator.device_id,
        session: simulator.id,
        launch: opts[:launch] == true,
        on_progress: opts[:on_progress]
      )
    end
  end

  @doc """
  The account's newest Previews with a build the simulator runs (a simulator
  .app on iOS, an APK on Android), for the dashboard's install picker, with
  their projects. `install/3` still checks each one. `:project_id` keeps
  one project's, `:search` those whose name, bundle ID, branch, version,
  track or notes contain it, and `:limit` caps them (20).
  """
  def installable_previews(%Simulator{} = simulator, opts \\ []) do
    query =
      from([p, project] in installable_query(simulator),
        order_by: [desc: p.inserted_at],
        limit: ^Keyword.get(opts, :limit, 20),
        preload: [project: project]
      )

    query
    |> filter_project(Keyword.get(opts, :project_id))
    |> filter_search(opts |> Keyword.get(:search, "") |> to_string() |> String.trim())
    |> Repo.all()
  end

  defp filter_project(query, nil), do: query
  defp filter_project(query, project_id), do: where(query, [_p, project], project.id == ^project_id)

  defp filter_search(query, ""), do: query

  defp filter_search(query, search) do
    pattern = "%" <> String.replace(search, ~r/[\\%_]/, "\\\\\\0") <> "%"

    where(
      query,
      [p],
      ilike(p.display_name, ^pattern) or ilike(p.bundle_identifier, ^pattern) or
        ilike(p.git_branch, ^pattern) or ilike(p.version, ^pattern) or ilike(p.track, ^pattern) or
        ilike(p.release_notes, ^pattern)
    )
  end

  @doc """
  The account's projects with at least one Preview `installable_previews/2`
  would list, by name, for the install picker's project selector.
  """
  def installable_projects(%Simulator{} = simulator) do
    Repo.all(
      from([_p, project] in installable_query(simulator),
        distinct: true,
        order_by: project.name,
        select: project
      )
    )
  end

  @doc """
  Whether the account shared a Preview the simulator runs in the last 30
  days, which the simulator page needs to offer Launch preview.
  """
  def recent_installable_previews?(%Simulator{} = simulator) do
    since = DateTime.add(DateTime.utc_now(), -30, :day)
    Repo.exists?(from([p] in installable_query(simulator), where: p.inserted_at >= ^since))
  end

  defp installable_query(%Simulator{account_id: account_id, platform: platform}) do
    wanted = if platform == :android, do: :android, else: :ios_simulator
    mapping = Ecto.Enum.mappings(Preview, :supported_platforms)[wanted]

    from(p in Preview,
      join: project in assoc(p, :project),
      where: project.account_id == ^account_id and fragment("? @> ?", p.supported_platforms, ^[mapping])
    )
  end

  @doc """
  The Preview `id` of one of the account's projects, with its builds and
  project, when `subject` may read it.
  """
  def preview(%Account{id: account_id}, id, subject) do
    with {:ok, preview} <- AppBuilds.preview_by_id(id, preload: [:app_builds, project: :account]),
         true <- preview.project.account_id == account_id,
         :ok <- AppBuilds.authorize_preview_read(subject, preview, preview.project) do
      {:ok, preview}
    else
      _ -> {:error, :preview_not_found}
    end
  end

  @doc """
  The simulator platform a Preview runs on: `:ios` when it has a simulator
  .app, `:android` when it has an APK, else `nil`. Its `app_builds` are
  loaded.
  """
  def preview_platform(%Preview{} = preview) do
    Enum.find([:ios, :android], &match?({:ok, _build}, simulator_build(preview, &1)))
  end

  @doc """
  The user's newest simulator of `platform` in the account that is ready or
  still booting, which the preview page's Run in simulator launches the
  Preview on rather than boot another. Simulators of teammates and agents
  are left alone: launching an app would take over what they are doing.
  """
  def reusable(%Account{id: account_id}, %User{id: user_id}, platform) do
    Repo.one(
      from(s in Simulator,
        where:
          s.account_id == ^account_id and s.created_by_user_id == ^user_id and s.platform == ^platform and
            s.state in [:ready, :creating],
        order_by: [desc: s.inserted_at, desc: s.id],
        limit: 1
      )
    )
  end

  @doc "A presigned URL to PUT a zipped .app to, and the `id` `install/3` takes as `{:upload, id}`."
  def upload(%Simulator{} = simulator) do
    with :ok <- ready(simulator) do
      account = Repo.get!(Account, simulator.account_id)
      {:ok, Uploads.create(account, Repo.get!(Sandbox, simulator.sandbox_id))}
    end
  end

  @doc """
  The log of the app `app_id` on the simulator over the last `since_seconds`
  (default 60), as `Devices.logs/2` reads it: always one app's, since the
  whole device logs far more than a response holds.
  """
  def logs(%Simulator{} = simulator, params) do
    on_device(
      simulator,
      &Devices.logs(&1,
        device: simulator.device_id,
        session: simulator.id,
        app_id: params["app_id"],
        since: params["since_seconds"]
      )
    )
  end

  @doc "The crash reports of apps on the simulator, newest first (`Devices.crashes/3`)."
  def crashes(%Simulator{} = simulator), do: on_device(simulator, &Devices.crashes(&1, simulator.device_id, simulator.id))

  @doc "One crash report `crashes/1` listed, by its `name`."
  def crash(%Simulator{} = simulator, name),
    do: on_device(simulator, &Devices.crash(&1, simulator.device_id, name, simulator.id))

  # Network capture, iOS only: every app on a simulator records its HTTP(S)
  # requests from the start (`Devices.network_requests/2`), metadata only
  # until `headers_and_bodies` is turned on. The capture stays on its Mac and
  # goes with the simulator; a HAR export is an upload like a recording.

  @doc """
  The requests the simulator's apps made past `params["cursor"]`
  (`Devices.network_requests/2`). A first read, without a cursor, that finds
  requests records the account's `simulator_network_viewed` activation event.
  """
  def network_requests(%Simulator{} = simulator, params) do
    cursor = params["cursor"]

    on_network(simulator, fn host ->
      with {:ok, %{requests: [_ | _]}} = result <-
             Devices.network_requests(host, Keyword.put(device_opts(simulator), :cursor, cursor)) do
        if cursor in [nil, ""], do: Events.record(host, "simulator_network_viewed")
        result
      end
    end)
  end

  @doc "One request with its headers and bodies (`Devices.network_request/3`)."
  def network_request(%Simulator{} = simulator, id),
    do: on_network(simulator, &Devices.network_request(&1, id, device_opts(simulator)))

  @doc "Pauses or resumes recording and keeps or drops headers and bodies (`Devices.network_settings/3`)."
  def network_settings(%Simulator{} = simulator, params),
    do: on_network(simulator, &Devices.network_settings(&1, params, device_opts(simulator)))

  @doc "Deletes the requests recorded so far (`Devices.network_clear/2`)."
  def network_clear(%Simulator{} = simulator),
    do: on_network(simulator, &Devices.network_clear(&1, device_opts(simulator)))

  @doc """
  Exports the requests as an HTTP Archive to the account's storage, as
  an upload (`Uploads`), deleted soon after its download `url` expires at
  `expires_at`.
  """
  def network_har(%Simulator{} = simulator) do
    account = Repo.get!(Account, simulator.account_id)

    on_network(simulator, fn host ->
      upload =
        Uploads.create(account, host,
          content_disposition: ~s(attachment; filename="simulator-#{String.slice(simulator.id, 0, 8)}.har")
        )

      with {:ok, %{size_bytes: size}} <- Devices.network_har(host, upload.upload_url, device_opts(simulator)) do
        {:ok,
         %{mime_type: "application/har+json", size_bytes: size, url: upload.download_url, expires_at: upload.expires_at}}
      end
    end)
  end

  # Android emulators record nothing yet.
  defp on_network(%Simulator{platform: :android}, _fun), do: {:error, :network_unavailable}
  defp on_network(%Simulator{} = simulator, fun), do: on_device(simulator, fun)

  # The simulated world and the device's settings, iOS only: each runs one
  # `Devices` script on the simulator's own device.

  @doc "Simulates the simulator's location: a point, a route, a scenario, or none (`Devices.set_location/3`)."
  def set_location(%Simulator{} = simulator, params),
    do: on_device(simulator, &Devices.set_location(&1, params, device_opts(simulator)))

  @doc "Delivers a remote notification to an installed app (`Devices.push/3`)."
  def push(%Simulator{} = simulator, params), do: on_device(simulator, &Devices.push(&1, params, device_opts(simulator)))

  @doc "Reads, and with values sets, appearance, contrast and text size (`Devices.settings/3`)."
  def settings(%Simulator{} = simulator, params),
    do: on_device(simulator, &Devices.settings(&1, params, device_opts(simulator)))

  @doc "Overrides or clears what the status bar shows (`Devices.status_bar/3`)."
  def status_bar(%Simulator{} = simulator, params),
    do: on_device(simulator, &Devices.status_bar(&1, params, device_opts(simulator)))

  @doc "The text on the simulator's pasteboard (`Devices.clipboard/2`)."
  def clipboard(%Simulator{} = simulator), do: on_device(simulator, &Devices.clipboard(&1, device_opts(simulator)))

  @doc "Puts text on the simulator's pasteboard (`Devices.set_clipboard/3`)."
  def set_clipboard(%Simulator{} = simulator, text),
    do: on_device(simulator, &Devices.set_clipboard(&1, text, device_opts(simulator)))

  @doc "Grants, revokes or resets an app's privacy permission (`Devices.privacy/3`)."
  def privacy(%Simulator{} = simulator, params),
    do: on_device(simulator, &Devices.privacy(&1, params, device_opts(simulator)))

  @doc "The installed apps and the URL schemes they registered (`Devices.apps/2`)."
  def apps(%Simulator{} = simulator), do: on_device(simulator, &Devices.apps(&1, device_opts(simulator)))

  defp device_opts(%Simulator{} = simulator), do: [device: simulator.device_id, session: simulator.id]

  @doc """
  Opens the simulator's live view and returns how `viewer` reaches it.

  simstream (`Devices.start_view/2`) serves the device on a port of its Mac
  that only this simulator uses (`view_port`), and the port is exposed
  through the sandbox-ports gateway like any sandbox port, for members. A
  program connects a WebSocket to `websocket_url` with `access_token` as
  the `X-Tuist-Port-Token` header and `stream_token` as the WebSocket
  subprotocol `token.<stream_token>`. The gateway checks `access_token`,
  and so the viewer's access to the Mac (`Ports.authorize/2`, the rule the
  simulator's device actions follow), when it connects and every 30
  seconds after; each check counts as activity, so a watched simulator is
  not reaped. `stream_token` is simstream's own, a second lock that
  survives the exposure's token rotation. Opening a view that already
  serves reuses it.
  """
  def view(%Simulator{} = simulator, viewer) do
    with {:ok, exposed} <- open_view(simulator) do
      url = Ports.url(exposed)

      {:ok,
       %{
         simulator_id: simulator.id,
         url: url,
         websocket_url: String.replace_prefix(url, "https://", "wss://"),
         access_token: Ports.access_token(exposed, viewer),
         stream_token: view_token(simulator),
         dashboard_url: dashboard_url(simulator),
         frame: simulator |> DeviceFrame.for_simulator() |> DeviceFrame.api()
       }}
    end
  end

  @doc """
  The simulator's page on the dashboard (`TuistWeb.SimulatorLive`), where an
  account member signed in to Tuist watches and uses it in the browser.
  """
  def dashboard_url(%Simulator{} = simulator) do
    %Account{name: name} = Repo.get!(Account, simulator.account_id)
    Environment.app_url(path: "/#{name}/simulators/#{simulator.id}", route_type: :app)
  end

  @doc """
  Opens the simulator's live view for a dashboard page signed in with
  `session` (a `UserToken`). The page connects a WebSocket from the Tuist
  origin to `websocket_url`, which carries a grant for the session
  (`Ports.issue_page_grant/2`), with `stream_token` as the subprotocol
  `token.<stream_token>`.
  """
  def page_view(%Simulator{} = simulator, %UserToken{} = session) do
    host = Repo.preload(Repo.get!(Sandbox, simulator.sandbox_id), :account)

    # Checked before the daemon starts as well as when the grant is issued.
    with :ok <- Ports.authorize(session.user, host),
         :ok <- Ports.session_policy(session, host.account),
         {:ok, exposed} <- open_view(simulator),
         {:ok, grant} <- Ports.issue_page_grant(exposed, session) do
      url = String.replace_prefix(Ports.url(exposed), "https://", "wss://")

      {:ok,
       %{
         simulator_id: simulator.id,
         websocket_url: url <> "?" <> URI.encode_query(%{"tuist_port_grant" => grant}),
         stream_token: view_token(simulator)
       }}
    end
  end

  @doc """
  Lists the apps installed on `simulator` for a dashboard viewer, enforcing the
  same host access and session policy checks as `page_view/2`.
  """
  def page_apps(%Simulator{} = simulator, %UserToken{} = session) do
    host = Repo.preload(Repo.get!(Sandbox, simulator.sandbox_id), :account)

    with :ok <- Ports.authorize(session.user, host),
         :ok <- Ports.session_policy(session, host.account),
         do: apps(simulator)
  end

  @doc """
  Reads `simulator`'s network capture for a dashboard viewer, with the checks
  of `page_view/2` on every read, since an open page outlives its viewer's
  access: `:requests` (`network_requests/2`), `:request` (`network_request/2`,
  by `params["request_id"]`) or `:har` (`network_har/1`). Logs the viewer as
  the API logs its callers, but not for the polls past a first read's cursor.
  """
  def page_network(%Simulator{} = simulator, %UserToken{} = session, read, params \\ %{}) do
    with :ok <- ready(simulator),
         host = Repo.preload(Repo.get!(Sandbox, simulator.sandbox_id), :account),
         :ok <- Ports.authorize(session.user, host),
         :ok <- Ports.session_policy(session, host.account) do
      if is_nil(params["cursor"]),
        do: Sandboxes.log_guest_action(host, "dashboard simulator network #{read}", session.user)

      case read do
        :requests -> network_requests(simulator, params)
        :request -> network_request(simulator, params["request_id"])
        :har -> network_har(simulator)
      end
    end
  end

  defp open_view(%Simulator{} = simulator) do
    with :ok <- ready(simulator),
         {:ok, simulator} <- assign_view_port(simulator) do
      host = Repo.get!(Sandbox, simulator.sandbox_id)
      touch(host, simulator.id)

      # Two opens at once would each start a daemon on the port; the second
      # cannot listen and fails the wait.
      started =
        :global.trans({{__MODULE__, :view, simulator.id}, self()}, fn ->
          Devices.start_view(host,
            device: simulator.device_id,
            session: simulator.id,
            port: simulator.view_port,
            token: view_token(simulator),
            encoding: view_encoding(host, simulator)
          )
        end)

      if host.state != :running, do: hold_host(host)

      with :ok <- started, do: Ports.expose(host, simulator.view_port)
    end
  end

  # Six native-resolution streams saturate the Mac's shared hardware encoder
  # (8.8 fps each), six half-size ones hold 59 fps (measured, 2026-12-14), so
  # a view encodes at half size only when more than two simulators on the Mac
  # are watched. A simulator that merely exists encodes nothing: counting
  # every simulator halved the first view on a Mac holding three, which read
  # as blurry text (2026-12-16). A view counts as watched while its simulator
  # was active within simstream's idle exit, which the gateway's checks of an
  # open view keep fresh. The bitrate follows the size: 5 Mbit/s left text at
  # 1206x2622 soft.
  defp view_encoding(%Sandbox{id: host_id}, %Simulator{id: id}) do
    since = DateTime.add(now(), -@view_watched_seconds, :second)

    watched =
      Repo.aggregate(
        from(s in Simulator,
          where: s.sandbox_id == ^host_id and s.id != ^id and not is_nil(s.view_port) and s.last_active_at > ^since
        ),
        :count
      )

    if watched >= 2, do: %{scale: 0.5, bitrate: 6}, else: %{scale: 1, bitrate: 12}
  end

  # A port no other simulator on the Mac uses, taken once under the
  # account's create lock and kept for the simulator's life.
  defp assign_view_port(%Simulator{view_port: port} = simulator) when is_integer(port), do: {:ok, simulator}

  defp assign_view_port(%Simulator{} = simulator) do
    Repo.transaction(fn ->
      Repo.query!("SELECT pg_advisory_xact_lock($1, $2::integer)", [@lock_namespace, simulator.account_id])
      fresh = Repo.get!(Simulator, simulator.id)

      if fresh.view_port do
        fresh
      else
        taken =
          Repo.all(
            from(s in Simulator,
              where: s.sandbox_id == ^fresh.sandbox_id and not is_nil(s.view_port),
              select: s.view_port
            )
          )

        port = Enum.find(@view_ports, &(&1 not in taken))
        fresh |> Ecto.Changeset.change(view_port: port) |> Repo.update!()
      end
    end)
  end

  # Derived rather than stored: the same simulator always gets the same one,
  # so a reopened view keeps working with the daemon already serving.
  defp view_token(%Simulator{id: id}) do
    :hmac
    |> :crypto.mac(:sha256, Environment.secret_key_base(), "tuist simulator view:" <> id)
    |> Base.url_encode64(padding: false)
  end

  @doc """
  Records activity on the simulator whose live view `port` serves. The
  sandbox-ports gateway rechecks an open connection every 30 seconds, so a
  simulator someone watches stays out of `reap/0`.
  """
  def touch_view(%ExposedPort{sandbox_id: sandbox_id, port: port}) do
    Repo.update_all(from(s in Simulator, where: s.sandbox_id == ^sandbox_id and s.view_port == ^port),
      set: [last_active_at: now()]
    )

    :ok
  end

  @doc "Starts recording the simulator's screen (`Devices.record_start/2`)."
  def record_start(%Simulator{} = simulator),
    do: on_device(simulator, &Devices.record_start(&1, device: simulator.device_id, session: simulator.id))

  @doc """
  Stops the recording and keeps it as one of the simulator's artifacts
  (`SimulatorArtifacts`), listed on its dashboard page for
  `SimulatorArtifacts.retention_days/0`, after the simulator is gone too.
  The download `url` expires at `expires_at`; the page signs new ones.
  """
  def record_stop(%Simulator{} = simulator) do
    account = Repo.get!(Account, simulator.account_id)

    on_device(simulator, fn host ->
      {artifact, upload_url} = SimulatorArtifacts.prepare_recording(simulator)

      with {:ok, %{size_bytes: size}} <-
             Devices.record_stop(host, upload_url, device: simulator.device_id, session: simulator.id),
           {:ok, artifact} <- SimulatorArtifacts.record_uploaded(artifact, size) do
        {:ok,
         %{
           device: simulator.device_id,
           mime_type: "video/mp4",
           size_bytes: size,
           url: SimulatorArtifacts.url(artifact, account),
           expires_at: DateTime.add(DateTime.utc_now(:second), SimulatorArtifacts.url_ttl_seconds())
         }}
      end
    end)
  end

  @doc """
  Captures the simulator's device as a JPEG (`Devices.screenshot/2`) and
  keeps a copy as one of its artifacts. Keeping it is best-effort: a storage
  failure is logged and the capture still answers.
  """
  def screenshot(%Simulator{} = simulator) do
    on_device(simulator, fn host ->
      with {:ok, shot} <- Devices.screenshot(host, device: simulator.device_id, session: simulator.id) do
        keep_screenshot(simulator, shot)
        {:ok, shot}
      end
    end)
  end

  @doc """
  Keeps a device screenshot taken through the sandbox device tools
  (`get_sandbox_screenshot`) when its `session` names a simulator on
  `sandbox`, as agents capture simulators that way. Anything else is left
  alone.
  """
  def keep_screenshot(%Sandbox{simulator_host: true, id: sandbox_id}, session, shot) when is_binary(session) do
    with {:ok, id} <- Ecto.UUID.cast(session),
         %Simulator{} = simulator <- Repo.get_by(Simulator, id: id, sandbox_id: sandbox_id) do
      keep_screenshot(simulator, shot)
    end

    :ok
  end

  def keep_screenshot(_sandbox, _session, _shot), do: :ok

  defp keep_screenshot(%Simulator{} = simulator, shot) do
    case SimulatorArtifacts.put_screenshot(simulator, shot) do
      {:ok, _artifact} ->
        :ok

      {:error, reason} ->
        Logger.warning("sandboxes: simulator screenshot not kept (#{simulator.id})", reason: inspect(reason))
    end
  rescue
    e ->
      Logger.warning("sandboxes: simulator screenshot not kept (#{simulator.id})", reason: Exception.message(e))
  end

  defp on_device(%Simulator{} = simulator, fun) do
    with :ok <- ready(simulator) do
      host = Repo.get!(Sandbox, simulator.sandbox_id)
      touch(host, simulator.id)
      result = fun.(host)
      # The action resumed a Mac that lost its hold; the resume holds nothing.
      if host.state != :running, do: hold_host(host)
      result
    end
  end

  @doc """
  Keeps a simulator Mac running on its host (`@host_hold`). Also called when
  a device command's lease ends there (`Tuist.Sandboxes.Commands`), since a
  host holds one work at a time and the lease's hold replaced this one.
  """
  def hold_host(%Sandbox{} = host) do
    case Sandboxes.hold_host_residency(host, @host_hold) do
      :ok ->
        :ok

      {:error, reason} ->
        Logger.warning("sandboxes: simulator host not held", sandbox_id: host.id, reason: inspect(reason))
    end
  end

  # A new Mac checks the allowance as it is created, but a simulator that
  # packs onto the account's running Mac creates none, so every create checks.
  defp allowance(account, simulator, opts) do
    with {:error, :allowance_exhausted} = refused <- allowance(account) do
      record_create(simulator, "", refused, opts)
      refused
    end
  end

  # A restore checks it too, as it starts billing again.
  defp allowance(account) do
    if Pricing.simulators_billing_started?() and Allowance.exhausted?(account),
      do: {:error, :allowance_exhausted},
      else: :ok
  end

  # Records a create's outcome, `{:ok, ready}` or `{:error, reason}`, in
  # ClickHouse `simulator_creates`, which outlives the row `reap/0` deletes
  # after a failure, and as `[:tuist, :sandboxes, :simulators, :create]`
  # telemetry for `Tuist.Sandboxes.PromExPlugin`. A refusal is a create the
  # fleet, the account's limits or its allowance had no room for; any other
  # error is a failure. `boot_source` is how it got its slot: `warm` (claimed
  # from the warm pool), `warm_mac` (another device booted on a claimed warm
  # Mac), `spare` (claimed on the account's running Mac),
  # `packed` (booted on the account's running host), `cold` (a new host),
  # `refill` (a warm pool or spare boot) or empty (refused before placing). `duration_ms` runs from the create call, so a create that
  # answered `creating` is timed to when it got ready or failed. `probe:`
  # marks the cloud simulators probe's creates, which the time-to-ready
  # target leaves out: its post-deploy run asks for a device the warm pool
  # does not hold, so it boots cold on purpose.
  defp record_create(%Simulator{} = simulator, boot_source, result, opts) do
    {outcome, code, message, simulator, host_simulators} = create_outcome(simulator, result)
    duration_ms = max(System.monotonic_time(:millisecond) - Keyword.fetch!(opts, :started_at), 0)

    SimulatorCreate.Buffer.insert(%{
      id: UUIDv7.generate(),
      account_id: simulator.account_id || 0,
      simulator_id: simulator.id || @nil_uuid,
      sandbox_id: simulator.sandbox_id || @nil_uuid,
      platform: to_string(simulator.platform),
      boot_source: boot_source,
      outcome: outcome,
      error_code: code,
      error_message: message,
      device_type: simulator.device_type || "",
      runtime: simulator.runtime || opts[:runtime] || "",
      duration_ms: duration_ms,
      host_simulators: min(host_simulators, 255),
      probe: Keyword.get(opts, :probe, false),
      inserted_at: NaiveDateTime.utc_now()
    })

    :telemetry.execute([:tuist, :sandboxes, :simulators, :create], %{duration: duration_ms}, %{
      platform: simulator.platform,
      boot_source: boot_source,
      outcome: outcome,
      code: code
    })
  end

  # A ready create also answers how many ready simulators its host holds,
  # without the spares an account has not claimed.
  defp create_outcome(_simulator, {:ok, ready}) do
    held = from(s in Simulator, where: s.sandbox_id == ^ready.sandbox_id and s.state == :ready)
    held = if ready.account_id, do: where(held, [s], s.account_id == ^ready.account_id), else: held
    {"ready", "", "", ready, Repo.aggregate(held, :count)}
  end

  defp create_outcome(simulator, {:error, reason}) do
    {outcome, code, message} = error_outcome(reason)
    {outcome, code, message, simulator, 0}
  end

  defp error_outcome(reason) do
    %{code: code, message: message} = Query.error(reason)
    {if(code in @refusal_codes, do: "refused", else: "failed"), code, message}
  end

  # Records a restore's outcome in ClickHouse `simulator_restores`, for the
  # alert on refused ones: the row only keeps its last error. A restore past
  # the account's simulator limit never starts and is counted by
  # `record_refusal/2`. The claim stamped `last_active_at`, so the duration
  # covers a restore another server finished.
  defp record_restore(%Simulator{} = simulator, started_at, result) do
    {outcome, code, message} =
      case result do
        {:ok, _ready} -> {"ready", "", ""}
        {:error, reason} -> error_outcome(reason)
      end

    SimulatorRestore.Buffer.insert(%{
      id: UUIDv7.generate(),
      account_id: simulator.account_id,
      simulator_id: simulator.id,
      sandbox_id: simulator.sandbox_id || @nil_uuid,
      outcome: outcome,
      error_code: code,
      error_message: message,
      duration_ms: max(DateTime.diff(now(), started_at, :millisecond), 0),
      inserted_at: NaiveDateTime.utc_now()
    })
  end

  defp platform_enabled(account, platform) do
    if FeatureFlags.cloud_simulators_enabled?(account), do: :ok, else: {:error, {:platform_not_enabled, platform}}
  end

  defp ready(%Simulator{state: :ready}), do: :ok
  defp ready(%Simulator{state: state}), do: {:error, {:invalid_state, state}}

  defp source_url(account, host, {:upload, id}, _subject, _platform), do: Uploads.download_url(account, host, id)

  # A Preview of another account, or one the subject may not read, is not
  # found, so its existence does not leak.
  defp source_url(%Account{} = account, host, {:preview, id}, subject, platform) do
    with {:ok, preview} <- preview(account, id, subject),
         {:ok, build} <- simulator_build(preview, platform) do
      key =
        AppBuilds.storage_key(%{
          account_handle: preview.project.account.name,
          project_handle: preview.project.name,
          app_build: build
        })

      {:ok, RackStorage.download_url(key, preview.project.account, host.node_name, expires_in: 10 * 60)}
    end
  end

  defp simulator_build(preview, :android) do
    case Enum.find(preview.app_builds, &(&1.type == :apk and :android in &1.supported_platforms)) do
      %AppBuild{} = build -> {:ok, build}
      nil -> {:error, :preview_not_runnable}
    end
  end

  defp simulator_build(preview, :ios) do
    case Enum.find(preview.app_builds, &(&1.type == :app_bundle and :ios_simulator in &1.supported_platforms)) do
      %AppBuild{} = build -> {:ok, build}
      nil -> {:error, :preview_not_runnable}
    end
  end

  @doc """
  Records activity on the simulator a device action named as its `session`
  on `sandbox`, which keeps it from `reap/0`. Any other session is left alone.
  """
  def touch(%Sandbox{id: sandbox_id}, session) when is_binary(session) do
    case Ecto.UUID.cast(session) do
      {:ok, id} ->
        Repo.update_all(from(s in Simulator, where: s.id == ^id and s.sandbox_id == ^sandbox_id),
          set: [last_active_at: now()]
        )

        :ok

      :error ->
        :ok
    end
  end

  def touch(_sandbox, _session), do: :ok

  @doc "Records a completed app launch in a registered cloud simulator's device set."
  def record_app_launch(%Sandbox{id: sandbox_id, account_id: account_id} = sandbox, session) do
    # The guest uses the exact session string as its device-set name.
    with {:ok, ^session} <- Ecto.UUID.cast(session),
         true <-
           Repo.exists?(
             from(s in Simulator,
               where:
                 s.id == ^session and s.sandbox_id == ^sandbox_id and s.account_id == ^account_id and s.state == :ready
             )
           ) do
      Events.record(sandbox, "simulator_app_launched")
    else
      _ -> :ok
    end
  end

  @doc """
  Every minute (`Tuist.Sandboxes.Workers.ReapSimulatorsWorker`): pauses iOS
  simulators idle for `idle_seconds/0`, or deletes them while their account
  has no `FeatureFlags.simulator_pausing_enabled?/1`, and deletes idle
  emulators, simulators whose create never finished and failed ones once
  their caller had time to read why, with the hosts they leave empty. It
  pauses the running iOS simulators of a free account that spent this month's
  minutes, idle or not (`pause_spent/0`). A paused
  simulator is kept until someone deletes it, however long that is.
  It also restarts a restore whose server stopped (`recover_restores/0`) and
  settles any other pause or restore whose task was lost (`settle/1`).
  """
  def reap do
    # First, since someone may be waiting for it and the saves take a while.
    recover_restores()

    stuck = DateTime.add(now(), -@stuck_seconds, :second)

    reaped =
      dynamic(
        [s],
        ^expired() or (s.state == :creating and s.inserted_at < ^stuck) or
          (s.state == :failed and s.updated_at < ^stuck)
      )

    from(s in Simulator, left_join: h in Sandbox, on: h.id == s.sandbox_id, where: ^reaped)
    |> Repo.all()
    |> Enum.each(fn simulator ->
      # A create whose task went, such as with a server restart, never
      # recorded its outcome. Its boot source is unknown by now, and its
      # duration is the time it was left.
      if simulator.state == :creating do
        started_at =
          System.monotonic_time(:millisecond) - DateTime.diff(now(), simulator.inserted_at, :millisecond)

        record_create(simulator, "", {:error, :create_lost}, started_at: started_at)
      end

      remove(simulator)
    end)

    {pausable, unpausable} =
      from(s in idle(), preload: :account)
      |> Repo.all()
      |> Enum.split_with(&FeatureFlags.simulator_pausing_enabled?(&1.account))

    Enum.each(unpausable, &remove/1)
    pause_all(pausable, &pause_if(&1, idle()))
    pause_spent()

    lost = DateTime.add(now(), -@transition_stuck_seconds, :second)

    from(s in Simulator, where: s.state in [:pausing, :resuming] and s.updated_at < ^lost)
    |> Repo.all()
    |> Enum.each(&settle/1)
  end

  # Takes over restores that stopped showing they are alive, such as when a
  # deploy stopped their server. One that began too long ago is settled
  # instead, so a restore that keeps crashing does not hold a Mac for good. A
  # server that predates `restore_id` sends no heartbeat and leaves it null,
  # so its restores are only settled.
  defp recover_restores do
    silent = DateTime.add(now(), -@restore_silent_seconds, :second)
    lost = DateTime.add(now(), -@transition_stuck_seconds, :second)

    from(s in Simulator, where: s.state == :resuming and not is_nil(s.restore_id) and s.updated_at < ^silent)
    |> Repo.all()
    |> Enum.each(fn simulator ->
      if DateTime.after?(simulator.last_active_at, lost), do: take_over(simulator), else: settle(simulator)
    end)
  end

  # Under a new `restore_id`, which ends the old restore should it still run.
  defp take_over(%Simulator{updated_at: seen} = simulator) do
    query = from(s in owned_restore(simulator), where: s.updated_at == ^seen, select: s)

    case Repo.update_all(query, set: [restore_id: Ecto.UUID.generate(), updated_at: now()]) do
      {1, [taken]} ->
        Logger.warning("sandboxes: restarting an interrupted simulator restore (#{taken.id})",
          sandbox_id: taken.sandbox_id
        )

        {:ok, _pid} = Task.Supervisor.start_child(Tasks, fn -> restore(taken) end)
        :ok

      {0, _} ->
        :ok
    end
  end

  @doc """
  How densely simulators fill their hosts now, per platform and pool
  (`:account` or `:warm`): the hosts that hold simulators and the ready
  simulators on them, without the spares of accounts' Macs. A Mac earns more as CI than one simulator does, so
  iOS pays only with about 2.5 simulators per Mac (Marek's decision C,
  2026-12-22); `Tuist.Sandboxes.PromExPlugin` publishes these for it.
  """
  def packing do
    from(s in Simulator,
      join: h in Sandbox,
      on: h.id == s.sandbox_id,
      where: h.state in ^@host_states and is_nil(h.delete_requested_at),
      group_by: [s.platform, is_nil(h.account_id)],
      select: %{
        platform: s.platform,
        warm: is_nil(h.account_id),
        hosts: count(h.id, :distinct),
        simulators: filter(count(s.id), s.state == :ready and (not is_nil(s.account_id) or is_nil(h.account_id)))
      }
    )
    |> Repo.all()
    |> Enum.map(fn %{warm: warm} = row ->
      row |> Map.delete(:warm) |> Map.put(:pool, if(warm, do: :warm, else: :account))
    end)
  end

  # Ready emulators idle too long. The warm pool's simulators wait unused
  # until claimed, and are replaced once old. A spare on an account's Mac
  # goes with that Mac, however it ended.
  defp expired do
    idle = DateTime.add(now(), -@idle_seconds, :second)

    recycle = DateTime.add(now(), -@warm_max_age_seconds, :second)

    dynamic(
      [s, h],
      s.state == :ready and
        ((not is_nil(s.account_id) and s.platform != :ios and s.last_active_at < ^idle) or
           (is_nil(s.account_id) and is_nil(h.account_id) and s.inserted_at < ^recycle) or
           (is_nil(s.account_id) and h.state not in ^@host_states))
    )
  end

  # An account's ready iOS simulators idle too long, which `reap/0` pauses.
  defp idle do
    since = DateTime.add(now(), -@idle_seconds, :second)

    from(s in Simulator,
      where: s.state == :ready and s.platform == :ios and not is_nil(s.account_id) and s.last_active_at < ^since
    )
  end

  # A free account that spent this month's minutes can't create or restore a
  # simulator (`allowance/1`), and the ones it runs stop too, in use or not,
  # since Tuist pays for them. They are paused, which keeps their apps and
  # data, and the row says why to its page and to the next action, which
  # `restore/1` refuses the same way. Spares and the warm pool have no
  # account. Only accounts running a simulator are checked, once a minute,
  # which `Allowance.minutes_used/1`'s 30-second cache recomputes each time.
  # Simulators that can't be paused (Android, or an account without
  # `FeatureFlags.simulator_pausing_enabled?/1`) keep running for now.
  defp pause_spent do
    running = from(s in Simulator, where: s.state == :ready and not is_nil(s.account_id))

    with true <- Pricing.simulators_billing_started?(),
         [_ | _] = spent <- spent_accounts(running) do
      claimable = where(running, [s], s.platform == :ios and s.account_id in ^spent)
      claimable |> Repo.all() |> pause_all(&pause_spent(&1, claimable))
    end
  end

  defp spent_accounts(running) do
    from(a in Account, where: a.id in subquery(select(running, [s], s.account_id)))
    |> Repo.all()
    |> Enum.filter(&(Allowance.exhausted?(&1) and FeatureFlags.simulator_pausing_enabled?(&1)))
    |> Enum.map(& &1.id)
  end

  # In use, it may be on someone's screen, whose page is told first, as
  # `pause/2` tells it, so losing its stream does not restore it.
  defp pause_spent(%Simulator{} = simulator, claimable) do
    fields = [error_code: "allowance_exhausted", error_message: @spent_message]

    with {:ok, claimed} <- transition(from(s in claimable, where: s.id == ^simulator.id), :ready, :pausing, fields) do
      Phoenix.PubSub.broadcast(Tuist.PubSub, activity_topic(claimed.id), :simulator_pausing)
      save(claimed)
    end
  end

  # A save takes 5–10 s, so a burst of simulators saves side by side rather
  # than holding up the rest of the minute. A save outliving the script's own
  # 5-minute limit is left to `settle/1`.
  defp pause_all(simulators, pause) do
    Tasks
    |> Task.Supervisor.async_stream_nolink(simulators, pause,
      max_concurrency: @pause_concurrency,
      timeout: to_timeout(minute: 6),
      on_timeout: :kill_task,
      ordered: false
    )
    |> Stream.run()
  end

  @doc """
  The prefix of the account's saved simulators in its storage. A saved copy
  holds what the device held (apps, their data and logins, settings), so it
  stays in the account's own storage and leaves it only through URLs the
  server signs for the account's own Macs.
  """
  def saved_prefix(account_id), do: "simulator-saves/#{account_id}/"

  defp saved_key(%Simulator{account_id: account_id, id: id}), do: saved_prefix(account_id) <> id <> ".tar.zst"

  @doc """
  Pauses an account's ready iOS simulator on demand, as `reap/0` does an idle
  one, and returns the task saving it, or `{:error, :stale}` when it is no
  longer ready. Pages open on it (`subscribe_activity/1`) are told first
  (`:simulator_pausing`), so losing their stream does not restore it.
  `activity` is who paused it, as `record_activity/3` takes it, recorded once
  the save ended. The caller checks the platform and
  `FeatureFlags.simulator_pausing_enabled?/1`.
  """
  def pause(%Simulator{platform: :ios, account_id: account_id} = simulator, activity) when not is_nil(account_id) do
    with {:ok, claimed} <- transition(simulator.id, :ready, :pausing) do
      Phoenix.PubSub.broadcast(Tuist.PubSub, activity_topic(claimed.id), :simulator_pausing)

      {:ok,
       Task.Supervisor.async_nolink(Tasks, fn ->
         save(claimed)

         case Repo.get(Simulator, claimed.id) do
           # The save failed, which left it running on its Mac.
           %Simulator{state: :ready} ->
             record_activity(claimed, "paused", Keyword.put(activity, :error_code, "internal_error"))

           %Simulator{} ->
             record_activity(claimed, "paused", activity)

           nil ->
             :ok
         end
       end)}
    end
  end

  # Saves an iOS simulator's device to the account's storage and takes
  # it off its Mac, which goes with its last simulator: a paused simulator
  # holds no Mac and is not billed (its `simulator_stopped` ends its session).
  # The Mac itself is not paused: its memory only resumes on the same host,
  # where CI may have taken the slot, and it holds up to four simulators of
  # which any may be in use. The row is claimed (`pausing`) only while
  # `claimable` holds, so an action racing the reaper keeps it. A failed save leaves the
  # simulator `ready` on its Mac, booted again by the save script, and counts
  # as activity, so the next try is another idle period away.
  defp pause_if(%Simulator{} = simulator, claimable) do
    with {:ok, claimed} <- transition(from(s in claimable, where: s.id == ^simulator.id), :ready, :pausing) do
      save(claimed)
    end
  end

  @doc """
  Pauses every iOS simulator of an account on `host`, in use or not, because
  the Mac's lifetime ended (`Tuist.Sandboxes.expire_sandboxes/0`): a running
  simulator never moves between Macs, so pausing it is how it outlives its
  Mac, and its next action restores it on another. The Mac first stops
  taking simulators, so no create or restore packs onto it meanwhile.
  `:ok` once none is left to save, and the caller deletes the Mac;
  `:retry` while one is still being saved or restored, or a save failed,
  which left it running on the Mac. Without
  `FeatureFlags.simulator_pausing_enabled?/1` the ready ones go with the Mac,
  and only a save or restore already under way is waited for.
  """
  def pause_host(%Sandbox{} = host) do
    pausing? = pausing_enabled?(host)

    {:ok, _marked} =
      Repo.transaction(fn ->
        if host.account_id,
          do: Repo.query!("SELECT pg_advisory_xact_lock($1, $2::integer)", [@lock_namespace, host.account_id])

        Repo.update_all(from(h in Sandbox, where: h.id == ^host.id and is_nil(h.delete_requested_at)),
          set: [delete_requested_at: now()]
        )
      end)

    saved = from(s in Simulator, where: s.sandbox_id == ^host.id and s.platform == :ios and not is_nil(s.account_id))

    if pausing? do
      saved
      |> where([s], s.state == :ready)
      |> Repo.all()
      |> Enum.each(&pause_if(&1, Simulator))
    end

    kept = if pausing?, do: [:ready, :pausing, :resuming], else: [:pausing, :resuming]
    if Repo.exists?(where(saved, [s], s.state in ^kept)), do: :retry, else: :ok
  end

  # A warm Mac has no account, nor any simulator to save.
  defp pausing_enabled?(%Sandbox{account_id: nil}), do: false

  defp pausing_enabled?(%Sandbox{account_id: account_id}),
    do: FeatureFlags.simulator_pausing_enabled?(Repo.get!(Account, account_id))

  @doc """
  Settles every simulator still `pausing` or `resuming` on `host` at once,
  as `reap/0` does after 15 minutes, before an expired or crashed Mac is
  deleted anyway: its delete would take their rows, and with them a saved
  copy that is whole (a save that finished, a restore that did not). The
  last one to leave may take the Mac with it, so reload it afterwards.
  """
  def settle_host(%Sandbox{} = host) do
    from(s in Simulator, where: s.sandbox_id == ^host.id and s.state in [:pausing, :resuming])
    |> Repo.all()
    |> Enum.each(&settle/1)
  end

  defp save(%Simulator{} = simulator) do
    account = Repo.get!(Account, simulator.account_id)
    host = simulator.sandbox_id && Repo.get(Sandbox, simulator.sandbox_id)
    key = saved_key(simulator)

    with %Sandbox{state: state} when state in @host_states <- host,
         # A copy left by an earlier pause would read as this one's to `settle/1`.
         Storage.delete_object(key, account),
         url = Storage.generate_upload_url(key, account, expires_in: 15 * 60),
         {:ok, bytes} <- Devices.save(host, simulator.device_id, simulator.id, url) do
      paused(simulator, host, bytes)
    else
      {:error, reason} ->
        Logger.error("sandboxes: simulator not saved, kept on its Mac (#{simulator.id})",
          sandbox_id: simulator.sandbox_id,
          reason: inspect(reason)
        )

        # The script boots it again when it fails; a lost exec does not, and
        # a `ready` simulator whose device is shut down fails every action.
        _ = Devices.boot(host, simulator.device_id, simulator.id)
        transition(simulator.id, :pausing, :ready, last_active_at: now(), error_code: nil, error_message: nil)

      _gone ->
        # Its Mac is gone, and the device with it: nothing is left to save.
        remove(simulator)
    end
  end

  # The device is in storage: the row lets go of its Mac first, so the host's
  # delete never cascades to it, then the device leaves the Mac.
  defp paused(%Simulator{} = simulator, host, bytes) do
    moved =
      transition(simulator.id, :pausing, :paused,
        paused_at: now(),
        saved_bytes: bytes,
        sandbox_id: nil,
        helper_port: nil,
        view_port: nil
      )

    # A Mac that is gone took the device with it.
    if match?({:ok, _}, moved) and host do
      case Devices.discard(host, simulator.device_id, simulator.id) do
        :ok -> :ok
        {:error, reason} -> Logger.warning("sandboxes: paused simulator's device not deleted", reason: inspect(reason))
      end

      release(host, [%{state: :ready, view_port: simulator.view_port, account_id: simulator.account_id}])
    end

    :ok
  end

  @doc """
  Returns the simulator ready on a Mac, restoring it first when it is paused:
  `resume/1` on a Mac of its account, which `wait_ms:` (default
  #{div(@resume_wait_ms, 1000)} s) waits for. A pause in progress is waited
  out first. One not ready by then keeps restoring and answers
  `:simulator_resuming`; a restore that failed answers why (no room, the
  account's limits) and leaves the simulator paused. Any other state is
  returned as it is.
  """
  def wake(%Simulator{} = simulator, opts \\ []) do
    deadline = System.monotonic_time(:millisecond) + Keyword.get(opts, :wait_ms, @resume_wait_ms)
    wake_until(simulator.id, deadline)
  end

  # `restoring?`: the caller has seen the restore under way.
  defp wake_until(id, deadline, restoring? \\ false) do
    remaining = deadline - System.monotonic_time(:millisecond)

    case Repo.get(Simulator, id) do
      nil ->
        {:error, :simulator_not_found}

      %Simulator{state: :paused} = simulator ->
        wake_paused(simulator, deadline, restoring?)

      %Simulator{state: state} when state in [:pausing, :resuming] and remaining > 0 ->
        Process.sleep(min(1000, remaining))
        wake_until(id, deadline, state == :resuming)

      %Simulator{state: state} when state in [:pausing, :resuming] ->
        {:error, :simulator_resuming}

      simulator ->
        {:ok, simulator}
    end
  end

  # The restore the caller waited on failed. Starting another one would keep
  # the caller from ever learning that.
  defp wake_paused(%Simulator{error_code: code} = simulator, _deadline, true) when is_binary(code),
    do: {:error, restore_error(simulator)}

  defp wake_paused(%Simulator{id: id} = simulator, deadline, _restoring?) do
    case resume(simulator) do
      {:ok, task} -> await_resume(task, id, deadline)
      # Another caller claimed it first.
      :busy -> wake_until(id, deadline, true)
      {:error, {:simulator_limit, _limit}} = refused -> refused
    end
  end

  # What the caller that started the restore was answered, from the row.
  defp restore_error(%Simulator{error_code: "fleet_busy"}), do: :no_capacity
  defp restore_error(%Simulator{error_code: "allowance_exhausted"}), do: :allowance_exhausted
  defp restore_error(%Simulator{error_code: "invalid_input", error_message: message}), do: {:invalid_input, message}
  defp restore_error(%Simulator{error_code: code}), do: {:simulator_restore_failed, code}

  defp await_resume(task, id, deadline) do
    remaining = max(deadline - System.monotonic_time(:millisecond), 0)

    case Task.yield(task, remaining) || Task.ignore(task) do
      {:ok, result} -> result
      # Another restore took over, or will (`recover_restores/0`).
      {:exit, _reason} -> wake_until(id, deadline, true)
      nil -> {:error, :simulator_resuming}
    end
  end

  @doc """
  Starts restoring a paused simulator and returns its task, `:busy` when it
  is no longer paused, or `{:error, {:simulator_limit, limit}}` when the
  account already runs as many iOS simulators as its limit allows. The
  restore takes a slot on a Mac of the account, or boots one, under the same
  checks and limits as a create, waiting up to
  #{div(@restore_room_wait_ms, 60_000)} minutes for one with room, and unpacks
  the saved device there (`Devices.restore/6`) under its own ID, UDID and
  session. The saved copy is deleted once the device runs again. A failure
  frees the slot and leaves the simulator paused with its saved copy.
  """
  def resume(%Simulator{state: :paused} = simulator) do
    # Claimed under the account's limit, which counts it from here, in the
    # lock its creates take, so a restore and a create don't both take the
    # last simulator. A paused simulator holds no room until then.
    claimed =
      Repo.transaction(fn ->
        with :ok <- room(simulator.account_id, :ios) do
          transition(simulator.id, :paused, :resuming,
            restore_id: Ecto.UUID.generate(),
            last_active_at: now(),
            error_code: nil,
            error_message: nil
          )
        end
      end)

    case claimed do
      {:ok, {:ok, simulator}} ->
        Phoenix.PubSub.broadcast(Tuist.PubSub, activity_topic(simulator.id), :simulator_resuming)
        {:ok, Task.Supervisor.async_nolink(Tasks, fn -> restore(simulator) end)}

      {:ok, {:error, :stale}} ->
        :busy

      {:ok, {:error, {:simulator_limit, _limit}} = refused} ->
        record_refusal(simulator.account_id, simulator.id)
        refused
    end
  end

  def resume(%Simulator{}), do: :busy

  defp restore(%Simulator{} = simulator) do
    account = Repo.get!(Account, simulator.account_id)
    beat = Task.async(fn -> keep_restore(simulator) end)

    # Stopped before the row leaves `resuming`, which would read as taken over.
    placed =
      try do
        place_and_restore(account, simulator)
      after
        Task.shutdown(beat, :brutal_kill)
      end

    case placed do
      {:ok, host, simulator, device} ->
        restored(account, host, simulator, device)

      # Trying again does not help, so the row says why to the page, which
      # only polls it.
      {:error, :saved_runtime_gone} ->
        message =
          "This simulator runs #{simulator.runtime}, which Tuist's Macs no longer have, so it can't be restored. " <>
            "It stays paused with its apps and data until you delete it."

        Logger.warning("sandboxes: simulator not restored (#{simulator.id})", reason: "saved_runtime_gone")
        record_restore(simulator, simulator.last_active_at, {:error, {:invalid_input, message}})
        unresume(simulator, error_code: "invalid_input", error_message: message)
        {:error, {:invalid_input, message}}

      {:error, :allowance_exhausted} = error ->
        record_restore(simulator, simulator.last_active_at, error)
        unresume(simulator, error_code: "allowance_exhausted", error_message: @spent_message)
        error

      {:error, reason} = error ->
        Logger.warning("sandboxes: simulator not restored (#{simulator.id})", reason: inspect(reason))
        record_restore(simulator, simulator.last_active_at, error)
        unresume(simulator, error_code: Query.error(reason).code)
        error
    end
  end

  defp place_and_restore(account, simulator) do
    simulator = drop_unusable_host(simulator)

    with :ok <- platform_enabled(account, :ios),
         :ok <- allowance(account),
         {:ok, simulator} <-
           place_restore(account, simulator, System.monotonic_time(:millisecond) + restore_room_wait_ms()),
         host = Repo.get!(Sandbox, simulator.sandbox_id),
         helper = simulator.helper_port && %{port: simulator.helper_port, token: SimulatorHelper.token(simulator)},
         url = Storage.generate_download_url(saved_key(simulator), account, expires_in: 15 * 60),
         # Held before the script too: should this server stop, the Mac must
         # outlast the script until another server takes the restore over.
         if(host.state == :running, do: hold_host(host)),
         {:ok, device} <- restore_device(host, simulator, url, helper, @restore_resends) do
      {:ok, host, simulator, device}
    end
  end

  # Every attempt inserts a Mac of its own, so none is left `creating` for
  # longer than the sandboxes' reaper allows.
  defp place_restore(account, simulator, deadline) do
    remaining = max(deadline - System.monotonic_time(:millisecond), 0)

    with {:ok, simulator, _boot_source} <-
           reserve(account, simulator, capacity_wait_ms: min(remaining, @capacity_wait_ms)),
         # Packed onto a Mac another create or restore of the account is
         # still booting, it waits for that Mac to run.
         :ok <- await_restore_host(simulator) do
      {:ok, simulator}
    else
      {:error, :no_capacity} = refused ->
        poll_ms = restore_room_poll_ms()

        if System.monotonic_time(:millisecond) + poll_ms < deadline do
          Process.sleep(poll_ms)
          if not beat(simulator), do: exit({:shutdown, :taken_over})
          # The row still names the Mac that refused.
          simulator = drop_unusable_host(Repo.get!(Simulator, simulator.id))
          place_restore(account, simulator, deadline)
        else
          refused
        end

      error ->
        error
    end
  end

  defp restore_room_wait_ms,
    do: :tuist |> Application.get_env(__MODULE__, []) |> Keyword.get(:restore_room_wait_ms, @restore_room_wait_ms)

  defp restore_room_poll_ms,
    do: :tuist |> Application.get_env(__MODULE__, []) |> Keyword.get(:restore_room_poll_ms, @restore_room_poll_ms)

  # The script runs on when its Mac's connection drops, and sent again it waits
  # for the first and answers its device (`Devices.restore/6`).
  defp restore_device(host, simulator, url, helper, resends) do
    if not beat(simulator), do: exit({:shutdown, :taken_over})

    copy = to_string(simulator.paused_at)

    case Devices.restore(host, simulator.device_id, simulator.id, url, copy, helper: helper) do
      {:error, reason} when reason in [:node_disconnected, :not_connected] and resends > 0 ->
        restore_device(host, simulator, url, helper, resends - 1)

      result ->
        result
    end
  end

  defp restored(account, host, simulator, device) do
    hold_host(host)

    fields = [
      restore_id: nil,
      paused_at: nil,
      saved_bytes: nil,
      last_active_at: now(),
      helper_port: if(Map.get(device, :helper), do: simulator.helper_port)
    ]

    case transition(owned_restore(simulator), :resuming, :ready, fields) do
      {:ok, ready} ->
        Events.record(host, "simulator_started")
        record_restore(ready, simulator.last_active_at, {:ok, ready})
        Storage.delete_object(saved_key(simulator), account)
        {:ok, ready}

      {:error, :stale} ->
        exit({:shutdown, :taken_over})
    end
  end

  # Runs linked beside a restore, and ends it once another one owns the row.
  defp keep_restore(simulator) do
    Process.sleep(@restore_beat_ms)
    if beat(simulator), do: keep_restore(simulator), else: exit({:shutdown, :taken_over})
  end

  # A database that does not answer is no reason to stop: a restore silent for
  # too long is taken over, and learns it here once the database is back.
  defp beat(simulator) do
    {count, _} = Repo.update_all(owned_restore(simulator), set: [updated_at: now()])
    count == 1
  rescue
    DBConnection.ConnectionError -> true
  end

  defp owned_restore(%Simulator{id: id, restore_id: nil}),
    do: from(s in Simulator, where: s.id == ^id and s.state == :resuming and is_nil(s.restore_id))

  defp owned_restore(%Simulator{id: id, restore_id: restore_id}),
    do: from(s in Simulator, where: s.id == ^id and s.state == :resuming and s.restore_id == ^restore_id)

  # An interrupted restore keeps its Mac only if it runs: the device may be
  # there already. The server booting a Mac for it stopped with it.
  defp drop_unusable_host(%Simulator{sandbox_id: nil} = simulator), do: simulator

  defp drop_unusable_host(%Simulator{sandbox_id: host_id} = simulator) do
    case Repo.get(Sandbox, host_id) do
      %Sandbox{state: state, delete_requested_at: nil} when state in [:running, :paused] -> simulator
      _unusable -> detach(simulator)
    end
  end

  # A Mac whose boot failed or outlasted the wait counts as no room.
  defp await_restore_host(%Simulator{sandbox_id: host_id}) do
    case await_host(host_id, booting_host_deadline()) do
      :running -> :ok
      _gone_or_timeout -> {:error, :no_capacity}
    end
  end

  # Back to `paused` without a Mac. Whatever the restore unpacked on the
  # Mac it removed itself; the Mac goes if this left it empty.
  defp unresume(%Simulator{id: id} = simulator, fields \\ []) do
    host_id = Repo.one(from(s in Simulator, where: s.id == ^id, select: s.sandbox_id))
    fields = [restore_id: nil, sandbox_id: nil, helper_port: nil, view_port: nil] ++ fields

    with {:ok, _paused} <- transition(owned_restore(simulator), :resuming, :paused, fields),
         %Sandbox{} = host <- host_id && Repo.get(Sandbox, host_id) do
      delete_empty_host(host)
    end

    :ok
  end

  # Every state change: moves the simulator (an ID, or a query that narrows
  # it further) from one of `from_states` to `to` with `fields`, only while
  # it is still in one of them, so concurrent moves of one simulator never
  # both apply. `{:error, :stale}` when another move got there first. A move
  # `Simulator.transitions/0` does not list is a bug, and raises.
  defp transition(simulator, from_states, to, fields \\ []) do
    from_states = List.wrap(from_states)

    for state <- from_states,
        not Simulator.transition?(state, to),
        do: raise(ArgumentError, "a simulator cannot move from #{state} to #{to}")

    query = if is_binary(simulator), do: from(s in Simulator, where: s.id == ^simulator), else: simulator

    case Repo.update_all(from(s in query, where: s.state in ^from_states, select: s),
           set: [state: to, updated_at: now()] ++ fields
         ) do
      {1, [moved]} -> {:ok, moved}
      {0, _} -> {:error, :stale}
    end
  end

  # A pause or restore whose task was lost, such as to a server restart. A
  # save is atomic in storage, so a copy there is the whole device: the pause
  # is recorded. Without one the device is still on its Mac, shut down, and
  # boots again. A restore goes back to `paused`, its partial device removed.
  defp settle(%Simulator{state: :pausing} = simulator) do
    account = Repo.get!(Account, simulator.account_id)
    host = simulator.sandbox_id && Repo.get(Sandbox, simulator.sandbox_id)

    # The copy first: a save that finished before its Mac went is the whole
    # device, whatever became of the Mac.
    cond do
      Storage.object_exists?(saved_key(simulator), account) ->
        paused(simulator, host, nil)

      is_nil(host) or host.state not in @host_states ->
        remove(simulator)

      true ->
        _ = Devices.boot(host, simulator.device_id, simulator.id)
        transition(simulator.id, :pausing, :ready, last_active_at: now(), error_code: nil, error_message: nil)
    end
  end

  defp settle(%Simulator{state: :resuming} = simulator) do
    host = simulator.sandbox_id && Repo.get(Sandbox, simulator.sandbox_id)
    if host && host.state in @host_states, do: Devices.discard(host, simulator.device_id, simulator.id)
    record_restore(simulator, simulator.last_active_at, {:error, :restore_lost})
    unresume(simulator)
  end

  # A warm simulator (no account) gets a host of its own that no account
  # owns; a claim moves both to the account. Both clauses answer the
  # simulator with its slot and how it got it (`record_create/4`).
  defp reserve(nil, %Simulator{platform: platform} = simulator, _opts) do
    with {:ok, host} <-
           Sandboxes.create_unowned_sandbox(host_attrs(platform), before_insert: fn -> fleet_room(platform) end),
         {:ok, simulator} <-
           simulator
           |> Ecto.Changeset.change(
             sandbox_id: host.id,
             helper_port: if(platform == :ios, do: Enum.at(@helper_ports, 0))
           )
           |> Repo.update() do
      {:ok, simulator, new_host_source(nil)}
    end
  end

  # `boot_on_warm_mac/4` placed it already.
  defp reserve(_account, %Simulator{sandbox_id: host_id} = simulator, _opts) when not is_nil(host_id) do
    drop_crowding_spare(host_id)
    {:ok, simulator, "warm_mac"}
  end

  # Takes a slot on a host of the account and platform that has one, else
  # boots a new host and takes a slot there.
  defp reserve(account, %Simulator{platform: platform} = simulator, opts) do
    case take_slot(simulator, nil) do
      {:ok, simulator} ->
        if platform == :ios, do: drop_crowding_spare(simulator.sandbox_id)
        {:ok, simulator, "packed"}

      # The slot is taken in the transaction that inserts the Mac, so the
      # account's other creates pack onto it while it boots instead of
      # each booting a Mac of its own.
      # A create that finds a slot opened meanwhile, such as on a Mac a
      # parallel create of the account just inserted, packs onto it.
      {:error, :no_slot} ->
        case Sandboxes.create_sandbox(account, host_attrs(platform),
               capacity_wait_ms: Keyword.get(opts, :capacity_wait_ms, @capacity_wait_ms),
               simulator_host: true,
               before_insert: fn -> with :ok <- no_slot(account.id, platform), do: fleet_room(platform) end,
               after_insert: fn host ->
                 with {:ok, _simulator} <- take_slot(simulator, host), do: :ok
               end
             ) do
          {:ok, _host} -> {:ok, Repo.get!(Simulator, simulator.id), new_host_source(account)}
          {:error, :slot_opened} -> reserve(account, simulator, opts)
          error -> error
        end
    end
  end

  # Simulator Macs, warm ones included, hold at most
  # `Environment.simulators_mac_cap/0` of the rack's macOS slots, so they
  # never take more from CI (Marek's decision, 2026-12-21: 8 of 76).
  # Counted under the fleet's lock, held in the transaction that inserts the
  # Mac (`before_insert:`), so creates racing for the last one don't both
  # boot. Without a cap there is nothing to count, and no lock.
  defp fleet_room(:ios) do
    case Environment.simulators_mac_cap() do
      nil ->
        :ok

      cap ->
        Repo.query!("SELECT pg_advisory_xact_lock($1, $2::integer)", [@lock_namespace, @fleet_lock_key])
        if Repo.aggregate(macs(), :count) < cap, do: :ok, else: {:error, :no_capacity}
    end
  end

  defp fleet_room(_platform), do: :ok

  # Simulator Macs that hold or take simulators.
  defp macs do
    from(h in Sandbox,
      where: h.simulator_host and h.platform == :darwin and h.state in ^@host_states and is_nil(h.delete_requested_at)
    )
  end

  defp host_attrs(platform), do: Map.put(host_shape(platform), :lifetime_seconds, Sandbox.max_lifetime_seconds())

  defp host_shape(:ios), do: @host_shape
  defp host_shape(:android), do: Map.put(@android_host_shape, :template, Devices.android_template())

  defp take_slot(%Simulator{account_id: account_id, platform: platform} = simulator, new_host) do
    Repo.transaction(fn ->
      Repo.query!("SELECT pg_advisory_xact_lock($1, $2::integer)", [@lock_namespace, account_id])

      host_id = (new_host && new_host.id) || host_with_slot(account_id, platform)
      if is_nil(host_id), do: Repo.rollback(:no_slot)

      simulator
      |> Ecto.Changeset.change(sandbox_id: host_id, helper_port: if(platform == :ios, do: free_helper_port(host_id)))
      |> Repo.update!()
    end)
  end

  # Checked under the account's create lock, which the transaction keeps
  # until its Mac is inserted with this create's slot, so parallel creates
  # of an account boot one Mac and pack onto it while it boots.
  defp no_slot(account_id, platform) do
    Repo.query!("SELECT pg_advisory_xact_lock($1, $2::integer)", [@lock_namespace, account_id])
    if host_with_slot(account_id, platform), do: {:error, :slot_opened}, else: :ok
  end

  # Under the account's create lock, like the slot itself.
  defp free_helper_port(host_id) do
    taken =
      Repo.all(from(s in Simulator, where: s.sandbox_id == ^host_id and not is_nil(s.helper_port), select: s.helper_port))

    Enum.find(@helper_ports, &(&1 not in taken))
  end

  # A host booted for one simulator takes the others of its account and
  # platform until full.
  defp host_with_slot(account_id, platform) do
    Repo.one(
      from(s in Simulator,
        join: h in Sandbox,
        on: h.id == s.sandbox_id,
        where:
          s.account_id == ^account_id and s.platform == ^platform and h.state in ^@host_states and
            is_nil(h.delete_requested_at),
        group_by: s.sandbox_id,
        having: count(s.id) < ^max_per_host(platform),
        order_by: [desc: count(s.id)],
        limit: 1,
        select: s.sandbox_id
      )
    )
  end

  defp remove(%Simulator{} = simulator) do
    host = simulator.sandbox_id && Repo.get(Sandbox, simulator.sandbox_id)

    if host && simulator.device_id && host.state in @host_states, do: delete_device(host, simulator)

    delete_saved_copy(simulator)

    # Read as deleted, since a view may have opened after the caller loaded it.
    {_, deleted} =
      Repo.delete_all(
        from(s in Simulator,
          where: s.id == ^simulator.id,
          select: %{view_port: s.view_port, state: s.state, account_id: s.account_id}
        )
      )

    # A warm Mac goes whole, with its spare: the pool replaces Macs.
    if host && is_nil(host.account_id),
      do: Repo.delete_all(from(s in Simulator, where: s.sandbox_id == ^host.id and is_nil(s.account_id)))

    if host, do: release(host, deleted)
  end

  defp delete_device(host, simulator) do
    case Devices.delete(host, simulator.device_id, simulator.id) do
      {:ok, _} ->
        :ok

      {:error, reason} ->
        Logger.warning("sandboxes: simulator device not deleted (#{simulator.id})",
          sandbox_id: host.id,
          reason: inspect(reason)
        )
    end
  end

  # Paused or not: a restore deletes its copy only once the device runs.
  defp delete_saved_copy(%Simulator{platform: :ios, account_id: account_id} = simulator) when not is_nil(account_id) do
    case Repo.get(Account, account_id) do
      nil -> :ok
      account -> Storage.delete_object(saved_key(simulator), account)
    end
  end

  defp delete_saved_copy(_simulator), do: :ok

  defp release(host, deleted) do
    # Only the call that deleted a ready one ends its billing, which a spare
    # never started.
    for %{state: :ready, account_id: id} when not is_nil(id) <- deleted, do: Events.record(host, "simulator_stopped")
    # Another simulator on the Mac can take the port later; it gets a fresh exposure.
    for %{view_port: port} <- deleted, port, do: Ports.unexpose(host, port)
    delete_empty_host(host)
  end

  # The host's last simulator takes the host with it, and a spare the account
  # never claimed goes too. Checked and marked under the create lock, so a
  # create taking a slot on it either comes first and keeps the host, or comes
  # after and boots a new one. Only the call that marks it deletes it, since
  # two that let go of it together both find it empty; a delete its node failed
  # goes again from the node's next report (`Sandboxes`).
  defp delete_empty_host(%Sandbox{} = host) do
    {:ok, marked?} =
      Repo.transaction(fn ->
        # No create takes a slot on an unowned (warm) host, so it needs no lock.
        if host.account_id,
          do: Repo.query!("SELECT pg_advisory_xact_lock($1, $2::integer)", [@lock_namespace, host.account_id])

        held = from(s in Simulator, where: s.sandbox_id == ^host.id)
        # Read again, since a claim may have moved the host to an account.
        owned? = Repo.exists?(from(h in Sandbox, where: h.id == ^host.id and not is_nil(h.account_id)))
        empty? = not Repo.exists?(if(owned?, do: where(held, [s], not is_nil(s.account_id)), else: held))
        # `host_with_slot/2` passes over a host whose delete was asked for.
        if empty? do
          Repo.delete_all(held)

          {marked, _} =
            Repo.update_all(from(s in Sandbox, where: s.id == ^host.id and is_nil(s.delete_requested_at)),
              set: [delete_requested_at: now()]
            )

          marked == 1
        end
      end)

    if marked? do
      case Sandboxes.delete(host) do
        {:ok, _} ->
          :ok

        {:error, reason} ->
          Logger.warning("sandboxes: simulator host not deleted", sandbox_id: host.id, reason: inspect(reason))
      end
    end
  end

  defp now, do: DateTime.utc_now(:second)
end
