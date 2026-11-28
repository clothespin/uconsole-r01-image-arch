#!/usr/bin/env bash
# The writer's refusals are the whole feature: a tool that writes the wrong image to the wrong
# device has no undo. This test proves each refusal by pointing the tool at something it must
# refuse, and proves the write path on the only device that cannot be damaged — a loop device over a
# file. No hardware, and no real disk is ever a write target: this host's own disk appears once, as
# a refusal case, and that refusal is checked before dd is reached.
#
#   tests/write-image-test.sh
#
# Needs root for losetup/mount/mkfs (`sudo -n`, as scripts/verify-image.sh does).
set -uo pipefail

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
scratch=${UC_R01_SCRATCH:-${XDG_CACHE_HOME:-$HOME/.cache}/uconsole-r01-image-write-test}
mkdir -p "$scratch" || exit 1
WORK=$(mktemp -d "$scratch/write-image-test-$(date +%Y%m%d-%H%M%S)-XXXX") || exit 1

losetups=()
mounted=""
cleanup() {
	[ -n "$mounted" ] && sudo -n umount "$mounted" 2>/dev/null
	[ -n "$mounted" ] && rmdir "$mounted" 2>/dev/null
	for l in ${losetups[@]+"${losetups[@]}"}; do sudo -n losetup -d "$l" 2>/dev/null; done
	rm -rf "$WORK"
}
trap cleanup EXIT

pass=0 fail=0 skipped=0
ok() { printf 'PASS %-28s %s\n' "$1" "${2:-}"; pass=$((pass + 1)); }
no() { printf 'FAIL %-28s %s\n' "$1" "${2:-}"; fail=$((fail + 1)); }
skip() { printf 'SKIP %-28s %s\n' "$1" "${2:-}"; skipped=$((skipped + 1)); }
# On a failure: the writer's comparisons (each "image / target / ->" block) and the last lines, so a
# run on another host says which comparison failed and with what values.
excerpt() {
	grep -E -- '-> |^  (image|target) |compared|reading back|DIFFERS|REFUSED|FAIL' "$1" | sed 's/^/       /' | tail -20
	tail -3 "$1" | sed 's/^/       | /'
}

# The identity write-image.sh gives a loop device over a regular file: the file, as "file:<path>".
# Every real write below names it with --expect-serial, as a real card would be named by its serial.
loopid() { printf 'file:%s' "$(realpath -e -- "$1")"; }

# 5 GiB, sparse: the writer refuses a target under 4 GiB, so a smaller loop device would only ever
# test that refusal.  Nothing is allocated until written, which here is a few MiB.
# The device is returned in $LOOP, not on stdout.  Called inside a command substitution, as it was
# until 2026-11-28, it ran in a subshell: the registration below was lost and cleanup never
# detached anything, so every run left its loop devices attached (30 found on the build host that
# day, all over deleted files).
mkloop() { # <file> <size> -> the loop device in $LOOP, registered for cleanup
	LOOP=""
	truncate -s "$2" "$1" || return 1
	LOOP=$(sudo -n losetup -f --show "$1") || return 1
	losetups+=("$LOOP")
}

# a real MBR image: random first MiB (so "the first MiB matches" is not a comparison of zeros),
# then an sfdisk table. The name carries no meaning on purpose — the digest is what the tool reads.
img=$WORK/known-good.img
truncate -s 8M "$img"
head -c 1048576 /dev/urandom > "$WORK/first-mib.bin"
dd if="$WORK/first-mib.bin" of="$img" conv=notrunc bs=1M count=1 status=none
printf 'label: dos\nlabel-id: 0x52303141\nstart=2048, size=4096, type=83\n' |
	sfdisk --quiet "$img" >/dev/null 2>&1 || { echo "FATAL: cannot fabricate a test image with sfdisk" >&2; exit 1; }
(cd "$WORK" && sha256sum known-good.img > SHA256SUMS) || exit 1

