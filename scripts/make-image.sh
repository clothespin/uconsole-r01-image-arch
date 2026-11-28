#!/usr/bin/env bash
# make image — build uconsole-r01-arch-<kernelver>.img from three external inputs.
#
#   scripts/make-image.sh [options]
#   scripts/make-image.sh --check-inputs      # resolve and verify the inputs, build nothing
#   scripts/make-image.sh --testbed-base DIR  # TESTBED MODE: a local rootfs tree, never a release
#
# The image is (kernel package, E2) + (rootfs overlay, E3) + (vendor boot region, D15), laid out by
# parts/layout.sh and described by the image contract docs/design-image.md (DS3). Nothing is
# compiled here and no input is discovered: each one is declared by sha256 in parts/inputs.sh and a
# missing or substituted input is FATAL before a byte is written (exit 3), because the failure mode
# of a wrong input is an image that flashes and never boots.
#
# --testbed-base is the one path that is not a release: it lays a rootfs *tree* (the captured card
# rootfs in the lab tree) into p4 so the chain can be tried on the board before E3's base rootfs
# tarball exists. The artefact is named TESTBED-…, carries /TESTBED-IMAGE, and prints a banner — a
# testbed image is never a release and must never be published (README, "Testbed mode").
#
# Steps (DS3 §8): inputs -> boot.scr -> dtb -> partition table + boot region -> filesystems ->
# p3 (boot.scr, kernel, dtb) -> p4 (kernel package, overlay, first-boot units) -> p2 (empty) ->
# SHA256SUMS + build manifest. scripts/verify-image.sh then re-reads the result off the file.
set -euo pipefail

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=../parts/layout.sh
. "$repo/parts/layout.sh"
# shellcheck source=../parts/inputs.sh
. "$repo/parts/inputs.sh"
# shellcheck source=../parts/boot.scr.in
. "$repo/parts/boot.scr.in"
# shellcheck source=../parts/units.sh
. "$repo/parts/units.sh"

die() { echo "make-image: FATAL: $*" >&2; exit 1; }
say() { echo "== $*"; }
note() { echo "   $*"; }

# An input that is absent or the wrong bytes is not a warning: name it, its pin, and where the
# pinned copy comes from, then stop.
input_fatal() { # <input> <path> <expected> <where it comes from>
	cat >&2 <<EOF

FATAL: required input missing or not the pinned content: $1
  looked for : $2
  expected   : $3
  comes from : $4

Nothing was built. This image is exactly these inputs plus parts/layout.sh; a missing or
substituted one produces a file that flashes and does not boot, so there is nothing to warn about.
EOF
	exit 3
}

usage() {
	sed -n '2,18p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
	cat <<EOF

options:
  --kernel-pkg PATH     kernel package, E2 (default: $(input_default_kernel_pkg))
  --overlay-repo PATH   uconsole-r01-board checkout, E3 (default: $(input_default_overlay_repo))
  --bootloader PATH     vendor boot region, D15 (.bin or .xz; default: $(input_default_bootloader))
  --no-bootloader       leave bytes 8192..32 MiB zero-filled: DS3 §1's published, redistributable form
  --rootfs PATH         root filesystem tarball (tar or tar.zst) from uconsole-r01-rootfs-arch,
                        unpacked into p4 before the overlay. With it the vendored package files
                        are not laid in (the tarball has the packages), and a kernel the tarball
                        already has installed through pacman is checked against the pinned
                        package instead of being unpacked over it.
                        Default: none — p4 then holds the kernel package and the overlay only, and
                        the build says so: such an image cannot boot to a shell.
  --testbed-base DIR    TESTBED MODE. A rootfs *tree* (not a tarball), laid into p4 before the
                        kernel package and the overlay. The artefact is TESTBED-uconsole-r01-arch-
                        <ver>.img and carries /TESTBED-IMAGE; a banner says what it is. Refuses a
                        tree that is not an Arch rootfs (a vendor/card image), and cannot be
                        combined with --rootfs. A testbed image is never a release.
  --dtb-variant board|bt  which device tree from the kernel package (default: board)
  --size-mb N           image size in MiB (default: $IMAGE_SIZE_MB)
  --out DIR             where the .img, SHA256SUMS and build manifest go (default: <repo>/out)
  --scratch DIR         working space (default: \$HOME/projects/.scratch/r4a — never /tmp)
  --check-inputs        resolve and verify the inputs, print the table, build nothing
  -h, --help
EOF
}

kernel_pkg=$(input_default_kernel_pkg)
overlay_repo=$(input_default_overlay_repo)
bootloader=$(input_default_bootloader)
bootloader_mode=embed
rootfs=""
testbed_base=""
built_utc=""
dtb_variant=board
size_mb=$IMAGE_SIZE_MB
out=$repo/out
scratch=${UC_R01_SCRATCH:-$HOME/projects/.scratch/r4a}
check_inputs_only=0

while [ $# -gt 0 ]; do
	case "$1" in
		--kernel-pkg) kernel_pkg=${2:?--kernel-pkg needs a path}; shift 2 ;;
		--overlay-repo) overlay_repo=${2:?--overlay-repo needs a path}; shift 2 ;;
		--bootloader) bootloader=${2:?--bootloader needs a path}; shift 2 ;;
		--no-bootloader) bootloader_mode=zero; bootloader=""; shift ;;
		--rootfs) rootfs=${2:?--rootfs needs a path}; shift 2 ;;
		--testbed-base) testbed_base=${2:?--testbed-base needs a path}; shift 2 ;;
		--dtb-variant) dtb_variant=${2:?--dtb-variant needs board or bt}; shift 2 ;;
		--size-mb) size_mb=${2:?--size-mb needs a number}; shift 2 ;;
		--out) out=${2:?--out needs a path}; shift 2 ;;
		--scratch) scratch=${2:?--scratch needs a path}; shift 2 ;;
		--check-inputs) check_inputs_only=1; shift ;;
		-h|--help) usage; exit 0 ;;
		*) die "unknown option $1 (try --help)" ;;
	esac
done

