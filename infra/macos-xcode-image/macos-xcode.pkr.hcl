packer {
  required_plugins {
    tart = {
      version = ">= 1.16.0"
      source  = "github.com/cirruslabs/tart"
    }
  }
}

# Build the Tart VM image that bundles macOS + a single Xcode +
# the dev tools customer iOS/macOS workflows depend on. This is
# our in-house replacement for `ghcr.io/cirruslabs/macos-tahoe-xcode:N`
# — the goal is to be on a new Xcode the day Apple ships it
# instead of waiting for Cirrus's catalog to catch up.
#
# Model: one Xcode per image, profile-selectable downstream.
# Each image holds exactly one Xcode at `/Applications/Xcode_<version>.app`,
# the active developer dir for `xcrun`. When the customer-facing
# fleet eventually exposes a runner-profile picker (`runs-on:
# tuist-macos-xcode-26-5`, "Tahoe with Xcode 26.4.x", etc.), each
# profile maps onto a single image variant produced here. This
# mirrors Namespace's per-profile model; GitHub-hosted bakes ~6
# Xcodes into one giant image, which we explicitly didn't want
# because the customer's choice happens at job-routing time, not
# at xcode-select time.
#
# Tag derivation: dot-separated `xcode_version` with dashes.
#   - 26.5          → :26-5      (no patch released yet)
#   - 26.4.1        → :26-4-1
#   - 26.0.1        → :26-0-1
#   - 27.0-beta-6   → :27-0-beta-6
# When the version carries a patch component, we also lay down
# `/Applications/Xcode_<major>.<minor>.app` as a symlink to the
# real patch bundle so repos pinning the major-minor form in
# `.xcode-version` resolve to the patched Xcode. Versions with
# only two components don't get an extra alias (the path is
# already in major-minor form).
#
# Prereleases arrive here as the slug `mise run xcode-mirror:upload`
# derived from Apple's version string ("27.0 Beta 6" → 27.0-beta-6),
# never with the spaces intact. The bundle path, the push tag, the
# RunnerPool name and its k8s labels are all built out of this value
# and none of them can hold a space. The major-minor alias applies
# to them the same way, so a beta image answers `.xcode-version`
# pins of `27.0` as well as carrying the exact
# `/Applications/Xcode_27.0-beta-6.app` that names which beta it is.
#
# `xcodes install <version> --path <xip>` never resolves the version
# against Apple's catalog. With a local .xip it goes straight to
# unxip, so the slug not being a version string xcodes recognises
# costs nothing. The steps below then rename the result by the slug
# regardless of what xcodes called it.
#
# This image is the *base layer*. Two downstream images inherit
# from it and add the Tuist-specific runtime:
#   - `ghcr.io/tuist/tuist-runner` (infra/runner-image) — adds the
#     GitHub Actions runner agent + dispatch loop.
#   - `ghcr.io/tuist/tuist-xcresult-processor` (infra/xcresult-processor-image)
#     — adds the Erlang release that drains `:process_xcresult`.
#
# Splitting the slow Xcode install (~30 min) out of the per-release
# image builds means a `feat(runner-image): ...` commit doesn't pay
# the Xcode-install tax on every CI rebuild; it just re-clones
# this image and lays the runner agent on top in ~2 min.
#
# Inputs come from the image-build workflow on the bare-metal Mac
# mini. The workflow pulls Xcode_<version>.xip from our in-house
# mirror at `ghcr.io/tuist/xcode-xips:<version>`, populated by
# `mise run xcode-mirror:upload <version>` on a maintainer's Mac
# (`infra/macos-xcode-image/AGENTS.md` for the runbook). Nothing
# in this template talks to developer.apple.com.

variable "base_image" {
  type        = string
  description = "Base Tart image. Defaults to Cirrus's vanilla macOS+brew base; we layer Xcode + dev tools on top."
  default     = "ghcr.io/cirruslabs/macos-tahoe-base:latest"
}

