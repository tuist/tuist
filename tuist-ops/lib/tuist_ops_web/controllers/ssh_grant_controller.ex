defmodule TuistOpsWeb.SSHGrantController do
  @moduledoc """
  `GET /api/v1/ssh-grants/:machine`: asked by the kube-impersonator's
  orb listener before it opens an `/orb-ssh/<machine>` tunnel.

  Like `TuistOpsWeb.PolicyController`, it is tailnet-only and reads the
  env from the Host, which the sidecar sets from the orb token's
  verified audience, and the orb's identity from `x-tuist-amp-email` /
  `x-tuist-amp-thread-id`, which the sidecar sets from that token. Only
  the `kube-orb-<env>` hosts are accepted, so the headers mean nothing
  on any other door.

  200 with the grant's ID, approver and `expires_at` (the tunnel closes
  then) when the thread's creator approved an unexpired grant for this
  env and machine; 403 otherwise.
  """
  use TuistOpsWeb, :controller

  alias TuistOps.HostSSH
  alias TuistOps.JIT.Request

  @orb_envs %{
    "kube-orb-staging.tuist.dev" => "staging",
    "kube-orb-canary.tuist.dev" => "canary",
    "kube-orb-prod.tuist.dev" => "production"
  }

  def show(conn, %{"machine" => machine}) do
    with {:ok, env} <- Map.fetch(@orb_envs, conn.host),
         [email | _] when byte_size(email) > 0 <- get_req_header(conn, "x-tuist-amp-email"),
         [thread_id | _] <- get_req_header(conn, "x-tuist-amp-thread-id"),
         true <- Request.orb_thread_id?(thread_id),
         %{} = grant <- HostSSH.active_grant(email, thread_id, env, machine) do
      json(conn, %{
        grant_id: grant.id,
        approver_email: grant.approver_email,
        serial: grant.serial,
        expires_at: grant.expires_at
      })
    else
      _ ->
        conn
        |> put_resp_content_type("text/plain")
        |> send_resp(403, "no active SSH grant for this thread and machine")
    end
  end
end
