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

## Routing

The gateway reads the action's platform (from the prefetched action, or the
action it reads to size it) and sends macOS actions to the server with
`platform: darwin` and `xcode_version`. They never take a lease: leases hold
Linux VMs. The server's `Tuist.RemoteExecution.MacosScheduler` runs them.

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
3. Creates `/private/var/tuist-rbe/actions/<uid>` (mode 0700, owned by the
   UID) for the input root and `TMPDIR`, and the UID's
   `/private/var/folders/<x>/<y>` directory (`DARWIN_USER_TEMP_DIR`'s parent),
   which compilers use for module caches.
4. Runs the command as the UID under `sandbox-exec` with a deny-by-default
   profile: it may execute from `/usr/bin`, `/bin`, `/usr/libexec`, the Xcode
   apps and its own directory; read the system, Xcode and its own
   directories; and write only its own directories and `/dev/null`. No
   network (loopback included), Unix sockets, IPC, process listing or
   keychain.
5. Kills every process of the UID (`pkill -KILL -U`), including any that left
   the process group, and verifies none remain; then removes both directories
   and verifies they are gone. If either check fails, it writes the drain
   marker and answers with `drain: true`, and the scheduler retires the VM.

The executor process holds the CAS credential; the action cannot read it
because it runs as another UID and its profile denies reading other
processes. `darwin_test.go` is the acceptance test for this list: run it as
root in a disposable macOS VM with Xcode
(`sudo TUIST_RBE_DARWIN_ACCEPTANCE=1 ./executor.test`). Run the same probes as
a bare UID without the profile when changing it, to confirm each probe can
succeed and is denied by the profile rather than by something else.

macOS has no cgroups, so an action's memory is not capped: slots bound how
many actions share a VM, and the VM's memory bounds them together.
