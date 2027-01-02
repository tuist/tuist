# Sandboxes (Context)

Server control plane for the Firecracker sandboxes run by `sandboxd`
(`infra/sandboxd/AGENTS.md` is the protocol and lifecycle spec). One
sandbox is one persistent microVM per coding-agent session; the first
consumer is Claude Managed Agents `self_hosted` environments.

REAPI actions use a separate `Tuist.RemoteExecution` lifecycle and
`sandboxes.purpose = remote_execution`. Keep them out of agent listing, quotas,
idle retention and node-report reconciliation: their scheduler and lease own
them. That includes macOS execution VMs (`platform: :darwin`), which
`MacosCapacity` places like agent sandboxes but `MacosScheduler` boots, holds
resident and deletes directly through the node, without `Sandboxes`' events
or billing. Reserved executor nodes must not admit agent sessions; execution rows and
resource reservations survive errors until acknowledged VM deletion. An executor
on a shared runner host connects as `<node>.remote-execution` with its own
carve-out: execution placement uses memory its Pod holds without a grant and may
grow past the grant's bytes, but never past a revoked or expired grant. Agent
admission keeps requiring the grant for creates and resumes; a turn, command
or exec on a running VM needs none and is refused only while CI reclaims its
node (`Capacity.admit_turn/2`). Both daemons on a host take the host's
lock, and each grant loses what the other carve-out was asked to grow by since
the controller counted it (`allocation_sibling_memory_bytes`), so they cannot
both grow into the same free memory. An execution placement skips a host whose
lock another placement holds and waits for one only when no free host takes it,
so a burst spreads instead of queueing on the best-ranked host.
See [the rollout and recovery contract](../../../../infra/sandbox-image/remote-execution.md).

## Pieces

- `Tuist.Sandboxes`: context over `sandboxes`,
  `sandbox_agent_environments` and `sandbox_agent_sessions`; every state
  transition maps to one node command (`create`, `resume`, `pause`,
  `delete`, `exec`, `start_worker`). `handle_node_event/2` and
  `reconcile_node_report/2` absorb what the node reports back. The
  agent-session functions are delegated to `Tuist.Sandboxes.AgentSessions`.
  A Linux create of template `img-<sha256>` boots an account image: only
  the account whose converted image's artifact has that digest may create it
  (`Tuist.Images.runnable/2`, else `image_not_runnable`), on nodes that report
  `account_images`. A node that does not hold the template gets
  `install_template` with the artifact's 30-minute presigned URL first,
  outside the create deadline; the template name never carries the URL, so
  every account converting the same bytes shares one installed template.
  A Linux agent environment selects an image through `account_image_id`,
  which sets its `template` (clearing it restores `default`); an `img-`
  template without one is refused, so every environment that boots an
  image holds a reference to it. That reference keeps the image's artifact
  past its seven days (`Images.expire_unless_selected/2`, locked against the
  selection) and blocks its deletion. Repository snapshots key on the
  template, so selecting another image rebuilds them.
- `Tuist.Sandboxes.AgentSessions`: starts Managed Agents sessions on an
  account's environment with the environment's credential
  (`start_agent_session/3`), and follows them (`refresh_agent_session/1`,
  `list_agent_session_events/2`, `send_agent_session_message/2`,
  `archive_agent_session/1`). Event listing follows Anthropic's pages
  (1000 events each, at most 20 pages per call) and hands out an opaque
  cursor, the base64url of `"<processed_at>|<event_id>"` of the last
  event returned; a listing with a cursor asks Anthropic for
  `created_at[gte]=<processed_at>` and drops everything up to and
  including the event id, so events sharing a timestamp are neither
  lost nor repeated. A listing that stops at the page cap with pages
  left hands out `"<bound>|<event_id>|<page>"` instead, so the next call
  continues the same listing from Anthropic's next page. `next_after` is
  nil only while the session has no events. The agent is created on first use with the
  environment's `agent_model` and `agent_system_prompt` and cached in
  `anthropic_agent_id`; a per-session `model` override gets an uncached
  agent, and `agent_id` runs an existing one. The row id is generated
  before the Anthropic call and travels in the session `metadata`
  (`tuist_agent_session_id`, `repository_url`, `repository_ref`).