expect_refuse() { # <name> <refusal key> <cmd...>
	local name=$1 key=$2
	shift 2
	local log=$WORK/$name.log rc
	"$@" >"$log" 2>&1
	rc=$?
	if [ "$rc" != 3 ]; then
		no "$name" "exit $rc, expected 3 (a refusal, before anything is written)"
		excerpt "$log"
		return
	fi
	if ! grep -qF "REFUSED $key:" "$log"; then
		no "$name" "exit 3, but not 'REFUSED $key:'"
		excerpt "$log"
		return
	fi
	ok "$name" "$(grep -m1 "REFUSED $key:" "$log" | sed 's/^write-image: //; s/^mk-card: //')"
}

# 1. the image is checked against SHA256SUMS before anything else, and a wrong digest stops it
mkdir -p "$WORK/bad"
cp "$img" "$WORK/bad/known-good.img"
echo "0000000000000000000000000000000000000000000000000000000000000000  known-good.img" >"$WORK/bad/SHA256SUMS"
expect_refuse digest-corrupt sums-mismatch \
	"$repo/scripts/write-image.sh" --image "$WORK/bad/known-good.img" --target /dev/loop0 --yes

# 2. a file that is not a block device
: >"$WORK/notadisk"
expect_refuse not-a-block-device target-not-block \
	"$repo/scripts/write-image.sh" --image "$img" --target "$WORK/notadisk" --yes

# 3. a mounted device (loop over a file, mounted — nothing here is a real disk)
mloop=""; if mkloop "$WORK/mounted.img" 5G; then mloop=$LOOP; else no mounted-device "cannot create a loop device"; fi
if [ -n "${mloop:-}" ]; then
	sudo -n mkfs.ext4 -q -F "/dev/${mloop##*/}" >/dev/null 2>&1
	mounted=$WORK/mnt
	sudo -n mkdir -p "$mounted"
	if sudo -n mount "$mloop" "$mounted"; then
		expect_refuse mounted-device target-mounted \
			"$repo/scripts/write-image.sh" --image "$img" --target "$mloop" --expect-serial "$(loopid "$WORK/mounted.img")" --yes
		sudo -n umount "$mounted"
		rmdir "$mounted"
		mounted=""
	else
		no mounted-device "cannot mount $mloop"
	fi
fi

# 4. no --yes means no write, on a device that is otherwise perfectly acceptable
nloop=""; if mkloop "$WORK/noconfirm.img" 5G; then nloop=$LOOP; else no no-confirm "cannot create a loop device"; fi
if [ -n "${nloop:-}" ]; then
	expect_refuse no-confirm no-confirm \
		"$repo/scripts/write-image.sh" --image "$img" --target "$nloop"
fi

# 5. this host's own disk: the refusal with no override. The partition case is separate, because
#    "write the whole disk" and "write one partition of it" are different mistakes.
root_src=$(findmnt -n -o SOURCE --target / 2>/dev/null)
case $root_src in
/dev/*)
	base=${root_src##*/}
	if [ -e "/sys/class/block/$base/partition" ]; then
		disk=$(basename "$(dirname "$(realpath -e "/sys/class/block/$base")")")
		expect_refuse partition-refused target-partition \
			"$repo/scripts/write-image.sh" --image "$img" --target "$root_src" --yes
	else
		disk=$base
	fi
	if [ -b "/dev/$disk" ]; then
		# with the disk's own serial, so that the refusal under test is the one that answers
		hserial=$(udevadm info --query=property --name="/dev/$disk" 2>/dev/null | sed -n 's/^ID_SERIAL_SHORT=//p' | head -1)
		expect_refuse host-disk-refused target-system-disk \
			"$repo/scripts/write-image.sh" --image "$img" --target "/dev/$disk" --expect-serial "${hserial:-none}" --yes
	else
		skip host-disk-refused "/dev/$disk is not a block device node here"
	fi
	;;
*) skip partition-refused "/ is not a block device ($root_src)"
	skip host-disk-refused "/ is not a block device ($root_src)" ;;
esac

