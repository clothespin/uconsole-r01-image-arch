#!/usr/bin/env bash
# verify-image — re-read a built image off the file and check it against the contract.
#
#   scripts/verify-image.sh [--image PATH] [options]
#
# This is the only thing that turns "make-image.sh printed some lines" into evidence: every row
# reads the .img (its MBR, the raw boot region, the mounted p3/p4) and compares what it finds
# against parts/layout.sh, parts/inputs.sh, parts/units.sh, parts/cmdline, the kernel package and
# the overlay's files.sha256. Rows print PASS/FAIL/SKIP with the value they judged, in the same
# shape as the contract's selftest, so a green run can be re-read rather than believed.
#
# exit 0 only when FAIL=0. SKIP is a row that this image cannot answer (no base rootfs, no
# hardware) and never fails a run; that is the contract's own rule, not a convenience. An image
# built with make-image.sh --testbed-base carries /TESTBED-IMAGE and a base rootfs, so the rows that
# are SKIP on the release path (etc-shadow, base-rootfs) are judged here instead — and the mode's
# own contradictions (a marker without a rootfs, a rootfs without a marker) are FAILs of their own.
#
# options mirror make-image.sh: --kernel-pkg --overlay-repo --bootloader --no-bootloader
# --dtb-variant --scratch. Reads the image read-only; needs root for losetup/mount/dumpe2fs.
set -uo pipefail

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=../parts/layout.sh
. "$repo/parts/layout.sh"
# shellcheck source=../parts/inputs.sh
. "$repo/parts/inputs.sh"
# shellcheck source=../parts/units.sh
. "$repo/parts/units.sh"

die() { echo "verify-image: FATAL: $*" >&2; exit 2; }
rows_pass=0 rows_fail=0 rows_skip=0
row() { # <PASS|FAIL|SKIP> <name> <evidence>
	local status=$1 name=$2
	shift 2
	printf '%-4s %-16s %s\n' "$status" "$name" "$*"
	case $status in
		PASS) rows_pass=$((rows_pass + 1)) ;;
		FAIL) rows_fail=$((rows_fail + 1)) ;;
		SKIP) rows_skip=$((rows_skip + 1)) ;;
	esac
}
check() { # <name> <expected> <actual> [context] — one PASS/FAIL from one comparison
	if [ "$2" = "$3" ]; then row PASS "$1" "$3"; else row FAIL "$1" "expected $2, found $3${4:+ ($4)}"; fi
}

# Resolve a symlink chain *inside* a mounted rootfs. A rootfs' links are absolute ('/usr/bin'), so
# readlink -f would follow them out of the tree and judge this host instead of the image.
norm_path() { # /a/b/../c -> /a/c, textually; no filesystem access
	local out="" c
	# splitting on / is the point (SC2086)
	# shellcheck disable=SC2086
	for c in $(printf '%s' "$1" | tr '/' ' '); do
		case "$c" in
			''|.) ;;
			..) out=${out%/*} ;;
			*) out=$out/$c ;;
		esac
	done
	printf '%s\n' "${out:-/}"
}
resolve_in_tree() { # <tree> <absolute path> -> the path inside <tree>, or return 1
	local tree=$1 p hops=0 t
	p=$(norm_path "$2")
	while [ "$hops" -lt 40 ] && [ -L "$tree$p" ]; do
		t=$(readlink -- "$tree$p") || return 1
		case "$t" in
			/*) p=$t ;;
			*) p=$(dirname -- "$p")/$t ;;
		esac
		p=$(norm_path "$p")
		hops=$((hops + 1))
	done
	[ -e "$tree$p" ] || return 1
	printf '%s\n' "$p"
}

kernel_pkg=$(input_default_kernel_pkg)
overlay_repo=$(input_default_overlay_repo)
bootloader_mode=embed
dtb_variant=board
img=""
scratch=${UC_R01_SCRATCH:-${XDG_CACHE_HOME:-$HOME/.cache}/uconsole-r01-image-arch}
while [ $# -gt 0 ]; do
	case "$1" in
		--image) img=${2:?--image needs a path}; shift 2 ;;
		--kernel-pkg) kernel_pkg=${2:?}; shift 2 ;;
		--overlay-repo) overlay_repo=${2:?}; shift 2 ;;
		--bootloader) bootloader_mode=embed; shift 2 ;;
		--no-bootloader) bootloader_mode=zero; shift ;;
		--dtb-variant) dtb_variant=${2:?}; shift 2 ;;
		--scratch) scratch=${2:?}; shift 2 ;;
		-h|--help) sed -n '2,17p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
		*) die "unknown option $1" ;;
	esac
done
case "$dtb_variant" in board) dtb_src=sun20i-d1-clockworkpi-uconsole.dtb ;; bt) dtb_src=sun20i-d1-clockworkpi-uconsole-bt.dtb ;; *) die "--dtb-variant must be board or bt" ;; esac
[ -n "$img" ] || img=$(find "$repo/out" -maxdepth 1 -name 'uconsole-r01-arch-*.img' -printf '%T@ %p\n' 2>/dev/null | sort -n | tail -1 | cut -d' ' -f2-)
[ -n "$img" ] && [ -f "$img" ] || die "no image to verify (--image PATH, or build one first)"
[ -f "$kernel_pkg" ] || die "kernel package not found: $kernel_pkg"
[ -d "$overlay_repo" ] || die "overlay repo not found: $overlay_repo"
if [ "$(id -u)" = 0 ]; then SUDO=""; else SUDO=${SUDO:-sudo -n}; fi
$SUDO true 2>/dev/null || die "needs root for losetup/mount/dumpe2fs and 'sudo -n' is not available"

mkdir -p "$scratch"
WORK=$(mktemp -d "$scratch/verify-$(date +%Y%m%d-%H%M%S)-XXXX")
L=""
cleanup() {
	for m in p4 p3; do $SUDO umount "$WORK/mnt/$m" 2>/dev/null || true; done
	[ -n "$L" ] && $SUDO losetup -d "$L" 2>/dev/null
	rm -rf "$WORK"
}
trap cleanup EXIT
mkdir -p "$WORK/mnt/p2" "$WORK/mnt/p3" "$WORK/mnt/p4"

img_bytes=$(stat -c %s "$img")
img_sha=$(sha256sum "$img" | cut -d' ' -f1)
echo "image   $img"
echo "        $img_bytes bytes, sha256 $img_sha"
echo

# --- evidence already on the host -----------------------------------------------------------------
[ -f "$overlay_repo/files.sha256" ] || die "no files.sha256 in $overlay_repo"
overlay_manifest_sha=$(sha256sum "$overlay_repo/files.sha256" | cut -d' ' -f1)
check overlay-manifest-pin "$INPUT_OVERLAY_MANIFEST_SHA256" "$overlay_manifest_sha" "$overlay_repo/files.sha256"
pkg_sha=$(sha256sum "$kernel_pkg" | cut -d' ' -f1)
check kernel-package-pin "$INPUT_KERNEL_PKG_SHA256" "$pkg_sha" "$(basename "$kernel_pkg")"

# --- 1. partition table ------------------------------------------------------------------------
expected=$(layout_expected "$img_bytes")
actual=$(layout_actual "$img")
if [ "$expected" = "$actual" ]; then
	row PASS layout "$(printf '%s\n' "$actual" | grep -c .) slots == parts/layout.sh: $(printf '%s' "$actual" | tr '\n' ';' | sed 's/; */; /g;s/; $//')"
else
	row FAIL layout "expected [$(printf '%s' "$expected" | tr '\n' ';')] found [$(printf '%s' "$actual" | tr '\n' ';')]"
fi
diskid=$(sfdisk -d "$img" 2>/dev/null | sed -n 's/^label-id: //p')
check disk-id "$LAYOUT_DISK_ID" "${diskid:-none}" "stable PARTUUID prefix"
raw1=$(dd if="$img" bs=1 skip=446 count=16 status=none | tr -d '\0' | wc -c)
check slot-1-empty 0 "$raw1" "p1 must not exist (raw 0..8191 is protected)"

# --- 2. raw boot region ------------------------------------------------------------------------
start=$(( LAYOUT_BOOTLOADER_OFFSET / 512 ))
boot_sha=$(dd if="$img" bs=512 skip="$start" count=$(( INPUT_BOOTLOADER_LEN / 512 )) status=none \
	| sha256sum | cut -d' ' -f1)
if [ "$bootloader_mode" = embed ]; then
	check boot-region "$INPUT_BOOTLOADER_SHA256" "$boot_sha" "bytes $LAYOUT_BOOTLOADER_OFFSET..+$INPUT_BOOTLOADER_LEN"
	magic=$(dd if="$img" bs=1 skip=$(( LAYOUT_BOOTLOADER_OFFSET + 4 )) count=8 status=none)
	check boot-region-magic "eGON.BT0" "$magic"
else
	nonempty=$(dd if="$img" bs=512 skip="$start" count=$(( INPUT_BOOTLOADER_LEN / 512 )) status=none | tr -d '\0' | wc -c)
	if [ "$nonempty" = 0 ]; then
		row PASS boot-region "zero-filled $LAYOUT_BOOTLOADER_OFFSET..32MiB, as the published form requires"
	else
		row FAIL boot-region "$nonempty non-zero bytes in a region that must be empty"
	fi
fi

# --- 3. mount p3/p4 read-only -------------------------------------------------------------------
L=$($SUDO losetup -P -f --show "$img") || die "cannot attach $img"
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -e "${L}p4" ] && break; sleep 0.2; done
[ -e "${L}p4" ] || die "the loop device did not expose its partitions"
$SUDO mount -o ro "${L}p3" "$WORK/mnt/p3" || die "cannot mount p3 read-only"
$SUDO mount -o ro "${L}p4" "$WORK/mnt/p4" || die "cannot mount p4 read-only"
p3=$WORK/mnt/p3 p4=$WORK/mnt/p4