# --- testbed mode: a local rootfs tree, refused unless it is an Arch rootfs ----------------------
# The point of the mode is to try the chain on the board while E3's base tarball is unpublished, so
# the only tree it accepts is one of ours: the captured card rootfs from the lab tree (Arch, built
# by uconsole-r01-arch scripts/provision.sh, docs/03-image-pipeline.md Stage 3). A vendor image's
# rootfs is Ubuntu with /etc/apt and /etc/init.d; laying one in would produce an image that is not
# this project's work at all, so it is FATAL before a byte is written.
testbed_capture="uconsole-r01-arch/export/ — the captured card rootfs (docs/03-image-pipeline.md Stage 3)"
if [ -n "$testbed_base" ]; then
	[ -z "$rootfs" ] || die "--testbed-base takes a tree and --rootfs takes the release path's tarball (E3); pick one"
	[ -d "$testbed_base" ] || input_fatal "testbed base tree (--testbed-base)" "$testbed_base" \
		"a rootfs *tree* (a directory): /sbin/init, /etc/os-release, /usr/bin/pacman" "$testbed_capture"
	osrel=$testbed_base/etc/os-release
	[ -f "$osrel" ] || input_fatal "testbed base tree (--testbed-base)" "$osrel" \
		"an os-release naming an Arch rootfs (ID=arch)" "$testbed_capture"
	os_id=$(sed -n 's/^ID=//p' "$osrel" | head -1 | tr -d '"')
	[ "$os_id" = arch ] || input_fatal "testbed base tree (--testbed-base)" "$testbed_base" \
		"an Arch rootfs: ID=arch in etc/os-release (found ID=${os_id:-nothing}) — a vendor/card image is not laid in here" \
		"$testbed_capture"
	for vendor in etc/apt etc/init.d etc/NetworkManager etc/ModemManager; do
		[ ! -e "$testbed_base/$vendor" ] || input_fatal "testbed base tree (--testbed-base)" "$testbed_base/$vendor" \
			"absent from an Arch rootfs — that path belongs to a vendor image" "$testbed_capture"
	done
	[ -x "$testbed_base/usr/bin/pacman" ] || input_fatal "testbed base tree (--testbed-base)" \
		"$testbed_base/usr/bin/pacman" "an installed pacman (an Arch rootfs, not a Debian/Yocto one)" "$testbed_capture"
	cat <<EOF

=============================================================================
  TESTBED IMAGE — NOT A RELEASE. THIS FILE IS NEVER PUBLISHED.

  mode        --testbed-base (a locally captured rootfs tree, not the E3 input)
  base tree   $testbed_base

  Why: E3's base rootfs tarball has no published source yet, so this mode lays a
  tree we captured off a card into p4 to prove the chain on the board. The base
  rootfs is not ours to redistribute, and this image inherits that card's state
  (its root password, its units) — so it proves boot and nothing else.

  The artefact is TESTBED-uconsole-r01-arch-<ver>.img and carries /TESTBED-IMAGE.
  Releasing means building without this mode, from pinned inputs.
=============================================================================

EOF
fi

case "$dtb_variant" in
	board) dtb_src=sun20i-d1-clockworkpi-uconsole.dtb ;;
	bt)    dtb_src=sun20i-d1-clockworkpi-uconsole-bt.dtb ;;
	*) die "--dtb-variant must be board or bt, not '$dtb_variant'" ;;
esac
case "$size_mb" in ''|*[!0-9]*) die "--size-mb must be an integer number of MiB" ;; esac
[ "$size_mb" -gt 2048 ] || die "--size-mb must leave room for p2..p4 (got $size_mb)"

# 512-byte sectors, and the image must be able to hold the fixed regions.
image_bytes=$(( size_mb * 1024 * 1024 ))
p4_sectors=$(( image_bytes / 512 - LAYOUT_P4_START - LAYOUT_P4_TAIL_SECTORS ))
[ "$p4_sectors" -gt 0 ] || die "a ${size_mb} MiB image is too small for p4"

mkdir -p "$scratch"
WORK=$(mktemp -d "$scratch/build-$(date +%Y%m%d-%H%M%S)-XXXX")
mkdir -p "$WORK"/{mnt/p2,mnt/p3,mnt/p4,tmp}
build_ok=0
cleanup() {
	# The staged trees hold root's files, so they go as root.
	if [ "$build_ok" = 1 ]; then ${SUDO:-} rm -rf --one-file-system -- "${WORK:?}"; else
		echo "make-image: scratch kept for inspection: $WORK" >&2
	fi
}
trap cleanup EXIT

if [ "$(id -u)" = 0 ]; then SUDO=""; else SUDO=${SUDO:-sudo -n}; fi
$SUDO true 2>/dev/null || die "this build needs root to own the staged trees' files (tar, chown, mke2fs) and 'sudo -n' is not available"


# A tree that does not fit p4 would fail at the end of a long build (or, worse, produce a truncated
# rootfs); du as root, because parts of a captured tree are mode 0600 to root only.
if [ -n "$testbed_base" ]; then
	need_kib=$($SUDO du -s -B1K --one-file-system -- "$testbed_base" | cut -f1)
	have_kib=$(( p4_sectors / 2 ))
	if [ $(( need_kib * 100 / have_kib )) -ge 95 ]; then
		need_mb=$(( (LAYOUT_P4_START * 512 + LAYOUT_P4_TAIL_SECTORS * 512 + need_kib * 1024 * 105 / 100 + 1048575) / 1048576 + 1 ))
		die "the testbed base tree needs ${need_kib} KiB and p4 of a ${size_mb} MiB image holds ${have_kib} KiB; rebuild with --size-mb ${need_mb}"
	fi
	note "testbed base    $testbed_base (${need_kib} KiB of ${have_kib} KiB in p4)"
fi

# --- 1. inputs, each verified against its pin in parts/inputs.sh --------------------------------
say "1. inputs (pins: parts/inputs.sh)"
[ -f "$kernel_pkg" ] || input_fatal "kernel package (E2)" "$kernel_pkg" \
	"sha256 $INPUT_KERNEL_PKG_SHA256" "uconsole-r01-kernel-arch's R2 release (--kernel-pkg)"
got=$(sha256sum -- "$kernel_pkg" | cut -d' ' -f1)
[ "$got" = "$INPUT_KERNEL_PKG_SHA256" ] || input_fatal "kernel package (E2)" "$kernel_pkg" \
	"sha256 $INPUT_KERNEL_PKG_SHA256 (got $got)" "uconsole-r01-kernel-arch's R2 release (--kernel-pkg)"
note "kernel package  $(printf '%s' "$got")  $kernel_pkg"

manifest=$overlay_repo/files.sha256
[ -d "$overlay_repo" ] || input_fatal "rootfs overlay (E3)" "$overlay_repo" \
	"a uconsole-r01-board checkout at commit whose files.sha256 is $INPUT_OVERLAY_MANIFEST_SHA256" \
	"uconsole-r01-board (--overlay-repo)"
[ -f "$manifest" ] || input_fatal "rootfs overlay manifest (E3)" "$manifest" \
	"sha256 $INPUT_OVERLAY_MANIFEST_SHA256" "uconsole-r01-board (--overlay-repo)"
