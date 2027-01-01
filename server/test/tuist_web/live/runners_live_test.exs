defmodule TuistWeb.RunnersLiveTest do
  use TuistTestSupport.Cases.ConnCase, async: false
  use TuistTestSupport.Cases.LiveCase
  use Mimic

  import Phoenix.LiveViewTest

  alias Tuist.Runners.Concurrency
  alias Tuist.Runners.Jobs
  alias Tuist.Runners.Workers.FlushJobTransitionEventsWorker
  alias Tuist.Runners.WorkflowJobs
  alias TuistTestSupport.Fixtures.AccountsFixtures

  # render_async/2 is LiveViewTest's first-party hook for waiting on async assigns.
  # The runners widgets cross analytics-backed async work that can be slower on CI,
  # so keep an explicit timeout until we have a deterministic non-time-based drain.
  @render_async_timeout 1_000

  setup %{conn: conn} do
    user = AccountsFixtures.user_fixture()

    %{account: account} =
      AccountsFixtures.organization_fixture(
        name: "runners-org-#{System.unique_integer([:positive])}",
        creator: user,
        preload: [:account]
      )

    conn =
      conn
      |> assign(:selected_account, account)
      |> log_in_user(user)

    %{conn: conn, user: user, account: account}
  end

  test "renders summary cards + both widgets with seeded jobs", %{conn: conn, account: account} do
    :ok =
      Jobs.enqueue(%{
        workflow_job_id: 70_001,
        account_id: account.id,
        fleet_name: "fleet-x",
        repository: "tuist/tuist",
        workflow_run_id: 700_010,
        workflow_name: "Server",
        run_attempt: 1,
        job_name: "Docker build",
        head_branch: "main",
        head_sha: "abcdef0"
      })

    # Recent jobs card only surfaces completed work, so walk the job
    # through the full state machine before asserting it shows up.
    {:ok, candidate} = Jobs.pick_queued("fleet-x", [])
    claimed_at = DateTime.utc_now()
    :ok = WorkflowJobs.transition_claimed(candidate.workflow_job_id, "pod-1", claimed_at)
    :ok = WorkflowJobs.transition_running(70_001, "runner-x", claimed_at)
    {:ok, _} = Jobs.complete(70_001, "success")

    flush_outbox!()

    {:ok, lv, _html} = live(conn, ~p"/#{account.name}/runners")
    html = render_async(lv, @render_async_timeout)

    assert html =~ "Total jobs"
    assert html =~ "Avg. job duration"
    assert html =~ "Avg. pipeline duration"
    assert html =~ "Concurrency"
    assert html =~ "16 vCPU limit"
    assert html =~ "48 GB limit"
    assert html =~ "Current: 16 vCPU limit"
    refute has_element?(lv, "[data-part=concurrency-limit-history]")
    assert html =~ "runners-concurrency-platform-dropdown"
    assert html =~ "runners-concurrency-macos-vcpus-chart"
    assert html =~ "runners-concurrency-macos-memory-chart"
    assert has_element?(lv, ".noora-card__section[data-part=concurrency-chart][data-chart-frame=standard]")
    refute html =~ "runners-concurrency-linux-vcpus-chart"
    refute html =~ "No limit hits"
    refute html =~ "Limit reached in"
    assert concurrency_after_analytics?(html)
    assert html =~ "Recent jobs"
    assert html =~ "Server"
    assert html =~ "Docker build"
  end

  test "charts only succeeded and failed runs", %{conn: conn, account: account} do
    complete_run(account, 70_002, 700_020, "success")
    complete_run(account, 70_003, 700_021, "cancelled")

    flush_outbox!()

    {:ok, lv, _html} = live(conn, ~p"/#{account.name}/runners")
    html = render_async(lv, @render_async_timeout)

    # The cancelled run carries no real duration, so it must not draw a
    # bar. Only the succeeded run remains on each chart.
    for chart_id <- ["runners-recent-workflows-chart", "runners-recent-jobs-chart"] do
      data = chart_series_data(html, chart_id)
      assert length(data) == 1
      assert Enum.all?(data, &(&1["value"] != nil))
    end
  end

  test "lists only succeeded and failed jobs in the recent jobs card", %{conn: conn, account: account} do
    complete_run(account, 70_004, 700_022, "success")
    complete_run(account, 70_006, 700_024, "cancelled")
    skip_run(account, 70_005, 700_023)

    {:ok, lv, _html} = live(conn, ~p"/#{account.name}/runners")
    html = render_async(lv, @render_async_timeout)
    table = recent_jobs_table(html)

    assert table =~ "Docker build"
    refute table =~ "Gated job"
    refute table =~ "Skipped"
    refute table =~ "Cancelled"
  end

  test "lists only succeeded and failed runs in the recent workflows card", %{conn: conn, account: account} do
    complete_run(account, 70_007, 700_025, "success")
    complete_run(account, 70_008, 700_026, "cancelled")
    skip_run(account, 70_009, 700_027)

    {:ok, lv, _html} = live(conn, ~p"/#{account.name}/runners")
    html = render_async(lv, @render_async_timeout)
    table = recent_workflows_table(html)

    assert table =~ "Success"
    refute table =~ "Skipped"
    refute table =~ "Cancelled"
  end

  test "shows empty state when the account has no jobs", %{conn: conn, account: account} do
    flush_outbox!()

    {:ok, lv, _html} = live(conn, ~p"/#{account.name}/runners")
    html = render_async(lv, @render_async_timeout)

    assert html =~ "Recent pipelines"
    assert html =~ "Concurrency"
    assert html =~ "Recent jobs"
    assert html =~ "No jobs yet"
    assert html =~ "Get started"
    assert Enum.all?(view_more_buttons(html), &disabled?/1)
  end

  test "tells an account whose recent work was all filtered out from one with no jobs", %{
    conn: conn,
    account: account
  } do
    skip_run(account, 70_010, 700_028)

    {:ok, lv, _html} = live(conn, ~p"/#{account.name}/runners")
    html = render_async(lv, @render_async_timeout)

    assert html =~ "Every recent job was skipped or cancelled"
    assert html =~ "Every recent pipeline run was skipped or cancelled"
    refute html =~ "No jobs yet"
    # The rows exist behind the Jobs and Pipelines pages' own filters,
    # so the way there must stay open and the onboarding link away.
    refute html =~ "Get started"
    assert Enum.all?(view_more_buttons(html), &(not disabled?(&1)))
  end

  test "shows only the selected concurrency platform", %{conn: conn, account: account} do
    flush_outbox!()

    {:ok, lv, _html} =
      live(conn, ~p"/#{account.name}/runners?concurrency-platform=linux")

    html = render_async(lv, @render_async_timeout)

    assert html =~ "16 vCPU limit"
    assert html =~ "64 GB limit"
    assert html =~ "runners-concurrency-linux-vcpus-chart"
    assert html =~ "runners-concurrency-linux-memory-chart"
    refute html =~ "runners-concurrency-macos-vcpus-chart"
  end

  test "marks only known historical limit buckets and preserves stepped thresholds and gaps" do
    [usage, limit] =
      TuistWeb.RunnersLive.concurrency_chart_series([18, 12, 18, 18, 24, 30], [nil, 12, 12, 24, 24, nil], "Peak CPU")

    assert usage.name == "Peak CPU"
    assert usage.itemStyle.color == "var:noora-chart-primary"

    assert usage.data == [
             18,
             %{value: 12, itemStyle: %{color: "var:noora-chart-destructive"}},
             %{value: 18, itemStyle: %{color: "var:noora-chart-destructive"}},
             18,
             %{value: 24, itemStyle: %{color: "var:noora-chart-destructive"}},
             30
           ]

    assert limit.data == [nil, 12, 12, 24, 24, nil]
    assert limit.step == "end"
    refute limit.connectNulls
    assert limit.name == "Concurrency limit"
    assert limit.itemStyle.color == "var:noora-chart-destructive"
    assert limit.lineStyle.type == "dashed"

    assert TuistWeb.RunnersLive.concurrency_chart_options("last-7-days").legend.left == "left"

    assert TuistWeb.RunnersLive.concurrency_chart_options("last-24-hours").xAxis.axisLabel.formatter ==
             "fn:toLocaleDateHour"

    assert TuistWeb.RunnersLive.concurrency_chart_options("last-7-days").xAxis.axisLabel.formatter ==
             "fn:toLocaleDate"

    assert TuistWeb.RunnersLive.concurrency_chart_options("last-7-days").xAxis.axisLabel.interval == 23

    assert TuistWeb.RunnersLive.concurrency_chart_options("last-30-days").xAxis.axisLabel.formatter ==
             "fn:toLocaleDate"

    assert TuistWeb.RunnersLive.concurrency_chart_options("last-30-days").xAxis.axisLabel.interval == 47

    assert TuistWeb.RunnersLive.concurrency_chart_options("last-7-days").tooltip.dateFormat == "hour"
  end

  test "charts historical resource limits independently of current summaries" do
    usage = %{
      dates: ["2026-11-15T10:00:00Z", "2026-11-15T11:00:00Z"],
      linux: %{vcpus: [12, 18], memory_gb: [24, 36]},
      macos: %{vcpus: [4, 8], memory_gb: [12, 24]},
      limits: %{
        linux: %{vcpus: [nil, 16], memory_gb: [nil, 32]},
        macos: %{vcpus: [4, 8], memory_gb: [12, 24]}
      }
    }

    summaries = [
      %{platform: :linux, limit_vcpus: 64, limit_memory_gb: 128},
      %{platform: :macos, limit_vcpus: 16, limit_memory_gb: 48}
    ]

    [cpu, memory] = TuistWeb.RunnersLive.concurrency_charts(usage, summaries, "linux")
    assert cpu.limits == [nil, 16]
    assert cpu.values == [12, 18]
    assert cpu.limit_label == "64 vCPU limit"
    assert memory.limits == [nil, 32]
    assert memory.limit_label == "128 GB limit"

    [cpu, memory] = TuistWeb.RunnersLive.concurrency_charts(usage, summaries, "macos")
    assert cpu.limits == [4, 8]
    assert memory.limits == [12, 24]
  end

  test "refreshes current limits and chart thresholds without a change-history list", %{conn: conn, account: account} do
    # Leave room in the explicitly selected window for an edit after mounting.
    params = %{
      "concurrency-platform" => "linux",
      "analytics-date-range" => "custom",
      "analytics-start-date" => DateTime.to_iso8601(DateTime.add(DateTime.utc_now(), -1, :day)),
      "analytics-end-date" => DateTime.to_iso8601(DateTime.add(DateTime.utc_now(), 1, :hour))
    }

    {:ok, lv, _html} = live(conn, ~p"/#{account.name}/runners?#{params}")
    render_async(lv, @render_async_timeout)

    assert {:ok, _} = Concurrency.update_limits(account, %{runner_linux_vcpus_limit: 64})
    send(lv.pid, :refresh_concurrency)
    html = render_async(lv, @render_async_timeout)

    assert html =~ "Current: 64 vCPU limit"
    assert 64 in chart_series_data(html, "runners-concurrency-linux-vcpus-chart", 1)
    refute has_element?(lv, "[data-part=concurrency-limit-history]")
  end

  test "refreshes limits on account-scoped concurrency broadcasts", %{conn: conn, account: account} do
    {:ok, lv, _html} = live(conn, ~p"/#{account.name}/runners?concurrency-platform=linux")
    render_async(lv, @render_async_timeout)

    assert {:ok, _} = Concurrency.update_limits(account, %{runner_linux_vcpus_limit: 96})
    send(lv.pid, {:runner_concurrency_limits_changed, %{account_id: account.id + 1}})
    assert render(lv) =~ "Current: 16 vCPU limit"

    Tuist.PubSub.broadcast(%{account_id: account.id}, Concurrency.topic(account.id), :runner_concurrency_limits_changed)
    html = render_async(lv, @render_async_timeout)
    assert html =~ "Current: 96 vCPU limit"
    # The relative preset's snapshot ended at mount, before this change.
    refute 96 in chart_series_data(html, "runners-concurrency-linux-vcpus-chart", 1)
  end

  test "refresh keeps custom historical windows instead of including newer changes", %{conn: conn, account: account} do
    params = %{
      "concurrency-platform" => "linux",
      "analytics-date-range" => "custom",
      "analytics-start-date" => DateTime.to_iso8601(DateTime.add(DateTime.utc_now(), -2, :day)),
      "analytics-end-date" => DateTime.to_iso8601(DateTime.add(DateTime.utc_now(), -1, :day))
    }

    {:ok, lv, _html} = live(conn, ~p"/#{account.name}/runners?#{params}")
    render_async(lv, @render_async_timeout)

    assert {:ok, _} = Concurrency.update_limits(account, %{runner_linux_vcpus_limit: 112})
    send(lv.pid, :refresh_concurrency)
    html = render_async(lv, @render_async_timeout)

    assert html =~ "Current: 112 vCPU limit"
    assert Enum.all?(chart_series_data(html, "runners-concurrency-linux-vcpus-chart", 1), &is_nil/1)
  end

  defp complete_run(account, workflow_job_id, workflow_run_id, conclusion) do
    :ok =
      Jobs.enqueue(%{
        workflow_job_id: workflow_job_id,
        account_id: account.id,
        fleet_name: "fleet-x",
        repository: "tuist/tuist",
        workflow_run_id: workflow_run_id,
        workflow_name: "Server",
        run_attempt: 1,
        job_name: "Docker build",
        head_branch: "main",
        head_sha: "abcdef#{workflow_job_id}"
      })

    {:ok, candidate} = Jobs.pick_queued("fleet-x", [])
    claimed_at = DateTime.utc_now()
    :ok = WorkflowJobs.transition_claimed(candidate.workflow_job_id, "pod-#{workflow_job_id}", claimed_at)
    :ok = WorkflowJobs.transition_running(workflow_job_id, "runner-#{workflow_job_id}", claimed_at)
    {:ok, _} = Jobs.complete(workflow_job_id, conclusion)
    flush_outbox!()
  end

  # A job gated out by an `if:` condition never reaches a runner, so
  # GitHub delivers `completed`/`skipped` with no preceding `queued`.
  defp skip_run(account, workflow_job_id, workflow_run_id) do
    :ok =
      Jobs.record_completed(
        %{
          workflow_job_id: workflow_job_id,
          account_id: account.id,
          fleet_name: "fleet-x",
          repository: "tuist/tuist",
          workflow_run_id: workflow_run_id,
          workflow_name: "Server",
          run_attempt: 1,
          job_name: "Gated job",
          head_branch: "main",
          head_sha: "abcdef#{workflow_job_id}"
        },
        "skipped"
      )

    flush_outbox!()
  end

  # Noora renders an enabled button with a `navigate` as a link, and a
  # disabled one as a plain `<button disabled>`. Both cards carry one,
  # so anything other than two means the lookup, not the page, changed.
  defp view_more_buttons(html) do
    buttons =
      html
      |> Floki.parse_document!()
      |> Floki.find("a, button")
      |> Enum.filter(&(&1 |> Floki.text() |> String.contains?("View more")))

    assert length(buttons) == 2
    buttons
  end

  defp disabled?({"button", attrs, _}), do: Enum.any?(attrs, fn {name, _} -> name == "disabled" end)
  defp disabled?({"a", _attrs, _}), do: false

  defp recent_jobs_table(html), do: table_text(html, "recent-jobs-table")

  defp recent_workflows_table(html), do: table_text(html, "recent-workflows-table")

  defp table_text(html, part) do
    html
    |> Floki.parse_document!()
    |> Floki.find("[data-part='#{part}']")
    |> Floki.text()
  end

  defp chart_series_data(html, chart_id, series_index \\ 0) do
    json =
      html
      |> Floki.parse_document!()
      |> Floki.find("##{chart_id} [data-part='data']")
      |> Floki.text()

    json
    |> JSON.decode!()
    |> Map.fetch!("series")
    |> Enum.at(series_index)
    |> Map.fetch!("data")
  end

  defp concurrency_after_analytics?(html) do
    {analytics_position, _} = :binary.match(html, "data-part=\"analytics\"")
    {concurrency_position, _} = :binary.match(html, "data-part=\"concurrency-card\"")
    concurrency_position > analytics_position
  end

  defp flush_outbox! do
    :ok = FlushJobTransitionEventsWorker.perform(%Oban.Job{})
  end
end
