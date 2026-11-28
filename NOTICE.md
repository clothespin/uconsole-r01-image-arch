# Third-party material in this repository and in the images it builds

The project's own files here - the scripts, the layout, the U-Boot script text, the tests and the
docs - are MIT (`LICENSE`). This file covers what is not ours.

## 1. The vendor boot region: `vendor/boot-region.bin.xz`

Every image this repository builds carries the vendor boot chain at device bytes 8192 .. 32 MiB,
copied byte for byte from this file.

| field | value |
|---|---|
| file | `vendor/boot-region.bin.xz` (xz, 527 388 bytes) |
| sha256 (file) | `d88b75a9201fb2582d4b5b5a6e31522847f98e4b4ec32770444bce474e10d87a` |
| sha256 (uncompressed region) | `2eb83d92e9fe14654dca7ae0ac3dd1d90a90c0d391ccf60e5b1ef877a100f44e` |
| uncompressed length | 33 546 240 bytes (32 MiB - 8192) |
| placement | device offset 8192, unchanged from the stock image |
| provenance | bytes 8192 .. 32 MiB of ClockworkPi's stock image `uConsole_R01_v1.3b.img` (2023-06-12, 7 660 896 256 bytes), verbatim: the same span read out of that image has the same sha256. The copy came to the project through the PotatoMania Arch recipe |

What it contains, as measured:

| region | what it is | license material found in it |
|---|---|---|
| 8192 .. 8192+0xc000 | Allwinner **boot0** loader (`eGON.BT0` at 8192+4), proprietary | **none: no license text anywhere in it** |
| 0x1004000 .. | Allwinner **boot-pkg** table, three slots: `opensbi`, `dtb`, `u-boot` | - |
| slot `opensbi` | **OpenSBI v0.9-204-gc9024b5** (Allwinner fork) | no BSD-2-Clause notice |
| slot `dtb` | DTB, model `Allwinner D1 NeZha` | no license text |
| slot `u-boot` | **U-Boot 2022.01-17750-gd5c119c132** | GPL-2.0 text present; **no written offer of corresponding source** |
| elsewhere | stale, unreferenced U-Boot `2021.10-rc3` and EFI tables, a leftover `mkswap` superblock at device 4 MiB, zero fill | n/a |

**What we claim: nothing.** The boot0 region carries no license at all; the OpenSBI fork ships
without the notice its license requires; the U-Boot build ships without the written source offer
GPL-2.0 requires. We do not possess the vendor's OpenSBI patches or U-Boot configuration, so a
corresponding-source offer could not be honoured and none is made. This repository asserts no
license over these bytes and no compliance claim for the OpenSBI or U-Boot builds inside them. It
records what the material is, where it came from, and what it does and does not contain.

Nothing else in the build depends on these particular bytes: the same region extracted from a
ClockworkPi uConsole image works (`scripts/extract_bootloader.sh`), and that is also the way to
build if this file is ever removed (`TAKEDOWN.md`). The file contains no device-unique data: no
MAC address, key, e-mail address, host name or path.

## 2. What an image contains, and whose terms each part carries

| part of the image | comes from | terms |
|---|---|---|
| the kernel package | `uconsole-r01-kernel-arch`, with the patch series of `uconsole-r01-patches` | GPL-2.0, the kernel's; it embeds the board's Wi-Fi and Bluetooth firmware and the wireless regulatory database, whose license texts it installs in `/usr/share/licenses/linux-uconsole-r01/` (that repository's `NOTICE.md`) |
| the Arch Linux packages | Arch Linux RISC-V, installed by `uconsole-r01-rootfs-arch` | each package's own; their texts are in `/usr/share/licenses` on the image |
| the board files | `uconsole-r01-board` | MIT, except three Broadcom/Cypress firmware files and a console font, whose license texts are installed in `/usr/share/licenses/uconsole-r01-board/` (that repository's `NOTICE.md`) |
| the boot region | this repository, section 1 | none claimed |
| `boot.scr`, the partition layout, the first-boot units | this repository | MIT |

## 3. Rules for whoever adds files

1. Never add a license text of our own invention.
2. Never commit a vendor DTB, a vendor kernel or a raw card dump (`backup.bin*`): `lint` refuses
   them. The boot region above is committed on purpose, as a reviewed, documented extract.
3. Firmware blobs belong to `uconsole-r01-board` and `uconsole-r01-kernel-arch`; they reach an
   image through the board files and the kernel package, never through this repository.
