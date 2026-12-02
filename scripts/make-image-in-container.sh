#!/usr/bin/env bash
# Build the image with scripts/make-image.sh inside the pinned Arch container (parts/build-env), so
# that the same inputs give the same image, byte for byte, on any machine.
#
#   scripts/make-image-in-container.sh [make-image.sh options]
#
# make-image.sh builds p3 and p4 with mke2fs -d from staged trees, so it needs root (to own the
# staged files) but no loop device and no mount: the container is an ordinary one, not
# --privileged.  The projects directory ($UC_R01_PROJECTS, default the one holding this repository) is mounted at
# its own path, so make-image.sh's defaults and every path given resolve inside exactly as outside;
# an absolute path argument outside it is mounted at its own path too.  The outputs are handed back
# to the caller's uid.
#
# SOURCE_DATE_EPOCH is taken here, from this checkout's history (the container has no git), unless
# the environment sets it; see make-image.sh.
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
die() { echo "make-image-in-container: $*" >&2; exit 1; }
# shellcheck source=../parts/build-env
. "$repo/parts/build-env"
root=$(cd "${UC_R01_PROJECTS:-$(dirname "$repo")}" && pwd) || die "no projects directory"
case $repo in "$root"/*) ;; *) die "the Arch image repository ($repo) must be under the projects directory ($root)" ;; esac
command -v docker >/dev/null || die "needs docker"

if [ -z "${SOURCE_DATE_EPOCH:-}" ]; then
	SOURCE_DATE_EPOCH=$(git -C "$repo" log -1 --format=%ct -- scripts parts firmware vendor 2>/dev/null || true)
	[ -n "$SOURCE_DATE_EPOCH" ] || die "no history in $repo to take SOURCE_DATE_EPOCH from (a shallow clone?): set it"
fi
scratch=${UC_R01_SCRATCH:-${XDG_CACHE_HOME:-$HOME/.cache}/uconsole-r01-image-arch}
mkdir -p "$scratch" "$repo/.cache/pacman-pkg"

# Mount what lies outside the projects directory: existing absolute paths among the arguments, the
# output directory (created first, or the image would stay inside the container), the scratch.
mounts=(-v "$root:$root")
add_mount() { case $1 in "$root"|"$root"/*) ;; *) mounts+=(-v "$1:$1") ;; esac; }
prev=""
for a in "$@"; do
	if [ "$prev" = --out ]; then mkdir -p "$a"; a=$(cd "$a" && pwd); fi
	case $a in /*) [ -e "$a" ] && add_mount "$a" ;; esac
	prev=$a
done
add_mount "$scratch"

# The build's own settings go in with it: UC_R01_* (a pipeline names the kernel package it has just
# built in UC_R01_KERNEL_PKG_SHA256) and IMAGE_SIZE_MB.
passenv=()
while read -r v; do
	case $v in UC_R01_PROJECTS|UC_R01_SCRATCH) ;; UC_R01_*|IMAGE_SIZE_MB) passenv+=(-e "$v") ;; esac
done < <(compgen -e)

echo "make-image-in-container: image $ARCH_IMAGE, Arch archive $ARCH_ARCHIVE_DATE, SOURCE_DATE_EPOCH $SOURCE_DATE_EPOCH"
docker run --rm "${passenv[@]}" \
	-e SOURCE_DATE_EPOCH="$SOURCE_DATE_EPOCH" -e ARCH_ARCHIVE_DATE="$ARCH_ARCHIVE_DATE" \
	-e UC_R01_PROJECTS="$root" -e UC_R01_SCRATCH="$scratch" \
	-e HOST_UID="$(id -u)" -e HOST_GID="$(id -g)" \
	"${mounts[@]}" -v "$repo/.cache/pacman-pkg:/var/cache/pacman/pkg" -w "$repo" \
	"$ARCH_IMAGE" bash "$repo/scripts/container-make-image.sh" "$@"
