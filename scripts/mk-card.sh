#!/usr/bin/env bash
# mk-card — put a known-good image back on a card (the recovery path), then say what to do next.
#
#   scripts/mk-card.sh --target /dev/sdX --image PATH --expect-serial S --yes [--dry-run] [--sums PATH] [--record-dir DIR]
#
# The recovery direction of this repo: something went wrong on the board, and the way back is a card
# that is known to work. There is exactly one writer (scripts/write-image.sh) — every refusal there
# applies here, byte for byte — and this script adds only what "known-good" itself means:
#
#   - a TESTBED-… image is refused. It carries lab credentials (a captured root password hash,
#     /root/.ssh, two iwd profiles) and has never been proven to boot, so it cannot be the card you
#     recover with. To write one deliberately, call scripts/write-image.sh.
#   - on a successful write the card is recorded in out/card-<UTC>.txt (or --record-dir): which image,
#     which digest, which device, which host. The next time someone asks "what is on that card", the
#     answer is a file rather than a memory.
#
# The checklist it prints afterwards is a pointer at the lab tree, not a second copy of it: the
# procedure lives in docs/write-and-recover.md §7, and each step names the file it came from.
set -uo pipefail


# A device name is not an identity (trap 128).  Refuse to write without the disk's
# ID_SERIAL_SHORT, and check it against what the caller expected.
LIBDIR="$(cd "$(dirname "$0")" && pwd)"
if [ -f "$LIBDIR/lib/target-identity.sh" ]; then . "$LIBDIR/lib/target-identity.sh"
else . "$LIBDIR/../../uconsole-r01-image/scripts/lib/target-identity.sh"; fi
prog=mk-card
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

die() { printf '%s: FATAL: %s\n' "$prog" "$*" >&2; exit 2; }
refuse() { printf '%s: REFUSED %s: %s\n' "$prog" "$1" "$2" >&2; exit 3; }

usage() {
	cat >&2 <<'EOF'
usage: mk-card.sh --target /dev/sdX [--image PATH] [--expect-serial S] [--yes] [--dry-run] [--sums PATH] [--record-dir DIR]

  --image PATH      the known-good .img (default: newest out/*.img that is not TESTBED-*)
  --target DEV      whole disk to write
  --expect-serial S the target's own serial (udev ID_SERIAL_SHORT), passed to write-image.sh,
                    which refuses a real write without it
  --yes             required for a real write
  --dry-run         print every command, run none
  --record-dir DIR  where to record the card (default: out/)
EOF
}

image="" sums="" target="" record_dir="" pass_through=()
while [ $# -gt 0 ]; do
	case $1 in
		--image|--sums|--target|--record-dir|--expect-serial)
			[ $# -ge 2 ] || { usage; die "$1 needs a value"; }
			case $1 in
				--image) image=$2 ;;
				--sums) sums=$2 ;;
				--target) target=$2 ;;
				--record-dir) record_dir=$2; shift 2; continue ;;
				--expect-serial) : ;;   # the writer checks it; mk-card only passes it on
			esac
			pass_through+=("$1" "$2")
			shift 2
			;;
		--yes|--dry-run)
			if [ "$1" = --yes ]; then pass_through+=(--yes); else pass_through+=(--dry-run); fi
			shift
			;;
		-h|--help) usage; exit 0 ;;
		*) usage; die "unknown argument: $1" ;;
	esac
done
[ -n "$target" ] || { usage; die "no --target"; }

if [ -z "$image" ]; then
	while IFS= read -r candidate; do
		case ${candidate##*/} in TESTBED-*) continue ;; esac
		image=$candidate
		break
	done < <(ls -t "$repo"/out/*.img 2>/dev/null)
	[ -n "$image" ] || refuse no-known-good-image "no --image and no non-TESTBED out/*.img: there is nothing here that has been shown to work (a recovery card is a release image, or the vendor image you know boots)"
	printf '%s: image (newest known-good in out/): %s\n' "$prog" "$image"
fi
[ -f "$image" ] || refuse image-missing "no such file: $image"
case ${image##*/} in
TESTBED-*)
	refuse image-is-testbed "${image##*/} is a TESTBED image: it carries lab credentials and has never been proven to boot, so it is not a known-good card. If you mean it, scripts/write-image.sh writes it without pretending it is a recovery card"
	;;
esac

# One writer, all of its refusals. Its exit code is this script's.
"$repo/scripts/write-image.sh" ${pass_through[@]+"${pass_through[@]}"}
rc=$?
[ "$rc" = 0 ] || exit "$rc"

# A write without a record is a guess with a card attached.
digest=$(awk -v n="${image##*/}" '{ f = $2; sub(/^\*/, "", f); if (f == n) { print $1; exit } }' \
	"${sums:-$(dirname "$image")/SHA256SUMS}" 2>/dev/null)
stamp=$(date -u +%Y%m%dT%H%M%SZ)
record_dir=${record_dir:-$repo/out}
mkdir -p "$record_dir" || die "cannot create record dir $record_dir"
record="$record_dir/card-$stamp.txt"
case " ${pass_through[*]} " in
*" --dry-run "*)
	printf '%s: dry run — no card record written (nothing was written either)\n' "$prog"
	;;
*)
	{
		printf 'card             %s\n' "$target"
		printf 'image            %s\n' "${image##*/}"
		printf 'image sha256     %s\n' "${digest:-unknown}"
		printf 'written          %s by %s on %s\n' "$(date -u +%FT%TZ)" "$prog" "$(hostname)"
		printf 'note             known-good recovery card; not a testbed image\n'
	} > "$record"
	printf '%s: recorded %s\n' "$prog" "${record#"$repo"/}"
	;;
esac

cat <<'EOF'

recovery checklist — the full procedure is docs/write-and-recover.md §5; each step's source:
  1. card in, power on, watch the USB console:  screen /dev/ttyACM0 115200        (uconsole-r01-arch/docs/06-access.md:7)
     the node renumbers after a re-enumeration — resolve it, do not hard-code it   (uconsole-r01-arch/docs/06-access.md:106-112)
  2. log in as root with the device root password ($R01_PASS in the lab)          (uconsole-r01-arch/docs/07-traps.md:1650)
  3. board wedged but powered: /root/r01-hardreboot.sh on the board               (uconsole-r01-arch/diag/r01-hardreboot.sh,
     it sets sysrq 176 and does s, u, b in that order — never 'b' first)           uconsole-r01-arch/docs/00-status.md:16)
  4. unreachable is not dead: check the address before the card                  (uconsole-r01-arch/docs/07-traps.md #38)
  5. no card boot at all: the D1 comes up as 1f3a:efe8 (FEL) with the card out    (uconsole-r01-arch/docs/09-mainline-bringup.md:187)
EOF
