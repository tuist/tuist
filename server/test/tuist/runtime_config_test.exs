defmodule Tuist.RuntimeConfigTest do
  use ExUnit.Case, async: true
  use Mimic

  alias Tuist.Environment

  test "insights access takes precedence over the legacy reporting setting" do
    for {insights, legacy, enabled} <- [
          {nil, nil, false},
          {nil, "true", true},
          {nil, "TRUE", false},
          {"true", nil, true},
          {"true", "false", true},
          {"false", "true", false},
          {"", "true", false},
          {"TRUE", "true", false},
          {" true", "true", false},
          {"1", "true", false}
        ] do
      stub(System, :get_env, fn
        "TUIST_NETWORK_TRUSTED_REPORT_PUBLISHING" -> legacy
        name -> Mimic.call_original(System, :get_env, [name])
      end)

      stub(System, :get_env, fn
        "TUIST_NETWORK_TRUSTED_INSIGHTS_ACCESS", default -> insights || default
        name, default -> Mimic.call_original(System, :get_env, [name, default])
      end)

      config = Config.Reader.read!(Path.expand("../../config/runtime.exs", __DIR__), env: :test, target: :host)
      configured = config[:tuist][:network_trusted_report_publishing]

      assert configured == enabled
      assert Environment.network_trusted_report_publishing_enabled?(false, configured) == enabled
      refute Environment.network_trusted_report_publishing_enabled?(true, configured)
    end
  end

  test "credential-free report limits accept only positive integers" do
    read = fn bytes, multiplier ->
      stub(System, :get_env, fn
        "TUIST_NETWORK_TRUSTED_INSIGHTS_MAX_BODY_BYTES" -> bytes
        "TUIST_NETWORK_TRUSTED_INSIGHTS_LIMIT_MULTIPLIER" -> multiplier
        name -> Mimic.call_original(System, :get_env, [name])
      end)

      Config.Reader.read!(Path.expand("../../config/runtime.exs", __DIR__), env: :test, target: :host)[:tuist]
    end

    config = read.(nil, "")
    refute Keyword.has_key?(config, :network_trusted_insights_max_body_bytes)
    refute Keyword.has_key?(config, :network_trusted_insights_limit_multiplier)

    config = read.("20000000", "3")
    assert config[:network_trusted_insights_max_body_bytes] == 20_000_000
    assert config[:network_trusted_insights_limit_multiplier] == 3

    for {bytes, multiplier} <- [{"0", nil}, {"20MB", nil}, {nil, "-1"}, {nil, "1.5"}] do
      assert_raise RuntimeError, ~r/must be a positive integer/, fn -> read.(bytes, multiplier) end
    end
  end
end
