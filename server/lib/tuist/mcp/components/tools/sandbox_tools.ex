defmodule Tuist.MCP.Components.Tools.SandboxTools do
  @moduledoc false
  alias Tuist.Accounts.User
  alias Tuist.FeatureFlags
  alias Tuist.MCP.Tool, as: MCPTool
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.CommandCredentials
  alias Tuist.Sandboxes.Query
  alias Tuist.Sandboxes.Simulators

  # The command actions run the caller's own commands and read what they printed.
  @command_actions [:start_command, :run_command, :list_commands, :read_command, :cancel_command]

  # The actions that hand the caller, or whoever holds the URL, a connection
  # into the guest.
  @port_actions [:open_sandbox_view, :expose_port, :list_ports, :unexpose_port]

  # A cloud simulator's tools that read what its app did; each runs a fixed
  # script on the simulator's Mac (`Query.run({:simulator, action}, ...)`).
  @simulator_tools %{
    simulator_logs: :logs,
    simulator_crashes: :crashes,
    simulator_crash: :crash,
    simulator_network_requests: :network_requests,
    simulator_network_request: :network_request,
    update_simulator_network: :network_settings,
    clear_simulator_network: :network_clear,
    export_simulator_network_har: :network_har,
    start_simulator_recording: :record_start,
    stop_simulator_recording: :record_stop,
    set_simulator_location: :set_location,
    push_simulator_notification: :push,
    simulator_settings: :settings,
    simulator_status_bar: :status_bar,
    simulator_clipboard: :clipboard,
    set_simulator_clipboard: :set_clipboard,
    simulator_privacy: :privacy,
    simulator_apps: :apps
  }

  @simulator_only_tools [
                          :simulators,
                          :create_simulator,
                          :delete_simulator,
                          :install_simulator_app,
                          :open_simulator_view
                        ] ++ Map.keys(@simulator_tools)

  # The device tools `create_simulator` tells an agent to drive a simulator with.
  @simulator_device_tools [:launch_app, :open_url, :device_input, :device_ui, :screenshot]

  # Guest actions reach inside the sandbox: the command actions, and the device
  # actions, which run fixed commands. Its egress policy and log are theirs
  # too, as in the HTTP API.
  @guest_actions @command_actions ++
                   [
                     :expose_port,
                     :list_ports,
                     :unexpose_port,
                     :devices,
                     :create_device,
                     :boot_device,
                     :launch_app,
                     :open_url,
                     :device_input,
                     :device_ui,
                     :screenshot,
                     :delete_device,
                     :install_simulator_app,
                     :open_simulator_view,
                     :open_sandbox_view,
                     :create_snapshot,
                     :update_egress,
                     :egress_log
                   ] ++ Map.keys(@simulator_tools)

  # The guest actions a simulator's Mac or an emulator's host refuses, since
  # its simulators are billed, not it, as the HTTP API's
  # `require_guest_access/2` does: everything but the scripts that drive or
  # read a simulator it already has. A device made or booted beside those has
  # no `simulators` row, so nothing would bill or reap it.
  @host_actions @command_actions ++
                  [
                    :expose_port,
                    :list_ports,
                    :unexpose_port,
                    :open_sandbox_view,
                    :create_snapshot,
                    :update_egress,
                    :egress_log,
                    :create_device,
                    :boot_device,
                    :delete_device
                  ]

  # Prebuilds keep their script's output, which can hold secrets: only
  # account administrators read them, as in the HTTP API. Starting a build
  # is a member action.
  @admin_actions [
    :list_prebuilds,
    :show_prebuild,
    :update_settings,
    :create_egress_policy,
    :update_egress_policy,
    :delete_egress_policy
  ]

  # Figures the dashboard shows anyone who may see the account's sandboxes
  # (`:sandboxes_read`), which also lets operators read them through Atlas,
  # whose elevation covers reads only.
  @read_actions [:usage, :analytics]

  # The same rule as the HTTP API (`TuistWeb.API.SandboxesController`):
  # members (`:sandboxes_write`) use every sandbox in the account, and only
  # admins reach inside one that serves an integration.
  def execute(action, conn, args) do
    with {:ok, account} <- authorize_account(action, args, conn.assigns),
         {:ok, args} <- on_simulator_mac(action, account, args),
         {:enabled, true} <- {:enabled, enabled?(action, account, args)},
         :ok <- admin_access(action, conn, account),
         :ok <- guest_access(action, conn, account, args) do
      subject = MCPTool.authenticated_subject(conn.assigns)

      result =
        action
        |> run(account, args, conn)
        |> Query.audit(action, account, subject, bearer(conn))
        |> Query.record_activity(activity_action(action), account, args, subject, :mcp)

      case result do
        {:ok, data} -> {:ok, data}
        {:error, reason} -> {:error, error_text(Query.error(reason))}
      end
    else
      {:enabled, false} -> {:error, "Agent sandboxes are not enabled for this account."}
      {:error, _message} = error -> error
    end
  end

  # A simulator paused since the agent last used it has lost the Mac its
  # `sandbox_id` names, and comes back on another: `session` finds it, restores
  # it, and drives it there.
  defp on_simulator_mac(action, account, %{"session" => session} = args) when action in @simulator_device_tools do
    with {:ok, found} <- Simulators.get(account, session),
         {:ok, %{sandbox_id: sandbox_id}} when not is_nil(sandbox_id) <- Simulators.wake(found) do
      {:ok, Map.put(args, "sandbox_id", sandbox_id)}
    else
      {:error, :simulator_not_found} -> {:ok, args}
      {:error, reason} -> {:error, error_text(Query.error(reason))}
      {:ok, _no_mac} -> {:ok, args}
    end
  end

  defp on_simulator_mac(_action, _account, args), do: {:ok, args}

  # Account tokens hold `account:sandboxes:write` but no read grant, so the
  # write check stays first.
  defp authorize_account(action, args, assigns) when action in @read_actions do
    with {:error, _message} <- MCPTool.resolve_and_authorize_account(args, assigns, :write, :sandboxes) do
      MCPTool.resolve_and_authorize_account(args, assigns, :read, :sandboxes)
    end
  end

  defp authorize_account(_action, args, assigns),
    do: MCPTool.resolve_and_authorize_account(args, assigns, :write, :sandboxes)

  # The `Query` action a simulator's timeline knows the tool by.
  defp activity_action(:open_simulator_view), do: {:simulator, :view}
  defp activity_action(:install_simulator_app), do: {:simulator, :install}
  defp activity_action(action) when is_map_key(@simulator_tools, action), do: {:simulator, @simulator_tools[action]}
  defp activity_action(action), do: action

  defp admin_access(action, conn, account) when action in @admin_actions do
    case MCPTool.authorize_account(conn.assigns, account, :sandbox_settings_update, :account) do
      {:ok, _} -> :ok
      _ -> {:error, admin_message(action)}
    end
  end

  defp admin_access(_action, _conn, _account), do: :ok

  defp admin_message(:update_settings), do: "Changing the account's sandbox settings requires an account administrator."

  defp admin_message(action) when action in [:create_egress_policy, :update_egress_policy, :delete_egress_policy],
    do: "Changing the account's egress policies requires an account administrator."

  defp admin_message(_action), do: "Prebuilds require an account administrator."

  # A repository Mac's cache proxy signs in for its creator. One created for a
  # user, through an `mcp` credential they granted or claimed (`current_user`,
  # which holds no cache access itself), gets the CI grant its snapshot was
  # built with, so every session's first build reaches the cache. An account
  # token reaches this endpoint too, and stays bounded by its own access, as
  # on the HTTP API: it could otherwise take that grant from the Mac.
  defp run(:create, account, args, conn) do
    Query.run(:create, account, args, guest_subject(:create, conn))
  end

  # A command gets the Tuist credential its caller's own `tuist sandbox exec`
  # would, capped at the sandbox's guest grant (`CommandCredentials.env/3`).
  defp run(action, account, args, conn) when action in [:start_command, :run_command] do
    Query.run(action, account, args, command_subject(conn))
  end

  defp run(:create_snapshot, account, args, conn) do
    Query.run(:create_snapshot, account, args, MCPTool.authenticated_subject(conn.assigns))
  end

  defp run(:delete_snapshot, account, args, conn) do
    Query.run(:delete_snapshot, account, args, MCPTool.authenticated_subject(conn.assigns))
  end

  # The tokens are judged again on every use (`Ports.authorize/2`), and end
  # with the OAuth grant this call came through, which only the request's own
  # subject leads to: `command_subject/1`'s user would lose it.
  defp run(action, account, args, conn) when action in [:open_sandbox_view, :expose_port, :list_ports] do
    Query.run(
      action,
      account,
      args,
      Sandboxes.Ports.viewer(MCPTool.authenticated_subject(conn.assigns), bearer(conn))
    )
  end

  defp run(:open_simulator_view, account, args, conn) do
    Query.run(
      {:simulator, :view},
      account,
      args,
      Sandboxes.Ports.viewer(guest_subject(:open_simulator_view, conn), bearer(conn))
    )
  end

  defp run(:create_simulator, account, args, conn) do
    Query.run(:create_simulator, account, args, MCPTool.authenticated_subject(conn.assigns))
  end

  defp run(:install_simulator_app, account, args, conn) do
    Query.run({:simulator, :install}, account, args, MCPTool.authenticated_subject(conn.assigns))
  end

  defp run(action, account, args, _conn) when is_map_key(@simulator_tools, action) do
    Query.run({:simulator, @simulator_tools[action]}, account, args)
  end

  defp run(:update_egress, account, args, conn) do
    Query.run(:update_egress, account, args, MCPTool.authenticated_subject(conn.assigns))
  end

  defp run(action, account, args, conn)
       when action in [:create_egress_policy, :update_egress_policy, :delete_egress_policy] do
    Query.run(action, account, args, MCPTool.authenticated_subject(conn.assigns))
  end

  defp run(:update_settings, account, args, conn) do
    Query.run(:update_settings, account, args, MCPTool.authenticated_subject(conn.assigns))
  end

  defp run(action, account, args, _conn), do: Query.run(action, account, args)

  # Who a command runs as, as on the HTTP API: the user when a user signed in,
  # otherwise the account token.
  defp command_subject(conn) do
    case conn.assigns[:current_user] do
      %User{} = user -> user
      _ -> MCPTool.authenticated_subject(conn.assigns)
    end
  end

  # Judged like `run(:create, ...)`: a user through MCP holds what a Mac they
  # create boots with. That holds for the device actions, whose scripts are
  # fixed; a command reads whatever the guest stores, such as the CI session a
  # repository Mac's boot signs in, so it is judged by the caller's own cache
  # access, as the HTTP API judges it.
  defp guest_subject(action, conn) when action in @command_actions, do: command_subject(conn)
  # A snapshot holds whatever the guest stores, as a command could read it.
  defp guest_subject(:create_snapshot, conn), do: command_subject(conn)
  # The live view's keyboard and mouse open a terminal as well as a command
  # does, and a port reaches whatever the guest serves on it.
  defp guest_subject(action, conn) when action in @port_actions, do: command_subject(conn)
  # Opening the network lets out whatever the guest holds.
  defp guest_subject(action, conn) when action in [:update_egress, :egress_log], do: command_subject(conn)

  defp guest_subject(_action, conn) do
    subject = MCPTool.authenticated_subject(conn.assigns)
    if match?(%User{}, conn.assigns[:current_user]), do: {:mcp_user, subject}, else: subject
  end

  # Cloud simulators' tools, and the device tools that drive one on its Mac,
  # are open under `:cloud_simulators` too (`FeatureFlags.simulators_available?/1`).
  defp enabled?(action, account, args) do
    FeatureFlags.sandboxes_enabled?(account) or
      (FeatureFlags.simulators_available?(account) and simulator_call?(action, account, args))
  end

  defp simulator_call?(action, _account, _args) when action in @simulator_only_tools, do: true

  defp simulator_call?(action, account, %{"sandbox_id" => id}) when action in @simulator_device_tools,
    do: match?({:ok, %Sandboxes.Sandbox{simulator_host: true}}, Sandboxes.get_sandbox(account, id))

  defp simulator_call?(_action, _account, _args), do: false

  # A guest action is logged like the API's exec, in the same format, before it
  # runs: nothing else records who reached inside which sandbox.
  defp guest_access(action, conn, account, %{"sandbox_id" => id} = args) when action in @guest_actions do
    with {:ok, id} <- Ecto.UUID.cast(id),
         {:ok, sandbox} <- Sandboxes.get_sandbox(account, id),
         :ok <- host_access(action, sandbox) do
      admin? = match?({:ok, _}, MCPTool.authorize_account(conn.assigns, account, :sandbox_settings_update, :account))

      cond do
        not Sandboxes.creator_access?(command_subject(conn), sandbox) ->
          {:error, error_text(Query.error(:creator_only))}

        not Sandboxes.member_sandbox?(sandbox) and not admin? ->
          {:error, error_text(Query.error(:integration_sandbox))}

        Sandboxes.member_sandbox?(sandbox) and not admin? and
            not CommandCredentials.guest_access?(guest_subject(action, conn), sandbox) ->
          {:error, error_text(Query.error(:guest_grant_exceeded))}

        true ->
          Sandboxes.log_guest_action(
            sandbox,
            guest_kind(action, args),
            MCPTool.authenticated_subject(conn.assigns),
            bearer(conn)
          )

          :ok
      end
    else
      {:error, text} when is_binary(text) -> {:error, text}
      _ -> :ok
    end
  end

  # A simulator's tools run scripts on its Mac, judged like that Mac's own device actions.
  # Their schemas have no `sandbox_id`, so the clause above only matches once it is the simulator's Mac.
  defp guest_access(action, conn, account, %{"simulator_id" => id} = args)
       when action == :install_simulator_app or is_map_key(@simulator_tools, action) do
    # A paused simulator has no Mac to judge until it is restored.
    with {:ok, simulator} <- Simulators.get(account, id),
         {:ok, simulator} <- Simulators.wake(simulator) do
      guest_access(action, conn, account, Map.put(args, "sandbox_id", simulator.sandbox_id))
    else
      {:error, :simulator_not_found} -> :ok
      {:error, reason} -> {:error, error_text(Query.error(reason))}
    end
  end

  defp guest_access(_action, _conn, _account, _args), do: :ok

  defp host_access(action, %Sandboxes.Sandbox{simulator_host: true}) when action in @host_actions,
    do: {:error, error_text(Query.error(:simulator_host))}

  defp host_access(_action, _sandbox), do: :ok

  # Only the action, never its device, path, bundle ID or URL.
  defp guest_kind(:screenshot, %{"target" => "screen"}), do: "mcp screenshot of the screen"
  # The kind of input, never its text, label or coordinates.
  defp guest_kind(:device_input, %{"input" => input}) when input in ~w(tap fill swipe type key button),
    do: "mcp device_input #{input}"

  defp guest_kind(action, _args), do: "mcp #{action}"

  defp bearer(conn) do
    case Plug.Conn.get_req_header(conn, "authorization") do
      ["Bearer " <> token] -> token
      _ -> nil
    end
  end

  # The code leads the text, so an agent branches on it as it would on the
  # API's `code`; the message after it says what to do.
  defp error_text(%{code: code, message: message} = error) do
    retry = if seconds = error[:retry_after], do: "\nretry_after_seconds: #{seconds}", else: ""
    "code: #{code}\n#{message}#{retry}"
  end
