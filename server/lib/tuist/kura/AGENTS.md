# Kura control plane

- Admission permits claims up to 90% of allocatable disk, retaining 10% on
  top of the managed kubelet's existing nodefs reserve. This remains full-claim
  reservation accounting; scheduler requests and filesystem quotas are unchanged.

- `Origins` and `Demand` sort bulk upsert rows by their full conflict keys before
  insertion so concurrent overlapping batches acquire locks in a consistent
  order. Keep this ordering at the write boundary, including backfills and
  write-through calls; sorted account key-share locks alone do not order the
  subsequent rollup/lifecycle writes.

- `kura_replica_spread` is default off. In a region with no
  `replica_spread_topology_key` it renders `replicaSpreadTopologyKey:
  kubernetes.io/hostname` with a `+host-spread` revision (`Regions.host_spread?/2`),
  and capacity treats each node as its own spread value for that account. The
  controller then rebuilds a colocated standby on another host, or holds it
  while none can take it. Unflagged accounts keep their manifest and revision.

- Capacity counts every node-local volume on a region's nodes that no claim is bound to (a quarantined replica's retained volume, a Released volume awaiting deletion) at its provisioned size, in the region total and in the node's headroom. No pod requests that disk, so the scheduler would otherwise hand it out again. Failing to list volumes leaves the reading unknown, the same as failing to list pods.

- Demand has two clocks. `last_cache_demand_at` moves on any cache demand, including legacy endpoint resolution and runner dispatch; `last_cache_traffic_at` moves only on traffic (managed usage reports with requests, activation-gateway admissions), passed as `Demand.record(id, origin, traffic: true)`. Air inactivity and Air drain cancellation read the traffic clock; every other plan reads demand. An Air service period with no traffic archives as `:idle`, which only traffic returns until `Demand.idle_hold_days/0` passes or the account leaves Air; resolution then neither reports provisioning nor kicks it, and project seeding declines. The Air clock is bounded below by the current service start, so a return by demand alone still gets its full window. Never let a resolution-only path set `traffic: true`, or zero-traffic instances cycle back into service.

- Storage sizing counts `disk_pressure` events as eviction activity to block occupancy shrink, but excludes their bytes from turnover and invalidates all retention ages for the affected account-region-day. Keep snapshots reporting configured ring budgets; runtime pressure caps belong to backfill, not the resize denominator.

- Region location metadata follows the active fleet's physical datacenter:
  production EU-West is OVH Gravelines (`FR-HDF`); the Paris Mac runner cache
  remains `FR-IDF`. Keep physical OTel location separate from stable region IDs,
  pool/storage identifiers, and Route53 latency-region mappings.

- Every managed public host-network region needs a distinct Route53 `aws_region`
  mapping. Stable-enabled retirement requires a supported, fresh stable-ready
  survivor; unsupported destinations must never allow the last advertiser to
  drain. Cover moves and multi-region hand-out when extending the catalog.

- `Identity` separates permanent `accounts.kura_tenant_id` from the current account name. Use the permanent identity for storage, workload names and selectors, peer endpoint hostnames, peer CA lookup and enrollment. Use the current name for client hostnames and authorization grants.
- Identity's endpoint migration and rename helpers report their actual effective flag decisions to `Tuist.Observability`, preserving short-circuit defaults and without selecting a tenant from a flag actor. Their optional preloaded flag map supports bounded operator evaluation without cache reads; rename eligibility must still consult real managed-server/self-hosted-client existence when its default and rollout gate do not short-circuit.
- Account rename changes client hostnames and their manifest revision only after the separate per-account `kura_account_endpoint_migration` flag is enabled (default off in all environments, including already-renamed accounts). While paused, preserve live CR client fields during image/resource applies, fail closed on observation errors, retain published public URLs and emit no redirects; do not guess the live host from the original tenant. Unrenamed accounts still reconcile ordinary template changes. Toggling off freezes deployed routing instead of reverting it. Keep the rendered StatefulSet, peer identity and volume claims unchanged. Retain unexpired historical client hostnames in `clientHostAliases`; `Identity.client_handles/1` filters per-name 90-day deadlines while `Identity.handles/1` preserves identity and attribution for the account lifetime. With migration enabled, deadline expiry changes the manifest revision so the ordinary tick withdraws DNS/ingress/TLS aliases. A pause defers withdrawal without extending deadlines. Publish the new endpoint through existing activation readiness checks; only activated public URLs can be redirect targets. Mesh responses refresh current handle and all authorization aliases even while endpoint migration is paused.
- Keep retired handles reserved in `account_handle_reservations`; telemetry resolves those bindings to the immutable account ID. Signed cache/Bazel analytics use `Projects.projects_by_full_handles/1`, which also resolves reservations; old runtime fallbacks and queued events must remain attributable. Do not resolve an old storage tenant through current account names.
- `AnalyticsSigning` binds a tenant-key signature to the one account the body names, read from top-level `account_handle` and `events[*].account_handle` exactly as the webhook handlers read them. A handler that takes its account or project from any other field must be added there first, or a tenant key writes past it.
- Production/canary renames for accounts with Kura deployments or self-hosted credentials require the per-account `kura_account_rename` rollout gate. Enable only after the additive CRD/controller and every serving node support the alias protocol. Missing CRD/controller support can remove old routing. The database rename trigger gives the old URL 90 days and clears the new current name's deadline; unrelated renames must not extend earlier deadlines. URL expiry never releases a name reservation.
- See [rollout and migration](../../../../../kura/docs/account-renames.md) and the identity, migration, mesh-controller and usage-controller regression suites.