got=$(sha256sum -- "$manifest" | cut -d' ' -f1)
[ "$got" = "$INPUT_OVERLAY_MANIFEST_SHA256" ] || input_fatal "rootfs overlay manifest (E3)" "$manifest" \
	"sha256 $INPUT_OVERLAY_MANIFEST_SHA256 (got $got)" "uconsole-r01-board (--overlay-repo)"
note "overlay manifest $(printf '%s' "$got")  $manifest"

if [ "$bootloader_mode" = embed ]; then
	[ -f "$bootloader" ] || input_fatal "vendor boot region (D15)" "$bootloader" \
		"sha256 $INPUT_BOOTLOADER_SHA256 over $INPUT_BOOTLOADER_LEN uncompressed bytes" \
		"uconsole-r01-arch pkg/backup.bin.xz, or your own extraction (scripts/extract_bootloader.sh)"
	case "$bootloader" in
		*.xz) container=$(sha256sum -- "$bootloader" | cut -d' ' -f1)
		      xzcat -- "$bootloader" > "$WORK/boot-region.bin" 2>/dev/null || input_fatal \
			"vendor boot region (D15)" "$bootloader" \
			"a readable .xz of the region (sha256 $INPUT_BOOTLOADER_SHA256)" \
			"uconsole-r01-arch pkg/backup.bin.xz"
		      note "boot region     $container  $bootloader (.xz container)"
		      [ "$container" = "$INPUT_BOOTLOADER_XZ_SHA256" ] && \
			note "                matches the lab tree's recorded container hash (D15 provenance)"
		      ;;
		*) cp -- "$bootloader" "$WORK/boot-region.bin" ;;
	esac
	got_len=$(stat -c %s "$WORK/boot-region.bin")
	got=$(sha256sum -- "$WORK/boot-region.bin" | cut -d' ' -f1)
	[ "$got_len" = "$INPUT_BOOTLOADER_LEN" ] || input_fatal "vendor boot region (D15)" "$bootloader" \
		"$INPUT_BOOTLOADER_LEN bytes uncompressed (got $got_len)" \
		"uconsole-r01-arch pkg/backup.bin.xz, or your own extraction (scripts/extract_bootloader.sh)"
	[ "$got" = "$INPUT_BOOTLOADER_SHA256" ] || input_fatal "vendor boot region (D15)" "$bootloader" \
		"sha256 $INPUT_BOOTLOADER_SHA256 (got $got)" \
		"uconsole-r01-arch pkg/backup.bin.xz, or your own extraction (scripts/extract_bootloader.sh)"
	# boot0's first instruction is at byte 8192 and the eGON header sits 4 bytes in; a region-shaped
	# file that is not the vendor boot chain flashes fine and never boots (scripts/extract_bootloader.sh).
	[ "$(dd if="$WORK/boot-region.bin" bs=1 skip=4 count=8 status=none)" = "eGON.BT0" ] || input_fatal \
		"vendor boot region (D15)" "$bootloader" \
		"the eGON.BT0 header at byte 4 (sha256 $INPUT_BOOTLOADER_SHA256)" \
		"uconsole-r01-arch pkg/backup.bin.xz"
	note "boot region     $got  $bootloader (raw, $got_len bytes)"
else
	note "boot region     zero-filled: bytes $LAYOUT_BOOTLOADER_OFFSET..32MiB left empty (DS3 §1 published form)"
fi

if [ -n "$rootfs" ]; then
	[ -f "$rootfs" ] || die "base rootfs tarball not found: $rootfs"
	note "root filesystem $(sha256sum -- "$rootfs" | cut -d' ' -f1)  $rootfs ($(stat -c %s "$rootfs") bytes)"
elif [ -n "$testbed_base" ]; then
	note "base rootfs     TESTBED: tree $testbed_base laid into p4 before the kernel package and overlay"
else
	note "base rootfs     none: p4 = kernel package + overlay only (the E3 tarball is not published yet)"
fi

if [ "$check_inputs_only" = 1 ]; then
	say "inputs verified; nothing built (--check-inputs)"
	inputs_table
	exit 0
fi

# Every timestamp the build puts into the image comes from SOURCE_DATE_EPOCH: mkimage stamps
# boot.scr with it, mke2fs gives every inode it as change and creation time, and step 10 clamps
# what this build itself wrote to it.  Unset, it is the time of the last commit that changed this
# repository's build inputs, so the same commits and inputs give the same image, byte for byte.
if [ -z "${SOURCE_DATE_EPOCH:-}" ]; then
	SOURCE_DATE_EPOCH=$(git -C "$repo" log -1 --format=%ct -- scripts parts firmware vendor 2>/dev/null || true)
	[ -n "$SOURCE_DATE_EPOCH" ] || die "SOURCE_DATE_EPOCH is unset and $repo has no history to take it from (a shallow clone?): set it"
	sde_from="the last commit that changed scripts/ parts/ firmware/ vendor/"
else
	sde_from="the environment"
fi
case $SOURCE_DATE_EPOCH in ''|*[!0-9]*) die "SOURCE_DATE_EPOCH must be whole seconds, not '$SOURCE_DATE_EPOCH'" ;; esac
export SOURCE_DATE_EPOCH
note "source date     $SOURCE_DATE_EPOCH ($(date -u -d "@$SOURCE_DATE_EPOCH" +%Y-%m-%dT%H:%M:%SZ), from $sde_from)"

# --- 2. boot.scr: parts/boot.cmd rendered and compiled ----------------------------------------
say "2. boot.scr"
kernel_ver=$(tar --zstd -tf "$kernel_pkg" | sed -n 's#^usr/lib/modules/\([^/]*\)/vmlinuz$#\1#p')
[ "$kernel_ver" = "$INPUT_KERNEL_VERSION" ] || input_fatal "kernel package (E2)" "$kernel_pkg" \
	"usr/lib/modules/$INPUT_KERNEL_VERSION/vmlinuz (found '${kernel_ver:-nothing}')" \
	"uconsole-r01-kernel-arch's R2 release (--kernel-pkg)"
sed -e "s|@KERNEL@|vmlinuz-$kernel_ver|g" -e "s|@DTB@|uconsole-r01.dtb|g" \
	"$repo/parts/boot.cmd" > "$WORK/boot.cmd"
mkimage "${MKIMAGE_ARGS[@]}" -d "$WORK/boot.cmd" "$WORK/boot.scr" >/dev/null
mkimage -l "$WORK/boot.scr" | sed 's/^/   /'
note "payload sha256 $(sha256sum < "$WORK/boot.cmd" | cut -d' ' -f1)  (kernel vmlinuz-$kernel_ver, dtb uconsole-r01.dtb)"

