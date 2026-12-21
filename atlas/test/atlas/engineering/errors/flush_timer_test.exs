defmodule Atlas.Engineering.Errors.FlushTimerTest do
  use ExUnit.Case, async: true

  alias Atlas.Engineering.Errors.DropAlerter
  alias Atlas.Engineering.Errors.IssueCoalescer
  alias Atlas.Engineering.Errors.KeyTouches

  for server <- [IssueCoalescer, KeyTouches, DropAlerter] do
    test "#{inspect(server)} ignores a tick delivered during a manual flush" do
      server = unquote(server)
      {:ok, state} = server.init(flush_interval_ms: 0)
      assert_receive stale, 1_000
      {:reply, :ok, state} = server.handle_call(:flush, nil, state)
      assert {:noreply, ^state} = server.handle_info(stale, state)
      assert_receive current, 1_000
      assert {:noreply, %{timer: next}} = server.handle_info(current, state)
      assert next != state.timer
    end
  end
end
