defmodule Tuist.MCP.Events.CallbackTest do
  use ExUnit.Case, async: true
  use Mimic

  alias Tuist.MCP.Events.Callback
  alias Tuist.OAuth2.SSRFGuard

  @secret "whsec_MDEyMzQ1Njc4OWFiY2RlZjAxMjM0NTY3ODlhYmNkZWY="

  setup :set_mimic_from_context

  test "accepts only Standard Webhooks secrets of the required length" do
    assert Callback.valid_secret?(@secret)
    refute Callback.valid_secret?("whsec_c2hvcnQ=")
    refute Callback.valid_secret?("not-a-secret")
  end

  test "signs the message ID, attempt timestamp, and exact body bytes" do
    assert Callback.sign("evt_123", 1_700_000_000, ~s({"type":"test_case.marked_flaky"}), @secret) ==
             "v1,2BKyEseVfhiGm5WQZw2iBIT2bf+QxU+MR23LgB9p0x4="
  end

  test "stops a callback that keeps the connection open" do
    stub(SSRFGuard, :pin, fn _url -> {:ok, "https://203.0.113.10/events", "example.com"} end)
    stub(SSRFGuard, :connect_options, fn _host -> [] end)
    stub(Req, :post, fn _url, _options -> Process.sleep(to_timeout(second: 10)) end)

    assert {:error, :timeout} =
             Callback.post("https://example.com/events", @secret, "sub_1", "evt_1", "{}")
  end

  test "verification echoes challenges and reports only defined failure categories" do
    stub(SSRFGuard, :pin, fn _url -> {:ok, "https://203.0.113.10/events", "example.com"} end)
    stub(SSRFGuard, :connect_options, fn _host -> [] end)

    expect(Req, :post, fn _url, options ->
      %{"challenge" => challenge} = JSON.decode!(options[:body])
      refute options[:redirect]
      {:ok, %Req.Response{status: 200, body: %{"challenge" => challenge}}}
    end)

    assert :ok = Callback.verify("https://example.com/events", @secret, "sub_1")

    for {response, category} <- [
          {{:ok, %Req.Response{status: 200, body: "wrong challenge"}}, :challenge_failed},
          {{:ok, %Req.Response{status: 302}}, :challenge_failed},
          {{:ok, %Req.Response{status: 403, body: "private endpoint response"}}, :http_4xx},
          {{:ok, %Req.Response{status: 503}}, :http_5xx},
          {{:error, %Req.TransportError{reason: :timeout}}, :timeout},
          {{:error, %Req.TransportError{reason: :econnrefused}}, :connection_refused},
          {{:error, %Req.TransportError{reason: {:tls_alert, :unknown_ca}}}, :tls_error}
        ] do
      expect(Req, :post, fn _url, _options -> response end)
      assert {:error, ^category} = Callback.verify("https://example.com/events", @secret, "sub_1")
    end
  end

  test "returns callback task errors without exiting the caller" do
    stub(SSRFGuard, :pin, fn _url -> raise "failed to resolve callback" end)

    assert {:error, {%RuntimeError{message: "failed to resolve callback"}, _stacktrace}} =
             Callback.post("https://example.com/events", @secret, "sub_1", "evt_1", "{}")
  end
end
