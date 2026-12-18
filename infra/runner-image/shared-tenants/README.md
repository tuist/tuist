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
| `tenants.sh create/exec/remove` | root, per session | Creates a hidden tenant with no password, a private primary group (so it is not in `staff`, which keeps it out of `_developer`), a `700` home and a UID that is never reused in the VM's life. Runs commands in the tenant's launchd domain with a clean environment. Removal boots out its domains, kills its processes, and deletes the user and the files it owns. |
| `netwall.sh` + `dev.tuist.tenant-netwall.plist` | root LaunchDaemon | The network wall, described below. |
| `tenants.sh lock-volumes` + `dev.tuist.tenant-volumes.plist` | root LaunchDaemon | macOS recreates `/Volumes` as `root:wheel 755` at every boot. The daemon makes it `root:staff 750` at load and whenever it changes, so tenants can't reach host shares. |
| `tenants.sh grant-control-plane` | root, at image build, SIP off | Gives `tart exec`'s guest agent Full Disk Access. Without it root, started through the agent, can't delete a tenant's files with SIP on. |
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
[Run 50177437326](https://github.com/tuist/tuist/actions/runs/50177437326):
64 checks passed, 2 failed.

Everything that passed with SIP off still passes, and so do the checks that
failed on 2026-12-17 before the lockdown was baked in: tenants get a refusal
from `crontab` and `at` and no job lands; no world-writable file is reachable;
tenants can't enter `/Volumes`; tenants' own simulators open URLs and take
screenshots; removal deletes the user and leaves no processes.

Failed:

- **`/System/Library/AssetsV2/downloadDir` is world-writable without the
  sticky bit.** macOS creates it after boot, it is SIP-protected
  (`restricted`), and `chmod` gets EPERM. A tenant could delete or replace
  another tenant's files in it, though nothing puts tenant data there unless a
  tenant does. Endpoint Security can deny tenants writes to it; until then,
  recycle VMs from the image between sessions instead of reusing them.
- **Removal leaves the tenant's `/private/var/folders/<xx>/<id>` directory**
  (`C`, `T`, `X`, `0` and `0/com.apple.LaunchServices.dv`), flagged `sunlnk`,
  which root can't remove with SIP on. The directories are the deleted UID's
  and `700` or empty, and the UID is never reused in the VM's life, so no later
  tenant can open them. The VM recycling step removes them.

Reported, not failures: Developer mode is on and process arguments are
visible. TCC refuses Contacts, Calendar, Reminders and the microphone to
tenants' CoreSimulator without prompting (the image grants the microphone only
to `runner`). The guest agent holds Accessibility, Screen Recording, synthetic
input, microphone and Full Disk Access grants, and commands started through
`tart exec`, tenant sessions included, inherit them; a production shared tier
should start tenant sessions some other way.

Simulator boots are slow on the 16 GiB builder: 37 to 206 s for the first,
and the second often outlasts its 180 s limit at load averages of 100 to 500.
`openurl` timed out on the same builder with SIP off, as `runner` too, so this
is capacity, not SIP or isolation; measure on the production sandbox shape.
