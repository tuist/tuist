# Shared simulator VMs: tenant isolation (prototype)

Scripts for the shared simulator tier, where several accounts share one macOS VM
and each account runs as its own macOS user. Nothing in the runner image installs
them yet. The default stays one account per VM. Threat model and plan: the
"Cloud iOS simulators" plan artifact, section "Shared tier".

A simulator is not a sandbox. A simulator process that clears its environment
runs host binaries (`/bin/sh`, `curl`) as its tenant, with the tenant's network
access. Every wall here is therefore a wall between macOS users, and the escape
test checks it from a simulator process as well as from a shell.

| File | Runs | Does |
| --- | --- | --- |
| `tenants.sh harden` | root, at image build | Removes group nesting that put every local user in `_lpoperator` and the share-point groups. Makes `/tmp`, `/var/tmp` and `/Users/Shared` `1733` (tenants can create entries but cannot list or read others'). Sets umask 077 for user domains (tenants also get 077 through `exec`). Limits cron and at to root. Runs with SIP off at image build: with SIP on, these writes block. Adds the sticky bit to world-writable directories and removes world-write from files an unprivileged user can reach. |
| `tenants.sh create/exec/remove` | root, per session | Creates a hidden tenant with no password, a private primary group (so it is not in `staff`, which keeps it out of `_developer`), a `700` home and a UID that is never reused in the VM's life. `exec` sends commands through `dev.tuist.tenant-execd` (failing closed if the daemon is absent) so they run in the tenant's launchd domain with a clean environment and never inherit `tart-guest-agent`'s TCC responsibility chain. Removal boots out its domains, kills its processes, and deletes the user and the files it owns. |
| `tenant-execd.py` + `dev.tuist.tenant-execd.plist` | root LaunchDaemon | Launched by PID 1 `launchd` with zero TCC grants. Listens on `/var/run/tuist-tenant-exec/exec.sock` (`root:wheel 0700`/`0600`, peer-UID checked), receives stdio fds via `SCM_RIGHTS`, enters `user/<uid>` with `launchctl asuser`, drops to the tenant's UID/GID/`_tuisttenants`, sets umask 077 and a clean environment, and kills the child process group if the caller disconnects. |
| `netwall.sh` + `dev.tuist.tenant-netwall.plist` | root LaunchDaemon | The network wall, described below. |
| `tenants.sh lock-volumes` + `dev.tuist.tenant-volumes.plist` | root LaunchDaemon | macOS recreates `/Volumes` as `root:wheel 755` at every boot. The daemon makes it `root:staff 750` at load and whenever it changes, so tenants can't reach host shares. |
| `harden`'s tenant group | root, at image build, SIP off | Creates `_tuisttenants`, which `create` adds every tenant to, and denies the group writes under `/System/Library/AssetsV2`, inherited by folders macOS creates there later. |
| `tenants.sh grant-control-plane` | root, at image build, SIP off | Scrubs all base/runner privacy grants (Accessibility, Screen Recording, Microphone, PostEvent, AppleEvents) from the system `TCC.db`, keeps only Full Disk Access for `/opt/tuist/tart-guest-agent` (so root cleanup works under SIP), and locks `/opt/tuist/tart-guest-agent` to `root:staff 0750` so tenants can neither read nor execute it. |
| `escape-test.sh [--simulators]` | root, on a hardened VM | Creates two tenants, tries to cross between them and into the VM's services, checks that tenants still work, and exits non-zero on any FAIL. |

## Network wall

pf can match the connecting socket's user on the way out of `lo0` and the
receiving socket's user on the way in, but not both in one rule. So every second
`netwall.sh` takes one `lsof` snapshot of the ports each tenant listens on and
loads one anchor, evaluated before Apple's:

- on `lo0`, a tenant may connect only to ports that it listens on itself
- on `lo0`, a tenant's sockets accept only on ports that it listens on itself
- tenants may not reach private, link-local, CGNAT or multicast addresses, which
  covers the host, the rack and metadata addresses; the internet stays open

Tenant A reaching tenant B's socket would need one snapshot to say both own the
port, so a stale snapshot never opens a path. A new listener stays unreachable,
even for its own tenant, for up to a second. If an anchor fails to load, tenants
lose all TCP and UDP. Root and the `runner` user are not tenants, so they still
reach tenants' listeners. ICMP is not covered, because pf matches `user` only on
TCP and UDP.

## Escape test results

Measured 2026-12-14 on a production macOS sandbox (macOS 27.2.1, Xcode 27.2,
iOS 27.2, SIP off). Everything passed except:

- **SIP is off in the runner image.** The `-sip-on` tags derived by
  `runner-image-sip-on.yml` fix this (see below).
- **The host's virtio-fs shares are reachable.** `/Volumes/My Shared Files`
  shows `sandbox-checkout` as `777` and `sandbox-tools` as readable. A shared VM
  must boot without the checkout share, which tart-kubelet has to change.
- **`/private/var/protected/sfanalytics` returns to `777`** when a new user's data
  directory appears, so `harden` doesn't keep it sticky. Retest with SIP on.

Reported, not failures: every user's process arguments are visible (macOS has no
`hidepid`), 19 setuid binaries are installed outside `/System`, and Developer
mode is on. A second tenant's simulator boots in 24 to 86 s because the tenant
has no login session.

