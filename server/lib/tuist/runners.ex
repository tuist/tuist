defmodule Tuist.Runners do
  @moduledoc """
  Customer-facing GitHub Actions runners on Tuist's Mac mini fleet.

  Architecture:

    * **One CRD: `RunnerPool`.** Helm-rendered, one CR per image
      variant (v1 ships a single `default` pool; adding a second
      image is a new entry in `runnersFleet.pools`). Each pool's
      `spec.dispatchLabel` is the runner label customers put in
      `runs-on` to route to it; the webhook handler matches
      `workflow_job.labels` against every pool's `dispatchLabel`.
      `spec.replicas` per pool sums to ≤ host count under the v1
      one-VM-per-host design choice.
    * **The Go controller's `RunnerPoolReconciler`** maintains
      each pool's Pods + per-Pod ServiceAccounts directly via
      owner refs — no `RunnerAssignment` CRD. Pod terminates →
      reconciler reaps the Pod + SA, then boots a replacement.
    * **Every account can use runners** on deployments that offer
      them (`Tuist.Environment.runners_available?/0`). Independent
      Linux and macOS vCPU/RAM budgets protect shared capacity from
      a single account consuming every runner.
    * **Postgres is the workflow_job lifecycle store.** One
      `runner_workflow_jobs` row per job (`Tuist.Runners.WorkflowJobs`,
      guarded compare-and-set transitions) next to the thin
      `runner_claims` claim lock — claim and lifecycle state commit in
      the same transaction. ClickHouse `runner_jobs` is the
      analytics/history replica fed by the transition outbox; it is
      never queried for OLTP correctness.

  Claim flow:

      1. pick_queued from the Postgres lifecycle table
      2. Claims.attempt/5 — atomic resource check + claim INSERT +
         lifecycle row queued → claimed, lost-race-safe by PK
      3. Jobs.record_claimed/3 — completion guard + observability
      4. mint JIT
      5. Claims.mark_running/2 + Jobs.record_running/2 once mint
         succeeds
      6. return 200 + JIT to the polling Pod

  On `workflow_job.completed`: Claims.delete + Jobs.complete.

  Recovery: `StaleClaimsWorker` releases claims older than 5
  minutes; `Claims.release/2` re-queues the lifecycle row in the
  same transaction so the next poll can pick the workflow_job up
  again.

  ## The runner shuffle

  GitHub binds a JIT runner to a label set, not to a job, so it
  routinely places job B on the Pod minted for job A. Both jobs move on
  the `workflow_job.in_progress` webhook, in the transaction that moves
  the claim (`Claims.record_execution/3`): A is detached and re-queued
  so another Pod can take it, and B starts on the Pod's slot. B has no
  other way in — it was never claimed here, so no mint transitions it,
  and GitHub announces nothing further about a job it has already
  started. `UnstartedExecutionsWorker` is the backstop for a delivery
  that never lands.

  The webhook arrives seconds after GitHub starts B, so dispatch can
  hand B to another Pod in between. That Pod's runner is idle and
  carries the same labels, so A moves onto its claim instead of the
  queue, and B's row moves off its stale handle onto the Pod running it.
  Re-queueing A there would reserve one Pod more than there are jobs.

  ## Who releases a claim, and why there is a backstop

  A claim is a reservation against the account's concurrency budget.
  Releasing it is attempted from several places, and all but the last
  are *edge*-triggered, meaning they act on an event that may never
  arrive:

    * `workflow_job.completed` webhook, keyed on the executing
      `runner_name` (`Claims.complete_by_runner_name/3`). Releases
      nothing when GitHub reports no runner, e.g. a job cancelled while
      queued, or one GitHub placed on a sibling runner.
    * The controller's pod-stopped POST
      (`Claims.release_by_pod_name/1`). Skipped entirely when the
      reaper deletes the Pod before the lifecycle reconciler observes
      it ending.
    * `StaleClaimsWorker`, keyed on the claim's `lifecycle_state`.
    * `OrphanedRunnersWorker`, keyed on the lifecycle row's `status`.

  Those last two are keyed on *different columns* that historically
  lived in different stores which could disagree, leaving a claim
  invisible to both sweeps at once — production held claims stranded
  that way for over ten days, silently consuming an account's budget.
  Both columns now live in Postgres and move transactionally, but the
  sweeps still cover different failure classes (stuck mid-mint vs
  runner never registered).

  `PodReconciliationWorker` is the level-triggered backstop and
  the only path that does not infer: it compares claims and open
  sessions against the Pods that actually exist, releasing or closing
  the ones whose Pod is gone, because both are capacity held by a Pod
  and neither survives the Pod. Prefer fixing a leak there
  over adding a fifth edge-keyed sweep; every one of those closes a
  slice and leaves a new blind spot at the intersections.

  GitHub repo-scoping is currently delegated to the GitHub default
  runner group (id=1), which allows every repo in the org. A
  per-account `runner_group_id` is a follow-up once multi-tenant
  onboarding makes per-repo scoping necessary.
  """

  alias Tuist.Accounts
  alias Tuist.FeatureFlags
  alias Tuist.GitHub.Client, as: GitHubClient
  alias Tuist.KeyValueStore
  alias Tuist.Kubernetes.Client, as: K8sClient
  alias Tuist.RemoteExecution.LearnedFloor
  alias Tuist.Runners.AirShare
  alias Tuist.Runners.Allowance
  alias Tuist.Runners.APIJobs
  alias Tuist.Runners.Bitrise
  alias Tuist.Runners.Buildkite
  alias Tuist.Runners.CacheGrant
  alias Tuist.Runners.CacheVolumes.Identity
  alias Tuist.Runners.Catalog
  alias Tuist.Runners.Claims
  alias Tuist.Runners.Concurrency
  alias Tuist.Runners.ConcurrencySizing
  alias Tuist.Runners.Dispatch
  alias Tuist.Runners.GitLab
  alias Tuist.Runners.ImageRollouts
  alias Tuist.Runners.Jobs
  alias Tuist.Runners.LearnedWarmFloors
  alias Tuist.Runners.MacosSandboxWarmPools
  alias Tuist.Runners.Profile
  alias Tuist.Runners.Profiles
  alias Tuist.Runners.QuietHosts
  alias Tuist.Runners.RunnerSessions
  alias Tuist.Runners.Sites
  alias Tuist.Runners.Telemetry
  alias Tuist.Runners.VolumeAffinities
  alias Tuist.Runners.VolumeHeads
  alias Tuist.Runners.VolumeMasterOrphans
  alias Tuist.Runners.Workers.AbortVolumeMasterUploadWorker
  alias Tuist.Runners.Workers.PruneVolumeMasterOrphanWorker
  alias Tuist.Runners.Workers.PruneVolumeMasterWorker
  alias Tuist.Runners.WorkflowJobs
  alias Tuist.Runners.WorkflowRuns
  alias Tuist.Storage
  alias Tuist.VCS

  require Logger

  @pool_label "tuist.dev/runner-pool"
  @owner_label "tuist.dev/runner-pool-owner"
  @account_label "tuist.dev/runner-account"

  # The owner label gates dispatch egress: the runners-namespace
  # NetworkPolicy admits only label-less (idle, polling) Pods to the
  # churning dispatch policy, so a claimed Pod's egress isn't perturbed
  # by a server rollout mid-job. A claimed Pod that never gets the
  # label stays in the idle policy and loses that protection, so the
  # stamp is retried to ride out a transient apiserver blip before
  # falling back to best-effort.
  @owner_label_stamp_attempts 3
  @owner_label_stamp_retry_backoff_ms 100
  @runner_name_max_length 64

  # The runners-controller stamps `tuist.dev/drain-eligible=true` on the
  # stale Pods it has selected to retire in the current roll wave, up to
  # a concurrency cap it derives from Pod readiness. The dispatch
  # endpoint 410s a stale Pod only when it carries this label, so the
  # rollout pace lives in the controller (which can see readiness and
  # bound how many nodes `tart pull` the new image at once) rather than
  # the server draining every stale Pod the moment its image diverges —
  # the open-loop time stagger this replaced drained on a fixed 30s
  # cadence that was far shorter than a multi-minute image pull.
  @operator_drain_label "tuist.dev/runner-operator-drain"
  @switched_image_annotation "tuist.dev/switched-image"
  @agent_image_annotation "tuist.dev/agent-image"
  @drain_eligible_label "tuist.dev/drain-eligible"
  @max_claim_attempts_per_dispatch 16
  @mint_hold_ttl to_timeout(minute: 1)
  @dispatch_hold_ttl to_timeout(minute: 30)
  # GitHub cancels a job that stays queued for a day, so no refused job
  # outlives this.
  @allowance_refusal_ttl to_timeout(day: 1)

  # Dispatch-time volume affinity. `pick_queued` fetches the K
  # oldest queued jobs; the server hands the polling runner the oldest one
  # whose account's master the node likely still holds, unless the queue head
  # has waited past the age tolerance, in which case the head goes out. All
  # three are configuration, tuned from the affinity outcome and queue-latency
  # telemetry rather than re-litigated here; the age tolerance is the precise
  # operational meaning of the hard rule that affinity never delays a job.
  @volume_affinity_top_k 20

  # Queue latency is not spent to buy cache warmth. Past this age the head is
  # handed out even when a resident candidate is queued behind it, which caps
  # any job's affinity-induced delay at the tolerance.
  #
  # This bounds REORDERING only, not warmth: `select_candidate/3` checks whether
  # the head's own account is resident before it checks the age, so an overdue
  # head still lands warm whenever its master is already on the node. What the
  # tolerance gives up is the narrower case of passing an older job over for a
  # younger resident one, and it gives it up exactly when the fleet is backed
  # up and throughput matters more than any single job's warmth.
  @volume_affinity_age_tolerance_seconds 30

  # The queued jobs the controller places new Pods for, each on a Node holding
  # its volumes.
  @preferred_node_candidates 5

  defp volume_affinity_top_k do
    Application.get_env(:tuist, :runner_volume_affinity_top_k, @volume_affinity_top_k)
  end

  defp volume_affinity_age_tolerance_seconds do
    Application.get_env(
      :tuist,
      :runner_volume_affinity_age_tolerance_seconds,
      @volume_affinity_age_tolerance_seconds
    )
  end

  defp macos_fleet?(fleet_name) do
    Catalog.fleet_platform(fleet_name) == :macos
  end

  # Both fleets keep custom cache volume masters on their hosts and advertise
  # them. A fleet of another platform holds no volume, so its queue is never
  # scored for one.
  defp volume_affinity_enabled?(fleet_name) do
    Catalog.fleet_platform(fleet_name) in [:macos, :linux]
  end

  # Presigned-URL lifetime for the cache-volume master archive. Comfortably
  # covers a job: the download is used at materialize, the upload at job end.
  @volume_master_url_ttl_seconds 6 * 60 * 60
  # Each batch of part links is signed when a host is about to send it.
  @volume_master_part_url_ttl_seconds 60 * 60
  # How long a completion waits for the assembled object to become readable,
  # within the host's 30-second request timeout.
  @volume_master_readable_attempts 20
  @volume_master_readable_interval_ms Application.compile_env(
                                        :tuist,
                                        [__MODULE__, :volume_master_readable_interval_ms],
                                        1_000
                                      )

  @doc """
  Mints a presigned PUT URL for the master object of `account_id`'s cache volume
  `volume_name`, keyed by `tree_digest` — the content-addressed, immutable key
  the runner uploads its
  promoted image to before bumping the HEAD. Called at promote time (not
  dispatch) because only then does the runner know the new inventory digest.

  `tree_digest` MUST be a 40-char SHA-1 hex string (the guest's inventory
  digest): that matches the guest's format and keeps the value a safe,
  traversal-free object-key component under the account's own prefix. Returns
  `:error` for an invalid account, volume or digest, or a URL that would target
  a non-public host (SSRF guard, the write-side twin of the download guard).

  `content_digest`, when the guest reports one (a 64-char SHA-256 hex of the
  image bytes it is about to PUT), is signed into the URL as an
  `x-amz-checksum-sha256` header so the object store verifies the received
  bytes at ingest — corruption in the uploader or on the wire fails the PUT
  instead of becoming the fleet's master. Returns `{:ok, url, checksum}` where
  `checksum` is the base64 value the guest MUST send as that header (the URL's
  signature covers it), or nil when nothing was signed (no digest reported, an
  invalid one, or a storage provider that cannot sign upload headers) — the
  guest then PUTs with no checksum header, the status quo.

  A reported content digest also goes into the object key (see
  `master_object_id/2`), so two promotes whose images share an inventory but
  differ in bytes upload distinct objects, and neither can overwrite the object
  the other's HEAD advertises.
  """
  def volume_master_upload_url(account_id, volume_name, tree_digest, content_digest \\ nil)

  def volume_master_upload_url(account_id, volume_name, tree_digest, content_digest)
      when is_integer(account_id) and is_binary(tree_digest) do
    if valid_inventory_digest?(tree_digest) and VolumeHeads.valid_storage_volume_name?(volume_name) do
      content_digest = reported_content_digest(content_digest)

      with {:ok, account} <- Accounts.get_account_by_id(account_id),
           key = volume_master_object_key(account_id, volume_name, master_object_id(tree_digest, content_digest)),
           {checksum, upload_opts} = upload_checksum_and_opts(account, content_digest),
           url when is_binary(url) <-
             Storage.generate_upload_url(key, account, upload_opts),
           true <- Tuist.URL.public_host_url?(url) do
        {:ok, url, checksum}
      else
        _ -> :error
      end
    else
      :error
    end
  rescue
    _ -> :error
  end

  def volume_master_upload_url(_account_id, _volume_name, _tree_digest, _content_digest), do: :error

  # The caller resolves the volume identity; no object key comes from a job.
  def volume_master_download_url(account_id, volume_name, digest, content_digest) do
    with true <- VolumeHeads.valid_storage_volume_name?(volume_name),
         true <- is_binary(digest) and valid_inventory_digest?(digest),
         content when is_binary(content) <- reported_content_digest(content_digest),
         {:ok, account} <- Accounts.get_account_by_id(account_id),
         key = volume_master_object_key(account_id, volume_name, master_object_id(digest, content)),
         url when is_binary(url) <-
           Storage.generate_download_url(key, account, expires_in: @volume_master_url_ttl_seconds),
         true <- Tuist.URL.public_host_url?(url) do
      {:ok, url}
    else
      _ -> :error
    end
  end

  def track_volume_master_upload(account_id, volume_name, digest, content_digest) do
    reclaim_rejected_master_upload(account_id, volume_name, master_object_id(digest, content_digest))
  end

  @doc """
  Starts a multipart upload of the master object `volume_master_upload_url/4`
  would sign a single PUT for, so a host sends a large archive in parts and
  retries only the parts that fail. Returns `{:ok, upload_id}`, `:unsupported`
  when the account's storage does not answer part uploads with the ETags a host
  completes the upload with (only S3-compatible storage does), or `:error`.

  The object is tracked like a single upload's, and the upload is aborted once
  its links expired, which is a no-op after completion: storage keeps the parts
  of an upload nobody completed indefinitely, and object listings never see them.
  """
  def start_volume_master_upload(account_id, volume_name, tree_digest, content_digest) do
    with {:ok, account, key} <- volume_master_upload_key(account_id, volume_name, tree_digest, content_digest),
         true <- Storage.supports_signed_upload_headers?(account) || :unsupported,
         {:ok, upload_id} <- Storage.multipart_start(key, account) do
      track_volume_master_upload(account_id, volume_name, tree_digest, content_digest)

      %{account_id: account_id, object_key: key, upload_id: upload_id}
      |> AbortVolumeMasterUploadWorker.new(schedule_in: @volume_master_url_ttl_seconds)
      |> Oban.insert!()

      {:ok, upload_id}
    else
      :unsupported -> :unsupported
      _ -> :error
    end
  end

  @doc """
  Signs a PUT link for each `{part_number, content_md5}` of the multipart upload
  `upload_id` of the master object. The part's base64 MD5 is signed into its link
  as `Content-MD5`, so storage accepts only the bytes the host hashed; a restore
  verifies the whole archive's SHA-256.
  """
  def volume_master_part_urls(account_id, volume_name, tree_digest, content_digest, upload_id, parts) do
    with true <- valid_upload_id?(upload_id),
         {:ok, account, key} <- volume_master_upload_key(account_id, volume_name, tree_digest, content_digest) do
      parts
      |> Enum.reduce_while({:ok, []}, fn {part_number, content_md5}, {:ok, links} ->
        url =
          Storage.multipart_generate_url(key, upload_id, part_number, account,
            expires_in: @volume_master_part_url_ttl_seconds,
            signed_headers: [{"content-md5", content_md5}]
          )

        if is_binary(url) and Tuist.URL.public_host_url?(url),
          do: {:cont, {:ok, [%{part_number: part_number, url: url} | links]}},
          else: {:halt, :error}
      end)
      |> case do
        {:ok, links} -> {:ok, Enum.reverse(links)}
        :error -> :error
      end
    else
      _ -> :error
    end
  end

  @doc """
  Assembles the master object from `parts` (`{part_number, etag}`) and returns
  `:ok` once the object can be read. Tigris answers a completion before the
  object is readable, by 2 to over 30 seconds for a 4 GiB object (2026-10-22),
  and a HEAD fast-forwarded to an unreadable object fails every download. A
  completion that is not readable within the wait is `:error`, which the host
  retries; completing a completed upload succeeds, or finds the upload gone and
  the object present.
  """
  def complete_volume_master_upload(account_id, volume_name, tree_digest, content_digest, upload_id, parts) do
    with true <- valid_upload_id?(upload_id),
         {:ok, account, key} <- volume_master_upload_key(account_id, volume_name, tree_digest, content_digest),
         result when result in [:ok, {:error, :multipart_upload_not_found}] <-
           Storage.multipart_complete_upload(key, upload_id, parts, account),
         true <- readable?(key, account, @volume_master_readable_attempts) do
      :ok
    else
      _ -> :error
    end
  end

  defp readable?(key, account, attempts) do
    cond do
      Storage.object_exists?(key, account) ->
        true

      attempts <= 1 ->
        false

      true ->
        Process.sleep(@volume_master_readable_interval_ms)
        readable?(key, account, attempts - 1)
    end
  end

  def abort_volume_master_upload(account_id, volume_name, tree_digest, content_digest, upload_id) do
    with true <- valid_upload_id?(upload_id),
         {:ok, account, key} <- volume_master_upload_key(account_id, volume_name, tree_digest, content_digest),
         :ok <- Storage.multipart_abort(key, upload_id, account) do
      :ok
    else
      _ -> :error
    end
  end

  def valid_upload_id?(upload_id), do: is_binary(upload_id) and byte_size(upload_id) in 1..1024

  defp volume_master_upload_key(account_id, volume_name, tree_digest, content_digest) do
    with true <- is_integer(account_id) and is_binary(tree_digest) and valid_inventory_digest?(tree_digest),
         true <- VolumeHeads.valid_storage_volume_name?(volume_name),
         content when is_binary(content) <- reported_content_digest(content_digest),
         {:ok, account} <- Accounts.get_account_by_id(account_id) do
      {:ok, account, volume_master_object_key(account_id, volume_name, master_object_id(tree_digest, content))}
    else
      _ -> :error
    end
  end

  def clear_volume_master(account_id, volume_name) do
    head = VolumeHeads.get_head(account_id, volume_name)
    VolumeHeads.delete_head(account_id, volume_name)
    schedule_superseded_master_prune(account_id, volume_name, head, nil)
  end

  # The base64 SHA-256 to sign into the presigned PUT, plus the storage opts
  # that sign it. No digest — or a provider whose presigned URLs cannot carry
  # signed headers — signs nothing, and the guest is told so (nil) rather than
  # sending a header the URL's signature does not cover.
  defp upload_checksum_and_opts(account, content_digest) do
    base_opts = [expires_in: @volume_master_url_ttl_seconds]

    if is_binary(content_digest) and Storage.supports_signed_upload_headers?(account) do
      checksum = content_digest |> Base.decode16!(case: :lower) |> Base.encode64()
      {checksum, base_opts ++ [signed_headers: [{"x-amz-checksum-sha256", checksum}]]}
    else
      {nil, base_opts}
    end
  end

  @doc """
  Whether a publish built on `base_generation` could still win the fast-forward
  of `account_id`'s cache volume `volume_name`, checked before the host uploads
  its image so a publish that is certain to lose skips the transfer.

  Advisory only: see `Tuist.Runners.VolumeHeads.fast_forward_viable?/3`. The
  compare-and-swap in `report_volume_head/6` remains what decides the HEAD.
  """
  def fast_forward_viable?(account_id, volume_name, base_generation) do
    VolumeHeads.fast_forward_viable?(account_id, base_generation, volume_name)
  end

  defp valid_inventory_digest?(digest), do: Regex.match?(~r/^[a-f0-9]{40}$/, digest)

  # A reported content digest is honored only as a 64-char SHA-256 hex. An
  # absent or malformed one reads as unreported, so the HEAD row carries no
  # content digest and converging hosts skip the content check — exactly what
  # every promote did before the guest began hashing its image.
  defp reported_content_digest(digest) when is_binary(digest) do
    if Regex.match?(~r/^[a-f0-9]{64}$/, digest), do: digest
  end

  defp reported_content_digest(_digest), do: nil

  @doc """
  Records a host's publish of `account_id`'s cache volume `volume_name`:
  fast-forwards the volume's HEAD to `tree_digest` published from `node_name`,
  but ONLY when `base_generation` (the generation the job built on) is still the
  current HEAD.

  `tree_digest` MUST be a 40-char SHA-1 hex string, because the stored HEAD digest
  is interpolated into the master object key (`volume_master_object_key/3`).

  `content_digest`, when reported, is the SHA-256 of the image bytes uploaded.
  Stored on the HEAD row so converging hosts can verify the downloaded object
  before adopting it. An absent or malformed value stores nil.

  Returns `{:ok, generation}` on an accepted fast-forward, `:conflict` when the
  base is stale (another host advanced the HEAD first), or `:error` on an invalid
  digest.
  """
  def report_volume_head(account_id, volume_name, node_name, tree_digest, base_generation, content_digest \\ nil) do
    if is_binary(tree_digest) and valid_inventory_digest?(tree_digest) do
      superseded = VolumeHeads.get_head(account_id, volume_name)
      content_digest = reported_content_digest(content_digest)
      master_id = master_object_id(tree_digest, content_digest)

      case VolumeHeads.bump_head(
             account_id,
             node_name,
             tree_digest,
             base_generation,
             volume_name,
             content_digest: content_digest
           ) do
        {:ok, generation} ->
          # This object is now HEAD, so it is no longer an orphan candidate even if
          # an earlier job's promote of the same image was rejected — forget it so
          # the scheduled reclaim below becomes a no-op and never deletes the live
          # master. Its lifecycle now belongs to the supersession prune.
          VolumeMasterOrphans.forget(account_id, master_id, volume_name)
          schedule_superseded_master_prune(account_id, volume_name, superseded, master_id)
          {:ok, generation}

        :conflict ->
          # The guest uploaded its object before this compare-and-swap, so a
          # rejected promote leaves a <digest>.image no HEAD points at. Record it
          # and schedule a delayed reclaim: a digest that never becomes HEAD has no
          # download URL minted for it (URLs are only ever minted for the current
          # HEAD) and is safe to delete after the URL-TTL grace. If a later job
          # instead ACCEPTS this same digest, the accept branch above forgets the
          # orphan, so the reclaim skips it — a live master is never deleted. This
          # is what keeps rejected uploads from accumulating indefinitely under
          # contention, without the conflict-time-guessing hazard of pruning
          # straight away.
          reclaim_rejected_master_upload(account_id, volume_name, master_id)
          :conflict
      end
    else
      :error
    end
  end

  # Every distinct promoted image is a distinct, immutable object, so a superseded
  # master is no longer overwritten — it lingers until deleted. Schedule its
  # deletion for the presigned-URL TTL from now: that grace keeps the object alive
  # as long as any dispatch that already handed out its download URL could still be
  # converging to it, then reclaims the storage. Skipped when there was no prior
  # HEAD or the object is unchanged (idempotent re-report of the same image).
  defp schedule_superseded_master_prune(account_id, volume_name, superseded, new_master_id) do
    case head_master_object_id(superseded) do
      old_master_id when is_binary(old_master_id) and old_master_id != new_master_id ->
        enqueue_superseded_master_prune(account_id, volume_name, old_master_id)

      _ ->
        :ok
    end
  end

  defp enqueue_superseded_master_prune(account_id, volume_name, master_id) do
    case %{account_id: account_id, volume_name: volume_name, master_id: master_id}
         |> PruneVolumeMasterWorker.new(schedule_in: @volume_master_url_ttl_seconds)
         |> Oban.insert() do
      {:ok, _job} ->
        :ok

      {:error, reason} ->
        # Best-effort: a failed schedule just leaves the superseded object for the
        # account-deletion sweep — never fail the promote report over retention.
        Logger.warning("runners: failed to schedule superseded master prune for #{account_id}: #{inspect(reason)}")

        :ok
    end
  end

  @doc """
  Deletes the superseded master object `master_id` of `account_id`'s cache
  volume `volume_name` (see `volume_master_object_key/3`), UNLESS it is (again)
  the object that volume's current HEAD points at — a re-promoted, identical
  image reuses the same key, so deleting it would drop the live master. The key
  is scoped to the volume, so no other volume's HEAD can point at it.
  Best-effort; called from `PruneVolumeMasterWorker` on a delay after the object
  was superseded.
  """
  def prune_superseded_volume_master(account_id, volume_name, master_id) do
    if head_master_object_id(VolumeHeads.get_head(account_id, volume_name)) == master_id do
      :ok
    else
      with {:ok, account} <- Accounts.get_account_by_id(account_id) do
        Storage.delete_object(volume_master_object_key(account_id, volume_name, master_id), account)
      end
    end
  end

  # Record a rejected promote's uploaded object as an orphan and schedule its
  # reclaim after the URL-TTL grace. The grace covers the window where a
  # concurrent job might accept this same image (which forgets the orphan); an
  # object that stays orphaned past it never became HEAD, so no download URL
  # points at it.
  defp reclaim_rejected_master_upload(account_id, volume_name, master_id) do
    VolumeMasterOrphans.record(account_id, master_id, volume_name)

    case %{account_id: account_id, volume_name: volume_name, master_id: master_id}
         |> PruneVolumeMasterOrphanWorker.new(schedule_in: @volume_master_url_ttl_seconds)
         |> Oban.insert() do
      {:ok, _job} ->
        :ok

      {:error, reason} ->
        # Best-effort: a failed schedule just leaves the orphan row and object for
        # the account-deletion sweep — never fail the report over retention.
        Logger.warning("runners: failed to schedule orphan master reclaim for #{account_id}: #{inspect(reason)}")

        :ok
    end
  end

  @doc """
  Reclaims the rejected-promote master object `master_id` of `account_id`'s
  cache volume `volume_name`, UNLESS it has since been accepted as that volume's
  HEAD. Deletes only an object that is still
  recorded as an orphan (never accepted) and is not the current HEAD's — a
  rejected image a later job committed is forgotten on acceptance and skipped
  here, so a live master is never dropped. Best-effort; called from
  `PruneVolumeMasterOrphanWorker` on a delay after the promote was rejected.
  """
  def prune_orphan_volume_master(account_id, volume_name, master_id) do
    cond do
      not VolumeMasterOrphans.exists?(account_id, master_id, volume_name) ->
        # Accepted as HEAD (forgotten on acceptance) or already reclaimed.
        :ok

      head_master_object_id(VolumeHeads.get_head(account_id, volume_name)) == master_id ->
        # Belt-and-suspenders: it is the live HEAD, so it is not an orphan. Forget
        # the stale row without deleting the object.
        VolumeMasterOrphans.forget(account_id, master_id, volume_name)
        :ok

      true ->
        # Forget the row only after a confirmed delete: on a storage error the row
        # stays so the worker's retry (or a later run) reclaims the object rather
        # than orphaning it permanently.
        with {:ok, account} <- Accounts.get_account_by_id(account_id),
             :ok <- Storage.delete_object(volume_master_object_key(account_id, volume_name, master_id), account) do
          VolumeMasterOrphans.forget(account_id, master_id, volume_name)
          :ok
        end
    end
  end

  @doc """
  Object-storage prefix holding an account's runner cache-volume master
  archive(s), under one `<volume_name>/` directory per volume. Deleting this
  prefix removes the account's cache masters regardless of the per-object key,
  so it is the unit of account-deletion cleanup. Keyed by `account_id` (stable
  across handle renames), so it is not swept by the account-handle-based
  artifact retention — account deletion is what removes it.
  """
  def volume_master_object_prefix(account_id) do
    "runner-volume-masters/#{account_id}/"
  end

  # Content-addressed, immutable per-image key. Every distinct image is a distinct
  # object, so a concurrent promote of a different image writes a different key
  # instead of clobbering the one the current HEAD points at (the bug that
  # stranded the master on the promoting host). Dispatch derives the download key
  # from the HEAD row; the guest mints the matching upload key at promote time.
  defp volume_master_object_key(account_id, volume_name, master_id) do
    volume_master_object_prefix(account_id) <> "#{volume_name}/#{master_id}.image"
  end

  # A master object's identity, which its key is built from: the inventory digest,
  # followed by the content digest when the promote reported one. The inventory
  # digest alone stops being unique once objects are verified by their bytes: two
  # jobs can end with the same entry names and sizes in images whose bytes differ,
  # and under one shared key the losing promote's upload would overwrite the
  # object the winning HEAD's content digest describes, so every host would reject
  # it. Both parts are validated hex, so the id is a safe, `/`-free key component.
  # A promote that reports no content digest keeps the inventory-only key.
  defp master_object_id(tree_digest, nil), do: tree_digest
  defp master_object_id(tree_digest, content_digest), do: "#{tree_digest}-#{content_digest}"

  defp head_master_object_id(%{tree_digest: tree_digest} = head) when is_binary(tree_digest) do
    master_object_id(tree_digest, Map.get(head, :content_digest))
  end

  defp head_master_object_id(_head), do: nil

  @doc """
  Returns the raw load signals the runners-controller's autoscaler
  uses to compute the desired replica count for `fleet_name`:

    * `claimed` — Pods currently running or in the process of
      claiming (Postgres `runner_claims` grouped by `fleet_name`).
    * `occupied` — distinct Pods holding fleet capacity across live
      claims and open runner sessions. Unlike `claimed`, this remains
      non-zero through cache work and Pod teardown.
    * `queued` — workflow_jobs still in `runner_jobs.status =
      'queued'` for this fleet (ClickHouse), capped per account at
      what dispatch would actually hand out right now.
    * `withheld` — queued workflow_jobs excluded from `queued`
      because their account is at its concurrency limit. Real work
      that cannot be served yet, so the controller can tell a pool
      that is genuinely idle from one that is blocked.
    * `p95_concurrent_last_hour` — rolling 95th percentile of
      occupied runner sessions over active one-minute buckets in
      the last hour (Postgres). Keeps sparse but real bursts warm
      and includes post-job cache and teardown time.
    * `learned_warm_floor` — the burst this fleet's jobs arrive in, or 0
      when it had no job in the last day (`LearnedWarmFloors`), capped at
      the jobs the accounts that ran on it in the last 14 days can still
      claim under their concurrency limits. The controller keeps up to
      that many runners idle above load, capped per pool by
      `maxLearnedWarmPoolFloor`.
    * `cold_jobs` — how many of this fleet's jobs of the last 14 days
      arrived with another of its jobs in the 30 s before them, the jobs
      one warm runner does not cover, or 0 when it had no job in the last
      day (`LearnedWarmFloors`). The controller funds warm floors on a full
      fleet most cold jobs first.
    * `hours_with_jobs` — how many hours of the last 14 days had one of
      this fleet's jobs, or 0 when it had no job in the last day
      (`LearnedWarmFloors`). Breaks ties between equal `cold_jobs`.
    * `remote_execution_floor_slots` — the remote execution floor learned
      from the first wave of the accounts' recent builds, in worker slots,
      or 0 when no account started a build in the last 30 minutes
      (`Tuist.RemoteExecution.LearnedFloor`). Fleet-wide, the same for
      every fleet. The controller keeps up to that many slots warm on
      shared Linux hosts, capped by `--remote-execution-max-learned-floor-slots`.
    * `preferred_nodes` — for a macOS fleet, one Node per oldest queued
      job, most imminent first, that holds the custom volumes the job is
      predicted to attach and has cache room for them
      (`VolumeAffinities.preferred_nodes/3`). The controller prefers the
      i-th Node for the i-th Pod it creates, so a job lands where its
      volumes already are without stacking jobs on a host that cannot
      hold their volumes together.
    * `recent_preferred_nodes` — only when a macOS fleet has no queued
      candidates, the same cache-room-aware preference for up to five distinct
      job identities among its newest 100 served jobs in the last 24 hours.
      History is cached for one minute per replica. This places warm spares
      before the next job arrives, without competing with queued preferences.

  The controller composes these into a desired-replica value
  using its CRD-bound knobs (`minWarmPoolFloor`, `maxReplicas`)
  — keeping the policy on the controller side and the signal
  source on the server side.
  """
  def scaling_signals_for_fleet(fleet_name) when is_binary(fleet_name) do
    claimed = Map.get(Claims.counts_per_fleet(), fleet_name, 0)
    occupied = max(Map.get(RunnerSessions.occupied_counts_per_fleet(), fleet_name, 0), claimed)
    {queued, withheld} = dispatchable_queued_count(fleet_name)
    {preferred, recent_preferred} = preferred_nodes(fleet_name)

    %{
      fleet: fleet_name,
      claimed: claimed,
      occupied: occupied,
      queued: queued,
      withheld: withheld,
      p95_concurrent_last_hour: RunnerSessions.p95_concurrent_last_hour(fleet_name),
      learned_warm_floor: claimable_learned_warm_floor(fleet_name),
      hours_with_jobs: LearnedWarmFloors.hours_with_jobs(fleet_name),
      cold_jobs: LearnedWarmFloors.cold_jobs(fleet_name),
      remote_execution_floor_slots: LearnedFloor.slots(),
      preferred_nodes: preferred,
      recent_preferred_nodes: recent_preferred
    }
    |> Map.merge(macos_sandbox_warm_signals(fleet_name))
    |> Map.merge(image_pool_signals(fleet_name, queued))
    |> linux_candidate_signals()
  end

  # A Linux runner image rollout's candidate (`<pool>-candidate`) must never
  # take a host seat a customer job is waiting for: Linux hosts have none
  # spare at weekday peak. It asks only for its pinned jobs (the line probe,
  # which names the candidate's own label and which only it can run), and
  # none while a customer job waits on the line, its own or routed here (the
  # peak guard). The routed customer jobs are the line pool's demand: its
  # runners claim them (`Catalog.claimable_fleet_names/1`), and it counts them
  # (`dispatchable_queued_count/1`), so its scale-up, preemption and host
  # reservations serve them. Counted here instead, as they were until
  # 2026-12-14, they reached neither pool whenever the line had Pods still
  # waiting for a host: two of Fitify's 8×32 jobs waited 132 and 180 s with
  # both pools reporting nothing queued. Nothing keeps the candidate warm. The
  # controller sets no Pod priority, so a Pod it already asked for can still
  # take a seat before the guard turns.
  #
  # A probe its account has no headroom for (the `tuist` account's own CI at
  # its Linux limit) is reported withheld, not dropped: the allocator funds
  # one withheld contender, so the candidate keeps the runner that will take
  # the probe once headroom returns. Reported as nothing, the runner was
  # surplus and preemption retired it (2026-12-16 14:20, after which the
  # probe never found a host again).
  defp linux_candidate_signals(%{fleet: fleet} = signals) do
    with true <- String.ends_with?(fleet, "-candidate"),
         :linux <- Catalog.fleet_platform(fleet) do
      line_pool = String.replace_suffix(fleet, "-candidate", "")

      {demand, withheld} =
        if signals.queued + signals.withheld == 0 or line_queued?(line_pool) or routed_queued?(fleet) do
          {0, 0}
        else
          pinned = Jobs.queued_pinned_count(fleet)
          demand = min(pinned, signals.queued)
          {demand, min(pinned - demand, signals.withheld)}
        end

      Map.merge(signals, %{
        queued: demand,
        withheld: withheld,
        p95_concurrent_last_hour: 0,
        learned_warm_floor: 0,
        cold_jobs: 0,
        hours_with_jobs: 0,
        remote_execution_floor_slots: 0
      })
    else
      _ -> signals
    end
  end

  defp line_queued?(line_pool) do
    line_pool |> Jobs.queued_count_by_fleet_and_account() |> Map.values() |> Enum.any?(&(&1 > 0))
  end

  defp routed_queued?(candidate_pool) do
    candidate_pool |> Jobs.queued_routed_count_by_account() |> Map.values() |> Enum.any?(&(&1 > 0))
  end

  # The jobs routed to a Linux line pool's open candidate, by account: the
  # line's runners take them, so they are the line's demand
  # (`linux_candidate_signals/1`). Empty for every other pool.
  defp routed_to_candidate(fleet_name) do
    with false <- String.ends_with?(fleet_name, "-candidate"),
         :linux <- Catalog.fleet_platform(fleet_name),
         candidate when is_binary(candidate) <- Catalog.candidate_pool_name(fleet_name) do
      Jobs.queued_routed_count_by_account(candidate)
    else
      _ -> %{}
    end
  end

  # The account-image jobs the shape pool's own runners take by switching
  # image, by account. They are that pool's demand, as a candidate's routed
  # jobs are its line's, and their image pool then reports none.
  defp switch_image_jobs(fleet_name) do
    case Catalog.switch_image_pool(fleet_name) do
      nil -> %{}
      image_pool -> Jobs.queued_routed_count_by_account(image_pool)
    end
  end

  defp switched_away?(fleet_name), do: Catalog.image_pool?(fleet_name) and Tuist.Environment.runner_linux_image_switch?()

  # An image pool's runner Pods each run one job's image, so the controller
  # creates them per image: the dispatchable queued jobs counted by image,
  # oldest first, each account up to its headroom and all of them up to the
  # pool's dispatchable count.
  @image_demand_limit 500

  defp image_pool_signals(fleet_name, dispatchable) do
    if Catalog.image_pool?(fleet_name) do
      rows = Jobs.queued_images(fleet_name, @image_demand_limit)

      headrooms =
        case Catalog.resources_for_fleet(fleet_name) do
          {:ok, resources} ->
            rows |> Enum.map(&elem(&1, 0)) |> Enum.uniq() |> Concurrency.headroom_jobs_by_account(resources)

          {:error, _reason} ->
            nil
        end

      counts = count_images(rows, headrooms, dispatchable)

      images =
        for image <- rows |> Enum.map(&elem(&1, 1)) |> Enum.uniq(), Map.has_key?(counts, image) do
          %{image: image, queued: Map.fetch!(counts, image)}
        end

      %{images: images}
    else
      %{}
    end
  end

  # Queued jobs per image, taking each account's jobs up to its headroom
  # (nil when the pool's resources are unknown) and all of them up to
  # `dispatchable`.
  defp count_images(rows, headrooms, dispatchable) do
    {counts, _headrooms, _left} =
      Enum.reduce(rows, {%{}, headrooms, dispatchable}, fn {account_id, image}, {counts, headrooms, left} ->
        headroom = if headrooms, do: Map.get(headrooms, account_id, 0), else: left

        if left > 0 and headroom > 0 do
          headrooms = headrooms && Map.put(headrooms, account_id, headroom - 1)
          {Map.update(counts, image, 1, &(&1 + 1)), headrooms, left - 1}
        else
          {counts, headrooms, left}
        end
      end)

    counts
  end

  # Warm runners beyond what the pool's accounts can claim go unused while
  # they hold seats: on 2026-11-18 the internal-only 27.0 and 27.2 pools
  # kept their learned floors while their one account sat at its limit, and
  # outranked 27.1, whose customer bursts then booted cold. Headroom is
  # account-wide, so an account using several pools counts in each of them.
  defp claimable_learned_warm_floor(fleet_name) do
    with floor when floor > 0 <- LearnedWarmFloors.for_fleet(fleet_name),
         {:ok, resources} <- Catalog.demand_resources_for_fleet(fleet_name) do
      claimable =
        fleet_name
        |> LearnedWarmFloors.account_ids()
        |> Concurrency.headroom_jobs_by_account(resources)
        |> Map.values()
        |> Enum.sum()

      min(floor, claimable)
    else
      0 -> 0
      {:error, _reason} -> LearnedWarmFloors.for_fleet(fleet_name)
    end
  end

  # A warm macOS sandbox pool runs no job; its usage is the sandbox boots
  # of its image and shape.
  defp macos_sandbox_warm_signals(fleet_name) do
    case MacosSandboxWarmPools.pool(fleet_name) do
      nil -> %{}
      pool -> MacosSandboxWarmPools.signals(pool)
    end
  end

  # Keep speculative demand separate: it must never displace queued placement
  # or spend cache room independently while queued placements spend it too.
  defp preferred_nodes(fleet_name) do
    if macos_fleet?(fleet_name) do
      case Jobs.pick_queued_top_k(fleet_name, [], [], @preferred_node_candidates) do
        {:ok, candidates} ->
          {VolumeAffinities.preferred_nodes(fleet_name, candidates, @preferred_node_candidates), []}

        {:error, :empty} ->
          recent =
            KeyValueStore.get_or_update(
              [:runner_recent_volume_candidates, fleet_name],
              [ttl: to_timeout(minute: 1)],
              fn ->
                since = DateTime.add(DateTime.utc_now(), -24, :hour)
                WorkflowJobs.recent_volume_candidates(fleet_name, since, @preferred_node_candidates)
              end
            )

          case recent do
            [] -> {[], []}
            _ -> {[], VolumeAffinities.preferred_nodes(fleet_name, recent, @preferred_node_candidates)}
          end
      end
    else
      {[], []}
    end
  end

  # Returns `{dispatchable, withheld}`.
  #
  # `dispatchable` is the queued jobs the fleet could actually be handed
  # right now: each account's queue depth capped at its remaining
  # concurrency headroom.
  #
  # Raw queue depth overstates demand whenever an account queues past its
  # limit. Dispatch declines those jobs and leaves them queued, so they
  # persist in the count while never becoming claimable, and the
  # autoscaler sizes the pool for them. The resulting Pods can't serve
  # them either, so they idle on hosts that pools with claimable work are
  # then denied — one account at its cap quietly starves the fleet.
  #
  # `withheld` is what that cap removed. It is returned rather than only
  # emitted as telemetry because a pool reporting `dispatchable == 0` is
  # otherwise indistinguishable from an idle one, and the controller has
  # to tell them apart: blocked work is real work, and a pool holding it
  # still needs one Pod to be in the race when headroom frees. The
  # controller decides how much of it counts as demand (one Pod, never
  # more) — this side just reports it.
  #
  # Falls back to the raw count when the fleet's shape is unknown: an
  # unrecognised fleet should size on the signal it has rather than
  # silently report zero demand and scale itself to nothing. Nothing was
  # capped in that case, so nothing is withheld.
  defp dispatchable_queued_count(fleet_name) do
    queued_by_account =
      if switched_away?(fleet_name) do
        %{}
      else
        Enum.reduce(
          [
            Jobs.queued_count_by_fleet_and_account(fleet_name),
            routed_to_candidate(fleet_name),
            switch_image_jobs(fleet_name)
          ],
          &Map.merge(&1, &2, fn _account_id, own, routed -> own + routed end)
        )
      end

    raw = queued_by_account |> Map.values() |> Enum.sum()

    {dispatchable, withheld} =
      case Catalog.demand_resources_for_fleet(fleet_name) do
        {:ok, resources} ->
          headrooms = Concurrency.headroom_jobs_by_account(Map.keys(queued_by_account), resources)
          air_ids = AirShare.air_account_ids(Map.keys(queued_by_account))

          {paid, air} =
            Enum.reduce(queued_by_account, {0, 0}, fn {account_id, count}, {paid, air} ->
              jobs = min(count, Map.get(headrooms, account_id, 0))
              if MapSet.member?(air_ids, account_id), do: {paid, air + jobs}, else: {paid + jobs, air}
            end)

          # Air jobs past the Air fleet share are no more claimable than
          # jobs past their account's own limit.
          dispatchable =
            case air do
              0 -> paid
              _ -> paid + capped(air, AirShare.remaining_jobs(resources))
            end

          {dispatchable, raw - dispatchable}

        {:error, _reason} ->
          {raw, 0}
      end

    :telemetry.execute(
      Telemetry.event_name_queue_withheld(),
      %{count: withheld},
      %{fleet: fleet_name}
    )

    {dispatchable, withheld}
  end

  defp capped(count, :unlimited), do: count
  defp capped(count, remaining), do: min(count, remaining)

  @doc """
  Claims the next eligible queued job for the SA's fleet and mints the
  credential its provider needs to run it: a GitHub JIT config, or a
  Buildkite job acquisition token.

  `guest` carries what the polling VM reports about itself. `:os_version`
  (the guest's `sw_vers -productVersion`) goes into the name of the runner
  a macOS job runs on; a VM that reports nothing gets a name without it.
  `:attempt` (the guest's poll count since boot) gets a runner's first
  polls and its claiming poll logged.

  Returns `{:ok, %{credential, account, runner_name}}` on success, where
  `credential` carries a `:kind` of `:github` or `:buildkite`.

  Error cases the web layer translates to HTTP responses:
    * `{:error, :no_work_yet}` — queue empty or we lost a claim
      race; warm Pod keeps polling.
    * `{:error, :not_found}` — SA gone (raced with GC).
    * `{:error, :no_pool_label}` — SA missing the fleet label.
    * `{:error, :unknown_account}` — claimed entry's account
      went away.
    * `{:error, :not_in_cluster}` — server not running in-cluster.
    * `{:error, :drain}` — the polling Pod's image no longer
      matches its RunnerPool's `spec.image`. The Pod is idle
      and stale, so the web layer returns HTTP 410 to signal
      the Pod's dispatch-poll script to exit cleanly; the
      single-shot lifecycle then halts the VM and the runner-
      pool reconciler replaces the Pod with one on the current
      image. In-flight customer jobs are unaffected because
      the check runs only on idle polls (before claim attempt).
    * `{:error, :pod_retiring}` — the polling Pod is being deleted or is
      gone, so its guest is halting. HTTP 410, like `:drain`. A claim
      already won when the Pod turns out to be gone is released.
  """
  def dispatch_for_sa(namespace, sa_name, guest \\ %{}) when is_binary(namespace) and is_binary(sa_name) do
    :telemetry.span(Telemetry.event_name_dispatch_request(), %{}, fn ->
      started = System.monotonic_time()
      {result, fleet_name} = do_dispatch_for_sa(namespace, sa_name, guest)
      outcome = dispatch_outcome(result)
      log_early_poll(guest, sa_name, fleet_name, outcome, started)
      {to_caller_result(result), %{outcome: outcome, fleet: fleet_name || "unknown"}}
    end)
  end

  # Cold macOS runners measured 6 to 9 s between their first poll and their
  # claim. Logging a runner's first polls and the one that claims, next to the
  # guest's own timings for them (dispatch-poll.sh), says whether that time is
  # spent reaching the server or in polls answered with no work.
  defp log_early_poll(%{attempt: attempt}, sa_name, fleet_name, outcome, started)
       when attempt <= 5 or outcome == "served" do
    Logger.info("runners: dispatch poll",
      sa: sa_name,
      fleet: fleet_name,
      attempt: attempt,
      outcome: outcome,
      duration_ms: System.convert_time_unit(System.monotonic_time() - started, :native, :millisecond)
    )
  end

  defp log_early_poll(_guest, _sa_name, _fleet_name, _outcome, _started), do: :ok

  # Returns `{result, fleet_name}`. `result` carries the *granular*
  # reason (`:empty`, `:lost_race`, `:pod_in_use`, …) so the dispatch
  # telemetry can tell "queue was empty" apart from "lost the claim
  # race" — the old blanket `:no_work_yet` hid that distinction and
  # made a real dispatch stall indistinguishable from an idle warm
  # pool polling. `fleet_name` is the resolved pool label (or `nil`
  # when the SA / label lookup failed) so the dispatch metric is
  # sliceable per fleet. The web-facing collapse back to `:no_work_yet`
  # happens in `to_caller_result/1`.
  defp do_dispatch_for_sa(namespace, sa_name, guest) do
    with {:ok, sa} <- K8sClient.get_service_account(namespace, sa_name),
         {:ok, fleet_name} <- pool_label(sa) do
      case check_not_stale(namespace, sa_name, fleet_name) do
        {:ok, %{node_name: node_name} = seen} ->
          pod = Map.merge(seen, %{guest: guest, site: Sites.claim_site(fleet_name, node_name)})
          {claim_and_serve(namespace, sa_name, fleet_name, pod), fleet_name}

        {:error, reason} ->
          {{:error, reason}, fleet_name}
      end
    else
      {:error, reason} -> {{:error, reason}, nil}
    end
  end

  # The excluded workflow_job list starts empty: a queued lifecycle
  # row cannot carry a live claim (the claim transaction transitions
  # it to `claimed`), so there is no cross-store lag to defend
  # against. It only accumulates jobs this poll already lost a claim
  # race for.
  defp claim_and_serve(namespace, sa_name, fleet_name, pod) do
    claim_and_serve(
      namespace,
      sa_name,
      fleet_name,
      pod,
      [],
      [],
      [],
      @max_claim_attempts_per_dispatch
    )
  end

  defp claim_and_serve(
         _namespace,
         sa_name,
         fleet_name,
         _pod,
         _excluded_account_ids,
         _excluded_repositories,
         _excluded_workflow_job_ids,
         0
       ) do
    Logger.debug("runners: claim attempts exhausted",
      fleet: fleet_name,
      sa: sa_name
    )

    {:error, :lost_race}
  end

  defp claim_and_serve(
         namespace,
         sa_name,
         fleet_name,
         pod,
         excluded_account_ids,
         excluded_repositories,
         excluded_workflow_job_ids,
         attempts_left
       ) do
    case pick_affine_candidate(
           fleet_name,
           pod,
           excluded_account_ids,
           excluded_repositories,
           excluded_workflow_job_ids
         ) do
      {:ok, candidate, affinity_outcome, quiet_host_outcome} ->
        claim_candidate(%{
          namespace: namespace,
          sa_name: sa_name,
          fleet_name: fleet_name,
          node_name: pod.node_name,
          image: Map.get(pod, :image),
          guest: pod.guest,
          site: pod.site,
          pod: pod,
          candidate: candidate,
          affinity_outcome: affinity_outcome,
          quiet_host_outcome: quiet_host_outcome,
          retry_context: %{
            excluded_account_ids: excluded_account_ids,
            excluded_repositories: excluded_repositories,
            excluded_workflow_job_ids: excluded_workflow_job_ids,
            attempts_left: attempts_left
          }
        })

      {:error, :empty} ->
        {:error, :empty}
    end
  end

  defp claim_candidate(%{candidate: candidate, fleet_name: fleet_name} = context) do
    with nil <- mint_hold(candidate),
         :ok <- check_allowance(candidate),
         {:ok, resources} <- candidate_resources(candidate, fleet_name) do
      attempt_candidate(context, resources)
    else
      scope when scope in [:account, :repository] -> retry_claim_and_serve(context, scope)
      {:error, :allowance_exhausted} -> retry_claim_and_serve(context, :account)
      {:error, reason} -> {:error, reason}
    end
  end

  # Enqueue checks the allowance too, but a free account can queue many
  # jobs while its minutes are unspent, and every one of them would then
  # run. Checked again here, counting the jobs it has running, so the
  # account stops getting runners once its usage reaches the allowance.
  # `Allowance.minutes_used/1` is cached for 30 seconds, which bounds the
  # overshoot to what the account starts in that time. An account that no
  # longer loads is left to the claim, which refuses it.
  #
  # A drained connection pool or an unreachable ClickHouse makes the check
  # raise. Raising failed the whole poll with a 500 after the runner had
  # waited on it; the poll now ends empty and the runner asks again.
  defp check_allowance(%{account_id: account_id} = candidate) do
    with {:ok, account} <- Accounts.get_account_by_id(account_id),
         true <- Allowance.exhausted?(account) do
      Logger.info("runners: free runner allowance exhausted; not claiming queued job",
        account_id: account_id,
        workflow_job_id: candidate.workflow_job_id
      )

      report_allowance_refusal(candidate)
      {:error, :allowance_exhausted}
    else
      _ -> :ok
    end
  rescue
    error in DBConnection.ConnectionError ->
      Logger.warning("runners: could not check the free runner allowance; not claiming this poll",
        account_id: account_id,
        workflow_job_id: candidate.workflow_job_id,
        reason: inspect(error.reason)
      )

      {:error, :allowance_unavailable}
  end

  # Every idle runner's poll reaches the same queued job until it times
  # out on GitHub, so the refusal is counted once per job rather than once
  # per poll. Redis makes that once across server instances; without it,
  # once per instance.
  defp report_allowance_refusal(candidate) do
    key = [__MODULE__, :allowance_refused, candidate.workflow_job_id]
    token = :crypto.strong_rand_bytes(8)

    first? =
      case KeyValueStore.put_new(key, token, persist_across_deployments: true, ttl: @allowance_refusal_ttl) do
        {:ok, stored} ->
          stored == token

        {:error, _reason} ->
          if KeyValueStore.get(key) do
            false
          else
            KeyValueStore.put(key, true, ttl: @allowance_refusal_ttl)
            true
          end
      end

    if first?, do: Dispatch.report_refused(provider(candidate), :allowance_exhausted)
  end

  # A mint that failed for the account or repository (the GitHub App lacks a
  # permission, is uninstalled, the repository runner endpoint is missing)
  # fails the same way on the next poll. Without a hold, each idle runner's
  # poll claims the job, mints, fails and re-queues it, about once a second
  # for as long as the job stays queued. The hold skips that account or
  # repository before the claim for `@mint_hold_ttl`, covering the account's
  # other queued jobs on this node, while the failed job itself is parked
  # cluster-wide (`park_refused_job/2`). It is node-local Cachex on purpose:
  # losing it in a deploy costs one failed mint per node.
  defp mint_hold(candidate) do
    cond do
      KeyValueStore.get(mint_hold_key(candidate, :account)) -> :account
      KeyValueStore.get(mint_hold_key(candidate, :repository)) -> :repository
      true -> nil
    end
  end

  defp hold_mint(candidate, scope) do
    KeyValueStore.put(mint_hold_key(candidate, scope), true, ttl: @mint_hold_ttl)
  end

  # The node-local hold above keeps this node's polls off the account for a
  # minute; the job itself stays queued, so before the park every server node
  # claimed it again each minute, and the queue counts kept a runner scaled
  # for it. Parked, the job leaves dispatch and the queue counts on every
  # node for `@dispatch_hold_ttl`, after which one runner tries it again. The
  # GitHub `installation.new_permissions_accepted` webhook ends the park early
  # (`Dispatch.release_dispatch_holds/2`).
  defp park_refused_job(candidate, scope) do
    until = DateTime.add(DateTime.utc_now(), @dispatch_hold_ttl, :millisecond)

    if WorkflowJobs.hold_dispatch(candidate.workflow_job_id, until) == :ok do
      Logger.warning("runners: parked a queued job whose runner credential cannot be minted",
        account_id: candidate.account_id,
        repo: Map.get(candidate, :repository),
        workflow_job_id: candidate.workflow_job_id
      )

      Dispatch.report_refused(provider(candidate), :"#{scope}_mint_failed")
    end
  end

  defp refuse_unmintable_job(candidate) do
    case Jobs.complete(candidate.workflow_job_id, "refused", account_id: candidate.account_id) do
      {:ok, _job} ->
        Logger.warning("runners: refused a job whose repository is not owned by a GitHub organization",
          account_id: candidate.account_id,
          repo: Map.get(candidate, :repository),
          workflow_job_id: candidate.workflow_job_id
        )

        Dispatch.report_refused(provider(candidate), :repository_not_org_owned)

      {:error, reason} ->
        Logger.warning("runners: could not refuse a job whose repository is not owned by a GitHub organization",
          reason: inspect(reason),
          workflow_job_id: candidate.workflow_job_id
        )
    end
  end

  defp mint_hold_key(candidate, :account), do: [__MODULE__, :mint_hold, candidate.account_id]

  defp mint_hold_key(candidate, :repository),
    do: [__MODULE__, :mint_hold, candidate.account_id, Map.get(candidate, :repository)]

  defp attempt_candidate(%{candidate: candidate, fleet_name: fleet_name, sa_name: sa_name} = context, resources) do
    # The machine shape the claim was admitted under rides along to
    # `serve_claim/2`, which freezes it onto the billing session.
    context = Map.put(context, :resources, resources)

    candidate.workflow_job_id
    |> Claims.attempt(candidate.account_id, fleet_name, sa_name, resources, context.site)
    |> handle_claim_attempt(context)
  end

  defp handle_claim_attempt({:ok, claim}, context) do
    %{sa_name: sa_name, candidate: candidate} = context

    case Jobs.record_claimed(candidate, sa_name, claim.claimed_at) do
      :ok ->
        context
        |> serve_claim(claim)
        |> handle_serve_claim(context)

      {:error, :completed} ->
        _ = Claims.release(candidate.workflow_job_id, claim.claimed_at, "claim_raced_completion")
        retry_claim_and_serve(context, :workflow_job)
    end
  end

  defp handle_claim_attempt({:error, :lost_race}, context) do
    %{fleet_name: fleet_name, sa_name: sa_name, candidate: candidate} = context

    Logger.debug("runners: claim attempt lost race; trying next queued job",
      fleet: fleet_name,
      sa: sa_name,
      workflow_job_id: candidate.workflow_job_id
    )

    retry_claim_and_serve(context, :workflow_job)
  end

  defp handle_claim_attempt({:error, :account_busy}, context) do
    %{fleet_name: fleet_name, sa_name: sa_name, candidate: candidate} = context

    Logger.debug("runners: account admission is busy; trying next account",
      fleet: fleet_name,
      sa: sa_name,
      account_id: candidate.account_id
    )

    retry_claim_and_serve(context, :account)
  end

  defp handle_claim_attempt({:error, {:concurrency_limit_reached, details}}, context) do
    %{fleet_name: fleet_name, sa_name: sa_name, candidate: candidate} = context

    Logger.debug("runners: account reached platform concurrency limit; trying next account",
      fleet: fleet_name,
      sa: sa_name,
      account_id: candidate.account_id,
      reason: inspect({:concurrency_limit_reached, details})
    )

    ConcurrencySizing.request(candidate.account_id, details.platform)
    retry_claim_and_serve(context, :account)
  end

  defp handle_claim_attempt({:error, {:air_fleet_share_reached, details}}, context) do
    %{fleet_name: fleet_name, sa_name: sa_name, candidate: candidate} = context

    Logger.debug("runners: Air accounts hold their fleet share; trying next account",
      fleet: fleet_name,
      sa: sa_name,
      account_id: candidate.account_id,
      reason: inspect({:air_fleet_share_reached, details})
    )

    retry_claim_and_serve(context, :account)
  end

  defp handle_claim_attempt({:error, :pod_committed}, %{fleet_name: fleet_name, sa_name: sa_name}) do
    # The Pod was handed a credential, yet check_not_stale/3 did not refuse it:
    # its account label stamp failed, or the Pod could not be read. A poll
    # after that is a lost dispatch response or a replayed dispatch token.
    Logger.warning("runners: refused a claim from a Pod that was already handed a credential",
      fleet: fleet_name,
      sa: sa_name
    )

    {:error, :pod_committed}
  end

  defp handle_claim_attempt({:error, :pod_in_use}, %{fleet_name: fleet_name, sa_name: sa_name}) do
    Logger.debug("runners: claim attempt declined",
      reason: :pod_in_use,
      fleet: fleet_name,
      sa: sa_name
    )

    {:error, :pod_in_use}
  end

  defp handle_claim_attempt({:error, reason}, %{fleet_name: fleet_name}) do
    Logger.warning("runners: dispatch_for_sa failed",
      reason: inspect(reason),
      fleet: fleet_name
    )

    {:error, reason}
  end

  # The job's repository is owned by a personal GitHub account, which GitHub
  # never lets the Tuist App register a runner for. Parking it would only
  # retry every 30 minutes until GitHub cancels the job a day later, each try
  # claiming a runner, so the job is finished as `refused` right away. The
  # account's other repositories are personal too, so its other queued jobs
  # are skipped for this poll and held like an account-scoped failure.
  defp handle_serve_claim({:error, {:github_mint_failed, :repository_not_org_owned}}, context) do
    hold_mint(context.candidate, :account)
    refuse_unmintable_job(context.candidate)
    retry_claim_and_serve(context, :account)
  end

  defp handle_serve_claim({:error, {mint_failure, exclusion_scope}}, context)
       when mint_failure in [
              :github_mint_failed,
              :buildkite_mint_failed,
              :gitlab_mint_failed,
              :bitrise_mint_failed,
              :api_job_mint_failed
            ] and exclusion_scope in [:account, :repository, :workflow_job] do
    if exclusion_scope in [:account, :repository] do
      hold_mint(context.candidate, exclusion_scope)
      park_refused_job(context.candidate, exclusion_scope)
    end

    retry_claim_and_serve(context, exclusion_scope)
  end

  defp handle_serve_claim(result, _context), do: result

  defp retry_claim_and_serve(
         %{
           namespace: namespace,
           sa_name: sa_name,
           fleet_name: fleet_name,
           pod: pod,
           retry_context: retry_context,
           candidate: candidate
         },
         exclusion_scope
       ) do
    retry_claim_and_serve(
      namespace,
      sa_name,
      fleet_name,
      # Whole, so the retry keeps to the jobs this Pod may run (`claim_scope/1`).
      pod,
      retry_context,
      candidate,
      exclusion_scope
    )
  end

  defp candidate_resources(%{platform: "linux", vcpus: vcpus, memory_gb: memory_gb}, _fleet_name)
       when is_integer(vcpus) and vcpus > 0 and is_integer(memory_gb) and memory_gb > 0,
       do: {:ok, %{platform: :linux, vcpus: vcpus, memory_gb: memory_gb}}

  defp candidate_resources(%{platform: "macos", vcpus: vcpus, memory_gb: memory_gb}, _fleet_name)
       when is_integer(vcpus) and vcpus > 0 and is_integer(memory_gb) and memory_gb > 0,
       do: {:ok, %{platform: :macos, vcpus: vcpus, memory_gb: memory_gb}}

  defp candidate_resources(_candidate, fleet_name), do: Catalog.resources_for_fleet(fleet_name)

  defp retry_claim_and_serve(
         namespace,
         sa_name,
         fleet_name,
         pod,
         %{
           excluded_account_ids: excluded_account_ids,
           excluded_repositories: excluded_repositories,
           excluded_workflow_job_ids: excluded_workflow_job_ids,
           attempts_left: attempts_left
         },
         candidate,
         :workflow_job
       ) do
    claim_and_serve(
      namespace,
      sa_name,
      fleet_name,
      pod,
      excluded_account_ids,
      excluded_repositories,
      [candidate.workflow_job_id | excluded_workflow_job_ids],
      attempts_left - 1
    )
  end

  defp retry_claim_and_serve(
         namespace,
         sa_name,
         fleet_name,
         pod,
         %{
           excluded_account_ids: excluded_account_ids,
           excluded_repositories: excluded_repositories,
           excluded_workflow_job_ids: excluded_workflow_job_ids,
           attempts_left: attempts_left
         },
         candidate,
         :account
       ) do
    claim_and_serve(
      namespace,
      sa_name,
      fleet_name,
      pod,
      [candidate.account_id | excluded_account_ids],
      excluded_repositories,
      excluded_workflow_job_ids,
      attempts_left
    )
  end

  defp retry_claim_and_serve(
         namespace,
         sa_name,
         fleet_name,
         pod,
         %{
           excluded_account_ids: excluded_account_ids,
           excluded_repositories: excluded_repositories,
           excluded_workflow_job_ids: excluded_workflow_job_ids,
           attempts_left: attempts_left
         },
         candidate,
         :repository
       ) do
    claim_and_serve(
      namespace,
      sa_name,
      fleet_name,
      pod,
      excluded_account_ids,
      [candidate.repository | excluded_repositories],
      excluded_workflow_job_ids,
      attempts_left - 1
    )
  end

  # Fetch the K oldest queued candidates and let the volume-affinity policy
  # pick the one to hand this node: the oldest candidate whose master this node
  # likely holds, unless the head has waited past the age tolerance, else the
  # head. With no node identity or no residency, this is exactly today's
  # "oldest queued job".
  defp pick_affine_candidate(
         fleet_name,
         %{node_name: node_name} = pod,
         excluded_account_ids,
         excluded_repositories,
         excluded_workflow_job_ids
       ) do
    picked =
      case claim_scope(pod) do
        [] ->
          Jobs.pick_queued_top_k(
            fleet_name,
            excluded_account_ids,
            excluded_repositories,
            excluded_workflow_job_ids,
            volume_affinity_top_k()
          )

        scope ->
          Jobs.pick_queued_top_k(
            fleet_name,
            excluded_account_ids,
            excluded_repositories,
            excluded_workflow_job_ids,
            volume_affinity_top_k(),
            scope
          )
      end

    result =
      case picked do
        {:ok, candidates} ->
          if volume_affinity_enabled?(fleet_name) do
            select_affine_candidate(candidates, fleet_name, node_name)
          else
            # No volumes on this fleet: hand out the plain oldest-queued head, no
            # affinity scoring or reordering. A nil outcome means "affinity never
            # ran here", which is what suppresses the metric for this fleet.
            {:ok, List.first(candidates), nil}
          end

        {:error, :empty} ->
          {:error, :empty}
      end

    result =
      case {result, picked} do
        {{:ok, candidate, affinity_outcome}, {:ok, candidates}} ->
          apply_quiet_host(fleet_name, node_name, candidates, candidate, affinity_outcome)

        _ ->
          result
      end

    note_poll(fleet_name, node_name, result)
    result
  end

  # An image pool's Pod takes only jobs of the image it runs; a Pod that can
  # switch image also takes its shape's account-image jobs.
  defp claim_scope(%{image_switch: true}), do: [image_switch: true]

  defp claim_scope(pod) do
    case Map.get(pod, :runner_image, :any) do
      :any -> []
      runner_image -> [runner_image: runner_image]
    end
  end

  # Leaves a young job to an idle runner on a Mac with no running job, on the
  # pools `Tuist.Runners.QuietHosts` enforces; elsewhere it only reports.
  defp apply_quiet_host(fleet_name, node_name, candidates, candidate, affinity_outcome) do
    if macos_fleet?(fleet_name) do
      case QuietHosts.decide(fleet_name, node_name, candidates, candidate, affinity_outcome) do
        {:ok, candidate, quiet_host_outcome} ->
          {:ok, candidate, affinity_outcome, quiet_host_outcome}

        :defer ->
          record_quiet_host_outcome(fleet_name, :deferred)
          {:error, :empty}
      end
    else
      {:ok, candidate, affinity_outcome, nil}
    end
  end

  # Whether this Node's runner is waiting for work is what lets other Nodes leave
  # it the jobs whose volumes it holds (`VolumeAffinities.note_idle/2`).
  defp note_poll(fleet_name, node_name, result) do
    if volume_affinity_enabled?(fleet_name) do
      case result do
        {:ok, %{}, _affinity_outcome, _quiet_host_outcome} -> VolumeAffinities.note_busy(fleet_name, node_name)
        _ -> VolumeAffinities.note_idle(fleet_name, node_name)
      end
    end
  end

  defp select_affine_candidate(candidates, fleet_name, node_name) do
    case VolumeAffinities.select_candidate(candidates, node_name,
           tolerance_seconds: volume_affinity_age_tolerance_seconds(),
           fleet_name: fleet_name
         ) do
      nil -> {:error, :empty}
      {candidate, outcome} -> {:ok, candidate, outcome}
    end
  end

  # The affinity outcome is the only server-side read on whether the preference
  # discriminates at all, so the decision is reported where it's made.
  #
  # Emitted once per COMMITTED dispatch, not once per scoring pass. A poll that
  # scores a candidate and then loses the claim race, or hits an account's
  # concurrency cap, retries and scores again; counting every pass would report
  # several outcomes for one served job.
  defp record_affinity_outcome(_fleet_name, nil), do: :ok

  defp record_affinity_outcome(fleet_name, outcome) do
    :telemetry.execute(
      Telemetry.event_name_dispatch_affinity(),
      %{count: 1},
      %{fleet: fleet_name, outcome: Atom.to_string(outcome)}
    )
  end

  # A macOS Mac whose runner was just handed a job counts as busy before its
  # runner session exists (`Tuist.Runners.QuietHosts`).
  defp note_quiet_host_dispatch(_node_name, nil), do: :ok
  defp note_quiet_host_dispatch(node_name, _outcome), do: QuietHosts.note_dispatched(node_name)

  # Emitted, like the affinity outcome, once per committed dispatch.
  defp record_quiet_host_outcome(_fleet_name, nil), do: :ok

  defp record_quiet_host_outcome(fleet_name, outcome) do
    :telemetry.execute(
      Telemetry.event_name_dispatch_quiet_host(),
      %{count: 1},
      %{fleet: fleet_name, outcome: Atom.to_string(outcome)}
    )
  end

  # The dispatch poll loop only needs "nothing for you this tick", so
  # the empty-queue / claim-contention family collapses to the single
  # `:no_work_yet` the web layer and the polling Pod already handle.
  # Every other reason — `:drain`, `:no_pool_label`, … — passes
  # through untouched. A GitHub mint failure is handled inside the
  # claim loop: the failed job is requeued and this poll tries the next
  # eligible job, repository, or account, so one broken installation cannot
  # monopolize every idle runner.
  defp to_caller_result({:error, reason}) when reason in [:empty, :lost_race, :pod_in_use, :allowance_unavailable],
    do: {:error, :no_work_yet}

  defp to_caller_result(result), do: result

  defp dispatch_outcome({:ok, _}), do: "served"
  defp dispatch_outcome({:error, reason}) when is_atom(reason), do: Atom.to_string(reason)
  defp dispatch_outcome(_), do: "unknown"

  defp serve_claim(context, claim) do
    %{
      namespace: namespace,
      sa_name: sa_name,
      fleet_name: fleet_name,
      candidate: candidate,
      resources: resources,
      affinity_outcome: affinity_outcome
    } = context

    # Already resolved upstream for cache-volume affinity, so recording it on
    # the session costs nothing and is the only chance to capture it: the Pod
    # carrying this mapping is reaped when the job ends.
    node_name = Map.get(context, :node_name)

    case Accounts.get_account_by_id(candidate.account_id) do
      {:ok, account} ->
        pod_name = pod_name_from_sa(sa_name)

        with {:ok, %{dispatch_label: pool_dispatch_label, runner_labels: runner_labels} = pool} <-
               Dispatch.pool_summary_by_name(fleet_name),
             dispatch_label = pick_dispatch_label(candidate, pool_dispatch_label),
             xcode_version = job_xcode_version(candidate, resources, pool),
             name_prefix =
               runner_name_prefix(sa_name, resources, named_pool(pool, xcode_version), Map.get(context, :guest, %{})),
             :ok <- stamp_owner_label(namespace, pod_name, account),
             {:ok, credential, runner_name} <-
               mint_credential(account, candidate, name_prefix, dispatch_label, runner_labels),
             # Before the credential reaches the Pod: kubelet restarts a runner
             # container that already started when its image changes, and the
             # restarted one could not reuse the one-time credential.
             {:ok, switched_image} <- switch_image(namespace, pod_name, fleet_name, candidate),
             :ok <- Claims.mark_running(candidate.workflow_job_id, runner_name, claim.claimed_at),
             :ok <- record_running_safe(candidate.workflow_job_id, runner_name),
             # Last, so only a Pod that receives its credential is recorded: an
             # earlier failure leaves it free to poll again. Durable, unlike the
             # account label below: Claims.attempt/6 refuses the Pod for good.
             :ok <- Claims.record_dispatch(pod_name, candidate.account_id, candidate.workflow_job_id),
             # Stamped only now that dispatch has fully committed. Fails only
             # when the Pod is going, which the owner label misses if its own
             # patch failed.
             :ok <- stamp_account_label(namespace, pod_name, account) do
          # Fork-exclusion: only a trusted (same-repo, non-fork) job gets the
          # account's cache-signing grant. Trust is determined fail-closed.
          # A runner that asks for its executed job's grant gets none here, so
          # the claimed job's trust isn't checked.
          trusted = not execution_grant?(candidate, fleet_name, context) and job_trusted?(candidate, account)
          assigned_job? = provider(candidate) in ["api", "buildkite", "gitlab"]

          record_affinity_outcome(fleet_name, affinity_outcome)
          record_quiet_host_outcome(fleet_name, Map.get(context, :quiet_host_outcome))
          note_quiet_host_dispatch(context.node_name, Map.get(context, :quiet_host_outcome))

          # Open the per-Pod billing session only after dispatch
          # commits — JIT minted, PG marked running, CH state
          # transitioned. Opening earlier (e.g. at claim-win in
          # `Jobs.record_claimed/3`) leaks a session on every
          # mid-dispatch failure since `release_safely/3` only
          # re-queues the CH row and releases the PG claim — the
          # session row would sit open and Billing would clamp it
          # to the 6h max-lifetime.
          RunnerSessions.open(%{
            workflow_job_id: candidate.workflow_job_id,
            account_id: candidate.account_id,
            fleet_name: Map.get(candidate, :fleet_name, fleet_name),
            platform: resources.platform,
            vcpus: resources.vcpus,
            memory_gb: resources.memory_gb,
            pod_name: pod_name,
            node_name: node_name,
            image: switched_image || Map.get(context, :image),
            runner_name: runner_name,
            executed_workflow_job_id: if(assigned_job?, do: candidate.workflow_job_id),
            repository: Map.get(candidate, :repository, ""),
            workflow_name: Map.get(candidate, :workflow_name, ""),
            started_at: claim.claimed_at
          })

          # On GitHub this binding arrives later, on the `in_progress`
          # webhook, because the JIT config is label-bound and GitHub picks
          # the job. A Buildkite acquisition token names one job UUID, so
          # the binding is already certain and the claim can carry it now.
          # Machine metrics resolve through it, and without it a Buildkite
          # job would chart nothing.
          if assigned_job? do
            Claims.record_execution(runner_name, candidate.workflow_job_id, candidate.account_id)
          end

          clear_dispatched_payload(candidate)

          if provider(candidate) == "api", do: dispatch_api_job_started(candidate.workflow_job_id)

          Logger.info("runners: dispatched",
            account: account.name,
            sa: sa_name,
            runner: runner_name,
            fleet: fleet_name,
            workflow_job_id: candidate.workflow_job_id
          )

          {:ok,
           %{
             credential: credential,
             account: account,
             runner_name: runner_name,
             workflow_job_id: candidate.workflow_job_id,
             fleet_on_cluster_network: Catalog.fleet_on_cluster_network?(fleet_name),
             fleet_platform: Catalog.fleet_platform(fleet_name),
             fleet_site: Map.get(context, :site),
             xcode_version: xcode_version,
             # Per-account cache-signing grant — trusted jobs only. nil for an
             # untrusted (fork) job or when minting is unconfigured; the runner
             # then falls back to the MAC default (machine-local), so an
             # untrusted job's cache is never account-portable.
             # GitHub may run another job on this runner than the one claimed, so
             # a poller that says its runner asks for the grant of the job it
             # actually executes (`CacheVolumes.cache_grant/1`) gets none here.
             cache_signing_grant:
               if(trusted,
                 do:
                   CacheGrant.mint(candidate.account_id,
                     site: runner_grant_site(fleet_name, context),
                     platform: Catalog.fleet_platform(fleet_name)
                   )
               )
           }}
        else
          {:error, reason} = err ->
            release_safely(candidate, claim, reason)
            unstamp_owner_label(namespace, pod_name)
            err
        end

      {:error, :not_found} ->
        Logger.warning("runners: claimed entry has no account row",
          account_id: candidate.account_id,
          workflow_job_id: candidate.workflow_job_id
        )

        release_safely(candidate, claim, :unknown_account)
        {:error, :unknown_account}
    end
  end

  # The Xcode the guest selects as the job's default before the runner starts
  # (`infra/runner-image/select-xcode.sh`): the one the job's profile names, so
  # a pool whose image holds several Xcodes runs each job on its own. It is a
  # default, not a pin: a workflow that switches Xcode itself is respected. A
  # job routed to a legacy pool, or whose profile is gone, gets the pool's
  # Xcode, and a pool on a hand-picked image has none, which keeps the image's.
  defp job_xcode_version(candidate, %{platform: :macos}, pool) do
    case Profiles.get_for_dispatch_label(candidate.account_id, Map.get(candidate, :requested_dispatch_label)) do
      %Profile{platform: :macos, xcode_version: version} when is_binary(version) and version != "" -> version
      _ -> Map.get(pool, :xcode_version)
    end
  end

  defp job_xcode_version(_candidate, _resources, _pool), do: nil

  # A bundle pool holds several Xcodes, so its runners are named after the
  # Xcode the job selects, like a catalog pool's.
  defp named_pool(%{xcode_bundle: bundle} = pool, xcode_version) when is_binary(bundle),
    do: %{pool | xcode_version: xcode_version}

  defp named_pool(pool, _xcode_version), do: pool

  defp runner_grant_site(fleet_name, context) do
    case Catalog.fleet_platform(fleet_name) do
      :linux -> Sites.shard_storage_site(Map.get(context, :node_name))
      _ -> Map.get(context, :site)
    end
  end

  # `Jobs.record_running` can raise on ClickHouse connectivity
  # failures (Tuist.IngestRepo is :async by default but the
  # underlying connection pool surfaces hard errors). A raise
  # after `Claims.mark_running/3` would leave PG in `running`
  # (which `Claims.list_stale/1` skips), the cap consumed
  # forever, and the runner stranded because no JIT ever
  # reached the VM. Catch it, surface as `{:error, _}` so the
  # `with`'s `else` runs `release_safely` and the
  # `workflow_job` returns to the queued pool.
  defp record_running_safe(workflow_job_id, runner_name) do
    Jobs.record_running(workflow_job_id, runner_name)
    :ok
  rescue
    e ->
      Logger.warning("runners: record_running raised; releasing claim",
        workflow_job_id: workflow_job_id,
        runner: runner_name,
        ch_error: Exception.message(e)
      )

      {:error, :record_running_failed}
  end

  # Order matters: write `queued` to CH BEFORE deleting the PG
  # claim. If we deleted PG first and then crashed, the CH row
  # would stay `claimed`, `pick_queued` would skip it, and no
  # PG claim would remain for `StaleClaimsWorker` to recover —
  # the workflow_job would be stranded permanently.
  #
  # With CH first:
  #
  #   * Both succeed → row back in the queued pool immediately.
  #   * CH ok, PG delete fails / crash → CH says queued, PG
  #     still claimed. The next poll skips rows already claimed
  #     in PG (or loses the claim race once and tries the next
  #     queued row), so later workflow_jobs can still dispatch
  #     while `StaleClaimsWorker` cleans up the stale PG row.
  #   * CH fails → leave PG alone; the stale-worker will both
  #     drop the PG row AND re-INSERT `queued` to CH on its
  #     normal recovery path.
  # `Claims.release/2` re-queues the lifecycle row in the same
  # transaction as the claim delete, so a failed dispatch either
  # fully returns the job to the queue or leaves the claim intact
  # for the stale-claims worker — never a half-released state.
  defp release_safely(candidate, claim, reason) do
    case Claims.release(candidate.workflow_job_id, claim.claimed_at, "dispatch_failed") do
      :ok ->
        Logger.info("runners: dispatch failed after the claim; job handed back",
          workflow_job_id: candidate.workflow_job_id,
          original_reason: inspect(reason)
        )

        :ok

      {:error, :stale_claim} ->
        # Stale-claims worker already released this row and
        # something else re-claimed it; leave it alone.
        Logger.warning("runners: release skipped (claim went stale)",
          workflow_job_id: candidate.workflow_job_id,
          original_reason: inspect(reason)
        )

        :ok
    end
  end

  # The owner label gates dispatch egress (see the @owner_label_stamp_attempts
  # note) so it is stamped as soon as the claim is won, before the JIT mint.
  defp stamp_owner_label(namespace, pod_name, account) do
    patch = %{"metadata" => %{"labels" => %{@owner_label => account.name}}}
    patch_pod_labels(namespace, pod_name, patch, @owner_label_stamp_attempts)
  end

  # A warm shape runner takes an account-image job by running the job's image:
  # its runner container does not exist until the poller exits, so patching the
  # image is enough. The annotation, set in the same patch, keeps the Pod from
  # taking another job should this dispatch still fail (`switched?/1`), and the
  # controller from reading its image as stale. Unlike the label stamps this
  # must succeed: on the wrong image the job would run in the wrong environment.
  defp switch_image(namespace, pod_name, fleet_name, candidate) do
    image = Map.get(candidate, :runner_image)

    if is_binary(image) and not Catalog.image_pool?(fleet_name) do
      patch = %{
        "metadata" => %{"annotations" => %{@switched_image_annotation => image}},
        "spec" => %{"containers" => [%{"name" => "runner", "image" => image}]}
      }

      case K8sClient.patch_pod(namespace, pod_name, patch) do
        {:ok, _pod} ->
          {:ok, image}

        {:error, :not_found} ->
          {:error, :pod_retiring}

        {:error, reason} ->
          Logger.warning("runners: could not switch the runner image; handing the job back",
            pod: pod_name,
            workflow_job_id: candidate.workflow_job_id,
            reason: inspect(reason)
          )

          {:error, :image_switch_failed}
      end
    else
      {:ok, nil}
    end
  end

  # A dispatch that fails after the stamp returns the job to the queue but the
  # Pod never received a credential, so it is idle again. Left stamped, the
  # Pod reads as busy: the pool cannot scale it down or count it as warm, and
  # `OrphanedStampedPodsWorker` deletes it, so every failed mint cost a runner.
  defp unstamp_owner_label(namespace, pod_name) do
    patch_pod_labels(
      namespace,
      pod_name,
      %{"metadata" => %{"labels" => %{@owner_label => nil}}},
      @owner_label_stamp_attempts
    )
  end

  # The account label marks a Pod as committed (`committed?/1`), so a Pod that
  # polls again after a lost dispatch response drains instead of serving a second
  # job, and it attributes host logs to the account. It is stamped only after the
  # dispatch fully commits, NOT alongside the owner label: a dispatch that fails
  # after the stamp re-queues the job while the Pod keeps polling, and the label
  # would then mark a Pod that never ran a job. Best-effort.
  defp stamp_account_label(namespace, pod_name, account) do
    labels = %{@account_label => Integer.to_string(account.id)}
    patch_pod_labels(namespace, pod_name, %{"metadata" => %{"labels" => labels}}, @owner_label_stamp_attempts)
  end

  # A job is trusted only when its workflow run's head repository is the base
  # repository — a same-repo push or PR, whose author has write access — not a
  # fork. A merge queue's run names the base repository even for a fork's pull
  # request, so its queued pull requests are checked too
  # (`Identity.verify_merge_queue/1`). Fail-closed: a missing run id, an API
  # error, an unexpected response shape, or any exception is treated as
  # UNTRUSTED, so the cache volume is withheld and the job runs cold rather than
  # risk a fork poisoning the shared master. Runs in the committed-dispatch path,
  # so an error here only costs warmth, never correctness.
  #
  # GitHub's answer comes from the run its `workflow_run` webhook reported
  # (`WorkflowRuns`), and from its API only when that run is not stored or does
  # not name both repositories: one API call per job would spend a busy
  # installation's hourly limit.
  defp job_trusted?(candidate, account) do
    case provider(candidate) do
      "api" -> false
      "gitlab" -> false
      "bitrise" -> true
      "buildkite" -> Buildkite.job_trusted?(account.id, candidate.workflow_job_id)
      _github -> github_job_trusted?(candidate, account)
    end
  end

  defp github_job_trusted?(candidate, account) do
    case github_job_trust(candidate, account) do
      :ok ->
        true

      {:error, reason} ->
        CacheGrant.log_refusal(candidate, reason)
        false
    end
  end

  defp github_job_trust(candidate, account) do
    with run_id when is_integer(run_id) <- Map.get(candidate, :workflow_run_id),
         repository when is_binary(repository) and repository != "" <- Map.get(candidate, :repository),
         :unknown <- stored_same_repository(candidate, account, run_id, repository),
         :unknown <- api_same_repository(account, run_id, repository) do
      {:error, :run_unavailable}
    else
      {:ok, true} -> Identity.verify_merge_queue(Map.put(candidate, :provider, "github"))
      {:ok, false} -> {:error, :not_same_repository}
      _ -> {:error, :run_unavailable}
    end
  rescue
    _ -> {:error, :check_failed}
  end

  defp stored_same_repository(%{run_attempt: attempt}, account, run_id, repository) when is_integer(attempt) do
    with %{"head_repository" => %{"id" => head_id}, "repository" => %{"id" => base_id, "full_name" => full_name}}
         when is_integer(head_id) and is_integer(base_id) and is_binary(full_name) <-
           WorkflowRuns.get(account.id, run_id, attempt),
         true <- String.downcase(full_name) == String.downcase(repository) do
      {:ok, head_id == base_id}
    else
      _ -> :unknown
    end
  end

  defp stored_same_repository(_candidate, _account, _run_id, _repository), do: :unknown

  defp api_same_repository(account, run_id, repository) do
    with {:ok, installation} <- VCS.get_github_app_installation_for_account(account.id),
         {:ok, run} <-
           GitHubClient.get_workflow_run(%{
             repository_full_handle: repository,
             installation: installation,
             run_id: run_id
           }),
         head when is_binary(head) <- get_in(run, ["head_repository", "full_name"]),
         base when is_binary(base) <- get_in(run, ["repository", "full_name"]) do
      {:ok, String.downcase(head) == String.downcase(base)}
    else
      _ -> :unknown
    end
  end

  defp patch_pod_labels(namespace, pod_name, patch, attempts_left) do
    case K8sClient.patch_pod(namespace, pod_name, patch) do
      # A Pod deleted gracefully still takes the patch while its guest halts.
      # The controller deletes an idle Pod only if nothing changed on it, so
      # either this label came first and kept the Pod, or this sees it going.
      {:ok, pod} ->
        if retiring?(pod), do: {:error, :pod_retiring}, else: :ok

      # Deleted since `check_not_stale/3` read it: the guest is halting and
      # will not run a job, so the caller hands the job back to the queue.
      {:error, :not_found} ->
        {:error, :pod_retiring}

      {:error, reason} when attempts_left > 1 ->
        Logger.warning("runners: pod label stamp failed; retrying",
          pod: pod_name,
          reason: inspect(reason)
        )

        Process.sleep(@owner_label_stamp_retry_backoff_ms)
        patch_pod_labels(namespace, pod_name, patch, attempts_left - 1)

      {:error, reason} ->
        Logger.warning(
          "runners: pod label stamp failed after retries; Pod stays in the idle dispatch NetworkPolicy and a server rollout may perturb its egress",
          pod: pod_name,
          reason: inspect(reason)
        )

        # Non-fatal on purpose. The claim is already won here; failing
        # dispatch would strand the job, and a sustained apiserver
        # outage would block all dispatch. Degrade to "running without
        # the label" rather than dropping the job. Per-account cap
        # accounting reads from Postgres, not these labels.
        :ok
    end
  end

  # The GitHub org login to register the runner under — the owner of
  # the repo whose workflow_job we're serving. This is NOT
  # `account.name`: a Tuist account handle can differ from the GitHub
  # org login it's connected to, and the org-scoped JIT endpoint
  # (`/orgs/<org>/actions/runners/generate-jitconfig`) 404s on the
  # wrong login, stranding every job in a claim→mint-fail→requeue
  # loop. The installation's org owns the repo, so the repo owner is
  # the correct login; fall back to `account.name` only when the
  # candidate carries no repository (synthetic rows).
  defp github_org_login(%{repository: repository}, account) when is_binary(repository) do
    case String.split(repository, "/", parts: 2) do
      [owner, _repo] when owner != "" -> owner
      _ -> account.name
    end
  end

  defp github_org_login(_candidate, account), do: account.name

  defp provider(candidate), do: Map.get(candidate, :provider) || "github"

  # The runner gets its grant from the node's cache agent, which only Linux
  # cache volumes deploy.
  defp execution_grant?(candidate, fleet_name, context) do
    provider(candidate) == "github" and Catalog.fleet_platform(fleet_name) == :linux and
      Map.get(Map.get(context, :guest, %{}), :execution_grant) == true and
      Tuist.Environment.runner_cache_volumes_enabled?(:linux)
  end

  # The one place the two CI providers genuinely diverge. Both hand the Pod
  # a short-lived credential that lets it take exactly one unit of work;
  # what differs is how tightly that credential is bound. GitHub mints a
  # JIT config against a label set and then chooses the job itself, so the
  # runner may end up running something other than the candidate we
  # claimed. Buildkite mints a token against one job UUID, so it cannot.
  defp mint_credential(account, candidate, name_prefix, dispatch_label, runner_labels) do
    case provider(candidate) do
      "api" ->
        mint_api_acquisition(account, candidate, name_prefix)

      "bitrise" ->
        mint_bitrise_acquisition(account, candidate, name_prefix)

      "gitlab" ->
        mint_gitlab_acquisition(account, candidate, name_prefix)

      "buildkite" ->
        mint_buildkite_acquisition(account, candidate, name_prefix)

      _github ->
        mint_github_jit(
          account,
          github_org_login(candidate, account),
          candidate,
          name_prefix,
          dispatch_label,
          runner_labels
        )
    end
  end

  defp mint_gitlab_acquisition(account, candidate, name_prefix) do
    case GitLab.mint_acquisition(account.id, candidate.workflow_job_id) do
      {:ok, acquisition} -> {:ok, Map.put(acquisition, :kind, :gitlab), runner_name(name_prefix)}
      {:error, reason} -> {:error, {:gitlab_mint_failed, mint_failure_scope(reason)}}
    end
  end

  defp mint_api_acquisition(account, candidate, name_prefix) do
    case APIJobs.mint_acquisition(account.id, candidate.workflow_job_id) do
      {:ok, job} -> {:ok, %{kind: :api, job: job}, runner_name(name_prefix)}
      # A missing payload is a settled job, or a previously dispatched job that
      # reconciliation requeued. APIJobs settles the latter instead of replaying.
      {:error, _reason} -> {:error, {:api_job_mint_failed, :workflow_job}}
    end
  end

  # Drop secrets only the executor needed. A pre-commit failure can still retry
  # from the full payload. If reconciliation requeues a dispatched job later,
  # acquisition fails it rather than replaying a cleared or stripped payload.
  # A Pod polling after a lost response gets a 410. Best effort:
  # completion and the expiry sweeps clear whatever this misses.
  defp clear_dispatched_payload(candidate) do
    if provider(candidate) in ["api", "gitlab"] and FeatureFlags.runner_payload_minimization_enabled?() do
      case provider(candidate) do
        "api" -> APIJobs.purge_payload(candidate.workflow_job_id)
        "gitlab" -> GitLab.strip_dispatched_payload(candidate.workflow_job_id)
      end
    end
  rescue
    exception ->
      Logger.warning("runners: clearing dispatched payload failed",
        workflow_job_id: candidate.workflow_job_id,
        reason: inspect(exception.__struct__)
      )

      :ok
  end

  # Best effort, after the dispatch committed: a lost event costs the caller
  # the started notification, never the job.
  defp dispatch_api_job_started(workflow_job_id) do
    APIJobs.dispatch_started(workflow_job_id)
  rescue
    exception ->
      Logger.warning("runners: api job started event failed",
        workflow_job_id: workflow_job_id,
        reason: inspect(exception.__struct__)
      )

      :ok
  end

  defp mint_bitrise_acquisition(account, candidate, name_prefix) do
    case Bitrise.mint_acquisition(account.id, candidate.workflow_job_id) do
      {:ok, acquisition} -> {:ok, Map.put(acquisition, :kind, :bitrise), runner_name(name_prefix)}
      {:error, reason} -> {:error, {:bitrise_mint_failed, mint_failure_scope(reason)}}
    end
  end

  defp mint_buildkite_acquisition(account, candidate, name_prefix) do
    runner_name = runner_name(name_prefix)

    case Buildkite.mint_acquisition(account.id, candidate.workflow_job_id) do
      {:ok, acquisition} ->
        {:ok, Map.put(acquisition, :kind, :buildkite), runner_name}

      {:error, reason} ->
        Logger.error("runners: buildkite acquisition mint failed",
          account: account.name,
          runner: runner_name,
          reason: inspect(reason),
          workflow_job_id: candidate.workflow_job_id
        )

        {:error, {:buildkite_mint_failed, mint_failure_scope(reason)}}
    end
  end

  # `:account` sends the claim loop on to a different account's queue, the
  # right move when the installation itself is broken and every job behind
  # it would fail the same way. A per-job failure only skips that job.
  defp mint_failure_scope(:not_found), do: :account
  defp mint_failure_scope(:unauthorized), do: :account
  defp mint_failure_scope(_reason), do: :workflow_job

  defp mint_github_jit(account, github_org, candidate, name_prefix, dispatch_label, runner_labels) do
    runner_name = runner_name(name_prefix)

    # Resolve the full installation row (carries `installation_id`
    # AND `client_url`) instead of just the integer id. The JIT
    # mint must hit the same GitHub host the webhook arrived from
    # — github.com for SaaS, the customer's GHES host otherwise.
    # Without this we'd silently mint a github.com runner for a
    # GHES org with the same login.
    #
    # `runner_labels` carries the OS/arch identification triple
    # (e.g. `["self-hosted", "macOS", "ARM64"]` for the Mac fleet,
    # `["self-hosted", "Linux", "X64"]` for the Hetzner Cloud
    # fleet); `dispatch_label` is appended so the customer's
    # `runs-on` matches and GitHub binds the workflow_job to this
    # specific pool's runner. `tuist-env-<environment>` names the
    # deployment that minted it: staging and production dispatch the
    # same pool labels for the same organization, so a job that must run
    # on one environment's image (runner-image-line-probes.yml) adds it
    # to `runs-on`.
    # Match GitHub-hosted's workspace path so on-disk artifacts
    # that bake absolute paths (SwiftPM `.build/checkouts/`,
    # DerivedData, `actions/cache` payloads) work interchangeably
    # between hosted and self-hosted runs. The runner images
    # create a `runner` user with the corresponding HOME on each
    # OS — `/Users/runner` on macOS, `/home/runner` on Linux.
    #
    # Linux Pods share this directory with the dockerd sidecar so
    # `jobs.<id>.container` jobs work; the mount path is `workPath`
    # in `infra/runners-controller/internal/podtemplate`, and the two
    # have to move together.
    work_folder =
      if "macOS" in runner_labels do
        "/Users/runner/work"
      else
        "/home/runner/work"
      end

    with {:ok, installation} <- VCS.get_github_app_installation_for_account(account.id),
         {:ok, %{encoded_jit_config: jit, runner_name: runner_name}} <-
           GitHubClient.generate_jit_config(installation, github_org, %{
             name: runner_name,
             labels: runner_labels ++ [dispatch_label, "tuist-env-#{Tuist.Environment.deploy_env_name()}"],
             work_folder: work_folder,
             repository_full_handle: Map.get(candidate, :repository)
           }) do
      {:ok, %{kind: :github, jit: jit}, runner_name}
    else
      {:error, :not_found} ->
        Logger.warning("runners: no GitHub App installation for account",
          account: account.name,
          account_id: account.id
        )

        {:error, {:github_mint_failed, :account}}

      {:error, :not_installed} ->
        Logger.warning("runners: GitHub App not installed on org", account: account.name)
        {:error, {:github_mint_failed, :account}}

      {:error, {:repository_administration_permission_required, status, _body}} ->
        # The repository endpoint is only tried after the organization one
        # 404s, i.e. for a personal account. It needs `administration: write`,
        # which the Tuist App does not request, so there is nothing for the
        # customer to accept: runners need an organization-owned repository.
        # No retry can succeed, so dispatch refuses the job
        # (`refuse_unmintable_job/1`) instead of parking it.
        Logger.error(
          "runners: GitHub refused a repository runner (403); the repository is not owned by a " <>
            "GitHub organization, which Tuist runners require",
          account: account.name,
          repo: Map.get(candidate, :repository),
          status: status,
          workflow_job_id: candidate.workflow_job_id
        )

        {:error, {:github_mint_failed, :repository_not_org_owned}}

      {:error, {:repository_jit_config_not_found, status, _body}} ->
        Logger.error("runners: GitHub repository runner endpoint returned not found",
          account: account.name,
          repo: Map.get(candidate, :repository),
          status: status,
          workflow_job_id: candidate.workflow_job_id
        )

        {:error, {:github_mint_failed, :repository}}

      {:error, reason} ->
        Logger.error("runners: GitHub jit mint failed",
          account: account.name,
          org: github_org,
          runner: runner_name,
          reason: inspect(reason),
          workflow_job_id: candidate.workflow_job_id
        )

        {:error, {:github_mint_failed, :workflow_job}}
    end
  end

  # GitHub's `create JIT config` API caps `name` at 64 characters and
  # reserves the name as soon as it creates the config. If the HTTP
  # response or a later local state write fails before the Pod receives
  # that JIT, retrying the same name loops forever on 409 "Already
  # exists", so every mint appends a fresh random suffix and truncates
  # the prefix to fit.
  defp runner_name({prefix, suffix_bytes}) do
    suffix = "-" <> (suffix_bytes |> :crypto.strong_rand_bytes() |> Base.encode16(case: :lower))

    String.slice(prefix, 0, @runner_name_max_length - byte_size(suffix)) <> suffix
  end

  # Customers read the runner name in GitHub's runner list and in a job's
  # "Set up job" step, so a catalog macOS runner is named after what the
  # job runs on: the guest's macOS version, the pool's Xcode version and
  # the shape, e.g. `tuist-macos-26.6-xcode-27.0-8vcpu-24gb-<hex>`. The
  # Pod name carries the Xcode version alone, as `27-0`, which reads as a
  # macOS version. The macOS version is the one the guest reports, so an
  # image on a newer macOS names itself; a guest that reports none gets
  # `tuist-macos-xcode-27.0-…`.
  #
  # That prefix is shared by every runner of an account on the same Xcode
  # and shape, and claims, sessions and the dashboard's runner link look a
  # runner up by name within its account, so its suffix carries 48 random
  # bits. Every other Pod keeps its own name as the prefix, which is
  # unique per Pod, so 32 bits only have to keep one Pod's mints apart.
  defp runner_name_prefix(
         _sa_name,
         %{platform: :macos, vcpus: vcpus, memory_gb: memory_gb},
         %{xcode_version: xcode_version},
         guest
       )
       when is_binary(xcode_version) and xcode_version != "" do
    macos =
      case Map.get(guest, :os_version) do
        version when is_binary(version) and version != "" -> "macos-#{version}"
        _ -> "macos"
      end

    {"tuist-#{macos}-xcode-#{xcode_version}-#{vcpus}vcpu-#{memory_gb}gb", 6}
  end

  defp runner_name_prefix(sa_name, _resources, _pool, _guest), do: {sa_name, 4}

  defp pool_label(%{"metadata" => %{"labels" => labels}}) when is_map(labels) do
    case Map.get(labels, @pool_label) do
      v when is_binary(v) and v != "" -> {:ok, v}
      _ -> {:error, :no_pool_label}
    end
  end

  defp pool_label(_), do: {:error, :no_pool_label}

  # Profile-aware dispatch labelling: prefer the customer-facing
  # label the workflow_job carried in `runs-on:` (e.g.
  # `tuist-default`), which the webhook stored on the candidate's
  # CH row. Fall back to the pool's internal `dispatchLabel`
  # (e.g. `shape-linux-4vcpu-16gb`) only when the candidate's
  # `requested_dispatch_label` is missing — that path only fires
  # for legacy rows enqueued before the requested-label column
  # existed.
  defp pick_dispatch_label(candidate, pool_dispatch_label) do
    case Map.get(candidate, :requested_dispatch_label, "") do
      label when is_binary(label) and label != "" -> label
      _ -> pool_dispatch_label
    end
  end

  # The polling Pod's name. The controller's podtemplate stamps
  # Pods + SAs with the same name, so the SA name IS the Pod name.
  defp pod_name_from_sa(sa_name), do: sa_name

  # Compare the polling Pod's runner-container image to the
  # RunnerPool's `spec.image`. When the chart bumps the digest pin,
  # idle Running Pods that are still on the old image return
  # `{:error, :drain}` here, which the web layer translates to HTTP
  # 410. The Pod's `dispatch-poll.sh` handles 410 by exiting cleanly;
  # the EXIT trap halts the VM and the runner-pool reconciler reaps
  # the Pod and creates a replacement on the current image.
  #
  # Drains are paced by the controller, which marks only a capped number
  # of stale Pods `tuist.dev/drain-eligible` at a time so a digest roll
  # doesn't make the whole fleet pull the new image at once and collapse
  # the warm pool. See `drain_eligible?/1`.
  #
  # Guarded by `K8sClient` lookups that may fail (Pod / RunnerPool
  # gone, in-cluster client misconfigured). Any lookup failure is
  # downgraded to `:ok` — refusing dispatch on a transient k8s blip
  # would stall the whole pool. The drain check is opportunistic
  # cleanup, not a correctness gate; the reconciler's
  # Pending-stale path catches the unhappy long-tail.
  # Returns {:ok, %{node_name, runner_image, image}}, read from the same Pod
  # object the staleness check already fetches (no extra API call):
  # `node_name` so the caller can score volume affinity for this node (nil
  # when the lookup fails or spec.nodeName isn't set yet; affinity then
  # degrades to "no preference"), `runner_image` the image an image pool's
  # Pod takes jobs for (`:any` elsewhere), and `image` the runner
  # container's image, recorded on the billing session so runner image
  # rollouts attribute the job to the image that ran it. {:error, :drain}
  # still short-circuits a stale Pod.
  defp check_not_stale(namespace, sa_name, fleet_name) do
    pod_name = pod_name_from_sa(sa_name)

    case K8sClient.get_pod(namespace, pod_name) do
      {:error, :not_found} ->
        {:error, :pod_retiring}

      {:ok, pod} ->
        cond do
          # The controller reports a Pod stopped and then deletes it, and the
          # guest keeps polling until it halts. A job claimed in that window
          # stays on a runner that never starts until PodReconciliationWorker
          # releases it, 15 minutes later.
          retiring?(pod) ->
            {:error, :pod_retiring}

          operator_drain?(pod) ->
            Logger.info("runners: honoring operator drain",
              pod: pod_name,
              fleet: fleet_name
            )

            {:error, :drain}

          committed?(pod) ->
            # The account label is stamped only after a claim fully commits, and a
            # committed Pod that received its JIT runs the job in place and never
            # polls again. So a committed Pod polling HERE means its dispatch
            # response was lost and the runner never started — it must not be
            # handed a second, possibly different, account's job. 410 so the
            # guest halts and the runner-pool reconciler replaces it with a fresh
            # Pod.
            Logger.info("runners: reaping committed-but-polling pod",
              pod: pod_name,
              fleet: fleet_name
            )

            {:error, :pod_committed}

          Catalog.image_pool?(fleet_name) ->
            # Each Pod of an image pool runs the image of the job it was
            # created for, never the pool's, so it is never stale; it takes
            # only jobs of its own image. The image is the runner container's,
            # read from the Pod the controller created, not from the guest.
            image = runner_image_of(pod)
            {:ok, %{node_name: node_name_of(pod), runner_image: image, image: image}}

          true ->
            check_image_staleness(namespace, fleet_name, pod)
        end

      _ ->
        # Pod unreadable (transient apiserver blip / not in cluster). We can't
        # check commitment or staleness; degrade to "no preference" and let the
        # claim path proceed, same as a pool-lookup miss.
        unreadable_pod(fleet_name)
    end
  end

  # A Pod that may run an account's image takes no job while it is unreadable.
  defp unreadable_pod(fleet_name) do
    may_run_account_image? = Catalog.image_pool?(fleet_name) or Catalog.switch_image_pool(fleet_name) != nil
    runner_image = if may_run_account_image?, do: nil, else: :any
    {:ok, %{node_name: nil, runner_image: runner_image, image: nil}}
  end

  defp runner_image_of(pod) do
    case pod_image(pod) do
      {:ok, image} -> image
      :error -> nil
    end
  end

  defp retiring?(pod), do: get_in(pod, ["metadata", "deletionTimestamp"]) != nil

  # A Pod carries the account label once its dispatch has committed.
  defp committed?(pod), do: is_binary(get_in(pod, ["metadata", "labels", @account_label]))

  defp switched?(pod), do: is_binary(get_in(pod, ["metadata", "annotations", @switched_image_annotation]))

  # The controller annotates a Pod with the agent bundle it injected. Without
  # the bundle a job's image has no runner to start.
  defp image_switch?(pod), do: get_in(pod, ["metadata", "annotations", @agent_image_annotation]) not in [nil, ""]

  defp operator_drain?(pod), do: get_in(pod, ["metadata", "labels", @operator_drain_label]) == "true"

  defp check_image_staleness(namespace, fleet_name, pod) do
    seen = %{
      node_name: node_name_of(pod),
      runner_image: :any,
      image: runner_image_of(pod),
      image_switch: image_switch?(pod)
    }

    # A Pod switched to a job's image whose dispatch then failed no longer runs
    # the pool's image, so it must not take another job.
    with false <- switched?(pod),
         {:ok, pool} <- K8sClient.get_runner_pool(namespace, fleet_name),
         {:ok, pool_image} <- pool_image(pool),
         {:ok, pod_image} <- pod_image(pod) do
      cond do
        pod_image == pool_image ->
          {:ok, seen}

        # The post-promotion check found this image regressed its line
        # (`ImageRollouts.withdrawn_image?/1`), so a stale Pod still on it
        # stops at once instead of waiting for the controller's roll pace.
        not drain_eligible?(pod) and not ImageRollouts.withdrawn_image?(pod_image) ->
          # Stale, but the controller hasn't marked this Pod
          # drain-eligible yet — it paces the rollout by labeling only a
          # capped number of stale Pods at a time. Keep polling; we'll
          # 410 once the controller labels it.
          {:ok, seen}

        true ->
          Logger.info("runners: draining stale pod",
            pod: get_in(pod, ["metadata", "name"]),
            fleet: fleet_name,
            pod_image: pod_image,
            pool_image: pool_image
          )

          {:error, :drain}
      end
    else
      true ->
        {:error, :drain}

      # Pool lookup / image parse failed but we have the Pod; degrade to "not
      # stale" with the Pod's node for affinity.
      _ ->
        {:ok, seen}
    end
  end

  defp node_name_of(%{"spec" => %{"nodeName" => node_name}}) when is_binary(node_name) and node_name != "", do: node_name

  defp node_name_of(_), do: nil

  defp pool_image(%{"spec" => %{"image" => image}}) when is_binary(image) and image != "", do: {:ok, image}
  defp pool_image(_), do: :error

  defp pod_image(%{"spec" => %{"containers" => [%{"image" => image} | _]}}) when is_binary(image) and image != "",
    do: {:ok, image}

  defp pod_image(_), do: :error

  # True when the controller has marked this Pod drain-eligible for the
  # current roll wave. Missing metadata/labels, or the label absent or
  # not "true", → false, so an unlabeled stale Pod is never 410'd.
  defp drain_eligible?(pod) do
    get_in(pod, ["metadata", "labels", @drain_eligible_label]) == "true"
  end
end