# --- 3. dtb: the kernel package's device tree with /chosen/bootargs replaced -------------------
say "3. device tree ($dtb_variant variant: $dtb_src)"
mkdir -p "$WORK/pkg"
tar --zstd -xf "$kernel_pkg" -C "$WORK/pkg" --exclude=.PKGINFO --exclude=.MTREE \
	--exclude=.BUILDINFO --exclude=.INSTALL
dtb_in=$WORK/pkg/usr/lib/modules/$kernel_ver/dtb/allwinner/$dtb_src
[ -f "$dtb_in" ] || input_fatal "device tree $dtb_src (E2)" "$dtb_in" \
	"a file in the kernel package" "uconsole-r01-kernel-arch's R2 release (--kernel-pkg)"
cmdline=$(grep -v -e '^[[:space:]]*#' -e '^[[:space:]]*$' "$repo/parts/cmdline")
[ "$(printf '%s\n' "$cmdline" | wc -l)" -le 1 ] || die "parts/cmdline must hold exactly one command line"
[ -n "$cmdline" ] || die "parts/cmdline is empty"
dtc -I dtb -O dts -o "$WORK/boot.dts" "$dtb_in" 2>/dev/null
python3 - "$WORK/boot.dts" "$cmdline" > "$WORK/boot-patched.dts" <<'PY'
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
dtc -I dts -O dtb -o "$WORK/uconsole-r01.dtb" "$WORK/boot-patched.dts" 2>/dev/null
note "source  $dtb_src  sha256 $(sha256sum -- "$dtb_in" | cut -d' ' -f1)"
note "cmdline $cmdline"
note "dtb     uconsole-r01.dtb sha256 $(sha256sum -- "$WORK/uconsole-r01.dtb" | cut -d' ' -f1)"

# --- 4. image file, partition table, boot region ----------------------------------------------
say "4. image + partition table"
mkdir -p "$out"
if [ -n "$testbed_base" ]; then
	img=$out/TESTBED-uconsole-r01-arch-$kernel_ver.img
else
	img=$out/uconsole-r01-arch-$kernel_ver.img
fi
rm -f -- "$img"
truncate -s "${size_mb}M" "$img"
python3 - "$img" "$(( image_bytes / 512 ))" "$LAYOUT_DISK_ID" \
	"$LAYOUT_P2_BOOTABLE" "$LAYOUT_P2_TYPE" "$LAYOUT_P2_START" "$LAYOUT_P2_SECTORS" \
	"$LAYOUT_P3_BOOTABLE" "$LAYOUT_P3_TYPE" "$LAYOUT_P3_START" "$LAYOUT_P3_SECTORS" \
	"$LAYOUT_P4_BOOTABLE" "$LAYOUT_P4_TYPE" "$LAYOUT_P4_START" "$p4_sectors" <<'PY'
import struct, sys
img, total, diskid = sys.argv[1], int(sys.argv[2]), int(sys.argv[3], 16)
rows = [tuple(int(v, 0) for v in sys.argv[i:i + 4]) for i in (4, 8, 12)]
HEADS, SECTORS = 255, 63

def chs(lba):
    cyl, rest = divmod(lba, HEADS * SECTORS)
    head, sec = divmod(rest, SECTORS)
    if cyl > 1023:
        cyl, head, sec = 1023, HEADS - 1, SECTORS - 1
    return bytes([head, (sec + 1) | ((cyl >> 8) << 6), cyl & 0xFF])

mbr = bytearray(512)
mbr[440:444] = struct.pack("<I", diskid)
# Slot 1 stays empty: boot0 is read from byte 8192 and the vendor image numbers partitions from 2.
for slot, (boot, ptype, start, count) in enumerate(rows, start=2):
    if count <= 0:
        sys.exit("partition %d would be empty" % slot)
    if boot not in (0, 1):
        sys.exit("partition %d: bootable is 0 or 1, got %r" % (slot, boot))
    # MBR boot_ind is 0x80 or 0x00, not 1: the kernel's msdos parser rejects the whole table with
    # "boot_ind != 0 && boot_ind != 0x80" (block/partitions/msdos.c), and the result is a file that
    # looks correct to sfdisk and has no partitions to mount.
    entry = bytes([0x80 if boot else 0, *chs(start), ptype, *chs(start + count - 1)])
    entry += struct.pack("<II", start, count)
    mbr[446 + 16 * (slot - 1):462 + 16 * (slot - 1)] = entry
mbr[510:512] = b"\x55\xaa"
with open(img, "r+b") as f:
    f.write(mbr)
print("   disk id %#010x, %d sectors (%d bytes), slot 1 empty" % (diskid, total, total * 512))
for slot, (boot, ptype, start, count) in enumerate(rows, start=2):
    print("   p%d: start=%-9d sectors=%-9d type=%02x%s" % (slot, start, count, ptype,
                                                          " bootable (0x80)" if boot else ""))
PY
sfdisk -d -- "$img" | sed -n '/^label/p;/ : start=/p' | sed 's/^/   /'

if [ "$bootloader_mode" = embed ]; then
	say "5. boot region at bytes $LAYOUT_BOOTLOADER_OFFSET..32MiB (D15)"
	dd if="$WORK/boot-region.bin" of="$img" bs=8192 seek=1 conv=notrunc status=none
	note "wrote $INPUT_BOOTLOADER_LEN bytes from $bootloader"
else
	say "5. boot region left zero-filled (DS3 §1 published form)"
fi

# --- 6. staging trees -------------------------------------------------------------------------
# p3 and p4 are filled as plain directories, and step 10 makes each into its filesystem with
# mke2fs -d, in userspace.  A filesystem the kernel writes through a mount records the mount's
# time, count and path and places blocks by timing and CPU, so no two builds of it are the same
# bytes; what mke2fs builds from the same tree is (measured 2026-11-28).  No loop device, no mount.
say "6. staging trees (step 10 makes the filesystems from them)"
$SUDO chown root:root "$WORK/mnt/p3" "$WORK/mnt/p4"
$SUDO chmod 755 "$WORK/mnt/p3" "$WORK/mnt/p4"

