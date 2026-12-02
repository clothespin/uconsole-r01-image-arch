#!/bin/sh
# First boot: apply the two things a flasher can leave on p2, once, then mark the gate.
#
#   /p2/authorized_keys          installed as /root/.ssh/authorized_keys (0600) and deleted from p2
#   /p2/uconsole.txt             hostname=<name>, timezone=<Area/City>: its first-boot settings,
#                                read with the board's uconsole-txt (publish plan D43)
#   /p2/r01-firstboot.conf       HOSTNAME=<name>, TIMEZONE=<Area/City>: the older file, still read;
#                                where both set a value, uconsole.txt's counts
#
# The image ships no key and no credential of any one card: root and cpi have only the public
# default passwords, marked expired, which the first login replaces. A key on p2 is the only way in
# that works before anyone has typed a password, and it is the flasher's file, not the image's.
#
# Carried in shape from the lab's image-assembly script, simplified to what the image contract
# says. On the lab board, 2026-11-28, an image built here ran it: root's key came from p2 and the
# marker was left.
set -eu
marker=/root/.firstboot-done
[ -e "$marker" ] && exit 0

root=$(findmnt -no SOURCE /)
case "$root" in
	/dev/*p4|/dev/*4) ;;
	*) echo "uconsole-firstboot: root is $root, not a p4; not touching anything"; exit 1 ;;
esac
dev=$(lsblk -no PKNAME "$root" | head -1)
[ -n "$dev" ] || { echo "uconsole-firstboot: cannot resolve the disk of $root"; exit 1; }
case "$dev" in
	*[0-9]) p2=/dev/${dev}p2 ;;   # mmcblk0 -> mmcblk0p2
	*)      p2=/dev/${dev}2 ;;    # sda -> sda2
esac

mp=$(mktemp -d)
trap 'umount "$mp" 2>/dev/null || true; rmdir "$mp" 2>/dev/null || true' EXIT
# Read-write because the key file is deleted from p2 after it is installed: the same mount the
# recovery markers need. If p2 cannot be mounted the unit fails and is retried next boot —
# marking the gate anyway would silently throw the key away.
mount -t vfat -o rw "$p2" "$mp" || { echo "uconsole-firstboot: cannot mount $p2 read-write"; exit 1; }

if [ -f "$mp/authorized_keys" ]; then
	install -d -m 700 /root/.ssh
	install -m 600 "$mp/authorized_keys" /root/.ssh/authorized_keys
	rm -f "$mp/authorized_keys"
	echo "uconsole-firstboot: installed /root/.ssh/authorized_keys from p2"
fi

# Only two keys are read and both are validated before use: these files are writable by anyone
# holding a card reader, so they are parsed, never sourced.
# Both lookups succeed whatever they find (set -e): an unset value is an empty one.
get_old() {
	[ -f "$mp/r01-firstboot.conf" ] || return 0
	sed -n "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*//p" "$mp/r01-firstboot.conf" | head -1 | tr -d '"'
}
get() { # <uconsole.txt name> <r01-firstboot.conf name>
	v=""
	if [ -x "${UCONSOLE_TXT_BIN:-/usr/lib/uconsole-r01/uconsole-txt}" ]; then
		v=$(UCONSOLE_TXT=$mp/uconsole.txt "${UCONSOLE_TXT_BIN:-/usr/lib/uconsole-r01/uconsole-txt}" get "$1" 2>/dev/null || true)
	fi
	[ -n "$v" ] || v=$(get_old "$2")
	printf '%s' "$v"
}
if [ -f "$mp/uconsole.txt" ] || [ -f "$mp/r01-firstboot.conf" ]; then
	host=$(get hostname HOSTNAME)
	if [ -n "$host" ]; then
		if printf '%s' "$host" | grep -Eq '^[A-Za-z0-9][A-Za-z0-9-]{0,62}$'; then
			hostnamectl set-hostname "$host"
			echo "uconsole-firstboot: hostname $host"
		else
			echo "uconsole-firstboot: ignoring invalid host name '$host'" >&2
		fi
	fi
	tz=$(get timezone TIMEZONE)
	if [ -n "$tz" ]; then
		if [ -f "/usr/share/zoneinfo/$tz" ]; then
			timedatectl set-timezone "$tz"
			echo "uconsole-firstboot: timezone $tz"
		else
			echo "uconsole-firstboot: no such timezone '$tz'" >&2
		fi
	fi
fi

umount "$mp"
touch "$marker"
echo "uconsole-firstboot: done, $marker written"
