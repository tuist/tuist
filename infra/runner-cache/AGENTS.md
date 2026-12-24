# Shared runner cache lifecycle

Linux and macOS custom volumes share the durable Store journal, HTTPTransfer,
immutable object uploads, HEAD compare-and-swap, bounded checksummed archives,
and seven-day master eviction. The server owns scope, trust and clear epochs.

- Linux LocalImages uses ext4 and reflinks. Preserve syncfs/error verification,
  durable checking guards, CRI plus API writer fences and no-follow cleanup.
- APFSImages uses private APFS sparse images. While a VM runs, its branch image
  has one name, `cache.sparseimage` in its own virtio-fs share (`expose`), and
  `<image>.shared` records its device and inode; `Seal` links it back to its
  private name only after the VM stopped and the share still holds that inode
  (`claim`), else `ErrReplaced`. Never keep a second name while the VM runs: its
  sandboxed virtio-fs server opens files by inode, which macOS checks against
  the name last looked up, so any host lookup of a private name denies the
  guest's next open (`permission denied`). Find a running branch through
  `APFSBranchFile`/`APFSHasBranch`. Masters stay private.
  Require clean guest detach, API absence AND stopped Tart VM before verifying
  and publishing. Never attach a guest-written image on the host, mounted or not:
  `Verify` and `Grow` read and write it as a plain file (see "Guest images" in
  `tart-kubelet/AGENTS.md`). Validate lease-bound guest usage separately from admission.
- `Identity.Format` `asif` (set by the host, never a guest) is a macOS 27
  guest's volume: an ASIF image that keeps its private name and that
  `APFSImages.Disks` hot-plugs into the VM as a USB disk, because those guests
  lose writes to images on their share. Everything else is the same Store:
  journal, admission, eviction, publication and restores on other hosts. `Seal`
  also requires `Disks.Released` (the hypervisor detached the disk after the
  guest's clean detach; else `ErrUnreleased`) and verifies with `VerifyDisk`.
  The server keeps an `asif` lineage per volume beside the `sparse` one, so
  their masters never stand in for each other.
- Only accepted publication becomes a master. Failed upload retries and restart
  recovery retain the same journal identity. Clear conflicts discard the branch.
- The server answers `keep` only for a published version. On an `active` journal it
  means the seal failed after the server accepted the upload: the Store seals the
  journal and releases the branch on the next pass, without another upload.
- Default custom capacity is 20 decimal GB; the server may choose 1 to 100 GB
  per volume, up to the host maximum.
- Unknown measurements remain unknown; never report unavailable usage as zero.
- Run `go test -race ./...` here, the Linux agent/client suites, and macOS podagent
  suites. Real APFS and real ext4 tests complement mocked command tests.
- Do not move provider trust or publication decisions into workflow wrappers.

- Journal before creation; format only an unexposed temporary image and rename
  it durably before exposure. Retrying an existing branch never reformats it.
- Linux transport binds requests to source IP, node and UID. Its writer fence
  requires no ready CRI sandbox or non-exited container. Kubelet directory
  absence is only a cleanup fence: waiting for it before unmounting deadlocks
  on propagated SubPath mounts. Terminal phase and timeouts are not fences.
  Kubelet unmounts those SubPath mounts only on a backoff retry after the
  agent's unmount, so the loop device often outlives it by tens of seconds:
  `detach` then returns `ErrReleasePending`. A branch that passed its checks
  becomes `.detaching` (not poisoned) and is verified once the device is gone;
  a branch being deleted keeps `Slot.Discard` so later passes delete it instead
  of sealing it again. Neither fails maintenance.
- Publish synchronously after verification: compress, preflight, upload,
  fast-forward, then install the accepted master. Bound compressed and expanded
  downloads and verify checksums. Require reflinks without byte-copy fallback.
- Verification records the mounted branch's `.tuist-paths` spellings (read
  through `os.Root`, so a job's symlink cannot redirect it) in `<image>.paths`
  before unmounting, and the fast-forward sends them as `paths`. Omit the field
  when they are unknown: the server ranks sandbox cache grants by it and treats
  a missing field as unknown, not empty.
- Archives store only non-zero data extents (`SEEK_DATA`/`SEEK_HOLE`) in zstd so
  save and restore cost scales with data, not the logical image size. Restore
  must keep accepting legacy full-image gzip masters until they age out.
  `sparse` finds those extents and zero runs for sandboxd's `SBXARC1`
  archives too, so a change there also changes sandboxd's image (its tag
  follows `sparse/` and `go.mod`). Keep it free of other dependencies.
