packer {
  required_plugins {
    tart = {
      version = ">= 1.16.0"
      source  = "github.com/cirruslabs/tart"
    }
  }
}

# Build the Tart VM image that hosts the Tuist xcresult processor on macOS.
#
# The image is the per-Pod artifact: every Pod the tart-cri runtime
# schedules onto the macOS fleet boots a copy of this image as a Tart
# VM. The VM runs the Tuist server release in xcresult-processor mode
# (TUIST_XCRESULT_PROCESSOR_MODE=1, TUIST_WEB=0) under launchd,
# draining the `:process_xcresult` Oban queue.
#
# Builds on top of `ghcr.io/tuist/macos-tahoe-xcode:<xcode-version-dashes>`
# (built by `infra/macos-xcode-image`). Xcode lives in the base —
# the NIF shells out to `/usr/bin/xcrun xcresulttool`, which only
# ships in full Xcode (not the Command Line Tools), so the base
# must carry the bundle. This build lays Tailscale, the boot scripts
# and the launchd unit on top. The server release is not part of the
# image: fetch-release.sh downloads the one the Pod pins at boot.
#
# Image layout:
#   /opt/tuist/release/          <- empty; fetch-release.sh installs the release here
#   /opt/tuist/inject-env.sh     <- reads kubelet env mount into /etc/tuist.env
#   /opt/tuist/fetch-release.sh  <- installs the pinned server release
#   /Library/LaunchDaemons/dev.tuist.xcresult-processor.plist
#   /Applications/Xcode_<version>.app <- inherited from the base
#
# Env injection: tart-kubelet stages the Pod's env vars under
# `--dir env:<host-path>:ro`, which the guest sees at
# `/Volumes/My Shared Files/env/tuist.env`. inject-env.sh runs at boot,
# materializes /etc/tuist.env, and launchd's plist sources it.

variable "base_image" {
  type        = string
  description = "Base Tart image, e.g. ghcr.io/tuist/macos-tahoe-xcode:26-5. The release workflow declares the Xcode version inline; the dispatch workflow and local mise task take it as input. Should be at least as new as the newest active runner-image profile (xcresulttool's JSON schema changes across Xcode majors)."
  default     = "ghcr.io/tuist/macos-tahoe-xcode:26-4-1"
}

variable "output_image" {
  type        = string
  description = "Output image name (e.g. tuist-xcresult-processor)."
  default     = "tuist-xcresult-processor"
}

# Tailscale releases the image carries, under /opt/tuist/tailscale/<version>/.
# The default is the daemon the image boots with; tailscale-up.sh switches a
# boot to the other one when the Pod sets TAILSCALE_VERSION
# (xcresultProcessor.tailscale.version). The default is the release the
# previous image got from Homebrew, so a rebuild alone moves no VM.
variable "tailscale_default_version" {
  type    = string
  default = "1.104.7"
}

variable "tailscale_next_version" {
  type    = string
  default = "1.106.4"
}

variable "cpu_count" {
  type    = number
  default = 4
}

variable "memory_gb" {
  type    = number
  default = 8
}

source "tart-cli" "xcresult_processor" {
  vm_base_name = var.base_image
  vm_name      = var.output_image
  cpu_count    = var.cpu_count
  memory_gb    = var.memory_gb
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
  ssh_timeout = "15m"
  headless    = true
}

