defmodule Tuist.Tests.Workers.IngestTestReportWorker do
  @moduledoc """
  Writes a test run whose report the server accepted without writing it
  (`TuistWeb.API.TestsController`, every Mix report), so the client doesn't wait while a large run, its
  test case runs and its coverage evidence are inserted. `ProcessXcresultWorker` hands
  the runs it parsed here too, so the Mac that parsed a bundle doesn't write it.

  `accept/3` stores the validated attributes `Tuist.Tests.create_test/1`
  takes in object storage, beside the run's other artifacts
  (`storage_key/2`), holds the commit's coverage fold for them
  (`Tuist.Tests.Coverage.RunInputs.declare_report/5`) and enqueues this job,
  before the request is answered. The job writes the run only from the bytes
  `accept/3` stored, which it checks against their SHA-256 digest in its
  arguments, since an account's own bucket can be rewritten by its owner, and
  logs who submitted it. It deletes the
  stored report; it deletes it too when it gives up, so nothing is kept once
  the job is done.

  The job runs on `:test_reports`, which every web and self-hosted node
  consumes, so no node role is required. One job writes a report: a second
  `accept/3` of the same id while the first job is pending is dropped.

  A retry of a report without a shard plan whose run is already stored, which
  a crash after the run was written leaves, finishes without writing it
  again. Shard reports have no such check: the run they merge into is shared
  by every shard, so a shard report retried after it was partly written is
  written again, as a client retrying a failed synchronous report would.
  """
  use Oban.Worker,
    queue: :test_reports,
    max_attempts: 10,
    unique: [keys: [:project_id, :test_run_id, :report_id], states: :incomplete, period: :infinity]

  alias Tuist.Accounts.Account
  alias Tuist.Projects
  alias Tuist.Storage
  alias Tuist.Tests
  alias Tuist.Tests.Coverage.RunInputs
  alias Tuist.Tests.XcresultProcessing

  require Logger

  # Below Lifeline's `rescue_after` (30 minutes, config/runtime.exs), which
  # would otherwise hand a job still writing to another node.
  @job_timeout to_timeout(minute: 20)

  # Failures that another attempt, reading the same stored report, can't change.
  @permanent_reasons [:invalid_report, :report_not_found, :invalid_shard_report, :not_found, :id_conflict]

  @impl Oban.Worker
  def timeout(_job), do: @job_timeout

  def storage_key(%{account: %{name: account}, name: project}, test_run_id) do
    "#{account}/#{project}/runs/#{test_run_id}/test_report.etf"
  end

  @doc """
  Stores `attrs` (what `Tuist.Tests.create_test/1` takes, `:id` included) and
  enqueues the job that writes them. `:vcs_comment_params`, when given, are
  queued for the pull request comment once the run is written. `:report_id`
  names the report when several are written into one run (the shards of a
  processed run); it defaults to the run's id. `:failed_processing`, the
  arguments of the `ProcessXcresultWorker` job that parsed the report, marks
  that run `failed_processing` if the report can't be written. Returns `:ok`
  once the job is enqueued; on an error nothing is left behind.
  """
  def accept(project, attrs, opts \\ []) do
    report_id = Keyword.get(opts, :report_id, attrs.id)
    key = storage_key(project, report_id)

    report = :erlang.term_to_binary(attrs, compressed: 6)

    with :ok <- Storage.put_object(key, report, project.account) do
      gate_sha =
        RunInputs.declare_report(
          project.id,
          Map.get(attrs, :git_commit_sha),
          report_id,
          Map.get(attrs, :coverage),
          Map.get(attrs, :submission_auth)
        )

      args = %{
        project_id: project.id,
        test_run_id: attrs.id,
        report_id: report_id,
        storage_key: key,
        report_digest: digest(report),
        shard_plan_id: Map.get(attrs, :shard_plan_id),
        gate_sha: gate_sha
      }

      # The comment parameters and the processed run's attributes travel in
      # `meta`, which has no index, rather than `args`, whose GIN index
      # records every key and value of every row (`with_meta/1`).
      meta = %{
        "vcs_comment_params" => Keyword.get(opts, :vcs_comment_params),
        "failed_processing" => Keyword.get(opts, :failed_processing)
      }

      case args |> new(meta: meta) |> Oban.insert() do
        {:ok, _job} ->
          :ok

        {:error, reason} = error ->
          Logger.error("Failed to enqueue the test report #{attrs.id} of project #{project.id}: #{inspect(reason)}")
          finish(project, stringify(args))
          error
      end
    end
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"project_id" => project_id}} = job) do
    case Projects.get_project_by_id(project_id) do
      # The project's objects went with it.
      nil ->
        {:cancel, :project_not_found}

      project ->
        Tuist.Observability.set_selection(%{selected_project: project})
        perform_with_project(project, with_meta(job))
    end
  end

  # Jobs enqueued before `accept/3` moved these keys to `meta` carry them in `args`.
  defp with_meta(%Oban.Job{args: args, meta: meta} = job) do
    %{job | args: Map.merge(Map.take(meta || %{}, ["vcs_comment_params", "failed_processing"]), args)}
  end

  defp perform_with_project(project, %Oban.Job{args: args} = job) do
    case ingest(project, job) do
      :already_written ->
        finish(project, args)

      :written ->
        finish(project, args, args["vcs_comment_params"])

      {:error, reason} when reason in @permanent_reasons ->
        give_up(project, args, reason)
        {:cancel, reason}

      {:error, reason} = error ->
        if final_attempt?(job) do
          give_up(project, args, reason)
        else
          Logger.warning("Writing the test report #{args["test_run_id"]} failed, retrying: #{inspect(reason)}")
        end

        error
    end
  end

  # Only a failed write can fail the run. A comment or cleanup exception
  # after the write must never replace its result with failed_processing.
  defp ingest(project, %Oban.Job{args: args, attempt: attempt} = job) do
    if attempt > 1 and already_written?(args) do
      :already_written
    else
      with {:ok, attrs} <- read_report(project, args),
           {:ok, _test} <- Tests.create_test(attrs) do
        Logger.info(
          "Wrote the test report #{args["report_id"]} into project #{project.id} (#{project.account.name}/#{project.name}), " <>
            "submitted by account #{inspect(Map.get(attrs, :account_id))}, actor account #{inspect(Map.get(attrs, :actor_account_id))}, " <>
            "claimed actor #{inspect(Map.get(attrs, :claimed_actor_id))}, auth #{inspect(Map.get(attrs, :submission_auth))}"
        )

        :written
      else
        {:error, %Ecto.Changeset{}} -> {:error, :invalid_report}
        error -> error
      end
    end
  rescue
    exception ->
      if final_attempt?(job), do: give_up(project, args, exception)
      reraise exception, __STACKTRACE__
  end

  # A processed run's row is there from the start, as `processing`, until its report is written.
  defp already_written?(%{"shard_plan_id" => nil, "test_run_id" => test_run_id, "project_id" => project_id}) do
    case Tests.get_test(test_run_id, project_id: project_id) do
      {:ok, %{status: status}} -> status != "processing"
      _ -> false
    end
  end

  defp already_written?(_args), do: false

  defp read_report(project, %{"storage_key" => key} = args) do
    case Storage.get_object(key, project.account) do
      {:ok, binary} ->
        if authentic?(project, binary, args["report_digest"]) do
          decode(binary)
        else
          Logger.error(
            "The stored test report #{key} of project #{project.id} (account #{project.account_id}) " <>
              "doesn't match what the server stored; it was changed in the account's storage and is not written"
          )

          {:error, :invalid_report}
        end

      {:error, :not_found} ->
        {:error, :report_not_found}

      {:error, _reason} = error ->
        error
    end
  end

  # The object can live in the account's own bucket (`Tuist.Storage`), which
  # its owner can rewrite before the job reads it, so the job only writes the
  # exact bytes `accept/3` stored: their digest is in the job's arguments,
  # which only the server writes. Jobs enqueued before the digest existed are
  # trusted only from storage the server owns.
  defp authentic?(_project, binary, digest) when is_binary(digest), do: digest(binary) == digest
  defp authentic?(project, _binary, nil), do: not Account.custom_s3_storage_configured?(project.account)

  defp digest(binary), do: :sha256 |> :crypto.hash(binary) |> Base.encode16(case: :lower)

  defp decode(binary) do
    {:ok, :erlang.binary_to_term(binary, [:safe])}
  rescue
    ArgumentError -> {:error, :invalid_report}
  end

  defp give_up(project, args, reason) do
    Logger.error(
      "Gave up writing the test report #{args["test_run_id"]} of project #{project.id}: #{inspect(reason)}; the run is not stored"
    )

    mark_failed_processing(args["failed_processing"])
    finish(project, args)
  end

  # A processed run would otherwise show as processing for good.
  defp mark_failed_processing(processing_args) when is_map(processing_args) do
    with {:error, reason} <- XcresultProcessing.mark_test_run_failed(processing_args) do
      Logger.error("Could not mark the test run #{processing_args["test_run_id"]} failed_processing: #{inspect(reason)}")
    end
  end

  defp mark_failed_processing(_processing_args), do: :ok

  defp finish(project, args, comment_params \\ nil) do
    RunInputs.report_written(project.id, args["gate_sha"], args["report_id"] || args["test_run_id"])

    if is_map(comment_params) and comment_params != %{} do
      Tuist.VCS.enqueue_vcs_pull_request_comment(comment_params)
    end

    with {:error, reason} <- Storage.delete_object(args["storage_key"], project.account) do
      Logger.warning("Could not delete the stored test report #{args["storage_key"]}: #{inspect(reason)}")
    end

    :ok
  end

  defp final_attempt?(%Oban.Job{attempt: attempt, max_attempts: max_attempts}), do: attempt >= max_attempts

  defp stringify(args), do: Map.new(args, fn {key, value} -> {to_string(key), value} end)
end
