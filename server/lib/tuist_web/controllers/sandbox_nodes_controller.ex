defmodule TuistWeb.SandboxNodesController do
  @moduledoc """
  Internal endpoint the sandboxd DaemonSet dials to open its control
  WebSocket. Authenticates the projected ServiceAccount token with a
  TokenReview scoped to the `tuist-sandboxes` audience and requires the
  sandboxes namespace. The node name comes from `X-Tuist-Node-Name` and
  must be the node the token's pod is bound to, so a pod on one node
  cannot speak for another. Only sandboxd's and the remote execution
  workers' ServiceAccounts connect as Linux nodes, and only
  `tuist-macos-sandboxd` as a macOS one. A remote execution worker sharing
  a host with the agent sandbox daemon connects as
  `<node>.remote-execution`, so the two daemons on one node have separate
  connections and carve-outs.
  """
  use TuistWeb, :controller

  import Plug.Conn

  alias Tuist.Environment
  alias Tuist.Kubernetes.Client, as: K8sClient
  alias Tuist.Sandboxes.Nodes
  alias TuistWeb.Draining
  alias TuistWeb.SandboxNodeWebSock

  require Logger

  @kubernetes_name_pattern ~r/^[a-z0-9]([-a-z0-9.]*[a-z0-9])?$/
  @kubernetes_name_max_length 253
  # Nodes send a report every 30 seconds whatever else they are doing, so
  # a connection silent for four of them belongs to a node that is gone
  # (a power cut sends no FIN) and must stop being offered for placement.
  @connection_timeout to_timeout(second: 120)

  def connect(conn, _params) do
    with :ok <- accepting(),
         {:ok, token} <- bearer_token(conn),
         {:ok, %{namespace: namespace, name: service_account} = principal} <-
           K8sClient.create_sandbox_node_token_review(token),
         :ok <- verify_namespace(namespace),
         {:ok, node_name} <- node_name(conn),
         :ok <- verify_bound_node(principal, node_name),
         {:ok, identity} <- identity(principal, node_name) do
      Logger.info("sandboxes: node connecting", node: node_name, service_account: service_account)

      conn
      |> WebSockAdapter.upgrade(SandboxNodeWebSock, %{node_name: node_name, identity: identity},
        timeout: @connection_timeout
      )
      |> halt()
    else
      {:error, reason} -> error_response(conn, reason)
    end
  end

  defp identity(
         %{name: "tuist-macos-sandboxd", node_uid: uid, pod_uid: pod_uid, pod_name: pod_name, namespace: namespace},
         name
       )
       when is_binary(uid) and is_binary(pod_uid) and is_binary(pod_name) do
    with {:ok, node} <- K8sClient.get_node(name),
         {:ok, pod} <- K8sClient.get_pod(namespace, pod_name),
         true <- get_in(node, ["metadata", "uid"]) == uid,
         true <- get_in(node, ["metadata", "labels", "kubernetes.io/os"]) == "darwin",
         true <- get_in(pod, ["metadata", "uid"]) == pod_uid,
         true <- get_in(pod, ["metadata", "labels", "tuist.dev/macos-sandbox-role"]) == "control",
         true <- is_nil(get_in(pod, ["metadata", "deletionTimestamp"])) do
      {:ok, %{platform: "darwin", generation: uid, control_uid: pod_uid}}
    else
      _ -> {:error, :node_mismatch}
    end
  end

  defp identity(%{name: "tuist-macos-sandboxd"}, _node), do: {:error, :node_mismatch}
  # Any other ServiceAccount in the namespace, such as the `default` one a
  # macOS host may mint Pod-bound tokens for, is not a Linux node.
  defp identity(%{name: name}, _node) do
    if name in Environment.linux_sandbox_node_service_accounts(),
      do: {:ok, %{platform: "linux"}},
      else: {:error, :unknown_service_account}
  end

  defp bearer_token(conn) do
    case get_req_header(conn, "authorization") do
      ["Bearer " <> token] when token != "" -> {:ok, token}
      ["bearer " <> token] when token != "" -> {:ok, token}
      _ -> {:error, :missing_bearer}
    end
  end

  defp verify_namespace(namespace) do
    if namespace == Environment.sandboxes_namespace(), do: :ok, else: {:error, :wrong_namespace}
  end

  defp verify_bound_node(%{node_name: bound}, node_name) when is_binary(bound) do
    if node_name in [bound, bound <> Nodes.execution_daemon_suffix()], do: :ok, else: {:error, :node_mismatch}
  end

  defp verify_bound_node(_principal, _node_name), do: {:error, :node_mismatch}

  defp node_name(conn) do
    case get_req_header(conn, "x-tuist-node-name") do
      [name | _] when is_binary(name) and name != "" ->
        if String.length(name) <= @kubernetes_name_max_length and Regex.match?(@kubernetes_name_pattern, name) do
          {:ok, name}
        else
          {:error, :invalid_node_name}
        end

      _ ->
        {:error, :missing_node_name}
    end
  end

  # A draining server asks its nodes to reconnect (`SandboxNodeWebSock`), so
  # a node it took now would only have to move again; refusing sends it to
  # another replica once the Service has dropped this one.
  defp accepting, do: if(Draining.draining?(), do: {:error, :draining}, else: :ok)

  defp error_response(conn, :draining) do
    conn |> put_resp_header("retry-after", "1") |> put_status(:service_unavailable) |> json(%{error: "server draining"})
  end

  defp error_response(conn, :missing_bearer) do
    conn |> put_status(:unauthorized) |> json(%{error: "missing bearer token"})
  end

  defp error_response(conn, :unauthenticated) do
    Logger.warning("sandboxes: tokenreview rejected node token")
    conn |> put_status(:unauthorized) |> json(%{error: "invalid token"})
  end

  defp error_response(conn, :not_service_account) do
    Logger.warning("sandboxes: tokenreview principal is not a service account")
    conn |> put_status(:unauthorized) |> json(%{error: "not a service account"})
  end

  defp error_response(conn, :node_mismatch) do
    Logger.warning("sandboxes: node name does not match the node the token is bound to")
    conn |> put_status(:unauthorized) |> json(%{error: "node name does not match the token"})
  end

  defp error_response(conn, :unknown_service_account) do
    Logger.warning("sandboxes: service account is not a sandbox node daemon")
    conn |> put_status(:unauthorized) |> json(%{error: "not a sandbox node service account"})
  end

  defp error_response(conn, :wrong_namespace) do
    conn |> put_status(:unauthorized) |> json(%{error: "wrong namespace"})
  end

  defp error_response(conn, :missing_node_name) do
    conn |> put_status(:bad_request) |> json(%{error: "missing node name"})
  end

  defp error_response(conn, :invalid_node_name) do
    conn |> put_status(:bad_request) |> json(%{error: "invalid node name"})
  end

  defp error_response(conn, :not_in_cluster) do
    conn |> put_status(:service_unavailable) |> json(%{error: "kubernetes unavailable"})
  end

  defp error_response(conn, reason) do
    Logger.error("sandboxes: node connection failed", reason: inspect(reason))
    conn |> put_status(:internal_server_error) |> json(%{error: "node connection failed"})
  end
end
