| `BLOB_CACHE_GIB` | `0` | Node cache of remote-execution input blobs under `DATA_DIR/blobs`, kept across restarts; see "Guest to host: blob cache". It comes out of `DISK_BUDGET_GIB`: the daemon reports the budget less the cache, so placement never counts on the cache's bytes, and refuses to start unless the cache is smaller. Its usage is reported in `disk.templates_bytes`. `0` disables it. || `BLOB_CACHE_GIB` | `0` | Node cache of remote-execution input blobs under `DATA_DIR/blobs`, kept across restarts and counted in `disk.templates_bytes`; see "Guest to host: blob cache". `0` disables it. |
# sandboxd

Per-node daemon that runs Firecracker microVM sandboxes for coding-agent
sessions on the Linux bare-metal fleet. One sandbox is one persistent VM per
agent session: created from a golden template snapshot, paused to local NVMe
when the session goes idle, resumed when the next turn arrives. The first
consumer is Claude Managed Agents `self_hosted` environments: Anthropic runs
the agent loop, the Tuist server claims work items from the environment's
queue and routes each session to its sandbox, and a worker inside the VM
executes the bash and file tools.

GitHub Actions runners stay on Kata (`infra/runners-controller`); sandboxd is
a separate substrate on the same nodes. The DaemonSet Pod starts at
`sandboxes.memoryGiB` (request equals limit) under a PriorityClass
with `preemptionPolicy: Never`: runner Pods carry no priority and become
job-owning in place, so the daemon must never evict one. On a full node it
waits, first in the scheduling queue, for a job to finish. `memoryGiB` defaults
to 1 GiB, which holds the daemon and a template build but no sandbox, so a node
gives sandboxes nothing until one needs memory; the server then grows the Pod in
place up to `sandboxes.maxMemoryGiB` (see "Server side").

## Pieces

| Piece | Where | Runs as |
|---|---|---|
| `sandboxd` | `infra/sandboxd` (Go) | privileged DaemonSet Pod in `tuist-sandboxes` on nodes selected by `sandboxes.nodePools` |
| template image | `infra/sandbox-image` (Dockerfile) | init container of the separate template installer DaemonSet (`<name>-template`); copies `vmlinux` + `rootfs.ext4` onto the node and names the tag in the template's `current` file |
| `sbx-init` | `infra/sandbox-image/cmd/sbx-init` (Go) | PID 1 inside the guest |
| `sbx-agent` | `infra/sandbox-image/cmd/sbx-agent` (Go) | vsock server inside the guest; exec, files, time |
| `sbx-worker` | `infra/sandbox-image/cmd/sbx-worker` (Go) | Anthropic SDK `EnvironmentWorker.HandleItem` inside the guest, one process per residency |
| control plane | `server/lib/tuist/sandboxes` (Elixir) | `Tuist.Sandboxes` context, node connections, Anthropic work-queue poller, pause scheduling, account API |

## Node layout

Everything lives under `/data/sandboxes` on the node (`/data` is XFS with
reflink, so rootfs clones are instant copy-on-write):

```
/data/sandboxes/templates/<name>/current
                      the tag the installer completed last
/data/sandboxes/templates/<name>/<tag>/
  vmlinux             kernel from the template image
  initrd, tools.ext4  optional initramfs and read-only tools drive (TOOLS_DRIVE)
  rootfs.ext4         pristine rootfs from the template image
  metadata.json       {name, tag, kernel, built_at}
  shapes/<vcpus>x<memory_mb>/
    rootfs.boot.ext4  rootfs as it was when this shape's snapshot was taken
    memfile           guest memory at the snapshot
    snapshot          Firecracker vmstate at the snapshot
    metadata.json     {name, tag, vcpus, memory_mb, kernel, firecracker_version, built_at, tools_drive, tools_pmem}
    ready             present once the snapshot is complete
/data/sandboxes/jail/firecracker/<sandbox_id>/root/
  vmlinux             hard link to the template kernel
  initrd, tools.ext4  hard links to the template's, when it boots through the tools drive
  rootfs.ext4         reflink clone of rootfs.boot.ext4
  workspace.ext4      sparse raw ext4 mounted at /workspace in the guest
  cache.ext4          optional private reflink clone of a CACHE_IMAGE_DIR image, the guest's /dev/vdc
  mem                 hard link to the template memfile, replaced by the sandbox's own memory file on the first pause
  snapshot            template vmstate, replaced on the first pause
  run/firecracker.socket, v.sock
  firecracker.log     Firecracker and guest console output, drained through a pipe and started over past 8 MiB
  metadata.json       {id, template, tag, vcpus, memory_mb, state, generation, firecracker_version, disks_synced, rootfs_grow_pending}
/data/sandboxes/snapshots/<snapshot_id>/
  vmlinux             hard link to the kernel the source sandbox booted
  initrd, tools.ext4  hard links to the source sandbox's, when it has them
  rootfs.ext4         reflink clone of the source sandbox's rootfs
  workspace.ext4      reflink clone of the source sandbox's workspace
  rootfs.archive.ws   the source's rootfs working set from its last boot from an archive, if any
  mem, snapshot       reflinks of the source's memory image and vmstate (save_disks memory), if any
  mem.ws              the chunks the source's last resume touched, with mem
  disk-snapshot.json  {id, template, tag, workspace_gb, source_sandbox, created_at, memory?}
/data/sandboxes/blobs/<scope>/<sha256>-<size>
                      remote-execution input blobs (BLOB_CACHE_GIB), kept across restarts
<CACHE_IMAGE_DIR>/rc-<scope digest>-<generation>
                      runner-cache masters copied for cache grants (CACHE_IMAGES_GIB), least
                      recently used first past the budget, removed CACHE_IMAGES_TTL after
                      their last use; unfinished .copy-* files are removed at startup
/data/sandboxes/checkouts/<key digest>.ext4, <key digest>.json
                      prepared checkout workspaces (CHECKOUT_WORKSPACES_GIB); unfinished
                      .build-* directories are removed at startup
```

The jail directory is the jailer's chroot, so every sandbox sees the same
paths (`/vmlinux`, `/rootfs.ext4`, `/workspace.ext4`, `/mem`, `/snapshot`) and
one template snapshot restores into any sandbox directory. Snapshots record
absolute drive paths and a drive cannot be swapped between load and resume;
identical in-jail paths are what make the template shareable.

## Template snapshot

The template image ships a kernel and a pristine rootfs. The daemon builds
snapshots on the node it runs on, because Firecracker snapshots are tied to
the CPU model and Firecracker version, and one snapshot per shape, because a
snapshot fixes the vCPU count and memory size. A shape's snapshot is built
lazily by the first `create` that needs it (and eagerly at startup for the
shapes in `PREBUILD_SHAPES`): reflink `rootfs.ext4` to `rootfs.boot.ext4`,
attach an empty sparse workspace disk, boot with the shape, wait for
`sbx-agent` to answer `ping` over vsock, pause, take a full snapshot into
`memfile` + `snapshot`, kill the VM and write `ready`. The booted rootfs is
kept as the clone source because the guest's page cache in `memfile` matches
that disk, not the pristine one. The template VM is never resumed. The guest
does not mount the workspace disk at template time; `create` formats and
mounts the sandbox's own disk after the restore (see `configure`).

Boot args: `console=ttyS0 reboot=k panic=1 pci=off root=/dev/vda rw
rootfstype=ext4 init=/sbin/sbx-init sbx.dns=<ip,ip> sbx.hostname=sandbox`.
The DNS list is the daemon Pod's own resolvers (cluster DNS), so guests
resolve both cluster Services and public names through the pod's NAT.

A shape snapshot records the Firecracker version that took it, and startup
removes shapes another version took, since that version cannot load them; the
next create rebuilds them. Restored guests keep the boot args baked into their
memory image until they cold boot.

## Sandbox lifecycle on the node

- `create {sandbox_id, template, vcpus, memory_mb, workspace_gb, hostname}`:
  make the jail dir, hard link `vmlinux` and `mem`, reflink `rootfs.ext4`,
  create a sparse unformatted `workspace.ext4`, set up the network namespace,
  spawn the jailer + Firecracker, `PUT /snapshot/load` with the shape's
  vmstate and the `File` memory backend (`resume_vm: true`), then over vsock
  `set_time`, `configure {hostname, dns, format_workspace: true}` (the guest
  flushes the block device's cached sectors, formats `/dev/vdb` and mounts it
  at `/workspace`) and `ping`. Reports `boot_ms`.
- `pause {sandbox_id}`: refuse if a worker or exec is still running, and
  from then on refuse new execs and workers until the pause ends. `PATCH
  /vm Paused`, `PUT /snapshot/create` (Full) into `mem.new` + `snapshot.new`,
  kill Firecracker, tear down the netns, rename over `mem` and `snapshot`.
  Reports `snapshot_ms` and `mem_bytes`. If Firecracker does not die the
  sandbox moves to `error` (`sandbox_died`); if the renames fail it becomes
  `paused` with `cold_boot` set. A `PATCH /vm` unanswered for a minute
  (`wedgedAPITimeout`) means Firecracker's main thread, which also serves
  vsock, is stuck: the daemon logs `guest stall diagnostics`, kills the VM
  and reports it dead as `firecracker exited: killed by sandboxd…` (cause
  `wedged`), which the server recovers into a cold boot at its next use.
  Two production VMs stuck that way failed every pause for hours on
  2026-12-19, until a rollout killed them.
- `resume {sandbox_id}`: recreate the netns with the same tap name and
  addresses, spawn jailer + Firecracker, `PUT /snapshot/load` with the
  sandbox's own `mem` (`File` backend, `resume_vm: true`; with
  `UFFD_RESUMES`, served from it through userfaultfd, with the fill of the
  rest held until the resume answers so the guest's faults do not queue
  behind it on the disk), then `set_time`,
  `configure` (flushes ARP) and `ping`. Reports `restore_ms`. Resuming a
  sandbox that is already running succeeds without doing anything, so a
  retried resume whose first answer was lost is harmless. A restore that
  fails after the load resumed the guest (an image of a hung guest whose
  agent never answers) sets `cold_boot` and cold boots the disks in the
  same command: the killed guest may have written them, so the image is
  never loaded again. When that Firecracker does not die, the sandbox moves
  to `error` (`sandbox_died`) instead, as a pause does: a second VM on the
  disks it may still write would corrupt them.
  A guest that filled its own root disk fails `configure` writing
  `/etc/hostname` (older agents stop there). That alone never fails the
  resume or cold boot: the daemon logs `guest root filesystem is full` and
  flushes the guest's neighbours and mounts `/workspace` itself with an exec
  (`finishConfigure` in `internal/sandbox/rootfs.go`), so the user gets the
  sandbox back to free space. Failing it cold booted the sandbox, every
  later resume failed the same way, and the expiry archive retried it every
  six minutes (production, 2026-11-30).
- Rootfs growth (`internal/sandbox/rootfs.go`): a sandbox keeps the rootfs
  it was created with, so after every `resume` and every create that cold
  boots its own disks (disk snapshot, archive), a rootfs smaller than the
  largest rootfs of its template's tags on the node is extended to it
  (sparse, refusing a planted symlink). That is the size the server reserves
  for it (`templates[].rootfs_bytes`), so growth takes no more of the disk
  budget. Then `PATCH /drives/rootfs` makes Firecracker re-read the size and
  notify the guest, which also covers a memory restore whose guest cached
  the old capacity, and an exec waits for `/dev/vda` to show it and runs
  `resize2fs /dev/vda` online. It is an exec, not an agent op, because an
  old sandbox runs the `sbx-agent` of its own rootfs. A failure never fails
  the call: `rootfs_grow_pending` in the metadata keeps it for the next
  resume. Disks still arriving from an archive (lazy) wait for a later
  resume. The guest's lazy inode-table init then writes about 2 MiB of zeros
  per 128 MiB added (128 MiB for 12 to 20 GiB), inside the ceiling.
- `pause {sandbox_id, sync_disks: true}` first runs `/bin/sync` in the
  guest and records `disks_synced` in the metadata (cleared by the next
  resume), so the disks alone hold everything written. A failed sync still
  pauses and leaves the flag unset.
- `save_disks {sandbox_id, snapshot_id}`: refuse unless the sandbox is
  paused with `disks_synced`; hard link its kernel and reflink its rootfs
  and workspace into `snapshots/.tmp-<id>`, write `disk-snapshot.json`,
  fsync, and rename over `snapshots/<id>`. No memory is kept unless
  `memory` is set: then the sandbox's `mem`, `snapshot` and `mem.ws` are
  reflinked too, and `disk-snapshot.json` records `memory {vcpus,
  memory_mb, firecracker_version, compat, cache_placeholder}`. That
  refuses (`sandbox has no current memory image`) a sandbox that boots
  cold next, whose image another Firecracker wrote, or that has a cache
  image mounted. The answer carries `memory_bytes`, what the image
  allocates, and `hello` and `report` give such a snapshot's `vcpus` and
  `memory_mb`. Hello's `memory_snapshots` says the daemon takes it.
  Startup removes `.tmp-*` leftovers. `delete_disks {snapshot_id}` removes the
  directory and succeeds when it is absent. `hello` and `report` list the
  snapshots under `disk_snapshots`; the disk report counts their exclusive
  bytes as `snapshots_bytes`. macOS hosts implement these differently
  (`infra/tart-kubelet/macos-sandboxes.md`, "Disk snapshots"): they also
  answer `bytes` from `save_disks` and per snapshot.
