defmodule Atlas.Ingestion.Buffer do
  @moduledoc """
  Per-table GenServer that buffers RowBinary ClickHouse writes and flushes
  them in batches on size, time, or shutdown.

  Ported from Hive. A flush that cannot reach ClickHouse keeps the batch
  and retries it with exponential backoff (capped at
  `:max_retry_interval_ms`), so a ClickHouse restart or reschedule loses
  nothing. Each failed attempt is reported to `DropAlerter` as a
  `:flush_failure`, with how long flushes have been failing. Retained data is bounded by `:max_retained_size`:
  once the buffer holds that many bytes, new writes are dropped and
  reported as a `:buffer_drop`. A batch ClickHouse itself rejects with a
  non-transient `Ch.Error` is dropped rather than retried, so one bad row
  cannot stall ingestion, and so is a batch still unflushed at shutdown.
  """

  use GenServer

  alias Atlas.Engineering.Errors.DropAlerter
  alias Atlas.IngestRepo

  require Logger

  @default_max_retained_size 64 * 1024 * 1024
  @default_max_retry_interval_ms 30_000

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.fetch!(opts, :name))
  end

  def insert(server, row_binary) do
    if sync_writes?() do
      GenServer.call(server, {:insert_and_flush, row_binary}, :infinity)
    else
      GenServer.cast(server, {:insert, row_binary})
    end
  end

  def flush(server) do
    GenServer.call(server, :flush, :infinity)
  end

  @impl true
  def init(opts) do
    buffer = opts[:buffer] || []
    flush_interval_ms = opts[:flush_interval_ms] || default_flush_interval_ms()

    Process.flag(:trap_exit, true)
    timer = :erlang.start_timer(flush_interval_ms, self(), :tick)

    {:ok,
     %{
       buffer: buffer,
       timer: timer,
       name: Keyword.fetch!(opts, :name),
       insert_sql: Keyword.fetch!(opts, :insert_sql),
       insert_opts: Keyword.fetch!(opts, :insert_opts),
       header: Keyword.fetch!(opts, :header),
       buffer_size: IO.iodata_length(buffer),
       buffer_count: length(buffer),
       failures: 0,
       failing_since: nil,
       max_buffer_size: opts[:max_buffer_size] || default_max_buffer_size(),
       max_retained_size: opts[:max_retained_size] || default_max_retained_size(),
       flush_interval_ms: flush_interval_ms,
       max_retry_interval_ms: opts[:max_retry_interval_ms] || @default_max_retry_interval_ms
     }}
  end

  @impl true
  def handle_cast({:insert, row_binary}, state) do
    state = append(state, row_binary)

    # While a retry is pending, wait for its backoff instead of hammering
    # ClickHouse on every write.
    if state.failures == 0 and state.buffer_size >= state.max_buffer_size do
      Logger.notice("#{state.name} buffer full, flushing to ClickHouse")
      Process.cancel_timer(state.timer, info: false)
      {:noreply, state |> flush_buffer() |> schedule()}
    else
      {:noreply, state}
    end
  end

  @impl true
  def handle_info({:timeout, ref, :tick}, %{timer: ref} = state) do
    {:noreply, state |> flush_buffer() |> schedule()}
  end

  def handle_info({:timeout, _, :tick}, state), do: {:noreply, state}

  @impl true
  def handle_call({:insert_and_flush, row_binary}, _from, state) do
    {:reply, :ok, state |> append(row_binary) |> flush_buffer()}
  end

  @impl true
  def handle_call(:flush, _from, state) do
    Process.cancel_timer(state.timer, info: false)
    {:reply, :ok, state |> flush_buffer() |> schedule()}
  end

  @impl true
  def terminate(_reason, %{name: name} = state) do
    Logger.notice("Flushing #{name} buffer before shutdown...")

    case do_flush(state) do
      :ok -> :ok
      {:error, :retry, _error} -> drop(state, :shutdown)
      {:error, :rejected, error} -> drop(state, error)
    end
  end

  defp append(state, row_binary) do
    size = byte_size(row_binary)

    if state.buffer_size + size > state.max_retained_size do
      DropAlerter.report_buffer_drop(state.name, 1, size, :buffer_full)

      Logger.error(
        "#{state.name} holds #{state.buffer_size} byte(s), its #{state.max_retained_size}-byte cap. " <>
          "Dropping #{size} byte(s).",
        domain: [:atlas_errors]
      )

      state
    else
      %{
        state
        | buffer: [state.buffer | row_binary],
          buffer_size: state.buffer_size + size,
          buffer_count: state.buffer_count + 1
      }
    end
  end

  defp flush_buffer(state) do
    case do_flush(state) do
      :ok ->
        clear(state)

      {:error, :retry, _error} ->
        %{state | failures: state.failures + 1, failing_since: state.failing_since || now_ms()}

      {:error, :rejected, error} ->
        drop(state, error)
        clear(state)
    end
  end

  defp clear(state), do: %{state | buffer: [], buffer_size: 0, buffer_count: 0, failures: 0, failing_since: nil}

  defp now_ms, do: System.monotonic_time(:millisecond)

  defp schedule(state) do
    %{state | timer: :erlang.start_timer(next_flush_in(state), self(), :tick)}
  end

  defp next_flush_in(%{failures: 0, flush_interval_ms: interval}), do: interval

  defp next_flush_in(%{failures: failures} = state) do
    min(max(state.flush_interval_ms, 1) * Integer.pow(2, min(failures, 20)), state.max_retry_interval_ms)
  end

  defp drop(state, cause) do
    DropAlerter.report_buffer_drop(state.name, state.buffer_count, state.buffer_size, cause)

    Logger.error("#{state.name} dropped #{state.buffer_size} byte(s): #{drop_reason(cause)}.",
      domain: [:atlas_errors]
    )
  end

  defp do_flush(%{buffer: []}), do: :ok

  defp do_flush(state) do
    %{
      buffer: buffer,
      buffer_size: buffer_size,
      insert_opts: insert_opts,
      insert_sql: insert_sql,
      header: header,
      name: name
    } = state

    Logger.notice("Flushing #{buffer_size} byte(s) RowBinary from #{name}")

    try do
      insert!(insert_sql, [header | buffer], insert_opts)
      :ok
    rescue
      error ->
        if rejected?(error) do
          {:error, :rejected, error}
        else
          outage_ms = if state.failing_since, do: now_ms() - state.failing_since, else: 0
          DropAlerter.report_flush_failure(name, buffer_size, error, outage_ms)

          Logger.error(
            "#{name} flush failed: #{inspect(error.__struct__)}. Keeping #{buffer_size} byte(s) to retry.",
            domain: [:atlas_errors]
          )

          {:error, :retry, error}
        end
    end
  end

  # ClickHouse rejects a batch whose rows fall in more than 100 partitions, and
  # would reject the same rows on every retry, so they are inserted without that
  # limit. The other error with code 252, a table with too many unmerged parts,
  # clears by itself and is left to the retry.
  defp insert!(insert_sql, data, insert_opts) do
    IngestRepo.query!(insert_sql, data, insert_opts)
  rescue
    error in Ch.Error ->
      case error do
        %{code: 252, message: "Code: 252. DB::Exception: Too many partitions" <> _} ->
          settings = [throw_on_max_partitions_per_insert_block: 0]
          IngestRepo.query!(insert_sql, data, Keyword.put(insert_opts, :settings, settings))

        _ ->
          reraise error, __STACKTRACE__
      end
  end

  # ClickHouse answered and refused the batch, so retrying would fail the
  # same way. Codes for overload or a table that is still starting
  # (TIMEOUT_EXCEEDED, TOO_MANY_SIMULTANEOUS_QUERIES, MEMORY_LIMIT_EXCEEDED,
  # TABLE_IS_READ_ONLY, TOO_MANY_PARTS) pass, so those batches are retried.
  defp rejected?(%Ch.Error{code: code}) when is_integer(code), do: code not in [159, 202, 241, 242, 252]
  defp rejected?(_error), do: false

  defp drop_reason(:buffer_full), do: "buffer cap reached"
  defp drop_reason(:shutdown), do: "ClickHouse unreachable at shutdown"
  defp drop_reason(%module{}), do: "ClickHouse rejected the batch (#{inspect(module)})"

  defp default_flush_interval_ms do
    :atlas
    |> Application.get_env(IngestRepo, [])
    |> Keyword.get(:flush_interval_ms, 2_000)
  end

  defp default_max_buffer_size do
    :atlas
    |> Application.get_env(IngestRepo, [])
    |> Keyword.get(:max_buffer_size, 1_048_576)
  end

  defp default_max_retained_size do
    :atlas
    |> Application.get_env(IngestRepo, [])
    |> Keyword.get(:max_retained_buffer_size, @default_max_retained_size)
  end

  defp sync_writes? do
    case Application.get_env(:atlas, IngestRepo) do
      config when is_list(config) -> Keyword.get(config, :sync_writes, false)
      _ -> false
    end
  end
end
