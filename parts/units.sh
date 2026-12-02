# Unit enablement, in one place — the image contract's first-boot machine, and 4G stays off by
# default. Sourced by scripts/make-image.sh (which creates the symlinks) and by
# scripts/verify-image.sh (which re-reads them out of the built file), so the documented state and
# the built state cannot drift apart in two files.
#
# shellcheck shell=sh
# shellcheck shell=bash
# These files are fragments: every value is read by the scripts that source them.
# shellcheck disable=SC2034

# <unit>:<wants/requires dir>[:<dir>...] — the units this repo installs and enables. Units that a
# base rootfs or the overlay enables by itself (sshd, iwd, systemd-networkd, systemd-timesyncd) are
# not listed: their enablement is that tree's, and verify-image.sh reports it as SKIP when it is
# absent. uconsole-firstboot.service has no target in the image contract; multi-user is the first
# point at which p2 is mountable and sshd is already up, which is all it needs.
# The USB gadget console (ttyGS0) is the recovery path when neither the network nor
# the display is up: measured 2026-11-23 on the first r01.2 card, which booted with a
# dead wlan0 and no way in, because the capture carried serial-getty@ttyS0 and
# getty@tty1 but not ttyGS0.  The image contract names tty1; this adds the gadget.  tty1's own
# login is enabled by nothing in /etc since 2026-12-02: the board's console generator wants getty@tty1
# or kmsconvt@tty1 at every boot, from console= in uconsole.txt on p2 (verify-image.sh row
# tty1-from-uconsole-txt).
# (Comments must stay outside the quoted list: the parser reads every non-empty line
# as `unit:dirs`, so a comment inside it becomes a unit named after each word.)
#
# getty@tty2 is a second text login beside tty1's (Ctrl+Alt+F2); the panel console is the kernel's.
R01_UNITS_ENABLED='
uconsole-grow-rootfs.service:sysinit.target.wants
uconsole-firstboot.service:multi-user.target.wants
serial-getty@ttyGS0.service:getty.target.wants
getty@tty2.service:getty.target.wants
'

# Installed-and-off. Every 4G/GNSS/battery unit the lab disables (the list in the lab's provisioning
# script), plus the target itself and the selftest (not enabled by default).
# The user turns 4G on with r01-4g-on; nothing in the image does.  clatd.service was here until the
# modem moved to RNDIS firmware: with 1e0e:9011 the module NATs and the host runs no CLAT, so the
# unit is no longer shipped rather than shipped-and-off.
R01_UNITS_NEVER_ENABLED='
uconsole-4g.target
uconsole-4g-power.service
uconsole-4g-assist.service
uconsole-4g-data.service
uconsole-link-dns.timer
uconsole-4g-gps.service
gpsd.service
uconsole-4g-watchdog.timer
uconsole-gnss-watch.service
uconsole-gnss-soak.service
uconsole-gnss-accept.timer
uconsole-battery-log.timer
uconsole-selftest.service
'

# The telnet remote shell: never enabled, whatever tree the build lays into p4. It is not one of the
# units above because this repo does not install it — the captured card rootfs does, and so would any
# base rootfs that came off a card provisioned before 2026-11-21. `busybox telnetd -F -p 2323 -l
# /bin/login` needs no credentials: reaching port 2323 was equivalent to root
# (removed from the device by hand). Matched as a family so a
# telnet.socket or a differently named telnet unit is covered too.
R01_UNITS_TELNET_GLOB='telnet*'

# Every enablement symlink in rootfs $1, one path per line: an enabled unit is a symlink inside a
# <target>.wants/.requires/.upholds directory. Read as the caller — the directories are
# world-readable, and make-image.sh removes root-owned paths itself.
units_enablement() { # <rootfs>
	local root=$1 dir link
	for dir in "$root/etc/systemd/system" "$root/usr/lib/systemd/system"; do
		for link in "$dir"/*.wants "$dir"/*.requires "$dir"/*.upholds; do
			[ -d "$link" ] || continue
			find "$link" -maxdepth 1 -type l -print
		done
	done
}

# The telnet ones of those. The build strips p4 with this and then asserts nothing is left; the
# verifier judges p4 with it, so the rule cannot be spelled two ways.
units_telnet_enablement() { # <rootfs>
	local link
	units_enablement "$1" | while read -r link; do
		case ${link##*/} in
			$R01_UNITS_TELNET_GLOB) printf '%s\n' "$link" ;;
		esac
	done
}