# --- 3a. is this a testbed image, and does p4 hold a rootfs at all? -----------------------------
# Both answers are read off the file (the marker make-image.sh writes, the tree that is there), not
# from how the verifier was called: the image states its own status and this reads it back.
img_name=$(basename "$img")
case "$img_name" in TESTBED-*) named_testbed=1 ;; *) named_testbed=0 ;; esac
testbed=0 has_base=0
[ -f "$p4/etc/shadow" ] || [ -f "$p4/usr/lib/systemd/system/sshd.service" ] && has_base=1
if [ -f "$p4/TESTBED-IMAGE" ]; then
	testbed=1
	marker_built=$($SUDO sed -n 's/^built  *//p' "$p4/TESTBED-IMAGE" | head -1)
	marker_base=$($SUDO sed -n 's/^base tree  *//p' "$p4/TESTBED-IMAGE" | head -1)
	row INFO testbed-marker "/TESTBED-IMAGE present: built ${marker_built:-?}, base tree ${marker_base:-?} — not a release, must never be published"
	[ "$named_testbed" = 1 ] || row FAIL testbed-artefact-name "carries /TESTBED-IMAGE but is named $img_name; a testbed image is named TESTBED-uconsole-r01-arch-<ver>.img"
elif [ "$named_testbed" = 1 ]; then
	row FAIL testbed-marker "named $img_name but has no /TESTBED-IMAGE; the marker is what makes the file state its own status"
else
	row INFO testbed-marker "absent: a release-path image (/TESTBED-IMAGE is written only by make-image.sh --testbed-base)"
fi

# --- 3b. the base rootfs: rows that only an image with one can answer ---------------------------
# These are the rows an image built without a root filesystem SKIPs. With a tree in
# p4 they are judged, and a tree that is a captured card rootfs is judged as what it is: the account
# rule wants root and cpi with the public default passwords, marked expired, and a capture carries
# that card's own password hashes, so those rows FAIL and say why.
if [ "$testbed" = 1 ] && [ "$has_base" = 0 ]; then
	row FAIL testbed-base "a TESTBED image must carry the rootfs it was built around, and p4 has none"
