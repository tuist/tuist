defmodule Tuist.Sandboxes.Query do
  @moduledoc """
  Account-scoped public sandbox data and lifecycle actions shared by the
  HTTP API, MCP tools and the CLI, so the three return the same shapes and
  errors. Shapes are in `Tuist.Sandboxes.Schemas`.
  """
  alias Tuist.Accounts.Account
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Accounts.User
  alias Tuist.Environment
  alias Tuist.RateLimit
  alias Tuist.Repo
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.Analytics
  alias Tuist.Sandboxes.ClaudeCodeSnapshots
  alias Tuist.Sandboxes.CommandCredentials
  alias Tuist.Sandboxes.Commands
  alias Tuist.Sandboxes.Concurrency
  alias Tuist.Sandboxes.DesktopView
  alias Tuist.Sandboxes.DeviceActions
  alias Tuist.Sandboxes.Devices
  alias Tuist.Sandboxes.DiskSnapshot
  alias Tuist.Sandboxes.DiskSnapshots
  alias Tuist.Sandboxes.EgressLog
  alias Tuist.Sandboxes.EgressPolicies
  alias Tuist.Sandboxes.EgressPolicy
  alias Tuist.Sandboxes.Names
  alias Tuist.Sandboxes.Ports
  alias Tuist.Sandboxes.Pricing
  alias Tuist.Sandboxes.RepositoryBoot
  alias Tuist.Sandboxes.RepositorySetups
  alias Tuist.Sandboxes.RepositorySnapshotBuild
  alias Tuist.Sandboxes.Sandbox
  alias Tuist.Sandboxes.Schemas
  alias Tuist.Sandboxes.Simulator
  alias Tuist.Sandboxes.Simulators
  alias Tuist.Sandboxes.Xcode

  require Logger

  @max_range_seconds 90 * 86_400
  @no_filters %{"search" => nil, "status" => nil, "vcpus" => nil, "name" => nil, "labels" => nil}
  @create_fields ~w(platform template xcode_version os_version vcpus memory_mb workspace_gb lifetime_seconds persistent retention_days name labels egress)
  @capacity_wait_ms 25_000
  # A read answers well inside an MCP client's 60-second tool timeout, and
  # returns as soon as new output arrives.
  @command_wait_seconds 25
  @command_read_bytes 32 * 1024
  # A run waits for its command inside one tool call, and returns the tail of
  # each stream, where a failure's message is.
  @run_default_seconds 30
  # Under the MCP client's 60-second tool timeout, the start included.
  @run_budget_ms 40_000
  @run_output_bytes 64 * 1024
  # Offsets past any output make a read return the sizes alone.
  @past_end Bitwise.bsl(1, 62)
  @refused_creates_per_minute 10
  # A create refused after it waited for room or at a limit (see `run(:create, ...)`).
  @refused_create_reasons [
    :no_capacity,
    :no_node,
    :sandbox_concurrency_limit,
    :sandbox_macos_concurrency_limit,
    :sandbox_member_concurrency_limit
  ]
  # User snapshots (`Sandboxes.snapshot/2`): a week by default, an hour to 30
  # days, and at most this many an account holds at once. Each is a whole
  # sandbox's disks in object storage (4 to 20 GiB measured on Orb snapshots,
  # 2026-11), stored at Tuist's cost: nothing bills them yet.
  @snapshot_default_expiry_seconds 7 * 86_400
  @snapshot_min_expiry_seconds 3600
  @snapshot_max_expiry_seconds 30 * 86_400
  @snapshots_per_account 20
  # Fields a sandbox created from a snapshot takes from it.
  @snapshot_fixed_fields ~w(platform template xcode_version os_version workspace_gb repository)
  @settings_fields [
    {"member_limit_enabled", :sandbox_member_limit_enabled},
    {"running_sandboxes_per_member", :sandbox_member_running_limit},
    {"creator_only_access", :sandbox_creator_only_access}
  ]

  def run(:list_prebuilds, account, params) do
    with {:ok, page, size} <- pagination(params) do
      {builds, count} = RepositorySnapshotBuild.list(account, page, size)
      {:ok, %{prebuilds: builds, pagination_metadata: metadata(page, size, count)}}
    end
  end

  def run(:show_prebuild, account, params), do: RepositorySnapshotBuild.get(account, params["prebuild_id"])

  # An explicit build of a repository's snapshot, such as a CI job on a cron:
  # whatever the age of its snapshot, and after a failure.
  def run(:create_prebuild, account, params) do
    platform = snapshot_platform(params["platform"])

    case ClaudeCodeSnapshots.start_prebuild(
           account,
           params["repository"],
           platform,
           snapshot_xcode(params),
           params["os_version"]
         ) do
      {:ok, build} -> RepositorySnapshotBuild.get(account, build.id, logs: false)
      {:error, :already_building} -> {:error, :prebuild_in_progress}
      {:error, _reason} = error -> error
    end
  end

  # The repositories whose committed `[sandbox.macos]` setup the server has
  # read, for the dashboard.
  def run(:list_repository_setups, account, _params), do: {:ok, RepositorySetups.list(account)}

  def run(:unexpose_port, account, params) do
    with {:ok, sandbox} <- find(account, params),
         :ok <- Ports.unexpose(sandbox, params["port"]) do
      {:ok, %{revoked: true}}
    end
  end

  def run(:pause, account, params), do: transition(account, params, &Sandboxes.pause/1)
  # A resume at the account's limit waits, like a create, for a sandbox to
  # pause or end (`Concurrency.retry_at_limit/2`).
  def run(:resume, account, params) do
    deadline = System.monotonic_time(:millisecond) + capacity_wait_ms(params)

    transition(account, params, fn found ->
      Concurrency.retry_at_limit(deadline, fn -> resume_and_keep(found) end)
    end)
  end

  def run(:extend, account, params) do
    with {:ok, found} <- find(account, params),
         :ok <- not_simulator_host(found),
         {:ok, extended} <- Sandboxes.extend(found, params["lifetime_seconds"]) do
      {:ok, sandbox(extended)}
    end
  end

  def run(:list_egress_policies, account, _params),
    do: {:ok, %{egress_policies: Enum.map(EgressPolicies.list(account.id), &egress_policy/1)}}

  def run(:show_egress_policy, account, params) do
    with {:ok, policy} <- EgressPolicies.get(account.id, params["policy"]), do: {:ok, egress_policy(policy)}
  end

  # What the sandbox looked up and connected to (`EgressLog.traffic/2`).
  def run(:egress_log, account, params) do
    with {:ok, found} <- find(account, params),
         {:ok, since} <- egress_log_since(params["since"]) do
      {:ok, found |> EgressLog.traffic(since: since) |> Map.put(:since, since)}
    end
  end

  def run(:archive, account, params) do
    with {:ok, found} <- find(account, params),
         :ok <- not_simulator_host(found),
         :ok <- Sandboxes.archive(found) do
      {:ok, sandbox(found)}
    end
  end

  def run(:delete, account, params) do
    with {:ok, found} <- find(account, params),
         {:ok, _deleted} <- Sandboxes.delete(found) do
      {:ok, %{id: found.id, deleted: true}}
    end
  end

  def run(:list_snapshots, account, params) do
    with {:ok, page, size} <- pagination(params) do
      {snapshots, count} = DiskSnapshots.list_user(account.id, page, size)
      {:ok, %{snapshots: Enum.map(snapshots, &snapshot/1), pagination_metadata: metadata(page, size, count)}}
    end
  end

  def run(:show_snapshot, account, params) do
    with {:ok, found} <- find_snapshot(account, params), do: {:ok, snapshot(found)}
  end

  # Cloud simulators (`Simulators`): the caller gets a simulator, not a Mac,
  # and drives it with the device tools by its `sandbox_id`, `session` and
  # `device_id`.
  def run(:simulators, account, _params), do: {:ok, %{simulators: account |> Simulators.list() |> Enum.map(&simulator/1)}}

  def run(:create_simulator, account, params), do: run(:create_simulator, account, params, nil)

  def run(:delete_simulator, account, params) do
    with {:ok, found} <- Simulators.get(account, params["simulator_id"]),
         {:ok, _deleted} <- Simulators.delete(found),
         do: {:ok, %{id: found.id, deleted: true}}
  end

  # A cloud simulator's device actions: its Mac, session and device come from
  # the simulator, never from the caller, so it reaches only its own device.
  # A screenshot is always of the device: the Mac's screen shows every session.
  # Input and the accessibility tree go through the simulator's resident
  # helper when it has one (`DeviceActions`), and run as scripts otherwise.
  def run({:simulator, action}, account, params)
      when action in [:launch_app, :open_url, :device_input, :device_ui, :screenshot] do
    with {:ok, found} <- awake_simulator(account, params) do
      params =
        Map.merge(params, %{
          "sandbox_id" => found.sandbox_id,
          "session" => found.id,
          "device" => found.device_id,
          "target" => "device"
        })

      case action do
        :device_input -> with {:ok, host} <- find(account, params), do: DeviceActions.input(host, params, helper: found)
        :device_ui -> with {:ok, host} <- find(account, params), do: DeviceActions.describe(host, params, helper: found)
        # Kept as one of the simulator's artifacts, too.
        :screenshot -> simulator_screenshot(found)
        action -> run(action, account, params)
      end
    end
  end

  # What the app did: its log, crash reports and a screen recording.
  def run({:simulator, action}, account, params) when action in [:logs, :crashes, :crash, :record_start, :record_stop] do
    with {:ok, found} <- awake_simulator(account, params) do
      case action do
        :logs -> Simulators.logs(found, params)
        :crashes -> Simulators.crashes(found)
        :crash -> Simulators.crash(found, params["name"])
        :record_start -> Simulators.record_start(found)
        :record_stop -> Simulators.record_stop(found)
      end
    end
  end

  # Network capture: the requests the simulator's apps made, and its switches.
  def run({:simulator, action}, account, params)
      when action in [:network_requests, :network_request, :network_settings, :network_clear, :network_har] do
    with {:ok, found} <- Simulators.get(account, params["simulator_id"]) do
      case action do
        :network_requests -> Simulators.network_requests(found, params)
        :network_request -> Simulators.network_request(found, params["request_id"])
        :network_settings -> Simulators.network_settings(found, params)
        :network_clear -> Simulators.network_clear(found)
        :network_har -> Simulators.network_har(found)
      end
    end
  end

  # The simulated world and the device's settings.
  def run({:simulator, action}, account, params)
      when action in [:set_location, :push, :settings, :status_bar, :clipboard, :set_clipboard, :privacy, :apps] do
    with {:ok, found} <- awake_simulator(account, params) do
      case action do
        :set_location -> Simulators.set_location(found, params)
        :push -> Simulators.push(found, params)
        :settings -> Simulators.settings(found, params)
        :status_bar -> Simulators.status_bar(found, params)
        :clipboard -> Simulators.clipboard(found)
        :set_clipboard -> Simulators.set_clipboard(found, params["text"])
        :privacy -> Simulators.privacy(found, params)
        :apps -> Simulators.apps(found)
      end
    end
  end

  def run({:simulator, :upload}, account, params) do
    with {:ok, found} <- awake_simulator(account, params), do: Simulators.upload(found)
  end

  # The device actions run fixed scripts in the sandbox (`Devices`); the
  # caller's values only reach them as environment variables.
  def run(:devices, account, params) do
    with {:ok, found} <- find(account, params),
         {:ok, devices} <- Devices.list(found, params["session"]),
         do: {:ok, %{devices: devices}}
  end

  def run(:create_device, account, params) do
    with {:ok, found} <- find(account, params), do: Devices.create(found, params["device"], params["session"])
  end

  def run(:delete_device, account, params) do
    with {:ok, found} <- find(account, params), do: Devices.delete(found, params["device"], params["session"])
  end

  def run(:boot_device, account, params) do
    with {:ok, found} <- find(account, params), do: Devices.boot(found, params["device"], params["session"])
  end

  def run(:launch_app, account, params) do
    with {:ok, found} <- find(account, params),
         {:ok, result} <-
           Devices.launch(found,
             device: params["device"],
             app_id: params["app_id"],
             app_path: params["app_path"],
             session: params["session"]
           ) do
      Simulators.record_app_launch(found, params["session"])
      {:ok, result}
    end
  end

  def run(:open_url, account, params) do
    with {:ok, found} <- find(account, params),
         do: Devices.open_url(found, params["url"], params["device"], params["session"])
  end

  def run(:device_input, account, params) do
    with {:ok, found} <- find(account, params), do: DeviceActions.input(found, params)
  end

  def run(:device_ui, account, params) do
    with {:ok, found} <- find(account, params), do: DeviceActions.describe(found, params)
  end

  def run(:screenshot, account, params) do
    target = if params["target"] == "screen", do: :screen, else: :device

    with {:ok, found} <- find(account, params),
         {:ok, shot} <- Devices.screenshot(found, target: target, device: params["device"], session: params["session"]) do
      if target == :device, do: Simulators.keep_screenshot(found, params["session"], shot)

      {:ok,
       Map.merge(shot, %{
         target: Atom.to_string(target),
         device: if(target == :device, do: params["device"] || "booted")
       })}
    end
  end

  def run(:list_commands, account, params) do
    with {:ok, found} <- find(account, params), do: {:ok, %{commands: Commands.list(found)}}
  end

  def run(:read_command, account, params) do
    with {:ok, found} <- find(account, params) do
      found
      |> Commands.read(params["command_id"],
        stdout_offset: params["stdout_offset"] || 0,
        stderr_offset: params["stderr_offset"] || 0,
        wait_seconds: params["wait_seconds"] || @command_wait_seconds,
        max_bytes: params["max_bytes"] || @command_read_bytes
      )
      |> command_result(&Map.take(&1, Map.keys(Schemas.response(:read_command).properties)))
    end
  end

  def run(:cancel_command, account, params) do
    with {:ok, found} <- find(account, params),
         do: found |> Commands.cancel(params["command_id"]) |> command_result(& &1)
  end

  # The account's sandbox settings: the per-member limit
  # (`Concurrency.change_member_limits/2`). Members read them; changing them
  # is for account admins, which the HTTP API and MCP tools check.
  def run(:settings, account, _params), do: {:ok, settings(account)}

  # The dashboard's Sandbox and Simulator usage cards for the current billing period.
  def run(:usage, account, _params) do
    usage = Pricing.period_breakdown(account, hd(Tuist.Billing.recent_billing_periods(account, 1)))
    [macos, linux] = usage.sandboxes.platforms
    [ios, android] = usage.simulators.platforms
    simulator_days = Map.new(usage.simulators.days, &{&1.date, &1.dollars})

    charges = fn row ->
      %{
        value_cents: row.gross.amount,
        early_access_credit_cents: row.early_access_credit.amount,
        trial_credit_cents: row.trial_covered.amount,
        free_minutes_credit_cents: row.included_credit.amount,
        billed_cents: row.billed.amount
      }
    end

    {:ok,
     %{
       period: %{start: Date.to_iso8601(usage.period_start), end: Date.to_iso8601(usage.period_end)},
       currency: Atom.to_string(usage.billed.currency),
       value_cents: usage.gross.amount,
       billed_cents: usage.billed.amount,
       macos:
         Map.merge(charges.(macos), %{
           minutes: trunc(macos.minutes),
           previous_period_minutes: macos.previous_minutes,
           projected_minutes: macos.projected_minutes,
           cents_per_minute: Pricing.cents_per_macos_minute()
         }),
       linux:
         Map.merge(charges.(linux), %{
           vcpu_hours: linux.vcpu_hours,
           memory_gib_hours: linux.memory_gib_hours,
           previous_period_vcpu_hours: linux.previous_vcpu_hours,
           projected_vcpu_hours: linux.projected_vcpu_hours,
           cents_per_vcpu_hour: Pricing.cents_per_vcpu_hour(),
           cents_per_gib_hour: Pricing.cents_per_gib_hour()
         }),
       simulators: %{
         value_cents: usage.simulators.gross.amount,
         billed_cents: usage.simulators.billed.amount,
         cents_per_minute: Pricing.cents_per_simulator_minute(),
         ios: simulator_usage(ios),
         android: simulator_usage(android)
       },
       days:
         Enum.map(
           usage.days,
           &%{
             date: Date.to_iso8601(&1.date),
             value_cents: round(&1.dollars * 100),
             simulators_value_cents: round(Map.get(simulator_days, &1.date, 0) * 100)
           }
         )
     }}
  end

  def run(:analytics, account, params) do
    with {:ok, {start, finish}} <- period(params) do
      overview = Analytics.overview(account.id, start_datetime: start, end_datetime: finish)
      usage = Analytics.compute(account.id, start_datetime: start, end_datetime: finish)
      in_use = Concurrency.usage(account.id, :linux)
      concurrency = overview.concurrency

      {:ok,
       %{
         period: %{start: iso(start), end: iso(finish)},
         bucket: Atom.to_string(Analytics.bucket_for_window(start, finish)),
         vcpu_hours: usage.vcpu_hours,
         memory_gib_hours: usage.memory_gib_hours,
         created: %{
           count: overview.created.count,
           trend: overview.created.trend,
           points: points(overview.created.dates, &%{value: Enum.at(overview.created.values, &1)})
         },
         session_duration: duration(overview.session_duration),
         setup: duration(overview.setup),
         time_to_start: duration(overview.time_to_start),
         concurrency: %{
           # Linux sandboxes' limit, usage and peaks. Macs have a limit of
           # their own, which this leaves out: released CLIs refuse a
           # response with fields they do not know.
           limits: %{
             vcpus: account.sandbox_vcpus_limit,
             memory_gb: account.sandbox_memory_gb_limit * 1.0
           },
           # Guarantees can be fractions of a vCPU; the API's vCPUs are whole.
           in_use: %{
             vcpus: ceil(in_use.vcpus),
             memory_gb: Float.round(in_use.memory_mb / 1024, 1)
           },
           points:
             points(
               concurrency.dates,
               &%{
                 vcpus: ceil(Enum.at(concurrency.vcpus, &1)),
                 memory_gb: Enum.at(concurrency.memory_gb, &1) * 1.0
               }
             )
         }
       }}
    end
  end

  # `viewer` is the caller, for `created_by_me`.
  def run(:list, %Account{} = account, params, viewer) do
    with {:ok, page, size} <- pagination(params),
         {:ok, opts} <- filters(params) do
      count = Sandboxes.count_sandboxes(account, opts)

      {:ok,
       %{
         sandboxes:
           account
           |> Sandboxes.list_sandboxes(opts ++ [limit: size, offset: (page - 1) * size])
           |> Enum.map(&sandbox(&1, viewer)),
         pagination_metadata: metadata(page, size, count)
       }}
    end
  end

  def run(:show, account, params, viewer) do
    with {:ok, found} <- find(account, params), do: {:ok, sandbox(found, viewer)}
  end

  # The whole new policy, of its own (`egress`; null opens the sandbox) or
  # copied from a named one (`egress_policy`). `actor` is recorded.
  def run(:update_egress, account, %{"egress_policy" => ref} = params, actor) when is_binary(ref) do
    with :ok <- one_egress(params),
         {:ok, policy} <- EgressPolicies.get(account.id, ref),
         {:ok, found} <- find(account, params),
         {:ok, updated} <- Sandboxes.update_egress(found, policy.egress, actor, policy.id) do
      {:ok, sandbox(updated)}
    end
  end

  def run(:update_egress, account, %{"egress" => egress} = params, actor) do
    with {:ok, found} <- find(account, params),
         {:ok, updated} <- Sandboxes.update_egress(found, egress, actor) do
      {:ok, sandbox(updated)}
    end
  end

  def run(:update_egress, _account, _params, _actor),
    do:
      {:error,
       {:invalid_input,
        "Pass `egress_policy`, the name of one of the account's egress policies, or `egress`, the sandbox's whole new policy, null to open it."}}

  def run(:create_egress_policy, account, params, actor) do
    attrs = Map.take(params, ["name", "egress", "default"])

    with {:ok, policy} <- account.id |> EgressPolicies.create(attrs, creator_user_id(actor), actor) |> policy_result() do
      {:ok, egress_policy(policy)}
    end
  end

  # Only the fields given change; sandboxes already created keep their copy.
  def run(:update_egress_policy, account, params, actor) do
    with {:ok, policy} <- EgressPolicies.get(account.id, params["policy"]),
         {:ok, updated} <-
           policy |> EgressPolicies.update(Map.take(params, ["name", "egress", "default"]), actor) |> policy_result() do
      {:ok, egress_policy(updated)}
    end
  end

  def run(:delete_egress_policy, account, params, actor) do
    with {:ok, policy} <- EgressPolicies.get(account.id, params["policy"]),
         {:ok, deleted} <- EgressPolicies.delete(policy, actor) do
      {:ok, egress_policy(deleted)}
    end
  end

  # Only the fields given change; `running_sandboxes_per_member: null`
  # clears the number, which only an account with the limit off may do.
  def run(:update_settings, account, params, actor) do
    attrs =
      for {param, field} <- @settings_fields, Map.has_key?(params, param), into: %{}, do: {field, params[param]}

    case Concurrency.update_member_limits(account, attrs, actor) do
      {:ok, account} ->
        {:ok, settings(account)}

      {:error, changeset} ->
        names = Map.new(@settings_fields, fn {param, field} -> {field, param} end)

        message =
          changeset
          |> Ecto.Changeset.traverse_errors(fn {message, _opts} -> message end)
          |> Enum.map_join(", ", fn {field, messages} -> "#{names[field]} #{Enum.join(messages, ", ")}" end)

        {:error, {:invalid_input, message}}
    end
  end

  # Installing on a cloud simulator takes the app from a Preview the caller
  # may read or from an upload, never from a path or URL the caller names.
  # `viewer` is who gets the access tokens, as `Ports.serialize/2` says.
  def run(:expose_port, account, params, viewer) do
    with {:ok, sandbox} <- find(account, params),
         {:ok, port} <-
           Ports.expose(sandbox, params["port"],
             visibility: params["visibility"],
             rotate_token: params["rotate_token"] == true,
             wake: params["wake"],
             cross_origin: params["cross_origin"],
             by: viewer
           ) do
      {:ok, Ports.serialize(port, viewer)}
    end
  end

  def run(:open_sandbox_view, account, params, viewer) do
    with {:ok, sandbox} <- find(account, params), do: DesktopView.view(sandbox, viewer)
  end

  def run(:list_ports, account, params, viewer) do
    with {:ok, sandbox} <- find(account, params) do
      {:ok, %{ports: Enum.map(Ports.list(sandbox), &Ports.serialize(&1, viewer))}}
    end
  end

  # `viewer` gets the view's access token, as `Ports.serialize/2` says.
  # `created_by` is recorded as the creator the simulator's page shows.
  # Without `wait_seconds` (clients before it) the create answers once the
  # simulator is ready, as it always did.
  def run(:create_simulator, account, params, created_by) do
    wait_ms =
      case params["wait_seconds"] do
        seconds when is_integer(seconds) and seconds in 0..60 -> seconds * 1000
        nil -> :infinity
        _ -> :invalid
      end

    with {:ok, platform} <- simulator_platform(params["platform"]),
         true <- wait_ms != :invalid || {:error, :invalid_parameters},
         {:ok, created} <-
           Simulators.create(account, params["device"],
             platform: platform,
             runtime: params["runtime"],
             capacity_wait_ms: capacity_wait_ms(),
             wait_ms: wait_ms,
             created_by_user_id: creator_user_id(created_by),
             created_by_account_token_id: creator_token_id(created_by),
             probe: match?(%AuthenticatedAccount{connection: :simulators_probe}, created_by)
           ),
         do: {:ok, simulator(created)}
  end

  # Released CLIs reject keys they don't know in the view, so only a client
  # that asks for the device frame gets it.
  def run({:simulator, :view}, account, params, viewer) do
    with {:ok, found} <- awake_simulator(account, params),
         {:ok, view} <- Simulators.view(found, viewer) do
      {:ok, if(params["frame"] == true, do: view, else: Map.delete(view, :frame))}
    end
  end

  def run({:simulator, :install}, account, params, subject) do
    source =
      case params do
        %{"preview_id" => id, "upload_id" => _} when is_binary(id) -> :both
        %{"preview_id" => id} when is_binary(id) -> {:preview, id}
        %{"upload_id" => id} when is_binary(id) -> {:upload, id}
        _ -> :none
      end

    with {:ok, found} <- awake_simulator(account, params) do
      case source do
        {_kind, _id} -> Simulators.install(found, source, launch: params["launch"] == true, subject: subject)
        _ -> {:error, {:invalid_input, "Pass exactly one of `preview_id` and `upload_id`."}}
      end
    end
  end

  # The caller's own command, run detached (`Commands`) as the HTTP API's
  # commands are. `started_by` decides the Tuist credential it gets, as the
  # API's caller does there.
  def run(:start_command, account, params, started_by) do
    timeout_ms = if seconds = params["timeout_seconds"], do: seconds * 1000

    with {:ok, found} <- find(account, params),
         do: Commands.start(found, command_params(params, timeout_ms, started_by))
  end

  # A short command, run to its end inside one call: started like
  # `:start_command`, waited for, cancelled when it outlives
  # `timeout_seconds`, then the tail of each stream read. The whole call fits
  # one deadline, since the start can wait for a busy host or a resume first.
  def run(:run_command, account, params, started_by) do
    deadline = System.monotonic_time(:millisecond) + @run_budget_ms
    seconds = params["timeout_seconds"] || @run_default_seconds
    # The command's own deadline is a backstop: the cancel below stops it first.
    start = command_params(Map.delete(params, "command_id"), (seconds + 30) * 1000, started_by)

    with {:ok, found} <- find(account, params),
         {:ok, %{id: id}} <- Commands.start(found, start) do
      wait = min(seconds, div(max(deadline - System.monotonic_time(:millisecond), 0), 1000))

      case finish_run(found, id, wait) do
        {:ok, run} ->
          {:ok, run}

        # The caller has no id to stop it with, so stop it here.
        {:error, _reason} = error ->
          _ = Commands.cancel(found, id)
          error
      end
    end
  end

  # A snapshot of a plain sandbox's disks (`Sandboxes.snapshot/2`), which new
  # sandboxes are created from (`snapshot_id` on `:create`). It holds whatever
  # the guest held, so it keeps the sandbox's `guest_grant` and its creator,
  # and creating from it is checked like reaching inside (`snapshot_access/3`).
  # Snapshots live in the archive tier: without it a snapshot would be a node
  # copy alone, lost with its node, so they are refused there.
  def run(:create_snapshot, account, params, created_by) do
    with :ok <- snapshots_available(),
         {:ok, found} <- find(account, params),
         true <- Sandboxes.member_sandbox?(found) || {:error, :snapshot_not_supported},
         # Checked before the save pauses the sandbox for nothing.
         :ok <- if(params["memory"] == true, do: DiskSnapshots.memory_supported(found), else: :ok),
         {:ok, expires_at} <- snapshot_expiry(params["expires_in_seconds"]),
         true <- DiskSnapshots.count_user(account.id) < @snapshots_per_account || {:error, :snapshot_limit},
         {:ok, saved} <-
           Sandboxes.snapshot(
             found,
             %{
               expires_at: expires_at,
               name: params["name"],
               guest_grant: found.guest_grant || CommandCredentials.creator_grant(created_by, account),
               egress: found.egress,
               egress_policy_id: found.egress_policy_id,
               created_by_user_id: creator_user_id(created_by),
               created_by_account_token_id: creator_token_id(created_by),
               memory: params["memory"] == true
             },
             room_wait_ms: capacity_wait_ms()
           ) do
      {:ok, snapshot(saved)}
    end
  end

  # Nothing stores who deleted a snapshot, so this line records it.
  def run(:delete_snapshot, account, params, deleted_by) do
    with {:ok, found} <- find_snapshot(account, params) do
      Logger.info(
        "sandboxes: delete snapshot #{found.id} of sandbox #{found.source_sandbox_id} of account #{account.id} by #{Sandboxes.guest_actor(deleted_by, nil)}"
      )

      # A delete that could not reach storage keeps the row without a node,
      # and the expiry sweep deletes it again; to the caller it is gone.
      _ = DiskSnapshots.delete(found)
      {:ok, %{id: found.id, deleted: true}}
    end
  end

  # The changeset validates each platform's shapes; omitted fields take the platform's defaults.
  # A macOS sandbox for a `repository` boots from its Claude Code macOS
  # snapshot when one is ready, and has one built otherwise.
  #
  # When no host has room, the create waits for one inside the request
  # (25 seconds, retrying placement every few seconds) before it
  # answers `:no_capacity`, so an agent's create succeeds as soon as a CI job
  # frees a Mac instead of after its next retry. The wait fits a Mac boot
  # inside MCP clients' 60-second tool timeout. An account whose creates were
  # refused `@refused_creates_per_minute` times in the current minute gets
  # `rate_limited` before admission, so agents retrying a full fleet in a
  # loop stop holding requests that wait for room. Creates that succeed are
  # bounded by the account's limits instead, so a burst on a fleet with room
  # is never slowed down.
  #
  # `created_by` is whoever creates it (`Devices.boot_in_background/2`): a
  # repository's Mac signs its compilation cache proxy in with no more cache
  # access than they have.
  def run(:create, account, params, created_by) do
    attrs = for {key, value} <- params, key in @create_fields, into: %{}, do: {String.to_existing_atom(key), value}
    attrs = put_guarantee(attrs, params["guaranteed_vcpus"])
    # Sandboxes created here are the caller's to end; a lifetime ends the
    # ones they forget (`Sandboxes.expire_sandboxes/0`). A persistent one has
    # none: it sleeps in the archive tier when idle instead.
    attrs =
      if attrs[:persistent] == true,
        do: attrs,
        else: Map.put_new(attrs, :lifetime_seconds, Sandbox.default_lifetime_seconds())

    # The most any command in it may hold: whoever reaches inside must cover it.
    attrs = Map.put(attrs, :guest_grant, CommandCredentials.creator_grant(boot_subject(params, created_by), account))
    # Whose per-member limit it counts against; never taken from `params`.
    attrs = Map.put(attrs, :created_by_user_id, creator_user_id(created_by))
    # Who alone reaches inside under creator-only access when no user created it.
    attrs = Map.put(attrs, :created_by_account_token_id, creator_token_id(created_by))

    with :ok <- persistent_available(attrs),
         :ok <- limit_refused_creates(account) do
      account |> create(attrs, params, created_by) |> count_refused_create(account)
    end
  end

  defp simulator_usage(row) do
    %{
      minutes: trunc(row.minutes),
      previous_period_minutes: row.previous_minutes,
      projected_minutes: row.projected_minutes,
      value_cents: row.gross.amount,
      trial_credit_cents: row.trial_covered.amount,
      free_minutes_credit_cents: row.included_credit.amount,
      billed_cents: row.billed.amount
    }
  end

  defp create(account, attrs, params, created_by) do
    with :ok <- name_free(account, attrs[:name]),
         # One the creator did not choose reads better in `ssh <name>@tuist.run` than an id.
         attrs = if(attrs[:name], do: attrs, else: Map.put(attrs, :name, Names.generate(account))),
         {:ok, user_snapshot} <- snapshot_source(account, params, created_by),
         :ok <- snapshot_egress(user_snapshot, params),
         :ok <- one_egress(params),
         {:ok, source} <-
           if(user_snapshot,
             do: {:ok, nil},
             else: repository_source(account, params["repository"], attrs)
           ),
         # The source's template and workspace are the ones its snapshot was
         # saved with (a bundle's template, for an Xcode a bundle holds), which
         # a restore keeps.
         attrs =
           if(source, do: Map.merge(attrs, Map.take(source, [:repository, :template, :workspace_gb])), else: attrs),
         attrs = if(user_snapshot, do: from_snapshot(attrs, user_snapshot), else: attrs),
         {:ok, attrs} <- egress_policy(account, attrs, params, user_snapshot),
         {:ok, created} <-
           account
           |> Sandboxes.create_sandbox(attrs,
             from_disk_snapshot: user_snapshot || (source && source.snapshot),
             capacity_wait_ms: capacity_wait_ms(params),
             discard_refused: true
           )
           |> snapshot_refusal(account, user_snapshot)
           |> name_taken(
             account,
             attrs[:name]
           ) do
      request_build(source)
      created = record_linux_boot(source, created)
      log_snapshot_boot(created, user_snapshot, created_by)
      held = kept(created)

      set_up_mac(source, account, created, held, created_by)
      {:ok, sandbox(held, created_by)}
    end
  end

  # A snapshot not uploaded yet could only go to the hosts holding it.
  defp snapshot_refusal({:error, :no_capacity}, account, %DiskSnapshot{id: id}) do
    case DiskSnapshots.get_user(account.id, id) do
      %DiskSnapshot{archived_at: nil} -> {:error, :snapshot_host_busy}
      _archived_or_gone -> {:error, :no_capacity}
    end
  end

  defp snapshot_refusal(result, _account, _user_snapshot), do: result

  # A sandbox created from a snapshot holds what its source's guest held, and
  # its row does not name the snapshot, so this line records where it came from
  # and who booted it.
  defp log_snapshot_boot(_created, nil, _created_by), do: :ok

  defp log_snapshot_boot(created, %DiskSnapshot{} = snapshot, created_by),
    do:
      Sandboxes.log_guest_action(
        created,
        "create from snapshot #{snapshot.id} of sandbox #{snapshot.source_sandbox_id}",
        created_by
      )

  # A name is checked before the create waits for room, and again by the
  # unique index when two creates race for it.
  defp name_free(_account, nil), do: :ok

  defp name_free(account, name) when is_binary(name) do
    case Sandboxes.list_sandboxes(account, name: name, limit: 1) do
      [existing] -> {:error, {:name_taken, name, existing.id}}
      [] -> :ok
    end
  end

  defp name_free(_account, _name), do: :ok

  defp name_taken({:error, %Ecto.Changeset{errors: errors}} = error, account, name) do
    if match?({_, [{:constraint, :unique} | _]}, errors[:name]) do
      case name_free(account, name) do
        {:error, _taken} = taken -> taken
        :ok -> error
      end
    else
      error
    end
  end

  defp name_taken(result, _account, _name), do: result

  # The person behind the request: a user, through a session or MCP, or the
  # user who authorized an OAuth account token (as runs are attributed,
  # `TuistWeb.Authentication.attributed_user/1`). A shared account or
  # project token names nobody and counts only against the account.
  defp creator_user_id({:mcp_user, subject}), do: creator_user_id(subject)
  defp creator_user_id(%User{id: id}), do: id
  defp creator_user_id(%AuthenticatedAccount{issued_by: %User{id: id}}), do: id
  defp creator_user_id(_subject), do: nil

  # A shared account token, which names nobody, is still one credential.
  defp creator_token_id({:mcp_user, subject}), do: creator_token_id(subject)
  defp creator_token_id(%AuthenticatedAccount{issued_by: nil, token_id: id}), do: id
  defp creator_token_id(_subject), do: nil

  # A persistent sandbox leaves its node's disk only through the archive
  # tier; without it, every sleeping one would hold its disk for good.
  defp persistent_available(%{persistent: true}),
    do: if(Environment.sandbox_archive_after_hours(), do: :ok, else: {:error, :persistent_unavailable})

  defp persistent_available(_attrs), do: :ok

  defp snapshots_available,
    do: if(Environment.sandbox_archive_after_hours(), do: :ok, else: {:error, :snapshots_unavailable})

  defp snapshot_expiry(nil), do: snapshot_expiry(@snapshot_default_expiry_seconds)

  defp snapshot_expiry(seconds)
       when is_integer(seconds) and seconds >= @snapshot_min_expiry_seconds and seconds <= @snapshot_max_expiry_seconds,
       do: {:ok, DateTime.utc_now() |> DateTime.add(seconds, :second) |> DateTime.truncate(:second)}

  defp snapshot_expiry(_seconds),
    do:
      {:error,
       {:invalid_input,
        "`expires_in_seconds` is from #{@snapshot_min_expiry_seconds} (an hour) to #{@snapshot_max_expiry_seconds} (30 days)."}}

  defp find_snapshot(account, params) do
    case DiskSnapshots.get_user(account.id, params["snapshot_id"]) do
      %DiskSnapshot{} = found -> {:ok, found}
      nil -> {:error, :snapshot_not_found}
    end
  end

  # The user snapshot a create boots from, ready and not past its expiry
  # (the sweep deletes it within a minute or so).
  defp snapshot_source(_account, %{"snapshot_id" => nil}, _created_by), do: {:ok, nil}

  defp snapshot_source(account, %{"snapshot_id" => _id} = params, created_by) do
    fixed = for field <- @snapshot_fixed_fields, params[field] != nil, do: field

    with {:ok, found} <- find_snapshot(account, params),
         true <- DateTime.after?(found.expires_at, DateTime.utc_now()) || {:error, :snapshot_not_found},
         true <- found.state == :ready || {:error, :snapshot_not_ready},
         true <-
           fixed == [] ||
             {:error,
              {:invalid_input,
               "A sandbox created from a snapshot runs the snapshot's platform, image and workspace: leave out #{Enum.map_join(fixed, ", ", &"`#{&1}`")}."}},
         :ok <- snapshot_access(created_by, account, found) do
      {:ok, found}
    end
  end

  defp snapshot_source(_account, _params, _created_by), do: {:ok, nil}

  # A sandbox created from a snapshot, however the create named it, runs the
  # snapshot's egress policy (`from_snapshot/2`), so one asked for is refused
  # rather than ignored.
  defp snapshot_egress(%DiskSnapshot{}, params)
       when is_map_key(params, "egress_policy") or
              (is_map_key(params, "egress") and not is_nil(:erlang.map_get("egress", params))),
       do:
         {:error,
          {:invalid_input,
           "A sandbox created from a snapshot runs the egress policy of the sandbox the snapshot was taken of: leave out `egress` and `egress_policy`."}}

  defp snapshot_egress(_user_snapshot, _params), do: :ok

  @egress_log_days 30

  defp egress_log_since(nil), do: {:ok, DateTime.add(DateTime.utc_now(), -24, :hour)}

  defp egress_log_since(since) when is_binary(since) do
    oldest = DateTime.add(DateTime.utc_now(), -@egress_log_days, :day)

    case DateTime.from_iso8601(since) do
      {:ok, at, _offset} -> {:ok, Enum.max([at, oldest], DateTime)}
      _ -> {:error, {:invalid_input, "`since` must be an ISO 8601 date and time."}}
    end
  end

  defp egress_log_since(_since), do: {:error, {:invalid_input, "`since` must be an ISO 8601 date and time."}}

  # A Linux create takes the named policy it asks for (`egress_policy`), else
  # its own `egress` (null asks for the open internet), else the account's
  # default policy. It copies the policy's rules, so a later edit of the
  # policy reaches only sandboxes created after it. A snapshot's sandboxes
  # take the snapshot's policy (`from_snapshot/2`), and macOS sandboxes take
  # none yet.
  defp egress_policy(account, attrs, %{"egress_policy" => ref}, nil) when is_binary(ref) do
    if darwin?(attrs) do
      {:error, :egress_linux_only}
    else
      with {:ok, %EgressPolicy{} = policy} <- EgressPolicies.get(account.id, ref),
           do: {:ok, Map.merge(attrs, %{egress: policy.egress, egress_policy_id: policy.id})}
    end
  end

  defp egress_policy(account, attrs, params, nil) do
    with false <- darwin?(attrs) or Map.has_key?(params, "egress"),
         %EgressPolicy{} = policy <- EgressPolicies.default(account.id) do
      {:ok, Map.merge(attrs, %{egress: policy.egress, egress_policy_id: policy.id})}
    else
      _none -> {:ok, attrs}
    end
  end

  defp egress_policy(_account, attrs, _params, _user_snapshot), do: {:ok, attrs}

  # A create or change names its policy one way.
  defp one_egress(%{"egress_policy" => ref, "egress" => _egress}) when is_binary(ref),
    do: {:error, {:invalid_input, "Pass `egress_policy` or `egress`, not both."}}

  defp one_egress(_params), do: :ok

  defp policy_result({:ok, %EgressPolicy{} = policy}), do: {:ok, policy}

  defp policy_result({:error, %Ecto.Changeset{} = changeset}),
    do: {:error, {:invalid_input, changeset_message(changeset)}}

  defp policy_result({:error, reason}), do: {:error, reason}

  @doc "The public shape of a named egress policy (`Schemas.egress_policy/0`)."
  def egress_policy(%EgressPolicy{} = policy) do
    %{
      id: policy.id,
      name: policy.name,
      egress: policy.egress,
      default: policy.default,
      created_at: policy.inserted_at,
      updated_at: policy.updated_at
    }
  end

  defp darwin?(attrs), do: Map.get(Sandboxes.platform_defaults(attrs), :platform) in [:darwin, "darwin"]

  # A sandbox created from a snapshot holds what the snapshot's guest held,
  # so its guest grant is the snapshot's, which the caller must cover. Its
  # egress is the snapshot's: the named policy the source followed, as that
  # policy reads now, or the snapshot's own copy once the policy is gone.
  defp from_snapshot(attrs, %DiskSnapshot{} = found) do
    egress =
      with id when is_binary(id) <- found.egress_policy_id,
           {:ok, policy} <- EgressPolicies.get(found.account_id, id) do
        %{egress: policy.egress, egress_policy_id: policy.id}
      else
        _ -> %{egress: found.egress, egress_policy_id: nil}
      end

    attrs
    |> Map.merge(%{
      platform: found.platform,
      template: found.template,
      workspace_gb: found.workspace_gb,
      guest_grant: found.guest_grant
    })
    |> Map.merge(egress)
  end

  # Creating a sandbox from a snapshot reaches what its source's guest held,
  # so it is checked as reaching inside the source would be: under
  # creator-only access only the snapshot's creator may, and otherwise anyone
  # whose own cache access covers its guest grant.
  defp snapshot_access(subject, account, %DiskSnapshot{} = found) do
    source = %Sandbox{
      account: account,
      account_id: account.id,
      purpose: :agent,
      guest_grant: found.guest_grant || %{"scopes" => []},
      created_by_user_id: found.created_by_user_id,
      created_by_account_token_id: found.created_by_account_token_id
    }

    cond do
      not Sandboxes.creator_access?(subject, source) -> {:error, :creator_only}
      not CommandCredentials.guest_access?(subject, source) -> {:error, :guest_grant_exceeded}
      true -> :ok
    end
  end

  @doc "The public shape of a user snapshot (`Schemas.snapshot/0`)."
  def snapshot(%DiskSnapshot{} = found) do
    %{
      id: found.id,
      name: found.name,
      sandbox_id: found.source_sandbox_id,
      platform: found.platform,
      template: found.template,
      workspace_gb: found.workspace_gb,
      egress: found.egress,
      egress_policy_id: found.egress_policy_id,
      status: snapshot_status(found),
      size_bytes: found.archive_bytes || found.disk_bytes,
      memory: DiskSnapshot.memory?(found),
      created_at: found.inserted_at,
      expires_at: found.expires_at
    }
  end

  # `ready` once any host can restore it: until its upload to storage
  # completes only the host that saved it can, and a client that restores
  # as soon as the node copy was ready found that host full (ComputeSDK's
  # test of two concurrent restores, 2026-12-12). A create still takes it
  # before then (`snapshot_source/3`), from that host. A Mac snapshot with no
  # measured bytes is never uploaded (`Archives.queue_disk_snapshot/1`).
  defp snapshot_status(%DiskSnapshot{state: :ready, archived_at: %DateTime{}}), do: "ready"
  defp snapshot_status(%DiskSnapshot{state: :ready, platform: :darwin, disk_bytes: nil}), do: "ready"
  defp snapshot_status(_found), do: "saving"

  # Every 503, and every refusal at an account or member limit, comes after
  # the server already waited for a node, for capacity or for a sandbox to
  # stop, so an immediate retry only repeats that wait. The hint is longer
  # than any CLI retry budget (`RetryMiddleware` waits at most 30 seconds per
  # retry, 10 retries at most), so released CLIs report it at once instead of
  # replaying a create four times, about two minutes at a limit, and it is
  # what the busy-fleet message tells agents to wait.
  @waited_retry_after_seconds 300
  @limit_reasons [:sandbox_concurrency_limit, :sandbox_macos_concurrency_limit, :sandbox_member_concurrency_limit]

  @doc """
  The answer to an error `run/3` (or another sandbox action) returned: its
  HTTP `status`, a stable machine-readable `code` clients branch on, the
  human `message`, and for some codes `retry_after` in seconds, which the API
  sends as `retry-after`. Codes never change meaning; messages may.
  """
  def error(reason) do
    {status, code, message} = describe(reason)
    answer = %{status: status, code: code, message: message}

    cond do
      match?({limit, _seconds} when limit in [:rate_limited, :egress_change_limit], reason) ->
        Map.put(answer, :retry_after, elem(reason, 1))

      # Another server answers the retry at once, unlike a refusal for room.
      reason == :server_draining ->
        Map.put(answer, :retry_after, 1)

      # Matches the "about 10 minutes" its message asks for.
      reason in [{:host_busy, :archived_image_pulling}, {:host_busy, :archive_restore_failed}] ->
        Map.put(answer, :retry_after, 600)

      status == :service_unavailable or reason in @limit_reasons ->
        Map.put(answer, :retry_after, @waited_retry_after_seconds)

      true ->
        answer
    end
  end

  defp describe({:invalid_state, state}), do: {:conflict, "invalid_state", "The sandbox is #{state}."}

  defp describe({:name_taken, name, id}),
    do:
      {:conflict, "name_taken",
       "The account already has a sandbox named `#{name}`: #{id}. Use it, or delete it to reuse the name."}

  defp describe(:not_found), do: {:not_found, "not_found", "Sandbox not found."}

  # A create whose sandbox was deleted before it booted.
  defp describe(:deleted), do: {:not_found, "not_found", "The sandbox was deleted while it was being created."}
  defp describe(:snapshot_not_found), do: {:not_found, "not_found", "Snapshot not found."}
  defp describe(:egress_policy_not_found), do: {:not_found, "not_found", "Egress policy not found."}

  defp describe(:egress_policy_limit),
    do:
      {:conflict, "egress_policy_limit",
       "The account holds #{EgressPolicies.max_per_account()} egress policies, the most it may. Delete one first."}

  defp describe(:snapshot_not_ready),
    do: {:conflict, "snapshot_not_ready", "The snapshot is still being saved. Retry once its status is `ready`."}

  defp describe(:snapshot_limit),
    do:
      {:conflict, "snapshot_limit",
       "The account holds #{@snapshots_per_account} snapshots, the most it may. Delete one, or wait for one to expire."}

  defp describe(:snapshot_not_supported),
    do:
      {:conflict, "snapshot_not_supported",
       "Only sandboxes created through the API can be snapshotted: this one serves an agent environment, an Amp Orb or remote execution."}

  # One host's disk, not the fleet: the sandbox's disks live there, so no
  # other host can take its snapshot, and another provider would not have them.
  defp describe(:snapshot_no_disk),
    do:
      {:service_unavailable, "host_disk_full",
       "The host this sandbox runs on has no disk for the snapshot right now; the server waited #{div(capacity_wait_ms(), 1000)} seconds while it freed room. The sandbox itself is unchanged. The host keeps freeing room by moving idle sandboxes to storage, so try once more in a few minutes."}

  # Never a sandbox without the snapshot's files: the create fails instead.
  defp describe({:snapshot_restore_failed, reason}),
    do:
      {:bad_gateway, "snapshot_restore_failed",
       "The sandbox could not be created from the snapshot (#{inspect(reason)}), so no sandbox was created from the template in its place. Retry; if it fails again, the snapshot may be lost: take a new one."}

  # Until its upload completes, a fresh snapshot lives only on the host
  # that saved it, so a full host is not a busy fleet.
  defp describe(:snapshot_host_busy),
    do:
      {:service_unavailable, "snapshot_host_busy",
       "The snapshot is only on the host that saved it until its upload to storage completes, usually within a few minutes, and that host has no room right now. Its status turns `ready` once any host can restore it: wait for that, then retry."}

  defp describe(:snapshot_memory_unsupported),
    do:
      {:unprocessable_entity, "snapshot_memory_unsupported",
       "The host this sandbox runs on cannot keep its memory in a snapshot (macOS hosts never do). Leave out `memory` to snapshot its disks."}

  defp describe(:snapshot_memory_unavailable),
    do:
      {:conflict, "snapshot_memory_unavailable",
       "The paused sandbox's memory cannot be kept: its host was updated since it paused, or it boots fresh on its next resume. Run a command in it, which resumes it, then snapshot it again."}

  defp describe(:persistent_unavailable),
    do:
      {:unprocessable_entity, "persistent_unavailable",
       "This server keeps no sandbox archives (`TUIST_SANDBOX_ARCHIVE_AFTER_HOURS` is unset), where persistent sandboxes sleep."}

  defp describe(:wake_requires_persistent),
    do:
      {:unprocessable_entity, "requires_persistent",
       "Only a persistent sandbox's port can wake it: create the sandbox with `persistent: true`."}

  defp describe(:cross_origin_requires_public),
    do:
      {:unprocessable_entity, "requires_public",
       "Only a public exposure serves other origins: pass `visibility: public` with `cross_origin: true`."}

  defp describe(:background_requires_persistent),
    do:
      {:unprocessable_entity, "requires_persistent",
       "Only a persistent sandbox runs background commands: create the sandbox with `persistent: true`, or start the command without `background`."}

  defp describe(:snapshots_unavailable),
    do:
      {:unprocessable_entity, "snapshots_unavailable",
       "This server keeps no sandbox archives (`TUIST_SANDBOX_ARCHIVE_AFTER_HOURS` is unset), where snapshots are stored."}

  defp describe(:simulator_not_found), do: {:not_found, "not_found", "Simulator not found."}

  defp describe(:simulator_resuming),
    do:
      {:conflict, "simulator_resuming",
       "The simulator was paused and is still being restored on a Mac, which can take about 2 minutes, or longer while every Mac is busy. Repeat the same call: each one waits up to 45 seconds for it. It keeps its apps, their data and its settings."}

  defp describe({:simulator_restore_failed, code}),
    do:
      {:bad_gateway, code,
       "The simulator could not be restored on a Mac. It stays paused with its apps, their data and its settings; try once more in a few minutes."}

  defp describe(:command_not_found), do: {:not_found, "not_found", "Command not found."}

  defp describe(:preview_not_found),
    do:
      {:not_found, "preview_not_found",
       "No Preview with that ID that you may read in a project of this account. `tuist share` creates one."}

  defp describe(:preview_not_runnable),
    do:
      {:unprocessable_entity, "preview_not_runnable",
       "The Preview has no build this simulator runs: an iOS simulator needs an app built with `xcodebuild -sdk iphonesimulator`, an Android emulator an x86_64 APK, shared with `tuist share`."}

  defp describe(:upload_not_found), do: {:not_found, "upload_not_found", "No upload with that ID."}

  defp describe(:invalid_path),
    do: {:bad_request, "invalid_path", "The path must be a non-empty UTF-8 string of at most 4096 bytes."}

  defp describe({:file_not_found, path}), do: {:not_found, "file_not_found", "No file at #{path} in the sandbox."}

  defp describe({:not_a_file, path}),
    do: {:bad_request, "not_a_file", "#{path} in the sandbox is a directory or another non-regular file."}

  defp describe(:file_too_large),
    do:
      {:request_entity_too_large, "file_too_large",
       "The file is larger than a write takes (50 MiB). Move larger files with `createSandboxUpload`."}

  # A 422, not a 502: Cloudflare replaces a 502's body, and the guest's
  # error is what the caller needs.
  defp describe({:file_transfer_failed, output}) do
    output = output |> String.trim() |> String.slice(-2000, 2000)

    {:unprocessable_entity, "file_transfer_failed",
     if(output == "",
       do: "The file transfer failed in the sandbox.",
       else: "The file transfer failed: #{output}"
     )}
  end

  defp describe(:not_simulator_app),
    do:
      {:unprocessable_entity, "not_simulator_app",
       "The app is not built for this simulator. An iOS simulator runs apps built with `-sdk iphonesimulator`, not device builds or .ipa files; an Android emulator runs APKs with x86_64 or no native code."}

  defp describe(:repository_not_connected),
    do:
      {:unprocessable_entity, "repository_not_connected",
       "No project of the account is connected to this github.com repository. Connect one of its projects to the repository first."}

  defp describe(:no_repository_setup),
    do:
      {:unprocessable_entity, "no_repository_setup",
       "Nothing prepares this repository's sandboxes on that platform: on macOS its tuist.toml at the root of the default branch names no [sandbox.macos] prebuild script (and no Claude Code environment has a macOS setup script), on Linux no Claude Code environment has a setup script, or Tuist cannot read it: a github.com repository must be connected to one of the account's projects, and a GitLab project (`<host>/<path>`) readable by the API token of the account's GitLab connection for that instance."}

  defp describe(:prebuild_in_progress),
    do:
      {:conflict, "prebuild_in_progress",
       "A prebuild of this repository is already running for that script and image. Follow it on the prebuilds list."}

  defp describe({:unserved_xcode_version, version}),
    do:
      {:bad_request, "invalid_request",
       "Xcode #{version} is not served. Choose one of: #{Enum.join(Xcode.versions(), ", ")}."}

  defp describe({:unserved_macos_version, xcode_version, os_version}),
    do:
      {:bad_request, "invalid_request",
       "#{if xcode_version, do: "Xcode #{xcode_version}", else: "The default Xcode"} is not served on #{os_version}. Served: #{served_pairs()}."}

  defp describe({:unserved_repository_toolchain, xcode_version, os_version}),
    do:
      {:bad_request, "invalid_request",
       "The repository's tuist.toml pins #{pinned(xcode_version, os_version)} for its Macs ([sandbox.macos] xcode and os), which is not served. Served: #{served_pairs()}. Change the pin, or pass `xcode_version` (and `os_version`) to boot another one, which has no ready snapshot until a prebuild of it runs."}

  defp describe(:guest_grant_exceeded),
    do:
      {:forbidden, "forbidden",
       "The sandbox was created with cache access this credential lacks, which its commands may hold. Only account administrators and callers with that access can run commands in it, use its devices, open its screen or ports, reach its files, or change or read what it reaches on the network."}

  # `forbidden`, as the other access refusals, so released clients that
  # decode the code as an enum read it.
  defp describe(:creator_only),
    do:
      {:forbidden, "forbidden",
       "The account limits sandboxes to their creator: only whoever created this sandbox can run commands in it, reach its files and ports, use its devices, or change or read what it reaches on the network. Members and administrators can still list, pause, resume and delete it."}

  defp describe(:integration_sandbox),
    do:
      {:forbidden, "forbidden",
       "The sandbox serves an agent environment, an Amp Orb or remote execution. Only account administrators can run commands in it, reach its files, or change or read what it reaches on the network."}

  # A simulator's Mac or an emulator's host is billed as its simulators, not
  # as a sandbox, so only the device and simulator tools reach inside it.
  defp describe(:simulator_host),
    do:
      {:forbidden, "forbidden",
       "The sandbox hosts cloud simulators or emulators: drive them with the simulator and device tools, and add another with `create_simulator`. Commands, files, ports, shells, snapshots and other devices need a sandbox of your own, and it isn't paused, archived or extended: it lives until its last simulator is deleted, for at most a day."}

  defp describe({:invalid_cwd, cwd}),
    do: {:bad_request, "invalid_cwd", "The working directory #{cwd} does not exist in the sandbox or is not a directory."}

  defp describe(:invalid_parameters),
    do:
      {:bad_request, "invalid_parameters",
       "Invalid identifier, pagination, filter, sorting or time range. Use an ordered range of at most 90 days ending no later than now."}

  defp describe(:image_not_runnable),
    do:
      {:unprocessable_entity, "image_not_runnable",
       "The template names no converted image of the account. Use the `sandbox_template` of one of its images whose state is converted; build it again once its conversion expired."}

  defp describe(:no_node), do: {:service_unavailable, "no_node", "No sandbox node with the template ready is connected."}

  defp describe(:sandbox_concurrency_limit),
    do:
      {:too_many_requests, "account_limit",
       "The account is using all of its Linux sandbox CPU or memory. Creates and resumes wait up to #{div(capacity_wait_ms(), 1000)} seconds for room before this answer unless `wait_for_capacity` is false, so retrying right away only repeats that wait: pause or delete a Linux sandbox the account no longer needs first; paused and archived sandboxes don't count. To raise the limit, write to contact@tuist.dev. Macs have a limit of their own."}

  defp describe(:sandbox_macos_concurrency_limit),
    do:
      {:too_many_requests, "account_limit",
       "The account is running all the Macs its macOS sandbox limit allows. Creates and resumes wait up to #{div(capacity_wait_ms(), 1000)} seconds for one to stop before this answer unless `wait_for_capacity` is false, so retrying right away only repeats that wait: pause or delete a Mac the account no longer needs first; paused and archived Macs don't count. A paid plan raises the limit, and so does writing to contact@tuist.dev. Linux sandboxes have a limit of their own."}

  # A simulator create at the limit doesn't wait: only a delete frees one
  # (`Simulators.create/3`).
  defp describe({:simulator_limit, limit}) do
    simulators = if limit == 1, do: "1 iOS simulator", else: "#{limit} iOS simulators"

    {:too_many_requests, "simulator_limit",
     "The account is running the #{simulators} its simulator limit allows. Delete a simulator the account no longer needs, then create again; retrying does not help until one is deleted, and simulators idle for #{div(Simulators.idle_seconds(), 60)} minutes are deleted on their own. A paid plan raises the limit, which then grows with use, and so does writing to contact@tuist.dev. Simulators have a limit of their own and do not use the account's macOS sandbox limit."}
  end

  defp describe(:sandbox_member_concurrency_limit),
    do:
      {:too_many_requests, "member_limit",
       "You are running as many sandboxes as an account admin allows each member. Pause or delete a sandbox you no longer need, or ask an account admin to raise the per-member limit; retrying does not help until then."}

  defp describe({:platform_not_enabled, platform}) do
    name =
      case platform do
        :darwin -> "macOS sandboxes are"
        :apple_silicon_linux -> "Linux sandboxes on Apple Silicon are"
        :android -> "Android emulators are"
        :ios -> "iOS simulators are"
        _ -> "Linux sandboxes are"
      end

    {:forbidden, "platform_not_enabled",
     "#{name} not enabled for this account yet. Retrying does not help; request access at contact@tuist.dev."}
  end

  defp describe(:template_reserved),
    do:
      {:bad_request, "invalid_parameters",
       "The android template runs only cloud Android emulators: create one with `create_simulator` and `platform: android`."}

  defp describe(:allowance_exhausted),
    do:
      {:forbidden, "allowance_exhausted",
       "The account has used this month's free runner minutes, which sandboxes and simulators share, and has no paid plan to bill more on. Retrying does not help until next month; an account admin can upgrade the plan to keep creating and resuming sandboxes and simulators. Paused sandboxes keep their files, and paused simulators their apps and data."}

  defp describe({:rate_limited, seconds}),
    do:
      {:too_many_requests, "rate_limited",
       "The account created too many sandboxes in the last minute. Wait #{seconds} seconds before creating another, and reuse a sandbox instead of creating one per command."}

  defp describe({:egress_change_limit, seconds}),
    do:
      {:too_many_requests, "rate_limited",
       "The account changed its egress policies or its sandboxes' egress too often. Nothing changed. Wait #{seconds} seconds before changing them again."}

  defp describe(:sandbox_account_busy),
    do:
      {:conflict, "account_busy",
       "Another request was changing this account's sandboxes and held them for several seconds. Retry in a few seconds."}

  defp describe(:busy), do: {:conflict, "sandbox_busy", "An agent turn or another command is running in the sandbox."}

  defp describe(:invalid_command),
    do:
      {:bad_request, "invalid_command",
       "Invalid command: it needs a non-empty command, string arguments, environment names of letters, digits and underscores, and stdin data of at most 256 KiB in base64."}

  defp describe(:stdin_not_attached),
    do: {:conflict, "stdin_not_attached", "The command was not started with stdin attached."}

  defp describe(:stdin_closed), do: {:conflict, "stdin_closed", "The command's stdin is closed."}

  defp describe(:no_lifetime),
    do:
      {:conflict, "no_lifetime",
       "The sandbox has no lifetime to extend: it is persistent, it belongs to an integration, such as an Amp Orb or a Claude session, which ends it, or it was created before sandboxes had lifetimes."}

  defp describe(:stdin_offset_mismatch),
    do:
      {:conflict, "stdin_offset_mismatch",
       "The write does not continue the command's stdin: its offset is not the number of bytes stdin holds."}

  defp describe(:locked), do: {:conflict, "locked", "Another operation on the sandbox is in progress."}

  defp describe(:command_id_taken),
    do: {:conflict, "command_id_taken", "Another command already uses this id. Choose a new id for a new command."}

  # The fleet, not the account, is full. A create has already waited for room
  # (`capacity_wait_ms/0`), so a retry in a loop only adds load.
  defp describe(:no_capacity),
    do:
      {:service_unavailable, "fleet_busy",
       "Every sandbox host is busy right now; unless `wait_for_capacity` was false, the server already waited #{div(capacity_wait_ms(), 1000)} seconds for one to free up. Macs are shared with CI jobs, which take priority and usually free up within minutes. Do not retry in a loop: tell the user the hosts are busy and try once more in about #{div(@waited_retry_after_seconds, 60)} minutes. The default shape fits more hosts. `tuist sandbox create --wait-timeout 5m` waits for a host for up to 5 minutes instead."}

  # A paused macOS sandbox resumes warm only on the Mac that holds it, which
  # it shares with CI. A refused resume also moves it to storage, so a later
  # resume can cold-boot it on another Mac.
  defp describe({:host_busy, :ci}),
    do:
      {:service_unavailable, "host_busy_ci",
       "The Mac this sandbox runs on is busy with CI jobs, which take priority. The sandbox resumes when a CI job finishes there, or on another Mac once it has moved there; a move keeps its files but not its running processes."}

  defp describe({:host_busy, :full}),
    do:
      {:service_unavailable, "host_busy_full",
       "The Mac this sandbox runs on has no CPU, memory or VM slot free; CI jobs and other sandboxes are using them. The sandbox resumes when one frees up there, or on another Mac once it has moved there; a move keeps its files but not its running processes."}

  defp describe({:host_busy, :no_grant}),
    do:
      {:service_unavailable, "host_busy_no_grant",
       "The Mac this sandbox runs on is waiting for the CI scheduler to confirm it has room for sandboxes."}

  defp describe({:host_busy, :not_connected}),
    do: {:service_unavailable, "host_not_connected", "The Mac this sandbox runs on is not connected."}

  # An archive made on an earlier image restores only once a Mac pulls that
  # image, which can be a whole image of 60 to 170 GB when the base changed
  # since (the move into Xcode bundles, 2026-12-02).
  defp describe({:host_busy, :archived_image_room}),
    do:
      {:service_unavailable, "archived_image_no_room",
       "The sandbox is archived on an earlier macOS image, which a Mac has to download before the sandbox can resume, and no Mac has the disk room for it right now. The sandbox and its files stay archived. Try again later; this is not fixed by retrying in a loop."}

  # The Mac pulls the image in the background, apart from the resume, which
  # it refuses until the pull is done (tart-kubelet's `PrepareRestore`).
  defp describe({:host_busy, :archived_image_pulling}),
    do:
      {:service_unavailable, "archived_image_downloading",
       "The sandbox is archived on an earlier macOS image, which a Mac is downloading before the sandbox can resume; that takes 10 to 60 minutes. The sandbox and its files stay archived. Resume it again in about 10 minutes; do not retry in a loop."}

  # The restore failed on a Mac moments ago (`Sandboxes.restore/1` holds
  # the next one for 10 minutes), so another right away would most likely
  # fail the same way while holding another Mac.
  defp describe({:host_busy, :archive_restore_failed}),
    do:
      {:service_unavailable, "archive_restore_failed",
       "The sandbox's last restore from its archive failed on a Mac. The sandbox and its files stay archived. Resume it again in about 10 minutes; do not retry in a loop."}

  defp describe({:host_busy, :replaced}),
    do:
      {:service_unavailable, "host_replaced",
       "The Mac this sandbox ran on was replaced, so the sandbox can't resume. Create a new sandbox."}

  defp describe(:archive_store_unavailable),
    do:
      {:service_unavailable, "archive_unavailable",
       "The storage that holds this sandbox's archive is not configured on this server, so the archive can't be reached."}

  defp describe(:server_draining),
    do:
      {:service_unavailable, "server_draining",
       "The server that took the request is restarting while the sandbox's node made room for it. The sandbox stays paused; retry, and another server resumes it."}

  defp describe(:not_connected), do: {:service_unavailable, "node_not_connected", "The sandbox's node is not connected."}

  defp describe(:node_disconnected),
    do: {:service_unavailable, "node_disconnected", "The sandbox's node disconnected during the operation."}

  defp describe(:timeout), do: {:gateway_timeout, "node_timeout", "The sandbox's node did not answer in time."}

  defp describe(:snapshot_not_saved),
    do: {:service_unavailable, "snapshot_not_saved", "The Orb paused, but its project snapshot could not be saved."}

  defp describe(:devices_unsupported),
    do:
      {:bad_request, "devices_unsupported",
       "This sandbox or device does not support that: macOS sandboxes run iOS simulators, and Android emulators run through `create_simulator` with `platform: android`, which has no recording or crash list (its crashes are in the app's log)."}

  defp describe(:ports_unsupported),
    do:
      {:bad_request, "ports_unsupported",
       "This sandbox cannot forward ports: its host or node has port forwarding off, or it is a reverse forward, which only macOS sandboxes support."}

  defp describe(:invalid_port), do: {:bad_request, "invalid_port", "The port must be between 1 and 65535."}

  defp describe(:ports_unavailable),
    do: {:service_unavailable, "ports_unavailable", "HTTPS sandbox URLs are not configured on this server."}

  defp describe(:forbidden), do: {:forbidden, "forbidden", "You do not have access to this sandbox."}

  defp describe(:connection_gone),
    do:
      {:not_found, "connection_gone",
       "The connection is gone: a reverse forward's connection was already claimed or waited too long, or the forwarded connection to resume ended."}

  defp describe({:device_not_booted, nil}),
    do:
      {:conflict, "device_not_booted",
       "No device is booted in the sandbox. Boot one with `boot_sandbox_device` (`list_sandbox_devices` lists them), or capture the whole screen with `target: screen`."}

  defp describe({:device_not_booted, device}),
    do:
      {:conflict, "device_not_booted",
       "The device #{device} is not booted in the sandbox. Boot it with `boot_sandbox_device`; `list_sandbox_devices` lists the devices and their states."}

  defp describe({:device_not_found, device}),
    do:
      {:not_found, "device_not_found",
       "The sandbox has no available device named #{device}. Pass a name or ID that `list_sandbox_devices` returns."}

  defp describe({:device_not_deletable, device}),
    do:
      {:conflict, "device_not_deletable",
       "The device #{device} came with the sandbox's image, not from `create_sandbox_device`. Only devices `create_sandbox_device` made are deleted."}

  defp describe(:app_not_found),
    do:
      {:not_found, "app_not_found",
       "The app is not installed on the device, `app_path` is not an .app in the sandbox, or the installed archive holds no .app. Build it there, for example with `tuist sandbox exec`, and pass the built .app's path as `app_path`, or install it on a simulator first."}

  defp describe({:app_not_found, app_id}),
    do:
      {:not_found, "app_not_found",
       "No app with the bundle ID #{app_id} is installed on the device. `list_simulator_apps` lists the installed apps' bundle IDs; install the app with `install_simulator_app` first."}

  defp describe(:network_unavailable),
    do:
      {:conflict, "network_unavailable",
       "This simulator records no network requests: capture runs on iOS simulators created on a host that has it, and not yet on Android emulators. Create a new iOS simulator once its host is replaced."}

  defp describe(:request_not_found),
    do:
      {:not_found, "request_not_found",
       "The simulator recorded no request with that `id`, or its capture was cleared since. List its requests first."}

  defp describe(:view_unavailable),
    do:
      {:conflict, "view_unavailable",
       "The simulator's host predates live views. Create a new simulator once its host is replaced; its device actions still work."}

  defp describe(:desktop_view_unavailable),
    do:
      {:conflict, "desktop_view_unavailable",
       "The sandbox's image predates live views of the screen. Sandboxes created from a newer image have them; `get_sandbox_screenshot` with `target: screen` works meanwhile."}

  defp describe(:desktop_view_unsupported),
    do:
      {:unprocessable_entity, "desktop_view_unsupported",
       "Only macOS sandboxes show their screen live, and the feature is not enabled for this account yet."}

  defp describe(:input_unavailable),
    do:
      {:conflict, "input_unavailable",
       "This sandbox's image predates simulator input, or, with `session`, predates input on a session's devices. Create a new macOS sandbox, whose image includes it, or drive the Mac's own devices without `session`."}

  defp describe(:element_not_found),
    do:
      {:not_found, "element_not_found",
       "No element with that accessibility `id` or `label` appeared within 5 seconds. Read the screen with `get_sandbox_device_ui` and tap by an `id` or `label` it lists, or by `x` and `y`."}

  defp describe({:element_not_found, message, _matches}),
    do:
      {:not_found, "element_not_found",
       message <>
         " Act on what the screen offers: `get_sandbox_device_ui` with `short: true` lists it, or pass `then_describe: true` with your inputs."}

  defp describe({:element_ambiguous, message, matches}),
    do:
      {:conflict, "element_ambiguous",
       "#{message} Matches: #{element_list(matches)} Nothing was sent. Act on one by its `id`, or by `x` and `y`."}

  defp describe({:element_disabled, message, matches}),
    do:
      {:conflict, "element_disabled",
       "#{message} It is #{element_list(matches)} Nothing was sent. Fill in what it waits for, or pass a longer `wait_seconds`."}

  defp describe({:element_covered, message, matches}),
    do:
      {:conflict, "element_covered",
       "#{message} It is #{element_list(matches)} Nothing was sent. Dismiss what covers it (the keyboard goes with a tap outside it or Return), or act on what the screen offers."}

  defp describe({:not_a_field, message, _matches}),
    do: {:bad_request, "not_a_field", message <> " Nothing was sent. `fill` takes a text field."}

  defp describe(:not_recording),
    do:
      {:conflict, "not_recording",
       "The simulator is not recording. Start a recording first; it stops by itself after 5 minutes and is kept until you stop it, or until the next recording starts."}

  defp describe(:crash_not_found),
    do:
      {:not_found, "crash_not_found",
       "The simulator has no crash report with that name. List its reports first; a report appears about 15 seconds after the crash."}

  defp describe({:invalid_input, message}), do: {:bad_request, "invalid_input", message}

  # A 422, not a 502, like `file_transfer_failed`: Cloudflare replaced a 502's
  # body with `error code: 502`, so callers never saw what simctl or the
  # simulator's helper said.
  defp describe({:simulator_failed, output}) do
    output = output |> String.trim() |> String.slice(-4000, 4000)

    {:unprocessable_entity, "simulator_failed", if(output == "", do: "simctl failed.", else: "simctl failed: #{output}")}
  end

  defp describe(%Ecto.Changeset{} = changeset), do: {:bad_request, "invalid_request", changeset_message(changeset)}

  # The node refuses to pause or snapshot a VM while it serves work it tracks:
  # a worker, an exec, or an open port connection (a forward, or a browser on
  # an exposed port), and on macOS also while the guest reports a foreground
  # exec. That is the sandbox being busy, not a node failure, so it answers
  # 409: a 502's body is replaced by Cloudflare's `error code: 502`, which
  # left callers with no reason at all.
  defp describe(reason) when reason in ["sandbox has active work", "sandbox has active guest work"],
    do:
      {:conflict, "sandbox_busy",
       "The sandbox has an open port connection, a running exec or a worker, and is paused only once they end. Close port forwards and browser tabs on its exposed ports (revoking a port closes them), then retry."}

  defp describe("sandbox has a worker or exec running" <> _),
    do:
      {:conflict, "sandbox_busy",
       "The sandbox has a running exec or a worker, and is paused only once they end. Retry after they finish."}

  defp describe(:egress_linux_only),
    do: {:unprocessable_entity, "egress_linux_only", "Only Linux sandboxes take an egress policy for now."}

  defp describe(:egress_change_unsupported),
    do:
      {:service_unavailable, "node_rejected",
       "The sandbox's host predates egress policy changes. Pause and archive the sandbox, change its policy, and resume it on an up-to-date host."}

  defp describe(:node_unavailable),
    do: {:service_unavailable, "node_unavailable", "The sandbox's host is not connected. Retry in a few minutes."}

  defp describe({:egress_change_failed, reason}),
    do:
      {:service_unavailable, "egress_change_failed",
       "The sandbox's host could not apply the policy (#{if is_binary(reason), do: reason, else: inspect(reason)}). The sandbox keeps its previous policy."}

  # Only while a node's daemon is rolled back below egress support.
  defp describe(:egress_unsupported),
    do:
      {:service_unavailable, "node_rejected",
       "The sandbox's host no longer enforces its egress policy, so it is not resumed there. Retry in a few minutes."}

  defp describe(reason) when is_binary(reason),
    do: {:bad_gateway, "node_rejected", "The sandbox node rejected the operation: #{reason}"}

  defp describe(reason), do: {:internal_server_error, "internal_error", "Sandbox operation failed: #{inspect(reason)}"}

  @doc "Every code `error/1` answers, for the API and MCP schemas."
  def error_codes,
    do:
      ~w(invalid_state name_taken not_found forbidden invalid_cwd invalid_parameters no_node account_limit egress_policy_limit member_limit platform_not_enabled allowance_exhausted rate_limited account_busy sandbox_busy invalid_command stdin_not_attached stdin_closed stdin_offset_mismatch locked no_lifetime command_id_taken fleet_busy simulator_limit simulator_resuming host_busy_ci host_busy_full host_busy_no_grant host_not_connected host_replaced archived_image_no_room archived_image_downloading archive_restore_failed archive_unavailable node_not_connected server_draining node_disconnected node_timeout snapshot_not_saved devices_unsupported ports_unsupported ports_unavailable invalid_port connection_gone device_not_booted device_not_found app_not_found input_unavailable view_unavailable desktop_view_unavailable desktop_view_unsupported element_not_found element_ambiguous element_disabled element_covered not_a_field device_not_deletable invalid_input simulator_failed preview_not_found preview_not_runnable upload_not_found invalid_path file_not_found not_a_file file_too_large file_transfer_failed not_simulator_app repository_not_connected no_repository_setup prebuild_in_progress snapshot_not_ready snapshot_limit snapshot_not_supported snapshots_unavailable persistent_unavailable host_disk_full snapshot_restore_failed snapshot_host_busy invalid_request node_rejected internal_error requires_persistent network_unavailable request_not_found)

  # `wait_for_capacity: false` answers a refusal at once, for callers with
  # somewhere else to go, such as a router that falls back to another
  # provider (ComputeSDK). MCP tools don't offer it: agents loop on refusals.
  defp capacity_wait_ms(%{"wait_for_capacity" => false}), do: 0
  defp capacity_wait_ms(_params), do: capacity_wait_ms()

  defp capacity_wait_ms,
    do: :tuist |> Application.get_env(__MODULE__, []) |> Keyword.get(:capacity_wait_ms, @capacity_wait_ms)

  # Reads the refusals of the current minute without counting this create
  # (an increment of 0 reads the window on both backends).
  defp limit_refused_creates(account) do
    # Deny at the limit itself: this create would be the next refusal.
    case refused_creates_hit(account, 0, @refused_creates_per_minute - 1) do
      {:deny, retry_after_ms} -> {:error, {:rate_limited, max(1, div(retry_after_ms + 999, 1000))}}
      _allowed -> :ok
    end
  end

  defp count_refused_create({:error, reason} = result, account) when reason in @refused_create_reasons do
    _ = refused_creates_hit(account, 1, @refused_creates_per_minute)
    result
  end

  defp count_refused_create(result, _account), do: result

  defp refused_creates_hit(account, increment, limit) do
    RateLimit.hit("sandboxes:create:refused:account:#{account.id}",
      limit: limit,
      window: to_timeout(minute: 1),
      increment: increment,
      failure_policy: :local
    )
  end

  # vCPUs to millicores; anything else reaches the changeset as is, which
  # refuses it.
  defp put_guarantee(attrs, nil), do: attrs
  defp put_guarantee(attrs, vcpus) when is_number(vcpus), do: Map.put(attrs, :guaranteed_cpu_milli, round(vcpus * 1000))
  defp put_guarantee(attrs, vcpus), do: Map.put(attrs, :guaranteed_cpu_milli, vcpus)

  @doc """
  The public fields of a sandbox, with the status the dashboard shows.
  """
  def sandbox(%Sandbox{} = sandbox) do
    sandbox
    |> Map.take([
      :id,
      :state,
      :platform,
      :resident,
      :template,
      :template_tag,
      :vcpus,
      :memory_mb,
      :workspace_gb,
      :node_name,
      :hostname,
      :agent_environment_id,
      :anthropic_session_id,
      :amp_orb_id,
      :residency_work_id,
      :last_active_at,
      :paused_at,
      :archived_at,
      :archive_bytes,
      :lifetime_seconds,
      :expires_at,
      :persistent,
      :retention_days,
      :name,
      :error_message,
      :inserted_at,
      :updated_at
    ])
    |> Map.put(:status, status(sandbox))
    |> Map.put(:labels, sandbox.labels || %{})
    |> Map.put(:egress, sandbox.egress)
    |> Map.put(:egress_policy_id, sandbox.egress_policy_id)
    |> Map.put(:guaranteed_vcpus, Sandbox.vcpus(Sandbox.guaranteed_cpu_milli(sandbox)))
  end

  # With whether `viewer` created it, so a client can tell its caller's own
  # sandbox from a teammate's of the same name before trusting it.
  defp sandbox(%Sandbox{} = sandbox, viewer),
    do: sandbox |> sandbox() |> Map.put(:created_by_me, Sandboxes.created_by?(viewer, sandbox))

  defp status(%Sandbox{state: :running, residency_work_id: work}) when is_binary(work), do: "active"
  defp status(%Sandbox{state: :running}), do: "idle"
  defp status(%Sandbox{state: :creating}), do: "starting"
  defp status(%Sandbox{state: :error}), do: "failed"
  defp status(%Sandbox{state: state}), do: Atom.to_string(state)

  defp transition(account, params, fun) do
    with {:ok, found} <- find(account, params),
         :ok <- not_simulator_host(found),
         {:ok, updated} <- fun.(found) do
      {:ok, sandbox(updated)}
    end
  end

  # A simulator host runs until its last simulator goes and lives at most a
  # day: paused, archived or extended, its simulators would keep billing
  # while unusable, or outlive what billing reads. Deleting it is allowed.
  defp not_simulator_host(%Sandbox{simulator_host: true}), do: {:error, :simulator_host}
  defp not_simulator_host(_sandbox), do: :ok

  defp resume_and_keep(sandbox) do
    with {:ok, resumed} <- Sandboxes.resume(sandbox), do: {:ok, kept(resumed)}
  end

  # A macOS sandbox started here is about to run the caller's commands, so
  # it takes their session lease. A running VM needs no grant for it; the
  # sandbox is still returned when the lease is refused, such as when its
  # host was replaced, and the next command tries again.
  defp kept(sandbox) do
    case Commands.keep(sandbox) do
      {:ok, kept} -> kept
      {:error, _reason} -> sandbox
    end
  end

  # The repository's committed setup runs before the Mac's first command
  # (`RepositoryBoot`), which waits for it. The create succeeds without it:
  # the commands then run on a bare Mac.
  defp snapshot_platform(platform) when platform in [nil, "darwin", "macos"], do: :darwin
  defp snapshot_platform("linux"), do: :linux
  defp snapshot_platform(_other), do: :invalid

  # The dashboard's Rebuild names the template of the build it repeats.
  defp snapshot_xcode(%{"xcode_version" => version}) when is_binary(version), do: version

  defp snapshot_xcode(%{"template" => template}) when template not in [nil, "", "macos"], do: Xcode.version(template)

  defp snapshot_xcode(_params), do: nil

  defp pinned(nil, os_version), do: "the default Xcode on #{os_version}"
  defp pinned(xcode_version, nil), do: "Xcode #{xcode_version}"
  defp pinned(xcode_version, os_version), do: "Xcode #{xcode_version} on #{os_version}"

  defp served_pairs do
    case Xcode.os_versions() do
      [] -> "one Xcode on one macOS, so leave `os_version` out"
      releases -> Enum.map_join(releases, "; ", &"#{&1.os_version} with Xcode #{Enum.join(&1.xcode_versions, ", ")}")
    end
  end

  # A repository's Mac boots as `{:repository_mac, created_by}`, whose grant
  # its guest then holds; any other sandbox holds what its creator's commands get.
  defp boot_subject(%{"repository" => repository}, created_by) when is_binary(repository),
    do: {:repository_mac, created_by}

  defp boot_subject(_params, created_by), do: created_by

  # A snapshot only its busy host holds, before its archive is uploaded,
  # boots the template instead, which then sets the repository up as if no
  # snapshot were ready (`RepositoryBoot`). On 2026-12-13 such a Mac came up
  # with neither the snapshot nor a clone, and its first sync sent the whole
  # checkout.
  defp booted_source(%{snapshot: %DiskSnapshot{id: id}} = source, %Sandbox{booted_disk_snapshot_id: booted})
       when booted != id, do: %{source | snapshot: nil}

  defp booted_source(source, _created), do: source

  # Each start is a round trip into the guest (1.5 to 2 s on a freshly
  # claimed Mac, 2026-12-11), so they run side by side rather than one after
  # the other. A Linux sandbox's prebuild already holds its checkout.
  defp set_up_mac(%{} = source, account, %Sandbox{platform: :darwin} = created, held, created_by) do
    setup_source = booted_source(source, created)
    setup = Task.async(fn -> start_repository_setup(account, held, setup_source, created_by) end)
    boot_device_in_background(held, created_by)
    Task.await(setup, :infinity)
  end

  defp set_up_mac(_source, _account, _created, _held, _created_by), do: :ok

  # A Linux sandbox for a `repository` boots from the repository's
  # `[sandbox.linux]` prebuild, the one its Amp Orbs boot from, with the
  # checkout where that prebuild cloned it (`ClaudeCodeSnapshots.orb_checkout/0`).
  # Only a ready prebuild in the caller's template and workspace size counts,
  # and only then does the sandbox record the repository: without one it
  # boots bare and a prebuild is requested for the next sandbox.
  defp repository_source(account, repository, attrs) do
    if Map.get(Sandboxes.platform_defaults(attrs), :platform) in [:darwin, "darwin"] do
      ClaudeCodeSnapshots.mac_source(account, repository, attrs)
    else
      linux_source(account, repository, attrs)
    end
  end

  defp linux_source(account, repository, attrs) when is_binary(repository) do
    with {:ok, %{} = source} <- ClaudeCodeSnapshots.orb_source(account, repository) do
      # Missing or past its projects' schedule, the prebuild is built again.
      :ok = ClaudeCodeSnapshots.request_orb_build(source)

      wanted_template = attrs[:template]
      wanted_workspace_gb = attrs[:workspace_gb]

      case source.snapshot do
        %DiskSnapshot{template: template, workspace_gb: workspace_gb}
        when wanted_template in [nil, template] and wanted_workspace_gb in [nil, workspace_gb] ->
          {:ok, Map.merge(source, %{platform: :linux, template: template, workspace_gb: workspace_gb})}

        _none ->
          {:ok, nil}
      end
    end
  end

  defp linux_source(_account, _repository, _attrs), do: {:ok, nil}

  defp request_build(%{platform: :linux}), do: :ok
  defp request_build(source), do: ClaudeCodeSnapshots.request_mac_build(source)

  # A Linux sandbox that fell back to the template has no checkout, so it
  # does not claim the repository.
  defp record_linux_boot(
         %{platform: :linux, snapshot: %DiskSnapshot{id: id}},
         %Sandbox{booted_disk_snapshot_id: booted} = sandbox
       )
       when booted != id do
    sandbox |> Ecto.Changeset.change(repository: nil) |> Repo.update!()
  end

  defp record_linux_boot(_source, sandbox), do: sandbox

  defp start_repository_setup(account, sandbox, source, created_by) do
    case RepositoryBoot.start(account, sandbox, source, created_by) do
      {:error, reason} ->
        Logger.warning("sandboxes: repository setup not started", sandbox_id: sandbox.id, reason: inspect(reason))

      _started ->
        :ok
    end
  end

  # A repository's Mac is a session's build machine, which tests on a
  # simulator next: it boots one once the session's first commands, such as
  # its sync, are done, after starting the compilation cache proxy as its
  # creator. The create succeeds
  # without it.
  defp boot_device_in_background(sandbox, created_by) do
    case Devices.boot_in_background(sandbox, created_by) do
      {:ok, _command} ->
        :ok

      {:error, reason} ->
        Logger.warning("sandboxes: background simulator boot not started",
          sandbox_id: sandbox.id,
          reason: inspect(reason)
        )
    end
  end

  defp finish_run(sandbox, id, wait) do
    with {:ok, waited} <- read_sizes(sandbox, id, wait),
         {:ok, ended} <-
           if(waited.status == "running", do: cancel_and_read(sandbox, id), else: {:ok, waited}),
         {:ok, out} <-
           Commands.read(sandbox, id,
             stdout_offset: tail_offset(ended.stdout_size),
             stderr_offset: tail_offset(ended.stderr_size),
             max_bytes: @run_output_bytes
           ) do
      {:ok,
       %{
         id: id,
         status: out.status,
         exit_code: out.exit_code,
         stdout: tail(out.stdout, ended.stdout_size),
         stderr: tail(out.stderr, ended.stderr_size),
         stdout_truncated: ended.stdout_size > @run_output_bytes,
         stderr_truncated: ended.stderr_size > @run_output_bytes,
         # A command that ended on its own while being cancelled did not time out.
         timed_out: out.status == "cancelled"
       }}
    end
  end

  defp tail_offset(size), do: max(size - @run_output_bytes, 0)

  # A tail that starts inside a multi-byte character reads it as up to three
  # replacement characters; they are not the command's output.
  defp tail(text, size) when size > @run_output_bytes, do: String.replace(text, ~r/\A\x{FFFD}{1,3}/u, "")
  defp tail(text, _size), do: text

  defp command_params(params, timeout_ms, started_by) do
    %{
      command: params["command"],
      args: params["args"],
      env: params["env"],
      cwd: params["cwd"],
      id: params["command_id"],
      background: params["background"]
    }
    |> Map.put(:timeout_ms, timeout_ms)
    |> Map.reject(fn {_key, value} -> is_nil(value) end)
    |> Map.put(:started_by, started_by)
  end

  defp read_sizes(sandbox, id, wait_seconds),
    do: Commands.read(sandbox, id, wait_seconds: wait_seconds, stdout_offset: @past_end, stderr_offset: @past_end)

  defp cancel_and_read(sandbox, id) do
    with {:ok, _command} <- Commands.cancel(sandbox, id), do: read_sizes(sandbox, id, 0)
  end

  # The sandbox was found, so a missing one is the command.
  defp command_result({:ok, command}, fun), do: {:ok, fun.(command)}
  defp command_result({:error, :not_found}, _fun), do: {:error, :command_not_found}
  defp command_result(error, _fun), do: error

  # A device action on a cloud simulator's `session` keeps the simulator.
  defp simulator_screenshot(simulator) do
    with {:ok, shot} <- Simulators.screenshot(simulator),
         do: {:ok, Map.merge(shot, %{target: "device", device: simulator.device_id})}
  end

  defp find(account, params) do
    with {:ok, id} <- uuid(params["sandbox_id"]),
         {:ok, found} <- Sandboxes.get_sandbox(account, id) do
      Simulators.touch(found, params["session"])
      {:ok, found}
    end
  end

  @doc """
  Logs who took a successful prebuild or simulator action
  (`Sandboxes.log_account_action/4`), for the API and the MCP tools alike, and
  returns `result`. Other actions and errors are left alone.
  """
  def audit({:ok, data} = result, action, account, subject, bearer)
      when action in [:create_prebuild, :create_simulator, :delete_simulator] do
    Sandboxes.log_account_action(account.id, audit_kind(action, data), subject, bearer)
    result
  end

  def audit(result, _action, _account, _subject, _bearer), do: result

  @doc """
  Records a cloud simulator action on its timeline
  (`Simulators.record_activity/3`) by `subject` from `source` (`:api`, `:cli`,
  `:mcp` or `:dashboard`), and returns `result`. The simulator is the one `params` names,
  the one a create answered, or, for a device tool, the simulator its
  `session` names on its `sandbox_id`. Reads (the accessibility tree, logs,
  crashes, the clipboard, apps, settings) are left out, and so are failures
  before the simulator was found.
  """
  def record_activity(result, action, account, params, subject, source) do
    with {name, details} <- activity(action, params, result),
         %Simulator{} = simulator <- activity_simulator(action, account, params, result) do
      Simulators.record_activity(simulator, name,
        source: source,
        user_id: creator_user_id(subject),
        account_token_id: creator_token_id(subject),
        details: details,
        error_code:
          case result do
            {:error, reason} -> error(reason).code
            _ -> nil
          end
      )
    end

    result
  end

  defp activity_simulator(:create_simulator, account, _params, {:ok, %{id: id}}), do: simulator_or_nil(account, id)
  defp activity_simulator(:create_simulator, _account, _params, _result), do: nil

  defp activity_simulator({:simulator, _action}, account, params, _result),
    do: simulator_or_nil(account, params["simulator_id"])

  defp activity_simulator(action, account, %{"session" => session, "sandbox_id" => sandbox_id}, _result)
       when action in [:launch_app, :open_url, :device_input, :screenshot] do
    with {:ok, simulator} <- Simulators.get(account, session),
         true <- simulator.sandbox_id == sandbox_id do
      simulator
    else
      _ -> nil
    end
  end

  defp activity_simulator(_action, _account, _params, _result), do: nil

  defp simulator_or_nil(account, id) do
    case Simulators.get(account, id) do
      {:ok, simulator} -> simulator
      _ -> nil
    end
  end

  # What the timeline shows of an action: its name and details, never typed
  # text, clipboard contents or a URL's path and query.
  defp activity(:create_simulator, _params, {:ok, created}),
    do: {"created", %{device_type: created.device_type, platform: created.platform}}

  defp activity({:simulator, action}, params, result), do: activity(action, params, result)
  defp activity(:view, _params, _result), do: {"viewed", %{}}

  defp activity(:install, params, result) do
    {"installed",
     compact(%{
       app_id: ok_value(result, :app_id),
       preview_id: params["preview_id"],
       launched: params["launch"] == true
     })}
  end

  defp activity(:launch_app, params, result),
    do: {"launched", compact(%{app_id: ok_value(result, :app_id) || params["app_id"]})}

  defp activity(:open_url, %{"url" => url}, _result) when is_binary(url), do: {"opened_url", %{url: url_origin(url)}}
  defp activity(:device_input, %{"input" => input} = params, _result), do: input_activity(input, params)
  defp activity(:screenshot, %{"target" => "screen"}, _result), do: nil
  defp activity(:screenshot, _params, _result), do: {"screenshot", %{}}
  defp activity(:record_start, _params, _result), do: {"recording_started", %{}}
  defp activity(:record_stop, _params, _result), do: {"recording_stopped", %{}}
  defp activity(:set_location, _params, _result), do: {"location", %{}}
  defp activity(:push, params, _result), do: {"push", compact(%{app_id: params["app_id"]})}

  defp activity(:settings, params, _result) do
    case Map.take(params, ~w(appearance increase_contrast content_size)) do
      changed when map_size(changed) == 0 -> nil
      changed -> {"settings", changed}
    end
  end

  defp activity(:status_bar, _params, _result), do: {"status_bar", %{}}

  defp activity(:network_settings, params, _result),
    do:
      {"network",
       params
       |> Map.take(["paused", "headers_and_bodies"])
       |> Map.new(fn {key, value} -> {String.to_existing_atom(key), value in [true, "true"]} end)}

  defp activity(:network_clear, _params, _result), do: {"network_cleared", %{}}
  defp activity(:set_clipboard, _params, _result), do: {"clipboard", %{}}

  defp activity(:privacy, params, _result),
    do: {"privacy", compact(%{action: params["action"], service: params["service"], app_id: params["app_id"]})}

  defp activity(_action, _params, _result), do: nil

  # A tap or fill names its element, or its point; text stays out.
  defp input_activity(input, params) when input in ~w(tap fill),
    do: {input, compact(%{label: params["label"], id: params["id"], x: point(params["x"]), y: point(params["y"])})}

  defp input_activity("swipe", params),
    do:
      {"swipe",
       compact(%{
         x: point(params["x"]),
         y: point(params["y"]),
         end_x: point(params["end_x"]),
         end_y: point(params["end_y"])
       })}

  defp input_activity("type", _params), do: {"type", %{}}
  defp input_activity("key", params), do: {"key", compact(%{key: params["key"]})}
  defp input_activity("button", params), do: {"button", compact(%{button: params["button"]})}
  defp input_activity("pinch", params), do: {"pinch", compact(%{scale: params["scale"]})}
  defp input_activity("rotate", params), do: {"rotate", compact(%{direction: params["direction"]})}
  defp input_activity(_input, _params), do: nil

  defp point(value) when is_number(value), do: round(value)
  defp point(_value), do: nil

  defp ok_value({:ok, data}, key) when is_map(data), do: Map.get(data, key)
  defp ok_value(_result, _key), do: nil

  defp compact(map), do: Map.reject(map, fn {_key, value} -> is_nil(value) or value == false end)

  # A deep link's or page's scheme and host; its path and query can carry tokens.
  defp url_origin(url) do
    case URI.parse(url) do
      %URI{scheme: scheme, host: host} when is_binary(scheme) and host not in [nil, ""] -> "#{scheme}://#{host}"
      %URI{scheme: scheme} when is_binary(scheme) -> "#{scheme}:"
      _ -> nil
    end
  end

  defp audit_kind(:create_prebuild, build), do: "prebuild #{build.id} of #{build.repository} on #{build.platform}"

  defp audit_kind(:create_simulator, simulator),
    do: "simulator #{simulator.id} (#{simulator.device_type}) created on #{simulator.sandbox_id}"

  defp audit_kind(:delete_simulator, %{id: id}), do: "simulator #{id} deleted"

  defp simulator_platform(nil), do: {:ok, :ios}
  defp simulator_platform("ios"), do: {:ok, :ios}
  defp simulator_platform("android"), do: {:ok, :android}
  defp simulator_platform(_), do: {:error, {:invalid_input, "`platform` is `ios` or `android`."}}

  # Every action on a simulator restores it first when it is paused, so a
  # caller never handles the pause itself.
  defp awake_simulator(account, params) do
    with {:ok, found} <- Simulators.get(account, params["simulator_id"]), do: Simulators.wake(found)
  end

  defp simulator(%Simulator{} = simulator) do
    simulator
    |> Map.take([
      :id,
      :platform,
      :sandbox_id,
      :device_type,
      :device_id,
      :runtime,
      :state,
      :error_code,
      :error_message,
      :last_active_at,
      :inserted_at
    ])
    |> Map.put(:session, simulator.id)
    # Released CLIs decode a simulator strictly and predate these keys, so
    # only a failed simulator carries them; those CLIs never create one. An
    # action on a paused one that can't be restored answers why itself.
    |> Map.reject(fn {key, _value} -> key in [:error_code, :error_message] and simulator.state != :failed end)
  end

  # An identifier that is not a UUID names no sandbox.
  defp uuid(value) do
    case Ecto.UUID.cast(value) do
      {:ok, id} -> {:ok, id}
      :error -> {:error, :not_found}
    end
  end

  defp pagination(params) do
    page = Map.get(params, "page", 1)
    size = Map.get(params, "page_size", 20)

    if is_integer(page) and page in 1..100_000 and is_integer(size) and size in 1..100,
      do: {:ok, page, size},
      else: {:error, :invalid_parameters}
  end

  # The API says `identifier` rather than `name`: generated Kotlin enums cannot have an entry called `name`.
  defp sort_field("identifier"), do: :name
  defp sort_field(sort), do: String.to_existing_atom(sort)

  defp filters(params) do
    sort = Map.get(params, "sort_by", "created")
    order = Map.get(params, "sort_order", if(sort == "identifier", do: "asc", else: "desc"))

    %{"search" => search, "status" => status, "vcpus" => vcpus, "name" => name, "labels" => labels} =
      Map.merge(@no_filters, params)

    if sort in Schemas.sorts() and order in ["asc", "desc"] and valid_search?(search) and
         status in [nil | Schemas.statuses()] and valid_filters?(vcpus, name, labels) do
      {:ok,
       [
         sort_by: sort_field(sort),
         sort_order: String.to_existing_atom(order),
         search: search,
         status: status && {:==, String.to_existing_atom(status)},
         vcpus: vcpus && {:==, vcpus},
         name: name,
         labels: labels
       ]}
    else
      {:error, :invalid_parameters}
    end
  end

  defp valid_search?(search), do: is_nil(search) or (is_binary(search) and String.length(search) in 1..200)

  defp valid_filters?(vcpus, name, labels),
    do:
      valid_vcpus?(vcpus) and (is_nil(name) or Sandbox.name_valid?(name)) and
        (is_nil(labels) or Sandbox.labels_valid?(labels))

  defp valid_vcpus?(vcpus), do: is_nil(vcpus) or (is_integer(vcpus) and vcpus > 0)

  defp period(params) do
    now = DateTime.truncate(DateTime.utc_now(), :second)

    with {:ok, finish} <- datetime(Map.get(params, "end", now)),
         {:ok, start} <- datetime(Map.get(params, "start", DateTime.add(finish, -30, :day))),
         duration when duration > 0 and duration <= @max_range_seconds <- DateTime.diff(finish, start),
         true <- DateTime.compare(finish, now) != :gt do
      {:ok, {start, finish}}
    else
      _ -> {:error, :invalid_parameters}
    end
  end

  defp datetime(%DateTime{} = value), do: {:ok, value}

  defp datetime(value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, value, _} -> {:ok, DateTime.truncate(value, :second)}
      _ -> {:error, :invalid_parameters}
    end
  end

  defp datetime(_), do: {:error, :invalid_parameters}

  defp duration(summary) do
    %{
      count: summary.count,
      avg_ms: summary.avg,
      p50_ms: summary.p50,
      p90_ms: summary.p90,
      p99_ms: summary.p99,
      trend_avg: summary.trend_avg,
      trend_p50: summary.trend_p50,
      trend_p90: summary.trend_p90,
      trend_p99: summary.trend_p99,
      points:
        points(
          summary.dates,
          &%{
            avg_ms: Enum.at(summary.avg_values, &1),
            p50_ms: Enum.at(summary.p50_values, &1),
            p90_ms: Enum.at(summary.p90_values, &1),
            p99_ms: Enum.at(summary.p99_values, &1)
          }
        )
    }
  end

  # Hourly buckets are dated by a DateTime and daily ones by a Date.
  defp points(dates, fields) do
    dates
    |> Enum.with_index()
    |> Enum.map(fn {date, index} -> Map.put(fields.(index), :at, iso(date)) end)
  end

  defp iso(%Date{} = date), do: date |> DateTime.new!(~T[00:00:00], "Etc/UTC") |> iso()
  defp iso(%DateTime{} = value), do: value |> DateTime.truncate(:second) |> DateTime.to_iso8601()

  defp settings(account) do
    %{
      member_limit_enabled: account.sandbox_member_limit_enabled,
      running_sandboxes_per_member: account.sandbox_member_running_limit,
      creator_only_access: account.sandbox_creator_only_access
    }
  end

  defp changeset_message(changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {message, opts} ->
      Enum.reduce(opts, message, fn {key, value}, acc -> String.replace(acc, "%{#{key}}", to_string(value)) end)
    end)
    |> Enum.map_join(", ", fn {field, messages} -> "#{field} #{Enum.join(messages, ", ")}" end)
  end

  defp metadata(page, size, count) do
    %{
      current_page: page,
      page_size: size,
      total_count: count,
      total_pages: ceil(count / size),
      has_next_page: page * size < count,
      has_previous_page: page > 1
    }
  end

  # "a Button \"Sign In\" (id sign-in) at (201, 640)", so the agent can retry
  # by an `id` or a point without reading the screen again.
  defp element_list(matches) do
    Enum.map_join(matches, "; ", fn element ->
      label = if element["label"], do: " #{inspect(element["label"])}", else: ""
      id = if element["id"], do: " (id #{inspect(element["id"])})", else: ""

      point =
        case element["frame"] do
          %{"x" => x, "y" => y, "width" => width, "height" => height} ->
            " at (#{round(x + width / 2)}, #{round(y + height / 2)})"

          _ ->
            ""
        end

      "a #{element["type"]}#{label}#{id}#{point}"
    end) <> "."
  end
end