end

defmodule Tuist.MCP.Components.Tools.ExposeSandboxPort do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "expose_sandbox_port",
    title: "Expose Sandbox Port",
    read_only_hint: false,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:expose_port)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:expose_port))

  @impl EMCP.Tool
  def description,
    do:
      "Create or retrieve an HTTPS URL for an HTTP/WebSocket port in a macOS or Linux sandbox. A `members` URL admits viewers who sign in to Tuist with guest access, or a program presenting `access_token` (`access_url` carries it; treat it as a secret, `rotate_token` revokes it); `visibility: public` admits anyone with the URL. Does not start the application or resume the sandbox. Returns immediately; no local forwarding process is required. Use unexpose_sandbox_port to revoke it."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:expose_port, conn, args)
end

defmodule Tuist.MCP.Components.Tools.ListSandboxPorts do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "list_sandbox_ports",
    title: "List Sandbox Ports",
    read_only_hint: true,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:list_ports)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:list_ports))

  @impl EMCP.Tool
  def description,
    do:
      "List a sandbox's exposed HTTPS ports with their URLs, visibility and access tokens. Requires guest access. Does not resume the sandbox."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:list_ports, conn, args)
end

defmodule Tuist.MCP.Components.Tools.UnexposeSandboxPort do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "unexpose_sandbox_port",
    title: "Unexpose Sandbox Port",
    read_only_hint: false,
    destructive_hint: true,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:unexpose_port)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:unexpose_port))

  @impl EMCP.Tool
  def description,
    do:
      "Revoke a sandbox port's HTTPS URL and browser sessions. Existing streams close within 45 seconds. Leaves the application and CLI port-forward connections running. Re-exposing creates a different URL. Requires guest access."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:unexpose_port, conn, args)
