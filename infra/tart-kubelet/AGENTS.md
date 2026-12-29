# macOS runner runtime

`tart-kubelet` maps one Kubernetes Pod to one Tart VM. The host is trusted;
workflow code runs in the guest. Never expose host credentials or masters.

- Node liveness comes from the `kube-node-lease` Lease that
  `internal/nodeagent/lease.go` renews every 10s on its own client, with a
  bounded timeout. A renewal that fails without an API response closes every
  API connection (shared `connrotation` dialer) so the next one redials. Keep
  slow work (guest probes, label scans) in the Node status refresh, never in the
  lease path.
- CI pulls run with `TART_NO_AUTO_PRUNE=1` (`tart.New`), as the sandbox store
  does. Tart's auto-prune sizes a pull by the image's virtual disk, which for a
  sparse bundle image is 240 to 290 GB, and deletes cached images, oldest
  first, until that fits, including those the GC keeps as rollback targets.
  The GC and staging's `roomToPull` own the host's image space.
- Golden bases pull through `--image-mirror` (`internal/podagent/image_mirror.go`)
  when the host has one: the rack's VM image cache (see "The rack's VM image
  cache" in `infra/rack-nodes/AGENTS.md`). Tart has no mirror support, so the
  host probes the mirror's manifest, pulls `<mirror>/<repo>@<digest>` with
  `--insecure`, and falls back to the image's own registry when the mirror is
  down, lacks the image or fails the pull. A mirror still fetching the image
  requeues the Pod (`ImageCacheSyncing`) for up to `--image-mirror-sync-timeout`.
  Staging and following a stacked line whose base the host holds wait at most
  5 minutes (`overlayPull`): the upstream pull is then only the overlay, and on
  2026-12-08 hosts waited the full 30 on overlays the cache had queued behind a
  new base.
  The golden keeps the Pod
  image's name and the GC keeps mirror-pulled OCI entries as their upstream's.
- The Pod controller has one reconcile worker, so nothing slow may run inside
  a reconcile: noticing that a VM exited (which frees the scheduler's slot)
  and a Pod's teardown (finalizer removal) wait behind it. A Pod whose
  golden is missing starts its pull in the background (`readyGolden`), stays Pending with `PullingImage`,
  and is re-enqueued when the pull ends; Pods of the same image wait on the
  same pull, including the prewarmer's. One golden materializes at a time per
  host. A failed pull is reported to the waiting Pods for 30 seconds, then
  pulled again. Evidence: on 2026-10-21 the first Pod of a new runner image
  on b04 and b08 pulled from ghcr.io for 532 s and 562 s inside its reconcile,
  and the other VM on each host halted unobserved: its Pod read `Running`
  for up to nine minutes, so the scheduler saw both hosts as full.
  For the same reason a VM's start does not wait on the guest:
  `StartWithOptions` returns once `tart run` started, and `watchVM` resolves
  the IP (`tart ip --wait`) and watches the process in a goroutine,
  re-enqueueing the Pod when the guest gets an IP and when `tart run` exits.
  An exit within 5 s of the start is retried on the same Pod
  (`TartCreateFailed`), as when the start waited that window out. A VM this
  process adopted instead (running across a restart) has no RunHandle;
  `watchAdoptedVM` polls `pgrep` every 2 s and re-enqueues its Pod once
  `tart run` is gone (2026-12-21: one read Running 38 s after it exited). Evidence: on
  2026-12-18 an exited VM's Pod read Running for 1 to 30 s, until its 30 s
  requeue, holding its slot, and the next Pod bound within 1.4 s of it
  turning Succeeded.
- A golden is named after the Pod's image ref string (`goldenVMName`), not
  the content it resolves to, and so are the golden Node labels the
  runners-controller's affinity reads. Catalog RunnerPools name their image
  by digest (`ghcr.io/tuist/tuist-runner@sha256:…`, see
  `runnersFleet.runnerImageDigests` in the tuist chart), so a runner image
  release that only re-tags a profile keeps that profile's golden. A pool
  that pins a tag gets a new golden, and a cold pull, with every new tag.
- The GC (`internal/podagent/garbage.go`) reads the Node's fleet's macOS
  RunnerPools as the prewarmer does. A golden or cached OCI image that no pool
  runs and no Pod on the Node references is reaped on the next pass; one a
  pool still runs, or will run next (the upcoming runner images ConfigMap,
  see staging below), keeps the 24h idle retention. Cached images are matched by
  full ref, except a repository a Pod or pool names by tag keeps every digest.
  A fleet without pools, or a failed RunnerPool or ConfigMap List, falls back
  to retention and the repository match. Evidence: on 2026-10-20 rack hosts held 13 to 21
  goldens, 1 or 2 of them current, because runner images are released several
  times a day and every catalog image shares one repository.
- A fleet with a golden budget (`internal/podagent/budget.go`; ConfigMaps
  labelled `tuist.dev/runner-golden-budgets=true`, keyed by fleet, valued in
  images, rendered from `rackFleet.runners.goldenBudget`) keeps the same images
  on every host. The catalog pools' images (pools with a
  `tuist.dev/xcode-version` or `tuist.dev/xcode-bundle` label, so not the smoke
  pool or a pinned image; staging sizes a bundle's whole-image pull to its pools' `tuist.dev/golden-pull-gib`, or 140 GiB) are
  ranked by warm floor, then by the pools' `status.lastDemandAt` (stamped by the
  runners-controller's autoscaler) to the day, then whether the host holds
  them. Staging pulls what the top `budget` lines run next that the host lacks;
  the GC keeps their goldens, reaps the rest of the catalog's goldens and
  cached images unless a Pod on the Node runs them, and follows only releases
  inside the budget. Each staging pass also labels the Node
  `tuist.dev/budget-golden-<hash>` for every image its kept lines run or run
  next, so the server's runner image rollouts (`Tuist.Runners.ImageStaging`)
  do not wait on a host for a line it will never stage. A pinned image keeps
  the retention above. Each Xcode's
  image has its own base, about 73 GB on a rack host; a release of the same
  Xcode adds about 2 GB. Without a budget, staging and the GC keep the rules
  below. Evidence: from 2026-10-24 to 10-28 every rack runner Pod Pending for
  over a minute with most slots free waited 3 to 29 minutes on a pull, on a host
  that had dropped its pool's image a day after its last Pod of it or had never
  staged it.
