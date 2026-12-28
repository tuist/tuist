# macos-host-bootstrap

Go package the CAPI provider ([`cluster-api-provider-tuist`](../cluster-api-provider-tuist/AGENTS.md))
uses to turn a Mac mini into a tart-kubelet Node over SSH (`Run`) and to keep it
converged afterwards (`UpdateTartKubelet`, the drift push).

- `HostConfigHash` fingerprints everything the drift push applies. Every hashed
  part needs a step `UpdateTartKubelet` calls; `hashPartInstaller` in
  `bootstrap_test.go` is that list and its test fails on a gap. Per-host values
  belong in `PerHost`, never in the hashed fleet config.
- A rack host records which env's operator owns its runner runtime in
  `/etc/tuist/runtime-owner` (`runtime_owner.go`). `Run` and
  `UpdateTartKubelet` claim it before changing anything (`PerHost.RuntimeOwner`)
  and refuse a host another env owns; `HandOverRuntime` moves it and the lease
  key together, and only the env that owns the site calls it. See "A host lent
  to another env" in the provider's AGENTS.md.
- Scripts run under the SSH user's login shell, which is zsh on the fleet. Do not
  name a variable `status` (read-only in zsh), do not use a bare glob that may
  match nothing (zsh aborts), and quote expansions (zsh does not word-split).
  Tests that execute a script run it under `/bin/sh` and zsh (`loginShells`).

## tart-kubelet executable

`tart_kubelet_install.go` checks the on-disk SHA-256, executable bit and code
signature before uploading. CR status is not proof that the file is intact.
A config-only push reuses a matching executable. A replacement is streamed into
a private root-owned directory beside the destination, checked against the
operator artifact's SHA-256 and existing Go ad-hoc signature, then renamed over
the executable. Never truncate or re-sign the live inode: a running process may
still map it. The installer has a five-minute host-side watchdog independent of
SSH cleanup and removes its own staging directory on failure. Both the probe
and install protocol participate in `HostConfigHash`.

Tests run the protocol through both login shells, retain an open reference to
the old inode, and exercise corrupt/truncated uploads, invalid signatures and
an indefinitely open input stream. On macOS the successful-install test verifies
the real Go test binary's ad-hoc signature.

For legacy orphaned writers and old macOS kernels, see the provider's
[TCP clock incident and rollout runbook](../cluster-api-provider-tuist/macos-tcp-clock.md).

## Tailscale

Restarting tailscaled takes the host off the tailnet, which every cluster
connection to it (sandbox port relays, SSH, VNC, metrics) goes through, so
`installTailscale` probes first (`tailscale_converged.go`) and reinstalls only
when something differs, logging the reason. The skip check is strict: the
binaries, the launchd plist, the applied-config marker (a digest of the
fleet-wide reinstall script, the credential digest, ephemeral, hostname, tags,
accept-routes), the daemon's prefs, a running launchd job, `BackendState`
Running, online and a tailnet IPv4 must all match. The prefs include the ones
`up --reset` puts back (shields-up off, no exit node, no advertised routes,
tailnet DNS on), so a setting changed on the host by hand is not kept. Anything
unreadable counts as a difference, so a broken host is repaired, and so does a
probe that does not finish within `tailscaleProbeTimeout` (30s): the CLI has no
timeout of its own, and a hung tailscaled would otherwise hold every update
until its deadline. The reinstall removes the marker before it stops tailscaled
and writes it only after `up` succeeds. A takeover always reinstalls. An edit
to the reinstall script reaches every host through the marker's script digest.
A new per-host setting still goes in the marker, and a new pref in the prefs
comparison, each with a test case under both login shells.

## Tart app

`installTart` (`tart.go`) runs on both paths. It installs a release to
`/usr/local/lib/tart/<version>/tart.app` and renames a new `/usr/local/bin/tart`
wrapper over the old one. It never writes to or removes a bundle a process runs
from, so VMs started by the previous version keep running, and the new CLI
manages them. Bundles nothing runs from are pruned on each install, including
the pre-versioned `/usr/local/lib/tart.app`.

- The tarball is streamed only when `tart --version` differs from
  `Config.TartVersion`, so a push with an unchanged version touches nothing.
- The install refuses a tarball whose `tart --version` is not the version it
  was given, and leaves the wrapper alone.
- Rolling back is installing the older version: an installed bundle is reused,
  never replaced.
- Tart's on-disk compatibility between versions is recorded in "Tart versions"
  in [`tart-kubelet/AGENTS.md`](../tart-kubelet/AGENTS.md). Read it before
  adding a release.

## Host SSH for orbs