end

defmodule Tuist.MCP.Components.Tools.ListPrebuilds do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "list_prebuilds",
    title: "List Prebuilds",
    read_only_hint: true,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:list_prebuilds)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:list_prebuilds))

  @impl EMCP.Tool
  def description,
    do:
      "List 30 days of the account's prebuilds, newest first, including failed ones. A prebuild prepares the snapshot a repository's sandboxes boot from. Requires account administration."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:list_prebuilds, conn, args)
end

defmodule Tuist.MCP.Components.Tools.GetPrebuild do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "get_prebuild",
    title: "Get Prebuild",
    read_only_hint: true,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:show_prebuild)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:show_prebuild))

  @impl EMCP.Tool
  def description,
    do:
      "Get a prebuild's script, image, script hash, timestamps, resulting snapshot and output. Output is retained up to 1 MiB per stream; logs_available and logs_truncated distinguish missing and capped output. Requires account administration."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:show_prebuild, conn, args)
end

defmodule Tuist.MCP.Components.Tools.CreatePrebuild do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "create_prebuild",
    title: "Create Prebuild",
    read_only_hint: false,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:create_prebuild)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:create_prebuild))

  @impl EMCP.Tool
  def description,
    do:
      "Start a prebuild of a repository now: the snapshot its sandboxes boot from, whatever the age of the current one and after a failed prebuild. On `darwin` (default) it runs the `[sandbox.macos] prebuild` script the repository's root `tuist.toml` names, for `xcode_version` and `os_version` (when both are omitted, the Xcode and macOS that table pins with `xcode` and `os`, else the default Xcode); on `linux`, the setup script of the account's Linux Claude Code environment. Returns the prebuild; follow it with `get_prebuild`. Prebuilds hold an idle Mac for minutes to an hour, so start one only when the user asks. Requires an account member."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:create_prebuild, conn, args)
end

defmodule Tuist.MCP.Components.Tools.ListSandboxSnapshots do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "list_sandbox_snapshots",
    title: "List Sandbox Snapshots",
    read_only_hint: true,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:list_snapshots)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:list_snapshots))

  @impl EMCP.Tool
  def description,
    do:
      "List the account's sandbox snapshots, newest first, with the sandbox each was taken of, its platform, `status` and `expires_at`. Requires an account member."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:list_snapshots, conn, args)
end

defmodule Tuist.MCP.Components.Tools.GetSandboxSnapshot do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "get_sandbox_snapshot",
    title: "Get Sandbox Snapshot",
    read_only_hint: true,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:show_snapshot)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:show_snapshot))

  @impl EMCP.Tool
  def description, do: "Get a sandbox snapshot by its `snapshot_id`. Requires an account member."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:show_snapshot, conn, args)
end

defmodule Tuist.MCP.Components.Tools.CreateSandboxSnapshot do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "create_sandbox_snapshot",
    title: "Create Sandbox Snapshot",
    read_only_hint: false,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:create_snapshot)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:create_snapshot))

  @impl EMCP.Tool
  def description,
    do:
      "Save a sandbox's disks as a snapshot that `create_sandbox` boots new sandboxes from with `snapshot_id`, kept for `expires_in_seconds` (an hour to 30 days, a week by default). A paused sandbox is saved as it is; a running one is paused, saved and resumed, and a macOS one restarts, so its running commands end. Snapshots hold disks, and with `memory` on Linux the sandbox's memory too, so sandboxes created from it on the host that saved it start with its processes (a dev server) still running. Returns the snapshot with status `saving` until it is uploaded to storage, usually within a few minutes, then `ready`. Until `ready` only the host that saved it can create sandboxes from it, so poll `get_sandbox_snapshot` for `ready` before creating several. An account holds up to 20; delete ones you no longer need with `delete_sandbox_snapshot`. Requires guest access, like `start_sandbox_command`, to a sandbox that serves no integration."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:create_snapshot, conn, args)
end

defmodule Tuist.MCP.Components.Tools.DeleteSandboxSnapshot do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "delete_sandbox_snapshot",
    title: "Delete Sandbox Snapshot",
    read_only_hint: false,
    destructive_hint: true,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:delete_snapshot)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:delete_snapshot))

  @impl EMCP.Tool
  def description,
    do: "Delete a sandbox snapshot by its `snapshot_id`. This cannot be undone. Requires an account member."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:delete_snapshot, conn, args)
end

defmodule Tuist.MCP.Components.Tools.ListSandboxes do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "list_sandboxes",
    title: "List Sandboxes",
    read_only_hint: true,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:list)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:list))

  @impl EMCP.Tool
  def description,
    do:
      "List an account's sandboxes, newest first by default, with their status, shape and timestamps. Filter by status, vCPUs, exact `name`, `labels` (every pair must match) or text in the sandbox ID, name, Amp Orb or Anthropic session ID. Requires an account member."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:list, conn, args)
end

defmodule Tuist.MCP.Components.Tools.GetSandbox do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "get_sandbox",
    title: "Get Sandbox",
    read_only_hint: true,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:show)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.sandbox())

  @impl EMCP.Tool
  def description, do: "Get a sandbox's status, shape, node, archive and timestamps. Requires an account member."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:show, conn, args)
end

defmodule Tuist.MCP.Components.Tools.GetSandboxAnalytics do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "get_sandbox_analytics",
    title: "Get Sandbox Analytics",
    read_only_hint: true,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:analytics)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:analytics))

  @impl EMCP.Tool
  def description,
    do:
      "Get an account's sandbox vCPU-hours, sandboxes created, session, setup and time-to-start durations, and peak vCPUs and memory against its limits for a time range, with trends against the previous range. Defaults to the last 30 days; maximum range is 90 days. Requires an account member."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:analytics, conn, args)
end

defmodule Tuist.MCP.Components.Tools.GetSandboxUsage do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "get_sandbox_usage",
    title: "Get Sandbox Usage",
    read_only_hint: true,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:usage)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:usage))

  @impl EMCP.Tool
  def description,
    do:
      "Get what an account's sandboxes, cloud simulators and emulators cost this billing period: Mac minutes and Linux vCPU- and GiB-hours, iOS simulator and Android emulator minutes, their value, what early access, a runner trial and the free runner minutes cover, what is billed, the value per day, and the projection for the period. Amounts are in cents."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:usage, conn, args)
end

defmodule Tuist.MCP.Components.Tools.GetSandboxSettings do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "get_sandbox_settings",
    title: "Get Sandbox Settings",
    read_only_hint: true,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:settings)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.settings())

  @impl EMCP.Tool
  def description,
    do:
      "Get an account's sandbox settings: whether each member may run only a limited number of sandboxes at once, and that number. Requires an account member."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:settings, conn, args)
end

defmodule Tuist.MCP.Components.Tools.UpdateSandboxSettings do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "update_sandbox_settings",
    title: "Update Sandbox Settings",
    read_only_hint: false,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:update_settings)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.settings())

  @impl EMCP.Tool
  def description,
    do:
      "Turn an account's per-member limit on running sandboxes on or off (`member_limit_enabled`) and set it (`running_sandboxes_per_member`, Linux and macOS together), limit reaching inside a sandbox (commands, files, ports, devices) to its creator (`creator_only_access`). Only the fields given change. Egress policies have their own tools (`list_sandbox_egress_policies`). Requires an account administrator."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:update_settings, conn, args)
end