# 6. --dry-run against the real testbed image: the plan is printed, nothing is written. The backing
#    file of the 5 GiB loop stays empty on disk, which is the measurable claim.
# The writer checks an image against the SHA256SUMS beside it, so the dry run needs a testbed image
# that file still lists; test 8 needs any testbed image at all.
testbed=$(ls "$repo"/out/TESTBED-*.img 2>/dev/null | head -1)
testbed_summed=""
for t in "$repo"/out/TESTBED-*.img; do
	[ -f "$t" ] || continue
	grep -qF "  ${t##*/}" "$repo/out/SHA256SUMS" 2>/dev/null && testbed_summed=$t
done
if [ -n "$testbed_summed" ]; then
	dloop=""; if mkloop "$WORK/dryrun.img" 5G; then dloop=$LOOP; else no testbed-dry-run "cannot create a 5 GiB loop device"; fi
	if [ -n "${dloop:-}" ]; then
		log=$WORK/testbed-dry-run.log
		if "$repo/scripts/write-image.sh" --image "$testbed_summed" --target "$dloop" --dry-run >"$log" 2>&1; then
			used=$(du -k "$WORK/dryrun.img" | cut -f1)
			if ! grep -qF '!! TESTBED IMAGE' "$log"; then
				no testbed-dry-run "no TESTBED warning on stderr"
				excerpt "$log"
			elif ! grep -qF '+ sudo -n dd if=' "$log"; then
				no testbed-dry-run "the dd command it would run is not printed"
				excerpt "$log"
			elif ! grep -qF 'dry run — nothing written' "$log"; then
				no testbed-dry-run "no 'dry run — nothing written' line"
				excerpt "$log"
			elif [ "$used" != 0 ]; then
				no testbed-dry-run "the 5 GiB target uses ${used} KiB after a dry run, expected 0"
			else
				ok testbed-dry-run "$(grep -c '^+' "$log") commands printed, target untouched (${used} KiB used)"
			fi
		else
			no testbed-dry-run "exit $?, expected 0"
			excerpt "$log"
		fi
	fi
else
	skip testbed-dry-run "no out/TESTBED-*.img that out/SHA256SUMS lists, to plan a write of"
fi

# 7. the write path: dd, flush, re-read the first MiB and the table, and say what it compared —
#    then check the target against the image *independently* of the tool's own verdict.
wloop=""; if mkloop "$WORK/write.img" 5G; then wloop=$LOOP; else no writes-and-verifies "cannot create a loop device"; fi
if [ -n "${wloop:-}" ]; then
	log=$WORK/writes-and-verifies.log
	if ! "$repo/scripts/write-image.sh" --image "$img" --target "$wloop" --expect-serial "$(loopid "$WORK/write.img")" --yes >"$log" 2>&1; then
		no writes-and-verifies "exit $?, expected 0"
		excerpt "$log"
	else
		want=$(head -c 1048576 "$img" | sha256sum | cut -d' ' -f1)
		got=$(sudo -n dd if="$wloop" bs=1M count=1 status=none | sha256sum | cut -d' ' -f1)
		if ! grep -qF -- '-> equal' "$log"; then
			no writes-and-verifies "no '-> equal' for the first MiB"
			excerpt "$log"
		elif ! grep -qF -- '-> identical' "$log"; then
			no writes-and-verifies "no '-> identical' for the partition table"
			excerpt "$log"
		elif [ "$want" != "$got" ]; then
			no writes-and-verifies "independent read-back differs: image $want, target $got"
		else
			ok writes-and-verifies "first MiB $got off $wloop (independent of the tool), table identical"
		fi
	fi
fi