build {
  sources = ["source.tart-cli.xcresult_processor"]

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

  # Native clients use deny settings. OTP ignores those settings; qualify the
  # xcresult release's effective root store independently before image rollout.
  provisioner "shell" {
    inline = [
      "set -euo pipefail",
      "security find-certificate -a -p /System/Library/Keychains/SystemRootCertificates.keychain > /tmp/tuist-system-roots.pem",
      "bash /tmp/tuist-pem-store.sh extract-blocked /tmp/tuist-system-roots.pem /tmp/tuist-blocked-cas",
      "openssl verify -CAfile /tmp/tuist-issuer-roots.pem /tmp/tuist-negative-intermediate.pem",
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
      "HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK=1 /opt/homebrew/bin/brew upgrade ca-certificates",
      "bash /tmp/tuist-pem-store.sh filter /opt/homebrew/etc/ca-certificates/cert.pem /tmp/tuist-homebrew-roots.pem",
      "sudo install -m 0644 /tmp/tuist-homebrew-roots.pem /opt/homebrew/etc/ca-certificates/cert.pem",
      "bash /tmp/tuist-pem-store.sh check /etc/ssl/cert.pem /opt/homebrew/etc/ca-certificates/cert.pem",
      "rm -f /tmp/tuist-negative-intermediate.pem /tmp/tuist-issuer-roots.pem /tmp/tuist-positive-root.pem /tmp/tuist-system-roots.pem /tmp/tuist-homebrew-roots.pem",
      "rm -rf /tmp/tuist-blocked-cas"
    ]
  }

  provisioner "shell" {
    inline = [
      "echo 'admin' | sudo -S mkdir -p /opt/tuist /etc/tuist",
      "echo 'admin' | sudo -S chown admin:staff /opt/tuist"
    ]
  }

  # Install tailscale + tailscaled inside the VM: the open-source variant
  # built from upstream Go source at pinned releases (no GUI app, no .pkg
  # postinstall scripts), the same headless-server shape the Mac mini host
  # bootstrap uses. It used to come from `brew install tailscale`, which
  # installs whatever release Homebrew has that day; `go install` at a tag
  # pins it, and the module checksum database verifies the source. Go is
  # removed again afterwards, along with the toolchain GOTOOLCHAIN fetches
  # for a release that needs a newer Go than Homebrew's.
  #
  # tart-cri's vmnet networking gives the VM NAT-style outbound only;
  # without tailscaled inside the VM there is no path from VM userspace
  # to a tailnet CGNAT address (the Mac mini host's tailscaled lives
  # outside the vmnet bridge). Putting tailscaled in the image makes
  # each VM a first-class tailnet member that can dial the Tailscale
  # operator-managed pooler proxy directly. Linux runner microVMs reach
  # in-cluster Services the same way modulo network: their Kata CNI
  # gives them an overlay identity, ours gives them a tailnet identity.
  #
  # `install-system-daemon` copies the default release's tailscaled to
  # /usr/local/bin and lays /Library/LaunchDaemons/com.tailscale.tailscaled.plist.
  # tailscale-up.sh (run from the xcresult-processor plist below) switches
  # it when the Pod asks for the other release, then authenticates against
  # the per-VM auth key the K8s Deployment injects via TAILSCALE_AUTH_KEY.
  provisioner "shell" {
    inline = [
      "set -euo pipefail",
      "/opt/homebrew/bin/brew install go",
      "for v in ${var.tailscale_default_version} ${var.tailscale_next_version}; do mkdir -p /opt/tuist/tailscale/$v; GOTOOLCHAIN=auto CGO_ENABLED=0 GOBIN=/opt/tuist/tailscale/$v /opt/homebrew/bin/go install -trimpath -ldflags \"-s -w -X tailscale.com/version.longStamp=$v -X tailscale.com/version.shortStamp=$v\" tailscale.com/cmd/tailscale@v$v tailscale.com/cmd/tailscaled@v$v; [ \"$(/opt/tuist/tailscale/$v/tailscale version | head -1)\" = \"$v\" ]; done",
      "echo '${var.tailscale_default_version}' > /opt/tuist/tailscale/default",
      "/opt/homebrew/bin/go clean -cache -modcache",
      "/opt/homebrew/bin/brew uninstall go",
      "echo 'admin' | sudo -S /opt/tuist/tailscale/${var.tailscale_default_version}/tailscaled install-system-daemon",
      "echo 'admin' | sudo -S ln -sf /opt/tuist/tailscale/${var.tailscale_default_version}/tailscale /usr/local/bin/tailscale",
      "/usr/local/bin/tailscale version"
    ]
  }

  # Sanity check: xcresulttool has to be reachable before the
  # processor ever calls it. The macos-tahoe-xcode base installs
  # Xcode + xcode-select's it; a regression there would silently
  # break ingestion at runtime. Fail loudly here so the image
  # build catches it.
  provisioner "shell" {
    inline = [
      "set -euo pipefail",
      "/usr/bin/xcrun xcresulttool version || (echo 'xcresulttool not reachable — macos-tahoe-xcode base image regression' >&2 && exit 1)"
    ]
  }

  # launchd sets the unit's WorkingDirectory before the boot chain runs, so
  # the directory fetch-release.sh fills has to exist in the image.
  provisioner "shell" {
    inline = [
      "mkdir -p /opt/tuist/release"
    ]
  }

  provisioner "file" {
    source      = "${path.root}/fetch-release.sh"
    destination = "/tmp/fetch-release.sh"
  }

  provisioner "shell" {
    inline = [
      "echo 'admin' | sudo -S install -m 0755 /tmp/fetch-release.sh /opt/tuist/fetch-release.sh",
      "rm -f /tmp/fetch-release.sh"
    ]
  }

  provisioner "file" {
    source      = "${path.root}/inject-env.sh"
    destination = "/tmp/inject-env.sh"
  }

  provisioner "shell" {
    inline = [
      "echo 'admin' | sudo -S install -m 0755 /tmp/inject-env.sh /opt/tuist/inject-env.sh",
      "rm -f /tmp/inject-env.sh"
    ]
  }

  provisioner "file" {
    source      = "${path.root}/tailscale-up.sh"
    destination = "/tmp/tailscale-up.sh"
  }

  provisioner "shell" {
    inline = [
      "echo 'admin' | sudo -S install -m 0755 /tmp/tailscale-up.sh /opt/tuist/tailscale-up.sh",
      "rm -f /tmp/tailscale-up.sh"
    ]
  }

  provisioner "file" {
    source      = "${path.root}/launchd.plist"
    destination = "/tmp/dev.tuist.xcresult-processor.plist"
  }

  provisioner "shell" {
    inline = [
      "echo 'admin' | sudo -S install -m 0644 /tmp/dev.tuist.xcresult-processor.plist /Library/LaunchDaemons/dev.tuist.xcresult-processor.plist",
      "rm -f /tmp/dev.tuist.xcresult-processor.plist",
      "echo 'admin' | sudo -S chown root:wheel /Library/LaunchDaemons/dev.tuist.xcresult-processor.plist",
      # Auto-load on boot. We don't `launchctl bootstrap` here — Tart snapshots
      # the disk and the daemon should only start fresh when a VM boots from
      # the image.
      "echo 'admin' | sudo -S mkdir -p /var/log/xcresult-processor",
      "echo 'admin' | sudo -S chown admin:staff /var/log/xcresult-processor"
    ]
  }

  # Turn off password logins to macOS sshd, which otherwise ships accepting
  # the base image's well-known admin/admin from the host's VM network, and
  # from the tailnet if tailscale-up.sh ever stops passing --ssh. Remote
  # Login stays on: nothing logs in through sshd (tart-kubelet uses the Tart
  # guest agent, admins use Tailscale SSH), and launchd spawns sshd per
  # connection, so Packer's open session survives this and the shutdown that
  # follows. sshd keeps the first value it reads for a keyword, so the file
  # sorts ahead of macOS's own 100-macos.conf. This must stay the last
  # provisioner: later ones would need a fresh password login.
  provisioner "shell" {
    inline = [
      "set -euo pipefail",
      "printf 'PasswordAuthentication no\\nKbdInteractiveAuthentication no\\n' > /tmp/000-tuist-no-password.conf",
      "echo 'admin' | sudo -S install -m 0644 -o root -g wheel /tmp/000-tuist-no-password.conf /etc/ssh/sshd_config.d/000-tuist-no-password.conf",
      "rm -f /tmp/000-tuist-no-password.conf",
      "effective=\"$(echo 'admin' | sudo -S /usr/sbin/sshd -T | grep -E '^(passwordauthentication|kbdinteractiveauthentication) ')\"",
      "echo \"$effective\"",
      "[ \"$(echo \"$effective\" | grep -c ' no$')\" = 2 ] || (echo 'sshd still accepts passwords' >&2 && exit 1)"
    ]
  }
}
