defmodule TuistWeb.RunnerJobReportsControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: false
  use Mimic

  import TuistTestSupport.Fixtures.AccountsFixtures

  alias Tuist.Repo
  alias Tuist.Runners.APIJobs
  alias Tuist.Runners.Buildkite
  alias Tuist.Runners.Buildkite.Job
  alias Tuist.Runners.Buildkite.ReportToken
  alias Tuist.Runners.JobLogs
  alias Tuist.Runners.JobReportToken
  alias Tuist.Runners.RunnerSessions
  alias Tuist.Runners.WorkflowJob

  setup do
    %{account: account} = organization_fixture(preload: [:account])

    {:ok, job} =
      %Job{}
      |> Job.changeset(%{
        job_uuid: Ecto.UUID.generate(),
        account_id: account.id,
        organization_slug: "acme",
        pipeline_slug: "ios"
      })
      |> Repo.insert(returning: true)

    token = ReportToken.mint(%{workflow_job_id: job.workflow_job_id, account_id: account.id})

    %{account: account, workflow_job_id: job.workflow_job_id, token: token}
  end

  test "GitLab reports use the assigned job and parse section markers", %{conn: conn, account: account} do
    mapping =
      Repo.insert!(%Tuist.Runners.GitLab.Job{
        account_id: account.id,
        url: "https://gitlab.com",
        job_id: 42,
        project_path: "acme/mobile",
        pipeline_id: 90
      })

    token = JobReportToken.mint(mapping)

    expect(JobLogs, :append, fn [line] ->
      assert line.workflow_job_id == mapping.workflow_job_id
      assert line.account_id == account.id
      assert line.message == "Running tests"
      assert DateTime.to_unix(line.ts) == 1_756_900_000
      :ok
    end)

    conn =
      conn
      |> authed(token)
      |> post("/api/internal/runners/jobs/logs", %{lines: ["section_start:1756900000:script\rRunning tests"]})

    assert response(conn, 204)
  end

  test "API job log posts parse timestamps and answer with the cancellation flag", %{conn: conn, account: account} do
    {:ok, _} = Tuist.Runners.Profiles.create(account, %{name: "ci", platform: :linux, vcpus: 4, memory_gb: 16})
    stub(Tuist.Runners.Allowance, :exhausted?, fn _ -> false end)

    {:ok, job, :created} =
      APIJobs.create_job(account, %{
        profile: "ci",
        repository_url: "https://git.example.com/acme/app.git",
        commit_sha: String.duplicate("a", 40),
        script: "true"
      })

    WorkflowJob |> Repo.get!(job.workflow_job_id) |> Ecto.Changeset.change(status: "running") |> Repo.update!()

    token = JobReportToken.mint(job)

    expect(JobLogs, :append, fn [line] ->
      assert line.workflow_job_id == job.workflow_job_id
      assert line.message == "Running tests"
      assert DateTime.to_unix(line.ts, :millisecond) == 1_756_900_000_123
      :ok
    end)

    assert %{"cancel_requested" => false} =
             conn
             |> authed(token)
             |> post("/api/internal/runners/jobs/logs", %{lines: ["\e_bk;t=1756900000123\aRunning tests"]})
             |> json_response(200)

    assert {:ok, :cancel_requested} = APIJobs.cancel_job(account.id, job.workflow_job_id)
    stub(JobLogs, :append, fn _ -> :ok end)

    assert %{"cancel_requested" => true} =
             build_conn()
             |> authed(token)
             |> post("/api/internal/runners/jobs/logs", %{lines: [], first_line_number: 2})
             |> json_response(200)
  end

  test "GitLab outcomes route to its context with server-observed billing", %{conn: conn, account: account} do
    mapping =
      Repo.insert!(%Tuist.Runners.GitLab.Job{
        account_id: account.id,
        url: "https://gitlab.com",
        job_id: 42,
        project_path: "acme/mobile",
        pipeline_id: 90
      })

    session(account, mapping.workflow_job_id, "gitlab-runner")
    token = JobReportToken.mint(mapping)

    expect(Tuist.Runners.GitLab, :record_job_finished, fn "gitlab-runner", account_id, report ->
      assert account_id == account.id
      assert report == %{workflow_job_id: mapping.workflow_job_id, conclusion: "failure"}
      :ok
    end)

    conn =
      conn |> authed(token) |> post("/api/internal/runners/jobs/finish", %{exit_status: 7, started_at: 0, finished_at: 1})

    assert response(conn, 204)
  end

  # Buildkite dispatch opens the session with the execution binding already
  # set: the acquisition token names one job, so unlike the GitHub lane
  # there is nothing to learn from a later webhook.
  defp session(account, workflow_job_id, runner_name) do
    {:ok, session} =
      RunnerSessions.open(%{
        workflow_job_id: workflow_job_id,
        executed_workflow_job_id: workflow_job_id,
        account_id: account.id,
        fleet_name: "linux-amd64",
        platform: :linux,
        vcpus: 2,
        memory_gb: 8,
        pod_name: "tuist-runner-pod-1",
        runner_name: runner_name,
        started_at: DateTime.utc_now()
      })

    session
  end

  defp authed(conn, token), do: put_req_header(conn, "authorization", "Bearer #{token}")

  describe "POST logs" do
    test "appends the agent's log lines against the token's job", %{
      conn: conn,
      account: account,
      workflow_job_id: workflow_job_id,
      token: token
    } do
      expect(JobLogs, :append, fn lines ->
        assert [first, second] = lines
        assert first.workflow_job_id == workflow_job_id
        assert first.account_id == account.id
        assert first.line_number == 1
        assert first.message == "Running tests"
        assert second.line_number == 2
        :ok
      end)

      conn =
        conn
        |> authed(token)
        |> post("/api/internal/runners/jobs/logs", %{
          "lines" => ["\e_bk;t=1756900000000\aRunning tests", "All tests passed"],
          "first_line_number" => 1
        })

      assert response(conn, 204)
    end

    test "rejects a body whose lines are not strings", %{conn: conn, token: token} do
      conn =
        conn
        |> authed(token)
        |> post("/api/internal/runners/jobs/logs", %{"lines" => [1, 2]})

      assert json_response(conn, 400)["error"] =~ "lines"
    end

    test "refuses a forged report token", %{conn: conn} do
      conn =
        conn
        |> authed("not-a-real-token")
        |> post("/api/internal/runners/jobs/logs", %{"lines" => ["x"]})

      assert json_response(conn, 401)["error"] == "invalid report token"
    end

    test "refuses an unauthenticated request", %{conn: conn} do
      conn = post(conn, "/api/internal/runners/jobs/logs", %{"lines" => []})

      assert json_response(conn, 401)["error"] == "missing bearer token"
    end

    test "refuses a token whose job no longer exists", %{conn: conn, account: account} do
      # A signature alone is not enough: the job it names has to still be a
      # Buildkite job of that account, or the ingest would key rows on a
      # job nothing owns.
      token = ReportToken.mint(%{workflow_job_id: 1_000_000_000_000_999, account_id: account.id})

      conn =
        conn
        |> authed(token)
        |> post("/api/internal/runners/jobs/logs", %{"lines" => ["x"]})

      assert json_response(conn, 401)["error"] == "invalid report token"
    end

    test "answers 503 when the Postgres pool cannot serve the request", %{conn: conn, token: token} do
      # Dec 16: the pool was exhausted platform-wide and every chunk got a
      # 500. A 503 with Retry-After tells the hook the chunk is worth
      # sending again.
      stub(Repo, :get_by, fn _queryable, _clauses ->
        raise DBConnection.ConnectionError,
          message: "connection not available and request was dropped from queue after 1727ms",
          reason: :queue_timeout
      end)

      conn =
        conn
        |> authed(token)
        |> post("/api/internal/runners/jobs/logs", %{"lines" => ["x"], "first_line_number" => 1})

      assert json_response(conn, 503)["error"] =~ "temporarily unavailable"
      assert get_resp_header(conn, "retry-after") == ["1"]
    end

    test "answers 503 when the log store cannot take the lines", %{conn: conn, token: token} do
      expect(JobLogs, :append, fn _lines -> raise DBConnection.ConnectionError, "ingestion deadline exceeded" end)

      conn =
        conn
        |> authed(token)
        |> post("/api/internal/runners/jobs/logs", %{"lines" => ["x"], "first_line_number" => 1})

      assert json_response(conn, 503)["error"] =~ "temporarily unavailable"
    end
  end

  describe "POST logs bounds" do
    test "refuses lines past the per-job ceiling", %{conn: conn, token: token} do
      # The byte cap bounds one request; without a ceiling on the line
      # number the same token could keep appending fresh batches.
      conn =
        conn
        |> authed(token)
        |> post("/api/internal/runners/jobs/logs", %{
          "lines" => ["x"],
          "first_line_number" => 1_000_001
        })

      assert json_response(conn, 400)["error"] =~ "first_line_number"
    end

    test "refuses logs once the job has been settled past the grace window", %{
      conn: conn,
      account: account,
      workflow_job_id: workflow_job_id,
      token: token
    } do
      long_ago = DateTime.add(DateTime.utc_now(), -3600, :second)

      Repo.insert!(%WorkflowJob{
        workflow_job_id: workflow_job_id,
        account_id: account.id,
        provider: "buildkite",
        status: "completed",
        fleet_name: "linux-amd64",
        enqueued_at: long_ago,
        completed_at: long_ago
      })

      conn =
        conn
        |> authed(token)
        |> post("/api/internal/runners/jobs/logs", %{"lines" => ["x"], "first_line_number" => 1})

      assert json_response(conn, 410)["error"] =~ "no longer accepting"
    end

    test "still accepts the upload that follows a job's finish report", %{
      conn: conn,
      account: account,
      workflow_job_id: workflow_job_id,
      token: token
    } do
      Repo.insert!(%WorkflowJob{
        workflow_job_id: workflow_job_id,
        account_id: account.id,
        provider: "buildkite",
        status: "completed",
        fleet_name: "linux-amd64",
        enqueued_at: DateTime.utc_now(),
        completed_at: DateTime.utc_now()
      })

      expect(JobLogs, :append, fn _lines -> :ok end)

      conn =
        conn
        |> authed(token)
        |> post("/api/internal/runners/jobs/logs", %{"lines" => ["x"], "first_line_number" => 1})

      assert response(conn, 204)
    end
  end

  describe "POST finish" do
    test "reports the job's window and outcome", %{
      conn: conn,
      account: account,
      workflow_job_id: workflow_job_id,
      token: token
    } do
      session(account, workflow_job_id, "runner-1")

      expect(Buildkite, :record_job_finished, fn "runner-1", account_id, report ->
        assert account_id == account.id
        assert report.workflow_job_id == workflow_job_id
        assert report.conclusion == "success"
        # The window is measured server-side, so timestamps in the body
        # are not carried into the report at all.
        refute Map.has_key?(report, :started_at)
        refute Map.has_key?(report, :ended_at)
        :ok
      end)

      conn =
        conn
        |> authed(token)
        |> post("/api/internal/runners/jobs/finish", %{
          "exit_status" => 0,
          "cancelled" => false,
          "started_at" => 1_750_684_800,
          "finished_at" => 1_750_684_860
        })

      assert response(conn, 204)
    end

    test "reports a cancelled job as cancelled rather than failed", %{
      conn: conn,
      account: account,
      workflow_job_id: workflow_job_id,
      token: token
    } do
      session(account, workflow_job_id, "runner-1")

      expect(Buildkite, :record_job_finished, fn _runner, _account_id, report ->
        assert report.conclusion == "cancelled"
        :ok
      end)

      conn =
        conn
        |> authed(token)
        |> post("/api/internal/runners/jobs/finish", %{
          "exit_status" => 1,
          "cancelled" => true
        })

      assert response(conn, 204)
    end

    test "accepts a duplicate report once the session is closed", %{conn: conn, token: token} do
      # No open session: the job is settled, so a retried report is not
      # something the hook should keep retrying.
      reject(&Buildkite.record_job_finished/3)

      conn =
        conn
        |> authed(token)
        |> post("/api/internal/runners/jobs/finish", %{"exit_status" => 0})

      assert response(conn, 204)
    end

    test "fails the request when the window could not be recorded", %{
      conn: conn,
      account: account,
      workflow_job_id: workflow_job_id,
      token: token
    } do
      session(account, workflow_job_id, "runner-1")

      expect(Buildkite, :record_job_finished, fn _runner, _account_id, _report ->
        {:error, :session_execution_write_failed}
      end)

      conn =
        conn
        |> authed(token)
        |> post("/api/internal/runners/jobs/finish", %{"exit_status" => 0})

      assert json_response(conn, 500)["error"] == "finish report failed"
    end
  end
end