- While no instance serves and a drain blocks provisioning (`Lifecycle.activation_hold/1`), activation answers 404 (a cache miss) instead of 202: reads during an `:unused` drain and every request once teardown began. A `202` there made the gateway poll for the hour the teardown's DNS barrier holds. A write during an `:unused` drain (the gateway's `X-Tuist-Cache-Activation-Write`) keeps the 202 and stamps `last_cache_upload_at`, which cancels the drain on the next tick. Drains demand can still cancel keep the 202.

- `Activation` authenticates wildcard-gateway requests before recording demand or enqueueing immediate provisioning. Resolve only current/unexpired client handles, isolate environments, enforce billing, and return managed regional URLs to avoid proxy loops. The cache backend still authorizes the full artifact request. Trusted managed usage reports refresh active accounts' demand; stale, empty, peer and self-hosted reports do not. See `infra/kura-controller/activation.md`.

- Stable DNS intent is independent of the legacy hand-out flag; never withdraw new clients' derived hostnames when that flag is disabled. Activation selects only fresh stable-ready, non-moving instances in desired regions. Invalid/expired credentials return 401; valid credentials without tenant grants return 403. Signed cache-token origins preserve coarse placement attribution; never trust geo headers relayed by the gateway. Hosted custom/registered endpoints use an explicit CLI override and must not trigger managed provisioning. Self-hosted servers expose one configured main endpoint through `/api/cache/endpoint`.

- Stable routing uses existing instance regions only when an account has no placement rows. Explicit desired/retiring rows take precedence, including an all-retiring set. Keep direct DNS intent, batched reconciliation and activation consistent without writing placement as a read side effect.

- `VolumeKeys` issues LUKS passphrases for encrypted Kura volumes to the `kura-volumes.tuist.dev` CSI node plugin through `POST /_internal/kura/volume-keys` (`TuistWeb.Internal.KuraVolumeKeysController` documents the byte-exact wire format the Go driver mirrors). Tenant keys are versioned share lists in `kura_tenant_keys`; add customer KMS shares as a new `ShareProvider` and a new key version, never by changing stored shares. The `:kura_encrypted_volumes` feature flag renders an account's instances in regions configured with `scw-local-nvme` on `kura-encrypted-nvme` (unless the region sets `encrypted_volumes: false`) and moves the manifest revision so the change rolls out.
- Cold activation polling must continue after the regional deployment closes until stable intent is published and fresh controller readiness reaches the shared projection. Keep this in the bounded unique background worker, never in the authenticated request. Stop for draining, moving, private and unclaimed instances; preserve generation/TLS/provider checks and the original job stall deadline.

- A storage claim is account-wide and applies all or nothing across every storage-governed region the account runs in, private runner-cache region (`ber1-runners`) included: one full region refuses the growth everywhere. Every shrink, occupancy included, is floored at the plan's starting claim.

