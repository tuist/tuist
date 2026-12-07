defmodule TuistWeb.Internal.SandboxSSHController do
  @moduledoc """
  The `ssh tuist.run` gateway's control calls (`infra/sandbox-ssh`). Every
  call names the public key the SSH client authenticated with, and
  `Tuist.Sandboxes.SSH` looks it up again, so the gateway holds no
  credential of its own beyond its ServiceAccount.
  """
  use TuistWeb, :controller

  alias Tuist.Environment
  alias Tuist.Kubernetes.Client
  alias Tuist.Sandboxes.Query
  alias Tuist.Sandboxes.SSH
  alias TuistWeb.RateLimit

  plug :rate_limit
  plug :authenticate_gateway

  def create(conn, %{"operation" => operation, "public_key" => public_key} = params) do
    case SSH.authenticate(public_key) do
      {:ok, key} -> run(conn, operation, key, params)
      {:error, :unauthorized} -> send_resp(conn, :unauthorized, "")
    end
  end

  def create(conn, _params), do: send_resp(conn, :bad_request, "")

  defp run(conn, "authenticate", key, _params) do
    json(conn, %{handle: key.user.account.name, accounts: key |> SSH.accounts() |> Enum.map(& &1.name)})
  end

  defp run(conn, "list", key, _params) do
    json(conn, %{sandboxes: key |> SSH.list() |> Enum.map(&SSH.serialize/1)})
  end

  defp run(conn, "resolve", key, params) do
    case SSH.resolve(key, params["target"]) do
      :lobby ->
        json(conn, %{result: "lobby"})

      {:ok, sandbox} ->
        json(conn, %{result: "sandbox", sandbox: SSH.serialize(sandbox)})

      {:none, account} ->
        json(conn, %{result: "none", account: account.name})

      {:error, :ambiguous} ->
        refuse(conn, :conflict, "ambiguous", "Several sandboxes start with that; type more of the id.")

      {:error, _} ->
        refuse(conn, :not_found, "not_found", "No sandbox or account you can reach matches that.")
    end
  end

  defp run(conn, "create", key, params) do
    case SSH.create(key, params["account"], params["platform"]) do
      {:ok, sandbox} -> json(conn, %{sandbox: SSH.serialize(sandbox)})
      {:error, reason} -> sandbox_error(conn, reason)
    end
  end

  defp run(conn, "connect", key, %{"id" => id} = params) when is_binary(id) do
    case SSH.connect(key, id, params["session_public_key"]) do
      {:ok, relay} -> json(conn, %{relay | sandbox: SSH.serialize(relay.sandbox)})
      {:error, reason} -> sandbox_error(conn, reason)
    end
  end

  defp run(conn, "keepalive", key, %{"id" => id}) when is_binary(id) do
    case SSH.keepalive(key, id) do
      :ok -> json(conn, %{})
      {:error, reason} -> sandbox_error(conn, reason)
    end
  end

  defp run(conn, _operation, _key, _params), do: send_resp(conn, :bad_request, "")

  defp sandbox_error(conn, :not_found), do: refuse(conn, :not_found, "not_found", "Sandbox not found.")

  defp sandbox_error(conn, :pty_unsupported),
    do: refuse(conn, :conflict, "pty_unsupported", "This sandbox's node does not support SSH yet.")

  defp sandbox_error(conn, reason) when reason == :invalid_session_key,
    do: refuse(conn, :bad_request, "invalid_session_key", "The gateway sent no usable session key.")

  defp sandbox_error(conn, :session_key_refused),
    do: refuse(conn, :conflict, "session_key_refused", "The sandbox would not accept this session's sign-in key.")

  defp sandbox_error(conn, reason) do
    %{status: status, code: code, message: message} = Query.error(reason)
    refuse(conn, status, code, message)
  end

  defp refuse(conn, status, code, message), do: conn |> put_status(status) |> json(%{code: code, message: message})

  defp rate_limit(conn, _opts) do
    peer = conn.remote_ip |> :inet.ntoa() |> to_string()

    case RateLimit.hit("sandbox_ssh:ip:#{peer}", limit: 6000, window: to_timeout(minute: 1)) do
      {:allow, _} -> conn
      {:deny, _} -> conn |> send_resp(:too_many_requests, "") |> halt()
    end
  end

  defp authenticate_gateway(conn, _opts) do
    conn = put_resp_header(conn, "cache-control", "no-store")

    with expected when is_binary(expected) and expected != "" <- Environment.sandbox_ssh_service_account_username(),
         ["Bearer " <> token] <- get_req_header(conn, "authorization"),
         {:ok, %{username: ^expected}} <- Client.create_bound_token_review(token, "tuist-sandbox-ssh", timeout: 5000) do
      conn
    else
      _ -> conn |> send_resp(:unauthorized, "") |> halt()
    end
  end
end