defmodule Tuist.MCP.Components.Tools.CreateSandbox do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "create_sandbox",
    title: "Create Sandbox",
    read_only_hint: false,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:create)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.sandbox())

  alias Tuist.Sandboxes.Xcode

  @impl EMCP.Tool
  def description,
    do: """
    Boot a Linux or macOS sandbox from a template, a macOS one from its repository's ready snapshot, or any sandbox from one of the account's snapshots (`snapshot_id`, from `create_sandbox_snapshot`), and return it once it runs.

    Create one when the user asks for a sandbox, a remote machine or a cloud simulator, or when the task needs what the machine you run on lacks, such as Xcode on Linux. When the user asks to build, test or run a project that the machine you run on can build, run it there instead: a sandbox bills the account while it runs, and it starts without the user's local changes. When you are unsure, ask the user before creating one.

    With `snapshot_id`, leave out `platform`, `template`, `xcode_version`, `os_version`, `workspace_gb`, `repository` and `egress`: the snapshot fixes them. On Linux, `egress` limits what the sandbox reaches to `cidrs` and `domains` (`{}` turns the internet off); pass it only when the user asks to restrict the sandbox's network, and list every host its work needs, such as package registries. `tuist`, the cache, port URLs and SSH keep working whatever it says. Linux sandboxes take 2x4096, 4x8192 or 8x16384 vCPUs x memory MB (default 2x4096); macOS sandboxes take 8x8192, 8x16384 or 8x24576 (default 8x8192). It counts toward the account's sandbox limits. Requires an account member.

    #{xcode_guidance()}

    Run commands in the sandbox with `start_sandbox_command`, and follow each with `read_sandbox_command` until it is `complete`. These tools cannot reach local files: a sandbox created for a `repository` holds its default branch, and local changes not on it reach the Mac only through the Tuist CLI where the code is.
    - For a macOS sandbox, pass `repository` with the repository you work in: its `git remote get-url origin` URL, or its GitHub `owner/name`. When the account prepares Macs for it, the sandbox boots with the default branch cloned to `$HOME/work/<name>`, set up and built; otherwise it boots bare. A prepared Mac also starts booting the Xcode's newest Pro iPhone simulator (iPhone 18 Pro on Xcode 27.2) in the background, ready about half a minute later: build and test on it (`-destination 'platform=iOS Simulator,name=iPhone 18 Pro'`) unless the user names another device, since a simulator you create or boot yourself starts cold.
    - To build or test local changes, use the Tuist CLI: before every command, `tuist sandbox sync <id> --json` mirrors the files Git does not ignore, committed or not, one way, and returns the repository's `root` on the Mac; then `tuist sandbox exec <id> --cwd <root> --wait <seconds> -- '<command>'` runs it, with `--wait` a minute under your tool-call time limit (on exit 75 it prints the `--attach` command that continues). Install the newest CLI if `tuist` is missing or `tuist sandbox --help` doesn't list `sync`: `tuist-linux-x86_64.tar.gz` (or `-aarch64`) from the newest https://github.com/tuist/tuist release whose tag is a bare version such as 4.216.3. It needs its own authentication, `TUIST_TOKEN` or `tuist auth login`, and `--account <account_handle>` on every command.
    - The Mac has `tuist`, the repository's own version when it pins one through mise, signed in to the account's cache in every command. Once, read the Mac's guide (`cat /opt/tuist/agent-guide.md`): its Xcode and simulators, what a ready snapshot holds, and copying results back. A Mac without the guide predates it: run `mise install` in the checkout there for Tuist.
    - To show the user an app running in the iOS Simulator, build it on the Mac, then use `list_sandbox_devices`, `boot_sandbox_device`, `launch_sandbox_app` (with `app_path`, the built .app) and `get_sandbox_screenshot`, which returns the image; `open_sandbox_url` opens a deep link. Where you have the CLI, `tuist sandbox screenshot <id> --out <file>.png` saves the full-size PNG instead (`--screen` for the whole screen, `--device` for one of several booted simulators).
    - Keep the default shape unless a build runs out of memory, and run only the builds and tests the user asked for: every larger shape and every extra scheme makes the user wait longer.
    - The sandbox runs until `expires_at`, two hours from creation unless you pass `lifetime_seconds` (at most a day). The limit is hard: then any running command is cancelled and the sandbox is paused and archived, keeping its files; a later command resumes it with a new lifetime. Before a long build or test run, check `expires_at` and call `extend_sandbox` so it outlasts the command's timeout. Delete the sandbox when the task is done.
    - Only when the user asks for a sandbox that outlives this task (a long-lived dev box, one an agent comes back to over days), pass `persistent: true` on Linux and leave out `lifetime_seconds`: it has no lifetime, sleeps when idle and wakes on the next command (15 to 45 seconds when it slept in storage), and is never deleted for inactivity. Its stored files bill while it sleeps, so delete it once the user no longer needs it, or pass `retention_days` to have it deleted after that many days asleep.
    """

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:create, conn, args)

  # The served Xcodes are this server's, so the agent sees what it can pick.
  defp xcode_guidance do
    case Xcode.versions() do
      [] ->
        "macOS sandboxes boot one Xcode; `xcode_version` is not available on this server."

      [default | _] ->
        "For a macOS sandbox, first read the `tuist.toml` at the repository's root: when its `[sandbox.macos]` table pins `xcode` or `os`, pass `repository` and omit `xcode_version` and `os_version`, and the sandbox boots that Xcode and macOS, the pair its ready snapshot was built on. Otherwise find the Xcode the repository builds with, and pass it as `xcode_version`. Each repository records it differently, so look before you create: `.xcode-version`, `.tool-versions` or `mise.toml`, the Xcode its CI selects (`xcode-version:`, `DEVELOPER_DIR`, `xcode-select`, a runner image or label naming Xcode), its Tuist runner profile, or its README or contributor docs. Use the most specific version it names; when the user asks for another Xcode, use theirs and tell them the build will not be cached. A different Xcode, even a different patch release, misses the repository's binary and compilation caches and its ready snapshot, so the whole project builds from source. It implies `platform: darwin`. Served, by macOS release: #{served_releases()}. Only when the repository names no Xcode, omit it and the sandbox boots #{default} on #{Xcode.default_os_version()}, the runner default. A version not served is refused; then pick the nearest served one and tell the user which you used and why. Pass `os_version` (such as `macos-26`) only when the repository or the user names a macOS release; without it a sandbox runs the default release when that serves its Xcode. A pair not served is refused with the served ones. A sandbox keeps its Xcode and macOS; another one needs a new sandbox."
    end
  end

  defp served_releases do
    Enum.map_join(Xcode.os_versions(), "; ", fn %{os_version: os_version, xcode_versions: xcodes} ->
      "#{os_version}: #{Enum.join(xcodes, ", ")}"
    end)
  end
end

defmodule Tuist.MCP.Components.Tools.PauseSandbox do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "pause_sandbox",
    title: "Pause Sandbox",
    read_only_hint: false,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:pause)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.sandbox())

  @impl EMCP.Tool
  def description,
    do:
      "Pause a running sandbox: its VM is snapshotted to its node's disk and stops using vCPUs and memory. Refused while a worker or an exec runs and, on macOS, while a port connection is open (a port forward or a browser on an exposed port); close it and retry. Detached commands do not block a macOS pause: they freeze with the VM and continue on resume. Requires an account member."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:pause, conn, args)
end

defmodule Tuist.MCP.Components.Tools.ResumeSandbox do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "resume_sandbox",
    title: "Resume Sandbox",
    read_only_hint: false,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:resume)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.sandbox())

  @impl EMCP.Tool
  def description,
    do:
      "Resume a paused or archived sandbox. An archived one is restored from object storage first. Requires an account member."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:resume, conn, args)
end

defmodule Tuist.MCP.Components.Tools.ExtendSandbox do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "extend_sandbox",
    title: "Extend Sandbox",
    read_only_hint: false,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:extend)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.sandbox())

  @impl EMCP.Tool
  def description,
    do:
      "Start a sandbox's lifetime again from now, with `lifetime_seconds` when given (at most 24 hours), so it keeps running past its `expires_at`. Call it before a command that may outlast `expires_at`: when a lifetime ends, running commands are cancelled and the sandbox is paused and archived, keeping its files; resuming one starts a new lifetime. Requires an account member."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:extend, conn, args)
end

defmodule Tuist.MCP.Components.Tools.UpdateSandboxEgress do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "update_sandbox_egress",
    title: "Update Sandbox Egress",
    read_only_hint: false,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:update_egress)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.sandbox())

  @impl EMCP.Tool
  def description,
    do:
      "Replace a Linux sandbox's egress policy with one of the account's named policies (`egress_policy`, by name or ID, from `list_sandbox_egress_policies`), whose rules it copies, or with rules of its own in `egress` (`cidrs`, `domains` and `mode`; `{}` is no internet; null opens it to the internet). A running sandbox gets it at once and loses its connections to destinations it no longer allows; a paused or archived one when it resumes. To build an allowlist, set `mode: observe`, run the work, then read `get_sandbox_egress_log` and apply its `suggested_egress`. Requires guest access, like `start_sandbox_command`."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:update_egress, conn, args)
end

