defmodule TuistCommon.Ingestion.BufferTest do
  use ExUnit.Case, async: true

  alias TuistCommon.Ingestion.Buffer

  test "a tick delivered during a manual flush cannot start a second timer cycle" do
    {:ok, state} =
      Buffer.init(
        otp_app: :tuist_common,
        repo: __MODULE__,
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
end
