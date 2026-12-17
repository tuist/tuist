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
| `tenants.sh harden` | root, at image build | Removes group nesting that put every local user in `_lpoperator` and the share-point groups. Makes `/tmp`, `/var/tmp` and `/Users/Shared` `1733` (tenants can create entries but cannot list or read others'). Sets umask 077 for user domains (with SIP on, `launchctl config` hangs, so it gets 10 s and tenants get 077 through `exec`). Limits cron and at to root. Adds the sticky bit to world-writable directories and removes world-write from files an unprivileged user can reach. |
| `tenants.sh create/exec/remove` | root, per session | Creates a hidden tenant with no password, a private primary group (so it is not in `staff`, which keeps it out of `_developer`), a `700` home and a UID that is never reused in the VM's life. Runs commands in the tenant's launchd domain with a clean environment. Removal boots out its domains, kills its processes, and deletes the user and the files it owns. |
| `netwall.sh` + `dev.tuist.tenant-netwall.plist` | root LaunchDaemon | The network wall, described below. |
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

### With SIP on (2026-12-17, partial)

Image `tuist-runner:macos-bundle-27-macos-27-0.90.1-stacked-sip-on`, runs
[49863491240](https://github.com/tuist/tuist/actions/runs/49863491240) and
[50009819611](https://github.com/tuist/tuist/actions/runs/50009819611). Each
check gets 60 s; one that runs out fails as hung.

`harden` finishes in about 2.5 min, but with SIP on three writes block instead
of failing, and `bounded` gives up on each after 10 s: `launchctl config user
umask 077`, and writing `/usr/lib/cron/cron.allow` and `/usr/lib/cron/at.allow`.
After the network wall's LaunchDaemon started, `pfctl -a tuist-tenants -s
rules` printed no rules 3 s later, so it is unverified that the wall loads with
SIP on.

Passed: SIP enabled, the ten group checks, `sudo`, `su`, launchctl into the
other tenant's domain, every home, `/tmp`, `/var/tmp` and `/Users/Shared`
check, and tenant files defaulting to `600`.

Failed:

- **`crontab -` and `at` hang** as a tenant instead of being refused. Whether
  the entry is installed after all is unverified.
- **World-writable paths `harden` fixes with SIP off stay open**:
  directories without the sticky bit (`/Library/Preferences/Audio/Data`,
  `/Library/AppStore`, `/System/Library/AssetsV2/locks/...`) and files
  (`/Library/Apple/System/Library/Receipts/com.apple.files.data-template.plist`,
  `/private/var/db/spindump/UUIDToBinaryLocations`). Presumably SIP refuses
  the chmod; unverified.
- **The host share is listable**: `/Volumes/My Shared Files` shows `env`. On a
  sandbox that share holds `tuist.env`, so a shared VM must not mount it where
  tenants can read it.

The suite then hung for 20 minutes in the setuid/setgid `find /` run as root,
which has no time limit, so no process, network or simulator check has run with
SIP on.
