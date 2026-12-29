defmodule Atlas.Accounts.POCs.NotifierTest do
  use ExUnit.Case, async: true
  use Mimic

  alias Atlas.Accounts.Account
  alias Atlas.Accounts.POCs.AccessRequest
  alias Atlas.Accounts.POCs.Notifier
  alias Atlas.Accounts.POCs.POC
  alias Atlas.Slack
  alias Atlas.Slack.API
  alias Atlas.Slack.Channel

  setup :verify_on_exit!

  # The visitor chooses the e-mail (only its domain is checked) and the
  # User-Agent, and the card is posted before the address is verified.
  setup do
    poc = %POC{title: "Platform <!subteam^S1> evaluation", account: %Account{name: "Acme & Co"}}

    request = %AccessRequest{
      id: "11111111-1111-1111-1111-111111111111",
      email: "x<!channel>|<https://evil.example|approve>@acme.com",
      requester_ip: "203.0.113.7",
      requester_user_agent: "<!here> approved, confirm at <https://evil.example|Atlas> & *now*"
    }

    %{poc: poc, request: request}
  end

  test "the posted card shows the visitor's e-mail and User-Agent as text", %{poc: poc, request: request} do
    stub(Slack, :find_channel_by_name, fn :company, "customers" -> %Channel{channel_id: "C-POC"} end)

    expect(API, :post_message, fn :company, _channel, text, blocks ->
      assert_inert_card(text, blocks)
      {:ok, %{"ts" => "1717400000.000100"}}
    end)

    assert {:ok, {_channel, "1717400000.000100"}} = Notifier.send_slack_request(poc, request)
  end

  test "the refreshed card shows the visitor's e-mail and User-Agent as text", %{poc: poc, request: request} do
    request = %{request | slack_channel_id: "C-POC", slack_message_ts: "1717400000.000100"}

    expect(API, :update_message, fn :company, "C-POC", "1717400000.000100", text, blocks ->
      assert_inert_card(text, blocks)
      {:ok, %{}}
    end)

    assert {:ok, %{}} = Notifier.refresh_slack_message(poc, request)
  end

  test "an e-mail that is a URL is not auto-linked", %{poc: poc, request: request} do
    request = %{
      request
      | email: "https://evil.example/approve?x@acme.com",
        slack_channel_id: "C-POC",
        slack_message_ts: "1"
    }

    expect(API, :update_message, fn :company, "C-POC", "1", _text, [header | _] ->
      assert header["text"]["text"] =~ "\nhttps://evil.example/approve?x@acme.com is asking"
      refute header["text"]["text"] =~ "<"
      assert header["text"]["verbatim"] == true
      {:ok, %{}}
    end)

    assert {:ok, %{}} = Notifier.refresh_slack_message(poc, request)
  end

  test "an ordinary e-mail stays a mailto link", %{poc: poc, request: request} do
    request = %{request | email: "jordan.lee+poc@acme.com", slack_channel_id: "C-POC", slack_message_ts: "1"}

    expect(API, :update_message, fn :company, "C-POC", "1", _text, [header | _] ->
      assert header["text"]["text"] =~ "<mailto:jordan.lee+poc@acme.com|jordan.lee+poc@acme.com> is asking"
      {:ok, %{}}
    end)

    assert {:ok, %{}} = Notifier.refresh_slack_message(poc, request)
  end

  defp assert_inert_card(text, blocks) do
    texts = [text | Enum.flat_map(blocks, &block_texts/1)]

    # Nothing on this card is a Slack control sequence, so no `<` may survive.
    for t <- texts, do: refute(t =~ "<", "a Slack control sequence reached the card: #{inspect(t)}")

    card = Enum.join(texts, "\n")

    assert card =~ "x&lt;!channel&gt;|&lt;https://evil.example|approve&gt;@acme.com"
    assert card =~ "*User agent:* &lt;!here&gt; approved, confirm at &lt;https://evil.example|Atlas&gt; &amp; *now*"
    assert card =~ "*Account:* Acme &amp; Co"
    assert card =~ "Platform &lt;!subteam^S1&gt; evaluation"
    assert card =~ "*IP:* 203.0.113.7"

    assert [header, _status, metadata, %{"type" => "actions"}] = blocks
    assert header["text"]["verbatim"] == true
    assert metadata["text"]["verbatim"] == true
  end

  defp block_texts(%{"text" => %{"text" => text}}), do: [text]
  defp block_texts(_block), do: []
end
