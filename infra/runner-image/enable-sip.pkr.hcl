// Turns SIP back on in a finished runner VM, for shared simulator VMs
// (runner-image.yml's `sip` input). Every layer builds with SIP off, as the
// release images do, because the runner layer writes SIP-protected state:
// the System keychain's deny trust settings and the system TCC.db grants.
// Modelled on infra/macos-golden-gate-base/disable-sip.pkr.hcl.
//
// The boot command types blind, and whether `csrutil enable` asks to confirm
// before it asks for an admin is not documented, so it runs twice: once
// without a confirmation and once with one. Whichever does not match fails
// authentication and changes nothing. runner-image.yml boots a clone
// afterwards and fails unless `csrutil status` reports enabled.
packer {
  required_plugins {
    tart = {
      version = ">= 1.12.0"
      source  = "github.com/cirruslabs/tart"
    }
  }
}

variable "vm_name" {
  type = string
}

// No cpu_count, memory_gb or disk_size_gb: they would rewrite the runner
// image's own configuration.
source "tart-cli" "tart" {
  vm_name      = "${var.vm_name}"
  recovery     = true
  communicator = "none"
  boot_command = [
    # Skip over "Macintosh" and select "Options" to boot into macOS Recovery
    "<wait60s><right><right><enter>",
    # Open Terminal
    "<wait10s><leftAltOn>T<leftAltOff>",
    # Without a confirmation prompt
    "<wait10s>csrutil enable<enter>",
    "<wait10s>admin<enter>",
    "<wait10s>admin<enter>",
    # With one
    "<wait10s>csrutil enable<enter>",
    "<wait10s>y<enter>",
    "<wait10s>admin<enter>",
    "<wait10s>admin<enter>",
    # Shutdown
    "<wait10s>halt<enter>"
  ]
}

build {
  sources = ["source.tart-cli.tart"]
}