fi
if [ "$has_base" = 1 ]; then
	init_path=$(resolve_in_tree "$p4" /sbin/init)
	if [ -n "${init_path:-}" ] && $SUDO test -x "$p4$init_path"; then
		row PASS sbin-init "/sbin/init -> $init_path, $($SUDO stat -c '%A %s bytes' "$p4$init_path")"
	elif [ -n "${init_path:-}" ]; then
		row FAIL sbin-init "/sbin/init -> $init_path exists but is not executable ($($SUDO stat -c '%A' "$p4$init_path"))"
	else
		row FAIL sbin-init "/sbin/init does not resolve to a file in p4: the image has nothing to exec as PID 1"
	fi

	if [ -f "$p4/etc/shadow" ]; then
		shadow_mode=$($SUDO stat -c '%a' "$p4/etc/shadow")
		# The account rule (decided 2026-11-26): root and cpi have the documented default passwords,
		# and both are marked expired, so the first login has to set a new one. The row names
		# states, never a hash: this output gets pasted into commit messages.
		acct="" acct_bad=""
		for u in root cpi; do
			# the awk program is single-quoted on purpose: $1..$3 are awk's fields (SC2016)
			# shellcheck disable=SC2016
			f=$($SUDO awk -F: -v u="$u" '$1==u{print $2 ":" $3}' "$p4/etc/shadow")
			hash=${f%%:*} lastchg=${f##*:}
			case "$hash" in
				'') acct_bad="$acct_bad $u:absent" ;;
				'!'*|'*'*) acct_bad="$acct_bad $u:locked" ;;
				*) if [ "$lastchg" = 0 ]; then acct="$acct $u:expired"; else acct_bad="$acct_bad $u:password-not-expired"; fi ;;
			esac
		done
		if [ -z "$acct_bad" ]; then
			row PASS etc-shadow "present (mode $shadow_mode);$acct — default passwords the first login must change"
		else
			row FAIL etc-shadow "present (mode $shadow_mode);$acct_bad${acct:+; as wanted:$acct} — the account rule wants root and cpi with a default password marked expired; a captured card rootfs carries the card's own passwords"
		fi
	else
		row FAIL etc-shadow "a p4 holding a rootfs has no /etc/shadow"
	fi

	# A root filesystem unpacked without its extended attributes looks complete and is not: the
	# two programs that give unprivileged users their sub-uid ranges carry file capabilities
	# instead of a setuid bit. Judged only where the tree has them at all.
	if [ -f "$p4/usr/bin/newuidmap" ] && ! $SUDO test -u "$p4/usr/bin/newuidmap"; then
		caps=$($SUDO getcap "$p4/usr/bin/newuidmap" "$p4/usr/bin/newgidmap" 2>/dev/null | sed "s|^$p4||" | tr '\n' ';')
		case "$caps" in
			*cap_setuid*cap_setgid*) row PASS xattrs-kept "file capabilities survived the unpacking: $caps" ;;
			*) row FAIL xattrs-kept "newuidmap/newgidmap have neither a setuid bit nor a file capability (${caps:-none}): the root filesystem was unpacked without its extended attributes" ;;
		esac
	fi

	if [ -f "$p4/etc/hostname" ]; then
		host_name=$($SUDO tr -d '\n' < "$p4/etc/hostname")
		if [ -n "$host_name" ]; then row PASS etc-hostname "present: '$host_name'"; else row FAIL etc-hostname "present but empty"; fi
	else
		row FAIL etc-hostname "missing: nothing names the host a fresh session logs into"
	fi

	# The image contract's `units` row: sshd, iwd, systemd-networkd, systemd-timesyncd. Offline the
	# judgeable form is the enablement symlink, and the row quotes which target directory carries it.
	found="" missing=""
	for u in sshd.service iwd.service systemd-networkd.service systemd-timesyncd.service; do
		link=$(find "$p4/etc/systemd/system" -mindepth 2 \( -path '*.wants/*' -o -path '*.requires/*' \
			-o -path '*.upholds/*' \) -name "$u" -print -quit 2>/dev/null)
		if [ -n "$link" ]; then found="$found $u in $(basename "$(dirname "$link")");"; else missing="$missing $u"; fi
	done
	if [ -z "$missing" ]; then
		row PASS base-units "the contract's base units enabled by the base tree:$found"
	else
		row FAIL base-units "not enabled:$missing (enabled:${found:- none})"
	fi

	# The unit set == parts/units.sh: every unit that file names and this image enables must be one
	# of its enabled entries, and no entry of its must-be-off list may be enabled. Restricted to the
	# units it names — the overlay's own units are reported, not judged.
	declared=$( { printf '%s\n' "$R01_UNITS_ENABLED"; printf '%s\n' "$R01_UNITS_NEVER_ENABLED"; } \
		| sed -e 's/:.*//' -e 's/[[:space:]]//g' | sed '/^$/d' | sort -u)
	declared_on=$(printf '%s\n' "$R01_UNITS_ENABLED" | sed -e 's/:.*//' -e 's/[[:space:]]//g' \
		| sed '/^$/d' | sort -u)
	on_now=$(for d in "$p4"/etc/systemd/system/*.wants "$p4"/etc/systemd/system/*.requires; do
		[ -d "$d" ] || continue
		for l in "$d"/*; do [ -L "$l" ] && basename "$l"; done
	done | sort -u)
	on_declared=$(printf '%s\n' "$on_now" | grep -F -x -f <(printf '%s\n' "$declared"))
	if [ "$on_declared" = "$declared_on" ]; then
		row PASS unit-set "the enabled units parts/units.sh names == its enabled list ($(printf '%s\n' "$declared_on" | wc -l)): $(printf '%s' "$declared_on" | tr '\n' ' ')"
	else
		row FAIL unit-set "parts/units.sh enabled list is [$(printf '%s' "$declared_on" | tr '\n' ' ')]; the image enables [$(printf '%s' "$on_declared" | tr '\n' ' ')] of those"
	fi
	other=$(printf '%s\n' "$on_now" | grep -F -v -x -f <(printf '%s\n' "$declared") | grep -c . || true)
	row INFO units-not-declared "$other enabled units are outside parts/units.sh's remit (the base tree's and the overlay's: sshd, iwd, networkd, …)"
fi

# --- 4. ext4 feature sets (a feature the vendor loader cannot read fails the build) -------------
for p in 3 4; do
	feat=$($SUDO dumpe2fs -h "${L}p$p" 2>/dev/null | sed -n 's/^Filesystem features: *//p')
	bad=""
	for f in orphan_file metadata_csum_seed bigtime encrypt casefold verity project quota bigalloc inline_data ea_inode sparse_super2; do
		case " $feat " in *" $f "*) bad="$bad $f" ;; esac
	done
	if [ -z "$bad" ]; then row PASS "ext4-p$p" "no loader-incompatible feature (has_journal,64bit,metadata_csum,^orphan_file)"
	else row FAIL "ext4-p$p" "incompatible feature(s):$bad"; fi
done

