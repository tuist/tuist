defmodule Condukt.MCP.Client do
  @moduledoc """
  GenServer that owns the protocol state for a single MCP server
  connection.

  The process spawns the configured transport, performs the
  legacy initialization or stateless discovery followed by tool listing,
  then services synchronous tool calls from callers. See `Condukt.MCP.Server`
  for protocol selection.

  In normal use, callers do not interact with this module directly:
  `Condukt.MCP.start_all/2` builds a list of clients and turns each
  server's tools into `Condukt.Tool.Inline` specs ready to drop into an
  agent tool list. Use `start_link/2` directly when you
  need finer control.
  """

  use GenServer

  alias Condukt.Images
  alias Condukt.MCP.{HttpHeaders, JSONRPC, Server, Transport}

  require Logger

  @protocol_version "2025-03-26"
  @stateless_version "2026-07-28"
  @client_info %{"name" => "condukt", "version" => "1.0"}

  defstruct [
    :init_caller,
    :server,
    :transport_mod,
    :transport_pid,
    :server_info,
    :init_timer,
    :discover_rejection,
    :owner_monitor,
    :catalog,
    generation: 0,
    next_id: 1,
    protocol: @protocol_version,
    status: :starting,
    pending: %{},
    timers: %{},
    headers: %{},
    cursors: MapSet.new(),
    pages: 0,
    tool_count: 0,
    tools: []
  ]

  @doc """
  Starts a client and blocks the caller until the connection is ready
  or fails.

  Options:

    * `:name` - register the GenServer under a name
    * `:fetch_env` - injection point for env-backed auth/secret refs (testing)
    * `:token_request` - injection point for the OAuth token endpoint (testing)
    * `:sse_request` / `:http_request` - injection points for the HTTP
      transports (testing)
  """
  def start_link(%Server{} = server, opts \\ []) do
    parent = self()
    name = Keyword.get(opts, :name)
    start_arg = {server, opts, parent}

    gen_opts = if name, do: [name: name], else: []

    case GenServer.start_link(__MODULE__, start_arg, gen_opts) do
      {:ok, pid} -> wait_for_ready(pid, server.init_timeout + 1_000)
      {:error, _} = err -> err
    end
  end

  defp wait_for_ready(pid, timeout) do
    receive do
      {:"$mcp_ready", ^pid, :ok} ->
        {:ok, pid}

      {:"$mcp_ready", ^pid, {:error, reason}} ->
        stop_safely(pid)
        {:error, reason}
    after
      timeout ->
        stop_safely(pid)
        {:error, :init_timeout}
    end
  end

  defp stop_safely(pid) do
    GenServer.cast(pid, :stop)
    :ok
  end

  @doc """
  Returns the current cached `tools/list` descriptors.
  """
  def tools(client), do: GenServer.call(client, :tools)

  @doc false
  def tool_catalog(client), do: GenServer.call(client, :tool_catalog)

  @doc false
  def prepare_catalog(client, ref, deadline, caller),
    do: GenServer.cast(client, {:prepare_catalog, self(), ref, deadline, caller})

  @doc false
  def commit_catalog(client, ref, deadline) do
    # A timed-out commit cannot publish later: the client checks this same
    # absolute deadline before changing the live catalog.
    timeout = max(deadline - System.monotonic_time(:millisecond), 0) + 100
    GenServer.call(client, {:commit_catalog, ref}, timeout)
  end

  @doc false
  def discard_catalog(client, ref), do: GenServer.cast(client, {:discard_catalog, self(), ref})

  @doc """
  Returns the initialization-shaped map (protocol version, capabilities,
  `serverInfo`, and optional instructions). Stateless discovery without
  optional identity supplies an empty server name and version.
  """
  def server_info(client), do: GenServer.call(client, :server_info)

  @doc """
  Calls a tool on the connected server. The result is the raw `content`
  block returned by the server, normalized into a single string when
  the server returns text-only content. Errors include both transport
  errors and `isError: true` tool responses.

  Pass `:image_policy` (see `Condukt.Images`) to prepare image blocks before
  rendering them as JSON text. Preparation runs in the caller, outside the
  shared client process. Session tools supply their policy automatically.
  """
  def call_tool(client, name, args, opts \\ []) do
    timeout = Keyword.get(opts, :timeout) || GenServer.call(client, :request_timeout)
    call_timeout = timeout + 1_000

    with {:ok, policy} <- Images.normalize(opts[:image_policy]),
         {:ok, result} <-
           GenServer.call(client, {:call_tool, name, args, timeout, opts[:catalog_generation]}, call_timeout) do
      normalize_tool_result(result, policy)
    end
  end

  @doc "Stops the client and closes the underlying transport."
  def stop(client), do: stop_safely(client)

  @impl true
  def init({server, opts, parent}) do
    Process.flag(:trap_exit, true)

    case Server.normalize(server) do
      {:ok, server} ->
        state = %__MODULE__{
          init_caller: parent,
          owner_monitor: Process.monitor(parent),
          init_timer: Process.send_after(self(), :mcp_init_timeout, server.init_timeout),
          server: server
        }

        {:ok, state, {:continue, {:start_transport, opts}}}

      {:error, reason} ->
        {:stop, {:invalid_server, reason}}
    end
  end

  @impl true
  def handle_continue({:start_transport, opts}, state) do
    transport_mod = Transport.implementation(state.server.transport)

    transport_opts =
      [server: state.server, owner: self()] ++
        Keyword.take(opts, [:fetch_env, :token_request, :sse_request, :http_request])

    case transport_mod.start_link(transport_opts) do
      {:ok, transport_pid} ->
        Process.link(transport_pid)

        state = %{state | transport_mod: transport_mod, transport_pid: transport_pid}

        if discover_first?(state) do
          {:noreply, send_discover(state)}
        else
          {:noreply, send_initialize(state)}
        end

      {:error, reason} ->
        report_init_error(state, {:transport_failed, reason})
        {:stop, :normal, state}
    end
  end

  @impl true
  def handle_call(:tools, _from, state), do: {:reply, state.tools, state}

  def handle_call(:tool_catalog, _from, state), do: {:reply, {state.generation, state.tools}, state}

  def handle_call({:commit_catalog, ref}, {owner, _}, %{catalog: %{ref: ref, owner: owner, ready: true}} = state) do
    cond do
      node(state.catalog.caller) == node() and not Process.alive?(state.catalog.caller) ->
        {:reply, {:error, :caller_down}, discard_catalog(state)}

      System.monotonic_time(:millisecond) >= state.catalog.deadline ->
        {:reply, {:error, :refresh_timeout}, discard_catalog(state)}

      map_size(state.pending) != 0 ->
        {:reply, {:error, :busy}, discard_catalog(state)}

      true ->
        catalog = state.catalog
        state = discard_catalog(state)

        {:reply, {:ok, catalog.generation},
         %{state | generation: catalog.generation, tools: Enum.reverse(catalog.tools), headers: catalog.headers}}
    end
  end

  def handle_call({:commit_catalog, _ref}, _from, state), do: {:reply, {:error, :stale_tool_catalog}, state}

  def handle_call(:server_info, _from, state), do: {:reply, state.server_info, state}

  def handle_call(:request_timeout, _from, state), do: {:reply, state.server.request_timeout, state}

  def handle_call({:call_tool, _name, _args, _timeout, generation}, _from, state)
      when not is_nil(generation) and generation != state.generation do
    {:reply, {:error, :stale_tool_catalog}, state}
  end

  def handle_call({:call_tool, name, args, timeout, _generation}, from, %{status: :ready} = state) do
    params = %{"name" => name, "arguments" => args || %{}}

    with {:ok, headers} <- tool_headers(state, name, args),
         true <- is_integer(timeout) and timeout > 0 do
      monitor = Process.monitor(elem(from, 0))
      {state, id} = send_request(state, "tools/call", params, {:call_tool, from, monitor}, headers)
      timer = Process.send_after(self(), {:mcp_request_timeout, id}, timeout)
      {:noreply, %{state | timers: Map.put(state.timers, id, timer)}}
    else
      false -> {:reply, {:error, :invalid_timeout}, state}
      {:error, reason} -> {:reply, {:error, reason}, state}
    end
  end

  def handle_call({:call_tool, _name, _args, _timeout, _generation}, _from, state) do
    {:reply, {:error, {:not_ready, state.status}}, state}
  end

  @impl true
  def handle_cast({:prepare_catalog, owner, ref, _deadline, _caller}, %{server: %{transport: {:http_sse, _}}} = state) do
    send(owner, {:mcp_catalog, ref, {:error, :refresh_unsupported_transport}})
    {:noreply, state}
  end

  def handle_cast({:prepare_catalog, owner, ref, deadline, caller}, %{status: :ready, catalog: nil} = state) do
    timeout = max(deadline - System.monotonic_time(:millisecond), 0)
    timer = Process.send_after(self(), {:catalog_timeout, ref}, timeout)

    catalog = %{
      ref: ref,
      owner: owner,
      caller: caller,
      monitor: Process.monitor(owner),
      timer: timer,
      deadline: deadline,
      generation: state.generation + 1,
      ready: false,
      protocol: state.protocol,
      server: state.server,
      tools: [],
      headers: %{},
      names: MapSet.new(),
      cursors: MapSet.new(),
      pages: 0,
      count: 0,
      bytes: 0
    }

    state = %{state | catalog: catalog}

    cond do
      timeout == 0 ->
        {:noreply, catalog_failed(state, :refresh_timeout)}

      state.protocol == @stateless_version and not Map.has_key?(state.server_info["capabilities"], "tools") ->
        {:noreply, catalog_ready(state)}

      true ->
        {:noreply, catalog_page(state, %{})}
    end
  end

  def handle_cast({:prepare_catalog, owner, ref, _timeout, _caller}, state) do
    send(owner, {:mcp_catalog, ref, {:error, :busy}})
    {:noreply, state}
  end

  def handle_cast({:discard_catalog, owner, ref}, %{catalog: %{owner: owner, ref: ref}} = state),
    do: {:noreply, discard_catalog(state)}

  def handle_cast({:discard_catalog, _owner, _ref}, state), do: {:noreply, state}

  def handle_cast(:stop, state), do: {:stop, :normal, state}

  @impl true
  def handle_info({:catalog_timeout, ref}, %{catalog: %{ref: ref}} = state) do
    {:noreply, catalog_failed(state, :refresh_timeout)}
  end

  def handle_info({:catalog_timeout, _ref}, state), do: {:noreply, state}

  def handle_info({:mcp_message, {:response, id, result}}, state) do
    case take_pending(state, id) do
      {nil, _state} ->
        {:noreply, state}

      {kind, state} ->
        handle_response(kind, result, state)
    end
  end

  def handle_info({:mcp_request_timeout, id}, state) do
    case take_pending(state, id) do
      {nil, _state} ->
        {:noreply, state}

      {{:call_tool, from, _monitor}, state} ->
        cancel_request(state, id)
        GenServer.reply(from, {:error, :request_timeout})
        {:noreply, state}

      {_kind, state} ->
        init_failed(state, :init_timeout)
    end
  end

  def handle_info(:mcp_init_timeout, %{status: :ready} = state), do: {:noreply, state}
  def handle_info(:mcp_init_timeout, state), do: init_failed(state, :init_timeout)

  def handle_info({:mcp_request_error, id, reason}, state) do
    case take_pending(state, id) do
      {nil, state} ->
        {:noreply, state}

      {{:call_tool, from, _}, state} ->
        GenServer.reply(from, {:error, reason})
        {:noreply, state}

      {:catalog_list, state} ->
        {:noreply, catalog_failed(state, reason)}

      {:discover, state} when reason == {:http_status, 400} ->
        if state.server.protocol == :auto and elem(state.server.transport, 0) != :http_sse do
          {:noreply, send_initialize(%{state | discover_rejection: reason})}
        else
          init_failed(state, reason)
        end

      {_, state} ->
        init_failed(state, reason)
    end
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{owner_monitor: ref} = state), do: {:stop, :normal, state}

  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{catalog: %{monitor: ref}} = state),
    do: {:noreply, discard_catalog(state)}

  def handle_info({:DOWN, ref, :process, _pid, _reason}, state) do
    state =
      Enum.reduce(state.pending, state, fn
        {id, {:call_tool, _, ^ref}}, acc ->
          cancel_request(acc, id)
          {_, acc} = take_pending(acc, id)
          acc

        _, acc ->
          acc
      end)

    {:noreply, state}
  end

  def handle_info({:mcp_message, {:request, _id, _method, _params}}, state) do
    # Server-initiated requests (sampling, roots) are not supported in v1.
    {:noreply, state}
  end

  def handle_info({:mcp_message, {:notification, _method, _params}}, state) do
    {:noreply, state}
  end

  def handle_info({:mcp_transport_down, reason}, state) do
    state = fail_pending(state, {:transport_down, reason})

    if state.status != :ready do
      reason =
        if state.server.protocol == :auto and elem(state.server.transport, 0) == :stdio,
          do: {:stdio_closed_during_negotiation, :try_explicit_protocol_pin},
          else: {:transport_down, reason}

      report_init_error(state, reason)
    end

    {:stop, :normal, state}
  end

  def handle_info({:EXIT, pid, _reason}, %{transport_pid: pid} = state) do
    state = fail_pending(state, :transport_exited)

    if state.status != :ready do
      report_init_error(state, :transport_exited)
    end

    {:stop, :normal, %{state | transport_pid: nil}}
  end

  def handle_info(_msg, state), do: {:noreply, state}

  @impl true
  def format_status(status) do
    status
    |> Map.replace(:state, %{status: status.state.status, protocol: status.state.protocol})
    |> Map.replace(:message, :redacted)
    |> Map.replace(:log, [])
    |> Map.replace(:reason, :redacted)
  end

  @impl true
  def terminate(_reason, state) do
    if state.init_timer, do: Process.cancel_timer(state.init_timer)
    if state.catalog, do: catalog_failed(state, :client_stopped)
    fail_pending(state, :client_stopped)

    if is_pid(state.transport_pid) and Process.alive?(state.transport_pid),
      do: state.transport_mod.close(state.transport_pid)

    :ok
  end

  defp send_initialize(state) do
    state = %{state | protocol: @protocol_version, status: :initializing}

    params = %{
      "protocolVersion" => @protocol_version,
      "capabilities" => %{},
      "clientInfo" => @client_info
    }

    {state, _id} = send_request(state, "initialize", params, :init)
    state
  end

  defp send_discover(state) do
    state = %{state | protocol: @stateless_version, status: :discovering}
    {state, id} = send_request(state, "server/discover", %{}, :discover)
    timer = Process.send_after(self(), {:mcp_request_timeout, id}, 10_000)
    %{state | timers: Map.put(state.timers, id, timer)}
  end

  defp discover_first?(%{server: %{protocol: @stateless_version}}), do: true
  defp discover_first?(%{server: %{protocol: :auto, transport: {kind, _}}}) when kind != :http_sse, do: true
  defp discover_first?(_), do: false

  defp send_request(state, method, params, kind, headers \\ []) do
    id = state.next_id
    params = request_meta(state, params)
    envelope = JSONRPC.request(id, method, params)

    result =
      if state.transport_mod == Condukt.MCP.Transport.StreamableHttp do
        state.transport_mod.send_message(state.transport_pid, envelope, headers)
      else
        state.transport_mod.send_message(state.transport_pid, envelope)
      end

    case result do
      :ok -> :ok
      {:error, reason} -> send(self(), {:mcp_request_error, id, reason})
    end

    pending = Map.put(state.pending, id, kind)
    {%{state | next_id: id + 1, pending: pending}, id}
  end

  defp send_notification(state, method, params \\ nil) do
    envelope = JSONRPC.notification(method, params)
    state.transport_mod.send_message(state.transport_pid, envelope)
    state
  end

  defp handle_response(:init, {:ok, info}, state) do
    case {valid_initialize(info), is_map(info) && info["protocolVersion"]} do
      {true, version} when version in [@protocol_version, "2024-11-05"] ->
        state = send_notification(%{state | server_info: info, discover_rejection: nil}, "notifications/initialized")
        list_tools(state, %{})

      _ ->
        init_failed(state, :initialize_invalid)
    end
  end

  defp handle_response(:init, {:error, error}, state) do
    init_failed(state, fallback_error(state, {:initialize_failed, safe_error(error)}))
  end

  defp handle_response(:discover, {:ok, result}, state) do
    with :ok <- complete_result(result),
         true <- valid_discovery?(result) do
      capabilities = result["capabilities"]

      identity =
        case result do
          %{"_meta" => %{"io.modelcontextprotocol/serverInfo" => identity}} -> identity
          _ -> nil
        end

      identity = if valid_identity?(identity), do: identity, else: %{"name" => "", "version" => ""}
      info = %{"protocolVersion" => @stateless_version, "capabilities" => capabilities, "serverInfo" => identity}
      info = if result["instructions"], do: Map.put(info, "instructions", result["instructions"]), else: info
      state = %{state | server_info: info, discover_rejection: nil}

      if Map.has_key?(capabilities, "tools"), do: list_tools(state, %{}), else: ready(state)
    else
      _ -> init_failed(state, :discover_invalid)
    end
  end

  defp handle_response(:discover, {:error, error}, state) do
    if state.server.protocol == :auto and elem(state.server.transport, 0) != :http_sse and valid_error?(error) do
      rejection = {:discover_failed, safe_error(error)}
      {:noreply, send_initialize(%{state | discover_rejection: rejection})}
    else
      init_failed(state, {:discover_failed, safe_error(error)})
    end
  end

  defp handle_response(:tools_list, {:ok, %{"tools" => tools}}, %{protocol: protocol} = state)
       when is_list(tools) and protocol != @stateless_version do
    ready(%{state | tools: tools})
  end

  defp handle_response(:tools_list, {:ok, %{"tools" => tools} = result}, state) when is_list(tools) do
    with :ok <- complete_result(result),
         true <- Enum.all?(tools, &valid_tool?/1),
         true <- state.tool_count + length(tools) <= 10_000,
         {:ok, state} <- add_tools(state, tools) do
      next_tools_page(%{state | tool_count: state.tool_count + length(tools)}, result["nextCursor"])
    else
      _ -> init_failed(state, :tools_list_invalid)
    end
  end

  defp handle_response(:tools_list, {:ok, _}, state), do: init_failed(state, :tools_list_invalid)

  defp handle_response(:tools_list, {:error, error}, state),
    do: init_failed(state, {:tools_list_failed, safe_error(error)})

  defp handle_response(:catalog_list, {:ok, %{"tools" => tools} = result}, state) when is_list(tools) do
    catalog = state.catalog
    names = Enum.map(tools, &if(is_map(&1), do: &1["name"]))
    bytes = byte_size(JSON.encode!(result))

    with :ok <- complete_result(result),
         true <- Enum.all?(tools, &valid_tool?/1),
         true <- catalog.count + length(tools) <= 10_000 and catalog.bytes + bytes <= 16 * 1024 * 1024,
         true <-
           length(Enum.uniq(names)) == length(names) and Enum.all?(names, &(not MapSet.member?(catalog.names, &1))),
         {:ok, candidate} <- add_tools(catalog, tools) do
      candidate = %{
        candidate
        | names: MapSet.union(catalog.names, MapSet.new(names)),
          count: catalog.count + length(tools),
          bytes: catalog.bytes + bytes
      }

      state = %{state | catalog: candidate}
      {:noreply, next_catalog_page(state, result["nextCursor"])}
    else
      _ -> {:noreply, catalog_failed(state, :tools_list_invalid)}
    end
  end

  defp handle_response(:catalog_list, {:error, error}, state),
    do: {:noreply, catalog_failed(state, {:tools_list_failed, safe_error(error)})}

  defp handle_response(:catalog_list, _, state), do: {:noreply, catalog_failed(state, :tools_list_invalid)}

  defp handle_response({:call_tool, from, _}, result, state) do
    result = if state.protocol == @stateless_version, do: stateless_tool_result(result), else: result
    GenServer.reply(from, result)
    {:noreply, state}
  end

  defp next_tools_page(state, cursor) when cursor in [nil, ""], do: ready(state)

  defp next_tools_page(state, cursor) when is_binary(cursor) do
    if MapSet.member?(state.cursors, cursor) or state.pages >= 100 do
      init_failed(state, :tools_list_limit)
    else
      list_tools(%{state | cursors: MapSet.put(state.cursors, cursor)}, %{"cursor" => cursor})
    end
  end

  defp next_tools_page(state, _), do: init_failed(state, :tools_list_invalid)

  defp stateless_tool_result({:ok, value}) do
    case complete_tool_result(value) do
      :ok -> {:ok, value}
      error -> error
    end
  end

  defp stateless_tool_result({:error, %{"code" => -32_020}}), do: {:error, :stale_tool_headers}
  defp stateless_tool_result({:error, error}), do: {:error, safe_error(error)}

  defp request_meta(%{protocol: @stateless_version}, params) do
    Map.put(
      params,
      "_meta",
      Map.merge(Map.get(params, "_meta", %{}), %{
        "io.modelcontextprotocol/protocolVersion" => @stateless_version,
        "io.modelcontextprotocol/clientInfo" => @client_info,
        "io.modelcontextprotocol/clientCapabilities" => %{}
      })
    )
  end

  defp request_meta(_, params), do: params

  defp list_tools(state, params) do
    {state, _} = send_request(state, "tools/list", params, :tools_list)
    {:noreply, %{state | status: :listing_tools, pages: state.pages + 1}}
  end

  defp catalog_page(state, params) do
    if System.monotonic_time(:millisecond) >= state.catalog.deadline do
      catalog_failed(state, :refresh_timeout)
    else
      {state, _id} = send_request(state, "tools/list", params, :catalog_list)
      %{state | catalog: %{state.catalog | pages: state.catalog.pages + 1}}
    end
  end

  defp next_catalog_page(state, cursor) when cursor in [nil, ""], do: catalog_ready(state)

  defp next_catalog_page(state, cursor) when is_binary(cursor) do
    catalog = state.catalog

    if catalog.pages >= 100 or MapSet.member?(catalog.cursors, cursor) do
      catalog_failed(state, :tools_list_limit)
    else
      state = %{state | catalog: %{catalog | cursors: MapSet.put(catalog.cursors, cursor)}}
      catalog_page(state, %{"cursor" => cursor})
    end
  end

  defp next_catalog_page(state, _cursor), do: catalog_failed(state, :tools_list_invalid)

  defp catalog_ready(state) do
    catalog = state.catalog
    send(catalog.owner, {:mcp_catalog, catalog.ref, {:ok, catalog.generation, Enum.reverse(catalog.tools)}})
    %{state | catalog: %{catalog | ready: true}}
  end

  defp catalog_failed(state, reason) do
    send(state.catalog.owner, {:mcp_catalog, state.catalog.ref, {:error, reason}})
    discard_catalog(state)
  end

  defp discard_catalog(state) do
    Process.cancel_timer(state.catalog.timer)
    Process.demonitor(state.catalog.monitor, [:flush])

    state =
      Enum.reduce(state.pending, state, fn
        {id, :catalog_list}, acc ->
          cancel_request(acc, id)
          {_, acc} = take_pending(acc, id)
          acc

        _, acc ->
          acc
      end)

    %{state | catalog: nil}
  end

  defp ready(state) do
    Process.cancel_timer(state.init_timer)
    send(state.init_caller, {:"$mcp_ready", self(), :ok})
    tools = if state.protocol == @stateless_version, do: Enum.reverse(state.tools), else: state.tools
    {:noreply, %{state | status: :ready, init_timer: nil, tools: tools}}
  end

  defp init_failed(state, reason) do
    report_init_error(state, reason)
    {:stop, :normal, state}
  end

  defp valid_identity?(%{"name" => name, "version" => version}), do: is_binary(name) and is_binary(version)
  defp valid_identity?(_), do: false

  defp valid_initialize(
         %{"protocolVersion" => version, "capabilities" => capabilities, "serverInfo" => identity} = info
       ) do
    is_binary(version) and is_map(capabilities) and valid_identity?(identity) and
      (is_nil(info["instructions"]) or is_binary(info["instructions"]))
  end

  defp valid_initialize(_), do: false

  defp valid_discovery?(%{"supportedVersions" => versions, "capabilities" => capabilities} = result)
       when is_list(versions) and is_map(capabilities) do
    Enum.all?(versions, &is_binary/1) and @stateless_version in versions and
      (is_nil(result["instructions"]) or is_binary(result["instructions"])) and
      (not Map.has_key?(capabilities, "tools") or is_map(capabilities["tools"]))
  end

  defp valid_discovery?(_), do: false

  defp valid_tool?(%{"name" => name, "inputSchema" => schema} = tool),
    do: is_binary(name) and is_map(schema) and (not Map.has_key?(tool, "description") or is_binary(tool["description"]))

  defp valid_tool?(_), do: false
  defp valid_error?(%{"code" => code, "message" => message}), do: is_integer(code) and is_binary(message)
  defp valid_error?(_), do: false
  defp safe_error(%{"code" => code}) when is_integer(code), do: %{"code" => code, "message" => "MCP request rejected"}
  defp safe_error(_), do: :invalid_rpc_error
  defp stateless_rejection?({:discover_failed, %{"code" => code}}), do: code in [-32_020, -32_021, -32_022]
  defp stateless_rejection?(_), do: false

  defp fallback_error(state, reason) do
    if stateless_rejection?(state.discover_rejection),
      do: state.discover_rejection,
      else: reason
  end

  defp complete_result(%{"resultType" => "input_required"}), do: {:error, :unsupported_input_required}
  defp complete_result(%{"resultType" => type}) when type != "complete", do: {:error, :unsupported_result_type}
  defp complete_result(result) when is_map(result), do: :ok
  defp complete_result(_), do: {:error, :invalid_result}

  defp complete_tool_result(result) do
    with :ok <- complete_result(result),
         true <- not Map.has_key?(result, "isError") or is_boolean(result["isError"]),
         true <-
           not Map.has_key?(result, "content") or
             (is_list(result["content"]) and Enum.all?(result["content"], &valid_content?/1)) do
      :ok
    else
      false -> {:error, :invalid_result}
      error -> error
    end
  end

  defp valid_content?(%{"type" => "text", "text" => text}), do: is_binary(text)
  defp valid_content?(%{"type" => "text"}), do: false
  defp valid_content?(%{"type" => type}) when is_binary(type), do: true
  defp valid_content?(_), do: false

  defp add_tools(state, tools) do
    Enum.reduce_while(tools, {:ok, state}, fn tool, {:ok, acc} ->
      with false <- Map.has_key?(acc.headers, tool["name"]),
           {:ok, bindings} <- bindings(state, tool) do
        {:cont, {:ok, %{acc | tools: [tool | acc.tools], headers: Map.put(acc.headers, tool["name"], bindings)}}}
      else
        true ->
          {:halt, {:error, :duplicate_tool}}

        {:error, _} ->
          Logger.warning("Excluded MCP tool with invalid HTTP header annotations")
          {:cont, {:ok, acc}}
      end
    end)
  end

  defp bindings(%{protocol: @stateless_version, server: %{transport: {:streamable_http, _}}}, tool),
    do: HttpHeaders.bindings(tool["inputSchema"])

  defp bindings(_, _), do: {:ok, []}

  defp tool_headers(%{protocol: @stateless_version, server: %{transport: {:streamable_http, _}}} = state, name, args) do
    case Map.fetch(state.headers, name) do
      {:ok, bindings} -> HttpHeaders.tool_headers(bindings, args)
      :error -> {:error, :unknown_tool}
    end
  end

  defp tool_headers(_, _, _), do: {:ok, []}

  defp take_pending(state, id) do
    {kind, pending} = Map.pop(state.pending, id)
    {timer, timers} = Map.pop(state.timers, id)
    if timer, do: Process.cancel_timer(timer)

    case kind do
      {:call_tool, _, monitor} -> Process.demonitor(monitor, [:flush])
      _ -> :ok
    end

    {kind, %{state | pending: pending, timers: timers}}
  end

  defp cancel_request(state, id) do
    if function_exported?(state.transport_mod, :cancel_request, 2),
      do: state.transport_mod.cancel_request(state.transport_pid, id)
  end

  defp normalize_tool_result(%{"isError" => true} = result, policy) do
    {:error, render_content(result, policy)}
  end

  defp normalize_tool_result(%{"content" => _} = result, policy) do
    {:ok, render_content(result, policy)}
  end

  defp normalize_tool_result(other, _policy), do: {:ok, other}

  defp render_content(%{"content" => parts}, policy) when is_list(parts) do
    parts
    |> Images.mcp_content(policy)
    |> Enum.map(&render_content_part/1)
    |> Enum.reject(&is_nil/1)
    |> case do
      [] -> ""
      [single] -> single
      many -> Enum.join(many, "\n")
    end
  end

  defp render_content(other, _policy), do: other

  defp render_content_part(%{"type" => "text", "text" => text}) when is_binary(text), do: text
  defp render_content_part(part), do: JSON.encode!(part)

  defp report_init_error(state, reason) do
    send(state.init_caller, {:"$mcp_ready", self(), {:error, reason}})
  end

  defp fail_pending(state, reason) do
    Enum.each(state.timers, fn {_id, timer} -> Process.cancel_timer(timer) end)

    Enum.each(state.pending, fn
      {_id, {:call_tool, from, monitor}} ->
        Process.demonitor(monitor, [:flush])
        GenServer.reply(from, {:error, reason})

      _ ->
        :ok
    end)

    %{state | pending: %{}, timers: %{}}
  end
end