- `create {..., from_disk_snapshot}`: link the snapshot's kernel and
  reflink its disks into the jail instead of the template's (the template
  name and workspace size must match the snapshot), then cold boot like a
  `cold_boot` resume. No template shape snapshot is needed, and the guest
  keeps its workspace. The first pause writes the sandbox's own memory
  image. With `TOOLS_DRIVE`, `rootfs_source` (the server's record of the
  snapshot's rootfs) equal to the `rootfs_source` the node's current
  template of that name reports (`templates[]`, from its `metadata.json`)
  replaces the snapshot's kernel, initramfs and tools drive with that
  template's and gives the sandbox its tag, so the guest runs the current
  binaries on the saved rootfs (`adoptCurrentBoot`). A create from an
  archive without memory does the same; one with memory keeps its kernel.
  `archive_disks` of a snapshot saved with memory uploads the image ahead
  of the disks, as `archive` does, so a create from the archive on a node
  with the same `snapshot_compat` restores it warm (`memory_restored`);
  `copy_disks` (which needs the snapshot's `memory_mb` for the image's
  index) keeps the disks only.
  A snapshot saved with memory is cloned with its memory too when the
  create asks for its shape, no cache image or grant, and this node's
  Firecracker version and `snapshot_compat` match the ones it recorded,
  all under the snapshot lock so the image always belongs to the disks
  (`createFromSnapshotMemory`). The guest then restores like a `resume`
  (through userfaultfd with `UFFD_RESUMES`, prefetching `mem.ws`), keeps
  its processes, kernel and boot files, takes the new sandbox's hostname
  and clock, keeps its mounted workspace, and the answer says
  `memory_restored`. Otherwise, or when Firecracker refuses the image or
  the guest ran from it and then failed, the disks cold boot as above:
  the save synced them. Forks share whatever their source held in memory,
  random state its processes seeded included; the kernel's generator is
  reseeded only through Firecracker's VM generation ID, when the guest
  kernel supports it (`validate-memory-snapshot.sh` checks it).
- `archive {sandbox_id, part_size, part_urls, memory, lazy_disks, background}`: refuse unless the
  sandbox is paused with `disks_synced`, so a cold restore of the disks
  alone is always possible, or its current memory image travels with it
  (below), which holds what the guest had not synced: the header then says
  `disks_synced: false`, and a `create` from it on a node of another
  snapshot compatibility fails instead of cold booting; stream `vmlinux`, `rootfs.ext4` and
  `workspace.ext4` as one zstd object (`pkg/archive`: magic `SBXARC1`, a JSON
  header, file records with data blocks at their offsets, holes and
  zero runs left out by `runner-cache/sparse`, shared with runner cache
  masters; a data record never exceeds 1 MiB, which older readers require) cut into `part_size` parts, each PUT to the next
  presigned UploadPart URL (two parts in memory at most, three attempts per
  part). With `memory` and a current memory image (not `cold_boot`,
  written by this Firecracker, and the node's snapshot compatibility known), the object
  starts with the image's non-zero 2 MiB chunks, each a zstd frame in a
  skippable frame, and the disk stream after them also carries the VM
  state and the chunks' index (`pkg/archive/memory.go`). With
  `lazy_disks` too, `rootfs.ext4` and `workspace.ext4` follow the memory as
  chunks the same way (chunks in holes left out), and the disk stream holds
  their indexes (`<disk>.index`) instead of the disks. Answers the
  parts' ETags, the object's `bytes` and `sha256`, `stored_bytes` and
  `disks_synced`, and with memory the disk stream's `tail_offset` and
  `tail_sha256`, the node's `compat`, `memory_bytes` and `lazy_disks`.
  Hello's `lazy_disks` says the daemon restores such archives. With
  `seal {key, id}` (Hello's `sealed_archives` says the daemon takes it) the
  memory and lazy-disk chunks and the disk stream are sealed with
  `archive.Seal` (`pkg/archive/seal.go`: AES-256-GCM under HKDF keys of
  `key`; `id` is the archive's own ID, which survives an offload), so the
  object holds no plaintext; the answer then says `sealed: true`, and every
  later read (`create`/`copy_disks` `from_archive`, lazy disks, warm memory)
  needs the same `seal`, failing with `archive.ErrInvalid` without it or
  with another key or ID. `archive_disks` takes `seal` the same way. With
  `background` (the server's early upload of a paused Orb whose jail it
  keeps as a cache) the parts are paced to `BACKGROUND_ARCHIVE_MIB_PER_SECOND`
  (default 100, `archive.Uploader.Pace`), and each part waits while a restore
  on the node downloads its archive or faults its memory in from the store
  (`Manager.restoreStreaming`, `archive.Uploader.YieldTo`), at most 10
  minutes in all, logged as `yielded` on `sandbox archived`. The pace alone
  did not keep the upload from crowding out restores: once the server
  uploaded every paused Orb this way (2026-12-04), warm restores took 4.95 to
  6.2 ms a stored memory chunk instead of 3.8 to 4.3. Lazy disks still
  filling after the guest answers do not hold it back. The sandbox stays paused on the node;
  the server deletes it once the upload is complete, except after a
  `background` one. A `resume` or `delete`
  cancels an archive in flight instead of waiting for it, and so does the end
  of the connection that carried it: the server then aborts the upload. Transport errors
  never carry the signed URL.
- `archive_disks {snapshot_id, part_size, part_urls, lazy_disks}`: upload a disk
  snapshot's kernel, rootfs and workspace in the same archive format and
  answer the same fields as `archive`. The files are opened under the
  snapshot lock and streamed after it is released, so a delete or a newer
  save meanwhile only unlinks them; the server discards an upload whose
  snapshot changed. The snapshot stays on the node. Any node can then
  `create` from the object with `from_archive`, which is how a project
  snapshot reaches a node other than the one that saved it. With
  `lazy_disks` (Hello's `lazy_disk_snapshots` says the daemon takes it, and
  restores and copies such archives) the disks are chunked ahead of the disk
  stream as an `archive`'s are after its memory, with no memory before them,
  and the answer carries `tail_offset`, `tail_sha256` and `lazy_disks`. The
  header's `rootfs_working_set` is the `rootfs.archive.ws` that `save_disks`
  copied from the sandbox: the rootfs chunks its own boot from such an
  archive faulted on. Without lazy disks, the whole archive was downloaded
  before the boot: 62 s at p50 and 80 s at p90 from the server's create call
  to a running sandbox (production, 7 days to 2026-12-15).
- `copy_disks {snapshot_id, template, workspace_gb, from_archive}`: fill the
  disk snapshot `snapshot_id` from its archive, so a node other than the one
  that saved it clones it like its own. The download and extraction go to a
  `snapshots/.tmp-copy-<id>-*` directory outside the snapshot lock, the
  header must name the template and workspace size given, and the directory
  is renamed into place under the lock. A snapshot already on the node is
  kept and the call succeeds without downloading. An archive with lazy disks
  has its tail extracted and then its disks filled from their chunks into
  that directory. Answers `duration_ms`.
- `create {..., from_archive: {url, bytes, sha256}}`: download the archive
  (three attempts), check its size and SHA-256, extract it into a fresh
  jail (the template name and workspace size must match), then cold boot
  like a disk-snapshot clone. A failure discards the jail; the archive is
  never touched. With `tail_offset` and `tail_sha256` only the disk stream
  is downloaded and checked; when its memory was written on a node with
  this node's snapshot compatibility (hello `snapshot_compat`: CPU vendor,
  family, model, stepping, name and flags but not the BIOS-set microcode,
  which snapshots resume across, the host kernel's
  full release, distribution build included, since KVM's MSR handling
  changes within one, and Firecracker version) and matches the shape, the VM resumes warm from the
  VM state with a `Uffd` memory backend: `internal/uffd` takes
  Firecracker's userfaultfd on the jail's `mem.sock`, fetches the chunk of
  each first-touched page by ranged GET (checked against the index's
  SHA-256) ahead of an eight-stream fill of the rest, whose streams also
  take the chunks a vCPU waits on first (a restored guest touches most of
  its memory before its agent answers). Eight more streams fetch the
  archive's `working_set` alongside the fill (the header's memory
  entry: the 2 MiB chunks holding the 64 KiB chunks the sandbox's last
  served resume faulted on, `mem.ws`, in touch order, at most 512; a
  cold boot deletes `mem.ws`, since it names another image's chunks).
  A restore from archive writes its own list, `mem.archive.ws`, in 2 MiB
  chunks: what it faulted on before its configure, then up to 128 it
  faulted on from configure on, then the listed chunks the prefetch
  served, at most 512. Configure's chunks get room of their own because a
  list in touch order filled up before them. An archive carries the newer of the
  two files. Local resumes never read `mem.archive.ws`; a cold boot
  deletes it too.
  The archive header's `rootfs_working_set` lists the rootfs chunks the
  guest faulted on while its last restore from archive attached
  (`rootfs.archive.ws`: faults in order, then the listed chunks the
  prefetch served, at most 128); a lazy-disk warm restore fetches them
  with two streams as soon as it opens the disks.
  It is a hint, so the restore then fills the rest in address order. It
  answers
  `memory_pending`, and emits `memory_loaded` once every chunk is
  installed (or a pause wrote the memory locally). A chunk that cannot be
  fetched kills the VM. Elsewhere it cold boots the disks (lazy disks arrive through their mounts
  then too, so a long download never uses up the create's deadline before
  the boot), and so does a
  warm restore of synced disks whose VM state Firecracker refuses to load
  (a 4xx from `/snapshot/load`, such as `Failed to set all KVM MSRs`: the
  guest never ran), and one whose guest agent never answers (`agent not ready`), of
  synced disks, or of unsynced ones once every chunk was installed (the
  guest hung rather than waited on its memory; the boot is a power cut that
  loses what it had not written back): the memory image is dropped,
  processes are lost, and lazy disks keep arriving through their mounts.
  An archive with lazy disks and no memory (a disk snapshot's) cold boots
  through the mounts the same way: the header's `rootfs_working_set` is
  fetched with two streams first, the fill starts once the guest answers so
  the boot's reads get the bandwidth, and the create answers
  `memory_pending` until `memory_loaded`. Concurrent creates of it on one
  node each fetch their own disks instead of sharing one download.
  When that guest's Firecracker does not
  die, the create fails instead (`firecracker did not die`), leaving the
  archive for a later restore. With
  `lazy_disks` (`internal/lazydisk`, `internal/sandbox/lazydisks.go`) each
  disk is a FUSE mount over its path in the jail, which the jailer's
  recursive bind carries into the chroot: a chunk the guest reads or
  writes first is fetched then into `<disk>.fill`, a four-stream fill per
  disk (written back and dropped from the daemon's page cache chunk by
  chunk) fetches the rest once the memory is loaded (or a pause needs the
  disks), so the memory every vCPU waits on gets the bandwidth first, and
  once both are complete the files replace the
  mounts (detached lazily) and Firecracker reopens its drives on them
  (`PATCH /drives`); `memory_loaded` waits for the disks too. A pause
  waits up to 30 s for the fill with the guest still running, so it stays
  inside the server's 120 s pause call, and otherwise refuses (`sandbox
  disks are still loading from its archive`) and leaves the guest running
  for a later pause to succeed; a
  disk chunk that cannot be fetched kills the VM; a daemon restart during
  the fill leaves the sandbox in error. Without root and `/dev/fuse`, and
  for a cold boot, the disks are filled before the VM starts.
- `install_template {name, tag, image, rootfs_bytes}`: install a template
  tag the node lacks from its template image (`internal/template/install.go`,
  `internal/registry`), only for a template `INSTALLABLE_TEMPLATES` lists and an
  image in `TEMPLATE_IMAGE_REPOSITORY`. It reads the image's `/template` files
  straight from the registry (every blob checked against its digest, all-zero
  blocks written as holes), grows the rootfs to `rootfs_bytes` as
  `install-template.sh` does, renames the tag into place whole and names it in
  the template's `current` file. Concurrent installs of one tag share one pull.
  Answers `{installed, rootfs_bytes, duration_ms}` and sends a report, so the
  server sees the tag before the create. Hello and report carry
  `installable_templates`: those templates at the default template's current
  tag with their exact args. The server counts such a node as ready for the
  template, prefers nodes that hold it, and sends `install_template` before the
  create, outside its deadline (the `ci` image took 140 s from ghcr.io on
  staging). Once the default moves past an on-demand template's tag, the tags
  no sandbox or disk snapshot uses are removed, so a node that stopped running
  it gets its disk back; the next create installs the new tag.
- `install_template {name, tag, artifact: {url, sha256}, rootfs_bytes}`
  (`ACCOUNT_IMAGES`, `internal/template/artifact.go`): install a converted
  account image (`Tuist.Images.Builds`' tar.gz of `rootfs.ext4` and
  `metadata.json`) instead of a template image. The name must be `img-` and
  the artifact's SHA-256, and the tag that SHA-256's first 12 hex digits, so a
  name holds the same bytes on every node whichever account installed it.
  The presigned URL must be HTTPS. Redirects are not followed, the URL is never
  logged or put in an error, the archive may hold only those two regular files,
  and nothing is placed unless the whole download matches the SHA-256. The
  kernel, initramfs and tools drive are hard linked from the default
  template's current tag (`boot_template`, `boot_tag` and `artifact_sha256`
  in the installed `metadata.json`), so the guest runs the node's binaries
  over the image's rootfs. The rootfs is then grown, placed and named current
  like an image install. Each image is one tag that is also its current
  tag, so tag pruning never removes it: the 30 s prune pass instead deletes
  an `img-` template once no sandbox, disk snapshot or install on the node
  has used it for an hour (`template.AccountImagePruner`, counted from the
  daemon's start for images it found there), and the server installs it again
  before the next create that needs it. Hello's `account_images` says the
  daemon takes artifacts. The admin API exposes the op as `POST
  /v1/templates/{name}/{tag}/install`.
- `delete {sandbox_id}`: kill the VM if running, tear down the netns, remove
  the jail dir. Deleting an id the node does not hold succeeds and removes
  whatever is left on disk under it.
- `recover {sandbox_id}` (`internal/sandbox/recover.go`): a sandbox in
  `error` because the daemon saw its Firecracker exit (`firecracker
  exited…`, from `watch`: an OOM kill, a crash) becomes `paused` with
  `cold_boot`, so the next `resume` boots its kernel on its own disks, as
  after an abrupt daemon restart. It refuses every other error (a VM that
  did not die, disks still arriving from an archive) and a jail missing a
  disk or holding a `.fill`; a sandbox already paused for a cold boot
  answers ok. A death whose VM cgroup counted an OOM kill (`memory.events`)
  says `(out of memory in its cgroup)` in its error.
- `exec` streams a command's output back to the server; `start_worker` runs
  `/usr/local/bin/sbx-worker` with the Anthropic environment variables and
  emits `worker_exited` when it ends, echoing the `work_id` the server sent
  with `start_worker`; `stop_worker` sends SIGTERM and waits. The slot is free
  before the event goes out (events travel in their own queue), so the next
  turn's worker can start first, and the server ends only the residency the
  echoed `work_id` names. A worker that a shutdown or handover stops exits
  after the server connection has closed, so its event is lost; the
  sandbox's `finished_work_id` (saved in its metadata, cleared by the next
  `start_worker`) carries that work id in the next daemon's hello and
  reports instead.

Firecracker loads a snapshot only into a fresh process, so every resume spawns
a new jailer. The memory file the VM is mapped from must not change while it
runs, which is why a pause writes `mem.new` and renames after the process is
dead. Pauses take full snapshots unless `DIFF_SNAPSHOTS` is on: then a VM
restored from its jail's `mem` loads with `track_dirty_pages`
(`memory_tracked` in its metadata), and its pause reflinks `mem` to `mem.new`
and takes a `Diff` snapshot into it, which Firecracker merges into an
existing memory file of the guest's size. The pause then writes only the
pages KVM or Firecracker's devices dirtied since the restore, and the result
is the same image a full snapshot writes. A warm restore served through
userfaultfd also loads with dirty-page tracking, writes every chunk it
installs into the jail's `mem` (zero chunks stay holes), and becomes
`memory_tracked` once all are written (`trackFromBase`), so its first pause
is a `Diff` too; one paused before then, or whose writes failed, takes a full
snapshot. Cold boots and VMs restored before the flag was on keep taking
full snapshots. Every snapshot Firecracker writes, Diff or Full, clears KVM's
dirty log, so a pause clears `memory_tracked` on disk before asking for one:
a snapshot that fails or is never installed (a cancelled request, a daemon
stopped mid-pause) leaves the VM untracked, and an adopted VM is untracked
too. Their next pause is full. A Diff merged onto the old `mem` after a lost
snapshot misses the pages that snapshot took and restores a corrupted guest.

## Network

Firecracker runs inside the DaemonSet Pod's network namespace, so the Pod's
Cilium endpoint and NetworkPolicy govern every sandbox's traffic. Inside the
Pod, each sandbox gets its own netns `sbx-<id12>`:

- `tap0` in the netns at `10.0.0.1/30`; the guest is always `10.0.0.2` with
  MAC `06:00:AC:10:00:02`. Fixed guest addressing is what lets one snapshot
  restore anywhere.
- a veth pair `vh<n>` (pod side) / `veth0` (netns side) on a /30 carved from
  `172.31.0.0/16` by the sandbox's slot index `n`: pod side `172.31.x.y+1`,
  netns side `172.31.x.y+2`.
- in the netns: `ip_forward=1`, default route via the pod side, `MASQUERADE`
  out of `veth0`.
- in the Pod netns: `ip_forward=1`, `MASQUERADE` for `172.31.0.0/16` out of
  `eth0` (installed once at startup).

A resume recreates exactly the same names and addresses; the guest flushes
its ARP cache on `configure`.

The daemon's own listeners (metrics, admin API) bind to the pod IP, and the
pod namespace drops everything the slot network sends to local processes
(`INPUT -s 172.31.0.0/16 -j DROP`) and between sandboxes (`FORWARD -s
172.31.0.0/16 -d 172.31.0.0/16 -j DROP`), both inserted ahead of the
forwarding accepts. A guest can only reach what lies beyond the pod, under
the pod's NetworkPolicy; its control channel is vsock, never the network.

Every guest shares the daemon Pod's Cilium identity, so the NetworkPolicy
cannot tell the daemon's traffic from a guest's. What only the daemon needs
is fenced in the pod namespace instead, again ahead of the forwarding
accepts: guest traffic to `DAEMON_ONLY_TCP_PORTS` on any address, and to
each address `SERVER_URL` resolves to (its Service IP and port), is
dropped. The pod namespace sees guest packets before Cilium translates a
Service address, so the chart lists both the server Pods' target port and
the archive store's port, and the daemon resolves `SERVER_URL` at startup.
Guests reach the Tuist API through its public URL like any client
(`TUIST_URL` is the app URL); `GUESTS_REACH_SERVER=true`
(`sandboxes.networkPolicy.guestServerAccess`) lifts the server fence for a
deployment whose public URL is the in-cluster Service.

### Egress

`CreateArgs.Egress` restricts a guest to the addresses in `cidrs` (IPv4
CIDRs or addresses) and the sites in `domains` (an
exact name, or `*.suffix` for the suffix and its subdomains) on ports 80 and
443. Absent is open; both
lists empty is no network. `mode: "observe"` lets everything through and
logs what the default `enforce` would have refused. The policy is in the
sandbox's metadata; every spawn (create, resume, cold boot) and re-attach
applies it after `Setup` (`network.SetEgress`), and `set_egress`
(`SetEgressArgs`, the whole new policy, null to open) replaces it: a running
guest gets it at once (`network.ChangeEgress`), a paused one at its next
spawn. Only nodes whose hello says `egress` get a policy, and only those that
say `egress_changes` get `set_egress`, an observe policy, or send the log
below; a policy on a daemon without the DNS filter fails the spawn.

In the sandbox's netns, `FORWARD -i tap0` jumps to `SBX-EGRESS`: established
traffic, the DNS filter, each CIDR (to `SBX-EGRESS-OK`), then
`SBX-EGRESS-DNS`, whose admitted addresses also go to `SBX-EGRESS-OK`, then
`REJECT` (`icmp-admin-prohibited`, so a refused connect fails at once), or
`ACCEPT` in observe mode. `SBX-EGRESS-OK` accepts. One `iptables-restore
--noflush` writes all three chains, so a change replaces them in one step and
the guest never sees a partial or empty policy. `nat PREROUTING` DNATs the
guest's port 53, UDP and TCP, to any address, to the filter on its slot's pod
address (`EGRESS_DNS_PORT`, default 10053), and the pod namespace accepts
that port from the slot network ahead of its `INPUT` drop. The filter
(`internal/egress`) tells sandboxes apart by their netns address, answers
names the policy refuses `NXDOMAIN` without asking upstream (so a refused
name never leaves the node, nor does data encoded in it) and forwards the rest
to the Pod's resolvers. For a cluster Service (`egress.ByAddress`,
`*.svc.cluster.local`, such as the cache on port 4000), whose addresses are its
own, it adds each IPv4 address of the answer to `SBX-EGRESS-DNS` before
replying, until the record's
TTL plus five minutes pass. Any other name's addresses may be shared (every
site behind a CDN's are, `tuist.dev`'s too), so admitting them would open every
site there: those names go through the web proxy. An address it could not admit fails the lookup
(`SERVFAIL`). It admits at most 4096 addresses per sandbox at a time. In
observe mode it also answers refused names, without admitting their
addresses.

A change keeps the admitted addresses the guest resolved from names the new
policy still allows, drops the rest, and deletes the guest's conntrack
entries to destinations the new policy refuses, so their next packet is a new
connection the chains refuse; inbound flows (port forwards, SSH) and the DNS
filter are untouched. `null` deletes the jump and the DNS redirect first,
then the chains.

The chains live in the netns, so a daemon restart keeps them: `SetEgress`
sees the `FORWARD` jump, which it adds last, and `SBX-EGRESS-WEB`, and registers the sandbox with
the new daemon's filter again, with the addresses `SBX-EGRESS-DNS` admits,
for five more minutes. The filter no longer knows their names, so a change
drops them and the guest resolves again. A netns without `SBX-EGRESS-WEB`
(chains from before the web proxy) is rebuilt without its admitted addresses.

A pause deletes the netns, but the guest in the memory image still holds the
addresses it resolved, so a resume that started empty refused its
connections until its own DNS cache expired (Amp's tunnel, for about 10 s,
staging, 2026-12-23). The pause therefore saves the admitted addresses with
their names (`egress_resolved` in the metadata, and in the archive header's
`memory`, at most 16 KiB of the header's 64), and the resume, on any node,
readmits for five minutes those of cluster names the policy allows by then. A cold
boot drops them, and so does a sandbox created from a disk snapshot with
memory.

**Web proxy.** `nat PREROUTING -i tap0 -p tcp` jumps to `SBX-EGRESS-WEB`, which
returns for the policy's CIDRs and redirects the rest of ports 443 and 80 to
the proxy (`internal/egressproxy`) on the netns's side of the tap, 10443 and
10080. The proxy reads the TLS server name, or each plain HTTP request's
`Host`, refuses a site the policy does not name (a TLS `unrecognized_name`
alert, or a 403) and otherwise resolves the site itself and connects to it, so
the guest cannot pick the address. It dials from the sandbox's netns, so the
Pod's drops (`DAEMON_ONLY_TCP_PORTS`, slot to slot) and the NetworkPolicy
apply as to the guest's own traffic, and never to the guests' or slots' links.
UDP 443 is refused, so clients fall back from HTTP/3. The DNS filter answers
`HTTPS` and `SVCB` lookups empty: their Encrypted Client Hello keys would let a
browser hide the site's name, and the proxy would refuse an allowed site. In observe mode a
connection goes on to where the guest sent it, with its site logged. The
NetworkPolicy allows the public internet on ports 80 and 443 alone, so a domain
opens no others.

Speed: open sandboxes, CIDRs and cluster names never leave the kernel. A
proxied TLS connection is spliced (`splice(2)`) after its first message, and
both sockets grow with the path as a direct one's would. On an orb it carried
60 to 110 Gbit/s against 120 to 150 direct, and added about 0.1 ms to a
connection's first byte. Keep one thread per sandbox in its netns with sockets
ready (`inside`): a `setns` or a thread handoff per connection cost ten times
that.

Every restricted sandbox has a proxy process of its own (`cmd/egress-proxy`,
about 3 MiB when idle), which the daemon starts when it gets a policy and
kills when its netns goes (`egressproxy.Client`). It sits in a cgroup leaf of
its own, `egress-proxies/<netns>` beside the VMs', limited with its sockets'
buffers, so what a guest makes its proxy hold ends that guest's connections
alone: the daemon starts another within a second. All proxies together are held
to `MaxMemory`, under the server's 512 MiB reserve, and each to an equal share of
it, at most `MaxProxyMemory` (`hostinfo.ProxyCgroups`). One that holds more when
its share shrinks gets three seconds to come down. Keep the shares adding up
to less than the whole: where several share a limit, the kernel may end any of
them. Past some twenty proxies each still gets 16 MiB, so they no longer do, and
near the limit the daemon ends the one holding the most (`Relieve`).

As its memory fills, a proxy gives all its connections smaller buffers, which
slows a faster end down to the slower one, and then resets those that hold unread
data and have not moved for a second, or any that hold some when that is not
enough (`guard`). They get their buffers back once it holds little. One guest
gets at most 1024 connections, and no new ones while those it has fill its share
(a waiting one takes about 65 KiB). The proxy warns of both (`a guest asks too much of its egress proxy`).

A proxy outlives the daemon: it is in vmm's cgroup rather than the container's,
keeps none of the container's output open, and waits ten minutes for the next
daemon, which finds it by its socket (`/run/vmm/egress/<netns>.sock`), passes
it the resolvers and policy again, and the netns as SCM_RIGHTS. So a new proxy
reaches a running sandbox only when it next resumes. Raise `version` when that
cannot wait or the daemon no longer speaks to the old one; that ends the
guests' web connections once. The proxy is the daemon's and never vmm's, whose
image is pinned and moves only with its VMs.

Never roll back in place to a daemon from before these proxies. One that carries
the connections itself cannot listen beside them, so restricted sandboxes boot
cold. One from before the web proxy (`aa3f024826`) leaves them enforcing the
policy they had for ten minutes, whatever it changes to, and nothing serves
ports 80 and 443 after that. Apply the older DaemonSet and delete each Pod, which
pauses its sandboxes, rather than run the updater, once its
`sandboxd_handover_blocked` is zero for `lazy_disks` and `memory_loading`: a
sandbox still loading cannot pause. Do not pin a vmm image that
runs a proxy of its own either (`vmm egress-proxy`, built between `aa3f024826`
and this).

`TestEgressEndToEnd` runs all of it between network namespaces, as root (see
its `newEgressWorld`).

**Traffic log.** The proxy records the connections it carries with the site
they asked for, without one when it is no host name. The daemon collects them
every second, so a proxy that ends takes at most that much along, and `Drain`
adds them. The filter counts every lookup with its verdict
(`allowed`, `denied`, `observed`), and the chains log the first packet of
each new connection with `NFLOG` group 37 (prefix = verdict, 64 bytes copied,
at most 20 a second per rule): the daemon reads each restricted netns's group
on its own netlink socket (`network/egress_linux.go`) and names the address
from the filter's last answer for it. `egress.Log` keeps a record of each
(questions for one name within a second are one lookup) and, past 500
records of a sandbox or 10,000 of the node, sums repeats by destination and
verdict (at most 20,000 records, 1,000 of them one
sandbox's so a guest looking up endless names loses only its own; the rest
counted as `dropped`, per sandbox and in total), and every 15 s the client sends them as an `egress_log` frame
(`protocol.EgressLog`) and starts over. A frame that fails to send is lost.
A node whose iptables cannot build the `NFLOG` rules (the retry without them
succeeds) builds every later policy unlogged and logs only lookups.

Port forwards and SSH go over vsock and the daemon's relay, and the cache
drive is a block device, so a policy affects none of them. The server adds
the Tuist URL's host and the cache endpoint's host to every policy it sends,
so `tuist` commands and the cache keep working (see the server's
`Tuist.Sandboxes.Egress`).

## Host to guest: vsock

`sbx-agent` listens on vsock port 5000 (guest CID 3). The host connects
through Firecracker's UDS (`v.sock`) with the `CONNECT 5000` handshake. One
connection per request. Newline-delimited JSON, base64 for bytes.

Requests:

```
{"id":"r1","op":"ping"}
{"id":"r1","op":"set_time","unix_nanos":1757000000000000000}
{"id":"r1","op":"configure","hostname":"sbx-abc","dns":["10.128.0.10"],"format_workspace":true}
{"id":"r1","op":"write_file","path":"/workspace/x","mode":420,"data_b64":"..."}
{"id":"r1","op":"exec","cmd":["/bin/bash","-lc","ls"],"env":{"K":"V"},"cwd":"/workspace","timeout_ms":0}
{"id":"r1","op":"kill","target":"<exec id>","signal":15}
```

Responses (streamed for `exec`):

```
{"id":"r1","type":"pong","uptime_s":12.3,"agent_version":"...","protocol_version":1}
{"id":"r1","type":"ok"}
{"id":"r1","type":"started","exec_id":"e1"}
{"id":"r1","type":"stdout","data_b64":"..."}
{"id":"r1","type":"stderr","data_b64":"..."}
{"id":"r1","type":"exit","code":0}
{"id":"r1","type":"error","message":"..."}
```

`exec` runs as root with `/workspace` as the default cwd. `set_time` steps the
guest wall clock (`clock_settime`); it runs before `ping` on every resume,
because the guest clock is stale by exactly the pause length until then.
After `configure`, every restore and boot also switches the guest's clocksource
to `kvm-clock` with a `write_file` to its sysfs file
(`internal/sandbox/clock.go`), which never fails the call. It is not an exec:
starting a shell after an archive restore reads it from a root disk still
arriving from object storage, which took 5 to 13 s. The guest picks the raw
TSC, and a restore can leave vCPUs at different TSC offsets that every later
pause and restore keeps: Firecracker writes each vCPU's `IA32_TSC` in turn with
guest memory writes in between, and KVM aligns a vCPU with the previous one
only within a second, so a warm archive restore whose memory faults stall for
longer splits vCPU 0 off. One Orb's vCPU 0 ran 5.6 s ahead and
`CLOCK_MONOTONIC` stepped back up to 27 ms across vCPUs (production,
2026-12-11). kvm-clock derives each vCPU's time from its own TSC, so the offset
cancels.
`configure` with `format_workspace: true` flushes `/dev/vdb`'s cached sectors
(`BLKFLSBUF`), formats it and mounts it at `/workspace`; without the flag it
mounts the disk only if nothing is mounted there yet. The flush matters
because the template VM saw an empty disk at the same path and the block
layer may have cached its first sectors.

`pong`'s `protocol_version` (sbx-agent's `protocol.ProtocolVersion`, its
history beside the constant) says which ops and fields the agent supports;
agents that predate it omit it, which reads as 0. A paused or archived
sandbox keeps the agent it booted with while the daemon moves on, so raise it
with any op, field or reply the daemon starts to depend on, and keep the
daemon able to drive older agents. `validation/agent-compat.sh` runs
`internal/vsock`'s `TestAgentCompat` (ping, write_file, exec with its output,
exit code and timeout, kill) against the working tree's agent and the last
three that changed, on loopback TCP; `sandboxd-image.yml` runs it on pull
requests. It covers the wire protocol, not a guest: `set_time` and
`configure` need one.

## Guest to host: blob cache

With `BLOB_CACHE_GIB` set, a remote-execution guest reads its large inputs
from the node (`internal/blobcache`), so the CAS sends each blob to a node once
instead of once per action. The guest connects to vsock port 5001 on the host
(CID 2), which Firecracker forwards to `<jail root>/v.sock_5001`. The daemon
listens there only while an action exec runs: `/usr/local/bin/sbx-executor`
with no arguments, `SBX_EXECUTION_TOKEN` and `SBX_EXECUTION_REQUEST` (its
`endpoint`, `account` and `instance`), on a VM of the template tag the daemon
is configured with. The scope comes from that exec, never from the guest. A
claimed exec's request comes from the claimer, so its scope is the server's
`claim.scope`, used only when the request names it; without one the guest
reads the CAS itself. A hit never asks the CAS, so a scope must come from
whoever issued the credential. Each serve and inputs-image swap logs the
scope key, account, instance and endpoint.

One request per connection, a JSON line:

```
{"op":"read","hash":"<sha256>","size":N,"offset":O,"length":L}
{"op":"want","length":L}
{"op":"seal"}
```

A want is followed by `L` bytes (at most 4 MiB) listing the small inputs the
guest read from the CAS in batches or linked from its inputs image,
`<sha256> <size>` per line. It answers `{"ok":true}` at once: each listed blob
counts as one request toward the scope's inputs image, and the ones the scope
does not hold (up to 4 MiB each and 2 GiB per want) download in the background
with the exec's credential, at most four at a time across all wants, so an
incremental build's small inputs reach the image like its large ones.
A line `dir <sha256> <size>` names a Directory message of the action's input
tree; the image materializes hot ones as trees under `.sbx-dirs`
(`internal/blobcache/trees.go`, described in
`infra/sandbox-image/remote-execution.md`). An older daemon skips those lines.

A read answers `{"ok":true}` and exactly `L` bytes of the blob from `O`, or
`{"error":"..."}`, and the guest then reads that blob from the CAS. A miss
downloads the whole blob with the exec's credential, verifies its digest, and
serves every concurrent request for it from that one download. A download that
receives nothing for 30 seconds fails, and the CAS connection pings while
downloads run, so a stalled stream or a silently dead connection fails its
waiting reads within seconds instead of holding them for minutes. Blobs are kept
per CAS scope (endpoint, account, instance), so a hit never serves another
project's blob. The least recently used are evicted to stay within the
budget and to leave 16% of the data filesystem free, which the cache shares
with runner cache volumes, containerd and kubelet (kubelet evicts Pods below
15%); when nothing is left to evict, the guest reads that blob from the CAS. `seal` ends serving for the exec; the executor sends it before the
action's command starts, so the build cannot read the project's CAS through
the host.

A new daemon keeps the blobs the previous one left under
`blobs/<scope>/<sha256>-<size>`. Every deploy restarts or replaces the
workers, and an empty cache sends every node's inputs back to the CAS at once.
Startup removes everything else (unfinished downloads, inputs images and
their staging trees), then a background pass re-hashes each blob, newest
first, before serving it, because downloads are not synced to disk. It drops
a blob whose content no longer matches its name, and the oldest ones past
the budget. Until a blob is restored, a read for it downloads it as on a
miss. The pass logs `restored blob cache` with its counts and duration. A
restored blob keeps its scope key, so it is served only within its scope.
The request counts that choose a scope's inputs image are not kept, so
restored blobs count as requested twice, most recently read first up to
the image's 4 GiB, and no image is built until the pass ends. A host read
moves a blob's file time to now, at most every five minutes, so the ranking
follows reads instead of downloads: by download time, Kura's toolchain ranked
oldest of 7 GB and missed the first image (2026-12-15). The first image after a
restart then holds what the last builds read, instead of only what was
requested twice since, which left a build's first minutes reading its
inputs over vsock. A blob a guest listed as a Directory carries the
`user.sbx.dir` extended attribute, which the pass reads back, so that first
image also holds its trees. Remote execution workers are replaced with every
new template tag, several times a day, and without it every replacement
started the trees over. A filesystem without user attributes keeps the flag
in memory only.

A scope's image rebuilds at most every ten times its last build's duration
(Kura's takes about 50 s), but once the host has served 256 MiB of blobs as
requested as the image's coldest that it lacks, one rebuild may start after a
minute; the next waits the whole interval again. The first image is chosen
from the first actions' reads, so actions that read a large toolchain later
otherwise read it over vsock for the whole interval.

## Guest to host: checkout

With `CHECKOUT_AGENT_URL` set, a worker whose `start_worker` carries a
`checkout` grant (`protocol.CheckoutGrant`) starts from the node's checkout
master of its repository and exports back to it (`internal/checkout`), under
the rules CI checkouts follow (`infra/runners-controller/cache-volumes.md`,
"Cached checkouts"). The daemon adds `SBX_CHECKOUT_PATH` (the grant's `path`),
`SBX_CHECKOUT_COMMIT` (its `commit`) and `SBX_CHECKOUT_VSOCK=5002` to the
worker env and listens on `<jail root>/v.sock_5002`, where Firecracker
forwards the guest's connections to CID 2 port 5002, for as long as that
worker runs: the worker's exit disarms it before freeing the worker slot, so a
pause or delete never leaves it armed. Without an agent, with an invalid grant
(no `id`, a `path` that is not absolute and clean) or when the listener fails,
the env is unchanged and the guest clones as before; the worker always starts.

One request per connection, a JSON line; at most one seed and one export per
arming, and four connections at a time:

```
{"op":"seed"}
{"op":"export"}   followed by the export's tar stream
```

A seed answers `{"ok":true}` and a tar of the master's repository directory
(paths relative to it, `.git` included; directories, regular files and symlinks
with their permission bits, no owners), then closes; or `{"error":"cold"}` when
the node holds no master, or `{"error":"unavailable"}`. A tree is complete only
when it ends with its end-of-archive blocks: a stream that fails midway, or
reaches 60 GB, is cut before them. An export is the CI format (`head`,
`shallow`, `pack`, `lfs/<oid>`, see `infra/runner-cache/checkout_export.go`).
Firecracker does not pass a guest's write shutdown on to the host socket, so
the daemon reads the export up to its end-of-archive blocks, forwards exactly
those bytes, and answers `{"ok":true}` once the agent queued it or
`{"error":"export refused"}`; an export past 30 GB and 64 MiB fails rather than
being cut. A seed gets 10 minutes and an export 6, the agent's part included.

With `CHECKOUT_WORKSPACES_GIB` set, the daemon also keeps prepared workspaces
(`internal/checkout/workspaces.go`) so a session copies the tree into its guest
only once per node. A seed it relays is recorded to `checkouts/.build-*` and,
once complete, built in the background into an ext4 image of the sandbox's
workspace size, with the tree at the grant's path below `/workspace`, owned by
the template's runner user (`runner_uid`/`runner_gid` in the template's
`metadata.json`; templates without them get no images), and
`protocol.CheckoutPreparedFile` in its `.git` naming the master's commit and LFS
objects. It is formatted on the host with `mkfs.ext4 -d` from the agent's tree,
never from a guest's disk. An image is keyed by the grant's scope and clear
generation, that path, the disk size and the owner, is used for
`CHECKOUT_WORKSPACES_TTL` (6h) after it is built and then removed, so the next
seed rebuilds it from a newer master, and images beyond the budget go oldest
first. When `start_worker` carries a grant whose image is here and the sandbox
was created from the template snapshot and has run nothing yet, the daemon
reflinks the image beside the jail's `workspace.ext4`, has the guest
`umount /workspace`, renames the clone over the disk, `PATCH /drives/workspace`
reopens it, and `configure` (no format) flushes and mounts it. The guest's
worker then finds the repository in place and adopts the marker as its export
state. A guest that cannot unmount keeps its empty workspace and seeds as
before; a failure after the rename puts the empty disk back. The images count
in `disk.templates_bytes` and come out of `DISK_BUDGET_GIB` like the blob
cache.

The daemon reaches the node's runner-cache agent through its Service
(`internalTrafficPolicy: Local`, port 8090) with `POST
/sandbox-checkout/seed` and `POST /sandbox-checkout/export`, each starting
with `{"pod_name": POD_NAME, "grant": ...}`. The agent authorizes the daemon's
Pod by name, node and address. Guests share that address and the Pod's
NetworkPolicy identity, so the chart lists 8090 in `DAEMON_ONLY_TCP_PORTS`:
nothing the guest sends reaches the agent except the export bytes the daemon
relays, which the agent verifies as it does a CI job's.

## Guest to host: cache images

A `create` may carry `cache_grant {id, scope, base_generation, image_digest,
content_digest}` instead of `cache_image`: the saved head of a Linux
runner-cache volume. The daemon names copies by lineage and generation,
`rc-<sha256 of the scope>-<generation>` in `CACHE_IMAGE_DIR`. It uses the
grant's generation when it has it, and otherwise asks the node's runner-cache
agent with `POST /sandbox-cache/image` (`{"pod_name": POD_NAME, "grant": ...,
"held": [generations it has of the lineage], "uncompressed": true}`, authorized
like the checkout routes). The agent lends the head's master, or the newest
older master of the lineage when that is all the node keeps (prefetch holds a refreshed master
rather than download every head, so this is common), and names it in the
`Tuist-Cache-Generation` header: `204` when that generation is in `held`, else
`200` with the reflinked clone streamed in runner-cache's sparse format,
without zstd because the bytes stay on the node. An agent that does not know
`uncompressed` sends zstd, and the daemon reads either.
It marks the master used and never fetches one the node lacks: with no master
of the lineage it answers `404 cold`, which fails the create, so the server
picks nodes whose labels advertise the lineage. The create answers
`cache_generation`, which the server records on the sandbox. A generation
newer than the grant is refused. Concurrent creates for one lineage share one
copy (15-minute budget, written to `.copy-*` and renamed); the sandbox then gets
its own reflink of it exactly as with `cache_image`. Copies a sandbox is
attaching are pinned; eviction and expiry skip them and never touch images
without the `rc-` prefix. The copy is one way: nothing the sandbox writes
reaches the runner-cache volume. Hello's `cache_grants` says the daemon takes
grants, and `cache_drive_in_template` that its template creates can attach
one; the server sends a grant only to such nodes (a disk-snapshot create cold
boots and needs only `cache_grants`; a create from an archive without memory,
a disk snapshot's archive, cold boots too and needs `cache_grants_from_archive`,
with lazy disks or not; an archive with memory never takes one, which the daemon
checks before it copies the image) and retries a create without its grant
when the daemon answers an `invalid cache image` error. Every grant error
names the cache image (`copying the granted cache image: ...` when the agent
has no route), so the server's retry covers them all.

## Node to server: WebSocket

The daemon dials `GET /api/internal/sandboxes/nodes/connect` on the in-cluster
server Service with `Authorization: Bearer <projected SA token, audience
tuist-sandboxes>` and `X-Tuist-Node-Name`. The server validates the token
with a Kubernetes TokenReview and requires the `tuist-sandboxes` namespace.
Text frames, JSON. The node reconnects with backoff; the server treats a
reconnect as a fresh `hello`.

A server replica that starts draining (deploys roll the server several
times a day) sends `{"type":"reconnect"}` to nodes whose `hello` set
`"handover":true`, and its connect endpoint answers 503 from then on. The
node dials a new connection at once, keeping the old one open and
reading; the old connection's commands keep running, and every frame,
their results included, goes out on the newest connection once its
`hello` is out. The `hello` is a connection's first frame: the server
learns from it that the node hands over, and dropped a result that came
ahead of it as an unknown command. The server
moves the old socket's pending commands to the new one and then closes
the old connection, which the node otherwise closes after 2 minutes. A
result with no connection open (between the old closing and the new
registering) waits up to 2 minutes. Command ids are unique across a
node's connections (the server prefixes them per socket when the node
takes handovers). Without a reconnect, a closed connection cancels its
commands as below. The node moves only on `reconnect`; a server that
closes the connection without it (crash, or 25 s after `reconnect` with
no new connection) still cuts off running archives.

Node to server:

```
{"type":"hello","node":"...","daemon_version":"...","firecracker_version":"...",
 "capacity":{"memory_bytes":N,"cpus":N},
 "elastic":{"pod_name":"...","memory_floor_bytes":N,"memory_ceiling_bytes":N,
            "cpu_floor_milli":N,"cpu_ceiling_milli":N},
 "disk":{"total_bytes":N,"available_bytes":N,"sandboxes_bytes":N,"templates_bytes":N,"budget_bytes":N},
 "templates":[{"name":"default","tag":"sha-...","ready":true,"rootfs_bytes":N}],
 "sandboxes":[{"id":"...","state":"running","template":"default","template_tag":"...",
               "vcpus":2,"memory_mb":4096,"worker_running":false,"cpu_ms":1234,"disk_bytes":N}]}
{"type":"result","id":"c1","ok":true,"data":{...}}
{"type":"result","id":"c1","ok":false,"error":"..."}
{"type":"stream","id":"c1","stream":"stdout","data_b64":"..."}
{"type":"event","event":"worker_exited","sandbox_id":"...","work_id":"...","exit_code":0,"duration_ms":1234}
{"type":"event","event":"sandbox_died","sandbox_id":"...","reason":"..."}
{"type":"event","event":"template_ready","name":"default","tag":"..."}
{"type":"report","capacity":{...same shape as hello...},"sandboxes":[...same shape as hello...],"memory":{"used_bytes":N},"disk":{...same shape as hello...}}
```

Server to node:

```
{"type":"command","id":"c1","op":"create","args":{"sandbox_id":"...","template":"default","vcpus":2,"memory_mb":4096,"workspace_gb":10,"hostname":"sbx-abc"}}
{"type":"command","id":"c2","op":"resume","args":{"sandbox_id":"..."}}
{"type":"command","id":"c3","op":"pause","args":{"sandbox_id":"..."}}
{"type":"command","id":"c4","op":"delete","args":{"sandbox_id":"..."}}
{"type":"command","id":"c5","op":"exec","args":{"sandbox_id":"...","cmd":["/bin/bash","-lc","ls"],"env":{},"cwd":"/workspace","timeout_ms":60000}}
{"type":"command","id":"c11","op":"exec","args":{"sandbox_id":"...","cmd":["/usr/local/bin/sbx-executor"],"env":{...},"cwd":"/workspace","timeout_ms":780000,"claim":{"nonce_sha256":"<hex>","env":"SBX_EXECUTION_REQUEST","timeout_ms":30000}}}
{"type":"command","id":"c6","op":"start_worker","args":{"sandbox_id":"...","work_id":"...","env":{"ANTHROPIC_SESSION_ID":"...","ANTHROPIC_WORK_ID":"...","ANTHROPIC_ENVIRONMENT_ID":"...","ANTHROPIC_ENVIRONMENT_KEY":"...","ANTHROPIC_WORK_SECRET":"...","ANTHROPIC_BASE_URL":"...","SBX_MAX_IDLE":"30s"}}}
{"type":"command","id":"c7","op":"stop_worker","args":{"sandbox_id":"..."}}
{"type":"command","id":"c8","op":"status","args":{"sandbox_id":"..."}}
{"type":"command","id":"c9","op":"reclaim","args":{"target_bytes":N}}
{"type":"command","id":"c10","op":"archive","args":{"sandbox_id":"...","part_size":N,"part_urls":["https://..."]}}
{"type":"command","id":"c12","op":"archive_disks","args":{"snapshot_id":"...","part_size":N,"part_urls":["https://..."]}}
{"type":"command","id":"c13","op":"copy_disks","args":{"snapshot_id":"...","template":"default","workspace_gb":10,"from_archive":{"url":"https://...","bytes":N,"sha256":"..."}}}
{"type":"reconnect"}
```

A running sandbox's `cpu_ms` is the guest's CPU time: the user and system
time of its Firecracker process's `fc_vcpu` threads
(`/proc/<pid>/task/*/stat`), without the VMM thread's device emulation,
restarting from zero with each new VM process (a process without such
threads counts whole); the server uses it to pause idle Amp Orbs and to bill
bursting sandboxes. Hosts without `/proc` omit it. An `exec` result carries
the same reading's growth over the command as `cpu_ms`, which remote
execution records; it counts only time a host core ran the guest, so steal
time is never in it. A `pause` result carries
the same reading, taken as the VM's vCPUs stop and before the snapshot, so
the server bills the time since the last report; a paused sandbox keeps
reporting it (`paused_cpu_ms` in its metadata), so a pause the server only
learns of from a report, such as a shutdown's, is billed too. A VM the
daemon lost while running reports none. `memory_anon_bytes` and
`memory_file_bytes` of a running sandbox are its Firecracker process's
`Pss_Anon`, and `Pss_File` plus `Pss_Shmem`, from `/proc/<pid>/smaps_rollup`:
pages the guest wrote, and pages still mapped from the memory file it restored
from (clean, so the host can drop and reread them). A guest resumed with
`UFFD_RESUMES` or cold booted has only anonymous memory, so all of it is
`memory_anon_bytes`. Next to `memory_mb` they
show how much of a running guest's reservation it holds; paused sandboxes and
hosts without `/proc` omit them. A `pause` result carries the same two
readings, taken before the snapshot, so the server bills memory past the
request up to the pause.

Every command gets exactly one `result`, carrying `elapsed_ms`, the daemon's
time on the command. The server logs a call or round trip of 250 ms or more
(`sandboxes: slow node call` and `sandboxes: slow node round trip`, with
`round_trip_ms` and that `node_ms`), so a slow call splits into node time,
connection time and the hops between server replicas. `exec` emits `stream`
frames before its result (`data.exit_code`). `start_worker` results as soon as the worker
process is running; `worker_exited` follows as an event. Credentials travel
only in `start_worker` args, are handed to the guest over vsock, and are never
written to the node's disk by the daemon.

`open_pty` (`{sandbox_id, ticket_sha256, expires_at_ms}`, at most two
minutes ahead) admits one `ssh tuist.run` terminal in a running sandbox and
answers at once. The SSH gateway then sends `GET /v1/pty` to
`DIRECT_EXEC_ADDR` with `Authorization: Ticket <ticket>`,
`Upgrade: tuist-pty` and optionally `X-Tuist-Pty-Term`, `X-Tuist-Pty-Size`
(`<rows>x<cols>`), `X-Tuist-Pty-Command` (base64url) and `X-Tuist-Pty-Pipes:
true`, which runs the command without a terminal (agent protocol 4; older
agents use a terminal). A ticket opens one
terminal once (404 otherwise); the daemon starts sbx-agent's `pty` op and,
after `101`, splices the connection to it, so a terminal's bytes never cross
the server's WebSocket. The sandbox counts as busy, and refuses a pause,
from the admission until the ticket is redeemed or expires and then while
the terminal is open; an admission while it pauses is refused (`sandbox is
being paused`), which the server answers by waiting for the pause and
resuming it. A shutdown drops unredeemed tickets so it can still pause.
The direct endpoint's network policy has to admit the SSH gateway's Pods as
well as the execution gateway's.

`open_port` (`{sandbox_id, port, ticket_sha256, expires_at_ms}`, at most two
minutes ahead; `session` may only be empty or `"new"`, since Linux has no
resumable sessions) admits one TCP connection to a port on a running
sandbox's loopback and answers `{}` at once. The server, the HTTPS port
gateway or the SSH gateway then connects to `PORT_RELAY_ADDR` (advertised as
`port_relay_endpoint` in `hello`) and sends `tuist-port-ticket <ticket>\n`
within 10 s, then the connection's bytes: the same relay protocol as a macOS
host. Admission holds the sandbox and refuses a pause like `open_pty`. The
daemon starts sbx-agent's `connect` op (protocol 3) and splices
the two for at most an hour; the guest's end of stream ends the
connection, and a caller's half-close reaches the guest. A refused ticket, or
nothing listening on the port, closes the connection without an answer. The
port relay's network policy has to admit the server's, the port gateway's
and the SSH gateway's Pods.

An `exec` with a `claim` waits up to `claim.timeout_ms` for a caller to post
`{sandbox_id, nonce, value}` to `POST /v1/claims` on `DIRECT_EXEC_ADDR`
(advertised as `direct_exec_endpoint` in `hello`). The nonce must hash to
`claim.nonce_sha256`; the claim is single-use. The command then runs with
`value` in `claim.env`, its standard output goes only to the caller
(`{exit_code, stdout}`), and the result carries the exit code. A
`claim.scope` (`{endpoint, account, instance}`) on an `sbx-executor` exec
refuses, without running, a claimed request that names another scope
(account and instance compare case-insensitively). Unclaimed, the
result is `{"unclaimed": true}` and nothing ran.

The daemon rereads its cgroup's memory limit and the cores it may run on
(`capacity.cpus`) every 250 ms and sends a `report` as soon as either
changes, so a resize of its Pod, or an exclusive-CPU runner leaving the
node, reaches the server's budget without waiting out the 30 s interval. `reclaim` writes the excess over
`target_bytes` to the cgroup's `memory.reclaim` and answers the limit and
what the cgroup still charges; the server sends it before shrinking the Pod,
because the kubelet will not lower a limit below current usage and paused
guests leave page cache behind.

## Worker inside the guest

`sbx-worker` wraps the Anthropic Go SDK's `EnvironmentWorker.HandleItem`
with `Workdir=/workspace` and `MaxIdle` from `SBX_MAX_IDLE` (default 30s). It
reads `ANTHROPIC_SESSION_ID`, `ANTHROPIC_WORK_ID`, `ANTHROPIC_ENVIRONMENT_ID`,
`ANTHROPIC_ENVIRONMENT_KEY`, `ANTHROPIC_WORK_SECRET` and optionally
`ANTHROPIC_BASE_URL` from its environment, heartbeats the work-item lease,
attaches to the session's event stream, executes tool calls and exits after
`MaxIdle` following an `end_turn` idle. The work item was already claimed and
acknowledged by the server's poller; the worker never polls.

With `SBX_CLAUDE_CODE_WORK_ORDER` set, `sbx-worker` instead runs `claude
self-hosted-runner` for one Claude Code session (capacity 1, Anthropic's git
proxy, release after `SBX_CLAUDE_CODE_RELEASE_IDLE_MIN` idle minutes) under
`<workdir>/claude-code`. The work order reaches the runner only as
`SELF_HOSTED_RUNNER_ENVIRONMENT_SECRET`. On Linux it drops from root to `user`;
a guest without the pinned binary downloads and checksums it first.

## Server side

- A poller process per connected Anthropic environment long-polls the work
  queue, acknowledges session items immediately, force-stops anything that is
  not a session, and hands the item to the router.
- The router finds the sandbox for `data.id` (the session) or creates one from
  the environment's template and shape, resumes it if paused, and sends
  `start_worker`.
- `worker_exited` ends the residency; the sandbox is paused after a grace
  period (default 30s) unless a new residency started meanwhile.
- Placement budgets memory against `capacity.memory_bytes`, the daemon's
  cgroup limit: every creating, resuming or running sandbox is charged its
  guest memory plus 64 MiB, 512 MiB stay reserved for the daemon and the
  VMMs, and a node the sum would overflow is skipped. Idle running sandboxes
  (no residency) are paused, longest idle first, when nothing fits. A node
  without room for another memory image on disk (`disk.available_bytes`,
  plus 1 GiB headroom) is skipped too, as is one whose `disk.budget_bytes`
  cannot take the new sandbox's ceiling on top of the ceilings of every
  sandbox placed there, including errored ones whose jail it still reports;
  a paused or errored sandbox counts at the `disk_bytes` its report carries
  (an errored one with no growth), plus one
  resume's growth per node (server `Capacity.reserved_disk_bytes/1`). A sandbox's ceiling is its rootfs
  image (`templates[].rootfs_bytes`), its workspace image (`workspace_gb`)
  and its memory image, all fixed-size files it can never write past, so
  the reservation holds however the sandboxes later fill them. The
  poller leaves a work item unacknowledged when its sandbox would not fit
  anywhere, so the queue holds it until a pause frees memory.
- A node whose `hello.elastic` carries a ceiling above its floor has an
  elastic carve-out (`sandboxes.maxMemoryGiB` in the chart). The Pod starts
  at the floor; when nothing fits even after pausing idle sandboxes, the
  server grows the Pod's memory in place through its `resize` subresource,
  in whole GiB up to the ceiling, records the size it asked for in
  `sandbox_nodes`, and places once the daemon reports the new limit. The
  kubelet applies a growth that fits the node at once and defers one that
  does not; the server reads the Pod's resize status, gives a deferred
  growth back and tries the next node, and the last deferral stays asked
  for while the runners controller retires idle warm runners on that
  node, and the scheduler, which counts the requested size, places no runner
  Pod into the room meanwhile. Placements budget against the smaller of the
  reported limit and the size asked for. A minute-by-minute job shrinks a
  carve-out back toward what its running sandboxes hold, never below the
  floor, retaining only an in-flight growth for up to 15 seconds: it lowers the size asked for
  under the node lock, sends `reclaim`, then resizes the Pod.
- Shared-fleet admission requires a fresh controller grant. CI pressure queues
  immediate idle reclaim; new turns cannot consume a reserved host. See
  [`fleet-sharing.md`](fleet-sharing.md) for grant expiry, allocation ordering,
  resize serialization and rollout requirements.
- A sandbox left running without a residency on a shared node is paused with
  zero additional grace, and its pause queues an immediate shrink. Standalone
  daemons retain configurable idle grace. A residency starting meanwhile
  supersedes the pending pause.
- Sandboxes paused, or errored, for longer than 14 days are deleted by a
  daily job; a session that returns afterwards gets a fresh sandbox.
- The account API lets an account connect an environment (Anthropic
  environment id + environment key, stored encrypted with `Tuist.Vault`),
  list and delete sandboxes, and run commands in a sandbox for validation.

## Measured latency

Production, 7 days to 2026-11-08, from the server's `sandboxes: sandbox
created` and `sandboxes: sandbox resumed` log lines (default 2 vCPU / 4 GiB
shape on the shared OVH Linux fleet):

| Path | n | p50 | p90 | p95 | p99 | max |
|---|---|---|---|---|---|---|
| create from the template snapshot (`boot_ms`) | 79 | 147 ms | 200 ms | 208 ms | 264 ms | 264 ms |
| create from a node-local disk snapshot (cold boot) | 32 | 745 ms | 788 ms | 800 ms | 3.6 s | 3.6 s |
| create from an archive (cold boot, after download) | 6 | 724 ms | 772 ms | | | 772 ms |
| resume on the node (`node_call_ms`) | 266 | 144 ms | 319 ms | 438 ms | 788 ms | 1.3 s |
| resume admission before the node call (`admit_ms`) | 265 | 866 ms | 1.6 s | 1.9 s | 3.1 s | 12.7 s |

Disk snapshot spawns, production, 2026-11-04 to 2026-11-13, from ClickHouse
`sandbox_events` (`started` events of Amp Orbs, `duration_ms` from the
spawn's placement to a booted VM) and the daemon's `archive downloaded`
lines:

| Path | n | p50 | p90 | p99 |
|---|---|---|---|---|
| clone on the snapshot's node (`disk_snapshot`) | 88 | 1.3 s | 2.1 s | 3.0 s |
| create from the snapshot's archive (`disk_snapshot_archive`) | 35 | 45 s | 92 s | 139 s |
| of which the archive download (4.4 GB, 12.8 GB of disks) | 37 | 44 s | 89 s | 137 s |
| create from an Orb archive (`archive`) | 184 | 67 s | 108 s | 160 s |

From 2026-11-11 to 2026-11-13, 31 of 67 snapshot spawns that booted missed
the snapshot's node (29 from the archive, 2 from the template, whose setup
then takes 411 s at p50), almost all for `:no_capacity` on that node. That
is what node copies of popular snapshots (`copy_disks`) remove.

Warm restores of Orb archives, production, 2026-11-13 to 2026-11-18, from
the daemon's `sandbox resumed from its archived memory` and `sandbox memory
loaded from its archive` lines: the guest faults about 70% of the stored
memory chunks before its agent answers, so `restore` follows the stored
memory, about 11 s at 800 stored 2 MiB chunks and 45 to 58 s at 4,050 (an
8 GiB guest its page cache filled). Chunks took about 63 ms per stream
with only two memory streams running and about 144 ms with 8 fault, 2 fill
and 8 disk-fill streams together, so the restore shared the node's
bandwidth to the store with the disks; it now fetches the memory first.
ClickHouse `sandbox_events` over the 7 days to 2026-11-18 count 832 Amp
spawns restored from an archive (p50 44 s, p90 80 s) against 3,133 resumes
on the node; 731 of those Orbs had been archived less than 4 h after their
pause (median 13 min), so not by `archiveAfterHours` but by CI reclaims,
refused resumes or disk pressure (the archive jobs Oban still held, about
two hours' worth, were 20 CI reclaims, 5 single sandboxes and 2 pressure
sweeps). From 2026-11-15 to 2026-11-18, 129 of 631 Linux archives started
during a CI host reservation on their node, and those reservations lasted
38 s at the median and 114 s at p90, so the server now waits two minutes of
reclaim before it moves a node's paused sandboxes. Most of the rest come from
disk: nodes reserved each paused Orb's ceiling (its rootfs, workspace and
memory image, about 38 GiB for 4 vCPU / 8 GiB) against a 240 GiB budget, so
a node kept about five before the pressure sweep (85%) or a new sandbox's
placement archived the oldest. Each sandbox in a report now carries
`disk_bytes`, its jail's share of `sandboxes_bytes` (the list is taken
before the walk, so a paused one was measured after its pause), and the
server reserves a paused Orb at that use plus one resume's growth per node.
`status` on a paused sandbox also answers `disks_bytes`, the blocks its
rootfs and workspace allocate, shared or not, which the server reserves for
a disk snapshot of it instead of the snapshot's ceiling (a whole workspace
image), and `mem_bytes`, what its memory image allocates, which it adds for
a snapshot with memory: a clone holds at most that alone, while `disk_bytes` leaves out
what it shares with the snapshot it was created from.

The VM is not the bottleneck: half of all resumes spend longer in
`Capacity.admit/1` (grant check, node lock, carve-out growth) than the
node takes to restore. A pause shrinks the carve-out, so nearly every
resume grows it again and waits for the daemon to report the new limit.
The daemon notices within 250 ms, but these numbers predate the change
that cut `Tuist.Sandboxes.NodePresence`'s `broadcast_period` from 1.5 s,
when another replica took up to that long to see the report.
`boot_ms` and `node_call_ms` exclude the API request and Amp's
bootstrap; `admit_ms` is logged only by servers since the field was
added, hence the smaller sample. Reproduce with LogQL quantiles over those
lines (`regexp "admit_ms=(?P<v>\\d+)" | unwrap v`) on
`{namespace="tuist", container="server"}`.

## Not yet

Runner/sandbox capacity policy and rollout gates: [fleet-sharing.md](fleet-sharing.md).

Diff snapshots, userfaultfd restore from object storage, cross-node resume
with memory (archived sandboxes and archived disk snapshots restore on any
node, but cold), non-root agent execution in the guest, Claude Code
self-hosted runners.

## Operations

The daemon lives in `cmd/sandboxd` with one package per concern under
`internal/`: `firecracker` (API client over the unix socket), `vm` (jailer
spawn, jail file prep, process tracking), `network` (netns, veth, NAT),
`vsock` (guest agent client), `template` (discovery and per-shape snapshot
builds), `sandbox` (lifecycle manager, metadata, metrics, command dispatch),
`server` (WebSocket client), `admin` (bring-up HTTP API), `hostinfo` (cgroup
memory limit and usage, resolvers), `diskusage` (filesystem size and the
exclusive bytes of templates and jails, deduplicated by inode and, on Linux,
by FIEMAP extent sharing so reflink clones count only their deltas), and
`fakevm` (a test double that emulates the Firecracker API and the guest
agent so the manager runs end to end without KVM).

### Deviations from the protocol text above

- Template snapshots are per shape. A Firecracker snapshot fixes the vCPU
  count and memory size, so `rootfs.boot.ext4`, `memfile`, `snapshot`,
  `metadata.json` and `ready` live in
  `/data/sandboxes/templates/<name>/<tag>/shapes/<vcpus>x<memory_mb>/`,
  while `vmlinux` and the pristine `rootfs.ext4` stay in the tag directory.
  A shape is built lazily by the first `create` that needs it (concurrent
  creates wait for the one build) and eagerly at startup for
  `PREBUILD_SHAPES`. `hello.templates[].ready` is true as soon as the kernel
  and rootfs are on the node; `shapes` lists the snapshots already built.
- The guest does not mount the workspace at template time. `create` makes
  `workspace.ext4` as a sparse file of `workspace_gb` (no mkfs on the host)
  and sends `configure {format_workspace: true}` after the restore;
  `resume` sends `configure` without it. The template build attaches a
  sparse workspace of `TEMPLATE_WORKSPACE_GB` (default 10); when a create
  asks for a different size the daemon issues `PATCH /drives/workspace`
  after the load so the guest learns the new capacity before formatting.
  Bazel templates are the exception: the builder formats and unmounts a pristine
  workspace before snapshotting and records `workspace_prepared`. Matching-size
  creates reflink `workspace.empty.ext4` and mount it without formatting; older
  snapshots and different sizes retain the original path. The optional trusted
  `/usr/local/bin/sbx-template-prepare` hook runs before unmounting. Never derive
  this image or memory snapshot from a VM that has received an action or token.

### Configuration (environment)

| Variable | Default | Meaning |
|---|---|---|
| `NODE_NAME` | | Node name for `X-Tuist-Node-Name` (downward API). Required with `SERVER_URL`. |
| `SERVER_URL` | | Server base URL; the daemon dials `/api/internal/sandboxes/nodes/connect`. Empty = admin-only. |
| `TOKEN_PATH` | `/var/run/secrets/tuist/token` | Projected SA token, re-read on every reconnect. |
| `DATA_DIR` | `/data/sandboxes` | Templates under `templates/`, jails under `jail/`. |
| `TEMPLATE_NAME`, `TEMPLATE_TAG` | `default`, followed | Default template and the tag creates use for it when the caller names none. Without `TEMPLATE_TAG` (the sandboxes chart) the daemon uses the tag in `templates/<name>/current`, which the template installer writes once a tag is complete (before any installer ran, the tag whose `metadata.json` was rewritten last), checks that file every 30 s, and when it names another tag builds `PREBUILD_SHAPES` for it, then switches new creates to it, prunes unused tags and reports the new `templates` and `default_template_tag`; a tag whose shapes fail to build is retried after 10 minutes while creates keep the previous tag. A template upgrade therefore never restarts the daemon or its VMs. Other templates the installer manages (the `ci` template, `sandboxes.ciTemplate`) need no setting: a create that names one without a tag gets the tag its `current` file names, its shapes are built by the first create that needs them, and the daemon prunes its tags no sandbox or disk snapshot records, at startup and every 30 s. A template without a `current` file is never pruned, and resolves only while it has a single tag. With a tag set (remote execution), the daemon keeps it until restarted, and startup deletes this template's other tags unless a sandbox or disk snapshot on the node records them; the init container seeds a tag per upgrade and they otherwise fill the runner node's data disk. Remote-execution daemons (`EXECUTION_SLOTS`) also keep the tag the node ran before, the other tag whose `metadata.json` the init container rewrote last, because the server keeps placing executions on it until most nodes roll. |
| `FIRECRACKER_BIN`, `JAILER_BIN` | `/usr/local/bin/{firecracker,jailer}` | |
| `JAILER_ENABLED` | `true` | `false` runs Firecracker directly under `ip netns exec` with absolute paths (debug only). |
| `JAIL_UID_BASE` | `10000` | Jail uid/gid = base + slot index. |
| `PREBUILD_SHAPES` | | Comma-separated shapes to build at startup and for each new template tag, e.g. `2x4096,4x8192`. Must be a subset of `ALLOWED_SHAPES` when that is set. With per-VM memory cgroups, a prebuild runs only when the VMs' container has room for the shape's guest memory, at most 8 GiB of it (`PrebuildGuestBytes`: a build touches a few hundred MiB and its cap is lowered to the room), plus 768 MiB (`memory.max` less `memory.current`, inactive page cache counted free); otherwise the first create that needs the shape builds it, after the server grew the carve-out, and a new tag is switched to without it. Every template build runs in its own `vm-tmpl-*` cgroup with `memory.max` at its guest memory plus 512 MiB, lowered to the container's room less 256 MiB, so a build that outgrows it fails alone: the kubelet's `memory.oom.group` on the container kills every VM when the container's own limit is hit (the Nov 26–27 production vmm OOMKills). |
| `ALLOWED_SHAPES` | | The only shapes `create` and template builds accept. Empty accepts any valid shape. |
| `DISK_BUDGET_GIB` | `0` | Share of the data filesystem sandboxes may reserve, reported as `disk.budget_bytes`; the server reserves each sandbox's ceiling against it. `0` reports no budget. |
| `HOST_DATA_DIR` | | A directory on the host filesystem `DATA_DIR`'s volume sits on, reported as `disk.host_total_bytes` and `disk.host_available_bytes`. The chart sets it (`/host/data`, a read-only mount of `/data`) with `sandboxes.encryptedData`, whose volume is its own filesystem: `total_bytes` and `available_bytes` then measure the volume, and the server keeps 25% of `/data` free at placement from these. Empty reports neither. |
| `DIRECT_EXEC_ADDR` | | Listen address for claims of claimed execs, e.g. `$(POD_IP):7071`. Empty disables claims. |
| `PORT_RELAY_ADDR` | | Listen address of the port relay for `open_port`, e.g. `$(POD_IP):7072`, advertised as `hello.port_relay_endpoint`. Empty disables it: `hello` advertises no endpoint, and the server answers `ports_unsupported`. |
| `POD_NAME` | | The daemon's Pod (downward API), reported in `hello.elastic` so the server can resize it. |
| `MEMORY_FLOOR_GIB`, `MEMORY_CEILING_GIB` | `0`, `0` | The memory the Pod starts at and the most the server may grow it to, reported in `hello.elastic`. A ceiling not above the floor keeps the limit fixed. |
| `CPU_FLOOR_MILLI`, `CPU_CEILING_MILLI` | `0`, `0` | The CPU request the Pod starts at and the most the server may raise it to, in millicores, reported in `hello.elastic`. There is no CPU limit either way. A ceiling not above the floor keeps the request fixed. |
| `VM_CGROUPS` | `true` | Run each VM in its own cgroup v2 child of the container's, weighted by its `create.cpu_guarantee_milli` (default 250), with the daemon in a `sandboxd` leaf weighted by `CPU_FLOOR_MILLI`; hello then sets `cpu_guarantees`. Where the memory controller is available too, each VM's cgroup sets `memory.low` (best-effort protection, not `memory.min`, so a running guest's clean file pages stay reclaimable before an OOM) to its guest memory and reports `memory.current` as `memory_current_bytes`. If the cpu controller is unavailable the daemon logs it and every VM shares its cgroup as before. |
| `TEMPLATE_WORKSPACE_GB` | `10` | Workspace size attached during the template boot. Shapes built with another size are removed at startup and rebuilt. |
| `BOOT_TIMEOUT`, `TEMPLATE_BOOT_TIMEOUT` | `60s`, `2m` | Agent readiness after a restore / a cold template boot. The first ping gets 2 s and each one that runs out doubles the next one's, because Firecracker serves vsock on its block and memory-fault thread and acks late while that thread is stalled. Each restore or boot logs `guest agent readiness` (info when it took 2 s or more or failed, else debug): its outcome, elapsed time, ping counts by result (`answered`, `timeout`, `refused`, `other`) and its slow pings as `<start>+<duration>/<budget>:<result>`, so a guest that answers late tells apart from one that never answers. A warm archive restore's `BOOT_TIMEOUT` starts once its memory is all on the node (the guest faults it in from the archive first, which took 50 s of the 60 s in production), or once the create's deadline leaves only two `BOOT_TIMEOUT`s, one for the guest and one for a cold boot after it. A memory server that stops first (a chunk it failed to read three times, each attempt bounded at 30 s) ends the wait at once and cold boots synced disks, since the guest's faults then go unserved. |
| `SHUTDOWN_TIMEOUT` | `60s` | Budget for stopping workers and pausing every running sandbox on SIGTERM; size the pod's grace period above it. |
| `METRICS_ADDR` | `:9470` | `/metrics` and `/healthz`. |
| `ADMIN_ADDR` | | Unauthenticated bring-up API (staging only, behind NetworkPolicy). |
| `CACHE_IMAGE_DIR` | | ext4 cache images a `create {..., from_disk_snapshot, cache_image}` (or `from_archive` of an archive without memory) may attach as a writable `cache` drive (`/dev/vdc`). Each sandbox gets a reflink clone in its jail, deleted with it and never saved by `save_disks` or archives; the master is never written. The guest's `configure` mounts it at `/mnt/tuist-cache` and binds the `~/` paths of its `.tuist-paths` manifest under `user`'s home (`infra/sandbox-image/AGENTS.md`). Must be on the `DATA_DIR` filesystem. Empty refuses `cache_image`. Template creates refuse it too unless the shape snapshot has a cache placeholder (`CACHE_DRIVE_IN_TEMPLATE`): Firecracker cannot add a drive to a restored memory snapshot. A cold reboot keeps the drive. A sandbox with a cache attached archives without its memory, since the clone does not travel and its guest has it mounted. `validation/validate-cache-drive.sh` measures it on a KVM runner. |
| `BALLOON_FREE_PAGE_REPORTING` | `false` | Experimental. Shape snapshots and cold boots get a virtio-balloon that is never inflated, with `free_page_reporting`, `deflate_on_oom` and 1 s statistics (`firecracker.ReportingBalloon`, `balloon` in shape metadata). The guest reports the pages it frees and Firecracker drops them from the host, so a VM's Pss and `memory.current` fall back as its processes free memory. Page cache is not free memory: the guest only returns it after dropping or reclaiming it, so a pause first runs `sync`, `drop_caches` and `compact_memory` (the guest reports only free 2 MiB blocks) in a guest that has the balloon and, when it held more than 64 MiB of cache, waits up to 5 s for its resident memory to settle before the snapshot. The drop gets 20 s, and is skipped when the pause's guest sync failed. Startup removes shapes built the other way; a sandbox restored from an older memory image gets the balloon on its next cold boot. Free page reporting is stable in Firecracker 1.16.2 (only hinting is a developer preview) and needs the guest's `PAGE_REPORTING`, which the 6.1.155 kernel has. A create may also take `memory_request_mb` below the guest's `memory_mb` (from 128 MiB; refused without the balloon): the guest then bursts. Its VM cgroup's `memory.low` protects only the request, and the daemon holds the balloon at `memory_mb` − request after every boot, resume and re-attach. `HoldBalloons` reads each guest's balloon statistics every second and lowers the balloon by up to 1 GiB when the guest has under 1 GiB available, because the guest's own `deflate_on_oom` frees only about 1 MiB per OOM (about 33 MiB/s on staging). It gives guests together at most the container's headroom (its limit less what it holds, counting only unmapped page cache as free) less 512 MiB: on staging a deflate past the headroom OOM-killed the `vmm` container and every VM in it. A guest that needs more than that triggers a report (at most every 2 s), and the server grows the carve-out from its Pss, so the next deflate has room. Every 30 s it re-inflates toward the target, but only into memory the guest has available, less 1.5 GiB, so it never takes back what processes hold. A Firecracker process whose guest memory maps a memory file (template creates, and resumes without `UFFD_RESUMES`) re-inflates at most 1 GiB after its first inflation (`reinflateBudgetMiB`), and an adopted one not at all, until its next pause or resume; one with anonymous memory (`memory_anonymous` in its metadata: cold boots and userfaultfd restores, whose discards are `madvise` calls) has no budget: Firecracker v1.16.2 returns each ballooned range of a VM restored from a memory file with its own `mmap(MAP_FIXED)`, one VMA per range that deflating never merges back, so re-inflating a guest whose free memory a burst scattered costs about 256 VMAs per MiB, and past `vm.max_map_count` the mmap fails and Firecracker panics (`discard_range: mmap failed`, two production VMs on 2026-12-02). Sandboxes being paused are skipped, since Firecracker answers its API on the thread writing the snapshot. Page cache and idle memory stay within the request; processes burst up to `memory_mb`, and free page reporting returns the burst. As backstops for what slips past the balloon, `CapBursts` sets each bursting VM cgroup's `memory.high` (256 MiB under its share of the headroom) and `memory.max` (64 MiB under it) every 250 ms, never below its request plus 64 MiB: `memory.high` slows the VM's faults, and `memory.max` OOM-kills that VM alone instead of the `vmm` container. |
| `DIFF_SNAPSHOTS` | `false` | Experimental (Firecracker's diff snapshots are a developer preview). VMs restored from their jail's memory image load with KVM dirty-page tracking, and their pauses merge a `Diff` snapshot into a reflink of that image instead of writing all guest memory (see "Sandbox lifecycle on the node"), so pause time and the disk a pause needs follow what the guest changed, not its memory size. The zero-block punch after a pause reads only the image's data (`SEEK_DATA`). Takes effect at a VM's next restore. |
| `UFFD_RESUMES` | `false` | Experimental. A resume on the node loads the VM with the `Uffd` memory backend, served by `internal/uffd` from the jail's `mem` (`uffd.OpenFile`, 64 KiB chunks), instead of mapping that file: Firecracker maps the guest's memory anonymously, a fault installs its chunk first, and four fill workers install the rest at once, after which the memory is released and the VM no longer depends on the daemon. The daemon still reads the userfaultfd's events until the VM exits: a balloon `madvise` that saw the memory registered queues its remove event after the unregister may run, and Firecracker's main thread waits until someone reads it (two production VMs on 2026-12-19, one on 12-15). Firecracker v1.16.2 discards (balloon inflation, free page reporting) of a private file mapping with one `mmap(MAP_FIXED)` each, which split it past `vm.max_map_count` (see `BALLOON_FREE_PAGE_REPORTING`); of anonymous memory, with `madvise(MADV_DONTNEED)`. Pages that are zero in the file, or that the guest discarded before their chunk arrived (`UFFD_EVENT_REMOVE`), become the kernel's zero page, so the guest holds what it held at its pause, all anonymous and charged to its cgroup at once, instead of clean page cache it faults in as it goes. A bursting guest whose image allocates more than its request is still mapped from the file, since installing it at once would pass the cap `CapBursts` gives its cgroup. The file stays the base a `Diff` merges onto. Template creates keep mapping the shared template memfile, and warm archive restores are unchanged. On an orb without KVM, a 4 GiB image with 1.2 GiB of data filled in 0.3 s (0.5 s from a cold page cache) and faults waited 25 µs at p50 and under 250 µs at p99, against 2 to 60 µs mapped; measure `sandboxd_resume_seconds` and `sandboxd_lifecycle_phase_seconds{phase="memory_fill"}` on staging. Takes effect at a VM's next resume. |
| `TOOLS_DRIVE` | `false` | Experimental. A template whose tag carries `initrd` and `tools.ext4` (the template image's `tools` stage) boots through them: Firecracker gets the initramfs and the drive, read-only, as drive `tools` after the optional cache drive, and the initramfs's `sbx-boot` binds the guest binaries from the drive over the rootfs's (`infra/sandbox-image/AGENTS.md`, "Tools drive"). Shape snapshots record `tools_drive`, and startup removes shapes built the other way. A jail keeps the boot files it was created with: disk snapshots, their copies and archives carry them, and a cold boot uses them when the jail has them, whatever the setting. `validation/validate-tools-drive.sh` proves it on KVM with the binaries deleted from the rootfs. |
| `TOOLS_PMEM` | `false` | Experimental, needs `TOOLS_DRIVE`. Attaches the tools drive as a read-only virtio-pmem device (`PUT /pmem/tools`) instead of a block drive, for templates whose initramfs carries `sbx-boot-pmem` (`template.InitrdTakesPmem`; an older `sbx-boot` scans `vd*` only). The guest's `sbx-boot` mounts it `dax=always`, so the binaries run from the host's page cache of the one template file every jail hard links, never enter guest RAM, and so never enter a memory snapshot or archive. Shape snapshots record `tools_pmem`, and startup removes shapes built the other way. A restore maps the in-jail `/tools.ext4` again, which every jail, disk snapshot and archive already carries; a cold boot follows the setting. Guests sharing one mapped file can observe each other's access to it (Firecracker's `docs/pmem.md`, Security); its contents are public. `validate-tools-drive.sh` with `TOOLS_PMEM=true` (`tools_pmem` input) checks it on KVM. |
| `CACHE_DRIVE_IN_TEMPLATE` | `false` | Experimental, needs `CACHE_IMAGE_DIR`. Shape snapshots carry an empty 1 MiB `cache` drive (`cache_drive` in their metadata), and every template create puts one in its jail. A template create with `cache_image` clones the image there instead and `PATCH /drives/cache` makes the guest see its size, so it restores from memory (about 166 ms) instead of cold booting (about 1.2 s). The guest's `configure` drops its `/dev/vdc` buffers before mounting, since the guest may hold the placeholder's blocks, and leaves the blank placeholder unmounted. Startup removes shapes built the other way. Archives with memory record `cache_placeholder`, and a warm restore recreates the placeholder; daemons older than that field cannot warm restore such archives, so enable it only after every node runs a daemon that reads it. `validation/validate-cache-snapshot.sh` measures it. |
| `EMBEDDED_EXECUTOR` | `false` | Remote execution only. Template snapshots boot with `sbx.embedded_executor=1`, so the guest agent runs each action in its own process (`infra/sandbox-image/remote-execution.md`). Shape snapshots record `embedded_executor`, and startup removes shapes built the other way. An agent in this mode serves one action, so never set it on a daemon whose sandboxes live on. |
| `POD_INTERFACE` | default route | Pod egress device for the slot-range MASQUERADE. |
| `EGRESS_PROXY_BIN` | `/usr/local/bin/egress-proxy` | The web proxy the daemon runs for each restricted sandbox (see "Egress"). |
| `EGRESS_DNS_PORT` | `10053` | Pod port of the DNS filter restricted sandboxes resolve through (see "Egress"). |
| `DAEMON_ONLY_TCP_PORTS` | | Comma-separated TCP ports the daemon reaches through the pod and the guests may not, on any address: forwarded guest traffic to them is dropped. The chart lists the server Pods' target port (unless `guestServerAccess`) and the in-rack archive store's port when `sandboxes.networkPolicy.archiveStoreEgress` is on. `DAEMON_ONLY_TCP_PORT`, the single port an older chart sets, is still read. |
| `TEMPLATE_IMAGE_REPOSITORY`, `INSTALLABLE_TEMPLATES` | | The only repository `install_template` pulls from (`host/path`), and the templates installed on demand as `<name>:<tag suffix>:<rootfs GiB>` entries, e.g. `ci:-ci:16` (`sandboxes.ciTemplate.onDemand`). Either empty refuses installs. `template-digests` beside `SANDBOXD_CONFIG` pins their images to the digests the deploy verified (`<tag><suffix> sha256:…` lines, reread without a restart, remembered in `DATA_DIR/template-staging/template-digests`); a tag it never named is pulled by tag. The default template is never installed this way. |
| `ACCOUNT_IMAGES` | `false` | `install_template` also takes `artifact` (converted account images, see "Sandbox lifecycle on the node"). The chart sets it with `accountImages.enabled`. |
| `CHECKOUT_AGENT_URL` | | The node's runner-cache agent, e.g. `http://<runner-cache-volumes Service>.tuist-runners.svc.cluster.local:8090`; see "Guest to host: checkout". Needs `POD_NAME`. Empty ignores checkout grants. The chart sets it, and lists 8090 in `DAEMON_ONLY_TCP_PORTS`, when Linux cache volumes are enabled. |
| `CHECKOUT_WORKSPACES_GIB` | `0` | Budget for prepared checkout workspaces under `DATA_DIR/checkouts`, taken out of `DISK_BUDGET_GIB` (the daemon reports the budget less this and the blob cache, and refuses to start unless both fit). Needs `CHECKOUT_AGENT_URL`. `0` disables them. A build also needs free space for four times the budget plus 10 GiB. |
| `CHECKOUT_WORKSPACES_TTL` | `6h` | How long a prepared workspace is used after it is built. |
| `CACHE_IMAGES_GIB` | `0` | Budget for runner-cache masters copied into `CACHE_IMAGE_DIR` for `create {..., cache_grant}`, taken out of `DISK_BUDGET_GIB` like the checkout workspaces. Needs `CACHE_IMAGE_DIR` and `CHECKOUT_AGENT_URL`. `0` refuses grants. See "Guest to host: cache images". |
| `CACHE_IMAGES_TTL` | `24h` | How long a copied master stays after a sandbox last attached it; checked every 10 minutes. |
| `GUESTS_REACH_SERVER` | `false` | With `SERVER_URL` set and this false, the daemon resolves `SERVER_URL` at startup (retrying cluster DNS for a minute) and drops guest traffic to those addresses and port. |
| `LOG_LEVEL` | `info` | slog level. |
| `SANDBOXD_CONFIG` | | A file of `KEY=VALUE` lines (`internal/envfile`) that fills any variable above the environment leaves unset. With `sandboxes.vmm.enabled` the chart puts the deploy-varying ones in a ConfigMap read this way. Without `vmm.inPlaceUpgrades` the Pod carries a checksum of it, so a change rolls the Pods; with it, the kubelet refreshes the file, the daemon reports the hash of what it loaded at startup (`sandboxd_config_info{sha256}`), and the deploy's updater restarts a daemon whose hash is stale in place, with a handover. `cmd/vmm` reads the same file. |
| `HANDOVER_FILE` | | A downward API file of the Pod's annotations (`sandboxes.vmm.inPlaceUpgrades`). An unexpired `sandboxes.tuist.dev/handover` marker naming this container turns the next SIGTERM into a handover (see Process model). |
| `FIRECRACKER_BIN`, `JAILER_BIN` (vmm) | `/proc/<vmm pid>/root/usr/local/bin/…` | The binaries vmm spawns, overriding the daemon's spec, so a daemon upgrade never changes the Firecracker under running VMs. |
| `VMM_SOCKET` | | The vmm container's socket (see Process model). Set, the daemon spawns every VM through it and places VM cgroups under vmm's cgroup; unset, it spawns them itself as before. |

### Validation scripts

`validation/` holds the end-to-end checks used during bring-up and after
every image change: `validate-job.sh` runs create, exec, pause, resume and
delete against a node's admin API from a Job in the cluster;
`validate-account-image.sh` boot-qualifies one converted account image the
same way: its Job downloads the artifact (the presigned URL arrives over exec
stdin, never in an object), checks its SHA-256, installs it beside the kernel,
initrd and tools drive of the builder's template tag, then builds, creates,
checks the guest contract (and, unless `EXPECT_TOOLS_DRIVE=0`, that the guest
binaries are bound read-only from the tools drive), pauses, resumes and
removes it (`INSTALL_VIA=daemon` installs through the daemon's
`install_template` artifact path instead, as `img-<sha256>`);
`managed-agents-smoke.sh` runs a two-turn Managed Agents session across a
pause and resume on a connected environment; `managed-agents-chat.sh` is an
interactive terminal session on the same path. `validate-cache-drive.sh`
runs only on a disposable GitHub-hosted KVM runner
(`sandbox-orbs-validation.yml`, `cache_drive` input): it fills a Go cache
in a CI-shaped container and measures it attached to a sandbox.
`validate-runner-cache-master.sh` (`runner_cache_master` input) instead
makes a master with runner-cache's `LocalImages` (`validation/cachemaster`),
fills it with the Linux runner image, and attaches it at the sandbox's own
paths and at the runner's. `validate-checkout-cache.sh` (`checkout_cache`
input) binds a volume's checkout-relative path (`server/deps`) into a
checkout inside the guest, in a clone of a disk snapshot and in a create from
that snapshot's archive. `validate-cache-snapshot.sh` (`cache_snapshot` input)
compares template creates with and without the cache placeholder, with a
cache swapped in, and today's disk-snapshot cold boot.
`validate-memory-snapshot.sh` (`memory_snapshot` input) forks a sandbox
running a loopback server from a disk snapshot saved with memory and checks
each fork keeps the server, its tmpfs and workspace, gets its own hostname
and kernel random bytes, then compares its `boot_ms` with disk-only clones,
on the default configuration and on production's (Diff snapshots,
userfaultfd resumes, balloon).
`validate-tools-drive.sh` (`tools_drive` input, `default` and `ci`) deletes the
guest binaries from a template's rootfs, shows the template cannot boot
without `TOOLS_DRIVE`, then checks with it that every guest, from the shape
snapshot (with and without a cache drive), after a warm resume, and cold booted
from a disk snapshot and from its archive, runs the drive's binaries,
read-only.

### Admin API

`POST /v1/sandboxes {id?,template,template_tag?,vcpus,memory_mb,workspace_gb,hostname,from_disk_snapshot?,cache_image?,from_archive?}`
returns `{id, boot_ms, memory_restored}`; `POST /v1/sandboxes/{id}/{pause,resume,delete}`
(`pause` takes an optional `{sync_disks}`); `POST
/v1/sandboxes/{id}/save_disks {snapshot_id,memory?}`; `POST
/v1/disk_snapshots/{id}/archive {part_size,part_urls}` (`archive_disks`);
`POST /v1/sandboxes/{id}/exec {cmd,env,cwd,timeout_ms}` returns
`{stdout,stderr,exit_code,duration_ms}`; `POST
/v1/sandboxes/{id}/worker/{start,stop}`; `GET /v1/sandboxes`, `GET
/v1/sandboxes/{id}`, `GET /v1/templates`; `POST
/v1/templates/{name}/{tag}/build {vcpus,memory_mb}`; `POST
/v1/templates/{name}/{tag}/install {image?,artifact?,rootfs_bytes}`.

### Process model

With `sandboxes.vmm.enabled` (step 2a of seamless daemon restarts; in-place
upgrades, step 2b), the Pod has a second container, `vmm` (`cmd/vmm`, the same
image), that spawns the VMs so they sit in its cgroup instead of the
daemon's container's. The server resizes `vmm`, not `sandboxd`, whose own
resources are fixed (`Tuist.Kubernetes.Client.sandbox_vm_container/1`; the
runners-controller sums both). The daemon opens one connection per VM to
`VMM_SOCKET` (`internal/vm/vmm.go`) carrying the `Spec` and, as SCM_RIGHTS,
its own mount namespace and the VM's cgroup; vmm runs the jailer under
`nsenter --mount` into that namespace, so it sees the daemon's network
namespaces and lazy-disk mounts without any mount propagating to the host,
and holds Firecracker's output and `firecracker.log`. The Pod shares one PID
namespace (`shareProcessNamespace`), so the daemon still reads
`/proc/<pid>`; vmm reports exits over the connection. A VM lives as long as
its connection, unless the daemon detached it: vmm then keeps it for the
next daemon, which `list`s and `attach`es it by pid and process start time,
and kills it if nobody attaches within ten minutes or after its own SIGTERM
(a 15 s grace). vmm spawns its own Firecracker and jailer
(`FIRECRACKER_BIN`, `JAILER_BIN`) and reports its Firecracker version in
hello, which the daemon adopts. The daemon also holds its hello connection
open and restarts when vmm does (vmm's VMs died with it and its cgroup
moved).

SIGTERM pauses every VM, except a handover (step 2b,
`sandboxes.vmm.inPlaceUpgrades`). The chart makes the DaemonSet `OnDelete`
and the deploy runs `.github/scripts/sandboxd-upgrade.sh`: for a Pod that
differs from the DaemonSet only in the `sandboxd` image, it waits for
`sandboxd_handover_blocked{reason=~"lazy_disks|memory_loading"}` to reach
zero (up to ten minutes), annotates the Pod with `{container, until, nonce}`, waits for the
daemon's `handover armed` log with that nonce and the new ConfigMap's hash,
and patches the container's image; the kubelet restarts only that
container. A Pod already on the current revision whose
`sandboxd_config_info` differs from the ConfigMap's hash restarts the same
way, with a patch that names the same image another way (`<tag>`,
`<tag>@<digest>` or `<repository>@<digest>`). Keep it a spec change: a daemon that exits on its
own (a SIGTERM) is restarted under the kubelet's crash back-off, and on
staging the second such restart in a minute left the node without a daemon
for 48 s. Any other difference replaces the Pod, after the same wait for
lazy disks: a restore still streaming its disks cannot pause, and a Pod
deleted under it leaves the sandbox in error. An armed daemon stops its
workers and detaches each running VM, recording `handover {pid, start}` in
its metadata; VMs whose memory it still serves through userfaultfd, whose
disks still arrive through its mounts, or that vmm refuses are paused
instead. A warm restore's memory, or a resume's with `UFFD_RESUMES` (about a
second), is served only until it is all on the node: the daemon then
unregisters it from the userfaultfd (`uffd.Options.Release`) and the kernel
zero-fills the pages the balloon drops, as the daemon did.
`vmm.image.tag` pins vmm (and Firecracker) separately; the deploy keeps the
live one unless the values set it. The updater compares vmm by the digest the
Pod runs, so adding or dropping that digest after the tag only moves the Pod
to the new revision; another digest replaces it. Deploys run the updater of
the workflow's own commit, also for an older `commit_sha`. Do not revert that
updater while the DaemonSets pin a vmm digest: the one before it replaces
every Pod. For the same reason, do not re-run a deploy run from before
`5c25b251d3`, which uses its own old updater: dispatch the workflow from `main`
with that `commit_sha` instead.

Remote execution workers (`infra/helm/remote-execution`,
`workers.vmm.{enabled,inPlaceUpgrades,tag}`) use the same layout and
updater, with `workers.vmm.tag` always pinned. What a handed-over VM
depends on stays in the Pod's environment, so changing it replaces the
worker: `TEMPLATE_TAG` (the `template` init container installs it) and
`JAIL_UID_BASE`. An in-place restart keeps the workers' VMs but not an
action executing in one (`exec` ends with the daemon's connection). The blob
cache survives restarts and replacements, on the node's disk. Their deploy waits for a replaced worker
to hold no VM (`SANDBOXD_UPGRADE_REPLACE_IDLE_SECONDS`).

The jailer parent exits as soon as it has forked Firecracker into the new
pid namespace, so the daemon sets itself as child subreaper, reads the pid
from `<jail>/root/firecracker.pid` and reaps that pid itself. Killing a VM
is SIGKILL to the spawn's process group and to that pid. Before every spawn
the daemon removes the previous run's API socket, `v.sock`, `/dev/kvm` and
`/dev/net/tun` from the jail root: Firecracker will not bind over an
existing socket and the jailer's `mknod` fails on an existing node.

Template artifacts are hard-linked into jails (`vmlinux`, `mem`,
`snapshot`) and must stay world-readable; the daemon never chowns a hard
link. The build hands every shape file to root before marking it ready: a
jail uid is a reused slot, so a template file it owned could be rewritten
by a later sandbox in that slot for every sandbox restored after it.
Startup deletes a shape holding any file the daemon does not own, and the
next create rebuilds it instead of trusting its contents. Firecracker
opens the `File` memory backend read-only, so sharing the template memfile
across sandboxes is safe; the first pause replaces the link with the
sandbox's own memory file.

### Startup and recovery

Every jail directory is read back on startup. A sandbox with a `handover`
record is re-attached when vmm still holds a live VM with that pid and start
time and its disks are there: the daemon checks Firecracker's API (id,
state Running), re-attaches the netns under `/var/run/netns` (`ip netns
attach`, the restarted container's own mount namespace has none), pings the
agent and keeps it `running` (`sandbox re-attached`). Any failure kills the
VM and takes the cold-boot path below, as do VMs no sandbox claims.
Otherwise a sandbox recorded as `running` lost its VM. Its disks have moved
on since whatever memory image sits beside them (its last pause, or the
template memfile for generation 0), and Firecracker treats the disks as
part of a snapshot, so that image is never restored: the sandbox becomes
`paused` with `cold_boot` set when its rootfs, workspace and kernel are
present, and `error` otherwise. The next `resume` of a `cold_boot` sandbox
boots the kernel on its own disks instead of loading a snapshot, discards
the stale `mem` and `snapshot`, and clears the flag. For the guest this is a
power cut: processes are gone, data it had flushed survives with its
journals replayed on mount, and writes still in its page cache (up to ext4's
5 s commit interval) are lost;
the next pause writes a fresh pair. A cleanly paused sandbox keeps its
memory image, because the pause path pauses the VM, snapshots, then kills
it, so nothing touches the disks afterwards, unless another Firecracker
version wrote that image (`firecracker_version` in its metadata, empty
before it was recorded): it is set to `cold_boot` too, because this version
cannot load it. The daemon exits at startup when it cannot read its own
Firecracker version. A data directory with no template yet (a Pod that
started before the template installer seeded a freshly provisioned node) is
waited on for up to 75 s, under the liveness probe's first kill, before the
daemon exits. Jail directories without
`metadata.json` (an interrupted create or template build), `*.building`
shape directories, shapes another Firecracker version took or built with a
workspace other than `TEMPLATE_WORKSPACE_GB`, and every `sbx-*` netns of a
sandbox not re-attached are removed.

On SIGTERM the daemon stops every running worker (SIGTERM, then SIGKILL
after `STOP_WORKER_GRACE`; the SDK worker force-stops its work item and
Anthropic re-queues the session on its next event) and pauses every running
sandbox, syncing its disks like the server's pauses, within `SHUTDOWN_TIMEOUT`, so a rollout restores memory rather than
cold booting, except one that changes the Firecracker version. Whatever is still running at the deadline takes the cold-boot
path on recovery.

Server deployments publish the daemon image as `sha-<commit>` of the last
commit that changed `infra/sandboxd` (outside its Markdown) or its publisher,
so other deploys leave the DaemonSet untouched; a server-only re-promotion
keeps the live daemon. The values-file tags only seed a first install.

Lifecycle commands (`create`, `resume`, `pause`, `delete`) run detached
from the WebSocket that delivered them, with their own timeouts, so a
dropped connection cannot abort a snapshot half-way; `exec` is cancelled
with the connection (its output has nowhere to go), which kills the guest
process, and so are `archive` and `archive_disks`, whose multipart upload
the server aborts once their connection ends (`copy_disks` keeps running:
its snapshot stays on the node). Events that cannot be delivered are queued (bounded) for the next
connection. The read loop does not wait for in-flight commands when a
connection ends, so a long snapshot or template build never keeps the node
from reconnecting or from draining on shutdown; a result that outlives its
connection is sent on the next one, where the server drops the unknown id.
A connection the server replaced with `reconnect` does not cancel its
commands (see "Node to server").

The guest is untrusted (root inside the VM can replace the agent), so the
daemon bounds what it takes from it: a vsock frame is at most 4 MiB, exec
output past 2 MiB is not streamed to the server, worker output is logged at
most 5000 lines of 4 KiB, and the console log is capped as above. Files in
the jail root, which belongs to the jailed Firecracker's uid, are never
opened through a symlink, and console output never travels to the server
inside an error.

### Metrics

`sandboxd_create_seconds`, `sandboxd_resume_seconds`,
`sandboxd_pause_seconds`, `sandboxd_template_build_seconds{shape}`
(histograms), `sandboxd_sandboxes{state}`, `sandboxd_workers_running`
(gauges), `sandboxd_operations_total{op,result}` (`result` is `ok`,
`error`, `refused` for a command the sandbox could not take yet and the
server retries: disks still loading from an archive or a pause in progress,
`busy` for a pause refused while a worker, exec, terminal or port
connection holds the sandbox (retried every 15 s for as long as it does),
or `cancelled` for one a resume, a delete or
the end of its connection stopped, such as an archive a server rollout
cut off) and
`sandboxd_sandbox_deaths_total{cause}` (counters; `cause` is `oom` when the
VM's cgroup counted an OOM kill, `exited` for any other unexpected exit,
`wedged` when the daemon killed a VM whose Firecracker stopped answering,
`unusable` when the daemon gave up on a VM it could not stop or serve; the
last two are exported at 0 from startup for their alert).
Each report also sets `sandboxd_vm_reserved_bytes`, `sandboxd_vm_anon_bytes`
and `sandboxd_vm_file_bytes` (the running VMs' guest memory and what their
processes hold, summed over the node) and observes every running VM's
resident share of its guest memory in `sandboxd_vm_resident_share`.
`sandboxd_lifecycle_phase_seconds{phase}` breaks down fixed lifecycle phases;
`sandboxd_config_info{sha256}` names the configuration file the daemon loaded;
`sandboxd_handover_blocked{reason}` counts running sandboxes a handover would pause (`lazy_disks`, `memory_loading`, which includes `UFFD_RESUMES` resumes still filling, phase `memory_fill`).
`sandboxd_blob_cache_requests_total{result}`, `sandboxd_blob_cache_fetched_bytes_total` and `sandboxd_blob_cache_bytes` cover the blob cache. sandbox IDs are never labels.
Remote execution workers run this daemon too and export the same names under
`job="remote-execution-workers"` (also `container="sandboxd"`), one create and
delete per Bazel action, which no `sandbox_events` row records. Select
`job="sandboxd"` for the sandboxes the server places.
Delete overlaps process exit and network teardown,
but retains files, the instance reference and slot until both succeed.

### Development

The module is in the root `go.work`; use `GOWORK=off` to test its standalone
dependency graph. `go test ./...` runs on macOS: the
Linux-only syscalls (FICLONE, wait4, prctl) sit behind build tags with
stubs, and `internal/fakevm` stands in for Firecracker. Fake-VM fixtures
inject a small file copy so lifecycle tests also run on Linux filesystems
without reflinks. Production defaults to strict `vm.Reflink`; its file test
checks clone isolation on supporting filesystems and rejection without a
copy fallback on unsupported ones. Anything that
needs KVM (a real boot, the jailer, tap devices) can only be exercised on
a node, ideally through `ADMIN_ADDR` on staging.
