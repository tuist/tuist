defmodule Atlas.Ingestion.BufferTest do
  use ExUnit.Case, async: true
  use Mimic

  alias Atlas.Engineering.Errors.DropAlerter
  alias Atlas.Ingestion.Buffer
  alias Atlas.IngestRepo

  setup :verify_on_exit!

  test "a tick delivered during a manual flush cannot start a second timer cycle" do
    {:ok, state} =
      Buffer.init(
        name: __MODULE__,
        insert_sql: "",
        insert_opts: [],
        header: "",
        max_buffer_size: 1024,
        flush_interval_ms: 0
      )

    assert_receive stale, 1_000
    {:reply, :ok, state} = Buffer.handle_call(:flush, nil, state)
    assert {:noreply, ^state} = Buffer.handle_info(stale, state)
    assert_receive current, 1_000
    assert {:noreply, %{timer: next}} = Buffer.handle_info(current, state)
    assert next != state.timer
  end

  test "keeps events through a failed flush and writes all of them on the retry" do
    test_pid = self()

    expect(IngestRepo, :query!, fn _, _, _ -> raise DBConnection.ConnectionError, "connection refused" end)

    expect(IngestRepo, :query!, fn _, [_header | rows], _ ->
      send(test_pid, {:inserted, IO.iodata_to_binary(rows)})
      %{}
    end)

    expect(DropAlerter, :report_flush_failure, fn __MODULE__, 5, %DBConnection.ConnectionError{}, 0 -> :ok end)
    reject(&DropAlerter.report_buffer_drop/4)

    state = start(max_buffer_size: 1, flush_interval_ms: 1_000)

    # Reaching the size threshold flushes at once; that flush fails.
    {:noreply, state} = Buffer.handle_cast({:insert, "first"}, state)
    # While the retry is pending, a full buffer waits for the backoff.
    {:noreply, state} = Buffer.handle_cast({:insert, "second"}, state)
    refute_received {:inserted, _}

    retry = state.timer
    assert Process.read_timer(retry) > 1_000
    {:noreply, state} = Buffer.handle_info({:timeout, retry, :tick}, state)

    assert_received {:inserted, "firstsecond"}
    assert Process.read_timer(state.timer) <= 1_000
  end

  test "drops and reports writes beyond the retention cap while ClickHouse is down" do
    test_pid = self()

    expect(IngestRepo, :query!, fn _, _, _ -> raise DBConnection.ConnectionError, "connection refused" end)

    expect(IngestRepo, :query!, fn _, [_header | rows], _ ->
      send(test_pid, {:inserted, IO.iodata_to_binary(rows)})
      %{}
    end)

    stub(DropAlerter, :report_flush_failure, fn _, _, _, _ -> :ok end)
    expect(DropAlerter, :report_buffer_drop, fn __MODULE__, 1, 4, :buffer_full -> :ok end)

    state = start(max_buffer_size: 1024, max_retained_size: 10)

    {:noreply, state} = Buffer.handle_cast({:insert, "12345"}, state)
    {:reply, :ok, state} = Buffer.handle_call(:flush, nil, state)
    {:noreply, state} = Buffer.handle_cast({:insert, "6789"}, state)
    {:noreply, state} = Buffer.handle_cast({:insert, "abcd"}, state)
    {:reply, :ok, _state} = Buffer.handle_call(:flush, nil, state)

    assert_received {:inserted, "123456789"}
  end

  test "reports how long flushes have been failing, from the first failure until one succeeds" do
    test_pid = self()
    stub(IngestRepo, :query!, fn _, _, _ -> raise DBConnection.ConnectionError, "connection refused" end)
    stub(DropAlerter, :report_flush_failure, fn _, _, _, outage_ms -> send(test_pid, {:outage, outage_ms}) end)

    state = start(max_buffer_size: 1024)
    {:noreply, state} = Buffer.handle_cast({:insert, "row"}, state)
    {:reply, :ok, state} = Buffer.handle_call(:flush, nil, state)
    assert_received {:outage, 0}

    # Pretend the first failure was two minutes ago.
    state = %{state | failing_since: state.failing_since - :timer.minutes(2)}
    {:reply, :ok, state} = Buffer.handle_call(:flush, nil, state)
    assert_received {:outage, outage_ms}
    assert outage_ms >= :timer.minutes(2)

    stub(IngestRepo, :query!, fn _, _, _ -> %{} end)
    {:reply, :ok, state} = Buffer.handle_call(:flush, nil, state)

    stub(IngestRepo, :query!, fn _, _, _ -> raise DBConnection.ConnectionError, "connection refused" end)
    {:noreply, state} = Buffer.handle_cast({:insert, "row"}, state)
    {:reply, :ok, _state} = Buffer.handle_call(:flush, nil, state)
    assert_received {:outage, 0}
  end

  defp start(opts) do
    {:ok, state} =
      Buffer.init(Keyword.merge([name: __MODULE__, insert_sql: "", insert_opts: [], header: ""], opts))

    state
  end
end
