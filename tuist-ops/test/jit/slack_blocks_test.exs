defmodule TuistOps.JIT.SlackBlocksTest do
  use ExUnit.Case, async: true

  alias TuistOps.JIT.Elevation
  alias TuistOps.JIT.Request
  alias TuistOps.JIT.SlackBlocks

  describe "encode_value/1 + decode_value/1" do
    test "round-trips request id + requester slack id" do
      req = %Request{id: 42, requester_slack_id: "U123"}
      assert SlackBlocks.encode_value(req) == "42:U123"
      assert SlackBlocks.decode_value("42:U123") == {:ok, 42, "U123"}
    end

    test "decode rejects malformed values" do
      assert SlackBlocks.decode_value("not-an-id:U123") == :error
      assert SlackBlocks.decode_value("noseparator") == :error
    end
  end

  describe "GitHub admin cards" do
    test "name the target GitHub account instead of a cluster group" do
      req = %Request{
        id: 7,
        requester_slack_id: "U123",
        target_group: "github:org-admin",
        github_login: "esnunes",
        intent: "fix branch protection",
        ttl_seconds: 900,
        expires_at: ~U[2026-10-06 12:00:00Z]
      }

      [%{text: %{text: text}} | _] = SlackBlocks.pending(req)
      assert text =~ "GitHub admin elevation request"
      assert text =~ "<https://github.com/esnunes|esnunes>"
      refute text =~ "Group:"
    end
  end

  describe "pending/1" do
    test "carries the requester slack id in the Approve button value" do
      req = sample_request()
      [_, _, %{elements: elements}] = SlackBlocks.pending(req)
      approve = Enum.find(elements, &(&1.action_id == "approve"))
      assert approve.value == "#{req.id}:#{req.requester_slack_id}"
    end

    test "includes a Deny button alongside Approve" do
      [_, _, %{elements: elements}] = SlackBlocks.pending(sample_request())
      assert Enum.any?(elements, &(&1.action_id == "approve"))
      assert Enum.any?(elements, &(&1.action_id == "deny"))
    end

    test "shows the 'cannot self-approve' hint by default" do
      [_, %{elements: [%{text: hint}]}, _] = SlackBlocks.pending(sample_request())
      assert hint =~ "cannot approve their own request"
    end

    test "suppresses the 'cannot self-approve' hint when policy allows it" do
      [_, %{elements: [%{text: hint}]}, _] =
        SlackBlocks.pending(sample_request(), self_approval_allowed?: true)

      refute hint =~ "cannot approve their own request"
    end

    test "shows the intent as text, so it cannot forge lines, mentions or links" do
      # Slash-command text as Slack delivers it: "&" already escaped, mentions
      # and links as <...> sequences.
      req = %{
        sample_request()
        | intent:
            "fix &amp; restart\n*Approver:* <@U_OWNER|pedro> <!here> <https://evil.example|ticket>"
      }

      [%{text: section} | _] = SlackBlocks.pending(req)

      assert section.verbatim

      assert section.text =~
               "*Intent:* fix &amp; restart *Approver:* &lt;@U_OWNER|pedro&gt; &lt;!here&gt; " <>
                 "&lt;https://evil.example|ticket&gt;\n"

      refute section.text =~ ~r/\n\*Approver:\*/

      [%{text: closed}] = SlackBlocks.closed(req, "denied")
      assert closed.verbatim
      assert closed.text =~ "*Intent:* fix &amp; restart *Approver:* &lt;@U_OWNER|pedro&gt;"
    end
  end

  describe "active/2" do
    test "renders a Revoke button carrying the elevation id" do
      req = sample_request()
      elev = %Elevation{id: 7, expires_at: DateTime.add(DateTime.utc_now(), 900, :second)}
      [_, _, %{elements: [revoke]}] = SlackBlocks.active(req, elev)
      assert revoke.action_id == "revoke"
      assert revoke.value == "7"
    end
  end

  describe "closed/3" do
    test "renders only a section block (no actions, terminal state)" do
      blocks = SlackBlocks.closed(sample_request(), "denied")
      assert length(blocks) == 1
      [block] = blocks
      assert block.type == "section"
    end
  end

  defp sample_request do
    %Request{
      id: 1,
      requester_slack_id: "U_ALICE",
      approver_slack_id: nil,
      target_group: "group:tuist-production-write",
      intent: "Restart deploy/tuist-tuist-server in tuist namespace",
      ttl_seconds: 900,
      slack_channel_id: "C_APPROVALS",
      slack_message_ts: nil,
      expires_at: DateTime.add(DateTime.utc_now(), 600, :second)
    }
  end
end