`installHostSSH` (`host_ssh.go`) runs last on both paths. With
`HostSSHCAPublicKey` set it creates the hidden, non-admin `tuist-diag` user, a
NOPASSWD sudo allowlist of read-only inspection, the CA and a principals file
holding only `diag@<NodeName>`, and an `sshd_config.d` drop-in. Unset, it
removes all but the account.

- sshd is spawned per connection, so the drop-in must pass `sshd -t` and
  `sshd -T` must show both directives. Any failure removes the drop-in, CA and
  principals file: no certificate login, never a half-configured sshd. The
  error names the effective values and the `Include`/`Match` lines that
  decided them. The step is best-effort: both paths log the error (`host ssh
  not installed` in the operator's log) and carry on, because diagnostic
  access must never fail a bootstrap or a tart-kubelet roll. A failed host
  retries on the next HostConfigHash change. The drop-in's one `Match` block
  is tuist-diag's (no `authorized_keys`, no forwarding) and ends with `Match
  all`; the install fails if the admin's `sshd -T` changes, so the stock
  config after the `Include` keeps applying to everyone else.
- Nothing of tuist-diag's outlives the grant: its home is root's and
  recreated empty, cron and at deny it where `/private/var/at` lets a root
  SSH shell write (the rack hosts refuse it, and the install carries on), and
  `dev.tuist.diag-guard` reloads the
  `com.apple/tuist.diag` pf anchor (`block ... user 480`) and boots out its
  launchd domain and kills its processes unless one of them has a root
  `sshd-session` parent younger than `hostSSHMaxSessionSeconds`. pf's `user`
  matches TCP and UDP only, so ICMP is not blocked. Any failing step removes
  certificate login (an EXIT trap) and leaves the rest of the roll alone. `dev.tuist.host-auth-log` streams sshd's
  own unified log lines to `/var/log/tuist-host-auth.log`, where tuist-diag's
  sudo also logs (the stock sudoers sets `!log_allowed`), and the log shipper
  sends it.
- Sudo entries are full paths. Only commands that can neither run another
  command nor write (du, ls, lsof) take arbitrary arguments; tmutil, diskutil
  and tart are pinned to exact arguments. Never add a content reader (`cat`,
  editors, shells) as root: the host holds kubelet and Tailscale credentials.
- The CA key is fleet config and hashed; the principal comes from `NodeName`
  and the tart user from `SSHUser`, both per-host.
- The operator tier's `tuist-ops-diag` (UID 481, principal `ops@<NodeName>`)
  shares the drop-in's `Match` block, the guard and the auth log. Its pf rule
  blocks only private, link-local and multicast destinations and loopback, so
  it reaches the public internet. That rule matches its own sockets only (`user
  481`); a diag VM runs as the admin, so its guest gets a runner VM's
  boundary instead: the VM guard (`com.apple/tuist.vmguard`, keyed on vmnet's
  guest range) keeps it off private networks and the host except the runner
  cache carve-outs and the host's DNS, DHCP and Actions cache. The wrapper
  therefore runs vmnet guests only, never bridged (no rule matches a guest on
  the machines segment), and `start` refuses while pf is disabled or the VM
  guard is not loaded. The wrapper runs as root with the caller's environment,
  so it sets its own `PATH` and sudoers gives both users a `secure_path`. Its
  one extra sudo command is
  `/usr/local/libexec/tuist-diag-vm` (`hostSSHVMWrapperBody`), which checks
  every argument because sudoers cannot: it touches only `diag-*` VMs, starts
  one only from a local `tuist-golden-*` base or, with `start --linux`, from
  the one Linux image pinned by digest (`hostSSHVMLinuxImage`) with nested
  virtualization on, within `HostCPU`/`HostMemoryMB`,
  with at least 20% free disk (rack hosts sit between 15% and 30%) and while no other VM runs, and shares only the
  operator's scratch directory and an empty `env`. Never give it a `tart`
  subcommand that pulls anything but that pinned image, pushes, resizes or
  shares another path. The pull runs with `TART_NO_AUTO_PRUNE=1`, since Tart's
  auto-prune would delete the host's runner images, and `cleanup` deletes the
  pulled image. It records its
  VMs in `/private/var/db/tuist-diag-vm`, and the guard runs its `cleanup` once
  no operator session is left. Its `powermode automatic|low|high` sets the
  host's energy mode without a drain, records the mode it found there first,
  and `cleanup` puts that mode back, so a session's change never outlives it.

## OS installer session

In-place `softwareupdate --install` runs through `launchctl asuser` in the
volume owner's existing console session. Direct SSH authentication succeeded
but restart failed with `SUOSUErrorDomain 804` on the October 27 processor wave;
`--force` alone did not resolve it. Check console ownership and a non-root UID
before starting the detached job. Passwords remain on stdin, never argv or
files. Both login-shell tests cover the guard and invocation.
