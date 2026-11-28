#!/usr/bin/env bash
# Inside the pinned container: move every package to the pinned day of the Arch archive, install the
# tools make-image.sh calls, run it as root, and give its outputs back to the caller's uid.
# Started by scripts/make-image-in-container.sh; not meant to be run by hand.
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
: "${ARCH_ARCHIVE_DATE:?}" "${HOST_UID:?}" "${HOST_GID:?}" "${SOURCE_DATE_EPOCH:?}"

echo "Server = https://archive.archlinux.org/repos/$ARCH_ARCHIVE_DATE/\$repo/os/\$arch" > /etc/pacman.d/mirrorlist
pacman -Syyuu --noconfirm >/dev/null
pacman -S --noconfirm --needed dosfstools e2fsprogs uboot-tools dtc python zstd xz tar \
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
