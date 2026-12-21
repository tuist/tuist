defmodule Atlas.Engineering.Errors.DropAlerter do
  @moduledoc """
  Out-of-band visibility for ingest outages and events dropped by the
  ingest pipeline.

  The ingest path is fire-and-forget past the HTTP response, so a buffer
  flush failure or a per-event error would otherwise disappear silently
  and we can't route the notification back through the ClickHouse
  pipeline that just failed. This module accepts async reports of drops,
  coalesces them into per-reason buckets over a configurable window
  (default 60 s), and, on each tick:

    1. Emits a `[:atlas, :engineering, :errors, :ingest, :dropped]`
       telemetry event so Prometheus / Grafana consumers can alert
       independently. Its `:flush_failure` reason counts failed flush
       attempts whose events the buffer still holds; `:buffer_drop`
       counts events the buffer lost.
    2. Posts a Slack message to
       `Application.get_env(:atlas, :default_alert_slack_channel)`, if
       one is configured and the company Slack app is installed.
    3. Falls back to `Logger.warning/2` on the `:atlas_alerts` domain
       so operators on any log aggregator still see the failure.

  Report call sites are one-liners:

      DropAlerter.report_flush_failure(name, byte_size, exception)
      DropAlerter.report_buffer_drop(name, count, byte_size, cause)
      DropAlerter.report_ingest_failure(reason)
      DropAlerter.report_counter_failure(:issue_failure, count)

  All use `GenServer.cast` so they never block the ingest hot path.
  """

  use GenServer

  alias Atlas.Engineering.Errors.DropBuckets
  alias Atlas.Engineering.Errors.FlushTimer
  alias Atlas.Slack.API

  require Logger

  @app_key :company
  @flush_interval_ms :timer.seconds(60)

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  # A held batch loses nothing, and moving ClickHouse to another node
  # (every worker replacement in a cluster roll) fails flushes for a minute
  # or two. Page only once flushes have kept failing this long.
  @flush_failure_page_after_ms :timer.minutes(5)

  @doc """
  Reports a failed ClickHouse flush whose batch the buffer keeps and
  retries. `name` is the buffer module, `byte_size` is the RowBinary
  payload size held for retry, `exception` is the raised error, and
  `outage_ms` is how long the buffer's flushes have been failing.
  """
  def report_flush_failure(name, byte_size, exception, outage_ms) do
    GenServer.cast(
      __MODULE__,
      {:report, :flush_failure,
       %{name: inspect(name), byte_size: byte_size, sample: failure_type(exception), outage_ms: outage_ms}}
    )
  end

  @doc """
  Reports `count` buffered writes (`byte_size` bytes) the ClickHouse
  buffer dropped. `cause` is `:buffer_full` when the buffer reached its
  retention cap, `:shutdown` when it stopped with an unflushed batch, or
  the error ClickHouse rejected the batch with.
  """
  def report_buffer_drop(name, count, byte_size, cause) do
    GenServer.cast(
      __MODULE__,
      {:report, :buffer_drop, %{name: inspect(name), count: count, byte_size: byte_size, sample: drop_cause(cause)}}
    )
  end

  @doc """
  Reports a single event dropped during envelope ingestion because
  `record_event/2` returned an error other than `:not_configured` (an
  expected outcome when ClickHouse is disabled).
  """
  def report_ingest_failure(reason) do
    GenServer.cast(__MODULE__, {:report, :ingest_failure, %{sample: failure_type(reason)}})
  end

  def report_counter_failure(reason, count) when reason in [:issue_failure, :issue_account_failure] do
    GenServer.cast(__MODULE__, {:report, reason, %{count: count}})
  end

  @doc """
  Forces an immediate flush of pending buckets. Only used in tests.
  """
  def flush(server \\ __MODULE__) do
    GenServer.call(server, :flush, :infinity)
  end

  @impl true
  def init(opts) do
    Process.flag(:trap_exit, true)
    interval = Keyword.get(opts, :flush_interval_ms, @flush_interval_ms)
    timer = FlushTimer.start(interval)
    {:ok, %{buckets: %{}, timer: timer, interval: interval}}
  end

  @impl true
  def handle_cast({:report, reason, meta}, state) do
    buckets = DropBuckets.add(state.buckets, reason, meta, DateTime.utc_now())
    {:noreply, %{state | buckets: buckets}}
  end

  @impl true
  def handle_info(message, state), do: FlushTimer.tick(message, state, &drain/1)

  @impl true
  def handle_call(:flush, _from, state), do: FlushTimer.flush(state, &drain/1)

  @impl true
  def terminate(_reason, state), do: drain(state)

  defp drain(state) do
    do_flush(state.buckets)
    %{state | buckets: %{}}
  end

  defp do_flush(buckets) when map_size(buckets) == 0, do: :ok

  defp do_flush(buckets) do
    Enum.each(buckets, fn {reason, bucket} ->
      :telemetry.execute(
        [:atlas, :engineering, :errors, :ingest, :dropped],
        %{count: bucket.count},
        %{reason: reason, first_at: bucket.first_at, last_at: bucket.last_at}
      )

      case maybe_post_to_slack(reason, bucket) do
        {:ok, text} ->
          Logger.warning(
            "atlas_alerts: paged Slack — #{text}",
            domain: [:atlas_alerts]
          )

        {:error, {why, text}} ->
          Logger.warning(
            "atlas_alerts: #{text} (Slack post skipped: #{inspect(why)}) sample=#{bucket.sample}",
            domain: [:atlas_alerts]
          )
      end
    end)
  end

  # Slack payload shaped for maximum operator alarm: red-bordered
  # attachment (rendered as blocks here, since Atlas.Slack.API takes
  # blocks + fallback text), header block, @channel ping, fields grid,
  # and a danger-styled button that links straight to the Atlas
  # engineering errors dashboard. The plain fallback text is what
  # mobile push notifications actually show, so it repeats the count +
  # buffer so an operator can triage without opening Slack.
  defp slack_payload(:flush_failure, bucket) do
    fallback =
      "🚨 ATLAS INGEST BROKEN — #{bucket.count} failed flush attempt(s), " <>
        "buffer #{Map.get(bucket, :name, "?")} holding events for retry"

    blocks = [
      %{
        "type" => "header",
        "text" => %{
          "type" => "plain_text",
          "text" => "🚨🚨 ATLAS ERROR INGEST BROKEN 🚨🚨",
          "emoji" => true
        }
      },
      %{
        "type" => "section",
        "text" => %{
          "type" => "mrkdwn",
          "text" =>
            "<!channel> — the ClickHouse buffer has failed to flush for over 5 minutes, so new errors are not visible in Atlas. " <>
              "The buffer keeps them in memory and retries with backoff; once it reaches its cap " <>
              "it drops new events and a separate *dropping events* alert fires. *Investigate now.*"
        }
      },
      %{
        "type" => "section",
        "fields" => [
          %{"type" => "mrkdwn", "text" => "*What broke*\nClickHouse buffer flush"},
          %{"type" => "mrkdwn", "text" => "*Failed flushes*\n#{bucket.count}"},
          %{"type" => "mrkdwn", "text" => "*Failing for*\n#{div(Map.get(bucket, :outage_ms, 0), 60_000)} min"},
          %{"type" => "mrkdwn", "text" => "*Buffer*\n`#{Map.get(bucket, :name, "?")}`"},
          %{
            "type" => "mrkdwn",
            "text" => "*Bytes held for retry (first failure)*\n#{Map.get(bucket, :byte_size, 0)}"
          },
          %{
            "type" => "mrkdwn",
            "text" => "*First failure*\n#{DateTime.to_iso8601(bucket.first_at)}"
          },
          %{
            "type" => "mrkdwn",
            "text" => "*Last failure*\n#{DateTime.to_iso8601(bucket.last_at)}"
          }
        ]
      },
      %{
        "type" => "section",
        "text" => %{
          "type" => "mrkdwn",
          "text" => "*Sample exception*\n```#{bucket.sample}```"
        }
      }
      | dashboard_button_blocks()
    ]

    {blocks, fallback}
  end

  defp slack_payload(:buffer_drop, bucket) do
    fallback =
      "🚨 ATLAS INGEST BROKEN — #{bucket.count} event(s) dropped by buffer #{Map.get(bucket, :name, "?")}"

    blocks = [
      %{
        "type" => "header",
        "text" => %{
          "type" => "plain_text",
          "text" => "🚨🚨 ATLAS ERROR INGEST DROPPING EVENTS 🚨🚨",
          "emoji" => true
        }
      },
      %{
        "type" => "section",
        "text" => %{
          "type" => "mrkdwn",
          "text" =>
            "<!channel> — errors from production services are being *dropped on the floor*. " <>
              "The ClickHouse buffer discarded events it could not write. *Investigate now* — " <>
              "these customer errors are lost."
        }
      },
      %{
        "type" => "section",
        "fields" => [
          %{"type" => "mrkdwn", "text" => "*Dropped events*\n#{bucket.count}"},
          %{"type" => "mrkdwn", "text" => "*Buffer*\n`#{Map.get(bucket, :name, "?")}`"},
          %{
            "type" => "mrkdwn",
            "text" => "*Bytes dropped (first drop)*\n#{Map.get(bucket, :byte_size, 0)}"
          },
          %{"type" => "mrkdwn", "text" => "*Cause (first drop)*\n`#{bucket.sample}`"},
          %{
            "type" => "mrkdwn",
            "text" => "*First drop*\n#{DateTime.to_iso8601(bucket.first_at)}"
          },
          %{
            "type" => "mrkdwn",
            "text" => "*Last drop*\n#{DateTime.to_iso8601(bucket.last_at)}"
          }
        ]
      }
      | dashboard_button_blocks()
    ]

    {blocks, fallback}
  end

  defp slack_payload(reason, bucket) when reason in [:issue_failure, :issue_account_failure] do
    counter = if reason == :issue_failure, do: "issue", else: "account attribution"
    text = "Atlas dropped #{bucket.count} #{counter} counter updates in PostgreSQL. Check the error coalescer logs."
    {[%{"type" => "section", "text" => %{"type" => "plain_text", "text" => text}} | dashboard_button_blocks()], text}
  end

  defp slack_payload(:ingest_failure, bucket) do
    fallback =
      "🚨 ATLAS INGEST BROKEN — #{bucket.count} event(s) dropped by the ingest pipeline"

    blocks = [
      %{
        "type" => "header",
        "text" => %{
          "type" => "plain_text",
          "text" => "🚨 ATLAS INGEST DROPPING EVENTS 🚨",
          "emoji" => true
        }
      },
      %{
        "type" => "section",
        "text" => %{
          "type" => "mrkdwn",
          "text" =>
            "<!channel> — `Atlas.Engineering.Errors.ingest_envelope/2` is rejecting events. " <>
              "Likely a Postgres or ClickHouse fault upstream of the buffer. " <>
              "*Investigate now.*"
        }
      },
      %{
        "type" => "section",
        "fields" => [
          %{"type" => "mrkdwn", "text" => "*Dropped events*\n#{bucket.count}"},
          %{
            "type" => "mrkdwn",
            "text" => "*First failure*\n#{DateTime.to_iso8601(bucket.first_at)}"
          },
          %{
            "type" => "mrkdwn",
            "text" => "*Last failure*\n#{DateTime.to_iso8601(bucket.last_at)}"
          }
        ]
      },
      %{
        "type" => "section",
        "text" => %{
          "type" => "mrkdwn",
          "text" => "*Sample reason*\n```#{bucket.sample}```"
        }
      }
      | dashboard_button_blocks()
    ]

    {blocks, fallback}
  end

  defp dashboard_button_blocks do
    case dashboard_url() do
      nil ->
        []

      url ->
        [
          %{
            "type" => "actions",
            "elements" => [
              %{
                "type" => "button",
                "text" => %{"type" => "plain_text", "text" => "Open Atlas errors", "emoji" => true},
                "url" => url,
                "style" => "danger"
              }
            ]
          }
        ]
    end
  end

  defp dashboard_url do
    if Code.ensure_loaded?(AtlasWeb.Endpoint) and
         function_exported?(AtlasWeb.Endpoint, :url, 0) do
      AtlasWeb.Endpoint.url() <> "/engineering/errors"
    end
  rescue
    _ -> nil
  end

  defp maybe_post_to_slack(:flush_failure, %{outage_ms: outage_ms} = bucket)
       when outage_ms < @flush_failure_page_after_ms do
    {:error,
     {:short_outage, "#{bucket.count} failed flush attempt(s) of #{bucket.name}, failing for #{div(outage_ms, 1000)}s"}}
  end

  defp maybe_post_to_slack(reason, bucket), do: post_to_slack(reason, bucket)

  defp post_to_slack(reason, bucket) do
    {blocks, fallback} = slack_payload(reason, bucket)

    case fetch_channel_id() do
      {:ok, channel_id} ->
        case API.post_message(@app_key, channel_id, fallback, blocks) do
          {:ok, _} -> {:ok, fallback}
          {:error, why} -> {:error, {why, fallback}}
        end

      {:error, why} ->
        {:error, {why, fallback}}
    end
  rescue
    error ->
      {_blocks, fallback} = slack_payload(reason, bucket)
      {:error, {{:exception, Exception.message(error)}, fallback}}
  end

  defp fetch_channel_id do
    case Application.get_env(:atlas, :default_alert_slack_channel) do
      value when is_binary(value) and value != "" -> {:ok, value}
      _ -> {:error, :no_channel_configured}
    end
  end

  # Exception messages may contain the original event or database parameters.
  defp failure_type(%module{}), do: inspect(module)
  defp failure_type(_), do: "unknown"

  defp drop_cause(cause) when cause in [:buffer_full, :shutdown], do: Atom.to_string(cause)
  defp drop_cause(cause), do: failure_type(cause)
end