variable "sip_enabled" {
  type        = bool
  default     = false
  description = "The base kept SIP on (shared simulator tier): fail unless the guest still reports it on."
}

variable "output_image" {
  type        = string
  description = "Output image name. The push tag uses xcode_version with dots → dashes (e.g. `:26-4-1`)."
  default     = "macos-tahoe-xcode"
}

variable "xcode_xip_dir" {
  type        = string
  description = "Host directory holding one <slug>.xip per entry of xcode_versions, pulled from the mirror by the workflow."
}

variable "xcode_versions" {
  type        = string
  description = "Space-separated Xcode version slugs to install, in order (e.g. \"26.4.1\", or \"26.1.1 26.3 26.5 26.6\" for a bundle). Each drives the bundle path /Applications/Xcode_<version>.app and the major-minor alias (only when the slug isn't already in major-minor form). The last one is the xcode-select default."
}

variable "bundle" {
  type        = bool
  default     = false
  description = "Add these Xcodes to an image that already holds Xcode (a bundle, see macos-xcode-image.yml). Skips the developer tools and certificates the base image already installed."
}

variable "cpu_count" {
  type    = number
  default = 4
}

variable "memory_gb" {
  type    = number
  default = 8
}

variable "warm_simulators" {
  type        = bool
  default     = false
  description = "Boot the newest runtime's iPhones and the most-used iOS simulators once and shut them down (warm-simulators.sh). macos-xcode-image.yml sets it, with 8 vCPU, on every bundle run unless warm_simulators is turned off."
}

variable "warm_simulator_devices" {
  type        = string
  default     = ""
  description = "Simulators to warm instead of warm-simulators.sh's default set: `<runtime>|<device name>` entries separated by `;` or newlines, the runtime being its id or the end of it (`iOS-26-5`). Empty uses the default."
}

variable "warm_simulator_usage" {
  type        = string
  default     = ""
  description = "With an empty warm_simulator_devices: the simulators CI used on this bundle, most-used first, in the same format (the server's tuist-runner-warm-simulators ConfigMap). warm-simulators.sh warms them, then its default set, up to warm_simulator_limit, skipping devices the image lacks."
}

variable "warm_simulator_limit" {
  type        = number
  default     = 0
  description = "How many devices warm_simulator_usage and the default set may warm, about 2 GB of the runner's disk budget each. 0 warms all."
}

# macos-tahoe-base ships with a 50 GB disk. Full Xcode is ~40 GB,
# the brew dev-tool layer adds another ~5 GB, and `xcodebuild
# -downloadAllPlatforms` pulls ~15 GB of simulator runtimes.
# 140 GB matches what Cirrus provisions for their equivalent image
# and leaves headroom for the downstream runner-image /
# xcresult-processor builds + customer DerivedData when the image
# is in service.
variable "disk_size_gb" {
  type    = number
  default = 140
}

source "tart-cli" "macos_xcode" {
  vm_base_name = var.base_image
  vm_name      = var.output_image
  cpu_count    = var.cpu_count
  memory_gb    = var.memory_gb
  disk_size_gb = var.disk_size_gb
  ssh_username = "admin"
  ssh_password = "admin"
  ssh_timeout  = "120s"
  headless     = true
}