# --- 5. p3: the boot path, nothing else ---------------------------------------------------------
kv=$INPUT_KERNEL_VERSION
[ -f "$p3/boot.scr" ] || die "p3 has no boot.scr"
scr=$(mkimage -l "$p3/boot.scr" 2>&1)
# Modern mkimage prints one "Image Type: RISC-V Linux Script (uncompressed)" line where older ones
# print Architecture/Operating System separately; both carry the same header fields.
scr_ok=0
if printf '%s\n' "$scr" | grep -Eq 'Image Type:[[:space:]]*RISC-V Linux Script' \
	|| { printf '%s\n' "$scr" | grep -Eq 'Architecture:[[:space:]]*RISC-V' \
	     && printf '%s\n' "$scr" | grep -Eq 'Operating System:[[:space:]]*Linux'; }; then
	scr_ok=1
fi
scr_load=$(printf '%s\n' "$scr" | sed -n 's/^Load Address *: //p')
if [ "$scr_ok" = 1 ] && [ "${scr_load:-x}" = 00000000 ]; then
	row PASS p3-boot.scr "u-boot script image, riscv/linux, load address $scr_load"
else
	row FAIL p3-boot.scr "mkimage does not report script/riscv/linux at load 0: $(printf '%s' "$scr" | tr '\n' '|' | cut -c1-300)"
fi
row INFO p3-boot.scr-sha "$(sha256sum < "$p3/boot.scr" | cut -d' ' -f1) $(stat -c %s "$p3/boot.scr") bytes"

[ -f "$p3/vmlinuz-$kv" ] || die "p3 has no vmlinuz-$kv"
mkdir -p "$WORK/pkg"
tar --zstd -xf "$kernel_pkg" -C "$WORK/pkg" --exclude=.PKGINFO --exclude=.MTREE \
	--exclude=.BUILDINFO --exclude=.INSTALL
mk_kern=$(sha256sum "$WORK/pkg/usr/lib/modules/$kv/vmlinuz" | cut -d' ' -f1)
p3_kern=$(sha256sum "$p3/vmlinuz-$kv" | cut -d' ' -f1)
check p3-kernel "$mk_kern" "$p3_kern" "vmlinuz-$kv, $(stat -c %s "$p3/vmlinuz-$kv") bytes"

# ...and that it is a bootable RISC-V Image, not merely the file the package happened to carry. Both
# sides of `p3-kernel` can be wrong together: pkgrel 1 shipped `make image_name`, which is Image.gz
# when CONFIG_KERNEL_GZIP is set, so p3 got a gzip stream that hashed identical to the package's
# vmlinuz and passed that row. u-boot then ran `booti ${kernel_addr_r} - ${fdt_addr_r}` (parts/boot.cmd)
# and RISC-V booti does not decompress: it jumped into a gzip header and the board printed nothing,
# wrote nothing to p4 and never brought up its USB gadget (measured 2026-11-23, gzip -dc of the
# installed file was a valid Image). The RISC-V Image header is magic "RISCV" at offset 0x30.
kern_size=$(stat -c %s "$p3/vmlinuz-$kv")
# od, not strings/grep: this reads the bytes at a fixed offset and nothing else.
head2=$(dd if="$p3/vmlinuz-$kv" bs=1 count=2 status=none | od -An -tx1 | tr -d ' \n')
magic=$(dd if="$p3/vmlinuz-$kv" bs=1 skip=48 count=5 status=none)
if [ "$head2" = 1f8b ]; then
	row FAIL p3-kernel-image "gzip stream at offset 0 (1f 8b): $kern_size bytes, sha256 $p3_kern — booti does not decompress it, p3 needs the raw arch/riscv/boot/Image"
elif [ "$magic" = RISCV ]; then
	row PASS p3-kernel-image "raw RISC-V Image: magic 'RISCV' at 0x30, $kern_size bytes, sha256 $p3_kern"
else
	row FAIL p3-kernel-image "neither a gzip stream nor a RISC-V Image (offset 0x30 is '$(printf '%s' "$magic" | tr -c '[:print:]' '.')', expected 'RISCV'): $kern_size bytes, sha256 $p3_kern"
fi

cmdline=$(grep -v -e '^[[:space:]]*#' -e '^[[:space:]]*$' "$repo/parts/cmdline")
got_cmdline=$(dtc -I dtb -O dts "$p3/uconsole-r01.dtb" 2>/dev/null | sed -n 's/^[[:space:]]*bootargs = "\(.*\)";$/\1/p' | head -1)
check p3-dtb-cmdline "$cmdline" "$got_cmdline" "uconsole-r01.dtb /chosen/bootargs"
row INFO p3-dtb-sha "$(sha256sum < "$p3/uconsole-r01.dtb" | cut -d' ' -f1) from $dtb_src"

stray=$(layout_p3_unexpected "$p3" "$kv")
if [ -z "$stray" ]; then row PASS p3-only-contract-files "boot.scr, vmlinuz-$kv, uconsole-r01.dtb$( [ -f "$p3/uconsole-r01-good.dtb" ] && printf ', uconsole-r01-good.dtb')"
else row FAIL p3-only-contract-files "unexpected: $(printf '%s' "$stray" | tr '\n' ' ')"; fi

# --- 6. p2 ships uconsole.txt and nothing else -------------------------------------------------
# The boot loader's marker channel, and the user's settings file (publish plan D43): the board
# files' template, which sets nothing, so a fresh card is all defaults.
if $SUDO mount -o ro "${L}p2" "$WORK/mnt/p2" 2>/dev/null; then
	entries=$($SUDO find "$WORK/mnt/p2" -mindepth 1 -printf '%P\n' | sort | tr '\n' ' ')
	tpl=$overlay_repo/overlay/usr/share/uconsole-r01/uconsole.txt
	if [ "$entries" != "uconsole.txt " ]; then
		row FAIL p2-contents "expected uconsole.txt alone, found: ${entries:-nothing}"
	elif ! $SUDO cmp -s "$WORK/mnt/p2/uconsole.txt" "$tpl"; then
		row FAIL p2-contents "uconsole.txt differs from the board files' template ($tpl)"
	else
		row PASS p2-contents "uconsole.txt alone, identical to the board files' template ($(stat -c %s "$tpl") bytes, sets nothing: $(grep -c -v -e '^[[:space:]]*#' -e '^[[:space:]]*$' "$tpl") active lines)"
	fi
	$SUDO umount "$WORK/mnt/p2"
else
	row SKIP p2-contents "p2 did not mount read-only"
fi

# --- 7. p4: the kernel package, file by file (hash, not eyeball) --------------------------------
tar --zstd -tf "$kernel_pkg" | grep -v '/$' \
	| grep -v -x -e .PKGINFO -e .MTREE -e .BUILDINFO -e .INSTALL | sort > "$WORK/pkg-list"
