defmodule Tuist.Runners.CacheVolumes do
  @moduledoc """
  Account-owned snapshot volumes and their job history. Only the trusted storage
  agent calls allocate/report. Workflow identity comes from the proven execution
  binding, never from workflow-supplied repository or branch names.

  Deletion advances a generation under the same row lock as publication. Existing
  clones remain usable, but cannot resurrect the deleted generation. Physical
  reclamation is acknowledged separately from logical invalidation.
  """
  import Ecto.Query

  alias Tuist.Accounts.Account
  alias Tuist.Environment
  alias Tuist.FeatureFlags
  alias Tuist.GitHub.Client, as: GitHubClient
  alias Tuist.Images.Image
  alias Tuist.Repo
  alias Tuist.Runners
  alias Tuist.Runners.CacheGrant
  alias Tuist.Runners.CacheVolumes.Identity
  alias Tuist.Runners.CacheVolumes.Measurement
  alias Tuist.Runners.CacheVolumes.SavedSize
  alias Tuist.Runners.CacheVolumes.Usage
  alias Tuist.Runners.CacheVolumes.Volume
  alias Tuist.Runners.JobCompletion
  alias Tuist.Runners.Profile
  alias Tuist.Runners.Profiles
  alias Tuist.Runners.RunnerSession
  alias Tuist.Runners.Sites
  alias Tuist.Runners.VolumeHeads
  alias Tuist.Runners.VolumePlacement
  alias Tuist.Runners.Workers.ExecutionLookupWorker
  alias Tuist.Runners.WorkflowJob
  alias Tuist.VCS

  @retention_seconds 7 * 24 * 60 * 60
  @unreported_retirement_seconds 24 * 60 * 60
  @checkout_key "checkout"
  @docker_key "docker"
  @buildkit_key "buildkit"
  @reserved_keys [@checkout_key, @docker_key, @buildkit_key]
  @max_volume_paths 16
  @max_volume_path_bytes 256
  @history_retention_days 90
  # A host uploads a master as one PUT (`upload`) or in parts (`upload` with
  # `multipart`, `upload_parts`, `complete`), then fast-forwards the HEAD to it.
  @publication_operations ["upload", "upload_parts", "complete", "publish"]
  @max_parts 10_000
  @max_part_links 64
  @prefetch_history_days 7
  @prewarm_runs 2
  @prewarm_idle_seconds 4 * 60 * 60
  @prewarm_limit 32
  @recent_use_seconds 24 * 60 * 60
  # An account with no job on the fleet for this long keeps its repositories on
  # VolumePlacement's minimum of Nodes, so the copies it left on the others give
  # way to accounts that run. Longer than a weekend, so an account's Monday
  # starts on as many holders as its Friday ended on.
  @idle_account_seconds 4 * 24 * 60 * 60
  # A Node's recent list covers every repository placed on it, and one
  # repository's jobs can attach 14 volumes. With 8, the rack's 23 Nodes, each
  # holding 23 to 46 recent volumes, listed none of one account's on any of
  # its holders (2026-12-02). Hosts skip a HEAD whose lineage they hold and
  # make room only from lineages left off their list, so a longer list costs one
  # download per new lineage per Node.
  @recent_limit 64
  # A Linux host's custom volume lists add up to at most this many bytes of
  # saved heads. Its 350 GB cache keeps 60 GB free for spare downloads, and on
  # 2026-12-11 checkout copies, Docker caches and running jobs held about 150 GB
  # of the rest. Lists of 204 GB, with 61 of 65 lineages placed on all 18 hosts,
  # left every host about 60 GB free and refused about 4,000 spare downloads a
  # day. A host evicts what its list leaves out to make room for what it lists.
  @linux_listed_bytes 140_000_000_000
  @checkout_limit 16
  @checkout_reserved_bytes 8_000_000_000
  @docker_growth_reserved_bytes 20_000_000_000
  @unmeasured_reserved_bytes 5_000_000_000
  @growth_reserved_bytes 2_000_000_000

  # A saved snapshot at or above @full_percent of its capacity, which a clone filled
  # to @out_of_space_percent, is not cloned again: the next use starts a fresh lineage.
  @full_percent 80
  @out_of_space_percent 99

  # A use that started empty although its volume has a saved head replaces that
  # head only when it used at least twice the head's bytes and this much more.
  @cold_publish_margin_bytes 1_000_000_000

  @volume_bytes 20_000_000_000
  # The capacity Tuist's managed volumes start at when no size is requested.
  @managed_volume_bytes %{
    "tuist-xcode" => 30_000_000_000,
    "tuist-module" => 20_000_000_000,
    # The room a job had on the ephemeral Docker data root a docker volume replaces.
    "docker" => 100_000_000_000,
    # Within the 32 GiB of ephemeral storage the Dockerfile build Job has.
    "buildkit" => 30_000_000_000
  }
  # The largest volume a host that does not advertise its maximum accepts.
  @legacy_max_volume_bytes 32_000_000_000

  def allocate(
        %{
          "pod_name" => pod,
          "pod_uid" => uid,
          "node_name" => node,
          "key" => key,
          "architecture" => arch,
          "uid" => user_id
        } = params
      ) do
    with true <- valid_key?(key) and key not in @reserved_keys,
         true <- arch in ["amd64", "arm64"],
         true <- is_integer(user_id) and user_id >= 0 and user_id <= 2_147_483_647,
         true <- is_binary(uid) and Regex.match?(~r/^[a-zA-Z0-9-]{1,128}$/, uid),
         {:ok, job, platform} <- executing_job(pod, node),
         {:ok, format} <- custom_volume_format(params, platform),
         {:ok, identity} <- Identity.resolve(job) do
      allocate_for_job(job, identity, %{
        format: format,
        pod_name: pod,
        pod_uid: uid,
        node_name: node,
        key: key,
        architecture: arch,
        platform: to_string(platform),
        uid: user_id,
        requested_volume_bytes: params["requested_volume_bytes"],
        max_volume_bytes: params["max_volume_bytes"]
      })
    else
      {:error, :pending} ->
        {:error, :pending}

      _ ->
        {:error, :unavailable}
    end
  end

  def allocate(_), do: {:error, :unavailable}

  # A macOS 27 guest asks for an ASIF volume, which only a macOS host attaches.
  defp volume_format(nil, _platform), do: {:ok, "sparse"}
  defp volume_format("asif", platform) when platform in [:macos, "macos"], do: {:ok, "asif"}
  defp volume_format(_format, _platform), do: {:error, :unavailable}

  # A Linux custom volume's guest chooses whether its VM loop-mounts the image
  # (writing it at the block level) or the host kernel mounts it. A use the host
  # mounts gets a `host` lineage of its own, so the host kernel never mounts an
  # image a guest wrote. Existing `sparse` rows stay the guest-mounted lineage,
  # since guest-mounted uses already published into them.
  defp custom_volume_format(%{"mount" => "host"}, platform) when platform in [:linux, "linux"], do: {:ok, "host"}
  defp custom_volume_format(params, platform), do: volume_format(params["format"], platform)

  def valid_key?(key), do: is_binary(key) and Regex.match?(~r/^[a-zA-Z0-9][a-zA-Z0-9_.\/-]{0,199}$/, key)

  @doc "The reserved name of a repository's checkout volume, which no job can request."
  def checkout_key, do: @checkout_key

  @doc """
  Allocates the checkout volume of the repository the pod is running a job for:
  a GitHub job's github.com repository, or an API job's `repository_url`. The host builds its master from what jobs export and verifies it, so a
  job's own branch never publishes; the host publishes the master instead. Besides
  the identity and the volume's HEAD, the result carries the clone URL, the
  default branch, the job's commit, whether the job ran on the default branch,
  and whether its commit may start a master while the volume has no HEAD.
  """
  def allocate_checkout(
        %{"pod_name" => pod, "pod_uid" => uid, "node_name" => node, "architecture" => arch, "uid" => user_id} = params
      ) do
    with true <- arch in ["amd64", "arm64"],
         true <- is_integer(user_id) and user_id >= 0 and user_id <= 2_147_483_647,
         true <- is_binary(uid) and Regex.match?(~r/^[a-zA-Z0-9-]{1,128}$/, uid),
         {:ok, %WorkflowJob{provider: provider} = job, platform} when provider in ["github", "api"] <-
           executing_job(pod, node),
         # A macOS 27 guest's checkout is an ASIF master's clone, on a lineage of
         # its own: a Tahoe guest loses writes to an ASIF image on its share.
         {:ok, format} <- volume_format(params["format"], platform),
         profile = Profiles.get_for_dispatch_label(job.account_id, job.requested_dispatch_label),
         true <- cached_checkouts?(profile),
         true <- github_dot_com?(job),
         {:ok, identity} <- Identity.resolve_checkout(job),
         # A checkout builds from the default branch; an identity GitHub could
         # not complete has none.
         true <- is_binary(Map.get(identity, :default_branch)),
         {:ok, allocation} <-
           allocate_for_job(job, identity, %{
             pod_name: pod,
             pod_uid: uid,
             node_name: node,
             key: @checkout_key,
             format: format,
             architecture: arch,
             platform: to_string(platform),
             uid: user_id
           }) do
      usage = Repo.get!(Usage, allocation.id)

      {:ok,
       Map.merge(allocation, %{
         generation: usage.generation,
         repository: job.repository,
         clone_url: Map.get(identity, :clone_url, "https://github.com/" <> job.repository),
         default_branch: identity.default_branch,
         commit: job.head_sha,
         # A pull request from a branch or fork named like the default branch is not one.
         default_branch_job: identity.trusted,
         may_start_master: may_start_master?(identity, profile),
         volume_key: checkout_volume_key(usage.volume_id)
       })}
    else
      {:error, :pending} -> {:error, :pending}
      _ -> {:error, :unavailable}
    end
  end

  def allocate_checkout(_), do: {:error, :unavailable}

  # A GitHub job's checkout clones from github.com; an API job names its own
  # repository URL (`Identity.resolve_checkout/1`).
  defp github_dot_com?(%WorkflowJob{provider: "github", account_id: account_id}) do
    case VCS.get_github_app_installation_for_account(account_id) do
      {:ok, installation} -> VCS.installation_api_url(installation) == "https://api.github.com"
      _ -> false
    end
  end

  defp github_dot_com?(%WorkflowJob{}), do: true

  @doc """
  The cache-signing grant (`Tuist.Runners.CacheGrant`) for the GitHub job a
  Linux runner Pod actually executes. GitHub hands a JIT runner any queued job
  its labels match, not the one dispatch claimed it for, so the grant follows
  the session's executed binding: a job of the repository itself gets one, a
  fork's pull request, or a merge queue that may hold one, gets
  `{:error, :untrusted}`.
  """
  def cache_grant(%{"pod_name" => pod, "node_name" => node}) do
    with {:ok, %WorkflowJob{provider: "github"} = job, :linux} <- executing_job(pod, node),
         :ok <- grant_trust(job),
         grant when is_binary(grant) <-
           CacheGrant.mint(job.account_id, site: Sites.shard_storage_site(node), platform: :linux) do
      {:ok, grant}
    else
      {:error, reason} when reason in [:pending, :untrusted] -> {:error, reason}
      _ -> {:error, :unavailable}
    end
  end

  def cache_grant(_), do: {:error, :unavailable}

  defp grant_trust(job) do
    with {:ok, %{same_repository: true}} <- Identity.resolve(job),
         :ok <- Identity.verify_merge_queue(job) do
      :ok
    else
      {:error, :unavailable} ->
        CacheGrant.log_refusal(job, :run_unavailable)
        {:error, :unavailable}

      {:error, reason} ->
        CacheGrant.log_refusal(job, reason)
        {:error, :untrusted}

      {:ok, %{}} ->
        CacheGrant.log_refusal(job, :not_same_repository)
        {:error, :untrusted}
    end
  end

  @doc """
  Allocates, for one worker start of a sandbox session (a Claude Code session),
  the checkout volume of the GitHub repository `repository` (`owner/name`) it
  works on: the volume the repository's CI jobs on that platform use, so the
  session starts from the same host-built master. The account's github.com
  installation must read the repository. A session has no CI job, so the commit
  is the default branch's head as GitHub reports it now, never anything the
  guest says, and the use is a default-branch job's: the host moves or starts
  the master only when an export names that commit, and any other export, such
  as the session's own branch, only adds objects. `use_key` (the worker's work
  id) makes a retried start reuse its use.
  """
  def allocate_sandbox_checkout(
        %{account_id: account_id, node_name: node, platform: sandbox_platform},
        repository,
        use_key
      )
      when sandbox_platform in [:darwin, :linux] and is_binary(node) and is_binary(use_key) do
    {platform, arch} = if sandbox_platform == :darwin, do: {:macos, "arm64"}, else: {:linux, "amd64"}

    with true <- Environment.runner_cache_volumes_enabled?(platform),
         {:ok, installation, %{"id" => repository_id, "full_name" => full_name, "default_branch" => default}} <-
           github_repository(account_id, repository),
         {:ok, %{"commit" => %{"sha" => commit}}} when is_binary(commit) <-
           GitHubClient.get_branch(installation, full_name, default),
         session = %{account_id: account_id, workflow_job_id: nil, workflow_run_id: nil, repository: full_name},
         identity = %{
           repository_id: repository_id,
           trusted: true,
           same_repository: true,
           default_branch: default,
           writer_branch: default
         },
         {:ok, allocation} <-
           allocate_for_job(session, identity, %{
             pod_name: "sandbox-" <> use_key,
             pod_uid: use_key,
             node_name: node,
             key: @checkout_key,
             architecture: arch,
             platform: to_string(platform),
             uid: sandbox_checkout_uid(account_id, repository_id, platform, arch)
           }) do
      usage = Repo.get!(Usage, allocation.id)

      {:ok,
       Map.merge(allocation, %{
         generation: usage.generation,
         repository: full_name,
         clone_url: "https://github.com/" <> full_name,
         default_branch: default,
         commit: commit,
         default_branch_job: true,
         may_start_master: false,
         volume_key: checkout_volume_key(usage.volume_id)
       })}
    else
      _ -> {:error, :unavailable}
    end
  end

  # A github.com repository (`owner/name`) the account's GitHub installation
  # reads, as GitHub names it now, with the installation.
  defp github_repository(account_id, repository) do
    with true <- is_binary(repository) and Regex.match?(~r/\A[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+\z/, repository),
         {:ok, installation} <- VCS.get_github_app_installation_for_account(account_id),
         true <- VCS.installation_api_url(installation) == "https://api.github.com",
         {:ok, %{"id" => id, "full_name" => full_name, "default_branch" => default} = github_repository}
         when is_integer(id) and is_binary(full_name) and is_binary(default) <-
           GitHubClient.get_repository(installation, repository) do
      {:ok, installation, github_repository}
    else
      _ -> {:error, :unavailable}
    end
  end

  @doc """
  The caches a new Linux sandbox of a session on the GitHub repository
  `repository` (`owner/name`) can start with, best first: the saved heads of
  the repository's Linux custom cache volumes, the same heads the repository's
  next CI job would mount. The sandbox gets the first one its node holds.
  Volumes whose paths a session binds into its checkout come first, then those
  with paths under home, then those whose paths are unknown; one with only
  absolute paths is never listed. Last use breaks ties.
  The account's github.com
  installation must read the repository, as for the session's checkout
  (`allocate_sandbox_checkout/3`). The checkout and Docker volumes are never
  listed: the session gets its checkout separately, and a Docker data root is
  only ever mounted by a privileged guest's own daemon.

  The sandbox receives a copy of the head (sandboxd's `cache_grant`), so
  nothing is allocated, published or recorded on the volume: its last use stays
  a CI signal. Each is `%{volume_id, scope, generation, base_generation,
  image_digest, content_digest}`.
  """
  def sandbox_caches(account_id, repository) when is_integer(account_id) do
    with true <- Environment.runner_cache_volumes_enabled?(:linux),
         {:ok, _installation, %{"id" => repository_id}} <- github_repository(account_id, repository) do
      volumes = sandbox_cache_volumes(account_id, repository_id)
      heads = VolumeHeads.get_heads(account_id, Enum.map(volumes, &storage_name/1))

      for volume <- volumes, %{generation: generation} = head when generation > 0 <- [heads[storage_name(volume)]] do
        %{
          volume_id: volume.id,
          scope: scope(volume),
          generation: volume.generation,
          base_generation: generation,
          image_digest: head.tree_digest,
          content_digest: head.content_digest
        }
      end
    else
      _ -> []
    end
  end

  def sandbox_caches(_account_id, _repository), do: []

  # A volume unused for the retention period is cleared by the next sweep, so
  # it is never offered. Volumes rank by what a session can bind from their
  # paths (`sandbox_paths_rank/1`), then by last use.
  defp sandbox_cache_volumes(account_id, repository_id) do
    active_since = DateTime.add(DateTime.utc_now(), -@retention_seconds)

    from(v in Volume,
      where:
        v.account_id == ^account_id and v.provider == "github" and v.provider_instance == "github.com" and
          v.scope_id == ^to_string(repository_id) and v.platform == "linux" and v.architecture == "amd64",
      where:
        v.key not in @reserved_keys and is_nil(v.deleted_at) and not is_nil(v.head_id) and
          v.last_used_at > ^active_since,
      order_by: [desc: v.last_used_at, asc: v.id],
      limit: 50
    )
    |> Repo.all()
    |> Enum.map(&{sandbox_paths_rank(&1.paths), &1})
    |> Enum.reject(fn {rank, _volume} -> is_nil(rank) end)
    |> Enum.sort_by(fn {rank, _volume} -> rank end)
    |> Enum.map(fn {_rank, volume} -> volume end)
  end

  # The sandbox binds relative spellings into the session's checkout, which is
  # the job's working directory, and `~/` spellings into the agent's home
  # (`guest.CheckoutCacheBinds` and `guest.CacheBinds` in
  # infra/sandbox-image). Absolute spellings name the runner's own layout, so a
  # volume with only those holds nothing a session can use and is never
  # offered. Unknown paths rank after known usable ones.
  defp sandbox_paths_rank(nil), do: 2

  defp sandbox_paths_rank(paths) do
    cond do
      Enum.any?(paths, &(not String.starts_with?(&1, ["/", "~"]))) -> 0
      Enum.any?(paths, &String.starts_with?(&1, "~/")) -> 1
      true -> nil
    end
  end

  # The volume's identity includes the user that owns the tree, so a session
  # takes the user of the repository's CI checkout volume on its platform, and
  # the runner image's user without one (`runner` on macOS, `user` in the Linux
  # sandbox template).
  defp sandbox_checkout_uid(account_id, repository_id, platform, arch) do
    Repo.one(
      from(v in Volume,
        where:
          v.account_id == ^account_id and v.provider == "github" and v.provider_instance == "github.com" and
            v.scope_id == ^to_string(repository_id) and v.key == @checkout_key and v.platform == ^to_string(platform) and
            v.architecture == ^arch and is_nil(v.deleted_at),
        order_by: [desc_nulls_last: v.last_used_at, desc: v.updated_at],
        limit: 1,
        select: v.uid
      )
    ) || runner_image_uid(platform)
  end

  defp runner_image_uid(:macos), do: 502
  defp runner_image_uid(:linux), do: 1000

  # A job follows its profile's setting; one on a legacy label has checkouts on.
  defp cached_checkouts?(%Profile{cached_checkouts: enabled}), do: enabled
  defp cached_checkouts?(nil), do: true

  @doc "The reserved name of a repository's Docker data root, which no job can request."
  def docker_key, do: @docker_key

  @doc "The keys whose storage is not billed: every reserved key."
  def unbilled_keys, do: @reserved_keys

  @doc "The days of saved-size history `prune_history/0` keeps, beyond one baseline per volume."
  def saved_size_retention_days, do: @history_retention_days

  @doc """
  Allocates the Docker data root of the GitHub repository a Linux pod is running a
  job for. The guest mounts it as dockerd's data root, so it holds every image the
  repository's jobs pulled: a fork's job never gets one, and a repository gets one
  only once a job was seen using Docker (`mark_docker_seen/1`), so jobs that never
  use Docker never restart their daemon. Only default-branch jobs (`trusted`) whose
  runner profile saves publish it; every other job reads it. Returns
  `{:error, :unseen}` for a repository not yet seen using Docker.
  """
  def allocate_docker(%{"pod_name" => pod, "pod_uid" => uid, "node_name" => node} = params) do
    with {:ok, job, attrs} <- docker_job(params, &executing_job/2),
         {:ok, identity} <- docker_identity(job) do
      if docker_seen?(job, identity, attrs) do
        allocate_for_job(
          job,
          identity,
          Map.merge(attrs, %{pod_name: pod, pod_uid: uid, node_name: node, max_volume_bytes: params["max_volume_bytes"]})
        )
      else
        {:error, :unseen}
      end
    else
      {:error, :pending} -> {:error, :pending}
      _ -> {:error, :unavailable}
    end
  end

  def allocate_docker(_), do: {:error, :unavailable}

  @doc """
  Records that a job without a Docker data root used Docker, so the repository's
  next jobs get one. The job may have finished by then; its runner session, which
  stays open until the pod stops, still binds the pod to it.
  """
  def mark_docker_seen(params) do
    with {:ok, job, attrs} <- docker_job(params, &executed_job/2),
         {:ok, identity} <- docker_identity(job) do
      {:ok, _} = Repo.transaction(fn -> insert_volume!(job, Identity.storage_scope(identity), attrs) end)
      :ok
    else
      _ -> {:error, :unavailable}
    end
  end

  @doc """
  Allocates the BuildKit state of the account whose Dockerfile build the Pod
  runs (`Tuist.Images.Builds`' source Job, `source-<build_id>-<suffix>`). One
  volume per account, which every build of the account reads and, once it
  succeeded, publishes (`build_outcome/2`): builds have no forks, and every one
  comes from a member or an account token. The build's VM mounts the image
  (runner-cache's `MountGuest`) as root BuildKit's state directory.
  """
  def allocate_image_build(
        %{"pod_name" => pod, "pod_uid" => uid, "node_name" => node, "architecture" => "amd64", "uid" => 0} = params
      ) do
    with true <- Environment.runner_cache_volumes_enabled?(:linux),
         true <- is_binary(uid) and Regex.match?(~r/^[a-zA-Z0-9-]{1,128}$/, uid),
         {:ok, build_id} <- image_build_id(pod),
         %Image{account_id: account_id} <-
           Repo.one(
             from(i in Image,
               where: i.build_id == ^build_id and i.state == "building" and not is_nil(i.dockerfile) and is_nil(i.source)
             )
           ),
         true <- FeatureFlags.account_images_enabled?(%Account{id: account_id}) do
      build = %{account_id: account_id, workflow_job_id: nil, workflow_run_id: nil, repository: "account-images"}

      identity = %{
        provider: "tuist",
        provider_instance: "account-images",
        scope_id: to_string(account_id),
        repository_id: nil,
        trusted: true,
        same_repository: true
      }

      allocate_for_job(build, identity, %{
        pod_name: pod,
        pod_uid: uid,
        node_name: node,
        key: @buildkit_key,
        architecture: "amd64",
        platform: "linux",
        uid: 0,
        max_volume_bytes: params["max_volume_bytes"]
      })
    else
      _ -> {:error, :unavailable}
    end
  end

  def allocate_image_build(_), do: {:error, :unavailable}

  @doc "The reserved name of an account's BuildKit state, which no job can request."
  def buildkit_key, do: @buildkit_key

  defp image_build_id(pod) when is_binary(pod) do
    case Regex.run(~r/\Asource-([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})-[a-z0-9]{5}\z/, pod) do
      [_, build_id] -> {:ok, build_id}
      _ -> {:error, :unavailable}
    end
  end

  defp image_build_id(_pod), do: {:error, :unavailable}

  defp docker_job(
         %{"pod_name" => pod, "pod_uid" => uid, "node_name" => node, "architecture" => arch, "uid" => user_id},
         job
       ) do
    with true <- arch in ["amd64", "arm64"],
         true <- is_integer(user_id) and user_id >= 0 and user_id <= 2_147_483_647,
         true <- is_binary(uid) and Regex.match?(~r/^[a-zA-Z0-9-]{1,128}$/, uid),
         {:ok, %WorkflowJob{provider: "github"} = job, :linux} <- job.(pod, node),
         true <- docker_cache?(job) do
      {:ok, job, %{key: @docker_key, architecture: arch, platform: "linux", uid: user_id}}
    else
      {:error, :pending} -> {:error, :pending}
      _ -> {:error, :unavailable}
    end
  end

  defp docker_job(_params, _job), do: {:error, :unavailable}

  defp docker_identity(job) do
    case Identity.resolve(job) do
      {:ok, %{same_repository: true} = identity} -> {:ok, identity}
      _ -> {:error, :unavailable}
    end
  end

  # The account's rollout flag and the job's runner profile; a job on a legacy
  # label follows the account.
  defp docker_cache?(job) do
    FeatureFlags.runner_docker_cache_enabled?(%Account{id: job.account_id}) and
      case Profiles.get_for_dispatch_label(job.account_id, job.requested_dispatch_label) do
        %Profile{docker_cache: enabled} -> enabled
        nil -> true
      end
  end

  defp docker_seen?(job, identity, attrs) do
    Repo.exists?(volume_query(job, Identity.storage_scope(identity), attrs))
  end

  # The pod's job whatever its status: a job reported after it finished.
  defp executed_job(pod, node) do
    case execution_binding(pod, node) do
      {%WorkflowJob{} = job, %RunnerSession{platform: platform}} ->
        if Environment.runner_cache_volumes_enabled?(platform), do: {:ok, job, platform}, else: {:error, :unavailable}

      _ ->
        {:error, :unavailable}
    end
  end

  # A job may start a repository's first checkout master when its profile would let
  # it save a custom volume: the master's tree is handed to every later job, so
  # forks and pull_request_target, which have no writer branch, never qualify.
  defp may_start_master?(identity, profile),
    do: writer_allowed?(profile || %Profile{}, identity.trusted, Map.get(identity, :writer_branch))

  # The session's executed binding is the proof that this runner runs the job.
  # The job row can still be `queued` or `claimed` by another Pod until the
  # unstarted-executions sweep moves it, or not exist until its `queued`
  # webhook arrives.
  defp executing_job(pod, node) do
    case execution_binding(pod, node) do
      {job, %RunnerSession{platform: platform} = session} ->
        if Environment.runner_cache_volumes_enabled?(platform) do
          case job do
            %WorkflowJob{status: status} = job when status in ~w(queued claimed running) ->
              {:ok, job, platform}

            nil ->
              await_execution(session)

            _ ->
              {:error, :unavailable}
          end
        else
          {:error, :unavailable}
        end

      _ ->
        {:error, :unavailable}
    end
  end

  # The GitHub job a live runner Pod on node executes, and the Pod's platform,
  # for its Actions cache.
  def running_github_job(pod, node) when is_binary(pod) and is_binary(node) do
    case executing_job(pod, node) do
      {:ok, %WorkflowJob{provider: "github"} = job, platform} -> {:ok, job, platform}
      {:error, :pending} -> {:error, :pending}
      _ -> {:error, :unavailable}
    end
  end

  def running_github_job(_pod, _node), do: {:error, :unavailable}

  # Without a binding, ask GitHub directly rather than wait for an
  # `in_progress` delivery that can lag the job's start by minutes.
  defp await_execution(%RunnerSession{executed_workflow_job_id: nil} = session) do
    {:ok, _job} = ExecutionLookupWorker.enqueue(session)
    {:error, :pending}
  end

  defp await_execution(%RunnerSession{}), do: {:error, :pending}

  defp execution_binding(pod, node) do
    Repo.one(
      from(s in RunnerSession,
        left_join: j in WorkflowJob,
        on:
          j.workflow_job_id == s.executed_workflow_job_id and j.account_id == s.account_id and
            j.provider in ["github", "buildkite", "gitlab", "bitrise", "api"],
        where: s.pod_name == ^pod and s.node_name == ^node and is_nil(s.ended_at) and s.platform in [:linux, :macos],
        order_by: [desc: s.started_at],
        limit: 1,
        select: {j, s}
      )
    )
  end

  defdelegate run_identity(job, run), to: Identity, as: :github_identity

  # The published head a new use builds on, or none for a volume never published.
  defp head_fields(nil), do: %{base_generation: 0, image_digest: nil, content_digest: nil}

  defp head_fields(head),
    do: %{base_generation: head.generation, image_digest: head.tree_digest, content_digest: head.content_digest}

  # Also used by lifecycle tests with already verified provider metadata.
  def allocate_for_job(job, identity, attrs) do
    identity = Identity.storage_scope(identity)
    attrs = attrs |> Map.put_new(:platform, "linux") |> Map.put_new(:format, "sparse")

    Repo.transaction(fn ->
      # One admission lock per pod also bounds concurrent requests for new keys.
      Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", [
        "cache-volume:#{job.account_id}:#{attrs.pod_uid}"
      ])

      # Lock the profile before the volume, in the same order as policy changes,
      # so their revocation sees every use granted under the previous policy.
      # A job's own checkout branch never publishes: the host publishes the master
      # it builds from verified exports instead (`image/3`). A Docker data root
      # publishes only from the default branch whatever the profile allows: the job
      # is root over the daemon that writes it, so any job that saves one can
      # rewrite an image's layers under unchanged digests for every later job.
      grant = publish_grant(attrs.key, identity, job)

      ensure_job_capacity!(job, identity, attrs)
      now = DateTime.utc_now()
      timestamp = DateTime.truncate(now, :second)
      insert_volume!(job, identity, attrs)

      volume =
        Repo.one!(from(v in volume_query(job, identity, attrs), lock: "FOR UPDATE"))

      volume = expire_locked(volume, now)
      requested = requested_volume_bytes(attrs)
      {volume, saved_head, volume_bytes} = size_locked(volume, requested, max_volume_bytes(attrs))

      head = VolumeHeads.get_head(volume.account_id, storage_name(volume))

      use_attrs =
        attrs
        |> Map.take([:pod_name, :pod_uid, :node_name])
        |> Map.merge(%{
          id: Ecto.UUID.generate(),
          volume_id: volume.id,
          generation: volume.generation,
          parent_id: volume.head_id,
          workflow_job_id: job.workflow_job_id,
          workflow_run_id: job.workflow_run_id,
          volume_bytes: volume_bytes,
          inserted_at: timestamp,
          updated_at: timestamp
        })
        |> Map.merge(head_fields(head))
        |> Map.merge(writer_fields(identity, grant))

      Repo.insert_all(Usage, [use_attrs],
        on_conflict: :nothing,
        conflict_target: [:volume_id, :generation, :pod_uid]
      )

      usage = Repo.get_by!(Usage, volume_id: volume.id, generation: volume.generation, pod_uid: attrs.pod_uid)

      ensure_allocation_matches!(usage, job, attrs)

      Repo.update!(
        Ecto.Changeset.change(volume,
          last_used_at: if(volume.deleted_at, do: nil, else: volume.last_used_at),
          deleted_at: nil,
          repository: job.repository,
          default_branch: Map.get(identity, :default_branch, volume.default_branch),
          clone_url: Map.get(identity, :clone_url, volume.clone_url),
          requested_volume_bytes: saved_request(volume, usage, requested)
        )
      )

      %{
        id: usage.id,
        account_id: volume.account_id,
        scope: scope(volume),
        parent_id: usage.parent_id,
        base_generation: usage.base_generation,
        image_digest: usage.image_digest,
        content_digest: usage.content_digest,
        can_publish: usage.can_publish,
        read_only_reason: read_only_reason(attrs.key, usage, identity),
        uid: volume.uid,
        format: if(volume.format == "asif", do: "asif"),
        volume_bytes: usage.volume_bytes || volume_bytes,
        head_size_bytes: saved_head && saved_head.size_bytes
      }
    end)
  end

  defp publish_grant(@checkout_key, _identity, _job), do: :denied
  defp publish_grant(@docker_key, %{trusted: false}, _job), do: :denied
  # Any build of the account saves its BuildKit state once it succeeded.
  defp publish_grant(@buildkit_key, _identity, _job), do: {:ok, nil}
  defp publish_grant(_key, identity, job), do: writer_grant(identity, writer_profile(job))

  # The volume row of the job's identity, created on first use.
  defp insert_volume!(job, identity, attrs) do
    timestamp = DateTime.truncate(DateTime.utc_now(), :second)

    row =
      attrs
      |> Map.take([:key, :platform, :format, :architecture, :uid])
      |> Map.merge(%{
        id: Ecto.UUID.generate(),
        account_id: job.account_id,
        repository_id: identity.repository_id,
        provider: identity.provider,
        provider_instance: identity.provider_instance,
        scope_id: identity.scope_id,
        repository: job.repository,
        default_branch: Map.get(identity, :default_branch),
        clone_url: Map.get(identity, :clone_url),
        inserted_at: timestamp,
        updated_at: timestamp
      })

    {_, inserted} =
      Repo.insert_all(Volume, [row],
        on_conflict: :nothing,
        returning: true,
        conflict_target: [
          :account_id,
          :provider,
          :provider_instance,
          :scope_id,
          :key,
          :platform,
          :format,
          :architecture,
          :uid
        ]
      )

    Enum.each(inserted, &record_saved_size/1)
  end

  # Picks the capacity of the job's copy. It grows within a lineage and shrinks
  # only when the volume starts empty. A saved head that would be nearly full at
  # that capacity, and whose clone filled its own, is cleared first. A capacity
  # above what the host holds allocates nothing.
  defp size_locked(volume, requested, max_volume_bytes) do
    saved_head = volume.head_id && Repo.get(Usage, volume.head_id)
    volume_bytes = allocation_volume_bytes(volume, saved_head, requested)

    reset? =
      not is_nil(saved_head) and full?(saved_head.size_bytes, volume_bytes) and clone_ran_out_of_space?(saved_head)

    {saved_head, volume_bytes} =
      if reset?,
        do: {nil, allocation_volume_bytes(%{volume | head_id: nil}, nil, requested)},
        else: {saved_head, volume_bytes}

    if volume_bytes > max_volume_bytes, do: Repo.rollback(:capacity)

    if reset? do
      Runners.clear_volume_master(volume.account_id, storage_name(volume))
      {update_saved_head(volume, generation: volume.generation + 1, head_id: nil), nil, volume_bytes}
    else
      {volume, saved_head, volume_bytes}
    end
  end

  defp allocation_volume_bytes(%{key: key, head_id: nil}, _saved_head, requested),
    do: requested || default_volume_bytes(key)

  defp allocation_volume_bytes(%{key: key}, saved_head, requested),
    do: max(saved_volume_bytes(key, saved_head), requested || 0)

  defp requested_volume_bytes(attrs) do
    requested = Map.get(attrs, :requested_volume_bytes)
    if valid_requested_volume_bytes?(requested), do: requested
  end

  # Only a use that may publish records its request, so pull requests leave the
  # volume's size unchanged.
  defp saved_request(_volume, %Usage{can_publish: true}, requested) when is_integer(requested), do: requested
  defp saved_request(volume, _usage, _requested), do: volume.requested_volume_bytes

  defp valid_requested_volume_bytes?(bytes),
    do: is_integer(bytes) and rem(bytes, 1_000_000_000) == 0 and bytes >= 1_000_000_000 and bytes <= 100_000_000_000

  defp max_volume_bytes(attrs) do
    case Map.get(attrs, :max_volume_bytes) do
      bytes when is_integer(bytes) and bytes > 0 -> bytes
      _ -> @legacy_max_volume_bytes
    end
  end

  defp ensure_allocation_matches!(usage, job, attrs) do
    if usage.node_name != attrs.node_name or usage.workflow_job_id != job.workflow_job_id do
      Repo.rollback(:unavailable)
    end
  end

  # The job's runner profile decides which branches save. Without a profile, a
  # new profile's policy applies.
  defp writer_grant(identity, %Profile{} = profile) do
    if writer_allowed?(profile, identity.trusted, Map.get(identity, :writer_branch)),
      do: {:ok, profile.id},
      else: :denied
  end

  defp writer_grant(identity, nil) do
    if writer_allowed?(%Profile{}, identity.trusted, Map.get(identity, :writer_branch)),
      do: {:ok, nil},
      else: :denied
  end

  defp writer_fields(identity, grant) do
    %{
      writer_branch: Map.get(identity, :writer_branch),
      writer_default_branch: identity.trusted,
      writer_profile_id:
        case grant do
          {:ok, id} -> id
          _ -> nil
        end,
      can_publish: grant != :denied
    }
  end

  # Why a use cannot save, for the job log: the provider's reason when the job
  # has no writer branch (only Buildkite records one), otherwise the runner
  # profile's policy. A checkout never saves a job's branch, so it has none.
  defp read_only_reason(@checkout_key, _usage, _identity), do: nil
  defp read_only_reason(_key, %Usage{can_publish: true}, _identity), do: nil

  defp read_only_reason(_key, %Usage{writer_branch: nil}, identity),
    do: Map.get(identity, :read_only_reason) || "no_writer_branch"

  defp read_only_reason(_key, _usage, _identity), do: "runner_profile"

  defp writer_profile(job), do: Profiles.lock_for_dispatch_label(job.account_id, Map.get(job, :requested_dispatch_label))

  @doc """
  Revokes pending saves granted under a runner profile's previous policy that
  its current policy no longer allows. A deleted profile falls back to a new
  profile's policy. Call inside the transaction that updated or deleted the
  profile row, after the row was written. Additions only affect new attachments.
  """
  def revoke_profile_writers({:deleted, %Profile{} = profile}) do
    default = %Profile{}

    revoke_profile_writers(%{
      profile
      | cache_writer_all_branches: default.cache_writer_all_branches,
        cache_writer_default_branch: default.cache_writer_default_branch,
        cache_writer_branches: default.cache_writer_branches
    })
  end

  def revoke_profile_writers(%Profile{id: id} = profile) do
    revoked =
      from(u in Usage,
        where: u.writer_profile_id == ^id and u.can_publish and u.status not in ["published", "discarded"]
      )
      |> Repo.all()
      |> Enum.reject(&writer_allowed?(profile, &1.writer_default_branch, &1.writer_branch))
      |> Enum.map(& &1.id)
      |> Enum.concat(unrecorded_profile_writers(profile))

    if revoked != [] do
      # Publication reads can_publish under the volume lock.
      Repo.all(
        from(v in Volume,
          where: v.id in subquery(from(u in Usage, where: u.id in ^revoked, select: u.volume_id)),
          order_by: v.id,
          lock: "FOR UPDATE",
          select: v.id
        )
      )

      Repo.update_all(
        from(u in Usage, where: u.id in ^revoked and u.status not in ["published", "discarded"]),
        set: [can_publish: false]
      )
    end

    :ok
  end

  # Uses allocated before uses recorded their profile, including by older pods
  # during a rollout, were default-branch grants without a recorded branch.
  defp unrecorded_profile_writers(%Profile{cache_writer_all_branches: true}), do: []
  defp unrecorded_profile_writers(%Profile{cache_writer_default_branch: true}), do: []

  defp unrecorded_profile_writers(%Profile{account_id: account_id} = profile) do
    label = Profile.dispatch_label(profile)

    Repo.all(
      from(u in Usage,
        join: v in Volume,
        on: v.id == u.volume_id,
        join: j in WorkflowJob,
        on: j.workflow_job_id == u.workflow_job_id and j.account_id == v.account_id,
        where:
          is_nil(u.writer_profile_id) and u.can_publish and u.status not in ["published", "discarded"] and
            v.account_id == ^account_id and j.requested_dispatch_label == ^label,
        select: u.id
      )
    )
  end

  # Only same-repository jobs of qualifying events have a writer branch, so
  # forks and pull_request_target never save. Uses recorded before writer
  # branches were recorded only carry the default-branch flag.
  defp writer_allowed?(%Profile{} = profile, default_branch?, branch) do
    (default_branch? and (profile.cache_writer_all_branches or profile.cache_writer_default_branch)) or
      Profile.cache_writer?(profile, branch)
  end

  defp ensure_job_capacity!(job, identity, attrs) do
    count =
      Repo.aggregate(
        from(u in Usage,
          join: v in Volume,
          on: v.id == u.volume_id,
          where: v.account_id == ^job.account_id and u.pod_uid == ^attrs.pod_uid
        ),
        :count
      )

    if count >= 8 and not existing_allocation?(job, identity, attrs), do: Repo.rollback(:volume_limit)
  end

  defp volume_query(job, identity, attrs) do
    from(v in Volume,
      where:
        v.account_id == ^job.account_id and v.provider == ^identity.provider and
          v.provider_instance == ^identity.provider_instance and v.scope_id == ^identity.scope_id and
          v.key == ^attrs.key and v.platform == ^attrs.platform and v.format == ^Map.get(attrs, :format, "sparse") and
          v.architecture == ^attrs.architecture and
          v.uid == ^attrs.uid
    )
  end

  defp existing_allocation?(job, identity, attrs) do
    Repo.exists?(
      from(v in volume_query(job, identity, attrs),
        join: u in Usage,
        on: v.id == u.volume_id,
        where: u.pod_uid == ^attrs.pod_uid and u.generation == v.generation
      )
    )
  end

  # Cross-account maintenance. The same row lock guards mounts, expiration and
  # publication, so a sweep cannot evict a volume using a stale last-use value.
  def expire_inactive(now \\ DateTime.utc_now()) do
    threshold = DateTime.add(now, -@retention_seconds)

    Repo.transaction(fn ->
      volumes =
        Repo.all(
          from(v in Volume,
            where: is_nil(v.deleted_at) and v.last_used_at <= ^threshold,
            order_by: [asc: v.last_used_at, asc: v.id],
            limit: 500,
            lock: "FOR UPDATE SKIP LOCKED"
          )
        )

      Enum.each(volumes, &expire_locked(&1, now))
      length(volumes)
    end)
  end

  # Cross-account maintenance. A host reports every copy it holds while it holds
  # it, so a copy no host has reported for a day is no longer stored anywhere the
  # volume can use, and stops counting as stored. The saved head is kept: jobs
  # restore it from the volume's master, not from the copy.
  def retire_unreported(now \\ DateTime.utc_now()) do
    threshold = DateTime.add(now, -@unreported_retirement_seconds)

    Repo.transaction(fn ->
      usages =
        Repo.all(
          from(u in Usage,
            join: v in Volume,
            on: v.id == u.volume_id,
            where:
              is_nil(u.deleted_at) and (is_nil(v.head_id) or v.head_id != u.id) and
                coalesce(u.last_reported_at, type(u.inserted_at, :utc_datetime_usec)) <= ^threshold,
            order_by: [asc: u.id],
            limit: 500,
            lock: "FOR UPDATE SKIP LOCKED"
          )
        )

      Enum.each(usages, &mark_deleted!(&1, now, []))
      length(usages)
    end)
  end

  defp expire_locked(volume, now) do
    if is_nil(volume.deleted_at) and not is_nil(volume.last_used_at) and
         DateTime.compare(volume.last_used_at, DateTime.add(now, -@retention_seconds)) != :gt do
      Runners.clear_volume_master(volume.account_id, storage_name(volume))

      update_saved_head(volume, [generation: volume.generation + 1, head_id: nil, deleted_at: now], now)
    else
      volume
    end
  end

  def full?(size, capacity) when is_integer(size) and is_integer(capacity) and capacity > 0,
    do: size * 100 >= capacity * @full_percent

  def full?(_size, _capacity), do: false

  def out_of_space?(size, capacity) when is_integer(size) and is_integer(capacity) and capacity > 0,
    do: size * 100 >= capacity * @out_of_space_percent

  def out_of_space?(_size, _capacity), do: false

  # Clones of the head's own parent count too: when concurrent jobs start from
  # one snapshot, a sibling that saved replaces the head the others filled, and
  # checking only the new head would let every save restart the wait while jobs
  # keep running out of space.
  defp clone_ran_out_of_space?(head) do
    parents = Enum.reject([head.id, head.parent_id], &is_nil/1)

    Repo.exists?(
      from(u in Usage,
        where:
          u.parent_id in ^parents and u.capacity_bytes > 0 and
            u.size_bytes * 100 >= u.capacity_bytes * @out_of_space_percent
      )
    )
  end

  @doc """
  Whether a use mounted an older saved generation because its base was not on
  its runner host.
  """
  def older_copy?(%Usage{mounted_generation: mounted, base_generation: base}),
    do: is_integer(mounted) and is_integer(base) and mounted < base

  @doc """
  Why a use's runner host had no copy of its volume, so the job started empty,
  as a sentence, or nil when the host did not say.
  """
  def cold_reason_description(%Usage{cold_reason: "downloading"}),
    do: "The job started empty because its runner host was still downloading the saved copy."

  def cold_reason_description(%Usage{cold_reason: "no_saved_copy"}),
    do: "The job started empty because the volume had no saved copy yet."

  def cold_reason_description(%Usage{cold_reason: "refused"}),
    do: "The job got no cached checkout because its runner host refuses to build one from this repository's checkouts."

  def cold_reason_description(%Usage{cold_reason: "not_on_host"}),
    do: "The job started empty because its runner host had no copy of the volume."

  def cold_reason_description(%Usage{cold_reason: "evicted_expired"}),
    do: "The job started empty because its runner host removed its copy after seven days without use."

  def cold_reason_description(%Usage{cold_reason: "evicted_" <> _}),
    do: "The job started empty because its runner host removed its copy to free disk space or replace it."

  def cold_reason_description(_usage), do: nil

  @doc """
  Whether a Docker use's guest could not mount the saved data root and started
  an empty one instead, which makes the job a miss however warm its host was.
  """
  def reset?(%Usage{docker_images: %{"reset" => true}}), do: true
  def reset?(_usage), do: false

  def scope(volume) do
    :sha256 |> :crypto.hash("#{volume.id}:#{volume.generation}") |> Base.encode16(case: :lower)
  end

  # Internal cross-tenant agent protocol. A node can report only leases allocated
  # to it. Row locking serializes publication and deletion.
  def report(node, id, params) when is_binary(node) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         %Usage{} = usage <- Repo.get_by(Usage, id: id, node_name: node) do
      Repo.transaction(fn ->
        volume = Repo.one!(from(v in Volume, where: v.id == ^usage.volume_id, lock: "FOR UPDATE"))
        usage = Repo.get_by!(Usage, id: id, node_name: node)
        report_locked(volume, usage, params)
      end)
    else
      _ -> {:error, :not_found}
    end
  end

  def report(_, _, _), do: {:error, :not_found}

  defp report_locked(volume, usage, %{"state" => "deleted"} = params) do
    now = DateTime.utc_now()
    mark_deleted!(usage, now, [last_reported_at: now] ++ unattached_cold_reason(usage, params))
    if volume.head_id == usage.id, do: update_saved_head(volume, [head_id: nil], now)
    %{action: "forget"}
  end

  # A copy the sweep retired (retire_unreported/1) that its host still holds.
  defp report_locked(_volume, %Usage{deleted_at: %DateTime{}}, _params), do: %{action: "delete"}

  defp report_locked(volume, usage, params) do
    now = DateTime.utc_now()
    metrics = report_metrics!(params)
    volume = expire_locked(volume, now)
    valid = volume.generation == usage.generation and is_nil(volume.deleted_at)

    if valid and is_nil(usage.attached_at) do
      Repo.update!(Ecto.Changeset.change(volume, last_used_at: now))
    end

    saved_size_changed? = volume.head_id == usage.id and usage.size_bytes != metrics.size_bytes
    usage = update_reported_usage(usage, params, metrics, now, docker_images(volume, params))
    if saved_size_changed?, do: record_saved_size(volume, now)
    report_action(volume, usage, params, valid, now)
  end

  defp report_metrics!(params) do
    if params["state"] not in ["active", "sealed"], do: Repo.rollback(:invalid_report)
    if not (is_boolean(params["gone"]) and is_boolean(params["warm"])), do: Repo.rollback(:invalid_report)

    for field <- ~w(size_bytes capacity_bytes attach_ms)a, into: %{} do
      value = Map.get(params, Atom.to_string(field))
      if not valid_metric?(value), do: Repo.rollback(:invalid_report)
      {field, value}
    end
  end

  # Only an older generation of the use's own base is meaningful; anything else
  # is ignored rather than failing an otherwise valid report.
  defp mounted_generation(usage, %{"mounted_generation" => generation})
       when is_integer(generation) and generation > 0 and generation < usage.base_generation, do: generation

  defp mounted_generation(_usage, _params), do: nil

  # Why a use started empty. A use without a saved head had nothing to start
  # from (`no_saved_copy`); otherwise the host says why it had no copy, from
  # runner-cache's Cold* reasons. Only a known reason on a cold report is kept;
  # anything else is ignored rather than failing an otherwise valid report.
  @cold_reasons ~w(downloading not_on_host) ++
                  Enum.map(
                    ~w(idle in_use speculative superseded unlisted expired no_metadata head_conflict),
                    &("evicted_" <> &1)
                  )

  defp cold_reason(%Usage{base_generation: base}, %{"warm" => false} = params) do
    cond do
      not (is_integer(base) and base > 0) -> "no_saved_copy"
      params["cold_reason"] in @cold_reasons -> params["cold_reason"]
      true -> nil
    end
  end

  defp cold_reason(_usage, _params), do: nil

  # A use the host ended without a branch (a checkout it could not give the
  # job) keeps the reason the host gave, so it is not counted as unexplained.
  # Only an explicit reason counts: hosts also end uses they served this way.
  defp unattached_cold_reason(%Usage{attached_at: nil, cold_reason: nil}, %{"cold_reason" => "refused"}),
    do: [cold_reason: "refused"]

  defp unattached_cold_reason(%Usage{attached_at: nil, cold_reason: nil} = usage, %{"cold_reason" => reason} = params)
       when reason in ["no_saved_copy" | @cold_reasons] do
    case cold_reason(usage, Map.put(params, "warm", false)) do
      nil -> []
      reason -> [cold_reason: reason]
    end
  end

  defp unattached_cold_reason(_usage, _params), do: []

  defp valid_metric?(nil), do: true
  defp valid_metric?(value), do: is_integer(value) and value >= 0 and value <= 9_000_000_000_000_000

  # What a Docker data root kept, as its guest reported it after the job: guest
  # written, so only well-formed inventories within the host's bounds are kept,
  # and they only describe the volume, never decide anything.
  defp docker_images(%Volume{key: @docker_key}, %{"docker" => %{"images" => images} = docker})
       when is_list(images) and length(images) <= 500 do
    images = Enum.map(images, &docker_image/1)
    build_cache = docker["build_cache_bytes"]

    if Enum.all?(images) and valid_metric?(build_cache) do
      %{"images" => images, "build_cache_bytes" => build_cache, "reset" => docker["reset"] == true}
    end
  end

  defp docker_images(_volume, _params), do: nil

  defp docker_image(%{"id" => id, "references" => references, "size_bytes" => size} = image)
       when is_binary(id) and is_list(references) and length(references) <= 16 and is_integer(size) and size >= 0 do
    if Regex.match?(~r/^sha256:[a-f0-9]{64}$/, id) and Enum.all?(references, &docker_reference?/1) do
      %{
        "id" => id,
        "references" => references,
        "size_bytes" => size,
        "last_used_at" => reported_time(image["last_used_at"])
      }
    end
  end

  defp docker_image(_image), do: nil

  defp docker_reference?(reference),
    do: is_binary(reference) and Regex.match?(~r/^[a-zA-Z0-9][a-zA-Z0-9._\/:@-]{0,254}$/, reference)

  defp reported_time(value) do
    case DateTime.from_iso8601(to_string(value)) do
      {:ok, at, _} -> DateTime.to_iso8601(DateTime.truncate(at, :second))
      _ -> nil
    end
  end

  defp update_reported_usage(usage, params, metrics, now, docker_images) do
    if is_nil(usage.last_reported_at) or usage.size_bytes != metrics.size_bytes or
         usage.capacity_bytes != metrics.capacity_bytes do
      record_measurement(usage, metrics, now, false)
    end

    Repo.update!(
      Ecto.Changeset.change(
        usage,
        Map.merge(metrics, %{
          last_reported_at: now,
          warm: params["warm"],
          mounted_generation: usage.mounted_generation || mounted_generation(usage, params),
          cold_reason: usage.cold_reason || cold_reason(usage, params),
          attached_at: usage.attached_at || now,
          status: if(usage.status == "allocated", do: "attached", else: usage.status),
          docker_images: docker_images || usage.docker_images
        })
      )
    )
  end

  defp report_action(volume, usage, params, valid, now) do
    cond do
      not params["gone"] ->
        %{action: "hold"}

      not valid ->
        %{action: "delete"}

      usage.status == "published" ->
        published_action(volume, usage)

      usage.status == "discarded" ->
        %{action: "delete"}

      not usage.can_publish ->
        discard(usage, now)

      true ->
        completion_action(volume, usage, params["state"], now)
    end
  end

  # A checkout use publishes the host's master, never its own branch, so the branch
  # is not needed once the job is gone.
  defp published_action(%Volume{key: @checkout_key}, _usage), do: %{action: "delete"}

  defp published_action(volume, usage) do
    # Keep old parents until every referencing clone has finished. This prevents
    # deletion racing an allocated clone on a different host.
    referenced = Repo.exists?(from(u in Usage, where: u.parent_id == ^usage.id and is_nil(u.finished_at)))
    if volume.head_id == usage.id or referenced, do: %{action: "keep"}, else: %{action: "delete"}
  end

  defp completion_action(volume, usage, state, now) do
    outcome = build_outcome(volume, usage)

    cond do
      outcome == :pending and DateTime.diff(now, usage.inserted_at) < 24 * 60 * 60 ->
        %{action: "wait"}

      outcome != :success ->
        discard(usage, now)

      state == "active" ->
        seal_action(volume, usage, now)

      state == "sealed" ->
        # Publication is committed only after the immutable image was uploaded.
        discard(usage, now)
    end
  end

  # Whether what wrote the use succeeded: the job, or for an account's BuildKit
  # state the Dockerfile build its Pod ran, which succeeded once it pushed the
  # image it built (`Tuist.Images.Builds`), whatever the conversion after it does.
  # A retried or deleted build no longer carries the use's build id.
  defp build_outcome(%Volume{key: @buildkit_key} = volume, usage) do
    with {:ok, build_id} <- image_build_id(usage.pod_name),
         %Image{} = image <-
           Repo.one(from(i in Image, where: i.account_id == ^volume.account_id and i.build_id == ^build_id)) do
      cond do
        is_binary(image.source) -> :success
        image.state in ["queued", "building"] -> :pending
        true -> :failure
      end
    else
      _ -> :failure
    end
  end

  defp build_outcome(volume, usage) do
    case Repo.get_by(JobCompletion, workflow_job_id: usage.workflow_job_id, account_id: volume.account_id) do
      nil -> :pending
      %JobCompletion{conclusion: "success"} -> :success
      _ -> :failure
    end
  end

  defp seal_action(volume, usage, now) do
    cond do
      superseded?(volume, usage) -> discard(usage, now)
      built_on_older_copy?(volume, usage) -> discard(usage, now)
      cold_publish?(volume, usage) -> %{action: "seal", cold_publish: true}
      true -> %{action: "seal"}
    end
  end

  # Another use already moved the HEAD past this use's base, so its upload could
  # only conflict: spare the host the verification and compression. A Docker
  # branch merges with the newer head instead (`rebase`).
  defp superseded?(%Volume{key: @docker_key}, _usage), do: false

  defp superseded?(volume, usage),
    do: not Runners.fast_forward_viable?(volume.account_id, storage_name(volume), usage.base_generation)

  # A use that mounted an older saved generation than its base would replace the
  # head with content built on that older copy, which drops what the generations
  # between them added. Docker merges with the head instead, and a checkout use
  # publishes the host's master.
  defp built_on_older_copy?(%Volume{key: key}, _usage) when key in [@checkout_key, @docker_key], do: false

  defp built_on_older_copy?(_volume, usage), do: older_copy?(usage)

  # A host withholds a use that started empty although its lineage had a saved
  # head (`warm: false` with a base), so a cold start cannot replace a good head
  # with less. Such a use may replace the head it was based on only when it used
  # at least twice that head's bytes and @cold_publish_margin_bytes more: the
  # head was saved before it held what jobs need. Unknown sizes never qualify.
  defp cold_publish?(volume, usage) do
    head = volume.head_id && Repo.get(Usage, volume.head_id)

    cold?(volume, usage) and not is_nil(head) and head.published_generation == usage.base_generation and
      is_integer(head.size_bytes) and is_integer(usage.size_bytes) and
      usage.size_bytes >= 2 * head.size_bytes and
      usage.size_bytes - head.size_bytes >= @cold_publish_margin_bytes
  end

  # A checkout use publishes the host's master, never the branch it started from.
  defp cold?(%Volume{key: @checkout_key}, _usage), do: false
  defp cold?(_volume, usage), do: usage.warm == false and usage.base_generation > 0

  def storage_name(volume), do: volume.platform <> "-" <> scope(volume)

  @doc """
  The capacity a volume under `key` starts at when no size is requested. A keyed
  Xcode cache (`tuist-xcode-<key>`) starts where the shared one does.
  """
  def default_volume_bytes("tuist-xcode-" <> _), do: @managed_volume_bytes["tuist-xcode"]
  def default_volume_bytes(key), do: Map.get(@managed_volume_bytes, key, @volume_bytes)

  @doc """
  The volume's capacity: the capacity its saved head was allocated at, or the
  capacity its next empty copy gets when nothing is saved. `head_volume_bytes`
  is the saved head use's `volume_bytes`; heads allocated before uses recorded
  it have the key's default.
  """
  def volume_bytes(%Volume{head_id: nil, key: key} = volume, _head_volume_bytes),
    do: volume.requested_volume_bytes || default_volume_bytes(key)

  def volume_bytes(%Volume{key: key}, head_volume_bytes), do: saved_volume_bytes(key, %{volume_bytes: head_volume_bytes})

  @doc """
  A smaller size requested for the volume, which applies once it next starts
  empty. `nil` when the volume keeps its capacity.
  """
  def pending_volume_bytes(%Volume{requested_volume_bytes: requested} = volume, head_volume_bytes) do
    if is_integer(requested) and requested < volume_bytes(volume, head_volume_bytes), do: requested
  end

  @doc """
  The capacity the volume's next job gets when it asks for the volume's
  requested size: the saved capacity, grown to a larger request.
  """
  def next_volume_bytes(%Volume{} = volume, head_volume_bytes),
    do: max(volume_bytes(volume, head_volume_bytes), volume.requested_volume_bytes || 0)

  defp saved_volume_bytes(key, saved_head), do: (saved_head && saved_head.volume_bytes) || default_volume_bytes(key)

  @doc """
  The IDs of the custom volumes that jobs of `repository` attached since
  `since`, keyed by the `{workflow_name, job_name}` of the job. A job attaches
  its volumes at runtime, so this history is how dispatch predicts the volumes
  a queued job will attach. A job of the repository that completed since
  `since` without attaching any is keyed to `[]`, so dispatch can tell it from
  a job it has no history of. A week of history joins every use to its job
  (about 0.3 s for the busiest repository), so callers cache it far longer
  than `volume_predictions/1`.
  """
  def recent_job_volume_ids(account_id, repository, %DateTime{} = since)
      when is_integer(account_id) and is_binary(repository) do
    completed =
      from(j in WorkflowJob,
        where:
          j.account_id == ^account_id and j.repository == ^repository and j.status == "completed" and
            j.enqueued_at >= ^since,
        distinct: true,
        select: {{j.workflow_name, j.job_name}, []}
      )
      |> Repo.all()
      |> Map.new()

    attached =
      from(v in Volume,
        join: u in Usage,
        on: u.volume_id == v.id,
        join: j in WorkflowJob,
        on: j.workflow_job_id == u.workflow_job_id and j.account_id == v.account_id,
        where:
          v.account_id == ^account_id and v.repository == ^repository and is_nil(v.deleted_at) and
            u.inserted_at >= ^since,
        distinct: true,
        select: {j.workflow_name, j.job_name, v.id}
      )
      |> Repo.all()
      |> Enum.group_by(fn {workflow_name, job_name, _id} -> {workflow_name, job_name} end, &elem(&1, 2))

    Map.merge(completed, attached)
  end

  def recent_job_volume_ids(_account_id, _repository, _since), do: %{}

  @doc """
  What dispatch predicts for each live volume of `volume_ids`, keyed by ID:
  `%{id, key, scope, generation, reserved_bytes}`, the volume, its key, its lineage scope,
  the generation of its saved HEAD (`nil` when it has none), and the cache
  disk room a host reserves when a job attaches it. A deleted volume is left
  out.
  """
  def volume_predictions([]), do: %{}

  def volume_predictions(volume_ids) when is_list(volume_ids) do
    from(v in Volume,
      left_join: head in Usage,
      on: head.id == v.head_id,
      where: v.id in ^volume_ids and is_nil(v.deleted_at),
      select: {v, head.volume_bytes, head.size_bytes, head.published_generation}
    )
    |> Repo.all()
    |> Map.new(fn {volume, head_volume_bytes, head_size_bytes, head_generation} ->
      {volume.id,
       %{
         id: volume.id,
         key: volume.key,
         scope: scope(volume),
         generation: head_generation,
         reserved_bytes: reserved_bytes(volume.key, next_volume_bytes(volume, head_volume_bytes), head_size_bytes)
       }}
    end)
  end

  @doc """
  The nodes on which a sandbox used `repository`'s `platform` checkout volume
  since `since`, most recently first. Such a node keeps the master it seeded
  the sandbox from and, on Linux, the workspace sandboxd prepared from that
  seed, so a new session of the repository starts fastest there. The
  repository is matched without case: it comes from the session's URL, not
  from GitHub.
  """
  def recent_sandbox_checkout_nodes(account_id, repository, platform, %DateTime{} = since)
      when is_integer(account_id) and is_binary(repository) and platform in ["macos", "linux"] do
    Repo.all(
      from(v in checkout_volumes(account_id, repository, platform),
        join: u in Usage,
        on: u.volume_id == v.id,
        where: u.inserted_at >= ^since and like(u.pod_name, "sandbox-%") and not is_nil(u.node_name),
        group_by: u.node_name,
        order_by: [desc: max(u.inserted_at)],
        select: u.node_name
      )
    )
  end

  defp checkout_volumes(account_id, repository, platform) do
    from(v in Volume,
      where:
        v.account_id == ^account_id and fragment("lower(?)", v.repository) == ^String.downcase(repository) and
          v.key == ^@checkout_key and v.platform == ^platform and is_nil(v.deleted_at)
    )
  end

  @doc """
  The cache disk room the custom volumes that `workflow_job_ids` allocated on
  `node_names` hold, as `%{{node_name, workflow_job_id} => %{volume_id =>
  bytes}}`. A use the host deleted holds nothing.
  """
  def allocated_reserved_bytes([], _workflow_job_ids), do: %{}
  def allocated_reserved_bytes(_node_names, []), do: %{}

  def allocated_reserved_bytes(node_names, workflow_job_ids) when is_list(node_names) and is_list(workflow_job_ids) do
    from(u in Usage,
      join: v in Volume,
      on: v.id == u.volume_id,
      left_join: head in Usage,
      on: head.id == u.parent_id,
      where: u.node_name in ^node_names and is_nil(u.deleted_at) and u.workflow_job_id in ^workflow_job_ids,
      select: {u.node_name, u.workflow_job_id, v.id, v.key, u.volume_bytes, head.size_bytes}
    )
    |> Repo.all()
    |> Enum.reduce(%{}, fn {node_name, workflow_job_id, volume_id, key, volume_bytes, head_size_bytes}, acc ->
      bytes = reserved_bytes(key, volume_bytes || default_volume_bytes(key), head_size_bytes)
      Map.update(acc, {node_name, workflow_job_id}, %{volume_id => bytes}, &Map.put(&1, volume_id, bytes))
    end)
  end

  # The room a host reserves when a job attaches a volume, as runner-cache's
  # Identity.ExpectedBytes computes it: the head's used bytes plus half again, at
  # least @growth_reserved_bytes, else @unmeasured_reserved_bytes, never more than
  # the capacity. A cached checkout clones its master and reserves only its
  # growth (CheckoutGrowthBytes).
  defp reserved_bytes(@checkout_key, _volume_bytes, _head_size_bytes), do: @checkout_reserved_bytes

  # A Docker data root reserves its saved bytes plus the job's pulls and container
  # layers (runner-cache's DockerGrowthBytes).
  defp reserved_bytes(@docker_key, volume_bytes, head_size_bytes),
    do: min(volume_bytes, (head_size_bytes || 0) + @docker_growth_reserved_bytes)

  defp reserved_bytes(_key, volume_bytes, head_size_bytes) when is_integer(head_size_bytes) and head_size_bytes > 0,
    do: min(volume_bytes, head_size_bytes + max(@growth_reserved_bytes, div(head_size_bytes, 2)))

  defp reserved_bytes(_key, volume_bytes, _head_size_bytes), do: min(volume_bytes, @unmeasured_reserved_bytes)

  @doc """
  The saved HEADs of the `platform` custom volumes jobs used on `node_names` in
  the week before `now`, most wanted first. Each is the identity a host restores and
  then retains its master under (the use that published the HEAD), with the
  `reason` it is listed for:

    * `"prewarm"`: used by at least two workflow runs in the last seven days and
      not for four hours, which leaves out keys a single run made for itself. Its HEAD cannot change before its next job, so a host that
      downloads it while the account is idle still holds the right copy when
      the account's next working day starts.
    * `"recent"`: used in the last day, and not listed to prewarm.

  Each list takes the accounts in turn, most recently active first, and each
  account's volumes most recently used first, so the volumes of one busy account
  never crowd out another account's.

  Checkout volumes follow the same two rules in a list of their own, after the
  others, so they never take a custom volume's place. A host restores a checkout
  master once per lineage and then keeps it current from jobs' exports, so each
  costs one download per host. Their entries (`kind: "checkout"`) also carry what
  the host restores the master with, as `allocate_checkout/1` does.

  With `node:`, the lists are those of that one of `node_names`: only the
  repositories `VolumePlacement` places on it, every volume of a repository on
  the same Nodes, and the caps apply to that Node's lists. A repository is held
  by half again as many Nodes as its jobs ran on at once over the week
  (`VolumePlacement.replicas/2`), chosen by `weights` (Node name to weight,
  equal when absent), and on Linux by at most half the Nodes. An account with no
  job on `node_names` for four days keeps its repositories on the minimum of
  Nodes.

  On Linux, the custom volume lists together hold at most 140 GB of saved
  heads, in list order.
  """
  def prefetch_heads(platform, node_names, %DateTime{} = now, opts \\ []) when platform in ["macos", "linux"] do
    now = DateTime.truncate(now, :second)
    since = DateTime.add(now, -@prefetch_history_days * 24 * 60 * 60, :second)
    idle_since = DateTime.add(now, -@prewarm_idle_seconds, :second)
    recent_since = DateTime.add(now, -@recent_use_seconds, :second)

    candidates =
      Repo.all(
        from(u in Usage,
          join: v in Volume,
          on: v.id == u.volume_id,
          where:
            u.node_name in ^node_names and u.inserted_at >= ^since and u.inserted_at <= ^now and v.platform == ^platform and
              is_nil(v.deleted_at) and v.key != @buildkit_key,
          group_by: v.id,
          select: %{
            volume: v,
            last_used_at: max(u.inserted_at),
            runs: count(u.workflow_run_id, :distinct)
          }
        )
      )

    candidates =
      case Keyword.fetch(opts, :node) do
        {:ok, node} ->
          weights = Keyword.get_lazy(opts, :weights, fn -> Map.new(node_names, &{&1, 1}) end)
          peaks = peak_concurrency(platform, node_names, since, now)
          active = active_accounts(candidates, DateTime.add(now, -@idle_account_seconds, :second))
          placed_on(candidates, node, weights, peaks, active, max_holders(platform, map_size(weights)))

        :error ->
          candidates
      end

    {checkouts, custom} = Enum.split_with(candidates, &(&1.volume.key == @checkout_key))
    {prewarm, recent} = prefetch_reasons(custom, idle_since, recent_since)
    {checkout_prewarm, checkout_recent} = prefetch_reasons(checkouts, idle_since, recent_since)

    within_listed_bytes(
      platform,
      listed_heads(prewarm, "prewarm", @prewarm_limit) ++ listed_heads(recent, "recent", @recent_limit)
    ) ++
      Enum.take(
        listed_heads(checkout_prewarm, "prewarm", @checkout_limit) ++
          listed_heads(checkout_recent, "recent", @checkout_limit),
        @checkout_limit
      )
  end

  defp placed_on(candidates, node, weights, peaks, active, max_holders) do
    Enum.filter(candidates, fn %{volume: volume} ->
      group = {volume.account_id, volume.repository}
      peak = if MapSet.member?(active, volume.account_id), do: Map.get(peaks, group, 0), else: 0
      count = peak |> VolumePlacement.replicas(map_size(weights)) |> min(max_holders)
      node in VolumePlacement.holders(placement_key(group), weights, count)
    end)
  end

  # A Linux repository goes to at most half the fleet: placed on every host, the
  # busiest repositories' copies filled every host's cache alike. macOS keeps
  # half again its peak.
  defp max_holders("linux", peer_count), do: max(div(peer_count + 1, 2), 2)
  defp max_holders(_platform, peer_count), do: peer_count

  # Keeps a Linux host's custom heads, in list order, within @linux_listed_bytes,
  # skipping a head that does not fit for later ones that do. A head of unknown
  # size counts at its volume's capacity.
  defp within_listed_bytes("linux", heads) do
    heads
    |> Enum.reduce({[], 0}, fn head, {kept, total} ->
      bytes = head.head_size_bytes || head.volume_bytes

      if total + bytes <= @linux_listed_bytes, do: {[head | kept], total + bytes}, else: {kept, total}
    end)
    |> elem(0)
    |> Enum.reverse()
  end

  defp within_listed_bytes(_platform, heads), do: heads

  defp active_accounts(candidates, active_since) do
    for %{volume: volume, last_used_at: last_used_at} <- candidates,
        DateTime.compare(last_used_at, active_since) != :lt,
        into: MapSet.new(),
        do: volume.account_id
  end

  @doc "The key `VolumePlacement` places an account's repository by."
  def placement_key({account_id, repository}), do: "#{account_id}/#{repository}"

  # The most jobs of each account's repository that held a volume use on
  # `node_names` at the same time over the week: a sweep over every job's span,
  # from its first use's allocation to the later of its last use's end and the
  # job's completion. A host that cannot give a job its cached checkout ends
  # that use at once, so without the completion a job that ran cold counted as
  # no time at all: on 2026-12-16 a new account's repository measured a macOS
  # peak of 2 where its jobs ran 4 at a time, so placement gave it 3 of 38 hosts.
  defp peak_concurrency(platform, node_names, since, now) do
    jobs =
      from(u in Usage,
        join: v in Volume,
        on: v.id == u.volume_id,
        left_join: j in WorkflowJob,
        on: j.workflow_job_id == u.workflow_job_id and j.account_id == v.account_id,
        where:
          u.node_name in ^node_names and u.inserted_at >= ^since and u.inserted_at <= ^now and v.platform == ^platform and
            is_nil(v.deleted_at),
        group_by: [v.account_id, v.repository, u.workflow_job_id],
        select: %{
          account_id: v.account_id,
          repository: v.repository,
          started_at: type(min(u.inserted_at), :utc_datetime),
          ended_at:
            type(
              fragment(
                "greatest(?, ?)",
                max(
                  coalesce(
                    u.finished_at,
                    coalesce(u.deleted_at, coalesce(u.last_reported_at, type(u.inserted_at, :utc_datetime_usec)))
                  )
                ),
                max(j.completed_at)
              ),
              :utc_datetime_usec
            )
        }
      )

    starts =
      from(j in subquery(jobs),
        select: %{
          account_id: j.account_id,
          repository: j.repository,
          at: type(j.started_at, :utc_datetime_usec),
          delta: 1
        }
      )

    ends =
      from(j in subquery(jobs), select: %{account_id: j.account_id, repository: j.repository, at: j.ended_at, delta: -1})

    levels =
      from(e in subquery(union_all(starts, ^ends)),
        select: %{
          account_id: e.account_id,
          repository: e.repository,
          level:
            over(sum(e.delta),
              partition_by: [e.account_id, e.repository],
              order_by: [asc: e.at, desc: e.delta]
            )
        }
      )

    from(l in subquery(levels),
      group_by: [l.account_id, l.repository],
      select: {{l.account_id, l.repository}, type(max(l.level), :integer)}
    )
    |> Repo.all()
    |> Map.new()
  end

  defp prefetch_reasons(candidates, idle_since, recent_since) do
    {prewarm, rest} =
      Enum.split_with(candidates, fn candidate ->
        candidate.runs >= @prewarm_runs and DateTime.compare(candidate.last_used_at, idle_since) != :gt
      end)

    {prewarm, Enum.filter(rest, &(DateTime.compare(&1.last_used_at, recent_since) != :lt))}
  end

  # Each account's most recently used volume first: those are the keys its next
  # jobs attach, ahead of keys it stopped using.
  defp listed_heads(candidates, reason, limit) do
    candidates
    |> Enum.group_by(& &1.volume.account_id)
    |> Enum.map(fn {_account_id, volumes} -> Enum.sort_by(volumes, &DateTime.to_unix(&1.last_used_at), :desc) end)
    |> Enum.sort_by(fn [latest | _] -> {-DateTime.to_unix(latest.last_used_at), latest.volume.account_id} end)
    |> take_turns()
    |> Stream.flat_map(&prefetch_head(&1.volume))
    |> Stream.map(&Map.put(&1, :reason, reason))
    |> Enum.take(limit)
  end

  defp prefetch_head(%Volume{key: @checkout_key, default_branch: branch} = volume) when is_binary(branch) do
    for url <- List.wrap(checkout_clone_url(volume)), head <- head_identity(volume) do
      Map.merge(head, %{
        kind: @checkout_key,
        checkout_generation: volume.generation,
        clone_url: url,
        default_branch: branch,
        uid: volume.uid,
        volume_key: checkout_volume_key(volume.id),
        format: if(volume.format == "asif", do: "asif")
      })
    end
  end

  defp prefetch_head(%Volume{key: @checkout_key}), do: []
  defp prefetch_head(volume), do: head_identity(volume)

  # A GitHub checkout clones from github.com, an API job's from the URL it named.
  defp checkout_clone_url(%Volume{provider: "github", repository: repository}), do: "https://github.com/" <> repository
  defp checkout_clone_url(%Volume{provider: "api", clone_url: url}), do: url
  defp checkout_clone_url(_volume), do: nil

  # Stable across clears, so a host can drop the copies of a cleared generation.
  defp checkout_volume_key(volume_id), do: :sha256 |> :crypto.hash(volume_id) |> Base.encode16(case: :lower)

  defp take_turns([]), do: []

  defp take_turns(lists), do: Enum.map(lists, &hd/1) ++ take_turns(for [_ | rest] <- lists, rest != [], do: rest)

  defp head_identity(volume) do
    with %{generation: generation, tree_digest: digest, content_digest: content}
         when generation > 0 and is_binary(digest) and is_binary(content) <-
           VolumeHeads.get_head(volume.account_id, storage_name(volume)),
         %Usage{} = saved_head <-
           Repo.one(
             from(u in Usage,
               where:
                 u.volume_id == ^volume.id and u.generation == ^volume.generation and
                   u.published_generation == ^generation and u.status == "published",
               limit: 1
             )
           ) do
      [
        %{
          kind: "custom",
          id: saved_head.id,
          account_id: volume.account_id,
          scope: scope(volume),
          generation: generation,
          image_digest: digest,
          content_digest: content,
          volume_bytes: saved_volume_bytes(volume.key, saved_head),
          head_size_bytes: saved_head.size_bytes
        }
      ]
    else
      _ -> []
    end
  end

  # HEAD arbitration, immutable objects, checksums and delayed reclamation live
  # in `Runners`. The volume lock also serializes clearing with publication.
  def image(node, id, params) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         %Usage{} = usage <- image_usage(id, node, params) do
      fn ->
        volume = Repo.one!(from(v in Volume, where: v.id == ^usage.volume_id, lock: "FOR UPDATE"))
        usage = Repo.get!(Usage, id)
        volume = expire_locked(volume, DateTime.utc_now())
        image_action(volume, usage, params)
      end
      |> Repo.transaction()
      |> finish_image_action()
    else
      _ -> {:error, :not_found}
    end
  end

  # Assembling or aborting a multipart upload runs after the transaction, so a
  # slow storage call never holds the volume lock.
  defp finish_image_action({:ok, {:storage, call}}), do: call.()
  defp finish_image_action(result), do: result

  # Retaining a master and downloading a saved master only read the lineage, so a
  # host may name a use allocated elsewhere: the server lists HEADs for hosts to
  # prefetch under the use that published them. Writes stay bound to the node.
  defp image_usage(id, _node, %{"operation" => operation}) when operation in ["retain", "download"],
    do: Repo.get(Usage, id)

  defp image_usage(id, node, _params), do: Repo.get_by(Usage, id: id, node_name: node)

  # A host validates each local master against the HEAD. The HEAD digests let it
  # name the newer master it can refresh into before discarding the stale one.
  defp image_action(volume, usage, %{"operation" => "retain"}) do
    if usage.generation != volume.generation or not is_nil(volume.deleted_at), do: Repo.rollback(:conflict)

    case VolumeHeads.get_head(volume.account_id, storage_name(volume)) do
      nil -> %{generation: 0}
      head -> %{generation: head.generation, image_digest: head.tree_digest, content_digest: head.content_digest}
    end
  end

  # A host holding a master of this lineage may refresh it to the current HEAD,
  # named by its generation, even after the use that installed it has finished.
  # Clearing bumps the lineage and still fails with a conflict.
  defp image_action(volume, usage, %{"operation" => "download", "generation" => generation})
       when is_integer(generation) and generation > 0 and generation != usage.base_generation do
    if usage.generation != volume.generation or not is_nil(volume.deleted_at), do: Repo.rollback(:conflict)
    head_download(volume, generation)
  end

  # A host restores a checkout HEAD in the background, possibly after the job that
  # asked for it is gone, so the use only has to name the current lineage.
  defp image_action(%Volume{key: @checkout_key} = volume, usage, %{"operation" => "download"}) do
    if usage.base_generation == 0 or usage.generation != volume.generation or not is_nil(volume.deleted_at),
      do: Repo.rollback(:conflict)

    head_download(volume, usage.base_generation)
  end

  defp image_action(volume, usage, %{"operation" => "download"}) do
    if not is_nil(usage.deleted_at) or usage.generation != volume.generation or not is_nil(volume.deleted_at),
      do: Repo.rollback(:conflict)

    if usage.base_generation == 0 do
      %{generation: 0}
    else
      case Runners.volume_master_download_url(
             volume.account_id,
             storage_name(volume),
             usage.image_digest,
             usage.content_digest
           ) do
        {:ok, url} -> %{download_url: url, generation: usage.base_generation, content_digest: usage.content_digest}
        _ -> Repo.rollback(:unavailable)
      end
    end
  end

  # A finished Docker job's guest merged its data root with the head another job
  # saved since it was mounted, so the use takes that head as its base and its
  # publication fast-forwards it. Only a successful job's use that may still
  # publish moves, and only onto the lineage's current head.
  defp image_action(%Volume{key: @docker_key} = volume, usage, %{
         "operation" => "rebase",
         "generation" => generation,
         "image_digest" => digest,
         "content_digest" => content
       })
       when is_integer(generation) and generation > 0 do
    if not valid_image_digests?(digest, content), do: Repo.rollback(:invalid_digest)

    if not rebase_viable?(volume, usage, generation), do: Repo.rollback(:conflict)

    case VolumeHeads.get_head(volume.account_id, storage_name(volume)) do
      %{generation: ^generation, content_digest: ^content} ->
        Repo.update!(Ecto.Changeset.change(usage, base_generation: generation, parent_id: volume.head_id))
        %{generation: generation}

      _ ->
        Repo.rollback(:conflict)
    end
  end

  # A host that gives up on a multipart upload discards its parts. Nothing about
  # the use matters: the upload names an object only this use could publish.
  defp image_action(volume, _usage, %{
         "operation" => "abort",
         "image_digest" => digest,
         "content_digest" => content,
         "upload_id" => upload_id
       }) do
    if not valid_image_digests?(digest, content), do: Repo.rollback(:invalid_digest)
    account_id = volume.account_id
    name = storage_name(volume)

    {:storage,
     fn ->
       case Runners.abort_volume_master_upload(account_id, name, digest, content, upload_id) do
         :ok -> {:ok, %{}}
         :error -> {:error, :unavailable}
       end
     end}
  end

  defp image_action(
         %Volume{key: @checkout_key} = volume,
         usage,
         %{"operation" => operation, "image_digest" => digest, "content_digest" => content} = params
       )
       when operation in @publication_operations do
    if not valid_image_digests?(digest, content), do: Repo.rollback(:invalid_digest)
    checkout_publish(volume, usage, params)
  end

  defp image_action(
         volume,
         usage,
         %{"operation" => operation, "image_digest" => digest, "content_digest" => content} = params
       )
       when operation in @publication_operations do
    if not valid_image_digests?(digest, content), do: Repo.rollback(:invalid_digest)

    cond do
      retired_image?(volume, usage) ->
        Repo.rollback(:conflict)

      published_image?(usage, digest, content) ->
        %{generation: usage.published_generation}

      not usage.can_publish or usage.status in ["published", "discarded"] ->
        Repo.rollback(:conflict)

      true ->
        if build_outcome(volume, usage) != :success, do: Repo.rollback(:conflict)
        image_publish(volume, usage, operation, digest, content, params)
    end
  end

  defp image_action(_, _, _), do: Repo.rollback(:invalid_request)

  defp rebase_viable?(volume, usage, generation) do
    not retired_image?(volume, usage) and usage.can_publish and usage.status not in ["published", "discarded"] and
      generation > usage.base_generation and build_outcome(volume, usage) == :success
  end

  # The host builds a checkout master from exports it verified itself, so the job's
  # outcome and the use's state after the job do not matter: the use only names
  # the lineage and the HEAD the master fast-forwards, once. Only a default-branch
  # job's master moves an existing HEAD; another job with a writer branch can only
  # publish the lineage's first one.
  defp checkout_publish(
         volume,
         usage,
         %{"operation" => operation, "image_digest" => digest, "content_digest" => content} = params
       ) do
    cond do
      usage.generation != volume.generation or not is_nil(volume.deleted_at) ->
        Repo.rollback(:conflict)

      published_image?(usage, digest, content) ->
        %{generation: usage.published_generation}

      usage.status == "published" ->
        Repo.rollback(:conflict)

      not usage.writer_default_branch and (usage.base_generation != 0 or is_nil(usage.writer_branch)) ->
        Repo.rollback(:conflict)

      true ->
        image_publish(volume, usage, operation, digest, content, params)
    end
  end

  defp head_download(volume, generation) do
    name = storage_name(volume)

    case VolumeHeads.get_head(volume.account_id, name) do
      %{generation: ^generation, content_digest: content} = head when is_binary(content) ->
        case Runners.volume_master_download_url(volume.account_id, name, head.tree_digest, content) do
          {:ok, url} -> %{download_url: url, generation: generation, content_digest: content}
          _ -> Repo.rollback(:unavailable)
        end

      _ ->
        Repo.rollback(:conflict)
    end
  end

  defp valid_image_digests?(digest, content) do
    is_binary(digest) and Regex.match?(~r/\A[a-f0-9]{40}\z/, digest) and
      is_binary(content) and Regex.match?(~r/\A[a-f0-9]{64}\z/, content)
  end

  defp retired_image?(volume, usage) do
    usage.generation != volume.generation or not is_nil(volume.deleted_at) or not is_nil(usage.deleted_at)
  end

  defp published_image?(usage, digest, content) do
    usage.status == "published" and usage.image_digest == digest and usage.content_digest == content
  end

  defp image_publish(volume, usage, "upload", digest, content, params) do
    name = upload_viable!(volume, usage)

    multipart =
      if params["multipart"] == true,
        do: Runners.start_volume_master_upload(volume.account_id, name, digest, content),
        else: :unsupported

    case multipart do
      {:ok, upload_id} -> %{upload_id: upload_id}
      :unsupported -> single_upload(volume, name, digest, content)
      :error -> Repo.rollback(:unavailable)
    end
  end

  # Asking for the next parts' links checks the lineage again, so a host stops
  # sending an archive another job's publication already superseded.
  defp image_publish(volume, usage, "upload_parts", digest, content, params) do
    name = upload_viable!(volume, usage)

    with upload_id when is_binary(upload_id) <- params["upload_id"],
         {:ok, sums} <- part_sums(params["parts"]),
         {:ok, parts} <- Runners.volume_master_part_urls(volume.account_id, name, digest, content, upload_id, sums) do
      %{parts: parts}
    else
      :error -> Repo.rollback(:unavailable)
      _ -> Repo.rollback(:invalid_request)
    end
  end

  defp image_publish(volume, usage, "complete", digest, content, params) do
    name = upload_viable!(volume, usage)
    account_id = volume.account_id

    with upload_id when is_binary(upload_id) <- params["upload_id"],
         {:ok, parts} <- uploaded_parts(params["parts"]) do
      {:storage,
       fn ->
         case Runners.complete_volume_master_upload(account_id, name, digest, content, upload_id, parts) do
           :ok -> {:ok, %{}}
           :error -> {:error, :unavailable}
         end
       end}
    else
      _ -> Repo.rollback(:invalid_request)
    end
  end

  defp image_publish(volume, usage, "publish", digest, content, params) do
    case Runners.report_volume_head(
           volume.account_id,
           storage_name(volume),
           usage.node_name,
           digest,
           usage.base_generation,
           content
         ) do
      {:ok, generation} ->
        Repo.update!(
          Ecto.Changeset.change(usage,
            status: "published",
            finished_at: DateTime.utc_now(),
            published_generation: generation,
            image_digest: digest,
            content_digest: content
          )
        )

        update_saved_head(volume, head_id: usage.id, paths: reported_paths(params["paths"]))
        %{generation: generation}

      :conflict ->
        # Commit the orphan tracking from report_volume_head, even on rejection.
        discard(usage, DateTime.utc_now())
        %{conflict: true}

      _ ->
        Repo.rollback(:unavailable)
    end
  end

  # The spellings the published branch's `.tuist-paths` records. A host that
  # does not report them, or reports more than it may, leaves them unknown.
  defp reported_paths(paths) when is_list(paths) and length(paths) <= @max_volume_paths do
    if Enum.all?(paths, &(is_binary(&1) and byte_size(&1) in 1..@max_volume_path_bytes and String.valid?(&1))),
      do: Enum.uniq(paths)
  end

  defp reported_paths(_paths), do: nil

  defp upload_viable!(volume, usage) do
    name = storage_name(volume)

    if not Runners.fast_forward_viable?(volume.account_id, name, usage.base_generation) or
         (cold?(volume, usage) and not cold_publish?(volume, usage)),
       do: Repo.rollback(:conflict)

    name
  end

  defp single_upload(volume, name, digest, content) do
    case Runners.volume_master_upload_url(volume.account_id, name, digest, content) do
      {:ok, url, checksum} ->
        Runners.track_volume_master_upload(volume.account_id, name, digest, content)
        %{upload_url: url, checksum_sha256: checksum}

      _ ->
        Repo.rollback(:unavailable)
    end
  end

  # Each part names the base64 MD5 of its bytes, which its link is signed for.
  defp part_sums(parts) when is_list(parts) and parts != [] and length(parts) <= @max_part_links do
    sums =
      Enum.map(parts, fn
        %{"part_number" => number, "content_md5" => sum} when is_integer(number) and number in 1..@max_parts ->
          if is_binary(sum) and Regex.match?(~r/\A[A-Za-z0-9+\/]{22}==\z/, sum), do: {number, sum}

        _ ->
          nil
      end)

    if Enum.all?(sums) and length(Enum.uniq_by(sums, &elem(&1, 0))) == length(sums),
      do: {:ok, sums},
      else: :invalid
  end

  defp part_sums(_parts), do: :invalid

  defp uploaded_parts(parts) when is_list(parts) and parts != [] and length(parts) <= @max_parts do
    parsed =
      Enum.map(parts, fn
        %{"part_number" => number, "etag" => etag}
        when is_integer(number) and number in 1..@max_parts and is_binary(etag) and etag != "" and
               byte_size(etag) <= 256 ->
          {number, etag}

        _ ->
          nil
      end)

    if Enum.all?(parsed) and length(Enum.uniq_by(parsed, &elem(&1, 0))) == length(parsed),
      do: {:ok, Enum.sort_by(parsed, &elem(&1, 0))},
      else: :invalid
  end

  defp uploaded_parts(_parts), do: :invalid

  defp discard(usage, now) do
    Repo.update!(Ecto.Changeset.change(usage, status: "discarded", finished_at: usage.finished_at || now))
    %{action: "delete"}
  end

  defp mark_deleted!(usage, now, changes) do
    if is_nil(usage.deleted_at), do: record_measurement(usage, %{size_bytes: 0, capacity_bytes: 0}, now, true)

    Repo.update!(
      Ecto.Changeset.change(
        usage,
        Keyword.merge(
          [
            deleted_at: usage.deleted_at || now,
            finished_at: usage.finished_at || now,
            status: if(usage.status == "published", do: "published", else: "discarded")
          ],
          changes
        )
      )
    )
  end

  defp record_measurement(usage, metrics, now, deleted) do
    Repo.insert!(%Measurement{
      usage_id: usage.id,
      size_bytes: metrics.size_bytes,
      capacity_bytes: metrics.capacity_bytes,
      observed_at: now,
      deleted: deleted
    })
  end

  # Call while holding the volume lock, in the same transaction as the HEAD change.
  defp update_saved_head(volume, changes, now \\ DateTime.utc_now()) do
    updated = Repo.update!(Ecto.Changeset.change(volume, changes))
    record_saved_size(updated, now)
    updated
  end

  defp record_saved_size(volume, now \\ DateTime.utc_now()) do
    size = if volume.head_id, do: Repo.get!(Usage, volume.head_id).size_bytes, else: 0

    previous =
      Repo.one(
        from(s in SavedSize, where: s.volume_id == ^volume.id, order_by: [desc: s.observed_at, desc: s.id], limit: 1)
      )

    if is_nil(previous) or previous.size_bytes != size do
      Repo.insert!(%SavedSize{volume_id: volume.id, size_bytes: size, observed_at: now})
    end
  end

  @doc "Hourly saved-cache sizes, seeded by the last observation before the range."
  def saved_size_history(account_id, volume_id, {start, finish}) do
    # At most 2,162 indexed lookups for the dashboard's maximum 90-day range.
    # Missing history stays absent; a recorded unknown size stays NULL.
    %{rows: rows} =
      Repo.query!(
        """
        WITH points AS (
          SELECT generate_series($3::timestamptz, $4::timestamptz, interval '1 hour') AS at
          UNION SELECT $4::timestamptz
        )
        SELECT p.at, s.size_bytes
        FROM runner_cache_volumes v
        CROSS JOIN points p
        JOIN LATERAL (
          SELECT size_bytes FROM runner_cache_volume_saved_sizes
          WHERE volume_id = v.id AND observed_at <= p.at
          ORDER BY observed_at DESC, id DESC LIMIT 1
        ) s ON true
        WHERE v.account_id = $1 AND v.id = $2
        ORDER BY p.at
        """,
        [account_id, Ecto.UUID.dump!(volume_id), start, finish]
      )

    Enum.map(rows, fn [at, size] -> %{at: at, used_bytes: size} end)
  end

  def get(account_id, id) do
    case Ecto.UUID.cast(id) do
      {:ok, id} -> Repo.get_by(Volume, id: id, account_id: account_id)
      _ -> nil
    end
  end

  def delete(account_id, id) do
    mutate(account_id, id, fn volume ->
      Runners.clear_volume_master(volume.account_id, storage_name(volume))
      [generation: volume.generation + 1, head_id: nil, deleted_at: DateTime.utc_now()]
    end)
  end

  defp mutate(account_id, id, changes) do
    case Ecto.UUID.cast(id) do
      {:ok, id} ->
        Repo.transaction(fn ->
          case Repo.one(from(v in Volume, where: v.id == ^id and v.account_id == ^account_id, lock: "FOR UPDATE")) do
            nil -> Repo.rollback(:not_found)
            volume -> update_saved_head(volume, changes.(volume))
          end
        end)

      _ ->
        {:error, :not_found}
    end
  end

  def list(account_id, search \\ "", page \\ 1, opts \\ []) do
    query = inventory_query(account_id, search, opts)
    page_size = Keyword.get(opts, :page_size, 20)
    query = sort_volumes(query, account_id, opts)
    volumes = Repo.all(from(v in query, limit: ^(page_size + 1), offset: ^((page - 1) * page_size)))
    ids = Enum.map(volumes, & &1.id)
    %{volumes: Enum.take(volumes, page_size), more?: length(volumes) > page_size, stats: statistics(ids)}
  end

  def count(account_id, search \\ "", opts \\ []) do
    Repo.aggregate(inventory_query(account_id, search, opts), :count)
  end

  defp inventory_query(account_id, search, opts) do
    query =
      from(v in Volume,
        where: v.account_id == ^account_id and is_nil(v.deleted_at)
      )

    query =
      if search == "",
        do: query,
        else: where(query, [v], ilike(v.key, ^"%#{search}%") or ilike(v.repository, ^"%#{search}%"))

    query = if name = opts[:name], do: where(query, [v], v.key == ^name), else: query
    if repository = opts[:repository], do: where(query, [v], v.repository == ^repository), else: query
  end

  def history_count(account_id, volume_id) do
    Repo.aggregate(
      from(u in Usage,
        join: v in Volume,
        on: v.id == u.volume_id,
        where: v.account_id == ^account_id and v.id == ^volume_id
      ),
      :count
    )
  end

  defp sort_volumes(query, account_id, opts) do
    direction = if Keyword.get(opts, :sort_order) == "asc", do: :asc_nulls_last, else: :desc_nulls_last

    case Keyword.get(opts, :sort_by, "last_used") do
      size when size in ["used_space", "capacity"] ->
        sizes =
          from(u in Usage,
            join: v in Volume,
            on: v.id == u.volume_id,
            where: v.account_id == ^account_id,
            group_by: u.volume_id,
            select: %{
              volume_id: u.volume_id,
              copies: filter(count(u.id), is_nil(u.deleted_at)),
              used_space: filter(sum(u.size_bytes), is_nil(u.deleted_at)),
              capacity: filter(sum(u.capacity_bytes), is_nil(u.deleted_at))
            }
          )

        value =
          if size == "used_space" do
            dynamic(
              [v, s],
              fragment(
                "CASE WHEN ? = 0 OR (? IS NULL AND ? IS NULL AND ? IS NULL) THEN 0 ELSE ? END",
                s.copies,
                v.head_id,
                v.deleted_at,
                s.used_space,
                s.used_space
              )
            )
          else
            dynamic([v, s], fragment("CASE WHEN ? = 0 THEN 0 ELSE ? END", s.copies, s.capacity))
          end

        query
        |> join(:left, [v], s in subquery(sizes), on: s.volume_id == v.id)
        |> order_by(^[{direction, value}])
        |> order_by([v], asc: v.id)

      column ->
        field =
          case column do
            "volume" -> :key
            "repository" -> :repository
            _ -> :last_used_at
          end

        order_by(query, ^[{direction, field}, {:asc, :id}])
    end
  end

  def statistics(ids) do
    since = DateTime.add(DateTime.utc_now(), -30 * 24 * 60 * 60)

    from(u in Usage,
      join: v in Volume,
      on: v.id == u.volume_id,
      where: u.volume_id in ^ids,
      group_by: u.volume_id,
      select:
        {u.volume_id,
         %{
           saved_bytes: type(filter(max(u.size_bytes), u.id == v.head_id), :integer),
           saved_capacity_bytes: type(filter(max(u.capacity_bytes), u.id == v.head_id), :integer),
           head_volume_bytes: type(filter(max(u.volume_bytes), u.id == v.head_id), :integer),
           uses: filter(count(u.id), not is_nil(u.attached_at) and u.inserted_at >= ^since),
           hits: filter(count(u.id), u.warm == true and u.inserted_at >= ^since),
           active: filter(count(u.id), is_nil(u.finished_at) and is_nil(u.deleted_at)),
           retained_bytes: type(filter(sum(u.size_bytes), is_nil(u.deleted_at)), :integer),
           retained_capacity_bytes: type(filter(sum(u.capacity_bytes), is_nil(u.deleted_at)), :integer),
           unmeasured_copies: filter(count(u.id), is_nil(u.deleted_at) and is_nil(u.size_bytes)),
           unmeasured_capacity_copies: filter(count(u.id), is_nil(u.deleted_at) and is_nil(u.capacity_bytes)),
           retained_copies: filter(count(u.id), is_nil(u.deleted_at)),
           reported_at: max(u.last_reported_at),
           attach_ms: filter(avg(u.attach_ms), not is_nil(u.attached_at) and u.inserted_at >= ^since)
         }}
    )
    |> Repo.all()
    |> Map.new()
  end

  # Account totals deliberately ignore the list's search and pagination.
  def storage_summary(account_id) do
    Repo.one(
      from(u in Usage,
        join: v in Volume,
        on: v.id == u.volume_id,
        where: v.account_id == ^account_id and is_nil(u.deleted_at),
        select: %{
          volumes: count(v.id, :distinct),
          retained_copies: count(u.id),
          retained_bytes: sum(u.size_bytes),
          retained_capacity_bytes: sum(u.capacity_bytes),
          unmeasured_copies: filter(count(u.id), is_nil(u.size_bytes)),
          unmeasured_capacity_copies: filter(count(u.id), is_nil(u.capacity_bytes))
        }
      )
    )
  end

  # Roll up per-copy changes before summing: summing measurement rows would count
  # every historical report as additional storage. Older reports seed the window.
  def storage_history(account_id, period \\ DateTime.utc_now(), volume_id \\ nil)

  def storage_history(account_id, %DateTime{} = now, volume_id) do
    storage_history(account_id, {DateTime.add(now, -7, :day), now}, volume_id)
  end

  def storage_history(account_id, {%DateTime{} = start, %DateTime{} = now}, volume_id) do
    result =
      Ecto.Adapters.SQL.query!(
        Repo,
        """
        WITH measurements AS (
          SELECT m.id, m.usage_id, u.volume_id, m.observed_at,
            CASE WHEN m.deleted THEN 0 ELSE COALESCE(m.size_bytes, 0) END AS used,
            CASE WHEN m.deleted THEN 0 ELSE COALESCE(m.capacity_bytes, 0) END AS capacity,
            CASE WHEN m.deleted THEN 0 ELSE 1 END AS copies,
            CASE WHEN NOT m.deleted AND m.size_bytes IS NOT NULL THEN 1 ELSE 0 END AS measured_used,
            CASE WHEN NOT m.deleted AND m.capacity_bytes IS NOT NULL THEN 1 ELSE 0 END AS measured_capacity
          FROM runner_cache_volume_measurements m
          JOIN runner_cache_volume_uses u ON u.id = m.usage_id
          JOIN runner_cache_volumes v ON v.id = u.volume_id
          WHERE v.account_id = $1 AND m.observed_at <= $2 AND ($4::uuid IS NULL OR v.id = $4::uuid)
          UNION ALL
          SELECT 0, u.id, u.volume_id, u.inserted_at, 0, 0, 1, 0, 0
          FROM runner_cache_volume_uses u
          JOIN runner_cache_volumes v ON v.id = u.volume_id
          WHERE v.account_id = $1 AND u.inserted_at <= $2 AND ($4::uuid IS NULL OR v.id = $4::uuid)
        ), changes AS (
          SELECT volume_id, CASE WHEN observed_at <= $3 THEN $3::timestamptz
            ELSE LEAST($2::timestamptz, date_trunc('hour', observed_at) + interval '1 hour') END AS bucket,
            used - LAG(used, 1, 0::bigint) OVER copy AS used,
            capacity - LAG(capacity, 1, 0::bigint) OVER copy AS capacity,
            copies - LAG(copies, 1, 0) OVER copy AS copies,
            measured_used - LAG(measured_used, 1, 0) OVER copy AS measured_used,
            measured_capacity - LAG(measured_capacity, 1, 0) OVER copy AS measured_capacity
          FROM measurements
          WINDOW copy AS (PARTITION BY usage_id ORDER BY observed_at, id)
        ), volume_hours AS (
          SELECT volume_id, bucket, SUM(used) AS used, SUM(capacity) AS capacity,
            SUM(copies) AS copies, SUM(measured_used) AS measured_used,
            SUM(measured_capacity) AS measured_capacity
          FROM changes GROUP BY volume_id, bucket
        ), volume_totals AS (
          SELECT *, SUM(copies) OVER (PARTITION BY volume_id ORDER BY bucket) AS retained
          FROM volume_hours
        ), volume_changes AS (
          SELECT *, (CASE WHEN retained > 0 THEN 1 ELSE 0 END) -
            LAG(CASE WHEN retained > 0 THEN 1 ELSE 0 END, 1, 0)
              OVER (PARTITION BY volume_id ORDER BY bucket) AS volumes
          FROM volume_totals
        ), hourly AS (
          SELECT bucket, SUM(used) AS used, SUM(capacity) AS capacity,
            SUM(copies) AS copies, SUM(measured_used) AS measured_used,
            SUM(measured_capacity) AS measured_capacity, SUM(volumes) AS volumes
          FROM volume_changes GROUP BY bucket
        )
        SELECT bucket, (SUM(used) OVER timeline)::bigint, (SUM(capacity) OVER timeline)::bigint,
          (SUM(copies) OVER timeline)::bigint, (SUM(measured_used) OVER timeline)::bigint,
          (SUM(measured_capacity) OVER timeline)::bigint, (SUM(volumes) OVER timeline)::bigint
        FROM hourly
        WINDOW timeline AS (ORDER BY bucket)
        ORDER BY bucket
        """,
        [
          account_id,
          now,
          start,
          if(volume_id, do: Ecto.UUID.dump!(volume_id))
        ]
      )

    points =
      Enum.map(result.rows, fn [at, used, capacity, copies, measured_used, measured_capacity, volumes] ->
        %{
          at: at,
          volumes: volumes,
          unmeasured_copies: copies - measured_used,
          unmeasured_capacity_copies: copies - measured_capacity,
          used_bytes: if(copies > 0 and measured_used == 0, do: nil, else: used),
          capacity_bytes: if(copies > 0 and measured_capacity == 0, do: nil, else: capacity)
        }
      end)

    case List.last(points) do
      nil -> []
      last -> if DateTime.before?(last.at, now), do: points ++ [%{last | at: now}], else: points
    end
  end

  def usage_analytics(account_id, period), do: usage_analytics(account_id, nil, period)

  @doc """
  Mounts in `period` per hour or day, and how many reused saved data: the
  account's or one volume's. A Docker data root its guest formatted empty
  because it could not mount the saved one counts as a miss.
  """
  def usage_analytics(account_id, volume_id, {start, finish}) do
    {bucket, seconds} = if DateTime.diff(finish, start) <= 2 * 86_400, do: {"hour", 3600}, else: {"day", 86_400}

    mounts =
      from(u in Usage,
        join: v in Volume,
        on: v.id == u.volume_id,
        where: v.account_id == ^account_id,
        where: u.attached_at >= ^start and u.attached_at <= ^finish,
        select: %{
          at: type(fragment("date_trunc(?, ? AT TIME ZONE 'UTC')", ^bucket, u.attached_at), :utc_datetime),
          warm: u.warm,
          reset: fragment("coalesce((?->>'reset')::boolean, false)", u.docker_images)
        }
      )

    mounts = if volume_id, do: where(mounts, [u, v], v.id == ^volume_id), else: mounts

    rows =
      Repo.all(
        from(u in subquery(mounts),
          group_by: u.at,
          select: %{
            at: u.at,
            uses: count(),
            hits: filter(count(), u.warm == true and not u.reset),
            known: count(u.warm)
          }
        )
      )

    by_bucket = Map.new(rows, &{DateTime.to_unix(&1.at), &1})
    first_bucket = div(DateTime.to_unix(start), seconds) * seconds
    last_bucket = div(DateTime.to_unix(finish), seconds) * seconds

    points =
      Enum.map(first_bucket..last_bucket//seconds, fn timestamp ->
        row = Map.get(by_bucket, timestamp, %{uses: 0, hits: 0, known: 0})
        at = DateTime.from_unix!(timestamp)

        %{
          at: if(DateTime.before?(at, start), do: start, else: at),
          uses: row.uses,
          hit_rate: if(row.known > 0, do: Float.round(row.hits / row.known * 100, 1))
        }
      end)

    uses = Enum.sum(Enum.map(rows, & &1.uses))
    hits = Enum.sum(Enum.map(rows, & &1.hits))
    known = Enum.sum(Enum.map(rows, & &1.known))
    %{points: points, uses: uses, hit_rate: if(known > 0, do: Float.round(hits / known * 100, 1))}
  end

  def size_history(account_id, volume_id, page \\ 1) do
    Repo.all(
      from(m in Measurement,
        join: u in Usage,
        on: u.id == m.usage_id,
        join: v in Volume,
        on: v.id == u.volume_id,
        where: v.account_id == ^account_id and v.id == ^volume_id,
        order_by: [desc: m.observed_at, desc: m.id],
        limit: 20,
        offset: ^((page - 1) * 20),
        select: %{measurement: m, workflow_job_id: u.workflow_job_id, workflow_run_id: u.workflow_run_id}
      )
    )
  end

  # Cross-tenant maintenance: prune deleted copies.
  def prune_history do
    threshold = DateTime.add(DateTime.utc_now(), -@history_retention_days, :day)
    Repo.delete_all(from(u in Usage, where: u.deleted_at < ^threshold))
    # Keep one baseline per volume so an unchanged cache survives the retention boundary.
    Repo.query!(
      """
      DELETE FROM runner_cache_volume_saved_sizes s
      WHERE s.observed_at < $1 AND s.id NOT IN (
        SELECT DISTINCT ON (volume_id) id FROM runner_cache_volume_saved_sizes
        WHERE observed_at < $1 ORDER BY volume_id, observed_at DESC, id DESC
      )
      """,
      [threshold]
    )

    :ok
  end

  def for_job(account_id, workflow_run_id, workflow_job_id) do
    Usage
    |> join(:inner, [u], v in Volume, on: v.id == u.volume_id)
    |> where(
      [u, v],
      v.account_id == ^account_id and u.workflow_run_id == ^workflow_run_id and
        u.workflow_job_id == ^workflow_job_id and not is_nil(u.attached_at)
    )
    |> distinct([u], u.volume_id)
    |> order_by([u], asc: u.volume_id, desc: u.attached_at, desc: u.id)
    |> preload([u, v], volume: v)
    |> Repo.all()
    |> Enum.sort_by(&{&1.volume.key, &1.volume.id})
  end

  def history(account_id, volume_id, page \\ 1, limit \\ 20) do
    Repo.all(
      from(u in Usage,
        join: v in Volume,
        on: v.id == u.volume_id,
        left_join: j in WorkflowJob,
        on:
          j.account_id == v.account_id and j.workflow_job_id == u.workflow_job_id and
            j.workflow_run_id == u.workflow_run_id,
        where: v.account_id == ^account_id and v.id == ^volume_id,
        order_by: [desc: u.inserted_at, desc: u.id],
        limit: ^limit,
        offset: ^((page - 1) * limit),
        select: %{u | job_name: j.job_name, workflow_name: j.workflow_name}
      )
    )
  end
end