# --- 7. p3: the whole boot path ---------------------------------------------------------------
say "7. p3 contents"
$SUDO install -Dm644 "$WORK/boot.scr" "$WORK/mnt/p3/boot.scr"
$SUDO install -Dm644 "$WORK/pkg/usr/lib/modules/$kernel_ver/vmlinuz" "$WORK/mnt/p3/vmlinuz-$kernel_ver"
$SUDO install -Dm644 "$WORK/uconsole-r01.dtb" "$WORK/mnt/p3/uconsole-r01.dtb"
for extra in config System.map; do
	# DS3 §2 lists config-<ver> and System.map-<ver> on p3 so a stranger's report is checkable. The
	# R2 package does not ship them today; copy them if it ever does rather than inventing them.
	if [ -f "$WORK/pkg/usr/lib/modules/$kernel_ver/$extra" ]; then
		$SUDO install -Dm644 "$WORK/pkg/usr/lib/modules/$kernel_ver/$extra" \
			"$WORK/mnt/p3/$extra-$kernel_ver"
		note "$extra-$kernel_ver from the kernel package"
	else
		note "$extra not in the kernel package: p3 carries no $extra-$kernel_ver (DS3 §2, R2 gap)"
	fi
done
find "$WORK/mnt/p3" -mindepth 1 -maxdepth 1 -printf '   %10s  %f\n'

# --- 8. p4: kernel package, overlay, first-boot units -----------------------------------------
say "8. p4 contents"
if [ -n "$testbed_base" ]; then
	# Before the kernel package and the overlay, so both land on top of the tree the way they would
	# on E3's tarball — the ordering is what makes this testbed a rehearsal of the release build.
	$SUDO tar -C "$testbed_base" -cf - --numeric-owner --xattrs --xattrs-include='*' . \
		| $SUDO tar -C "$WORK/mnt/p4" -xf - --numeric-owner --xattrs --xattrs-include='*'
	note "testbed base tree laid in: $($SUDO find "$WORK/mnt/p4" -mindepth 1 | wc -l) entries from $testbed_base"
fi
if [ -n "$rootfs" ]; then
	case "$rootfs" in
		# Owners by number (a name that also exists on this host must not win), and extended
		# attributes kept: without --xattrs the file capabilities and ACLs in the tarball are
		# dropped without a word (newuidmap and newgidmap lose theirs, the journal directory its
		# ACL). The keyword tar is told not to warn about is one Python's tarfile writes beside a
		# binary attribute value.
		*.zst) $SUDO tar --zstd -xpf "$rootfs" -C "$WORK/mnt/p4" --numeric-owner --xattrs --xattrs-include='*' --warning=no-unknown-keyword ;;
		*) $SUDO tar -xpf "$rootfs" -C "$WORK/mnt/p4" --numeric-owner --xattrs --xattrs-include='*' --warning=no-unknown-keyword ;;
	esac
	note "base rootfs unpacked"
fi
# A provisioned root filesystem has the kernel installed through pacman, which is what lets it be
# updated later. Then nothing is unpacked over it: the file that matters is compared with the
# pinned package, and a different kernel under the same name stops the build. Without one (no
# --rootfs, or a tree that never saw the package) the package's files are laid in as before.
kernel_db=$($SUDO find "$WORK/mnt/p4/var/lib/pacman/local" -maxdepth 1 -type d -name 'linux-uconsole-r01-*' 2>/dev/null | head -1)
if [ -n "$kernel_db" ]; then
	want=$(tar --zstd -xOf "$kernel_pkg" "usr/lib/modules/$kernel_ver/vmlinuz" | sha256sum | cut -d' ' -f1)
	got=$($SUDO sha256sum "$WORK/mnt/p4/usr/lib/modules/$kernel_ver/vmlinuz" 2>/dev/null | cut -d' ' -f1)
	[ "$got" = "$want" ] || die "the root filesystem has $(basename "$kernel_db") registered, but its vmlinuz for $kernel_ver (sha256 ${got:-missing}) is not the pinned package's ($want)"
	note "kernel package already installed through pacman: $(basename "$kernel_db"), vmlinuz identical to the pinned package"
else
	$SUDO tar --zstd -xf "$kernel_pkg" -C "$WORK/mnt/p4" \
		--exclude=.PKGINFO --exclude=.MTREE --exclude=.BUILDINFO --exclude=.INSTALL
	note "kernel package unpacked (not registered with pacman): usr/lib/modules/$kernel_ver"
fi
# Packages the captured rootfs does not carry but the stack calls.
# Installed BEFORE the overlay so the overlay always wins: the gpsd package ships its own
# /etc/default/gpsd and the release's version of that file is the one that must land.  Measured on the r01.4
# card 2026-11-23: `gpioset: command not found` made r01-4g-on fail with "PWRKEY press
# failed" and `qmicli: command not found` put uconsole-4g-data into a restart loop.  The tarball
# is the file set of those packages, pinned by sha256 and listed in its MANIFEST.  It no longer
# carries a QMI client or a CLAT: the modem's RNDIS firmware (1e0e:9011) gives the host a plain
# IPv4 lease on usb0, so what is left is the hardware helpers the stack still calls.
extras="$(dirname "$0")/../vendor/rootfs-extras.tar.zst"
if [ -n "$rootfs" ]; then
	# The tarball has these as packages. Laying older loose copies over them would leave pacman's
	# database describing files that are no longer the ones on disk.
	note "rootfs extras not laid in: --rootfs carries the packages"
elif [ -f "$extras" ]; then
	got=$(sha256sum "$extras" | cut -d' ' -f1)
	[ "$got" = "$INPUT_EXTRAS_SHA256" ] || die "rootfs extras sha256 $got != pinned $INPUT_EXTRAS_SHA256"
	$SUDO tar --zstd -xf "$extras" --no-overwrite-dir -C "$WORK/mnt/p4"
	note "rootfs extras installed: $(head -1 "$(dirname "$0")/../vendor/rootfs-extras.MANIFEST")"
else
	note "WARNING: vendor/rootfs-extras.tar.zst is missing; the image will lack gpioset/iw/gpsd"