pkg_files=$(wc -l < "$WORK/pkg-list")
missing=0 differ=0
while read -r f; do
	if [ ! -f "$p4/$f" ]; then missing=$((missing + 1)); continue; fi
	cmp -s "$WORK/pkg/$f" "$p4/$f" || differ=$((differ + 1))
done < "$WORK/pkg-list"
hash_tree() { ( cd "$1" && xargs -a "$2" -d '\n' sha256sum ) | sort | sha256sum | cut -d' ' -f1; }
pkg_agg=$(hash_tree "$WORK/pkg" "$WORK/pkg-list")
img_agg=$(hash_tree "$p4" "$WORK/pkg-list")
if [ "$missing" = 0 ] && [ "$differ" = 0 ] && [ "$pkg_agg" = "$img_agg" ]; then
	row PASS kernel-installed "$pkg_files/$pkg_files files byte-identical to $(basename "$kernel_pkg"); aggregate sha256 $img_agg"
else
	row FAIL kernel-installed "$missing missing, $differ differing of $pkg_files (package $pkg_agg, image $img_agg)"
fi

# --- 8. the overlay's manifest, verified inside the image ---------------------------------------
tmp=$WORK/manifest
grep -v -e '^[[:space:]]*#' -e '^[[:space:]]*$' "$overlay_repo/files.sha256" > "$tmp"
entries=0 ok=0 bad=""
while read -r sha size mode path; do
	entries=$((entries + 1))
	case "$path" in
		overlay/*) dest=$p4/${path#overlay/} ;;
		firmware/*) dest=$p4/usr/lib/firmware/brcm/${path#firmware/} ;;
		*) bad="$bad $path(unknown-prefix)"; continue ;;
	esac
	if $SUDO test -L "$dest"; then
		# apply-overlay.sh hashes the link target string for a symlink, and links are 0777.
		got_sha=$(printf '%s' "$($SUDO readlink -- "$dest")" | sha256sum | cut -d' ' -f1)
		got_size=$(printf '%s' "$($SUDO readlink -- "$dest")" | wc -c | tr -d ' ')
		got_mode=777
	elif $SUDO test -f "$dest"; then
		got_sha=$($SUDO sha256sum "$dest" | cut -d' ' -f1)
		got_size=$($SUDO stat -c %s "$dest")
		got_mode=$($SUDO stat -c %a "$dest")
	else
		bad="$bad $path(missing)"; continue
	fi
	if [ "$got_sha" = "$sha" ] && [ "$got_size" = "$size" ] \
		&& [ "$(( 8#$got_mode ))" = "$(( 8#$mode ))" ]; then
		ok=$((ok + 1))
	else
		bad="$bad $path($got_sha/$got_size/$got_mode != $sha/$size/$mode)"
	fi
done < "$tmp"
if [ "$ok" = "$entries" ]; then row PASS overlay-installed "$ok/$entries manifest entries verified in p4 (sha256, size, mode)"
else row FAIL overlay-installed "$ok/$entries verified; mismatched:$(printf '%s' "$bad" | cut -c1-400)"; fi

# --- 9. firmware, by hash -----------------------------------------------------------------------
for want in "brcmfmac43456-sdio.bin 585884 7978727a783db09f44de2e87b3348adf0fa0b1c6f85ee093545f94f0e57f180f" \
            "BCM4345C5.hcd 55676 fb9f4ec2df5301bd35f416384e103c012c5983024c49aa72fbbaf90177512caa"; do
	# three fields per line; splitting the line is the point (SC2086)
	# shellcheck disable=SC2086
	set -- $want
	f=$p4/usr/lib/firmware/brcm/$1
	if [ ! -f "$f" ]; then row FAIL "firmware-$1" "missing from p4/usr/lib/firmware/brcm"; continue; fi
	got=$(sha256sum "$f" | cut -d' ' -f1); size=$(stat -c %s "$f")
	if [ "$got" = "$3" ] && [ "$size" = "$2" ]; then row PASS "firmware-$1" "$size bytes, sha256 $got"
	else row FAIL "firmware-$1" "expected $2 bytes / $3, found $size / $got"; fi
done
txt=$p4/usr/lib/firmware/brcm/brcmfmac43456-sdio.clockwork,r-01-uconsole.txt
[ -f "$txt" ] && row INFO firmware-board-file "$(stat -c %s "$txt") bytes, sha256 $(sha256sum < "$txt" | cut -d' ' -f1)"

# --- 10. the console: the kernel's, with the font payload ----------------------------------------
# The panel console is the kernel's: a login on tty1, the Powerline Terminus
# font and its Unicode map set through /etc/vconsole.conf. The two font files arrive with the
# overlay; these rows are the image's own check that it carries the font with a Unicode table and
# not the packaged one without, which is the difference between block glyphs and an inverted "?"
# for every non-ASCII character.
for want in \
	"usr/share/kbd/consolefonts/ter-powerline-v20b-table.psf.gz $INPUT_CONSOLE_FONT_SIZE $INPUT_CONSOLE_FONT_SHA256" \
	"usr/share/kbd/unimaps/ter-powerline-v20b.uni $INPUT_CONSOLE_UNIMAP_SIZE $INPUT_CONSOLE_UNIMAP_SHA256"; do
	# three fields per line; splitting the line is the point (SC2086)
	# shellcheck disable=SC2086
	set -- $want
	f=$p4/$1
	if [ ! -f "$f" ]; then row FAIL "console-${1##*/}" "missing from p4/$1"; continue; fi
	got=$(sha256sum "$f" | cut -d' ' -f1); size=$(stat -c %s "$f")
	if [ "$got" = "$3" ] && [ "$size" = "$2" ]; then
		row PASS "console-${1##*/}" "$size bytes, sha256 $got"
	else
		row FAIL "console-${1##*/}" "expected $2 bytes / $3, found $size / $got"
	fi
done
vc=$p4/etc/vconsole.conf
if [ -f "$vc" ]; then
	check vconsole-font "$INPUT_CONSOLE_VCONSOLE_FONT" "$(grep -m1 '^FONT=' "$vc" | cut -d= -f2-)" "/etc/vconsole.conf"
	check vconsole-unimap "$INPUT_CONSOLE_VCONSOLE_UNIMAP" "$(grep -m1 '^FONT_UNIMAP=' "$vc" | cut -d= -f2-)" "/etc/vconsole.conf"