defmodule Tuist.MCP.Components.Tools.GetSandboxEgressLog do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "get_sandbox_egress_log",
    title: "Get Sandbox Egress Log",
    read_only_hint: true,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:egress_log)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:egress_log))

  @impl EMCP.Tool
  def description,
    do:
      "Read what a sandbox with an egress policy looked up and connected to (default the last 24 hours, `since` up to 30 days back), by destination and verdict: `allowed`, `denied`, or `observed`, which observe mode let through but enforcing would refuse. `suggested_egress` is the policy plus what observe mode let through, ready for `update_sandbox_egress`; review its names, which the sandbox's own code chose. Requires guest access, like `start_sandbox_command`."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:egress_log, conn, args)
end

defmodule Tuist.MCP.Components.Tools.ArchiveSandbox do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "archive_sandbox",
    title: "Archive Sandbox",
    read_only_hint: false,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:archive)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.sandbox())

  @impl EMCP.Tool
  def description,
    do:
      "Queue moving a paused sandbox's disks to object storage, freeing them on its node. It stays paused until the upload completes, then becomes archived; resuming restores it. Requires an account member."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:archive, conn, args)
end

defmodule Tuist.MCP.Components.Tools.DeleteSandbox do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "delete_sandbox",
    title: "Delete Sandbox",
    read_only_hint: false,
    destructive_hint: true,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:delete)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:delete))

  @impl EMCP.Tool
  def description,
    do: "Delete a sandbox and its disks after user confirmation. This cannot be undone. Requires an account member."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:delete, conn, args)
end

defmodule Tuist.MCP.Components.Tools.ListSandboxDevices do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "list_sandbox_devices",
    title: "List Sandbox Devices",
    # Not read-only: listing resumes a paused sandbox.
    read_only_hint: false,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:devices)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:devices))

  @impl EMCP.Tool
  def description,
    do:
      "List a sandbox's available devices with their `id`, `name`, `platform` (such as `ios`), `runtime` (such as `iOS 27.2`) and `state` (`Booted`, `Shutdown`). Today these are the iOS and other Apple simulators of a macOS sandbox; Android emulators are not supported yet, and a Linux sandbox answers `devices_unsupported`. Resumes a paused sandbox. Requires an account member, or an administrator for a sandbox that serves an integration (an agent environment or Amp Orb)."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:devices, conn, args)
end

defmodule Tuist.MCP.Components.Tools.CreateSandboxDevice do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "create_sandbox_device",
    title: "Create Sandbox Device",
    read_only_hint: false,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:create_device)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:create_device))

  @impl EMCP.Tool
  def description,
    do:
      "Create a new device in a sandbox and boot it, waiting up to 60 seconds: `device` names its type, such as `iPhone 18 Pro`. A copy of one the image prepared boots in about 5 seconds, any other in about 30. Pass `session`, a stable name for your agent session, to keep the device apart from other sessions on the same Mac, and pass the same `session` to the other device tools. Returns the device; drive it by its `id`. Delete it with `delete_sandbox_device` when done. Today the device is an iOS simulator on a macOS sandbox. Requires an account member, or an administrator for a sandbox that serves an integration (an agent environment or Amp Orb)."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:create_device, conn, args)
end

defmodule Tuist.MCP.Components.Tools.DeleteSandboxDevice do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "delete_sandbox_device",
    title: "Delete Sandbox Device",
    read_only_hint: false,
    destructive_hint: true,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:delete_device)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:delete_device))

  @impl EMCP.Tool
  def description,
    do:
      "Shut down and delete a device `create_sandbox_device` made, by its `id`, with the same `session`. The devices that came with the sandbox's image are never deleted. Requires an account member, or an administrator for a sandbox that serves an integration (an agent environment or Amp Orb)."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:delete_device, conn, args)
end

defmodule Tuist.MCP.Components.Tools.BootSandboxDevice do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "boot_sandbox_device",
    title: "Boot Sandbox Device",
    read_only_hint: false,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:boot_device)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:boot_device))

  @impl EMCP.Tool
  def description,
    do:
      "Boot a device in a sandbox, by name or ID from `list_sandbox_devices`, and wait up to 40 seconds for it to finish booting. Today this is an iOS simulator on a macOS sandbox, shown in the Simulator app; Android emulators are not supported yet. Booting a booted device succeeds. Returns the device; its `state` is still `Booting` when it took longer. Requires an account member, or an administrator for a sandbox that serves an integration (an agent environment or Amp Orb)."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:boot_device, conn, args)
end

defmodule Tuist.MCP.Components.Tools.LaunchSandboxApp do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "launch_sandbox_app",
    title: "Launch Sandbox App",
    read_only_hint: false,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:launch_app)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:launch_app))

  @impl EMCP.Tool
  def description,
    do:
      "Launch an app on a booted device of a sandbox, restarting it when it already runs. Today the device is an iOS simulator on a macOS sandbox. Pass `app_path`, an .app built in the sandbox, to install it first (its `app_id`, the bundle ID, is read from it), or `app_id` for an installed app. Build the app in the sandbox first, such as with `start_sandbox_command` running `xcodebuild ... -derivedDataPath build/dd`. Requires an account member, or an administrator for a sandbox that serves an integration (an agent environment or Amp Orb)."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:launch_app, conn, args)
end

defmodule Tuist.MCP.Components.Tools.OpenSandboxURL do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "open_sandbox_url",
    title: "Open URL on Sandbox Device",
    read_only_hint: false,
    destructive_hint: false,
    # The browser loads any web page, a system Tuist doesn't control.
    open_world_hint: true,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:open_url)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:open_url))

  @impl EMCP.Tool
  def description,
    do:
      "Open a URL on a booted device of a sandbox: a web page in the browser (Safari on an iOS simulator), or an app's deep link to go to one of its screens. Today the device is an iOS simulator on a macOS sandbox. Requires an account member, or an administrator for a sandbox that serves an integration (an agent environment or Amp Orb)."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:open_url, conn, args)
end

defmodule Tuist.MCP.Components.Tools.SendSandboxDeviceInput do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "send_sandbox_device_input",
    title: "Send Input to Sandbox Device",
    read_only_hint: false,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:device_input)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:device_input))

  @impl EMCP.Tool
  def description,
    do:
      "Send one input to a booted device of a sandbox, as a finger or keyboard would: `tap` at `x`/`y` or on the element with that exact accessibility `id` or `label`, `fill` a text field named by `id` or `label`, or at `x`/`y`, with `text` (replacing what it holds), `swipe` from `x`/`y` to `end_x`/`end_y`, `type` `text` into the focused field, press a `key` (a HID usage code, such as 40 for Return) or a hardware `button` (`home`, `lock`), `pinch` by `scale` (above 1 zooms in) around `x`/`y` or the screen's center, or `rotate` the device a quarter turn `left` or `right`. A tap or fill by `id` or `label`, or a fill at a point, waits up to `wait_seconds` (default 5) for exactly one enabled element, and sends nothing when several match (`element_ambiguous`), the one is disabled (`element_disabled`) or it sits under a sheet or the keyboard (`element_covered`); the error lists them with their `id` and point. Pass `then_describe: true` to get back `screen`, the screen once it stopped changing: whether it `changed`, its `affordances` (each with the exact `input` arguments that act on it; what a sheet or the keyboard covers and the keyboard's keys are left out), `disabled` elements, `text` and whether the `keyboard` is up, so you need no separate screenshot or `get_sandbox_device_ui` after each input. Coordinates are points, not screenshot pixels. Today the device is an iOS simulator on a macOS sandbox. Requires an account member, or an administrator for a sandbox that serves an integration (an agent environment or Amp Orb)."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:device_input, conn, args)
end

defmodule Tuist.MCP.Components.Tools.GetSandboxDeviceUI do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "get_sandbox_device_ui",
    title: "Get Sandbox Device UI",
    # Not read-only: reading the UI resumes a paused sandbox.
    read_only_hint: false,
    untrusted_output: true,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:device_ui)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:device_ui))

  @impl EMCP.Tool
  def description,
    do:
      "Read the accessibility tree of a booted device of a sandbox: each element's label, identifier, value, frame in points, role and type, nested by its children. Pass `short: true` for only what an agent decides on, about a tenth of the size: `affordances` (each with the exact `send_sandbox_device_input` arguments that act on it), `disabled` elements and `text`. Use it to find what to tap and to check text on screen without a screenshot. Today the device is an iOS simulator on a macOS sandbox. Requires an account member, or an administrator for a sandbox that serves an integration (an agent environment or Amp Orb)."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:device_ui, conn, args)
end

