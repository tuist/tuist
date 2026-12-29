// Adapted from cirruslabs/macos-image-templates templates/vanilla-golden-gate.pkr.hcl
// at d6a3774b29 (MIT, see LICENSE). Changes: the IPSW is a variable the workflow
// downloads and checks, and the VM name is a variable.
packer {
  required_plugins {
    tart = {
      version = ">= 1.16.0"
      source  = "github.com/cirruslabs/tart"
    }
  }
}

variable "ipsw" {
  type        = string
  description = "Path or URL of the macOS 27 restore image."
}

variable "vm_name" {
  type = string
}

source "tart-cli" "tart" {
  from_ipsw    = var.ipsw
  vm_name      = var.vm_name
  cpu_count    = 4
  memory_gb    = 8
  disk_size_gb = 50
  disk_format  = "asif"
  ssh_password = "admin"
  ssh_username = "admin"
  ssh_timeout  = "180s"
  // Requires Tart 2.33.0+ and macOS 27+ on both the host and guest VM
  run_extra_args = [
    "--provisioning-opts=${join(",", [
      "fullName=Managed via Tart",
      "username=admin",
      "password=admin",
      "logsInAutomatically=true",
      "enablesRemoteLogin=true",
    ])}",
  ]
  boot_command = [
    # Wait for first-boot provisioning to finish automatic login
    "<wait120s>",
    # Enable Keyboard navigation
    # This is so that we can navigate the System Settings app using the keyboard
    # Open Terminal by path so first boot does not depend on Spotlight.
    "<wait10s><leftAltOn><leftShiftOn>g<leftShiftOff><leftAltOff><wait5s>/System/Applications/Utilities/Terminal.app<enter><wait5s><leftAltOn>o<leftAltOff>",
    "<wait10s><wait10s>defaults write NSGlobalDomain AppleKeyboardUIMode -int 3<enter>",
    # Disable Gatekeeper (1/2)
    "<wait10s>sudo spctl --global-disable<enter>",
    "<wait10s>admin<enter>",
    # Disable Gatekeeper (2/2)
    # Return to Terminal when System Settings quits, ready for the Sharing command.
    "<wait10s>open -W '/System/Applications/System Settings.app' && open /System/Applications/Utilities/Terminal.app<enter>",
    # Wait for System Settings to fully open before navigating with the keyboard
    "<wait120s>",
    "<wait10s><leftCtrlOn><f2><leftCtrlOff><right><right><right><down>Privacy & Security<enter>",
    "<wait10s><leftShiftOn><tab><tab><tab><tab><tab><tab><leftShiftOff>",
    "<wait10s><down><wait1s><down><wait1s><enter>",
    "<wait10s>admin<enter>",
    "<wait10s><leftShiftOn><tab><leftShiftOff><wait1s><spacebar>",
    # Quit System Settings
    "<wait10s><leftAltOn>q<leftAltOff>",
    # Sharing is no longer listed in the View menu on Golden Gate
    "<wait10s>open 'x-apple.systempreferences:com.apple.Sharing-Settings.extension'<enter>",
    # Enable Screen Sharing through the UI to grant the required TCC permissions
    "<wait10s><tab><tab><tab><tab><tab><tab><spacebar>",
    # Type in the password to allow enabling Screen Sharing
    "<wait10s>admin<enter>",
    # Quit System Settings
    "<wait10s><leftAltOn>q<leftAltOff>",
  ]

  // A (hopefully) temporary workaround for Virtualization.Framework's
  // installation process not fully finishing in a timely manner
  create_grace_time = "30s"

  // Keep the recovery partition, otherwise it's not possible to "softwareupdate"
  recovery_partition = "keep"
}

build {
  sources = ["source.tart-cli.tart"]

  provisioner "shell" {
    inline = [
      // Enable passwordless sudo
      "echo admin | sudo -S sh -c \"mkdir -p /etc/sudoers.d/; echo 'admin ALL=(ALL) NOPASSWD: ALL' | EDITOR=tee visudo /etc/sudoers.d/admin-nopasswd\"",
      // Use the same timezone as the previous Setup Assistant flow
      "sudo systemsetup -settimezone GMT 2>/dev/null",
      // Disable screensaver at login screen
      "sudo defaults write /Library/Preferences/com.apple.screensaver loginWindowIdleTime 0",
      // Disable screensaver for admin user
      "defaults -currentHost write com.apple.screensaver idleTime 0",
      // Prevent the VM from sleeping
      "sudo systemsetup -setsleep Off 2>/dev/null",
      // Launch Safari to populate the defaults
      "/Applications/Safari.app/Contents/MacOS/Safari &",
      "SAFARI_PID=$!",
      "disown",
      "sleep 30",
      "kill -9 $SAFARI_PID",
      // Enable Safari's remote automation
      "sudo safaridriver --enable",
      // Disable screen lock
      //
      // Note that this only works if the user is logged-in,
      // i.e. not on login screen.
      "sysadminctl -screenLock off -password admin",
    ]
  }

  provisioner "shell" {
    inline = [
      # Each check names itself on failure, so a mistyped boot_command step
      # shows up in the log instead of a bare exit status 1.
      # Ensure that Gatekeeper is disabled
      "spctl --status | grep -q 'assessments disabled' || { echo 'Gatekeeper is still enabled:'; spctl --status; exit 1; }",
      # Ensure that Screen Sharing was enabled
      "sudo launchctl print system/com.apple.screensharing > /dev/null || { echo 'Screen Sharing is not enabled'; exit 1; }",
      # Ensure that FileVault remains disabled by default
      "sudo fdesetup status | grep -q 'FileVault is Off' || { echo 'FileVault is not off:'; sudo fdesetup status; exit 1; }",
    ]
  }
}
