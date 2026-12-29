# Simulator VMs: CPU and memory budgets, and admission

Packing tools for a macOS VM that runs several simulators for one account.
Nothing in the runner image installs them yet, and the server does not call
them. Each account gets its own VM; several accounts never share one (Apple's
macOS licence, sections 2B(iii) and 2J). Plan: the "Cloud iOS simulators" plan
artifact.

| File | Runs | Does |
| --- | --- | --- |
| `tenant-watchdog.py serve` + `dev.tuist.tenant-watchdog.plist` | root LaunchDaemon | CPU and memory budgets, described below. |
| `tenant-watchdog.py admit -- cmd...` | root, per simulator create, boot or clone | Runs `cmd` only when the VM has room for another rendering simulator, one admitted command at a time, and exits 75 (`EX_TEMPFAIL`) otherwise. |

The budgets are keyed per macOS user UID, in the range `tenant_uid_min` to
`tenant_uid_max` (600 to 59999 by default). Keying them per simulator, so they
replace the fixed cap of four simulators per VM, is future work.

## Watchdog

macOS has no cgroups or per-user memory limits. Two rendering simulators fill 8
vCPUs, and four once restarted the guest. Every 2 s `dev.tuist.tenant-watchdog`
sums CPU and memory footprint (`top`'s `MEM`, which includes compressed memory)
per UID. It then acts on a user over its budget, by default 2 cores and 6 GiB:

1. It moves all the user's processes, including ones started later, to
   background priority (`PRIO_DARWIN_BG`). CPU over budget counts only while
   fewer than 1 core is idle, since idle CPU harms nobody.
2. It shuts down the user's simulators (`simctl shutdown all` as the user, in
   its launchd domain) after 30 s over its memory budget, or at once under
   memory pressure `warn`. For CPU it waits 300 s, because a boot or clone
   saturates the VM for 60 to 90 s.
3. 15 s later, if the user is still over budget, it kills all the user's
   processes, and repeats every 15 s while the user stays over.

At memory pressure `critical` it shuts down the simulators of the user using
the most memory. A user back under budget for 10 s returns to normal priority.
Every action goes to `/private/var/log/tuist-tenant-watchdog.log` as one JSON
line. `/var/db/tuist-tenants/watchdog.json` overrides the settings at the top
of `tenant-watchdog.py`, and the daemon rereads it when it changes.

## Admission

Simulator creates, boots and clones saturate the VM for a minute or more. The
control plane runs them through `admit`, which holds a lock so only one runs at
a time (waiting up to 300 s), and refuses when the VM has less than 4 GiB free,
fewer than 2 idle cores, or memory pressure `warn` or worse.

## Tests

```sh
python3 infra/runner-image/shared-tenants/tenant-watchdog_test.py
```