fi
$SUDO env TMPDIR="$WORK/tmp" "$overlay_repo/scripts/apply-overlay.sh" "$WORK/mnt/p4" | sed 's/^/   /'
# DS3 §7: host keys are generated on first boot, never shipped.
$SUDO rm -f "$WORK/mnt/p4"/etc/ssh/ssh_host_*
# The root directory of the captured tree is owned by "cpi" (the vendor image's user), which makes
# systemd-tmpfiles refuse path canonicalisation ("unsafe path transition / (owned by cpi)"). Measured
# on the first r01.3 boot.
$SUDO chown root:root "$WORK/mnt/p4"
# One core, 1 GHz: sshd's Type=notify-reload start timeout (90 s default) expired while the key
# generator was still running, so systemd restarted the daemon into "Address already in use".
$SUDO install -Dm644 /dev/stdin "$WORK/mnt/p4/etc/systemd/system/sshd.service.d/20-slow-cpu.conf" <<'EOF'
[Service]
TimeoutStartSec=180
TimeoutSec=180
EOF
# Vendor leftovers in the captured tree: a module list for a BSP that is not running, and a unit
# whose daemon does not exist here (journal: "Failed to find module 'disp'" / devterm-...-daemon failed).
$SUDO rm -f "$WORK/mnt/p4/etc/modules-load.d/20-uconsole-r01.conf"
$SUDO rm -f "$WORK/mnt/p4/etc/systemd/system/devterm-r01-dispfd-daemon.service"
$SUDO find "$WORK/mnt/p4/etc/systemd/system" -name 'devterm-r01-dispfd-daemon.service' -delete 2>/dev/null || true
# cfg80211 loads this from /usr/lib/firmware; without it every boot logs "failed to load regulatory.db"
# and the stack falls back to the world domain. Vendored and checksummed like the kernel firmware.
( cd "$repo/firmware" && sha256sum -c SHA256SUMS ) || die "vendored regulatory.db does not match SHA256SUMS"
for f in regulatory.db regulatory.db.p7s; do
	$SUDO install -Dm644 "$repo/firmware/$f" "$WORK/mnt/p4/usr/lib/firmware/$f"
done
# The §4 first-boot machine plus the selftest unit: this repo's own content, installed after the
# overlay so nothing of the overlay's can shadow it.
$SUDO install -Dm755 "$repo/parts/firstboot/uconsole-grow-rootfs" \
	"$WORK/mnt/p4/usr/local/lib/uconsole-r01/uconsole-grow-rootfs"
$SUDO install -Dm755 "$repo/parts/firstboot/uconsole-firstboot.sh" \
	"$WORK/mnt/p4/usr/local/lib/uconsole-r01/uconsole-firstboot"
$SUDO install -Dm644 "$repo/parts/firstboot/uconsole-grow-rootfs.service" \
	"$WORK/mnt/p4/etc/systemd/system/uconsole-grow-rootfs.service"
$SUDO install -Dm644 "$repo/parts/firstboot/uconsole-firstboot.service" \
	"$WORK/mnt/p4/etc/systemd/system/uconsole-firstboot.service"
$SUDO install -Dm644 "$repo/parts/selftest/uconsole-selftest.service" \
	"$WORK/mnt/p4/etc/systemd/system/uconsole-selftest.service"
note "firstboot units in p4: $(ls "$WORK/mnt/p4/etc/systemd/system" 2>/dev/null | tr '\n' ' ')"
# DS3 §5 row `kernel`: the version the image was built against, readable without uname.
$SUDO mkdir -p "$WORK/mnt/p4/usr/lib/uconsole-r01"
printf '%s\n' "$kernel_ver" | $SUDO tee "$WORK/mnt/p4/usr/lib/uconsole-r01/kernel-version" >/dev/null
$SUDO chmod 644 "$WORK/mnt/p4/usr/lib/uconsole-r01/kernel-version"

# The telnet remote shell is stripped out of whatever tree p4 was built on, and then asserted gone.
# It is in the captured card rootfs with telnetd.service enabled (busybox `telnetd -F -p 2323 -l
# /bin/login`), which is an unauthenticated root shell — reaching port 2323 was equivalent to root
# (uconsole-r01-arch docs/07-traps.md #98). The device lost it by hand on 2026-11-21; an image built
# from a tree that still enables it would put it back on the network, so this is a gate, not a note.
# parts/units.sh's units_telnet_enablement() is the same lookup verify-image.sh judges p4 with.
telnet_links=$(units_telnet_enablement "$WORK/mnt/p4")
if [ -n "$telnet_links" ]; then
	while read -r link; do
		[ -n "$link" ] || continue
		$SUDO rm -f -- "$link"
		note "removed ${link#"$WORK/mnt/p4"} (telnet is never enabled: docs/07-traps.md #98)"
	done <<< "$telnet_links"
fi
telnet_left=$(units_telnet_enablement "$WORK/mnt/p4")
[ -z "$telnet_left" ] || die "a telnet unit is still enabled in the image (docs/07-traps.md #98): $telnet_left"
note "telnet not enabled: no $R01_UNITS_TELNET_GLOB enablement symlink left in p4"

# serial-getty@ttyS0 has no UART behind it on this board (the console is the USB gadget,
# ttyGS0).  It spawns, waits for carrier, times out and respawns — every cycle printing
# "Job serial-getty@ttyS0.service/start timed out" over whatever is on the screen.  It came
# from the captured tree, so it is removed here rather than trusted to stay away.
for stale in "$WORK/mnt/p4"/etc/systemd/system/getty.target.wants/serial-getty@ttyS0.service \
             "$WORK/mnt/p4"/etc/systemd/system/serial-getty@ttyS0.service; do
	if $SUDO test -e "$stale"; then
		$SUDO rm -f -- "$stale"
		note "removed ${stale#"$WORK/mnt/p4"} (no UART: the console is ttyGS0)"
	fi
done

# Enablement, from parts/units.sh — the same list verify-image.sh re-reads out of the image.
for spec in $R01_UNITS_ENABLED; do
	unit=${spec%%:*}
	targets=$(printf '%s' "${spec#*:}" | tr ':' ' ')
	# Resolve the unit file the way `systemctl enable` does.  An instantiated unit
	# (serial-getty@ttyGS0.service) has no file of its own: its link must point at the
	# template, or it is dangling and the unit never starts — measured 2026-11-23, the
	# image shipped serial-getty@ttyGS0 -> /etc/systemd/system/serial-getty@ttyGS0.service
	# (nonexistent) and the USB console had no login on it.
	case $unit in
	*@*) template="${unit%%@*}@.service" ;;
	*)   template="" ;;
	esac
	if   $SUDO test -f "$WORK/mnt/p4/etc/systemd/system/$unit"; then
		link=/etc/systemd/system/$unit
	elif $SUDO test -f "$WORK/mnt/p4/usr/lib/systemd/system/$unit"; then
		link=/usr/lib/systemd/system/$unit
	elif [ -n "$template" ] && $SUDO test -f "$WORK/mnt/p4/usr/lib/systemd/system/$template"; then
		link=/usr/lib/systemd/system/$template
	else
		die "$unit has no unit file in p4 (and no template); refusing to write a dangling enablement link"
	fi
	for target in $targets; do
		$SUDO mkdir -p "$WORK/mnt/p4/etc/systemd/system/$target"
		$SUDO ln -sfn "$link" "$WORK/mnt/p4/etc/systemd/system/$target/$unit"
	done
	note "enabled $unit -> ${targets} ($link)"
