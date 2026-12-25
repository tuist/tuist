packer {
  required_plugins {
    tart = {
      version = ">= 1.16.0"
      source  = "github.com/cirruslabs/tart"
    }
  }
}

# Build the Tart VM image hosted on the customer-runner Mac mini
# fleet. Each Pod the tart-kubelet runtime schedules onto a runner
# Mac mini boots a copy of this image as a Tart VM. The VM:
#
#  1. Runs `dispatch-poll.sh` from a launchd job at boot.
#  2. The script reads TUIST_RUNNER_DISPATCH_URL +
#     TUIST_RUNNER_POD_UID + TUIST_RUNNER_DISPATCH_TOKEN from
#     /etc/tuist.env (staged by tart-kubelet via the env-mount
#     flow at /Volumes/My Shared Files/env/tuist.env, then
#     re-emitted as /etc/tuist.env by inject-env.sh on first boot).
#  3. Polls the dispatch URL on a 2 s loop. While the Pod is idle
#     the server returns 204 — the script sleeps and retries.
#  4. Once the server returns 200 with `encoded_jit_config`, the
#     script writes the JIT to a temp file and execs
#     `./run.sh --jitconfig $JIT` against the GitHub Actions
#     runner under /Users/runner/actions-runner.
#  5. The runner accepts a single queued job (JIT config implies
#     ephemeral=true), runs the workflow, and exits.
#  6. tart-kubelet observes the VM stop, transitions the Pod to
#     Completed, and the next reconcile tick creates a fresh Pod.
#
# Builds on top of `ghcr.io/tuist/macos-tahoe-xcode:<xcode-version-dashes>`
# (built by `infra/macos-xcode-image`). Xcode + dev tools + WWDR
# certs all live in the macos-tahoe-xcode base; this build just adds
# the GitHub Actions runner agent, the dispatch loop, and the runner
# user / launchd wiring. Splitting the slow Xcode install out means
# a rebuild on every runner-image commit costs ~2 min instead of
# ~30 min.
#
# Active Xcode versions baked per release are listed in
# `infra/runner-image/profiles.json`. `runner-image-release.yml`
# publishes one
# `ghcr.io/tuist/tuist-runner:macos-<xcode-dashes>-<semver>` tag each
# that the managed envs' charts reference via
# `runnersFleet.runnerImageSemver`. Keep the list aligned with
# `runnersFleet.xcodeVersions` in
# `infra/helm/tuist/values-managed-common.yaml` — every Xcode that
# ships a pool needs an image published for it.
#
# Image layout (mirrors GitHub-hosted macOS paths so on-disk
# artifacts that bake absolute paths — SwiftPM `.build/checkouts/`,
# Xcode DerivedData, `actions/cache` payloads — work interchangeably
# between hosted and self-hosted runs without per-environment cache
# keys):
#   /Users/runner/                              <- runtime user
#   /Users/runner/actions-runner/               <- GitHub Actions runner binary
#   /Users/runner/work/<owner>/<repo>           <- workspace, set via JIT work_folder
#   /Users/runner/Library/LaunchAgents/         <- dev.tuist.runner.plist
#   /opt/tuist/dispatch-poll.sh                 <- the dispatch poll loop (root-owned)
#   /opt/tuist/select-xcode.sh                  <- selects the claim's Xcode, warms Xcodes while idle
#   /opt/tuist/tcc-approvals.sh                 <- seeds/checks runner's standing TCC approvals
#   /opt/tuist/metrics-poll.sh                  <- machine-metrics sampler (forked during a job)
#   /opt/tuist/logd-watchdog.sh                 <- restarts a wedged logd (root LaunchDaemon)
#   /opt/tuist/inject-env.sh                    <- reads kubelet env mount → /etc/tuist.env
#   /opt/tuist/runner-shell-agent               <- trusted interactive shell bridge
#   /opt/tuist/tuist-cas-proxy                  <- compilation-cache (CAS) prune client,
#                                                  the last-resort one for jobs that never
#                                                  run Tuist and so install no proxy of
#                                                  their own; see cas_proxy_client
#   /Applications/Xcode_<version>.app           <- inherited from the base
#
# The macos-tahoe-xcode base inherits macos-tahoe-base's `admin`
# user and a `/Users/runner` placeholder. Our flow wipes that
# placeholder and creates a real `runner` user with a home of its
# own (see the addUser provisioner below), so `admin` and `runner`
# are distinct accounts with distinct homes — the account that
# builds the image is not the account that runs jobs.
#
# That split is the thing to keep in mind when changing this file.
# Anything the base set up under `admin` is not automatically
# usable by `runner`: the Homebrew prefix has to be handed over
# explicitly, `~/.zprofile` has to be copied into the new home
# (see the two provisioners below), and the sanity checks at the
# end assert against `runner`, never `admin`.
#
# Those checks run as `sudo -u runner -H`. The `-H` is load-
# bearing: macOS sudoers carries `env_keep += "HOME"`, so a plain
# `sudo -u runner` leaves `HOME=/Users/admin` and the checks
# silently exercise `admin`'s login shell and `admin`'s caches
# while appearing to test the runtime account.
#
# Note that the runner is registered with GitHub at *job* time,
# not image-build time — the image carries the runner binary but
# no credentials. The JIT config delivered via dispatch is the
# only piece that authenticates this VM as a runner for any
# specific repo. The matching `Tuist.Runners.mint_jit` call passes
# `work_folder: "/Users/runner/work"` so the agent's workspace
# lands at the same absolute path GitHub-hosted runners use.

variable "base_image" {
  type        = string
  description = "Base Tart image (ghcr.io/tuist/macos-tahoe-xcode:<xcode-version-dashes>, e.g. `:26-4-1` or `:26-5`). Bump this to roll the fleet onto a new Xcode."
  default     = "ghcr.io/tuist/macos-tahoe-xcode:26-4-1"
}

variable "output_image" {
  type        = string
  description = "Output image name."
  default     = "tuist-runner"
}

variable "runner_version" {
  type        = string
  description = "GitHub Actions runner version. https://github.com/actions/runner/releases."
  # Pinned: the runner is launched with `--disableupdate` so what
  # ships is what runs — no opaque mid-VM self-upgrades, no race
  # against GitHub's broker-deprecation message on cold boot.
  # Renovate watches actions/runner releases (see renovate.json's
  # custom regex manager keyed off the marker comment below) and
  # opens `fix(runner-image): …` PRs which runner-image-release.yml
  # picks up to rebuild + bump the chart's image pin. A person
  # merges them, after checking the new digest below against the
  # release notes. Falling more than ~1 release behind would
  # re-introduce the v2.328-style deprecation risk so the cadence
  # is load-bearing.
  #
  # That cadence is only as good as Renovate's PR budget: a backlog
  # of unreviewed PRs once filled the concurrency limit and this pin
  # silently sat three releases behind until GitHub retired it. See
  # renovate.json for the limits and the dependency dashboard that
  # now make a withheld bump visible.
  # renovate: datasource=custom.actions-runner-osx-arm64 depName=actions/runner
  default = "2.339.1"
}

variable "runner_sha256_darwin_arm64" {
  type        = string
  description = "SHA256 of actions-runner-osx-arm64-<version>.tar.gz, from the release notes (also the asset's digest on GitHub)."
  # Carried with `runner_version`, and Renovate updates both: its
  # regex reads this block right after that one, so keep them adjacent.
  default = "7858ee3f0b31047857e4d2a5ab1858ac57dc585152033cc3c806434376826962"
}

variable "buildkite_agent_sha256_darwin_arm64" {
  type        = string
  description = "SHA256 of the darwin-arm64 agent tarball, from the release's own SHA256SUMS."
  # Carried with `buildkite_agent_version`: the download is verified
  # against this before extraction, so a stale value fails the build
  # rather than installing an unchecked binary.
  default = "67bd0dbe9417776a9f7bee02bcbf840e169f37e28ae36dd0a5184c61312438b2"
}

variable "buildkite_agent_version" {
  type        = string
  description = "Buildkite agent version. https://github.com/buildkite/agent/releases."
  # Same pinning rationale as `runner_version`, and the same Renovate
  # flow keeps it current.
  # renovate: datasource=github-releases depName=buildkite/agent
  default = "3.138.0"
}

variable "bitrise_den_agent_version" {
  type        = string
  description = "Bitrise den agent version. https://github.com/bitrise-io/bitrise-den-agent/releases."
  # Pinned and started without `--fetch-latest-cli`, so the agent never
  # updates itself or the CLI mid-VM.
  # renovate: datasource=github-releases depName=bitrise-io/bitrise-den-agent
  default = "2.69.0"
}

variable "bitrise_den_agent_sha256_darwin_arm64" {
  type        = string
  description = "SHA256 of the darwin-arm64 den agent zip, as pinned by bitrise-io/homebrew-den-agent."
  default     = "b67c38531a3c6fed6571029fbe0958e828156979e8507ccec6c2404e03894186"
}

variable "bitrise_cli_version" {
  type        = string
  description = "Bitrise CLI version the den agent runs builds with. https://github.com/bitrise-io/bitrise/releases."
  # renovate: datasource=github-releases depName=bitrise-io/bitrise
  default = "3.2.1"
}

variable "tuist_version" {
  type        = string
  description = "Tuist CLI preinstalled for runner. https://github.com/tuist/tuist/releases (bare-version tags only)."
  # Installed to /opt/tuist/cli, outside runner's mise data directory. A
  # repository that pins Tuist through mise still runs its own version. See
  # AGENTS.md.
  # renovate: datasource=github-releases depName=tuist/tuist
  default = "4.218.2"
}

variable "bitrise_cli_sha256_darwin_arm64" {
  type        = string
  description = "SHA256 of the bitrise-Darwin-arm64 binary, from the release's checksums.txt."
  default     = "33bf12c80ece4bda6168b90481eb3cd021e385851013ef7d922c00d638a44ed5"
}

variable "go_version" {
  type        = string
  description = "Go on PATH for jobs, as on GitHub-hosted images. https://go.dev/dl/."
  # Pinned rather than taken from Homebrew, so the Go a job gets moves only
  # when a reviewed bump lands, not on every runner-image release.
  # renovate: datasource=golang-version depName=go
  default = "1.27.5"
}

variable "go_sha256_darwin_arm64" {
  type        = string
  description = "SHA256 of go<version>.darwin-arm64.tar.gz, from https://go.dev/dl/?mode=json."
  default     = "fc3e42ad253316ca380b8c79650e5949a2070035240bcba14020400eef19d2b0"
}

variable "axe_version" {
  type        = string
  description = "AXe, the simulator input and accessibility CLI: a release's version, or a staging pre-release's whole tag. https://github.com/cameroncooke/AXe/releases."
  # A staging pre-release of AXe's main (commit 32b2f2b), built and signed by
  # AXe's own release workflow, because `--device-set`, which input on a cloud
  # simulator's session needs, is in no release yet (2.2.0 predates it). Move
  # back to the first release after 2.2.0. Measured on production 2026-12-07:
  # taps, the home button, screenshots and the tree on a session's device.
  # renovate: datasource=github-releases depName=cameroncooke/AXe
  default = "staging-main-195-32b2f2b"
}

variable "axe_sha256" {
  type        = string
  description = "SHA256 of AXe-macOS-<tag>-universal.tar.gz, the release asset's digest on GitHub."
  # Carried with `axe_version`, like `buildkite_agent_sha256_darwin_arm64`.
  default = "407e4e21ad40a9d2ff5ebe9936b8d1d36d50e8433ba94e5d1c395fb5cfe81f04"
}

variable "jdk21_release" {
  type        = string
  description = "Temurin JDK 21 release tag, as on https://github.com/adoptium/temurin21-binaries/releases."
  # Pinned like Go. Renovate proposes only update releases of 21; another
  # Java major is a deliberate change (see renovate.json).
  # renovate: datasource=github-releases depName=adoptium/temurin21-binaries
  default = "jdk-21.0.13.1+2"
}

variable "jdk21_sha256_darwin_arm64" {
  type        = string
  description = "SHA256 of the release's aarch64 mac JDK tar.gz, from its .sha256.txt asset."
  default     = "48067f2b7c958ed104a9d8a5749be7d25220b0a356b4d2d1bcfaab3e16ad0b14"
}

locals {
  # jdk-21.0.13.1+2 -> OpenJDK21U-jdk_aarch64_mac_hotspot_21.0.13.1_2.tar.gz
  jdk21_archive = "OpenJDK21U-jdk_aarch64_mac_hotspot_${replace(trimprefix(var.jdk21_release, "jdk-"), "+", "_")}.tar.gz"
  # 2.2.0 -> v2.2.0; a staging pre-release's tag stays as it is.
  axe_tag = can(regex("^staging-", var.axe_version)) ? var.axe_version : "v${var.axe_version}"
}

# VM CPU/memory baked into the Tart image, except on macOS 27 guests (see
# `source` below). Kept at 4 / 8 (same
# shape as the xcresult-processor image) so the build runs on
# the existing M1-M `vm-image-builder` Mac mini — the host has
# 16 GB total, so a 16 GB VM exceeds Tart's
# `maximumAllowedMemorySize` and Packer aborts at boot.
#
# Trade-off: at deploy time customer VMs use these baked sizes
# (4 vCPU / 8 GB) rather than the M4-S host's full 8 vCPU / 16
# GB. The Pod-level resource request (`4000m / 14Gi` in
# `Tuist.Runners.PodSpec`) still pins exactly one runner Pod
# per Mac mini, so the build-time consistency property is
# preserved — neighbour VMs can't contend for resources because
# there are no neighbours. To use the host's full resources at
# runtime, tart-kubelet would need to invoke `tart set` before
# `tart run`. That's a v2 hardening item; until it lands, 8 GB
# is the customer-facing VM size.
variable "cpu_count" {
  type    = number
  default = 4
}

