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

# p3 geometry from parts/layout.sh: it prints "slot start size type bootable" lines.
geom() { sh parts/layout.sh 2>/dev/null | awk '$1 == 3 { print $2, $3; exit }'; }
read -r P3_START P3_SIZE <<EOF
$(geom)
EOF
[ -n "${P3_START:-}" ] || { echo "cannot read slot 3 geometry from parts/layout.sh" >&2; exit 1; }

src=$IMAGE
[ -n "$TARGET" ] && src=$TARGET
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
dtc -I dtb -O dts -o "$work/boot.dts" "$mnt/uconsole-r01.dtb" 2>/dev/null
python3 - "$work/boot.dts" "$CMDLINE" > "$work/patched.dts" <<'PY'
import re, sys
src, cmdline = sys.argv[1], sys.argv[2]
text = open(src, encoding="utf-8").read()
escaped = cmdline.replace("\\", "\\\\").replace('"', '\\"')
start = re.search(r'^\s*chosen\s*\{', text, re.M)
if not start:
    sys.exit("the device tree has no /chosen node to carry /chosen/bootargs")
end = text.find("};", start.end())
if end < 0:
    sys.exit("the /chosen node is not terminated")
block = text[start.end():end]
if re.search(r'^\s*bootargs\s*=', block, re.M):
    block = re.sub(r'^(\s*)bootargs\s*=[^;]*;', lambda m: '%sbootargs = "%s";' % (m.group(1), escaped),
                   block, count=1, flags=re.M)
else:
    block = '\n\t\tbootargs = "%s";' % escaped + block
print(text[:start.end()] + block + text[end:], end="")
PY
dtc -I dts -O dtb -o "$work/uconsole-r01.dtb" "$work/patched.dts" 2>/dev/null

sudo install -m 0644 "$work/uconsole-r01.dtb" "$mnt/uconsole-r01.dtb"
sync
sudo umount "$mnt"
trap cleanup EXIT

# read the value back out of what is now on the medium
sudo mount -o ro "$loop" "$mnt"
back=$(dtc -I dtb -O dts -o - "$mnt/uconsole-r01.dtb" 2>/dev/null |
	sed -n 's/^[[:space:]]*bootargs = "\(.*\)";/\1/p' | head -1)
printf 'wrote : %s\n' "$CMDLINE"
printf 'read  : %s\n' "$back"
[ "$back" = "$CMDLINE" ] || { echo "read-back does not match" >&2; exit 1; }
echo "OK — command line patched on $src (p3 at sector $P3_START)"
