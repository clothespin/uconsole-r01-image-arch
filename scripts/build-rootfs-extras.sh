#!/bin/bash
# Assemble the "rootfs extras" set on the build host: the Arch packages the captured rootfs
# lacks.
#
#   scripts/build-rootfs-extras.sh            # writes vendor/rootfs-extras.tar.zst
#
# Why on the host: the card is a 1 GHz single-core RISC-V with an SD card, and doing the
# same work there took minutes of file thrash.  Nothing here needs to *execute* RISC-V code
# either - the packages are just tarballs - so no emulation is involved.
#
# What is *not* here any more: libqmi/libmbim/libqrtr-glib (qmicli and friends), their gudev
# dependency, the perl modules and tayga/clatd.  All of those existed for one reason - the
# factory QMI firmware (1e0e:9001) gives an IPv6-only PDP, so the stack dialled QMI on wwan0
# and ran a 464XLAT CLAT to give IPv4-only applications a path.  The module now runs
# ClockworkPi's RNDIS firmware (1e0e:9011), which presents usb0 and does PDP, NAT and
# DHCP/RA itself, so the host side needs no QMI client, no CLAT and no NAT64.
#
# Inputs come from the card's pacman cache (it already holds the exact versions that were
# tested there) and are then vendored: with vendor/packages/ populated this script needs no
# card and no network.
set -euo pipefail
cd "$(dirname "$0")/.."

ARCH_DIR=${ARCH_DIR:-../uconsole-r01-arch}
# The card regenerates host keys on every reflash and the project keeps its own known_hosts,
# so all card access goes through the project wrapper (password auth + project known_hosts).
r01() { "$ARCH_DIR/scripts/r01ssh.sh" "$@"; }
TC=$(cd "$ARCH_DIR/build/tc-prebuilt/bin" && pwd)
STRIP=$TC/riscv64-unknown-linux-gnu-strip
VENDOR=vendor
PKGDIR=$VENDOR/packages
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT

# Pinned by version and sha256 (filled in below after the first fetch).  bluez-libs is here
# because gpsd links libbluetooth.so.3; libgpiod carries gpioset/gpioget, which the power
# unit and the pin diagnostics call.
PKGS="
libgpiod-2.3.2-1-riscv64.pkg.tar.zst
iw-6.17-1-riscv64.pkg.tar.zst
parted-3.8-1-riscv64.pkg.tar.zst
gpsd-3.27.5-1-riscv64.pkg.tar.zst
bluez-libs-5.88-1-riscv64.pkg.tar.zst
"

mkdir -p "$PKGDIR" "$VENDOR"

echo "=== fetching packages from the card ==="
missing=""
for p in $PKGS; do
	[ -f "$PKGDIR/$p" ] && continue
	missing="$missing /var/cache/pacman/pkg/$p"
done
if [ -n "$missing" ]; then
	# shellcheck disable=SC2086
	r01 "tar -cf - -C /var/cache/pacman/pkg $(echo $missing | sed 's#/var/cache/pacman/pkg/##g')" |
		tar -xf - -C "$PKGDIR"
fi
ls -l "$PKGDIR" | tail -n +2 | awk '{print "  " $5, $9}'
( cd "$PKGDIR" && sha256sum ./*.pkg.tar.zst >SHA256SUMS )

echo "=== extracting packages into the staging tree ==="
for p in $PKGS; do
	bsdtar -xpf "$PKGDIR/$p" -C "$STAGE" \
		--exclude '.PKGINFO' --exclude '.MTREE' --exclude '.INSTALL' --exclude '.BUILDINFO' \
		--exclude 'usr/share/doc/*' --exclude 'usr/share/man/*' --exclude 'usr/share/locale/*' \
		--exclude 'usr/share/info/*'
done
# ldconfig cache is generated on the device (or by the image step); keep it out of the set.
rm -f "$STAGE/etc/ld.so.cache"

echo "=== strip and pack ==="
find "$STAGE" -type f -perm -u+x -exec file {} + 2>/dev/null |
	awk -F: '/ELF 64-bit.*RISC-V/ {print $1}' | while read -r f; do "$STRIP" "$f" 2>/dev/null || true; done
{
	echo "rootfs-extras: files the captured testbed rootfs lacks; installed by uconsole-r01-image"
	echo "built: $(date -Is) on $(uname -m) $(uname -r)"
	echo "no qmi/clat: the modem runs RNDIS (1e0e:9011) and needs no host-side QMI client or CLAT"
	for p in $PKGS; do
		echo "package: ${p%-riscv64.pkg.tar.zst} ${p%.pkg.tar.zst}"
	done
} >"$STAGE/../rootfs-extras.MANIFEST"
mv "$STAGE/../rootfs-extras.MANIFEST" "$VENDOR/rootfs-extras.MANIFEST"

# Pack the children, not ".", and force root ownership: extracting a "." entry would stamp
# the image's own root directory with the build user's uid and the mktemp mode (0700), after
# which every unprivileged read of the tree fails - which is exactly how this first went wrong.
( cd "$STAGE" && tar --zstd --owner=root --group=root --numeric-owner -cf "$OLDPWD/$VENDOR/rootfs-extras.tar.zst" $(ls -A) )
echo "--- key files ---"
for f in usr/bin/gpioset usr/bin/iw usr/bin/partprobe usr/bin/gpsd usr/bin/gpspipe; do
	printf '%-22s %s\n' "$f" "$([ -e "$STAGE/$f" ] && echo present || echo MISSING)"
done
echo "size:   $(du -h "$VENDOR/rootfs-extras.tar.zst" | cut -f1)"
echo "sha256: $(sha256sum "$VENDOR/rootfs-extras.tar.zst" | cut -d' ' -f1)"