variable "memory_gb" {
  type    = number
  default = 8
}

# Builds the runner layer as an ASIF overlay on a read-only `base_image`
# (macOS 27 hosts only). The build runs `tart` through `stacked-tart/`, which
# turns the plugin's `tart clone` into `tart clone --stacked`. A stacked VM has
# no `disk.img` for the plugin to edit, so the recovery partition is kept.
variable "disk_size_gb" {
  type        = number
  default     = 200
  description = "The job VM's disk in GB. Xcode bundles (bundle-* profiles) hold several Xcodes and take a bigger disk so a job keeps the 100 GiB the disk budget check requires; see runner-image-release.yml."
}

variable "prebooted_simulators_path" {
  type        = string
  default     = "/tmp/tuist-runner-prebooted-simulators.json"
  description = "Host path the build downloads the image's pre-booted simulators to (/opt/tuist/prebooted-simulators.json, a JSON array of {runtime, name})."
}

variable "stacked" {
  type    = bool
  default = false
}

variable "profile" {
  type        = string
  default     = ""
  description = "The profiles.json entry being built (`bundle-26`). A profile with a list in simulator-runtimes/ gets it as /opt/tuist/simulator-runtimes.txt, and its claims unregister the runtimes the job's Xcode did not install (select-xcode.sh trim-runtimes)."
}

source "tart-cli" "runner" {
  vm_base_name = var.base_image
  vm_name      = var.output_image
  # prepare-simulators.sh boots iPhones on macOS 27 guests, which needs the size
  # macos-xcode-image.yml warms simulators at: with 4 vCPU and 8 GB, iOS's
  # first-boot work kept every core busy, and the first iPhone could not shut
  # down within 120 s (release 51779153699). tart-kubelet sets a job VM's own
  # size when it starts one.
  cpu_count    = can(regex("/macos-golden-gate-xcode", var.base_image)) ? 8 : var.cpu_count
  memory_gb    = can(regex("/macos-golden-gate-xcode", var.base_image)) ? 16 : var.memory_gb
  ssh_username = "admin"
  ssh_password = "admin"
  # First boot of a freshly-cloned Tart base image runs macOS first-time
  # setup (kextcache rebuild, Spotlight indexing, APFS expansion,
  # AssetCacheLocator, first-run launchd jobs) which can take 10+ min
  # to reach an SSH-ready state. Cached re-clones (the state of long-
  # lived builder hosts) skip that work and answer in ~30s, which is why
  # tight values held for years on the original Mac mini but timed out
  # on newly-onboarded hosts. 15m gives headroom for the cold path on a
  # cirruslabs Tahoe base; the warm path returns long before then.
  ssh_timeout        = "15m"
  headless           = true
  recovery_partition = var.stacked ? "keep" : "delete"
  # The job VM's disk, grown from the base's 140 GB. A clone stores only
  # what its job writes, so the size costs host disk only when a job fills
  # it; the rack's disk plan (`rackFleet.machine` in
  # values-managed-production.yaml) counts two guests at this size. A
  # bundle's three Xcodes use about 107 GB, so at 200 GB a job had 81 GiB
  # (release 46162561067) and its profiles build at 240.
  disk_size_gb = var.disk_size_gb
}

