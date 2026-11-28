#!/usr/bin/env bash
# write-image — put a built image on a removable disk, after proving it is the right image.
#
#   scripts/write-image.sh --target /dev/sdX --yes [options]
#
#   --image PATH    the .img to write (default: the newest out/*.img, and it says which)
#   --sums PATH     the SHA256SUMS to check it against (default: <image dir>/SHA256SUMS)
#   --target DEV    the whole disk to write, e.g. /dev/sdb or /dev/mmcblk0
#   --yes           required for a real write; without it the tool qualifies and stops
#   --dry-run       qualify everything, print every command it would run, run none of them
#
# This is the dangerous half of this repo, so every rule is checked before a byte is written and
# every refusal prints the value it judged:
#
#   1. The image must be the one a SHA256SUMS *next to it* names, and that digest must match the
#      file's. The name is not a rule: a release image and a TESTBED-… image go through the same
#      tool, and a name SHA256SUMS does not list is refused by the digest check, not by a pattern.
#   2. The target must be a whole disk — not a partition of one (a card is written as /dev/sdb,
#      never /dev/sdb1), not mounted, not swap, not the disk this host is running from, and
#      removable per /sys/block/<dev>/removable. There is no override for the running-system
#      check, and none for a partition: the answer there is the whole disk or nothing.
#   3. No write without --yes. dd is never handed a device this script did not classify itself.
#
# After writing it re-reads the target: the first MiB with O_DIRECT (so the bytes come from the
# device, not the page cache) and the partition table with sfdisk, printing both sides of each
# comparison. Exit 1 if either differs.
#
# exit 0 wrote and verified (or printed the --dry-run plan); 3 refused, nothing written;
# 2 the tool could not run at all; 1 written but the read-back did not match.
#
# A TESTBED-… image carries lab credentials (a captured root password hash, /root/.ssh, two iwd
# profiles). Writing it to a card is a lab operation; the warning is printed before anything else.
set -uo pipefail

prog=write-image

die() { printf '%s: FATAL: %s\n' "$prog" "$*" >&2; exit 2; }
refuse() { printf '%s: REFUSED %s: %s\n' "$prog" "$1" "$2" >&2; exit 3; }
fail() { printf '%s: FAIL %s: %s\n' "$prog" "$1" "$2" >&2; exit 1; }
say() { printf '%s\n' "$*"; }

usage() {
	cat >&2 <<'EOF'
usage: write-image.sh --target /dev/sdX [--yes] [--image PATH] [--sums PATH] [--dry-run]

  --image PATH   image to write (default: newest out/*.img)
  --sums PATH    SHA256SUMS to check it against (default: <image dir>/SHA256SUMS)
  --target DEV   whole disk to write (e.g. /dev/sdb, /dev/mmcblk0)
  --expect-serial S
                 the target's own serial (udev ID_SERIAL_SHORT) — required for a real write
  --show         print what the target is and stop (no write)
  --yes          required for a real write
  --dry-run      print every command, run none (the digest is still checked: it is a read)
EOF
}

image="" sums="" target="" yes=0 dry_run=0 expect_serial="" show_only=0
while [ $# -gt 0 ]; do
	case $1 in
		--image|--sums|--target)
			[ $# -ge 2 ] || { usage; die "$1 needs a value"; }
			case $1 in
				--image) image=$2 ;;
				--sums) sums=$2 ;;
				--target) target=$2 ;;
			esac
			shift 2
			;;
		--expect-serial) expect_serial=$2; shift 2 ;;
		--show) show_only=1; shift ;;
		--yes) yes=1; shift ;;
		--dry-run) dry_run=1; shift ;;
		-h|--help) usage; exit 0 ;;
		*) usage; die "unknown argument: $1" ;;
	esac
done
[ -n "$target" ] || { usage; die "no --target"; }

# --- the image, and the digest that decides whether it may be written -----------------------------

if [ -z "$image" ]; then
	repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
	image=$(ls -t "$repo"/out/*.img 2>/dev/null | head -1)
	[ -n "$image" ] || die "no --image and no out/*.img to default to"
	say "$prog: image (newest in out/): $image"
fi
[ -f "$image" ] || refuse image-missing "no such file: $image"
img_name=${image##*/}
img_dir=${image%/*}
[ "$img_dir" = "$image" ] && img_dir=.
img_bytes=$(stat -c %s -- "$image" 2>/dev/null) || die "cannot stat $image"

# The warning comes first, so it is on screen even when a later check refuses.
case $img_name in
TESTBED-*)
	printf '%s\n' \
		"!! TESTBED IMAGE — $img_name carries lab credentials (captured root password hash," \
		"!! /root/.ssh, two iwd profiles). It must never be published, shared, or handed to" \
		"!! anyone, and this card must not leave the lab. Lab operation only." >&2
	;;
esac

if [ -z "$sums" ]; then
	for candidate in "$img_dir/SHA256SUMS" "$image.sha256"; do
		if [ -f "$candidate" ]; then sums=$candidate; break; fi
	done
	[ -n "$sums" ] || refuse sums-missing \
		"no SHA256SUMS next to $image (looked for $img_dir/SHA256SUMS and $image.sha256); a write needs a digest to compare, so there is nothing to check this image against"
fi
[ -f "$sums" ] || refuse sums-missing "no such file: $sums"

want=$(awk -v n="$img_name" '{ f = $2; sub(/^\*/, "", f); if (f == n) { print $1; exit } }' "$sums")
[ -n "$want" ] || refuse sums-no-entry "$sums has no entry for $img_name"

