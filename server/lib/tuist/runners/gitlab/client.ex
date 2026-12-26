defmodule Tuist.Runners.GitLab.Client do
  @moduledoc "GitLab Runner protocol. Reusable runner credentials never leave this client."

  alias Tuist.OAuth2.SSRFGuard

  # Keep aligned with infra/linux-runner-image/gitlab-runner/go.mod. Advertise only features
  # supported by the shell executor in our isolated runner images.
  @version "19.5.2"
  @max_response_bytes 16 * 1024 * 1024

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

  def get_running_job(url, token) when is_binary(token) and token != "" do
    request(url, :get, "/job", %{token: token})
  end

  def get_running_job(_, _), do: {:error, :unauthorized}

  def cache_branches(url, token, project_id, ref) do
    # The job-token allowlist supports branch listing, not general project reads.
    query = URI.encode_query(%{regex: "^" <> Regex.escape(ref) <> "$", per_page: 100})
    request(url, :get, "/projects/#{project_id}/repository/branches?#{query}", %{token: token})
  end

  def get_merge_request(url, api_token, project_id, iid)
      when is_binary(api_token) and api_token != "" and is_integer(project_id) and is_integer(iid) do
    request(url, :get, "/projects/#{project_id}/merge_requests/#{iid}", %{private_token: api_token})
  end

  def get_merge_request(_, _, _, _), do: {:error, :unauthorized}

  # The first-parent commits `sha` adds to `branch`, newest first, at most `limit`.
  def list_commits_ahead(url, api_token, project_id, branch, sha, limit) do
    query = URI.encode_query(%{ref_name: "#{branch}..#{sha}", first_parent: true, per_page: limit})
    request(url, :get, "/projects/#{project_id}/repository/commits?#{query}", %{private_token: api_token})
  end

  def list_merge_request_pipelines(url, api_token, project_id, sha) do
    query = URI.encode_query(%{sha: sha, source: "merge_request_event", per_page: 100})
    request(url, :get, "/projects/#{project_id}/pipelines?#{query}", %{private_token: api_token})
  end

  # Sandbox prebuilds (`Tuist.Sandboxes.Repositories`) read a project, its
  # default branch's head and one file with the connection's API token.
  # `project` is the project's numeric ID or its full path.
  def get_project(url, api_token, project) when is_binary(api_token) and api_token != "" do
    request(url, :get, "/projects/#{project_id(project)}", %{private_token: api_token})
  end

  def get_project(_, _, _), do: {:error, :unauthorized}

  def get_branch(url, api_token, project, branch) when is_binary(api_token) and api_token != "" do
    request(url, :get, "/projects/#{project_id(project)}/repository/branches/#{URI.encode_www_form(branch)}", %{
      private_token: api_token
    })
  end

  def get_branch(_, _, _, _), do: {:error, :unauthorized}

  def get_file(url, api_token, project, path, ref) when is_binary(api_token) and api_token != "" do
    query = URI.encode_query(%{ref: ref})

    request(
      url,
      :get,
      "/projects/#{project_id(project)}/repository/files/#{URI.encode_www_form(path)}?#{query}",
      %{private_token: api_token}
    )
  end

  def get_file(_, _, _, _, _), do: {:error, :unauthorized}

  defp project_id(project) when is_integer(project), do: Integer.to_string(project)
  defp project_id(project) when is_binary(project), do: URI.encode_www_form(project)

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

  defp request_headers(url, _path, %{private_token: token}), do: [{"private-token", token} | base_headers(url)]

  defp request_headers(url, path, body) do
    headers = base_headers(url)
    token_header = if path == "/jobs/request", do: "runner-token", else: "job-token"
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
