# Every external input of this image, declared by checksum and nothing else — design-repos.md §3.2
# ("the image consumes released artefacts and must not know what a patch, a config symbol or a
# package split is"), edges E2 and E3, plus the boot region of decision D15.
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
INPUT_KERNEL_VERSION=7.3.5-r01.1
INPUT_KERNEL_PKGVER=7.3.5.r01.1
INPUT_KERNEL_PKG_SHA256=86c2283370f0313c740f435a1e695e01b10ea94380b1774cbaf303b56403fc97

# E3 — the rootfs overlay repo (R3). What is pinned is its shipped-file manifest: files.sha256 is
# what `apply-overlay.sh` verifies before writing, and its own hash is what ties this build to one
# version of that tree. The base Arch rootfs tarball E3 names does not exist yet (see README);
# --rootfs accepts it when it does.
INPUT_OVERLAY_MANIFEST_SHA256=66bfdd0fa9ba4d0724f22dcf104808ee958f69fab46d2af9ac612c0c94cf2528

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
	printf '%s' "${UC_R01_KERNEL_PKG:-${UC_R01_PROJECTS:-$HOME/projects}/uconsole-r01-kernel-arch/packaging/linux-uconsole-r01-${INPUT_KERNEL_PKGVER}-1-riscv64.pkg.tar.zst}"
}
input_default_overlay_repo() {
	printf '%s' "${UC_R01_OVERLAY_REPO:-${UC_R01_PROJECTS:-$HOME/projects}/uconsole-r01-rootfs-arch}"
}
input_default_bootloader() {
	printf '%s' "${UC_R01_BOOTLOADER:-${UC_R01_PROJECTS:-$HOME/projects}/uconsole-r01-arch/pkg/backup.bin.xz}"
}

inputs_table() {
	cat <<EOF
input            pin (sha256)                                                       default path
kernel package   ${INPUT_KERNEL_PKG_SHA256}  $(input_default_kernel_pkg)
(linux-uconsole-r01-${INPUT_KERNEL_PKGVER}-1-riscv64.pkg.tar.zst, modules $INPUT_KERNEL_VERSION)
rootfs overlay   ${INPUT_OVERLAY_MANIFEST_SHA256}  $(input_default_overlay_repo)/files.sha256
boot region      ${INPUT_BOOTLOADER_SHA256}  $(input_default_bootloader)
                 (${INPUT_BOOTLOADER_LEN} bytes uncompressed; .xz accepted)
EOF
}