- `Tuist.Sandboxes.Capacity`: memory and disk admission. Charges every
  creating, resuming or running sandbox with its guest memory plus a
  64 MiB VMM overhead against the node's reported cgroup limit less a
  512 MiB daemon reserve; `place/1` reserves the ready node with the most
  free memory (setting `node_name` under a per-node advisory lock) and
  `admit/1` reserves the paused sandbox's own node by moving the row to
  `resuming`. When nothing fits, idle running sandboxes (no residency)
  are paused, longest idle first. Disk is reserved at each sandbox's
  ceiling (the template's `rootfs_bytes`, the largest of its tags on the
  node, which is also what sandboxd grows an older sandbox's rootfs to;
  `workspace_gb` and the memory
  image, all fixed-size files, plus 64 MiB; a remote execution VM reserves
  its memory image plus 6 GiB of writes instead, since it is single-use and
  never paused): a new sandbox only goes to a
  node whose disk budget holds its ceiling on top of the ceilings of the
  rows placed there (creating, running, resuming) and of errored rows
  whose jail the node still reports, checked under the node's lock. An
  errored row the node reports with `disk_bytes` holds that measured use
  (its VM is gone, so it cannot grow) instead of its ceiling. A running
  Orb the node reports running with `disk_bytes` holds that use plus 12 GiB
  of growth, never above its ceiling (Marek's decision, 2026-12-11: Orbs
  held 8-22 GiB of 38 GiB ceilings while 13 nodes refused about 620 creates
  an hour on their budget); `filesystem_room?/2` still checks a new
  sandbox's whole ceiling, so a host near its /data peak takes none. A
  paused row the node reports paused with `disk_bytes` (its jail's
  exclusive bytes, measured after the pause) reserves that use instead,
  and the node keeps the largest growth one of its paused rows could make
  back to its ceiling, so one resume always fits; an unmeasured one
  reserves its ceiling. A resume takes the ceiling back under the lock and
  fails with `:no_capacity` (and moves off like a memory refusal) when the
  budget cannot take it; the disk-pressure sweep restores the reserve by
  archiving the oldest paused Orb. Production archives (2026-11-18) stored
  17 GiB at p50 and 21.5 GiB at p90 of rootfs, workspace and memory against a
  38 GiB ceiling for 4 vCPU / 8 GiB, template blocks a jail shares by reflink
  included, so the exclusive use a node reserves is lower still.
  Rows decide the state rather than the report, which lags: a delete frees
  its reservation at once. A resume also needs room for its next pause on
  the filesystem. A new sandbox or execution VM also needs the filesystem's
  free space above the kubelet's 15% line to hold its whole ceiling plus
  the ceilings of rows placed on the node that its report does not list
  yet (`filesystem_room?/2`, under the node's lock; refusal reason
  `:filesystem`). On an encrypted node that free space is the sandbox
  volume's, so the daemon also reports the host's /data
  (`disk.host_available_bytes`, `HOST_DATA_DIR`) and a new sandbox's ceiling
  must fit above 25% of /data free too (`@host_free_percent`): the disk guard
  acts only at 80% used, and running sandboxes kept growing to 711-717 GB of
  889 GB on 12-13 Dec, about 40 GB under eviction (Marek, 2026-12-14). A runner host's agent daemon and execution worker each
  have a budget but share one filesystem with the runner cache and the
  Kata pool, so only free space bounds both (2026-12-02: 470 GiB of
  budgets against about 213 GiB of room). Resumes skip this check. `admission/2` is the check the
  poller runs on a work item: it dispatches an admissible item at once and otherwise
  acknowledges it and enqueues
  `Tuist.Sandboxes.Workers.DispatchWorkItemWorker` (secret Vault-encrypted
  in the args), which rechecks every 5 s and dispatches once it passes,
  force-stopping the item after 9 minutes (Anthropic stops an acknowledged
  item without a worker after roughly 10 to 13 minutes). The rejection
  reason (quota, or per node, with each macOS host's first failing check)
  is logged when the item is held, once a minute while it waits and at
  the deadline. When no node has disk for a new sandbox, `place/2` asks
  `Archives.make_node_room/1` for room on one node: of those with CPU for
  its guarantee, the closest to its disk ceiling that has something to give,
  so successive refusals free one node until a large sandbox fits there (a
  44 GiB Orb's 75 GiB ceiling never fit while each refusal archived the
  fleet's oldest Orb, 2026-12-14); on every node only when none has. The
  admission check asks for room on all of them
  (a snapshot copy, then an archived snapshot's node copy, then the archive
  of the oldest paused Orb or Claude Code sandbox, any account's), and the
  refusal stays
  `:no_capacity`, which callers retry. A Linux archive restore every node
  refuses while an Orb archive is due or uploading (`Archives.freeing_room?/0`)
  places again every 10 s inside its own 200 s budget, keeping 60 s for the
  restore, instead of failing (2026-12-03: uploads take 80 to 110 s). Never leave an item
  unacknowledged to wait for room: Anthropic offers it three times, 5 s
  apart, then stops; it stays `queued`, can no longer be acknowledged, and
  a new message does not requeue it (a stopped one is requeued by the
  session's next message). A node that reports no capacity or no disk
  budget is not budgeted on that resource.
- Elastic carve-outs (`Capacity.grow/3`, `Capacity.shrink/1`): a node whose
  daemon reports `elastic` with a ceiling above its floor is grown in place
  when nothing fits after pausing idle sandboxes, in whole GiB up to the
  ceiling, through `Tuist.Kubernetes.Client.resize_sandbox_daemon_memory/3`
  (the server SA holds `pods/resize` in the sandboxes namespace). The size
  asked for is a `Tuist.Sandboxes.SandboxNode` row (`sandbox_nodes`) keyed by
  node and pod name; placements budget against the smaller of it and the
  reported limit, so a growth is only used once the daemon reports it and a
  shrink stops placements first. A growth the kubelet defers (read from the
  Pod's `PodResizePending` condition) is given back and the next node tried;
  only the last deferral stays asked for. Remote execution placements keep
  every deferral instead, so the runners controller frees room on all those
  nodes at once; a node's batch then leaves out the waiting VMs that other
  execution daemons' unapplied growths already cover. A resume, which runs only on its own node and whose refusal archives the
  sandbox, instead waits out its node's deferral (up to 60 s) for as long as
  the grant still offers the memory, since the runners controller retires
  idle runners on a deferral; a revoked or shrunk grant ends the wait, and
  so does the server draining (`Tuist.Draining`), whose connections close
  about 30 s into a rollout: the resume answers `server_draining` (503,
  `retry-after: 1`) and the sandbox stays paused for the retry. A
  resume's growth counts once the Pod status shows the kubelet applied it
  (the VM container's cgroup already holds it), not once the daemon reports
  it, about 480 ms later (December 2026); only that resume budgets against
  it, and other placements still wait for the report. That wait watches the
  Pod (`Client.watch_pod/6`, the server's `pods: watch` grant) for up to 2 s
  and polls it every 50 ms after, or when the watch fails. The kubelet takes
  about 100 to 200 ms to apply a resize (staging, 2026-12-20), which nothing
  on our side shortens. A growth's size and its resize go out in one
  transaction under the node's lock, and a resume whose node's report shows
  it will not fit sends that resize before its reserve and reclaim, so the
  kubelet works while they run; a growth that turns out unneeded is given
  back by the shrink. Slow admissions log `grow_request`, `grow_wait` and
  `grow_early` beside `grow`, which includes the first two. `admissible?/2` asks for a growth
  and admits the item once the kubelet has applied it, within 2.5 s, which
  keeps the poller inside the queue's 5 s acknowledgement; otherwise the item
  stays queued. The chart's floor is 1 GiB, so every node's first sandbox
  grows its carve-out. `Tuist.Sandboxes.Workers.ShrinkCarveOutsWorker` (every
  minute) shrinks carve-outs back toward what their running sandboxes hold,
  never below the floor. While an agent sandbox runs (or is creating or
  resuming) on the node, it keeps one default shape (8 GiB plus its VMM) on top, so
  a resume fits without growing and waiting for the daemon to report it
  (admission was 866 ms p50, 3.1 s p99, against a 144 ms node resume, in
  December 2026); this costs one 8 GiB warm-runner slot per such node, so
  watch CI queue p90 (about a minute is the limit). It keeps a growth for five
  minutes, and the room (memory and CPU guarantee) of an agent sandbox paused
  on the node for 30 minutes (`@resume_hold_seconds`), unless a placement
  paused it for room, since each deferred growth retires an idle warm runner
  and each shrink lets a new one take the room; CI pressure or reclaim shrinks
  at once. That paused sandbox's room is held for its own resume: other
  placements and resumes reserve around it and grow the carve-out, and take
  it only when every other way would refuse them, so the hold never refuses
  a create that fits. No shrink,
  urgent or not, goes below what the running bursting guests can reach (each
  one's boot memory plus its VMM, `burst_reach_bytes/1`): the daemon caps each
  VM's `memory.max` at its share of the carve-out's headroom, and shrinking
  under a busy guest whose balloon had deflated OOM-killed it in its own
  cgroup (9 of 11 Linux `firecracker exited: signal: killed` deaths from
  2026-11-21 to 2026-12-04). It sends the daemon `reclaim` before the resize because the kubelet refuses
  to lower a limit below current usage, and keeps the limit above what the
  reply says the cgroup still charges (plus the 256 MiB margin), since that is
  guest memory; it also retries a shrink the kubelet
  has not applied and cancels a deferred growth no longer needed.
- Daemon CPU requests (`Capacity.sync_cpu/1`): a daemon that reports a CPU
  floor (`elastic.cpu_floor_milli`), under a ceiling above it, has its Pod's
  CPU request moved, without a limit, to the floor plus
  `Sandbox.guaranteed_cpu_milli/1` (a quarter vCPU per GiB of memory, or the creator's pick if more) of each
  creating, resuming or running agent sandbox on it, up to the ceiling
  (`Environment.sandbox_cpu_ceiling_milli/0`, the chart's `sandboxes.maxCpu`,
  else the one the daemon reports: the server reads it so that changing it
  restarts no daemon, since a restart pauses every sandbox on its node),
  through `Tuist.Kubernetes.Client.resize_sandbox_daemon_cpu/4` under the
  node lock. A growth goes, from the CPU the kubelet allocated, into the fresh
  grant's `cpu_free_milli` plus `cpu_reclaimable_milli` (idle warm runners'
  CPU, which the runners-controller retires when the kubelet defers the
  growth); a request the grant stops funding is lowered, since a deferred
  resize holds up memory growths. The kubelet admits a Pod's resize whole,
  so a memory resize sent while a CPU raise is deferred (OutOfcpu on a node
  whose CPU CI holds) also asks for the CPU the kubelet allocated, and a
  growth that applies queues `sync_cpu/1` to ask for the raise again; for
  those ~200 ms the scheduler does not reserve the deferred cores (December
  2026: a pending CPU raise had held resumes' growths for 16 and 21 s). A
  `PodResizePending` condition counts only once its `observedGeneration`
  reaches the Pod's generation, so a growth never reads an earlier CPU
  raise's deferral as its own. A shrink always goes, after the five-minute hold above for a paused sandbox's guarantee. Run on every
  `reconcile_allocation/1` and by `ShrinkCarveOutsWorker`; the last request
  the kubelet applied is cached per node and Pod for five minutes so an
  unchanged guarantee reads nothing. Placement holds
  it: `Capacity.cpu_room?/2`. See `infra/sandboxd/fleet-sharing.md` ("Disk and CPU").
  A remote execution worker's request is instead the larger of its warm
  slots' CPU and its placed VMs' guarantees plus its share of the VMs
  waiting for room, growing the same way, so a burst takes cores back
  from idle exclusive-CPU runners.
- Placement packs Linux agent sandboxes (`Capacity.place/3`): after nodes in
  `prefer:`, the node with room that already runs the most sandbox memory
  wins, ties going to the most CPU the grant reports free. Sandboxes burst
  into each other's idle cores, and nodes left whole take runners. Remote
  execution VMs still go to the node with the most free memory.
- macOS placement (`MacosCapacity.place/3`) spreads instead: after warm VMs,
  the host with the most granted slots free wins, ties at random. A host's
  warm VMs come from its last report (`warm_reported_at`), so creates placed
  there since, or still creating, count as claims of them. Don't
  rely on `Nodes.connected_nodes/0`'s order: it is by name, so it fills one
  site's hosts (ber1) before another's (larch).
- A `linux-*` template on `platform: :darwin` (`linux-arm64`) is an arm64
  Linux VM on a rack Mac with `/dev/kvm` through nested virtualization
  (`infra/tart-kubelet/internal/macosandbox/linux.go`). It takes the macOS
  path end to end, behind `FeatureFlags.apple_silicon_linux_sandboxes_enabled?/1`,
  runs no Xcode, works in `/home/runner/work`, stays in memory when paused
  (no checkpoints, disk snapshots or archives) and is not billed.
- Bursting and metering: a Linux agent sandbox boots with
  `Sandbox.burst_vcpus/0` (16) vCPUs whatever shape it asks for; the shape
  picks its memory. Each node report bills a running one the larger of its
  guarantee over the time since the previous report (at most 60 s) and the
  CPU its VM used (`cpu_ms`), as a `Tuist.Sandboxes.UsageEvent` row; the
  sandbox's `metered_cpu_ms`/`metered_at` hold the last reading and are
  cleared with `guest_cpu_ms` on pause. A pause bills the time since the
  last report from the `cpu_ms` the node returns with it, and a pause the
  server adopts from a report bills it from the `cpu_ms` the paused sandbox
  reports (once: the row is no longer running afterwards). A pause from an
  older daemon, a VM the daemon lost, or one `settle_running` adopts from a
  failed exec leaves it unbilled. `cpu_ms` counts the vCPU threads only. Memory is billed max(request, use): each running session's request
  from its lifecycle events, plus `excess_memory_mib_ms` on each usage row,
  what the VM's process held (`memory_anon_bytes` + `memory_file_bytes`,
  its Pss) past `Capacity.charge_bytes/1` over the interval; a pause bills
  its last interval from the readings in the pause result. Never meter
  `memory_current_bytes`: on staging most of it was the clean page cache of
  the template's or the VM's own memory file. `Analytics.compute/2` sums those rows
  for bursting sessions and counts other sessions' vCPUs (macOS, and Linux
  runs from before metering, up to their first metered report).
  `Concurrency` counts guarantees.
  Memory bursting: every new Linux agent sandbox's guest boots at 16 GiB
  (`memory_limit_mb`, set by `Sandbox.create_changeset/2`, never by the
  caller; NULL for a request of 16 GiB or more), held at its request by the
  balloon. The ceiling is ours, as Modal's machine is: callers pick only the
  request. Placement charges a bursting sandbox
  max(request, its last reported Pss, `metered_memory_bytes`), and a warm
  archive restore, while `creating` or `loading_since`, at least the
  archive's stored memory (`archive_memory.memory_bytes`), which the restore
  installs before the balloon holds the guest again, and a report
  showing a burst calls `Capacity.grow_for_bursts/1`, which grows the
  carve-out a step. When the grant or ceiling refuses, it pauses idle
  sandboxes, those most above their request first; never one with a
  residency or running commands. A burst with no room left waits in its
  guest, whose balloon sandboxd deflates only into the carve-out's headroom. Disk reserves a bursting sandbox's memory image at the same
  max(request, `metered_memory_bytes`), capped at the guest's size
  (`Capacity.disk_ceiling_bytes/2`): the image is sparse, and reserving the
  16 GiB guest left a 100 GiB budget room for two 4 GiB sandboxes. The API's analytics report guaranteed
  vCPUs rounded up, since released CLIs decode them as integers.
- `Tuist.Sandboxes.Nodes`: cluster-wide view of the connected nodes
  (`connected_nodes/0`) read from
  `Tuist.Sandboxes.NodePresence`, a bare `Phoenix.Tracker` (not a
  `Phoenix.Presence`, whose diff tasks can crash the shard) on `Tuist.PubSub`
  keyed by node name under `"sandbox_nodes"` with the socket pid,
  Erlang node, capacity, templates and sandboxes as meta, and `call/4`,
  the blocking request/response bridge onto `TuistWeb.SandboxNodeWebSock`
  that broadcasts the command on `"sandbox_node:<name>"` and monitors
  the socket pid, with `on_stream` for `exec` output.
- `Tuist.Sandboxes.Anthropic.Client`: Req client for the work queue
  (`poll`, `ack`, `stop`, `stats`), authenticated with the environment
  key. `TUIST_ANTHROPIC_API_URL` overrides the base URL.
- `Tuist.Sandboxes.Anthropic.ControlPlane`: Req client for `/v1/agents`
  and `/v1/sessions` (`create_agent`, `create_session`, `get_session`,
  `list_events`, `send_message`, `archive_session`, `get_environment`).
  `list_events` fetches one page (`limit`, `order`, `page`,
  `created_at_gte` / `created_at_gt`) and returns `%{data, next_page}`.
  Non-2xx answers become `{:error, %{status, message}}`. Every call takes a
  credential, `{:api_key, key}` (sent as `x-api-key`) or
  `{:bearer, token}` (sent as `Authorization: Bearer`). `AgentSessions`
  resolves it from the environment row, read scoped to the caller's
  account: the federated token when all four federation ids
  (`anthropic_organization_id`, `anthropic_workspace_id`,
  `anthropic_service_account_id`, `anthropic_federation_rule_id`) are set,
  else `anthropic_api_key`, else `:missing_credentials`. The changeset
  accepts the four ids all or none.
- `Tuist.Sandboxes.Anthropic.Federation`: Tuist as an OIDC issuer for
  Anthropic Workload Identity Federation. One issuer per account,
  `<app url>/oidc/accounts/<account id>` (discovery and `jwks.json` served
  by `TuistWeb.OIDCIssuerController`), so a customer rule that trusts their
  issuer never accepts another account's tokens even without a `sub`
  check. `iss` and `sub` (`account:<id>:agent-environment:<id>`) always
  come from the environment row, never from the request. Each exchange
  signs a new ES256 JWT (5 minutes, fresh `jti`: Anthropic rejects reuse)
  and posts it to `/v1/oauth/token`; the access token is cached per node in
  `KeyValueStore` (never Redis) under the environment and its ids, and
  re-exchanged 2 minutes before expiry. The signing key is derived from the
  token-signing secret with its own purpose label
  (`AgentAuthSigningKey.derived_jwk/1`); rotation is in the moduledoc. The
  work queue (`Anthropic.Client`) still uses the environment key: whether
  federated tokens work on the environments work endpoints is untested.
- Connecting from the dashboard (`TuistWeb.Components.ClaudeIntegration`,
  Settings → Integrations) is one form: the customer creates the
  self-hosted environment and its key in the Console (only the Console
  generates environment keys) and pastes them with an API key (the
  default) or the four federation ids. The `connect_claude_environment` MCP
  tool takes the same inputs, and both go through
  `Sandboxes.connect_managed_agents_environment/4`, which fetches the
  environment with that credential (`fetch_anthropic_environment/3`) before
  the row is written,
  so a federated check signs with the setup subject `account:<id>:setup`
  (admitted by the recommended `account:<id>:*` prefix). The secrets go
  from the submitted form straight into the row and never into socket
  assigns.
- `Tuist.Sandboxes.Anthropic.Supervisor`: task supervisor + dynamic
  supervisor of the `Poller`s this replica started (one per enabled
  agent environment across the cluster, registered as
  `{:global, {Poller, agent_environment_id}}`), kept in sync with the
  table by `Manager` every 30s. Started on web pods outside tests
  (`sandboxes_children/0` in `Tuist.Application`).
- `Tuist.Sandboxes.Gemini.{Client, Router, Poller, Manager, Supervisor}`:
  self-hosted environment integration for Google's Gemini Managed Agents
  (`kind: :gemini_managed_agents`, `TUIST_GEMINI_API_URL` overrides
  `https://generativelanguage.googleapis.com`). `Manager` reconciles one
  `:global` `Poller` per enabled environment across web replicas; `Client`
  polls `POST /v1beta/environments:leaseInteractions` with the encrypted
  `environment_key`. All interactions for a Gemini environment share one
  persistent sandbox (`anthropic_session_id` = Gemini `environment_id`),
  auto-pausing between turns and resuming on the next interaction. While a
  sandbox boots, resumes, or waits for capacity, `Router` heartbeats the
  lease every 5 s (`max_new_interactions: 0`), then starts `sbx-worker` with
  only `SBX_GEMINI_INTERACTION_ID` and the short-lived
  `SBX_GEMINI_LEASE_TOKEN` (never the environment key or API key).
  `create_agent_environment/3` also accepts a one-time `gemini_api_key`
  (never persisted) to create the `self_hosted` environment via
  `Client.create_environment/1` and starts the poller immediately via
  `Manager.notify_changed/0`.
- `Router.session_environment/2` decides the OS and Xcode a session runs
  on, for the poller's admission (`Router.admission/2`) and the router
  alike: an existing sandbox keeps its platform and template; a new one
  takes the `AgentSession` row's `platform` and `xcode_version`, else the
  `tuist_platform` (`linux`, `darwin`, `macos`) and `tuist_xcode_version`
  session metadata keys, else the environment's. An Xcode without a
  platform means macOS, and the environment's Xcode applies only on its own
  platform. Work items carry only the session id, so the keys are read with
  `ControlPlane.get_session/2` and the environment's credential. A failed
  read falls back to the environment's platform, except on a macOS
  environment, where it would boot the environment's Xcode in place of one
  the session may have asked for: the item is held
  (`:session_metadata_unavailable`) like an item without capacity. An
  unserved Xcode is admitted so `dispatch/2` logs the served list and stops
  the item without a sandbox. A platform other than the environment's runs
  that platform's default template and shape
  (`Sandboxes.platform_defaults/1`).
- `Tuist.Sandboxes.Xcode`: the Xcodes macOS sandboxes serve
  (`TUIST_MACOS_SANDBOX_XCODE_VERSIONS`, the default first, then the Xcodes
  of `TUIST_MACOS_SANDBOX_BUNDLES`) and the template each boots
  (`macos-xcode-<xcode-dashes>`; `macos` is the default). Create, agent
  environments, agent sessions and `create_sandbox` take an exact
  `xcode_version`, validated like a runner profile's; the template is what a
  sandbox keeps, so `Sandbox.xcode_version` is virtual. Amp orb types
  `macos-xcode-*` map to the same templates. An Xcode a served bundle holds
  has no image of its own: `create_sandbox` boots it from the bundle's
  template, `macos-<bundle>-xcode-<xcode-dashes>`, once a connected host
  reports it ready (`Xcode.bundle_template_for/2`); restores from a disk
  snapshot and the default `macos` keep their template. An Xcode does not
  imply a macOS: bundles of several releases can hold the same Xcode
  (`bundle.os_version`; an Xcode's own image runs `macos-26`, `macos` the
  default release, `Xcode.default_os_version/0`).
  `Query.run(:create)`, `create_sandbox` and prebuilds take `os_version`
  (`macos-27`, the runner profiles' values; virtual on `Sandbox` like
  `xcode_version`), and `Xcode.template_for/3` picks the template of the pair:
  a ready bundle of that release first, then the Xcode's own image, then a
  bundle no host has ready yet; `macos` stays on its release. A pair no image
  holds is `{:unserved_macos_version, xcode, os}` (400 `invalid_request`,
  with `Xcode.os_versions/0` in the message). Without `os_version` a create
  runs on the runner catalog's default release (`Xcode.default_os_version/0`)
  when that serves its Xcode, else as before on Tahoe. Sandboxes serve every
  runner image with the runners' defaults; the chart renders both lists from
  `runnersFleet`. See
  `infra/tart-kubelet/macos-sandboxes.md#xcode-templates`.
- `Tuist.Sandboxes.Router`: finds or creates the session's sandbox,
  resumes it and records the residency in one step
  (`Sandboxes.prepare_residency/2`), then starts `sbx-worker` with the
  session credentials; force-stops the work item on any failure so
  Anthropic re-queues it. A turn on a running macOS sandbox records
  its residency without a fresh CI grant (`MacosCapacity.admit_turn/2`):
  the VM already holds its slot, and CI and sandboxes are served first
  come, first served. Only a resume asks for the grant. Inside the residency
  that created the sandbox, the router binds it to the `AgentSession` row
  (looked up by `anthropic_session_id`) and clones the requested
  repository into `<workspace>/<name>` (`/workspace` on Linux,
  `/Users/runner/work` on macOS) with `git clone --filter=blob:none` (branch via
  `--branch`, a commit sha via a follow-up `checkout`; 90s budget). A
  github.com repository named on the `AgentSession` row is cloned with a
  token minted for that one repository with `contents: read`
  (`GitHub.App.create_scoped_installation_token/4`), passed to git as
  an `http.extraheader` through `GIT_CONFIG_*` environment variables so
  it never lands in `.git/config`. A repository named only in the
  session metadata (which anyone with access to the Anthropic workspace
  can set) is cloned anonymously. A failed clone is logged and the
  worker still starts.
- Devin (`DevinIntegrations`, `devin_integrations`) runs in the server,
  with no pod: Devin's Outposts API is plain HTTP (`Devin.Client`). Both
  workers use the `:devin` queue. `Workers.DevinPollWorker` (cron fan-out,
  then about 50 s of 5 s snoozes per integration, stopping on any error)
  counts the sessions Devin lists as claimed by acceptor
  `tuist-<integration id>` against `max_sessions`, so queued starts count,
  skips sessions whose start ran in the last minute, and enqueues
  `Workers.DevinSessionWorker`; a start that conflicts with a live one
  releases the claim at once. Its `start`, `watch` and `finish` phases
  create (`discard_refused: true`) or resume the session's sandbox
  (`devin_integration_id` and `devin_session_id`, which keep it out of
  `member_sandbox?/1`), run `devin-remote serve` with `Commands.start/2`,
  extend its one-hour lifetime, and pause it on a suspended session or when
  Devin can't answer, or delete it otherwise, before releasing the claim.
  Its `backoff/1` discounts snoozes: Oban 2.21 adds each snooze to both the
  attempt and the limit. Disconnect clears the token and outposts and
  enqueues `cleanup`, which deletes every sandbox the integration left.
  Outpost IDs are unique, so one Devin account serves one Tuist account; a
  connected integration refuses a token of another Devin account.
  `FeatureFlags.devin_integration_enabled?/1` gates the card, connect and
  polling; canary and production need the account's `:devin_integration`
  flag on top of a sandbox flag. The claim's connect token is the session's credential: it travels
  Vault-encrypted in job args and only in the command's env, never in rows
  or logs. `devin_org_id` (from `GET /v3/self`, stored at connect and
  backfilled by the poll worker) lets `session_account/2` admit a Devin
  session identity token for a session the integration runs; see
  `../oidc/AGENTS.md`.
- Claude Code cloud environments (`kind: :claude_code`, `ccpool_...`) are
  agent environments the Managed Agents `Manager` skips. Users pick the OS
  by picking the environment in Claude Code, so each runs its own platform.
  `ClaudeCodeReconciler` (Oban cron, every minute, and on create/delete)
  keeps one orchestrator Deployment per enabled environment
  (`ClaudeCodeRuntime`, `infra/claude-code-runners`) in the Amp provider
  namespace. Its spawn hook calls `ClaudeCodeRunnersController` with a
  projected token (audience `tuist-claude-code-runners`) that names the
  environment. `ClaudeCodeRunners.spawn/2` answers before the VM boots:
  `:running` when the session's sandbox holds a residency, `:accepted` after
  `Capacity.admissible?/2`, else `:no_capacity`. A supervised task then, under
  the `claude-code:<env>:<session>` lock (`wait: false`), finds or creates
  the sandbox, records the residency with `created:` like the router, and
  starts `sbx-worker` with `SBX_CLAUDE_CODE_WORK_ORDER`. The work order is
  the runner's credential: keep it out of rows and logs. The worker also gets
  `Sandboxes.tuist_env/2` (as Amp Orbs do); with it, `sbx-worker` runs
  itself as the runner's `--exec-path` session wrapper and hands each
  session's `CLAUDE_CODE_SESSION_ACCESS_TOKEN` to Tuist clients as
  `TUIST_OIDC_TOKEN`, which `Tuist.OIDC` accepts (`sk-ant-cc-` prefix,
  ES256 against Anthropic's JWKS, `ccr:role` `session_worker`, `aud`
  containing `ccr:pool_id`) for an enabled `claude_code` environment of an
  account with sandboxes, as a CI token with `account:sandboxes:write` (so a
  Linux session can drive a Tuist Mac with the image's Tuist CLI) that never
  outlives the session token. For the spawn hook's `repository_url`, each worker start allocates
  the repository's CI checkout volume
  (`Runners.CacheVolumes.allocate_sandbox_checkout/3`, one use per work id)
  and sends it as `start_worker`'s `checkout` with the guest path
  `<base-dir>/<owner>/<repo>`. The commit is the default branch's head from
  GitHub at allocation, never the guest's, so a session's export moves the
  master only to it; anything else only adds objects. The node seeds the
  guest from its master and takes the export behind the VM's fence
  (`infra/tart-kubelet/internal/macosandbox/checkout.go`, sandboxd's
  "Guest to host: checkout"). A new Linux sandbox of such a session goes
  first to the nodes where the account's sandboxes used that checkout in the
  last 6 hours (`CacheVolumes.recent_sandbox_checkout_nodes/4`
  into `Capacity.place/3`'s `prefer:`): they hold its master and, for
  sandboxd's `CHECKOUT_WORKSPACES_TTL`, the workspace prepared from that seed.
  The spawn admission's growth, the plain reservation and a carve-out growth
  prefer them, and placement grows one (waiting at most the admission's
  2.5 s) before taking another node's room; pausing idle sandboxes for room
  does not, since a pause costs about what they save. Placement logs
  `sandboxes: placed a sandbox with checkout nodes` with the nodes and the
  path it took (`room`, `grown`, `reclaimed`, `none`).
- Names and labels (`Sandbox.name`, `Sandbox.labels`): chosen by a
  create's caller (`Query.run(:create)`: API, MCP, CLI, `ssh tuist.run new
  --name`), or generated as `<adjective>-<noun>` there when it chose none
  (`Names.generate/1`), never changed after. A name is unique among the account's
  sandboxes that are not deleted (partial index
  `sandboxes_account_id_name_index`), so a delete frees it; `Query` checks it
  before the create waits for room and maps a losing race on the index to the
  same `name_taken` (409). Its form leaves out spaces and `/` so it works as an
  SSH user: `SSH.resolve/2` tries an account handle, then a name (exact case),
  then an id prefix. A name of only hex digits and `-` is refused: as a target
  it is only ever an id prefix (ambiguous when an account handle matches too),
  or another member could name a sandbox after your sandbox's prefix and take
  your `ssh`, and with `-A` your agent. `connect` logs the typed target, the
  client IP and agent forwarding with the actor. List filters by `name` and
  by label containment (`labels @> ...`, `labels[key]=value` in the query).
- `Tuist.Sandboxes.Workers.PauseSandboxWorker`: Oban job scheduled by
  `end_residency/1`; `Sandboxes.pause_idle/2` pauses only when the
  sandbox is still running, has no residency and the epoch it was
  enqueued with is still current, checked under the sandbox's lock.
- `Tuist.Sandboxes.DiskSnapshots`: disk snapshots (`sandbox_disk_snapshots`)
  of paused Amp Orbs, saved on the Orb's node by `save_disks` after a pause
  with `sync_disks` and keyed by account and Amp's `snapshot_id`. A new Orb
  spawned with that id goes to the snapshot's node (`Capacity.place_on_node/2`)
  and is created with `from_disk_snapshot`. While the archive tier is on, a
  ready snapshot is also uploaded (`archive_disks`, `ArchiveDiskSnapshotWorker`
  on the `sandbox_archives` queue, retried by `Archives.run/0` after a
  five-minute failure backoff, under `sandbox-archives/<account>/disk-snapshots/`; sealed like an
  Orb archive, see below) and keeps its
  node copy; when the node cannot take the Orb, lost the copy or the clone
  fails, an archived snapshot is created `from_archive` on any node with room
  (boot source `disk_snapshot_archive`), else the template boots. A node whose
  hello sets `lazy_disk_snapshots` is asked to archive with `lazy_disks`: the
  disks are chunked ahead of the disk stream, `archive_tail` records where
  that stream starts, and such an archive is restored and copied only on
  nodes that set the flag. The Orb then cold boots while its disks arrive
  instead of after downloading the whole archive (62 s at p50 for a 5.57 GB
  one, 2026-12-15); the create answers `memory_pending` and the node sends
  `memory_loaded` once the disks are whole, which reschedules an idle pause
  the node refused meanwhile. A copy the
  node loses keeps an archived row with `node_name` nil; a delete removes the
  row at once and the object two hours later (`DeleteArchiveCopyWorker`), so
  a restore or `copy_disks` that signed its URL before a newer save
  superseded the snapshot still finishes (2026-11-30: deleting it at once
  404'd a restore that then booted the template). Each snapshot with a node reserves its
  `disk_bytes` in `Capacity.reserved_disk_bytes/1`: the blocks the node
  measured the source's rootfs and workspace allocating, shared or not
  (the paused sandbox's `disks_bytes` in sandboxd's `status`, asked right
  before the save), the most a clone of them can come to hold alone. Without that measurement, and for
  every copy on another node, it reserves its rootfs and workspace ceiling.
  The save itself is admitted under the node's lock
  (`Capacity.reserve_disk_snapshot/4`). A newer save replaces older copies
  of the same id, and of the id the saving Orb was spawned from
  (`sandboxes.amp_base_snapshot_id`), since Amp refreshes a project snapshot
  under a new id. Node reports reconcile them like sandboxes: copies no row
  places on the node are deleted from it, rows whose copy the node no longer
  lists lose it after a two-minute grace (dropped unless archived). A daemon that reports no
  `disk_snapshots` key is left alone.
  A macOS Orb's snapshot (`platform: :darwin`) is saved by its host as a
  stopped Tart VM after an eviction, which `save` records by clearing the
  row's `resident`; it reserves no server-side ceiling (the host reports its
  `bytes` in `disk.snapshots_bytes`, which `MacosCapacity.disk_room?` counts),
  records the host-measured `disk_bytes`, and a create from it goes only to
  hosts holding it (`MacosCapacity.place/2`); else an archived one is
  restored like an archived macOS session (`place_macos_restore/3`, `from_archive`
  with the snapshot's `template_tag`), and without an archive, or when that
  fails, the template boots on any host at once. Misses queue copies. It is
  archived and copied like a Linux snapshot, sized by `disk_bytes`, onto
  hosts serving its template that restore archives
  (`MacosCapacity.snapshot_hosts/1`, which clone the image it was saved
  from, pulled if their template moved on), admitted by
  `MacosCapacity.reserve_snapshot_copy/3`. Snapshot commands, which have no
  sandbox row, carry the host's current `node_uid` (`Nodes.command_args/2`).
  `Tuist.Sandboxes.Workers.DiskSnapshotRetentionWorker` (hourly) deletes
  snapshots unused for 72 hours and saves stuck for 15 minutes. One archived
  in account storage (`archive_store` nil, Tigris by default) only loses its
  node copy then and keeps its row and archive for 14 days unused, so a
  project spawning after a longer break restores it instead of booting the
  template; in-rack stores, which share a budget, keep the 72 hours.
  An archived snapshot of a popular lineage (two Orbs spawned in its
  `lineage_id`, recorded on each Orb as `sandboxes.amp_snapshot_lineage_id`,
  in 24 hours) also gets extra node copies
  (`sandbox_disk_snapshot_copies`, `DiskSnapshots.copy/1`,
  `CopyDiskSnapshotWorker` on its own `sandbox_snapshot_copies` queue): the
  node downloads the archive (`copy_disks`) into its snapshot directory, under
  the snapshot's id. They are queued after a spawn that missed every node
  holding the snapshot and once a snapshot finishes archiving, so a refreshed
  snapshot of a busy project is copied out before its first miss. Count the
  lineage, not the Amp ids: Amp refreshes the snapshot at nearly every spawn
  and deletes the old row, so a fresh snapshot's own ids have at most one
  spawn when it is archived, and its copies came only after the next spawn
  had missed. A Claude Code environment's macOS repository snapshot is
  copied onto its most hosts (four copies) without counting spawns: deleting
  a Mac deletes the row popularity counts, so its snapshot never looked
  popular and a Mac that found its one host full restored the archive
  (2026-12-01: 103 s against 15 s from a host copy). Spawns
  place on any node holding a ready copy (`Capacity.place_on_node/2` takes the
  list). Copies are placed as runner cache volumes are
  (`Tuist.Runners.VolumePlacement`): by the snapshot's `lineage_id`, which a
  save inherits from the snapshot it refreshes (else the id its Orb was
  spawned from, else its own), so every snapshot of a project goes to the
  same nodes; on half again as many nodes as the lineage's Orbs held memory
  at once in the 24 hours (at least two, the snapshot's own node counting
  when it is one of them, and at most four copies), picked by weighted rendezvous hashing over the
  ready nodes at the archive's site, weighted by disk budget. Keep the key
  stable across refreshes: hashing the Amp id itself would move a project's
  copies at every refresh. A copy reserves the snapshot's ceiling on its
  node, is admitted only while that node's reserved disk stays under the
  archive high-water mark with it (so it never makes an Orb get archived;
  a node that cannot take it passes it to the next in rendezvous order), and
  is the first thing `Archives.make_node_room/2` gives up (the proactive
  `disk_pressure` sweep only gives up a copy unused for an hour: an Orb spawned
  on a copy pushes its node over the high-water mark, and dropping that copy
  re-downloaded a popular snapshot every hour). Once a node holds no copy to
  give up, an archived snapshot's own node copy goes next, least recently
  used first and under the same one-hour rule for the sweep
  (`drop_archived_node_copy/2`): the row keeps its archive with `node_name`
  nil, so the next spawn from it boots from the archive. Archived snapshots
  otherwise stay on their node until they expire, each holding a snapshot
  ceiling: in production (2026-11) 24 of them held about 720 GiB of the
  Linux fleet's 2.2 TiB budget while no node had room for a new sandbox.
  Copies go with their snapshot
  (expiry, supersede), after 24 hours unused, after 45 minutes stuck
  copying, and when their node stops listing them. A Claude Code repository
  snapshot is popular through its environment's sessions (builders, which
  have no session, do not count; sandboxes do not record their repository,
  so an environment's sessions count for each repository's snapshot), is
  placed by its environment and repository, and its copies may fill the
  node's whole disk budget instead of stopping at the high-water mark:
  Linux nodes run at the mark, which would refuse them all. A copy in use
  above the mark makes the disk-pressure sweep archive an idle Orb sooner.
  A Claude Code repository snapshot has no Amp id: it is keyed by
  `agent_environment_id`, `repository`, `setup_sha256` and `template`
  (a Linux environment's Macs keep one per Xcode template, which never
  supersede its sessions' snapshots), saved from a
  paused builder sandbox (`save_build/2`), and replaces the environment's
  older ready snapshots of the repository. `find_ready_for_repository/3`
  only returns one whose `template_tag` a connected node creates new
  sandboxes with, or whose `rootfs_source` (recorded at save from the node's
  `templates[]`) that template reports: such a node boots the snapshot with
  the current tag's tools drive (`with_rootfs_source/2` in the create), so a
  template rollout (which ships `sbx-worker`) is not held back by snapshots
  and a rollout that changed only guest binaries keeps them usable. A build is a row of the key in state `building`
  (no node, so it reserves no disk), `failed` once it failed; a partial
  unique index keeps one of either per key, so concurrent sessions start
  one build and a failed script waits an hour. `delete_expired/0` drops
  builds older than 90 minutes with their builder and failed rows after an
  hour.
- Agent egress: the Linux sandboxes of agent sessions and Orbs get the policy
  their integration chose (`egress_policy_id` on `AgentEnvironment`,
  `DevinIntegration` and `AmpIntegration`), else the account's default
  (`EgressPolicies.agent_attrs/2`). Devin's own `spec.network_policy` takes
  its place, and an Orb never inherits its project snapshot's. Prebuild
  builders stay open. The creating integration stores the hosts its agent needs in
  `agent_hosts` (`Egress.agent_hosts/2`: only that agent's vendor, plus
  `github.com` for Orbs and for a Managed Agents session that names a GitHub
  repository).
  Every policy the node gets includes them, so no policy change cuts the
  agent off.
- Egress allowlists (`Sandbox.egress`, `Egress`): a Linux create may take
  `egress` (`cidrs`, `domains`, `mode` `enforce`|`observe`; `{}` is no
  internet), normalized by the changeset. A create may instead name one of
  the account's policies (`egress_policy`, `EgressPolicies`); without either
  key it takes the account's default policy, if any (`Query.egress_policy/4`).
  The sandbox copies the rules into `egress` and records `egress_policy_id`,
  so editing a policy changes only later sandboxes, and deleting one nils the
  ID and keeps the copies. A create from a snapshot takes its policy's rules
  as they are then, or the snapshot's copy once the policy is gone. Darwin
  refuses both keys. Every change to a policy or to a sandbox's egress writes a
  `sandbox_egress_changes` row (`EgressPolicies.record_change/3`) in its
  transaction, with its actor and the state before and after.
  A node change that fails writes none and is logged, since the node may have
  applied it before its answer was lost. Rows are kept a year
  (`PruneEgressChangesWorker`), so `EgressPolicies.allow_change/2` limits an
  account's changes by count a minute and by size a day: call it before any
  new write to that table.
  `Sandboxes.update_egress/4` changes a policy under the
  sandbox's lock: a running sandbox's node gets `set_egress` first (only
  nodes whose hello says `egress_changes`), paused and archived ones are
  stored and get it on resume. Placement (`Capacity.place/3`,
  `place_on_node/2`) takes only nodes whose hello says `egress`, observe
  policies only nodes saying `egress_changes`, and a resume
  on a connected node that stopped saying it is refused (`egress_unsupported`)
  rather than run open. Nodes send `egress_log` frames about every 15 s;
  `EgressLog.ingest/2` drops records for sandboxes the node doesn't host and
  writes `sandbox_egress_events` (ClickHouse, 30-day TTL); `EgressLog.traffic/2`
  sums them for the API and MCP and suggests an enforcing policy
  (the guest chose the names, so ones no policy can hold and `*.` names are
  left out); `entries/3` pages through them unsummed for the sandbox page's
  Network tab;
  `account_traffic/2` and `destination_detail/3` feed the account's
  Network page and its destination pages (`SandboxNetworkLive`,
  `SandboxNetworkDestinationLive`), which counts a name's lookups, not the
  connections that followed them, so nothing is counted twice. A destination
  is new for a sandbox when the account first reached it (`first_reached/2`)
  at or after the sandbox's creation, judged only once the account's log
  starts a week before that; it reads `proj_by_account_destination`, so keep
  names and bare addresses in separate queries (ClickHouse skips the
  projection for their `or`). `create_call/3` sends the node the policy plus the
  hosts of `tuist_env/2` for that node (the app URL and the cache endpoint),
  so `tuist` and the cache always work; every Linux create, restores
  included, goes through it. Port URLs and SSH ride vsock and need nothing.
  sandboxd enforces it (`infra/sandboxd/AGENTS.md`, "Egress"). macOS refuses
  `egress` until tart-kubelet enforces it: the host's pf VM guard keyed on
  the vmnet guest range is where a per-VM anchor and a gateway DNS filter
  would go.
- User snapshots (`Sandboxes.snapshot/2`, `Query.run(:create_snapshot)`,
  `POST .../sandboxes/:sandbox_id/snapshots`; `GET`/`DELETE .../snapshots`):
  a `DiskSnapshot` row with `expires_at` (which marks the kind), an optional
  `name`, the source's `guest_grant` and `egress`, and its creator. The save is the Orb
  path (`DiskSnapshots.save_user/3` into `do_save/3`: `save_disks`, the
  node's reservation, `Archives.queue_disk_snapshot/1`), under the
  sandbox's lock. The source keeps its reservation, so the node must take
  the snapshot's too, and placement packs nodes: on 2026-12-11 both production
  saves were refused at once and answered a misleading `fleet_busy`. A
  refused save now calls `Archives.make_node_room/1` and retries for the
  create's capacity wait, then answers `host_disk_full` (503, one host's disk,
  not the fleet); `reserve_disk_snapshot/4` logs which check refused it. A
  running sandbox is paused for the save (every pause syncs disks;
  sandboxd refuses `save_disks` otherwise) and resumed with `do_resume/1`,
  which keeps its lifetime. A Mac's save stops its VM, so it cold boots. A
  create with `snapshot_id` passes it as `from_disk_snapshot`, so placement,
  node copies, archive restores and the macOS host paths are the Orb ones,
  except that a user snapshot never falls back to the template (an Orb's
  snapshot is only a speed-up): a refusal is `:no_capacity` for the create's
  wait (`snapshot_host_busy` while it has no archive, since only its holders
  can take it), a failed clone or restore `{:snapshot_restore_failed, _}`.
  The API reports one `saving` until it is archived (`Query.snapshot/1`), so
  clients that wait for `ready` restore it on any host; a create accepts it
  as soon as its node copy is ready.
  With `memory: true` (Linux, on a node whose hello sets `memory_snapshots`,
  checked before the pause) `save_disks` also keeps the paused guest's
  memory image (sandboxd's `save_disks` with `memory`); the row records the
  guest's boot shape (`vcpus`, `memory_mb`), and `disk_bytes` reserves the
  disks plus what the paused image allocates (`status`'s `mem_bytes`; the
  whole guest memory only from a daemon that does not measure it). Every Linux API sandbox boots its guest at the burst shape
  (16 vCPUs, 16 GiB) whatever its request, so a create from it always
  matches and the node restores the memory (`memory_restored`, boot source
  `memory_snapshot`) instead of cold booting. Such a create never offers a
  cache, which would make the node cold boot. The archive carries the
  memory too (`archive_disks` answers `compat`, kept in `archive_tail`), so
  a create from it is placed like an Orb's warm restore, on a node with the
  same `snapshot_compat` (`Archives.memory_compat/1`), and cold boots the
  synced disks elsewhere. Copies on other nodes (`copy_disks` with
  `memory_mb`, only to nodes with `memory_snapshots`) hold the disks only,
  to keep memory off nodes that are short of disk.
  On 2026-12-11 every restore of a fresh one found its node full, had no
  archive yet and answered 201 with an empty sandbox;
  the snapshot fixes platform, template, workspace and `egress`, and the new
  sandbox's `guest_grant` and `egress` are the snapshot's. Creating from one is checked as reaching
  inside its source (`snapshot_access/3`: `creator_access?/2`, then
  `CommandCredentials.guest_access?/2` against the snapshot's grant), and
  taking one is a guest action in the controller. No row records who took,
  booted or deleted a snapshot, or which snapshot a sandbox came from, so
  each is an audit log line with its caller (`log_guest_action/4`, and
  `Query.run(:delete_snapshot, ...)`), through the API and MCP alike; only plain sandboxes
  (`member_sandbox?/1`) can be taken. Storage: snapshots need the archive
  tier (`snapshots_unavailable` without it), because the archive is their
  durable copy: a node copy is lost with its node and dropped first under
  disk pressure, and `drop_unused_node_copies/1` drops an archived user
  snapshot's after 72 hours unused wherever it is archived. Encryption is the
  archives': the node copy sits on `/data/sandboxes`, encrypted on nodes the
  chart's `sandboxes.encryptedData` enrolled (a node label in production), and
  the object is sealed with the account's key where `sandbox_sealed_archives`
  is on, plain otherwise. Retention: nothing supersedes
  them and use does not keep them; `delete_expired/0` deletes them at
  `expires_at` (an hour to 30 days, a week by default). Billing: none yet.
  The pause and save are billed as the sandbox's running time, storage is
  Tuist's cost, bounded by 20 per account and the 30-day ceiling. Metering
  stored snapshot bytes is a pricing decision for Marek. No popularity
  copies: `spawns/1` finds no Orb for them.
- `Tuist.Sandboxes.ClaudeCodeSnapshots`: a `claude_code` environment's
  optional `setup_script`, on Linux and macOS. A macOS builder runs the
  script without `runuser` (guest commands already run as `runner`) and is
  placed only on a host where it leaves a granted slot free
  (`MacosCapacity`'s `slots/1`): it holds a slot for up to an hour and
  serves no session, so it waits for an idle host instead of taking one CI
  could use. A new Mac's idle pause can beat the builder's first command,
  and CI can take the slot it freed: that resume's `{:host_busy, _}`
  deletes the builder and a later step places a new one, rather than
  failing the build for an hour. A Linux environment's `macos_setup_script`
  prepares the Macs its sessions create through `Query.run(:create)` (the
  `create_sandbox` tool's `repository`, a github.com `owner/name` one of the
  account's projects is connected to; `mac_source/3`): the Mac boots from the
  repository's darwin snapshot of its Xcode template and workspace size, else
  bare with a build requested (`request_mac_build/1`, the default macOS shape).
  The template is resolved through `Xcode.bundle_template_for/2` first, so the
  lookup, the build and its builder all use the bundle's template that the
  Mac boots.
  A Mac that boots from a snapshot older than six hours requests a build too:
  `tuist generate` takes more targets from the binary cache as it fills in
  after a push, which changes their dependents' build settings, and a
  session's first build recompiled 302 files of the Tuist app a few hours
  after its snapshot (measured, 2026-11). A build records the default
  branch's head it cloned (`commit_sha`, from GitHub through the account's
  installation), and `RefreshMacSnapshotsWorker` (every ten minutes,
  `refresh_mac_snapshots/0`) rebuilds a snapshot of the current script that
  is at least half an hour old once the head moved, while Macs were created
  for its repository on its template in the last day, so sessions boot from
  a recent head instead of waiting out the six hours. A builder whose create
  or command failed for the infrastructure (no room, a host that
  disconnected or timed out, CI taking the slot) is replaced on the next
  step; only a script that exits non-zero, or a builder that dies after its
  command started, fails the build and holds the key for an hour.
  Such a Mac records the repository (`sandboxes.repository`): the Macs
  created for it on the snapshot's template in 24 hours, except creates that
  failed (`error`), are the snapshot's spawns, which make it popular and so copied out like an Orb snapshot (the
  environment's Linux sessions count only for its Linux snapshots).
  Such a build clones to `$HOME/work/<name>`, `tuist sandbox sync`'s default
  (the name in the worktree's `origin` URL, so a local directory of another
  name lands there too):
  Xcode keys DerivedData by the workspace's path, so another path rebuilds
  from scratch. After the script it resets tracked files and records the
  clone as sync does (`$HOME/.tuist-sync/<cksum of path>/{id,paths}`, plus
  `commit`). The CLI's probe returns that commit, rebuilds its manifest from
  local Git objects and uses it only when its hash equals the recorded id, so
  the first sync is a delta and leaves unchanged files' modification times,
  which Xcode compares, alone (a full sync rewrites every file and rebuilt
  459 Swift files of the Tuist app in a measurement). A delta drops
  `commit`. Every boot mounts the Metal toolchain cryptex under a new random
  path. On Xcode 27.0 it reached the link line of host macro plugins built
  from source, so they relinked and their dependents rebuilt after any cold
  boot; with the macros taken from the binary cache (Xcode 27.2, 2026-11) it
  reaches only `ExtractAppIntentsMetadata` of targets that rebuild anyway. A Mac build's command starts as `:snapshot_build`, so its
  script gets a `TUIST_OIDC_TOKEN` with the CI preset on the account's cache
  that exchanges only while the build runs (`CommandCredentials`): an
  unauthenticated `tuist generate` skips the cache setup and writes other
  build settings than a session's, and the session's first build then
  recompiled everything (measured, 2026-11). Write access, not read, because
  the compilation cache's associations name objects a restored Mac can only
  fetch from the remote: a read-only builder left its publications in the
  spool, and a snapshot that also lacked one locally failed every session
  build with `CAS error: missing object` (2026-11). After the script the
  build drains the publications (`tuist-cas-proxy --drain`, as CI's
  `drain_cas_publications`) and fails when a record remains. The script runs without the
  clone's `GIT_TERMINAL_PROMPT`, since Tuist keys its package-manifest cache
  on the environment and a session's commands lack it. The script and every
  command on a Mac created for a repository generate without binaries
  (`TUIST_GENERATE_CACHE_PROFILE=none`, the build script and
  `Sandboxes.tuist_env/2`): binary replacement follows what the remote cache
  holds at that moment, so a session's project drifted from the snapshot's
  without any source change, and an edited module moved all its dependents
  from binary to source. Keep the two in step. After the script the build
  deletes the CLI's stored session (`tuist/credentials` under any config home) and the
  simulator devices the script created, shuts the image's down and stops the
  simulator services, since runtimes mount at new paths on each boot and a
  Mac restored with the builder's devices and simulator state lost its iOS
  runtime; one restored with the image's devices kept them and its runtimes
  (measured, 2026-11). `Query.run(:create)` starts booting the image's newest
  Pro iPhone on a prepared Mac as a sandbox command
  (`Devices.boot_in_background/2`), so the session never boots one cold. The
  boot waits until the session's first commands end (3 s with none running),
  a device action asks for it (those wait up to 60 s for it) or 120 s pass:
  booting at create saturated the guest during the session's first sync
  (19-31 s for 10 KB against 1.3-2 s, 2026-12-05). It boots the image's
  device itself, never a same-named clone: two devices of one name on one
  runtime fail every `name=` xcodebuild destination. It boots the device, as
  `create_device` boots its clones, without the background services in
  `Devices`' `@disabled_services` (simslim's profile less push, StoreKit,
  universal links and every service behind a framework an app can call):
  PosterBoard's per-boot wallpaper rendering slowed the session's first test
  run, and the rest cut a clone's boot from 10 s to about 5 s and its memory
  from 10.6 GB to about 6.8 GB (see the list's comment). That command first
  signs the CLI in (`tuist auth token`) as `{:repository_mac, created_by}`
  and starts the `tuist.cas-proxy` launch agent. The creator can run
  commands on the Mac and read its credential, so through the API it is
  bounded by the creator's cache access like their own commands', and so is
  every later caller, who must cover it to reach inside (`guest_grant`). A Mac the
  `create_sandbox` MCP tool creates for a user (an `mcp` credential they
  granted or claimed, `{:mcp_user, user}`) gets what that user's own command
  would, since the preset holds no cache access; an account token calling the
  tool is bounded by its own. The agent ran at login without the
  session the build removed, and `tuist cache-proxy` exits cleanly when
  signed out, so without it the session's builds reached no compilation
  cache (166 s and 2,231 Swift compiles for TuistApp against 14 s and 13,
  measured 2026-12-01). Before that the build stops
  every `tuist.*` launch agent and the build service and waits for each to
  exit (`launchctl bootout` returns first, as CI's `stop_tuist_launch_agents`
  notes), ends whatever `lsof` still finds in `CompilationCache.noindex`,
  and flushes every file in DerivedData with `F_FULLFSYNC`. The build ends
  with `sync`, and the save shuts the builder's guest down cleanly
  (`save_disks` with `shutdown`) instead of checkpointing it, so the
  snapshot holds unmounted file systems; nothing resumes a builder.
  Disks a running guest had only synced and flushed were not enough:
  restored Macs read `data.v1` with a zeroed header or missing objects
  ("not a IncludeFileList node kind", "specified header offset (16) does
  not match existing config (0)"), or an index whose trie crashed
  `tuist-cas-proxy` in `OnDiskTrieRawHashMap::insertLazy` on the session's
  first cache writes, so every later build failed with "The Xcode build
  system has crashed" (measured, 2026-11). A host that predates `shutdown`
  ignores it and evicts the builder as before. The snapshot's key hashes the build script with the macOS setup script, so changing either rebuilds it.
  `ClaudeCodeRunners` creates a session's sandbox
  from the repository's snapshot; a new session without one starts on the
  template and, after its worker started, requests a build. That session's
  worker gets the script as `SBX_CLAUDE_CODE_SETUP_SCRIPT`, and `sbx-worker`'s
  session wrapper runs it once in the checkout before Claude Code starts
  (logged to `~/.claude-code-setup.log`, which a snapshot already holds, so
  it never runs twice; at most 10 minutes, under the runner's 15-minute
  startup timeout; a failure only costs the session what it did not finish).
  The spawn lease never limits it: the runner is already registered. `BuildRepositorySnapshotWorker` snoozes through the build:
  a builder sandbox with the build's id (`create_sandbox/3`'s `id:`) runs
  one `Commands` command with the build's id too (an hour at most) that
  clones as `user` with a contents-read token in its environment, unsets
  it and runs the script as `user` in a login shell with
  `Sandboxes.tuist_env/2`. On a Mac that is the command's own login shell,
  never a nested one: a second login reruns `path_helper`, which reorders
  PATH, and SwifterPM's manifest cache (keyed on PATH) would then miss in
  every session. Exit 0 pauses the builder (syncing its disks),
  saves and deletes it. The snapshot takes over the builder's disk
  reservation (`Capacity.reserve_disk_snapshot/4`'s `releases:`): nodes run
  near their budget, and a second ceiling on top of the builder's would be
  refused. A save the node still refuses (its filesystem) keeps the paused
  builder, asks `Archives.make_node_room/1` for room and retries every
  minute until the build expires. Anything else logs the output's tail, deletes the
  builder and fails the build. Never save a sandbox a session used: every
  later session of the environment boots from the snapshot.
- `Tuist.Sandboxes.RepositorySetups`: a repository's committed sandbox
  setup, the `[sandbox.macos]` table (`prebuild`, `boot`: executable paths
  relative to the root) of the `tuist.toml` at the root of its default
  branch, read through the account's GitHub App installation, or for a
  GitLab project the API token of the account's GitLab runner connection
  (`Tuist.Sandboxes.Repositories`; `config/2`, cached a minute; errors are
  not cached). A GitLab repository is stored as `<host>/<path>` (the
  connection URL without its scheme, then GitLab's `path_with_namespace`);
  `owner/name` stays github.com. Inputs may be clone URLs
  (`Repositories.normalize/1`), so CI passes `$CI_PROJECT_URL` or
  `$BUILDKITE_REPO`. "Prebuilds in Buildkite" means triggering them from a
  pipeline step with the CLI: Buildkite holds no Git credentials, so its
  repositories are read through GitHub or GitLab like any other. The GitLab
  token is long-lived and spans every project it reads, so it goes only to
  prebuild builders (admin-only, `member_sandbox?/1` is false) and never to
  a member's Mac: one without a ready prebuild boots without a clone
  (`Repositories.member_clone?/1`). Keep it that way. GitLab projects have
  no Tuist project connection, so they have no prebuild schedule; CI runs
  them. Never add a server-stored script
  again: the setup lives in the repository (Marek's decision, 2026-12).
  `sync/3` keeps an agent environment of kind `:repository_setup`
  (`repository`, `macos_setup_script` = `prebuild_command/1`, the command
  that runs the committed `prebuild` with `TUIST_SANDBOX_SNAPSHOT=1`; one per
  account and repository, partial unique index) in line with it, and deletes
  it with its snapshots once the file drops `prebuild`. Nothing that runs
  Claude Code or Managed Agents reads it: `Sandboxes.list_agent_environments/1`
  and `get_agent_environment/2` leave it out and `create_changeset/2` refuses
  the kind. `ClaudeCodeSnapshots.mac_source/3` takes a repository's committed
  setup first and then only it (an environment's snapshots of that
  repository are not used); when GitHub cannot be read the last row stands
  in, without `boot`. The snapshot pipeline, `RepositorySnapshotBuild`
  history and `refresh_mac_snapshots/0` serve the row like a Linux
  environment's `macos_setup_script` (`mac_build?/2`). The snapshot key
  hashes the command, i.e. the path, not the script's contents: an edited
  script is picked up by an explicit build or by `refresh_mac_snapshots/0`,
  which compares the named file at the snapshot's commit and HEAD
  (`RepositorySetups.prebuild_changed?/4`; unreadable GitHub skips). Age
  rebuilds, in `request_mac_build/1` and the refresh, follow
  `projects.sandbox_prebuild_interval_hours` of the account's
  projects connected to the repository (shortest wins, nil means never),
  set in project settings, not `tuist.toml`: every build is billed as macOS
  sandbox minutes, so any committer must not be able to raise the account's
  costs, and nothing recurs unless the account opts in (Marek, 2026-12).
  The default branch moving alone never rebuilds a committed setup. CI
  rebuilds go through `tuist sandbox prebuilds create --wait`; the
  dashboard only lists builds. Linux environments' `macos_setup_script`
  snapshots keep refreshing on every push and after six hours.
  Members and `account:sandboxes:write` tokens start
  explicit builds (`POST .../prebuilds`,
  `ClaudeCodeSnapshots.start_prebuild/5`), which delete the key's
  `failed` row first, so an explicit request retries at once, and answer
  `prebuild_in_progress` (409) while one runs.
  The macOS table also pins the repository's toolchain: `xcode` and `os`
  (`xcode_version` and `os_version` values; either alone is fine, and a table
  with only them is a setup), kept on the row's `xcode_version` and
  `os_version` so the refresh needs no GitHub read. `mac_source/3` applies
  the pin only when the caller names no Xcode, macOS or template (so the
  pin's macOS never follows another Xcode), for Macs and explicit prebuilds
  alike, and answers `{:unserved_repository_toolchain, xcode, os}` for a
  pinned pair no image serves instead of booting another toolchain: Tuist
  does not read `.xcode-version`, so the pin is the repository's only say
  (Marek, 2026-12). `refresh_mac_snapshots/0` keeps the pinned template's
  snapshot on the projects' schedule only while the account has created
  or used an agent Mac in the last 24 hours (`mac_pinned_in_use?/2`); builders
  and remote execution never keep schedules alive. Other templates also
  require usage of that repository and image within 24 hours. Explicit
  prebuilds bypass inactivity; Linux prebuilds are demand-triggered.
  Users see a `RepositorySnapshotBuild` as a **prebuild** everywhere: the
  Sandboxes → Prebuilds page, `/sandboxes/prebuilds` API routes, the
  `*_prebuild(s)` MCP tools and `tuist sandbox prebuilds`. "Snapshot build"
  is the visual snapshot testing feature (`Tuist.Snapshots`), so keep it out
  of sandbox user-facing text; the schemas and tables keep their names.
  A `[sandbox.linux]` table (`config/3` and `sync/4` with `:linux`) prepares
  the repository's Amp Orbs: the same row holds its command as
  `setup_script`, a platform whose table drops `prebuild` loses only its own
  command and snapshots, and the row goes once neither has one
  (`mac_source/3` skips a row with only a Linux command). Its builds
  (`ClaudeCodeSnapshots.orb_source/2`, `request_orb_build/1`, `orb_build?/2`)
  run in an Orb's default shape (`AmpOrbs.orb_type("linux")`), clone to
  `/workspace/amp/repo`, where Amp keeps an Orb's primary checkout, and run
  as `:snapshot_build` for the cache grant; age rebuilds follow the same
  project schedule. A prebuild can read every process of its guest (the
  runner's user has sudo), so a credential only the clone needs goes through
  `Commands.start/2`'s `:secrets`, never its `:env`. The account token a
  build exchanges carries `snapshot_build_command_id`, and `Tuist.Guardian`
  refuses it once that command ended, whatever the saved disks still hold. Amp's spawn names no repository, so a Linux Orb's pause
  with `ORB_SNAPSHOT_ID` reads its checkout's `origin` and records the ID in
  `sandboxes.amp_paused_snapshot_id` with `repository`; a spawn naming that
  ID boots from the repository's ready prebuild instead of Amp's snapshot,
  and an Orb with one ready saves no disk snapshot. Without a ready one it
  asks for a build and keeps saving Amp's snapshot, so nothing gets slower
  while the first build runs (Marek, 2026-12: Tuist's prebuild replaces
  Amp's `.agents/setup` for tuist/tuist).
- `Tuist.Sandboxes.RepositoryBoot`: what a Mac created for a repository with
  a committed setup runs. `Query.run(:create)` starts its setup command as
  `:repository_mac` (like `Devices.boot_in_background/1`; MCP callers hold no
  cache access) with the sandbox's own ID: it writes `boot` to
  `~/.tuist-sandbox/boot` and, on a Mac that missed the snapshot, clones the
  default branch to `~/work/<name>` with a scoped read token (unset before
  the script; three tries, since GitHub resets the odd clone mid-transfer),
  runs `prebuild` and records the clone like a snapshot build
  (`ClaudeCodeSnapshots.record_clone_script/0`). `Commands.launch/4`
  prepends `wait_script/1` to every other Mac command (not to the setup
  command, nor to `await_setup: false` ones such as
  `Devices.boot_in_background/1`): it waits on the setup command's directory,
  tails its output to stderr, then runs `boot` once per `kern.boottime`
  under a `mkdir` lock with a two-minute alarm, and only once the checkout
  exists: a Mac whose clone failed runs it after the client's first sync,
  instead of spending the boot's run on a missing directory (production,
  2026-12-02). Pauses keep memory, so only
  cold boots (archive restores) run `boot` again. Before anything else, the
  builder's script, the setup command and `wait_script/1` point
  `~/Library/Developer/Toolchains/Metal.xctoolchain` at this boot's Metal
  toolchain mount once per boot
  (`ClaudeCodeSnapshots.link_metal_toolchain_script/0`): its path changes on
  every boot, and Xcode builds from the mount relinked macros and recompiled
  their dependents on every Mac booted from a snapshot.
- `Tuist.Sandboxes.Archives`: the archive tier of paused Amp Orbs,
  Claude Code sessions' sandboxes, legacy Tuist threads' sandboxes (provider
  environment `threads/<id>`, retained for offline conversation export)
  and, on macOS, every evicted paused
  sandbox, whose disk the Mac shares with CI (other Linux sandboxes are
  archived only off a node CI takes or that refused their resume; their next
  spawn restores them too, since `Router.find_or_create_sandbox/3` keeps an
  archived row and `prepare_residency/3` restores it). Before Claude Code
  sandboxes were archived, paused ones held their ceilings for the 14-day
  retention (in production, 2026-11, 16 of them held about 544 GiB). An Orb
  paused longer than `Environment.sandbox_archive_after_hours/0` (off when
  unset), or the least recently paused one on nodes whose disk refused a new sandbox (`make_node_room/1`, at most
  one upload from them at a time), is uploaded by its node (`archive` command with presigned multipart
  part URLs; the daemon holds no storage credentials) as kernel, rootfs and
  workspace, with the memory image and VM state ahead of them when the
  server asks (`memory: true`) and the image is current, to `sandbox-archives/<account_id>/`
  in the archive bucket of the in-rack store at the node's site (a shard
  storage target with an `archive_bucket`, recorded in `archive_store`), or
  in the account's storage when there is none available, the store's shared
  `archive_budget_bytes` is reached (100 GiB by default, production Gravelines 1,250 GiB,
  canary 100 GiB), or the account has its own
  S3 storage. A retry after a failed upload (`archive_attempted_at` set) always
  goes to the account's storage: a node keeps its private-network label while
  its link to the store is down (…-dkf8m, 2026-12-23). The sandboxd NetworkPolicy lets the daemon reach the store
  and the daemon drops guest traffic to its port. The row
  becomes `archived` with `node_name` nil only after the upload is
  completed and readable, then the jail is deleted; an `archived` row a node
  still reports is deleted from it. The upload runs without the sandbox
  lock (taken only to start and to finish), so a resume wins: the node
  cancels the upload and `finish` discards one whose row changed. A spawn
  of an archived Orb (`running_or_resume/1`) is admitted like a create
  (the CPU and memory quota), placed by
  `Capacity.place/1`, or by `place/2` among the nodes at its store's site,
  created
  with `from_archive` and cold boots; a failed restore reverts the row to
  `archived`, never to `error`, because the object is the only copy. An
  archive with memory (`archive_memory`: the disk stream's `tail_offset`
  and `tail_sha256`, and the writing node's `compat`, its hello's
  `snapshot_compat`: CPU model and flags (not microcode), full host kernel
  release and Firecracker version) is placed only on nodes with the same
  `snapshot_compat`, waiting for room on them, and on the node it was
  archived from (`archive_memory.node`), or on a node still loading another
  warm restore's memory (`Archives.restoring_nodes/0`: restores on one node
  share its bandwidth to the store, and three at once hit the guest agent's
  60 s timeout in production), only when no other of them can take
  it (`Capacity.place/3`'s `avoid:`), and resumes warm: the node
  downloads only the disk stream, loads the VM state with a Uffd memory
  backend and serves memory chunks by ranged GETs as the guest touches
  them while a fill fetches the rest (sandboxd `internal/uffd`). It cold
  boots elsewhere when no such node is connected or none has room (a kernel
  or microcode rollout splits the fleet into kinds of two or three nodes,
  and waiting on full ones refused Orbs for hours on 2026-11-27); an
  unsynced archive (`warm_only`) still waits. A node whose hello
  sets `lazy_disks` is asked to archive with `lazy_disks` too: the disks
  are chunked like the memory and served by range on restore, so the guest
  runs before they arrive; such an archive (`archive_memory.lazy_disks`)
  is placed, warm or cold, only on nodes that set `lazy_disks`. For an
  account with `FeatureFlags.sandbox_sealed_archives_enabled?/2`, on a
  node whose hello sets `sealed_archives`, `with_seal/3` sends a `seal`
  key derived from the account's Kura tenant key
  (`AccountKeys.derive_key/4`, salt `tuist-sandbox-archive/v1`, ID
  `<account_id>/<upload_id>`, which survives an offload); the row records
  `archive_seal` (`id`, `key_version`, never the key) only when the node
  answers `sealed`, and restores rederive the key for `restore_source/1`
  and go only to nodes that set `sealed_archives`. Without a key the
  archive goes unsealed, so sealing never blocks archiving. The
  object is deleted once the restored sandbox runs (`delete_restored/1`),
  after a warm restore only once its node reports `memory_loaded` (or two
  hours later), with the sandbox, or with the account. A warm restore's row
  becomes `running` and `loading_since` in one transaction: `run/0` deletes
  the archive of any running row without it, and in production
  (2026-11-25) one between two separate updates deleted a lazy-disk
  restore's only copy. A node report that makes a `creating` restore
  `running` before its create answer arrives sets `loading_since` in the
  same update, for the same reason (production, 2026-11-28, a create
  answer lost to a web pod's shutdown). `archived` rows are outside every
  node reservation and the CPU and memory quota. Each store's archive budget counts Orb
  and disk snapshot archives across all accounts, including restored objects
  awaiting deletion, leaving room for shard artifacts; uploads can cross it.
  There is no per-account archive limit. Account-storage archives have no cap.
  Budget or measured physical-space pressure offloads completed Orb and snapshot archives oldest `archived_at` first to account storage, and any sandbox's archive leaves the rack once it has slept seven days, whatever the pressure: the rack only speeds up recently archived sandboxes (Marek, 2026-12-24). An offload job starts no copy after its first once 12 minutes have passed and snoozes, so it ends inside Lifeline's 30-minute rescue and its own 31-minute timeout (a copy of the largest rack archive takes about 14 minutes). Verify the destination size and SHA-256 before switching the recorded key/store; retain the old copy for two hours for signed restores, with durable cleanup jobs. Preserve direct-to-account fallback until rack capacity is actually available. No Orb archive expiry is added. There is no count of paused Orbs per account.
  `Tuist.Sandboxes.Workers.ArchiveSandboxesWorker` (every minute) runs
  `Archives.run/0`, which also queues the oldest idle Orb on each node above
  `Environment.sandbox_archive_disk_high_water_percent/0` (default 85% of
  the reserved disk budget, snapshot copies included) or whose host's /data
  (`disk.host_available_bytes`) has less than 30% free, enough for a default Orb's
  ceiling above placement's 25% line (at 23% hosts refused every new
  sandbox and archived nothing, 2026-12-15), rechecking pressure before uploading. The sweep skips
  Orbs paused under ten minutes: Amp pauses between turns, and on 2026-12-16
  it archived 208 such Orbs, 43% of them restored within 30 minutes, while
  resumes cancelled uploads mid-way. A placement every node refused still
  archives them (`make_node_room/1` without `disk_pressure`). Cached jails (`TUIST_SANDBOX_ARCHIVE_CACHE_AFTER_MINUTES`,
  off when unset or 0): `run/0` also queues, on the `sandbox_archives` queue
  at priority 3, the background upload (`archive` with `background: true`,
  paced by the node) of the least recently paused Linux Orb paused that
  long on each node not already uploading, loading a warm restore or taken
  by CI. The row stays `paused` on its node with its archive fields set
  and `archive_cached_epoch` = `residency_epoch` (`Archives.cached?/1`; no
  new state value), and the jail stays as a cache, so a resume there is as
  fast as before. A resume clears the epoch (`Capacity.mark_resuming`) and
  every pause bumps `residency_epoch`, so the archive is then stale:
  `run/0` deletes it like a restored one and the next pause uploads again.
  Capacity counts a cached jail as reclaimable, not reserved
  (`Capacity.cached_disk_bytes/1`; `reserved_disk_bytes/2` leaves it out
  except for the one resuming; `disk_space?/2` and `filesystem_room?/2`
  count its measured bytes as free); a placement or resume that takes its
  room drops as many as the budget and free space need back
  (`drop_cached_overflow/2`). The pressure sweep counts them as used and
  drops them (`Archives.drop_cached/2`, oldest first, by the excess) before
  queueing any upload; a CI reclaim drops them all first, then uploads the
  rest; a refused resume, a request and the `archiveAfterHours` threshold
  drop one too. A refused resume drops its cached jail itself, under the
  sandbox lock it already holds, and restores the sandbox in the same call
  (`Archives.drop_cached_locked/1`): queueing the drop and waiting for the
  caller's retry added 8 to 135 s to such resumes in production
  (2026-12-11). A drop makes the row `archived` with no node in one
  conditional update and deletes the jail, with no upload. A node that
  loses, errors or leaves with a cached sandbox makes it `archived`
  (`Archives.release_cached/1`), never `error`, since the archive holds
  what the jail did; a stale one still errors. A cache upload's recovery
  job (`cache: true`) never requeues a full archive.
  Real failures back off for five minutes from the attempt; a newer `paused_at` bypasses an older attempt without bypassing pause age or upload/residency guards. Node transport interruptions and abandoned uploads clear backoff. Each Orb upload atomically queues `RecoverArchiveUploadWorker` for five minutes later. A separate cluster-wide upload lock spans the caller's transfer, without a pooled connection or blocking resume/delete; recovery retries in a minute while that caller is alive, otherwise discards only that upload and requeues a still-paused Orb. Process/replica death releases the lock regardless of Oban state. Releasing the upload claim and requeueing commit together. Keep the 45-minute abandoned-upload sweep as fallback for pre-rollout Orb uploads and snapshot uploads. Restores stuck for 15 minutes are reverted.
  Moving off a node CI takes: a paused Linux sandbox resumes only on its own
  node, so while the runners-controller's allocation for a node asks for a
  reclaim (`Capacity.ci_reclaim?/1`, a host reservation or unhealthy node,
  not an expired grant), `ReclaimCapacityWorker` calls
  `Archives.move_off_node/1` after pausing the idle ones: two minutes later,
  if CI still reclaims the node (most Linux host reservations end within
  that, and a moved session waits for a restore instead of a resume), it
  archives the
  least recently paused sandbox there of any source (not remote execution),
  whatever its pause age, one upload from the node at a time, each
  allocation observation queuing the next, and rechecks the reclaim before
  uploading. A resume the node refuses for room (`:no_capacity`, not quota)
  queues that sandbox's archive too (`Archives.move_off/1`), unless its jail
  is cached, which restores it at once (above). CI waits on none
  of it. A resume the node admits during an upload cancels it and resumes
  warm; one still refused keeps answering `:no_capacity` until the archive
  completes, after which it restores on any node and cold boots (files kept,
  processes and memory lost). Off with the tier. Archived non-Orb rows keep
  the 30-day retention of their pause.
  macOS sessions move the same way once evicted (`resident` false; a
  resident pause still holds its VM and is never archived, nor is a
  `simulator_host`, whose simulators a cold boot would lose while their
  rows stay `ready`; its refused resume keeps answering until its host has
  room), from hosts
  whose hello sets `archives`: a darwin report whose fresh grant is denied
  (`MacosCapacity.ci_reserved?/1`, CI's host reservation) calls
  `move_off_node/1`, and a refused resume (`:no_capacity` or
  `{:host_busy, _}`) calls `move_off/1`. The host uploads the stacked
  clone's disk delta (`overlay.asif`, `config.json`, `nvram.bin`) with no
  memory: its checkpoint is encrypted for that Mac, so a moved session
  always cold boots. A restore goes to a Mac with `archives` and the
  template (`MacosCapacity.restores?/2`), one already running the archived
  `template_tag` first (`runs_image?/2`), then Macs without a warm VM (a
  restore cannot claim one, and it holds one of the host's two slots); a Mac
  that refuses it passes it to the next, as a new create does. It passes that tag in the create,
  so a host on a newer release pulls the archived digest, and waits up to
  31 minutes (not reverted as stuck before 35). Hosts without `archives` back
  their sessions off like a failed upload. Disk pressure is Linux-only.
  Before a cordoned box's Machine is deleted, operators run
  `Tuist.Release.sandbox_node_drain/1` (`Archives.node_drain/1`): it lists
  the agent sandboxes still on the node, queues the next archive, and
  raises until only errored rows are left, which the reclaim then deletes
  once they have been errored for 30 minutes (the runbook is
  `infra/runners-controller/AGENTS.md`, "Replacing a runner box").
- Account limits (`Tuist.Sandboxes.Concurrency`), never a count, one budget
  per platform so a burst of one never locks the other out: running
  sandboxes (creating, running or resuming) charge Linux CPU and memory
  (`sandbox_vcpus_limit`, `sandbox_memory_gb_limit`,
  `:sandbox_concurrency_limit`) or macOS vCPUs, each Mac at least half a
  16-vCPU host (`sandbox_macos_vcpus_limit`, `:sandbox_macos_concurrency_limit`;
  16 on Air, 48 on paid plans, raised by `Tuist.Billing` like runner limits).
  Cloud iOS simulators' Macs (`simulator_host`) charge neither: their
  simulators count against `simulator_concurrency_limit` instead (see Cloud
  simulators). Android emulator hosts charge the Linux budget.
  Paid accounts (Pro and Enterprise, not Air) grow all three, never
  shrink them (`Tuist.Sandboxes.ConcurrencySizing`, `ConcurrencySizingWorker`):
  hourly from the second-highest of fourteen days' peaks
  (`Analytics.daily_peaks/3`) and every five minutes from refusals at the
  limit, which admission records per request (`Concurrency.recorded/3`,
  `sandbox_limit_refusals`: a sandbox id, which `create_sandbox/3` sets before
  admission, an Amp Orb id, or an agent environment) and marks admitted when
  it passes. A refusal inside a transaction rolls back its record, so the
  caller records it after (`MacosCapacity.admit/1`). Operator edits hold
  growth for a day (`sandbox_concurrency_history`, a trigger on `accounts`).
  Both are checked on create, restore and resume, and are retryable. Refreshing
  a paused checkpoint before archiving (`Sandboxes.sync_paused_disks/1`) skips
  them: it pauses again at once, and an account at its limit must still archive. The admission locks the account row with `SKIP LOCKED`, so any
  transaction holding that row answers `:sandbox_account_busy`; outside a
  transaction `Concurrency.admit/3` tries again for 3 s first, and a resume,
  which claims the row under its node's lock, retries its whole reservation
  the same way (`Concurrency.retry_busy/1`). Legacy Tuist threads' sandboxes are hidden from the account and use
  none of it (`Sandboxes.not_thread/0`). Disk is not an account limit: each node's disk budget bounds
  it, and archiving frees it, so concurrency analytics chart no disk.
- Per-member limit (`Concurrency.change_member_limits/2`): a count, not a
  budget (Marek's decision, 2026-12: vCPUs and burst memory confused people).
  While `sandbox_member_limit_enabled`, each member runs at most
  `sandbox_member_running_limit` sandboxes (creating, resuming or running),
  Linux and macOS together. Off keeps the number; on requires one (a check
  constraint). Account admins set it on the organization Settings → Sandboxes
  tab (`SandboxSettingsLive`), `PATCH .../sandboxes/settings`, MCP
  `update_sandbox_settings` and `tuist sandbox settings update`; members read it
  (`Query.run(:settings)`). Checked after the account's limits under the same
  account lock, on create and every resume, refusing with
  `:sandbox_member_concurrency_limit` (429 `member_limit`), retryable like the
  account's. A sandbox counts against `created_by_user_id`, set only
  server-side: `Query.run(:create)` takes the user (session, MCP user, or an
  OAuth account token's `issued_by`), never a parameter; the router copies a
  Tuist-started Managed Agents session's `created_by_user_id`;
  `CaptureAmpCreatorWorker` links an Orb to the account member with its
  verified email after boot (polling every 10 s). Until then (no
  `amp_creator_user_id`), Orbs share one member's limit, so a thread's fan-out
  can't pass the cap (2026-12-11: 45 Orbs did); Marek chose this over an Amp API
  token per customer workspace (2026-12-15). Claude Code sessions, shared
  tokens and Orbs whose creator is no member count only against the account. Member
  refusals are not `sandbox_limit_refusals` (they must not grow account
  limits). Spend is not limited per member: usage rides the runner meters
  per account.
- Names are unique per account, so any member can take one first. Create, get
  and list return `created_by_me` (`Sandboxes.created_by?/2`) for clients that
  find a sandbox by name before putting credentials in it, as `t3-sandbox` does.
- Creator-only access (`Sandboxes.creator_access?/2`, account
  `sandbox_creator_only_access`, off by default; set with the per-member
  limit's settings surfaces): while on, only a plain sandbox's creator reaches
  inside it (exec, commands, uploads, files, ports, SSH, egress changes and
  log, MCP command and device tools), administrators included, refused with `:creator_only` (403
  `forbidden`). Listing and managing stay with every member (a customer's
  request, 2026-12). The creator is `created_by_user_id` (a session user, an MCP user,
  or an OAuth token's `issued_by`), else `created_by_account_token_id`, the
  shared account token that created it. A sandbox naming neither (older rows,
  tokens an Orb or a Claude Code session exchanged) is reached by nobody while
  it is on. Integration sandboxes keep the admin-only rule. Cloud simulators'
  Macs (a `simulators` row names them) are exempt: no one creates them and
  the account shares them, so the setting would otherwise turn simulators off
  (Pedro's decision, 2026-12). The check runs
  first in `guest_denial/3`, `SandboxTools.guest_access/4` (judging the MCP
  user like the command tools) and `Ports.authorize/2`, which SSH uses too.
- Zero to Bazel sandboxes (`bazel_migration_id`, set only through
  `create_sandbox/3`'s option): the agent's holds the requester's ChatGPT
  token when Codex runs and the validation's their cache token, beside a checkout only
  they were authorized for. `get_sandbox/2` and the account listings leave
  them out, `creator_access?/2` refuses everyone (administrators and the
  requester included) and `member_sandbox?/1` is false. Keep every new guest
  path behind those checks.
  Luft's capabilities reach only Luft workspaces (`Workspaces.fetch/2`,
  provider environment `workspaces/<key>`), never a member's sandbox or a
  legacy thread's, and log each guest action with its user. Settings changes
  log who made them (`Concurrency.update_member_limits/3`).
- Idle Orbs: node reports carry each running VM's `cpu_ms` (on macOS the server reads
  it only for Orbs). A reading more
  than 20 ms per second above `guest_cpu_ms` since `last_active_at`, or
  below it (a new VM process), records activity. A running Orb quiet for
  ten minutes enqueues `Tuist.Sandboxes.Workers.PauseIdleOrbWorker`, which
  calls `AmpOrbs.pause_idle/2`: under the Orb's dispatch lock, it pauses
  only if `last_active_at` is unchanged, the same way Amp's pause does.
  Without `cpu_ms` (an older daemon), `guest_cpu_ms` stays nil and nothing
  is paused.
  Amp does not repeat a pause the node refused while a warm restore's disks
  load (`:restoring`), and an Orb whose services keep its CPU busy never
  looks idle, so the refusal queues `PauseRestoredOrbWorker`, which pauses
  the Orb once the disks are whole unless a later spawn moved its
  `residency_epoch`. Without it, restored Orbs of archived threads held 8 of
  the Linux fleet's ~45 slots for up to three days (2026-11-26).
- Lifetimes: a sandbox `Query.run(:create)` creates (the account API, MCP
  `create_sandbox`, `tuist sandbox create`) has `lifetime_seconds` (two hours
  by default, five minutes to a day) and `expires_at`, set at create and
  started again by every resume or restore (`running_or_resume/1`, or the
  node report that brings up a `creating` or `resuming` one whose caller
  never recorded the answer, `start_reported_lifetime/2`) and by
  `extend/2` (`POST .../extend`, MCP `extend_sandbox`). `extend/2` also moves
  the `deadline_at` of running commands started without a timeout
  (`default_timeout`) to the new expiry, so a server such as serve-sim lives as
  long as its sandbox; explicit timeouts and the one-hour default for
  never-extended sandboxes stay, since API customers rely on them. The
  `CommandWatchWorker` reads the deadline from the row, not its job args, and
  leaves a note on the command's stderr when the timeout kills it. Every minute
  `ExpireSandboxesWorker` (`expire_sandboxes/0`) ends an expired running one
  hard: `Commands.cancel_expired/2` kills its commands without resuming it,
  appends a note to each one's stderr (written before the kill marker, so a
  reader sees it with the end) and records them `cancelled`, then it pauses;
  agents extend first (the `create_sandbox` description says so). It queues
  the archive of an expired paused one once archivable (a Mac after its host's
  eviction, about 30 s later). `Commands.read/3` answers an ended command of
  an expired, paused sandbox from its row: resuming to read output would
  start a new lifetime. Archive, not delete: the files survive, a
  resume restores them, and the 30-day retention deletes the rest. Sandboxes
  of Amp Orbs and agent environments (Claude) have no lifetime and are never
  expired: their integrations own them. They have a maximum run time instead,
  by `running_since` (stamped by `Sandbox.update_changeset/2` and node
  reports on entering `running`, cleared on leaving it): every five minutes
  `PauseLongRunningSandboxesWorker` (`pause_long_running/0`) pauses one
  running 12 hours with no residency or command (`pause_idle/2`), and any
  running 24 hours, cancelling its commands with a note. The next turn
  resumes it.
  Guest CPU never records activity on a non-Orb Mac: there `last_active_at`
  is the session lease, and a guest busy on its own (indexing, a simulator)
  kept a forgotten Mac and its CI slot running for as long as nobody used it.
- Persistent sandboxes (`sandboxes.persistent`, `Query.run(:create)`'s
  `persistent: true`, MCP `create_sandbox`, `tuist sandbox create
  --persistent`): Linux only, since a Mac's memory restores only on the host
  that saved it and Macs share their disks with CI; the changeset refuses
  `darwin`, remote execution and a `lifetime_seconds` beside it, and `Query`
  answers `persistent_unavailable` (422) while the archive tier is off. No
  lifetime, so `expire_sandboxes/0` and `extend/2` skip it; the ordinary idle
  pause sleeps it, and the archive tier takes it like an Orb
  (`Archives.idle_paused_sessions/0`): after `archiveAfterHours`, as a cached
  jail, and under disk pressure or `make_node_room/1`. That is the disk
  answer: a sleeping one holds no node's budget beyond its pause window, and
  the pressure sweep moves it sooner on a tight node. Its archive goes to the
  in-rack store like any other, and `Archives.offload_oldest/3` moves one
  that slept seven days without waking to account storage (Tigris) whatever
  the pressure, as it does every sandbox's archive.
  Retention skips it while paused or archived, never while errored, unless
  its creator set `retention_days` (`list_persistent_past_retention/1`).
  `pause_long_running/0` caps it at 24 hours of continuous running like an
  Orb, since it has no lifetime. Its archive is billed while
  `archived`: `meter_storage/0` (`MeterStorageWorker`, every 15 minutes)
  writes `sandbox_usage_events` rows with source `storage` and
  `stored_mib_ms`, one per clock hour, moving `storage_metered_at` with a
  conditional update so an interval bills once; `Analytics.billable_usage/3`
  takes the account's free 10 GiB off each hour's total and returns the rest
  as `linux_storage_gib_ms`, and `Pricing` prices it at $0.03 per GiB-month
  into Linux compute units. The rate passes on our storage cost; persistent
  sandboxes earn on compute. Every `UsageEvent` writer sets
  `stored_mib_ms`: the buffer needs every field.
  Two opt-ins serve long-lived servers on one (T3 Code, dev servers), both
  refused on other sandboxes with `requires_persistent` (422). A background
  command (`sandbox_commands.background`, `Commands.start/2`'s
  `background: true`) takes no residency, credential env or watch job, has
  a 9999 `deadline_at` and no `timeout_ms`, and is left out of
  `Commands.holding/1`, so idle pauses, `cancel_expired/0` and the 24-hour
  cap ignore it: its process sleeps with the VM and runs again on wake. A
  waking exposure (`sandbox_ports.wake`) makes the internal gateway connect
  call `open_port(..., resume: true)` instead of refusing a paused or
  archived sandbox; the gateway gives `connect` 90 seconds for a restore.
- `Tuist.Sandboxes.Workers.RetentionWorker`: daily cron (shared crons in
  `Tuist.Oban.RuntimeConfig`) that deletes sandboxes paused, or errored,
  for longer than 30 days (both may still hold their disk; a failed macOS
  create no longer does, see Invariants), persistent ones only once errored,
  falling back to
  the row's last update when the node paused the sandbox without the
  server recording `paused_at`.
- Idle pauses: a create, a resume or an exec that leaves a sandbox
  running without a residency (re)schedules `PauseSandboxWorker` after
  the grace period with the current epoch, so API-driven sandboxes are
  paused once idle like agent ones; a residency starting meanwhile bumps
  the epoch and the pending job does nothing. A node refuses to pause a
  warm restore whose lazy disks still load, which can outlast the job's
  retries, so its `memory_loaded` event schedules the idle pause again.
  A node also refuses while an exec runs, so the job snoozes 15 s on that
  refusal instead of spending its retries. A node with no connected daemon
  (`:not_connected`, a daemon Pod being replaced) snoozes it a minute at a
  time for up to 30 minutes from the job's insertion, then fails it. The server waits for an exec
  20 s past its `timeout_ms`, longer than the node keeps it (sandboxd's
  10 s deadline slack plus up to 5 s to kill the guest process; 5 s on
  macOS): when the server gave up first, an Orb's timed-out
  bootstrap ended its turn while the exec was still in flight, and the
  immediate pause of a shared node was refused (2026-11).

Shared-fleet admission requires a fresh controller allocation on `sandbox_nodes`.
CI reservation revocation, zero extra warm memory, timestamp ordering and resize
serialization are specified in [`fleet-sharing.md`](../../../../infra/sandboxd/fleet-sharing.md).
`ReclaimCapacityWorker` applies pressure after the allocation is committed.
Shared-node idle pauses (all macOS hosts too) have zero grace and enqueue
shrink work, except 20 s after the last command ends on Linux (`Commands`
residency) or after an exec outside a residency (such as a read of an ended
command's logs), so a command run such as a sync then a build, and its
client's reads, do not wait out a pause and a resume, and 10 s after a create
or resume on either platform, so the client's first call does not either; CI pressure still pauses that idle sandbox at once, though it spares any
sandbox created, resumed or used in the last 10 s (`Capacity.settled_reclaimable/1`):
pausing a sandbox between two client calls made the next one wait 5 to 7 s
for the pause and a resume (staging, December 2026). A placement that pauses
idle sandboxes for room spares them too and grows a carve-out instead: one
paused a sandbox used 0.1 s before and the new create waited 13.5 s for that
pause (production, December 2026). A resume's admission on its own node still
pauses any idle sandbox, since its refusal moves the sandbox off. CI demand never pauses or evicts a running macOS VM: there the grant
gates only creates and resumes. On
macOS the `Commands` residency itself outlives the last command as the
session's ten-minute lease (see `Commands` below). Active residencies and
daemon worker/exec guards remain authoritative.

Account compute admission is independent of CI: `Tuist.Sandboxes.Concurrency`
charges creating, resuming and running rows against account vCPU/RAM limits.
Create and resume must reserve quota in the same transaction as their state
transition, under the account row lock. Never hold that lock across node or
Kubernetes calls. Ops can adjust the limits; public account changesets must not
cast them. Pauses release compute quota.

## Multiple replicas

Managed Amp Orbs use account-owned integrations and a workload-authenticated internal dispatch endpoint; standalone providers retain the account-admin endpoint. Both use the `AmpOrbs` context;
[`infra/amp-orbs/README.md`](../../../../infra/amp-orbs/README.md) specifies
the provider contract and rollout. Preserve their active residency while
bootstrap is detached, and exclude non-null `amp_orb_id` rows from inactivity
retention: Amp owns their pause/delete lifecycle.

Web replicas form an Erlang cluster, and nothing here assumes the
socket, the poller and the caller share a replica:

- A node's socket lands on one replica and tracks itself in
  `NodePresence`; `connected_nodes/0`, `Capacity.ready_nodes/1` and
  `Nodes.call/4` read presence, so `Router.dispatch` and
  `PauseSandboxWorker` work from any replica. A node with two presences
  (a reconnect racing its old socket) counts by the newest
  `connected_at`; the new socket's `hello` broadcasts
  `:sandbox_node_superseded` (`{:sandbox_node_superseded, control_uid}`
  from a macOS host) on the node topic and the old socket untracks and
  closes. A macOS control Pod handover connects a new `control_uid` while
  the old connection still runs commands, and the host answers them on
  it, so that old socket closes only once they are answered (at most 11
  minutes). A reconnect with the same `control_uid` followed a drop and
  fails its pending commands at once.
- A draining replica (`Tuist.Draining`) moves its Linux nodes before it
  stops, so a deploy no longer cancels their archives and pauses: a socket
  whose node's `hello` set `handover` checks every second and, once
  draining, pushes `reconnect`, and the connect endpoint answers 503. When
  the new socket supersedes it, the old one broadcasts its pending
  commands (`Nodes.hand_over/2`); the node's current socket adopts them,
  answering at once any whose results it already held (a result for an
  unknown id waits 30 s on a socket that takes handovers), and the old
  socket sends each remaining caller `{:sandbox_rehomed, ref, pid}`, so
  `Nodes.call/4` monitors the new socket, and closes. A node that has not
  reconnected 25 s after `reconnect` loses its commands as before
  (`node_disconnected`), and so does a node whose new connection reaches a
  replica that predates handover. Stream frames that reach the new socket
  before it adopts their command are dropped.
- `GET .../commands/:id/logs` reads the command's output again from its
  offsets while the node reconnects (up to 20 s) instead of ending the
  stream with `node_disconnected`: host agent rollouts drop every Mac's
  connection for about 2 s.
- A Linux pause whose socket drops (`node_disconnected`: a deploy rolls the
  server, then upgrades sandboxd in place, which hands over only after its
  pauses finish) waits up to 120 s for another connection and sends the
  pause again. sandboxd answers once the first pause is done, naming the
  sandbox paused, and the server records that pause instead of leaving the
  row `running` on a paused VM. A drain hands the pause over instead (see
  above) when the replica running the pause is not the one stopping.
- Commands travel over `Tuist.PubSub`: the socket subscribes to
  `"sandbox_node:<name>"` on `hello`, `Nodes.call/4` broadcasts
  `{:sandbox_command, ref, op, args, from}` there and the socket answers
  `from` directly. A socket forwards a command only while presence names
  it as the node's current socket, so a command broadcast in the moment
  between a reconnect and the old socket's exit runs once. The caller monitors the socket pid from the presence
  meta, so a socket dying mid-call yields `{:error, :node_disconnected}`
  wherever the caller runs.
- A replica that has just started takes traffic a few seconds before
  it has joined the cluster and received the node presences, and a node
  that has just reconnected is invisible while it does. `Nodes.call/4`,
  placement and resume admission therefore wait up to 10 s
  (`Nodes.presence_wait_ms/0`) for a node to become visible before
  answering `:not_connected` or `:no_node`; the poller's admission check
  does not wait. `NodePresence` heartbeats every 3 s when idle (the
  tracker default is 15 s) so a new replica discovers its peers well
  inside that wait.
- Each environment has one poller in the cluster, held under a
  `:global` name. Every replica's `Manager` asks its dynamic supervisor
  to start every enabled environment's poller each reconcile;
  `already_started` means another replica has it, and the reconcile of
  a surviving replica restarts the pollers of one that died. Pollers of
  removed or disabled environments are stopped by pid wherever they
  run.

## Invariants

- The sandbox row exists before the node hears its id, so a node report
  that races a create never looks like an orphan. Ids a node reports
  that the database does not know are deleted from the node.
- Lifecycle transitions of one sandbox (resume, pause, the resume plus
  residency of a new turn, delete) run under its cluster-wide `:global`
  lock (`Sandboxes.with_sandbox_lock/3`) against a freshly read row. A
  reclaim runs under the lock of the sandbox it makes room for, so it
  only takes other sandboxes' locks with `wait: false` and skips busy
  ones; nothing waits on two locks. The node's socket process never
  takes a lock (node commands issued under one are answered through
  it), so changes it makes (`worker_exited`, `sandbox_died`, reports)
  are single SQL updates guarded by the state they were read in.
- `residency_epoch` increments on every residency start and end, in
  SQL; it is what makes a scheduled pause safe to leave enqueued.
- A row left `creating` or `resuming` by a caller that died (a web pod
  stopped mid-operation) is settled by the node's next report once it
  has been stuck for 150 s: a `resuming` row takes the state the node
  reports, a `creating` row the node does not list becomes `error`. A
  node reporting a sandbox in `error` errors the row with its reason,
  except a warm restore still loading lazy disks
  (`Archives.loading_disks?/1`, until `memory_loaded`), which reverts to
  `archived`, even from `error`, as do the other paths that would error
  it. sandboxd errors such a jail when it restarts, and a placed `error`
  row is never restored, so it would strand its Orb. A revert records
  `failed` for a row that had started running and drops its
  `loading_since`. An error report from a node the row is not on is a
  stale copy: only that node's jail is deleted, never the row changed.
- A macOS create whose host connection dropped (`:node_disconnected`,
  `:not_connected`, as every server rollout causes) is not failed: the host
  keeps creating and holds the sandbox's execution reservation, so
  `macos_create_call/4` waits up to 20 s for the host to reconnect and
  sends the same create again, up to three times. It waits for a connection
  other than the one the create went out on (`Nodes.await_reconnect/3`):
  the dropped socket's presence outlives it, and on 2026-12-02 three creates
  spent all their resends on it within 3 ms, 2 s before their host was back. The host runs creates one
  at a time and answers one it already ran with the same arguments as done.
  On 2026-11-30, 3 of the 9 macOS create failures since 11-26 were rollout
  disconnects.
- A Linux archive restore whose node connection dropped is not failed
  either: sandboxd keeps restoring (create runs detached from the socket)
  until `expires_at_unix`, but refuses a second create under an id it holds.
  So `restore_call/5` waits for the node to reconnect and polls its `status`
  until the restore leaves `creating`, up to the restore's own deadline;
  only a node that does not hold the sandbox (the command never reached it,
  or the restore failed there) gets the same create once more. It never
  restores elsewhere meanwhile: two copies race for the archive, which lost
  both in production on 2026-11-26 (`reconcile_reported/3`). A followed
  restore keeps its archive until `memory_loaded` (or two hours), as a
  report that adopts one does, since the answer saying whether memory was
  pending was lost.
- A failed macOS create holds nothing. It never ran (`last_active_at` is
  nil), so `boot/5` deletes it from its host at once and the row keeps
  `error` and its `error_message` with no node, `node_uid` or `resident`:
  the form a create refused for room has, which Amp Orbs, Claude Code
  sessions, Managed Agents sessions (`Router.find_or_create_sandbox/3`,
  `MacosCapacity.admission/2`) replace with a fresh create, while a placed
  errored Mac still answers `:sandbox_recovery_required`. A host that
  cannot delete it then does when it next reports it in `error`. A report
  that no longer lists an errored macOS row clears its `resident` (only an
  error report did, and a host lists none for a VM it deleted, so the row
  held CPU, memory and a slot for the 14-day retention) and releases a
  failed create's node. In production (2026-11-21) such rows, resident
  ones and ones on the disk budget of hosts that still listed them,
  refused every macOS create on a whole rack. We kept
  the row rather than deleting it: it is the failure's record, the API,
  the dashboard and `Tuist.Runners.MacosSandboxWarmPools` (refused and
  failed creates are demand) read it, and the retention removes it like
  any errored row, counting from the failure. Every `failed` event keeps
  the error, node and template (`Events.record/3`), so the failure
  outlives the row when a retry, a delete or the retention removes it.
- A create whose caller dies before a node takes it (a deploy, a page left
  while it waited for room) names no node, so no report settles it. Every
  minute `ExpireSandboxesWorker` (`Sandboxes.fail_abandoned_creates/0`)
  errors those untouched for 10 minutes. A live create names the node working
  on it, or touches its row at every attempt (`release_node/1`); keep both.
- A node that left the cluster never reports again. Every minute
  `ReleaseRemovedNodesWorker` (`Sandboxes.release_removed_nodes/0`) errors
  the Linux agent rows of a node that is not connected and whose Kubernetes
  Node answers 404, with `node_name` nil, so spawns and routers start them
  afresh; an interrupted restore reverts to `archived`. Any other answer
  leaves them alone. macOS rows are left to recovery: tart hosts are virtual
  Nodes that can deregister and return with their VMs.
- A node whose Kubernetes Node exists but whose daemon is away (a taint the
  DaemonSet does not tolerate, an evicted Pod) is never released: its
  daemon comes back with its jails, and a paused row's only copy is there.
  `Sandboxes.stranded_sandboxes/0` counts those rows, which every web pod
  up for two minutes (a new pod has no presences yet and counted every
  sandbox on each rollout) publishes as `tuist_sandboxes_stranded` for the "Linux sandboxes stranded
  on a node without its daemon" alert (Marek's decision, 2026-12-12:
  alert, don't release). On 2026-12-11 five Orbs sat on `…-xnmp9` for about
  two hours and came back once its disk-guard taint lifted.
- Errored Linux agent rows on a node CI reclaims (a cordon before a box is
  replaced, the encryption rollout's maintenance) are deleted, jail and row,
  once errored for 30 minutes (`Archives.delete_errored_on_node/1`, from
  `Capacity.reconcile_allocation/1` while the node's daemon is connected):
  they cannot be archived and the box loses them anyway. One with an archive,
  one that errored while paused (`paused_at` set: its pause snapshot may be
  the only copy, and a cordon can be a repair that keeps the disk), and macOS
  rows are kept for a person.
- `environment_key` is `Tuist.Vault.Binary` encrypted and never
  serialized by the API. It travels only inside `start_worker` args.
- `anthropic_api_key` is `Tuist.Vault.Binary` encrypted, never
  serialized by the API (`has_api_key` is), and only ever used
  server-side by `ControlPlane`. Federated access tokens live only in the
  node's in-memory cache and are never persisted or serialized. Installation tokens used for private
  clones live only in the clone command's environment; git output is
  redacted before it is logged.
- Exec output is capped at 1 MiB per stream as frames arrive (the node
  stops streaming past 2 MiB) and returned with invalid UTF-8 replaced;
  `stdout_truncated` and `stderr_truncated` say a stream was cut.
  An exec's command is one `bash -lc` argument, which Linux caps at 128 KiB
  (`E2BIG`, answered as 502 `node_rejected`).
- `Tuist.Sandboxes.Files` (`PUT`/`GET /:sandbox_id/files?path=`) writes and
  reads one file without those limits: the bytes go through a `Uploads`
  object and one exec of a fixed script (path and URL only in its
  environment) moves them with the guest's `curl`, the same on both
  platforms, so neither node daemon has a file op. Writes take a raw
  `application/octet-stream` body of at most 50 MiB (the ingress's
  `proxy-body-size`, refused with a `Content-Encoding`, since the bytes are
  written as they arrive) and create parent directories. A write renames the
  downloaded file over the target, keeping an existing file's owner and mode
  (GNU `stat -c` first; BSD `stat -f` succeeds on Linux with another
  meaning), so a failed write leaves it as it was; symbolic links,
  non-regular files, files with other hard links and files whose owner the
  exec's user cannot keep are rewritten in place instead. A path starting
  with `-` is prefixed with `./`. Reads stream the object back
  with `x-tuist-file-size`, the size the guest printed (validated). The
  object is deleted when the request ends and its URLs expire after 11
  minutes (the exec's limit plus one), so a guest that keeps one cannot put
  an object back later; the server's copy of a written body is deleted as
  soon as it is in storage, not after the exec. `curl -g` keeps `[]{}` in
  paths literal, and reads send `x-ms-blob-type` for Azure. Tests run the
  scripts with the local bash and curl (`files_test.exs`). Script exits map to
  `file_not_found`, `not_a_file` and `file_transfer_failed` (422 with the
  guest's stderr, not 502, whose body Cloudflare replaces); storage that does
  not take a written body is `file_transfer_failed` too.
- `Tuist.Sandboxes.Commands` (`/:sandbox_id/commands`) runs commands that
  outlive a request: one exec launches the command detached under
  `setsid`, outside the node's exec process-group fence, with its output,
  stdin, pid and exit code in `$HOME/.cache/tuist/commands/<id>` in the
  guest. A `sandbox_commands` row records each command (never its env).
  All commands share the residency `commands` (`begin_shared_residency/2`,
  plus a macOS host hold of the same name), so a sandbox runs several at
  once but an agent turn refuses them with `:busy`. `release_if_idle/2`
  ends it under the sandbox row lock once no row is `running`; `start/2`
  inserts its row before holding, which closes the race with a release.
  On macOS it is kept instead as the session's lease: joining it needs no
  grant, the host hold gets `hold_ms` (lease plus two minutes) as a
  backstop, and `EndLeaseWorker` ends it once `last_active_at` is ten
  minutes old. `Query` create and resume take it too (`keep/1`). A Mac's
  release after a command ends runs after the reply, under the
  `Tuist.Sandboxes.Tasks` supervisor, since it only renews that lease. A refused
  start (`:no_capacity`, `{:host_busy, _}`) is retried inside the request
  every second for 25 s, so a command starts within a second of its host
  freeing; a replaced Mac and an archived image a Mac is pulling or has no
  room for (10 minutes or more) answer at once.
  Every command gets `STRUO_PROGRESS` (unless its env sets one) naming
  `struo-progress.jsonl` in that directory, and `read/3` returns the file's last
  line as `progress`, so callers can show a Struo build's progress without an
  extra exec; the guest writes it, so validate it before use. Legacy clients get
  `ONCE_PROGRESS` pointing at the same default file; reads also accept the old
  `once-progress.jsonl` for commands started before the rename.
  A caller that already holds a residency passes it as `:residency`: the command joins it
  instead of `commands`, and `release_if_idle/2` leaves it to its holder.
  `pause_idle/2` skips a sandbox with running commands.
  A command the API starts (`:started_by`, the caller) in a member sandbox
  gets `Sandboxes.tuist_env/2` and, as `TUIST_OIDC_TOKEN`, an identity token
  from `CommandCredentials`, minted at each launch: signed with the token
  secret under its own salt (not a JWT any API accepts), bound to the
  command, its sandbox and account, expiring at the command's deadline, and
  exchanged by `Tuist.OIDC`/`OIDCController` only while that command's row is
  `running` in a member sandbox of a flagged account. Its grant is computed at
  mint and never exceeds the starter's own access (when they may write the
  account cache, `ci`, or only the preset scopes their role covers; for an
  account token, those it holds and its projects; cache read when they may only read; no token otherwise), and
  never includes `account:sandboxes:write`. The caller's `env` overrides
  these variables. Keep it out of rows, logs and responses; nothing is cached,
  so any replica verifies it. `CommandWatchWorker`
  kills each command at its deadline (checking every 15 s) and records
  commands no client reads. A command started with its own `timeout_ms` is
  also killed in the guest, by a watchdog the start script launches in a
  session of its own that runs the same kill script at the deadline; without
  one, its deadline follows `extend/2`, which a guest watchdog would not.
  The start script launches both through `launch.pl`, which returns only
  once the child has called setsid and exec'd: a macOS guest kills the exec's
  process group as the exec returns. Don't wait on guest files with timed
  sleeps on that path; a macOS guest's `sleep 0.05` takes up to 200 ms.
  The kill script leaves `killing` first, so readers beside it see the
  command running, not `lost`, until it is marked.
  The logs endpoint streams ND-JSON by looping `read/3` with 25 s waits,
  under proxy idle timeouts. Starting a command and writing stdin are
  idempotent only when the client sends a start `id` and stdin `offset`:
  a proxy 502 can hide an answer whose effect already happened, so clients
  replay these requests only with them. Never end the residency with
  `end_residency/1`; use `end_residency/2`, which leaves a newer one alone.
- `anthropic_agent_id` is only cached for the environment's own
  `agent_model`; `AgentEnvironment.update_changeset/2` clears it when
  the model or the system prompt changes.
- `Nodes.call/4` must never run on the socket process itself (it waits
  on a message that process has to deliver); report handling spawns
  orphan deletes via `Tuist.Tasks.run_async/1`.

## Web layer

- `TuistWeb.SandboxNodesController` (`GET /api/internal/sandboxes/nodes/connect`):
  TokenReview with the `tuist-sandboxes` audience, namespace check,
  `X-Tuist-Node-Name` that must equal the node the token's pod is bound
  to, WebSocket upgrade to `TuistWeb.SandboxNodeWebSock` with a 120 s
  idle timeout (nodes report every 30 s).
- `TuistWeb.Internal.SandboxNodeKeysController`
  (`POST /_internal/sandboxes/node-key`, `Tuist.Sandboxes.NodeKeys`): releases
  a Linux node's key for its encrypted `/data/sandboxes` (chart
  `sandboxes.encryptedData`) to the sandboxd ServiceAccount
  (`TUIST_SANDBOXD_SERVICE_ACCOUNT_USERNAME`; unset refuses), the node taken
  from the pod-bound token only. Kura's transport and root keys seal and wrap
  it. One key per node, not per account: one filesystem holds every
  account's sandboxes there.
- `SandboxAllocationsController.drain`
  (`GET /api/internal/sandboxes/nodes/:node_name/encryption-drain`, controller
  token): the encryption rollout's drain check. Unlike `node_drain`, errored
  rows, disk snapshots and copies on the node, and anything the node still
  reports block it, because the next step erases the node's disk; a node
  copy that an archive or another node also holds is dropped one per call.
- `TuistWeb.Plugs.RequireSandboxesPlug` gates both account APIs on
  `FeatureFlags.sandboxes_enabled?/1` (on canary and production, any of
  `:sandboxes`, `:linux_sandboxes` or `:macos_sandboxes`), except the cloud
  simulator endpoints, which `FeatureFlags.simulators_available?/1` opens
  (`:cloud_simulators` or a sandboxes flag) as it opens their MCP tools, the
  device tools on a simulator's Mac and its live view through the gateway
  (`Ports`); creating one still needs `:cloud_simulators`. The poller
  manager only runs pollers for flagged accounts. Platforms open separately:
  `Sandboxes.create_sandbox/3` refuses a platform the account lacks
  (`FeatureFlags.sandbox_platform_enabled?/2`: `:sandboxes` covers both, the
  others one each) with `platform_not_enabled` (403) before admission, and
  Amp gets a final 403 for that Orb type. Turning a platform flag's boolean
  gate on opens that platform to every account. Accounts get the shapes in
  `Sandbox.shapes/0` and workspaces up to 100 GB.
- `TuistWeb.API.SandboxesController`: API under
  `/api/accounts/:account_handle/sandboxes` (agent environments,
  including `PATCH agent-environments/:id` for the API key, the federation
  ids, model and system prompt; agent environments are serialized with
  `federation_issuer_url` and `federation_subject`; sandboxes, exec,
  commands, pause/resume/delete). Members and account tokens with
  `account:sandboxes:write` (`:sandboxes_write`) reach every sandbox action
  (list, show, analytics, create, exec, commands, uploads, files, pause,
  resume, archive, delete) on every plain sandbox in the account
  (`Sandboxes.member_sandbox?/1`), and manage (show, pause, resume, extend,
  archive, delete) the ones that serve an agent environment, an Amp Orb, a
  provider environment or remote execution. Reaching inside those (exec,
  commands, uploads, files, changing its egress policy or reading its egress
  log) stays admin-only (`require_guest_access/2`): their guest
  holds someone's checkout and the integration's credentials, such as a
  Claude Code session's work order, which `exec` (root in the guest) reads,
  and a Claude Code session or an Orb exchanges its own token for
  `account:sandboxes:write`, so a prompt-injected session would otherwise
  read everyone else's. An account token is never an administrator. Agent
  environments, which hold Anthropic credentials, and Orb dispatch stay
  admin-only. Inside a plain sandbox, commands share one guest user, home and
  `bash -l`, so a session one caller's command stored (`tuist auth token`)
  or code one planted (`~/.bash_profile`, a repository's `boot`) reaches
  every later caller. `Query.run(:create)` therefore stores the sandbox's
  `guest_grant`, what its creator's commands, or a repository Mac's boot,
  get (`CommandCredentials.creator_grant/2`); every command's credential is
  capped at it, and only administrators and callers whose own cache access
  covers it reach inside (`CommandCredentials.guest_access?/2`, 403
  `forbidden` otherwise), through the API and the MCP tools alike. Cloud
  simulators' Macs and emulators' hosts are exempt, as from creator-only
  access: the account shares them, they run only fixed scripts and no
  command there gets a credential, so a grant fixed by their first caller
  would only lock narrower tokens (the simulators probe's) out of their own
  simulators. Every MCP tool judges
  the caller as the API does (the user, or the account token), and so does the
  gateway on every use of a token the port and view tools issued
  (`Ports.authorize/2`). The device tools are no exception though their
  scripts are fixed: `open_sandbox_url` with a `file://` URL makes a simulator
  offer to save any file of its Mac's, such as the session a repository Mac's
  boot stored, and a screenshot then shows it (reproduced 2026-12-23). A
  sandbox without one (created before the column) counts as holding the CI
  preset on every project, which a repository Mac's boot stored there:
  letting its first caller set it handed a project-limited token that
  session (daily security pass, 2026-12-04). Every guest action (exec, command starts, reads, logs, stdin,
  cancels, uploads, files, ports) logs its caller (never the command or its
  input), which no row stores.
- Dashboard: `TuistWeb.SandboxesLive` (`/:account_handle/sandboxes`),
  `SandboxInstancesLive` (`/sandboxes/instances`) and `SandboxLive`
  (`/sandboxes/:sandbox_id`) raise `NotFoundError` unless the flag is on and
  `:sandboxes_read` allows the user; the sidebar entry uses the same gate.
  Pause, resume, archive and delete require `:sandboxes_update` (members), are
  rechecked per event and run in `start_async`, since node commands block.
  Pause goes through `pause_idle/2`, so it never interrupts an agent turn,
  and Amp Orbs are not resumed or restored from the dashboard (Amp does it).
  Archive (`Sandboxes.archive/1`) only queues `ArchiveSandboxesWorker` for
  one paused sandbox of any source,
  because the upload outlives a page. The app layout renders no flashes, so
  these pages render theirs with `SandboxesLive.flash_alerts/1`.
  The overview charts come from `Analytics` over ClickHouse
  `sandbox_events`, which `Events` writes on every state change: through
  `update_sandbox/3`, and explicitly where a state is written another way
  (create, delete, `mark_error`, `Archives`). A new state write must record
  its event too, or sessions and concurrency drift. `boot/2` times each
  boot (create or restore) and tags its `started` event with what it booted
  from. Before every Amp pause, `AmpOrbs` reads the birth and modification
  times of Amp's `setup.log` in the guest (`Sandboxes.exec_running/3`, which
  neither resumes nor counts as activity) and records a `setup` event dated
  when setup finished; a log older than the row came with a disk snapshot
  and is ignored, and so is an empty one, which Amp writes for a checkout
  without `.agents/setup`. The Setup and Time to start widgets chart those
  durations. The Usage page prices each platform like its runners
  (`Sandboxes.Pricing`, over `Analytics.billable_usage/3`, which splits
  sessions by the `platform` each event records; rows from before it are
  told apart by shape): a Mac per running minute at the macOS runner rate,
  whatever its shape (a host runs two VMs, so a smaller Mac takes the same
  share), a Linux sandbox per vCPU-hour and per GiB-hour of memory, disk
  included. Sandboxes have no Stripe meter of their own: their usage rides
  the runner meters as compute units (`Pricing.metered_units/3`, added in
  `RemoteExecution.Usage.metered_units_by_platform/3`), a Mac's milliseconds
  as macOS units and a Linux sandbox's value as Linux baseline milliseconds
  (a vCPU-ms is a third of one, a GiB-ms a twenty-fourth). So they share the
  runners' free minutes as one pool, their trials and prepaid credit, and
  `Allowance.exhausted?/1` counts them: `create_sandbox/3` refuses an
  account without a paid plan that spent the pool (`allowance_exhausted`,
  403), and so does every resume a use of the sandbox causes
  (`running_or_resume/1`). The minute sweep cancels active commands and
  pauses spent agent sandboxes with their files intact. For hosted Amp
  Orbs, the signed creator ID gets the monthly free allowance on one
  account (`AmpFreeAllowances`). Enforce the one-hour verification deadline from Orb creation, even across resumes or if capture never runs.
  `FreeCompute.state/3` is the one decision
  every refusal and the sweep read; its moduledoc lists the states. Runners and remote execution spend the pool first
  (`Allowance.sandbox_charges/3`). Usage before
  `TUIST_SANDBOXES_BILLING_STARTS_AT` (Helm `sandboxes.billingStartsAt`),
  and all of it while that is unset, is early access: never reported,
  spends no free minutes, and refuses no create. Simulators and emulators
  stay early access until `TUIST_SIMULATORS_BILLING_STARTS_AT` as well (see
  Simulators below). Setting it is what turns
  billing on; the nightly meter sync reports the previous UTC day, so set
  it no earlier than the deploy.
- `TuistWeb.API.AgentSessionsController`: account-admin API under
  `/api/accounts/:account_handle/sandboxes/agent-sessions` (create,
  list, show with live status and usage, `messages`,
  `events?after=<cursor>`, `archive`).
- `Sandboxes.Query` is the public boundary the sandbox API
  (`TuistWeb.API.SandboxesController`: list, show, analytics, pause,
  resume, archive, delete), the MCP sandbox tools and `tuist sandbox` share,
  with contracts in `Sandboxes.Schemas`; keep both exported from `Tuist`.
  It account-scopes every lookup, serializes the dashboard status, and maps
  errors to one HTTP status, a stable `code` and a message (`Query.error/1`);
  the API sends `{message, code}` and MCP tools lead their error text with
  `code: <code>`. Codes are a contract: never change one's meaning, add new
  ones to `Query.error_codes/0`. The API sends every 503 with a
  `retry-after` (300 s) longer than the CLI's retry budget: the server has
  already waited for the node, so replays only repeat the wait. An account
  whose creates were refused (`fleet_busy`, `no_node`, a limit) 10 times in
  the current minute gets `rate_limited`, with its own `retry-after`, before
  admission; creates that succeed are bounded by the account's limits, not a
  rate, so a burst of 100 on a fleet with room goes through (Marek,
  2026-12). A create, when every host refuses it for room, places the same
  row again every 2 s for 25 s (`create_sandbox/3`'s `capacity_wait_ms:`)
  before it answers `fleet_busy`, which tells agents not to loop, and
  deletes the refused row (`discard_refused:`): the caller has no id for
  it, and `create --wait-timeout` left one per attempt. The account's
  limits are a separate 429 (`account_limit`); API creates and resumes at a
  limit are admitted again every 2 s (`Concurrency.retry_at_limit/2`) before
  answering it, with the 503's `retry-after`: without one the CLI's
  `RetryMiddleware` replayed a refused create four times, about two
  minutes of waits. An API create or resume with `wait_for_capacity: false`
  skips both waits and answers `fleet_busy` or `account_limit` at once, for
  callers that fall back elsewhere (ComputeSDK's router); MCP tools don't
  offer it, since agents loop on refusals. A create's two waits share one 25 s deadline, holding
  nothing while it waits for the limit. A create refused
  for room records no `created` or `failed` event (its row stays `error`,
  which callers replace and the warm-pool signals count as demand). A
  failed archive restore goes back to `archived`, which is no transition,
  so it records its own `failed` event with the host and error, unless
  every host refused it for room (`:no_capacity`, `archived_image_room`). We
  considered accepting such a create as `queued` and placing it later: it
  needs a new state every node report, quota and retention path handles,
  while the wait reuses the commands path's own wait and fits a Mac boot
  inside MCP clients' 60 s tool timeout.
  Every caller
  requires an account administrator and the sandboxes flag, read-only
  calls included, because sandboxes run arbitrary commands. MCP does not
  expose the synchronous `exec`; its command tools (`start_sandbox_command`,
  `read_sandbox_command`, `list_sandbox_commands`, `cancel_sandbox_command`,
  and `run_sandbox_command`, which starts, waits at most 40 s from the call's start, cancels a
  command still running and returns the last 64 KiB of each stream) wrap
  `Commands` through `Query`, with the API's guest-access check and
  logging (`SandboxTools`' `@guest_actions`), the caller as `:started_by`, and
  stay out of WebMCP. Its device tools (`Tuist.Sandboxes.Devices`) run fixed
  scripts through `exec` with user values only in environment variables; keep
  it that way. Script exit codes 3–9 map to `devices_unsupported`,
  `device_not_booted`, `device_not_found`, `app_not_found`,
  `input_unavailable` (an image without AXe), `element_not_found` and
  `device_not_deletable`. Input
  and the accessibility tree go through AXe, which the runner image pins at
  `/opt/axe/axe` (GPL-3.0-only: call it as a process, never link its code)
  and which needs a UDID, so those scripts resolve the device among the booted
  ones first; typed text reaches AXe through stdin. iOS input and
  `describe-ui` run as one batch of ops (`Devices.batch/3`, `devices/batch.py`:
  `find`, `tap`, `fill`, `settle`, `describeUI` and the plain inputs), the
  request shape of the resident helper per simulator, so that helper or an
  engine replacing AXe can take batches over while
  `Tuist.Sandboxes.DeviceActions` keeps what agents see: the tree reduced to
  `screen` (`affordances` with the exact input for each, `disabled`, `text`),
  and `then_describe`, which settles before reading so an agent needs no
  sleep. A tap or fill by label or id waits up to `wait_seconds` (5 s) for one
  enabled match and taps its center (a fill by `x`/`y` matches the text field
  there, since `screen` offers fields without a label or id by point), not AXe's own label tap, which refused
  visible elements as not hittable and timed out on identifiers inside remote
  views (a system sheet appears twice in AXe's tree, so `find` dedupes by type,
  label, id and frame). It refuses `element_ambiguous` and `element_disabled`
  (409) with the matches listed, once the screen holds still. AXe's tree has
  no notion of what is drawn over what, so `screen` and `find` treat a later
  sibling spanning the screen (a sheet, an alert, the keyboard) as covering
  the box around each of its surfaces' non-group elements, and leave out
  elements whose center it covers (`DeviceActions.overlay/2` and
  `batch.py`'s `overlay`, kept in step): before it, a tap by id on a sign-in
  sheet's Continue with the keyboard up landed on the keyboard and changed
  nothing. Such a layer covers only earlier siblings that span the screen
  too (`covers_for/3`): bars are drawn over the layers after them, and
  Safari's start page, listed after its toolbar, holds a hidden tab bar over
  it, which reported Back and the address field as covered (production,
  2026-12-17). A tap lands on the middle of an element's part on the screen.
  A TextArea holding a link is text that only shows, so it is no `fill`
  (Messages' editable field shares its "Group" role description, so that
  does not tell them apart). A tap whose only matches are covered waits,
  then answers `element_covered` (409). The keyboard's keys (under `UIKeyboardLayout*`)
  are never affordances; `screen.keyboard` says it is up. Settle compares
  tree reads (type, label, id, value, enabled and whole-point frames, since
  AXe's key order varies) until one 300 ms apart agree, for at most 5 s; the
  helper settles on the framebuffer instead. `create_device` clones a
  shut-down device the image warmed (about 4 s to boot against about 30 for a
  new one), never one it made itself, and `delete_device` removes only devices
  it made (listed in the guest's `~/.tuist/created-devices`, or any in a
  session's set). A `session` puts every device tool in that session's own
  CoreSimulator device set: it keeps agent sessions of one account apart and
  is not a boundary between accounts, which is the VM. We chose a device set
  over a macOS user per session: such a user's simulators booted in about 30 s
  every time, warm copies included (staging, 2026-12-03). Input on a session's
  devices needs an AXe with `--device-set` (after 2.2.0, so the runner image
  pins a staging build of AXe's main until a release has it); older answers
  `input_unavailable`. They are named
  for devices, not simulators: a Linux sandbox of the `android` template runs
  the Android scripts (adb, uiautomator, avdmanager) with the same exit codes
  and output shapes, the device ID being the adb serial, and any other Linux
  sandbox answers `devices_unsupported` before any exec. Never pause a
  sandbox with a running emulator: the guest panicked on restore (staging,
  2026-12-14), so the emulator runs as a sandbox command whose residency keeps
  it awake. An emulator records with its own recorder (`adb emu
  screenrecord`; Android's `screenrecord` crashed it under SwiftShader), and
  the stop converts the WebM to the same H.264 MP4 a Mac sends. An
  emulator's live view is emuview (`infra/sandbox-image/emuview`), which
  speaks simstream's protocol from the emulator's gRPC screen stream (the
  emulator script starts `-grpc` 3000 above its console port, token
  required), so the dashboard and `tuist simulator open` need nothing of
  their own; it has no rotate or shake. Android has
  no crash list; crashes are in its logcat. The
  screenshot is a scaled JPEG because synchronous exec caps stdout at 1 MiB.
- `Tuist.Sandboxes.Simulators` (cloud simulators, table `simulators`): an
  agent asks for a simulator (`create_simulator`, `POST .../simulators`) and
  gets a device in the device set named by the row's id on one of its
  account's Macs, which it drives with the device tools as `session`. Up to
  four of an account's simulators share an 8 vCPU / 24 GiB Mac, eight per
  rack host (measured 2026-12-17 with `@disabled_services` off: four
  rendering apps held without swapping, a fifth swapped); a create past
  that boots another. Never put two accounts'
  simulators on one Mac: simulators are processes of the VM's macOS, and the
  VM is the boundary. The Macs are ordinary `purpose: :agent` sandboxes so
  they keep counting against the account's macOS limit, marked
  `simulator_host` (set by the server, never cast from a caller), so their
  events carry source `simulator`. A simulator host is billed as its
  simulators, never its own time: $0.02 a minute each (0.4 macOS minutes
  for an iOS simulator, 25/3 Linux baseline minutes for an emulator), from
  the host's `simulator_started` event (a cold boot's ready, a warm claim)
  to its `simulator_stopped` (`remove/1`) or the host's own `deleted` or
  `failed`, which ends them all since a host's delete cascades to its
  simulator rows without their events (`Analytics.simulator_runs/3`). So
  nothing but the simulator tools and the device tools that drive or read a
  device it already has reaches inside
  it: the API's guest actions (`require_guest_access/2`), the ports API, the
  MCP command, port, view and snapshot tools, the MCP tools that create,
  boot or delete a device, and SSH refuse it
  (`:simulator_host`, code `forbidden`), or a simulator would buy a whole
  Mac, or more devices that no `simulators` row bills or reaps. The API and MCP also refuse to pause, resume, archive or extend it
  (`Query.not_simulator_host/1`): paused or archived, its simulators would
  bill while unusable; extended, they could outlive billing's 7-day
  lookback. When its day-long lifetime ends, `expire_sandboxes/0` pauses its
  iOS simulators, in use or not (`Simulators.pause_host/1`, which first marks
  the Mac `delete_requested_at` so nothing packs onto it), then deletes
  the Mac with its spare. A save that fails, or a restore still landing, keeps it,
  retried each minute for 15 minutes; then `settle_host/1` records any save
  that finished in storage as `paused`, and the Mac is deleted with what is
  left on it, as Android emulators always are. `settle/1` checks storage
  before the Mac, so a Mac lost after a finished save keeps the simulator, and
  `settle_host/1` also runs before the retried delete of a crashed Mac. A
  simulator whose only copy went with its Mac is deleted and its link is not
  found; do not add a state for it (Marek's decision, 2026-12-22). An
  open live view whose stream drops reloads the row and restores a paused
  simulator, saying its Mac's day ended; the page's Preview install wakes it
  first, as `Query` does. Billing skips their usage until
  `TUIST_SIMULATORS_BILLING_STARTS_AT` (Helm `sandboxes.simulatorsBillingStartsAt`,
  set in production from 2026-12-21), and the allowance refuses them only
  from then, on every `Simulators.create/3`: a simulator that packs onto the
  account's running Mac creates no sandbox, so the sandbox create's check
  never runs for it. The Usage page gives simulators their own card
  (`:cloud_simulators`) beside the Sandbox usage card:
  `Pricing.period_breakdown/2` keeps the meter rows whole for spend, prepaid
  credit and the MCP usage tool, and splits each meter's trial, free minutes
  and bill between its sandboxes and its simulators by billable value. The
  simulator card counts only from their billing start, so it has no early
  access line. The usage API, MCP `get_sandbox_usage` and `tuist sandbox
  usage` answer the same split: `macos` and `linux` are the sandbox card,
  `simulators` the simulator card, and the top-level totals both. A host
  slot is taken under an advisory lock per account (namespace 7304), never
  across the Mac's boot; the Mac goes with its last simulator, marked with
  `delete_requested_at` under the same lock so no create takes a slot on it
  meanwhile. Until then the Mac keeps running: `Sandboxes.pause_idle/2`
  skips it, so neither the idle pause nor CI's reclaim pauses it (paused,
  its slot went to CI and the next device action waited for room).
  Device actions naming a simulator's `session` record activity;
  `ReapSimulatorsWorker` (every minute) pauses iOS simulators idle 10
  minutes (deletes them without the account's `:simulator_pausing` flag,
  which gates every new pause but never a restore), deletes emulators idle
  10, creates stuck 5 and failed creates after 5.
  A paused iOS simulator (`pausing`, `paused`, `resuming`; Marek's decision,
  2026-12-22) is its device saved to the account's own storage
  (`simulator-saves/<account_id>/<id>.tar.zst`, URLs signed for its Macs
  only) and taken off its Mac, which goes with its last simulator: the row
  drops `sandbox_id` and records `simulator_stopped`, so it holds no Mac and
  bills nothing. Any action through `Query`, the API or MCP restores it
  (`wake/2`) on any Mac of the account under the same `id` and `device_id`;
  the copy is deleted only once the device runs. A restore meets what a
  create does: the flag, the allowance, `simulator_concurrency_limit`
  (checked as `resume/1` claims the row, under the account's create lock;
  `pausing` and `resuming` count, since they hold a slot, and `paused` does
  not), the fleet cap, and packing onto a Mac the account is still booting
  (`reserve/3`, then `await_host/2`). One refused for room places itself
  again for 2 minutes (`place_restore/3`): after a deploy the Macs took about
  45 s to reconnect, and four restores were refused meanwhile (production,
  2026-12-24; the reconnect is the suspected cause). Every restore records
  its outcome (`ready`, `failed`, `refused`) in ClickHouse
  `simulator_restores` (730 days), which the "Cloud simulator restores
  refused" alert reads. Never pause the Mac instead: its memory resumes only on the same
  host, where CI may have taken the slot, and a cold boot elsewhere left
  `ready` simulators whose device was not booted. The copy leaves out
  `MobileAsset` (3.7 of 4.8 GB; iOS downloads it again), which keeps it at
  320 to 500 MB. The restore's own work on a quiet Mac is about 25 s (unpack
  3, boot 11, AXe 11), plus the download, which varies most: a first restore
  in production took 116 s (2026-12-23), 1 s of it starting the Mac. So a
  caller that waited 45 s (`wake/2`) is told to repeat its call
  (`simulator_resuming`, which `tuist simulator open` does by itself). A
  caller that saw the restore under way and finds the simulator paused with
  an `error_code` gets that error, never a new restore. MCP device
  tools find a restored simulator by `session`, since `sandbox_id` still
  names the Mac it had. No spare boots on a Mac that is saving or restoring. Keychain items
  (`ThisDeviceOnly` too), app data, cookies and settings survived a restore
  on another Mac (tested in production, 2026-12-22); the app starts again,
  since the device boots. A failed save boots the device again and leaves
  it `ready`; a failed restore leaves it `paused` with its copy; `settle/1`
  recovers a pause whose task was lost after 15 minutes. A restore moves
  `updated_at` every 10 s under its own `restore_id`; one silent for 30 s,
  such as after a deploy stopped its server, is taken over by the next
  `reap/0` under a new `restore_id` on the same Mac if it still runs, for 15
  minutes at most before it is settled to `paused`. Only the owner of
  `restore_id` may end a restore. The Mac runs a restore script to its end
  without its server, so a second one waits for the first and answers its
  device; never let a restore remove a device without that wait. Take a paused or
  half-restored device off its Mac with `Devices.discard/3`, never `simctl
  delete`: CoreSimulator would not see it when it is unpacked there again. A paused
  simulator is kept until someone deletes it (Marek's decision, 2026-12-23),
  and deleting it or the account deletes its copy. Its iOS version may be
  gone from the Mac image by then: the restore answers `:saved_runtime_gone`
  and the paused row's `error_message` tells the page.
  Simulator states are a finite state machine, `Simulator.transitions/0`:
  `creating → ready | failed`, `ready → pausing`, `pausing → paused | ready`,
  `paused → resuming`, `resuming → ready | paused`; `failed` is final and
  deleting leaves any state but `creating`, `pausing` and `resuming`. Every
  state write goes through `Simulators.transition/4`, an `update_all` guarded
  by the expected from-state (`{:error, :stale}` when another move won), which
  raises on a move the table does not list. A simulator only changes Macs
  through `paused → resuming`, and comes up `ready` with `last_active_at`
  now, so it pauses again after another idle period or its Mac's expiry.
  The page's Pause button (`Simulators.pause/2`) pauses on demand. It tells
  every open page before the save, so a page stays on "Paused" until someone
  resumes it instead of taking the dropped stream for its Mac's expiry; a
  page that only reconnects stays paused too, and a page newly opened
  restores it, only for a viewer with `:sandboxes_write`, and logs them.
  A create inserts the row first and places and boots it in a
  `Tuist.Sandboxes.Tasks` task; `wait_seconds` (API, MCP) bounds the request's
  wait, after which the simulator is answered `creating` (no `sandbox_id` yet)
  and the caller lists simulators until it is `ready` or `failed` with
  `error_code`/`error_message`. Waiting for room and a host boot outlasted
  Cloudflare's 100 s (524) in production, so the caller saw a failure for a
  create that succeeded. Without `wait_seconds` the request waits as before.
  The warm pool (`refill_warm/0`) keeps default Android emulators (Helm
  `sandboxes.simulatorsAndroidWarm`) and Macs with a booted default iPhone
  (`sandboxes.simulatorsIosWarm`). Both are minimums: `SimulatorWarmFloor`
  learns from the last 14 days how many creates needed a host at once, up to
  8, and Macs stay within the Mac cap. An Android create claims a warm emulator
  first; an iOS create first takes room on the account's running Mac
  (`host_with_slot/2`), then a warm Mac, whose iPhone it claims or, for
  another device or runtime, boots its own beside (`boot_on_warm_mac/4`;
  the probe's creates skip that to test a cold boot), then boots one, so an account's
  simulators still pack four to a Mac. A warm device boots on a host no
  account owns (`Sandboxes.create_unowned_sandbox/1`): its simulator,
  sandbox and command rows have a null `account_id`, so no account can
  reach the VM, the only boundary between accounts, before the one that
  claims it, and it records no events or usage. The claim
  (`Sandboxes.adopt/4`) moves all three rows to the caller under its flag
  (a simulator host's is `:cloud_simulators`, not a sandbox platform flag),
  allowance and limits and records `created` and `started` (boot source
  `warm`), which start its billed session; any refusal boots cold. A
  claimed Mac is the account's from then on, takes its later simulators
  and never returns to the pool. Never give a warm row an account before a
  claim. A warm simulator is replaced after an hour, since an emulator's
  command ends six hours after boot.
  With an iOS pool, each simulator Mac also keeps its free slots filled
  with spare iPhones (`refill_spares/0`), four in all: a warm Mac boots
  three together once its first is up, and an account's Mac boots one a
  minute unless someone watched a live view on it within the last minute,
  since a boot next to one stalled the stream for up to 0.6 s (2026-12-22).
  Device actions alone do not hold the boot back. Four running
  an app of 1.8 GB each streamed at 92 fps or more without swapping
  (2026-12-23). An iOS create takes a spare first, then packs. A
  spare is a row without an account on a Mac that may have one, so it is
  not billed, listed or counted, does not keep the Mac, and makes way for
  the account's other simulators. Code that means "the pool" must check the
  Mac's account, not the simulator's.
  Simulator Macs, warm ones included, hold at most Helm
  `sandboxes.simulatorsMacCap` of the rack's macOS slots (8 of 76 in
  production, Marek's decision, 2026-12-21); a create that needs another
  Mac past it answers `fleet_busy`, and the pool stops refilling. The
  count runs under the advisory lock above (key 0) in the transaction that
  inserts the Mac (`before_insert:` of `Sandboxes.create_sandbox/3` and
  `create_unowned_sandbox/2`), so racing creates don't overshoot it.
  An account runs at most `accounts.simulator_concurrency_limit` iOS
  simulators at once (`creating` or `ready`), its own limit rather than the
  macOS vCPU one: 4 (one Mac) on the free plan and 8 on paid plans, raised
  by `Concurrency.raise_to_plan_defaults/2`, set in the ops account page,
  and grown for paid accounts by
  `ConcurrencySizing`'s `:simulators` platform (daily from
  `Analytics.daily_peaks/3`'s `simulators`, and by at most one Mac from
  the last 15 minutes' refusals, however many, since a client retrying in a
  loop leaves one per attempt; ceiling 16, half the fleet cap). Marek's
  decision for GA, which opens simulators to free-plan accounts,
  2026-12-22: free accounts get one Mac, paid ones more, growing like
  runner limits. Every create counts,
  packing onto a running Mac or claiming a warm one included, under the
  account's lock above in the transaction that inserts or claims the
  simulator; past it the create answers `simulator_limit` (429) at once
  without waiting, since only a delete frees one. Competitors also cap by
  device count per plan (Appetize, Limrun, AWS Device Farm), raised on
  request.
  Every create past input validation and the flag check records one outcome
  (`record_create/4`), since a failed row is reaped 5 minutes later and
  host `sandbox_events` time only the VM: a row in ClickHouse
  `simulator_creates` (730 days) and `[:tuist, :sandboxes, :simulators,
  :create]` telemetry, which PromEx exports as
  `tuist_sandboxes_simulators_creates_total{platform, boot_source, outcome,
  code}` and the ready-only histogram
  `tuist_sandboxes_simulators_create_duration_milliseconds`. `outcome` is
  `ready`, `failed` or `refused` (`fleet_busy`, `no_node`,
  `allowance_exhausted`, `account_limit`, `member_limit`, `simulator_limit`,
  `rate_limited`;
  `@refusal_codes`). `boot_source` is `warm` (a claim), `warm_mac`
  (another device booted on a claimed warm Mac), `spare` (a claim of
  the spare on the account's Mac), `packed` (a slot on
  the account's running host), `cold` (a new host, waits for room
  included), `refill` (a warm pool or spare boot, account 0) or empty (refused before
  placing, and creates `reap/0` finds stuck, recorded as `internal_error`
  `:create_lost`). `duration_ms` runs from the create call to ready or
  failure, also for one answered `creating`; `host_simulators` is how many
  ready simulators its host held then; `probe` marks a create of the
  simulators probe workflow, whose token resolves to `connection:
  :simulators_probe` (`API.OIDCController`). Time to ready has a target, per
  platform: 90% of creates ready within 10 s (p90 under 10 s), counting a
  failure or a `fleet_busy`/`no_node` refusal as a miss and leaving out the
  account's own refusals, refills and account 0, the probe, and the
  `tuist` account (3), whose testing it must not alert on. The
  dashboard's time-to-ready stats and all three alert rules (failures,
  `fleet_busy`, time to ready) read `simulator_creates`, since a
  PromEx counter series misses its first create on each pod, which at this
  volume is most creates. Web pods poll `packing/0` into
  `tuist_sandboxes_simulators_hosts` and `_ready{platform, pool}` for
  decision C (an iOS Mac breaks even at about 2.5 simulators). The Grafana
  dashboard `tuist-cloud-simulators` (`infra/grafana-dashboards`) and the
  rules in `infra/helm/k8s-monitoring/simulator-create-alert-rules.json`
  read them. Create success rate leaves out refills and the account's own
  refusals (allowance and limits): ready over the rest. The exact 7-day
  reading:

  ```sql
  SELECT platform, boot_source, count() AS creates,
         countIf(outcome = 'ready') / countIf(error_code NOT IN
           ('allowance_exhausted', 'account_limit', 'member_limit', 'simulator_limit', 'rate_limited')) AS success_rate,
         quantileExactIf(0.5)(duration_ms, outcome = 'ready') AS p50_ms,
         quantileExactIf(0.95)(duration_ms, outcome = 'ready') AS p95_ms
  FROM simulator_creates
  WHERE inserted_at > now() - INTERVAL 7 DAY AND boot_source != 'refill'
  GROUP BY ROLLUP(platform, boot_source)
  ```

  A create's telemetry fires in its task's process, not the caller's.
  A create that boots a new host takes its slot in the transaction that
  inserts the host (`after_insert:`), and checks for an open slot again
  first under the account's lock (`before_insert:`), so parallel creates of
  an account boot one Mac and pack onto it while it boots; a host counts as
  one more fleet Mac only once full. A create packed onto a booting host
  waits for it (up to 4 minutes, under the reaper's 5), and when its boot
  fails lets it go and places itself again. Before, a booting Mac held no
  simulator until its boot ended, so the account's other creates booted
  Macs of their own and, past the fleet cap, answered `fleet_busy` after
  25 s (load test, 2026-12-22: 3 of 4 parallel creates).
  A `creating` simulator cannot be deleted: its task would boot a host for a
  gone row.
  An Android emulator (`platform: :android`, default device `pixel_7`) is an
  AVD named by the row's id on its own 8 GiB Linux sandbox of the `android`
  template (2 guaranteed vCPUs, 16 GB workspace; one idle API 34 emulator held
  about 4 GiB, and the emulator refuses to start with under 12 GiB free). Three to a 16 GiB host needed
  4 guaranteed vCPUs on one node, which peak hours refused for minutes. Its
  host never holds the account's iOS simulators, and an install from a
  Preview takes its APK build. The `android` template boots the KVM guest
  kernel, so its guest has `/dev/kvm` on the shared runner hosts:
  `create_sandbox/3` boots it only for simulator hosts and refuses a plain
  create naming it (`:template_reserved`, `invalid_parameters`), and a resume
  or archive restore refuses such a row made before that check.
  What the app did comes back through simulator-only actions (`logs`,
  `crashes`, `crash`, `record_start`, `record_stop`): logs are always one
  app's process (the whole device logs about 70 MB/s), crash reports are the
  Mac's `.ips` files whose `coalitionName` names the device, and a recording
  runs as a sandbox command, capped at 5 minutes, which stop uploads into the
  account's storage and answers a download URL. simctl writes a frame only
  when the screen changes, so a still screen's MP4 played 0.067 s; the stop
  first re-encodes it with each frame held until the next and the last until
  the stop (`devices/hold_last_frame.swift`, compiled once per Mac), and the
  simulators probe fails a recording whose last frame starts too early.
  Recordings and device screenshots are kept as the simulator's artifacts
  (`SimulatorArtifacts`, table `simulator_artifacts`, objects under
  `simulator-artifacts/<account>/<simulator>/`): every stopped recording, and
  every screenshot taken through the simulator endpoint, the
  `get_sandbox_screenshot` tool naming a simulator's `session`
  (`Simulators.keep_screenshot/3`) or the page's Save screenshot. Keeping a
  screenshot never fails its capture. A row names its simulator without a
  foreign key and copies its device type, so the page's Artifacts tab, which
  plays and downloads them through hour-long signed URLs, still opens once the
  simulator is gone, with that tab alone. They are deleted 30 days after
  capture (`SimulatorArtifactsRetentionWorker`, daily) and with the account.
  Nothing bills their storage.
  Network capture (`network_requests`, `network_request`, `network_settings`,
  `network_clear`, `network_har`) has no proxy and no certificate: the create
  script sets `DYLD_INSERT_LIBRARIES` to `/opt/simstream/libTuistNetwork.dylib`
  (`infra/simstream/network`) in the new device's own launchd environment, so
  only its apps load it, and they append to
  `$HOME/.tuist/network/<session>/requests.jsonl`, which `delete` removes and a pause saves with the device. The
  library replays requests through `NSURLProtocol`, so it skips background
  sessions and delegates that answer auth challenges (pinning) rather than
  change what they see. Capture is on from boot, metadata only; the `full`
  file adds headers (Authorization and cookies hidden) and bodies, and
  `paused` stops it. One Python program in `@network_py` reads it: a list's
  cursor is the log's inode and offset, so a cleared log starts over. A device
  without the directory (an image without the library, or created before it)
  exits 16, `network_unavailable`; Android answers that before exec. The
  first read without a cursor that finds requests records
  `simulator_network_viewed`, the capture's activation event.
  The page reads and exports it only through `Simulators.page_network/4`,
  which checks `Ports.authorize/2` and the session policy on every read, as
  the API does: a capture holds the app's traffic, so `:sandboxes_read`, which
  viewers and operators' read grants have, is not enough, and an open page
  outlives its viewer's access. It logs who read (`Sandboxes.log_guest_action/4`).
  The simulated world and settings (`set_location`, `push`, `settings`,
  `status_bar`, `clipboard`, `set_clipboard`, `privacy`, `apps`) are thin
  `simctl` scripts, like the other verbs, so a per-simulator helper can take
  them over. Some `simctl` failures exit 0 and only print (`ui content_size`
  with a bad value prints "Invalid argument", a `location` timeout "An error
  was encountered"), so these run through `checked`, which fails on that
  output. `privacy grant` for an app that is not installed succeeds doing
  nothing, so it and `push` check the app first (`app_not_found`). `pinch` and
  `rotate` are AXe gestures `batch.py` sends, even on a simulator with a
  resident helper, which can't send them yet (`DeviceActions.input/3`); an
  image whose AXe predates them answers `input_unavailable`, and AXe's
  `rotate` fails when the app on screen does not take the orientation.
  A simulator's live view (`Simulators.view/2`) runs simstream
  (`infra/simstream`, at `/opt/simstream/simstream` on the Mac) as a sandbox
  command on a Mac port only that simulator uses (`view_port`, 3300–3399,
  taken under the account's create lock), exposed through the sandbox-ports
  gateway for members; the gateway admits no anonymous request to a view
  port, even one made public before simulator hosts refused exposures.
  simstream checks its own per-simulator token, derived from the simulator's
  ID and never rotated, besides the gateway's access token, and exits 5
  minutes after its last viewer. The gateway's checks of an open view count
  as activity (`touch_view/1`), and deleting the simulator unexposes the port.
  A Mac without simstream, or an Android host without emuview, answers
  `view_unavailable`. A view encodes at full
  resolution and 12 Mbit/s, and at half and 6 Mbit/s only while two other
  views on its Mac were active in the last 5 minutes, since six full-size
  streams saturate the Mac's encoder. Reopening a view that already serves
  skips the wait exec.
  Density at full packing (staging, 2026-12-22, rack host b01, iOS 27.3
  iPhone 18 Pro, measured from an orb through the staging ports gateway with
  `infra/simstream/tools/lat.mjs`'s method, 35–40 taps per run): tap to first
  changed frame was 75–80 ms p50 and 84–99 ms p90 on an idle Mac, and the
  same (76 / 89 ms) with three other simulators each streaming a full-screen
  canvas animation at 60 fps. Rendering alone loads a Mac lightly (load
  average about 7). Only CPU saturation hurts: with three simulators each
  pinning two cores in Web Workers (0.4% idle), taps took 138 ms p50, 248 ms
  p90 and 386 ms max, and the three streams fell from 60 to 38 fps. Two
  simulator VMs on one host, four simulators each, six animated streams split
  between them: every stream held 58–59 fps (6–9 Mbit/s each) and taps took
  80 and 94 ms p50 (99 and 109 ms p90), so the VMs do not starve each other's
  encoder at four simulators each. A Mac with four booted simulators sits at
  24 GB used with about 11 GB in the compressor and no swap. Four creates at
  once on one Mac hit a load average of 180–265 for about two minutes and took
  41–67 s to `ready`. That run predates packing onto a booting Mac: three
  of the four creates each tried to boot a Mac of their own and, with one
  rack slot free, answered `fleet_busy`.
  Android density is set by disk, not memory or CPU: an emulator host
  reserves about 48 GiB of a node's sandbox disk budget (16 GiB workspace,
  8 GiB memory image, the 24 GiB android rootfs and overhead), so a
  production 32 vCPU / 128 GiB runner node (`diskGiB: 280`) holds at most 5
  on an otherwise empty node, against 7 by its 64 GiB memory carve-out and 8
  by its 16-core CPU ceiling, and Orbs share all three. Staging's node
  (`diskGiB: 60`, a 48.3 GB budget) holds none, so every staging Android
  create answers `fleet_busy`. One production emulator (2026-12-22, Android
  14 `pixel_7` under `swiftshader_indirect`, 720x1600 stream, measured from an
  orb through the ports gateway) streamed about 54 changed frames per second
  (57 sent, 12 Mbit/s) through a loop of drawer swipes and Home presses, and
  sent nothing while idle. A tap on a home screen icon reached the first
  changed frame in 145 ms p50 and 164 ms p90; a swipe's first frame arrived
  124 ms p50 after touch-down. The adb-backed device tools, timed through the
  MCP server, took about 460 ms for a tap, 1.2 s for a screenshot and 2.4 s
  for the UI tree. The create claimed a warm emulator and answered `ready` in
  0.65 s; cold create to ready on a 4 vCPU / 8 GiB host was not measured.
  Device input and the accessibility tree of an iOS simulator go through its
  resident helper first: `simstream agent` on the simulator's `helper_port`
  (3400–3499), which the create script installs as a launch agent in the
  Mac's GUI session and the delete script removes. The helper runs only
  primitives (`describe_ui`, `settle`, and taps, swipes, keys and buttons at
  points); every rule about elements (finding by label or id, refusing
  ambiguous, disabled or covered ones, `screen`) stays in
  `DeviceActions`, which polls the helper's tree every 100 ms while it waits.
  A fill taps the field through the helper and replaces its text with
  `batch.py`'s `replace_text`, since selecting the old text takes Cmd+A,
  which the helper lacks.
  Never run it as a sandbox command: a running command keeps the Mac from
  pausing. `SimulatorHelper` keeps one WebSocket per simulator in the
  cluster (a `:global` name, so every replica's batches reach one session)
  through `Sandboxes.open_port` and closes it after 10 s idle, so the Mac
  still pauses between bursts; it is a disposable cache. An answer of
  `helper_unavailable` (no helper, an older image, text or buttons SimEngine
  can't send) before the input went out runs the action's script instead, so
  keep the scripts working; after it, the answer is `simulator_failed`, so an
  input never runs twice.
  The dashboard page `/:account/simulators/:id` (`TuistWeb.SimulatorLive`,
  the `SimulatorScreen` hook) plays the same stream in the browser, and the
  view API and MCP tool return it as `dashboard_url`, the link an agent gives
  a person. `Simulators.page_view/2` checks `Ports.authorize/2` and the
  session policy before simstream starts, then issues a page grant
  (`Ports.issue_page_grant/2`): a `PortSession` row for the viewer's sign-in
  session, without a challenge, for an hour. The page opens its WebSocket from
  the Tuist origin with the grant as `tuist_port_grant`, and the gateway takes
  that only from `APP_URL`'s origin and only for an upgrade, since its
  responses forbid framing and the ports domain's cookies don't reach a
  tuist.dev page. `validate/2` rechecks the session and access every 30
  seconds, so signing out or losing access ends the stream. The router's CSP
  allows `wss://*.<ports domain>` in `connect-src` for it.
  The page's Activity card is the simulator's timeline (`simulator_activities`,
  `Simulators.record_activity/3`, live over PubSub). Its details sit in a row
  under the title so the panel beside the device is the timeline alone, which
  the `SimulatorFeed` hook cuts at the device card's bottom, as it does the
  Network tab's requests; "Show more"
  reveals the rest and then loads 100 older entries at a time. The API controller and
  `SandboxTools.execute/3` record every simulator action after it runs, failures
  with their `code` included, through `Query.record_activity/6`, which also
  catches the device tools when their `session` is a simulator on that Mac; the
  CLI is told apart by `x-tuist-cli-version`; the dashboard's Create and
  Preview install call it with `:dashboard`. The page also logs each install
  with its user (`Sandboxes.log_guest_action/4`), since the timeline goes with
  the simulator, and a `?preview=` link installs at once only on the viewer's
  own simulator; on any other the page asks first. Reads are not recorded. A live
  view's touches and keys go to simstream without passing the server, so the
  `SimulatorScreen` hook reports their kind (`activity` events, one per tap,
  swipe or burst of typing) and the page records them. Never store typed or
  pasted text, clipboard contents or a URL's path and query.
  A macOS sandbox's whole screen streams the same way (`DesktopView`,
  `simstream display`, the sandbox page's Screen tab with the
  `DesktopScreen` hook, `open_sandbox_view`, `POST .../sandboxes/:id/view` and
  `tuist sandbox screen`), on guest port 3290 with a token derived from the
  sandbox's ID. It runs as a sandbox command, so a watched sandbox does not
  pause; simstream exits 5 minutes after its last viewer. The Screen tab
  starts it as it opens, like a runner job's VNC tab, so `dashboard_url`
  (`?tab=screen`) shows the screen at once; the other tabs are safe to
  leave open on a paused sandbox, since starting resumes it. Simulator hosts have none: their screen shows every
  simulator on them. Gated by `FeatureFlags.sandbox_desktop_view_enabled?/1`;
  an image without the mode answers `desktop_view_unavailable`.

## Related Context

- Third-party SDK adapters (Sandbox SDK, Sandbank, Vercel AI SDK, Deep
  Agents, smolagents) and the API gaps they work around:
  `server/docs/sandbox-integrations.md`; users read the guides in
  `priv/docs/en/guides/features/sandboxes/` (`ai-sdk.md`, `deepagents.md`,
  `smolagents.md`). A
  change to the public Sandboxes API updates those pages and the adapters it
  affects.
- Parent business logic: `server/lib/tuist/AGENTS.md`
- Node daemon and protocol: `infra/sandboxd/AGENTS.md`
- Data export requirements: `server/data-export.md`