say "$prog: hashing $image ($((img_bytes / 1048576)) MiB) — read-only, and the check that decides"
got=$(sha256sum -- "$image" | cut -d' ' -f1) || die "sha256sum failed on $image"
if [ "$got" != "$want" ]; then
	refuse sums-mismatch "digest mismatch for $img_name: $sums says $want, the file has $got"
fi
say "$prog: digest  $got  matches $sums"

# --- the target ----------------------------------------------------------------------------------

tname=${target##*/}
[ -e "$target" ] || refuse target-missing "no such device: $target"
if [ ! -b "$target" ]; then
	kind=$(stat -c %F -- "$target" 2>/dev/null || echo unknown)
	refuse target-not-block "$target is a $kind, not a block device"
fi

# whole disk: a partition name is a refusal, not a wish to be confirmed
parent_disk() { # /sys/class/block/<partition> -> the whole-disk name
	local dir
	dir=$(dirname "$(realpath -e "/sys/class/block/$1" 2>/dev/null)") || return 1
	basename "$dir"
}
if [ -e "/sys/class/block/$tname/partition" ]; then
	partno=$(cat "/sys/class/block/$tname/partition")
	disk=$(parent_disk "$tname") || disk=?
	refuse target-partition "$target is partition $partno of $disk; a card is written as a whole disk ($disk), never as one of its partitions"
fi
if [ ! -e "/sys/block/$tname" ]; then
	case $tname in
		sd[a-z]*|nvme[0-9]*n[0-9]*|mmcblk[0-9]*|loop[0-9]*|vd[a-z]*) : ;;
		*) refuse target-not-whole-disk "cannot classify $target as a whole disk (no /sys/block/$tname)" ;;
	esac
fi

# --- identity ------------------------------------------------------------------------------------
# A device name is not an identity.  On 2026-11-24 /dev/sdc was the operator's SanDisk USB stick
# while the card reader (/dev/sdb) held no card at all; the stick still carried the labels this
# tool had written to the *card* the day before, so checking labels was circular and the stick was
# overwritten.  The serial is the one property the device reports that nothing here wrote, so it is
# what decides.  Everything is printed before the write so a wrong target is visible, not inferred.
# A loop device over a regular file has no serial of its own; its identity is that file, printed as
# "file:<path>".  A loop device over a block device gets none, so a real write to it is refused: it
# would write the disk underneath.
dev_serial() {
	case $1 in
	loop[0-9]*)
		local back; back=$(cat "/sys/block/$1/loop/backing_file" 2>/dev/null)
		[ -n "$back" ] && [ -f "$back" ] && [ ! -b "$back" ] && printf 'file:%s\n' "$(realpath -e -- "$back")"
		return 0 ;;
	esac
	cat "/sys/block/$1/serial" 2>/dev/null || \
		udevadm info --query=property --name="/dev/$1" 2>/dev/null | sed -n 's/^ID_SERIAL_SHORT=//p' | head -1
}
dev_model() { sed 's/ *$//' "/sys/block/$1/device/model" 2>/dev/null; }
dev_gib() { printf '%s' $(( $(cat "/sys/block/$1/size" 2>/dev/null || echo 0) / 2097152 )); }

