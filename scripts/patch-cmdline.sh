#!/usr/bin/env bash
# Patch ONLY the boot command line on a card (or image) in place.
#
#   scripts/patch-cmdline.sh --target /dev/sdb                       # uses parts/cmdline
#   scripts/patch-cmdline.sh --target /dev/sdb --cmdline "console=tty0 loglevel=7 …"
#   scripts/patch-cmdline.sh --image out/….img --cmdline "…"
#
# Why this exists: iterating on a boot parameter used to cost a 4 GiB image write.
# The command line lives in /chosen/bootargs of p3's uconsole-r01.dtb, so rewriting
# that one file is enough — a second of writing instead of eight minutes.
#
# It refuses to touch a card whose p3 has no uconsole-r01.dtb, and it reads the
# patched value back out of the result before reporting success.
set -euo pipefail
cd "$(dirname "$0")/.."

TARGET=""; IMAGE=""; CMDLINE=""
while [ $# -gt 0 ]; do
	case $1 in
	--target) TARGET=$2; shift 2 ;;
	--expect-serial) EXPECT_SERIAL=$2; shift 2 ;;
	--image) IMAGE=$2; shift 2 ;;
	--cmdline) CMDLINE=$2; shift 2 ;;
	-h|--help) sed -n '2,12p' "$0"; exit 0 ;;
	*) echo "unknown argument: $1" >&2; exit 2 ;;
	esac
done

[ -n "$CMDLINE" ] || CMDLINE=$(grep -v -e '^[[:space:]]*#' -e '^[[:space:]]*$' parts/cmdline)
[ -n "$CMDLINE" ] || { echo "no command line to write" >&2; exit 2; }
. "$(dirname "$0")/lib/target-identity.sh"
if [ -n "$TARGET" ] && [ -n "$IMAGE" ]; then echo "give --target or --image, not both" >&2; exit 2; fi
# A device name is not an identity (trap 128).  Writing to the wrong disk here means
# patching someone else's bootloader.
if [ -n "$TARGET" ]; then
	dev_identity "$TARGET"
	[ -n "${EXPECT_SERIAL:-}" ] || { echo "patch-cmdline: give --expect-serial <ID_SERIAL_SHORT> with --target" >&2; exit 1; }
	require_serial "$TARGET" "$EXPECT_SERIAL" || exit 1
fi
[ -n "$TARGET" ] || [ -n "$IMAGE" ] || { echo "need --target or --image" >&2; exit 2; }

src=$IMAGE
[ -n "$TARGET" ] && src=$TARGET

# p3 geometry from the partition table of the medium being patched, which must agree with the
# image contract in parts/layout.sh.  (This used to parse the output of `sh parts/layout.sh`,
# which only assigns variables and prints nothing, so the script could never run.)
. "$(dirname "$0")/../parts/layout.sh"
read -r P3_START P3_SIZE <<EOF
$(sudo sfdisk -d -- "$src" 2>/dev/null | awk '$1 ~ /[^0-9]3$/ && / : start=/ {
	s = $0; sub(/.*start= */, "", s); sub(/,.*/, "", s)
	z = $0; sub(/.*size= */, "", z); sub(/,.*/, "", z)
	print s, z; exit }')
EOF
[ -n "${P3_START:-}" ] || { echo "cannot read partition 3 from the table on $src" >&2; exit 1; }
if [ "$P3_START" != "$LAYOUT_P3_START" ] || [ "$P3_SIZE" != "$LAYOUT_P3_SECTORS" ]; then
	echo "p3 on $src is start=$P3_START size=$P3_SIZE, not the layout's start=$LAYOUT_P3_START size=$LAYOUT_P3_SECTORS" >&2
	exit 1
fi

loop=$(sudo losetup -f --show -o $((P3_START * 512)) --sizelimit $((P3_SIZE * 512)) "$src") || {
	echo "cannot attach $src at sector $P3_START" >&2; exit 1; }
mnt=$(mktemp -d)
cleanup() { sudo umount "$mnt" 2>/dev/null || true; sudo losetup -d "$loop" 2>/dev/null || true; rmdir "$mnt" 2>/dev/null || true; }
trap cleanup EXIT

sudo mount -o rw "$loop" "$mnt"
if [ ! -f "$mnt/uconsole-r01.dtb" ]; then
	echo "p3 has no uconsole-r01.dtb — this is not a uConsole R-01 boot partition" >&2
	exit 1
fi

work=$(mktemp -d)
trap 'cleanup; rm -rf "$work"' EXIT
# fdtput changes /chosen/bootargs and nothing else; a dtb -> dts -> dtb round trip through dtc
# is not guaranteed to reproduce the rest of the blob.
cp "$mnt/uconsole-r01.dtb" "$work/old.dtb"
cp "$work/old.dtb" "$work/uconsole-r01.dtb"
fdtput -t s "$work/uconsole-r01.dtb" /chosen bootargs "$CMDLINE"
diff <(dtc -I dtb -O dts -s "$work/old.dtb" 2>/dev/null) <(dtc -I dtb -O dts -s "$work/uconsole-r01.dtb" 2>/dev/null) |
	grep '^[<>]' | grep -qv 'bootargs = ' && { echo "fdtput changed more than /chosen/bootargs" >&2; exit 1; }

sudo install -m 0644 "$work/uconsole-r01.dtb" "$mnt/uconsole-r01.dtb"
sync
sudo umount "$mnt"
sudo losetup -d "$loop"
[ -b "$src" ] && sudo blockdev --flushbufs "$src"

# Read the dtb back from the medium, not from the page cache: re-attach with direct I/O.  A
# card in this reader has silently misplaced a written range before (2026-11-24).
loop=$(sudo losetup -f --show --direct-io=on -r -o $((P3_START * 512)) --sizelimit $((P3_SIZE * 512)) "$src")
sudo mount -o ro "$loop" "$mnt"
sudo cmp "$work/uconsole-r01.dtb" "$mnt/uconsole-r01.dtb" || { echo "the dtb on $src is not the one written" >&2; exit 1; }
back=$(fdtget -t s "$mnt/uconsole-r01.dtb" /chosen bootargs)
printf 'was   : %s\n' "$(fdtget -t s "$work/old.dtb" /chosen bootargs)"
printf 'wrote : %s\n' "$CMDLINE"
printf 'read  : %s\n' "$back"
[ "$back" = "$CMDLINE" ] || { echo "read-back does not match" >&2; exit 1; }
echo "OK — command line patched on $src (p3 at sector $P3_START)"
