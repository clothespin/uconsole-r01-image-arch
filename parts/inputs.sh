# Every external input of this image, declared by checksum and nothing else — the image consumes
# released artefacts and must not know what a patch, a config symbol or a package split is: E2 (the
# kernel package), E3 (the board files, and a root filesystem tarball when one is given), the vendor
# boot region, and the console payload (below).
#
# scripts/make-image.sh verifies each pin before it writes a byte; a missing or mismatching input
# is a FATAL naming the input and the expected hash (exit 3). scripts/verify-image.sh re-checks the
# same pins against what it finds inside the .img, so a swapped input cannot pass silently.
#
# shellcheck shell=sh
# shellcheck shell=bash
# These files are fragments: every value is read by the scripts that source them.
# shellcheck disable=SC2034

# E2 — the kernel package, built and verified in uconsole-r01-kernel-arch. The package name
# spells the version with dots (pkgver) and the module directory with a hyphen (`uname -r`); both
# spellings are pinned so neither can drift on its own.
INPUT_KERNEL_VERSION=7.4.0-r01.1
INPUT_KERNEL_PKGVER=7.4.r01.1
INPUT_KERNEL_PKGREL=1
# The package pinned is linux-uconsole-r01 7.4.r01.1-1, pinned on 2026-12-25 by
# scripts/pin-kernel.sh: the package of uconsole-r01-kernel-arch 31432f23b618, built on the build host by ci/build.sh - the 7.4 rebase the nightly's automatic rebase could not complete (kernel-arch issue #6).
# A pipeline that has just built the package itself names its hash in UC_R01_KERNEL_PKG_SHA256;
# the build manifest records whichever hash was used.
INPUT_KERNEL_PKG_SHA256=${UC_R01_KERNEL_PKG_SHA256:-49af632b780f2798e077903240fce5ee83e0bd6cf00b190eb3f1eb6d36a8e6d3}

# E3 — the board files (uconsole-r01-board: udev rules, units, helpers, firmware). What is pinned
# is its shipped-file manifest: files.sha256 is what `apply-overlay.sh` verifies before writing,
# and its own hash is what ties this build to one version of that tree. The Arch root filesystem
# tarball (--rootfs) is built by uconsole-r01-rootfs-arch, which pins the same manifest.
# Pinned: uconsole-r01-board 8ec2c14 (2026-12-02), 104 entries: uconsole.txt (which also goes on p2),
# its reader, the console generator, uconsole-config and kmscon's configuration.
INPUT_OVERLAY_MANIFEST_SHA256=044c5fffb6477030054bf227f9ed986eafa106991659e7ccf839f9f514b328e3

# The vendor boot region, bytes 8192..32 MiB of a ClockworkPi uConsole image: boot0 + a boot
# pkg with an OpenSBI fork and U-Boot 2022.01. Committed in this repository as
# vendor/boot-region.bin.xz since 2026-11-28 (NOTICE.md says what it is and what is
# not claimed). The pin is over the *uncompressed* region, because that is what lands in the image;
# an .xz is accepted and decompressed, so a region extracted with scripts/extract_bootloader.sh from
# a ClockworkPi image is accepted too.
INPUT_BOOTLOADER_LEN=33546240
INPUT_BOOTLOADER_SHA256=2eb83d92e9fe14654dca7ae0ac3dd1d90a90c0d391ccf60e5b1ef877a100f44e
# The hash of the committed .xz file, printed as provenance when that file is used.
INPUT_BOOTLOADER_XZ_SHA256=d88b75a9201fb2582d4b5b5a6e31522847f98e4b4ec32770444bce474e10d87a

# Where each input is expected to be found when the caller names no path: in the sibling checkouts
# of the other repositories, beside this one ($UC_R01_PROJECTS, default the directory that holds this
# repository - not a fixed path under $HOME, which broke when the checkouts moved on 2026-12-02).
# Nothing in this repo resolves them at build time if they are absent — the build fails with the
# path and the expected hash instead.
input_projects() {
	printf '%s' "${UC_R01_PROJECTS:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
}
input_default_kernel_pkg() {
	printf '%s' "${UC_R01_KERNEL_PKG:-$(input_projects)/uconsole-r01-kernel-arch/packaging/linux-uconsole-r01-${INPUT_KERNEL_PKGVER}-${INPUT_KERNEL_PKGREL:-1}-riscv64.pkg.tar.zst}"
}
input_default_overlay_repo() {
	printf '%s' "${UC_R01_OVERLAY_REPO:-$(input_projects)/uconsole-r01-board}"
}
input_default_bootloader() {
	printf '%s' "${UC_R01_BOOTLOADER:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/vendor/boot-region.bin.xz}"
}

# The console: the kernel's, with the Powerline Terminus font and its Unicode map set through
# /etc/vconsole.conf. All three files are board files: they arrive with the overlay and its
# manifest covers them, so this repository reads nothing else for the console any more. The hashes stay here as the image's own statement of which font it must
# carry; verify-image.sh reads them back out of the built file. The reason for that much care: the
# packaged `ter-powerline-v20b` has no Unicode table (PSF2 flags=0), setfont then clears the
# console's map, and every non-ASCII glyph renders as an inverted "?".
INPUT_CONSOLE_FONT_SHA256=db1c69015d88db4e7850ac39251e7f340c72658442b7fecdf5c055f1d72f28a8
INPUT_CONSOLE_FONT_SIZE=4634
INPUT_CONSOLE_UNIMAP_SHA256=8c7a77f89fcee71848b76c37be9a8e67ea93f768c98553f1325630af69473e0e
INPUT_CONSOLE_UNIMAP_SIZE=7751
INPUT_CONSOLE_VCONSOLE_FONT=ter-powerline-v20b-table.psf.gz
INPUT_CONSOLE_VCONSOLE_UNIMAP=/usr/share/kbd/unimaps/ter-powerline-v20b.uni

inputs_table() {
	cat <<EOF
input            pin (sha256)                                                       default path
kernel package   ${INPUT_KERNEL_PKG_SHA256}  $(input_default_kernel_pkg)
(linux-uconsole-r01-${INPUT_KERNEL_PKGVER}-${INPUT_KERNEL_PKGREL:-1}-riscv64.pkg.tar.zst, modules $INPUT_KERNEL_VERSION)
rootfs overlay   ${INPUT_OVERLAY_MANIFEST_SHA256}  $(input_default_overlay_repo)/files.sha256
boot region      ${INPUT_BOOTLOADER_SHA256}  $(input_default_bootloader)
                 (${INPUT_BOOTLOADER_LEN} bytes uncompressed; .xz accepted)
EOF
}
