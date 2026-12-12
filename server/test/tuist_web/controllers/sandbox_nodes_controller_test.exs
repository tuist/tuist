defmodule TuistWeb.SandboxNodesControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  alias Tuist.Kubernetes.Client, as: K8sClient

  defp connect_node(conn, headers) do
    headers
    |> Enum.reduce(conn, fn {name, value}, conn -> put_req_header(conn, name, value) end)
    |> get(~p"/api/internal/sandboxes/nodes/connect")
  end

  test "rejects a request without a bearer token", %{conn: conn} do
    reject(&K8sClient.create_sandbox_node_token_review/1)

    conn = connect_node(conn, [{"x-tuist-node-name", "node-a"}])

    assert json_response(conn, 401)["error"] == "missing bearer token"
  end

  test "refuses nodes while the server drains, so they connect to another replica", %{conn: conn} do
    stub(TuistWeb.Draining, :draining?, fn -> true end)
    reject(&K8sClient.create_sandbox_node_token_review/1)

    conn = connect_node(conn, [{"authorization", "Bearer token"}, {"x-tuist-node-name", "node-a"}])

    assert json_response(conn, 503)["error"] == "server draining"
    assert get_resp_header(conn, "retry-after") == ["1"]
  end

  test "rejects a token the apiserver does not authenticate", %{conn: conn} do
    expect(K8sClient, :create_sandbox_node_token_review, fn "bad-token" -> {:error, :unauthenticated} end)

    conn = connect_node(conn, [{"authorization", "Bearer bad-token"}, {"x-tuist-node-name", "node-a"}])

    assert json_response(conn, 401)["error"] == "invalid token"
  end

  test "rejects a principal that is not a service account", %{conn: conn} do
    expect(K8sClient, :create_sandbox_node_token_review, fn "user-token" -> {:error, :not_service_account} end)

    conn = connect_node(conn, [{"authorization", "Bearer user-token"}, {"x-tuist-node-name", "node-a"}])

    assert json_response(conn, 401)["error"] == "not a service account"
  end

  test "rejects a service account from another namespace", %{conn: conn} do
    expect(K8sClient, :create_sandbox_node_token_review, fn "runner-token" ->
      {:ok, %{namespace: "tuist-runners", name: "sandboxd", uid: "1"}}
    end)

    conn = connect_node(conn, [{"authorization", "Bearer runner-token"}, {"x-tuist-node-name", "node-a"}])

    assert json_response(conn, 401)["error"] == "wrong namespace"
  end

  test "rejects a connection without a node name", %{conn: conn} do
    expect(K8sClient, :create_sandbox_node_token_review, fn "token" ->
      {:ok, %{namespace: "tuist-sandboxes", name: "sandboxd", uid: "1"}}
    end)

    conn = connect_node(conn, [{"authorization", "Bearer token"}])

    assert json_response(conn, 400)["error"] == "missing node name"
  end

  test "rejects a node name that is not a kubernetes name", %{conn: conn} do
    expect(K8sClient, :create_sandbox_node_token_review, fn "token" ->
      {:ok, %{namespace: "tuist-sandboxes", name: "sandboxd", uid: "1"}}
    end)

    conn = connect_node(conn, [{"authorization", "Bearer token"}, {"x-tuist-node-name", "Node_A!"}])

    assert json_response(conn, 400)["error"] == "invalid node name"
  end

  test "rejects a node name other than the node the token is bound to", %{conn: conn} do
    expect(K8sClient, :create_sandbox_node_token_review, fn "token" ->
      {:ok, %{namespace: "tuist-sandboxes", name: "sandboxd", uid: "1", node_name: "node-b"}}
    end)

    conn = connect_node(conn, [{"authorization", "Bearer token"}, {"x-tuist-node-name", "node-a"}])

    assert json_response(conn, 401)["error"] == "node name does not match the token"
  end

  test "accepts only the Linux daemons' service accounts as Linux nodes", %{conn: conn} do
    stub(Tuist.Environment, :linux_sandbox_node_service_accounts, fn -> ["tuist-sandboxd", "workers"] end)
    reject(&K8sClient.get_node/1)
    reject(&K8sClient.get_pod/2)

    connect = fn service_account, node ->
      expect(K8sClient, :create_sandbox_node_token_review, fn "token" ->
        {:ok, %{namespace: "tuist-sandboxes", name: service_account, uid: "1", node_name: node}}
      end)

      connect_node(conn, [{"authorization", "Bearer token"}, {"x-tuist-node-name", node}])
    end

    # The `default` ServiceAccount, which a macOS host can mint a token for
    # bound to a Pod it created on its own Node, is not a Linux node.
    for service_account <- ["default", "tuist-sandboxd-other", "tuist-sandboxd,workers"] do
      assert json_response(connect.(service_account, "mac-1"), 401)["error"] ==
               "not a sandbox node service account"
    end

    # Authenticated, it reaches the WebSocket upgrade, which a test request cannot complete.
    assert_raise WebSockAdapter.UpgradeError, fn -> connect.("tuist-sandboxd", "node-a") end
  end

  test "lets a remote execution worker connect beside its node's agent daemon, not another node's", %{conn: conn} do
    stub(Tuist.Environment, :linux_sandbox_node_service_accounts, fn -> ["tuist-sandboxd", "workers"] end)

    stub(K8sClient, :create_sandbox_node_token_review, fn "token" ->
      {:ok, %{namespace: "tuist-sandboxes", name: "workers", uid: "1", node_name: "node-a"}}
    end)

    connect = fn name -> connect_node(conn, [{"authorization", "Bearer token"}, {"x-tuist-node-name", name}]) end

    # Authenticated, it reaches the WebSocket upgrade, which a test request cannot complete.
    assert_raise WebSockAdapter.UpgradeError, fn -> connect.("node-a.remote-execution") end
    assert json_response(connect.("node-b.remote-execution"), 401)["error"] == "node name does not match the token"
  end

  test "rejects a token that is not bound to a node", %{conn: conn} do
    expect(K8sClient, :create_sandbox_node_token_review, fn "token" ->
      {:ok, %{namespace: "tuist-sandboxes", name: "sandboxd", uid: "1", node_name: nil}}
    end)

    conn = connect_node(conn, [{"authorization", "Bearer token"}, {"x-tuist-node-name", "node-a"}])

    assert json_response(conn, 401)["error"] == "node name does not match the token"
  end

  test "answers 503 when the apiserver is unreachable", %{conn: conn} do
    expect(K8sClient, :create_sandbox_node_token_review, fn "token" -> {:error, :not_in_cluster} end)

    conn = connect_node(conn, [{"authorization", "Bearer token"}, {"x-tuist-node-name", "node-a"}])

    assert json_response(conn, 503)["error"] == "kubernetes unavailable"
  end

  test "native identity requires the current node and control Pod UIDs", %{conn: conn} do
    principal = %{
      namespace: "tuist-sandboxes",
      name: "tuist-macos-sandboxd",
      node_name: "mac-1",
      node_uid: "node-uid",
      pod_name: "control",
      pod_uid: "pod-uid"
    }

    for {node_uid, pod_uid, deleting, role} <- [
          {"replacement", "pod-uid", nil, "control"},
          {"node-uid", "replacement", nil, "control"},
          {"node-uid", "pod-uid", "now", "control"},
          {"node-uid", "pod-uid", nil, "execution"}
        ] do
      expect(K8sClient, :create_sandbox_node_token_review, fn "token" -> {:ok, principal} end)

      expect(K8sClient, :get_node, fn "mac-1" ->
        {:ok, %{"metadata" => %{"uid" => node_uid, "labels" => %{"kubernetes.io/os" => "darwin"}}}}
      end)

      expect(K8sClient, :get_pod, fn "tuist-sandboxes", "control" ->
        {:ok,
         %{
           "metadata" => %{
             "uid" => pod_uid,
             "deletionTimestamp" => deleting,
             "labels" => %{"tuist.dev/macos-sandbox-role" => role}
           }
         }}
      end)

      response = connect_node(conn, [{"authorization", "Bearer token"}, {"x-tuist-node-name", "mac-1"}])
      assert json_response(response, 401)["error"] == "node name does not match the token"
    end
  end
end