defmodule Tuist.MCP.Components.Tools.GetSandboxScreenshot do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "get_sandbox_screenshot",
    title: "Get Sandbox Screenshot",
    # Not read-only: capturing resumes a paused sandbox.
    read_only_hint: false,
    untrusted_output: true,
    destructive_hint: false,
    ui_resource_uri: Tuist.MCP.Components.Resources.DeviceScreenApp.uri(),
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:screenshot)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:screenshot))

  alias Tuist.MCP.Components.Tools.SandboxTools
  alias Tuist.MCP.Tool

  @impl EMCP.Tool
  def description,
    do:
      "Capture a booted device of a sandbox (default), or with `target: screen` the sandbox's whole screen, and return it as an image, a JPEG at most 1600 pixels on its longer side. Today this works on macOS sandboxes, whose devices are iOS simulators. Use it to show the user the app running and to check what a change did. Hosts that support MCP Apps show the image in a device frame in the conversation, so call it whenever the user wants to see the screen. Fails with `device_not_booted` until a device is booted (`boot_sandbox_device`). Where the Tuist CLI runs, `tuist sandbox screenshot <id> --out shot.png` saves the full-size PNG instead. Requires an account member, or an administrator for a sandbox that serves an integration (an agent environment or Amp Orb)."

  @impl EMCP.Tool
  def call(conn, args) do
    with :ok <- Tool.validate_input(__MODULE__, args),
         {:ok, shot} <- SandboxTools.execute(:screenshot, conn, args) do
      {data, metadata} = Map.pop(shot, :data)
      result = Tool.json_response(metadata, __MODULE__)
      Map.update!(result, "content", &[%{"type" => "image", "data" => data, "mimeType" => shot.mime_type} | &1])
    else
      {:error, message} -> EMCP.Tool.error(message)
    end
  end
end

defmodule Tuist.MCP.Components.Tools.ListSimulators do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "list_simulators",
    title: "List Simulators",
    read_only_hint: true,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:simulators)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:simulators))

  @impl EMCP.Tool
  def description,
    do:
      "List the account's cloud simulators, newest first, each with the `sandbox_id`, `session` and `device_id` the device tools take. Requires an account member."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:simulators, conn, args)
end

defmodule Tuist.MCP.Components.Tools.CreateSimulator do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "create_simulator",
    title: "Create Simulator",
    read_only_hint: false,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:create_simulator)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:create_simulator))

  @impl EMCP.Tool
  def description,
    do:
      "Create a booted cloud iOS simulator, `device` naming its type such as `iPhone 18 Pro`, without creating a Mac yourself: it runs on a macOS sandbox of the account that Tuist shares between up to 4 of the account's simulators, and boots a new one when they are full (then it can take about a minute). With `platform: android` it is an Android emulator instead, `device` a hardware profile such as `pixel_7`, on a Linux sandbox of its own; it cold boots in about 25 seconds, coordinates are pixels, and its crashes are in `simulator_logs`. Drive it with the device tools (`launch_sandbox_app`, `send_sandbox_device_input`, `get_sandbox_device_ui`, `get_sandbox_screenshot`, `open_sandbox_url`), passing its `sandbox_id`, `session` and `device_id` as `device`. Install your app with `install_simulator_app` from a Preview. While the hosts are busy a create can take minutes: pass `wait_seconds` (such as 50) to get the simulator back `creating` instead, then call `list_simulators` every 10 seconds or so until it is `ready`, or `failed` with `error_code` and `error_message`. A simulator unused for 10 minutes is deleted; delete it with `delete_simulator` when done. Requires an account member."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:create_simulator, conn, args)
end

defmodule Tuist.MCP.Components.Tools.InstallSimulatorApp do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "install_simulator_app",
    title: "Install App on Simulator",
    read_only_hint: false,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:install_simulator_app)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:install_simulator_app))

  @impl EMCP.Tool
  def description,
    do:
      "Install an app on a cloud simulator `create_simulator` made, by its `simulator_id`, from `preview_id`, a Preview of one of the account's projects you may read (`tuist share` creates one from an app built with `-sdk iphonesimulator`), and with `launch: true` launch it. `upload_id` installs a zipped .app uploaded through the HTTP API instead. Returns the app's bundle identifier, which `launch_sandbox_app` takes as `app_id`. Requires an account member."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:install_simulator_app, conn, args)
end

defmodule Tuist.MCP.Components.Tools.DeleteSimulator do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "delete_simulator",
    title: "Delete Simulator",
    read_only_hint: false,
    destructive_hint: true,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:delete_simulator)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:delete_simulator))

  @impl EMCP.Tool
  def description,
    do:
      "Delete a cloud simulator `create_simulator` made, by its `id`. The Mac it ran on is deleted with the last simulator on it. Requires an account member."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:delete_simulator, conn, args)
end

defmodule Tuist.MCP.Components.Tools.GetSimulatorLogs do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "get_simulator_logs",
    title: "Get Simulator App Logs",
    read_only_hint: true,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:simulator_logs)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:simulator_logs))

  @impl EMCP.Tool
  def description,
    do:
      "Read the log of an installed app on a cloud simulator `create_simulator` made, by its `simulator_id` and the app's bundle identifier `app_id`: the last `since_seconds` (default 60, at most 600), in `log`'s compact style, keeping the newest lines past about 900 KB (`truncated`). Use it to see why the app misbehaved after driving it. Requires an account member."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:simulator_logs, conn, args)
end

defmodule Tuist.MCP.Components.Tools.ListSimulatorCrashes do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "list_simulator_crashes",
    title: "List Simulator Crash Reports",
    read_only_hint: true,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:simulator_crashes)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:simulator_crashes))

  @impl EMCP.Tool
  def description,
    do:
      "List the newest 50 crash reports of apps on a cloud simulator, by its `simulator_id`, each with the `name` `get_simulator_crash` takes. A report appears about 15 seconds after the crash. Requires an account member."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:simulator_crashes, conn, args)
end

defmodule Tuist.MCP.Components.Tools.GetSimulatorCrash do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "get_simulator_crash",
    title: "Get Simulator Crash Report",
    read_only_hint: true,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:simulator_crash)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:simulator_crash))

  @impl EMCP.Tool
  def description,
    do:
      "Read one crash report of a cloud simulator, by its `simulator_id` and the report's `name` from `list_simulator_crashes`: the .ips text, a JSON header line and a JSON body with the exception and each thread's frames. Requires an account member."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:simulator_crash, conn, args)
end

defmodule Tuist.MCP.Components.Tools.ListSimulatorNetworkRequests do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "list_simulator_network_requests",
    title: "List Simulator Network Requests",
    read_only_hint: true,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:simulator_network_requests)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:simulator_network_requests))

  @impl EMCP.Tool
  def description,
    do:
      "List the HTTP(S) requests the apps on a cloud iOS simulator made, by its `simulator_id`, recorded from the simulator's start: method, URL (query values hidden), `state`, status or error, timing and sizes. Pass the answered `cursor` to get only newer ones; a request first appears `pending`, then again once it ended. Use it to see what the app sent and what failed after driving it. Get one with its headers and bodies with `get_simulator_network_request`, after turning them on with `update_simulator_network`. Safari, Apple's apps, Flutter networking and raw sockets are not recorded. Requires an account member."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:simulator_network_requests, conn, args)
end

defmodule Tuist.MCP.Components.Tools.GetSimulatorNetworkRequest do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "get_simulator_network_request",
    title: "Get Simulator Network Request",
    read_only_hint: true,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:simulator_network_request)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:simulator_network_request))

  @impl EMCP.Tool
  def description,
    do:
      "Get one request a cloud simulator's app made, by `simulator_id` and the `request_id` from `list_simulator_network_requests`, with its request and response headers and bodies (base64, up to 300 KB each) when it was recorded with them. Requires an account member."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:simulator_network_request, conn, args)
end

defmodule Tuist.MCP.Components.Tools.UpdateSimulatorNetwork do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "update_simulator_network",
    title: "Update Simulator Network Capture",
    read_only_hint: false,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:update_simulator_network)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:update_simulator_network))

  @impl EMCP.Tool
  def description,
    do:
      "Change what a cloud simulator's network capture records, by `simulator_id`: `headers_and_bodies: true` keeps headers, bodies and query values of requests that start from now on (Authorization and cookies stay hidden), and `paused` stops recording until set back. Requires an account member."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:update_simulator_network, conn, args)
end

