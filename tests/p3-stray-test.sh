#!/usr/bin/env bash
# The p3 stray rule ("p3 carries the boot path and nothing else") is a name list in
# parts/layout.sh. This test fabricates a p3-shaped directory — the contract's files, plus one
# stray — and asserts the same function the verifier calls names exactly the stray. Without it, a
# verifier whose list silently matched everything would still print PASS on every real image.
#
#   tests/p3-stray-test.sh
set -uo pipefail

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=../parts/layout.sh
. "$repo/parts/layout.sh"
# shellcheck source=../parts/inputs.sh
. "$repo/parts/inputs.sh"

kv=$INPUT_KERNEL_VERSION
scratch=${UC_R01_SCRATCH:-${XDG_CACHE_HOME:-$HOME/.cache}/uconsole-r01-image-arch}
mkdir -p "$scratch"
WORK=$(mktemp -d "$scratch/p3-stray-XXXX")
trap 'rm -rf "$WORK"' EXIT
p3=$WORK/p3
mkdir -p "$p3/lost+found"
for f in boot.scr "vmlinuz-$kv" uconsole-r01.dtb "config-$kv" "System.map-$kv"; do : > "$p3/$f"; done

got=$(layout_p3_unexpected "$p3" "$kv")
if [ -z "$got" ]; then
	printf 'PASS %-24s %s\n' p3-contract-set "no strays in [$(find "$p3" -mindepth 1 -maxdepth 1 -printf '%f ')]"
else
	printf 'FAIL %-24s %s\n' p3-contract-set "flagged contract files: $got"
	exit 1
fi

: > "$p3/extlinux.conf"
: > "$p3/vmlinuz-stock-raw"
got=$(layout_p3_unexpected "$p3" "$kv" | tr '\n' ' ')
if [ "$got" = "extlinux.conf vmlinuz-stock-raw " ]; then
	printf 'PASS %-24s layout_p3_unexpected -> %s\n' p3-stray "'$got'"
else
	printf 'FAIL %-24s %s\n' p3-stray "expected 'extlinux.conf vmlinuz-stock-raw ', found '$got'"
	exit 1
fi
