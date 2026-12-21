#!/bin/bash
# Runs as root in the provisioned guest once it boots the 6.8 kernel
# (build.sh): keeps only that kernel, so no update can make GRUB boot another,
# and leaves the disk ready to clone.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

# One purge for every installed kernel package but the running kernel's:
# purging them one by one fails once an earlier purge took a dependent along.
running=$(uname -r)
running=${running%-generic}
purge=()
while read -r status package; do
	[ "$status" = installed ] || continue
	case "$package" in
	*"-$running"*) ;;
	*) purge+=("$package") ;;
	esac
done < <(dpkg-query -W -f '${db:Status-Status} ${Package}\n' 'linux-image-[0-9]*' 'linux-modules-[0-9]*' 'linux-modules-extra-[0-9]*' 'linux-main-modules-*' 'linux-headers-[0-9]*' 2>/dev/null || true)
[ ${#purge[@]} -eq 0 ] || apt-get purge -y "${purge[@]}"
apt-get autoremove -y
apt-get clean
rm -rf /var/lib/apt/lists/* /var/log/journal/* /tmp/*

# Each clone gets its own machine ID at first boot.
truncate -s 0 /etc/machine-id
rm -f /var/lib/dbus/machine-id
sync
