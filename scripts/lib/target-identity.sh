#!/usr/bin/env bash
# Identity of a block device, for scripts that are about to trust one.
#
#   . scripts/lib/target-identity.sh
#   dev_identity /dev/sdb
#   require_serial /dev/sdb <ID_SERIAL_SHORT> || exit 1
#
# Why this exists: on 2026-11-24 a card reader dropped off the bus and /dev/sdc became the
# operator's USB stick.  The labels on it ("R01_EFI R01_BOOT R01_ROOT") came from our own
# previous write, so they proved the device was ours when it was not.  ID_SERIAL_SHORT is
# the one attribute we did not write, so it is the one that can identify the device.

dev_identity() {
	local d=$1 model serial size
	model=$(lsblk -dno MODEL "$d" 2>/dev/null | sed 's/ *$//')
	serial=$(udevadm info --query=property --name "$d" 2>/dev/null | sed -n 's/^ID_SERIAL_SHORT=//p')
	size=$(lsblk -dno SIZE "$d" 2>/dev/null)
	printf 'device : %s\n  model  : %s\n  serial : %s\n  size   : %s\n' \
		"$d" "${model:-?}" "${serial:-none}" "${size:-?}"
}

dev_serial() {
	udevadm info --query=property --name "$1" 2>/dev/null | sed -n 's/^ID_SERIAL_SHORT=//p'
}

# require_serial DEV EXPECTED — true when DEV reports exactly EXPECTED.
require_serial() {
	local dev=$1 want=$2 got
	got=$(dev_serial "$dev")
	if [ -z "$got" ]; then
		printf 'target-identity: %s reports no ID_SERIAL_SHORT; refusing (a device with no\nserial cannot be told apart from another one)\n' "$dev" >&2
		return 1
	fi
	if [ "$got" != "$want" ]; then
		printf 'target-identity: %s reports serial %s but %s was expected — this is not the device\n' \
			"$dev" "$got" "$want" >&2
		printf '                 (lsblk: %s)\n' "$(lsblk -dno MODEL,SIZE "$dev" 2>/dev/null | sed 's/  */ /g')" >&2
		return 1
	fi
	return 0
}
