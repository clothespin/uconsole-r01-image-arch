# The partition table and every size in the image — design-repos.md §4.4: "the single place the
# sizes live, so ci/assert-layout.sh can compare a built image's sfdisk -d against the documented
# table instead of trusting it".
#
# The values are the image contract, docs/design-image.md §1 (DS3). They are the stock ClockworkPi
# geometry, kept verbatim because the vendor u-boot's distro-boot scan and its `distro_bootpart`
# are built around it. Sourced by scripts/make-image.sh (which writes the table) and by
# scripts/verify-image.sh (which re-reads it off the built file).
# shellcheck shell=bash
# These files are fragments: every value is read by the scripts that source them.
# shellcheck disable=SC2034
#
# shellcheck shell=sh

LAYOUT_DISK_ID=0x52303141      # MBR disk id -> every PARTUUID is 52303141-0N, stable across rebuilds

# Raw sectors 0..8191 are protected: boot0 is read from byte 8192, not from 0, so p1 does not exist.
# Sectors 16..65535 (bytes 8192..32 MiB) hold the vendor boot chain and are written by
# scripts/make-image.sh from the --bootloader input, or left zero-filled in a published image.
LAYOUT_BOOTLOADER_OFFSET=8192
LAYOUT_BOOTLOADER_LEN=33546240 # 32 MiB - 8192

# p2 — the marker channel (u-boot can write here but cannot delete, so userspace deletes).
LAYOUT_P2_START=69632
LAYOUT_P2_SECTORS=249856       # 122 MiB
LAYOUT_P2_TYPE=0x0c            # FAT32 LBA, as in the stock table
LAYOUT_P2_BOOTABLE=0
LAYOUT_P2_LABEL=R01_EFI
LAYOUT_P2_FAT_ID=8D267EE3      # pinned FAT serial, same reason as the disk id

# p3 — the boot partition: boot.scr, the kernel, the dtb. u-boot's distro-boot reaches no other.
LAYOUT_P3_START=319488
LAYOUT_P3_SECTORS=1001472      # 489 MiB
LAYOUT_P3_TYPE=0x83
LAYOUT_P3_BOOTABLE=1           # the stock table marks p3 bootable; reproduced, not invented
LAYOUT_P3_LABEL=R01_BOOT

# p4 — the root filesystem, everything from here to 1 MiB short of the end of the file.
LAYOUT_P4_START=1320960
LAYOUT_P4_TYPE=0x83
LAYOUT_P4_BOOTABLE=0
LAYOUT_P4_LABEL=R01_ROOT
LAYOUT_P4_TAIL_SECTORS=2048    # 1 MiB tail, so p4 ends on an alignment boundary

IMAGE_SIZE_MB=${IMAGE_SIZE_MB:-4096}

# Filesystem UUIDs and directory hash seeds, pinned like the disk id: mke2fs draws both at random,
# so without them no two builds of the same tree are the same bytes.  Nothing mounts by UUID
# (/etc/fstab names p3 by label, the kernel finds p4 by PARTUUID), and every card written from one
# image always shared them anyway.
LAYOUT_P3_UUID=52303141-0003-4000-8000-000000000003
LAYOUT_P3_HASH_SEED=52303141-0003-4000-8000-0000000000a3
LAYOUT_P4_UUID=52303141-0004-4000-8000-000000000004
LAYOUT_P4_HASH_SEED=52303141-0004-4000-8000-0000000000a4

# mkfs.ext4 from e2fsprogs 1.47 enables orphan_file and metadata_csum_seed by default. Both are
# read-only-incompatible: the vendor u-boot's ext4fs driver is a 2021 loader, not an ext4
# implementation, and refuses such a filesystem — observed on this board as "backlight on, LCD
# black forever". DS3 §1 requires the build to fail, not warn, if they appear; verify-image.sh
# re-reads the feature list off the built partitions.
LAYOUT_EXT4_COMPAT="-O has_journal,ext_attr,resize_inode,dir_index,filetype,extent,64bit,flex_bg,sparse_super,large_file,huge_file,dir_nlink,extra_isize,metadata_csum,^orphan_file,^metadata_csum_seed,^encrypt,^casefold,^verity,^project,^quota,^bigalloc,^inline_data,^ea_inode,^stable_inodes,^large_dir,^sparse_super2"

