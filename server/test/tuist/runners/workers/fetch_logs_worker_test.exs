defmodule Tuist.Runners.Workers.FetchLogsWorkerTest do
  use TuistTestSupport.Cases.DataCase, async: false

  import Mimic
  import TuistTestSupport.Fixtures.AccountsFixtures

  alias Tuist.GitHub.App
  alias Tuist.OAuth2.SSRFGuard
  alias Tuist.Runners.JobLogs
  alias Tuist.Runners.Jobs
  alias Tuist.Runners.Workers.ArchiveLogsWorker
  alias Tuist.Runners.Workers.FetchLogsWorker
  alias Tuist.VCS

  setup :verify_on_exit!

  setup do
    stub(SSRFGuard, :pin, fn url -> {:ok, url, URI.parse(url).host} end)
    stub(SSRFGuard, :connect_options, fn _host -> [] end)
    :ok
  end

  defp enqueue(account, workflow_job_id) do
    :ok =
      Jobs.enqueue(%{
        workflow_job_id: workflow_job_id,
        account_id: account.id,
        fleet_name: "linux-amd64",
        repository: "acme/cli",
        workflow_run_id: workflow_job_id * 10,
        run_attempt: 1,
        job_name: "build",
        head_branch: "main",
        head_sha: "deadbeef"
      })
  end

  defp args(workflow_job_id, account_id) do
    %{
      "workflow_job_id" => workflow_job_id,
      "account_id" => account_id,
      "installation_id" => 12_345,
      "repository" => "tuist/tuist"
    }
  end

  defp stub_gh_installation_token do
    stub(VCS, :get_github_app_installation_for_account, fn _id ->
      {:ok, %{installation_id: "12345"}}
    end)

    stub(VCS, :installation_api_url, fn _installation -> "https://api.github.com" end)

    stub(App, :get_installation_token, fn _installation, _opts ->
      {:ok, %{token: "ghs_test_token"}}
    end)
  end

  # The worker calls `Req.get` with `:into` so the response body
  # arrives in chunks. Drive the callback synthetically with one or
  # more chunks and return the resulting (mutated) `Req.Response`.
  defp stub_req_stream(chunks) when is_list(chunks) do
    expect(Req, :get, 2, fn opts ->
      case Keyword.fetch!(opts, :url) do
        "https://api.github.com/repos/tuist/tuist/actions/jobs/" <> workflow_job_id_and_suffix ->
          refute Keyword.has_key?(opts, :into)
          assert {"Authorization", "Bearer ghs_test_token"} in opts[:headers]

          workflow_job_id = String.replace_suffix(workflow_job_id_and_suffix, "/logs", "")
          signed_url = "https://objects.githubusercontent.com/logs/#{workflow_job_id}.txt"

          {:ok,
           %Req.Response{
             status: 302,
             headers: %{"location" => [signed_url]},
             body: "",
             private: %{}
           }}

        "https://objects.githubusercontent.com/logs/" <> _path ->
          assert Keyword.has_key?(opts, :into)
          refute Enum.any?(opts[:headers], fn {name, _value} -> String.downcase(name) == "authorization" end)

          resp = %Req.Response{status: 200, private: %{}}

          resp =
            Enum.reduce(chunks, resp, fn chunk, acc ->
              {:cont, {_req, acc}} = opts[:into].({:data, chunk}, {opts, acc})
              acc
            end)

          {:ok, {opts, resp}}
      end
    end)
  end

  defp stub_req_stream(body) when is_binary(body), do: stub_req_stream([body])

  describe "perform/1" do
    test "fetches the log from GitHub, ingests every line, and enqueues the archive worker" do
      account = account_fixture()
      enqueue(account, 9_910_001)
      stub_gh_installation_token()

      body = """
      2026-06-02T15:31:03.111111Z ##[group]Run echo "Hostname: $(hostname)"
      2026-06-02T15:31:03.222222Z Hostname: tuist-tuist-runner-pool-linux-4vcpu-16gb-runner-x
      2026-06-02T15:31:03.333333Z ##[endgroup]
      """

      expect(Req, :get, fn opts ->
        assert opts[:url] ==
                 "https://api.github.com/repos/tuist/tuist/actions/jobs/9910001/logs"

        assert {"Authorization", "Bearer ghs_test_token"} in opts[:headers]
        refute Keyword.has_key?(opts, :into)

        {:ok, %Req.Response{status: 200, body: body, private: %{}}}
      end)

      assert :ok = FetchLogsWorker.perform(%Oban.Job{args: args(9_910_001, account.id)})

      lines = JobLogs.list_for_job(9_910_001)
      assert length(lines) == 3
      assert Enum.at(lines, 0).message =~ "##[group]Run echo"
      assert Enum.at(lines, 1).message =~ "Hostname: tuist-tuist-runner-pool"
      assert Enum.at(lines, 2).message =~ "##[endgroup]"

      assert_enqueued(
        worker: ArchiveLogsWorker,
        args: %{workflow_job_id: 9_910_001, account_id: account.id}
      )
    end

    test "follows GitHub's log archive redirect manually without forwarding the installation token" do
      account = account_fixture()
      enqueue(account, 9_910_005)
      stub_gh_installation_token()

      body = "2026-06-02T15:31:03.111111Z downloaded from signed URL\n"
      signed_url = "https://objects.githubusercontent.com/github-production-repository-file-5/logs.txt"
      pinned_url = "https://93.184.216.34/github-production-repository-file-5/logs.txt"

      expect(SSRFGuard, :pin, fn ^signed_url -> {:ok, pinned_url, "objects.githubusercontent.com"} end)

      expect(SSRFGuard, :connect_options, fn "objects.githubusercontent.com" ->
        [hostname: "objects.githubusercontent.com"]
      end)

      expect(Req, :get, 2, fn opts ->
        case Keyword.fetch!(opts, :url) do
          "https://api.github.com/repos/tuist/tuist/actions/jobs/9910005/logs" ->
            assert opts[:redirect] == false
            assert {"Authorization", "Bearer ghs_test_token"} in opts[:headers]
            refute Keyword.has_key?(opts, :into)

            {:ok,
             {opts,
              %Req.Response{
                status: 302,
                headers: %{"location" => [signed_url]},
                body: "",
                private: %{}
              }}}

          ^pinned_url ->
            assert opts[:connect_options] == [hostname: "objects.githubusercontent.com"]
            assert opts[:finch] == nil
            assert opts[:redirect] == false
            assert Keyword.has_key?(opts, :into)
            refute Enum.any?(opts[:headers], fn {name, _value} -> String.downcase(name) == "authorization" end)

            resp = %Req.Response{status: 200, private: %{}}
            {:cont, {_req, resp}} = opts[:into].({:data, body}, {opts, resp})
            {:ok, {opts, resp}}
        end
      end)

      assert :ok = FetchLogsWorker.perform(%Oban.Job{args: args(9_910_005, account.id)})

      [line] = JobLogs.list_for_job(9_910_005)
      assert line.message == "downloaded from signed URL"

      assert_enqueued(
        worker: ArchiveLogsWorker,
        args: %{workflow_job_id: 9_910_005, account_id: account.id}
      )
    end

    test "snoozes without noise while the log archive is still being finalised (404)" do
      account = account_fixture()
      enqueue(account, 9_910_002)
      stub_gh_installation_token()

      expect(Req, :get, fn _opts ->
        {:ok, %Req.Response{status: 404, body: ""}}
      end)

      # A 404 is the expected response for ~30s after job completion while
      # GitHub finalises the archive. Snoozing keeps the retry off Sentry.
      assert {:snooze, seconds} =
               FetchLogsWorker.perform(%Oban.Job{args: args(9_910_002, account.id), attempt: 1, max_attempts: 5})

      assert seconds > 0

      assert JobLogs.list_for_job(9_910_002) == []
      refute_enqueued(worker: ArchiveLogsWorker, args: %{workflow_job_id: 9_910_002})
    end

    test "keeps snoozing on later attempts inside the snooze budget (404)" do
      account = account_fixture()
      enqueue(account, 9_910_007)
      stub_gh_installation_token()

      expect(Req, :get, fn _opts ->
        {:ok, %Req.Response{status: 404, body: ""}}
      end)

      # A 4th run, after three snoozes, is still inside the snooze budget covering
      # GitHub's publication delay, so we keep snoozing rather than surfacing an error.
      assert {:snooze, seconds} =
               FetchLogsWorker.perform(%Oban.Job{
                 args: args(9_910_007, account.id),
                 attempt: 1,
                 max_attempts: 3,
                 meta: %{"snoozed" => 3}
               })

      assert seconds > 0
    end

    test "gives up quietly after the snooze budget is exhausted (404)" do
      account = account_fixture()
      enqueue(account, 9_910_004)
      stub_gh_installation_token()

      expect(Req, :get, fn _opts ->
        {:ok, %Req.Response{status: 404, body: ""}}
      end)

      # After the snooze budget, a persistent 404 (a job that never ran
      # a step, an archive GitHub never published) is not actionable, so
      # the worker completes rather than discarding with an error.
      assert :ok =
               FetchLogsWorker.perform(%Oban.Job{
                 args: args(9_910_004, account.id),
                 attempt: 1,
                 max_attempts: 3,
                 meta: %{"snoozed" => 5}
               })

      assert JobLogs.list_for_job(9_910_004) == []
      refute_enqueued(worker: ArchiveLogsWorker, args: %{workflow_job_id: 9_910_004})
    end

    test "skips the archive enqueue when the log came back empty" do
      account = account_fixture()
      enqueue(account, 9_910_003)
      stub_gh_installation_token()

      # Empty 200: Req never invokes `:into` because there's no
      # data chunk. The worker should still finish cleanly without
      # enqueueing the archive.
      expect(Req, :get, fn _opts ->
        {:ok, %Req.Response{status: 200, private: %{}}}
      end)

      assert :ok = FetchLogsWorker.perform(%Oban.Job{args: args(9_910_003, account.id)})

      refute_enqueued(worker: ArchiveLogsWorker, args: %{workflow_job_id: 9_910_003})
    end

    test "broadcasts :runner_job_logs_ready so the LiveView refreshes without a manual reload" do
      account = account_fixture()
      enqueue(account, 9_910_020)
      stub_gh_installation_token()

      :ok = Tuist.PubSub.subscribe(JobLogs.topic(9_910_020))

      stub_req_stream("2026-06-02T15:31:03.111111Z hi\n")

      assert :ok = FetchLogsWorker.perform(%Oban.Job{args: args(9_910_020, account.id)})

      assert_receive {:runner_job_logs_ready, %{workflow_job_id: 9_910_020}}, 1_000
    end

    test "does not broadcast when the log came back empty" do
      account = account_fixture()
      enqueue(account, 9_910_021)
      stub_gh_installation_token()

      :ok = Tuist.PubSub.subscribe(JobLogs.topic(9_910_021))

      expect(Req, :get, fn _opts ->
        {:ok, %Req.Response{status: 200, private: %{}}}
      end)

      assert :ok = FetchLogsWorker.perform(%Oban.Job{args: args(9_910_021, account.id)})

      refute_receive {:runner_job_logs_ready, _}, 100
    end

    test "strips the UTF-8 BOM that prefixes GitHub's Logs API response" do
      account = account_fixture()
      enqueue(account, 9_910_010)
      stub_gh_installation_token()

      stub_req_stream("﻿2026-06-02T15:31:03.111111Z Current runner version: '2.334.0'\n")

      assert :ok = FetchLogsWorker.perform(%Oban.Job{args: args(9_910_010, account.id)})

      [line] = JobLogs.list_for_job(9_910_010)
      assert line.message == "Current runner version: '2.334.0'"
      refute line.message =~ "2026-06-02T"
    end

    test "preserves lines that span chunk boundaries when the body arrives in pieces" do
      account = account_fixture()
      enqueue(account, 9_910_020)
      stub_gh_installation_token()

      # Three TCP chunks carving the same payload at awkward
      # offsets (inside the first line's message, inside the next
      # line's timestamp). The worker must stitch the partial
      # tail of each chunk onto the head of the next without
      # losing or splitting any line.
      stub_req_stream([
        "2026-06-02T15:31:03.111111Z First li",
        "ne\n2026-06-02T15:31:03.222222Z Second line\n2026",
        "-06-02T15:31:03.333333Z Third line\n"
      ])

      assert :ok = FetchLogsWorker.perform(%Oban.Job{args: args(9_910_020, account.id)})

      lines = JobLogs.list_for_job(9_910_020)
      assert Enum.map(lines, & &1.message) == ["First line", "Second line", "Third line"]
    end

    test "flushes the trailing partial line when the payload doesn't end in a newline" do
      # Defensive: GitHub's payload ends with `\n` today, but the
      # streaming finaliser handles an unterminated last line so a
      # truncated response doesn't silently drop a row.
      account = account_fixture()
      enqueue(account, 9_910_021)
      stub_gh_installation_token()

      stub_req_stream("2026-06-02T15:31:03.111111Z Only line, no trailing newline")

      assert :ok = FetchLogsWorker.perform(%Oban.Job{args: args(9_910_021, account.id)})

      [line] = JobLogs.list_for_job(9_910_021)
      assert line.message == "Only line, no trailing newline"
    end

    test "uses the account-owned installation and pins the Enterprise API proxy log request" do
      account = account_fixture()
      installation = %{installation_id: "12345", api_url: "https://proxy.example.com/ghe/api/v3"}

      expect(VCS, :get_github_app_installation_for_account, fn id ->
        assert id == account.id
        {:ok, installation}
      end)

      reject(&VCS.get_github_app_installation_by_installation_id/1)
      expect(VCS, :installation_api_url, fn ^installation -> installation.api_url end)

      expect(App, :get_installation_token, fn ^installation, opts ->
        assert opts[:api_url] == installation.api_url
        {:ok, %{token: "proxy-token"}}
      end)

      expect(SSRFGuard, :pin, fn url ->
        assert url == "#{installation.api_url}/repos/tuist/tuist/actions/jobs/9910030/logs"
        {:ok, "https://93.184.216.34/ghe/api/v3/repos/tuist/tuist/actions/jobs/9910030/logs", "proxy.example.com"}
      end)

      expect(SSRFGuard, :connect_options, fn "proxy.example.com" -> [hostname: "proxy.example.com"] end)

      expect(Req, :get, fn opts ->
        assert opts[:url] == "https://93.184.216.34/ghe/api/v3/repos/tuist/tuist/actions/jobs/9910030/logs"
        assert opts[:connect_options] == [hostname: "proxy.example.com"]
        assert opts[:redirect] == false
        assert opts[:finch] == nil
        assert {"Authorization", "Bearer proxy-token"} in opts[:headers]
        {:ok, %Req.Response{status: 200, body: "", private: %{}}}
      end)

      assert :ok = FetchLogsWorker.perform(%Oban.Job{args: args(9_910_030, account.id)})
    end

    for location <- ["https://127.0.0.1/private", "http://169.254.169.254/latest/meta-data", "file:///etc/passwd"] do
      test "rejects unsafe log redirect #{location}" do
        account = account_fixture()
        location = unquote(location)
        stub_gh_installation_token()

        expect(Req, :get, fn _opts ->
          {:ok, %Req.Response{status: 302, headers: %{"location" => [location]}, body: ""}}
        end)

        expected_error =
          if String.starts_with?(location, "https://") do
            expect(SSRFGuard, :pin, fn ^location -> {:error, :private_ip_resolved} end)
            {:ssrf, :private_ip_resolved}
          else
            reject(&SSRFGuard.pin/1)
            :invalid_log_url
          end

        assert {:error, ^expected_error} = FetchLogsWorker.perform(%Oban.Job{args: args(9_910_031, account.id)})
        assert JobLogs.list_for_job(9_910_031) == []
        refute_enqueued(worker: ArchiveLogsWorker, args: %{workflow_job_id: 9_910_031})
      end
    end

    test "waits for GitHub's limit to reset instead of spending its attempts" do
      account = account_fixture()
      stub_gh_installation_token()
      reset = System.os_time(:second) + 2_400

      expect(Req, :get, fn _opts ->
        {:ok,
         %Req.Response{
           status: 403,
           headers: %{"x-ratelimit-remaining" => ["0"], "x-ratelimit-reset" => [to_string(reset)]},
           body: ~s({"message": "API rate limit exceeded for installation ID 12345."})
         }}
      end)

      job = %Oban.Job{args: args(9_910_040, account.id), attempt: 5, max_attempts: 5}

      assert {:snooze, seconds} = FetchLogsWorker.perform(job)
      assert seconds in 2_390..2_700
    end

    test "still fails on a 403 that is a missing permission" do
      account = account_fixture()
      stub_gh_installation_token()

      expect(Req, :get, fn _opts ->
        {:ok,
         %Req.Response{
           status: 403,
           headers: %{"x-ratelimit-remaining" => ["4999"]},
           body: ~s({"message": "Resource not accessible by integration"})
         }}
      end)

      assert {:error, {:unexpected_status, 403, _body}} =
               FetchLogsWorker.perform(%Oban.Job{args: args(9_910_041, account.id)})
    end

    test "does not use an installation ID belonging to a different account" do
      account = account_fixture()

      expect(VCS, :get_github_app_installation_for_account, fn id ->
        assert id == account.id
        {:ok, %{installation_id: "different"}}
      end)

      reject(&App.get_installation_token/2)
      reject(&Req.get/1)
      assert :ok = FetchLogsWorker.perform(%Oban.Job{args: args(9_910_032, account.id)})
    end

    test "is a no-op when the GitHub App installation has been uninstalled" do
      account = account_fixture()
      enqueue(account, 9_910_004)

      stub(VCS, :get_github_app_installation_for_account, fn _ -> {:error, :not_found} end)
      reject(&Req.get/1)

      assert :ok = FetchLogsWorker.perform(%Oban.Job{args: args(9_910_004, account.id)})

      assert JobLogs.list_for_job(9_910_004) == []
    end
  end
end
