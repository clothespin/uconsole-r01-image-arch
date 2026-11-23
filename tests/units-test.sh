#!/usr/bin/env bash
# The telnet rule ("never enabled, whichever tree p4 came from", parts/units.sh) is what
# scripts/make-image.sh strips a base tree with and what scripts/verify-image.sh judges p4 with.
# This test fabricates a rootfs tree whose enablement directories hold the telnet unit, a
# telnet.socket and two ordinary units, and asserts the same functions both scripts call name the
# telnet family and only it. Without it, a lookup that silently matched nothing would strip nothing,
# report nothing and still print PASS — which is exactly how telnetd.service stayed enabled in the
# captured card rootfs (uconsole-r01-arch docs/07-traps.md #98).
#
#   tests/units-test.sh
set -uo pipefail

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=../parts/units.sh
. "$repo/parts/units.sh"

scratch=${UC_R01_SCRATCH:-$HOME/projects/.scratch/r4a}
mkdir -p "$scratch"
WORK=$(mktemp -d "$scratch/units-XXXX")
trap 'rm -rf "$WORK"' EXIT
root=$WORK/rootfs
mkdir -p "$root/etc/systemd/system/multi-user.target.wants" \
	"$root/etc/systemd/system/sysinit.target.wants" \
	"$root/usr/lib/systemd/system/noop.target.wants" \
	"$root/etc/systemd/system/uconsole-firstboot.service"
ln -s /etc/systemd/system/telnetd.service "$root/etc/systemd/system/multi-user.target.wants/telnetd.service"
ln -s /usr/lib/systemd/system/sshd.service "$root/etc/systemd/system/multi-user.target.wants/sshd.service"
ln -s /usr/lib/systemd/system/telnet.socket "$root/etc/systemd/system/sysinit.target.wants/telnet.socket"
ln -s /etc/systemd/system/uconsole-firstboot.service \
	"$root/etc/systemd/system/multi-user.target.wants/uconsole-firstboot.service"
# Not an enablement directory: a unit *file* named telnetd.service. It must not be reported as
# enabled — the rule is about symlinks in <target>.wants/.requires/.upholds, not about names.

got=$(units_telnet_enablement "$root" | sed "s|^$root||" | sort | tr '\n' ' ')
want='/etc/systemd/system/multi-user.target.wants/telnetd.service /etc/systemd/system/sysinit.target.wants/telnet.socket '
if [ "$got" = "$want" ]; then
	printf 'PASS %-24s units_telnet_enablement -> %s\n' telnet-family "'$got'"
else
	printf 'FAIL %-24s expected %s, found %s\n' telnet-family "'$want'" "'$got'"
	exit 1
fi

all=$(units_enablement "$root" | wc -l | tr -d ' ')
if [ "$all" = 4 ]; then
	printf 'PASS %-24s units_enablement -> %s enablement symlinks\n' enablement-count "$all"
else
	printf 'FAIL %-24s expected 4 enablement symlinks, found %s\n' enablement-count "$all"
	exit 1
fi

# The negative case that matters: a tree with no telnet enablement reports nothing, so a PASS in
# verify-image.sh means the lookup ran and found none rather than that it looked in the wrong place.
rm -f "$root/etc/systemd/system/multi-user.target.wants/telnetd.service" \
	"$root/etc/systemd/system/sysinit.target.wants/telnet.socket"
got=$(units_telnet_enablement "$root" | tr '\n' ' ')
if [ -z "$got" ]; then
	printf 'PASS %-24s a tree with no telnet enablement reports nothing\n' telnet-absent
else
	printf 'FAIL %-24s reported %s\n' telnet-absent "'$got'"
	exit 1
fi
