defmodule Tuist.Runners.CacheVolumes.Identity do
  @moduledoc "Verified CI identity for a running pod's cache-volume allocation."

  import Ecto.Query

  alias Tuist.Accounts.Account
  alias Tuist.FeatureFlags
  alias Tuist.GitHub.Client, as: GitHubClient
  alias Tuist.KeyValueStore
  alias Tuist.Repo
  alias Tuist.Runners.APIJobs.Job, as: APIJob
  alias Tuist.Runners.Bitrise
  alias Tuist.Runners.Bitrise.Client, as: BitriseClient
  alias Tuist.Runners.Buildkite
  alias Tuist.Runners.CacheVolumes.Volume
  alias Tuist.Runners.GitLab
  alias Tuist.Runners.GitLab.Cache, as: GitLabCache
  alias Tuist.Runners.GitLab.Client, as: GitLabClient
  alias Tuist.Runners.Profile
  alias Tuist.Runners.Profiles
  alias Tuist.Runners.RemoteBuilds
  alias Tuist.Runners.RemoteBuilds.RemoteBuild
  alias Tuist.Runners.RunnerSession
  alias Tuist.Runners.WorkflowRuns
  alias Tuist.VCS

  @default_branch_ttl to_timeout(minute: 5)
  @merge_queue_ttl to_timeout(hour: 1)
  # A longer queue saves nothing rather than spend a GitHub request per entry.
  @max_queue_entries 10

  @doc """
  The job's identity as its CI provider reports it. `writer_branch` is the
  branch whose changes the job may save, nil for a job that only reads.

  A merge queue job has one only when every pull request it builds comes from
  the repository itself. GitHub reports the job's run as the repository's own
  even for a fork's pull request, so the queue is read to tell them apart, and a
  job whose queue cannot be read saves nothing. The queue is not read when the
  job's runner profile doesn't let it save anyway.
  """
  def resolve(job) do
    with {:ok, %{writer_branch: branch} = identity} <- provider_identity(job) do
      cond do
        not Profile.merge_queue_branch?(branch) ->
          {:ok, identity}

        not queue_allowed?(job, branch) ->
          {:ok, Map.merge(identity, %{writer_branch: nil, read_only_reason: "runner_profile"})}

        same_repository_queue(job, identity.repository_id, branch) == {:ok, true} ->
          {:ok, identity}

        true ->
          {:ok, %{identity | writer_branch: nil}}
      end
    end
  end

  @doc """
  Whether a GitHub job whose run names the repository as its own head builds only
  the repository's own pull requests. The run of a merge queue names it even for a
  fork's, whatever event started the run, so trust that rests on the head
  repository needs this check too. `resolve/1` doesn't make it for every job: it
  leaves `same_repository` true, and skips the queue of a job that can't save.
  """
  def verify_merge_queue(job) do
    branch = Map.get(job, :head_branch)

    if is_binary(branch) and branch != "" and not Profile.merge_queue_branch?(branch) do
      :ok
    else
      with {:ok, %{"head_branch" => branch, "repository" => %{"id" => repository_id}}}
           when is_binary(branch) and is_integer(repository_id) <- github_run(job),
           true <- Profile.merge_queue_branch?(branch),
           {:ok, false} <- same_repository_queue(job, repository_id, branch) do
        {:error, :merge_queue_fork}
      else
        false -> :ok
        {:ok, true} -> :ok
        _ -> {:error, :merge_queue_unverified}
      end
    end
  end

  defp queue_allowed?(job, branch) do
    profile = Profiles.get_for_dispatch_label(job.account_id, Map.get(job, :requested_dispatch_label))
    Profile.cache_writer?(profile || %Profile{}, branch)
  end

  defp provider_identity(%{provider: "github"} = job) do
    case execution_identity(job) do
      %{} = claims -> claimed_identity(job, claims)
      nil -> github_api_identity(job)
    end
  end

  defp provider_identity(%{provider: "buildkite", account_id: account_id} = job) do
    with %Buildkite.Job{account_id: ^account_id, cache_volume_identity: identity} <-
           Buildkite.get_job(job.workflow_job_id),
         %Buildkite.Installation{enabled: true} <- Buildkite.get_installation(account_id),
         %{"provider" => "buildkite", "provider_instance" => instance, "scope_id" => scope, "trusted" => trusted} <-
           identity,
         true <- is_binary(instance) and is_binary(scope) and is_boolean(trusted) do
      {:ok,
       %{
         provider: "buildkite",
         provider_instance: instance,
         scope_id: scope,
         repository_id: nil,
         trusted: trusted,
         writer_branch: stored_writer_branch(identity["writer_branch"]),
         read_only_reason: buildkite_stored_read_only_reason(identity["read_only_reason"])
       }}
    else
      _ -> {:error, :unavailable}
    end
  end

  defp provider_identity(%{provider: "gitlab", account_id: account_id} = job) do
    case GitLab.get_job(job.workflow_job_id) do
      %GitLab.Job{account_id: ^account_id, payload: payload, cache_volume_identity: %{} = identity}
      when is_binary(payload) ->
        stored_gitlab_identity(identity)

      %GitLab.Job{account_id: ^account_id} = assigned ->
        live_gitlab_identity(assigned)

      _ ->
        {:error, :unavailable}
    end
  end

  # A Bitrise build's identity comes from Bitrise's build API, read with the
  # connection's API token the first time the build attaches a volume, and is
  # stored on the build's mapping so its other volumes don't call Bitrise.
  # Nothing comes from the build's environment.
  defp provider_identity(%{provider: "bitrise", account_id: account_id} = job) do
    with %Bitrise.Build{account_id: ^account_id, connection_id: connection_id} = build <-
           Bitrise.get_build(job.workflow_job_id),
         %Bitrise.Connection{id: ^connection_id, enabled: true} = connection <- Bitrise.get_connection(account_id) do
      case build.cache_volume_identity do
        %{} = stored -> stored_bitrise_identity(stored)
        nil -> capture_bitrise(build, connection)
      end
    else
      _ -> {:error, :unavailable}
    end
  end

  # A remote build (`Tuist.Runners.RemoteBuilds`) reads its repository's
  # GitHub-scoped volumes, the ones CI saves, the way a pull request does: it
  # builds an uploaded working tree nobody reviewed, so it never saves. Any
  # other API job runs a caller's script and gets no volumes.
  defp provider_identity(%{provider: "api", account_id: account_id} = job) do
    case RemoteBuilds.get(account_id, job.workflow_job_id) do
      %RemoteBuild{repository_id: repository_id} when is_integer(repository_id) ->
        read_only(repository_id, true)

      _ ->
        {:error, :unavailable}
    end
  end

  defp provider_identity(_), do: {:error, :unavailable}

  @doc """
  The identity of the cached checkout a job may mount: its `resolve/1`
  identity, or for an API job (not a remote build) a checkout-only identity
  that `resolve/1` never returns, so it never reaches custom, Docker or
  BuildKit volumes. It is scoped to the job's `repository_url` within the
  account (provider `api`, instance the URL's host, scope a hash of the
  normalized URL) and carries the URL as `clone_url`.

  The caller's word decides trust, since only the forge knows a job's branch:
  a job is `trusted` (it moves the master, and may start it) when its `ref` is
  `refs/heads/<default_branch>`. A wrong claim reaches only that account's
  cache of that repository, and the host still fetches the job's commit by
  SHA. A job without `default_branch` takes the one the volume recorded, so
  it mounts a master but never starts or moves one.
  """
  def resolve_checkout(%{provider: "api", account_id: account_id} = job) do
    with nil <- RemoteBuilds.get(account_id, job.workflow_job_id),
         %{cached_checkout: true} = api_job <- api_job(account_id, job.workflow_job_id),
         {:ok, clone_url, instance} <- api_clone_url(api_job.repository_url) do
      scope = :sha256 |> :crypto.hash(clone_url) |> Base.encode16(case: :lower)
      default_branch = api_job.default_branch
      trusted = is_binary(default_branch) and api_job.ref == "refs/heads/" <> default_branch

      {:ok,
       %{
         provider: "api",
         provider_instance: instance,
         scope_id: scope,
         repository_id: nil,
         trusted: trusted,
         same_repository: true,
         default_branch: default_branch || recorded_api_default_branch(account_id, instance, scope),
         writer_branch: nil,
         clone_url: clone_url
       }}
    else
      _ -> {:error, :unavailable}
    end
  end

  def resolve_checkout(job), do: resolve(job)

  defp api_job(account_id, workflow_job_id) do
    Repo.one(
      from(j in APIJob,
        where: j.account_id == ^account_id and j.workflow_job_id == ^workflow_job_id,
        select: map(j, [:repository_url, :ref, :default_branch, :cached_checkout])
      )
    )
  end

  # The URL the host clones from and keys the lineage by: HTTPS without
  # credentials, query or fragment, the host lowercased, a default port and a
  # trailing slash or `.git` dropped, so spellings of one repository share it.
  @doc false
  def api_clone_url(url) when is_binary(url) do
    with %URI{scheme: "https", host: host, port: port, path: path, userinfo: nil, query: nil, fragment: nil}
         when is_binary(host) and host != "" and is_binary(path) <- URI.parse(url),
         path = path |> String.trim_trailing("/") |> String.replace_suffix(".git", ""),
         true <- Regex.match?(~r/\A(\/[A-Za-z0-9._~-]+){1,16}\z/, path) and byte_size(path) <= 1024,
         false <- path |> String.split("/") |> Enum.any?(&(&1 in [".", ".."])),
         host = String.downcase(host),
         true <- Regex.match?(~r/\A[a-z0-9.-]{1,253}\z/, host) do
      instance = if port in [nil, 443], do: host, else: "#{host}:#{port}"
      {:ok, "https://" <> instance <> path, instance}
    else
      _ -> {:error, :unavailable}
    end
  end

  def api_clone_url(_url), do: {:error, :unavailable}

  defp recorded_api_default_branch(account_id, instance, scope) do
    Repo.one(
      from(v in Volume,
        where:
          v.account_id == ^account_id and v.provider == "api" and v.provider_instance == ^instance and
            v.scope_id == ^scope and not is_nil(v.default_branch),
        order_by: [desc_nulls_last: v.last_used_at],
        limit: 1,
        select: v.default_branch
      )
    )
  end

  @doc """
  Resolves and stores a GitLab job's cache volume identity right after the job
  is acquired (`Workers.CaptureGitLabIdentityWorker`), while its job token is
  fresh, so allocation does not call GitLab. A failed lookup stores nothing and
  allocation resolves it live instead.
  """
  def capture_gitlab(%GitLab.Job{} = assigned) do
    case live_gitlab_identity(assigned) do
      {:ok, identity} ->
        stored = Map.new(identity, fn {key, value} -> {Atom.to_string(key), value} end)
        GitLab.store_cache_volume_identity(assigned, stored)

      _ ->
        :ok
    end
  end

  defp live_gitlab_identity(%GitLab.Job{} = assigned) do
    with {:ok, payload} <- decode_assignment(assigned.payload),
         {:ok, remote} <- GitLabClient.get_running_job(assigned.url, payload["token"]),
         {:ok, identity} <- gitlab_identity(assigned, payload, remote),
         {:ok, branches} <-
           GitLabClient.cache_branches(assigned.url, payload["token"], identity.repository_id, remote["ref"]) do
      writer_branch = gitlab_writer_branch(remote) || gitlab_merge_request_writer_branch(assigned, identity, remote)
      {:ok, Map.merge(identity, %{trusted: gitlab_writer?(remote, branches), writer_branch: writer_branch})}
    else
      _ -> {:error, :unavailable}
    end
  end

  defp stored_gitlab_identity(
         %{
           "provider" => "gitlab",
           "provider_instance" => instance,
           "scope_id" => scope,
           "repository_id" => repository_id,
           "trusted" => trusted
         } = identity
       )
       when is_binary(instance) and is_binary(scope) and is_integer(repository_id) and is_boolean(trusted) do
    writer_branch = identity["writer_branch"]

    {:ok,
     %{
       provider: "gitlab",
       provider_instance: instance,
       scope_id: scope,
       repository_id: repository_id,
       trusted: trusted,
       writer_branch: if(is_binary(writer_branch) and writer_branch != "", do: writer_branch)
     }}
  end

  defp stored_gitlab_identity(_identity), do: {:error, :unavailable}

  # The claims of the GitHub OIDC token that bound the job's session
  # (`Tuist.Runners.ExecutionTokens`), when that token named this job and the
  # account still has the flag that lets tokens bind.
  defp execution_identity(job) do
    if FeatureFlags.runner_oidc_execution_enabled?(%Account{id: job.account_id}) do
      stored_execution_identity(job)
    end
  end

  defp stored_execution_identity(job) do
    Repo.one(
      from(s in RunnerSession,
        where:
          s.account_id == ^job.account_id and s.executed_workflow_job_id == ^job.workflow_job_id and
            not is_nil(s.execution_identity),
        order_by: [desc: s.started_at],
        limit: 1,
        select: s.execution_identity
      )
    )
  end

  # Push, schedule, workflow_dispatch and merge_group runs are runs of the
  # repository itself, so the token's claims settle their identity; only the
  # default branch, which no claim carries, comes from GitHub. Only a branch ref
  # can be the default branch: a tag of the same name matches writer patterns but
  # never saves as the default branch, and a merge queue's
  # `gh-readonly-queue/...` ref never matches it. A pull request still needs the run to
  # tell a fork from the repository itself; when GitHub cannot answer, the job
  # reads its repository's volumes and saves nothing.
  defp claimed_identity(job, claims) do
    with true <- claims["workflow_job_id"] == job.workflow_job_id,
         {:ok, repository_id} <- claimed_integer(claims["repository_id"]),
         true <- claims["repository"] == job.repository,
         true <- claimed_integer(claims["run_id"]) == {:ok, job.workflow_run_id},
         true <- claimed_integer(claims["run_attempt"]) == {:ok, job.run_attempt} do
      branch = claimed_branch(claims)

      if claims["event_name"] in ["push", "schedule", "workflow_dispatch", "merge_group"] and branch do
        case default_branch(job, repository_id) do
          {:ok, default} ->
            {:ok,
             %{
               repository_id: repository_id,
               trusted: claims["ref"] == "refs/heads/" <> default,
               same_repository: true,
               default_branch: default,
               writer_branch: branch
             }}

          :error ->
            github_api_identity(job, read_only(repository_id, true))
        end
      else
        github_api_identity(job, read_only(repository_id, false))
      end
    else
      _ -> github_api_identity(job)
    end
  end

  # The answer holds for a queue ref's lifetime: the ref names its pull request
  # and the entry before it, and a pull request never changes its head repository.
  # Other providers build queue refs too, but don't say whose pull request it is.
  defp same_repository_queue(%{provider: "github"} = job, repository_id, branch) do
    KeyValueStore.get_or_update(
      ["runners", "github_merge_queue_same_repository", job.account_id, repository_id, branch],
      [ttl: @merge_queue_ttl, cache_errors: false],
      fn ->
        with {:ok, installation} <- VCS.get_github_app_installation_for_account(job.account_id),
             github = %{repository_full_handle: job.repository, installation: installation},
             {:ok, pull_requests} <- queued_pull_requests(github, branch) do
          same_repository_pull_requests(github, repository_id, pull_requests)
        else
          _ -> {:error, :unavailable}
        end
      end
    )
  end

  defp same_repository_queue(_job, _repository_id, _branch), do: {:error, :unavailable}

  # The pull requests a queue ref adds to its base branch. The ref
  # (`gh-readonly-queue/<base>/pr-<number>-<parent>`) names one and the commit it
  # builds on, which is the head of the entry before it until that entry merges.
  defp queued_pull_requests(github, branch) do
    with :error <- pull_requests_on_base(github, queue_entries(branch, %{}, [])),
         {:ok, heads} <- queue_heads(github, branch) do
      pull_requests_on_base(github, queue_entries(branch, heads, []))
    end
  end

  defp pull_requests_on_base(github, {base, parent, pull_requests}) do
    # Unlike `URI.encode/1`, also escapes the `#` and `?` a branch name may hold.
    head = URI.encode(base, &(URI.char_unreserved?(&1) or &1 == ?/))

    case GitHubClient.compare_commits(Map.merge(github, %{base: parent, head: head})) do
      {:ok, %{"status" => status}} when status in ["ahead", "identical"] -> {:ok, pull_requests}
      _ -> :error
    end
  end

  defp pull_requests_on_base(_github, :error), do: :error

  defp queue_entries(branch, heads, pull_requests) when length(pull_requests) < @max_queue_entries do
    case Regex.run(~r/\Agh-readonly-queue\/(.+)\/pr-(\d+)-([0-9a-f]{40})\z/, branch) do
      [_, base, number, parent] ->
        pull_requests = [String.to_integer(number) | pull_requests]

        case heads do
          %{^parent => previous} -> queue_entries(previous, heads, pull_requests)
          _ -> {base, parent, pull_requests}
        end

      nil ->
        :error
    end
  end

  defp queue_entries(_branch, _heads, _pull_requests), do: :error

  defp queue_heads(github, branch) do
    with {base, _parent, _pull_requests} <- queue_entries(branch, %{}, []),
         {:ok, refs} when is_list(refs) <-
           GitHubClient.list_matching_refs(Map.put(github, :prefix, "heads/gh-readonly-queue/#{base}/")) do
      {:ok, for(%{"ref" => "refs/heads/" <> ref, "object" => %{"sha" => sha}} <- refs, into: %{}, do: {sha, ref})}
    else
      _ -> :error
    end
  end

  defp same_repository_pull_requests(github, repository_id, pull_requests) do
    Enum.reduce_while(pull_requests, {:ok, true}, fn number, same ->
      case GitHubClient.get_pull_request(Map.put(github, :pr_number, number)) do
        {:ok, %{"head" => %{"repo" => %{"id" => ^repository_id}}}} -> {:cont, same}
        {:ok, %{"head" => _}} -> {:halt, {:ok, false}}
        _ -> {:halt, {:error, :unavailable}}
      end
    end)
  end

  defp read_only(repository_id, same_repository),
    do: {:ok, %{repository_id: repository_id, trusted: false, same_repository: same_repository, writer_branch: nil}}

  defp claimed_integer(value) when is_integer(value) and value > 0, do: {:ok, value}

  defp claimed_integer(value) when is_binary(value) do
    case Integer.parse(value) do
      {integer, ""} when integer > 0 -> {:ok, integer}
      _ -> :error
    end
  end

  defp claimed_integer(_value), do: :error

  defp claimed_branch(%{"ref" => "refs/heads/" <> branch}) when branch != "", do: branch
  defp claimed_branch(%{"ref" => "refs/tags/" <> tag}) when tag != "", do: tag
  defp claimed_branch(_claims), do: nil

  # GitHub's answer, cached for five minutes; when GitHub cannot answer, the default
  # branch the repository's volumes last recorded.
  defp default_branch(job, repository_id) do
    fetched =
      KeyValueStore.get_or_update(
        ["runners", "github_default_branch", job.account_id, repository_id],
        [ttl: @default_branch_ttl, cache_errors: false],
        fn ->
          with {:ok, installation} <- VCS.get_github_app_installation_for_account(job.account_id),
               {:ok, %{"id" => ^repository_id, "default_branch" => default}} when is_binary(default) <-
                 GitHubClient.get_repository(installation, job.repository) do
            {:ok, default}
          else
            _ -> {:error, :unavailable}
          end
        end
      )

    case fetched do
      {:ok, default} -> {:ok, default}
      _ -> recorded_default_branch(job.account_id, repository_id)
    end
  end

  defp recorded_default_branch(account_id, repository_id) do
    from(v in Volume,
      where:
        v.account_id == ^account_id and v.provider == "github" and v.repository_id == ^repository_id and
          not is_nil(v.default_branch),
      order_by: [desc: v.updated_at],
      limit: 1,
      select: v.default_branch
    )
    |> Repo.one()
    |> case do
      default when is_binary(default) -> {:ok, default}
      nil -> :error
    end
  end

  # The run and repository read through the installation; `fallback` is the
  # identity to use when GitHub cannot answer.
  defp github_api_identity(job, fallback \\ {:error, :unavailable}) do
    with {:ok, run} <- github_run(job),
         {:ok, identity} <- github_identity(job, run) do
      {:ok, identity}
    else
      _ -> fallback
    end
  end

  # The job's workflow run as the App's `workflow_run` webhook reported it, else
  # as GitHub's API reports it, with its full repository.
  def github_run(job) do
    case WorkflowRuns.get(job.account_id, job.workflow_run_id, job.run_attempt) do
      %{} = run -> {:ok, run}
      nil -> api_github_run(job)
    end
  end

  defp api_github_run(job) do
    with {:ok, installation} <- VCS.get_github_app_installation_for_account(job.account_id),
         {:ok, run} <-
           GitHubClient.get_workflow_run(%{
             repository_full_handle: job.repository,
             installation: installation,
             run_id: job.workflow_run_id
           }),
         {:ok, repository} <- GitHubClient.get_repository(installation, job.repository),
         true <- repository["id"] == get_in(run, ["repository", "id"]) do
      {:ok, Map.put(run, "repository", repository)}
    else
      _ -> {:error, :unavailable}
    end
  end

  def storage_scope(identity) do
    Map.merge(
      %{provider: "github", provider_instance: "github.com", scope_id: to_string(identity.repository_id)},
      identity
    )
  end

  defp decode_assignment(encoded) when is_binary(encoded) do
    case JSON.decode(encoded) do
      {:ok, %{"token" => token} = payload} when is_binary(token) and token != "" -> {:ok, payload}
      _ -> {:error, :unavailable}
    end
  end

  defp decode_assignment(_), do: {:error, :unavailable}

  def github_identity(job, run) do
    with %{"id" => id, "full_name" => repository, "default_branch" => default} <- run["repository"],
         true <- is_integer(id) and id > 0,
         true <- repository == job.repository and run["id"] == job.workflow_run_id,
         true <- run["run_attempt"] == job.run_attempt,
         branch when is_binary(branch) and branch != "" <- run["head_branch"],
         event when is_binary(event) <- run["event"] do
      same_repository = get_in(run, ["head_repository", "id"]) == id
      trusted = same_repository and branch == default and event in ["push", "schedule", "workflow_dispatch"]

      {:ok,
       %{
         repository_id: id,
         trusted: trusted,
         same_repository: same_repository,
         default_branch: default,
         writer_branch: github_writer_branch(run, id, same_repository)
       }}
    else
      _ -> {:error, :unavailable}
    end
  end

  # The branch a runner profile's writer patterns are matched against. Use
  # provider-fetched repository IDs and PR head metadata: a workflow cannot grant
  # itself publication by supplying a branch name or commit input. Forks,
  # pull_request_target and other events never qualify. On push and dispatch
  # runs head_branch can also be a tag name, as for the default-branch check.
  # A merge_group run's branch is its queue ref (`gh-readonly-queue/<base>/pr-...`).
  # The run names the repository as its own head even when it builds a fork's pull
  # request, so `resolve/1` checks the queue before the branch counts. It is never
  # `trusted`, so it never publishes the Docker volume or moves a checkout master.
  defp github_writer_branch(run, repository_id, true) do
    branch = run["head_branch"]

    case run["event"] do
      "pull_request" ->
        case run["pull_requests"] do
          [%{"head" => %{"repo" => %{"id" => ^repository_id}, "ref" => ^branch}} | _] -> branch
          _ -> nil
        end

      event when event in ["push", "schedule", "workflow_dispatch", "merge_group"] ->
        branch

      _ ->
        nil
    end
  end

  defp github_writer_branch(_, _, _), do: nil

  def buildkite_identity(assigned, %{"id" => id, "env" => env}) when is_map(env) do
    with true <- id == assigned.job_uuid,
         true <- env["BUILDKITE_JOB_ID"] == id,
         true <- env["BUILDKITE_BUILD_ID"] == assigned.build_uuid,
         true <- env["BUILDKITE_BUILD_NUMBER"] == to_string(assigned.build_number),
         true <- env["BUILDKITE_ORGANIZATION_SLUG"] == assigned.organization_slug,
         true <- env["BUILDKITE_PIPELINE_SLUG"] == assigned.pipeline_slug,
         {:ok, org} <- Ecto.UUID.cast(env["BUILDKITE_ORGANIZATION_ID"]),
         {:ok, pipeline} <- Ecto.UUID.cast(env["BUILDKITE_PIPELINE_ID"]),
         repository when is_binary(repository) and repository != "" <- env["BUILDKITE_REPO"] do
      # Use only the server-fetched protected fields, never the plugin's environment.
      repository_hash = :sha256 |> :crypto.hash(repository) |> Base.encode16(case: :lower)
      writer_branch = buildkite_writer_branch(env, repository)

      {:ok,
       %{
         provider: "buildkite",
         provider_instance: org,
         scope_id: pipeline <> ":" <> repository_hash,
         repository_id: nil,
         trusted: buildkite_writer?(env),
         writer_branch: writer_branch,
         read_only_reason: if(is_nil(writer_branch), do: buildkite_read_only_reason(env))
       }}
    else
      _ -> {:error, :unavailable}
    end
  end

  def buildkite_identity(_, _), do: {:error, :unavailable}

  defp buildkite_writer?(env) do
    default = env["BUILDKITE_PIPELINE_DEFAULT_BRANCH"]

    is_binary(default) and default != "" and env["BUILDKITE_BRANCH"] == default and
      env["BUILDKITE_PULL_REQUEST"] == "false" and env["BUILDKITE_TAG"] in [nil, ""] and
      env["BUILDKITE_SOURCE"] in ["webhook", "schedule"]
  end

  # The branch a runner profile's writer patterns are matched against. Webhook
  # and schedule builds of the pipeline's repository qualify, including pull
  # requests whose head is that repository. Fork pull requests, tags, and API or
  # manually triggered builds, which can build any commit, never do.
  defp buildkite_writer_branch(env, repository) do
    branch = env["BUILDKITE_BRANCH"]

    with true <- is_binary(branch) and branch != "",
         true <- env["BUILDKITE_TAG"] in [nil, ""],
         true <- env["BUILDKITE_SOURCE"] in ["webhook", "schedule"],
         true <- buildkite_same_repository_build?(env, repository) do
      branch
    else
      _ -> nil
    end
  end

  defp buildkite_same_repository_build?(%{"BUILDKITE_PULL_REQUEST" => "false"}, _repository), do: true

  defp buildkite_same_repository_build?(%{"BUILDKITE_PULL_REQUEST_REPO" => pull_request_repository}, repository)
       when is_binary(pull_request_repository) and pull_request_repository != "",
       do: Buildkite.same_repository?(pull_request_repository, repository)

  defp buildkite_same_repository_build?(_env, _repository), do: false

  # Why a build has no writer branch, as one of a fixed set of codes, so the job
  # log can say why it won't save. Never the environment's own value.
  defp buildkite_read_only_reason(env) do
    cond do
      env["BUILDKITE_TAG"] not in [nil, ""] -> "tag"
      env["BUILDKITE_SOURCE"] not in ["webhook", "schedule"] -> buildkite_source_reason(env["BUILDKITE_SOURCE"])
      env["BUILDKITE_BRANCH"] in [nil, ""] -> "no_branch"
      true -> "fork_pull_request"
    end
  end

  defp buildkite_source_reason("trigger_job"), do: "trigger_job_build"
  defp buildkite_source_reason("api"), do: "api_build"
  defp buildkite_source_reason("ui"), do: "ui_build"
  defp buildkite_source_reason(_source), do: "unknown_build_source"

  @buildkite_read_only_reasons ~w(tag trigger_job_build api_build ui_build unknown_build_source no_branch fork_pull_request)

  defp buildkite_stored_read_only_reason(reason) when reason in @buildkite_read_only_reasons, do: reason
  defp buildkite_stored_read_only_reason(_), do: nil

  defp stored_writer_branch(branch) when is_binary(branch) and branch != "", do: branch
  defp stored_writer_branch(_), do: nil

  defp capture_bitrise(build, connection) do
    with {:ok, remote} <- BitriseClient.get_build(connection, build.app_slug, build.build_slug),
         {:ok, identity} <- bitrise_identity(build, remote) do
      Bitrise.store_cache_volume_identity(build, Map.new(identity, fn {key, value} -> {Atom.to_string(key), value} end))
      {:ok, identity}
    else
      _ -> {:error, :unavailable}
    end
  end

  @doc """
  The cache-volume identity of a running Bitrise build, from the build as
  Bitrise's API returns it (`Bitrise.Client.get_build/3`). Scoped by the
  build's app. Only branch builds have a writer branch: tag and pull request
  builds read. Bitrise reports no default branch, so no build is `trusted`;
  a runner profile that saves only from the default branch saves Bitrise
  builds only for the branches it lists.
  """
  def bitrise_identity(%Bitrise.Build{} = build, remote) when is_map(remote) do
    with true <- remote[:build_slug] == build.build_slug and remote[:app_slug] == build.app_slug,
         true <- remote[:stack_identifier] == build.stack_identifier,
         0 <- remote[:status],
         %DateTime{} <- remote[:started_on_worker_at] do
      reason = bitrise_read_only_reason(remote)

      {:ok,
       %{
         provider: "bitrise",
         provider_instance: "bitrise.io",
         scope_id: build.app_slug,
         repository_id: nil,
         trusted: false,
         writer_branch: if(is_nil(reason), do: remote[:branch]),
         read_only_reason: reason
       }}
    else
      _ -> {:error, :unavailable}
    end
  end

  def bitrise_identity(_, _), do: {:error, :unavailable}

  # Anything but an absent tag and pull request reads, so an unexpected value
  # never grants saving.
  defp bitrise_read_only_reason(remote) do
    cond do
      remote[:tag] not in [nil, ""] -> "tag"
      remote[:pull_request_id] not in [nil, 0] -> "pull_request"
      not is_binary(remote[:branch]) or remote[:branch] == "" -> "no_branch"
      true -> nil
    end
  end

  defp stored_bitrise_identity(
         %{"provider" => "bitrise", "provider_instance" => "bitrise.io", "scope_id" => scope} = identity
       )
       when is_binary(scope) and scope != "" do
    {:ok,
     %{
       provider: "bitrise",
       provider_instance: "bitrise.io",
       scope_id: scope,
       repository_id: nil,
       trusted: false,
       writer_branch: stored_writer_branch(identity["writer_branch"]),
       read_only_reason:
         if(identity["read_only_reason"] in ~w(tag pull_request no_branch), do: identity["read_only_reason"])
     }}
  end

  defp stored_bitrise_identity(_identity), do: {:error, :unavailable}

  def gitlab_identity(assigned, payload, remote) when is_map(payload) and is_map(remote) do
    project_id = get_in(payload, ["job_info", "project_id"])
    sha = get_in(payload, ["git_info", "sha"])

    with true <- is_integer(project_id) and project_id > 0,
         true <- payload["id"] == assigned.job_id and remote["id"] == assigned.job_id,
         %{"project_id" => ^project_id} <- remote["pipeline"],
         true <- remote["status"] == "running",
         true <- is_binary(sha) and sha != "" and get_in(remote, ["commit", "id"]) == sha,
         ref when is_binary(ref) and ref != "" <- remote["ref"] do
      {:ok,
       %{
         provider: "gitlab",
         provider_instance: GitLabCache.instance_id(assigned.url),
         scope_id: to_string(project_id),
         repository_id: project_id,
         trusted: false
       }}
    else
      _ -> {:error, :unavailable}
    end
  end

  def gitlab_identity(_, _, _), do: {:error, :unavailable}

  def gitlab_writer?(remote, branches) when is_list(branches) do
    remote["tag"] == false and gitlab_pipeline_source(remote) in ["push", "schedule", "web"] and
      Enum.any?(branches, fn
        %{"name" => name, "default" => true} -> name == remote["ref"]
        _ -> false
      end)
  end

  def gitlab_writer?(_, _), do: false

  # The branch a runner profile's writer patterns are matched against. Only
  # branch pipelines of the project qualify: creating one takes push access or a
  # project member. Merge request pipelines never do, because the job token
  # can't tell whether a merge request comes from a fork.
  def gitlab_writer_branch(%{"tag" => false, "ref" => ref} = remote) when is_binary(ref) and ref != "" do
    if gitlab_pipeline_source(remote) in ["push", "schedule", "web"], do: ref
  end

  def gitlab_writer_branch(_), do: nil

  # A merge request pipeline saves under its source branch when the connection's
  # API token shows the merge request comes from the project itself. GitLab sets
  # the ref, so the merge request number can't be supplied by the pipeline. A
  # merge train pipeline also builds the merge requests ahead of its own, so they
  # must come from the project too. A missing token or a failed lookup leaves the
  # job read-only.
  defp gitlab_merge_request_writer_branch(assigned, identity, remote) do
    with %GitLab.Connection{account_id: account_id, url: url, api_token: api_token} <-
           assigned.connection_id && GitLab.get_connection(assigned.connection_id),
         true <- account_id == assigned.account_id and url == assigned.url and is_binary(api_token) and api_token != "",
         {:ok, iid} <- gitlab_merge_request_iid(remote),
         {:ok, merge_request} <- GitLabClient.get_merge_request(url, api_token, identity.repository_id, iid),
         branch when is_binary(branch) <- gitlab_merge_request_source_branch(merge_request, identity.repository_id, iid),
         true <-
           not String.ends_with?(remote["ref"], "/train") or
             same_project_train?({url, api_token, identity.repository_id}, merge_request["target_branch"], remote) do
      branch
    else
      _ -> nil
    end
  end

  # Each entry of a train is a commit on top of the entry before it, with a train
  # pipeline of its own that names its merge request. The commits are read rather
  # than GitLab's list of the train, which drops a removed merge request while
  # pipelines that build it still run. A commit without a train pipeline, such as
  # one of several a fast-forward train rebased, can't be told apart from a fork's.
  defp same_project_train?({url, api_token, project_id} = project, target_branch, %{"commit" => %{"id" => sha}})
       when is_binary(target_branch) do
    case GitLabClient.list_commits_ahead(url, api_token, project_id, target_branch, sha, @max_queue_entries + 1) do
      {:ok, commits} when is_list(commits) and length(commits) <= @max_queue_entries ->
        Enum.all?(commits, fn %{"id" => id} -> id == sha or same_project_train_entry?(project, id) end)

      _ ->
        false
    end
  end

  defp same_project_train?(_project, _target_branch, _remote), do: false

  defp same_project_train_entry?({url, api_token, project_id}, sha) do
    with {:ok, pipelines} when is_list(pipelines) <-
           GitLabClient.list_merge_request_pipelines(url, api_token, project_id, sha),
         [_ | _] = iids <-
           for(
             %{"ref" => ref} <- pipelines,
             [_, iid] <- [Regex.run(~r/\Arefs\/merge-requests\/([1-9][0-9]{0,9})\/train\z/, ref)],
             uniq: true,
             do: iid
           ) do
      Enum.all?(iids, fn iid ->
        iid = String.to_integer(iid)

        case GitLabClient.get_merge_request(url, api_token, project_id, iid) do
          {:ok, merge_request} -> is_binary(gitlab_merge_request_source_branch(merge_request, project_id, iid))
          _ -> false
        end
      end)
    else
      _ -> false
    end
  end

  def gitlab_merge_request_iid(%{"tag" => false, "ref" => ref} = remote) when is_binary(ref) do
    with "merge_request_event" <- gitlab_pipeline_source(remote),
         [_, iid] <- Regex.run(~r/\Arefs\/merge-requests\/([1-9][0-9]{0,9})\/(?:head|merge|train)\z/, ref) do
      {:ok, String.to_integer(iid)}
    else
      _ -> :error
    end
  end

  def gitlab_merge_request_iid(_), do: :error

  def gitlab_merge_request_source_branch(
        %{"iid" => iid, "project_id" => project_id, "source_project_id" => project_id, "source_branch" => branch},
        project_id,
        iid
      )
      when is_binary(branch) and branch != "", do: branch

  def gitlab_merge_request_source_branch(_, _, _), do: nil

  defp gitlab_pipeline_source(%{"pipeline" => %{"source" => source}}), do: source
  defp gitlab_pipeline_source(remote), do: remote["source"]
end
