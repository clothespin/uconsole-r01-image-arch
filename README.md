# uconsole-r01-image

The uConsole R-01 image: the partition table, `boot.scr` and its generation, `make image`, the card
writer and verifier, and the flash/recovery instructions. This is the repo where a user can brick a
card, and the only one that ships a `.img`. Created in WBS **R0** (`16-publish-wbs.md`) from the repo
topology design **`design-repos.md` §4.4** — that design is the source of every rule below.

**R0 state: skeleton.** `parts/`, `scripts/`, `docs/`, `ci/` hold `.gitkeep` only; the file names they
must receive are in the layout table. No `Makefile` body exists — `make image` is R4's.

## What this repo owns (§2.4)

| path | what it is |
|---|---|
| `parts/layout.sh` | the partition table and sizes — the single place the sizes live, so `ci/assert-layout.sh` can compare a built image's `sfdisk -d` against the documented table instead of trusting it |
| `parts/boot.cmd`, `parts/boot.scr.in` | the u-boot script and the template `mkimage` turns into `boot.scr` |
| `scripts/make-image.sh` | `make image` |
| `scripts/write-card.sh`, `scripts/verify-card.sh` | the card writer and the write-verify step |
| `scripts/qemu-boot.sh` | the QEMU boot smoke |
| `docs/flash.md`, `docs/recovery.md`, `docs/boot-chain.md` | flash instructions, recovery, and the four boot-chain invariants |
| `--distro` switch | stub only (X2): shaped for, not built |

## What this repo must never contain (§2.4, enforced by `lint`)

- Patch text, kernel config symbols, userspace package choices, firmware blobs.
- **The raw 0–32 MiB vendor bootloader.** That region is copied verbatim from the user's own stock
  image at flash time (`docs/flash.md` explains how); committing it would redistribute the bootloader
  and would make the published `.img` differ from what the `e2e` job asserts about it.
- Anything on the cross-cutting forbidden list (§2.6), identical in all five repos — which is what
  makes `backup.bin*`, `extlinux.conf` and `grub.cfg` a lint failure here rather than a review
  comment.

## Layout (§4.4, depth 2)

```
parts/     layout.sh (the partition table), boot.cmd, boot.scr.in
scripts/   make-image.sh, write-card.sh, verify-card.sh, qemu-boot.sh
docs/      flash.md, recovery.md, boot-chain.md (the four invariants)
ci/        e2e.sh, assert-layout.sh, assert-bootscr.sh
```

## Inputs, by checksum only (§3.2)

The image consumes two released artefacts and must not know what a patch, a config symbol or a
package split is (§1, PLAN §3: "anything that leaks across those lines is a design bug"):

| edge | input | pinning |
|---|---|---|
| E2 | `linux-uconsole-r01-<pkgver>-<pkgrel>-riscv64.pkg.tar.zst` + `.sha256` | by sha256, never "latest release" |
| E3 | `rootfs-arch-<tag>.tar.zst` + `.sha256` + `packages.lock` | as E2 |

## Version (§3.4)

`v7.3.5-r01.2` normally; `v7.3.5-r01.2.img.2` when only the rootfs/image side changed. It reuses the
kernel string on purpose: the release is named after the one number a user can compare with upstream.

## CI: what it proves today

`ci.yml` runs exactly one job with a body, `lint`: it fails on any tracked path matching §2.6 (which
includes the vendor bootloader and `extlinux.conf`).

`assert-layout`, `e2e`, `qemu-boot` and `write-verify` (§5.2) are present as **disabled** jobs
(`if: ${{ false }}`) with the work named in a TODO; enabling them is R4. They are disabled rather
than stubbed-green because a green run must mean the job's stated assertion and nothing more (§5.1
rule 2, §5.6).

When R4 finishes, a green run will prove: *the partition table and boot-chain invariants hold, the
image boots in QEMU, and the writer and verifier agree.* It will not prove that u-boot finds the card
on real hardware, nor that the panel lights (§5.6).

`assert-layout` is the highest-value job in the design: three of the four boot-chain invariants
(`extlinux.conf` absent on p3, the 0–32 MiB region empty, `boot.scr`'s embedded md5 matching
`mkimage -l`) are exactly the mistakes that cost this project days, and all three are statically
checkable on an image file (§5.2).

## Licence — inherited, never invented (D5)

`LICENSE` is a pointer, not a licence: it records the inheritance and where the upstream texts live.
Nothing third-party is redistributed from this repo — the vendor bootloader is not committed (§2.4) and
the two inputs are fetched by checksum — so there is deliberately no vendor licence text here.
