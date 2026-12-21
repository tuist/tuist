defmodule Atlas.MCP.Tools.RequestHostSSHTest do
  use Atlas.MCP.ToolCase
  use Mimic

  alias Atlas.MCP
  alias Atlas.MCP.Tools.RequestHostSSH
  alias Atlas.TuistOps

  setup :verify_on_exit!

  @moduletag :tmp_dir

  @request %{
    "env" => "production",
    "machine" => "tuist-tuist-rack-fleet-ber1-runner-b03",
    "thread_id" => "T-01a1a731-7e97-70e1-8d68-468b02fbb096",
    "intent" => "Find what fills the data volume on ber1-runner-b03",
    "duration_minutes" => 30,
    "public_key" => "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBCmJgXiUKpuu1YX6YdhwIy6JBg/lx+sfy8AZfdrshiq orb"
  }

  setup %{tmp_dir: tmp_dir} do
    token_path = Path.join(tmp_dir, "token")
    File.write!(token_path, "atlas-ops-token\n")
    stub(TuistOps, :config, fn -> [base_url: "https://ops.example", token_path: token_path] end)
    :ok
  end

  test "returns a certificate for the approved key only after the caller approves that exact call" do
    owner = insert_user!()
    tuist_ops()

    assert {:error, message} = RequestHostSSH.execute(agent_conn(owner), @request)
    assert [%{id: id, server_name: "tuist-ops"}] = MCP.list_pending_tool_approvals(owner)
    assert message =~ "/approvals/#{id}"
    refute_received {:issue, _}

    assert {:ok, _} = MCP.decide_tool_approval(owner, id, "approved")

    assert {:ok,
            %{
              user: "tuist-diag",
              principal: "diag@tuist-tuist-rack-fleet-ber1-runner-b03",
              certificate: "ssh-ed25519-cert-v01@openssh.com " <> _
            }} =
             RequestHostSSH.execute(agent_conn(owner), @request)

    assert_received {:issue, body}

    assert body == %{
             "email" => owner.email,
             "env" => "production",
             "machine" => @request["machine"],
             "thread_id" => @request["thread_id"],
             "intent" => @request["intent"],
             "ttl_seconds" => 1800,
             "public_key" => @request["public_key"],
             "tier" => "diag",
             "approval_id" => id
           }

    # The approval covers that key and is spent: another key, or the same call again, needs a new one.
    other_key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHoN+OrttiwZo8NVUIS2+E8aFFX/vO+MLQppiEW9i1/7 orb"
    assert {:error, _} = RequestHostSSH.execute(agent_conn(owner), %{@request | "public_key" => other_key})
    assert {:error, _} = RequestHostSSH.execute(agent_conn(owner), @request)
    refute_received {:issue, _}
  end

  test "an operator call is approved as such and logs in as tuist-ops-diag" do
    owner = insert_user!()
    tuist_ops()
    request = Map.put(@request, "tier", "operator")

    assert {:error, _} = RequestHostSSH.execute(agent_conn(owner), request)
    assert [%{id: id}] = MCP.list_pending_tool_approvals(owner)
    assert {:ok, _} = MCP.decide_tool_approval(owner, id, "approved")

    # Approving an operator call does not approve the same call as diag, and the reverse.
    assert {:error, _} = RequestHostSSH.execute(agent_conn(owner), @request)
    refute_received {:issue, _}

    assert {:ok, %{user: "tuist-ops-diag"}} = RequestHostSSH.execute(agent_conn(owner), request)
    assert_received {:issue, %{"tier" => "operator", "approval_id" => ^id}}
  end

  test "staging needs approval too" do
    owner = insert_user!()
    tuist_ops()

    assert {:error, message} = RequestHostSSH.execute(agent_conn(owner), %{@request | "env" => "staging"})
    assert message =~ "/approvals/"
    refute_received {:issue, _}
  end

  test "another person's approval does not issue the caller's certificate" do
    owner = insert_user!()
    other = insert_user!()
    tuist_ops()

    assert {:error, _} = RequestHostSSH.execute(agent_conn(other), @request)
    [%{id: id}] = MCP.list_pending_tool_approvals(other)
    {:ok, _} = MCP.decide_tool_approval(other, id, "approved")

    assert {:error, _} = RequestHostSSH.execute(agent_conn(owner), @request)
    refute_received {:issue, _}
  end

  test "callers that act as a fixed operator cannot get a certificate" do
    user = insert_user!()

    assert {:error, message} =
             RequestHostSSH.execute(%{assigns: %{current_user: user, audit_interface: "slack"}}, @request)

    assert message =~ "only callable over Atlas MCP"
    assert MCP.list_pending_tool_approvals(user) == []
  end

  test "rejects private keys, other key types and durations past an hour before filing anything" do
    owner = insert_user!()

    for bad <- [
          %{@request | "public_key" => "-----BEGIN OPENSSH PRIVATE KEY-----"},
          %{@request | "public_key" => "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQ orb"},
          %{@request | "machine" => "Tuist_Host"},
          %{@request | "duration_minutes" => 61},
          Map.put(@request, "tier", "admin")
        ] do
      assert {:error, _} = RequestHostSSH.execute(agent_conn(owner), bad)
    end

    assert MCP.list_pending_tool_approvals(owner) == []
  end

  defp agent_conn(user), do: %{assigns: %{current_user: user, audit_interface: "mcp"}}

  # A fake of tuist-ops' certificate endpoint that records what Atlas sent.
  defp tuist_ops do
    stub(Req, :request, fn opts ->
      plug = fn conn ->
        assert {"POST", "/api/v1/atlas/ssh-certificates"} == {conn.method, conn.request_path}
        assert ["Bearer atlas-ops-token"] == Plug.Conn.get_req_header(conn, "authorization")
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        body = JSON.decode!(body)
        send(self(), {:issue, body})

        conn
        |> Plug.Conn.put_status(201)
        |> Req.Test.json(%{
          "env" => body["env"],
          "machine" => body["machine"],
          "principal" => "diag@" <> body["machine"],
          "certificate" => "ssh-ed25519-cert-v01@openssh.com AAAA",
          "expires_at" => "2026-11-30T12:30:00Z"
        })
      end

      Req.request(Req.new(Keyword.put(opts, :plug, plug)), [])
    end)
  end
end
