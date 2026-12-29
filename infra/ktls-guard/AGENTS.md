# ktls-guard

DaemonSet agent that refuses `setsockopt(SOL_TCP, TCP_ULP)` on every Linux
node, as the interim mitigation for CVE-2026-145930 (kTLS page-cache write)
until the hosts boot a kernel carrying upstream `80a141905909`. Deployed by
the platform chart (`ktlsGuard`, `templates/ktls-guard.yaml`) and, for rack
nodes, `rack-cache-gateways` through its symlink.

- Keep the fmod_ret on `security_socket_setsockopt`. A `cgroup/setsockopt`
  program is bypassed by 32-bit binaries: `do_sock_setsockopt` runs it only
  `if (!compat)`, and Ubuntu builds `CONFIG_IA32_EMULATION=y`. BPF LSM is
  built but not in `CONFIG_LSM`.
- Do not blacklist or `install tls /bin/false`: `bonding`, `mlx5_core`,
  `mlx5_dpll`, `nfp` and `mlx5-vfio-pci` depend on `tls.ko`, so those drivers
  would stop loading. The module is loaded on our hosts.
- The program detaches when the process exits; nothing is pinned. Deleting
  the DaemonSet restores the node. A surged pod attaches its own link before
  the old one goes; readiness (`ktls-guard ready`) reads a file, never
  setsockopt, so the refusal counter only counts real refusals plus the
  guard's own checks, which it subtracts.
- Verify a node with `ktls-probe` and its `GOARCH=386` build from an
  unprivileged pod: every variant must print `EPERM`. `TestGuard` runs the
  kernel path when run as root on an Ubuntu host (`go test -c`, then run the
  binary in a privileged pod); elsewhere it skips.
- Remove it once every Linux host's running kernel has the fix.