### With SIP on (2026-12-18)

Image `tuist-runner:macos-bundle-27-macos-27-0.90.1-stacked-sip-on`, derived
from release 0.90.1 by `runner-image-sip-on.yml`: it boots the release with SIP
off, runs `harden`, installs both LaunchDaemons and the Full Disk Access grant,
then turns SIP on. `shared-tenant-escape-test.yml` clones the pushed image by
digest (cloning the tag reused the builder's cached copy, and earlier runs
tested a stale image) and runs the suite with 8 vCPU and 8 GiB.
[Run 50267238131](https://github.com/tuist/tuist/actions/runs/50267238131):
65 checks passed, 2 failed.

Everything that passed with SIP off still passes, and so do the checks that
failed on 2026-12-17 before the lockdown was baked in: tenants get a refusal
from `crontab` and `at` and no job lands; no world-writable file or directory
is open to tenants; tenants can't enter `/Volumes`; removal deletes the user
and leaves no processes.

`/System/Library/AssetsV2/downloadDir` is recreated world-writable at every
boot and SIP refuses `chmod` on it. `harden` (SIP off) puts every tenant in
`_tuisttenants` and sets an inheritable deny ACL for that group on `AssetsV2`;
the recreated `downloadDir` inherits it and refuses tenants. The escape test
counts a world-writable directory only when the tenant can create in it.

Failed:

- **Removal leaves the tenant's `/private/var/folders/<xx>/<id>` directory.**
  dirhelper flags it and its `0`, `C`, `T` and `X` folders `sunlnk`; with SIP
  on, `chflags nosunlnk` as root returns without error but the flag stays, and
  `rm` gets EPERM on them, on LaunchServices' data vault in `0`, and on
  `T/com.apple.MTLCompilerService` and `T/com.apple.trustd`. Everything left is
  owned by the deleted UID, which is never reused, and is `700` or empty, so a
  later tenant can't open it; root still can. Only discarding the VM removes
  it.
- **`openurl` on a tenant's own device** timed out. It fails the same way for
  `runner` and on the SIP-off release on this 16 GiB builder, so it is the
  builder's capacity, not SIP or isolation; measure on the production shape.

Reported, not failures: Developer mode is on and process arguments are
visible. TCC refuses Contacts, Calendar, Reminders and the microphone to
tenants' CoreSimulator without prompting (the image grants the microphone only
to `runner`). The guest agent holds Accessibility, Screen Recording, synthetic
input, microphone and Full Disk Access grants, and commands started through
`tart exec`, tenant sessions included, inherit them; a production shared tier
should start tenant sessions some other way.

Simulator boots are slow on the 16 GiB builder: 37 to 206 s for the first,
and the second often outlasts its 180 s limit at load averages of 100 to 500.