done
# D20 is a gate, not a note: a symlink to any installed-and-off unit stops the build here.
for unit in $R01_UNITS_NEVER_ENABLED; do
	found=$($SUDO find "$WORK/mnt/p4/etc/systemd/system" -mindepth 2 \
		\( -path '*.wants/*' -o -path '*.requires/*' -o -path '*.upholds/*' \) \
		-name "$unit" 2>/dev/null)
	[ -z "$found" ] || die "$unit is enabled in the image (D20 / DS3 §5 quiescence): $found"
done
note "not enabled:$(printf '%s' "$R01_UNITS_NEVER_ENABLED" | tr -s ' \n' ' ' | sed 's/ $//')  (D20 — 4G/GNSS/battery/selftest stay off until r01-4g-on)"

# systemd-networkd-wait-online is wrong for a portable device: boot must not wait for a link that
# may not exist (operator, 2026-11-23: "don't wait for online at all, this is a portable device").
# On the r01.4 card it sat for its full timeout and then failed every boot.  Masked, not just
# disabled, so nothing can pull it back in through network-online.target.
mask=/etc/systemd/system/systemd-networkd-wait-online.service
if $SUDO test -e "$WORK/mnt/p4$mask" || $SUDO test -L "$WORK/mnt/p4$mask"; then
	$SUDO rm -f "$WORK/mnt/p4$mask"
fi
$SUDO mkdir -p "$WORK/mnt/p4$(dirname "$mask")"
$SUDO ln -sfn /dev/null "$WORK/mnt/p4$mask"
$SUDO rm -f "$WORK/mnt/p4/etc/systemd/system/network-online.target.wants/systemd-networkd-wait-online.service"
note "masked systemd-networkd-wait-online (portable device: never wait for a link at boot)"

# The marker is the image's own statement that it is not a release: it travels with the bytes, so
# nobody has to remember the command line that made it (verify-image.sh reads it back and says so).
if [ -n "$testbed_base" ]; then
	built_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)
	$SUDO tee "$WORK/mnt/p4/TESTBED-IMAGE" >/dev/null <<EOF
TESTBED IMAGE — NOT A RELEASE. DO NOT PUBLISH, REDISTRIBUTE OR SHIP THIS FILE.

built        $built_utc (uconsole-r01-image scripts/make-image.sh --testbed-base)
base tree    $testbed_base
kernel       $kernel_ver (E2, pinned)

Why this is not a release: the base rootfs in p4 was captured off a card in the lab, not built from
a published source. It is not ours to redistribute, and it carries that card's own state
(the root password, the units it had enabled). The release build lays E3's base rootfs tarball into
p4 instead; this image exists only to prove the boot chain on hardware.
EOF
	$SUDO chmod 644 "$WORK/mnt/p4/TESTBED-IMAGE"
	note "marker /TESTBED-IMAGE written ($built_utc)"
fi

# --- 9. p2 stays empty ------------------------------------------------------------------------
say "9. p2 left empty (a marker channel, not storage; DS3 §2)"
count=$($SUDO find "$WORK/mnt/p2" -mindepth 1 | wc -l)
[ "$count" = 0 ] || die "p2 has $count entries; it must ship empty"
note "0 entries"

# --- 10. filesystems from the staged trees ----------------------------------------------------
say "10. filesystems (p2 vfat, p3 ext4, p4 ext4; DS3 §1), from the staged trees"
# Extended attributes.  mke2fs writes an entry's attributes in the order the staging filesystem
# lists them, and that order is the filesystem's own business: an entry with more than one is not
# reproducible.  Seen 2026-11-28: a build on the host and one in the container stored
# /var/log/journal's two ACLs in opposite order.  That directory is the only such entry in the root
# filesystem, and systemd-tmpfiles sets both ACLs again at every boot (tmpfiles.d/systemd.conf,
# "a+ /var/log/journal ..."), so the image ships it without them.  Any other entry with more than
# one attribute stops the build.
$SUDO python3 - "$WORK/mnt/p3" "$WORK/mnt/p4" <<'PY'
import os, sys
ACLS = {"system.posix_acl_access", "system.posix_acl_default"}
SET_AT_BOOT = {"var/log/journal"}
bad = []

def check(path, top):
    names = os.listxattr(path, follow_symlinks=False)
    if len(names) < 2:
        return
    rel = os.path.relpath(path, top)
    if rel in SET_AT_BOOT and set(names) <= ACLS:
        for n in names:
            os.removexattr(path, n, follow_symlinks=False)
        print("   /%s: its %d ACLs removed; systemd-tmpfiles sets them at every boot" % (rel, len(names)))
    else:
        bad.append("/%s: %s" % (rel, ", ".join(sorted(names))))

for top in sys.argv[1:]:
    for dirpath, dirnames, filenames in os.walk(top):
        check(dirpath, top)
        for n in filenames:
            check(os.path.join(dirpath, n), top)
        for n in dirnames:
            if os.path.islink(os.path.join(dirpath, n)):
                check(os.path.join(dirpath, n), top)
if bad:
    print("make-image: FATAL: entries with more than one extended attribute, which mke2fs would store"
          " in the staging filesystem's order (not reproducible):", file=sys.stderr)
    for b in bad:
        print("   " + b, file=sys.stderr)
    sys.exit(1)
PY
# What this build wrote is newer than the source date: give it the source date, so that a file's
# time says what went into the image, not when the build ran.  What came out of the root
# filesystem tarball or the kernel package keeps its own time.
clamped=$($SUDO find "$WORK/mnt/p3" "$WORK/mnt/p4" -newermt "@$SOURCE_DATE_EPOCH" | wc -l)
$SUDO find "$WORK/mnt/p3" "$WORK/mnt/p4" -newermt "@$SOURCE_DATE_EPOCH" -exec touch -h -d "@$SOURCE_DATE_EPOCH" {} +
note "$clamped entries written by this build now carry the source date"
# Access times are whenever tar unpacked a file, and mke2fs copies them: set them all to the source
# date.  Children before their directory (-depth), so no read of a directory comes after its touch;
# mke2fs takes each inode's times before it reads the inode's contents.
$SUDO find "$WORK/mnt/p3" "$WORK/mnt/p4" -depth -exec touch -h -a -d "@$SOURCE_DATE_EPOCH" {} +
truncate -s $(( LAYOUT_P2_SECTORS * 512 )) "$WORK/p2.img"
# --invariant: no random serial, no clock; -h: the partition's start, as on the card.
$SUDO mkfs.vfat --invariant -h "$LAYOUT_P2_START" -n "$LAYOUT_P2_LABEL" -i "$LAYOUT_P2_FAT_ID" "$WORK/p2.img" >/dev/null
truncate -s $(( LAYOUT_P3_SECTORS * 512 )) "$WORK/p3.img"
truncate -s $(( p4_sectors * 512 )) "$WORK/p4.img"
# $LAYOUT_EXT4_COMPAT is a flag list, so it is deliberately unquoted here (SC2086).  sudo drops the
# environment, so SOURCE_DATE_EPOCH goes to mke2fs by name: without it the superblock's times and
# every inode's change and creation time are the moment of the build (seen 2026-11-28, the first
# two builds of this step differed in 3270 blocks).
# shellcheck disable=SC2086
$SUDO env SOURCE_DATE_EPOCH="$SOURCE_DATE_EPOCH" mkfs.ext4 -q -F -L "$LAYOUT_P3_LABEL" -b 4096 -I 128 \
	$LAYOUT_EXT4_COMPAT -U "$LAYOUT_P3_UUID" -E hash_seed="$LAYOUT_P3_HASH_SEED" -d "$WORK/mnt/p3" "$WORK/p3.img"
