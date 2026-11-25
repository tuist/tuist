defmodule TuistWeb.Plugs.ThreatIndicatorPlugTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog
  import Plug.Conn
  import Plug.Test

  alias TuistWeb.Plugs.ThreatIndicatorPlug

  test "logs a request carrying an ARTEX user agent and canary path, and lets it through" do
    log =
      capture_log([level: :warning], fn ->
        conn =
          :get
          |> conn("/_i6084_probe_missing")
          |> put_req_header("user-agent", "pentest-probe-i5938/1.0")
          |> ThreatIndicatorPlug.call([])

        refute conn.halted
      end)

    assert log =~ "threat_indicator=user_agent:pentest_label"
    assert log =~ "threat_indicator=path:canary"
    assert log =~ "request_path=/_i6084_probe_missing"
  end

  test "does not log a forwarded-for value that is not an address" do
    log =
      capture_log([level: :warning], fn ->
        :get
        |> conn("/_i6084_probe_missing")
        |> put_req_header("x-forwarded-for", "x client_address=74.211.97.67")
        |> ThreatIndicatorPlug.call([])
      end)

    assert log =~ "threat_indicator=path:canary"
    refute log =~ "client_address="
    refute log =~ "address:actor"
  end

  test "logs nothing for an ordinary request" do
    log =
      capture_log([level: :warning], fn ->
        :get |> conn("/tuist/tuist") |> put_req_header("user-agent", "tuist/4.120.0") |> ThreatIndicatorPlug.call([])
      end)

    refute log =~ "threat indicator observed"
  end
end
