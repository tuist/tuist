defmodule Tuist.Runners.Workers.ArchiveLogsWorker do
  @moduledoc """
  Builds a job's downloadable log archive after `FetchLogsWorker`
  finishes ingesting the captured log.

  ## Why

  The Logs view reads `runner_job_logs` directly — that table is the
  source of truth for per-step slicing and search. But serving a
  "Download logs" click by re-streaming the whole job out of ClickHouse
  scales poorly: every download re-scans the job's partition. GitHub
  sidesteps this by storing the finished log as a single object and
  handing the browser a URL to it.

  This worker does the same. `FetchLogsWorker` enqueues it once the
  last line is in CH; it folds the full log into the plain-text
  download format, gzips it, uploads it to S3, and stamps
  `log_archived_at` on the `runner_jobs` row. The download endpoint
  reads that timestamp: present → redirect to a presigned URL on the
  archive; absent → 404 (the LiveView hides the button during that
  window).

  ## Idempotency

  Keyed on `workflow_job_id` over a five-minute window so a redelivered
  finalize doesn't rebuild an archive that's already uploading. A
  rebuild is harmless anyway — the object key is deterministic, so a
  retry overwrites the same key.
  """
  use Oban.Worker,
    queue: :webhooks,
    max_attempts: 3,
    unique: [period: 300, keys: [:workflow_job_id]]

  alias Tuist.Accounts
  alias Tuist.Repo
  alias Tuist.Runners.JobLogs
  alias Tuist.Runners.Jobs
  alias Tuist.Runners.JobSteps
  alias Tuist.Runners.WorkflowJob
  alias Tuist.Storage

  # Lines read from ClickHouse per batch. Bounds peak memory for the
  # in-flight chunk being deflated.
  @batch_size 2_000

  # S3 multipart minimum chunk size. ExAws streams the temp file in
  # parts of this size, so the upload's peak memory is one chunk.
  @upload_chunk_bytes 5 * 1024 * 1024

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"workflow_job_id" => workflow_job_id, "account_id" => account_id}}) do
    record_log_steps(workflow_job_id, account_id)

    case Accounts.get_account_by_id(account_id) do
      {:ok, account} -> archive(workflow_job_id, account)
      # Account deleted between finalize and archive — nothing to do.
      {:error, :not_found} -> :ok
    end
  end

  # Buildkite and GitLab report no steps of their own, so their steps are
  # read off the log's step markers here, where the log is known to be
  # whole. GitHub's come from its webhook.
  defp record_log_steps(workflow_job_id, account_id) do
    case Repo.get(WorkflowJob, workflow_job_id) do
      %WorkflowJob{provider: provider, conclusion: conclusion} when provider in ["buildkite", "gitlab"] ->
        JobSteps.record_from_log(workflow_job_id, account_id, conclusion)

      _ ->
        :ok
    end
  end

  # Stream-gzip the job's log to a temp file and upload it via S3
  # multipart. A noisy 4-hour build can emit hundreds of MB; this
  # layout keeps the peak resident set at one CH batch (~300 KB of
  # lines) plus zlib's deflate state plus the 5 MiB multipart chunk
  # in flight — independent of total log size.
  defp archive(workflow_job_id, account) do
    path = Briefly.create!()
    file = File.open!(path, [:write, :binary, :raw])
    z = :zlib.open()
    # `15 + 16` for windowBits selects gzip framing (header + trailer)
    # so the produced bytes are a valid `.log.gz` rather than a raw
    # deflate stream.
    :ok = :zlib.deflateInit(z, :default, :deflated, 15 + 16, 8, :default)

    line_count =
      try do
        count = stream_into_deflate(z, file, workflow_job_id)
        :ok = IO.binwrite(file, :zlib.deflate(z, "", :finish))
        count
      after
        :zlib.deflateEnd(z)
        :zlib.close(z)
        File.close(file)
      end

    if line_count == 0 do
      # The job never emitted a line (a runner that died before its
      # first output, say). The gzip would still contain a header +
      # trailer; there's nothing worth serving, so we don't stamp the
      # row and the download endpoint stays 404.
      :ok
    else
      key = archive_key(account.id, workflow_job_id)

      path
      |> File.stream!(@upload_chunk_bytes)
      |> Storage.upload(key, account)

      archived_at = DateTime.utc_now()
      Jobs.set_log_archived_at(workflow_job_id, archived_at)
      broadcast_archived(workflow_job_id, archived_at)
      :ok
    end
  end

  # Notify the job detail LiveView that the archive landed so the
  # "Download logs" button can appear without a page refresh.
  defp broadcast_archived(workflow_job_id, archived_at) do
    Tuist.PubSub.broadcast(
      %{workflow_job_id: workflow_job_id, archived_at: archived_at},
      JobLogs.topic(workflow_job_id),
      :runner_job_log_archived
    )

    :ok
  end

  defp stream_into_deflate(z, file, workflow_job_id) do
    JobLogs.reduce(workflow_job_id, @batch_size, 0, fn lines, count ->
      :ok = IO.binwrite(file, :zlib.deflate(z, JobLogs.encode_lines(lines)))
      count + length(lines)
    end)
  end

  @doc """
  S3 object key for a job's gzipped log archive. Account-scoped so a
  custom-storage account's logs land in its own bucket layout.
  """
  def archive_key(account_id, workflow_job_id) when is_integer(account_id) and is_integer(workflow_job_id) do
    "runners/#{account_id}/#{workflow_job_id}/runner.log.gz"
  end
end
