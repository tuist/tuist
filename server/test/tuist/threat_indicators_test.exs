defmodule Tuist.ThreatIndicatorsTest do
  use ExUnit.Case, async: true
  use Mimic

  import ExUnit.CaptureLog

  alias Tuist.ThreatIndicators

  test "default threat rules survive release configuration serialization" do
    config = Config.Reader.read!(Path.expand("../../config/config.exs", __DIR__), env: :prod, target: :host)
    rules = config[:tuist][:threat_indicator_rules]

    assert {:ok, serialized} = Mix.Utils.consultable(rules)
    {:ok, tokens, _} = serialized |> IO.iodata_to_binary() |> Kernel.<>(".") |> String.to_charlist() |> :erl_scan.string()
    assert {:ok, ^rules} = :erl_parse.parse_term(tokens)
  end

  test "ignores malformed configuration without failing detection" do
    for rules <- [
          nil,
          "not rules",
          %{},
          [{:user_agent, []} | :improper],
          [user_agent: "not a rule list"],
          [user_agent: [{"scanner", "not a matcher"}]],
          [user_agent: [{"scanner", ["scanner" | :improper]}]],
          [user_agent: [{"scanner", %Regex{source: "scanner", opts: [:invalid]}}]]
        ] do
      stub(Tuist.Environment, :threat_indicator_rules, fn -> rules end)

      assert ThreatIndicators.request_indicators("scanner", "/", "203.0.113.9") == []
      assert ThreatIndicators.name_indicator("scanner") == nil
      assert ThreatIndicators.email_indicator("scanner@example.com") == nil
    end
  end

  test "keeps valid rules beside invalid labels, fields, values and regexes" do
    stub(Tuist.Environment, :threat_indicator_rules, fn ->
      [
        {:unknown_field, [{"scanner", ~r/scanner/}]},
        {:user_agent,
         [
           {"bad-label", ~r/scanner/},
           {String.duplicate("x", 65), ~r/scanner/},
           {:not_a_string, ~r/scanner/},
           {"bad_values", ["scanner", 123]},
           {"uppercase_values", ["SCANNER"]},
           {"invalid_unicode", [<<255>>]},
           {"broken_regex", %Regex{source: "[", opts: ""}},
           {"scanner", ~r/scanner/i}
         ]},
        {:name, [{"probe", ["scanner"]}]},
        {:email, [{"actor", ["scanner@example.com"]}]}
      ]
    end)

    log =
      capture_log(fn ->
        assert ThreatIndicators.request_indicators("Scanner", "/", nil) == ["user_agent:scanner"]
      end)

    assert log =~ "invalid threat indicator configuration ignored"
    refute log =~ "bad-label"
    refute log =~ "scanner@example.com"
    assert ThreatIndicators.name_indicator("Scanner") == "name:probe"
    assert ThreatIndicators.email_indicator("SCANNER@example.com") == "email:actor"
  end

  test "uses current configured rules and supports replacing or disabling them" do
    stub(Tuist.Environment, :threat_indicator_rules, fn ->
      [
        user_agent: [{"new_scanner", ~r/another-scanner\/v\d+/i}],
        path: [{"new_canary", ~r{^/new-canary/}}],
        address: [{"new_source", ["203.0.113.9"]}],
        name: [{"new_probe", ~r/^newprobe-\d+$/}],
        email: [{"new_actor", ["scanner@example.com"]}]
      ]
    end)

    assert ThreatIndicators.request_indicators("Another-Scanner/v2", "/new-canary/x", "203.0.113.9") ==
             ["user_agent:new_scanner", "path:new_canary", "address:new_source"]

    assert ThreatIndicators.name_indicator("newprobe-12") == "name:new_probe"
    assert ThreatIndicators.email_indicator("SCANNER@example.com") == "email:new_actor"
    assert ThreatIndicators.request_indicators("norma/0.4", "/", nil) == []
    assert ThreatIndicators.name_indicator("ordinary") == nil
    assert ThreatIndicators.email_indicator("other@example.com") == nil

    stub(Tuist.Environment, :threat_indicator_rules, fn -> [] end)
    assert ThreatIndicators.request_indicators("Another-Scanner/v2", "/new-canary/x", "203.0.113.9") == []
    assert ThreatIndicators.name_indicator("newprobe-12") == nil
    assert ThreatIndicators.email_indicator("scanner@example.com") == nil
  end

  describe "request_indicators/3" do
    test "flags the ARTEX user agents, canary paths and source addresses from the Bitrise report" do
      for user_agent <- [
            "pentest-probe-i5938/1.0",
            "Mozilla/5.0 (compatible; authorized-pentest/tuist-readonly)",
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) research-readonly",
            "Mozilla/5.0 (research; read-only; pentest)",
            "Mozilla/5.0 (compatible; authorized-security-research)",
            "tuist-pentest-probe/1.0 (authorized read-only)"
          ] do
        assert "user_agent:pentest_label" in ThreatIndicators.request_indicators(user_agent, "/", nil), user_agent
      end

      assert ThreatIndicators.request_indicators("norma/0.4", "/en/docs", nil) == ["user_agent:norma"]
      assert ThreatIndicators.request_indicators(nil, "/_i6084_probe_missing", nil) == ["path:canary"]
      assert ThreatIndicators.request_indicators(nil, "/nope-1774", nil) == ["path:canary"]
      assert ThreatIndicators.request_indicators("curl/7.88.1", "/", "118.100.234.120") == ["address:actor"]
    end

    test "leaves ordinary clients, agents and MCP census bots alone" do
      for user_agent <- [
            nil,
            "curl/7.88.1",
            "tuist/4.120.0",
            "normal/0.4",
            "norma/0.41",
            "EveryMCP-Probe/1.0 (+https://everymcp.ai/probe)",
            "agent-world-probe/py-0.95 (research; MCP census)",
            "alalanet-prober/1.0 (+https://alalanet.com/prober)"
          ] do
        assert ThreatIndicators.request_indicators(user_agent, "/tuist/tuist", "203.0.113.7") == [], inspect(user_agent)
      end

      for path <- ["/tuist/i871-probe", "/_i12_probe_x", "/blog/nope-12", "/x/nope-1774x"] do
        assert ThreatIndicators.request_indicators(nil, path, nil) == [], path
      end
    end
  end

  describe "name_indicator/1" do
    test "flags intent-id, throw-away probe and published actor names" do
      for name <- [
            "i871-probe",
            "i901a",
            "i1170certs",
            "i3694canary",
            "I1655nodeopt",
            "i1170den2",
            "i1170den3",
            "i1246net2",
            "i1246net3"
          ] do
        assert ThreatIndicators.name_indicator(name) == "name:intent_id", name
      end

      for name <- ["pentestprobe-1d2bf9", "pentest-probe-v2-mbjlcuxr", "idor-probe-812", "pqp390718", "probe3196914374"] do
        assert ThreatIndicators.name_indicator(name) == "name:probe", name
      end

      assert ThreatIndicators.name_indicator("Auwiqns") == "name:actor"
    end

    test "leaves ordinary names alone, including ones that contain probe or start with i and digits" do
      for name <- [
            "tuist",
            "ios",
            "i18n",
            "i18n-tools",
            "i3",
            "ios-probe-tests",
            "probe",
            "probe12345",
            "my-probe1234567",
            "i1234567",
            "i871-probe-runner-tests",
            "i386",
            "i686-linux",
            "i7000",
            "i123",
            nil
          ] do
        assert ThreatIndicators.name_indicator(name) == nil, inspect(name)
      end
    end
  end

  describe "email_indicator/1" do
    test "flags the probe sign-up pattern and the published actor email" do
      assert ThreatIndicators.email_indicator("pentest-probe-1d2bf9@maxxspace.com") == "email:probe"
      assert ThreatIndicators.email_indicator("pentestprobeq7m4z2@olipii.com") == "email:probe"
      assert ThreatIndicators.email_indicator("WanYYJ999@gmail.com") == "email:actor"
      assert ThreatIndicators.email_indicator("jane@pentest-probe.example.com") == nil
      assert ThreatIndicators.email_indicator("jane@example.com") == nil
    end
  end

  describe "principal/1" do
    test "is stable across case and whitespace, distinct per email and never the email itself" do
      principal = ThreatIndicators.principal("Bot@Example.com ")

      assert principal == ThreatIndicators.principal("bot@example.com")
      assert principal =~ ~r/\A[0-9a-f]{16}\z/
      refute principal == ThreatIndicators.principal("bot2@example.com")
      assert ThreatIndicators.principal(nil) == nil
    end

    test "is not derived from the session secret directly and is omitted without a secret" do
      secret = Tuist.Environment.secret_key_base()
      email = "bot@example.com"

      refute ThreatIndicators.principal(email) ==
               :hmac |> :crypto.mac(:sha256, secret, email) |> binary_part(0, 8) |> Base.encode16(case: :lower)

      stub(Tuist.Environment, :secret_key_base, fn -> nil end)
      assert ThreatIndicators.principal(email) == nil
    end
  end

  describe "client_address/1" do
    test "keeps IPv4 and IPv6 addresses and drops anything else" do
      assert ThreatIndicators.client_address("203.0.113.7") == "203.0.113.7"
      assert ThreatIndicators.client_address("2001:db8::1") == "2001:db8::1"

      for value <- ["spoofed-ip", "1.2.3.4 auth_principal=00", "", nil] do
        assert ThreatIndicators.client_address(value) == nil, inspect(value)
      end
    end
  end
end
