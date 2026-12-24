defmodule TuistWeb.BodyDiskLimiter do
  @moduledoc """
  Caps how many bytes of request bodies one node keeps on disk at a time.

  `TuistWeb.Plugs.DeflateBodyReader` writes a body past its first 1MB to a
  temporary file while it arrives, and so do file writes to a sandbox and, on
  hosted servers, artifact uploads. Kubernetes evicts a pod that passes its
  ephemeral-storage limit, which cuts every request it serves, so past the cap a
  body gets a 503 with `Retry-After` instead.

  A caller reserves each piece before writing it. Only bytes that arrived
  count, so opening connections, or announcing a large `Content-Length`, takes
  nothing from others. There is no line to wait in: a caller refused while it
  waited would keep what it already wrote. One client address may hold half of
  the cap, so it alone cannot keep everyone else out; two together still can,
  and one IPv6 client may have many.

  The default leaves room under the managed pods' 20Gi limit
  (`infra/helm/tuist/values-managed-common.yaml`) for a repository checkout,
  which can take about 8GB, and for logs.

  Sandbox files and artifacts of up to 1MB are not counted, and neither are
  artifacts on self-hosted servers, which may take single files larger than the
  cap. The cap can be passed briefly while refused files are being deleted.

  What a caller holds is given back when it calls `release/1` or dies. When the
  limiter is not running, bodies are written without a cap.
  """
  use GenServer

  require Logger

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))

  @doc """
  Reserves `bytes` more for the calling process, on top of what it holds.
  Until it releases, all of it counts against the `owner` it first named.
  Returns `:ok`, or `{:error, :overloaded}` when they do not fit under the cap
  or under the half of it that `owner`, a client address, may hold. A refused
  caller holds nothing any more and must delete what it wrote.
  """
  def reserve(name \\ __MODULE__, bytes, owner) do
    with {:error, :overloaded} = error <- GenServer.call(name, {:reserve, bytes, owner}, :infinity) do
      Logger.warning("Refused a request body: the node keeps too many bytes of request bodies on disk")
      error
    end
  catch
    :exit, _reason -> :ok
  end

  @doc "Gives back everything the calling process holds. Call it once the file is gone."
  def release(name \\ __MODULE__) do
    GenServer.call(name, :release, :infinity)
  catch
    :exit, _reason -> :ok
  end

  @doc """
  Reads and drops up to `remaining` more bytes of a refused body. A client still
  sending when the connection closes may never see the response.
  """
  def discard_body(conn, remaining) when remaining > 0 do
    case Plug.Conn.read_body(conn, length: 1_048_576, read_length: 65_536, read_timeout: 30_000) do
      {:more, bytes, conn} when bytes != "" -> discard_body(conn, remaining - byte_size(bytes))
      {:error, _reason} -> conn
      {_status, _bytes, conn} -> conn
    end
  end

  def discard_body(conn, _remaining), do: conn

  @impl true
  def init(opts) do
    {:ok, %{limit: Keyword.get(opts, :limit_bytes, 8_000_000_000), used: 0, holders: %{}, owners: %{}}}
  end

  @impl true
  def handle_call({:reserve, bytes, owner}, {pid, _tag}, state) do
    {ref, owner, held} = Map.get(state.holders, pid, {nil, owner, 0})
    owned = Map.get(state.owners, owner, 0) + bytes

    if state.used + bytes > state.limit or owned > div(state.limit, 2) do
      # Freed here, not by a later `release/1`: when many uploads meet the cap at
      # once, the others are already in the mailbox and would all be refused.
      {:reply, {:error, :overloaded}, free(state, pid)}
    else
      ref = ref || Process.monitor(pid)

      {:reply, :ok,
       %{
         state
         | used: state.used + bytes,
           holders: Map.put(state.holders, pid, {ref, owner, held + bytes}),
           owners: Map.put(state.owners, owner, owned)
       }}
    end
  end

  def handle_call(:release, {pid, _tag}, state), do: {:reply, :ok, free(state, pid)}

  @impl true
  def handle_info({:DOWN, _ref, :process, pid, _reason}, state), do: {:noreply, free(state, pid)}

  defp free(state, pid) do
    case Map.pop(state.holders, pid) do
      {nil, _holders} ->
        state

      {{ref, owner, bytes}, holders} ->
        Process.demonitor(ref, [:flush])
        %{state | used: state.used - bytes, holders: holders, owners: give_back(state.owners, owner, bytes)}
    end
  end

  defp give_back(owners, owner, bytes) do
    case owners do
      %{^owner => ^bytes} -> Map.delete(owners, owner)
      %{^owner => owned} -> %{owners | owner => owned - bytes}
    end
  end
end