- A release is followed, not re-pulled (`internal/podagent/follow.go`). While
  a host holds the golden of a pool's `status.previousImage` (or of
  `status.observedImage` before the runners-controller has seen the new
  `spec.image`) and not the current one, the GC keeps the previous golden and
  its cached image and pulls the current image in the background, one at a
  time, through `ensureGolden`. The next pass after the pull reaps the
  previous one as superseded. A stacked golden's base stays in Tart's content
  store throughout, so the pull is only the overlay. Bounds: no follow under
  disk pressure or when the pull would leave less than the 15% reclaim floor
  (`roomToPull`, sized as in staging below). Otherwise the previous golden
  stays until the host holds the current one, with no time limit, so a pool
  rolled back to `status.previousImage` still finds it; until 2026-11-27 the
  keep ended after 2h, and that day hosts that could not pull release 0.70.0
  from a full image cache were losing the rollback target. Evidence: after the
  release of 2026-10-22 13:00 UTC the GC freed about 60 GiB per reaped golden
  per rack host, and the next pull took 10 to 23 s on hosts that still held
  the base against 9.5 to 12.8 minutes on hosts that did not. Every 6 vCPU
  rack pool keeps a warm floor, so the prewarmer below pulls every catalog
  image onto a joining rack host (about 60 GiB each; the rack's disk plan in
  `values-managed-production.yaml` allows for all of them).
- `tart run` needs an Aqua session for the host user. `internal/tart/session.go`
  kicks loginwindow before each run when it is missing; on timeout the error
  names who holds `/dev/console`. `_mbsetupuser` (Setup Assistant from first
  boot) is not fixable by a kick: restart the host. Bootstrap verifies the
  session, so a new host should not reach this (see "The console session" in
  [`cluster-api-provider-tuist`](../cluster-api-provider-tuist/AGENTS.md)).
