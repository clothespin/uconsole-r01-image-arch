#!/usr/bin/env bash
# Extract the vendor boot region from a ClockworkPi uConsole R-01 stock image.
#
# Every image this project builds carries the vendor boot chain - Allwinner boot0 SPL, then an
# Allwinner boot-pkg holding an OpenSBI fork, a DTB and U-Boot - at device bytes 8192 .. 32 MiB.
# By default that region comes from the shipped copy, vendor/boot-region.bin.xz. This script is the
# alternative, in two situations:
#
#   a) you would rather not use our copy of the blob - extract the same bytes yourself from a
#      vendor image you obtained from ClockworkPi;
#   b) the shipped copy is ever removed (see TAKEDOWN.md) - this is then the only way to build an
#      image at all, so it has to keep working on its own.
#
# What the blob contains, region by region, and the licence facts recorded about it: NOTICE.md.
# The position the project takes: the region is shipped, and no licence over it is claimed.
#
#   scripts/extract_bootloader.sh uConsole_R01_v1.3b.img.xz ~/r01-bootloader.bin
#   scripts/make-image.sh --bootloader ~/r01-bootloader.bin [...]
#
# Accepts a .img or a .xz of one, and validates the vendor layout before writing anything, because
# a region-shaped file that is not the vendor boot chain flashes fine and does not boot.
set -euo pipefail

PROG=$(basename "$0")
REPO=$(cd "$(dirname "$0")/.." && pwd)
DEV_OFF=8192                 # device offset of the blob's byte 0 (boot0's first instruction)
BLOCK=8192
BOOT_LEN=33546240            # 32 MiB - 8192, the extent make-image.sh writes at 8192
IMG32=$((BLOCK * 4096))      # 32 MiB: enough to contain MBR + boot0 + boot-pkg table
REF_SHA=2eb83d92e9fe14654dca7ae0ac3dd1d90a90c0d391ccf60e5b1ef877a100f44e
REF_XZ_SHA=d88b75a9201fb2582d4b5b5a6e31522847f98e4b4ec32770444bce474e10d87a
SCRATCH=${SCRATCH:-$HOME/projects/.scratch/bootloader-extract}

die() { echo "$PROG: FATAL: $*" >&2; exit 1; }

usage() {
  cat <<EOF
usage: $PROG <vendor-image.img|.img.xz> <output-blob> [.xz]

Extracts device bytes $DEV_OFF..$((DEV_OFF + BOOT_LEN)) ($BOOT_LEN bytes = 32 MiB - 8192)
from a vendor ClockworkPi uConsole R-01 image, validates that it really is the vendor boot
chain, writes it to <output-blob>, prints its sha256 and the command that uses it.

If <output-blob> ends in .xz the result is written compressed (make-image.sh accepts both).

Scratch space defaults to $SCRATCH
(never /tmp: it has a per-uid quota that has killed long runs).
EOF
}

[ $# -ge 2 ] || { usage; exit 2; }
case "${1:-}" in -h|--help) usage; exit 0;; esac

IN=$1
OUT=$2

[ -f "$IN" ] || die "input $IN does not exist"
[ -r "$IN" ] || die "input $IN is not readable"
mkdir -p "$SCRATCH" || die "cannot create scratch directory $SCRATCH"

case "${IN,,}" in
  *.xz)          MODE=xz ;;
  *.img|*.bin)   MODE=raw ;;
  *.7z)          die "$IN is a .7z archive; unpack it first (7z x \"$IN\") and pass the .img" ;;
  *)             die "$IN: unknown extension - pass the vendor .img or an .xz of one" ;;
esac

TMP=$(mktemp -d "$SCRATCH/run.XXXXXX")
trap 'rm -rf "$TMP"' EXIT
RAW=$TMP/first32MiB.bin

echo "== 1. read the first 32 MiB of $IN =="
if [ "$MODE" = xz ]; then
  # dd stops at 32 MiB, so xz is killed by SIGPIPE (141) on any image larger than that - normal.
  set +o pipefail
  xz -dc -- "$IN" 2>"$TMP/xz.err" | dd bs=$BLOCK count=4096 status=none of="$RAW"
  xzrc=${PIPESTATUS[0]}
  set -o pipefail
  case "$xzrc" in
    0|141) ;;
    *) die "xz failed on $IN (exit $xzrc): $(tr '\n' ' ' <"$TMP/xz.err")" ;;
  esac
else
  dd if="$IN" bs=$BLOCK count=4096 status=none of="$RAW"
fi

GOT=$(stat -c %s "$RAW")
[ "$GOT" -eq "$IMG32" ] || die "$IN is not a vendor uConsole image: it ends after $GOT bytes, but the boot region alone ends at $IMG32 bytes (32 MiB).
  A vendor uConsole R-01 image is ~7.1 GiB (uConsole_R01_v1.3b.img: 7660896256 bytes)."

echo "== 2. validate the vendor layout =="
# All checks are structural and run before anything is written to $OUT. python3 because the
# fields are little-endian at fixed offsets; every offset is a device offset.
python3 - "$RAW" "$DEV_OFF" <<'PYEOF' || exit 1
import struct, sys

raw = open(sys.argv[1], 'rb').read()
dev_off = int(sys.argv[2])
problems, notes = [], []

def u32(off):
    return struct.unpack('<I', raw[off:off + 4])[0]

# --- MBR: the boot region lives below every partition, so a vendor image has a real DOS table.
if raw[0x1fe:0x200] != b'\x55\xaa':
    problems.append("no MBR signature 0x55aa at device 0x1fe - not a partitioned disk image")
