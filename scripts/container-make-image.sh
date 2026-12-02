#!/usr/bin/env bash
# Inside the pinned container: move every package to the pinned day of the Arch archive, install the
# tools make-image.sh calls, run it as root, and give its outputs back to the caller's uid.
# Started by scripts/make-image-in-container.sh; not meant to be run by hand.
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
: "${ARCH_ARCHIVE_DATE:?}" "${HOST_UID:?}" "${HOST_GID:?}" "${SOURCE_DATE_EPOCH:?}"

# archive.archlinux.org answers intermittently (2026-11-28: a build failed on "Connection timed out"
# fetching core.db, and a probe minutes later timed out once and then answered in 0.7 s).  An archive
# day never changes, so its databases are kept with pacman's package cache once fetched - the cache
# is mounted from the caller, and cached in CI - and what still has to be downloaded is retried.
retry() {
	local i
	for i in 1 2 3 4 5; do
		"$@" && return 0
		echo "container-make-image: attempt $i failed: $*" >&2
		sleep $((i * 10))
	done
	return 1
}
echo "Server = https://archive.archlinux.org/repos/$ARCH_ARCHIVE_DATE/\$repo/os/\$arch" > /etc/pacman.d/mirrorlist
dbs=/var/cache/pacman/pkg/sync-dbs-$(printf '%s' "$ARCH_ARCHIVE_DATE" | tr / -)
if [ -s "$dbs/core.db" ] && [ -s "$dbs/extra.db" ]; then
	cp "$dbs/core.db" "$dbs/extra.db" /var/lib/pacman/sync/
else
	retry pacman -Syy --noconfirm >/dev/null
	mkdir -p "$dbs" && cp /var/lib/pacman/sync/core.db /var/lib/pacman/sync/extra.db "$dbs/"
fi
retry pacman -Suu --noconfirm >/dev/null
retry pacman -S --noconfirm --needed dosfstools mtools e2fsprogs uboot-tools dtc python zstd xz tar \
	util-linux findutils coreutils diffutils >/dev/null
echo "container-make-image: Arch archive $ARCH_ARCHIVE_DATE; $(mke2fs -V 2>&1 | head -1); $(mkfs.fat --help 2>&1 | grep -m1 '^mkfs.fat'); $(mkimage -V | head -1)"

out=$repo/out
prev=""
for a in "$@"; do
	[ "$prev" = --out ] && out=$a
	prev=$a
done

status=0
"$repo/scripts/make-image.sh" "$@" || status=$?
# What the build wrote for the caller is theirs, whatever happened.
chown -R "$HOST_UID:$HOST_GID" /var/cache/pacman/pkg 2>/dev/null || true
[ -d "$out" ] && chown -R "$HOST_UID:$HOST_GID" "$out"
exit "$status"
