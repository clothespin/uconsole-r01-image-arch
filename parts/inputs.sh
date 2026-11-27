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
INPUT_KERNEL_PKG_SHA256=574b1717ae1dde147aaf5931b102101201b21e6533f1afc6e07e6d806417d04f

# E3 — the board files (uconsole-r01-board: udev rules, units, helpers, firmware). What is pinned
# is its shipped-file manifest: files.sha256 is what `apply-overlay.sh` verifies before writing,
# and its own hash is what ties this build to one version of that tree. The Arch root filesystem
# tarball E3 also names does not exist yet (uconsole-r01-rootfs-arch has no provisioner, see
# README); --rootfs accepts it when it does.
# Pinned: uconsole-r01-board f3c0240 (2026-11-27), 94 entries. Same shipped bytes as the previous
# pin (902c26d0…e8e5 of the repository's old name at 4c5a325): the manifest's header line changed.
INPUT_OVERLAY_MANIFEST_SHA256=ed1ef3ca2c7abd819dc5973271163c2e7a1b28f6a9d865bdf280739c0994487c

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

# The console the device actually runs: /etc/kmscon/kmscon.conf from the arch tree's rootfs overlay
# (one copy, not a second hand-maintained one) and the Powerline-patched Terminus font + its unimap.
# Neither font file is in an official repo, and the packaged `ter-powerline-v20b` carries no Unicode
# table at all (PSF2 flags=0), so setfont would clear the console unimap and every non-ASCII glyph
# would render as an inverted "?" (uconsole-r01-arch docs/07-traps.md #79). Pinned one hash per
# file, because these three are copied into p4 and nothing in this repo can regenerate them.
INPUT_CONSOLE_KMS_CONF_SHA256=752836ee94ed399f6475416c00f6464d4a04d728ce80cbc1a2513f97ece2baca
INPUT_CONSOLE_FONT_SHA256=db1c69015d88db4e7850ac39251e7f340c72658442b7fecdf5c055f1d72f28a8
INPUT_CONSOLE_FONT_SIZE=4634
INPUT_CONSOLE_UNIMAP_SHA256=8c7a77f89fcee71848b76c37be9a8e67ea93f768c98553f1325630af69473e0e
INPUT_CONSOLE_UNIMAP_SIZE=7751
# /etc/vconsole.conf, written by make-image.sh (FONT_UNIMAP is what keeps the mapping independent
# of the font file's own table). verify-image.sh compares the file against these two lines, not a
# whole-file hash, so a spare KEYMAP line does not fail an otherwise correct console.
INPUT_CONSOLE_VCONSOLE_FONT=ter-powerline-v20b-table.psf.gz
INPUT_CONSOLE_VCONSOLE_UNIMAP=/usr/share/kbd/unimaps/ter-powerline-v20b.uni
input_default_console_repo() {
	printf '%s' "${UC_R01_CONSOLE_REPO:-${UC_R01_PROJECTS:-$HOME/projects}/uconsole-r01-arch}"
}

inputs_table() {
	cat <<EOF
input            pin (sha256)                                                       default path
kernel package   ${INPUT_KERNEL_PKG_SHA256}  $(input_default_kernel_pkg)
(linux-uconsole-r01-${INPUT_KERNEL_PKGVER}-${INPUT_KERNEL_PKGREL:-1}-riscv64.pkg.tar.zst, modules $INPUT_KERNEL_VERSION)
rootfs overlay   ${INPUT_OVERLAY_MANIFEST_SHA256}  $(input_default_overlay_repo)/files.sha256
boot region      ${INPUT_BOOTLOADER_SHA256}  $(input_default_bootloader)
                 (${INPUT_BOOTLOADER_LEN} bytes uncompressed; .xz accepted)
console payload  ${INPUT_CONSOLE_KMS_CONF_SHA256}  $(input_default_console_repo)/rootfs/etc/kmscon/kmscon.conf
                 ${INPUT_CONSOLE_FONT_SHA256}  $(input_default_console_repo)/diag/consolefont/ter-powerline-v20b-table.psf.gz
                 ${INPUT_CONSOLE_UNIMAP_SHA256}  $(input_default_console_repo)/diag/consolefont/ter-powerline-v20b.uni
EOF
}
