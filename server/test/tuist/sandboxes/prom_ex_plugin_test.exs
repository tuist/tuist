defmodule Tuist.Sandboxes.PromExPluginTest do
  use ExUnit.Case, async: true
  use Mimic

  alias Tuist.Environment
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.PromExPlugin

  setup do
    test_pid = self()
    handler_id = {__MODULE__, make_ref()}

    :telemetry.attach(
      handler_id,
      [:tuist, :sandboxes, :stranded],
      fn _event, measurements, _metadata, _config -> send(test_pid, {:stranded, measurements.count}) end,
      nil
    )

    on_exit(fn -> :telemetry.detach(handler_id) end)

    stub(Environment, :web?, fn -> true end)
    stub(Sandboxes, :stranded_sandboxes, fn -> %{"node-a" => 3, "node-b" => 2} end)
    :ok
  end

  describe "publish_stranded/1" do
    test "publishes nothing from a web pod that has not had time to sync node presence" do
      # A fresh pod sees no daemon connected and would count every sandbox.
      PromExPlugin.publish_stranded(to_timeout(second: 30))

      refute_received {:stranded, _}
    end

    test "publishes the stranded count once the pod has been up long enough" do
      PromExPlugin.publish_stranded(to_timeout(minute: 3))

      assert_received {:stranded, 5}
    end
  end
end
