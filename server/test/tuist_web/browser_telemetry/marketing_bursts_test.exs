defmodule TuistWeb.BrowserTelemetry.MarketingBurstsTest do
  use TuistTestSupport.Cases.DataCase, async: true

  alias Tuist.Repo

  # Exercise the Pulse query itself against a transaction-local PostgreSQL fixture.
  setup do
    Repo.query!("CREATE TEMP TABLE tuist_web_logs (timestamp timestamptz, body text) ON COMMIT DROP")

    rows =
      for id <- 1..40,
          page = if(id <= 20, do: "pricing", else: "blog"),
          report <- [
            "kind=event event_name=session_start",
            "kind=measurement context_rum_surface=marketing context_rum_authentication=anonymous lcp=900",
            "kind=event event_name=faro.performance.navigation event_data_responseStatus=#{if id <= 20, do: 200, else: 404}"
          ] do
        "app_environment=prod browser_name=Firefox browser_language=fr session_id=#{id} page_url=https://tuist.dev/#{page} #{report}"
      end

    Repo.query!("INSERT INTO tuist_web_logs SELECT now() - interval '1 hour', unnest($1::text[])", [rows])
    :ok
  end

  defp bursts do
    "../../../lib/tuist_web/browser_telemetry/marketing_bursts.sql"
    |> Path.expand(__DIR__)
    |> File.read!()
    |> Repo.query!()
    |> Map.fetch!(:rows)
  end

  test "one cohort across marketing pages, independent of speed, browser profile and replays" do
    Repo.query!("INSERT INTO tuist_web_logs SELECT * FROM tuist_web_logs")
    assert [[_, "Firefox", "fr", 40, 20, 0, 0, 0]] = bursts()
    Repo.query!("DELETE FROM tuist_web_logs WHERE body LIKE '%session_id=1 %'")
    assert bursts() == []
  end

  test "delayed interaction or continued browsing vetoes the cohort" do
    for signal <- ["inp=250", "page_url=https://tuist.dev/contact"] do
      Repo.query!("INSERT INTO tuist_web_logs VALUES (now() - interval '10 minutes', $1)", [
        "app_environment=prod session_id=2 kind=measurement #{signal}"
      ])

      assert bursts() == []
      Repo.query!("DELETE FROM tuist_web_logs WHERE timestamp > now() - interval '30 minutes'")
    end
  end

  test "requires distinct anonymous marketing sessions with enough successful navigations" do
    for {field, replacement} <- [
          {"anonymous", "authenticated"},
          {"marketing", "docs"},
          {"session_id=1 ", "session_id=unknown "},
          {"responseStatus=200", "responseStatus=500"},
          {"browser_language=fr", "browser_language=es"}
        ] do
      Repo.query!("UPDATE tuist_web_logs SET body = replace(body, $1, $2) WHERE body LIKE '%session_id=1 %'", [
        field,
        replacement
      ])

      assert bursts() == []
      Repo.query!("UPDATE tuist_web_logs SET body = replace(body, $1, $2)", [replacement, field])
    end
  end

  test "requires a mature five-minute burst" do
    Repo.query!("UPDATE tuist_web_logs SET timestamp = now() - interval '54 minutes' WHERE body LIKE '%session_id=1 %'")
    assert bursts() == []
    Repo.query!("UPDATE tuist_web_logs SET timestamp = now() - interval '56 minutes' WHERE body LIKE '%session_id=1 %'")
    assert [[_, "Firefox", "fr", 40, 20, 0, 0, 0]] = bursts()
    Repo.query!("UPDATE tuist_web_logs SET timestamp = now() - interval '10 minutes'")
    assert bursts() == []
  end
end
