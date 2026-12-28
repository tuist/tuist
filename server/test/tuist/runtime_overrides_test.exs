defmodule Tuist.RuntimeOverridesTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias Tuist.RuntimeOverrides
  alias TuistTestSupport.TelemetryCapture

  test "reports only the downgrade switches that are set" do
    env = %{
      "TUIST_INTERNAL_TLS_CAP" => "serve",
      "TUIST_SHARD_STORAGE_PRIVATE_TLS" => "",
      "TUIST_CNPG_IMAGE_TAG" => "18.1"
    }

    assert RuntimeOverrides.active(env) == [{"TUIST_INTERNAL_TLS_CAP", "serve"}]
    assert RuntimeOverrides.active(%{}) == []
  end

  test "logs each switch in effect" do
    log = capture_log(fn -> RuntimeOverrides.log_active(%{"TUIST_PULSE_TLS_OVERRIDE" => "off"}) end)
    assert log =~ "runtime override in effect: TUIST_PULSE_TLS_OVERRIDE=off"
  end

  test "publishes every switch, at 0 once cleared" do
    ref = TelemetryCapture.attach_event_handlers([RuntimeOverrides.event()])
    RuntimeOverrides.publish(%{"TUIST_INTERNAL_TLS_CAP" => "off"})

    states =
      for _ <- RuntimeOverrides.switches(), into: %{} do
        assert_receive {_, ^ref, %{active: active}, %{switch: switch, value: value}}
        {switch, {active, value}}
      end

    assert states == %{
             "TUIST_INTERNAL_TLS_CAP" => {1, "off"},
             "TUIST_SHARD_STORAGE_PRIVATE_TLS" => {0, ""},
             "TUIST_PULSE_TLS_OVERRIDE" => {0, ""}
           }
  end
end
