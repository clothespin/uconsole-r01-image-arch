#!/usr/bin/env bash
# The build's failure mode is the test that matters most: every input is declared by sha256 and a
# missing or substituted one must stop the build loudly, before a byte is written. A build that
# warns and carries on produces an image that flashes and does not boot, and nobody looks at stderr.
#
#   tests/run-tests.sh
#
# Needs no root: these cases must fail during input verification, which happens before losetup.
set -uo pipefail

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=../parts/inputs.sh
. "$repo/parts/inputs.sh"

scratch=${UC_R01_SCRATCH:-$HOME/projects/.scratch/r4a}
mkdir -p "$scratch"
WORK=$(mktemp -d "$scratch/tests-$(date +%Y%m%d-%H%M%S)-XXXX")
trap 'rm -rf "$WORK"' EXIT
out=$WORK/out
mkdir -p "$out"

pass=0 fail=0
ok() { printf 'PASS %-28s %s\n' "$1" "${2:-}"; pass=$((pass + 1)); }
no() { printf 'FAIL %-28s %s\n' "$1" "${2:-}"; fail=$((fail + 1)); }

# expect_fatal <name> <expected text in stderr> <args...>
expect_fatal() {
	local name=$1 want=$2
	shift 2
	local log=$WORK/$name.log rc
	"$repo/scripts/make-image.sh" --out "$out" --scratch "$WORK/work" "$@" >"$log" 2>&1
	rc=$?
	if [ "$rc" != 3 ]; then
		no "$name" "exit $rc, expected 3 (no input verification happened)"
		sed 's/^/       /' "$log" | tail -5
		return
	fi
	if ! grep -qF -- "$want" "$log"; then
		no "$name" "exit 3 but stderr does not say '$want'"
		sed 's/^/       /' "$log" | tail -5
		return
	fi
	if ls "$out"/*.img >/dev/null 2>&1; then
		no "$name" "wrote an image anyway"
		return
	fi
	ok "$name" "$(grep -m1 'FATAL: required input' "$log" | sed 's/^FATAL: required input missing or not the pinned content: //') -> exit 3, no image"
}

# 0. the default inputs really do resolve and verify: otherwise the cases below prove nothing.
if "$repo/scripts/make-image.sh" --check-inputs --scratch "$WORK/work" >"$WORK/check.log" 2>&1; then
	ok "inputs-resolve" "$(grep -c . "$WORK/check.log") lines of table, exit 0"
else
	no "inputs-resolve" "the pinned default inputs do not verify on this host"
	sed 's/^/       /' "$WORK/check.log" | tail -5
	exit 1
fi

# 1. kernel package absent.
expect_fatal kernel-package-missing "kernel package (E2)" --kernel-pkg "$WORK/nope.pkg.tar.zst"

# 2. kernel package present but not the pinned bytes.
printf 'not a kernel package\n' > "$WORK/impostor.pkg.tar.zst"
expect_fatal kernel-package-substituted "not the pinned content: kernel package (E2)" \
	--kernel-pkg "$WORK/impostor.pkg.tar.zst"

# 3. overlay repo absent (a checkout at another commit behaves the same way: files.sha256 differs).
expect_fatal overlay-missing "rootfs overlay (E3)" --overlay-repo "$WORK/no-rootfs-repo"

# 4. bootloader absent — D15's region is required unless --no-bootloader says the published form.
expect_fatal bootloader-missing "vendor boot region (D15)" --bootloader "$WORK/no-backup.bin.xz"

# 5. bootloader present, region-shaped, wrong content: the hash, not the length, is the gate.
head -c "$INPUT_BOOTLOADER_LEN" /dev/zero > "$WORK/fake-region.bin"
expect_fatal bootloader-substituted "not the pinned content: vendor boot region (D15)" \
	--bootloader "$WORK/fake-region.bin"

# 6. a testbed base tree that is a vendor image — the one thing --testbed-base must not lay in.
#    A captured card rootfs is ours to try; an Ubuntu rootfs from the stock image is not the chain's.
mkdir -p "$WORK/vendor-root/etc/apt" "$WORK/vendor-root/usr/bin"
printf 'NAME="Ubuntu"\nID=ubuntu\nPRETTY_NAME="Ubuntu 22.04"\n' > "$WORK/vendor-root/etc/os-release"
touch "$WORK/vendor-root/usr/bin/pacman"
expect_fatal testbed-base-vendor-image "a vendor/card image is not laid in here" --testbed-base "$WORK/vendor-root"

# 6b. the console payload: kmscon's config and the Powerline font + unimap are pinned like every
#     other input. A checkout without diag/consolefont/ must stop the build — the alternative is the
#     vendor font and a config nothing reads, which is what the first testbed image shipped.
mkdir -p "$WORK/console-repo/rootfs/etc/kmscon"
cp "$(input_default_console_repo)/rootfs/etc/kmscon/kmscon.conf" "$WORK/console-repo/rootfs/etc/kmscon/kmscon.conf"
expect_fatal console-payload-missing "not the pinned content: console payload" --console-repo "$WORK/console-repo"

# 7. files that are not inputs must not appear in out/ after all of the above.
n=$(find "$out" -type f | wc -l)
if [ "$n" = 0 ]; then ok "nothing-written" "out/ holds 0 files after 7 failed builds"; else no "nothing-written" "out/ holds $n files"; fi

# 8. the p3 stray rule itself (DS3 §2), tested on a fabricated directory in tests/p3-stray-test.sh.
if "$repo/tests/p3-stray-test.sh" >"$WORK/p3-stray.log" 2>&1; then
	ok "p3-stray-rule" "$(grep -c '^PASS' "$WORK/p3-stray.log") assertions in tests/p3-stray-test.sh"
else
	no "p3-stray-rule" "$(tail -2 "$WORK/p3-stray.log" | tr '\n' ' ')"
fi

# 9. the telnet rule (DS3 §4, docs/07-traps.md #98) in tests/units-test.sh: the lookup make-image.sh
#    strips p4 with and verify-image.sh judges p4 by, on a fabricated tree. A lookup that matched
#    nothing would strip nothing, pass every check and leave an unauthenticated root shell enabled.
if "$repo/tests/units-test.sh" >"$WORK/units.log" 2>&1; then
	ok "telnet-never-enabled" "$(grep -c '^PASS' "$WORK/units.log") assertions in tests/units-test.sh"
else
	no "telnet-never-enabled" "$(grep '^FAIL' "$WORK/units.log" | head -1)"
fi

echo
echo "pass=$pass fail=$fail"
[ "$fail" = 0 ] || exit 1
