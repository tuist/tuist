defmodule TuistWeb.Plugs.ThreatIndicatorPlugTest do
  use ExUnit.Case, async: true
  use Mimic

  import ExUnit.CaptureLog
  import Plug.Conn
  import Plug.Test

  alias TuistWeb.Plugs.ThreatIndicatorPlug

  test "bad rules cannot fail static or routed responses" do
    stub(Tuist.Environment, :threat_indicator_rules, fn ->
      [user_agent: [{"bad", "not a matcher"}], path: :invalid]
    end)

    static = :get |> conn("/favicon.ico") |> put_req_header("user-agent", "scanner") |> TuistWeb.Endpoint.call([])
    assert static.status == 200

    routed = :get |> conn("/ready") |> put_req_header("user-agent", "scanner") |> TuistWeb.Endpoint.call([])
    assert routed.status == 200
  end

  test "detects fingerprints on a successfully served static file with request correlation" do
    log =
      capture_log([level: :warning], fn ->
        conn =
          :get
          |> conn("/favicon.ico")
          |> put_req_header("user-agent", "norma/0.4")
          |> Map.put(:remote_ip, {74, 211, 97, 67})
          |> TuistWeb.Endpoint.call([])

        assert conn.status == 200
        assert conn.halted
        assert conn.resp_body != ""
      end)

    assert log =~ "threat_indicator=user_agent:norma"
    assert log =~ "threat_indicator=address:actor"
    assert log =~ "request_path=/favicon.ico"
    assert log =~ ~r/request_id=\S+/
  end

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
    assert log =~ "client_address=127.0.0.1"
    refute log =~ "74.211.97.67"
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
