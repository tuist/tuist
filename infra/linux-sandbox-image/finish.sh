#!/bin/bash
# Runs as root in the provisioned guest once it boots the 6.8 kernel
# (build.sh): keeps only that kernel, so no update can make GRUB boot another,
# and leaves the disk ready to clone.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

for package in $(dpkg-query -W -f '${Package}\n' 'linux-image-[0-9]*' 'linux-modules-[0-9]*' 'linux-modules-extra-[0-9]*' 'linux-headers-[0-9]*' 2>/dev/null); do
	case "$package" in
	*-6.8.*) ;;
	*) apt-get purge -y "$package" ;;
	esac
done
apt-get autoremove -y
apt-get clean
rm -rf /var/lib/apt/lists/* /var/log/journal/* /tmp/*

# Each clone gets its own machine ID at first boot.
truncate -s 0 /etc/machine-id
rm -f /var/lib/dbus/machine-id
sync
