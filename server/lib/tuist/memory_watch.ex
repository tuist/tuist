defmodule Tuist.MemoryWatch do
  @moduledoc """
  Logs the processes holding the most memory when the container nears its
  memory limit, so an out-of-memory kill names what filled the memory.

  Every second it reads the container's working set, the figure the kubelet
  kills a pod by: the cgroup's usage minus its inactive file cache. Above
  `threshold` of the cgroup's limit it logs, once per `cooldown`, the
  `:erlang.memory/0` breakdown and the `top` processes by heap and by the
  off-heap binaries they reference. Each process is named by what runs in it
  (registered name, initial call, current function and the stack's functions
  with their arities) and never by its data: no arguments, state, messages or
  process dictionary, which hold customer data.

  Without a cgroup memory limit (outside a container) it does nothing.
  """
  use GenServer

  require Logger

  @interval to_timeout(second: 1)
  @cooldown to_timeout(minute: 1)
  @threshold 0.75
  @top 10
  @stack_depth 12

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @impl true
  def init(opts) do
    state = %{
      read: Keyword.get(opts, :read, &read_cgroup/0),
      interval: Keyword.get(opts, :interval, @interval),
      cooldown: Keyword.get(opts, :cooldown, @cooldown),
      threshold: Keyword.get(opts, :threshold, @threshold),
      top: Keyword.get(opts, :top, @top),
      last_logged_at: nil
    }

    case state.read.() do
      {:ok, _usage, _limit} ->
        {:ok, state, {:continue, :check}}

      :error ->
        Logger.info("Memory watch is off: no cgroup memory limit to read")
        :ignore
    end
  end

  @impl true
  def handle_continue(:check, state), do: check(state)

  @impl true
  def handle_info(:check, state), do: check(state)

  defp check(state) do
    state =
      with {:ok, usage, limit} <- state.read.(),
           true <- usage >= state.threshold * limit,
           true <- cooled_down?(state) do
        log_snapshot(usage, limit, state.top)
        %{state | last_logged_at: System.monotonic_time(:millisecond)}
      else
        _ -> state
      end

    Process.send_after(self(), :check, state.interval)
    {:noreply, state}
  end

  defp cooled_down?(%{last_logged_at: nil}), do: true

  defp cooled_down?(%{last_logged_at: at, cooldown: cooldown}), do: System.monotonic_time(:millisecond) - at >= cooldown

  defp log_snapshot(usage, limit, top) do
    processes =
      for pid <- Process.list(), info = Process.info(pid, [:memory, :binary]), info != nil do
        %{pid: pid, heap: info[:memory], binary: binary_bytes(info[:binary])}
      end

    largest =
      (processes |> Enum.sort_by(& &1.heap, :desc) |> Enum.take(top)) ++
        (processes |> Enum.sort_by(& &1.binary, :desc) |> Enum.take(top))

    lines =
      largest
      |> Enum.uniq_by(& &1.pid)
      |> Enum.map(&describe/1)
      |> Enum.reject(&is_nil/1)

    beam = Enum.map_join(:erlang.memory(), " ", fn {kind, bytes} -> "#{kind}=#{mib(bytes)}" end)

    Logger.warning(
      "Memory at #{mib(usage)} of #{mib(limit)} MiB (#{round(usage * 100 / limit)}%). BEAM MiB: #{beam}. " <>
        "#{length(processes)} processes; the largest by heap and by referenced binaries:\n" <>
        Enum.join(lines, "\n")
    )
  end

  defp binary_bytes(binaries) when is_list(binaries), do: Enum.reduce(binaries, 0, fn {_, size, _}, sum -> sum + size end)
  defp binary_bytes(_), do: 0

  # Only what code runs in the process, never its data.
  defp describe(%{pid: pid, heap: heap, binary: binary}) do
    case Process.info(pid, [:registered_name, :initial_call, :current_stacktrace, :message_queue_len, :dictionary]) do
      nil ->
        nil

      info ->
        initial_call =
          case List.keyfind(info[:dictionary], :"$initial_call", 0) do
            {_, mfa} -> mfa
            nil -> info[:initial_call]
          end

        stack =
          info[:current_stacktrace]
          |> Enum.take(@stack_depth)
          |> Enum.map_join(" < ", fn {module, function, arity, _location} -> mfa({module, function, arity}) end)

        "#{inspect(pid)} heap=#{mib(heap)}MiB binary=#{mib(binary)}MiB queue=#{info[:message_queue_len]} " <>
          "name=#{registered_name(info[:registered_name])} initial=#{mfa(initial_call)} stack=#{stack}"
    end
  end

  defp registered_name([]), do: "-"
  defp registered_name(name), do: inspect(name)

  defp mfa({module, function, arity}) when is_integer(arity), do: "#{inspect(module)}.#{function}/#{arity}"
  defp mfa({module, function, args}) when is_list(args), do: "#{inspect(module)}.#{function}/#{length(args)}"
  defp mfa(_), do: "-"

  defp mib(bytes), do: Float.round(bytes / 1_048_576, 1)

  # cgroup v2, then v1. The working set leaves out inactive file cache, as the kubelet does.
  defp read_cgroup do
    with {:ok, usage, limit, stat, inactive_key} <- read_cgroup_files(),
         {limit, ""} <- Integer.parse(limit),
         {usage, ""} <- Integer.parse(usage) do
      {:ok, max(usage - inactive_file(stat, inactive_key), 0), limit}
    else
      _ -> :error
    end
  end

  defp read_cgroup_files do
    v2 = "/sys/fs/cgroup"
    v1 = "/sys/fs/cgroup/memory"

    with {:error, _} <- read_files(v2, "memory.current", "memory.max", "inactive_file"),
         {:error, _} <- read_files(v1, "memory.usage_in_bytes", "memory.limit_in_bytes", "total_inactive_file") do
      :error
    end
  end

  defp read_files(dir, usage_file, limit_file, inactive_key) do
    with {:ok, usage} <- File.read(Path.join(dir, usage_file)),
         {:ok, limit} <- File.read(Path.join(dir, limit_file)),
         {:ok, stat} <- File.read(Path.join(dir, "memory.stat")) do
      {:ok, String.trim(usage), String.trim(limit), stat, inactive_key}
    end
  end

  defp inactive_file(stat, key) do
    Enum.find_value(String.split(stat, "\n"), 0, fn line ->
      case String.split(line, " ") do
        [^key, value] -> String.to_integer(value)
        _ -> nil
      end
    end)
  end
end
