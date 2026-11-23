# Unit enablement, in one place — the image contract's §4 first-boot machine and decision D20
# ("4G stays default-off"). Sourced by scripts/make-image.sh (which creates the symlinks) and by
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
# absent. uconsole-firstboot.service has no target in DS3 §4 row 3; multi-user is the first point
# at which p2 is mountable and sshd is already up, which is all the row needs.
R01_UNITS_ENABLED='
uconsole-grow-rootfs.service:sysinit.target.wants
ssh-host-keys.service:multi-user.target.wants:sshd.service.requires
uconsole-firstboot.service:multi-user.target.wants
'

# Installed-and-off. Every 4G/GNSS/battery unit the lab disables (DS3 §4, the list in
# scripts/provision.sh), plus the target itself and the selftest (DS3 §5: "not enabled by default").
# The user turns 4G on with r01-4g-on; nothing in the image does.
R01_UNITS_NEVER_ENABLED='
uconsole-4g.target
uconsole-4g-power.service
uconsole-4g-data.service
clatd.service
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