parts = []
for i in range(4):
    e = raw[446 + i * 16:446 + (i + 1) * 16]
    start, count = struct.unpack('<II', e[8:16])
    if count:
        parts.append(f"p{i + 1} type=0x{e[4]:02x} start={start} sectors={count}")
notes.append("partitions: " + (", ".join(parts) if parts else "none"))
if not parts:
    problems.append("the MBR has no partition entries - not a vendor image")

# --- boot0 (eGON.BT0) must start exactly at device 0x2000, i.e. byte 0 of the extracted region.
egon = dev_off
if raw[egon + 4:egon + 12] != b'eGON.BT0':
    problems.append(f"no eGON.BT0 magic at device 0x{egon + 4:x} - the Allwinner boot0 SPL is not there")
else:
    dlen = u32(egon + 0x10)
    jump = u32(egon)
    notes.append(f"boot0: eGON.BT0 at device 0x{egon + 4:x}, jump=0x{jump:08x}, declared length=0x{dlen:x}")
    if dlen != 0xc000:
        problems.append(f"eGON declared length 0x{dlen:x}, expected 0xc000")

# --- Allwinner boot-pkg table at device 0x1004000 (stamp @+0x10, num_entries @+0x20,
#     total_len @+0x24, then 4 slots of 0x170: name @+0x00, rel @+0x40, size @+0x44).
T = 0x1004000
names = []
if len(raw) < T + 0x600:
    problems.append(f"image shorter than the boot-pkg table at device 0x{T:x}")
else:
    stamp, = struct.unpack('<Q', raw[T + 0x10:T + 0x18])
    nent, total = struct.unpack('<II', raw[T + 0x20:T + 0x28])
    slots = []
    for i in range(min(nent, 4)):
        base = T + 0x40 + i * 0x170
        name = raw[base:base + 16].split(b'\0')[0].decode('ascii', 'replace')
        rel, size = struct.unpack('<II', raw[base + 0x40:base + 0x48])
        load, = struct.unpack('<I', raw[base + 0x50:base + 0x54])
        names.append(name)
        slots.append(f"{name}@{T + rel:#x}+{size:#x} load={load:#x}")
        if rel == 0 or size == 0:
            problems.append(f"boot-pkg slot {i} ({name or 'empty'}) has no payload")
        elif T + rel + size > 0x2000000:
            problems.append(f"boot-pkg slot {i} ({name}) runs past 32 MiB: rel={rel:#x} size={size:#x}")
    notes.append(f"boot-pkg: stamp={stamp:#018x} num_entries={nent} total_len={total:#x}")
    notes.append("boot-pkg slots: " + (", ".join(slots) if slots else "none"))
    if nent != 3:
        problems.append(f"boot-pkg num_entries={nent}, expected 3 (opensbi, dtb, u-boot)")
    if not (0 < total <= 0x2000000 - T):
        problems.append(f"boot-pkg total_len={total:#x} does not fit below 32 MiB")
    if sorted(names) != ['dtb', 'opensbi', 'u-boot']:
        problems.append(f"boot-pkg slot names {names} - expected opensbi, dtb, u-boot")

# --- Reported, not required: which builds are inside. A newer vendor image may differ.
for needle, label in ((b'OpenSBI %s', 'OpenSBI banner'),
                      (b'U-Boot 20', 'U-Boot banner'),
                      (b'Allwinner D1 NeZha', 'DTB model')):
    at = raw.find(needle, dev_off)
    notes.append(f"{label}: " + (f"found at device 0x{at:x}" if at >= 0 else "not found"))

for n in notes:
    print(f"   {n}")
if problems:  # only the failures: a rejected file's "notes" are noise
    print("\n   input does not look like a vendor uConsole R-01 image:", file=sys.stderr)
    for p in problems:
        print(f"     - {p}", file=sys.stderr)
    print("   (nothing was written)", file=sys.stderr)
    sys.exit(1)
print("   vendor layout: OK")
PYEOF

echo "== 3. write the boot region =="
BLOB=$TMP/blob.bin
dd if="$RAW" bs=$BLOCK skip=1 count=4095 status=none of="$BLOB"
BSIZE=$(stat -c %s "$BLOB")
[ "$BSIZE" -eq "$BOOT_LEN" ] || die "extracted $BSIZE bytes, expected $BOOT_LEN"

case "${OUT,,}" in
*.xz)
  xz -T0 -6 -c -- "$BLOB" >"$OUT" || die "cannot write $OUT"
  echo "   wrote $OUT ($(stat -c %s "$OUT") bytes, xz of $BOOT_LEN)"
  ;;
*)
  cp -- "$BLOB" "$OUT" || die "cannot write $OUT"
  echo "   wrote $OUT ($BSIZE bytes)"
  ;;
esac
SHA=$(sha256sum -- "$OUT" | cut -d' ' -f1)
BSHA=$(sha256sum -- "$BLOB" | cut -d' ' -f1)
echo "   sha256 $SHA"
if [ "$BSHA" = "$REF_SHA" ]; then
  echo "   region is byte-identical to the reference vendor image ($REF_XZ_SHA: vendor/boot-region.bin.xz)"
fi

echo "== 4. use it =="
cat <<EOF

Extracted boot region: $OUT
  covers device bytes $DEV_OFF..$((DEV_OFF + BOOT_LEN)) ($BOOT_LEN bytes)
  sha256 $SHA

Pass it to the image build:

  $REPO/scripts/make-image.sh --bootloader $OUT [...]

The repository already has a copy (vendor/boot-region.bin.xz); if this one is byte-identical to
it, it is the same material, not additional material of ours. Provenance and licence facts:
NOTICE.md.
EOF
