#!/usr/bin/env bash
# Pin the image to a kernel package: rewrite E2 in parts/inputs.sh from the package itself.
#
#   scripts/pin-kernel.sh <linux-uconsole-r01-*.pkg.tar.zst> [--note TEXT]
#
# Everything is read from the file, not from its name: the module directory (INPUT_KERNEL_VERSION,
# what `uname -r` will say), pkgver and pkgrel from its .PKGINFO, and its sha256.  The comment above
# the pin is replaced by one saying what was pinned, when, and --note (where the package came from;
# the nightly of uconsole-r01-rootfs-arch names its run and the kernel-arch commit).
#
# It edits and does not commit.  It checks nothing about the package beyond its shape: that it was
# built from a commit, verified and booted is the caller's to establish (the nightly's rebase pins
# only a package its own chain then builds into an image, verifies and boots in QEMU).
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
die() { echo "pin-kernel: $*" >&2; exit 1; }

[ $# -ge 1 ] || die "usage: scripts/pin-kernel.sh <linux-uconsole-r01-*.pkg.tar.zst> [--note TEXT]"
pkg=$1; shift
note=""
while [ $# -gt 0 ]; do
	case $1 in
		--note) note=${2:?--note needs a text}; shift 2 ;;
		*) die "unknown argument $1" ;;
	esac
done
[ -f "$pkg" ] || die "$pkg: no such file"

pkginfo=$(tar --zstd -xOf "$pkg" .PKGINFO) || die "$pkg: no .PKGINFO"
name=$(sed -n 's/^pkgname = //p' <<<"$pkginfo")
full=$(sed -n 's/^pkgver = //p' <<<"$pkginfo")          # <pkgver>-<pkgrel>
[ "$name" = linux-uconsole-r01 ] || die "$pkg is $name, not linux-uconsole-r01"
pkgver=${full%-*}; pkgrel=${full##*-}
[ -n "$pkgver" ] && [ -n "$pkgrel" ] && [ "$pkgver" != "$full" ] || die "$pkg: cannot split pkgver '$full'"
mapfile -t vm < <(tar --zstd -tf "$pkg" | sed -n 's#^usr/lib/modules/\([^/]*\)/vmlinuz$#\1#p')
[ "${#vm[@]}" -eq 1 ] || die "$pkg does not hold exactly one usr/lib/modules/<release>/vmlinuz"
release=${vm[0]}
sha=$(sha256sum "$pkg" | cut -d' ' -f1)

f=$repo/parts/inputs.sh
for k in INPUT_KERNEL_VERSION INPUT_KERNEL_PKGVER INPUT_KERNEL_PKGREL INPUT_KERNEL_PKG_SHA256; do
	[ "$(grep -c "^$k=" "$f")" = 1 ] || die "parts/inputs.sh does not set $k exactly once"
done
comment="# The package pinned is linux-uconsole-r01 $pkgver-$pkgrel, pinned on $(date -u +%Y-%m-%d) by
# scripts/pin-kernel.sh${note:+: $note}.
# A pipeline that has just built the package itself names its hash in UC_R01_KERNEL_PKG_SHA256;
# the build manifest records whichever hash was used."
# The comment lines between INPUT_KERNEL_PKGREL= and INPUT_KERNEL_PKG_SHA256= are the pin's own.
PIN_RELEASE="$release" PIN_PKGVER="$pkgver" PIN_PKGREL="$pkgrel" PIN_SHA="$sha" PIN_COMMENT="$comment" awk '
	BEGIN { release = ENVIRON["PIN_RELEASE"]; pkgver = ENVIRON["PIN_PKGVER"]; pkgrel = ENVIRON["PIN_PKGREL"]; sha = ENVIRON["PIN_SHA"]; comment = ENVIRON["PIN_COMMENT"] }

	/^INPUT_KERNEL_VERSION=/ { print "INPUT_KERNEL_VERSION=" release; next }
	/^INPUT_KERNEL_PKGVER=/  { print "INPUT_KERNEL_PKGVER=" pkgver; next }
	/^INPUT_KERNEL_PKGREL=/  { print "INPUT_KERNEL_PKGREL=" pkgrel; print comment; skip = 1; next }
	skip && /^#/             { next }
	/^INPUT_KERNEL_PKG_SHA256=/ { skip = 0; print "INPUT_KERNEL_PKG_SHA256=${UC_R01_KERNEL_PKG_SHA256:-" sha "}"; next }
	{ skip = 0; print }
' "$f" > "$f.new"
mv "$f.new" "$f"
# shellcheck source=/dev/null
got=$(unset UC_R01_KERNEL_PKG_SHA256; . "$f"; echo "$INPUT_KERNEL_VERSION $INPUT_KERNEL_PKGVER $INPUT_KERNEL_PKGREL $INPUT_KERNEL_PKG_SHA256")
[ "$got" = "$release $pkgver $pkgrel $sha" ] || die "parts/inputs.sh reads back as '$got', not '$release $pkgver $pkgrel $sha'"
echo "pin-kernel: parts/inputs.sh pins linux-uconsole-r01 $pkgver-$pkgrel (modules $release), sha256 $sha"
