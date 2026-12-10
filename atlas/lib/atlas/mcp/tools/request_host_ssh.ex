defmodule Atlas.MCP.Tools.RequestHostSSH do
  @moduledoc """
  Gives an Amp orb thread SSH to one of Tuist's macOS or OVH Linux hosts, once the person
  the agent works for approves that exact call in Atlas.

  The agent generates a throwaway Ed25519 key in its orb and passes the public
  half. The first call files an approval request and returns a link to
  `/approvals`; the person approves it from their browser session; the
  identical call then asks tuist-ops (`Atlas.TuistOps`) to sign that key, as
  that person, into a short-lived certificate for the host's `tuist-diag`
  user, or `tuist-ops-diag` for the `operator` tier, which may run diag VMs
  on a cordoned macOS host through `tuist-diag-vm`, or kill an orphaned Kata
  VM on an OVH Linux node through `tuist-kata-reap`. The approval's digest
  covers the key and the tier, so the certificate can only go to the key and
  access level the person approved. tuist-ops still requires an engineering
  tailnet role, and the orb reaches the host only through the
  kube-impersonator's `/orb-ssh/<machine>` tunnel, which opens only for the
  thread the approver created. Every env needs approval, staging included.
  """

  use Atlas.MCP.Tool,
    name: "request_host_ssh",
    schema: %{
      "type" => "object",
      "required" => ["env", "machine", "thread_id", "intent", "duration_minutes", "public_key"],
      "properties" => %{
        "env" => %{
          "type" => "string",
          "enum" => ["staging", "canary", "production"],
          "description" => "Cluster whose host to reach. Every env needs approval."
        },
        "machine" => %{
          "type" => "string",
          "pattern" => "^[a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?$",
          "description" =>
            "The host's Machine name, which is also its Node name, as `kubectl get " <>
              "scalewayapplesiliconmachines,rackapplesiliconmachines,ovhdedicatedmachines -A` lists it " <>
              "(for example `tuist-tuist-rack-fleet-ber1-runner-b03` or " <>
              "`tuist-tuist-ovh-fleet-runners-linux-qr9fz-56pmr`)."
        },
        "thread_id" => %{
          "type" => "string",
          "pattern" => "^T-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$",
          "description" =>
            "The Amp thread that connects (`$AMP_CURRENT_THREAD_ID`). Only the person's own threads count."
        },
        "intent" => %{
          "type" => "string",
          "minLength" => 5,
          "maxLength" => 500,
          "description" => "Exactly what the access is for. The person approves this text; stay within it."
        },
        "duration_minutes" => %{
          "type" => "integer",
          "minimum" => 1,
          "maximum" => 60,
          "description" => "How long the certificate and tunnel last, at most 60 minutes."
        },
        "tier" => %{
          "type" => "string",
          "enum" => ["diag", "operator"],
          "default" => "diag",
          "description" =>
            "`diag` (default): read-only inspection as `tuist-diag`. `operator`: as `tuist-ops-diag`. " <>
              "On macOS, internet access and `sudo -n /usr/local/libexec/tuist-diag-vm` to run `diag-*` VMs; " <>
              "use it only on a host you have cordoned and drained. On OVH Linux, the diag commands plus " <>
              "`sudo -n /usr/local/libexec/tuist-kata-reap list|kill <pod-uid>`, which kills only a Kata VM " <>
              "whose Pod the API server no longer has."
        },
        "public_key" => %{
          "type" => "string",
          "maxLength" => 200,
          "pattern" => "^ssh-ed25519 [A-Za-z0-9+/]+={0,2}( [^\\n]*)?$",
          "description" =>
            "The orb's throwaway `ssh-ed25519` public key, one line (`infra/k8s/orb-host-ssh` makes it). " <>
              "Never pass a private key."
        }
      },
      "additionalProperties" => false
    },
    output_schema: %{
      "type" => "object",
      "required" => ["env", "machine", "user", "principal", "certificate", "expires_at"],
      "properties" => %{
        "env" => %{"type" => "string"},
        "machine" => %{"type" => "string"},
        "user" => %{"type" => "string"},
        "principal" => %{"type" => "string"},
        "certificate" => %{"type" => "string"},
        "expires_at" => %{"type" => "string"}
      },
      "additionalProperties" => false
    }

  alias Atlas.MCP, as: MCPContext
  alias Atlas.MCP.Tool
  alias Atlas.TuistOps
  alias Atlas.Users.User

  # Recorded under this name at /approvals and in the approval audit events.
  @server "tuist-ops"
  @approval_tool "request-host-ssh"
  # The hidden, non-admin user the certificate logs in as
  # (infra/macos-host-bootstrap installHostSSH on macOS, and
  # cluster-api-provider-tuist controllers/linux/host_ssh.go on OVH Linux).
  @host_users %{"diag" => "tuist-diag", "operator" => "tuist-ops-diag"}

  @impl EMCP.Tool
  def description do
    "[tuist-ops] Get an SSH certificate for one Tuist host, a macOS host (Scaleway or rack Mac) or an OVH Linux " <>
      "node, for a bounded time, for the hidden `tuist-diag` user, whose sudo is limited to read-only disk and " <>
      "process inspection (macOS: du, ls, lsof, tmutil listlocalsnapshots /, diskutil apfs list, tart list; " <>
      "Linux: ls, df, lsof, du with short options and absolute paths, ctr -n k8s.io images/containers/tasks ls). " <>
      "Each certificate needs the " <>
      "approval of the person you work for: the first call files a request and returns a link, the person approves " <>
      "it in Atlas, and the same call with identical arguments then returns the certificate once. Connect through " <>
      "`infra/k8s/orb-host-ssh`, which makes the key and the tunnel. Never approve it yourself. Do only what the " <>
      "intent says. `tier: \"operator\"` instead logs in as `tuist-ops-diag`, which may reach the internet and run " <>
      "`diag-*` VMs on a cordoned macOS host through `sudo -n /usr/local/libexec/tuist-diag-vm`, or, on an OVH " <>
      "Linux node, list Kata VMs and kill one whose Pod is gone through " <>
      "`sudo -n /usr/local/libexec/tuist-kata-reap list|kill <pod-uid>`."
  end

  def execute(conn, args) do
    with :ok <- Tool.authorize_authenticated(conn, "Host SSH"),
         :ok <- validate(args),
         tier = Map.get(args, "tier", "diag"),
         :ok <- TuistOps.configured(),
         {:ok, %User{} = user, approval} <- approve(conn, args),
         {:ok, body} <-
           TuistOps.issue_host_ssh_certificate(user.email, %{
             "env" => args["env"],
             "machine" => args["machine"],
             "thread_id" => args["thread_id"],
             "intent" => args["intent"],
             "ttl_seconds" => args["duration_minutes"] * 60,
             "public_key" => args["public_key"],
             "tier" => tier,
             "approval_id" => approval.id
           }) do
      {:ok,
       %{
         env: body["env"],
         machine: body["machine"],
         user: Map.fetch!(@host_users, tier),
         principal: body["principal"],
         certificate: body["certificate"],
         expires_at: body["expires_at"]
       }}
    end
  end

  defp validate(args) do
    case ExJsonSchema.Validator.validate(ExJsonSchema.Schema.resolve(input_schema()), args) do
      :ok -> :ok
      {:error, _errors} -> {:error, "Arguments do not match the #{name()} schema."}
    end
  end

  # Only a person calling over their own MCP connection can spend an approval;
  # the Slack agent acts as a fixed operator and never reaches a certificate.
  defp approve(%{assigns: %{current_user: %User{} = user, audit_interface: "mcp"}}, args) do
    case MCPContext.authorize_tool_call(user, @server, @approval_tool, args) do
      {:ok, approval} ->
        {:ok, user, approval}

      {:approval_required, approval} ->
        {:error,
         "SSH to #{args["machine"]} on #{args["env"]} needs a person's approval for this exact call. " <>
           "Ask the person you are working for to approve request #{approval.id} at " <>
           "#{AtlasWeb.Endpoint.url()}/approvals/#{approval.id} " <>
           "(it expires at #{DateTime.to_iso8601(approval.expires_at)}), then repeat the call with identical arguments. " <>
           "Never approve it yourself."}
    end
  end

  defp approve(_conn, _args), do: {:error, "Host SSH needs a person's approval and is only callable over Atlas MCP."}
end