- A Node this process creates (a host joining or rejoining the cluster), or
  a registered Node whose disk has never held a runner image (a host
  reinstalled in place keeps its Node), is tainted
  `tuist.dev/prewarming:NoSchedule` while `podagent.Prewarmer` pulls the
  images of its fleet's macOS RunnerPools that keep a warm floor or have
  `spec.replicas > 0`, warm floors first, through `ensureGolden` (the path a
  Pod's first VM takes). An image the rack's image cache is still fetching
  (`errMirrorSyncing`) is asked for again every 30 seconds, not skipped.
  Decision: a taint, not a cordon, because the operator cordons rack hosts by
  hand and tart-kubelet must never lift that. Runner Pods
  do not tolerate it, and the runners-controller leaves tainted Nodes out of
  fleet capacity (`nodeFilterReason`), so the allocator agrees with the
  scheduler. "Never held a runner image" is no golden and no
  `<user-data dir>/.holds-runner-images` marker (`podagent.HostDisk`), which
  `ensureGolden` writes whenever a golden exists and an erase removes. A
  restart on any other registered Node never taints or prewarms, including an
  idle host whose goldens a release just superseded: that host is serving, and
  a deploy rolling both runner images and tart-kubelet would otherwise empty
  the fleet. A failed probe counts as not fresh. Pulls stop below 30% free
  disk (a golden is tens of GB) and the taint lifts after an hour regardless;
  a leftover taint is removed on the next start. Evidence: on 2026-10-14 b04-b09 joined untainted
  and their first VM per image sat in `CreatingVM` for 5+ minutes downloading;
  on 2026-10-21 ber1-runner-b05 came back from `tuist.dev/os-reinstall`
  untainted with no goldens and took runner Pods that waited on downloads.
- A release is also staged before pools move to it. Once a minute every host
  pulls in the background the image each pool of its fleet moves to next,
  when it holds the golden of the pool's current image and not the next one
  (`podagent.Prewarmer.stage`, `internal/podagent/stage.go`). The next image
  comes from ConfigMaps labelled
  `tuist.dev/upcoming-runner-images=true`, keyed `<xcode>.<variant>`, which
  the `announce` job of `runner-image-release.yml` writes into canary and
  production as the release publishes each image
  (`.github/scripts/runner-image-announce.sh`). A line named in their
  `tuist.dev/runner-image-held-lines` annotation, which only the server's
  line holds write, stages the hold's image over its data key, so a release
  run checked out before a rollback cannot make hosts drop the rollback's
  image (`upcomingFrom`). A key the release has not
  resolved yet keeps its current image: the GC (`expectedSet`) treats a
  staged golden no announcement names as superseded and deletes it. Staging
  pulls run in the background with a 3-hour deadline instead of the hour a
  Pod's pull gets, and hold the host's single pull slot while they run. A
  deploy holds each pool
  on its current image until every Ready, schedulable Node holding the
  current image's golden label also
  holds the new one (`.github/scripts/runner-image-staging-gate.sh`, run by
  `server-deployment.yml` before the chart upgrade); a Node whose golden budget
  leaves the pool's line out never stages it and is not waited on (the gate
  ranks lines as `rankImageLines` does), and `announce` waits for
  the same before it dispatches the release's deploy. An hour after an image
  was first announced (`tuist.dev/runner-image-announced-at-by-image`, per
  key, falling back to `tuist.dev/runner-image-announced-at`) the deploy moves
  a pool once three quarters of those Nodes hold the new image, and otherwise
  keeps holding and warns; `announce` stops waiting then. Until 2026-11-27 the
  hour alone moved pools, and that day it moved 40 pools onto images 0 to 9 of
  23 hosts held while the image cache was full. A release dispatched with
  `skip_staging` moves the pools at once
  (`tuist.dev/runner-image-staging: skip`). A deploy moving a pool to an
  image no announcement names announces it itself and holds the pool, so a
  tag moved after its announcement (2026-11-26) cannot reach jobs unstaged.
  Canary's deploy instead waits up to 30 minutes for staging, ignoring the
  hour, and fails closed, so runners
  acceptance qualifies the images production moves to. A pool is
  matched by its `tuist.dev/xcode-version` and `tuist.dev/runner-image-variant`
  (`standalone` or `stacked`) labels, which the chart renders only on catalog
  pools that follow releases; an entry outside the pool's repository is
  ignored. Staging uses `ensureGolden`, so a Pod of the same image joins the
  pull. It stays out of the jobs' way: it starts no pull while a Pod waits on
  one, nor while a runner Pod on the host has claimed a job (the server's
  `tuist.dev/runner-pool-owner` label, or a `claimed` runner heartbeat; an
  idle warm runner does not count), for up to `stageJobWaitCap` (20 minutes)
  after it first waited, so a host that always runs a job still stages before
  the gate gives up. Its pulls run under `taskpolicy -b` (macOS background
  QoS, so running VMs get the CPU and disk first) with `--concurrency 2`
  instead of Tart's 4 (`tart.InBackground`, `Client.BackgroundPull`). It
  skips an image whose pull would leave less than the 15% golden reclaim
  floor (`roomToPull`): 4 GiB for a stacked release of a golden the host
  holds (an overlay) and 80 GiB otherwise. A fixed 30% floor held most hosts
  back: on 2026-11-27 the rack disk plan had hosts at 18 to 30% free, and 8
  of 23 staged release 0.69.0's 27.2 image in 3.5 hours. An overlay that
  turns out to be a whole image still leaves about 11% free, above
  DiskPressure's 10%. Staging also skips an image the rack's image cache is
  still fetching until the next pass. A stacked runner image whose announced
  base the host lacks is pulled right after that base, and waits while the
  cache still fetches the base: pulled first, it comes whole through the
  cache, and asking for it starts a second download of the base's layers
  (release 0.86.5: about an hour per host against 10 minutes base-first).
  While a staging pull runs, the Node carries `tuist.dev/staging-pull=true`,
  and the operator holds host config pushes, which restart tart-kubelet.
  A Pod of another image that arrives during a staged pull waits for it, since a host pulls one golden at a time,
  and a Pod of the same image waits on it at background priority. A pool moved before its hosts
  staged it (the timeout or a skip) is followed as above; a host that held
  neither image pulls on its first Pod.
  `tart_kubelet_golden_staged_total{result}` counts what staging did; the
  pools' materialized and reused counts show whether Pods still pull.
  Following alone still leaves the first Pod after a move waiting on the pull
  (the overlay on a stacked host, the whole image when the base changed or
  on a standalone host). Evidence: in the week to 2026-10-22
  ber1-runner-b03 to b09 each pulled 24 to 42 goldens from ghcr.io, 6 to 7
  minutes each on average, over 19 runner image releases, and a release
  reaches production about 20 minutes after its deploy is dispatched. The
  rack's image cache only moves those pulls onto the rack network; it does
  not take them off a job's path.
- Custom cache volumes are the only runner cache on macOS hosts. The volume
  they share is `CacheSpace` (`internal/podagent/volume*.go`): the APFS volume
  at `--runner-cache-root`, which holds `custom/`. Every five minutes it
  removes the built-in cache's leftovers and nothing else: top-level
  directories named by a decimal account ID, `_converge/`, `usage-reports/`
  and `branches/`, keeping `branches/<vm>` while that VM runs or `tart`
  cannot say. Unknown entries stay and are logged at debug level.
  Runner Pods (`tuist.dev/runner=true`) always get the guest-writable `status`
  share (`StatusDirForPod`), which carries `runner-rc`, `runner.log` and
  `runner-heartbeat`; they never get a `cache` share.
- Custom volumes use `internal/podagent/custom_volumes*.go` and the shared
  [`runner-cache`](../runner-cache/AGENTS.md) journal, archive and publication code.
  Enable through `runnersFleet.customCacheVolumes.enabled` after validation.
- Requests travel through a per-Pod UID virtio-fs mailbox. Read bounded regular
  files through os.Root; derive node, pod and platform from trusted host state.
  Publish responses by writing `<request>.response.tmp` and hard-linking it to
  `<request>.response`: guests never read a partial response, and an existing
  path (including a guest symlink) is never followed or replaced.
- A running VM's branch image lives only in its share; never stat or open it by
  `images/<use>.img` (absent then) and never give it a second name outside the
  share. Measure and find it with `cachevolumes.APFSBranchFile`/`APFSHasBranch`.
  Evidence: on 2026-10-21 two of three macOS saves failed because the guest's
  open of a hard-linked image was denied after the host's 30-second
  reservation refresh looked the image up by its private name.
- Publication requires API pod absence, stopped Tart VM, guest clean-detach
  proof, APFS verification without attaching the image and server publication eligibility. A webhook
  or terminal pod phase alone never fences writers.
  `verifyCustomImage` also returns the container's in-use bytes, which `Seal`
  compares with the guest's measurement: writes the guest made through its share
  can be lost, and such an image passes fsck (result `incomplete`, see
  `runner-cache/AGENTS.md`).
