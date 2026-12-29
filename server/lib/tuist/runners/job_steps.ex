defmodule Tuist.Runners.JobSteps do
  @moduledoc """
  ClickHouse-backed store for runner job steps, for every provider, so
  step-level analytics (failure rate per step name, p95 of `Build`
  duration, slowest steps in a workflow) read one table. Reads also serve
  the job detail page's Steps card.

  Where the steps come from:

    * GitHub: the `workflow_job.completed` webhook (the only event on
      which GitHub populates the steps array).
    * Buildkite and GitLab: the job's own log, once our VM has uploaded
      it (`record_from_log/3`). Neither provider has a step API: a
      Buildkite "step" is the whole job, and GitLab's only structure
      inside a job is the log's sections.
    * Bitrise: its step summary API, read when the poller settles the
      build (`Tuist.Runners.Bitrise`).

  Webhook retries collapse on the ReplacingMergeTree `(workflow_job_id,
  number)` key with `inserted_at` as the version, so a redelivered
  `workflow_job.completed` is a no-op merge.
  """
  import Ecto.Query

  alias Tuist.ClickHouseRepo
  alias Tuist.IngestRepo
  alias Tuist.Runners.JobLog
  alias Tuist.Runners.JobStep

  # Bounds what a pathological log (a Buildkite job printing a long
  # `git diff`, whose `--- a/file` lines are group headers) can write.
  @max_log_steps 1_000
  @max_step_name_length 255

  @doc """
  Inserts the workflow_job's full step list. Each map carries `:number`,
  `:name`, `:status`, `:conclusion`, `:started_at`, `:completed_at`.
  `:inserted_at` is stamped here as the RMT version so a retried
  delivery resolves to the latest write.

  An empty step list is a no-op — GitHub occasionally delivers
  `workflow_job.completed` without a populated steps array (e.g. on
  cancelled jobs), and an empty INSERT would still bump partitions.
  """
  def record([]), do: :ok

  def record(steps) when is_list(steps) do
    now = DateTime.utc_now()

    rows = Enum.map(steps, &Map.put(&1, :inserted_at, now))
    IngestRepo.insert_all(JobStep, rows)
    :ok
  end

  @doc """
  Records a Buildkite or GitLab job's steps from the step markers its log
  parser stored (`Tuist.Runners.Buildkite.LogParser`,
  `Tuist.Runners.GitLab.LogParser`). Call it once the log is whole.

  A `start:<name>` marker ends the step before it and starts the next one;
  an `end` marker (a GitLab section end) ends the current step, and output
  between it and the next start belongs to no step. The last step ends at
  the log's last line. Steps carry the time of the lines they start and
  end on, so a step is as precise as the log's per-line timestamps.

  The log does not say which step failed, so steps of a successful job
  conclude `success` and the others leave the conclusion empty.
  Recording again writes the same rows, which collapse on the RMT key.
  """
  def record_from_log(workflow_job_id, account_id, job_conclusion) when is_integer(workflow_job_id) do
    markers =
      ClickHouseRepo.all(
        from(l in JobLog,
          where: l.workflow_job_id == ^workflow_job_id,
          group_by: [l.workflow_job_id, l.line_number],
          having: fragment("notEmpty(argMax(?, ?))", l.step_markers, l.inserted_at),
          order_by: [asc: l.line_number],
          select: %{
            ts: fragment("argMax(?, ?)", l.ts, l.inserted_at),
            step_markers: fragment("argMax(?, ?)", l.step_markers, l.inserted_at)
          }
        )
      )

    log_end =
      ClickHouseRepo.one(from(l in JobLog, where: l.workflow_job_id == ^workflow_job_id, select: max(l.ts)))

    conclusion = if job_conclusion == "success", do: "success", else: ""

    markers
    |> fold_steps(log_end)
    |> Enum.take(@max_log_steps)
    |> Enum.with_index(1)
    |> Enum.map(fn {{name, started_at, completed_at}, number} ->
      %{
        workflow_job_id: workflow_job_id,
        account_id: account_id,
        number: number,
        name: String.slice(name, 0, @max_step_name_length),
        status: "completed",
        conclusion: conclusion,
        started_at: started_at,
        completed_at: completed_at
      }
    end)
    |> record()
  end

  defp fold_steps(markers, log_end) do
    {steps, open} =
      Enum.reduce(markers, {[], nil}, fn %{ts: ts, step_markers: line_markers}, acc ->
        Enum.reduce(line_markers, acc, fn
          "start:" <> name, {steps, open} -> {close(steps, open, ts), {name, ts}}
          "end", {steps, open} -> {close(steps, open, ts), nil}
          _unknown, acc -> acc
        end)
      end)

    steps |> close(open, log_end) |> Enum.reverse()
  end

  defp close(steps, nil, _ts), do: steps
  defp close(steps, {name, started_at}, ts), do: [{name, started_at, ts} | steps]

  @doc """
  Lists a job's steps in display order. Returns maps with `:number`,
  `:name`, `:status`, `:conclusion`, `:started_at`, `:completed_at`.

  Uses the `argMax(col, inserted_at) GROUP BY workflow_job_id, number`
  pattern so webhook redeliveries collapse to one row per step
  without paying for `FINAL`'s part merge.
  """
  def list_for_job(workflow_job_id) when is_integer(workflow_job_id) do
    ClickHouseRepo.all(
      from(s in JobStep,
        where: s.workflow_job_id == ^workflow_job_id,
        group_by: [s.workflow_job_id, s.number],
        order_by: [asc: s.number],
        select: %{
          number: s.number,
          name: fragment("argMax(?, ?)", s.name, s.inserted_at),
          status: fragment("argMax(?, ?)", s.status, s.inserted_at),
          conclusion: fragment("argMax(?, ?)", s.conclusion, s.inserted_at),
          started_at: fragment("argMax(?, ?)", s.started_at, s.inserted_at),
          completed_at: fragment("argMax(?, ?)", s.completed_at, s.inserted_at)
        }
      )
    )
  end

  @doc """
  The duration, in milliseconds, of the step named `name` in each of the
  account's `workflow_job_ids` that ran it, by workflow job ID.
  """
  def durations_ms(_account_id, [], _name), do: %{}

  def durations_ms(account_id, workflow_job_ids, name) when is_list(workflow_job_ids) do
    durations =
      from(s in JobStep,
        where: s.account_id == ^account_id and s.workflow_job_id in ^workflow_job_ids,
        group_by: [s.workflow_job_id, s.number],
        having: fragment("argMax(?, ?)", s.name, s.inserted_at) == ^name,
        select: %{
          workflow_job_id: s.workflow_job_id,
          duration:
            fragment(
              "dateDiff('millisecond', argMax(?, ?), argMax(?, ?))",
              s.started_at,
              s.inserted_at,
              s.completed_at,
              s.inserted_at
            )
        }
      )

    from(d in subquery(durations),
      where: not is_nil(d.duration) and d.duration >= 0,
      select: {d.workflow_job_id, d.duration}
    )
    |> ClickHouseRepo.all()
    |> Map.new()
  end
end