# The documented table, as text, for the build transcript and the README.
layout_table() {
	cat <<EOF
region            sectors                       size      type  fs / label
raw 0..8191       8192                          4 MiB     -     protected (p1 does not exist)
raw 8192..32MiB   ${LAYOUT_BOOTLOADER_LEN} bytes                  vendor boot chain
p2                start=${LAYOUT_P2_START} size=${LAYOUT_P2_SECTORS}    122 MiB   ${LAYOUT_P2_TYPE}   vfat ${LAYOUT_P2_LABEL}
p3                start=${LAYOUT_P3_START} size=${LAYOUT_P3_SECTORS}     489 MiB   ${LAYOUT_P3_TYPE}   ext4 ${LAYOUT_P3_LABEL}
p4                start=${LAYOUT_P4_START} size=<image size - start - ${LAYOUT_P4_TAIL_SECTORS}>  ${LAYOUT_P4_TYPE}   ext4 ${LAYOUT_P4_LABEL}
image size        ${IMAGE_SIZE_MB} MiB, MBR disk id ${LAYOUT_DISK_ID}
EOF
}

# The expected (slot, start, sectors, type, bootable) rows for a file of $1 bytes.
layout_expected() {
	total=$(( $1 / 512 ))
	printf '%s %s %s %s %s\n' \
		2 "$LAYOUT_P2_START" "$LAYOUT_P2_SECTORS" "$(printf '%x' "$LAYOUT_P2_TYPE")" "$LAYOUT_P2_BOOTABLE" \
		3 "$LAYOUT_P3_START" "$LAYOUT_P3_SECTORS" "$(printf '%x' "$LAYOUT_P3_TYPE")" "$LAYOUT_P3_BOOTABLE" \
		4 "$LAYOUT_P4_START" "$(( total - LAYOUT_P4_START - LAYOUT_P4_TAIL_SECTORS ))" \
		"$(printf '%x' "$LAYOUT_P4_TYPE")" "$LAYOUT_P4_BOOTABLE"
}

# What is in the built file, in the same shape: parses `sfdisk -d`.
layout_actual() {
	sfdisk -d "$1" 2>/dev/null | awk '
		/ : start=/ {
			slot = $1; sub(/.*[^0-9]/, "", slot)
			line = $0; start = ""; size = ""; type = ""; boot = 0
			if (match(line, /start=[ ]*[0-9]+/)) { s = substr(line, RSTART, RLENGTH); gsub(/[^0-9]/, "", s); start = s }
			if (match(line, /size=[ ]*[0-9]+/))  { s = substr(line, RSTART, RLENGTH); gsub(/[^0-9]/, "", s); size = s }
			if (match(line, /type=[ ]*[0-9a-fA-F]+/)) { s = substr(line, RSTART, RLENGTH); sub(/type=[ ]*/, "", s); type = s }
			if (line ~ /bootable/) boot = 1
			printf "%s %s %s %s %s\n", slot, start, size, type, boot
		}'
}

# DS3 §2 says p3 carries the boot path and nothing else. Which names are the boot path is a rule,
# not a per-caller judgement, so it lives here and both the builder's printout and the verifier's
# stray check read it. Prints the unexpected entry names of directory $1 (kernel version $2);
# empty output means p3 is exactly the contract's set.
layout_p3_unexpected() {
	local dir=$1 kv=$2 name
	for name in $(find "$dir" -mindepth 1 -maxdepth 1 -printf '%f\n' | sort); do
		case "$name" in
			boot.scr|'lost+found'|uconsole-r01.dtb|uconsole-r01-good.dtb) ;;
			"vmlinuz-$kv"|"config-$kv"|"System.map-$kv") ;;
			*) printf '%s\n' "$name" ;;
		esac
	done
}
