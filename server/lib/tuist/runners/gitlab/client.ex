defmodule Tuist.Runners.GitLab.Client do
  @moduledoc "GitLab Runner protocol. Reusable runner credentials never leave this client."

  alias Tuist.OAuth2.SSRFGuard

  # Keep aligned with infra/linux-runner-image/gitlab-runner/go.mod. Advertise only features
  # supported by the shell executor in our isolated runner images.
  @version "19.5.2"
  @max_response_bytes 16 * 1024 * 1024
  @reset_timeout to_timeout(minute: 1)

  def request_job(connection) do
    request(connection.url, :post, "/jobs/request", %{
      token: connection.runner_token,
      system_id: "r_tuist_#{connection.id}",
      info: %{
        name: "gitlab-runner",
        version: @version,
        platform: "linux",
        architecture: "amd64",
        executor: "shell",
        shell: "bash",
        features: %{
          variables: true,
          artifacts: true,
          cache: true,
          upload_multiple_artifacts: true,
          upload_raw_artifacts: true,
          artifacts_exclude: true,
          multi_build_steps: true,
          cancelable: true,
          trace_reset: true,
          trace_checksum: true,
          trace_size: true,
          refspecs: true,
          extended_statuses: true,
          masking: true
        }
      }
    })
  end

  @doc """
  Replaces the connection's runner authentication token with a new one and
  revokes the current one, as GitLab Runner does before a token expires.
  Returns `{:ok, %{token: token, expires_at: datetime | nil}}`.
  """
  def reset_runner_token(connection) do
    # Bound DNS, connection-pool waits, TLS and response streaming together.
    # The database transaction holding the connection row outlives this budget.
    task = Task.async(fn -> do_reset_runner_token(connection) end)

    case Task.yield(task, @reset_timeout) || Task.shutdown(task, :brutal_kill) do
      {:ok, result} -> result
      nil -> {:error, :transport}
    end
  end

  defp do_reset_runner_token(connection) do
    case request(connection.url, :post, "/runners/reset_authentication_token", %{token: connection.runner_token}) do
      {:ok, %{"token" => "glrt-" <> _ = token} = response} ->
        {:ok, %{token: token, expires_at: parse_expiry(response["token_expires_at"])}}

      {:ok, _} ->
        {:error, :invalid_response}

      error ->
        error
    end
  end

  defp parse_expiry(value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, datetime, _offset} -> DateTime.truncate(datetime, :second)
      _ -> nil
    end
  end

  defp parse_expiry(_), do: nil

  def get_running_job(url, token) when is_binary(token) and token != "" do
    request(url, :get, "/job", %{token: token})
  end

  def get_running_job(_, _), do: {:error, :unauthorized}

  def cache_branches(url, token, project_id, ref) do
    # The job-token allowlist supports branch listing, not general project reads.
    query = URI.encode_query(%{regex: "^" <> Regex.escape(ref) <> "$", per_page: 100})
    request(url, :get, "/projects/#{project_id}/repository/branches?#{query}", %{token: token})
  end

  # Job tokens can read the job's own project's merge requests on every GitLab
  # version the integration supports, so no customer access token is stored.
  def get_merge_request(url, job_token, project_id, iid)
      when is_binary(job_token) and job_token != "" and is_integer(project_id) and is_integer(iid) do
    request(url, :get, "/projects/#{project_id}/merge_requests/#{iid}", %{token: job_token})
  end

  def get_merge_request(_, _, _, _), do: {:error, :unauthorized}

  def update_job(url, %{"id" => id, "token" => token}, state, reason) do
    request(url, :put, "/jobs/#{id}", %{token: token, state: state, failure_reason: reason})
  end

  # Writes the start of the job log; GitLab answers 416 once it has bytes.
  def write_trace(url, %{"id" => id, "token" => token}, trace) do
    request(url, :patch, "/jobs/#{id}/trace", %{token: token}, trace)
  end

  def reject_job(url, payload, message) do
    case write_trace(url, payload, "Tuist: #{message}\n") do
      {:ok, _} -> update_job(url, payload, "failed", "script_failure")
      {:error, {:http_status, 416}} -> update_job(url, payload, "failed", "script_failure")
      error -> error
    end
  end

  defp request(url, method, path, body, trace \\ nil) do
    with {:ok, pinned_url, hostname} <- SSRFGuard.pin(url <> "/api/v4" <> path) do
      response =
        Req.request(
          [
            method: method,
            url: pinned_url,
            headers: request_headers(url, path, body) ++ trace_headers(trace),
            raw: true,
            into: &bounded_body/2,
            connect_options: SSRFGuard.connect_options(hostname),
            redirect: false,
            retry: false,
            receive_timeout: to_timeout(minute: 1)
          ] ++ request_body(method, body, trace)
        )

      handle_response(response, method)
    end
  end

  defp request_body(:get, _body, _trace), do: []
  defp request_body(_method, body, nil), do: [json: body]
  defp request_body(_method, _body, trace), do: [body: trace]

  defp handle_response({:ok, %{headers: %{"job-status" => [state]}}}, _method) when state in ["canceled", "canceling"],
    do: {:error, :cancelled}

  defp handle_response({:ok, %{status: 204}}, _method), do: {:ok, nil}

  defp handle_response({:ok, %{status: status}}, method) when method in [:put, :patch] and status in 200..299,
    do: {:ok, nil}

  defp handle_response({:ok, %{status: status, body: response}}, _method) when status in 200..299,
    do: decode_response(response)

  defp handle_response({:ok, %{status: status}}, _method) when status in [401, 403], do: {:error, :unauthorized}
  defp handle_response({:ok, %{status: 404}}, _method), do: {:error, :not_found}
  defp handle_response({:ok, %{status: 429}}, _method), do: {:error, :rate_limited}
  defp handle_response({:ok, %{status: status}}, _method), do: {:error, {:http_status, status}}
  defp handle_response({:error, _}, _method), do: {:error, :transport}

  defp request_headers(url, path, body) do
    headers = base_headers(url)

    token_header =
      if path in ["/jobs/request", "/runners/reset_authentication_token"], do: "runner-token", else: "job-token"

    [{token_header, body.token} | headers]
  end

  defp base_headers(url), do: [{"host", URI.parse(url).authority}, {"accept-encoding", "identity"}]

  defp trace_headers(nil), do: []

  defp trace_headers(trace), do: [{"content-type", "text/plain"}, {"content-range", "0-#{byte_size(trace) - 1}"}]

  defp bounded_body({:data, chunk}, {request, response}) do
    if byte_size(response.body) + byte_size(chunk) <= @max_response_bytes do
      {:cont, {request, %{response | body: response.body <> chunk}}}
    else
      {:halt, {request, %{response | status: 413, body: ""}}}
    end
  end

  defp decode_response(""), do: {:ok, nil}

  defp decode_response(body) when is_binary(body) do
    case JSON.decode(body) do
      {:ok, decoded} when is_map(decoded) or is_list(decoded) -> {:ok, decoded}
      _ -> {:error, :invalid_response}
    end
  end
end
