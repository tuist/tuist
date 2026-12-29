defmodule Tuist.GitHub.Client do
  @moduledoc """
  A module to interact with the GitHub API authenticated as the Tuist GitHub app.

  Functions that target a specific installation accept an `:installation`
  field — any struct or map carrying `:installation_id` and `:client_url`.
  The host of the GitHub instance (github.com or a self-hosted GitHub
  Enterprise Server) uses the optional `:api_url` override or is derived from `:client_url`.
  """

  alias Tuist.GitHub.App
  alias Tuist.GitHub.Retry
  alias Tuist.OAuth2.SSRFGuard
  alias Tuist.VCS
  alias Tuist.VCS.Comment
  alias Tuist.VCS.Repositories.Content
  alias Tuist.VCS.Repositories.Tag

  require Logger

  @doc """
  Lists repositories for a GitHub app installation with pagination support.
  Returns {:ok, %{meta: %{next_url: ...}, repositories: [...]}} format similar to Flop.
  """
  def list_installation_repositories(installation, opts \\ []) do
    api_url = installation_api_url(installation)

    url =
      Keyword.get(
        opts,
        :next_url,
        "#{api_url}/installation/repositories?per_page=100"
      )

    with {:ok, url} <- VCS.github_api_request_url(url, Map.get(installation, :client_url), api_url),
         {:ok, %{token: token}} <- App.get_installation_token(installation, api_url: api_url),
         {:ok, request_url, ssrf_opts} <- pin_ghes_url(url, api_url) do
      req_opts =
        [
          url: request_url,
          headers: default_headers(token)
        ] ++ ssrf_opts ++ Retry.retry_options()

      case Req.get(req_opts) do
        {:ok, %{status: 200, body: %{"repositories" => repositories}, headers: headers}} ->
          formatted_repos =
            Enum.map(repositories, fn repo ->
              %{
                id: repo["id"],
                name: repo["name"],
                full_name: repo["full_name"],
                private: repo["private"],
                default_branch: repo["default_branch"],
                size: repo["size"]
              }
            end)

          next_url = extract_next_url(headers)
          meta = %{next_url: next_url}

          {:ok, %{meta: meta, repositories: formatted_repos}}

        {:ok, %{status: _status, body: _body}} ->
          {:error, "Failed to fetch repositories"}

        {:error, reason} ->
          {:error, "Request failed: #{inspect(reason)}"}
      end
    end
  end

  defp extract_next_url(headers) do
    Enum.find_value(headers, fn
      {"link", [link_header | _]} ->
        parse_link_header(link_header)

      _ ->
        nil
    end)
  end

  defp parse_link_header(link_header) do
    # Parse GitHub's Link header format: <url>; rel="next"
    case Regex.run(~r/<([^>]+)>;\s*rel="next"/, link_header) do
      [_, next_url] -> next_url
      _ -> nil
    end
  end

  def get_repository(installation, repository_full_handle) do
    api_url = installation_api_url(installation)

    github_request(&Req.get/1,
      url: "#{api_url}/repos/#{repository_full_handle}",
      installation: installation,
      api_url: api_url
    )
  end

  def get_branch(installation, repository_full_handle, branch) do
    api_url = installation_api_url(installation)

    github_request(&Req.get/1,
      url: "#{api_url}/repos/#{repository_full_handle}/branches/#{URI.encode(branch)}",
      installation: installation,
      api_url: api_url
    )
  end

  def get_user_by_id(%{id: github_id, installation: installation}) do
    api_url = installation_api_url(installation)
    url = "#{api_url}/user/#{github_id}"

    case github_request(&Req.get/1, url: url, installation: installation, api_url: api_url) do
      {:ok, user} ->
        {:ok, %VCS.User{username: user["login"]}}

      response ->
        response
    end
  end

  @doc """
  Looks a user up through a repository the installation can read.

  `/users/:username` is not used because, for an Enterprise Managed User, it
  is guarded by the enterprise's IP allow list, which the repository's
  collaborator permission endpoint is not.
  """
  def get_repository_user_by_username(attrs) do
    case collaborator_permission(attrs) do
      {:ok, %{"user" => %{"id" => id, "login" => login}}} -> {:ok, %VCS.User{id: to_string(id), username: login}}
      {:ok, _} -> {:error, :not_found}
      {:error, _} = error -> error
    end
  end

  @doc """
  The repository permission (`admin`, `write`, `read` or `none`) of the GitHub
  user `username`, counting teams, the organization's base permission and
  ownership. `{:error, :not_found}` when GitHub knows no such user.
  """
  def get_repository_permission(attrs) do
    case collaborator_permission(attrs) do
      {:ok, %{"permission" => permission}} when permission in ["admin", "write", "read", "none"] -> {:ok, permission}
      {:ok, _} -> {:error, :unavailable}
      {:error, _} = error -> error
    end
  end

  defp collaborator_permission(%{
         repository_full_handle: repository_full_handle,
         username: username,
         installation: installation
       }) do
    api_url = installation_api_url(installation)
    url = "#{api_url}/repos/#{repository_full_handle}/collaborators/#{username}/permission"

    case github_request(&Req.get/1, url: url, installation: installation, api_url: api_url) do
      {:ok, body} when is_map(body) ->
        {:ok, body}

      {:ok, _} ->
        {:error, :not_found}

      # `github_request/2` flattens every non-2xx into a message. Only a 404
      # says the account does not exist. A 403, a 5xx, a secondary rate
      # limit, an expired installation token or a transport failure all mean
      # the question could not be asked, which is a different thing to tell
      # the caller than "no such user".
      {:error, message} when is_binary(message) ->
        if String.starts_with?(message, "Unexpected status code: 404") do
          {:error, :not_found}
        else
          Logger.warning("github: user lookup failed: #{message}", repo: repository_full_handle)
          {:error, :unavailable}
        end

      error ->
        Logger.warning("github: user lookup failed: #{inspect(error)}", repo: repository_full_handle)
        {:error, :unavailable}
    end
  end

  def get_comments(%{repository_full_handle: repository_full_handle, issue_id: issue_id, installation: installation}) do
    api_url = installation_api_url(installation)
    url = "#{api_url}/repos/#{repository_full_handle}/issues/#{issue_id}/comments"

    case github_request(&Req.get/1, url: url, installation: installation, api_url: api_url) do
      {:ok, comments} ->
        {:ok,
         Enum.map(comments, fn comment ->
           client_id =
             if is_nil(comment["performed_via_github_app"]) do
               nil
             else
               comment["performed_via_github_app"]["client_id"]
             end

           %Comment{id: comment["id"], client_id: client_id, body: comment["body"]}
         end)}

      response ->
        response
    end
  end

  def create_comment(%{
        repository_full_handle: repository_full_handle,
        issue_id: issue_id,
        body: body,
        installation: installation
      }) do
    api_url = installation_api_url(installation)
    url = "#{api_url}/repos/#{repository_full_handle}/issues/#{issue_id}/comments"

    github_request(&Req.post/1,
      url: url,
      installation: installation,
      api_url: api_url,
      json: %{body: body}
    )
  end

  def update_comment(%{
        repository_full_handle: repository_full_handle,
        comment_id: comment_id,
        body: body,
        installation: installation
      }) do
    api_url = installation_api_url(installation)
    url = "#{api_url}/repos/#{repository_full_handle}/issues/comments/#{comment_id}"

    github_request(&Req.patch/1,
      url: url,
      installation: installation,
      api_url: api_url,
      json: %{body: body}
    )
  end

  @doc """
  Creates or replaces the App's HTML artifact called `name` on a pull request,
  shown in its Artifacts tab. GitHub offers this in public preview on
  github.com only. The type has to be sent on every write: an omitted one
  means Markdown, and an artifact can't change type.

  See: https://docs.github.com/en/rest/pulls/artifacts
  """
  def put_pull_request_artifact(%{
        repository_full_handle: repository_full_handle,
        pull_request_number: pull_request_number,
        name: name,
        html: html,
        installation: installation
      }) do
    api_url = installation_api_url(installation)
    artifact = URI.encode(name, &URI.char_unreserved?/1)

    github_request(&Req.put/1,
      url: "#{api_url}/repos/#{repository_full_handle}/pulls/#{pull_request_number}/artifacts/#{artifact}",
      installation: installation,
      api_url: api_url,
      json: %{type: "embedded_html", body: html},
      # Finch fails HTTP/2 requests whose body is larger than the connection's
      # flow-control window (64 KB on github.com), and a report is over 200 KB.
      connect_options: [protocols: [:http1]]
    )
  end

  def get_source_archive_by_tag_and_repository_full_handle(%{
        repository_full_handle: repository_full_handle,
        tag: tag,
        token: token
      }) do
    {:ok, path} = Briefly.create()

    case TuistCommon.GitHub.download_zipball(
           repository_full_handle,
           token,
           tag,
           path,
           finch_opts()
         ) do
      :ok ->
        {:ok, path}

      {:error, {:http_error, status}} ->
        {:error,
         "Unexpected status code #{status} when downloading #{repository_full_handle} repository's source archive for #{tag} tag."}

      {:error, reason} ->
        {:error, reason}
    end
  end

  def get_repository_content(%{repository_full_handle: repository_full_handle, token: token}, opts \\ []) do
    path = Keyword.get(opts, :path, "")
    reference = Keyword.get(opts, :reference, "HEAD")

    case TuistCommon.GitHub.get_repository_content(
           repository_full_handle,
           token,
           path,
           reference,
           finch_opts()
         ) do
      {:ok, {:file, content}} ->
        {:ok, %Content{path: path, content: content}}

      {:ok, {:directory, directory_contents}} ->
        {:ok, Enum.map(directory_contents, &%Content{path: &1["path"]})}

      {:error, :not_found} ->
        {:error, :not_found}

      {:error, {:http_error, status}} ->
        {:error, "Unexpected status code: #{status} when getting contents."}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp github_request(method, attrs) do
    installation = Keyword.get(attrs, :installation)
    api_url = Keyword.get(attrs, :api_url, VCS.api_url(:github, nil))
    url = Keyword.fetch!(attrs, :url)

    with {:ok, %{token: token}} <- App.get_installation_token(installation, api_url: api_url),
         {:ok, pinned_url, ssrf_opts} <- pin_ghes_url(url, api_url) do
      attrs_with_headers =
        attrs
        |> Keyword.put(:url, pinned_url)
        |> Keyword.put(:headers, [
          {"Accept", "application/vnd.github.v3+json"},
          {"Authorization", "token #{token}"}
        ])
        |> put_transport_options(ssrf_opts)
        |> Keyword.merge(Retry.retry_options())
        |> Keyword.delete(:installation)
        |> Keyword.delete(:api_url)

      attrs_with_headers |> method.() |> handle_github_response(method, attrs)
    end
  end

  # A request with its own connect options can't use the shared pool: Req
  # refuses `:finch` and `:connect_options` together.
  defp put_transport_options(attrs, ssrf_opts) do
    case Keyword.get(attrs, :connect_options) do
      nil ->
        Keyword.merge(attrs, ssrf_opts)

      connect_options ->
        attrs
        |> Keyword.merge(Keyword.delete(ssrf_opts, :finch))
        |> Keyword.put(:connect_options, connect_options ++ Keyword.get(ssrf_opts, :connect_options, []))
    end
  end

  defp handle_github_response({:ok, %{status: 200, body: body}}, _action, _attrs) do
    {:ok, body}
  end

  defp handle_github_response({:ok, %{status: 201, body: ""}}, _action, _attrs) do
    :ok
  end

  defp handle_github_response({:ok, %{status: 201, body: body}}, _action, _attrs) do
    {:ok, body}
  end

  defp handle_github_response({:ok, %{status: 201}}, _action, _attrs) do
    :ok
  end

  defp handle_github_response({:ok, %{status: 401}}, action, attrs) do
    App.clear_token()
    github_request(action, attrs)
  end

  defp handle_github_response({:ok, %Req.Response{status: status, body: body} = response}, _action, _attrs) do
    if Retry.rate_limited?(response) do
      {:error, "Rate limit exceeded: status #{status}. Body: #{JSON.encode!(body)}"}
    else
      {:error, "Unexpected status code: #{status}. Body: #{JSON.encode!(body)}"}
    end
  end

  defp handle_github_response({:error, reason}, _action, _attrs) do
    {:error, "Request failed: #{inspect(reason)}"}
  end

  def get_pull_request(%{
        repository_full_handle: repository_full_handle,
        installation: installation,
        pr_number: pr_number
      }) do
    api_url = installation_api_url(installation)
    url = "#{api_url}/repos/#{repository_full_handle}/pulls/#{pr_number}"

    github_request(&Req.get/1,
      url: url,
      installation: installation,
      api_url: api_url
    )
  end

  @doc """
  Fetches a Git commit object, whose `parents` list the commits it was made from.
  """
  def get_git_commit(%{repository_full_handle: repository_full_handle, installation: installation, sha: sha}) do
    api_url = installation_api_url(installation)
    url = "#{api_url}/repos/#{repository_full_handle}/git/commits/#{sha}"

    github_request(&Req.get/1,
      url: url,
      installation: installation,
      api_url: api_url
    )
  end

  @doc "The Git refs whose name starts with `prefix`, such as `heads/release/`, each with the object it points at."
  def list_matching_refs(%{repository_full_handle: repository_full_handle, installation: installation, prefix: prefix}) do
    api_url = installation_api_url(installation)

    github_request(&Req.get/1,
      url:
        "#{api_url}/repos/#{repository_full_handle}/git/matching-refs/#{URI.encode(prefix, &(URI.char_unreserved?(&1) or &1 == ?/))}",
      installation: installation,
      api_url: api_url
    )
  end

  @doc "The pull requests GitHub associates with a commit, open and closed."
  def list_commit_pull_requests(%{repository_full_handle: repository_full_handle, installation: installation, sha: sha}) do
    api_url = installation_api_url(installation)

    github_request(&Req.get/1,
      url: "#{api_url}/repos/#{repository_full_handle}/commits/#{sha}/pulls",
      installation: installation,
      api_url: api_url
    )
  end

  @doc """
  The files that differ between two commits, as GitHub's compare
  (`base...head`) lists them: at most 300, each with its `patch` (the
  unified diff's hunks), which GitHub leaves out of a file whose diff is too
  large. Asks for one commit per page: the files come with the first page
  whatever its size, and the commits aren't needed.
  """
  def compare_commits(%{
        repository_full_handle: repository_full_handle,
        installation: installation,
        base: base,
        head: head
      }) do
    api_url = installation_api_url(installation)

    github_request(&Req.get/1,
      url: "#{api_url}/repos/#{repository_full_handle}/compare/#{base}...#{head}",
      params: [per_page: 1],
      installation: installation,
      api_url: api_url
    )
  end

  @doc """
  Fetches a workflow run. The response carries `head_repository` (where the run's
  head commit lives) and `repository` (the base) — comparing them tells whether
  the run originates from a fork, which the runner dispatch uses to decide
  whether a job may touch the shared per-account cache.
  """
  def get_workflow_run(%{repository_full_handle: repository_full_handle, installation: installation, run_id: run_id}) do
    api_url = installation_api_url(installation)
    url = "#{api_url}/repos/#{repository_full_handle}/actions/runs/#{run_id}"

    github_request(&Req.get/1,
      url: url,
      installation: installation,
      api_url: api_url
    )
  end

  @doc """
  Returns a workflow run's GitHub-side status
  (`"queued"` / `"in_progress"` / `"completed"`) and conclusion, in the
  same shape as `get_workflow_job/3`.

  A run that has reached `completed` will never assign its remaining
  jobs to a runner, even though the per-job endpoint keeps reporting
  them as `queued`: the shape a `startup_failure` run leaves behind.
  The recovery workers read the run to tell that apart from a job that
  is genuinely still waiting.

  See: https://docs.github.com/en/rest/actions/workflow-runs#get-a-workflow-run
  """
  def workflow_run_status(installation, repository_full_handle, run_id)
      when is_binary(repository_full_handle) and is_integer(run_id) do
    case get_workflow_run(%{
           repository_full_handle: repository_full_handle,
           installation: installation,
           run_id: run_id
         }) do
      {:ok, %{"status" => status} = run} when is_binary(status) ->
        {:ok, %{status: status, conclusion: Map.get(run, "conclusion")}}

      {:ok, _body} ->
        {:error, :malformed}

      {:error, reason} ->
        {:error, reason}
    end
  end

  def create_check_run(%{repository_full_handle: repository_full_handle, installation: installation} = params) do
    api_url = installation_api_url(installation)
    url = "#{api_url}/repos/#{repository_full_handle}/check-runs"

    json =
      params
      |> Map.take([:name, :head_sha, :status, :conclusion, :output, :actions, :details_url, :external_id])
      |> Enum.reject(fn {_k, v} -> is_nil(v) end)
      |> Map.new()

    github_request(&Req.post/1,
      url: url,
      installation: installation,
      api_url: api_url,
      json: json
    )
  end

  def update_check_run(
        %{repository_full_handle: repository_full_handle, check_run_id: check_run_id, installation: installation} = params
      ) do
    api_url = installation_api_url(installation)
    url = "#{api_url}/repos/#{repository_full_handle}/check-runs/#{check_run_id}"

    json =
      params
      |> Map.take([:status, :conclusion, :output, :actions])
      |> Enum.reject(fn {_k, v} -> is_nil(v) end)
      |> Map.new()

    github_request(&Req.patch/1,
      url: url,
      installation: installation,
      api_url: api_url,
      json: json
    )
  end

  def get_tags(%{repository_full_handle: repository_full_handle, token: token}, _opts \\ []) do
    case TuistCommon.GitHub.list_tags(repository_full_handle, token, finch_opts()) do
      {:ok, tags} ->
        Enum.map(tags, &%Tag{name: &1})

      {:error, _reason} = error ->
        error
    end
  end

  defp finch_opts do
    [finch: Tuist.Finch] ++ Retry.retry_options()
  end

  defp default_headers(token) do
    [
      {"Accept", "application/vnd.github.v3+json"},
      {"Authorization", "Bearer #{token}"}
    ]
  end

  @doc """
  Generates a just-in-time runner configuration for an ephemeral
  GitHub Actions self-hosted runner.
  The returned `encoded_jit_config` is what the in-VM
  `./run.sh --jitconfig` consumes; runners registered this way
  are single-shot and auto-cleaned by GitHub after they exit.

  The organization-scoped endpoint remains the preferred path because it
  only requires the targeted `organization_self_hosted_runners: write`
  permission. Personal GitHub accounts cannot use that endpoint, so a 404
  falls back to the repository-scoped endpoint when
  `:repository_full_handle` is present. That endpoint requires
  `administration: write`, which the Tuist App does not request, so on
  github.com it returns 403 (`:repository_administration_permission_required`):
  Tuist runners need a repository owned by a GitHub organization.

  Runners registered at the org level are usable by any repo in
  the org subject to the runner-group's repo allowlist. The
  default group ID is 1; pass a different `:runner_group_id` in
  `attrs` to register the runner into a restricted group.

  See: https://docs.github.com/en/rest/actions/self-hosted-runners#create-configuration-for-a-just-in-time-runner-for-an-organization
  See: https://docs.github.com/en/rest/actions/self-hosted-runners#create-configuration-for-a-just-in-time-runner-for-a-repository
  """
  def generate_jit_config(installation, org, attrs) do
    api_url = installation_api_url(installation)
    org_url = "#{api_url}/orgs/#{org}/actions/runners/generate-jitconfig"

    body = %{
      "name" => Map.fetch!(attrs, :name),
      "runner_group_id" => Map.get(attrs, :runner_group_id, 1),
      "labels" => Map.fetch!(attrs, :labels),
      "work_folder" => Map.get(attrs, :work_folder, "_work")
    }

    with {:ok, %{token: token}} <- App.get_installation_token(installation, api_url: api_url) do
      case post_jit_config(org_url, body, token, api_url) do
        {:error, {:http, 404, _body}} = org_error ->
          case Map.get(attrs, :repository_full_handle) do
            repository_full_handle when is_binary(repository_full_handle) ->
              Logger.info("github: organization runner endpoint unavailable; trying repository endpoint",
                org: org,
                repo: repository_full_handle
              )

              generate_repository_jit_config(repository_full_handle, body, token, api_url)

            _ ->
              org_error
          end

        response ->
          response
      end
    end
  end

  defp generate_repository_jit_config(repository_full_handle, body, token, api_url) do
    case String.split(repository_full_handle, "/", parts: 2) do
      [owner, repository] when owner != "" and repository != "" ->
        repository_url = "#{api_url}/repos/#{owner}/#{repository}/actions/runners/generate-jitconfig"

        case post_jit_config(repository_url, body, token, api_url) do
          {:error, {:http, 403, response_body}} ->
            {:error, {:repository_administration_permission_required, 403, response_body}}

          {:error, {:http, 404, response_body}} ->
            {:error, {:repository_jit_config_not_found, 404, response_body}}

          response ->
            response
        end

      _ ->
        {:error, {:invalid_repository_full_handle, repository_full_handle}}
    end
  end

  defp post_jit_config(url, body, token, api_url) do
    with {:ok, request_url, ssrf_opts} <- pin_ghes_url(url, api_url) do
      req_opts =
        [
          url: request_url,
          json: body,
          headers: default_headers(token)
        ] ++ ssrf_opts ++ Retry.retry_options()

      case Req.post(req_opts) do
        {:ok, %{status: 201, body: %{"encoded_jit_config" => jit, "runner" => runner}}} ->
          {:ok, %{encoded_jit_config: jit, runner_id: runner["id"], runner_name: runner["name"]}}

        {:ok, %{status: status, body: response_body}} ->
          {:error, {:http, status, response_body}}

        {:error, reason} ->
          {:error, {:transport, reason}}
      end
    end
  end

  @doc """
  GETs a single `workflow_job` and returns the GitHub-side status
  (`"queued"` / `"in_progress"` / `"completed"`). Used by
  `OrphanedRunnersWorker` to detect rows we transitioned to
  `running` locally but whose JIT was never consumed by an
  actually-registered runner on the GH side — the GitHub view of
  the job is the only authoritative signal for "did the Pod
  successfully come up".

  `repository_full_handle` is the standard `<owner>/<repo>` form
  GitHub uses everywhere.

  See: https://docs.github.com/en/rest/actions/workflow-jobs#get-a-job-for-a-workflow-run
  """
  def get_workflow_job(installation, repository_full_handle, workflow_job_id)
      when is_binary(repository_full_handle) and is_integer(workflow_job_id) do
    api_url = installation_api_url(installation)
    url = "#{api_url}/repos/#{repository_full_handle}/actions/jobs/#{workflow_job_id}"

    with {:ok, %{token: token}} <- App.get_installation_token(installation, api_url: api_url),
         {:ok, request_url, ssrf_opts} <- pin_ghes_url(url, api_url) do
      req_opts =
        [
          url: request_url,
          headers: default_headers(token)
        ] ++ ssrf_opts ++ Retry.retry_options()

      case Req.get(req_opts) do
        {:ok, %{status: 200, body: %{"status" => status} = job}} when is_binary(status) ->
          {:ok, %{status: status, conclusion: Map.get(job, "conclusion"), runner_name: Map.get(job, "runner_name")}}

        {:ok, %{status: 404}} ->
          {:error, :not_found}

        {:ok, %{status: status, body: body}} ->
          {:error, {:http, status, body}}

        {:error, reason} ->
          {:error, {:transport, reason}}
      end
    end
  end

  @doc """
  Lists the jobs of a workflow run's latest attempt with their GitHub-side
  `status` and the `runner_name` GitHub placed each one on. Returns at most
  100 jobs, the API's page size. `job` is the job object as the API returns
  it, the shape a `workflow_job` webhook carries.

  See: https://docs.github.com/en/rest/actions/workflow-jobs#list-jobs-for-a-workflow-run
  """
  def list_workflow_run_jobs(installation, repository_full_handle, run_id)
      when is_binary(repository_full_handle) and is_integer(run_id) do
    api_url = installation_api_url(installation)
    url = "#{api_url}/repos/#{repository_full_handle}/actions/runs/#{run_id}/jobs?per_page=100"

    case github_request(&Req.get/1, url: url, installation: installation, api_url: api_url) do
      {:ok, %{"jobs" => jobs}} when is_list(jobs) ->
        {:ok,
         for %{"id" => id, "status" => status} = job <- jobs, is_integer(id) do
           %{id: id, status: status, runner_name: Map.get(job, "runner_name"), job: job}
         end}

      {:ok, _body} ->
        {:error, :malformed}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  The IDs of a repository's workflow runs GitHub has not finished, as a
  `MapSet`. Only these can hold a job still waiting for a runner. Costs one
  request per status, plus one per further 100 runs.

  See: https://docs.github.com/en/rest/actions/workflow-runs#list-workflow-runs-for-a-repository
  """
  def list_active_workflow_run_ids(installation, repository_full_handle) when is_binary(repository_full_handle) do
    Enum.reduce_while(["queued", "in_progress", "waiting"], {:ok, MapSet.new()}, fn status, {:ok, ids} ->
      case list_workflow_run_ids(installation, repository_full_handle, status, 1, ids) do
        {:ok, ids} -> {:cont, {:ok, ids}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp list_workflow_run_ids(installation, repository_full_handle, status, page, ids) do
    api_url = installation_api_url(installation)
    url = "#{api_url}/repos/#{repository_full_handle}/actions/runs?status=#{status}&per_page=100&page=#{page}"

    case github_request(&Req.get/1, url: url, installation: installation, api_url: api_url) do
      {:ok, %{"workflow_runs" => runs}} when is_list(runs) ->
        ids = MapSet.union(ids, MapSet.new(runs, & &1["id"]))

        if length(runs) == 100,
          do: list_workflow_run_ids(installation, repository_full_handle, status, page + 1, ids),
          else: {:ok, ids}

      {:ok, _body} ->
        {:error, :malformed}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Lists the App's recent webhook deliveries (the App's central
  delivery log — App-wide, not per-installation). Used by
  `Tuist.Runners.Workers.WebhookRedeliveryWorker` to discover
  `workflow_job` deliveries we never processed.

  Options:
    * `:credentials` — App credentials map (defaults to global
      env-configured github.com App). Pass per-installation creds
      from `Tuist.VCS.list_github_apps/0` to query a GHES App's log.
    * `:api_url` — full REST API base URL (defaults to api.github.com).
      Goes with `:credentials` for GHES Apps.
    * `:client_url` — canonical browser URL, used to rebase GHES pagination
      links onto an API proxy while preserving its path prefix.
    * `:next_url` — opaque cursor from a previous call's `meta.next_url`
      for paginating to the next page.

  No status filter is applied. GitHub does support `?status=failure`
  server-side, but a successful redelivery from a previous cycle
  carries the same `guid` as the original failure with `status="OK"`
  — filtering to failures hides that and breaks GUID-based dedup.
  The documented recovery pattern lists ALL deliveries and groups
  locally.

  Returns `{:ok, %{meta: %{next_url}, deliveries: [...]}}`. Each
  delivery carries only metadata (no payload).

  Auth: App JWT (NOT installation token).

  See: https://docs.github.com/en/rest/apps/webhooks#list-deliveries-for-an-app-webhook
  """
  def list_app_hook_deliveries(opts \\ []) do
    api_url = Keyword.get(opts, :api_url, VCS.api_url(:github, nil))

    url =
      Keyword.get(
        opts,
        :next_url,
        "#{api_url}/app/hook/deliveries?per_page=100"
      )

    with {:ok, url} <- VCS.github_api_request_url(url, Keyword.get(opts, :client_url), api_url),
         {:ok, jwt} <- App.get_jwt(opts),
         {:ok, request_url, ssrf_opts} <- pin_ghes_url(url, api_url) do
      req_opts =
        [
          url: request_url,
          headers: app_jwt_headers(jwt)
        ] ++ ssrf_opts ++ Retry.retry_options()

      case Req.get(req_opts) do
        {:ok, %{status: 200, body: deliveries, headers: headers}} when is_list(deliveries) ->
          {:ok, %{meta: %{next_url: extract_next_url(headers)}, deliveries: Enum.map(deliveries, &format_delivery/1)}}

        {:ok, %{status: status, body: body}} ->
          {:error, {:http, status, body}}

        {:error, reason} ->
          {:error, {:transport, reason}}
      end
    end
  end

  @doc """
  Asks GitHub to redeliver a previous webhook delivery to the App's
  configured webhook URL. GitHub re-fires through the normal
  delivery path — same signature, same handler, same idempotency
  guarantees. Used by the recovery worker after a failed delivery is
  discovered.

  Options `:credentials` and `:api_url` work the same as in
  `list_app_hook_deliveries/1` — pass the App that owns the
  `delivery_id` you're redelivering.

  Returns `:ok` on the documented 202 Accepted response.

  See: https://docs.github.com/en/rest/apps/webhooks#redeliver-a-delivery-for-an-app-webhook
  """
  def redeliver_app_hook_delivery(delivery_id, opts \\ []) when is_integer(delivery_id) do
    api_url = Keyword.get(opts, :api_url, VCS.api_url(:github, nil))
    url = "#{api_url}/app/hook/deliveries/#{delivery_id}/attempts"

    with {:ok, jwt} <- App.get_jwt(opts),
         {:ok, request_url, ssrf_opts} <- pin_ghes_url(url, api_url) do
      req_opts =
        [
          url: request_url,
          headers: app_jwt_headers(jwt)
        ] ++ ssrf_opts ++ Retry.retry_options()

      case Req.post(req_opts) do
        {:ok, %{status: 202}} ->
          :ok

        {:ok, %{status: status, body: body}} ->
          {:error, {:http, status, body}}

        {:error, reason} ->
          {:error, {:transport, reason}}
      end
    end
  end

  defp format_delivery(d) do
    %{
      id: d["id"],
      guid: d["guid"],
      delivered_at: parse_iso8601(d["delivered_at"]),
      redelivery: d["redelivery"] || false,
      status: d["status"] || "",
      status_code: d["status_code"],
      event: d["event"] || "",
      action: d["action"] || "",
      installation_id: d["installation_id"],
      repository_id: d["repository_id"]
    }
  end

  defp app_jwt_headers(jwt) do
    [
      {"Accept", "application/vnd.github+json"},
      {"Authorization", "Bearer #{jwt}"},
      {"X-GitHub-Api-Version", "2022-11-28"}
    ]
  end

  defp parse_iso8601(nil), do: nil

  defp parse_iso8601(ts) when is_binary(ts) do
    case DateTime.from_iso8601(ts) do
      {:ok, dt, _} -> dt
      _ -> nil
    end
  end

  defp parse_iso8601(_), do: nil

  defp installation_api_url(%{client_url: client_url} = installation) when is_binary(client_url),
    do: VCS.installation_api_url(installation)

  defp installation_api_url(_), do: VCS.api_url(:github, nil)

  # Pin GHES URLs to a public IP to defend against DNS rebinding /
  # SSRF; github.com is treated as a known public host and skips the pin.
  #
  # github.com uses the shared `Tuist.Finch` pool. GHES uses Req's default
  # pool because the per-host `:connect_options` (SNI / cert hostname) are
  # mutually exclusive with a user-supplied `:finch` pool.
  defp pin_ghes_url(url, "https://api.github.com"), do: {:ok, url, [finch: Tuist.Finch]}

  defp pin_ghes_url(url, _api_url) do
    case SSRFGuard.pin(url) do
      {:ok, pinned_url, hostname} ->
        {:ok, pinned_url, [connect_options: SSRFGuard.connect_options(hostname), redirect: false]}

      {:error, reason} ->
        {:error, "GitHub Enterprise Server host failed SSRF check: #{inspect(reason)}"}
    end
  end
end
