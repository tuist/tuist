defmodule Tuist.Runners.Workers.FetchLogsWorker do
  @moduledoc """
  Fetches the full job log from GitHub via its Actions Logs API once a
  workflow_job completes, ingests the lines into `runner_job_logs`,
  and enqueues `ArchiveLogsWorker` to gzip + upload the archive.

  ## Why GitHub's API, not in-VM capture

  Step output from a runner job never appears in the actions/runner
  Listener's stdout or in `_diag/Worker_<utc>.log`. The .NET Worker
  spawns the user's shell with anonymous pipes and forwards each
  line directly to GitHub's `ResultsLog` HTTP stream — there's no
  stable in-VM read point short of modifying the runner binary or
  inserting a per-step shell shim. GitHub's Logs API is the
  canonical post-completion view.

  ## Streaming

  The Logs API can return arbitrarily large payloads (GitHub's
  documented cap is 4 GB per job). The worker streams the response
  via `Req`'s `:into` callback: each TCP chunk is parsed into
  whatever complete lines it carries, accumulated into a small
  in-memory batch, and flushed to ClickHouse every
  `@batch_lines` rows. Peak memory per worker stays at one
  batch + one chunk's worth of bytes regardless of total log size.

  ## Idempotency

  Keyed on `workflow_job_id` over a five-minute window so a
  redelivered `workflow_job: completed` doesn't double-ingest. Lines
  are also keyed by `(workflow_job_id, line_number)` in the
  ReplacingMergeTree, so even a duplicate run collapses on merge.
  Mid-stream failures (a chunk parses but a later one errors) leave
  partial rows in CH; Oban retries the whole job, the next pass
  re-ingests from line 1 with a newer `inserted_at`, and the RMT
  version semantics pick the latest.

  ## Retries

  GitHub returns 404 for ~30 s after the job completes while it
  finalises the log archive. Those first misses are expected, so
  we snooze the job instead of returning an error: a snooze
  records no exception and keeps Sentry clean for the log fetches
  that are genuinely broken. A snooze spends no attempt, so the
  snoozes are bounded by counting runs (`Tuist.Oban.Run`) and real
  retries for other failure modes stay intact.

  A rate-limited request snoozes until GitHub's limit resets, up to an
  hour away, because the retries' backoff would run out first and drop the
  log. Up to `@rate_limit_jitter_seconds` more spreads an account's waiting
  fetches out, since they share the `:webhooks` queue with job dispatch.

  After the snooze budget is exhausted, a 404 is quietly accepted.
  Some jobs have no log archive at all — `Tuist.Runners.Dispatch`
  filters out the known class (a completed job with no steps never
  ran), but a webhook that predates that filter, or an archive
  GitHub simply never publishes, would otherwise discard the job
  with an error nobody can act on.
  """
  use Oban.Worker,
    queue: :webhooks,
    max_attempts: 5,
    unique: [period: 300, keys: [:workflow_job_id]]

  alias Tuist.GitHub.App
  alias Tuist.GitHub.Retry
  alias Tuist.OAuth2.SSRFGuard
  alias Tuist.Oban.Run
  alias Tuist.Runners.JobLogs
  alias Tuist.Runners.Workers.ArchiveLogsWorker
  alias Tuist.VCS

  require Logger

  # Cover GitHub's ~30 s archive-finalisation window with a
  # handful of quiet snoozes before we give up.
  @log_not_ready_snoozes 5
  @log_not_ready_snooze_seconds 15

  @rate_limit_jitter_seconds 300

  # Lines per ClickHouse insert. Sized so the in-memory accumulator
  # stays bounded (~hundreds of KB for typical messages) while
  # amortising the per-INSERT overhead across enough rows to keep
  # the worker CPU-bound rather than network-bound.
  @batch_lines 1_000
  @max_log_redirects 5

  @impl Oban.Worker
  def perform(
        %Oban.Job{
          args: %{
            "workflow_job_id" => workflow_job_id,
            "account_id" => account_id,
            "installation_id" => installation_id,
            "repository" => repository
          }
        } = job
      ) do
    run = Run.number(job)

    with {:ok, installation} <- fetch_installation(installation_id, account_id),
         api_url = VCS.installation_api_url(installation),
         {:ok, %{token: token}} <- App.get_installation_token(installation, api_url: api_url),
         {:ok, line_count} <- stream_log(api_url, repository, workflow_job_id, account_id, token) do
      enqueue_archive(workflow_job_id, account_id, line_count)
      :ok
    else
      {:error, :installation_not_found} ->
        # Installation was uninstalled between the completion webhook and
        # this fetch — nothing more we can do.
        Logger.warning("runners: fetch-logs gave up; installation gone",
          workflow_job_id: workflow_job_id,
          installation_id: installation_id
        )

        :ok

      {:error, :log_not_ready_yet} when run <= @log_not_ready_snoozes ->
        {:snooze, @log_not_ready_snooze_seconds}

      {:error, :log_not_ready_yet} ->
        # Out of the snooze budget and GitHub still has no archive.
        # Nothing here is actionable, so record it and let the job
        # complete rather than discarding it with an error.
        Logger.warning("runners: fetch-logs gave up; no log archive published",
          workflow_job_id: workflow_job_id,
          repository: repository
        )

        :ok

      {:error, {:rate_limited, seconds}} ->
        Logger.warning("runners: fetch-logs rate limited by GitHub; asking again after #{seconds}s",
          workflow_job_id: workflow_job_id,
          installation_id: installation_id
        )

        {:snooze, seconds + :rand.uniform(@rate_limit_jitter_seconds)}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp fetch_installation(installation_id, account_id) do
    with {:ok, installation} <- VCS.get_github_app_installation_for_account(account_id),
         true <- installation.installation_id == to_string(installation_id) do
      {:ok, installation}
    else
      _ -> {:error, :installation_not_found}
    end
  end

  defp stream_log(api_url, repository, workflow_job_id, account_id, token) do
    url = "#{api_url}/repos/#{repository}/actions/jobs/#{workflow_job_id}/logs"
    stream_log_url(url, github_log_headers(token), workflow_job_id, account_id, 0, false)
  end

  defp stream_log_url(url, headers, workflow_job_id, account_id, redirect_count, stream?) do
    initial = new_stream_state(workflow_job_id, account_id)

    req_opts =
      [
        url: url,
        headers: headers,
        # Streaming responses and Req's redirect step don't compose here:
        # GitHub first returns a 302 to a signed archive URL, then the
        # archive body streams from that URL.
        redirect: false,
        # Logs come back as plain text, not JSON.
        decode_body: false
      ]
      |> with_log_stream(stream?, initial)
      |> Keyword.merge(Retry.retry_options())

    case request_pinned_log(req_opts, redirect_count) do
      {:ok, %{status: 200} = resp} ->
        state =
          resp
          |> response_stream_state(initial, stream?)
          |> consume_remainder()
          |> flush_batch()

        broadcast_ready(workflow_job_id, state.line_number)

        {:ok, state.line_number}

      # 404 happens for ~30 s after completion while GitHub finalises
      # the log archive. `perform/1` snoozes on this so the wait
      # doesn't surface as a Sentry error.
      {:ok, %{status: 404}} ->
        {:error, :log_not_ready_yet}

      {:ok, %{status: status} = resp} when status in [301, 302, 303, 307, 308] ->
        follow_log_redirect(url, resp, workflow_job_id, account_id, redirect_count)

      {:ok, %{status: status, body: body} = resp} ->
        if Retry.rate_limited?(resp),
          do: {:error, {:rate_limited, Retry.rate_limit_delay(resp)}},
          else: {:error, {:unexpected_status, status, body}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp github_log_headers(token) do
    [
      {"Authorization", "Bearer #{token}"},
      {"Accept", "application/vnd.github+json"},
      {"X-GitHub-Api-Version", "2022-11-28"}
    ]
  end

  defp with_log_stream(req_opts, false, _initial), do: req_opts

  defp with_log_stream(req_opts, true, initial) do
    Keyword.put(req_opts, :into, fn {:data, chunk}, {req, resp} ->
      state = Req.Response.get_private(resp, :log_stream, initial)
      state = consume_chunk(state, chunk)
      {:cont, {req, Req.Response.put_private(resp, :log_stream, state)}}
    end)
  end

  defp request_pinned_log(req_opts, redirect_count) do
    case {URI.parse(req_opts[:url]), redirect_count} do
      {%URI{scheme: "https", host: "api.github.com", port: 443, userinfo: nil, fragment: nil}, 0} ->
        fetch_log_response(Keyword.put(req_opts, :finch, Tuist.Finch))

      {%URI{scheme: "https", userinfo: nil, fragment: nil}, _} ->
        case SSRFGuard.pin(req_opts[:url]) do
          {:ok, pinned_url, hostname} ->
            req_opts
            |> Keyword.merge(url: pinned_url, connect_options: SSRFGuard.connect_options(hostname), finch: nil)
            |> fetch_log_response()

          {:error, reason} ->
            {:error, {:ssrf, reason}}
        end

      _ ->
        {:error, :invalid_log_url}
    end
  end

  defp fetch_log_response(req_opts) do
    case Req.get(req_opts) do
      {:ok, {_req, %Req.Response{} = resp}} -> {:ok, resp}
      {:ok, %Req.Response{} = resp} -> {:ok, resp}
      {:error, {_req, reason}} -> {:error, reason}
      {:error, reason} -> {:error, reason}
    end
  end

  defp response_stream_state(resp, initial, true), do: Req.Response.get_private(resp, :log_stream, initial)

  defp response_stream_state(%{body: body}, initial, false) when is_binary(body) do
    consume_body(body, initial)
  end

  defp response_stream_state(_resp, initial, false), do: initial

  defp follow_log_redirect(_url, _resp, _workflow_job_id, _account_id, redirect_count)
       when redirect_count >= @max_log_redirects do
    {:error, :too_many_log_redirects}
  end

  defp follow_log_redirect(url, resp, workflow_job_id, account_id, redirect_count) do
    case Req.Response.get_header(resp, "location") do
      [location | _] ->
        redirected_url =
          url
          |> URI.parse()
          |> URI.merge(URI.parse(location))
          |> URI.to_string()

        stream_log_url(redirected_url, [], workflow_job_id, account_id, redirect_count + 1, true)

      [] ->
        {:error, {:unexpected_status, resp.status, resp.body}}
    end
  end

  defp new_stream_state(workflow_job_id, account_id) do
    %{
      workflow_job_id: workflow_job_id,
      account_id: account_id,
      partial: "",
      batch: [],
      batch_count: 0,
      line_number: 0,
      last_ts: DateTime.utc_now(),
      bom_stripped: false
    }
  end

  # Appends a chunk's complete lines to the in-memory batch, flushing
  # to CH if the batch crosses `@batch_lines`. The trailing fragment
  # (the part after the chunk's last `\n`) is stashed on `:partial`
  # to be merged with the next chunk.
  defp consume_chunk(state, chunk) do
    {rows, state} = parse_chunk(chunk, state)

    state = %{
      state
      | batch: state.batch ++ rows,
        batch_count: state.batch_count + length(rows)
    }

    if state.batch_count >= @batch_lines, do: flush_batch(state), else: state
  end

  defp consume_body(body, state) do
    {rows, state} = parse_chunk(body, state)

    %{
      state
      | batch: state.batch ++ rows,
        batch_count: state.batch_count + length(rows)
    }
  end

  # End-of-stream: parse whatever's left in `:partial` as one final
  # line (GitHub's payload ends with a trailing `\n`, but be tolerant
  # in case it doesn't).
  defp consume_remainder(%{partial: ""} = state), do: state

  defp consume_remainder(state) do
    {row, state} = take_line(state.partial, %{state | partial: ""})

    case row do
      nil -> state
      _ -> %{state | batch: state.batch ++ [row], batch_count: state.batch_count + 1}
    end
  end

  defp flush_batch(%{batch: []} = state), do: state

  defp flush_batch(%{batch: batch} = state) do
    :ok = JobLogs.append(batch)
    %{state | batch: [], batch_count: 0}
  end

  # Notify the job detail LiveView that the captured log is now
  # readable. Zero-line jobs (a runner that died before any output)
  # don't fire — the UI would refresh to the same empty state.
  defp broadcast_ready(_workflow_job_id, 0), do: :ok

  defp broadcast_ready(workflow_job_id, _line_number) do
    Tuist.PubSub.broadcast(
      %{workflow_job_id: workflow_job_id},
      JobLogs.topic(workflow_job_id),
      :runner_job_logs_ready
    )

    :ok
  end

  defp parse_chunk(chunk, state) do
    chunk = if state.bom_stripped, do: chunk, else: String.trim_leading(chunk, "﻿")
    combined = state.partial <> chunk
    parts = String.split(combined, "\n")
    {full_lines, [remainder]} = Enum.split(parts, -1)

    {rows, state} =
      Enum.reduce(full_lines, {[], state}, fn line, {acc, st} ->
        case take_line(line, st) do
          {nil, st} -> {acc, st}
          {row, st} -> {[row | acc], st}
        end
      end)

    {Enum.reverse(rows), %{state | partial: remainder, bom_stripped: true}}
  end

  defp take_line("", state), do: {nil, state}

  defp take_line(line, state) do
    line_number = state.line_number + 1
    {ts, msg} = parse_ts_line(line, state.last_ts)

    row = %{
      workflow_job_id: state.workflow_job_id,
      account_id: state.account_id,
      line_number: line_number,
      ts: ts,
      message: msg
    }

    {row, %{state | line_number: line_number, last_ts: ts}}
  end

  @doc """
  Parses a GitHub Actions Logs-API payload (plain text, ISO-stamped
  per line) into the row shape `JobLogs.append/1` consumes.

  Synchronous variant exposed for the dev seed, which feeds a small
  on-disk fixture through the same parser the production streaming
  worker uses.

  ## Format

      2026-06-02T15:31:03.1234567Z ##[group]Run echo "Hostname: $(hostname)"
      2026-06-02T15:31:03.1234567Z Hostname: tuist-tuist-runner-pool-...

  Lines without a parseable timestamp keep the full text as
  `message` and carry the previous line's `ts` forward (or `now/0`
  for the first line) so per-step slicing stays monotonic.
  """
  def parse_lines(text, workflow_job_id, account_id) do
    state = new_stream_state(workflow_job_id, account_id)
    {rows, state} = parse_chunk(text, state)
    state = consume_remainder(%{state | batch: state.batch ++ rows})
    state.batch
  end

  defp parse_ts_line(line, last_ts) do
    case String.split(line, " ", parts: 2) do
      [ts_str, msg] ->
        case DateTime.from_iso8601(ts_str) do
          {:ok, ts, _offset} -> {with_usec_precision(ts), msg}
          _ -> {last_ts, line}
        end

      [bare] ->
        {last_ts, bare}
    end
  end

  # `DateTime64(6)` on the ClickHouse column requires 6-digit µs
  # precision. GitHub stamps with 7 digits (.NET DateTime.UtcNow);
  # `DateTime.from_iso8601/1` preserves the raw value but advertises
  # `6` only when six digits were given, so we normalise.
  defp with_usec_precision(%DateTime{microsecond: {value, _precision}} = dt) do
    %{dt | microsecond: {value, 6}}
  end

  defp enqueue_archive(_workflow_job_id, _account_id, 0), do: :ok

  defp enqueue_archive(workflow_job_id, account_id, _line_count) do
    %{workflow_job_id: workflow_job_id, account_id: account_id}
    |> ArchiveLogsWorker.new()
    |> Oban.insert()
    |> case do
      {:ok, _job} ->
        :ok

      {:error, reason} ->
        Logger.warning("runners: failed to enqueue log archive: #{inspect(reason)}",
          workflow_job_id: workflow_job_id
        )

        :ok
    end
  end
end
