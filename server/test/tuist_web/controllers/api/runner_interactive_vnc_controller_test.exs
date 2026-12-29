defmodule TuistWeb.API.RunnerInteractiveVNCControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: false
  use Mimic

  alias Tuist.Accounts
  alias Tuist.Kubernetes.Client, as: K8sClient
  alias Tuist.Repo
  alias Tuist.Runners.InteractiveSession
  alias Tuist.Runners.InteractiveSessions
  alias Tuist.Runners.Jobs
  alias Tuist.Runners.Workers.FlushJobTransitionEventsWorker
  alias Tuist.Runners.WorkflowJobs
  alias TuistTestSupport.Fixtures.AccountsFixtures

  defp running_job(account, workflow_job_id, fleet_name, pod_name) do
    :ok =
      Jobs.enqueue(%{
        workflow_job_id: workflow_job_id,
        account_id: account.id,
        fleet_name: fleet_name,
        repository: "tuist/tuist",
        workflow_run_id: workflow_job_id * 10,
        workflow_name: "CLI",
        run_attempt: 1,
        job_name: "Test",
        head_branch: "main",
        head_sha: "abc"
      })

    {:ok, candidate} = Jobs.pick_queued(fleet_name, [])
    claimed_at = DateTime.utc_now()
    :ok = WorkflowJobs.transition_claimed(candidate.workflow_job_id, pod_name, claimed_at)
    :ok = WorkflowJobs.transition_running(workflow_job_id, "tuist-runner-vnc-api", claimed_at)
    :ok = FlushJobTransitionEventsWorker.perform(%Oban.Job{})
  end

  defp authenticated(conn, user) do
    put_req_header(conn, "authorization", "Bearer #{AccountsFixtures.user_access_token(user)}")
  end

  defp websocket(conn, token) do
    %{conn | host: "www.example.com", req_headers: [{"host", "www.example.com"} | conn.req_headers]}
    |> put_req_header("connection", "upgrade")
    |> put_req_header("upgrade", "websocket")
    |> put_req_header("sec-websocket-key", 16 |> :crypto.strong_rand_bytes() |> Base.encode64())
    |> put_req_header("sec-websocket-version", "13")
    |> put_req_header("x-tuist-runner-vnc-token", token)
  end

  defp create_session(conn, user, job_ref) do
    stub(K8sClient, :patch_pod, fn "tuist-runners", _pod, _patch -> {:ok, %{}} end)

    conn
    |> authenticated(user)
    |> post(~p"/api/runners/interactive/vnc", %{job_ref: job_ref})
    |> json_response(200)
  end

  describe "POST /api/runners/interactive/vnc" do
    test "creates a session and asks the job's host for a relay", %{conn: conn} do
      user = AccountsFixtures.user_fixture()
      running_job(user.account, 73_001, "macos-xcode-26-5", "pod-api-vnc")

      expect(K8sClient, :patch_pod, fn "tuist-runners", "pod-api-vnc", patch ->
        annotations = get_in(patch, ["metadata", "annotations"])
        assert is_binary(annotations[InteractiveSessions.vnc_relay_token_hash_annotation()])
        {:ok, %{}}
      end)

      response =
        conn
        |> authenticated(user)
        |> post(~p"/api/runners/interactive/vnc", %{job_ref: "73001"})
        |> json_response(200)

      assert response["workflow_job_id"] == 73_001
      assert response["state"] == "requested"
      assert response["websocket_url"] =~ "/api/runners/interactive/vnc/connect"
      assert is_binary(response["websocket_protocol"])

      session = Repo.get_by!(InteractiveSession, workflow_job_id: 73_001, kind: :vnc)
      assert session.requested_by_user_id == user.id
    end

    test "refuses a Linux job", %{conn: conn} do
      user = AccountsFixtures.user_fixture()
      running_job(user.account, 73_002, "linux-amd64", "pod-api-vnc-linux")

      conn =
        conn
        |> authenticated(user)
        |> post(~p"/api/runners/interactive/vnc", %{job_ref: "73002"})

      assert json_response(conn, 422)["message"] =~ "macOS"
    end
  end

  describe "GET /api/runners/interactive/vnc/connect" do
    test "answers 425 until the host reports the relay ready, then upgrades", %{conn: conn} do
      stub(System, :get_env, fn
        "TUIST_MACOS_EGRESS_NAMESPACE", _default -> "tailscale-operator"
        name, default -> Mimic.call_original(System, :get_env, [name, default])
      end)

      user = AccountsFixtures.user_fixture()
      running_job(user.account, 73_003, "macos-xcode-26-5", "pod-api-vnc-ready")
      %{"websocket_protocol" => token, "session_id" => session_id} = create_session(conn, user, "73003")

      expect(K8sClient, :get_pod, fn "tuist-runners", "pod-api-vnc-ready" ->
        {:ok, %{"metadata" => %{"annotations" => %{}}}}
      end)

      too_early = build_conn() |> authenticated(user) |> websocket(token) |> get(~p"/api/runners/interactive/vnc/connect")
      assert response(too_early, 425) == ""

      expect(K8sClient, :get_pod, fn "tuist-runners", "pod-api-vnc-ready" ->
        {:ok,
         %{
           "metadata" => %{
             "annotations" => %{
               InteractiveSessions.vnc_session_id_annotation() => Integer.to_string(session_id),
               InteractiveSessions.vnc_state_annotation() => "ready",
               InteractiveSessions.vnc_relay_host_annotation() => "100.88.125.7",
               InteractiveSessions.vnc_relay_port_annotation() => "5901"
             }
           },
           "spec" => %{"nodeName" => "macmini-1"}
         }}
      end)

      ready = build_conn() |> authenticated(user) |> websocket(token) |> get(~p"/api/runners/interactive/vnc/connect")
      assert ready.state == :upgraded
    end

    test "404s for a member using a token another user requested", %{conn: conn} do
      creator = AccountsFixtures.user_fixture()
      member = AccountsFixtures.user_fixture()

      organization =
        AccountsFixtures.organization_fixture(
          name: "runner-vnc-api-#{System.unique_integer([:positive])}",
          creator: creator,
          preload: [:account]
        )

      :ok = Accounts.add_user_to_organization(member, organization, role: :user)
      running_job(organization.account, 73_004, "macos-xcode-26-5", "pod-api-vnc-member")
      %{"websocket_protocol" => token} = create_session(conn, creator, "73004")

      conn = build_conn() |> authenticated(member) |> websocket(token) |> get(~p"/api/runners/interactive/vnc/connect")

      assert response(conn, 404) == ""
    end
  end
end
