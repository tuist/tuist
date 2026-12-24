defmodule LuftServer.Plugins.Logic do
  @moduledoc """
  Runs a plugin's Lua in its own process, which can only compute and ask this
  one for records. Four limits hold together: a work budget and call depth
  inside the VM, a heap cap and a deadline on the process, and a cap on record
  calls in `LuftServer.Plugins.Records`. Files, the network, the operating
  system and loading more code are not there to call.

  Shipped plugins depend on every `luft` function and limit: add and raise, but
  never remove or lower.
  """

  alias LuftServer.Plugins.Records

  @functions ~w(get list create update delete)
  @limits %{
    "instructions" => 5_000_000,
    "call_depth" => 200,
    "heap_words" => 8_388_608,
    "string_bytes" => 4_000_000,
    "milliseconds" => 5_000,
    "source_bytes" => 65_536,
    "result_bytes" => 65_536,
    "table_elements" => 100_000,
    "decoded_values" => 50_000
  }

  def functions, do: @functions
  def limits, do: @limits

  @doc """
  Runs `sources` in order, then calls the function at `path` with `args`.
  Answers `{:ok, result, records}`, or `{:error, message}` for the plugin's
  author, or `{:error, reason}` when storage failed.
  """
  def call(sources, path, args, records, context, result_bytes \\ @limits["result_bytes"]) do
    run(records, result_bytes, fn lua ->
      lua = Enum.reduce(sources, prepare(lua, context), &load/2)

      if function?(lua, path) do
        {args, lua} = Enum.map_reduce(args, lua, &encode/2)

        case Lua.call_function(lua, path, args) do
          {:ok, results, lua} -> {:ok, lua |> Lua.decode!(List.first(results)) |> plain()}
          {:error, exception, _lua} -> {:error, message(exception)}
        end
      else
        {:error, "The logic has no function #{Enum.join(path, ".")}."}
      end
    end)
  end

  @doc "The function names in a top-level table such as `actions`, without calling any."
  def names(sources, table, records, context) do
    run(records, @limits["result_bytes"], fn lua ->
      lua = Enum.reduce(sources, prepare(lua, context), &load/2)

      case Lua.get!(lua, [table]) do
        entries when is_list(entries) ->
          {:ok, for({name, _} when is_binary(name) <- entries, do: name)}

        _ ->
          {:ok, []}
      end
    end)
  end

  defp prepare(lua, context) do
    lua =
      lua |> Lua.set!(["actions"], %{}) |> Lua.set!(["migrate"], %{}) |> Lua.set!(["tests"], %{})

    # The library's print writes to the server's output.
    lua = Lua.set!(lua, ["print"], fn _ -> [] end)
    lua = Lua.set!(lua, ["luft", "user_id"], context.user_id)
    lua = Lua.set!(lua, ["luft", "now"], context.now)
    lua = Lua.set!(lua, ["luft", "today"], String.slice(context.now, 0, 10))
    names = MapSet.new(@functions ++ ~w(supports user_id now today))
    lua = Lua.set!(lua, ["luft", "supports"], fn args -> [List.first(args) in names] end)

    Enum.reduce(@functions, lua, fn name, lua ->
      Lua.set!(lua, ["luft", name], fn args, lua ->
        args = lua |> Lua.decode_list!(args) |> Enum.map(&plain/1)

        case ask(name, args) do
          {:ok, value} ->
            {value, lua} = encode(value, lua)
            {[value], lua}

          {:error, message} ->
            raise Lua.RuntimeException, message
        end
      end)
    end)
  end

  defp load({name, source}, lua) do
    {_, lua} = Lua.eval!(lua, source, source: name, decode: false)
    lua
  end

  defp function?(lua, path) do
    lua |> Lua.get!(path, decode: false) |> is_tuple()
  rescue
    _ -> false
  end

  # The Lua process owns nothing: records and the storage connection stay here,
  # so killing it for a limit cannot leave either half used.
  defp run(records, result_bytes, fun) do
    owner = self()
    ref = make_ref()

    {pid, monitor} =
      :erlang.spawn_opt(
        fn ->
          Process.put(:plugin_owner, {owner, ref})
          send(owner, {ref, :done, evaluate(fun, result_bytes)})
        end,
        [
          :monitor,
          {:max_heap_size,
           %{
             size: @limits["heap_words"],
             kill: true,
             error_logger: false,
             include_shared_binaries: true
           }}
        ]
      )

    try do
      serve(records, ref, monitor, System.monotonic_time(:millisecond) + @limits["milliseconds"])
    after
      Process.exit(pid, :kill)
      Process.demonitor(monitor, [:flush])
      drain(ref)
    end
  end

  defp evaluate(fun, result_bytes) do
    result =
      fun.(
        Lua.new(
          max_instructions: @limits["instructions"],
          max_call_depth: @limits["call_depth"],
          max_string_bytes: @limits["string_bytes"],
          max_table_elements: @limits["table_elements"],
          max_decode_nodes: @limits["decoded_values"]
        )
      )

    # One long string can appear in a table thousands of times and only takes
    # memory once written out, so measure before encoding.
    with {:ok, value} <- result,
         true <- measure(value, result_bytes) >= 0,
         {:ok, json} <- Jason.encode(value),
         true <- byte_size(json) <= result_bytes do
      {:ok, value}
    else
      {:error, message} when is_binary(message) -> {:error, message}
      false -> {:error, "The result is longer than #{result_bytes} bytes."}
      _ -> {:error, "The result can only hold text, numbers, booleans and tables of them."}
    end
  rescue
    exception -> {:error, message(exception)}
  end

  defp measure(_value, left) when left < 0, do: left
  defp measure(value, left) when is_binary(value), do: left - byte_size(value)
  defp measure(value, left) when is_list(value), do: Enum.reduce(value, left, &measure/2)

  defp measure(value, left) when is_map(value) do
    Enum.reduce(value, left, fn {key, value}, left -> measure(value, measure(key, left)) end)
  end

  defp measure(_value, left), do: left - 1

  defp serve(records, ref, monitor, deadline) do
    receive do
      {^ref, :ask, pid, name, args} ->
        case Records.call(records, name, args) do
          {status, value, records} ->
            send(pid, {ref, {status, value}})
            serve(records, ref, monitor, deadline)
        end

      {^ref, :done, {:ok, value}} ->
        {:ok, value, records}

      {^ref, :done, {:error, message}} ->
        {:error, message}

      {:DOWN, ^monitor, :process, _, :killed} ->
        {:error, "The logic used too much memory."}

      {:DOWN, ^monitor, :process, _, _} ->
        {:error, "The logic stopped unexpectedly."}
    after
      max(0, deadline - System.monotonic_time(:millisecond)) ->
        {:error, "The logic took longer than #{div(@limits["milliseconds"], 1_000)} seconds."}
    end
  catch
    {:storage, reason} -> {:error, reason}
  end

  defp ask(name, args) do
    {owner, ref} = Process.get(:plugin_owner)
    send(owner, {ref, :ask, self(), name, args})

    receive do
      {^ref, answer} -> answer
    end
  end

  defp drain(ref) do
    receive do
      {^ref, _, _} -> drain(ref)
      {^ref, _, _, _, _} -> drain(ref)
    after
      0 -> :ok
    end
  end

  defp encode(value, lua), do: Lua.encode!(lua, value)

  # Lua has one table type: 1..n keys are a list, and so is an empty table.
  # The library answers entries in no particular order.
  defp plain(entries) when is_list(entries) do
    sorted = Enum.sort_by(entries, &elem(&1, 0))

    if sorted |> Enum.with_index(1) |> Enum.all?(fn {{key, _}, i} -> key === i end),
      do: Enum.map(sorted, fn {_, value} -> plain(value) end),
      else: Map.new(entries, fn {key, value} -> {to_string(key), plain(value)} end)
  end

  defp plain(value), do: value

  defp message(exception) do
    exception
    |> Exception.message()
    |> String.replace(~r/\e\[[0-9;]*m/, "")
    |> String.replace_prefix("Lua runtime error: ", "")
    |> String.trim()
    |> String.slice(0, 1_000)
  end
end