build {
  sources = ["source.tart-cli.macos_xcode"]

  # Install xcodes + aria2 (xcodes' parallel-download backend;
  # signature verification on local .xips also imports aria2).
  # macos-tahoe-base wires brew's shellenv into ~/.zprofile, so
  # `source` here is what makes `brew` reachable on the next line.
  provisioner "shell" {
    inline = [
      "set -euo pipefail",
      "source ~/.zprofile",
      "brew install xcodes aria2"
    ]
  }

  # Stage the .xips inside the VM, one <slug>.xip per Xcode. SSH
  # transfer of a ~10 GB blob over Tart's loopback runs in a few
  # minutes on the bare-metal builder. Each is removed once its Xcode
  # is installed (`--empty-trash` below).
  provisioner "shell" {
    inline = ["mkdir -p /Users/admin/Downloads/xips"]
  }

  provisioner "file" {
    source      = "${var.xcode_xip_dir}/"
    destination = "/Users/admin/Downloads/xips"
  }

  # Install Xcode from the staged .xip. `--experimental-unxip`
  # swaps the single-threaded `xip` extractor for a parallel one —
  # the slow phase of any Xcode install. `--select` switches the
  # active developer dir so /usr/bin/xcrun resolves against the
  # new bundle. `--empty-trash` reclaims the .xip from the trash
  # bin (xcodes moves the source .xip there on success, which
  # without this flag blows past the disk budget on a re-run).
  #
  # `xcodebuild -runFirstLaunch` accepts the bundled platform SDK
  # licenses and installs simulator runtime stubs.
  # `-downloadAllPlatforms` pulls iOS / tvOS / watchOS / visionOS
  # simulator runtimes at image build so the first job on a fresh
  # VM doesn't pay the runtime download cost. Matches what
  # GitHub-hosted's macos-26 image ships. It is retried: Apple's simulator
  # catalog fails transiently ("general networking error"), and a bundle
  # build runs it once per Xcode it adds.
  # `-downloadComponent MetalToolchain` then installs the optional
  # Metal compiler toolchain required by Xcode 26 and newer. It runs
  # without sudo: on Xcode 26.1 a toolchain installed as root is not
  # visible to other users, so `xcrun metal` fails for them. The
  # toolchain build is passed explicitly: without it `xcodebuild`
  # asks Apple for a toolchain under the Xcode's own build, and Apple
  # publishes some under a different one (Xcode 26.4.1 is 17E202, its
  # toolchain 17E188). Apple's downloadable index maps one to the
  # other; the last match is the one Xcode itself picks when there
  # are several.
  #
  # `echo 'admin' | sudo -S` on the first sudo call primes the
  # admin sudo timestamp cache; subsequent bare `sudo` calls in
  # the same SSH session ride that cache. Packer shell provisioners
  # are non-interactive — without this, the first `sudo xcodes
  # install` would hang on a password prompt.
  #
  # The Xcodes install one after the other: each `--select`s itself,
  # so the last one in xcode_versions is the image's default.
  provisioner "shell" {
    inline = [
      "set -euo pipefail",
      "source ~/.zprofile",
      "echo 'admin' | sudo -S true",
      "for XCODE_VERSION in ${var.xcode_versions}; do",
      "echo \"Installing Xcode $XCODE_VERSION\"",
      "sudo xcodes install \"$XCODE_VERSION\" --experimental-unxip --path \"/Users/admin/Downloads/xips/$XCODE_VERSION.xip\" --select --empty-trash",
      "INSTALLED_PATH=$(xcodes select -p)",
      "CONTENTS_DIR=$(dirname \"$INSTALLED_PATH\")",
      "APP_DIR=$(dirname \"$CONTENTS_DIR\")",
      "sudo mv \"$APP_DIR\" \"/Applications/Xcode_$XCODE_VERSION.app\"",
      "sudo xcode-select -s \"/Applications/Xcode_$XCODE_VERSION.app\"",
      "sudo xcodebuild -license accept",
      "sudo xcodebuild -runFirstLaunch",
      "for attempt in 1 2 3 4 5; do sudo xcodebuild -downloadAllPlatforms && break; [ $attempt -lt 5 ] || exit 1; echo \"downloadAllPlatforms failed (attempt $attempt), retrying\" >&2; sleep 60; done",
      "XCODE_BUILD=$(xcodebuild -version | awk '/^Build version/ {print $3}')",
      "INDEX=$(mktemp)",
      "curl -fsSL https://devimages-cdn.apple.com/downloads/xcode/simulators/index2.dvtdownloadableindex -o \"$INDEX\"",
      "METAL_BUILD=''",
      "for i in $(seq 0 $(($(plutil -extract xcodeToOtherDownloadablesMappings raw -o - \"$INDEX\") - 1))); do if [ \"$(plutil -extract xcodeToOtherDownloadablesMappings.$i.assetType raw -o - \"$INDEX\")\" = metalToolchain ] && [ \"$(plutil -extract xcodeToOtherDownloadablesMappings.$i.xcodeBuildUpdate raw -o - \"$INDEX\")\" = \"$XCODE_BUILD\" ]; then METAL_BUILD=$(plutil -extract xcodeToOtherDownloadablesMappings.$i.assetBuildUpdate raw -o - \"$INDEX\"); fi; done",
      "rm -f \"$INDEX\"",
      "[ -n \"$METAL_BUILD\" ] || { echo \"Apple's downloadable index maps no Metal Toolchain to Xcode build $XCODE_BUILD\" >&2; exit 1; }",
      "xcodebuild -downloadComponent MetalToolchain -buildVersion \"$METAL_BUILD\"",
      "/usr/bin/xcrun xcresulttool version || (echo 'xcresulttool not reachable after install' >&2 && exit 1)",
      "done"
    ]
  }

  # Major-minor alias for repos pinning either `.xcode-version=
  # 26.4` or `.xcode-version=26.4.1` — both resolve to the same
  # bundle. Skipped when xcode_version is already in major-minor
  # form (e.g. "26.5"), where the alias path equals the real path.
  # Prereleases get one too: `27.0-beta-6` lays down
  # `/Applications/Xcode_27.0.app`, which is the marketing version
  # Apple itself gives the beta and what `xcodebuild -version`
  # reports from inside it.
  provisioner "shell" {
    inline = [
      "set -euo pipefail",
      "for XCODE_VERSION in ${var.xcode_versions}; do",
      "MAJOR_MINOR=$(echo \"$XCODE_VERSION\" | grep -oE '^[0-9]+\\.[0-9]+')",
      "if [ \"$XCODE_VERSION\" != \"$MAJOR_MINOR\" ]; then echo 'admin' | sudo -S ln -sfn \"/Applications/Xcode_$XCODE_VERSION.app\" \"/Applications/Xcode_$MAJOR_MINOR.app\"; fi",
      "ls -lhd \"/Applications/Xcode_$XCODE_VERSION\"*.app \"/Applications/Xcode_$MAJOR_MINOR\"*.app 2>/dev/null || true",
      "done"
    ]
  }

  # Developer tooling customer workflows expect on a GitHub-Actions-
  # parity macOS image. macos-tahoe-base ships brew + mise + gh +
  # git-lfs + jq + yq + node + yarn + rbenv + awscli; the install
  # list below covers the gap to GH-hosted / Cirrus xcode's tooling
  # layer.
  #
  # fastlane + cocoapods come from brew rather than gem (the Cirrus
  # xcode template uses rbenv + gem install pinned to Ruby 3.3.10
  # because fastlane breaks on 3.4+). Brew's formulae bundle their
  # own Ruby, sidestepping the version pin — simpler, and what
  # GitHub-hosted images now do too.
  #
  # We intentionally do *not* preinstall the Tuist CLI here.
  # Customer workflows install it themselves via mise / brew so
  # the version is theirs to pin; baking it in just creates a
  # stale default that drifts behind every Tuist release.
  provisioner "shell" {
    inline = [
      "set -euo pipefail",
      "source ~/.zprofile",
      "if ${var.bundle}; then echo 'Bundle: developer tools already installed'; exit 0; fi",
      "brew install libimobiledevice ideviceinstaller ios-deploy carthage",
      "brew install xcbeautify swiftformat swiftlint swiftgen licenseplist mint",
      "brew install fastlane cocoapods"
    ]
  }

  # Apple WWDR + Developer ID intermediate certificates. Customer
  # workflows that sign/verify with developer-account-issued certs
  # need these in the system trust store. Installed via the same
  # swift helper the GitHub-hosted macOS image uses so the trust
  # path matches.
  provisioner "shell" {
    inline = [
      "set -euo pipefail",
      "source ~/.zprofile",
      "if ${var.bundle}; then echo 'Bundle: certificates already installed'; exit 0; fi",
      "cd /tmp",
      "curl -fsSL -o AppleWWDRCAG3.cer https://www.apple.com/certificateauthority/AppleWWDRCAG3.cer",
      "curl -fsSL -o DeveloperIDG2CA.cer https://www.apple.com/certificateauthority/DeveloperIDG2CA.cer",
      "curl -fsSL -o add-certificate.swift https://raw.githubusercontent.com/actions/runner-images/fb3b6fd69957772c1596848e2daaec69eabca1bb/images/macos/provision/configuration/add-certificate.swift",
      "swiftc -suppress-warnings add-certificate.swift",
      "echo 'admin' | sudo -S ./add-certificate AppleWWDRCAG3.cer",
      "sudo ./add-certificate DeveloperIDG2CA.cer",
      "rm -f add-certificate add-certificate.swift AppleWWDRCAG3.cer DeveloperIDG2CA.cer"
    ]
  }

  # Sanity check: every tool a downstream image (runner-image,
  # xcresult-processor) or customer workflow expects has to be
  # reachable from admin's login shell. /Users/runner is a symlink
  # to /Users/admin in macos-tahoe-base, so the runner user the
  # runner-image build creates will see the same .zprofile and
  # resolve the same tools.
  provisioner "shell" {
    inline = [
      "set -euo pipefail",
      "/bin/zsh -lc 'for tool in brew mise gh git-lfs jq yq xcodes xcrun swiftlint swiftformat xcbeautify fastlane pod carthage mint idevice_id ideviceinstaller ios-deploy; do command -v \"$tool\" >/dev/null 2>&1 || { echo \"sanity check: $tool missing from PATH\" >&2; exit 1; }; done'",
      # xcresulttool lives inside the Xcode bundle and isn't on
      # $PATH directly — it's reached via `xcrun xcresulttool`.
      # The `command -v` loop above checks `xcrun`'s presence;
      # the line below proves `xcrun` can actually resolve
      # Xcode tools against the active developer dir.
      "/bin/zsh -lc '/usr/bin/xcrun xcresulttool version'",
      "/bin/zsh -lc '/usr/bin/xcrun metal --version'",
      "if ${var.sip_enabled}; then csrutil status | grep -q 'enabled' || { csrutil status >&2; exit 1; }; fi"
    ]
  }

  # Opt-in (warm_simulators): boot the iOS simulators customer jobs use most
  # once and shut them down, so a job's first boot of one is a warm boot: 12
  # to 22 s instead of 39 to 47 s to bootstatus on a 4 vCPU VM, and less CPU
  # in the minutes after.
  # Last, after every Xcode and its runtimes are in place; devices an earlier
  # build of the same bundle warmed are skipped. They live in admin's home;
  # infra/runner-image moves them into runner's. The set and the
  # measurements are in warm-simulators.sh and AGENTS.md.
  provisioner "file" {
    source      = "${path.root}/warm-simulators.sh"
    destination = "/var/tmp/warm-simulators.sh"
  }

  provisioner "shell" {
    environment_vars = [
      "WARM_DEVICES=${var.warm_simulator_devices}",
      "WARM_USAGE=${var.warm_simulator_usage}",
      "WARM_LIMIT=${var.warm_simulator_limit}"
    ]
    inline = [
      "set -euo pipefail",
      "if ! ${var.warm_simulators}; then echo 'Simulators: not warmed (warm_simulators is off)'; rm -f /var/tmp/warm-simulators.sh; exit 0; fi",
      "bash /var/tmp/warm-simulators.sh",
      "rm -f /var/tmp/warm-simulators.sh"
    ]
  }
}
