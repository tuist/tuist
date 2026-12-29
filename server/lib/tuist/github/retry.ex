defmodule Tuist.GitHub.Retry do
  @moduledoc """
  Shared retry logic for GitHub API requests.
  Handles transient errors with exponential backoff.
  """

  @doc """
  Determines whether a GitHub API request should be retried based on the response or exception.

  ## Parameters
    - request: The Req request struct (unused but required by Req retry interface)
    - response_or_exception: The response or exception from the request

  ## Returns
    - true if the request should be retried
    - false otherwise

  ## Retryable conditions:
    - Server errors: 408, 429, 500, 502, 503, 504
    - Transport errors: timeout, econnrefused, closed
    - HTTP/2 errors: unprocessed, closed_for_writing, refused_stream
  """
  def should_retry?(_request, response_or_exception) do
    case response_or_exception do
      # Retry on server errors
      %Req.Response{status: status} when status in [408, 429, 500, 502, 503, 504] ->
        true

      # Retry on transport errors
      %Req.TransportError{reason: reason} when reason in [:timeout, :econnrefused, :closed] ->
        true

      # Retry on HTTP/2 connection errors
      %Req.HTTPError{protocol: :http2, reason: reason}
      when reason in [
             :unprocessed,
             :closed_for_writing,
             {:server_closed_request, :refused_stream}
           ] ->
        true

      _ ->
        false
    end
  end

  @doc """
  Calculates exponential backoff delay for retries.

  ## Parameters
    - retry_count: The current retry attempt (0-indexed)

  ## Returns
    - Delay in milliseconds

  ## Example delays:
    - Attempt 1: 1000ms (1s)
    - Attempt 2: 2000ms (2s)
    - Attempt 3: 4000ms (4s)
  """
  def exponential_backoff(retry_count) do
    trunc(:math.pow(2, retry_count) * 1000)
  end

  @doc """
  Whether GitHub refused the request because a rate limit was exhausted.

  GitHub answers both rate limits, primary and secondary, with a 403 or a 429, and a 403
  also means a missing permission. Its rate-limit headers tell them apart: an exhausted
  primary limit sets `x-ratelimit-remaining` to 0, and a secondary one may set
  `retry-after`. A secondary limit can come without either, so its message is the fallback.
  https://docs.github.com/en/rest/using-the-rest-api/rate-limits-for-the-rest-api#exceeding-the-rate-limit
  """
  def rate_limited?(%Req.Response{status: 429}), do: true

  def rate_limited?(%Req.Response{status: 403, body: body} = response) do
    Req.Response.get_header(response, "x-ratelimit-remaining") == ["0"] or
      Req.Response.get_header(response, "retry-after") != [] or rate_limit_message?(body)
  end

  def rate_limited?(_response), do: false

  defp rate_limit_message?(%{"message" => message}), do: rate_limit_message?(message)
  defp rate_limit_message?(body) when is_binary(body), do: body |> String.downcase() |> String.contains?("rate limit")
  defp rate_limit_message?(_body), do: false

  @doc """
  Seconds to wait before asking again after a rate-limited response: its
  `retry-after`, else the time until the exhausted primary limit resets, else
  the minute GitHub asks for when it says neither.
  """
  def rate_limit_delay(%Req.Response{} = response) do
    with nil <- integer_header(response, "retry-after"),
         ["0"] <- Req.Response.get_header(response, "x-ratelimit-remaining"),
         reset when is_integer(reset) <- integer_header(response, "x-ratelimit-reset") do
      max(reset - System.os_time(:second), 1)
    else
      seconds when is_integer(seconds) -> max(seconds, 1)
      _ -> 60
    end
  end

  defp integer_header(response, name) do
    with [value | _] <- Req.Response.get_header(response, name),
         {integer, ""} <- Integer.parse(value) do
      integer
    else
      _ -> nil
    end
  end

  @doc """
  Returns the standard retry options for GitHub API requests.

  ## Returns
    - Keyword list with retry, max_retries, and retry_delay options
  """
  def retry_options do
    [
      retry: &should_retry?/2,
      max_retries: 3,
      retry_delay: &exponential_backoff/1
    ]
  end
end