else
	row FAIL vconsole-font "p4/etc/vconsole.conf missing: the console falls back to the kernel's built-in font"
	row FAIL vconsole-unimap "p4/etc/vconsole.conf missing: no unimap, so every non-ASCII glyph renders as an inverted ?"
fi
# tty1's owner is decided at every boot by the board's console generator, from console= in
# uconsole.txt (publish plan D43): nothing in /etc may enable one, because an enable there wins over
# the file and, with console=kmscon, would give tty1 two owners.
gen=$p4/usr/lib/systemd/system-generators/uconsole-console-generator
tty1=$(for u in getty@tty1.service kmsconvt@tty1.service; do
	[ -L "$p4/etc/systemd/system/getty.target.wants/$u" ] || [ -e "$p4/etc/systemd/system/getty.target.wants/$u" ] && printf '%s ' "$u"
done)
if [ ! -x "$gen" ]; then row FAIL tty1-from-uconsole-txt "the console generator is missing from p4"
elif [ -n "$tty1" ]; then row FAIL tty1-from-uconsole-txt "enabled in /etc, which would win over uconsole.txt: $tty1"
else row PASS tty1-from-uconsole-txt "nothing in /etc enables a login on tty1; the console generator decides it at boot"; fi
# console=kmscon needs kmscon, the font its configuration names and mtools (which reads p2 before
# anything is mounted): all from the base, so an image without one cannot answer.
if [ "$has_base" = 1 ]; then
	miss=""
	for f in usr/bin/kmscon usr/lib/systemd/system/kmsconvt@.service etc/kmscon/kmscon.conf usr/bin/mtype; do
		[ -e "$p4/$f" ] || miss="$miss $f"
	done
	font=$(find "$p4/usr/share/fonts" -name 'CommitMonoNerdFontMono-Regular.*' -print -quit 2>/dev/null)
	[ -n "$font" ] || miss="$miss CommitMonoNerdFontMono-Regular"
	# kmscon.conf asks for the freetype engine, whose module needs libraries the kmscon package only
	# lists as optional: without them kmscon fell back to its built-in unifont, silently
	# (nightly-20261202 on the board).  Every library the module names must be in the image.
	ft=$p4/usr/lib/kmscon/mod-freetype.so
	if [ ! -f "$ft" ]; then miss="$miss usr/lib/kmscon/mod-freetype.so"
	elif ! command -v readelf >/dev/null; then miss="$miss readelf(on this host, to read mod-freetype.so)"
	else
		for lib in $(readelf -d "$ft" | sed -n 's/.*Shared library: \[\(.*\)\]/\1/p'); do
			[ -e "$p4/usr/lib/$lib" ] || miss="$miss $lib(mod-freetype.so)"
		done
	fi
	if [ -z "$miss" ]; then row PASS console-kmscon-option "kmscon, kmsconvt@.service, /etc/kmscon/kmscon.conf, ${font##*/}, every library mod-freetype.so needs and mtype present (console=kmscon works offline)"
	else row FAIL console-kmscon-option "missing:$miss"; fi
else
	row SKIP console-kmscon-option "no base rootfs in p4"
fi
# tty1 must ask for a login: an autologin drop-in is a lab convenience that has been on a card.
auto=$($SUDO grep -rl -i -e '--autologin' "$p4/etc/systemd/system" 2>/dev/null | sed "s|^$p4||" | tr '\n' ' ')
if [ -z "$auto" ]; then row PASS no-autologin "no unit in /etc/systemd/system logs anybody in automatically"
else row FAIL no-autologin "autologin configured in: $auto"; fi

# pacman downloads in a Landlock sandbox: a kernel without Landlock makes every `pacman -Sy` on the
# device fail (nightly-20261202 on the board).  The kernel package's config says whether it has it.
kconf=$p4/usr/lib/modules/$INPUT_KERNEL_VERSION/config
if [ ! -f "$kconf" ]; then row FAIL kernel-landlock "no $INPUT_KERNEL_VERSION config in p4"
elif grep -qx 'CONFIG_SECURITY_LANDLOCK=y' "$kconf"; then row PASS kernel-landlock "CONFIG_SECURITY_LANDLOCK=y: pacman's download sandbox works"
else row FAIL kernel-landlock "the kernel has no Landlock: pacman -Sy fails on the device"; fi

# --- 11. baked kernel version -------------------------------------------------------------------
if [ -f "$p4/usr/lib/uconsole-r01/kernel-version" ]; then
	check kernel-version "$INPUT_KERNEL_VERSION" "$(tr -d '\n' < "$p4/usr/lib/uconsole-r01/kernel-version")"
else
	row FAIL kernel-version "p4/usr/lib/uconsole-r01/kernel-version is missing"
fi

# --- 12. secrets --------------------------------------------------------------------------------
# Every probe here is privileged: a base rootfs carries 0700/0750 directories (/root, /etc/sudoers.d,
# /var/lib/iwd) where an unprivileged find reports "nothing there" and the row would pass on a leak.
leaks=""
n=$($SUDO find "$p4/etc/ssh" -maxdepth 1 -name 'ssh_host_*' 2>/dev/null | wc -l)
[ "$n" = 0 ] || leaks="$leaks $n ssh_host_*"
for f in root/.ssh root/authorized_keys root/.bash_history var/lib/iwd; do
	if $SUDO test -e "$p4/$f"; then
		case "$f" in
			var/lib/iwd) n=$($SUDO find "$p4/$f" -name '*.psk' 2>/dev/null | wc -l); [ "$n" = 0 ] || leaks="$leaks $n iwd-psk" ;;
			*) leaks="$leaks $f" ;;
		esac
	fi
done
n=$($SUDO find "$p4" -name authorized_keys 2>/dev/null | wc -l)
[ "$n" = 0 ] || leaks="$leaks $n authorized_keys"
if $SUDO test -s "$p4/etc/machine-id"; then leaks="$leaks machine-id-populated"; fi
if $SUDO test -f "$p4/etc/shadow"; then
	# The account rule: the only passwords an image may carry are the defaults of root and cpi,
	# both expired.
	# Name the account, never the hash: this output is pasted into commit messages, and a password
	# hash in a commit body is the leak the row exists to prevent.
	# the awk programs are single-quoted on purpose: $1..$3 are awk's fields (SC2016)
	# shellcheck disable=SC2016
	unexpired=$($SUDO awk -F: '$2 ~ /^\$/ && $3 != "0" {printf " %s", $1}' "$p4/etc/shadow")
	[ -z "$unexpired" ] || leaks="$leaks unexpired-password:$unexpired"
	# shellcheck disable=SC2016
	others=$($SUDO awk -F: '$2 ~ /^\$/ && $1 != "root" && $1 != "cpi" {printf " %s", $1}' "$p4/etc/shadow")
	[ -z "$others" ] || leaks="$leaks password-on-another-account:$others"
