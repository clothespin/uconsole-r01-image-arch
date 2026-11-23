#!/bin/bash
# Assemble the "rootfs extras" set on the build host: packages, tayga, clatd.
#
#   scripts/build-rootfs-extras.sh            # writes vendor/rootfs-extras.tar.zst
#
# Why on the host: the card is a 1 GHz single-core RISC-V with an SD card, and doing the
# same work there took minutes of file thrash.  Nothing here needs to *execute* RISC-V
# code - the packages are just tarballs, tayga cross-compiles in seconds with the project
# toolchain, and clatd is a perl script - so no emulation is involved either.
#
# Inputs come from the card (its pacman cache already holds the exact versions that were
# tested there) or from the tarball the card downloaded for tayga.
set -euo pipefail
cd "$(dirname "$0")/.."

ARCH_DIR=${ARCH_DIR:-../uconsole-r01-arch}
# The card regenerates host keys on every reflash and the project keeps its own known_hosts,
# so all card access goes through the project wrapper (password auth + project known_hosts).
r01() { "$ARCH_DIR/scripts/r01ssh.sh" "$@"; }
TC=$(cd "$ARCH_DIR/build/tc-prebuilt/bin" && pwd)   # absolute: configure runs from a temp dir
# configure with --host looks for riscv64-unknown-linux-gnu-gcc on PATH first, so put the
# project toolchain there as well as naming it via CC.
export PATH="$TC:$PATH"
CC=$TC/riscv64-unknown-linux-gnu-gcc
STRIP=$TC/riscv64-unknown-linux-gnu-strip
VENDOR=vendor
PKGDIR=$VENDOR/packages
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT

# Pinned by version and sha256 (filled in below after the first fetch).
PKGS="
libgpiod-2.3.2-1-riscv64.pkg.tar.zst
libqmi-1.38.0-2-riscv64.pkg.tar.zst
libmbim-1.34.0-2-riscv64.pkg.tar.zst
libqrtr-glib-1.4.0-2-riscv64.pkg.tar.zst
libgudev-238-4-riscv64.pkg.tar.zst
iw-6.17-1-riscv64.pkg.tar.zst
parted-3.8-1-riscv64.pkg.tar.zst
gpsd-3.27.5-1-riscv64.pkg.tar.zst
bluez-libs-5.88-1-riscv64.pkg.tar.zst
perl-net-ip-1.26-16-any.pkg.tar.zst
perl-net-ipv6addr-1.02-6-any.pkg.tar.zst
perl-io-socket-inet6-2.73-7-any.pkg.tar.zst
perl-socket6-0.29-12-riscv64.pkg.tar.zst
perl-net-dns-1.58-1-any.pkg.tar.zst
perl-digest-hmac-1.05-3-any.pkg.tar.zst
perl-digest-sha1-2.13-23-riscv64.pkg.tar.zst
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

echo "=== tayga (cross-compiled) ==="
TAYGA=tayga-0.9.2
if [ ! -f "$VENDOR/$TAYGA.tar.bz2" ]; then
	# deb.debian.org does not serve the .orig tarball under this name any more; the card
	# fetched it earlier from the same mirror, so take that copy and record its digest.
	curl -fsSL -o "$VENDOR/$TAYGA.tar.bz2" \
		"https://deb.debian.org/debian/pool/main/t/tayga/$TAYGA.orig.tar.bz2" 2>/dev/null ||
		r01 "tar -cf - -C /root/build $TAYGA.tar.bz2" | tar -xf - -C "$VENDOR"
fi
sha256sum "$VENDOR/$TAYGA.tar.bz2" | sed 's/^/  tarball: /'
bsdtar -xf "$VENDOR/$TAYGA.tar.bz2" -C "$STAGE" 2>/dev/null || tar -xf "$VENDOR/$TAYGA.tar.bz2" -C "$STAGE"
(
	cd "$STAGE/$TAYGA"
	if ! ./configure --host=riscv64-unknown-linux-gnu --prefix=/usr --sysconfdir=/etc \
		CFLAGS="-O2 -D_GNU_SOURCE -static" LDFLAGS="-static" CC="$CC" >configure.out 2>&1; then
		tail -5 configure.out >&2
		log=$(grep -n 'cannot create executables\|error:' config.log | head -3)
		echo "config.log: $log" >&2
		grep -A4 -m1 'conftest.c' config.log | tail -6 >&2
		exit 1
	fi
	make -j"$(nproc)" >/dev/null
	make DESTDIR="$STAGE/tayga-root" install >/dev/null
)
# tayga installs to sbin (it is a daemon); keep upstream's location and add a /usr/bin
# symlink so callers that expect it on PATH as a normal user still find it.
# Built -static on purpose: the project toolchain is C-SKY's, whose dynamic loader is
# /lib/ld-linux-riscv64xthead-lp64d.so.1, while Arch RISC-V uses
# /lib64/ld-linux-riscv64-lp64d.so.1.  A dynamically linked tayga dies on the card with
# "cannot execute: required file not found" (measured 2026-11-23, r01.4 card).
BIN=$(find "$STAGE/tayga-root" -type f -name tayga -perm -u+x | head -1)
[ -n "$BIN" ] || { echo "tayga: binary not found after make install" >&2; exit 1; }
if readelf -l "$BIN" 2>/dev/null | grep -q 'Requesting program interpreter'; then
	echo "tayga: still dynamically linked - it will not run on Arch RISC-V" >&2
	exit 1
fi
install -Dm755 "$BIN" "$STAGE/usr/sbin/tayga"
ln -sf ../sbin/tayga "$STAGE/usr/bin/tayga"
rm -rf "$STAGE/$TAYGA" "$STAGE/tayga-root"

echo "=== clatd (perl) ==="
if [ ! -f "$VENDOR/clatd.pl" ]; then
	r01 'tar -cf - -C /root/build clatd.pl' | tar -xf - -C "$VENDOR"
fi
install -Dm755 "$VENDOR/clatd.pl" "$STAGE/usr/bin/clatd"

echo "=== strip and pack ==="
find "$STAGE" -type f -perm -u+x -exec file {} + 2>/dev/null |
	awk -F: '/ELF 64-bit.*RISC-V/ {print $1}' | while read -r f; do "$STRIP" "$f" 2>/dev/null || true; done
{
	echo "rootfs-extras: files the captured testbed rootfs lacks; installed by uconsole-r01-image"
	echo "built: $(date -Is) on $(uname -m) $(uname -r)"
	echo "tayga: $TAYGA tarball sha256 $(sha256sum "$VENDOR/$TAYGA.tar.bz2" | cut -d\  -f1), cross-compiled with $($CC -dumpversion)"
	echo "clatd: toreanderson/clatd clatd.pl sha256 $(sha256sum "$VENDOR/clatd.pl" | cut -d' ' -f1)"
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
for f in usr/bin/gpioset usr/bin/qmicli usr/bin/iw usr/bin/partprobe usr/bin/gpsd usr/bin/gpspipe usr/bin/tayga usr/bin/clatd; do
	printf '%-22s %s\n' "$f" "$([ -e "$STAGE/$f" ] && echo present || echo MISSING)"
done
echo "size:   $(du -h "$VENDOR/rootfs-extras.tar.zst" | cut -f1)"
echo "sha256: $(sha256sum "$VENDOR/rootfs-extras.tar.zst" | cut -d' ' -f1)"