# 7b. a target that held a GPT, as a reused card does: after the write nothing of the GPT is left -
#     not the primary header, not the backup in the last sector - and tools see the image's table.
gloop=""; if mkloop "$WORK/gpt.img" 5G; then gloop=$LOOP; else no gpt-signatures-cleared "cannot create a loop device"; fi
if [ -n "${gloop:-}" ]; then
	printf 'label: gpt\nstart=2048, size=204800, type=L\n' | sudo -n sfdisk --quiet "$gloop" >/dev/null 2>&1
	before=$(sudo -n blkid -p -o value -s PTTYPE "$gloop" 2>/dev/null)
	log=$WORK/gpt-signatures-cleared.log
	if [ "$before" != gpt ]; then
		no gpt-signatures-cleared "could not give the loop device a GPT to begin with (PTTYPE '$before')"
	elif ! "$repo/scripts/write-image.sh" --image "$img" --target "$gloop" --expect-serial "$(loopid "$WORK/gpt.img")" --yes >"$log" 2>&1; then
		no gpt-signatures-cleared "exit $?, expected 0"
		excerpt "$log"
	else
		after=$(sudo -n blkid -p -o value -s PTTYPE "$gloop" 2>/dev/null)
		lastsec=$(( $(sudo -n blockdev --getsz "$gloop") - 1 ))
		backup=$(sudo -n dd if="$gloop" bs=512 skip="$lastsec" count=1 status=none | grep -c -a 'EFI PART')
		erased=$(grep -c '(gpt)' "$log")
		if [ "$after" = dos ] && [ "$backup" = 0 ] && [ "$erased" -ge 2 ]; then
			ok gpt-signatures-cleared "GPT before; after: table '$after', no GPT header in the last sector, $erased GPT signatures erased"
		else
			no gpt-signatures-cleared "after: table '$after', GPT header in the last sector: $backup, GPT signatures erased: $erased"
			excerpt "$log"
		fi
	fi
fi

# 8. mk-card: a TESTBED image is not a recovery card, and a dry run writes nothing.
if [ -n "$testbed" ]; then
	expect_refuse mk-card-refuses-testbed image-is-testbed \
		"$repo/scripts/mk-card.sh" --image "$testbed" --target /dev/loop0 --yes
else
	skip mk-card-refuses-testbed "no out/TESTBED-*.img"
fi
if [ -n "${wloop:-}" ]; then
	log=$WORK/mk-card-dry-run.log
	if "$repo/scripts/mk-card.sh" --image "$img" --target "$wloop" --dry-run >"$log" 2>&1 &&
		grep -qF 'recovery checklist' "$log"; then
		ok mk-card-dry-run "write-image plan printed, then the recovery checklist"
	else
		no mk-card-dry-run "exit $?, or no checklist"
		excerpt "$log"
	fi
fi

# 9. mk-card's real write: the card is written (loop device, 8 MiB) and *recorded* — the record is
#    the only part of the recovery path that has state beyond the write, so it is the part worth
#    checking: image name, digest, device, host, and the checklist that follows.
rloop=""; if mkloop "$WORK/record.img" 5G; then rloop=$LOOP; else no mk-card-records-card "cannot create a loop device"; fi
if [ -n "${rloop:-}" ]; then
	log=$WORK/mk-card-records-card.log
	if ! "$repo/scripts/mk-card.sh" --image "$img" --target "$rloop" --expect-serial "$(loopid "$WORK/record.img")" --yes --record-dir "$WORK/rec" >"$log" 2>&1; then
		no mk-card-records-card "exit $?, expected 0"
		excerpt "$log"
	else
		rec=$(ls "$WORK/rec"/card-*.txt 2>/dev/null | head -1)
		want_digest=$(cut -d' ' -f1 "$WORK/SHA256SUMS")
		if [ -z "$rec" ]; then
			no mk-card-records-card "no card record written under $WORK/rec"
			excerpt "$log"
		elif ! grep -qF "image            known-good.img" "$rec"; then
			no mk-card-records-card "the record does not name the image"
			sed 's/^/       /' "$rec"
		elif ! grep -qF "image sha256     $want_digest" "$rec"; then
			no mk-card-records-card "the record's digest is not the image's"
			sed 's/^/       /' "$rec"
		elif ! grep -qF "card             $rloop" "$rec"; then
			no mk-card-records-card "the record does not name the device"
			sed 's/^/       /' "$rec"
		elif ! grep -qF 'recovery checklist' "$log"; then
			no mk-card-records-card "no recovery checklist after the write"
			excerpt "$log"
		else
			ok mk-card-records-card "wrote $rloop and recorded $(basename "$rec"): image, $want_digest, device"
		fi
	fi
fi

printf '\npass=%d fail=%d skip=%d\n' "$pass" "$fail" "$skipped"
[ "$fail" = 0 ]
