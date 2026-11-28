# Every external input of this image, declared by checksum and nothing else — design-repos.md §3.2
# ("the image consumes released artefacts and must not know what a patch, a config symbol or a
# package split is"), edges E2 and E3, the boot region of decision D15, and the console payload
# (below).
#
# scripts/make-image.sh verifies each pin before it writes a byte; a missing or mismatching input
# is a FATAL naming the input and the expected hash (exit 3). scripts/verify-image.sh re-checks the
# same pins against what it finds inside the .img, so a swapped input cannot pass silently.
#
# shellcheck shell=sh
# shellcheck shell=bash
# These files are fragments: every value is read by the scripts that source them.
# shellcheck disable=SC2034

# E2 — the kernel package, built and verified in uconsole-r01-kernel-arch (R2). The package name
# spells the version with dots (pkgver) and the module directory with a hyphen (`uname -r`); both
# spellings are pinned so neither can drift on its own.
INPUT_KERNEL_VERSION=7.3.5-r01.4
INPUT_KERNEL_PKGVER=7.3.5.r01.4
INPUT_KERNEL_PKGREL=2
# rootfs-extras: file sets of the Arch packages the captured rootfs lacks (libgpiod, iw,
# parted, gpsd, bluez-libs).  Built on the host by scripts/build-rootfs-extras.sh; provenance in
# vendor/rootfs-extras.MANIFEST.  The QMI client and the CLAT (libqmi, tayga, clatd, perl deps)
# left with the modem's move to RNDIS firmware: usb0 carries IPv4 by itself.
INPUT_EXTRAS_SHA256=cbbf7ad380165c25694822d777c7207e0faa1cacdf01b13067c08ca41b642303
# The package pinned is CI's reproducible build of uconsole-r01-kernel-arch 64c2618 (2026-11-28,
# Arch's riscv64-linux-gnu-gcc 16.2.1): five builds on three machines gave it.  It differs from
# 96e061f5..., the CI build that passed the lab's acceptance on the board that day, only in the
# build time it carries (52 bytes of vmlinuz); before that, a build-host package compiled by the
# vendor's GCC 8.1 (574b1717...).  A pipeline that
# has just built the package itself names its hash in UC_R01_KERNEL_PKG_SHA256; the build manifest
# records whichever hash was used.
INPUT_KERNEL_PKG_SHA256=${UC_R01_KERNEL_PKG_SHA256:-eb1a68473c39925b49efcf2b4058a7cfbcbf29a72494af6415737b13aeb27e26}

# E3 — the board files (uconsole-r01-board: udev rules, units, helpers, firmware). What is pinned
# is its shipped-file manifest: files.sha256 is what `apply-overlay.sh` verifies before writing,
# and its own hash is what ties this build to one version of that tree. The Arch root filesystem
# tarball E3 also names does not exist yet (uconsole-r01-rootfs-arch has no provisioner, see
# README); --rootfs accepts it when it does.
# Pinned: uconsole-r01-board 6f6dc8d (2026-11-28), 96 entries: the console font, its Unicode map
# and /etc/vconsole.conf arrive with the overlay now, and /etc/kmscon/kmscon.conf is gone (D33).
INPUT_OVERLAY_MANIFEST_SHA256=20a087ba014c5da67ecf20cbe348ee37d0411a47ffb5805d2dd2d1a5cb765370

# D15 — the vendor boot region, bytes 8192..32 MiB of a ClockworkPi uConsole image: boot0 + a boot
# pkg with an OpenSBI fork and U-Boot 2022.01. Not redistributed from this repo (§2.4, and .gitignore
# refuses backup.bin*); the build takes it as an input. The pin is over the *uncompressed* region,
# because that is what lands in the image; an .xz is accepted and decompressed.
INPUT_BOOTLOADER_LEN=33546240
INPUT_BOOTLOADER_SHA256=2eb83d92e9fe14654dca7ae0ac3dd1d90a90c0d391ccf60e5b1ef877a100f44e
# The container hash of the copy in the lab tree, printed as provenance when that file is used. The
# extraction alternative (scripts/extract_bootloader.sh in uconsole-r01-arch) produces the same
# region from a vendor image the user supplies; the pin above is what makes the two equivalent.
INPUT_BOOTLOADER_XZ_SHA256=d88b75a9201fb2582d4b5b5a6e31522847f98e4b4ec32770444bce474e10d87a

# Where each input is expected to be found when the caller names no path. These are lab paths, not
# repository content: nothing in this repo resolves them at build time if they are absent — the
# build fails with the path and the expected hash instead.
input_default_kernel_pkg() {
	printf '%s' "${UC_R01_KERNEL_PKG:-${UC_R01_PROJECTS:-$HOME/projects}/uconsole-r01-kernel-arch/packaging/linux-uconsole-r01-${INPUT_KERNEL_PKGVER}-${INPUT_KERNEL_PKGREL:-1}-riscv64.pkg.tar.zst}"
}
input_default_overlay_repo() {
	printf '%s' "${UC_R01_OVERLAY_REPO:-${UC_R01_PROJECTS:-$HOME/projects}/uconsole-r01-board}"
}
input_default_bootloader() {
	printf '%s' "${UC_R01_BOOTLOADER:-${UC_R01_PROJECTS:-$HOME/projects}/uconsole-r01-arch/pkg/backup.bin.xz}"
}

# The console: the kernel's, with the Powerline Terminus font and its Unicode map set through
# /etc/vconsole.conf (publish plan D33). All three files are board files: they arrive with the
# overlay and its manifest covers them, so this repository reads nothing from the lab tree for the
# console any more. The hashes stay here as the image's own statement of which font it must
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