t_serial=$(dev_serial "$tname")
t_model=$(dev_model "$tname")
t_gib=$(dev_gib "$tname")
cat >&2 <<EOF
write-image: target identity
   device : $target
   model  : ${t_model:-(unknown)}
   serial : ${t_serial:-(none reported)}
   size   : ${t_gib} GiB
   now on : $(lsblk -no LABEL "$target" 2>/dev/null | sed '/^$/d' | tr '\n' ' ' || true)
EOF
[ "$t_gib" -ge 4 ] || refuse target-too-small "$target reports ${t_gib} GiB; the image alone is 4 GiB and a card must hold it plus slack"
[ "$show_only" = 1 ] && { echo "write-image: --show given, nothing written"; exit 0; }
if [ "$yes" = 1 ] && [ -z "$expect_serial" ]; then
	refuse expect-serial-missing "refusing to write without --expect-serial: pass the serial printed above once you have confirmed it is the card (a device name is not an identity)"
fi
if [ -n "$expect_serial" ] && [ "$t_serial" != "$expect_serial" ]; then
	refuse target-serial-mismatch "$target reports serial '${t_serial:-(none)}' but --expect-serial is '$expect_serial' — this is not the card"
fi

if [ "$(id -u)" = 0 ]; then SUDO=""; else SUDO=${SUDO:-sudo -n}; fi
$SUDO true 2>/dev/null || die "writing needs root (dd/blockdev) and '$SUDO' is not available"

# A card that cannot be read is not a card that can be written.  The 59 GB card on 2026-11-24
# reported its full size from CSD while every read of sector 0 failed with "Unrecovered read
# error", so the write ran for over a minute and only the read-back discovered the truth.
# Read the first and last MiB before touching anything.
for probe_at in 0 $(( $(cat "/sys/block/$tname/size" 2>/dev/null || echo 0) - 2048 )); do
	[ "$probe_at" -ge 0 ] || continue
	$SUDO dd if="$target" bs=512 skip="$probe_at" count=2048 of=/dev/null status=none 2>/dev/null \
		|| refuse target-unreadable "$target cannot be read at sector $probe_at (I/O error): the card is failing, use another one"
done
say "$prog: pre-flight read ok (first and last MiB readable)"

if [ "$(realpath -e -- "$target")" = "$(realpath -e -- "$image")" ]; then
	refuse target-is-image "$target is the image being written"
fi

# the disk this host is running from — first, because it is the refusal with no override, and it
# explains the mount that would otherwise be reported as merely "mounted". Only the boot-critical
# mountpoints count: a loop device mounted on a scratch directory is not this host's root disk.
system_disk_of() { # <mountpoint> -> whole-disk name, or nothing when it is not a block device
	local src sname
	src=$(findmnt -n -o SOURCE --target "$1" 2>/dev/null) || return 0
	case $src in /dev/*) : ;; *) return 0 ;; esac
	sname=${src##*/}
	if [ -e "/sys/class/block/$sname/partition" ]; then parent_disk "$sname"; else printf '%s\n' "$sname"; fi
}
system_mnts=""
for sys_mnt in / /boot /usr /var /home; do
	[ -d "$sys_mnt" ] || continue
	[ "$(system_disk_of "$sys_mnt")" = "$tname" ] && system_mnts="$system_mnts $sys_mnt"
done
if [ -n "$system_mnts" ]; then
	refuse target-system-disk "$target is the disk this host is running from (it carries$system_mnts); there is no override for this one"
fi

# mounted, or an active swap device — checked over the disk *and* every partition of it
devs=$(cat "/sys/class/block/$tname/dev" 2>/dev/null)
for p in /sys/class/block/"$tname"/"$tname"*/dev; do
	[ -f "$p" ] && devs="$devs $(cat "$p")"
done
for id in $devs; do
	mnt=$(awk -v id="$id" '$3 == id { print $5; exit }' /proc/self/mountinfo 2>/dev/null)
	[ -n "$mnt" ] && refuse target-mounted "$target ($id) is mounted on $mnt; unmount it first"
