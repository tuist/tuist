defmodule Tuist.Runners.JobStepsTest do
  use TuistTestSupport.Cases.DataCase, async: true

  alias Tuist.Runners.JobLogs
  alias Tuist.Runners.JobSteps

  defp step(workflow_job_id, account_id, number, attrs \\ %{}) do
    Map.merge(
      %{
        workflow_job_id: workflow_job_id,
        account_id: account_id,
        number: number,
        name: "Step #{number}",
        status: "completed",
        conclusion: "success",
        started_at: ~U[2026-05-28 10:00:00.000000Z],
        completed_at: ~U[2026-05-28 10:00:05.000000Z]
      },
      attrs
    )
  end

  describe "record/1" do
    test "is a no-op on an empty list" do
      assert :ok = JobSteps.record([])
      assert JobSteps.list_for_job(900_000) == []
    end

    test "persists each step with its timestamps and display order" do
      :ok =
        JobSteps.record([
          step(900_001, 42, 2, %{name: "Build"}),
          step(900_001, 42, 1, %{name: "Checkout"})
        ])

      assert [
               %{number: 1, name: "Checkout"},
               %{number: 2, name: "Build"}
             ] = JobSteps.list_for_job(900_001)
    end

    test "collapses a redelivered batch on the (workflow_job_id, number) RMT key" do
      first = step(900_002, 42, 1, %{conclusion: "failure"})
      :ok = JobSteps.record([first])
      # GitHub redelivers `workflow_job.completed` with the final
      # conclusion; the second write should replace the first per
      # ReplacingMergeTree dedup.
      :ok = JobSteps.record([%{first | conclusion: "success"}])

      assert [%{number: 1, conclusion: "success"}] = JobSteps.list_for_job(900_002)
    end

    test "tolerates nil timestamps for skipped steps" do
      :ok =
        JobSteps.record([
          step(900_003, 42, 1, %{
            name: "Skipped",
            status: "completed",
            conclusion: "skipped",
            started_at: nil,
            completed_at: nil
          })
        ])

      assert [%{number: 1, name: "Skipped", started_at: nil, completed_at: nil}] =
               JobSteps.list_for_job(900_003)
    end
  end

  describe "list_for_job/1" do
    test "returns an empty list when no steps have been recorded" do
      assert JobSteps.list_for_job(900_004) == []
    end

    test "scopes to the requested workflow_job_id" do
      :ok = JobSteps.record([step(900_005, 42, 1)])
      :ok = JobSteps.record([step(900_006, 42, 1)])

      assert [%{number: 1}] = JobSteps.list_for_job(900_005)
      assert [%{number: 1}] = JobSteps.list_for_job(900_006)
    end
  end

  describe "record_from_log/3" do
    defp log_line(workflow_job_id, line_number, seconds, markers) do
      %{
        workflow_job_id: workflow_job_id,
        account_id: 42,
        line_number: line_number,
        ts: DateTime.add(~U[2026-12-15 10:00:00.000000Z], seconds, :second),
        message: "line #{line_number}",
        step_markers: markers
      }
    end

    test "turns the log's step markers into steps that end where the next one starts" do
      :ok =
        JobLogs.append([
          log_line(900_010, 1, 0, []),
          log_line(900_010, 2, 3, ["start:Preparing executor"]),
          log_line(900_010, 3, 10, ["end"]),
          log_line(900_010, 4, 11, []),
          log_line(900_010, 5, 12, ["start:step_script"]),
          log_line(900_010, 6, 14, ["start:$ xcodebuild test"]),
          log_line(900_010, 7, 400, ["end"]),
          log_line(900_010, 8, 401, ["start:upload_artifacts"]),
          log_line(900_010, 9, 430, [])
        ])

      :ok = JobSteps.record_from_log(900_010, 42, "success")

      assert [
               {1, "Preparing executor", 3, 10},
               {2, "step_script", 12, 14},
               {3, "$ xcodebuild test", 14, 400},
               {4, "upload_artifacts", 401, 430}
             ] =
               900_010
               |> JobSteps.list_for_job()
               |> Enum.map(fn step ->
                 {step.number, step.name, seconds(step.started_at), seconds(step.completed_at)}
               end)

      assert Enum.all?(JobSteps.list_for_job(900_010), &(&1.conclusion == "success"))
    end

    test "leaves the conclusion open for a job that did not succeed, and records nothing without markers" do
      :ok = JobLogs.append([log_line(900_011, 1, 0, ["start:Running commands"]), log_line(900_011, 2, 5, [])])
      :ok = JobLogs.append([log_line(900_012, 1, 0, []), log_line(900_012, 2, 5, [])])

      :ok = JobSteps.record_from_log(900_011, 42, "failure")
      :ok = JobSteps.record_from_log(900_012, 42, "success")

      assert [%{name: "Running commands", conclusion: ""}] = JobSteps.list_for_job(900_011)
      assert JobSteps.list_for_job(900_012) == []
    end
  end

  defp seconds(datetime), do: DateTime.diff(datetime, ~U[2026-12-15 10:00:00.000000Z])
end
