# macOS Bazel remote execution

Actions whose platform asks for `OSFamily=Darwin` and `Arch=arm64` run on the
Mac fleet's Tart VMs. The design, the alternatives and the competitor research
behind it are in the "macOS remote execution" design document; this file is the
contract the code keeps. Linux remote execution is in
[`remote-execution.md`](remote-execution.md).

## Why macOS differs

Apple's license allows two macOS VMs per Mac at a time, a Tart VM takes tens
of seconds to boot rather than a Firecracker restore's milliseconds, and Mac
hosts are shared with macOS CI. So a macOS execution VM is not single-use: it
serves one project for many actions, several at a time, and is retired after
an idle period, an age or an action count. Isolation between actions moves
from the VM boundary to the guest, which this file specifies.

## Platform

| Property | Value |
| --- | --- |
| `OSFamily` | `Darwin` (required) |
| `Arch` | `arm64` (required) |
| `tuist-xcode-version` | an Xcode the fleet serves, such as `27.2`; optional, the VM's default Xcode without it |
| `tuist-memory-gb` | `4` or `8`; optional, `4` without it |

Any other property fails the action with `FAILED_PRECONDITION`. There is no
`tuist-image`: the Xcode bundle the VM boots is the image, chosen by the
control plane from `tuist-xcode-version`, and the executor points
`DEVELOPER_DIR` at `/Applications/Xcode_<version>.app` unless the action sets
it.

Bazel's Apple rules send no paths, only the Xcode and SDK they resolved:
`XCODE_VERSION_OVERRIDE` (such as `27.2` or `27.2.0.27B52`),
`APPLE_SDK_PLATFORM` and `APPLE_SDK_VERSION_OVERRIDE`. Bazel turns them into
`DEVELOPER_DIR` and `SDKROOT` only for actions it runs locally, and
apple_support's `wrapped_clang` refuses to run without them, so the executor
does the same (`appleEnv`): `XCODE_VERSION_OVERRIDE` selects the installed
`Xcode_<major>.<minor>[.<patch>].app` (`FAILED_PRECONDITION` when there is
none), and `SDKROOT` is that Xcode's `<platform><version>.sdk`, or its
unversioned `<platform>.sdk` when the version differs, with symlinks resolved:
`xcrun` and the compilers cache by the path they get. `tuist-xcode-version`
wins over `XCODE_VERSION_OVERRIDE`, and so does a `DEVELOPER_DIR` or `SDKROOT`
the action sets. The VM is chosen from `tuist-xcode-version` alone, so a build
whose Xcode is not the VM's default sets both.

## Routing

The gateway reads the action's platform (from the prefetched action, or the
action it reads to size it) and sends macOS actions to the server with
`platform: darwin` and `xcode_version`. They never take a lease: leases hold
Linux VMs. The server's `Tuist.RemoteExecution.MacosScheduler` runs them.

## Scheduling and capacity

`MacosScheduler` is one process per account, beside the Linux scheduler, and
like it keeps operations only in memory. Its VMs:

- Belong to one project and one Xcode. A VM is 8 vCPUs and 16 GB and runs
  `TUIST_REMOTE_EXECUTION_MACOS_SLOTS` actions at once (2 to 8, default 3);
  an action of more than 4 GB takes two slots, and one of more than 8 GB is
  refused. Queued actions take the busiest VM with room, and one VM is
  prepared for every VM's worth of slots still waiting, at most six at a
  time.
- Charge the account's remote execution limits once per VM, beside its Linux
  VMs (`VMs.reserve_macos/4`). A free account's limits (8 vCPUs, 16 GB) hold
  one macOS VM; limits below one VM refuse macOS actions with a message.
- Take a slot of a Mac's grant through `MacosCapacity.place/1`, so CI and
  agent sandboxes negotiate the Mac as they do today, and are held resident
  (`hold_residency`) so the host never pauses them between actions.
- Stay warm between builds: retire after `TUIST_REMOTE_EXECUTION_MACOS_IDLE_SECONDS`
  idle with nothing queued for them (30 to 3600, default 600), or after 15
  seconds idle once CI has reserved their Mac (`MacosCapacity.ci_reserved?/1`),
  so CI gets its host back, or once another project or Xcode of the account
  cannot get a VM (`yield_idle/1`; the one idle longest goes). They also
  retire after an hour, after 1,000 actions, or once an executor fails or
  asks to drain. A warm VM keeps its share of the account's limits while it
  waits. A retired VM is deleted and its row removed, which frees the
  account's limits and the Mac's slot.
- Can wait minutes for a slot another execution VM just freed. If CI keeps a
  warm runner there, one boots into the slot, and the grant hides it until it
  has polled for `preemptionGrace` (2 minutes, `nativeSandboxRoom` in the
  runners-controller): placement logs `no_memory` or `no_slot` meanwhile.
  That protects CI. It shows on staging, whose one Mac keeps both slots warm;
  production has other hosts to place on.
- Renew their rows' leases like Linux VMs, so a lost scheduler's VMs are
  reaped by `VMs.reap/0`.

macOS actions are not billed yet. Each action's executor time and each VM's
lifetime, action count and slot time are logged
(`remote execution: macOS action usage`, `remote execution: macOS VM usage`)
for the pricing work, and nothing reaches the Linux meter. The
`macos_remote_execution` account flag gates the whole path.

## Per-action confinement in a shared VM

`sbx-executor` ships in tart-kubelet's guest tool bundle and is installed
root-owned in `/usr/local/libexec/tuist-sandbox`. The control plane runs one
executor per action through the node's `exec`, as root through `sudo`, with the
project's CAS credential in its environment. `internal/executor/darwin.go`
then, for every action:

