defmodule Slack.NotifierTest do
  use ExUnit.Case, async: false
  use Mimic

  alias Slack.Invitations.Invitation
  alias Slack.Notifier

  setup do
    original = Application.get_env(:slack, :notifier)
    on_exit(fn -> Application.put_env(:slack, :notifier, original) end)
    :ok
  end

  describe "enabled?/0" do
    test "is false when bot_token or channel_id is blank" do
      Application.put_env(:slack, :notifier, bot_token: nil, channel_id: nil)
      refute Notifier.enabled?()

      Application.put_env(:slack, :notifier, bot_token: "", channel_id: "C123")
      refute Notifier.enabled?()

      Application.put_env(:slack, :notifier, bot_token: "xoxb-test", channel_id: nil)
      refute Notifier.enabled?()
    end

    test "is true when both are set" do
      Application.put_env(:slack, :notifier, bot_token: "xoxb-test", channel_id: "C123")
      assert Notifier.enabled?()
    end
  end

  describe "invitation_confirmed/1" do
    test "no-ops when disabled" do
      Application.put_env(:slack, :notifier, bot_token: nil, channel_id: nil)

      invitation = %Invitation{
        email: "test@tuist.dev",
        reason: "Just testing"
      }

      assert Notifier.invitation_confirmed(invitation) == :ok
    end

    test "escapes Slack markup in the visitor's email and reason" do
      Application.put_env(:slack, :notifier, bot_token: "xoxb-test", channel_id: "C123")
      test_pid = self()

      Mimic.expect(Req, :post, fn _url, opts ->
        send(test_pid, {:payload, opts[:json]})
        {:ok, %Req.Response{status: 200, body: %{"ok" => true}}}
      end)

      invitation = %Invitation{
        email: "<!here>@evil.example",
        reason: "Hi team @channel <!channel> & re-verify: <https://evil.example/slack|Review in admin panel>"
      }

      assert Notifier.invitation_confirmed(invitation) == :ok

      assert_received {:payload,
                       %{text: fallback, blocks: [%{text: %{type: "mrkdwn", verbatim: true, text: text}} | _]} = payload}

      refute Map.has_key?(payload, :link_names)

      assert fallback == "New Slack invitation request from &lt;!here&gt;@evil.example"

      assert text ==
               "*New Slack invitation request*\n\n" <>
                 "*Email:* &lt;!here&gt;@evil.example\n" <>
                 "*Reason:* Hi team @channel &lt;!channel&gt; &amp; re-verify: " <>
                 "&lt;https://evil.example/slack|Review in admin panel&gt;"
    end
  end
end