defmodule Tuist.MCP.Components.Tools.ClearSimulatorNetwork do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "clear_simulator_network",
    title: "Clear Simulator Network Requests",
    read_only_hint: false,
    destructive_hint: true,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:clear_simulator_network)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:clear_simulator_network))

  @impl EMCP.Tool
  def description,
    do:
      "Delete the requests a cloud simulator recorded so far, by `simulator_id`, for example before reproducing a bug. Recording goes on. Requires an account member."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:clear_simulator_network, conn, args)
end

defmodule Tuist.MCP.Components.Tools.ExportSimulatorNetworkHar do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "export_simulator_network_har",
    title: "Export Simulator Network HAR",
    read_only_hint: true,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:export_simulator_network_har)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:export_simulator_network_har))

  @impl EMCP.Tool
  def description,
    do:
      "Export the requests of a cloud simulator, by `simulator_id`, as an HTTP Archive (HAR), and get a `url` to download it until `expires_at`, to open in browser developer tools or Proxyman. A capture past about 200 MB loses its oldest requests. Requires an account member."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:export_simulator_network_har, conn, args)
end

defmodule Tuist.MCP.Components.Tools.OpenSimulatorView do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "open_simulator_view",
    title: "Open Simulator Live View",
    read_only_hint: false,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:open_simulator_view)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:open_simulator_view))

  @impl EMCP.Tool
  def description,
    do:
      "Open a live view of a cloud simulator, by its `simulator_id`: a WebSocket that streams its screen as H.264 and takes touches, keys and text, for a program that shows it to a person. To let a person try the simulator, give them `dashboard_url`, which opens it in their browser once they sign in to Tuist. Agents drive the simulator through the device tools, such as `send_sandbox_device_input` and `get_sandbox_screenshot`, instead. The view stops 5 minutes after its last viewer leaves; opening it again restarts it. Requires an account member."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:open_simulator_view, conn, args)
end

defmodule Tuist.MCP.Components.Tools.OpenSandboxView do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "open_sandbox_view",
    title: "Open Sandbox Live View",
    read_only_hint: false,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:open_sandbox_view)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:open_sandbox_view))

  @impl EMCP.Tool
  def description,
    do:
      "Open a live view of a macOS sandbox's whole screen, by its `sandbox_id`: a WebSocket that streams the screen as H.264 and takes mouse, scroll, keys, text and paste, for a program that shows it to a person. To let a person watch or use the sandbox, give them `dashboard_url`, the sandbox page's Screen tab, which shows it in their browser once they sign in to Tuist; a person with the Tuist CLI can also run `tuist sandbox screen <sandbox_id>`. Agents check the screen with `get_sandbox_screenshot` and `target: screen` instead. Opening it resumes a paused sandbox; the view stops 5 minutes after its last viewer leaves and opening it again restarts it. Requires guest access, as running a command does: an account administrator, or a member whose own cache access covers what the sandbox's commands may hold; only administrators for a sandbox that serves an integration (an agent environment or Amp Orb)."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:open_sandbox_view, conn, args)
end

defmodule Tuist.MCP.Components.Tools.StartSimulatorRecording do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "start_simulator_recording",
    title: "Start Simulator Recording",
    read_only_hint: false,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:start_simulator_recording)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:start_simulator_recording))

  @impl EMCP.Tool
  def description,
    do:
      "Start recording a cloud simulator's screen, by its `simulator_id`, and answer at once. It stops by itself after 5 minutes; `stop_simulator_recording` returns the video. Starting while recording keeps the running recording. Requires an account member."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:start_simulator_recording, conn, args)
end

defmodule Tuist.MCP.Components.Tools.StopSimulatorRecording do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "stop_simulator_recording",
    title: "Stop Simulator Recording",
    read_only_hint: false,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:stop_simulator_recording)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:stop_simulator_recording))

  @impl EMCP.Tool
  def description,
    do:
      "Stop the recording `start_simulator_recording` started on a cloud simulator, by its `simulator_id`, and return a `url` to download the MP4 from for an hour, to show the user what happened. The recording, like the simulator's screenshots, also stays on its dashboard page (the `dashboard_url` of `open_simulator_view`, Artifacts tab) for 30 days, also after the simulator is deleted. Fails with `not_recording` when no recording is running or kept. Requires an account member."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:stop_simulator_recording, conn, args)
end

defmodule Tuist.MCP.Components.Tools.SetSimulatorLocation do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "set_simulator_location",
    title: "Set Simulator Location",
    read_only_hint: false,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:set_simulator_location)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:set_simulator_location))

  @impl EMCP.Tool
  def description,
    do:
      "Simulate a cloud simulator's location, by its `simulator_id`: a fixed `latitude` and `longitude`, a `route` of at least two points the device travels at `speed_mps` (default 20), one of Xcode's moving `scenario`s (`city_run`, `city_bicycle_ride`, `freeway_drive`), or `clear: true` to stop. Pass exactly one. A route or scenario keeps moving until the next call. The app sees it only once it may use location: grant it with `set_simulator_privacy` (`location`). Requires an account member."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:set_simulator_location, conn, args)
end

defmodule Tuist.MCP.Components.Tools.PushSimulatorNotification do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "push_simulator_notification",
    title: "Push Simulator Notification",
    read_only_hint: false,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:push_simulator_notification)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:push_simulator_notification))

  @impl EMCP.Tool
  def description,
    do:
      ~s(Deliver a remote push notification to an installed app on a cloud simulator, by its `simulator_id`, the app's bundle identifier `app_id` and `payload`, an APNs payload object with an `aps` object such as `{"aps": {"alert": {"title": "Hi", "body": "There"}}}`, at most 4096 bytes as JSON. No APNs or certificate is involved, but the app must have asked for notification permission: otherwise the simulator refuses it with \"Source is not authorized\". Check the result with `get_sandbox_screenshot`. Requires an account member.)

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:push_simulator_notification, conn, args)
end

defmodule Tuist.MCP.Components.Tools.UpdateSimulatorSettings do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "update_simulator_settings",
    title: "Update Simulator Settings",
    read_only_hint: false,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:simulator_settings)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:simulator_settings))

  @impl EMCP.Tool
  def description,
    do:
      "Read, and with values change, a cloud simulator's `appearance` (`light`, `dark`), `increase_contrast` and Dynamic Type `content_size` (such as `large`, the default, or `accessibility-extra-large`), by its `simulator_id`. Running apps update at once. Returns all three; pass none to only read them. Use it to check dark mode and large text. Requires an account member."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:simulator_settings, conn, args)
end

defmodule Tuist.MCP.Components.Tools.SetSimulatorStatusBar do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "set_simulator_status_bar",
    title: "Set Simulator Status Bar",
    read_only_hint: false,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:simulator_status_bar)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:simulator_status_bar))

  @impl EMCP.Tool
  def description,
    do:
      "Override what a cloud simulator's status bar shows, by its `simulator_id`: `time` (such as `9:41`), `battery_level`, `battery_state`, `wifi_bars`, `cellular_bars`, `data_network`, `operator_name` and the Wi-Fi and cellular modes. Fields you leave out keep earlier overrides; `clear: true` drops every override. Use it before screenshots for the App Store. Requires an account member."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:simulator_status_bar, conn, args)
end

defmodule Tuist.MCP.Components.Tools.GetSimulatorClipboard do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "get_simulator_clipboard",
    title: "Get Simulator Clipboard",
    read_only_hint: true,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:simulator_clipboard)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:simulator_clipboard))

  @impl EMCP.Tool
  def description,
    do:
      "Read the text on a cloud simulator's pasteboard, by its `simulator_id`, such as what the app copied; past about 900 KB it is cut (`truncated`). Requires an account member."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:simulator_clipboard, conn, args)
end

defmodule Tuist.MCP.Components.Tools.SetSimulatorClipboard do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "set_simulator_clipboard",
    title: "Set Simulator Clipboard",
    read_only_hint: false,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:set_simulator_clipboard)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:set_simulator_clipboard))

  @impl EMCP.Tool
  def description,
    do:
      "Put `text` on a cloud simulator's pasteboard, by its `simulator_id`, so a paste in the app inserts it: faster than typing long text, and the way to test paste handling. Requires an account member."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:set_simulator_clipboard, conn, args)
end