done
if awk -v t="$target" '$1 == t || $1 ~ ("^" t "p?[0-9]+$") { found = 1 } END { exit !found }' /proc/swaps 2>/dev/null; then
	refuse target-mounted "$target (or a partition of it) is an active swap device; swapoff it first"
fi

target_bytes=$($SUDO blockdev --getsize64 "$target" 2>/dev/null) || die "cannot read the size of $target (blockdev --getsize64)"
if [ "$target_bytes" -lt "$img_bytes" ]; then
	refuse target-too-small "$target holds $target_bytes B, the image is $img_bytes B; this would write a truncated card"
fi

# removable: /sys/block/<dev>/removable, and the device's model when the driver offers one. A loop
# device is a file, not a disk — nothing can be lost by writing one, so it counts as removable.
rem=$(cat "/sys/block/$tname/removable" 2>/dev/null)
model=$(cat "/sys/block/$tname/device/model" 2>/dev/null)
case $tname in
loop*) rem=1; model=${model:-a loop device (a file, not a disk)} ;;
esac
say "$prog: target $target  whole disk $tname, removable=${rem:-unknown}, model=${model:-unknown}, $((target_bytes / 1048576)) MiB"
if [ "${rem:-}" != 1 ]; then
	refuse target-not-removable "$target reports removable=${rem:-unknown} (model ${model:-unknown}): this tool only writes removable media, and refuses to guess about fixed disks"
fi

# --- what is about to happen ---------------------------------------------------------------------

say "$prog: will write $img_name -> $target, destroying whatever is on $target"
if [ "$dry_run" != 1 ] && [ "$yes" != 1 ]; then
	refuse no-confirm "not writing without --yes (nothing has been written); --dry-run prints the plan instead"
fi

scratch=${UC_R01_SCRATCH:-$HOME/projects/.scratch}
mkdir -p "$scratch" || die "cannot create scratch dir $scratch"
WORK=$(mktemp -d "$scratch/write-image-$(date +%Y%m%d-%H%M%S)-XXXX") || die "mktemp failed"
trap 'rm -rf "$WORK"' EXIT

# run: print the command shell-quoted, then run it — unless this is a dry run, where it only prints.
run() {
	printf '+'
	printf ' %q' "$@"
	printf '\n'
	[ "$dry_run" = 1 ] && return 0
	"$@"
}

# run_sh: the same for a command that needs a redirection, composed at the call site with %q.
run_sh() {
	printf '+ %s\n' "$1"
	[ "$dry_run" = 1 ] && return 0
	sh -c "$1"
}

# --- clear what the target held before --------------------------------------------------------
# The image covers the target's first 4 GiB and nothing past them.  A card that held a GPT keeps the
# backup GPT header in its last sector, and a filesystem that started past 4 GiB keeps its
# superblock; a partition tool that finds either later (the opt-in grow step runs sfdisk on this
# card) can take the stale table for the real one.  Seen on 2026-11-28: a reused 64 GB card carried
# a GPT whose backup header sat at 59.6 GiB.  wipefs erases only the signatures it finds - a few
# bytes each - and names every one it erased.
for p in /sys/class/block/"$tname"/"$tname"*; do
	[ -e "$p/partition" ] && run $SUDO wipefs -a "/dev/${p##*/}"
done
run $SUDO wipefs -a "$target"

# --- write ---------------------------------------------------------------------------------------

# dd with conv=fsync, not a guessed device: $target has been through every check above.
run $SUDO dd if="$image" of="$target" bs=4M conv=fsync status=progress
run $SUDO blockdev --flushbufs "$target"

# --- verify: re-read the target -------------------------------------------------------------------

head_bytes=1048576
# The read-backs do not use O_DIRECT.  `blockdev --flushbufs` (above, and again before the full
# read) drops this host's cached copy of the device, so a plain read comes from the device.
# O_DIRECT was the earlier way and is not portable: the dd of Ubuntu 26.04 (uutils) fails every
# direct read of a loop device with "IO error: Invalid input" (GitHub's runner, 2026-11-28), which
# made a correct write look like a failed one.  head(1) reads the same in every coreutils.
run_sh "$SUDO head -c $head_bytes $(printf %q "$target") > $(printf %q "$WORK/target-head")"
run_sh "head -c $head_bytes $(printf %q "$image") > $(printf %q "$WORK/image-head")"
run_sh "$SUDO sfdisk -d $(printf %q "$target") > $(printf %q "$WORK/target.table")"
run_sh "sfdisk -d $(printf %q "$image") > $(printf %q "$WORK/image.table")"

