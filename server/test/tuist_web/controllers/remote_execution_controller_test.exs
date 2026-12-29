defmodule TuistWeb.RemoteExecutionControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  import TuistTestSupport.Fixtures.ProjectsFixtures

  alias Tuist.Cache
  alias Tuist.FeatureFlags
  alias Tuist.Kura
  alias Tuist.OAuth.Introspection
  alias Tuist.RemoteExecution
  alias Tuist.Sandboxes.Capacity

  setup %{conn: conn} do
    project = project_fixture()

    stub(Capacity, :execution_image_tag, fn -> "sha-" <> String.duplicate("a", 40) end)
    stub(Kura, :runner_cache_endpoint_url, fn _account, :linux -> "https://cache.example" end)
    stub(Kura, :managed_cache_endpoint_urls, fn _account -> ["https://client-cache.example"] end)
    stub(Kura, :public_cache_endpoint_url, fn _account, "https://cache.example" -> "https://same-cache.example" end)

    %{
      conn: put_req_header(conn, "authorization", "Bearer test-token"),
      project: project,
      prefix: "/api/remote-execution/#{project.account.name}/#{project.name}"
    }
  end

  defp grant(project, write \\ true) do
    handle = "#{project.account.name}/#{project.name}"
    %{active: true, cache_grants: %{"project" => %{"read" => [handle], "write" => if(write, do: [handle], else: [])}}}
  end

  test "the existing signed project cache token authenticates execution", %{conn: conn, project: project} do
    stub(FeatureFlags, :bazel_remote_execution_enabled?, fn _ -> true end)
    {:ok, token, _claims} = Cache.issue_cache_token(project, scope: "#{project.account.name}/#{project.name}")
    conn = put_req_header(conn, "authorization", "Bearer " <> token)

    assert %{
             "cas_endpoint" => "grpcs://cache.example:443",
             "client_cas_endpoint" => "grpcs://same-cache.example:443",
             # An Air account's 8 vCPUs hold four default VMs.
             "max_concurrency" => 4,
             "execution_root" => "/workspace/action"
           } =
             conn
             |> get("/api/remote-execution/#{project.account.name}/#{project.name}/capabilities")
             |> json_response(:ok)
  end

  test "capabilities hand setup the rootfs identity only to accounts that pin to it", %{
    conn: conn,
    project: project,
    prefix: prefix
  } do
    tag = "sha-" <> String.duplicate("a", 40)
    stub(Introspection, :token_response, fn _, _ -> grant(project) end)
    stub(FeatureFlags, :bazel_remote_execution_enabled?, fn _ -> true end)
    stub(Capacity, :execution_rootfs_source, fn ^tag -> "sha-bbbbbbbbbbbb" end)

    stub(FeatureFlags, :remote_execution_rootfs_pin_enabled?, fn _ -> false end)
    assert %{"image" => ^tag} = conn |> get(prefix <> "/capabilities") |> json_response(:ok)

    stub(FeatureFlags, :remote_execution_rootfs_pin_enabled?, fn _ -> true end)
    assert %{"image" => "sha-bbbbbbbbbbbb"} = conn |> get(prefix <> "/capabilities") |> json_response(:ok)

    # Workers that report no rootfs identity keep the tag even when pinned.
    stub(Capacity, :execution_rootfs_source, fn _ -> nil end)
    assert %{"image" => ^tag} = conn |> get(prefix <> "/capabilities") |> json_response(:ok)
  end

  test "capabilities list the sized keys only to the gateway, which asks for them", %{
    conn: conn,
    project: project,
    prefix: prefix
  } do
    stub(Introspection, :token_response, fn _, _ -> grant(project) end)
    stub(FeatureFlags, :bazel_remote_execution_enabled?, fn _ -> true end)
    stub(RemoteExecution, :sized_keys, fn _project -> ["key-a", "key-b"] end)

    # Struo clients read the same capabilities and refuse a response over 64 KiB.
    refute conn |> get(prefix <> "/capabilities") |> json_response(:ok) |> Map.has_key?("sized_keys")

    assert %{"sized_keys" => ["key-a", "key-b"]} =
             conn |> get(prefix <> "/capabilities?sized_keys=1") |> json_response(:ok)
  end

  test "disabled accounts and read-only credentials cannot execute", %{conn: conn, project: project, prefix: prefix} do
    stub(Introspection, :token_response, fn _, _ -> grant(project) end)
    stub(FeatureFlags, :bazel_remote_execution_enabled?, fn _ -> false end)
    reject(&RemoteExecution.submit/2)
    params = %{"hash" => String.duplicate("a", 64), "size" => 10}

    assert conn |> get(prefix <> "/capabilities") |> json_response(:forbidden)
    assert conn |> post(prefix <> "/operations", params) |> json_response(:forbidden)

    stub(FeatureFlags, :bazel_remote_execution_enabled?, fn _ -> true end)
    stub(Introspection, :token_response, fn _, _ -> grant(project, false) end)
    assert conn |> post(prefix <> "/operations", params) |> json_response(:forbidden)
  end

  test "submission returns the operation the scheduler reports", %{conn: conn, project: project, prefix: prefix} do
    stub(Introspection, :token_response, fn _, _ -> grant(project) end)
    stub(FeatureFlags, :bazel_remote_execution_enabled?, fn _ -> true end)
    project_id = project.id

    expect(RemoteExecution, :submit, fn %{id: ^project_id}, %{"hash" => _, "size" => 10} ->
      {:ok, %{id: "op", state: "completed", done: true, response: "result", cacheable: true}}
    end)

    assert %{"id" => "op", "done" => true, "response" => "result", "cacheable" => true} =
             conn
             |> post(prefix <> "/operations", %{"hash" => String.duplicate("a", 64), "size" => 10})
             |> json_response(:accepted)

    for {error, status} <- [
          invalid_request: :bad_request,
          allowance_exhausted: :payment_required,
          fleet_full: :too_many_requests,
          queue_full: :too_many_requests,
          unavailable: :service_unavailable
        ] do
      expect(RemoteExecution, :submit, fn _, _ -> {:error, error} end)
      assert conn |> post(prefix <> "/operations", %{}) |> json_response(status)
    end
  end

  test "leases go to enabled, writable credentials only", %{conn: conn, project: project, prefix: prefix} do
    stub(Introspection, :token_response, fn _, _ -> grant(project) end)
    stub(FeatureFlags, :bazel_remote_execution_enabled?, fn _ -> true end)
    project_id = project.id

    lease = %{
      sandbox_id: "vm",
      endpoint: "http://10.0.0.1:7071",
      nonce: "bm9uY2U=",
      image: "sha-a",
      expires_in_ms: 25_000
    }

    expect(RemoteExecution, :lease, fn %{id: ^project_id} -> {:ok, lease} end)
    assert %{"sandbox_id" => "vm", "nonce" => "bm9uY2U="} = conn |> post(prefix <> "/leases") |> json_response(:ok)

    expect(RemoteExecution, :lease, fn _ -> {:ok, nil} end)
    assert conn |> post(prefix <> "/leases") |> response(:no_content)

    expect(RemoteExecution, :lease, fn _ -> {:error, :allowance_exhausted} end)
    assert %{"message" => message} = conn |> post(prefix <> "/leases") |> json_response(:payment_required)
    assert message =~ "Upgrade to Tuist Pro"

    expect(RemoteExecution, :lease, fn _ -> {:error, :unsupported} end)
    assert conn |> post(prefix <> "/leases") |> json_response(:not_found)

    stub(FeatureFlags, :bazel_remote_execution_enabled?, fn _ -> false end)
    reject(&RemoteExecution.lease/1)
    assert conn |> post(prefix <> "/leases") |> json_response(:forbidden)
  end

  test "operations stay readable after admission is disabled", %{conn: conn, project: project, prefix: prefix} do
    stub(Introspection, :token_response, fn _, _ -> grant(project) end)
    stub(FeatureFlags, :bazel_remote_execution_enabled?, fn _ -> false end)
    id = Ecto.UUID.generate()

    expect(RemoteExecution, :await, fn %{id: _}, ^id, "executing" -> {:ok, %{id: id, state: "completed", done: true}} end)

    assert %{"id" => ^id, "done" => true} =
             conn |> get(prefix <> "/operations/#{id}?after=executing") |> json_response(:ok)

    expect(RemoteExecution, :await, fn _, _, _ -> {:error, :not_found} end)
    assert conn |> get(prefix <> "/operations/#{id}") |> json_response(:not_found)

    stub(Introspection, :token_response, fn _, _ -> %{active: false} end)
    assert conn |> get(prefix <> "/operations/#{id}") |> json_response(:forbidden)
  end
end