1. Refuses it when `/private/var/tuist-rbe/drain` exists.
2. Takes the VM's next UID from `/private/var/tuist-rbe/next-uid` under a
   lock, from 700000. No UID is used twice in a VM's life, so nothing an
   earlier action left can belong to a later one. The UID has no user record,
   no supplementary groups and no sudo rights.
3. Creates `/private/var/tuist-rbe/actions/<n>` (mode 0700, owned by the
   UID) for the input root and `TMPDIR`, where `n` is the lowest number no
   running action holds (`takeSlot`, under a lock), and the UID's
   `/private/var/folders/<x>/<y>` directory (`DARWIN_USER_TEMP_DIR`'s parent),
   which compilers use for module caches. It copies `xcrun`'s lookup cache
   (`xcrun_db`) into that temp folder: a user without one makes `xcrun` run
   `xcodebuild -sdk macosx -version Path` before every tool, 1.4 to 1.8 s
   per action, and for a UID with no user record it sometimes never
   returned. Root builds the cache once per VM, Xcode and SDK under
   `/private/var/tuist-rbe/xcrun`, and only for an installed
   `/Applications/Xcode_*.app`: building it runs the Xcode's tools as root, so
   a `DEVELOPER_DIR` the action chose is never used for it.
   A numbered directory is reused only after step 6 removed it. One that still
   exists belonged to an executor that died, so the VM drains instead. For a
   Swift compile it also fills the module cache (see "Swift module caches").
4. Runs the command as the UID under `sandbox-exec` with a deny-by-default
   profile: it may execute from `/usr/bin`, `/bin`, `/usr/libexec`, the Xcode
   apps and its own directory; read the system, Xcode and its own
   directories; and write only its own directories and `/dev/null`. No
   network (loopback included), Unix sockets, IPC, process listing or
   keychain. Its last rule denies `job-creation`, and must stay last so that
   no other rule overrides it: launchd would run a job outside the profile and
   restart it after step 6. `launchctl submit` puts the job in the domain of
   the session the executor was started from, running as that session's user,
   where step 6 does not look.
5. Uploads the outputs, which it reads as root. It refuses a file
   (`INVALID_ARGUMENT`) that is neither the UID's nor an input linked from the
   blob store below, checking the opened file both when hashing and when
   uploading it. macOS lets a user hard-link a file it cannot read, so the
   profile alone would otherwise keep root's files out of the cache. Link
   counts are not checked: linked inputs and an action's own links have
   several.
6. Kills every process of the UID (`pkill -KILL -U`), including any that left
   the process group, boots out the UID's launchd domain
   (`launchctl bootout user/<uid>`), kills again what launchd started in
   between, and verifies none remain; then removes both directories and
   verifies they are gone. If either check fails, it writes the drain marker
   and answers with `drain: true`, and the scheduler retires the VM.

Before step 6 removes the directories, and only once every process of the
UID is gone, the executor copies each input it downloaded and each output
file the action wrote into the VM's blob store, `/private/var/tuist-rbe/blobs`
(root's, mode 0700), named `<sha256>-<size>`. It hashes every copy and drops
one that does not match its digest, so an action can add only blobs whose
content is what their names say. Later actions of the VM, which are the same
project's, hard-link their inputs from the store instead of reading the
cache (`linkInputs`): the links are root's, mode 0644 or 0755, so an action
can read but not change them, and it cannot list or open the store itself.
An input whose stored blob has the other executable mode is copied, as the
action's own file, rather than changing the mode under another action: Bazel
asks for every generated file as executable, so most outputs of earlier
actions take this path. The store stops growing
16 GB short of a full disk and goes with the VM.

### Swift module caches

A Swift compile that imports Foundation builds about 50 SDK modules into its
`-module-cache-path` first, 1 to 1.5 s, and takes 0.2 s when they are there.
Bazel keeps that cache between local actions. Here an action must not get a
cache another action wrote, because the compiler trusts the modules it finds.
So before anything of the action runs, `seedSwiftModules` builds the modules
itself and keeps a root-only copy in `/private/var/tuist-rbe/modules`, from
which later actions start with a clone of their own.

- The build runs as the action's UID under its profile, with a source file of
  only `import` lines, for modules the installed Xcode's SDK provides and the
  action's sources import. The action's command decides nothing else but the
  flags on `swiftmodules.go`'s lists, which select a variant of a module.
  None names a file, loads code or adds a search path. Keep it that way.
- A flag that changes a module's key and is not on the lists only makes the
  action build its own modules, as it would without a seed.
- Clang records the cache's absolute path in every module and refuses it
  elsewhere. That is why actions run in numbered directories and why copies
  are kept per directory. The first compile of a kind in each directory builds
  the modules, instead of the compiler doing it, so it costs about the same.
- A cache that is already among the inputs, or behind a symlink, is left
  alone.

The executor process holds the CAS credential; the action cannot read it
because it runs as another UID and its profile denies reading other
processes. Its result names the action's UID, which the server logs with the
VM, the action digest and the Bazel invocation
(`remote execution: macOS action usage`), so that a file or process found in
a VM can be traced to its action. `darwin_test.go`,
`darwin_regression_test.go` and `modules_darwin_test.go` are the acceptance tests for this list: run them
as root in a disposable macOS VM with Xcode
(`sudo TUIST_RBE_DARWIN_ACCEPTANCE=1 ./executor.test`). Run the same probes as
a bare UID without the profile when changing it, to confirm each probe can
succeed and is denied by the profile rather than by something else.

macOS has no cgroups, so an action's memory is not capped: slots bound how
many actions share a VM, and the VM's memory bounds them together.