defmodule Tuist.MCP.Components.Tools.SetSimulatorPrivacy do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "set_simulator_privacy",
    title: "Set Simulator Privacy Permission",
    read_only_hint: false,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:simulator_privacy)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:simulator_privacy))

  @impl EMCP.Tool
  def description,
    do:
      "Answer a privacy permission for an installed app on a cloud simulator without its system prompt, by its `simulator_id`: `action` `grant` or `revoke` a `service` (`photos`, `location`, `contacts`, `calendar`, `microphone` and others, or `all`) for `app_id`, or `reset` it so the app asks again (without `app_id`, for every app). Some changes terminate the app. There is no camera permission: simulators have no camera. Requires an account member."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:simulator_privacy, conn, args)
end

defmodule Tuist.MCP.Components.Tools.ListSimulatorApps do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "list_simulator_apps",
    title: "List Simulator Apps",
    read_only_hint: true,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:simulator_apps)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:simulator_apps))

  @impl EMCP.Tool
  def description,
    do:
      "List the apps installed on a cloud simulator, by its `simulator_id`, leaving out the system's: each one's `app_id` (bundle identifier), `name`, `version` and the `url_schemes` it registered, so you can open its deep links with `open_sandbox_url`. Requires an account member."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:simulator_apps, conn, args)
end

defmodule Tuist.MCP.Components.Tools.StartSandboxCommand do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "start_sandbox_command",
    title: "Start Sandbox Command",
    read_only_hint: false,
    # The command can change anything in the sandbox and read what it holds.
    destructive_hint: true,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:start_command)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:start_command))

  @impl EMCP.Tool
  def description,
    do:
      "Start a command in a sandbox, resuming it first, and return at once with the command's `id` and `status`; it keeps running detached, so builds and test runs longer than a tool call work. Follow it with `read_sandbox_command`, passing back the offsets each read returns, until `complete` is true; stop it with `cancel_sandbox_command`. `command` runs with `/bin/bash -l` in `cwd` (default the workspace; a repository Mac's checkout is `$HOME/work/<name>`), or as a program with `args` and no shell. A repository Mac's commands first wait for its setup. In a member sandbox the command gets the Tuist CLI signed in to the account's cache with no more access than yours. Pass a `command_id` UUID you choose, so that starting again after a lost answer returns the same command and starts no second one. The sandbox's lifetime cancels running commands: check `expires_at` and call `extend_sandbox` before a long one. Every start is logged, never the command. Requires an account member whose own cache access covers what the sandbox's commands may hold (an account administrator always), and an administrator for a sandbox that serves an integration (an agent environment or Amp Orb); otherwise it answers `forbidden`."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:start_command, conn, args)
end

defmodule Tuist.MCP.Components.Tools.ReadSandboxCommand do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "read_sandbox_command",
    title: "Read Sandbox Command",
    # Not read-only: reading resumes a paused sandbox.
    read_only_hint: false,
    untrusted_output: true,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:read_command)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:read_command))

  @impl EMCP.Tool
  def description,
    do:
      "Read a sandbox command's status, exit code and the stdout and stderr past `stdout_offset` and `stderr_offset` (bytes already read, default 0). Waits up to `wait_seconds` (default 25, at most 40) for new output or the end, and returns as soon as either arrives; each stream returns at most `max_bytes` (default 32 KiB). Pass the returned `stdout_offset` and `stderr_offset` to the next read; `complete` is true once the command ended and all its output was read. `stdout_size` and `stderr_size` tell how much each stream holds, so you can skip ahead to the tail by passing an offset near the size. Requires guest access, like `start_sandbox_command`."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:read_command, conn, args)
end

defmodule Tuist.MCP.Components.Tools.ListSandboxCommands do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "list_sandbox_commands",
    title: "List Sandbox Commands",
    read_only_hint: true,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:list_commands)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:list_commands))

  @impl EMCP.Tool
  def description,
    do:
      "List a sandbox's 100 most recent commands, newest first, with their status and exit code. Finished commands are kept for seven days. Does not resume the sandbox. Requires guest access, like `start_sandbox_command`."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:list_commands, conn, args)
end

defmodule Tuist.MCP.Components.Tools.CancelSandboxCommand do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "cancel_sandbox_command",
    title: "Cancel Sandbox Command",
    read_only_hint: false,
    destructive_hint: true,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:cancel_command)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:cancel_command))

  @impl EMCP.Tool
  def description,
    do:
      "Stop a sandbox command: SIGTERM to its process group, SIGKILL after five seconds. Returns its state; a finished command is returned as it ended. Requires guest access, like `start_sandbox_command`."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:cancel_command, conn, args)
end

defmodule Tuist.MCP.Components.Tools.RunSandboxCommand do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "run_sandbox_command",
    title: "Run Sandbox Command",
    read_only_hint: false,
    untrusted_output: true,
    destructive_hint: true,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:run_command)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:run_command))

  @impl EMCP.Tool
  def description,
    do:
      "Run a short command in a sandbox, resuming it first, and return its exit code and the last 64 KiB of stdout and stderr once it ends, such as `git status`, `xcodebuild -version` or `xcrun simctl list devices booted`. A command still running after `timeout_seconds` (default 30, at most 40, less any time the sandbox took to resume) is cancelled and returned with `timed_out: true`; builds and test runs take longer, so start those with `start_sandbox_command`. It runs like `start_sandbox_command` does: `/bin/bash -l` in `cwd`, or a program with `args`, with the same Tuist credential. Every run is logged, never the command. Requires an account member whose own cache access covers what the sandbox's commands may hold (an account administrator always), and an administrator for a sandbox that serves an integration (an agent environment or Amp Orb); otherwise it answers `forbidden`."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:run_command, conn, args)
end

defmodule Tuist.MCP.Components.Tools.ListSandboxEgressPolicies do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "list_sandbox_egress_policies",
    title: "List Sandbox Egress Policies",
    read_only_hint: true,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:list_egress_policies)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:list_egress_policies))

  @impl EMCP.Tool
  def description,
    do:
      "List the account's named egress policies, the default first. A Linux sandbox takes one with `egress_policy` on `create_sandbox` or `update_sandbox_egress` and copies its rules; the default one goes to Linux sandboxes created with the API, MCP or CLI that name no policy. Requires an account member."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:list_egress_policies, conn, args)
end

defmodule Tuist.MCP.Components.Tools.GetSandboxEgressPolicy do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "get_sandbox_egress_policy",
    title: "Get Sandbox Egress Policy",
    read_only_hint: true,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:show_egress_policy)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:show_egress_policy))

  @impl EMCP.Tool
  def description,
    do: "Read one of the account's named egress policies by name or ID (`policy`). Requires an account member."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:show_egress_policy, conn, args)
end

defmodule Tuist.MCP.Components.Tools.CreateSandboxEgressPolicy do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "create_sandbox_egress_policy",
    title: "Create Sandbox Egress Policy",
    read_only_hint: false,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:create_egress_policy)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:create_egress_policy))

  @impl EMCP.Tool
  def description,
    do:
      "Create a named egress policy: `name` (lowercase letters, digits and dashes), `egress` (`cidrs`, `domains`, `mode` `enforce` or `observe`; `{}` is no internet) and optionally `default: true`, which makes it the policy Linux sandboxes created with the API, MCP or CLI get when they name none. Confirm with the user first. Requires an account administrator."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:create_egress_policy, conn, args)
end

defmodule Tuist.MCP.Components.Tools.UpdateSandboxEgressPolicy do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "update_sandbox_egress_policy",
    title: "Update Sandbox Egress Policy",
    read_only_hint: false,
    destructive_hint: false,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:update_egress_policy)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:update_egress_policy))

  @impl EMCP.Tool
  def description,
    do:
      "Change a named egress policy (`policy`, by name or ID): its `name`, `egress` or `default`. Only the fields given change. Sandboxes already created keep the rules they copied; only sandboxes created afterwards get the new ones. Confirm with the user first. Requires an account administrator."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:update_egress_policy, conn, args)
end

defmodule Tuist.MCP.Components.Tools.DeleteSandboxEgressPolicy do
  @moduledoc false
  use Tuist.MCP.Tool,
    name: "delete_sandbox_egress_policy",
    title: "Delete Sandbox Egress Policy",
    read_only_hint: false,
    destructive_hint: true,
    schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.inputs(:delete_egress_policy)),
    output_schema: Tuist.Sandboxes.Schemas.json_schema(Tuist.Sandboxes.Schemas.response(:delete_egress_policy))

  @impl EMCP.Tool
  def description,
    do:
      "Delete a named egress policy (`policy`, by name or ID). Sandboxes and snapshots created with it keep the rules they copied. Confirm with the user first. Requires an account administrator."

  def execute(conn, args), do: Tuist.MCP.Components.Tools.SandboxTools.execute(:delete_egress_policy, conn, args)
end
