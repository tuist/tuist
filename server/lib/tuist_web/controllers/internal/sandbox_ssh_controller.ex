defmodule TuistWeb.Internal.SandboxSSHController do
  @moduledoc """
  The `ssh tuist.run` gateway's control calls (`infra/sandbox-ssh`). Every
  call names the public key the SSH client authenticated with, and
  `Tuist.Sandboxes.SSH` looks it up again, so the gateway holds no
  credential of its own beyond its ServiceAccount.
  """
  use TuistWeb, :controller

  alias Tuist.Accounts.SSHConnection
  alias Tuist.Accounts.SSHKeyRequest
  alias Tuist.Accounts.UserSSHKey
  alias Tuist.Environment
  alias Tuist.Kubernetes.Client
  alias Tuist.Sandboxes.Query
  alias Tuist.Sandboxes.SSH
  alias TuistWeb.RateLimit

  require Logger

  @window to_timeout(minute: 1)
  @failed_sign_ins_per_peer 6000
  @calls_per_caller 600

  plug :authenticate_gateway
  plug :rate_limit

  # A key no profile holds yet: the terminal shows a link where a member adds
  # it, then waits on `link_status`.
  def create(conn, %{"operation" => "link_start", "public_key" => public_key} = params) do
    client_ip = client_ip(params["client_ip"])

    with :ok <- rate_limit_links(client_ip),
         {:ok, code, request} <- SSHKeyRequest.start(public_key, client_ip) do
      Logger.info("ssh key request started: key #{request.fingerprint}, from #{client_ip || "unknown"}")
      json(conn, link(code, request))
    else
      {:error, :rate_limited} -> refuse(conn, :too_many_requests, "rate_limited", "Too many new keys from this address.")
      {:error, :already_registered} -> json(conn, %{status: "added"})
      {:error, _} -> send_resp(conn, :bad_request, "")
    end
  end

  def create(conn, %{"operation" => "link_status", "public_key" => public_key, "code" => code}) do
    json(conn, %{status: to_string(SSHKeyRequest.status(code, public_key))})
  end

  # The terminal types the confirmation code the approving page showed; only
  # then is the key added (`SSHKeyRequest.confirm/3`).
  def create(conn, %{
        "operation" => "link_confirm",
        "public_key" => public_key,
        "code" => code,
        "confirmation" => confirmation
      }) do
    case SSHKeyRequest.confirm(code, public_key, confirmation) do
      {:ok, _key} ->
        json(conn, %{status: "added"})

      {:error, :invalid_confirmation} ->
        refuse(conn, :unprocessable_entity, "invalid_confirmation", "That is not the code the page showed.")

      {:error, :not_found} ->
        refuse(conn, :not_found, "expired", "The request expired or had too many wrong codes.")

      {:error, :too_many_keys} ->
        refuse(conn, :conflict, "too_many_keys", "You can add up to #{UserSSHKey.max_keys()} SSH keys.")

      {:error, %Ecto.Changeset{errors: [public_key: {_, [{:constraint, :unique} | _]}]}} ->
        refuse(conn, :conflict, "already_registered", "That key is already on a Tuist profile.")

      {:error, %Ecto.Changeset{}} ->
        refuse(conn, :bad_request, "invalid_request", "Tuist could not add this key. Run ssh again for a new link.")
    end
  end

  def create(conn, %{"operation" => operation, "public_key" => public_key} = params) do
    case SSH.authenticate(public_key) do
      {:ok, key} -> run(conn, operation, %{key | connection_token: params["connection_token"]}, params)
      {:error, :unauthorized} -> send_resp(conn, :unauthorized, "")
    end
  end

  def create(conn, _params), do: send_resp(conn, :bad_request, "")

  defp run(conn, "login", key, %{"account" => name}) when is_binary(name) do
    case SSH.login(key, name) do
      :ok -> json(conn, %{})
      {:error, {:sign_in_required, account}} -> challenge(conn, key, account)
      {:error, reason} -> sandbox_error(conn, reason)
    end
  end

  defp run(conn, "confirm", key, %{"id" => id, "confirmation_token" => code}) do
    case SSHConnection.confirm(key, id, code) do
      :ok -> json(conn, %{})
      :error -> refuse(conn, :forbidden, "invalid_confirmation", "Invalid or expired confirmation. Start again.")
    end
  end

  defp run(conn, "authenticate", key, _params) do
    handle = if key.user.account, do: key.user.account.name, else: ""
    json(conn, %{handle: handle, accounts: key |> SSH.accounts() |> Enum.map(& &1.name)})
  end

  defp run(conn, "list", key, _params) do
    json(conn, %{sandboxes: key |> SSH.list() |> Enum.map(&SSH.serialize/1)})
  end

  defp run(conn, "resolve", key, params) do
    case check_destination(SSH.resolve(key, params["target"]), params["expected_account"]) do
      :changed ->
        sandbox_error(conn, :not_found)

      {:error, :workspace_required} ->
        sandbox_error(conn, :workspace_required)

      :lobby ->
        json(conn, %{result: "lobby"})

      {:ok, sandbox} ->
        json(conn, %{result: "sandbox", sandbox: SSH.serialize(sandbox)})

      {:none, account} ->
        json(conn, %{result: "none", account: account.name})

      {:error, {:sign_in_required, account}} ->
        challenge(conn, key, account)

      {:error, :ambiguous} ->
        refuse(conn, :conflict, "ambiguous", "Several sandboxes or accounts match that; type more of the id.")

      {:error, _} ->
        refuse(conn, :not_found, "not_found", "No sandbox or account you can reach matches that.")
    end
  end

  defp run(conn, "create", key, params) do
    case SSH.create(key, params["account"], params["platform"],
           name: params["name"],
           repository: params["repository"],
           expected_account: params["expected_account"]
         ) do
      {:ok, sandbox} -> json(conn, %{sandbox: SSH.serialize(sandbox)})
      {:error, {:sign_in_required, account}} -> challenge(conn, key, account)
      {:error, reason} -> sandbox_error(conn, reason)
    end
  end

  defp run(conn, "connect", key, %{"id" => id} = params) when is_binary(id) do
    audit = [
      target: params["target"],
      client_ip: client_ip(params["client_ip"]),
      agent_forwarding: params["agent_forwarding"] == "true"
    ]

    case SSH.connect(key, id, params["session_public_key"], audit) do
      {:ok, relay} -> json(conn, %{relay | sandbox: SSH.serialize(relay.sandbox)})
      {:error, reason} -> sandbox_error(conn, reason)
    end
  end

  defp run(conn, "forward", key, %{"target" => target, "port" => port}) when is_binary(target) and is_binary(port) do
    with {port, ""} <- Integer.parse(port),
         {:ok, relay} <- SSH.forward(key, target, port, client_ip: client_ip(conn.body_params["client_ip"])) do
      json(conn, %{relay | sandbox: SSH.serialize(relay.sandbox)})
    else
      {:error, :ambiguous} ->
        refuse(conn, :conflict, "ambiguous", "Several sandboxes or accounts match that; type more of the id.")

      {:error, reason} ->
        sandbox_error(conn, reason)

      _not_a_number ->
        send_resp(conn, :bad_request, "")
    end
  end

  defp run(conn, "keepalive", key, %{"id" => id}) when is_binary(id) do
    case SSH.keepalive(key, id) do
      :ok -> json(conn, %{})
      {:error, reason} -> sandbox_error(conn, reason)
    end
  end

  defp run(conn, "keys", key, _params) do
    keys =
      Enum.map(UserSSHKey.list(key.user), fn ssh_key ->
        %{
          name: ssh_key.name,
          fingerprint: ssh_key.fingerprint,
          type: ssh_key.public_key |> String.split(" ") |> hd(),
          added_at: ssh_key.inserted_at,
          last_used_at: ssh_key.last_used_at,
          current: ssh_key.id == key.id
        }
      end)

    json(conn, %{keys: keys})
  end

  # Keys are added only in the browser, with a fresh sign-in: a key that
  # added keys over SSH would let one phished approval outlive its removal.
  defp run(conn, "add_key", _key, _params) do
    refuse(
      conn,
      :forbidden,
      "browser_required",
      "Add keys at #{url(~p"/")} or run ssh #{Environment.sandbox_ssh_host() || "tuist.run"} with the new key."
    )
  end

  defp run(conn, "remove_key", key, %{"key" => selector}) when is_binary(selector) do
    case UserSSHKey.remove(key.user, selector) do
      {:ok, removed} -> json(conn, %{name: removed.name, fingerprint: removed.fingerprint})
      {:error, :ambiguous} -> refuse(conn, :conflict, "ambiguous", "Several keys have that name; use the fingerprint.")
      {:error, :not_found} -> refuse(conn, :not_found, "not_found", "None of your keys has that name or fingerprint.")
    end
  end

  defp run(conn, _operation, _key, _params), do: send_resp(conn, :bad_request, "")

  # A retry after confirmation must still reach the organization the user approved.
  defp check_destination(result, nil), do: result

  defp check_destination(result, expected) do
    actual =
      case result do
        {:ok, sandbox} -> to_string(sandbox.account.id)
        {:none, account} -> to_string(account.id)
        _ -> nil
      end

    if actual == expected, do: result, else: :changed
  end

  defp challenge(conn, key, account) do
    with "true" <- conn.body_params["interactive"],
         {:ok, request} <- SSHConnection.start(key, account) do
      conn
      |> put_status(:forbidden)
      |> json(%{
        code: "sign_in_required",
        message: "Sign in to #{account.name} to continue.",
        account: to_string(account.id),
        id: request.id,
        url: url(~p"/auth/ssh/#{account.name}/#{request.id}")
      })
    else
      _ -> sandbox_error(conn, :sign_in_required)
    end
  end

  defp link(code, request) do
    %{
      status: "pending",
      code: SSHKeyRequest.format(code),
      url: url(~p"/auth/ssh/#{code}"),
      fingerprint: request.fingerprint,
      expires_at: request.expires_at
    }
  end

  defp client_ip(ip) when is_binary(ip) do
    case :inet.parse_address(String.to_charlist(ip)) do
      {:ok, address} -> address |> :inet.ntoa() |> to_string()
      _ -> nil
    end
  end

  defp client_ip(_ip), do: nil

  defp rate_limit_links(client_ip) do
    case RateLimit.hit("sandbox_ssh_link:ip:#{client_ip || "unknown"}", limit: 20, window: to_timeout(minute: 10)) do
      {:allow, _} -> :ok
      {:deny, _} -> {:error, :rate_limited}
    end
  end

  defp sandbox_error(conn, :not_found), do: refuse(conn, :not_found, "not_found", "Sandbox not found.")

  defp sandbox_error(conn, :workspace_required),
    do:
      refuse(
        conn,
        :conflict,
        "workspace_required",
        "Use <organization handle>+<sandbox name or id> to choose the organization."
      )

  defp sandbox_error(conn, {:sign_in_required, _}), do: sandbox_error(conn, :sign_in_required)

  defp sandbox_error(%{body_params: params} = conn, :sign_in_required) when not is_map_key(params, "connection_token"),
    do: refuse(conn, :forbidden, "sign_in_required", "This key does not meet the organization's sign-in requirements.")

  defp sandbox_error(conn, :sign_in_required),
    do:
      refuse(
        conn,
        :forbidden,
        "sign_in_required",
        "Sign in from an interactive SSH session first. Use login <org> in the lobby on the same connection."
      )

  defp sandbox_error(conn, :account_required),
    do: refuse(conn, :unprocessable_entity, "account_required", "Choose an organization with --account <org>.")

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

  # Every member's calls arrive from the gateway's few Pod addresses, so a
  # limit per peer would let one member use up everyone's. Each caller has
  # their own instead.
  defp rate_limit(conn, _opts) do
    with caller when is_binary(caller) <- caller(conn.body_params),
         {:deny, _} <- RateLimit.hit("sandbox_ssh:#{caller}", limit: @calls_per_caller, window: @window) do
      conn |> refuse(:too_many_requests, "rate_limited", "Too many requests. Try again in a minute.") |> halt()
    else
      _ -> conn
    end
  end

  # The gateway keeps a session open through a 429, so counting its access
  # checks would let a member who lost access stay by using up their limit.
  defp caller(%{"operation" => "keepalive"}), do: nil

  # Anyone can offer any number of keys, so sign-ins count per address.
  # Gateways that predate `client_ip` here fall back to the key.
  defp caller(%{"operation" => "authenticate", "public_key" => public_key} = params) when is_binary(public_key) do
    case client_ip(params["client_ip"]) do
      nil -> key_caller(public_key)
      ip -> "client:#{ip}"
    end
  end

  defp caller(%{"public_key" => public_key}) when is_binary(public_key), do: key_caller(public_key)
  defp caller(_params), do: nil

  defp key_caller(public_key), do: "key:#{:sha256 |> :crypto.hash(public_key) |> Base.encode16(case: :lower)}"

  # Only failures count towards the peer's limit, which bounds the token
  # reviews a caller that is not the gateway can cause. A review Kubernetes
  # could not do is a 503: on a 401 the gateway ends the member's session, or
  # takes their key for an unknown one.
  defp authenticate_gateway(conn, _opts) do
    conn = put_resp_header(conn, "cache-control", "no-store")

    with {:allow, _} <- count_failed_sign_ins(conn, 0),
         expected when is_binary(expected) and expected != "" <- Environment.sandbox_ssh_service_account_username(),
         ["Bearer " <> token] <- get_req_header(conn, "authorization"),
         {:ok, %{username: ^expected}} <- Client.create_bound_token_review(token, "tuist-sandbox-ssh", timeout: 5000) do
      conn
    else
      {:deny, _} ->
        conn |> send_resp(:too_many_requests, "") |> halt()

      {:error, reason} when reason != :unauthenticated ->
        Logger.warning("sandbox ssh gateway token review failed: #{inspect(reason)}")
        count_failed_sign_ins(conn, 1)
        conn |> send_resp(:service_unavailable, "") |> halt()

      _ ->
        count_failed_sign_ins(conn, 1)
        conn |> send_resp(:unauthorized, "") |> halt()
    end
  end

  defp count_failed_sign_ins(conn, increment) do
    peer = conn.remote_ip |> :inet.ntoa() |> to_string()

    RateLimit.hit("sandbox_ssh:failed:#{peer}", limit: @failed_sign_ins_per_peer, window: @window, increment: increment)
  end
end