build {
  sources = ["source.tart-cli.runner"]

  # Claim the space `disk_size_gb` added for the APFS container. The
  # plugin only does this after deleting a recovery partition, and the
  # base has none left to delete, so it never does here. The live resize
  # intermittently fails with -69606 while growing the APFS structures and
  # undoes its changes, and a build has passed this step with the container
  # still at the base's size, so each attempt is judged by the sizes
  # afterwards rather than by its exit status: the container claimed the
  # disk once at most 5 GB of it is in no partition. The space other
  # partitions hold does not count: on Tahoe that is the 524 MB ISC
  # partition, but the macOS 27 base keeps about 5.9 GB outside the
  # container, which resizeContainer cannot claim (-69519).
  # A failed claim would leave the 60 GB `disk_size_gb` added outside it and
  # fail the disk budget check at the end of the build.
  provisioner "shell" {
    inline = [
      "set -euo pipefail",
      "store=$(diskutil info / | awk -F': *' '/APFS Physical Store/ { print $2 }')",
      "disk=$${store%s*}",
      "size() { diskutil info -plist \"$1\" | plutil -extract TotalSize raw -; }",
      "printf 'y\\n' | sudo diskutil repairDisk \"$disk\"",
      "partitioned() { local i=0 sum=0 s; while s=$(diskutil list -plist \"$disk\" | plutil -extract \"AllDisksAndPartitions.0.Partitions.$i.Size\" raw - 2>/dev/null); do sum=$((sum + s)); i=$((i + 1)); done; echo \"$sum\"; }",
      "for attempt in 1 2 3 4 5; do sudo diskutil apfs resizeContainer \"$store\" 0 2>&1 || true; unclaimed=$(( $(size \"$disk\") - $(partitioned) )); echo \"resizeContainer attempt $attempt: $(size \"$store\") of $(size \"$disk\") bytes in the container\"; [ \"$unclaimed\" -gt 5000000000 ] || break; [ \"$attempt\" -lt 5 ] || { echo \"$unclaimed bytes of $disk are still in no partition\" >&2; exit 1; }; echo \"retrying in 15 s\" >&2; sleep 15; done"
    ]
  }

  provisioner "file" {
    source      = "${path.root}/../certificate-trust/pem-store.sh"
    destination = "/tmp/tuist-pem-store.sh"
  }
  provisioner "file" {
    source      = "${path.root}/../certificate-trust/policy.json"
    destination = "/tmp/policy.json"
  }
  provisioner "file" {
    source      = "${path.root}/../certificate-trust/controls/aaa-cross-signed-intermediate.pem"
    destination = "/tmp/tuist-negative-intermediate.pem"
  }
  provisioner "file" {
    source      = "${path.root}/../certificate-trust/controls/issuer-roots.pem"
    destination = "/tmp/tuist-issuer-roots.pem"
  }
  provisioner "file" {
    source      = "${path.root}/../certificate-trust/controls/positive-isrg-root-x1.pem"
    destination = "/tmp/tuist-positive-root.pem"
  }

  # Keychain clients and curl use independent stores. Do not rely on Apple's
  # asynchronous revocation updates or silently matching certificate filenames.
  provisioner "shell" {
    inline = [
      "set -euo pipefail",
      "security find-certificate -a -p /System/Library/Keychains/SystemRootCertificates.keychain > /tmp/tuist-system-roots.pem",
      "bash /tmp/tuist-pem-store.sh extract-blocked /tmp/tuist-system-roots.pem /tmp/tuist-blocked-cas",
      # The negative control must chain to its issuer. From macOS 27.2.1 on,
      # the guest's openssl already reports it revoked (error 23), which is the
      # containment this step enforces; any other failure still stops the build.
      "if ! out=$(openssl verify -CAfile /tmp/tuist-issuer-roots.pem /tmp/tuist-negative-intermediate.pem 2>&1); then echo \"$out\"; echo \"$out\" | grep -q 'verification failed: 23 (certificate revoked)' || exit 1; echo 'Negative control is already revoked on this macOS'; else echo \"$out\"; fi",
      "if security verify-cert -c /tmp/tuist-negative-intermediate.pem -p basic -R offline >/dev/null 2>&1; then echo 'Native negative-chain baseline: trusted before containment'; else echo 'Native negative-chain baseline: already rejected; no differential containment claim'; fi",
      "echo 'admin' | sudo -S true",
      # SIP protects this authorization rule on current macOS. Authenticate
      # the disposable guest's admin instead of rewriting the rule to allow.
      "echo 'admin' | security authorize -C admin com.apple.trust-settings.admin",
      "for cert in /tmp/tuist-blocked-cas/*.pem; do [ -e \"$cert\" ] || continue; sudo security add-trusted-cert -d -r deny -k /Library/Keychains/System.keychain \"$cert\"; if security verify-cert -c \"$cert\" -p basic >/dev/null 2>&1; then echo 'Native verifier accepted a denied root' >&2; exit 1; fi; done",
      "if security verify-cert -c /tmp/tuist-negative-intermediate.pem -p basic -R offline >/dev/null 2>&1; then echo 'Native verifier accepted a compromised intermediate chain' >&2; exit 1; fi",
      "security verify-cert -c /tmp/tuist-positive-root.pem -p basic -R offline",
      "bash /tmp/tuist-pem-store.sh filter /etc/ssl/cert.pem /tmp/tuist-cacerts.pem",
      "bash /tmp/tuist-pem-store.sh check /tmp/tuist-cacerts.pem",
      "echo 'admin' | sudo -S install -m 0644 /tmp/tuist-cacerts.pem /etc/ssl/cert.pem",
      "rm /tmp/tuist-cacerts.pem",
      "/opt/homebrew/bin/brew update",
      # TCC names the base agent's versioned Cellar path. Preserve it before
      # brew upgrades the symlink and cleanup removes that version.
      "/usr/bin/python3 -c 'import os; print(os.path.realpath(\"/opt/homebrew/bin/tart-guest-agent\"))' > /var/tmp/tuist-base-guest-agent-path",
      # Upgrade every formula, not only ca-certificates: Layer 1 rebuilds only
      # for a new Xcode, so its formulae go stale, and a job's `brew install`
      # then has to upgrade the outdated dependencies its bottles link against
      # first (about 3 s of a 9 s `brew install sysbench fio`). Runs before the
      # filter below, so the filtered store is the upgraded ca-certificates.
      "HOMEBREW_NO_ASK=1 /opt/homebrew/bin/brew upgrade --formula",
      # Libraries GitHub's macOS 26 image preinstalls (`brew.common_packages`
      # in actions/runner-images' toolset-26.json). Each formula a job's
      # `brew install` pours costs it about 0.6 s, so a dependency it already
      # finds installed is time saved; libpq brings icu4c and krb5 with it.
      "HOMEBREW_NO_ASK=1 /opt/homebrew/bin/brew install --formula libpq libsodium openssl@3 openssl@4 zstd gmp",
      "/opt/homebrew/bin/brew cleanup --prune=all",
      "bash /tmp/tuist-pem-store.sh filter /opt/homebrew/etc/ca-certificates/cert.pem /tmp/tuist-homebrew-roots.pem",
      "sudo install -m 0644 /tmp/tuist-homebrew-roots.pem /opt/homebrew/etc/ca-certificates/cert.pem",
      "bash /tmp/tuist-pem-store.sh check /etc/ssl/cert.pem /opt/homebrew/etc/ca-certificates/cert.pem",
      "rm -f /tmp/tuist-negative-intermediate.pem /tmp/tuist-issuer-roots.pem /tmp/tuist-positive-root.pem /tmp/tuist-system-roots.pem /tmp/tuist-homebrew-roots.pem",
      "rm -rf /tmp/tuist-blocked-cas"
    ]
  }

  # Create the `runner` user. macos-tahoe-base (inherited via
  # the macos-tahoe-xcode base) ships with `admin` as its working
  # user but pre-stages
  # `/Users/runner` as a placeholder carrying ACLs / flags that
  # survive `chown -R`. If we leave it in place, `sysadminctl
  # -addUser runner` logs `Directory at path:/Users/runner already
  # exists` and skips home creation, so the new user never owns
  # its own home and runtime mkdirs like `~/.local/share/mise`
  # blow up with EACCES the first time any step tries to create a
  # top-level subdir we didn't pre-chown.
  #
  # Wipe the placeholder before sysadminctl so it creates a fresh
  # home from scratch with the correct POSIX ownership and the
  # default macOS-user ACLs — no base-image residue to fight.
  #
  # `-admin` adds the user to the admin GROUP, which is what
  # `/etc/sudoers.d/%admin` and `inject-env.sh`'s `root:admin`
  # file ownership reference. Password "runner" is encoded into
  # /etc/kcpassword below so the auto-login flow can unlock the
  # account at boot.
  provisioner "shell" {
    inline = [
      "set -euo pipefail",
      "echo 'admin' | sudo -S rm -rf /Users/runner",
      "echo 'admin' | sudo -S sysadminctl -addUser runner -fullName 'GitHub Actions Runner' -password runner -admin",
      # Layer 1 warmed the most-used simulators as admin (warm-simulators.sh). Hand
      # the device set to runner, whose jobs boot them; a rename on the same
      # volume, so it adds under 1 GB to the overlay. A base without warmed
      # devices keeps today's behaviour: runner's set is created on first use.
      "warmed_kb=$(sudo du -sk /Users/admin/Library/Developer/CoreSimulator/Devices 2>/dev/null | cut -f1 || true); if [ \"$${warmed_kb:-0}\" -gt 1048576 ]; then sudo mkdir -p /Users/runner/Library/Developer && sudo mv /Users/admin/Library/Developer/CoreSimulator /Users/runner/Library/Developer/CoreSimulator && sudo chown -R runner:staff /Users/runner/Library/Developer && echo \"Moved the warmed simulators to runner: $(sudo du -sh /Users/runner/Library/Developer/CoreSimulator | cut -f1)\"; fi",
      # launchd_sim keeps its logs and persisted service overrides outside the
      # device data. Hand over only stores belonging to runner's device set;
      # otherwise launchctl succeeds in memory but loses changes on shutdown.
      # Only devices Layer 1 booted have a store. On those, disable PosterBoard
      # (launchctl disable user/foreground/com.apple.PosterBoard, written to the
      # store's disabled.plist without a boot): its poster extensions fill the
      # CPU after each boot, and without them a job's first install is about
      # 7 s faster (20.1 to 13.3 s median). The wallpaper the warm boot
      # rendered still shows, and UI tests, alerts and screenshots are unchanged.
      "sudo /bin/bash -ec 'for device in /Users/runner/Library/Developer/CoreSimulator/Devices/*; do [ -d \"$device/data\" ] || continue; state=/private/var/tmp/com.apple.CoreSimulator.SimDevice.$${device##*/}; if [ -d \"$state\" ]; then plist=\"$state/disabled.plist\"; /usr/libexec/PlistBuddy -c \"Set :com.apple.PosterBoard true\" \"$plist\" 2>/dev/null || /usr/libexec/PlistBuddy -c \"Add :com.apple.PosterBoard bool true\" \"$plist\" >/dev/null; chown -R runner:staff \"$state\"; echo \"PosterBoard disabled on $${device##*/}\"; fi; done'",
      "echo 'admin' | sudo -S mkdir -p /opt/tuist /etc/tuist",
      "echo 'admin' | sudo -S chown root:wheel /opt/tuist"
    ]
  }

  # Hand the Homebrew prefix to `runner`. The base images install
  # brew and its formulae as `admin`, so the prefix ends up owned
  # by an account that never runs jobs — `brew install <formula>`
  # from a workflow step then fails the writability audit with
  # "/opt/homebrew is not writable" across ~16 directories.
  #
  # GitHub-hosted macOS images build and run under a single
  # account, so the job user owns the prefix and unprivileged
  # `brew install` just works. Customer workflows assume that.
  # Reachability was never the problem (the login shell resolves
  # `brew` fine, and the sanity check below has always covered
  # it) — ownership was.
  #
  # This belongs here and not in macos-xcode-image: that base is
  # shared with xcresult-processor, which keeps running as `admin`
  # and drives brew-installed binaries itself (`sudo
  # /opt/homebrew/bin/tailscaled install-system-daemon`). Chowning
  # in the shared layer would fix this image and break that one.
  #
  # `runner:admin` matches Homebrew's own default ownership on
  # macOS rather than inventing a scheme.
  provisioner "shell" {
    inline = [
      "set -euo pipefail",
      "echo 'admin' | sudo -S chown -R runner:admin /opt/homebrew"
    ]
  }

  # Hand the login-shell environment to `runner`. The cirruslabs
  # base builds `~/.zprofile` for `admin` (Homebrew shellenv,
  # rbenv init, LANG=en_US.UTF-8, node@24 on PATH) and symlinks
  # `/Users/runner` at `/Users/admin`, so its runner user reads
  # the same file. Wiping that symlink above gives `runner` a home
  # created from macOS's user template, which carries no
  # `.zprofile` at all — every login shell on this image (the
  # LaunchAgent entrypoint, and therefore every workflow step
  # shell that inherits its environment) would resolve none of the
  # base's tooling.
  #
  # Copy rather than symlink back into admin's home: the accounts
  # are separate here (see the header), and a job appending to its
  # own `~/.zprofile` must not rewrite the provisioning user's.
  # The file's contents are $HOME-independent, so the copy behaves
  # identically under the new owner.
  provisioner "shell" {
    inline = [
      "set -euo pipefail",
      "echo 'admin' | sudo -S install -m 0644 -o runner -g staff /Users/admin/.zprofile /Users/runner/.zprofile"
    ]
  }

  # The runner auto-login opens a real desktop session so launchd can
  # run the GitHub Actions agent. On fresh macOS images that first
  # desktop can be intercepted by Setup Assistant's "Update Mac
  # Automatically" pane, which is exactly what the dashboard VNC
  # would then show. macOS 11+ rejects silent .mobileconfig installs,
  # so seed the macOS 15+ SkipSetupItems preferences directly and also
  # mark the panes seen for runner. These VMs are not MDM-enrolled, so
  # the managed preferences alone do not suppress every onboarding pane.
  # Keep the per-user flags complete, including Accessibility, and stamp
  # the current OS version so the cloned image does not repeat onboarding.
  provisioner "shell" {
    inline = [
      "set -euo pipefail",
      "echo 'admin' | sudo -S true",
      "SETUP_ITEMS=(Accessibility AppleID Appearance AppStore Biometric Diagnostics FileVault iCloudDiagnostics iCloudStorage Intelligence Location OSShowcase Privacy ScreenTime Siri SoftwareUpdate TermsOfAddress TOS UnlockWithWatch UpdateCompleted Welcome)",
      "sudo mkdir -p '/Library/Managed Preferences' '/Library/Managed Preferences/runner'",
      "write_skip_items() { local plist=\"$1\"; sudo rm -f \"$plist\"; sudo plutil -create xml1 \"$plist\"; sudo /usr/libexec/PlistBuddy -c 'Add :SkipSetupItems array' \"$plist\"; for item in \"$${SETUP_ITEMS[@]}\"; do sudo /usr/libexec/PlistBuddy -c \"Add :SkipSetupItems: string $item\" \"$plist\"; done; sudo chmod 644 \"$plist\"; }",
      "write_skip_items '/Library/Managed Preferences/com.apple.SetupAssistant.managed.plist'",
      "write_skip_items '/Library/Managed Preferences/runner/com.apple.SetupAssistant.managed.plist'",
      "write_skip_items '/Library/Preferences/com.apple.SetupAssistant.managed.plist'",
      "write_skip_items '/Users/runner/Library/Preferences/com.apple.SetupAssistant.managed.plist'",
      "sudo chown runner:staff /Users/runner/Library/Preferences/com.apple.SetupAssistant.managed.plist",
      "sudo chmod 755 '/Library/Managed Preferences' '/Library/Managed Preferences/runner'",
      "PRODUCT_VERSION=$(sw_vers -productVersion)",
      "BUILD_VERSION=$(sw_vers -buildVersion)",
      "mark_seen() {",
      "  for key in DidSeeAccessibility DidSeeActivationLock DidSeeAppStore DidSeeAppearanceSetup DidSeeApplePaySetup DidSeeCloudSetup DidSeeLockdownMode DidSeePrivacy DidSeeScreenTime DidSeeSiriSetup DidSeeSyncSetup DidSeeSyncSetup2 DidSeeTermsOfAddress DidSeeTouchIDSetup DidSeeiCloudLoginForStorageServices; do \"$@\" \"$key\" -bool true; done",
      "  for key in DidSeeNewFeaturesProductVersion LastSeenAgeRangeSelectionProductVersion LastSeenCloudProductVersion LastSeenDiagnosticsProductVersion LastSeenIntelligenceProductVersion LastSeenSiriProductVersion LastSeenSyncProductVersion LastSeeniCloudStorageServicesProductVersion; do \"$@\" \"$key\" -string \"$PRODUCT_VERSION\"; done",
      "  \"$@\" LastSeenBuddyBuildVersion -string \"$BUILD_VERSION\"",
      "}",
      "mark_seen sudo defaults write /Library/Preferences/com.apple.SetupAssistant",
      "mark_seen sudo -u runner -H defaults write com.apple.SetupAssistant",
      "sudo -u runner defaults write com.apple.SoftwareUpdate AutomaticCheckEnabled -bool false",
      "sudo -u runner defaults write com.apple.SoftwareUpdate AutomaticDownload -bool false"
    ]
  }

  # softwareupdated is a system daemon and reads the system domain, not
  # runner's: with only the per-user keys above, a macOS 27 guest still
  # checks within seconds of boot and downloads and prepares a pending
  # minor update. On staging (2026-11-27, 27.2 26B123 offered 27.2.1) that
  # grew Preboot from 9.5 to 19.0 GB and Recovery from 1.5 to 3.0 GB within
  # five minutes, so the data volume's free space fell from 106.8 to
  # 94.0 GiB on a VM that ran nothing. With these system-domain keys the
  # same guest stayed at 106.5 GiB for 45 minutes: softwareupdated still
  # scans and sees the update, but logs "auto download disabled" and never
  # prepares it. On macOS 27 `softwareupdate --schedule` still reports
  # checking as on afterwards, so it is printed, not asserted. Copies in
  # `/Library/Managed Preferences` do not survive to runtime and did nothing.
  provisioner "shell" {
    inline = [
      "set -euo pipefail",
      "echo 'admin' | sudo -S true",
      "for key in AutomaticCheckEnabled AutomaticDownload AutomaticallyInstallMacOSUpdates CriticalUpdateInstall ConfigDataInstall; do sudo defaults write /Library/Preferences/com.apple.SoftwareUpdate \"$key\" -bool false; done",
      "sudo defaults write /Library/Preferences/com.apple.commerce AutoUpdate -bool false",
      "sudo softwareupdate --schedule off || true",
      "sudo softwareupdate --schedule || true"
    ]
  }

  # The base installs the Metal Toolchain as `admin`, and Xcode 26.1
  # only exposes a downloaded toolchain to the user that installed
  # it. Running the download as `runner` registers it for the user
  # jobs run as. It runs for every installed Xcode (the
  # `Xcode_<major.minor>.app` aliases are symlinks and skipped), so each
  # Xcode of a bundle image has its toolchain, whichever one a job selects.
  #
  # The toolchain build is passed explicitly: without it `xcodebuild`
  # asks Apple for a toolchain under the Xcode's own build, and Apple
  # publishes some under a different one (Xcode 26.4.1 is 17E202, its
  # toolchain 17E188). Apple's downloadable index maps one to the
  # other; the last match is the one Xcode itself picks when there
  # are several.
  provisioner "shell" {
    inline = [
      "set -euo pipefail",
      "INDEX=$(mktemp)",
      "curl -fsSL https://devimages-cdn.apple.com/downloads/xcode/simulators/index2.dvtdownloadableindex -o \"$INDEX\"",
      "for APP in /Applications/Xcode_*.app; do",
      "  [ -L \"$APP\" ] && continue",
      "  XCODE_BUILD=$(DEVELOPER_DIR=\"$APP/Contents/Developer\" xcodebuild -version | awk '/^Build version/ {print $3}')",
      "  METAL_BUILD=''",
      "  for i in $(seq 0 $(($(plutil -extract xcodeToOtherDownloadablesMappings raw -o - \"$INDEX\") - 1))); do if [ \"$(plutil -extract xcodeToOtherDownloadablesMappings.$i.assetType raw -o - \"$INDEX\")\" = metalToolchain ] && [ \"$(plutil -extract xcodeToOtherDownloadablesMappings.$i.xcodeBuildUpdate raw -o - \"$INDEX\")\" = \"$XCODE_BUILD\" ]; then METAL_BUILD=$(plutil -extract xcodeToOtherDownloadablesMappings.$i.assetBuildUpdate raw -o - \"$INDEX\"); fi; done",
      "  [ -n \"$METAL_BUILD\" ] || { echo \"Apple's downloadable index maps no Metal Toolchain to Xcode build $XCODE_BUILD ($APP)\" >&2; exit 1; }",
      "  echo 'admin' | sudo -S -u runner -H /bin/zsh -lc \"DEVELOPER_DIR=$APP/Contents/Developer xcodebuild -downloadComponent MetalToolchain -buildVersion $METAL_BUILD\"",
      "done",
      "rm -f \"$INDEX\""
    ]
  }

  # Install the Actions runner agent under runner's home so the
  # binary, its `_diag` logs, and any side data it writes land
  # under `/Users/runner/...` — matching GitHub-hosted's layout
  # (their agent installs at `/Users/runner/runners/<version>/`).
  # `--work` for the workspace is set at JIT-generation time
  # (`work_folder: "/Users/runner/work"`), so the actual checkout
  # ends up at the GH-parity path regardless of the agent's home.
  #
  # Defensively wipe `/Users/runner/actions-runner` before
  # repopulating: macos-tahoe-base's install-actions-runner.sh
  # script may have installed an unpinned runner version under
  # the placeholder /Users/runner that survives the rm -rf above
  # if anything has changed the inheritance order. Removing the
  # dir before recreating it lands an empty, runner-owned tree
  # that the tar extract can populate without fighting any
  # leftover.
  #
  # Create the subdirectories as root + chown to runner instead of
  # `sudo -u runner mkdir` — see the runner-user creation block
  # for why mkdir directly under a freshly-created /Users/runner
  # can fail even after a recursive chown.
  provisioner "shell" {
    inline = [
      "set -euo pipefail",
      "sudo rm -rf /Users/runner/actions-runner",
      "sudo mkdir -p /Users/runner/actions-runner /Users/runner/work",
      "sudo chown runner:staff /Users/runner/actions-runner /Users/runner/work",
      "cd /Users/runner/actions-runner",
      "sudo -u runner rm -rf ./*",
      "sudo -u runner curl -sSL -o actions-runner.tar.gz https://github.com/actions/runner/releases/download/v${var.runner_version}/actions-runner-osx-arm64-${var.runner_version}.tar.gz",
      "echo '${var.runner_sha256_darwin_arm64}  actions-runner.tar.gz' | shasum -a 256 -c -",
      "sudo -u runner tar xzf actions-runner.tar.gz",
      "sudo -u runner rm actions-runner.tar.gz",
      # Sanity check: configure script exists. We don't run
      # ./config.sh — JIT config is provided at runtime.
      "test -x ./run.sh"
    ]
  }

  # The Buildkite agent lives alongside the GitHub one rather than in a
  # second image. Which of the two runs is a per-job decision the server
  # makes at dispatch, so a Pod has to be able to serve either; forking
  # the image would double the fleet's warm-pool partitioning to save
  # about 30 MB.
  #
  # Pinned for the same reason `runner_version` is: the version that ran a
  # job should be the version we baked. The agent has no self-update, so
  # pinning here is the whole mechanism.
  provisioner "shell" {
    inline = [
      "set -euo pipefail",
      "cd /tmp",
      "curl -sSL -o buildkite-agent.tar.gz https://github.com/buildkite/agent/releases/download/v${var.buildkite_agent_version}/buildkite-agent-darwin-arm64-${var.buildkite_agent_version}.tar.gz",
      "echo '${var.buildkite_agent_sha256_darwin_arm64}  buildkite-agent.tar.gz' | shasum -a 256 -c -",
      "mkdir -p /tmp/buildkite-agent-dist",
      "tar xzf buildkite-agent.tar.gz -C /tmp/buildkite-agent-dist",
      "echo 'admin' | sudo -S install -m 0755 -o root -g wheel /tmp/buildkite-agent-dist/buildkite-agent /opt/tuist/buildkite-agent",
      "rm -rf buildkite-agent.tar.gz /tmp/buildkite-agent-dist",
      "/opt/tuist/buildkite-agent --version"
    ]
  }

  # The Bitrise den agent and CLI, for the same reason the Buildkite agent
  # is here. `/opt/bitrise` is the layout the agent's own daemon installer
  # creates, owned by the user the agent runs as.
  provisioner "shell" {
    inline = [
      "set -euo pipefail",
      "cd /tmp",
      "curl -sSL -o bitrise-den-agent.zip https://github.com/bitrise-io/bitrise-den-agent/releases/download/v${var.bitrise_den_agent_version}/bitrise-den-agent-darwin-arm64.zip",
      "echo '${var.bitrise_den_agent_sha256_darwin_arm64}  bitrise-den-agent.zip' | shasum -a 256 -c -",
      "mkdir -p /tmp/bitrise-den-agent-dist",
      "unzip -q bitrise-den-agent.zip -d /tmp/bitrise-den-agent-dist",
      "echo 'admin' | sudo -S install -m 0755 -o root -g wheel /tmp/bitrise-den-agent-dist/bitrise-den-agent /opt/tuist/bitrise-den-agent",
      "curl -sSL -o bitrise https://github.com/bitrise-io/bitrise/releases/download/v${var.bitrise_cli_version}/bitrise-Darwin-arm64",
      "echo '${var.bitrise_cli_sha256_darwin_arm64}  bitrise' | shasum -a 256 -c -",
      "echo 'admin' | sudo -S mkdir -p /usr/local/bin",
      "echo 'admin' | sudo -S install -m 0755 -o root -g wheel bitrise /usr/local/bin/bitrise",
      "echo 'admin' | sudo -S mkdir -p /opt/bitrise/var/log /opt/bitrise/releases /opt/bitrise/bin",
      "echo 'admin' | sudo -S touch /opt/bitrise/.env_all.yaml",
      "echo 'admin' | sudo -S chown -R runner:staff /opt/bitrise",
      "rm -rf bitrise-den-agent.zip /tmp/bitrise-den-agent-dist bitrise",
      "/opt/tuist/bitrise-den-agent --version",
      "/usr/local/bin/bitrise --version"
    ]
  }

  # Go, as GitHub-hosted images ship it. Tools that build Go on the machine
  # rely on it: the Bitrise CLI compiles steps that ship no prebuilt binary
  # with the `go` on PATH, and without one downloads Go 1.22.12, whose
  # binaries macOS 26 refuses to load ("missing LC_UUID load command"; Go
  # emits LC_UUID by default from 1.24). Installed here rather than in the
  # base image so a bump ships in one runner-image release instead of a
  # rebuild of every base.
  provisioner "shell" {
    inline = [
      "set -euo pipefail",
      "cd /tmp",
      "curl -sSL -o go.tar.gz https://go.dev/dl/go${var.go_version}.darwin-arm64.tar.gz",
      "echo '${var.go_sha256_darwin_arm64}  go.tar.gz' | shasum -a 256 -c -",
      "echo 'admin' | sudo -S tar -C /usr/local -xzf go.tar.gz",
      "echo 'admin' | sudo -S ln -sf /usr/local/go/bin/go /usr/local/go/bin/gofmt /usr/local/bin/",
      "rm go.tar.gz"
    ]
  }

  # AXe drives a booted simulator headless: taps, swipes, typing, keys and
  # its accessibility tree, through the private SimulatorKit frameworks
  # Apple offers no public API for. The sandbox device tools
  # (server/lib/tuist/sandboxes/devices.ex) call /opt/axe/axe; measured on
  # Xcode 26.6 it drove two simulators at once with no Simulator.app window.
  # Pinned rather than taken from its Homebrew tap, which serves only the
  # newest release, so an AXe change reaches sandboxes only in a reviewed
  # bump. The universal archive ships signed; the tap's is signed ad hoc at
  # install. AXe is GPL-3.0-only: it runs unmodified as its own process, and
  # none of its code may be linked into Tuist's.
  provisioner "shell" {
    inline = [
      "set -euo pipefail",
      "cd /tmp",
      "curl -fsSL -o axe.tar.gz https://github.com/cameroncooke/AXe/releases/download/${local.axe_tag}/AXe-macOS-${local.axe_tag}-universal.tar.gz",
      "echo '${var.axe_sha256}  axe.tar.gz' | shasum -a 256 -c -",
      "echo 'admin' | sudo -S mkdir -p /opt/axe",
      "echo 'admin' | sudo -S tar -C /opt/axe --no-same-owner -xzf axe.tar.gz",
      # The archive's top directory is 0700, which root's extraction keeps and
      # which would hide AXe from runner (measured on 2.2.0).
      "echo 'admin' | sudo -S chmod -R go+rX,go-w /opt/axe",
      "rm axe.tar.gz",
      # The digest pins the build; a staging build's --version names the
      # commit, not the tag. The server needs --device-set (devices.ex).
      "/opt/axe/axe --version",
      "/opt/axe/axe describe-ui --help 2>&1 | grep -- --device-set >/dev/null"
    ]
  }

  # simstream serves a simulator's live view: H.264 of its framebuffer and
  # touch, key and text input through dtuhidd, the HID path AXe uses, so the
  # two work side by side. Built from infra/simstream by
  # build-runner-image-binaries; the server's view scripts
  # (server/lib/tuist/sandboxes/devices.ex) run /opt/simstream/simstream and
  # answer `view_unavailable` on an image without it.
  provisioner "file" {
    source      = "${path.root}/build/simstream"
    destination = "/tmp/simstream"
  }

  provisioner "shell" {
    inline = [
      "set -euo pipefail",
      "echo 'admin' | sudo -S mkdir -p /opt/simstream",
      "echo 'admin' | sudo -S install -m 0755 /tmp/simstream /opt/simstream/simstream",
      "rm /tmp/simstream",
      # A device that doesn't exist: simstream loads CoreSimulator from the
      # selected Xcode, finds nothing and exits 1.
      "set +e; out=\"$(/opt/simstream/simstream serve --udid 00000000-0000-0000-0000-000000000000 2>&1)\"; code=$?; set -e",
      "[ \"$code\" -eq 1 ] && echo \"$out\" | grep -q 'not found'"
    ]
  }

  # libTuistNetwork.dylib records a cloud simulator's HTTP(S) requests. The
  # server's create script inserts it into each new device's launchd
  # environment (DYLD_INSERT_LIBRARIES), so only that device's apps load it;
  # a device on an image without it has no capture and the server answers
  # `network_unavailable`. Built from infra/simstream/network by
  # build-runner-image-binaries.
  provisioner "file" {
    source      = "${path.root}/build/libTuistNetwork.dylib"
    destination = "/tmp/libTuistNetwork.dylib"
  }

  provisioner "shell" {
    inline = [
      "set -euo pipefail",
      "echo 'admin' | sudo -S install -m 0644 /tmp/libTuistNetwork.dylib /opt/simstream/libTuistNetwork.dylib",
      "rm /tmp/libTuistNetwork.dylib",
      # dyld ends an app whose inserted library is unsigned or for another platform.
      "codesign --verify /opt/simstream/libTuistNetwork.dylib",
      "vtool -show-build /opt/simstream/libTuistNetwork.dylib | grep 'platform IOSSIMULATOR' >/dev/null"
    ]
  }

  # JDK 21, the current LTS and GitHub-hosted images' default Java, for
  # Gradle, Android and other JVM tooling. Installed where macOS looks for
  # JDKs, so /usr/bin/java and /usr/libexec/java_home find it, with
  # JAVA_HOME and GitHub's JAVA_HOME_21_arm64 in runner's login shell.
  provisioner "shell" {
    inline = [
      "set -euo pipefail",
      "cd /tmp",
      "curl -sSL -o jdk.tar.gz https://github.com/adoptium/temurin21-binaries/releases/download/${replace(var.jdk21_release, "+", "%2B")}/${local.jdk21_archive}",
      "echo '${var.jdk21_sha256_darwin_arm64}  jdk.tar.gz' | shasum -a 256 -c -",
      "mkdir -p /tmp/jdk && tar -C /tmp/jdk -xzf jdk.tar.gz",
      "echo 'admin' | sudo -S mkdir -p /Library/Java/JavaVirtualMachines",
      "echo 'admin' | sudo -S mv /tmp/jdk/${var.jdk21_release} /Library/Java/JavaVirtualMachines/temurin-21.jdk",
      "echo 'admin' | sudo -S chown -R root:wheel /Library/Java/JavaVirtualMachines/temurin-21.jdk",
      "rm -rf jdk.tar.gz /tmp/jdk",
      "printf '\\nexport JAVA_HOME_21_arm64=/Library/Java/JavaVirtualMachines/temurin-21.jdk/Contents/Home\\nexport JAVA_HOME=\"$JAVA_HOME_21_arm64\"\\n' | sudo tee -a /Users/runner/.zprofile >/dev/null"
    ]
  }

  provisioner "file" {
    source      = "${path.root}/build/tuist-cache-volume"
    destination = "/tmp/tuist-cache-volume"
  }

  provisioner "file" {
    source      = "${path.root}/inject-env.sh"
    destination = "/tmp/inject-env.sh"
  }

  provisioner "file" {
    source      = "${path.root}/dispatch-poll.sh"
    destination = "/tmp/dispatch-poll.sh"
  }

  provisioner "file" {
    source      = "${path.root}/select-xcode.sh"
    destination = "/tmp/select-xcode.sh"
  }

  provisioner "file" {
    source      = "${path.root}/metrics-poll.sh"
    destination = "/tmp/metrics-poll.sh"
  }

  provisioner "file" {
    source      = "${path.root}/logd-watchdog.sh"
    destination = "/tmp/logd-watchdog.sh"
  }

  provisioner "file" {
    source      = "${path.root}/logd-watchdog.plist"
    destination = "/tmp/dev.tuist.logd-watchdog.plist"
  }

  provisioner "file" {
    source      = "${path.root}/tuist-runner-cache"
    destination = "/tmp/tuist-runner-cache"
  }

  provisioner "file" {
    source      = "${path.root}/buildkite-hooks"
    destination = "/tmp/buildkite-hooks"
  }

  provisioner "file" {
    source      = "${path.root}/bitrise-hooks"
    destination = "/tmp/bitrise-hooks"
  }

  provisioner "file" {
    source      = "${path.root}/build/tuist-gitlab-runner"
    destination = "/tmp/tuist-gitlab-runner"
  }

  provisioner "file" {
    source      = "${path.root}/build/tuist-job-runner"
    destination = "/tmp/tuist-job-runner"
  }

  provisioner "file" {
    source      = "${path.root}/build/runner-shell-agent"
    destination = "/tmp/runner-shell-agent"
  }

  provisioner "file" {
    source      = "${path.root}/build/tart-guest-agent"
    destination = "/tmp/tart-guest-agent"
  }

  provisioner "file" {
    source      = "${path.root}/guest-rpc-agent.plist"
    destination = "/tmp/dev.tuist.guest-rpc-agent.plist"
  }

  provisioner "file" {
    source      = "${path.root}/guest-rpc-exec.sh"
    destination = "/tmp/guest-rpc-exec.sh"
  }

  provisioner "file" {
    source      = "${path.root}/runner-shell-agent-supervisor.sh"
    destination = "/tmp/runner-shell-agent-supervisor.sh"
  }

  # Built by the workflow from cas-plugin/ (see "Build CAS prune client"), the
  # same way runner-shell-agent is. It is only ever invoked as
  # `--prune`/`--drain`; it never serves, so the image carries no daemon.
  provisioner "file" {
    source      = "${path.root}/build/tuist-cas-proxy"
    destination = "/tmp/tuist-cas-proxy"
  }

  provisioner "file" {
    source      = "${path.root}/runner-shell-agent.plist"
    destination = "/tmp/dev.tuist.runner-shell-agent.plist"
  }

  provisioner "shell" {
    inline = [
      "echo 'admin' | sudo -S install -m 0755 /tmp/inject-env.sh /opt/tuist/inject-env.sh",
      "echo 'admin' | sudo -S install -m 0755 /tmp/dispatch-poll.sh /opt/tuist/dispatch-poll.sh",
      "echo 'admin' | sudo -S install -m 0755 /tmp/select-xcode.sh /opt/tuist/select-xcode.sh",
      "echo 'admin' | sudo -S install -m 0755 /tmp/metrics-poll.sh /opt/tuist/metrics-poll.sh",
      "echo 'admin' | sudo -S install -m 0755 /tmp/logd-watchdog.sh /opt/tuist/logd-watchdog.sh",
      "echo 'admin' | sudo -S install -m 0755 /tmp/runner-shell-agent /opt/tuist/runner-shell-agent",
      "echo 'admin' | sudo -S install -m 0755 /tmp/tart-guest-agent /opt/tuist/tart-guest-agent",
      "echo 'admin' | sudo -S /usr/libexec/PlistBuddy -c 'Set :ProgramArguments:0 /opt/tuist/tart-guest-agent' /Library/LaunchAgents/org.cirruslabs.tart-guest-agent.plist",
      # Start RPC as runner at system boot, without waiting for desktop login.
      # Clipboard/display integration still belongs to the GUI session. macOS 27
      # guests accept RPC from the daemon but never finish a command, so they
      # keep the base's GUI LaunchAgent RPC (see AGENTS.md).
      "if [ \"$(sw_vers -productVersion | cut -d. -f1)\" -lt 27 ]; then echo 'admin' | sudo -S install -m 0755 /tmp/guest-rpc-exec.sh /opt/tuist/guest-rpc-exec.sh && echo 'admin' | sudo -S install -m 0644 -o root -g wheel /tmp/dev.tuist.guest-rpc-agent.plist /Library/LaunchDaemons/dev.tuist.guest-rpc-agent.plist && echo 'admin' | sudo -S /usr/libexec/PlistBuddy -c 'Set :ProgramArguments:1 --run-vdagent' /Library/LaunchAgents/org.cirruslabs.tart-guest-agent.plist; fi",
      "echo 'admin' | sudo -S install -m 0755 /tmp/tuist-cache-volume /usr/local/bin/tuist-cache-volume",
      "echo 'admin' | sudo -S install -m 0755 /tmp/tuist-runner-cache /usr/local/bin/tuist-runner-cache",
      "echo 'admin' | sudo -S install -m 0755 /tmp/tuist-gitlab-runner /opt/tuist/tuist-gitlab-runner",
      "echo 'admin' | sudo -S install -m 0755 /tmp/tuist-job-runner /opt/tuist/tuist-job-runner",
      "echo 'admin' | sudo -S install -m 0755 /tmp/runner-shell-agent-supervisor.sh /opt/tuist/runner-shell-agent-supervisor.sh",
      "echo 'admin' | sudo -S install -m 0755 /tmp/tuist-cas-proxy /opt/tuist/tuist-cas-proxy",
      "echo 'admin' | sudo -S install -m 0644 -o root -g wheel /tmp/dev.tuist.runner-shell-agent.plist /Library/LaunchDaemons/dev.tuist.runner-shell-agent.plist",
      "echo 'admin' | sudo -S install -m 0644 -o root -g wheel /tmp/dev.tuist.logd-watchdog.plist /Library/LaunchDaemons/dev.tuist.logd-watchdog.plist",
      # Global agent hooks: `buildkite-agent --hooks-path` points here, so
      # these run for every job the agent takes regardless of what the
      # customer's own repository defines.
      "echo 'admin' | sudo -S mkdir -p /opt/tuist/buildkite-hooks",
      "echo 'admin' | sudo -S install -m 0755 /tmp/buildkite-hooks/environment /opt/tuist/buildkite-hooks/environment",
      "echo 'admin' | sudo -S install -m 0755 /tmp/buildkite-hooks/post-command /opt/tuist/buildkite-hooks/post-command",
      "echo 'admin' | sudo -S install -m 0755 /tmp/buildkite-hooks/pre-exit /opt/tuist/buildkite-hooks/pre-exit",
      # The Bitrise CLI's agent-mode build start hook, named in the
      # agent-config.yml dispatch-poll writes.
      "echo 'admin' | sudo -S mkdir -p /opt/tuist/bitrise-hooks",
      "echo 'admin' | sudo -S install -m 0755 /tmp/bitrise-hooks/build-start /opt/tuist/bitrise-hooks/build-start",
      "rm -rf /tmp/inject-env.sh /tmp/dispatch-poll.sh /tmp/metrics-poll.sh /tmp/logd-watchdog.sh /tmp/tuist-runner-cache /tmp/runner-shell-agent /tmp/tart-guest-agent /tmp/guest-rpc-exec.sh /tmp/runner-shell-agent-supervisor.sh /tmp/tuist-cas-proxy /tmp/dev.tuist.runner-shell-agent.plist /tmp/dev.tuist.guest-rpc-agent.plist /tmp/dev.tuist.logd-watchdog.plist /tmp/buildkite-hooks /tmp/bitrise-hooks"
    ]
  }

  # The node shim (infra/linux-runner-image/cmd/tuist-node-shim) takes each
  # bundled node's name, with the real one beside it as node.real. While the
  # host's tart-kubelet answers on TUIST_ACTIONS_CACHE_URL, it points a
  # JavaScript action's Actions cache at the host instead of GitHub's. A
  # runner release without node externals fails the bake: it needs the shim.
  provisioner "file" {
    source      = "${path.root}/build/tuist-node-shim"
    destination = "/tmp/tuist-node-shim"
  }

  provisioner "shell" {
    inline = [
      "set -euo pipefail",
      "cd /Users/runner/actions-runner",
      "ls -d externals/node*/bin/node >/dev/null",
      "for node in externals/node*/bin/node; do echo 'admin' | sudo -S -u runner mv \"$node\" \"$node.real\" && echo 'admin' | sudo -S install -m 0755 -o runner -g staff /tmp/tuist-node-shim \"$node\"; done",
      "rm -f /tmp/tuist-node-shim"
    ]
  }

  # Passwordless sudo for runner. The GitHub Actions runner runs as
  # the `runner` user in a real desktop session (LaunchAgent +
  # auto-login), so the few privileged operations the dispatch loop
  # needs — installing /etc/tuist.env from the kubelet env mount,
  # halting the VM at job exit — go through sudo. Passwordless because
  # the VM is ephemeral and single-tenant; the entire OS is the
  # customer's job environment.
  provisioner "shell" {
    inline = [
      "set -euo pipefail",
      "echo 'admin' | sudo -S sh -c 'echo \"runner ALL=(ALL) NOPASSWD: ALL\" > /etc/sudoers.d/runner-nopasswd'",
      "echo 'admin' | sudo -S chmod 0440 /etc/sudoers.d/runner-nopasswd",
      "echo 'admin' | sudo -S chown root:wheel /etc/sudoers.d/runner-nopasswd",
      "sudo -u runner sudo -n true"
    ]
  }

  # Auto-login as runner so a desktop session exists at boot and
  # loginwindow loads /Users/runner/Library/LaunchAgents agents.
  # macOS implements auto-login via /etc/kcpassword (XOR-encoded
  # password using Apple's well-known key) + the autoLoginUser
  # preference. The encoded payload for password "runner" is the
  # 6 password bytes followed by 6 zero-pad bytes, each XOR'd
  # against the 11-byte Apple key.
  provisioner "shell" {
    inline = [
      "set -euo pipefail",
      "printf '\\x0f\\xfc\\x3c\\x4d\\xb7\\xce\\xdd\\xea\\xa3\\xb9\\x1f\\x7d' > /tmp/kcpassword",
      "sudo install -m 0600 -o root -g wheel /tmp/kcpassword /etc/kcpassword",
      "rm -f /tmp/kcpassword",
      "runner_uid=$(id -u runner)",
      "sudo defaults write /Library/Preferences/com.apple.loginwindow autoLoginUser -string runner",
      "sudo defaults write /Library/Preferences/com.apple.loginwindow autoLoginUserUID -int \"$runner_uid\"",
      "sudo defaults write /Library/Preferences/com.apple.loginwindow DisableFDEAutoLogin -bool false",
      "sudo pmset -a sleep 0 displaysleep 0 disksleep 0",
      "sudo defaults write /Library/Preferences/com.apple.screensaver idleTime -int 0",
      "sudo defaults write /Library/Preferences/com.apple.screensaver askForPassword -int 0",
      "sudo defaults write /Library/Preferences/com.apple.screensaver askForPasswordDelay -int 0",
      "sudo defaults -currentHost write com.apple.screensaver idleTime -int 0",
      "sudo defaults -currentHost write com.apple.screensaver askForPassword -int 0",
      "sudo defaults -currentHost write com.apple.screensaver askForPasswordDelay -int 0",
      "sudo defaults write /Library/Preferences/.GlobalPreferences com.apple.autologout.AutoLogOutDelay -int 0",
      "sudo -u runner defaults write com.apple.screensaver idleTime -int 0",
      "sudo -u runner defaults write com.apple.screensaver askForPassword -int 0",
      "sudo -u runner defaults write com.apple.screensaver askForPasswordDelay -int 0",
      "sudo -u runner defaults -currentHost write com.apple.screensaver idleTime -int 0",
      "sudo -u runner defaults -currentHost write com.apple.screensaver askForPassword -int 0",
      "sudo -u runner defaults -currentHost write com.apple.screensaver askForPasswordDelay -int 0",
      "sudo sysadminctl -screenLock off -password runner || true",
      "sudo /usr/bin/python3 - <<'CHECK'\nimport sys\nkey = bytes([0x7d, 0x89, 0x52, 0x23, 0xd2, 0xbc, 0xdd, 0xea, 0xa3, 0xb9, 0x1f])\nwith open('/etc/kcpassword', 'rb') as f:\n    enc = f.read()\ndec = bytes(b ^ key[i % len(key)] for i, b in enumerate(enc))\nif dec.startswith(b'<sealed>'):\n    sys.stderr.write('kcpassword was replaced by macOS with <sealed>; runner auto-login would boot to the password screen\\n')\n    sys.exit(1)\nif dec != b'runner' + bytes(6):\n    sys.stderr.write('kcpassword does not decode to the runner auto-login payload\\n')\n    sys.exit(1)\nCHECK"
    ]
  }

  # Standing TCC approvals (scripting Finder, the iOS Simulator's
  # microphone) live in runner's own TCC.db, which tccd only creates
  # when runner logs in. Nothing above logs runner in, so reboot into
  # the auto-login session, write the rows into the database tccd
  # made, and reboot once more to assert they survive a boot. Runs
  # before the LaunchAgent is installed: dispatch-poll.sh halts a VM
  # it cannot dispatch from. See AGENTS.md for why each row has the
  # shape it has.
  #
  # The reboot fires 2 s after its provisioner returns. Packer reconnects
  # after `pause_before` and retries until sshd is back, so the first pause
  # only has to outlast the old session's sshd; each step after a reboot
  # fails if it still sees the boot time from before it, rather than
  # checking the approvals on a VM that never rebooted. The second pause
  # stays at 45 s: with 15 s, a build's VM halted right after the runner
  # LaunchAgent was installed, most likely because runner's still-starting
  # login session loaded it and dispatch-poll.sh halted the VM.
  provisioner "file" {
    source      = "${path.root}/tcc-approvals.sh"
    destination = "/tmp/tcc-approvals.sh"
  }

  provisioner "shell" {
    inline = [
      "set -euo pipefail",
      "sudo install -m 0755 -o root -g wheel /tmp/tcc-approvals.sh /opt/tuist/tcc-approvals.sh",
      "sudo /opt/tuist/tcc-approvals.sh guest-agent \"$(cat /var/tmp/tuist-base-guest-agent-path)\"",
      "rm -f /tmp/tcc-approvals.sh /var/tmp/tuist-base-guest-agent-path"
    ]
  }

  provisioner "shell" {
    expect_disconnect = true
    skip_clean        = true
    inline = [
      "sysctl -n kern.boottime > /var/tmp/tuist-boottime-before-reboot",
      "(sleep 2; sudo shutdown -r now) >/dev/null 2>&1 &"
    ]
  }

  provisioner "shell" {
    pause_before = "15s"
    inline = [
      "set -euo pipefail",
      "[ \"$(sysctl -n kern.boottime)\" != \"$(cat /var/tmp/tuist-boottime-before-reboot)\" ] || { echo 'connected before the reboot; raise pause_before' >&2; exit 1; }",
      "rm -f /var/tmp/tuist-boottime-before-reboot",
      "sudo /opt/tuist/tcc-approvals.sh wait",
      "sudo -u runner /opt/tuist/tcc-approvals.sh seed"
    ]
  }

  # Exercise RPC identity and privacy grants, not just a running process.
  provisioner "shell-local" {
    environment_vars = [
      "TUIST_GUEST_VM=${var.output_image}",
      "TUIST_GUEST_EXEC_TEST=${abspath(path.root)}/guest-rpc-exec_test.py"
    ]
    inline = [
      <<-SCRIPT
      python3 - <<'PY'
      import os, pathlib, subprocess, time
      subprocess.run(['tart', '--version'], check=True, timeout=10)
      command = ['tart', 'exec', os.environ['TUIST_GUEST_VM']]
      # The first desktop login can start RPC 40 to 111 s after kernel boot, well
      # after SSH and tccd. Budget that startup only for this readiness call.
      started = time.monotonic()
      while True:
          remaining = 180 - (time.monotonic() - started)
          if remaining <= 0:
              raise TimeoutError('Guest RPC did not become ready within 180 seconds')
          try:
              # tart itself gives up on a connection after 30 s. Reconnect
              # while the guest starts instead of extending only Python's timeout.
              result = subprocess.run(command + ['/usr/bin/id', '-un'], capture_output=True, text=True, check=True, timeout=min(5, remaining))
          except (subprocess.CalledProcessError, subprocess.TimeoutExpired) as error:
              print(f'Guest RPC not ready: {error}; stderr={error.stderr!r}', flush=True)
              time.sleep(min(0.5, max(0, 180 - (time.monotonic() - started))))
              continue
          assert result.stdout.strip() == 'runner', result.stdout
          break
      print(f'Guest RPC ready after {time.monotonic() - started:.2f}s', flush=True)
      # RPC answers before runner's desktop login finishes, and the wrapper's
      # launchctl asuser blocks until that session exists (release 47780680953:
      # login came 48 s into the wrapper test, which then timed out). Wait for it.
      started = time.monotonic()
      while True:
          try:
              # This command can itself stall in the wrapper until login.
              if subprocess.run(command + ['/usr/bin/pgrep', '-u', 'runner', '-x', 'Finder'], capture_output=True, timeout=10).returncode == 0:
                  break
          except subprocess.TimeoutExpired:
              pass
          if time.monotonic() - started > 180:
              raise TimeoutError('runner desktop did not start within 180 seconds')
          time.sleep(2)
      print(f'Runner desktop ready after {time.monotonic() - started:.2f}s', flush=True)
      if subprocess.run(command + ['/bin/test', '-x', '/opt/tuist/guest-rpc-exec.sh'], timeout=30).returncode == 0:
          subprocess.run(command + ['/usr/bin/python3', '-c', pathlib.Path(os.environ['TUIST_GUEST_EXEC_TEST']).read_text()], check=True, timeout=60)
      # On macOS 26 guests RPC starts at boot, so being ready no longer means
      # runner's desktop is: one capture failed with "could not create image
      # from display" 24 s after login (runner-image-release 47700282094).
      # Retry while the desktop settles, then show what held it up.
      capture = command + ['/bin/sh', '-c', 'shot=$(mktemp /tmp/guest-screen.XXXXXX); trap \'rm -f "$shot"\' EXIT; /usr/sbin/screencapture -x -t png "$shot" && test -s "$shot"']
      started = time.monotonic()
      while True:
          try:
              subprocess.run(capture, capture_output=True, text=True, check=True, timeout=30)
              break
          except (subprocess.CalledProcessError, subprocess.TimeoutExpired) as error:
              print(f'Screen capture failed: {error}; stderr={error.stderr!r}', flush=True)
              if time.monotonic() - started >= 60:
                  subprocess.run(command + ['/bin/sh', '-c', 'echo "console owner: $(stat -f %Su /dev/console)"; ps -axo pid,user,etime,comm | grep -E "WindowServer|loginwindow|Setup Assistant|Finder" | grep -v grep'], timeout=30)
                  raise
              time.sleep(3)
      print(f'Screen capture succeeded after {time.monotonic() - started:.2f}s', flush=True)
      PY
      SCRIPT
    ]
  }

  provisioner "file" {
    source      = "${path.root}/setup-assistant.sh"
    destination = "/tmp/setup-assistant.sh"
  }

  # Complete runner's first-login flow while the skip list is effective.
  # ManagedClient removes unmanaged skip preferences on the next boot.
  # Then grant Screen Recording to the job agents, now that the capture test
  # above has created replayd's container, so a job's screencapture neither
  # fails nor leaves a prompt on the VNC desktop.
  provisioner "shell" {
    inline = [
      "set -euo pipefail",
      "sudo bash /tmp/setup-assistant.sh",
      "rm -f /tmp/setup-assistant.sh",
      "sudo /opt/tuist/tcc-approvals.sh screen-capture"
    ]
  }

  # Register the simulator runtimes as disk images instead of cryptexes.
  # Layer 1 registers Xcode 27's runtimes as cryptexes personalized for the
  # build VM, and every runner VM gets its own identity (`tart set
  # --random-serial`), so cryptexd rejects that personalization on each boot.
  # simdiskimaged then mounts the runtimes as disk images and, 20 to 60 s
  # later, remounts them as cryptexes, and a simulator clone during the switch
  # fails with "missing runtime bundle". Without images.plist simdiskimaged
  # rediscovers the runtimes and registers them as disk images (mountAsDMG,
  # as Xcode 26 runtimes are), which every later boot mounts once and keeps.
  # Runs right after a reboot, before anything starts CoreSimulator. Where
  # simdiskimaged does not re-register every runtime as a disk image (macOS 27
  # guests, Xcode 27.3 beta), it keeps the disk images it got and warns with
  # the runtimes left as cryptexes, so that profile does not hold the release.
  # Only when none became a disk image does it restore the original
  # images.plist. When some did but a runtime is still not available after the
  # wait (45 s per runtime), the build fails and names it: restoring the
  # cryptexes there shipped 0.88.3 and 0.88.4, whose jobs lost runtimes
  # mid-test. Empty mountpoints a previous build left under
  # Volumes are removed first. Saved cryptex personalization manifests are
  # moved aside with images.plist: simdiskimaged registers a runtime that
  # still has one as a cryptex again (bundle-27's watchOS 27.0). See AGENTS.md.
  provisioner "shell" {
    inline = [
      "set -euo pipefail",
      "PLIST=/Library/Developer/CoreSimulator/Images/images.plist",
      "if ! sudo plutil -p $PLIST | grep personalizeAndMountAsCryptex >/dev/null; then echo 'no cryptex simulator runtimes to re-register'; exit 0; fi",
      "if pgrep -x simdiskimaged >/dev/null; then echo 'simdiskimaged is already running; it would keep the cryptex registration' >&2; exit 1; fi",
      "EXPECTED=$(sudo plutil -p $PLIST | grep -o 'com\\.apple\\.CoreSimulator\\.SimRuntime\\.[A-Za-z0-9.-]*' | sort -u | wc -l | tr -d ' ')",
      "[ \"$EXPECTED\" -gt 0 ] || { echo 'images.plist names no simulator runtime' >&2; exit 1; }",
      "sudo find /Library/Developer/CoreSimulator/Volumes -mindepth 1 -maxdepth 1 -type d -empty -delete 2>/dev/null || true",
      "sudo mv $PLIST /var/tmp/images.plist.cryptex",
      "PERS=/Library/Developer/CoreSimulator/Cryptex/Personalization; sudo mkdir -p /var/tmp/sim-personalization; sudo find $PERS -maxdepth 1 -name '*.manifest' -exec mv {} /var/tmp/sim-personalization/ \\; 2>/dev/null || true",
      "TRIES=$((EXPECTED * 45 / 2)); [ \"$TRIES\" -ge 150 ] || TRIES=150",
      "DMG=0; READY=0; for i in $(seq 1 $TRIES); do READY=$(xcrun simctl list runtimes -j 2>/dev/null | /opt/homebrew/bin/jq '[.runtimes[] | select(.isAvailable)] | length' 2>/dev/null || echo 0); DMG=$(sudo plutil -p $PLIST 2>/dev/null | grep -c mountAsDMG || true); [ \"$DMG\" -ge \"$EXPECTED\" ] && [ \"$READY\" -ge \"$EXPECTED\" ] && break; sleep 2; done",
      "if [ \"$READY\" -lt \"$EXPECTED\" ] && [ \"$DMG\" -gt 0 ]; then echo \"$DMG of $EXPECTED simulator runtimes re-registered as disk images, but only $READY available after $((TRIES * 2)) s. Not available:\" >&2; sudo plutil -p /var/tmp/images.plist.cryptex | grep -o 'com\\.apple\\.CoreSimulator\\.SimRuntime\\.[A-Za-z0-9.-]*' | sort -u > /var/tmp/sim-runtimes-expected; (xcrun simctl list runtimes -j 2>/dev/null | /opt/homebrew/bin/jq -r '.runtimes[] | select(.isAvailable) | .identifier' || true) | sort -u > /var/tmp/sim-runtimes-ready; comm -23 /var/tmp/sim-runtimes-expected /var/tmp/sim-runtimes-ready >&2 || true; echo 'Restoring the cryptex registration would ship runtimes that simdiskimaged remounts during jobs, so the build fails instead. See AGENTS.md.' >&2; exit 1; fi",
      "if [ \"$DMG\" -eq 0 ]; then echo \"WARNING: no simulator runtime re-registered as a disk image, $READY of $EXPECTED available; keeping the cryptex registration\" >&2; sudo plutil -p $PLIST 2>/dev/null | grep -iE 'SimRuntime|mount' >&2 || true; sudo killall simdiskimaged 2>/dev/null || true; sudo mv /var/tmp/images.plist.cryptex $PLIST; sudo mkdir -p $PERS; sudo find /var/tmp/sim-personalization -name '*.manifest' -exec mv {} $PERS/ \\; 2>/dev/null || true; touch /var/tmp/tuist-sim-runtimes-cryptex; exit 0; fi",
      "if [ \"$DMG\" -lt \"$EXPECTED\" ] || sudo plutil -p $PLIST | grep personalizeAndMountAsCryptex >/dev/null; then echo \"WARNING: $DMG of $EXPECTED simulator runtimes re-registered as disk images; keeping them and the rest as cryptexes\" >&2; sudo plutil -p $PLIST | grep -iE 'SimRuntime\\.|cryptex|mountAsDMG' >&2 || true; echo \"$DMG\" > /var/tmp/tuist-sim-runtimes-dmg; fi",
      "sudo rm -rf /var/tmp/images.plist.cryptex /var/tmp/sim-personalization",
      "xcrun simctl runtime list"
    ]
  }

  provisioner "shell" {
    expect_disconnect = true
    skip_clean        = true
    inline = [
      "sysctl -n kern.boottime > /var/tmp/tuist-boottime-before-reboot",
      "(sleep 2; sudo shutdown -r now) >/dev/null 2>&1 &"
    ]
  }

  provisioner "shell" {
    pause_before = "45s"
    inline = [
      "set -euo pipefail",
      "[ \"$(sysctl -n kern.boottime)\" != \"$(cat /var/tmp/tuist-boottime-before-reboot)\" ] || { echo 'connected before the reboot; raise pause_before' >&2; exit 1; }",
      "rm -f /var/tmp/tuist-boottime-before-reboot",
      "sudo /opt/tuist/tcc-approvals.sh wait",
      "sudo -u runner /opt/tuist/tcc-approvals.sh check",
      "sudo /opt/tuist/tcc-approvals.sh screen-capture-check",
      "if [ -e /var/tmp/tuist-sim-runtimes-cryptex ]; then rm -f /var/tmp/tuist-sim-runtimes-cryptex; elif [ -e /var/tmp/tuist-sim-runtimes-dmg ]; then KEPT=$(cat /var/tmp/tuist-sim-runtimes-dmg); rm -f /var/tmp/tuist-sim-runtimes-dmg; NOW=$(sudo plutil -p /Library/Developer/CoreSimulator/Images/images.plist 2>/dev/null | grep -c mountAsDMG || true); [ \"$NOW\" -ge \"$KEPT\" ] || { echo \"$NOW simulator runtimes are disk images after the reboot, $KEPT before\" >&2; exit 1; }; elif sudo plutil -p /Library/Developer/CoreSimulator/Images/images.plist 2>/dev/null | grep personalizeAndMountAsCryptex >/dev/null; then echo 'a simulator runtime is registered as a cryptex again after the reboot' >&2; exit 1; fi"
    ]
  }

  # Let runner's first-login Shortcuts index (BackgroundShortcutRunner, App
  # Intents' ToolKit database) finish here, so a job VM does not rebuild it.
  # Left to each VM, it keeps three to four vCPUs busy for about 90 s after
  # boot, which cut an 8 vCPU guest's 1 GB GitHub download from ~510 to
  # 400-450 MB/s when a job started on a fresh VM. Only macOS 27 guests do
  # this: macOS 26 ones (bundle-26, bundle-27, bundle-pre in release 0.87.1)
  # boot without the burst and keep a 10 MB index, so waiting there only
  # costs build time, up to the full 10 minutes when the runner never starts.
  provisioner "shell" {
    inline = [
      "set -euo pipefail",
      "if [ \"$(sw_vers -productVersion | cut -d. -f1)\" -lt 27 ]; then echo \"Shortcuts index: skipped on macOS $(sw_vers -productVersion)\"; exit 0; fi",
      "busy() { ps -A -o %cpu=,comm= | awk 'tolower($2) ~ /backgroundshortcutrunner/ {t += $1} END {exit !(t >= 10)}'; }",
      "ran=0; idle=0; for i in $(seq 1 120); do if busy; then ran=1; idle=0; else idle=$((idle + 1)); fi; [ $ran = 1 ] && [ $idle -ge 6 ] && break; sleep 5; done",
      "if [ $ran = 1 ]; then echo \"Shortcuts index settled after $((i * 5)) s\"; else echo 'WARNING: BackgroundShortcutRunner did not run within 10 minutes of login'; fi"
    ]
  }

  # Re-home the warmed simulators. Layer 1 warmed them as admin, so their
  # LaunchServices database and SpringBoard preferences name app containers
  # under /Users/admin/Library/Developer/CoreSimulator, which the move above
  # left dangling. A boot keeps the stale database, and every clone
  # xcodebuild makes for parallel testing copies the dead paths. Since
  # bundle-26 shipped warmed devices, about 1 job
  # in 8 parallel-testing on one had its "Clone 2" test runner launch refused by
  # SBMainWorkspace, which no job on the cold image saw (2026-12-16). Deleting
  # the database and booting each device once as runner, in runner's desktop
  # session, rebuilds both with runner's paths. That alone did not stop the
  # refusals: a clone copies the rebuilt database too, which names the source
  # device's own containers, so every clone's SpringBoard worked in the source
  # device's folders at once (2 of 15 Zocdoc shards on 9b108f99). Deleting
  # the database stops that but costs every boot of the warmed device about
  # 10 s of rebuilding. So the step ends by moving each device's database to
  # <device>/lsd-store and leaving a relative link in its place, which
  # resolves only from the device's own folder: the device boots on its
  # warmed database, and a clone, which lands in another device set, finds a
  # dangling link and rebuilds its own, as a never-booted device does. In a
  # sandbox on 9b108f99, 4-worker runs on the warmed iPhone 17 Pro Max were
  # refused in 7 of 36 runs as shipped and 0 of 39 with the link, and the
  # device booted in a median 5.3 s with the link, 4.5 s as shipped and
  # 15.3 s without a database (2026-12-17). Sandboxes drop the database per
  # clone for the same reason (Tuist.Sandboxes.Devices). Packer's shell
  # runs as admin, which cannot list runner's home, so every path test and the
  # device loop go through sudo; without it the step found no devices and
  # skipped itself (release 0.91.1). The boot and the settle wait are bounded
  # by wall-clock time: on a macOS 27 guest each settle round took 25 to 66 s,
  # so a 60-round cap held the build for over an hour (release 0.91.2 attempt).
  # The shutdown is bounded too, at 120 s: on macOS 27 one busy device took
  # 2 h 9 min to shut down. macOS 27 guests skip the step for now; the clone
  # failure was only seen on bundle-26, and their devices stay busy long after
  # boot.
  provisioner "shell" {
    inline = [
      "set -euo pipefail",
      "if [ \"$(sw_vers -productVersion | cut -d. -f1)\" -ge 27 ]; then echo \"re-home: skipped on macOS $(sw_vers -productVersion)\"; exit 0; fi",
      "DEVICES=/Users/runner/Library/Developer/CoreSimulator/Devices",
      "sudo test -d $DEVICES || { echo 'no runner device set; nothing to re-home'; exit 0; }",
      "uid=$(id -u runner); sim() { sudo launchctl asuser $uid sudo -u runner -H xcrun simctl \"$@\"; }",
      "simcpu() { ps -A -o %cpu=,comm= | awk '/CoreSimulator/ {s+=$1} END {printf \"%d\", s}'; }",
      "stale() { sudo grep -rlas /Users/admin/Library/Developer/CoreSimulator \"$1/data/var/db/lsd\" \"$1/data/Library/Preferences/com.apple.springboard.plist\" 2>/dev/null || true; }",
      "rehomed=0; for device in $(sudo find $DEVICES -mindepth 1 -maxdepth 1 -type d); do sudo test -d \"$device/data\" || continue; [ \"$(sudo du -sk \"$device/data\" | cut -f1)\" -gt 512000 ] || continue; [ -n \"$(stale \"$device\")\" ] || continue; udid=$(basename \"$device\"); sudo rm -rf \"$device/data/var/db/lsd\"; t0=$(date +%s); sim bootstatus $udid -b >/dev/null & boot=$!; while kill -0 $boot 2>/dev/null && [ $(($(date +%s) - t0)) -lt 300 ]; do sleep 2; done; if kill -0 $boot 2>/dev/null; then kill $boot; sim shutdown $udid || true; echo \"re-home: $udid did not finish booting within 300 s\" >&2; exit 1; fi; wait $boot; t1=$(date +%s); quiet=0; while [ $quiet -lt 3 ] && [ $(($(date +%s) - t1)) -lt 180 ]; do sleep 5; if [ \"$(simcpu)\" -lt 60 ]; then quiet=$((quiet + 1)); else quiet=0; fi; done; [ $quiet -ge 3 ] || echo \"re-home: $udid still busy after 180 s; shutting it down anyway\"; t2=$(date +%s); sim shutdown $udid & down=$!; while kill -0 $down 2>/dev/null && [ $(($(date +%s) - t2)) -lt 120 ]; do sleep 2; done; if kill -0 $down 2>/dev/null; then kill $down; echo \"re-home: $udid did not shut down within 120 s\" >&2; exit 1; fi; wait $down || true; left=$(stale \"$device\"); [ -z \"$left\" ] || { echo \"re-home: $udid still names admin's device set in: $left\" >&2; exit 1; }; echo \"re-home: $udid booted as runner in $((t1 - t0)) s, settled in $((t2 - t1)) s, shut down in $(($(date +%s) - t2)) s\"; rehomed=$((rehomed + 1)); done",
      "for device in $(sudo find $DEVICES -mindepth 1 -maxdepth 1 -type d); do sudo test -d \"$device/data/var/db/lsd\" || continue; left=$(stale \"$device\"); [ -z \"$left\" ] || { echo \"re-home: $(basename \"$device\") still names admin's device set in: $left\" >&2; exit 1; }; udid=$(basename \"$device\"); for db in $(sudo find \"$device/data/var/db/lsd\" -maxdepth 1 -type f -name 'com.apple.LaunchServices-*.csstore'); do name=$(basename \"$db\"); sudo mkdir -p \"$device/lsd-store\"; sudo mv \"$db\" \"$device/lsd-store/$name\"; sudo ln -s \"../../../../../$udid/lsd-store/$name\" \"$db\"; sudo chown -h runner:staff \"$device/lsd-store\" \"$db\"; sudo test -f \"$db\" || { echo \"re-home: $udid cannot reach $name through its link\" >&2; exit 1; }; echo \"re-home: $udid keeps $name out of xcodebuild's clones\"; done; done",
      "echo \"re-home: $rehomed warmed devices re-homed\"",
      "sim shutdown all 2>/dev/null || true"
    ]
  }

  # Prepare the iPhones cloud simulators are cloned from, in runner's desktop
  # session. Only macOS 27 guests host cloud simulators. See "Prepared
  # simulators" in AGENTS.md.
  provisioner "file" {
    source      = "${path.root}/prepare-simulators.sh"
    destination = "/tmp/prepare-simulators.sh"
  }

  provisioner "shell" {
    inline = [
      "set -euo pipefail",
      "if [ \"$(sw_vers -productVersion | cut -d. -f1)\" -lt 27 ]; then echo \"prepare-simulators: skipped on macOS $(sw_vers -productVersion)\"; else sudo launchctl asuser $(id -u runner) sudo -u runner -H /bin/bash /tmp/prepare-simulators.sh; fi",
      "rm -f /tmp/prepare-simulators.sh"
    ]
  }

  provisioner "file" {
    source      = "${path.root}/setup-assistant_test.sh"
    destination = "/tmp/setup-assistant_test.sh"
  }

  # Gate publication on the actual desktop after reboot, not just preferences.
  # Retain the screen on the builder before Packer deletes a failed guest.
  provisioner "shell-local" {
    environment_vars = ["TUIST_GUEST_VM=${var.output_image}", "TUIST_DESKTOP_SCREENSHOT=${path.root}/build/desktop-after-reboot.png"]
    inline = [
      <<-SCRIPT
      python3 - <<'PY'
      import base64, os, pathlib, subprocess
      command = ['tart', 'exec', os.environ['TUIST_GUEST_VM']]
      screenshot = pathlib.Path(os.environ['TUIST_DESKTOP_SCREENSHOT'])
      screenshot.unlink(missing_ok=True)
      try:
          subprocess.run(command + ['sudo', '-n', 'bash', '/tmp/setup-assistant_test.sh'], check=True, timeout=210)
      finally:
          try:
              result = subprocess.run(command + ['/bin/sh', '-c', 'shot=$(mktemp /tmp/guest-screen.XXXXXX); trap \'rm -f "$shot"\' EXIT; /usr/sbin/screencapture -x -t png "$shot" && /usr/bin/base64 -i "$shot"'], capture_output=True, check=True, timeout=30)
              screenshot.parent.mkdir(parents=True, exist_ok=True)
              screenshot.write_bytes(base64.b64decode(result.stdout))
              print(f'Desktop screenshot: {screenshot}', flush=True)
          except (subprocess.CalledProcessError, subprocess.TimeoutExpired) as error:
              print(f'Desktop screenshot failed: {error}; stderr={error.stderr!r}', flush=True)
          subprocess.run(command + ['sudo', '-n', 'rm', '-f', '/tmp/setup-assistant_test.sh'], check=True, timeout=10)
      PY
      SCRIPT
    ]
  }

  provisioner "file" {
    source      = "${path.root}/launchd.plist"
    destination = "/tmp/dev.tuist.runner.plist"
  }

  # Install as a LaunchAgent under runner's home so it loads
  # inside runner's user session (auto-login above guarantees the
  # session exists at boot). User-owned (runner:staff, 0644) per
  # Apple's LaunchAgent ownership rules.
  #
  # Same root-create + chown pattern as the actions-runner block:
  # `/Users/runner/Library` is part of the placeholder home and
  # rejects writes from the runner UID even after `chown -R`.
  provisioner "shell" {
    inline = [
      "set -euo pipefail",
      "sudo mkdir -p /Users/runner/Library/LaunchAgents",
      "sudo chown runner:staff /Users/runner/Library /Users/runner/Library/LaunchAgents",
      "sudo install -m 0644 -o runner -g staff /tmp/dev.tuist.runner.plist /Users/runner/Library/LaunchAgents/dev.tuist.runner.plist",
      "rm -f /tmp/dev.tuist.runner.plist",
      "sudo mkdir -p /var/log/tuist-runner",
      "sudo chown runner:staff /var/log/tuist-runner"
    ]
  }

  # The Tuist CLI, installed with mise (which verifies the release's
  # checksum) into a scratch data directory and moved to
  # /opt/tuist/cli/<version>. It stays out of runner's mise data directory
  # because workflows mount cache volumes over ~/.local/share/mise, and
  # tuist/cache-volume requires an absent or empty directory there (see the
  # cleanup provisioner at the end). /opt/tuist/cli/bin/tuist (tuist-cli.sh)
  # runs the version a repository pins through mise, installing it on first
  # use, and this one otherwise. That directory is not on a CI job's PATH, so
  # workflows still install the Tuist they pin; sandbox commands put it after
  # PATH (server/lib/tuist/sandboxes/commands.ex).
  provisioner "file" {
    source      = "${path.root}/tuist-cli.sh"
    destination = "/tmp/tuist-cli.sh"
  }

  provisioner "shell" {
    inline = [
      "set -euo pipefail",
      "sudo rm -rf /tmp/tuist-cli-mise",
      "sudo -u runner -H /bin/zsh -lc 'MISE_DATA_DIR=/tmp/tuist-cli-mise MISE_CACHE_DIR=/tmp/tuist-cli-mise/cache mise install tuist@${var.tuist_version}'",
      "echo 'admin' | sudo -S mkdir -p /opt/tuist/cli/bin",
      "sudo rm -rf /opt/tuist/cli/${var.tuist_version}",
      "sudo mv /tmp/tuist-cli-mise/installs/tuist/${var.tuist_version} /opt/tuist/cli/${var.tuist_version}",
      "sudo rm -rf /tmp/tuist-cli-mise",
      "sudo chown -R root:wheel /opt/tuist/cli/${var.tuist_version}",
      "sudo ln -sfn ${var.tuist_version} /opt/tuist/cli/current",
      "sudo install -m 0755 -o root -g wheel /tmp/tuist-cli.sh /opt/tuist/cli/bin/tuist",
      "rm -f /tmp/tuist-cli.sh",
      "[ \"$(sudo -u runner -H /bin/sh -c 'cd /tmp && PATH=$HOME/.local/share/mise/shims:$PATH:/opt/tuist/cli/bin tuist version' | tail -1)\" = '${var.tuist_version}' ] || { echo 'sanity check: the preinstalled Tuist does not run without a pin' >&2; exit 1; }"
    ]
  }

  # Each Xcode's simulator runtimes, for a profile that lists them, checked
  # against the runtimes the image registers now that re-registration and the
  # final reboot are done. See "Simulator runtimes per Xcode" in AGENTS.md.
  provisioner "file" {
    source      = "${path.root}/simulator-runtimes"
    destination = "/tmp"
  }

  provisioner "shell" {
    inline = [
      "set -euo pipefail",
      "LIST=/tmp/simulator-runtimes/${var.profile}.txt",
      "if [ -n '${var.profile}' ] && [ -f \"$LIST\" ]; then sudo install -m 0644 -o root -g wheel \"$LIST\" /opt/tuist/simulator-runtimes.txt; /opt/tuist/select-xcode.sh check-runtimes; echo \"Claims keep only the job Xcode's simulator runtimes:\"; grep -v '^#' /opt/tuist/simulator-runtimes.txt; fi",
      "rm -rf /tmp/simulator-runtimes"
    ]
  }

  # The guide for coding agents, generated from what the image now holds, and
  # the instruction files in runner's home that point Claude Code, Codex, Amp
  # and AGENTS.md readers at it. /Users/runner/work is a volume mounted at boot,
  # so nothing can be left there for them.
  provisioner "file" {
    source      = "${path.root}/agent-guide.sh"
    destination = "/tmp/agent-guide.sh"
  }

  provisioner "shell" {
    inline = [
      "set -euo pipefail",
      "sudo install -m 0755 -o root -g wheel /tmp/agent-guide.sh /opt/tuist/agent-guide.sh",
      "rm -f /tmp/agent-guide.sh",
      # The simulators Layer 1 warmed (moved into runner's home above), which the
      # guide marks and the release publishes (download below).
      "sudo -u runner -H /bin/zsh -lc '/opt/tuist/agent-guide.sh prebooted' > /tmp/prebooted-simulators.json",
      "sudo install -m 0644 -o root -g wheel /tmp/prebooted-simulators.json /opt/tuist/prebooted-simulators.json",
      "rm -f /tmp/prebooted-simulators.json",
      "echo \"Pre-booted simulators: $(cat /opt/tuist/prebooted-simulators.json)\"",
      "sudo -u runner -H /bin/zsh -lc '/opt/tuist/agent-guide.sh write /tmp/agent-guide.md'",
      "sudo install -m 0644 -o root -g wheel /tmp/agent-guide.md /opt/tuist/agent-guide.md",
      # runner wrote it, and /tmp is sticky, so admin cannot remove it unprivileged.
      "sudo rm -f /tmp/agent-guide.md",
      "sudo -u runner -H /opt/tuist/agent-guide.sh link /Users/runner",
      "grep -q '^- Xcode ' /opt/tuist/agent-guide.md || { echo 'agent guide lists no Xcode' >&2; exit 1; }",
      "grep -q 'Tuist ${var.tuist_version} is installed' /opt/tuist/agent-guide.md || { echo 'agent guide names the wrong Tuist' >&2; exit 1; }",
      "cat /opt/tuist/agent-guide.md"
    ]
  }

  # The pre-booted simulators, for runner-image-release.yml to record in the
  # release's build-manifest.json, from which the docs list them.
  provisioner "file" {
    direction   = "download"
    source      = "/opt/tuist/prebooted-simulators.json"
    destination = var.prebooted_simulators_path
  }

  # Sanity check: tools customers expect on a GitHub-parity macOS
  # runner have to be reachable from the agent's runtime
  # environment. The agent wraps its entrypoint in `zsh -lc`, so
  # the ~/.zprofile copied into the runner's home above is sourced
  # (Homebrew shellenv, rbenv init, PATH additions for the
  # macos-tahoe-xcode base's pre-installed tools) — which is why
  # these run with `-H` and not against `admin`'s copy of the same
  # file. A future base-image bump that moves Homebrew's prefix
  # or drops a formula would silently make tools unreachable from
  # step shells; resolve each tool against the same login-shell
  # environment so image-build CI fails loudly instead of customer
  # workflows. xcresulttool isn't on PATH; xcrun resolves it, so the
  # explicit `xcrun xcresulttool version` below doubles as proof
  # that the base's Xcode install + `xcode-select -s` propagated.
  # `xcrun metal --version` proves the base's Metal Toolchain is
  # visible to `runner` and not only to the user that installed it.
  #
  # Tuist isn't in the list: it is preinstalled for sandboxes outside a
  # CI job's PATH (see the provisioner above), and workflows install the
  # version they pin.
  provisioner "shell" {
    inline = [
      "set -euo pipefail",
      "sudo -u runner -H /bin/zsh -lc 'for tool in brew mise gh git-lfs jq yq swiftlint swiftformat xcbeautify fastlane pod carthage xcodes xcrun; do command -v \"$tool\" >/dev/null 2>&1 || { echo \"sanity check: $tool not reachable in runner login shell — base image regression\" >&2; exit 1; }; done'",
      "[ \"$(sudo -u runner -H /bin/zsh -lc 'go env GOVERSION')\" = 'go${var.go_version}' ] || { echo 'sanity check: the go on runner PATH is not the pinned Go' >&2; exit 1; }",
      "sudo -u runner -H /bin/zsh -lc 'for j in \"$JAVA_HOME/bin/java\" java; do $j -version 2>&1 | grep -q \"version .21\\\\.\" || exit 1; done' || { echo 'sanity check: JAVA_HOME or java on runner PATH is not JDK 21' >&2; exit 1; }",
      "sudo -u runner -H /bin/zsh -lc '/usr/bin/xcrun xcresulttool version'",
      "sudo -u runner -H /bin/zsh -lc '/usr/bin/xcrun metal --version'"
    ]
  }

  # Sanity check: `brew` being on PATH says nothing about whether a
  # workflow step can install with it. The check above passed for
  # months while every `brew install` on this image failed on prefix
  # ownership, so assert the operation rather than the binary.
  # `hello` is Homebrew's own smoke-test formula: no dependencies,
  # installs in seconds, and uninstalling leaves the image clean.
  #
  # HOMEBREW_NO_AUTO_UPDATE keeps the check off the network's
  # critical path — it would otherwise re-fetch every tap and make
  # image builds fail on transient GitHub blips. The chown is
  # recursive, so tap writability moves with the prefix; what's
  # actually at risk of regressing, and what this exercises, is
  # writing into Cellar and the lock/var dirs. `brew` also writes
  # its download and bootsnap caches under `$HOME`, which is the
  # other half of why these run with `-H`.
  provisioner "shell" {
    inline = [
      "set -euo pipefail",
      "sudo -u runner -H /bin/zsh -lc 'HOMEBREW_NO_AUTO_UPDATE=1 brew install hello' || { echo 'sanity check: unprivileged brew install failed for the runner user — Homebrew prefix ownership regression' >&2; exit 1; }",
      "sudo -u runner -H /bin/zsh -lc 'HOMEBREW_NO_AUTO_UPDATE=1 brew uninstall hello'"
    ]
  }

  # Git LFS filters, configured for every repository `runner` touches, as
  # GitHub-hosted macOS images do. The base installs git-lfs but never runs
  # `git lfs install`, so a step that clones or checks out without its own
  # `git lfs install --local` left pointer files in the tree. Written twice:
  # - to runner's ~/.gitconfig, which every git reads, including Apple's
  #   (/usr/bin/git, which Xcode and SwiftPM run). Apple's keeps its system
  #   file inside the selected Xcode bundle, which `select-xcode.sh` can
  #   switch at claim time, so `--system` cannot reach it.
  # - with `--system`, for the git on runner's PATH (Homebrew's), so it still
  #   applies when a step replaces HOME or sets GIT_CONFIG_GLOBAL. `sudo`
  #   resets PATH, so runner's is passed through; otherwise `git` would be
  #   Apple's.
  #
  # The check asserts the behaviour, not the config: as `runner`, both the
  # PATH git and Apple's must store a file matched by an LFS attribute as an
  # LFS pointer, and the PATH git must also do so from its system file alone.
  provisioner "shell" {
    inline = [
      "set -euo pipefail",
      "sudo -u runner -H /bin/zsh -lc 'git lfs install --skip-repo'",
      "sudo -u runner -H /bin/zsh -lc 'sudo env PATH=\"$PATH\" git lfs install --system --skip-repo'",
      "sudo -u runner -H /bin/zsh -lc 'set -e; tmp=$(mktemp -d); trap \"rm -rf $tmp\" EXIT; for g in git /usr/bin/git; do rm -rf $tmp/r; $g init -q $tmp/r; echo \"*.bin filter=lfs diff=lfs merge=lfs -text\" > $tmp/r/.gitattributes; echo lfs-sanity > $tmp/r/a.bin; $g -C $tmp/r add .gitattributes a.bin; $g -C $tmp/r cat-file -p :a.bin | grep -q \"^version https://git-lfs.github.com/spec/v1\" || { echo \"sanity check: $g did not store an LFS pointer for runner; global Git LFS filters are missing\" >&2; exit 1; }; done'",
      "sudo -u runner -H /bin/zsh -lc 'set -e; export GIT_CONFIG_GLOBAL=/dev/null; tmp=$(mktemp -d); trap \"rm -rf $tmp\" EXIT; git init -q $tmp/r; echo \"*.bin filter=lfs diff=lfs merge=lfs -text\" > $tmp/r/.gitattributes; echo lfs-sanity > $tmp/r/a.bin; git -C $tmp/r add .gitattributes a.bin; git -C $tmp/r cat-file -p :a.bin | grep -q \"^version https://git-lfs.github.com/spec/v1\" || { echo \"sanity check: git on runner PATH did not store an LFS pointer without ~/.gitconfig; system Git LFS filters are missing\" >&2; exit 1; }'"
    ]
  }

  # Trust every repository regardless of its owner, as GitHub-hosted macOS
  # images do (`git config --global --add safe.directory "*"`). Without it a
  # checkout another user wrote, such as one made under `sudo`, is refused as
  # "dubious ownership" by every git command `runner` runs in it. Written to
  # runner's ~/.gitconfig so Apple's git reads it too (see the Git LFS
  # provisioner above for why its system file is out of reach).
  #
  # The check asserts the behaviour: as `runner`, both the PATH git and
  # Apple's must accept a repository owned by root. The repository goes under
  # /private/tmp, not root's TMPDIR: that is a root-only /var/folders
  # directory `runner` cannot enter, whatever the repository's own mode.
  provisioner "shell" {
    inline = [
      "set -euo pipefail",
      "sudo -u runner -H /bin/zsh -lc 'git config --global --add safe.directory \"*\"'",
      "sudo -u runner -H /bin/zsh -lc 'set -e; tmp=$(sudo mktemp -d /private/tmp/safe-dir.XXXXXX); trap \"sudo rm -rf $tmp\" EXIT; sudo chmod 755 $tmp; sudo /usr/bin/git init -q $tmp/r; for g in git /usr/bin/git; do $g -C $tmp/r rev-parse --git-dir >/dev/null || { echo \"sanity check: $g refused a root-owned repository for runner; safe.directory is not set\" >&2; exit 1; }; done'"
    ]
  }

  # GitHub's SSH host keys in the system known_hosts, as GitHub-hosted macOS
  # images ship them. Without them an SSH fetch from github.com stops at the
  # "continue connecting (yes/no)?" prompt, and the Buildkite agent runs steps
  # under a PTY, so the prompt waits until the job times out. A customer job
  # whose `url.git@github.com:.insteadOf https://github.com/` sent its SwiftPM
  # and script fetches over SSH hung silently for 60 minutes (2026-12-02).
  # With the keys the same fetch fails at once with `Permission denied
  # (publickey)` when the job has no key. The keys come from GitHub's meta API
  # over TLS, so a rebuild follows a rotation; /etc/ssh/ssh_known_hosts is read
  # whatever HOME a step sets.
  #
  # The check asserts the behaviour: as `runner`, with no key, ssh in batch
  # mode (which refuses an unknown host key instead of prompting) must get as
  # far as GitHub refusing the key.
  provisioner "shell" {
    inline = [
      "set -euo pipefail",
      "keys=$(curl -fsSL --retry 3 https://api.github.com/meta | /opt/homebrew/bin/jq -r '.ssh_keys[] | \"github.com \" + .')",
      "printf '%s\\n' \"$keys\" | grep -q '^github.com ssh-ed25519 ' || { echo 'GitHub meta API returned no ed25519 SSH host key' >&2; exit 1; }",
      "printf '%s\\n' \"$keys\" | sudo tee -a /etc/ssh/ssh_known_hosts >/dev/null",
      "sudo chmod 644 /etc/ssh/ssh_known_hosts",
      "sudo -u runner -H /bin/zsh -lc 'out=$(ssh -o BatchMode=yes -o ConnectTimeout=20 -T git@github.com </dev/null 2>&1 || true); case \"$out\" in *\"Permission denied (publickey)\"*|*\"successfully authenticated\"*) ;; *) echo \"sanity check: ssh to github.com did not pass host key verification for runner: $out\" >&2; exit 1;; esac'"
    ]
  }

  # Workflows mount tuist/cache-volume over ~/.local/share/mise, which requires
  # the path to be absent or an empty directory. Build steps that run mise as
  # runner (the Tuist wrapper's pin check, for one) leave its bookkeeping
  # there, so remove the directory and assert it is gone.
  provisioner "shell" {
    inline = [
      "set -euo pipefail",
      "sudo rm -rf /Users/runner/.local/share/mise",
      "[ ! -e /Users/runner/.local/share/mise ] || { echo 'sanity check: runner mise data directory must be absent for cache volumes' >&2; exit 1; }"
    ]
  }

  # Disk budget. Every job VM is a fresh clone of this image, so the
  # space free here is the space a job starts with. Tuist commits to at
  # least 45 GiB of it, and the build fails below 100 GiB so every job
  # keeps that much room to write before the disk fills (a single job has
  # written 66 GiB). Avail, not Size - Used: the System, Preboot, VM and
  # Recovery volumes share the APFS container with the Data volume the
  # job writes to. Runs last, after everything above has written to the
  # disk.
  provisioner "shell" {
    inline = [
      "set -euo pipefail",
      "df -h -t apfs",
      "avail_kib=$(df -k /System/Volumes/Data | awk 'NR == 2 { print $4 }')",
      "avail_gib=$((avail_kib / 1048576))",
      "echo \"disk budget: $${avail_gib} GiB available to a job, floor 100 GiB\"",
      "[ \"$${avail_gib}\" -ge 100 ] || { echo \"disk budget: only $${avail_gib} GiB available, below the 100 GiB floor; shrink the image or raise disk_size_gb\" >&2; exit 1; }"
    ]
  }

  # RPC can fail while SSH still works. Capture the guest's state before
  # Packer deletes it, without depending on the RPC channel being diagnosed.
  error-cleanup-provisioner "shell" {
    inline = [
      "echo 'Guest RPC failure diagnostics'",
      "sysctl -n kern.boottime",
      "ps -axo pid,ppid,uid,comm | grep '[t]art-guest-agent' || true",
      "sudo launchctl print gui/$(id -u runner)/org.cirruslabs.tart-guest-agent 2>&1 | grep -E 'state =|program =|pid =|runs =|last exit|Could not find' || true",
      "sudo launchctl print system/dev.tuist.guest-rpc-agent 2>&1 | grep -E 'state =|program =|pid =|runs =|last exit|Could not find' || true",
      "sudo plutil -p /Library/LaunchAgents/org.cirruslabs.tart-guest-agent.plist || true",
      "sudo codesign --verify --verbose /opt/tuist/tart-guest-agent 2>&1 || true",
      "sudo tail -n 80 /tmp/tart-guest-agent.log /tmp/tart-guest-rpc-agent.log 2>&1 || true"
    ]
  }
}