if [ "$dry_run" = 1 ]; then
	say "$prog: dry run — nothing written, nothing read back; $target untouched"
	exit 0
fi

# normalise both tables: drop the '# partition table of …' header sfdisk may print and the device
# name, keep slot/start/size/type/bootable. Same shape as parts/layout.sh's layout_actual().
normalise_table() {
	awk '
		/^device:/ { next }
		/^#/ { next }
		/ : / {
			name = $1
			slot = name
			sub(/^.*[^0-9]/, "", slot)
			$1 = "slot" slot
		}
		{ print }
	' "$1"
}

status=0
# A read-back that returns fewer bytes than were asked for is a failed read, not differing data,
# and is reported as one, with the reader's own error.  Seen on GitHub's runner, 2026-11-28: every
# `dd iflag=direct` of a loop device returned nothing (uutils dd), so the read-back compared the image with the empty string's
# digest while the partition table, read without O_DIRECT, was identical.
head_got=$(stat -c %s "$WORK/target-head" 2>/dev/null || echo 0)
if [ "$head_got" != "$head_bytes" ]; then
	say "$prog: READ FAILED: the first-MiB read of $target returned $head_got of $head_bytes bytes"
	status=1
fi
target_head=$(sha256sum "$WORK/target-head" | cut -d' ' -f1)
image_head=$(sha256sum "$WORK/image-head" | cut -d' ' -f1)
say "$prog: compared the first $head_bytes B of the target with the image (read after blockdev --flushbufs, so these bytes came from the device)"
say "  image  first $head_bytes B  $image_head"
say "  target first $head_bytes B  $target_head"
if [ "$target_head" = "$image_head" ]; then
	say "  -> equal"
else
	say "  -> DIFFERS"
	status=1
fi

# The whole image, read back from the device.  The first MiB is not enough: on 2026-11-24 a 40 KiB
# range 2 GB into p4 landed 64 KiB away from where it was written, with no I/O error logged on
# either side, and the first-MiB check above passed.  Only a full read-back found it.
say "$prog: reading back all $((img_bytes / 1048576)) MiB of the target (after blockdev --flushbufs)"
$SUDO blockdev --flushbufs "$target"
image_sum=$(sha256sum < "$image" | cut -d' ' -f1)
target_sum=$($SUDO head -c "$img_bytes" "$target" 2>"$WORK/readback.err" \
	| tee >(wc -c > "$WORK/readback.bytes") | sha256sum | cut -d' ' -f1)
wait
read_got=$(cat "$WORK/readback.bytes" 2>/dev/null || echo 0)
say "  image  $image_sum"
say "  target $target_sum"
if [ "$read_got" != "$img_bytes" ]; then
	say "  -> READ FAILED: $read_got of $img_bytes bytes came back; the read said: $(head -c 300 "$WORK/readback.err" | tr '\n' ' ')"
	status=1
elif [ "$target_sum" = "$image_sum" ]; then
	say "  -> equal"
else
	say "  -> DIFFERS; first difference: $($SUDO cmp -n "$img_bytes" -- "$image" "$target" 2>&1 | head -1)"
	status=1
fi

normalise_table "$WORK/target.table" > "$WORK/target.norm"
normalise_table "$WORK/image.table" > "$WORK/image.norm"
say "$prog: compared the partition table (sfdisk -d, device names stripped to slot numbers)"
say "  target  image"
paste -d'|' "$WORK/target.norm" "$WORK/image.norm" | awk -F'|' '{ printf "  %-58s %s\n", $1, $2 }'
if cmp -s "$WORK/target.norm" "$WORK/image.norm"; then
	say "  -> identical"
else
	say "  -> DIFFERS"
	diff -u "$WORK/image.norm" "$WORK/target.norm" | sed 's/^/     /'
	status=1
fi

if [ "$status" != 0 ]; then
	fail readback "the target does not hold the image that was written; do not boot it — re-run the write"
fi
say "$prog: WROTE and VERIFIED $target <- $img_name ($((img_bytes / 1048576)) MiB)"
case $img_name in
TESTBED-*) say "$prog: reminder — this card holds a TESTBED image: lab credentials, never published, never shared" ;;
esac
