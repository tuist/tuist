defmodule Tuist.VCS.RunReportArtifact do
  @moduledoc """
  Publishes a pull request's run report as an HTML document in the Artifacts
  tab GitHub shows on its pull requests.

  It is built from the insights the run report comment was rendered from
  (`Tuist.VCS.get_run_report_sections/1`), plus what only fits in a document:
  how each failed or flaky test did in the project's other CI runs, and the
  source of the changed lines no test covers. GitHub offers artifacts in public
  preview on github.com only, so the comment stays the report everyone gets and
  a failure here is only logged.
  """
  import Ecto.Query

  alias Tuist.ClickHouseRepo
  alias Tuist.FeatureFlags
  alias Tuist.GitHub.Client
  alias Tuist.Projects
  alias Tuist.Repo
  alias Tuist.Tests
  alias Tuist.Tests.Analytics
  alias Tuist.Tests.TestCaseRun
  alias Tuist.VCS
  alias Tuist.VCS.GitHubAppInstallation
  alias Tuist.VCS.RunReportArtifact.Document

  require Logger

  @max_tests 5
  @max_snippets 5
  @snippet_context_lines 3
  @max_snippet_lines 12
  @history_days 30
  @max_timeline_runs 120

  @doc """
  Publishes the report, replacing the project's earlier one on the pull
  request. `urls` are the link builders the comment uses. Always returns `:ok`.
  """
  def publish(%{installation: %GitHubAppInstallation{} = installation, project: project} = params) do
    project = Repo.preload(project, :account)

    if VCS.installation_api_url(installation) == VCS.api_url(:github, nil) and
         FeatureFlags.pull_request_artifacts_enabled?(project.account) do
      put(%{params | project: project})
    end

    :ok
  rescue
    # The comment is already posted, and failing its job would post it again.
    error ->
      Sentry.capture_exception(error, stacktrace: __STACKTRACE__, extra: %{project_id: project.id})
      :ok
  end

  def publish(_params), do: :ok

  defp put(%{installation: installation, project: project} = params) do
    result =
      Client.put_pull_request_artifact(%{
        repository_full_handle: params.repository_full_handle,
        pull_request_number: params.pull_request_number,
        name: name(project),
        html: params |> report() |> Document.render(Document.stylesheet()),
        installation: installation
      })

    with {:error, reason} <- result do
      Logger.warning("Could not publish the run report artifact of project #{project.id}: #{inspect(reason)}")
    end
  end

  # A repository can have several projects connected, each with its own report.
  # GitHub allows letters, numbers, spaces, periods, hyphens and underscores,
  # with a letter or number at both ends.
  defp name(project), do: "Tuist run report - #{project.account.name}.#{project.name}"

  defp report(%{insights: insights, project: project} = params) do
    test_runs = insights.test_runs
    failed = failed_tests(insights.failed_tests_by_run)
    flaky = flaky_tests(insights.flaky_tests_by_run)
    ids = (failed ++ flaky) |> Enum.map(& &1.test_case_id) |> Enum.reject(&is_nil/1) |> Enum.uniq()
    test_run_ids = Enum.map(test_runs, & &1.id)

    Map.merge(insights, %{
      project: project,
      pull_request_number: params.pull_request_number,
      repository_url: Projects.get_repository_url(project),
      urls: params.urls,
      test_counts: Analytics.test_case_counts(project.id, test_runs),
      test_run_metrics: test_run_metrics(project, test_runs),
      failed_tests: failed,
      failed_count: insights.failed_tests_by_run |> Enum.map(&elem(&1, 2)) |> Enum.sum(),
      flaky_tests: flaky,
      flaky_count:
        insights.flaky_tests_by_run |> Enum.flat_map(&elem(&1, 1)) |> Enum.uniq_by(& &1.test_case_id) |> length(),
      history: history(project.id, ids, test_run_ids),
      timeline: timeline(project.id, flaky, test_run_ids),
      snippets: snippets(params)
    })
  end

  defp test_run_metrics(_project, []), do: %{}

  defp test_run_metrics(project, test_runs),
    do: project.id |> Analytics.test_runs_metrics(test_runs) |> Map.new(&{&1.test_run_id, &1})

  defp failed_tests(failed_tests_by_run) do
    failed_tests_by_run
    |> Enum.flat_map(fn {_test_run, test_case_runs, _count} -> test_case_runs end)
    |> Enum.uniq_by(& &1.test_case_id)
    |> Enum.take(@max_tests)
  end

  defp flaky_tests(flaky_tests_by_run) do
    flaky_tests_by_run
    |> Enum.flat_map(fn {_test_run, flaky_tests} -> flaky_tests end)
    |> Enum.uniq_by(& &1.test_case_id)
    |> Enum.take(@max_tests)
    |> Tests.put_flaky_run_details()
  end

  # How each test did in the project's CI runs of the last 30 days other than
  # the reported ones. A run's flaky mark can be written after the run, as a
  # newer version of its row, so runs are counted by ID.
  defp history(_project_id, [], _test_run_ids), do: %{}

  defp history(project_id, test_case_ids, test_run_ids) do
    since = NaiveDateTime.add(NaiveDateTime.utc_now(), -@history_days, :day)

    from(r in ci_runs(project_id),
      where: r.test_case_id in ^test_case_ids,
      where: r.test_run_id not in ^test_run_ids,
      where: r.status != "skipped",
      where: r.ran_at > ^since,
      group_by: r.test_case_id,
      select:
        {r.test_case_id,
         %{
           total: fragment("uniqExact(?)", r.id),
           passed: fragment("uniqExactIf(?, ? = 'success')", r.id, r.status),
           flaky: fragment("uniqExactIf(?, ?)", r.id, r.is_flaky),
           last_flaked_at: type(fragment("maxIf(?, ?)", r.ran_at, r.is_flaky), r.ran_at)
         }}
    )
    |> ClickHouseRepo.all()
    |> Map.new()
  end

  # The CI runs of the only flaky test, oldest first, from its previous flake or
  # the oldest of the latest #{@max_timeline_runs}. With several flaky tests
  # there is no single timeline to draw.
  defp timeline(project_id, [%{test_case_id: test_case_id}], test_run_ids) when not is_nil(test_case_id) do
    runs =
      from(r in ci_runs(project_id),
        where: r.test_case_id == ^test_case_id,
        group_by: r.id,
        order_by: [desc: max(r.ran_at)],
        limit: @max_timeline_runs,
        select: %{
          test_run_id: type(fragment("any(?)", r.test_run_id), r.test_run_id),
          ran_at: max(r.ran_at),
          status: fragment("toString(argMax(?, ?))", r.status, r.inserted_at),
          is_flaky: fragment("argMax(?, ?)", r.is_flaky, r.inserted_at)
        }
      )
      |> ClickHouseRepo.all()
      |> Enum.map(fn run ->
        outcome = if run.is_flaky in [true, 1], do: "flaky", else: run.status
        %{ran_at: run.ran_at, outcome: outcome, reported?: run.test_run_id in test_run_ids}
      end)

    previous_flake = Enum.find_index(runs, &(&1.outcome == "flaky" and not &1.reported?))
    shown = if previous_flake, do: Enum.take(runs, previous_flake + 1), else: runs

    if length(shown) > 1, do: %{runs: Enum.reverse(shown), since_previous_flake?: not is_nil(previous_flake)}
  end

  defp timeline(_project_id, _flaky_tests, _test_run_ids), do: nil

  defp ci_runs(project_id),
    do: from(r in TestCaseRun, where: r.project_id == ^project_id and r.is_ci and r.submission_auth != "network_trusted")

  # The source around the changed lines no test covers, read from GitHub's diff
  # and never stored.
  defp snippets(%{insights: %{coverage: %{status: :complete, patch: %{files: files}} = coverage}} = params) do
    with [_ | _] = missing <- files |> Enum.filter(&(&1.missing_lines != [])) |> Enum.take(@max_snippets),
         {:ok, %{"files" => diff}} <-
           Client.compare_commits(%{
             repository_full_handle: params.repository_full_handle,
             installation: params.installation,
             base: coverage.requested_base_sha,
             head: params.insights.coverage_sha
           }) do
      patches = Map.new(diff, &{&1["filename"], &1["patch"]})

      for file <- missing, lines = snippet_lines(patches[file.path], hd(file.missing_lines)), lines != [] do
        [first, _last] = hd(file.missing_lines)
        %{path: file.path, line: first, lines: lines, more: length(file.missing_lines) - 1}
      end
    else
      _ -> []
    end
  end

  defp snippets(_params), do: []

  defp snippet_lines(patch, [first, last]) do
    patch
    |> head_lines()
    |> Enum.filter(fn {number, _text} ->
      number >= first - @snippet_context_lines and number <= last + @snippet_context_lines
    end)
    |> Enum.take(@max_snippet_lines)
    |> Enum.map(fn {number, text} -> %{number: number, text: text, missing?: number in first..last} end)
  end

  # The numbered lines a unified diff shows of the head's version of a file.
  defp head_lines(nil), do: []

  defp head_lines(patch) do
    patch
    |> String.split("\n")
    |> Enum.reduce({nil, []}, fn
      "@@" <> _ = header, {_number, lines} ->
        case Regex.run(~r/^@@ -\d+(?:,\d+)? \+(\d+)/, header) do
          [_, start] -> {String.to_integer(start), lines}
          _ -> {nil, lines}
        end

      <<mark, text::binary>>, {number, lines} when mark in [?+, ?\s] and is_integer(number) ->
        {number + 1, [{number, text} | lines]}

      _removed_or_note, acc ->
        acc
    end)
    |> elem(1)
    |> Enum.reverse()
  end
end
