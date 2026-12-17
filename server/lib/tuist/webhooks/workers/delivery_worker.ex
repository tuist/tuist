defmodule Tuist.Webhooks.Workers.DeliveryWorker do
  @moduledoc """
  Delivers a single webhook event to the destination configured on its
  `Tuist.Webhooks.WebhookEndpoint`.

  The endpoint is re-read on each attempt so URL and signing-secret edits
  (including rotations) take effect on the next retry, and a deleted
  endpoint is a permanent failure (`:discard`) instead of retrying forever.
  Retries follow the RFC schedule (1m, 5m, 30m, 2h, 8h, 24h) implemented in
  `backoff/1`; `max_attempts: 7` covers the initial send plus those six
  retries.

  Each HTTP call writes a row to the ClickHouse `webhook_delivery_attempts`
  table capturing the request body, response status, response headers,
  response body and duration — that's what powers the per-event detail
  page on the dashboard. The Oban job stays the unit of "deliver this
  event"; the row is the unit of "we tried, here's what happened".
  """
  use Oban.Worker, queue: :webhooks, max_attempts: 7

  alias Tuist.OAuth2.SSRFGuard
  alias Tuist.Oban.Run
  alias Tuist.Webhooks
  alias Tuist.Webhooks.DeliveryAttempt
  alias Tuist.Webhooks.Signature

  require Logger

  @request_timeout_ms 10_000
  # `receive_timeout` bounds each read, not the delivery. The receiver is
  # account-chosen, so without a total deadline it can hold a webhooks queue
  # slot indefinitely by trickling bytes or by sending endless 1xx responses,
  # whose headers Finch merges into the final response and Req collects in
  # time quadratic in the number of values that share a name.
  @delivery_deadline_ms Application.compile_env(:tuist, [__MODULE__, :delivery_deadline_ms], 15_000)
  @user_agent "Tuist-Webhooks/1.0"

  # Stripped from persisted request rows because the value is a valid HMAC
  # over the body; surfacing it in the dashboard would let anyone with
  # read access replay the request to the receiver within the tolerance
  # window.
  @redacted_request_headers ["Tuist-Signature"]

  # Customer-controlled response headers that may carry secrets — auth
  # tokens, session cookies, internal tracing IDs. Redacted before the
  # row hits ClickHouse so the dashboard can't leak them back. The names
  # are matched case-insensitively because HTTP is.
  @sensitive_response_headers ~w(set-cookie cookie authorization proxy-authorization x-auth-token)

  # Seconds: 1m, 5m, 30m, 2h, 8h, 24h. Applied between attempt N and N+1, so
  # six values pair with max_attempts: 7 (initial + 6 retries).
  @backoff_seconds [60, 300, 1800, 7200, 28_800, 86_400]

  @max_rate_limited_attempts 30
  @max_retry_after_seconds 600

  @impl Oban.Worker
  # Counts recorded failures, the attempts that ended in an error.
  def backoff(%Oban.Job{errors: errors}) do
    Enum.at(@backoff_seconds, length(errors), List.last(@backoff_seconds))
  end

  @impl Oban.Worker
  def perform(
        %Oban.Job{
          args: %{"webhook_endpoint_id" => endpoint_id, "event_id" => event_id, "event_type" => event_type} = args,
          meta: meta
        } = job
      ) do
    # Jobs enqueued before the payload moved to `meta` carry it in `args`.
    payload = Map.get_lazy(meta || %{}, "payload", fn -> Map.fetch!(args, "payload") end)

    case Webhooks.get_endpoint(endpoint_id) do
      {:ok, endpoint} ->
        # Every HTTP call, rate-limit snoozes included, is a numbered attempt
        # here; Oban's `attempt` skips snoozes (`Tuist.Oban.Run`).
        post(endpoint, event_id, event_type, payload, Run.number(job))

      {:error, :not_found} ->
        Logger.warning("Webhook delivery skipped: endpoint #{endpoint_id} not found for event #{event_id}")
        {:discard, :endpoint_not_found}
    end
  end

  defp post(endpoint, event_id, event_type, payload, attempt) do
    body = JSON.encode!(payload)
    timestamp = System.system_time(:second)
    signature = Signature.sign(body, endpoint.signing_secret, timestamp)

    headers = [
      {"Content-Type", "application/json"},
      {"User-Agent", @user_agent},
      {"Tuist-Signature", signature},
      {"Tuist-Event-Id", event_id},
      {"Tuist-Event-Type", event_type},
      # Receivers that queue requests, such as Amp webhooks, use this to
      # recognise a retry of a request they already accepted.
      {"Idempotency-Key", event_id}
    ]

    started_at = System.monotonic_time(:millisecond)

    {result, response} =
      case SSRFGuard.pin(endpoint.url) do
        {:ok, pinned_url, hostname} ->
          task =
            Task.async(fn ->
              Req.post(pinned_url,
                headers: headers,
                body: body,
                receive_timeout: @request_timeout_ms,
                retry: false,
                # SSRFGuard.pin/1 only validates the first hop. Following
                # a 3xx would bypass the guard if the upstream redirects
                # to a private / metadata address, so we treat redirects
                # as a failed delivery and let the receiver land on the
                # canonical URL themselves.
                redirect: false,
                connect_options: SSRFGuard.connect_options(hostname)
              )
            end)

          # Killing the task stops the request; Finch discards a connection
          # whose caller died.
          resp =
            case Task.yield(task, @delivery_deadline_ms) || Task.shutdown(task, :brutal_kill) do
              {:ok, resp} -> resp
              nil -> {:error, %Req.TransportError{reason: :timeout}}
            end

          {classify(resp, attempt), resp}

        {:error, reason} ->
          # Reject before the request leaves the process — an account
          # owner can't point a webhook at localhost, RFC1918, link-local
          # metadata IPs, etc. The attempt is still recorded so the
          # dashboard surfaces *why* the delivery never happened.
          {{:error, "blocked: #{reason}"}, {:error, reason}}
      end

    duration_ms = System.monotonic_time(:millisecond) - started_at

    record_attempt(endpoint, %{
      event_id: event_id,
      event_type: event_type,
      attempt: attempt,
      request_body: body,
      request_headers: headers_to_map(headers),
      response: response,
      result: result,
      duration_ms: duration_ms
    })

    result
  end

  # Rate-limited receivers say when to come back. Snoozing doesn't use up one
  # of the seven attempts, so cap both the wait and how often it happens; after
  # that, 429s follow the normal retry schedule.
  defp classify({:ok, %Req.Response{status: 429} = response}, attempt) when attempt <= @max_rate_limited_attempts do
    case response |> Req.Response.get_header("retry-after") |> List.first("") |> Integer.parse() do
      {seconds, ""} when seconds > 0 -> {:snooze, min(seconds, @max_retry_after_seconds)}
      _ -> {:snooze, 60}
    end
  end

  defp classify({:ok, %Req.Response{status: status}}, _attempt) when status in 200..299, do: :ok
  defp classify({:ok, %Req.Response{status: status}}, _attempt), do: {:error, "HTTP #{status}"}
  defp classify({:error, reason}, _attempt), do: {:error, reason}

  defp record_attempt(endpoint, fields) do
    %{response: response, result: result} = fields

    # ClickHouse `insert_all` skips changesets — we provide the raw row
    # map directly. Map-shaped headers are stored as JSON-encoded
    # strings; `response_status: 0` is the sentinel for "no HTTP
    # response received", which the dashboard already branches on.
    row = %{
      id: Ecto.UUID.generate(),
      webhook_endpoint_id: endpoint.id,
      event_id: fields.event_id,
      event_type: fields.event_type,
      attempt: fields.attempt,
      status: if(result == :ok, do: "delivered", else: "failed"),
      request_body: fields.request_body,
      request_headers: encode_headers(redact_request_headers(fields.request_headers)),
      response_status: response_status(response),
      response_headers: encode_headers(redact_response_headers(response_headers_map(response))),
      response_body: response_body(response),
      error: error_message(result),
      duration_ms: fields.duration_ms,
      inserted_at: DateTime.utc_now()
    }

    DeliveryAttempt.Buffer.insert(row)
  end

  defp response_status({:ok, %Req.Response{status: status}}), do: status
  defp response_status(_), do: 0

  defp response_headers_map({:ok, %Req.Response{headers: headers}}) when is_map(headers), do: headers

  defp response_headers_map({:ok, %Req.Response{headers: headers}}) when is_list(headers),
    do: Map.new(headers, fn {k, v} -> {k, v} end)

  defp response_headers_map(_), do: %{}

  defp response_body({:ok, %Req.Response{body: body}}) when is_binary(body), do: truncate(body)
  defp response_body({:ok, %Req.Response{body: body}}), do: body |> inspect() |> truncate()
  defp response_body(_), do: ""

  defp error_message({:snooze, seconds}), do: "rate limited; retrying in #{seconds}s"
  defp error_message({:error, reason}) when is_binary(reason), do: reason
  defp error_message({:error, reason}), do: inspect(reason)
  defp error_message(:ok), do: ""

  defp encode_headers(headers) when headers == %{}, do: ""
  defp encode_headers(headers) when is_map(headers), do: JSON.encode!(headers)
  defp encode_headers(_), do: ""

  # Cap response bodies so a chatty upstream can't bloat the row. The
  # dashboard surfaces a "response truncated" hint when this kicks in.
  @max_response_body_bytes 64 * 1024
  defp truncate(binary) when is_binary(binary) and byte_size(binary) > @max_response_body_bytes,
    do: binary_part(binary, 0, @max_response_body_bytes)

  defp truncate(binary), do: binary

  defp headers_to_map(headers) do
    Enum.reduce(headers, %{}, fn {key, value}, acc ->
      Map.update(acc, key, value, fn existing -> "#{existing}, #{value}" end)
    end)
  end

  defp redact_request_headers(headers) when is_map(headers) do
    Map.new(headers, fn {key, value} ->
      if key in @redacted_request_headers, do: {key, "[redacted]"}, else: {key, value}
    end)
  end

  defp redact_response_headers(headers) when is_map(headers) do
    Map.new(headers, fn {key, value} ->
      if String.downcase(to_string(key)) in @sensitive_response_headers,
        do: {key, "[redacted]"},
        else: {key, value}
    end)
  end
end