else
	# 3b judged this row when a base rootfs is present; only a base-less image has nothing to read.
	[ "$has_base" = 1 ] || row SKIP etc-shadow "no base rootfs in this image: there is no /etc/shadow to judge"
fi
# No $HOME/… in any shipped script or unit: these are the files this repo contributes.
for f in "$p4"/etc/systemd/system/uconsole-*.service "$p4"/etc/systemd/system/ssh-host-keys.service \
	"$p4"/usr/local/lib/uconsole-r01/*; do
	[ -f "$f" ] || continue
	grep -q -e '/home/' -e '/root/projects' "$f" && leaks="$leaks home-path-in:${f#"$p4"}"
done
if [ -z "$leaks" ]; then row PASS secrets "no host keys, authorized_keys, /root/.ssh, shell history, *.psk, populated machine-id, password that is not an expired default"
else row FAIL secrets "leaks:$(printf '%s' "$leaks" | cut -c1-400)"; fi

# --- 13. unit enablement (parts/units.sh) ------------------------------------------------------
systemd=$p4/etc/systemd/system
miss=""
for spec in $R01_UNITS_ENABLED; do
	unit=${spec%%:*}
	# An instantiated unit (serial-getty@ttyGS0.service) has no file of its own: its link
	# must point at the @-template.  Requiring a file here was wrong and made the row fail
	# on a correct image (2026-11-23).
	case $unit in
	*@*) : ;;
	*)   [ -f "$systemd/$unit" ] || miss="$miss $unit(missing)" ;;
	esac
	for target in $(printf '%s' "${spec#*:}" | tr ':' ' '); do
		link="$systemd/$target/$unit"
		if [ ! -L "$link" ]; then
			miss="$miss $unit(not-in-$target)"
			continue
		fi
		# Follow the link inside the image, not on the host: an absolute
		# /usr/lib/systemd/system/... target would otherwise be checked against the host.
		dst=$(readlink "$link")
		case $dst in
		/*) resolve="$p4$dst" ;;
		*)  resolve="$(dirname "$link")/$dst" ;;
		esac
		[ -e "$resolve" ] || miss="$miss $unit(dangling->$dst)"
	done
done
[ -z "$miss" ] || row FAIL units-enabled "incomplete:$miss"
[ -n "$miss" ] || row PASS units-enabled "$(printf '%s' "$R01_UNITS_ENABLED" | wc -w) first-boot units enabled in the documented targets"
viol=""
for unit in $R01_UNITS_NEVER_ENABLED; do
	found=$(find "$systemd" -mindepth 2 \( -path '*.wants/*' -o -path '*.requires/*' -o -path '*.upholds/*' \) -name "$unit" 2>/dev/null)
	[ -z "$found" ] || viol="$viol $unit"
done
if [ -z "$viol" ]; then
	row PASS units-quiescent "$(printf '%s' "$R01_UNITS_NEVER_ENABLED" | wc -w) installed-and-off units (4G/GNSS/battery/selftest) have no enablement symlink"
else
	row FAIL units-quiescent "enabled but must be off:$viol"
fi
# serial-getty@ttyS0 has no UART behind it and floods the screen with start timeouts;
# the console is ttyGS0 (USB gadget).  It was enabled in the captured tree (2026-11-22).
if [ -e "$p4/etc/systemd/system/getty.target.wants/serial-getty@ttyS0.service" ]; then
	row FAIL no-ttyS0-getty "getty.target.wants/serial-getty@ttyS0.service is enabled (no UART; console is ttyGS0)"
else
	row PASS no-ttyS0-getty "no serial-getty@ttyS0 enablement (the console is ttyGS0)"
fi
# The login panel has to be in the image and executable, or the console says nothing.
if [ -x "$p4/usr/local/bin/uconsole-status" ] && [ -f "$p4/etc/profile.d/00-uconsole-status.sh" ]; then
	row PASS login-panel "uconsole-status installed, runs at login"
else
	row FAIL login-panel "usr/local/bin/uconsole-status and etc/profile.d/00-uconsole-status.sh must both exist"
fi
# A portable device must not wait for a link at boot: this unit sat for its full timeout and
# then failed on every r01.4 boot.  It has to be masked, not merely disabled.
wo="$p4/etc/systemd/system/systemd-networkd-wait-online.service"
if [ -L "$wo" ] && [ "$(readlink "$wo")" = /dev/null ]; then
	row PASS no-wait-online "systemd-networkd-wait-online masked (boot never waits for a link)"
else
	row FAIL no-wait-online "systemd-networkd-wait-online must be masked to /dev/null in the image"
fi
# Two classes of defect that a captured rootfs brings with it and that only show up on the
# hardware: a script shipped without its executable bit, and a package missing entirely.
# Both were live bugs on the r01.4 card (clatd respawned as 203/EXEC; gpioset "command not
# found").  Only files that are *executed* need the bit: everything under /usr/bin, and anything
# with a shebang.  Data files such as usr/lib/uconsole-r01/kernel-version are read, not run, and a
# previous version of this row failed the build over them.
miss=""
while IFS= read -r f; do
	[ -n "$f" ] || continue
	case "${f#$p4/}" in
	usr/bin/*) ;;
	*) head -c2 "$f" 2>/dev/null | grep -q '#!' || continue ;;
	esac
	[ -x "$f" ] || miss="$miss ${f#$p4/}"
done <<EOF
$(find "$p4/usr/lib/uconsole-r01" "$p4/usr/bin" -maxdepth 1 -type f 2>/dev/null)
EOF
[ -z "$miss" ] || row FAIL exec-bits "not executable in the image:$miss"
[ -n "$miss" ] || row PASS exec-bits "every uconsole-r01/r01-* script is executable in the image"
miss=""
for c in ${R01_REQUIRED_COMMANDS:-gpioset gpioget iw partprobe gpsd gpspipe python3}; do
	found=$(find "$p4/usr/bin" "$p4/usr/sbin" -maxdepth 1 -name "$c" 2>/dev/null | head -1)
	[ -n "$found" ] || miss="$miss $c"
done
[ -z "$miss" ] || row FAIL required-commands "missing from the image:$miss"
[ -n "$miss" ] || row PASS required-commands "every command the stack calls is present (gpioset gpioget iw partprobe gpsd gpspipe python3)"

# Presence of the command is not enough: gpsd was in the r01.4 image but died at
# "libbluetooth.so.3: cannot open shared object file", so the whole GNSS pipeline was dead
# while every file check passed (2026-11-23 23:00).  Check the shared libraries too.
misslib=""
for soname in libbluetooth.so.3 libgpiod.so.3; do
    # the mounted p4 is root-owned; find as the invoking user silently sees nothing
    $SUDO find "$p4/usr/lib" "$p4/lib" -maxdepth 2 -name "$soname*" 2>/dev/null | grep -q . \
        || misslib="$misslib $soname"
done
[ -z "$misslib" ] || row FAIL helper-sonames "not in the image:$misslib"
[ -n "$misslib" ] || row PASS helper-sonames "the helpers' shared libraries present (bluez-libs, libgpiod)"
# The modem's data path is the RNDIS personality (1e0e:9011) and its driver is built in, so usb0
# appears with no initramfs and no modprobe.  The trap: `AT+CUSBPIDSWITCH=9011,1,1` answers OK
# and the device re-enumerates even when CONFIG_USB_NET_RNDIS_HOST is absent - the interface just
# never appears and nothing logs an error.  =m would
# work only if something modprobed it, and nothing does.
kmod="$WORK/pkg/usr/lib/modules/$kv"
if grep -qx 'CONFIG_USB_NET_RNDIS_HOST=y' "$kmod/config" 2>/dev/null \
   && grep -q 'drivers/net/usb/rndis_host\.ko' "$kmod/modules.builtin" 2>/dev/null; then
	row PASS kernel-rndis-host "CONFIG_USB_NET_RNDIS_HOST=y and rndis_host built in: the modem's usb0 can appear"
elif grep -qx 'CONFIG_USB_NET_RNDIS_HOST=m' "$kmod/config" 2>/dev/null; then
	row FAIL kernel-rndis-host "CONFIG_USB_NET_RNDIS_HOST=m: rndis_host is a module and nothing loads it, so usb0 never appears"
else
	row FAIL kernel-rndis-host "CONFIG_USB_NET_RNDIS_HOST is not set: switching the modem to 1e0e:9011 yields no usb0 and no error"
fi
# The three defects the first r01.3 boot showed, each with a row so a regression cannot hide in a
# boot log nobody reads: missing regulatory.db, a vendor module list for a BSP that is not running,
# and the vendor display daemon left enabled.
# regulatory.db has to be reachable at 1.9 s, before p4 is mounted, so the kernel embeds it
# (CONFIG_EXTRA_FIRMWARE).  Accept either location, but require one of them to be real.
if [ -f "$p4/usr/lib/firmware/regulatory.db" ]; then
	row PASS firmware-regulatory "regulatory.db in the rootfs ($(sha256sum "$p4/usr/lib/firmware/regulatory.db" | cut -c1-12))"
elif compgen -G "$p3/usr/lib/modules/*/vmlinuz" >/dev/null && \
	grep -qa regulatory.db "$p3"/usr/lib/modules/*/vmlinuz 2>/dev/null; then
	row PASS firmware-regulatory "regulatory.db embedded in the kernel image"