- Guest images: never pass an image a guest wrote to `hdiutil`, `diskutil` or
  anything else that attaches it. On macOS 27 an attach with `-nomount` still
  makes the kernel's partition and APFS drivers and root's `storagekitd` parse
  the guest's bytes. `internal/guestimage` reads the image format
  the host chose, its partition table and its latest APFS checkpoint with bounded
  file reads, and grows images the same way. `fsck_apfs` runs only on a scratch
  copy of the container's metadata (`<image>.fsck`), in a sandbox that can read
  that file and the system's libraries. The copy leaves out every checkpoint but the
  latest: `fsck_apfs` otherwise falls back to an older one and succeeds when the
  latest is missing blocks, which is how lost writes would pass. The in-use bytes
  equal `diskutil apfs list`'s, which subtracts blocks queued to be freed. The
  reader runs in the agent, so every size and count a guest declares needs a
  limit before it drives a loop, a read or an allocation (the constants in
  `image.go` and `apfs.go`). A file can declare exabytes without holding them, so
  its size is no limit.
  It copies only blocks the space manager marks allocated: APFS leaves freed
  metadata in place, and copying that too grew with every session of a busy
  volume. Write the copy through `scratchFile`: APFS allocates the gaps between
  scattered writes, 50 times the metadata, unless they are punched out again. A
  host short of room (`withRoom`) or time withholds the save (`ErrWithheld`)
  instead of poisoning it or retrying: a failed `Store.Reconcile` also skips the
  cleanup that would make room. ASIF chunks can be partly written: only
  sectors their bitmap marks are on the disk. The reader's tests run on Linux
  with real images in `testdata`; the `test-tart-kubelet-macos` CI job runs the
  sandboxed `fsck_apfs` and attaches grown images.
  The guest side of the clean detach (`tuist-cache-volume --detach-all`, and
  `dispatch-poll.sh` stopping the Tuist CLI's launch agents first) ships in the
  runner image, not with tart-kubelet, so it rolls out with an image release.
- Custom and checkout admission share the quota-bounded APFS filesystem.
  Storage failure goes cold. `--runner-cache-budget-gib` caps the free space
  and capacity they see below the quota (`volume_space.go`), so the budget can
  change without a new volume; APFS cannot change a quota after the volume is
  created. Admission and cache eviction also preserve the host's 15% physical
  free-space floor. Custom admission evicts its own masters first, then idle
  checkout copies (`reclaim`); remeasure actual space after deletion because
  running CoW clones can pin blocks. Never reclaim live branches.
  A background prefetch the server listed for the host gives way first: job
  admission cancels it and drops its reservation (twice its volume size)
  before evicting any master (`displaceSpareLocked`).
  Among custom masters, eviction takes superseded generations and unused spare
  prefetches first and the lineages a running or attaching job holds last
  (`LocalImages.InUse`); see `runner-cache/AGENTS.md`.
- The heartbeat labels the Node `tuist.dev/cache-volume-capacity-gib` with that
  budgeted capacity (`CustomVolumes.CapacityNodeLabels`), and none while the
  cache filesystem is unmounted. The server subtracts the volumes of every job
  with an open runner session here, attached or only predicted, because a job
  reserves its volumes at attach, minutes after dispatch. Dispatch affinity and
  macOS Pod placement prefer this host for a job only while its volumes fit.
- Run `go test -race ./internal/podagent` and shared lifecycle tests. Real APFS
  checks require macOS/hdiutil, which the `test-tart-kubelet-macos` CI job has; its
  `-run` filter names them. Linux CI covers the injected lifecycle tests.
- Migration, rollout and validation: [custom-cache-volumes.md](custom-cache-volumes.md).
- Logs: `logger=custom-cache-volumes` carries `cache phase` (one per
  `Observation`, with the volume's subject fields), `cache master evicted`, and
  `admission cancelled a background prefetch` (the cancelled prefetch's `scope`
  plus the `for_*` subject it made room for), and `removed leftovers from the
  runner-cache root` (`removed`, `freed_bytes`). Fields are listed in [`runner-cache`](../runner-cache/AGENTS.md).
  The `tuist_runner_cache_volume_*` metrics keep only operation/source/result,
  except `tuist_runner_cache_volume_cold_attaches_total{reason}`, which counts
  cold attaches by their bounded cold reason (`unknown` when none was recorded).
  Everything that happened to one volume on a host, from production Pulse's
  `opentelemetry_logs` through the **Tuist Pulse SQL** data source (see
  [`macos-log-shipper`](../macos-log-shipper/AGENTS.md#querying)):

  ```sql
  SELECT timestamp,
    json_get_string(parse_json(body), 'msg') AS msg,
    json_get_string(parse_json(body), 'operation') AS operation,
    json_get_string(parse_json(body), 'reason') AS reason,
    json_get_string(parse_json(body), 'result') AS result,
    json_get_string(parse_json(body), 'pod') AS pod,
    body
  FROM opentelemetry_logs
  WHERE timestamp >= '<start>' AND timestamp < '<end>'
    AND json_get_string(resource_attributes, 'job') = 'tuist-macos-tart-kubelet'
    AND json_get_string(resource_attributes, 'instance') = '<host>'
    AND body LIKE '%<scope>%'
    AND body LIKE '%"logger":"custom-cache-volumes"%'
  ORDER BY timestamp
  ```

  `generation` is in `body`; it may be a number, so read it there rather than
  with `json_get_string`.

  Searching for the 48-hex prefix from a `tuist.dev/cache-volume-<prefix>` node
  label matches the same lines. The Linux agent logs the same fields as JSON
  under `cache volume operation` and `cache master evicted`.

- Custom admission locks cover reservation only, never remote downloads or image
  creation. Count remaining growth for running VMs and recover it from journals.
  Master prefetch runs one download at a time from a bounded, deduplicated queue:
  masters a job asked for but did not get within its 25 seconds first, then the
  custom HEADs the server places on this host (free space, plus the room of idle
  masters of lineages that listing leaves out: `ListMasters` records it and
  `Unlisted` reports it to both custom and checkout pressure eviction, which take
  those first; custom volumes keep an unlisted copy a job used in the last 24 h
  with the listed ones, `UnlistedRetention`),
  in the server's order: `prewarm` (idle volumes several workflow runs used this week)
  before `recent`. `tuist_runner_cache_volume_prefetched_bytes_total{reason}` adds
  the saved head's used bytes for each installed master (`job`, `refresh` for a
  newer HEAD of a local master, `prewarm`, `recent`; an unknown listing reason
  counts as `recent`). Hosts of every environment report it, so filter by `env`.
  Checkout HEADs in the list go to `PrefetchCheckout` (see the checkout notes) and
  are not counted there.
  Jobs never wait on it. It is reserved and joined at stop. Every download runs
  on a thread with throttled disk I/O (`withThrottledIO`, macOS's
  `setiopolicy_np`, what `taskpolicy -b` does for a process), and the server's
  HEADs (`background`) wait while a runner Pod on the host has claimed a job
  (`claimsJob`, as staging does), for up to `customPrefetchJobWaitCap` (20
  minutes); a master a job asked for does not wait. Cached-checkout restores
  get the same (`Checkouts.Throttle`, and `Checkouts.Hold` for the server's
  spare HEADs, retried on the next reconcile). The download and restore
  must write from the calling goroutine for the policy to reach them.
  Evidence: on 2026-11-27 rack hosts prefetched 650 to 1,500 GB a day at 100
  to 400 MB/s, and shards extracted their test products 2 to 4 times slower
  while their host wrote that fast. Unavailable responses
  carry a bounded `reason` and the host logs why; a 425 retried until the
  deadline is `execution_pending`, not `denied`. A Pod waits for GitHub's job
  report once: its first 425 starts one 25-second wait that its checkout and
  later volumes share (`cachevolumes.ExecutionWaits`, also used by the Linux agent), and a request after it asks the server
  once. GitHub can report a job minutes after it started, so a per-volume wait
  only multiplies the delay of a job that runs cold anyway. `CustomVolumes.request` and the
  transfers send server requests through `cachevolumes.DoServer`, which repeats
  them on a dropped connection or a 502-504 inside the same deadline.
  A job never waits for a download. Without its base locally it mounts the newest
  older master of the same lineage (reported as `mounted_generation`), or else an
  empty image marked `.cold` that reports a miss and is withheld from publication
  unless the report response pairs `seal` with `cold_publish: true` (the Store's
  `publish` action); either way its base is queued. A superseded master stays until its successor is local,
  and one used in the last day queues that successor (`LocalImages.Replace`).
  An unchanged branch of its own base reinstalls that master if admission
  evicted it during the job (see `runner-cache/AGENTS.md`).
  The host maximum is `--custom-cache-max-volume-gb` (100 GB by default, 135 at
  most, env
  `TART_KUBELET_CUSTOM_CACHE_MAX_VOLUME_GB`), sent as `max_volume_bytes` with every
  authorization alongside the guest's valid `requested_volume_bytes`; a 507 is
  reason `capacity`. Reserve what the job is expected to write
  (`Identity.ExpectedBytes`, capped at `Identity.VolumeBytes`, 20 GB when the
  server sends none) for every attach, and the rest of it for a running VM, not
  the capacity: on 2026-10-21 six volumes of one job asked for 130 GB of a 240 GiB
  rack cache disk while holding under 25 GB, and jobs ran cold for "no room".
  Jobs can then write past their reservations: the gap between the budget and
  the APFS quota is the safeguard, so keep the budget well below the quota.
  `relieve` evicts idle custom masters once reservations no longer fit, and
  `notePressure` marks running branches `.pressure` (withheld, never published)
  with under 2 GB left before the quota or the host disk is full. See
  [custom-cache-volumes.md](custom-cache-volumes.md).
  For prefetch, which also
  holds the archive, twice `HeadSizeBytes` (twice the capacity when the head size
  is unknown), in both the shared-filesystem check (`reserveBytes`/`reserveSpare`)
  and the custom reservation (`customAdmissionBytes`): if they disagree, the
  second rejects what the first admitted. A warm copy smaller than its capacity
  is grown as a file (`growCustomImage`) before exposure; never attach it on
  the host to grow it. The guest grows the APFS container. Prefetch downloads
  into `staging/` without the lineage lock, and
  maintenance asks for HEADs before taking it; keep network calls out of that lock.
- Expose mailboxes while the filesystem is mounted, independently of worker
  readiness. Create pod directories before owner records and serialize owner GC.
- Publication/reclamation runs independently of bounded per-pod mailbox workers.
  Join workers before closing the store, preserve in-flight admission reservations
  during recovery scans, and never hold the global store lock across writer-fence
  API calls. Slow publication or restoration must not starve another guest.

- A runner guest that writes `logd-wedged` into its status share is stopped by
  the host (`stopWedgedGuest`), in the background, and its runner is published
  terminated with reason `LogdWedged` and exit code 1. The guest restarts a
  wedged logd itself (`infra/runner-image/logd-watchdog.sh`) and writes the
  file only when that fails. It cannot halt itself then, so without the stop
  its job hangs until the job's timeout and the VM keeps its host after that. Find them in
  production Pulse's `opentelemetry_logs` with
  `json_get_string(resource_attributes, 'job') = 'tuist-macos-tart-kubelet' AND body LIKE '%wedged logd%'`.

- A runner guest writes how its claim's `select-xcode.sh select` went
  (`selected`, `missing` or `failed`) to `xcode-selection` in its status
  share. When the VM exits, before the share is deleted, the host counts it as
  `tart_kubelet_runner_xcode_selection_total{pool,result}`
  (`recordXcodeSelection`); any other content, or a symlink, FIFO or directory,
  is ignored like the other guest status files. `missing` or `failed` after a
  runner image release means the image lacks an Xcode its pool promises.

- A GitHub runner's start after its claim is logged at teardown as `runner job
  start` (`boot_timing.go`): `claimedToListener`, `listenerToJobMessage` (the
  Listener's `MessageReceived` job request, so a long one is GitHub late to send
  the job), `jobMessageToJobStarted` (this VM late to run it) and
  `claimedToJobStarted`. The claim is the `claimed` heartbeat's mtime; the rest
  are `boot-listener`, `boot-job-message` and `boot-job-started` markers
  `dispatch-poll.sh` and its job-started hook write. An image without them logs
  nothing.

- Readiness: without a `readinessProbe`, a Pod is Ready once its VM has an IP
  (customer runner Pods stay here). An `httpGet`/`tcpSocket` probe runs in
  `internal/podagent/readiness.go` on its own goroutine against the guest IP
  (`httpGet.host` ignored, timeout capped at 10s, kubelet threshold
  semantics). `podStatus` only reads the cached result; transitions
  re-enqueue the Pod. `exec`/`grpc` probes fall back to VM-IP readiness with
  a Warning event. Deletion cancels the prober without waiting. A new prober
  seeds from the Pod's published readiness for the same VM so a tart-kubelet
  restart does not flap Ready. A wrong probe stalls rollouts and PDBs, so
  probes stay opt-in per PodSpec.

- Cached checkouts (spec #99) are custom volumes with the reserved key
  `checkout`, written only by the host. The populator is the shared
  `cachevolumes.Checkouts` (`infra/runner-cache/checkout.go`, with
  `APFSCheckoutImages`); it keeps one master per (scope, clear generation) under
  `<custom root>/checkouts` with real git and a pinned, checksum-verified git-lfs
  that `checkout_git_lfs.go` installs into `checkouts/.bin`; the host needs the Command Line Tools (bootstrap installs
  them) and otherwise leaves checkouts off. The host never fetches from GitHub.
  After the job the guest writes `checkout-export/` (pack, head, shallow, LFS
  objects) into its share; `collectCheckout` moves it to `checkouts/.incoming/`
  when the pod's share is cleaned, only for a pod the host granted a checkout,
  and only a real directory. Never mount guest APFS for this. Everything in an
  export is untrusted (runner-cache `checkout_export.go`): read through `os.Root` without
  following links and bounded, the pack goes through `git index-pack --strict`
  after the shallow boundary is recorded, LFS objects are hashed against their
  names, and the host writes the working tree and the index itself. Only LFS
  objects the exported commit references are kept, an export is capped at half
  an image (and 200,000 LFS entries), and a build reserves twice its size. A
  master's tip only moves to a default-branch job's commit (`default_branch_job`
  is the server's verified `trusted`, never the branch name) whose LFS objects
  are all present: its tree is handed to every later job, and a pointer left in
  it would be served as the file. While the lineage has no HEAD
  (`base_generation` 0), a job with `may_start_master` (a same-repository writer
  branch its profile saves from; never forks or pull_request_target) may also
  start the master at its own verified commit, or at its pull request's test
  merge of it (two parents, one of them that commit); once a master exists, its
  exports only add objects. Branches stay
  `refs/remotes/origin/*` (actions/checkout deletes local branches before
  fetching) and job commits live under `refs/tuist/recent/*`. Wait past the
  smudged files' mtimes before the final `update-index --really-refresh`: racily
  clean LFS entries turn back into pointers in a guest that has not configured
  the LFS filter.
- A master whose tip moved (a default-branch commit, or a started lineage) is
  published under the job's use (`Checkouts.Transfer`, bounded by the checkout capacity, not the custom
  one); a cold host with a HEAD restores it in the background instead, and the
  prefetch poller restores the checkout HEADs the server places on this host
  ahead of any job (`PrefetchCheckout`, a `Spare` restore from free space only). A cold
  answer journals no branch and reports the use deleted at once. A host without
  working git answers `denied`, so guests do not export. `Track` maps the
  server's stable `volume_key` to the current scope and drops the previous
  scope's copies after a clear. Custom-volume admission evicts idle checkout
  copies before refusing. Pressure eviction skips masters with a live or attaching
  clone (`Checkouts.InUse = Store.InUse`).
- A guest asks with `{"checkout": true}` in the mailbox (15 s budget); the host
  allocates through `/checkout`, marks the identity `Kind: checkout` itself,
  strips the HEAD fields (the branch is a clone of this host's master) and seeds
  the branch from the master (`APFSImages.Seed`), never an empty image.
  Checkout branches are never publishable. Builds reserve disk through the
  custom admission (`checkoutReserved`) and evict LRU checkout masters only when
  that can make the room; a build refused for room is retried every reconcile
  for an hour.
  Run the real-tools test with `TUIST_CHECKOUT_E2E=1 go test -run CheckoutMasterEndToEnd .` in
  `infra/runner-cache`; the podagent tests cover the mailbox and collection.

## GitHub Actions cache

- With `--actions-cache-store` (and custom cache volumes on), `ActionsCache`
  (`internal/podagent/actions_cache.go`) runs `runner-cache`'s
  `ActionsCache` for this host's runner VMs on :8090, the way the Linux agent
  does for its node's Pods. Guests reach it on the vmnet gateway
  (`http://192.168.64.1:8090`, handed to runner Pods as
  `TUIST_ACTIONS_CACHE_URL`), which the VM guard passes ahead of its drop to
  the host. The listener binds every address, because the bridge exists only
  while a VM runs, so it answers only `192.168.64.0/22`.
- A request's caller is the running runner Pod on this Node whose PodIP (the
  VM's address) is the source. Uploads stage under `actions-cache/` on the
  runner cache volume, above a 20 GiB reserve; the server signs the store's
  URLs for the host's site entrance.
- With `--vm-network-guard=enforce`, that VM must also be pinned to the address
  (below). Any other caller is unknown, and its job uses GitHub's cache.
- The operator sets the flag per site from `rackFleet.actionsCacheStore` and
  `rackFleet.sites.<site>.actionsCacheStore`, only on hosts the env owns: a
  lent host's jobs belong to another env's server.

## VM network guard

vmnet puts every VM of a host on one bridge and filters no source address, so a
VM can take a sibling's. `internal/guestnet` pins each port with
`--vm-network-guard` (`off`, `observe`, `enforce`, `replace`; the chart's
`rackFleet.vmNetworkGuard`, by host).

- Four bridge settings and a permanent ARP entry work together, because macOS's
  `hostfilter` never checks the IPv4 source. The package comment says what each
  one closes. Do not drop one without rerunning the takeover tests on a Mac.
- Whether an address is pinned is read from `ifconfig` and `arp` every time, so
  a reused port name or a restart cannot leave a stale answer. Which port a VM
  booted on is kept in memory, and only decides who gets a new address. A
  runner VM started again first gets a new MAC, which no sibling can have learned.
- An address is pinned once and never moved: the lease file it comes from can
  be influenced by a guest. A VM whose address changes loses its IPv4 network
  (`address_changed`), so alert on it.
- Sandbox VMs share the bridge, so their MACs are pinned too, without an
  address. A runner VM adopted before its port was pinned gets none either.
- The ARP entry must be scoped to the bridge: the host prefers the scoped ones it
  learns, which any guest can change, over an unscoped permanent one.
- `off` and `observe` first delete the ARP entries an enforcing run left, which
  would otherwise cut off a later VM. That is their only change to the host.
- Before moving a host from `observe` to `enforce`, check that
  `tuist_vm_network_guard_ports` counts every VM as `ready`. That means only that
  the guard knows whose port it is and that the port is private. It does not show
  that macOS accepts the settings or that the VM would get its address: an adopted
  VM, one sharing its MAC, and one beside a silent port do not. Enforcing, a booted
  runner VM reads `pinned` and a sandbox `mac_only`. An `unattributed` port
  keeps VMs started before it appeared from getting an address, and their jobs
  on GitHub's cache. Alert when one lasts over two minutes.
- macOS's DHCP server gives a new VM an address another VM uses when its lease
  list (`/var/db/dhcpd_leases`) has the address twice
  (`tuist_vm_dhcp_duplicate_addresses`). Enforcing, the new VM reads
  `address_conflict` and has no network until the other one stops. In `replace`
  mode, which is `enforce` in every other way, the guard has it replaced after
  30 s (`Guard.Replace`, `Reconciler.ReplaceConflicted`): the host stops the VM
  and the runners-controller starts another. Only a runner whose
  guest reports that it is polling and that its first requests did not connect is
  stopped, and only one for as long as the same VM holds the address, because the
  next VM may be given it too. The alert `runner-macos-address-conflict-prod`
  covers a conflict that outlasts that. Neither sees one that was going on when
  the agent restarted: the adopted VM has no known address, reads `mac_only`, and
  waits for the other VM to stop.
- Until a VM being replaced is gone, the guard gives it no address and keeps the
  other VM's ARP entry, even if that VM stops first. Without both it would get a
  network and could take a job while it is being stopped.
- Do not delete such a Pod from the host: its ServiceAccount is only cleaned up
  when the runners-controller reaps the finished Pod.
- Roll back by setting `off`, not by deploying an older binary, which leaves the
  ARP entries behind.

## Node access

A host is internet-facing, so its identity reaches only what its own Pods use
(see the header of `infra/helm/tuist/templates/tart-kubelet-rbac.yaml`). It
authenticates as `tart-kubelet-<node>` with a TokenRequest token, not a
long-lived Secret: the operator pushes a fresh one inline in the kubeconfig,
whose `tokenFile` (`/etc/tart-kubelet/token`) `internal/nodecred` seeds at start
and replaces once a day (or at half its life, if sooner) with a token of the
same lifetime the operator chose (`--node-credential-ttl`, 7 days by default).
A pushed token whose issuer or subject differs from the file's (a rack host
taken over from another cluster) always replaces it. client-go re-reads the
file every minute, so rotation needs no restart. The Node's
`tuist.dev/kubelet-credential=token-request` label tells the operator it can
delete the host's legacy token Secret.

- Secrets and ConfigMaps are readable only by name, and only those the env of
  macOS Pods (`nodeSelector` `kubernetes.io/os=darwin`) bound to this Node
  names; ServiceAccount tokens only for those Pods' accounts and bound to one of
  those Pods (the `tuist-bind-token` verb the controller grants per Pod, which
  the chart's policy checks). The CAPI provider's node access controller
  grants them when a Pod binds, so the first reconcile can see a 403: the Pod
  stays Pending `WaitingForNodeAccess` and is retried after 2 s, doubling up to
  30 s while the 403 lasts. The cache-volume agent's token is bound to the
  host's own Node instead: the server grants a cache request only for the node
  its token names. Never list or
  watch Secrets, and never read a Secret or ConfigMap a Pod does not name.
- ConfigMaps tart-kubelet lists itself (golden budgets, upcoming runner
  images) must live in the runner namespace (`--custom-cache-namespace`), the
  only namespace whose ConfigMaps a host may list.
- The only Pods a host may create are the sandbox service's reservations: in
  the sandbox namespace, on its own Node, naming no Secret, ConfigMap, volume
  or token. A new Pod a host creates must fit that, or the admission policy in
  the chart has to change with it.
- A host writes only its own Node, as NodeRestriction holds a real kubelet. It
  may set `kubernetes.io/os=darwin`, `kubernetes.io/arch`, its own
  `kubernetes.io/hostname` and `tuist.dev/*` labels, with `tuist.dev/fleet` only
  the fleet the operator registered it in (`nodefleets`/`tuist-register` in its
  self Role), and add or remove only the `tuist.dev/macos` and
  `tuist.dev/prewarming` taints; `tuist.dev/macos` must stay. Every other
  label and taint, and the cordon, belong to other controllers and must be
  written back unchanged. A new Node label or taint tart-kubelet manages must
  fit that, or the policy has to change with it.

## macOS sandboxes

For flag-controlled native sandbox placement, capacity, recovery and rollout,
read [macOS sandbox operation](macos-sandboxes.md). Pods and RunnerPools
labelled `tuist.dev/macos-sandbox-warm=true` belong to the sandbox service:
podagent, the prewarmer and image GC must never launch or stage them as CI.
Keep sandbox save/restore work outside the single Pod reconcile worker, and never
treat a suspend CLI exit or snapshot file alone as released capacity.

## Tart versions

The operator installs Tart in place (see
[`macos-host-bootstrap/AGENTS.md`](../macos-host-bootstrap/AGENTS.md)), so a host
runs VMs started by the previous version beside new invocations of the current
one, and a fleet runs mixed versions while a release rolls. tart-kubelet must
work against every release the operator image carries (`TART_RELEASES` in
`cluster-api-provider-tuist/Dockerfile`).

What tart-kubelet relies on, checked from 2.32.1 to 2.41.1:

- VM directories: a standalone VM is `config.json`, `disk.img` and `nvram.bin`
  in both, and running is a `fcntl` lock on `config.json` in both. Existing
  goldens, clones and OCI cache entries are reused after an upgrade, not
  re-pulled, and `tart stop`/`delete` from either version manage the other's
  VMs. 2.36 adds stacked layouts (`manifest.json` + `overlay.asif`), and 2.32
  cannot read one, so rolling back below 2.36 is only safe while no host holds
  one. Rack pools run stacked runner images when `rackFleet.runners
  .stackedImages` is on (see `infra/runner-image/AGENTS.md`). tart-kubelet
  handles them with the same pull, clone and run: the golden and each job VM
  are a manifest and an overlay, and the read-only base sits once in Tart's
  content store (`~/.tart/cache/content`). Deleting a local VM leaves the
  store alone, so the GC runs `tart prune --gc` after it reaps a golden, and
  before it re-measures free space under disk pressure.
- The macOS sandbox store is seeded from the CI store's files (`macosandbox/seed.go`):
  a cached image is `cache/OCIs/<host, ':' as %3A>/<repository>/sha256:<hex>/`
  (`config.json`, `nvram.bin`, `manifest.json`; `disk.img` when standalone),
  its manifest names each stacked disk file by the
  `org.cirruslabs.tart.disk-file-content-digest` layer annotation, the file is
  `cache/content/sha256/<hex>`, and `prune --gc` deletes content under an
  exclusive `flock` on `cache/content/.gc.lock`. `tart get` opens only local
  VMs; a cached image is found in `tart list`. A Tart release that changes
  any of this makes seeding fall back to a pull. The store's image collector
  (`collectImages` in `macosandbox/disk.go`) relies on `tart delete <image>`
  running the same collection as `prune --gc`, which spares content a local
  VM's manifest names and removes every digest record without an
  `.explicitly-pulled` file that no tag links to; it writes that file into
  each record it keeps before deleting anything.
- `tart run` stays a foreground process for the life of the VM, so the
  `Setsid` launch and the `pgrep` liveness check are unchanged.
- JSON: `list` and `get` print humanized sizes in text output only (2.36). JSON
  keeps `Size` numeric in `list` and a quoted decimal in `get`, and `Disk` may
  be `null` (2.39). `VM` decodes all of them (`TestVMUnmarshalAcrossTartVersions`).
- `clone` refuses an existing destination without `--overwrite` from 2.40.1,
  even one too incomplete for `tart delete` to remove, and older releases reject
  the flag. `CloneFrom` retries with it only after that refusal.
- `run --no-audio` (both releases) gives the guest only Tart's null speaker.
  Without it, a non-suspendable VM's sound device is bridged to the host's
  CoreAudio (`VZHostAudioInputStreamSource`/`OutputStreamSink`), and runner
  guests' `AVAudioPlayer.prepareToPlay()` blocked about 270 s in
  `_TellServerAboutStreamUsage` (a customer job, 2026-11-26). Sandboxes never had the
  bridge, because `--suspendable` drops it.
- `list` sizes every entry it prints, and upstream sizes a plain-ASIF disk
  (the macOS 27 Golden Gate Xcode bases and their non-stacked clones) with
  `diskutil image info`. On macOS 27 each such call leaves APFS containers in
  the kernel that are never freed, so a host listing a cached Golden Gate base
  every few seconds wired most of its memory. Paths that run often use
  `ListLocal` (`list --source local`, in every release); 2.41.1-tuist.5 reads
  ASIF sizes with DiskImageKit instead (`infra/tart-build`).
- `pull --insecure` and image references naming a `host:port` registry, which
  the rack's image cache needs, behave the same.

The Node reports the Tart the host runs as its container runtime version
(`tart://2.41.1`, the CONTAINER-RUNTIME column of `kubectl get nodes -o wide`).

## Processor deletion drain

Pods annotated `tuist.dev/graceful-drain: xcresult-v1` also receive the per-VM
status share. Before teardown the Pod controller writes the Pod UID to
`drain-request`, then requeues until a bounded regular `drain-complete` file
contains that UID. Missing/unsafe files hold the VM and finalizer; an expired
grace period is not acknowledgement. Explicit zero-grace deletion bypasses this
gate. Keep the request durable across kubelet recovery, never wait inside the
single reconcile worker, and never accept another Pod's acknowledgement. See
[host maintenance](../cluster-api-provider-tuist/scaleway-os-maintenance.md).
