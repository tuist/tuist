# sandbox-image

Guest side of the Firecracker sandboxes run by `infra/sandboxd`: the kernel,
the rootfs and the three binaries that live in it. The host side, the vsock
protocol and the node layout are specified in `infra/sandboxd/AGENTS.md`; this
node only covers what is inside the VM and how the template reaches a node.

## Contents

| Path | What |
|---|---|
| `cmd/sbx-init` | PID 1. Mounts proc, sysfs, devtmpfs, devpts, /dev/shm, /run, /tmp and cgroup2; names the guest from the kernel command line; configures `lo` and `eth0` (`10.0.0.2/30`, default route `10.0.0.1`, MAC left to the VMM) with netlink; writes `/etc/resolv.conf`, `/etc/hostname` and `/etc/hosts`; creates `/workspace` and `/mnt/memory`; supervises `sbx-agent` with 1s to 30s backoff; reaps orphans; powers off on SIGTERM (and on SIGINT, which is what Firecracker's ctrl-alt-del becomes). Logs to the console and `/dev/kmsg`. Linux-only; the non-Linux build is a stub. |
| `cmd/sbx-agent` | vsock server on port 5000. `-listen tcp://127.0.0.1:5000` runs it on a TCP socket for development. When the guest has a virtio balloon (sandboxd's `BALLOON_FREE_PAGE_REPORTING`), it also checks every 30 s and, after two intervals with the guest's CPU under 5% busy, writes the page cache above 64 MiB to the root cgroup's `memory.reclaim` (`internal/guest/reclaim.go`); free page reporting then hands those pages back to the host. Without a balloon it never reclaims. |
| `cmd/sbx-worker` | Runs one already-claimed Managed Agents work item with the Anthropic Go SDK's `EnvironmentWorker.HandleItem`, one Gemini Managed Agents interaction (`SBX_GEMINI_INTERACTION_ID` + `SBX_GEMINI_LEASE_TOKEN` over `wss://.../v1beta/interactions:streamForEnvironmentRuntime`, executing the 7 built-in shell and `os.Root`-confined file tools with in-band heartbeats), or, with `SBX_CLAUDE_CODE_WORK_ORDER`, one Claude Code session's `claude self-hosted-runner` (see `infra/claude-code-runners/README.md`). Started by that runner with `CLAUDE_RUNNER_CLAUDE_BIN`, it is the session wrapper: it runs `SBX_CLAUDE_CODE_SETUP_SCRIPT` once (`session_setup.go`: in the checkout, output only in `~/.claude-code-setup.log`, without session credentials, 10 minutes at most), adds `TUIST_OIDC_TOKEN` and execs Claude Code, keeping stdin and fd 3. It must stay root-owned in the guest so sessions cannot change it. With `SBX_CHECKOUT_PATH` and `SBX_CHECKOUT_COMMIT` (`checkout.go`), it copies the host's checkout master to the runner's clone before the runner starts (macOS: the image in `SBX_CHECKOUT_SHARE`; Linux: a tar over vsock port `SBX_CHECKOUT_VSOCK`, accepted only with its end-of-archive blocks) and exports that commit's objects in CI's export format after the runner exits. A repository already at the path that holds `.git/sbx-checkout-prepared.json` came from the host's prepared workspace: the worker moves that marker to its export state instead of seeding. A failed checkout only costs the clone; it never stops the session. For a sandbox's first runner it also puts a clone's Git index back after the runner strips `.git` (`clone_index.go`), so the runner's reset writes only changed files. That relies on undocumented runner behavior: when bumping Claude Code, check that a session on an existing clone still logs `clone index restored` and that its reset stays short. |
| `cmd/sbx-macos` | Stdin bridge for Tart guest execution and managed workers, built for macOS guests and the `linux-*` templates' Linux guests. Process-group fencing tests must run on macOS; the provider image workflow gates publication on that suite. The Dockerfile's `go test` skips it: a build step has no init to reap the fenced group. |
| `internal/protocol` | Request and response frames, newline-delimited JSON. |
| `internal/exec` | Command registry: process groups, streamed stdout/stderr, timeouts (exit 124), kill by exec id. |
| `internal/agent` | Op dispatch behind a `System` interface, tested over `net.Pipe`. |
| `internal/guest` | The Linux implementation of `System`: `clock_settime`, `sethostname`, neighbour flush, workspace disk, cache drive. Stubs elsewhere. |
| `internal/sysconfig` | Rendering of the hostname, hosts and resolver files and kernel command line parsing. |
| `Dockerfile`, `install-template.sh` | Template image and its entrypoint. |
| `agent-home` | The skill installed into `user`'s home. |

The rootfs is Ubuntu 24.04 with the apt toolchain listed in the Dockerfile plus
Node.js 22 (nodesource), the GitHub CLI, `mise` (activated from
`/etc/profile.d/mise.sh`, shims in non-interactive shells) and the Anthropic
`ant` CLI 1.30.0 as a fallback worker; its .deb installs a single `/usr/ant`
binary, symlinked to `/usr/local/bin/ant`. Claude Code is installed at
`/usr/local/bin/claude`, pinned by `CLAUDE_CODE_VERSION`/`CLAUDE_CODE_SHA256`
to the version `sbx-worker` expects (`claudeCodeVersion` and
`claudeCodeChecksums` in `cmd/sbx-worker/claude_code.go`). The copies here, in
`infra/claude-code-runners/Dockerfile` and in tart-kubelet's
`internal/macosandbox/tools.go` must match; `claude_code_pins_test.go` fails
when one drifts, so bump all of them together. `agent-browser` (pinned by
`AGENT_BROWSER_VERSION`, matching Amp's default orb image) is installed
globally, with its Chrome for Testing in `/home/user/.agent-browser` and the
browser's system libraries from apt. Amp Desktop's stack is baked in too:
`/opt/amp-wayland` (labwc and waymote, one layer of Amp's orb image fetched by
`AMP_WAYLAND_LAYER` digest) and the apt packages Amp's custom-image contract
lists. Nothing of it runs until Amp starts the Desktop session, and Amp
installs Google Chrome on that first start. `sbx-init` creates `/run/lock`,
which Amp's app installer locks.

Agents get the project's Tuist data without setup. The Tuist CLI is at
`/usr/local/bin/tuist`, pinned by `TUIST_VERSION`/`TUIST_SHA256` in
`tuist-cli.env` to a release that signs in with the sandbox's workload
identity. `.github/workflows/update-tuist-cli.yml` bumps both with
`mise.toml`'s pin. The tools drive carries it and binds it over the rootfs's
copy, and the pin file is outside the rootfs source, so a bump reaches
repository disk snapshots without making them unusable.
Struo is at `/usr/local/bin/struo`, pinned by `STRUO_VERSION`/`STRUO_SHA256`, with
`libasound2t64`, which its binary links. Thread agents build and test with it
first (`Tuist.Threads.Agent`), and it reports progress to the file every
sandbox command names in `STRUO_PROGRESS` (`Tuist.Sandboxes.Commands`).
`agent-home/skills/` becomes `~/.claude/skills/`, which both Amp and Claude
Code read. The image deliberately ships no MCP configuration: a preinstalled
server adds its tools to every session, fails for accounts that did not connect
the sandbox, and duplicates connectors users already have. The server still
accepts sandbox identity tokens at `/mcp` for anyone who adds it themselves.

## Boot contract

- Kernel command line: `console=ttyS0 reboot=k panic=1 pci=off root=/dev/vda rw
  rootfstype=ext4 init=/sbin/sbx-init sbx.dns=<ip,ip> sbx.hostname=<name>`.
  `sbx.dns` is comma separated and falls back to `1.1.1.1`; `sbx.hostname`
  falls back to `sandbox`.
- With `TOOLS_DRIVE` the kernel also gets `initrd` and the read-only tools
  drive (see "Tools drive"); `root=` and `init=` then pass through `sbx-boot`.
- `/dev/vda` is the rootfs. `/dev/vdb` is the workspace disk: attached but not
  mounted when the template snapshot is taken. `sbx-init` never touches it.
- `configure` over vsock owns `/dev/vdb`. With `format_workspace: true` it
  unmounts anything already at `/workspace`, runs `BLKFLSBUF` on the device,
  `mkfs.ext4 -q -F -L workspace` and mounts it. Without the flag it flushes and
  mounts only when nothing is mounted at `/workspace` yet, and otherwise leaves
  it alone. The flush is there because the block layer may still hold zero
  sectors it cached from the empty template disk before the sandbox's own disk
  file was substituted under the same device.
- `configure` logs a failure to write `/etc/hostname`, `/etc/hosts` or
  `/etc/resolv.conf` (a guest can fill its root disk) and goes on to the
  neighbours and the workspace, so a full root disk never stops a resume.
- `/dev/vdc`, when sandboxd attaches one, is a private clone of a runner-cache
  volume (or, in a template snapshot built with `CACHE_DRIVE_IN_TEMPLATE`, a
  blank 1 MiB placeholder). After the workspace, `configure` runs `BLKFLSBUF`
  on it and, when it holds ext4 and nothing is mounted at `/mnt/tuist-cache`,
  mounts it there read-write with `noatime`. Each `~/` spelling of its
  `.tuist-paths` manifest (tuist-cache-volume's layout: `data` or the
  spelling's sha256) is bound at that path under `user`'s home, with the
  missing directories created and the subtree handed to `user`. Absolute and
  home-escaping spellings are skipped, and so is a symlinked path component.
  Relative spellings (`server/deps`) are relative to the CI job's checkout:
  `sbx-worker` binds them into the session's checkout after seeding it
  (`BindCheckoutCache`), only where the checkout has nothing or an empty
  directory at that path, so a repository snapshot's own deps win.
  `validate-checkout-cache.sh` in sandboxd proves it on KVM.
  A cache problem is logged and never fails `configure`; a resume finds the
  mount in place and does nothing, and a cold reboot mounts it again.
- `sbx-agent` listens on vsock port 5000, one request per connection. The
  frames are the ones in `infra/sandboxd/AGENTS.md` plus the optional boolean
  `format_workspace` on `configure`. `exec` runs as root with `/workspace` as the
  default cwd and `PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin`,
  `HOME=/root`, `LANG=C.UTF-8` merged under the request's env. A `started`
  frame carries the exec id that `kill` targets; a timed out command is
  killed and reported as exit 124. `pty` (protocol version 2) runs a login
  shell, or one `bash -lc` command, on a new terminal as `user` in
  `/workspace` and, after its `started` frame, carries binary PTY frames
  both ways (`internal/protocol`: data, resize, EOF, signal; exit last); a
  caller that goes away hangs the shell up. With `pipes` (protocol version
  4) the command runs without a terminal, as under sshd: stdout and stderr
  come in frames of their own, and jobs it leaves behind outlive the
  session. `connect` (protocol version 3)
  dials `port` on the guest's loopback (`127.0.0.1`, then `::1`) and, after
  its `started` frame, carries that TCP connection's bytes both ways. The
  caller's half-close reaches the guest's port as one, but the guest's end
  of stream closes the whole vsock connection: Firecracker does not pass a
  guest's vsock half-close to the host.
- `sbx-worker` reads `ANTHROPIC_SESSION_ID`, `ANTHROPIC_WORK_ID`,
  `ANTHROPIC_ENVIRONMENT_ID`, `ANTHROPIC_ENVIRONMENT_KEY`,
  `ANTHROPIC_WORK_SECRET` and optionally `ANTHROPIC_BASE_URL` (honoured by the
  SDK client itself), plus `SBX_WORKDIR` (default `/workspace`) and
  `SBX_MAX_IDLE` (Go duration, default `30s`). It exits 0 after a clean end,
  an idle timeout, a session termination, a lost lease or a SIGTERM, and 1
  otherwise. A lost lease includes a claim whose heartbeats never succeed
  (unreachable API, permanent heartbeat 4xx): the SDK retries for 5 minutes,
  logs `lease assumed lost` at Error level and returns nil, so exit 0 means
  done or released, not served.

## Building

The module is not listed in the repository `go.work`, so run Go with
`GOWORK=off` from this directory:

```
GOWORK=off go vet ./... && GOWORK=off go test ./...
GOWORK=off CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build ./cmd/...
docker build --platform linux/amd64 -t sandbox-template:dev .
```

`go test ./...` runs on macOS: vsock and the Linux syscalls sit behind build
tags and the `System` interface. The Dockerfile builds the binaries natively
and cross-compiles them, assembles the Ubuntu 24.04 guest under emulation when
the host is not amd64, and formats the rootfs natively with `mkfs.ext4 -d`.
Build args: `KERNEL_URL` (Firecracker CI 6.1.155 by default) and `KERNEL_SHA256`
(always checked, so pass both or neither), `NODE_MAJOR`, `AMP_WAYLAND_LAYER`,
`VERSION` (stamped into `sbx-agent`'s `agent_version`), `ANT_VERSION`,
`MISE_VERSION`, `AMP_VERSION` and `AGENT_BROWSER_VERSION`, each with a `_SHA256`
of the file it downloads that a bump must update with it, `STRUO_VERSION` and `STRUO_SHA256` (the release's
`struo-<version>-x86_64-unknown-linux-gnu.tar.gz` and its `.sha256`). The
Tuist CLI is not a build arg: `tuist-cli.env` holds `TUIST_VERSION` and
`TUIST_SHA256` (the release's `tuist-linux-x86_64.tar.gz` and its line in
`SHASUMS256.txt`). The nodesource and GitHub CLI apt keys are committed in
`apt-keys/`; when either repository starts signing with a new key, `apt-get
update` fails and the file needs replacing. Apart from signed apt and apk
packages, only the kernel's `.config`, a text file nothing runs or reads, has no
hash. agent-browser's Chrome is `CHROME_VERSION` and `CHROME_SHA256`;
`.github/workflows/update-sandbox-chrome.yml` opens a pull request when Google
releases a new stable version. Merge it promptly: nothing merges it for you, and
until then sandboxes miss that release's security fixes. mise stays at its pin until
someone bumps it; Renovate only follows the one in `.github/actions/mise`.

`GUEST_IMAGE` (default `guest`, the stage above) names what the template
boots, and `TEMPLATE_NAME` (default `default`) what `metadata.json` records.
Any linux/amd64 image pinned by digest works: the `agents` stage copies the
guest binaries in and runs `scripts/guest-contract.sh`, which installs nothing
and fails naming what the image lacks (`/bin/bash`, `git`, `sudo`,
`mkfs.ext4`, `resize2fs`, a UID/GID 1000 account and the like). It names UID
1000 `user` as well when the image calls it something else (the Linux runner
image's `runner`), adds `builder` on 2000 and `user`'s passwordless sudo, and
writes the image's `ENV` to `/etc/profile.d/00-image-env.sh`, since a rootfs
has no image config. Install the result with the same `TEMPLATE_NAME`.

The `ci` template is built from the Linux runner image pinned by
digest in `ci-guest-image`. `sandbox-image.yml` publishes it with every
template tag as `<tag>-ci`; the file is part of the template's source, so
bumping it publishes a new tag, and a published tag never changes (a node
keeps a tag it already installed). `sandboxes.ciTemplate.enabled` adds a
second init container to the installer that seeds it under
`templates/ci/<tag>` with its own `ROOTFS_SIZE` (`sandboxes.ciTemplate.rootfsGiB`,
16: the server reserves a template's full rootfs size against the node's disk
budget for each sandbox, and 30 fit one `ci` sandbox per canary node). Like
any size change, a new one reaches nodes with the next template tag. `validate-ci-template.sh` in
sandboxd boots the same pin on KVM (`sandbox-orbs-validation.yml`,
`ci_template` input).

The `android` template is the Dockerfile's `android` stage (the default guest
plus an Android SDK under `/opt/android`: pinned cmdline-tools, platform-tools,
emulator and the Google APIs API 34 x86_64 system image, whose ARM
translation runs arm64-only APKs (4.5 GB unzipped), each checked by SHA-256, and
emuview, the emulators' live view, whose gRPC stubs the stage generates from
the emulator's own proto) booting the KVM guest kernel that `android-kernel` names (its URL, then
its SHA-256, which the build checks), a
`sandbox-kvm-kernel@<kernel>-<revision>` release
(`infra/sandbox-kvm-kernel`). `sandbox-image.yml` publishes it with every
template tag as `<tag>-android` (`imagebuild.sh android android` with
`KERNEL_URL`), so the kernel release must exist before a template build that
names it. `sandboxes.androidTemplate.enabled` lists it in sandboxd's
`INSTALLABLE_TEMPLATES` (always on demand, `rootfsGiB` 24), and the deploy
then verifies the `-android` image's provenance too. The server's cloud
Android emulators (`Tuist.Sandboxes.Simulators`) create sandboxes of it.
The stage writes the emulator's `package.xml`, which its zip lacks and
avdmanager needs, and creates and removes a Pixel AVD to prove the SDK
works; emulators themselves need KVM, which no image build has.

## Tools drive

The `tools` stage writes `tools.ext4`, a read-only ext4 drive labelled
`sbx-tools` holding the guest binaries at their guest paths
(`internal/toolsdrive.Files`), and `initrd`, a newc initramfs whose `/init` is
`cmd/sbx-boot`. The template image carries both and the installer copies them
beside `rootfs.ext4`. With sandboxd's `TOOLS_DRIVE`, the kernel runs `sbx-boot`
first: it mounts the root from the command line, finds the drive by its label
(only `vd*` disks; the cache drive shifts device numbers), binds each file
read-only, `nosuid` and `nodev` over its rootfs path (creating a missing
target), unmounts the drive, switches root and execs the command line's
`init`. Without a drive, or when a step fails, it boots the rootfs's own init
and says so on the console (`sbx-boot:` lines in `firecracker.log`).
`configure` never mounts a disk labelled `sbx-tools` as the cache.
With sandboxd's `TOOLS_PMEM` the drive is a virtio-pmem device instead
(`/dev/pmem*`, also searched): `sbx-boot` mounts it `dax=always`, falling
back to a plain mount, so guests execute the binaries from the host's shared
pages. The initramfs carries an empty `sbx-boot-pmem` file to tell sandboxd
it does this. DAX needs 4 KiB blocks, so the `tools` stage formats with
`-b 4096` and rounds the drive to 2 MiB, Firecracker's pmem alignment. The
6.1.155 kernel has `VIRTIO_PMEM`, `LIBNVDIMM`, `ZONE_DEVICE`, `FS_DAX` and
`OVERLAY_FS`, but not `EROFS_FS`.
The rootfs keeps its own copies of the binaries until every node boots this
way; sbx-imagebuild still writes them. `validate-tools-drive.sh` in sandboxd
deletes them from the rootfs and boots on KVM.

`metadata.json`'s `rootfs_source` (`sbx-imagebuild -rootfs-source`, from
`.github/scripts/sandbox-rootfs-source.sh`) is the last commit that changed
the rootfs's inputs, leaving out the binaries the drive binds over it, tests
and documentation. A repository disk snapshot of an older tag with the same
source boots the current tag's drive (sandboxd's `create`), so a guest
binary change no longer makes those snapshots unusable. A binary that needs
something new in the rootfs has to change an input the script counts, such
as the Dockerfile.

## Image builder

`cmd/sbx-imagebuild` (`internal/imagebuild`) makes the same `rootfs.ext4` and
`metadata.json` as the `agents` and `rootfs` stages without running anything
from the image, so it can be pointed at an image we did not build. It reads an
OCI image layout holding one linux/amd64 image (gzip or uncompressed layers,
every blob checked against its digest), flattens the layers in memory with
overlay semantics (whiteouts, opaque directories, hard links, entries under
symlinked directories such as `/sbin`), and resolves every path inside the
tree, so no symlink in the image can reach the host: nothing is extracted. It
then applies the guest contract as file edits (`contract.go`): the tools
`guest-contract.sh` requires must exist and be executable, and `user`,
`builder`, their homes from `/etc/skel`, subordinate ranges, the sudoers
drop-in and the image's `ENV` (from its config, quoted as dash's `export -p`
writes it) are written the way useradd and the script would. The guest
binaries replace whatever the image has at their paths, root-owned. Device
nodes are dropped; a `..` entry, a hard link to nothing, an image over
`-max-content-gib` or `-max-entries`, or a missing contract piece fails with
its name. The tree is written as one tar and formatted with `mkfs.ext4 -d`,
sized as the `rootfs` stage sizes it, which needs e2fsprogs 1.47.1+ with
libarchive: the Dockerfile's `imagebuild` stage (Debian trixie) carries it,
the binaries and `template-prepare.sh`.
`metadata.json` adds `image_digest`.

The conversion is reproducible: the same image, template name and builder
produce the same `rootfs.ext4`, `metadata.json` and artifact SHA-256, so a
rebuild that pushes an unchanged image keeps its `img-<sha256>` sandbox
template and the copies nodes installed. Every time it writes (file mtimes,
shadow's last-changed day, `built_at`, mke2fs's `SOURCE_DATE_EPOCH`) is the
image config's `created`, never before 2025-01-01, since a shadow entry
changed on day 0 forces a password change and breaks sudo. The filesystem
UUID and directory hash seed are derived from the image digest and template
name.

`scripts/imagebuild-parity.sh` builds a template both ways and fails unless
their inventories (`scripts/rootfs-inventory.py`: mode, owner, size, content
hash, hard links, symlink targets and xattrs) match, apart from useradd's
`passwd-`-style backups and `/etc/profile.d/00-image-env.sh`. That file is
compared line by line: the Dockerfile's `export -p` also catches build ARGs a
stage inherits from its parent stage and BuildKit's `OTEL_*` and
`TRACEPARENT` for the build, which the builder rightly leaves out, so those
are the only extra lines allowed. Then it packs the builder's rootfs into an
installer image. `sandbox-orbs-validation.yml`'s `imagebuild` input runs it for the
`default` and `ci` templates on a GitHub-hosted KVM runner and boots the result
with `validate-firecracker.sh` and `validate-ci-template.sh`.

Account images use `-source` instead of `-layout`: an anonymous pull of a
docker.io or ghcr.io reference pinned by SHA-256 (fixed token endpoints, no
Docker credentials, public addresses only, every blob checked, exactly one
linux/amd64 manifest), with tighter limits (4 GiB encoded, 8 GiB content,
12 GiB expanded layers including discarded content, 1M paths, 20 minutes).
`-upload-url-file` and `-result-file` go together: the rootfs and metadata are
tarred, gzipped and PUT to one presigned HTTPS URL without following
redirects, and the result file gets the archive's SHA-256 and sizes. A failed
build writes `{"error": ...}` there instead, bounded to 1 KiB with URLs
replaced, which the server shows the image's owner as `build_message`; keep
builder errors free of signed URLs and credentials.
`sandbox-image.yml` publishes the `imagebuild` target as `<tag>-imagebuild`;
the server (`Tuist.Images.Builds`) runs it as a non-root Kata Job in
`tuist-image-builds` only when `accountImages.builderImage` pins it by
digest. The Pod runs at most 20 minutes from its start on a node, after up to
30 minutes waiting for a seat. It has no Pod priority, since a preempting
one could evict a runner already running a customer's job; instead it is
pinned to the Linux runner fleet (`node.cluster.x-k8s.io/pool`) and the
runners-controller retires an idle warm runner for it when it waits.
sandboxd installs a converted artifact as template `img-<sha256>`
with `install_template`'s `artifact` (`ACCOUNT_IMAGES`); the server sends it
before a create of that template (`Tuist.Sandboxes`, account-checked by
`Tuist.Images.runnable/2`), and `validation/validate-account-image.sh` boots
one by hand on staging.

Releases use the builder. `sandbox-image.yml` runs `scripts/imagebuild.sh`
(OCI layout of the guest, then sbx-imagebuild) for both templates and builds
the final stage with `TEMPLATE_SOURCE=imagebuild-template` and that output as
the `imagebuild-template` build context; the final stage takes the kernel from
the `kernel` stage either way. The `agents` and `rootfs` stages stay as the
reference the parity check compares against and the default for a plain
`docker build`.

## Template init container

The final stage is Alpine with GNU coreutils and e2fsprogs and carries
`/template/vmlinux`, `/template/vmlinux.config`, `/template/rootfs.ext4` and
`/template/metadata.json`, which records the guest `user`'s `runner_uid` and
`runner_gid` (1000, the Linux runner image's `runner` UID, so CI-written
caches and checkouts need no ownership change) for sandboxd's prepared
checkout workspaces. The sandboxes chart runs it as the init container
of a template installer DaemonSet, separate from sandboxd's so a template
upgrade never restarts the daemon, with the node's `/data/sandboxes` mounted
at `/host` and `TEMPLATE_TAG` set
(`TEMPLATE_NAME` defaults to `default`, `TEMPLATE_DIR` to
`/host/templates/<name>/<tag>`, `ROOTFS_SIZE` to `12G`; the tuist chart sets
`sandboxes.rootfsGiB`, 20, and remote execution's `bazel` template keeps the
default). `install-template.sh` copies the files with `cp --sparse=always`
only when `rootfs.ext4` is missing from the target, into
`/host/template-staging/<name>-<tag>` (`TEMPLATE_STAGING_DIR`, which must share
the target's filesystem), renamed into place whole so a running daemon never
sees a partial tag, then writes `metadata.json` with `tag` and the installed
`rootfs_bytes` added and finally names the tag in `templates/<name>/current`,
which sandboxd without `TEMPLATE_TAG` follows. sandboxd
boots the template, snapshots it and writes the `ready` marker itself.

The rootfs travels dense inside the image layer, so the build sizes it to its
contents plus a quarter and 1 GiB, and a pull costs the node's image store
only that. The installer then grows the copy to `ROOTFS_SIZE` with `truncate`
and `resize2fs`, which leaves the file sparse at its used size on `/data`.
`RESIZE2FS_FORCE_ITABLE_INIT=1` zeroes the new inode tables as holes and marks
them initialised; without it the guest kernel's lazy init would write those
zeros, a few hundred MiB, into every sandbox's rootfs clone. A new size applies
to template tags installed afterwards; sandboxd grows the rootfs of existing
sandboxes to it online on their next resume or cold boot ("Rootfs growth" in
`infra/sandboxd/AGENTS.md`), which needs `resize2fs` in the rootfs.

## Deliberately not installed yet

No Android SDK, no Swift toolchain, no JDK, no Docker, no Xcode-adjacent
tooling. Erlang and Elixir are pinned under `/opt/erlang` and `/opt/elixir`,
with OTP-compatible Hex and Rebar under `/opt/mix`, for no-network actions.
Other language runtimes come from `mise` inside the sandbox. Ordinary vsock execs still run as root.
Amp bootstrap runs as `user` with passwordless sudo; see
[`../amp-orbs/README.md`](../amp-orbs/README.md) for its lifecycle, persistent
workspace, required egress, Desktop and rollout.
REAPI commands run as `builder` (UID/GID 2000, not `user`'s 1000, which has
sudo); preserve explicit command environments, `no_new_privs`, and host-only
vsock access so actions cannot obtain the root worker's scoped CAS credential. See [remote execution](remote-execution.md)
for the separate gateway, deployment and qualification workflow.