- Archive downloads, compression and both restoration formats flush every 16 MiB
  written, in addition to their final sync. Dirty filesystem pages count toward
  the Linux agent's 512 MiB memory limit: a production merge download was OOM-killed
  with about 439 MiB dirty or in writeback and only 55 MiB anonymous memory.
  Preserve this per-stream writeback bound, including across sparse extents;
  never let `io.Copy` use a file's `ReadFrom` to bypass it. A resumed download
  syncs its existing prefix before adding bytes. Write or sync errors stop the
  stream and must prevent publication; this does not bound other processes' I/O.
- Reconcile generation/digest master sidecars against HEAD and evict stale or
  idle masters. Preserve os.Root cleanup and no-follow Linux mount operations.

- Acquisition uses the request context with a 25-second host budget and a
  30-second client timeout. Propagate cancellation through downloads, expansion,
  commands and shared-master/admission waits. Incomplete restores cannot publish;
  reclaim their journals only after the existing writer fences pass.
- `ExecutionWaits` gives each runner Pod one 25-second wait (`ExecutionWait`) for
  GitHub to report its job, shared by its checkout and every volume; both the
  Linux and macOS agents use it.
- A job's GitHub OIDC token reaches the server through the Linux agent's
  `/execution` endpoint or a macOS `execution_token` mailbox request, with the
  pod and node the agent itself trusts. Agents forward it unread and never log it.
- Every agent request to the server (`authorize`, `checkout`, `report`, `image`)
  goes through `DoServer`: up to four attempts on a connection failure (also
  one that cuts the response body short: `DoServer` reads the body inside the
  attempt) or a 502/503/504, jittered backoff from 250 ms to 2 s, never past the request
  context (an attach keeps its 25 s budget). The server keeps them idempotent:
  an allocation returns the pod's existing use, a report restates a use, and an
  `image` request reads a HEAD, signs another URL or returns the generation the
  use already published. A new endpoint must stay idempotent before it uses
  `DoServer`. Never retry the object-storage PUT this way; the Store retries
  publication. Retries log `cache server request retried` and `recovered`.
  Agents build their server clients with `NewServerClient`, which closes a
  connection idle for `ServerIdleTimeout` (10 s), below Bandit's 15 s keep-alive
  timeout, so a request never goes out on a connection the server is closing.
- Emit bounded operation/source/result metrics without keys, paths or signed URLs.
  Linux exposes them on port 9091; macOS uses tart-kubelet's metrics registry.
  The Linux agent's phase log line carries a failure's `error` text, URLs replaced.
- Every `Observation` carries a `Subject` (`Observer.For(slot)`/`With`) that
  agents append to their phase log line, never to a metric label: `scope` (64
  hex; node labels use its first 48), `use`, `kind` (`custom`, `managed`,
  `checkout`, or absent when the host cannot tell), `key` (managed only),
  `volume_key` (checkout digest), `generation`, `mounted_generation`,
  `checkout_generation` and `pod`. Fields with no value are left out. Never add
  account or repository names or a customer-chosen key: `Identity.ManagedKey`
  is set by the agent from the request through `ManagedKey`, which keeps only
  Tuist's managed keys.
- Every branch deletion is one `delete` observation from the Store (`Store.Observe`,
  which each agent wires to its phase log and metrics) with the slot's subject.
  Its source is why: `server` (the report answered `delete`: the job did not
  succeed, the use was discarded or the volume cleared), `poisoned` or
  `withheld` (from `Seal`), `abandoned` (an allocation whose Pod ended before
  attaching) or `pending` (a deletion that waited for its loop device; the
  earlier pass reports `release_pending`). Attach never reports a delete.