# shellcheck disable=SC2086
$SUDO env SOURCE_DATE_EPOCH="$SOURCE_DATE_EPOCH" mkfs.ext4 -q -F -m 1 -L "$LAYOUT_P4_LABEL" -b 4096 -I 256 \
	$LAYOUT_EXT4_COMPAT -U "$LAYOUT_P4_UUID" -E hash_seed="$LAYOUT_P4_HASH_SEED" -d "$WORK/mnt/p4" "$WORK/p4.img"
for p in 3 4; do
	feat=$(dumpe2fs -h "$WORK/p$p.img" 2>/dev/null | sed -n 's/^Filesystem features: *//p')
	note "p$p features: $feat"
	case " $feat " in
		*" orphan_file "*|*" metadata_csum_seed "*|*" bigtime "*|*" encrypt "*|*" casefold "*|*" verity "*)
			die "mkfs produced a feature the vendor u-boot / 5.4 recovery kernel cannot read (DS3 §1)" ;;
	esac
done
# Into the image at each partition's start; runs of zeros are skipped, so the image stays sparse.
python3 - "$img" "$WORK/p2.img" $(( LAYOUT_P2_START * 512 )) "$WORK/p3.img" $(( LAYOUT_P3_START * 512 )) \
	"$WORK/p4.img" $(( LAYOUT_P4_START * 512 )) <<'PY'
import sys
img, rest = sys.argv[1], sys.argv[2:]
CHUNK = 1 << 20
with open(img, "r+b") as out:
    for part, off in zip(rest[0::2], map(int, rest[1::2])):
        pos = data = 0
        with open(part, "rb") as f:
            while True:
                b = f.read(CHUNK)
                if not b:
                    break
                if b.count(0) != len(b):
                    out.seek(off + pos)
                    out.write(b)
                    data += len(b)
                pos += len(b)
        print("   %s at byte %d: %d bytes, %d MiB of them not zero" % (part.rsplit("/", 1)[-1], off, pos, data >> 20))
PY
rm -f -- "$WORK/p2.img" "$WORK/p3.img" "$WORK/p4.img"

say "11. finalise"
img_sha=$(sha256sum -- "$img" | cut -d' ' -f1)
img_size=$(stat -c %s "$img")
(
	cd "$out"
	echo "$img_sha  $(basename "$img")"
) > "$out/SHA256SUMS"
manifest_file=$out/$(basename "$img" .img).build-manifest.txt
# The manifest is published beside the image. It names each input by repository and file, not
# by where the build host keeps it: an absolute path there is the builder's home directory.
mf_path() {
	local p=$1 root=${UC_R01_PROJECTS:-$HOME/projects}
	case "$p" in
		"$root"/*) printf '%s' "${p#"$root"/}" ;;
		*) printf '%s' "$(basename -- "$p")" ;;
	esac
}
{
	echo "# build manifest — every input of $(basename "$img"), by sha256 (design-repos.md §3.2, DS3 §8)"
	echo "image            $(basename "$img")"
	echo "image sha256     $img_sha"
	echo "image bytes      $img_size ($size_mb MiB sparse)"
	echo "kernel package   $INPUT_KERNEL_PKG_SHA256  $(mf_path "$kernel_pkg")"
	echo "kernel version   $kernel_ver"
	echo "overlay manifest $INPUT_OVERLAY_MANIFEST_SHA256  $(mf_path "$overlay_repo/files.sha256")"
	if [ -n "$testbed_base" ]; then
		echo "mode             TESTBED — not a release, must never be published (marker /TESTBED-IMAGE)"
		echo "base rootfs      tree $(mf_path "$testbed_base") (laid into p4 before the kernel package and overlay)"
		echo "testbed marker   /TESTBED-IMAGE, dated ${built_utc:-unknown}"
	else
		if [ -n "$rootfs" ]; then
			echo "root filesystem  $(sha256sum -- "$rootfs" | cut -d' ' -f1)  $(mf_path "$rootfs")"
		else
			echo "root filesystem  none — p4 holds the kernel package and the overlay only"
		fi
	fi
	if [ "$bootloader_mode" = embed ]; then
		echo "boot region      $INPUT_BOOTLOADER_SHA256  $(mf_path "$bootloader") (embedded at byte $LAYOUT_BOOTLOADER_OFFSET)"
	else
		echo "boot region      zero-filled (no bootloader embedded; DS3 §1 published form)"
	fi
	echo "dtb variant      $dtb_variant ($dtb_src)"
	echo "dtb sha256       $(sha256sum -- "$WORK/uconsole-r01.dtb" | cut -d' ' -f1)"
	echo "boot.scr sha256  $(sha256sum < "$WORK/boot.scr" | cut -d' ' -f1)"
	echo "cmdline          $cmdline"
	echo "source date      $SOURCE_DATE_EPOCH ($(date -u -d "@$SOURCE_DATE_EPOCH" +%Y-%m-%dT%H:%M:%SZ), from $sde_from)"
	echo "built            $(date -u +%Y-%m-%dT%H:%M:%SZ) on $(uname -sr)"
} > "$manifest_file"
build_ok=1
say "built"
note "$img"
note "$img_size bytes, sha256 $img_sha"
note "manifest $(basename "$manifest_file")"
if [ -n "$testbed_base" ]; then
	note "TESTBED IMAGE — not a release, must never be published (marker /TESTBED-IMAGE)"
fi
echo
echo "verify it: scripts/verify-image.sh --image $img"