else
	row FAIL firmware-regulatory "regulatory.db neither in the rootfs nor embedded in the kernel: cfg80211 falls back to the world domain every boot"
fi
vl=""
[ -f "$p4/etc/modules-load.d/20-uconsole-r01.conf" ] && vl="$vl modules-load:20-uconsole-r01"
if find "$p4/etc/systemd/system" -name 'devterm-r01-dispfd-daemon.service' 2>/dev/null | grep -q .; then
	vl="$vl devterm-r01-dispfd-daemon(present)"
fi
if [ -z "$vl" ]; then
	row PASS vendor-leftovers "no vendor module list, vendor display daemon masked"
else
	row FAIL vendor-leftovers "leftovers:$vl"
fi
# The telnet remote shell: never enabled, whichever tree p4 came from (parts/units.sh). On 2323 it
# was an unauthenticated root shell — `busybox telnetd -F -p 2323 -l /bin/login`, no credentials
# needed. The captured card rootfs enables it, so an image
# built on that tree carried it until make-image.sh started stripping it; this is the row that would
# have failed. Counted, not just searched: "none of N" can be re-read, "none" cannot.
enabled_n=$(units_enablement "$p4" | wc -l | tr -d ' ')
telnet_links=$(units_telnet_enablement "$p4")
if [ -z "$telnet_links" ]; then
	row PASS telnet-off "none of the $enabled_n enablement symlinks in p4 is $R01_UNITS_TELNET_GLOB (<target>.wants/.requires/.upholds under /etc/systemd/system and /usr/lib/systemd/system)"
else
	row FAIL telnet-off "enabled: $(printf '%s' "$telnet_links" | sed "s|^$p4||" | tr '\n' ' ')— an unauthenticated root shell on 2323"
fi
row INFO selftest-unit "$([ -f "$systemd/uconsole-selftest.service" ] && echo present || echo absent) (/usr/bin/uconsole-selftest ships from the overlay; it is not built yet)"

# --- 14. what this image cannot answer ----------------------------------------------------------
if [ "$has_base" = 1 ]; then
	row PASS base-rootfs "base rootfs present: sbin-init, etc-shadow, etc-hostname and base-units above judge what that tree is"
else
	row SKIP base-rootfs "no base rootfs in this image: sshd/iwd/networkd enablement, /etc/hostname, /etc/shadow cannot be judged"
fi
row INFO not-covered "never booted, never flashed: boot.scr execution, the vendor u-boot path, grow-rootfs and first boot are unproven here"

echo
if [ "$testbed" = 1 ]; then
	echo "testbed /TESTBED-IMAGE in $img_name: not a release, must never be published"
	echo "        a FAIL above is either the captured rootfs' own credentials (etc-shadow, secrets — the image contract"
	echo "        fails them by design, and that is why this image cannot be one) or a real defect"
fi
echo "rows: PASS=$rows_pass FAIL=$rows_fail SKIP=$rows_skip"
echo "image $img_sha $img_bytes bytes"
if [ "$rows_fail" -ne 0 ]; then echo "VERDICT: FAIL"; exit 1; fi
echo "VERDICT: PASS"