- Every master removal logs `cache master evicted` (`LocalImages.Log`) or
  `checkout master evicted` (`Checkouts.Log`) with `scope`, `generation` or
  `checkout_generation`, `bytes` (allocated; blocks shared with clones stay in
  use) and `reason`. Admission (`reserveBytes`) logs the `evictionOrder` reason
  (`superseded`, `speculative`, `idle`, `in_use`) under pressure or `expired`
  (unused 7 days) without, with `needed_bytes`, `free_bytes` and the `for_*`
  subject it ran for (`WithSubject`). Maintenance logs `expired`, `superseded`
  (with `head_generation`), `head_conflict` (lineage cleared or expired) or
  `no_metadata`. Checkouts log `expired`, `idle` (LRU under pressure) or
  `cleared` (the checkout volume's scope changed). The `evict` observation also
  names the master's `scope` and `generation`.
- The Linux agent prefetches the assigned master after a warm acquisition that
  found no local copy of it (mounted older, started empty, or timed out; checked
  with `HasMaster`), one at a time with a bounded 64-lineage FIFO and the same
  disk reserve. Coalesce queued generations to the newest one per scope. Like
  refreshes, a prefetch has no deadline: its download ends on a stall or after
  its attempts. It also restores, one at a time, the HEADs the server lists
  for its node (`/runners/cache-volumes/masters`, see `CacheVolumes.prefetch_heads/4`)
  through `PrefetchSpare`: free space above the larger of `MinFreeBytes` and
  `CheckoutCapacity` (a checkout evicts only idle masters for its room) plus
  `Identity.RestoreBytes`, evicting only idle masters of lineages the latest
  listing leaves out (`Unlisted`), written as a `.spare` master. macOS queues
  prefetches (see tart-kubelet). Never create a private branch, publish, or extend
  the foreground budget from prefetch.
- `Attach` never downloads, on either host (`LocalImages.cloneLocal`). It clones
  the base master, else the newest older master of the same scope (recorded
  durably in `<image>.base` before the branch exists, and in
  `Slot.MountedGeneration`), else formats an empty image marked `<image>.cold`.
  A cold branch reports `Warm=false` and `Seal` returns `ErrWithheld`, which the
  Store treats like a poisoned branch: deleted, never published. Only the Store's
  `publish` action (the server's size rule, see `CacheVolumes`) sets
  `Slot.PublishCold` for that one seal; the full, unchanged, identical and
  generation checks still apply. Linux checks `.cold` before its unchanged and
  full checks.
- `.cold` holds why the host had no copy (`ColdReason`, reported as
  `cold_reason`): `downloading` (a fetch of the lineage was in flight),
  `evicted_<reason>` (the reason `evictMaster` wrote to the lineage's
  `masters/<scope>/evicted` file when it removed its latest master) or
  `not_on_host`. An empty marker (older agents) reports no reason. A checkout
  the host cannot give a job ends its use with `not_on_host`, `no_saved_copy`
  (the lineage has no HEAD) or `refused` (`Refusing`).
- Linux `verify` trims a branch (`LocalImages.Trim`, `TrimFS`: `FITRIM` through
  the no-follow descriptor) right after the write-back check and before detach.
  Branches mount without discard, so otherwise every block a job ever wrote stays
  in the image, its master, archive and clones. The check's syncfs must come
  first: it commits the frees FITRIM needs, and TrimFS must never consume the
  one-shot write-back error the check reads. On a reflinked clone the loop
  driver punches only the branch's own extents. A failed trim publishes untrimmed.
- APFS `Seal` also withholds a branch whose guest `.usage` says `changed: false`
  (`ErrUnchanged`) or that is at least 99% full (`ErrFull`, the server's
  out-of-space rule). A missing `changed` field means changed. `Measure` reads a
  detached branch's `.usage` before sealing so a withheld branch still reports its size.
- APFS `Seal` poisons a branch whose share no longer exposes the branch image
  itself (`ErrReplaced`, result `replaced`): the guest's writes went elsewhere.
  `publish` withholds a branch whose content digest equals its base's
  (`ErrIdentical`, result `identical`): the guest reported changes that never
  reached the host, and publishing would only advance the generation.
- APFS `Verify` returns the bytes the image's container holds, which equals
  the guest's `.usage` `used_bytes` (statfs before detach) when every write
  arrived. `Seal` and `keepUnchanged` poison a branch holding more than
  max(32 MiB, 1%) less (`ErrIncomplete`, result `incomplete`). This also
  catches a cold branch, which has no base digest for `ErrIdentical`. Evidence:
  on 2026-10-21 a guest wrote 100 MB into a new volume and measured 149,708,800
  bytes; the published image held every data band (114,298,880 allocated bytes)
  but mounted as the formatted volume (49,688,576 bytes), and the next job
  restored it empty. The guest halts gracefully after detaching, so the writes
  were lost, not left in its cache: a stronger guest flush would not help.
- `LocalImages` (Linux) decides the same on the host, while the volume is still
  mounted and before verification: `ErrFull` from `MeasureFS`, `ErrUnchanged`
  when the top-level entries match `<image>.entries` and no entry's ctime is
  newer than the one it recorded. The first attach writes `.entries` after the
  marker; later attaches of the branch keep it. A missing baseline means changed;
  a `.verified` or `.checking` branch skips the check.
- An `ErrUnchanged` branch cloned from its own base (no `.base` or `.cold`) becomes
  that generation's local master when the host no longer holds it, after the
  same verification publication runs (`keepUnchanged`, `keep` observation).
  Admission may evict a master while a job runs, and an unchanged lineage never
  publishes, so otherwise only a download brings its copy back. Linux removes
  the `.verified` marker afterwards so a retried seal withholds it again.
- `Identity.VolumeBytes` is the capacity the server chose for this use; zero
  means the host default (`SizeGB`). `HeadSizeBytes` is the saved head's measured
  used bytes, zero when unknown. `Store.MaxVolumeBytes` is the host maximum each
  agent configures (`DefaultMaxVolumeBytes`, 32 GB, when unset); `Acquire`
  rejects larger volumes, journal reads do not. Images are created at
  `volumeBytes(slot)`; never size an image from `SizeGB` directly. Attach
  admission uses `Identity.ExpectedBytes`: the head's used bytes plus half again
  (at least `GrowthBytes`), else `UnmeasuredVolumeBytes`, capped at the capacity.
  A job can write past it; the reservation is an estimate, not a quota.
  `Relieve` evicts idle masters (never an `inUse` scope) while free space is
  below a minimum, without reclaiming other caches. `APFSImages.MarkPressure`
  makes `Seal` withhold a branch (`ErrPressure`) that was written near the hard
  limit, where a failed host write may have left it silently incomplete. Guest usage
  validation and transfer `MaxBytes` use the host maximum, so grown masters pass.
- Guests may request a size: `RequestedSize` decodes any JSON value and keeps
  only whole decimal GB from 1 to 100 GB. Agents forward it as
  `requested_volume_bytes` with `max_volume_bytes`; a 507 from `/authorize` is
  `ErrCapacity`, never retried.
- A warm copy smaller than `Identity.VolumeBytes` grows before exposure and
  never shrinks; failure leaves it warm at its saved size. Linux truncates the
  clone up before the durable rename and runs `resize2fs` on the loop device
  after mounting when the ext4 superblock is smaller than the image. APFS calls
  the injected `Grow` on the private copy, which only extends the image and its
  partition table; the guest grows the container.
- Linux attach admission is `MinFreeBytes` plus whatever the expected size
  exceeds `SizeGB` by. APFS prefetch needs `Identity.RestoreBytes`: twice the head's used
  bytes, else twice the capacity.
- Linux pressure eviction rechecks free space every 10 ms for up to 100 ms
  (`ReclaimWait`) before removing another master. XFS queues inode reclamation
  after unlink; `statfs` starts that work without waiting, and `syncfs` does not
  reliably wait for it either. An immediate check can evict every master and
  still report capacity exhausted. Keep the request deadline, physical-space
  threshold and error propagation intact; live reflinks may retain the blocks.
  APFS leaves the wait disabled.
- `HTTPTransfer.Download` keeps the archive at `<path>.part` and resumes it with
  `Range` requests: a fresh link per attempt, at most five attempts, an attempt
  abandoned after two minutes without bytes (response headers included),
  `ObjectClient` (else `Client` with its timeout cleared) without a whole-transfer
  timeout: never bound a transfer by a whole-request deadline. A context that ends while
  bytes arrive returns `ErrDownloadIncomplete` and keeps the partial; a complete
  archive that does not restore is deleted. Callers resume only by passing the
  same path again.
- `HTTPTransfer.Publish` (`upload.go`) retries inside the call, so a retry never
  recompresses. An archive of at least two 128 MiB parts asks `upload` with
  `multipart`; the server starts a multipart upload (S3-compatible storage only)
  or answers with a single PUT link. Parts go eight at a time, links signed 16 at
  a time by `upload_parts` for each part's `Content-MD5` (hashed before the links
  are asked for); `complete` assembles them and answers once the object is
  readable, and `publish` fast-forwards. One connection to Tigris carries about
  55 to 110 MB/s from a rack host; 4, 8 and 16 parts carried 260, 417 and
  582 MB/s (4 GiB, b07, 2026-10-22). Tigris answers a completion before the
  object is readable (2 to over 30 s), so the server waits up to 20 s and
  otherwise answers 503. A smaller archive, or an older server, is one
  PUT carrying the server-signed SHA-256. A retried attempt resumes with the parts
  storage does not hold; asking for links again returns `ErrConflict` once the
  lineage advanced. Attempts that store nothing are bounded by four (one that
  stores parts restarts the count), back off 10 s times the count, and a request
  that sends nothing for two minutes is abandoned. Only transport errors, stalls
  and 5xx/429/408 are retried; once storage holds the archive only `publish` is.
  A call that gives up sends `abort`; the server also aborts every multipart
  upload once its links expired (`AbortVolumeMasterUploadWorker`). Each retry
  logs `cache upload retry` with `attempt`, `parts_stored`, `sent_bytes`,
  `elapsed_ms` and `error`. Transport errors keep the network's own text
  (`transport error: <cause>`) with URLs replaced, and a `RemoteError` carries
  the object store's `<Code>` when it sent one. A restore verifies the whole
  archive's SHA-256.
- `prefetch` and refreshes download into
  `staging/<scope>-<generation>-<content digest>.img` and take the scope lock only
  to install (`fetchMaster`), one download per staging name at a time;
  background callers leave an active fetch alone. A Docker merge sets `wait`
  to await its installation result or its own context ending. Canceling a
  waiter does not cancel the download it joined. Only the installing caller
  runs its installation callback.
  `maintainMaster` asks for the HEAD before taking it. Never hold a scope lock
  across a network call: APFS jobs clone under that lock. With `Replace` set, maintenance keeps a superseded master
  until its successor is local, as the lineage's older copy a job mounts
  instead of starting empty, and asks `Replace` for the successor only for a
  master used in the last day; expiry and pressure eviction still remove it.
  Evicting it once idle for a day, or when the queue was full, sent 411 of 437
  superseded macOS cold attaches in the week to 2026-12-15 to a host that had
  used the lineage within seven days.
  As with Linux refreshes, a speculative or refreshed master is not replaced
  until a job clones it, and a spare prefetch installed beside a used older
  master is marked refreshed and inherits that master's last use. Without
  that, every macOS host followed every lineage it had used once (about 12,000
  background restores a day on 23 rack hosts, 2026-11-24).
- `PrefetchSpare` admits into free space plus the room of masters `Unlisted` reports
  (the server's latest listing for this host leaves their lineage out, so its
  holders keep copies) that no job holds or attaches and no refresh writes. It
  never cancels speculative work, reclaims a sharing cache, or evicts a listed
  lineage, so a listed download cannot push out what the host is meant to hold.
  Without a known listing it evicts nothing. Use it for downloads no job waits on. `HasMaster` reports a warm identity's master.
- Pressure eviction (`reserveBytes`, `evictionOrder`) removes, in order: generations a
  newer local master of their lineage supersedes; speculative masters (`<master>.spare`,
  written by a spare prefetch of a lineage with no used copy here, removed by the
  first clone); lineages `Unlisted` reports (reason `unlisted`), except, with
  `UnlistedRetention`, those a job used within it; the rest least recently used
  first (mtime). macOS custom volumes retain for 24 h: jobs land on all hosts,
  not only listed holders, and unlisted copies evicted within hours of use sent
  the next job of the lineage cold. `PrefetchSpare` leaves retained copies too.
  Lineages
  `LocalImages.InUse` (each host passes `Store.InUse`) reports held or attaching go
  last: their clones share the masters' blocks, and an attaching job would lose its
  base and go cold. The order never changes what admission can free, only what goes
  first. Each removal is an `evict` observation whose source is the reason.
- `MasterNodeLabels(root)` advertises one `tuist.dev/cache-volume-<first 48 hex of
  scope>` label per lineage with an installed `*.img` master, valued with the
  newest generation installed (`true` only for a master whose name has none);
  dispatch prefers hosts holding a volume's saved HEAD. `Checkouts.NodeLabels`
  adds the same label, valued `true`, for each checkout lineage with a master,
  which both agents merge in, so checkout-only jobs are steered too. The server must read
  numeric values before hosts send them, since older servers only read `true`. tart-kubelet
  publishes it on the node heartbeat and the Linux agent merges it into its Node
  patch, removing labels of evicted lineages.
- Linux refreshes a superseded master used in the last day to the new HEAD in
  the background (one at a time, prefetch admission, no deadline) before removing it. A job
  attaching that lineage meanwhile clones the stale master. Maintenance and
  admission skip the scope a refresh is downloading. Only a
  master the refresh installed under the scope lock inherits the stale master's
  last use. A refreshed master (`<master>.refreshed`) or a speculative one is not
  refreshed again until a job clones it (`markUsed` clears both): it stays as the
  lineage's older copy, the next job mounts it and prefetches the HEAD, and the
  listing counts it as held (`HoldsLineage`). Otherwise a lineage saved every
  20-30 minutes was downloaded at every generation by every host that used it
  once that day (tuist-gradle heads of 10-22 GB on 9 of 10 hosts, 2026-11-20).
  Docker masters keep following the HEAD, since an older Docker copy cannot
  publish without a merge. macOS leaves `RefreshWithin` zero: refreshes use LocalImages admission,
  not APFS reservations.
  Maintenance validates every master even when one lineage cannot be reached.

- APFS admission records a reservation under the shared admission lock, then releases it
  before downloads or formatting. Reserve remaining growth only for running VMs;
  retain journal recovery and bounded, separately reserved prefetch work.
  An attach needs its expected size; restoration and prefetch also need
  the archive budget. Keep the backend check and host reservation consistent.
  After local-master eviction, the optional shared-filesystem reclamation hook
  may reclaim idle macOS checkout copies. Remeasure free space before admitting;
  successful deletion alone does not prove that CoW blocks were freed. Linux
  has no shared reclaimer and retains its existing admission behavior.
- Per-pod cleanup errors must not prevent cleanup of other fenced pods.
- Pod cleanup checks external writer fences outside the global allocation lock,
  then rechecks the durable lease under that lock before removing a mailbox.

- `Identity.Kind` is set by the host agent, never decoded from a guest or
  trusted from a custom allocation. `checkout` identities carry their volume's
  clear `Generation`, have no HEAD, can never publish, and their branches are
  seeded from a host-built master; attach fails rather than format an empty image.
  The host publishes and restores checkout masters itself, with `CompressImage`
  and the same `HTTPTransfer`; a checkout branch never goes through `Seal`.
- `CloneMaster` lends a saved head's master to sandboxd (the agent's
  `/sandbox-cache/image`), or the newest older master of its scope as
  `cloneLocal` would, and returns the generation it chose; it clones nothing
  when the caller already holds that generation. A reflink under the scope lock
  eviction takes, streamed with `WriteUncompressedImage`, or with `WriteImage`
  in the `CompressImage` format to a sandboxd that does not ask for the former,
  and received with `ReceiveImage`. It never fetches, records no use and writes
  nothing back.