- `RunnerCache` holds a private runner-cache node only where the account's jobs run. Each rack site has a region spec, `<site>-runners` on node pool `rack-storage-<site>` (`@rack_sites` in `regions.ex`), whose display name and site ID reach customers and so name no facility, city or provider. Only `ber1-runners` serves; it spans every site: two replicas, one per site's storage node (`replica_spread_topology_key`), serving each other site through an entrance on its gateway (`entrance_sites`), and it counts traffic, job runs and drain waits at every site it serves (`Regions.sites/1`); the other sites' regions (`larch-runners`) are retired tombstones, kept because usage billing halves traffic by private region id (infra/kura-controller/rack-runner-region.md). The sites' regions take the accounts on the `runner_site` or `runner_site_cache` flag whose cache traffic comes from any site: their node there served hits (`kura_storage_rollups`) in the last seven days, or a build in the CI run of one of their jobs claimed at the site hit the remote cache (`Builds.ci_runs_with_remote_cache_hits/3`). Traffic from one site admits the account at every available site's region (capacity permitting), so each rack holds a node the mesh keeps filled before the account's jobs run there. A rack pool spans every site whose runners are on, so a job's site is `runner_workflow_jobs.site`, which the claim records from the claiming Node (`Tuist.Runners.Sites.claim_site/2`); a row with no site counts at its pool's site. If ClickHouse cannot answer, the region keeps its nodes that tick rather than reading the gap as no traffic. An active node the region stops serving drains (`Kura.begin_drain/1`) instead of being destroyed, because the claim handed its endpoint to running jobs as a hard override (the endpoint is resolved when a runner claims, for the claiming Node's site, not when the job is queued): it leaves dispatch, keeps serving, and is destroyed after fifteen minutes once no job of the account claimed at the region's site before `kura_servers.drain_started_at` is still claimed or running (six hours at most). Re-admission cancels the drain on the same row, which also keeps a rolling deploy that changes admission from provisioning and destroying nodes within minutes. Two account flags override the traffic rule for operators: `runner_site_cache_pinned` admits a site account without traffic (capacity admission still applies), and `runner_site_cache_excluded` admits the account to no site's region while its jobs keep running there. A pinned account keeps qualifying on its own node's hits once the pin is cleared, so exclude it to free its claim. Every private region sits at a site; jobs at no site get the public cache (`scw-fr-par-runners`, the old region beside the rented Mac fleet, is a retired tombstone). Runner availability alone never provisions there: an idle node still reserves the full claim and blocks claim growth in every region.

- Placement reads served hits (`kura_storage_rollups.hit_count`, public download requests per account-region-day) for accounts behind the `kura_placement_served_signal` flag. For those accounts hits decide about regions the account already holds: the primary relocates to a held region carrying the majority of hits, a secondary retires when its share and its hits per GiB reserved are both under the floor on days it reported (`snapshot_count > 0`), Runs decide nothing beyond correcting a first placement: they neither open, retire nor move into a region. Without served hits, or below half origin coverage, an account opens no region and moves its primary to none it does not hold; over-cap retirement still applies. A zero-hit secondary can retire after ten complete UTC days, each with a usage report, once its known instance age is at least ten days and another non-retiring serving region has hits in that window. Any hit in the window or today blocks the fast path. Primary instances remain excluded, and lifecycle still requires a healthy survivor and the normal drain. Run share does not forecast hits in either direction, so expansion is not gated on it. Never read a missing rollup day as zero hits: only reported days are evidence.
- An account that ran a Linux runner job or a remote action in the last 14 days is placed beside that compute (`Regions.linux_compute_region/0`, eu-west): placement opens the region for it, or, at the plan's region cap (Air), moves its primary there. Hits never take it out of that region again: retirement skips it, and a move off it keeps it as a secondary or waits. Residency and region room still apply. Read this from use, never from the remote execution flag, which every account has once it is generally available.

- Usage events carry the `origin` Kura read off the cache token that authorized them (managed nodes only; self-hosted reports are stripped). `Origins.refresh_hits/1` rolls public-region hits per account-origin-day into `kura_origin_rollups.hit_count` on the claim-sizing refresh, replacing the column rather than adding to it, so it never disturbs the additive run and resolution counts. The server also stamps `cache_origin` (`RemoteIp.origin/1`) on session, refresh and OIDC-exchanged JWTs, because CLIs before the module cache's REAPI client exchanged its credential, and opaque project tokens on any client that does not exchange, never carry one. The CLI's HTTP and REAPI cache clients and the Gradle plugin's build cache exchange their credential through `POST /api/cache/token`. For flagged accounts where at least half the window's hits carry an origin, origin hits (mapped through `OriginMap.preferred_nearby/2`, which credits an origin only to a permitted region in its own area, so traffic from across an ocean argues for no region) are the only evidence for expansion and for moving the primary to a region the account does not hold; expansion needs a tenth of the attributed hits or four times the retirement rate against the region's projected reservation. Private runner-cache hits never count.

- Rollout convergence leaves out servers whose `KuraInstance` reports `status.imageHold` (a positively fenced instance's runtime pin or manual replacement, a replica recovery's hold, a required replica spread its pool has too few hosts for, or a pause the operator annotated `kura.tuist.dev/operator-image-hold=true`): the controller never converges them alone, so they would hold every wave open until the deadline paused the fleet. `RolloutServer.held_reason` records the hold from each tick's health read; an unreadable read keeps the previous verdict. A held server is never evidence: the canary wave must converge one server of its own, and a rollout whose scope is all held does not complete. Completing a rollout cancels held servers' open deployments so the next rollout can mint one. A server whose hold clears rejoins convergence and the gate. Unannotated operator `OnDelete` is not a hold and still pauses the rollout.

- `TUIST_KURA_LVM_REGIONS` selects regions whose nodes have been prepared
  for LVM. It enables encryption for every account in each enrolled region and
  sets `diskResource` to `tuist.dev/kura-disk`. Each rack site requires its own
  explicit enrollment and separately deployed rack CSI plugin; unenrolled rack
  sites retain their legacy storage and single replica. Enrolled regions use at
  least two replicas. The storage
  revision includes this choice in both the desired revision and manifest.
  Capacity totals, reservations, retained volumes and placement simulation all
  use the region's disk resource; they must never substitute `/data` free space
  for missing LVM capacity.

- Thin volumes need two opt-ins: `TUIST_KURA_THIN_REGIONS` marks a node-local
  region thin-capable (`Regions.thin_volumes?/1`), and the account flag
  `kura_thin_volumes` selects the account (`Regions.thin_volumes?/2`). Only then
  does that instance render `kura-thin-encrypted-nvme`, `diskResource:
  tuist.dev/kura-disk` and a storage revision of `+thin-volumes-v1`. Evaluate
  the flag only in thin-capable regions, and keep every other account's
  manifest and revision byte-identical when a region is listed, so listing it
  rolls nothing. Capacity charges an enrolled instance
  `Capacity.thin_reservation_bytes/1` of its claim per replica on
  `tuist.dev/kura-disk`, placing it only on `tuist.dev/kura-thin-ready=true`
  nodes; that formula mirrors the controller's `diskReservation` and must move
  with it. See `infra/kura-controller/thin-migration.md`.
  `TUIST_KURA_THIN_ENROLLED_REGIONS` enrolls a whole region instead: every
  account there is selected without reading the flag, and the region counts as
  thin-capable. Use it once a region is being converted host by host, so new
  instances also land on thin-ready nodes.

- [Account keys](../account_keys/AGENTS.md), which volume passphrases derive from, wrap shares with `tuist_root` roots.
  `AccountKeys.Rotation` rewraps the SAME plaintext shares with a
  pinned target, verification and compare-and-swap outside remote-call
  transactions. This envelope-only change is safe within a version; adding or
  removing a composite share is not. Include retired versions and retained
  backups before retiring a root.
  See `infra/kura-volumes-csi/security/key-management.md` for activation/recovery.

- Rack sites form one runner-cache region for serving: each rack-site node also gets a `gatewayEntrances` entry per site in its `entrance_sites`, or else per other available site (`<handle>-<site>-runners-via-<other>.kura.tuist.dev`, served by the other site's gateway, which proxies to the node over the cluster network). Dispatch (`Kura.runner_cache_endpoint_url/3`) hands a job its own site's serving node first, then another site's node through the local entrance when both the node's heartbeat and the entrance's observation (`kura_servers.gateway_entrances`) are fresh, then nothing. Placement stays per site; entrances never provision. A fallback entrance is rate- and connection-limited per response/client address (`entrance_rate_limit_kbps`, `entrance_connection_limit`) because before the inter-site link that traffic crosses both sites' billed internet ports; a declared entrance of a region spanning sites is that site's front door and sets neither. A single-site environment renders no entrances and keeps its manifest revision.
