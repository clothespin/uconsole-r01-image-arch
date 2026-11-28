# If a rights holder objects to the vendor boot region

This repository ships `vendor/boot-region.bin.xz` - the vendor boot chain: Allwinner boot0, an
OpenSBI fork, a DTB and U-Boot - with its provenance recorded and no licence claimed (`NOTICE.md`
section 1). The accepted outcome of that position is that a rights holder asks and the file goes.
This is that removal, written down so that it is one commit and not an afternoon.

Who could ask: Allwinner, ClockworkPi, or a copyright holder of OpenSBI or U-Boot. The Broadcom
firmware files are `uconsole-r01-board`'s and have their own procedure there. Remove only what was
named.

## Removing the boot region

1. `git rm vendor/boot-region.bin.xz`, and delete every published `.img` (and compressed `.img`)
   from the releases of `uconsole-r01-rootfs-arch`, where the nightly publishes them: each one
   embeds the region at bytes 8192 .. 32 MiB and is the same material.
   Kernel packages, root filesystem tarballs and their package files do not contain it.
2. Put a `vendor/README.md` in its place:

   ```
   # The vendor boot region is not redistributed. Extract it from a ClockworkPi image:
   scripts/extract_bootloader.sh uConsole_R01_v1.3b.img.xz ~/r01-boot-region.bin
   scripts/make-image.sh --bootloader ~/r01-boot-region.bin [...]
   ```

3. Nothing in the build changes: `make-image.sh` and `verify-image.sh` check the region against
   its pinned sha256 (`parts/inputs.sh`) wherever it comes from, and fail naming the expected hash
   when it is missing. Check with one build using a region extracted as above.
4. The nightly can then no longer build a card image without a region it is given; build it with
   `--no-bootloader`, and stop publishing images, until a way to supply one is decided.
5. Update the statements that say the file ships: `NOTICE.md` section 1, `README.md`, and the
   documentation's licence page. Keep the facts - the inspection is what makes the extraction
   instructions trustworthy, and it is not a redistribution.

## Replying

Say exactly what was removed, from which repositories and releases, and that the project recorded
provenance and licence facts but never asserted a licence over the material. Do not argue the
position in the reply.
