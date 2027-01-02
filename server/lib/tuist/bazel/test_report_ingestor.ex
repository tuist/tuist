defmodule Tuist.Bazel.TestReportIngestor do
  @moduledoc false

  alias Tuist.Projects.Project
  alias Tuist.ReportActor
  alias Tuist.ReportDate
  alias Tuist.Tests
  alias Tuist.Tests.JunitReport

  require Logger

  def ingest(%Project{} = project, invocation, test_results, test_summaries)
      when is_map(invocation) and is_list(test_results) and is_list(test_summaries) do
    results_by_target = Enum.group_by(test_results, & &1.target_label)
    summaries_by_target = Map.new(test_summaries, &{&1.target_label, &1})

    test_modules =
      results_by_target
      |> Map.keys()
      |> Kernel.++(Map.keys(summaries_by_target))
      |> Enum.uniq()
      |> Enum.map(fn target_label ->
        target_results = Map.get(results_by_target, target_label, [])
        test_summary = Map.get(summaries_by_target, target_label)

        reports =
          target_results
          |> Enum.sort_by(&{&1.run, &1.shard, &1.attempt})
          |> Enum.map(fn result ->
            result
            |> parse_report()
            |> Map.update!(:test_cases, fn cases ->
              Enum.map(cases, &Map.put(&1, :execution, {result.run, result.shard}))
            end)
          end)

        test_cases = aggregate_test_cases(reports)

        %{
          name: target_label,
          status: module_status(test_summary, target_results),
          duration: module_duration(test_summary, target_results),
          test_suites: suites_from_cases(test_cases),
          test_cases: test_cases
        }
      end)

    test_modules = mark_quarantined_cases(project, invocation, test_modules)
    attributes = test_attributes(project, invocation, test_results, test_modules)

    case Tests.create_test(attributes) do
      {:ok, test} ->
        {:ok, test}

      {:error, changeset} ->
        Logger.warning("bazel: could not persist structured test report: #{inspect(changeset.errors)}")
        {:error, :persistence}
    end
  end

  def ingest(_, _, _, _), do: {:error, :invalid_input}

  defp mark_quarantined_cases(project, invocation, test_modules) do
    identities =
      for module <- test_modules, test_case <- module.test_cases do
        Tests.generate_test_case_id(project.id, test_case.name, module.name, test_case.test_suite_name)
      end

    states =
      Tests.get_test_case_states_at(project.id, identities, Map.get(invocation, :started_at) || invocation.finished_at)

    Enum.map(test_modules, fn module ->
      Map.update!(module, :test_cases, fn cases ->
        Enum.map(cases, fn test_case ->
          id = Tests.generate_test_case_id(project.id, test_case.name, module.name, test_case.test_suite_name)
          Map.put(test_case, :is_quarantined, states[id].state in Tests.active_quarantine_states())
        end)
      end)
    end)
  end

  defp parse_report(%{junit_content: report}) when is_binary(report) do
    case JunitReport.parse(report) do
      {:ok, parsed} ->
        parsed

      {:error, reason} ->
        Logger.warning("bazel: could not parse structured test report: #{inspect(reason)}")
        %{test_suites: [], test_cases: []}
    end
  end

  defp parse_report(_result), do: %{test_suites: [], test_cases: []}

  defp aggregate_test_cases(reports) do
    reports
    |> Enum.flat_map(& &1.test_cases)
    |> Enum.group_by(&{&1.name, &1.test_suite_name})
    |> Enum.map(fn {_identity, cases} ->
      final_executions = cases |> Enum.group_by(& &1.execution) |> Enum.map(fn {_, attempts} -> List.last(attempts) end)

      latest =
        cases
        |> List.last()
        |> Map.delete(:execution)
        |> Map.put(:status, aggregate_status(final_executions))
        |> Map.put(:failures, cases |> Enum.flat_map(& &1.failures) |> Enum.uniq())

      Map.put(
        latest,
        :repetitions,
        cases
        |> Enum.with_index(1)
        |> Enum.map(fn {test_case, number} ->
          test_case
          |> Map.take([:status, :duration, :failures])
          |> Map.put(:repetition_number, number)
          |> Map.put(:name, "Attempt #{number}")
        end)
      )
    end)
  end

  defp suites_from_cases(test_cases) do
    test_cases
    |> Enum.group_by(& &1.test_suite_name)
    |> Enum.map(fn {name, cases} ->
      %{
        name: name,
        status: aggregate_status(cases),
        duration: Enum.sum(Enum.map(cases, & &1.duration))
      }
    end)
  end

  defp module_status(%{status: "failure"}, _test_results), do: "failure"
  defp module_status(%{status: "skipped"}, _test_results), do: "skipped"
  defp module_status(%{status: _status}, _test_results), do: "success"

  defp module_status(nil, test_results) do
    final_attempts =
      test_results
      |> Enum.group_by(&{&1.run, &1.shard})
      |> Enum.map(fn {_run_and_shard, attempts} -> Enum.max_by(attempts, & &1.attempt) end)

    aggregate_status(final_attempts)
  end

  defp module_duration(%{duration_ms: duration_ms}, _test_results), do: bounded_duration(duration_ms)

  defp module_duration(nil, test_results) do
    bounded_duration(Enum.sum(Enum.map(test_results, & &1.duration_ms)))
  end

  defp test_attributes(project, invocation, test_results, test_modules) do
    target_labels = test_modules |> Enum.map(& &1.name) |> Enum.sort()
    target_patterns = if invocation.target_patterns == [], do: target_labels, else: invocation.target_patterns
    target_patterns = target_patterns |> Enum.reject(&String.starts_with?(&1, "-")) |> Enum.uniq() |> Enum.sort()

    %{
      id: invocation.test_run_id,
      project_id: project.id,
      account_id: project.account_id,
      claimed_actor_id: ReportActor.claimed_actor_id(invocation),
      submission_auth:
        if(Map.get(invocation, :submission_auth) == "network_trusted", do: "network_trusted", else: "token"),
      duration: bounded_duration(invocation.duration_ms),
      status: test_status(invocation.exit_code, test_modules),
      scheme: target_patterns |> Enum.join(" ") |> String.slice(0, 1_024),
      model_identifier: "",
      macos_version: "",
      xcode_version: "",
      git_branch: invocation.git_branch,
      git_ref: git_ref(invocation.git_branch),
      git_commit_sha: invocation.git_commit_sha,
      ran_at: invocation.finished_at |> DateTime.from_naive!("Etc/UTC") |> ReportDate.limit(),
      is_ci: invocation.is_ci or Enum.any?(test_results, & &1.is_ci),
      build_system: "bazel",
      bazel_invocation_id: invocation.invocation_id,
      test_modules: test_modules
    }
  end

  defp git_ref(""), do: ""
  defp git_ref(branch), do: "refs/heads/#{branch}"

  defp test_status(exit_code, _test_modules) when exit_code != 0, do: "failure"

  defp test_status(_exit_code, test_modules) do
    if test_modules != [] and Enum.all?(test_modules, &(&1.status == "skipped")), do: "skipped", else: "success"
  end

  defp aggregate_status(items) do
    cond do
      Enum.any?(items, &(&1.status == "failure")) -> "failure"
      items != [] and Enum.all?(items, &(&1.status == "skipped")) -> "skipped"
      true -> "success"
    end
  end

  defp bounded_duration(value) when is_integer(value), do: min(max(value, 0), 2_147_483_647)
  defp bounded_duration(_), do: 0
end