- A restore downloads into `restore-<generation>-<content digest>` beside the
  master, because the transfer resumes a partial it finds at the same path: a
  fixed name let a restart splice another HEAD's archive into this one. Other
  HEADs' partials are removed before a restore, and `Maintain` drops downloads
  nobody wrote for an hour.
- `Checkouts` (`checkout.go`) is the one populator for both hosts: it builds,
  ingests, publishes, restores and evicts checkout masters, and the host only
  wires it to its admission (`Room`, and `Spare` for a restore the server listed
  before any job asked: free space only, never evicting, never replacing a job's
  request or waiting for room), transfer and tools. A restore downloads inside
  `Throttle` (macOS: background disk I/O), and a spare one waits while `Hold`
  says the host runs a job, kept for the next `Maintain` like a build refused
  for room. `CheckoutImages` is the
  only platform part. `APFSCheckoutImages` (macOS) keeps the tree at the image
  root and leaves ownership to the guest's `-owners off` attach.
  `Ext4CheckoutImages` (Linux) formats sparse ext4 with inode tables and journal
  zeroed at mkfs (free on a sparse file, and no clone's mount starts the
  kernel's background zeroing), clones with `cp --reflink=always`, loop-mounts
  builds in the agent, keeps the tree in `checkout/` beside the volume's own
  files, and chowns it to the job's UID. git runs as root on that tree, so the
  populator passes `safe.directory=*` per command, and `gc.autoDetach=false`: a
  repack git detaches (every ingest adds a pack; past 50 one starts) keeps the
  image busy and no build can unmount it again. A Linux checkout slot is
  seeded through `LocalImages.Seed`, never formatted, and admitted only while
  free space covers the whole checkout image, since it holds the job's workspace.
  That check (`admit` with `optional`) evicts only custom masters no job holds or
  is attaching; it never displaces speculative work or reclaims checkouts.
- Checkout Git commands and their children use one pack/indexing thread, a
  32 MiB delta-search window, 16 MiB delta and base caches, a 16 MiB large-blob
  streaming threshold, and 16 MiB pack mappings capped at 64 MiB. Keep these in
  `gitEnv`, never in the master's `.git/config` that jobs inherit. An automatic
  repack's Git process can otherwise consume the agent's 512 MiB cgroup budget
  even with no dirty archive pages. These bound Git's tunable working sets, not
  all allocations for arbitrary object counts or incoming delta chains; retain
  strict pack validation and synchronous GC, and validate with real Git.
  The inheritance test accepts Trace2 config events without `scope` on older
  Git (including the runner's 2.34), retaining the last value per process/key
  so repository settings cannot hide missing command overrides.
- `Checkouts.InUse` (each host passes `Store.InUse`) keeps pressure eviction
  off masters a job holds or is attaching: their blocks are shared, so evicting
  them frees nothing and the attaching job loses its seed.
- A checkout master's tip only moves to a `DefaultBranchJob`'s commit. While the
  lineage has no HEAD (`BaseGeneration` 0), a `MayStartMaster` job's checkout may
  also start it: its own commit, or a two-parent merge naming that commit (a
  pull request's test merge, read with `cat-file commit` because a depth-1 fetch
  leaves its parents out). That master is published like a moved tip. Once a
  master exists, other exports only add objects.
- A tip's tree leaves out the LFS files whose objects the host lacks (jobs that
  skip LFS, actions/checkout's default, export none). Never serve a pointer in
  the tree: the index records it as written, so a job that fetches LFS would
  keep it. A left-out file is restored by actions/checkout's reset or checkout
  through the job's own LFS settings: a pointer under `GIT_LFS_SKIP_SMUDGE`, the
  content otherwise, and a failed download makes actions/checkout clone afresh.
  Both runner images configure the LFS filter system-wide; a container job
  whose git lacks it and that asks for LFS would get pointers. A tip with every
  LFS object only moves to a commit with all of its own (`lfsComplete`).
- A cold build refuses an export that is not the job's checkout, as
  `withheld`. Every later job of that lineage exports the same way, so the host
  remembers the refusal (`Refusing`, in memory, `checkoutRefusedFor`) and both
  agents answer the lineage's checkout requests without a HEAD `denied`
  meanwhile, which keeps guests from exporting at all.
- `ReceiveCheckoutExport` unpacks a streamed export (Linux has no writable host
  share): regular files named `head`, `shallow`, `pack` or `lfs/<oid>` only,
  within the export bounds, written through `os.Root`, else the whole stream is
  refused. Sparse entries are refused and no write may exceed what the stream
  carried, so holes cannot expand into real bytes. Its `admit` hook asks for room
  per entry; the Linux agent admits above the job reserve and caps exports held
  on the host. `openCheckoutExport` validates it again before a build.
- Run the real-tools checkout test with `TUIST_CHECKOUT_E2E=1 go test -run
  CheckoutMasterEndToEnd .`; on Linux it runs as root with
  `TUIST_CHECKOUT_E2E_ROOT` on a reflink filesystem (`scripts/test-cache-filesystem.sh`
  in runners-controller provides one).
- `KindDocker` (`docker.go`) is a repository's Docker data root. Overlay2 needs a
  filesystem native to the guest kernel, so the guest loop-mounts the branch
  image itself: `Attach` links the image into the pod's directory as
  `docker.img` (`exposeDocker`) and never runs losetup or mount; `detach` is a
  no-op. Never mount a Docker image on the host and never run a filesystem
  parser on it: a privileged guest writes it at the block level. `Seal`
  (`sealDocker`) requires the guest's `docker.json` (`ReadDockerReport`, read
  without following links, bounded and validated) to say it unmounted cleanly,
  the pod's link to still be the branch (`sameFile`), and the superblock's fixed
  fields to show no journal to recover and no errors (`ext4Clean`); a report
  saying unchanged is `ErrUnchanged` (it can only withhold), and a branch whose
  blocks exceed `DockerPublishBytes` is `ErrFull`. Measurements are the image's
  allocated bytes and logical size. `Delete` and `Keep` remove the pod directory
  (guest-written files only) and the image. A Docker identity always has
  `DockerVolumeBytes`, above the host maximum for other volumes
  (`kindMaxVolumeBytes`, `HTTPTransfer.maxBytes`), and admission expects its saved
  bytes plus `DockerGrowthBytes`. Empty images are formatted with
  `dockerFormatArgs` so the guest's kernel has no background zeroing to do.
- A Docker branch whose lineage another job saved since it was mounted is merged,
  not lost: `ExposeDockerHead` clones that head (downloading it when this host
  lacks it) next to the branch as `.merge`, records it in `.merge.json` and links
  it into the pod's directory as `head.img`. If a prefetch or refresh is already
  downloading the head, the offer waits for installation before cloning; it
  must not treat an in-flight download as an available master. The guest loads
  the images only one side keeps into the other. A report naming `merged_generation` and
  `merged_into` (`sealDockerMerge`) must name the head this host offered; a
  merge into `head` renames the clone over the branch after the same inode and
  superblock checks, then the use is rebased on the server (`Rebaser`, the
  `rebase` image operation; a conflict is `ErrSuperseded`) and published as any
  branch. Without a merge a branch whose HEAD moved stays `ErrSuperseded`.

- `Identity.Mount` `guest` (`MountGuest`, `guest.go`, set by the Linux agent
  only when the client's `/acquire` asks with `mount: guest`, never for a
  checkout, Docker or `asif` volume) is a custom volume the job's VM
  loop-mounts itself, like a Docker data root: over virtio-fs, a warm Gradle
  cache's configuration took ~76 s against ~8 s on local disk (#15878), and a
  staging benchmark of 100k small files ran 5-30x slower per metadata
  operation than local ext4 while a guest loop-mount of an image on the same
  share stayed within 1.5x. `Attach` links the branch into the pod's directory
  as `volume.img` beside an empty `volume/` and never runs losetup, mount or
  resize2fs; `detach` is a no-op. `Seal` (`sealGuest`) requires the guest's
  `volume.json` (`ReadVolumeReport`, bounded, not followed) to say `clean`,
  the link to still be the branch and `ext4Clean`; it withholds `ErrFull` and
  `ErrUnchanged` from the report's usage and `changed`, and records paths from
  the `.tuist-paths` the guest copied beside the image. `Measure` is unknown
  until the report exists. Empty images use `dockerFormatArgs`. Older clients
  omit `mount` and keep the host-mounted path. The guest picks the mode, so the
  agent sends it to the server as `mount` (`guest` or `host`), which keeps a
  `host` lineage per volume beside the guest-mounted `sparse` one: the host
  kernel must never mount a master a guest wrote at the block level.

- The guest writes `pods/<uid>`, so it can replace a volume's directory there
  with a link. Every host write into that directory and every guest report read
  goes through `openPodDir`, which refuses any link at the name (`os.Root` alone
  follows links that stay inside its parent), and links through the held
  descriptor (`linkInto`). Never build such a path with `filepath.Join` for a write.
- Replacement-image tests must keep the original inode allocated (rename it
  aside before creating the replacement). Unlinking and immediately recreating
  a file can reuse its inode on Linux, so it does not reliably exercise the
  different-inode guard.

- `ActionsCache` (`actions_cache.go`) serves GitHub's cache v2 protocol on the
  Linux agent's :8090 and on a rack Mac's tart-kubelet :8090 (see
  `infra/tart-kubelet/AGENTS.md`), indexed by the server through
  `ActionsServer` (`actions_index.go`): the three JSON twirp cache methods, plus Put Blob, Put
  Block, Put Block List and ranged reads (`Range` or `x-ms-range`) on
  `/actions-cache/blobs/<id>`, the parts of Azure Blob Storage `@actions/cache`
  and buildkit's `type=gha` client use. Every other `/twirp/` request goes to
  GitHub unchanged. Jobs reach it only through the runner image's node shim.
- Any failure is a miss (`ok: false`) or a refused save, never a 5xx: clients
  retry those with backoff, which costs more than rebuilding. Blob refusals are
  4xx for the same reason (413 without room). The index call shares a 5-second
  budget; never wait longer for the server.
- A lookup the mirror misses, or cannot answer, is asked of GitHub's cache
  with the job's own request and token, within the same budget, and GitHub's
  answer goes back unchanged: an account's first runs still restore what it
  saved on GitHub. Saves never go to GitHub. An entry GitHub still holds is
  restored from there, so an exact hit is not saved again; it moves to the
  mirror once GitHub drops it.
- Blob links carry an HMAC over operation, entry, expiry and the caller Pod's
  UID, keyed per process, and the caller is resolved again by source address.
  A link never authorizes another Pod or the other operation.
- Entries live in a store, never on the host: the in-rack shard store's
  quota-capped bucket at the host's site, or the account's own storage, as the
  server places them. A restore relays ranged reads from the store's presigned
  URL. The one exception is a job restoring its own save before the copy
  commits it (runnersbench restores 0.4 s after saving): a lookup from the
  saving Pod for that exact key and version is answered from the staged upload
  without asking the server, since the job's ref is read first and holds no
  other entry for the key. Other Pods and other keys wait for the commit.
  `finalize` never waits for the copy: on macOS a 1 GB copy takes about 15 s.
  A failed copy stops these answers; a served upload stays until five minutes
  after its last read. `/actions-cache/healthz` fails while the store has not
  answered for 30 seconds, so the node shim leaves jobs on GitHub's cache
  during an outage.
  It also fails for a Pod until the server says its job's account uses the
  mirror (`Enabled`), asked once per Pod and kept; the probe waits 100 ms of the
  shim's 150 ms for it, and the check finishes in the background for the next
  probe.
- `ActionsStore` stages uploads under `actions-cache/uploads/` on the cache
  filesystem until `Run` copies them to the store (a presigned PUT bound to the
  SHA-256) and the server commits them; a failed copy drops the entry. A block
  list commits by hard-linking its blocks into `parts/` in list order; the
  copy hashes the parts (`Digest`) and then streams them. Never reassemble or
  read them before answering: the job waits on it, and hashing alone cost the
  agent 0.6 to 1.4 s per GB of a 3.7 to 7.3 s runnersbench save (2026-11-27). Never fsync per
  block either: buildx sends 1 MiB blocks one at a time, and an fsync on the
  loop-mounted cache costs 11 ms. Each stream writes back and waits every 16 MiB and
  at its end. The provisioning script turns direct I/O on for the cache's loop
  device, so written-back pages are on disk; where it is off
  (`LoopDirectIO`, `ActionsStore.DirectIO`), the store also fsyncs once all
  streams staged 16 MiB, since the backing file's pages still charge the agent.
  That fsync costs about 0.5 s per GB, and buffered loop writes 4 to 8 times
  more than direct (staging host, 2026-11-28). It
  writes at most four streams at a time and admits only above the reserve.
  Staging never evicts masters; uploads idle for an hour are removed.
