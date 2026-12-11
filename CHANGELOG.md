# Changelog - uconsole-r01-image-arch

Format: one section per git tag, newest first. The tag is the release (`v7.3.5-r01.2`); the
section names the kernel package (E2) and rootfs tarball (E3) it was built from, by sha256.

## Unreleased

### Growing the root partition on first boot is the default again (2026-12-11)

`uconsole-grow-rootfs.service` was opt-in between 2026-11-24 (abd4d33) and this change: it ran
only when `/etc/uconsole-r01/grow-rootfs` existed, which no image ever shipped, so every image
built in between left a 64 GB card with its 4 GiB root - seen on the promoted nightly-20261204
(acceptance 2026-12-05: `grow-rootfs-size as-built`, and the grow log empty because the unit had
never run). The condition is now inverted: growing happens at the first boot unless
`/etc/uconsole-r01/no-grow-rootfs` explicitly disables it. The script keeps every guard the
opt-in era added (validated reads, never shrink, a loud failure if the table loses a partition),
writes what it prints to `/var/lib/uconsole-r01/grow-rootfs.log`, and is exercised by
`tests/qemu-boot.py --grow-extra-mb`, which boots the image on a disk larger than itself and
checks the root fills it. That test found a second defect the same day: the script picked
"partition 4" by matching the root's name suffix (`*p4`, true for mmcblk0p4), so it skipped
`/dev/vda4` on every QEMU boot; it now takes partition 4 of the root's disk whatever the
controller calls it. A failed `resize2fs` now says so in the log, and the
"already full size" branch grows the filesystem into an already-full
partition instead of claiming completion - the corrupt test image below
had shown a table grown with a filesystem that never grew. The lab
acceptance script had passed the un-grown card as one of "two
right answers"; it now fails a card that did not grow without the marker.

### uconsole.txt on p2, and the kmscon console as an option (2026-12-02)

p2 is no longer empty: it carries `uconsole.txt`, the board repository's settings template, which
sets nothing (publish plan D43). `console=kmscon` there puts kmscon on tty1 at the next boot;
`hostname=` and `timezone=` are read by the first-boot service, which still reads
`r01-firstboot.conf` too. `verify-image.sh`: `p2-empty` is now `p2-contents` (uconsole.txt alone,
identical to the template), and `tty1-from-uconsole-txt` (no login on tty1 enabled in /etc, the
console generator present) and `console-kmscon-option` (kmscon, its unit, its configuration, the
CommitMono font and mtype) are new. `tests/qemu-boot.py` takes `--set NAME=VALUE` and `--display`
and checks who owns tty1. The build container installs mtools.

### Reproducible: the same commits give the same image (2026-11-28)

The image is built from staged trees with `mke2fs -d` and `mkfs.fat --invariant`, with pinned
filesystem identifiers and every timestamp from the commit, in the container `parts/build-env`
pins (`scripts/make-image-in-container.sh`). The pipeline on GitHub's runner and a build on the
build host, from the same commits at the same time, gave identical bytes at every step: kernel
package `eb1a6847...`, root filesystem tar `5e51a539...`, image `334e28a9...`.

E2 now pins `eb1a6847...`, CI's reproducible build of the kernel: the same files as
`96e061f5...` (below) except 52 bytes of `vmlinuz`, the build time and the build ID hashed over
it.

### The kernel is CI's build (2026-11-28)

E2 now pins `linux-uconsole-r01 7.3.5.r01.4-2` as `uconsole-r01-kernel-arch`'s CI built it (commit
`b9a9727`, Arch's `riscv64-linux-gnu-gcc` 16.2.1), sha256
`96e061f5a32a300a0bb5fe3db27d9e04b7b731da6579cc36d351b626d727c9e0`. It replaces `574b1717...`, the
same version built on the build host with the vendor's GCC 8.1. An image with it
(`85225774...`, otherwise the same 206 packages) booted on the lab board from a fresh card and
passed the lab's acceptance, 38 rows, none failed; its first reboot, recorded on the USB console,
was clean.

### The first image from a provisioned root filesystem (2026-11-28)

Until now p4 held the kernel package and the overlay over nothing, or over a tree captured off
a lab card (testbed mode). `uconsole-r01-rootfs-arch` can now build a root filesystem, and this
is the first image made from one.

- `--rootfs` takes that tarball. With it the vendored package files are not laid in (the tarball
  has them as packages), and a kernel the tarball already has installed through pacman is compared
  with the pinned package instead of being unpacked over it. The tarball is unpacked with numeric
  owners and its extended attributes; without `--xattrs` the file capabilities of `newuidmap`
  and `newgidmap` were dropped without a word, which the first image showed.
- The builder has no console step any more. The panel console is the kernel's; the font, its
  Unicode map and `/etc/vconsole.conf` arrive with the overlay, and nothing else is read for the
  console. `--console-repo` and the kmscon rows are gone.
- `verify-image.sh` judges the accounts by the rule decided on 2026-11-26: `root` and `cpi` with
  default passwords marked expired, and no other password in the image. New rows: `no-autologin`,
  `xattrs-kept`. `kmscon` is no longer a required command.
- `tests/qemu-boot.py` boots an image in QEMU's `virt` machine with the pinned kernel, does the
  first login on the serial console and reports what the system says about itself.
- The build manifest names its inputs by repository and file. It used to print where the build
  host keeps them, which is the builder's home directory, in a file meant to be published.
- `parts/inputs.sh`: overlay pin `6cb7633d...e67a` (board `c4c0f52`, 96 entries).

Measured on `uconsole-r01-arch-7.3.5-r01.4.img`, sha256 `ae467d97...ec17`, built from
`rootfs-arch-20261128.tar.zst` (`234c1eab...5191`):

- `verify-image.sh`: 45 PASS, 0 FAIL. The first attempt had 43 PASS and 1 FAIL - an empty
  `/root/.ssh` that the Arch RISC-V base ships, since removed by the provisioner.
- `tests/qemu-boot.py`: login prompt 27 s after power-on with `root=PARTUUID=52303141-04`; the
  first login as root was made to set a new password before anything else; `systemctl
  is-system-running` said `running` with no failed unit; four SSH host keys and a machine-id
  existed that the image does not ship; the first-boot unit had run; `uconsole-4g.target` was
  disabled; `cpi` was in `wheel` with sudo.

Not measured: anything on the board. QEMU has no panel, no AP6256, no modem and no USB gadget;
there the boot waits 90 s for `/dev/ttyGS0` before it calls itself complete.

### The overlay comes from `uconsole-r01-board` (2026-11-27)

- The repository that holds the board files was renamed from `uconsole-r01-rootfs-arch` to
  `uconsole-r01-board`; `--overlay-repo` defaults to a checkout of that name. The name
  `uconsole-r01-rootfs-arch` now belongs to a small repository with the Arch package lists.
- `parts/inputs.sh`: the overlay manifest pin is `ed1ef3ca...487c`, the `files.sha256` of
  `uconsole-r01-board` `f3c0240`. The shipped bytes are those of the previous pin; the manifest's
  header line names the repository, and that line is what changed.

### Overlay pin moved to the GNSS-assistance overlay (2026-11-27)

- `parts/inputs.sh`: the overlay manifest pin is `902c26d0...e8e5`, the `files.sha256` of
  `uconsole-r01-rootfs-arch` `4c5a325` (94 entries). The previous pin, `06206dcb...`, matched no
  current commit of that repo, so the default build stopped at its input check.
- `parts/units.sh`: `uconsole-4g-assist.service` joins the installed-and-off list. It belongs to
  `uconsole-4g.target` like the other 4G units and runs only when the user starts the stack.
- **Not built**: no image has been made from this pin. The card that the overlay's changes were
  measured on runs a testbed image from 2026-11-24 with the changed files installed on top.

### The builder, a built image, and its verifier

Built on the build host from the pinned inputs: kernel package
`86c2283370f0313c740f435a1e695e01b10ea94380b1774cbaf303b56403fc97`, overlay manifest
`66bfdd0fa9ba4d0724f22dcf104808ee958f69fab46d2af9ac612c0c94cf2528`, boot region (raw)
`2eb83d92e9fe14654dca7ae0ac3dd1d90a90c0d391ccf60e5b1ef877a100f44e`.

- **image** `out/uconsole-r01-arch-7.3.5-r01.1.img` - 4294967296 B logical (4096 MiB sparse, 159 MiB on disk), sha256
  `a57beea8496ea1c38020ed5ef4c80fb29779551f3b31adf7daf0d0f4b585a4d1`. Not committed (`.gitignore`:
  `*.img`, `out/`); it is reproducible from the three pins above.
- `scripts/make-image.sh` - verify inputs -> `boot.scr` -> dtb + cmdline -> MBR -> boot region -> p2/p3/p4 -> manifest.
  Exit 3, before touching the disk, when an input is missing or has the wrong bytes. `--check-inputs`
  prints the input table and stops.
- `scripts/verify-image.sh` - re-reads the built file: 22 rows PASS, 0 FAIL, 2 SKIP (the SKIPs are the base-rootfs
  questions this image has no answer to), `VERDICT: PASS`. Kernel package files compared 282/282 byte-identical plus
  an aggregate hash; overlay 94/94 re-verified by sha256, size and mode inside p4; boot region and `eGON.BT0` magic
  read back off the image; `boot.scr`'s type/arch/os from `mkimage -l`; the dtb's `/chosen/bootargs` compared with
  `parts/cmdline`.
- `parts/layout.sh` gains `layout_p3_unexpected()` - the "p3 carries the boot path and nothing else" rule in one place,
  so the verifier and its test cannot drift from each other.
- `tests/run-tests.sh` (8/8): input table resolves; kernel package missing; kernel package substituted; overlay
  missing; bootloader missing; bootloader substituted - each exit 3 with no image written; `out/` untouched after the
  failures; the p3 stray rule.
- `tests/p3-stray-test.sh`: a fabricated p3 with `extlinux.conf` and `vmlinuz-stock-raw` is reported as exactly those
  two strays, and the contract's own set is not.
- README states what is proven and what is not: never flashed, never booted, no CI job run, no base rootfs yet (E3's
  tarball is unpublished, so p4 is kernel package + overlay only), and `uconsole-r01-good.dtb`'s fallback path has
  nothing to fall back to until the marker exists.
- `.github/workflows/ci.yml` untouched: `lint` still the only job with a body, the other four still
  `if: ${{ false }}`. This change did not enable them.

### Testbed mode: the chain, provable without claiming a release

The release path is unchanged: `p4` still gets the kernel package and the overlay and no base rootfs, because E3's
tarball has no published source. `--testbed-base <dir>` is an opt-in mode that lays a rootfs *tree* into `p4` before
both, so the boot chain can be tried on hardware in the meantime.

- **never a release, said four times** - a banner on stdout, the artifact name `TESTBED-uconsole-r01-arch-<ver>.img`,
  `/TESTBED-IMAGE` written into the image (reason, UTC build time, base tree, kernel version), and `verify-image.sh`
  reading that marker back and failing a name/marker mismatch in either direction. The base rootfs is a capture off
  a lab card - not ours to redistribute, and carrying that card's root/cpi password hashes, `/root/.ssh` and two `iwd`
  profiles - hence: never published, never shipped.
- **refuses a vendor image** - exit 3 with the reason, before a byte is written, unless the tree has `ID=arch`,
  no `etc/apt`/`etc/init.d`/`etc/NetworkManager`/`etc/ModemManager`, and an executable `usr/bin/pacman`. Also
  refuses the combination with `--rootfs`, and refuses a tree that fills more than 95% of `p4` (naming the
  `--size-mb` it needs) instead of failing at the end of the build.
- `scripts/verify-image.sh` gains the rows only a base rootfs can answer: `sbin-init` (resolved *inside* the tree,
  so an absolute link cannot be judged against this host), `etc-shadow`, `etc-hostname`, `base-units` (sshd, iwd,
  systemd-networkd, systemd-timesyncd), `unit-set` (the units `parts/units.sh` names, enabled set == its enabled
  list) and `testbed-marker`. `etc-shadow` and `base-rootfs` are no longer SKIP when p4 holds a tree: they are judged.
- two verifier defects found by the testbed image and fixed: `overlay-installed` and `secrets` read p4 as an
  unprivileged user, so a `0750` `etc/sudoers.d` reported a manifest entry as missing and a `0700` `/root` reported
  a captured root password as absent - both now probe with `$SUDO`; and the `secrets` row printed root's password
  hash verbatim, which is a leak into exactly the commit messages the row exists to prevent (it now prints the
  length and the `$y$` prefix only).
- testbed image (build host, from the captured card rootfs): `out/TESTBED-uconsole-r01-arch-7.3.5-r01.1.img`,
  4294967296 B (4096 MiB sparse, 2.2 GiB on disk), sha256
  `0d410c5f0f34bb955fb2ad9fdd46d767ff008570b76500547c0ebf2f760c9e2f`, 53518 entries laid into p4. Verifier: **26 PASS, 2
  FAIL, 0 SKIP** (release path: 22 PASS, 0 FAIL, 2 SKIP, unchanged). The two FAILs are the capture's own
  credentials - `etc-shadow` (root field is a password hash, not `!`/`*`) and `secrets` (`/root/.ssh`, 2 `iwd`
  profiles, `cpi` user) - which is the mode working: an image with those in it cannot be a release.
- `tests/run-tests.sh` (9/9): the vendor-image refusal added as a case; still no image written by any of the six
  failing builds.
- Nothing flashed, nothing booted, no board access, no push.

### The write side: a writer that refuses, a recovery card, and the procedure

The image contract says what a written card must be able to prove. This adds the operator's tools and drops several
claims the lab's records do not support.

- `scripts/write-image.sh` - refuses unless all of: the image's sha256 matches a `SHA256SUMS` line *beside it*
  (name-independent, so release and `TESTBED-...` images take the same path); the target is a whole disk
  (`target-partition` for `/dev/sdb1`-shaped names); it is not mounted or swap; it is not the disk this host boots
  from (no override); it is at least as large as the image; and `/sys/block/<dev>/removable` is 1. `--yes` authorizes.
  `--dry-run` prints every command with `sudo` and runs *none* of them - not even the reads - so a dry run provably
  cannot touch the target: the 5 GiB backing file behind the loop device is still `0 KiB` used afterwards. Then
  `dd bs=4M conv=fsync status=progress`, and a read-back: the first MiB with `iflag=direct` (the device, not the page
  cache) plus `sfdisk -d` with device names normalized to slot numbers - both sides printed. Exit 0 wrote+verified,
  3 refused before writing, 2 tool error, 1 written-but-mismatched. A `TESTBED-` name gets a 3-line credential banner
  either way.
- the credential warning is printed by `write-image.sh` on stdout-with-`!!` before any check that can fail, and
  repeated as one line after the write; the builder keeps its own wording (`scripts/make-image.sh:138`, `:478`) -
  not factored into a shared helper, because the writer's warning is about the *card* and the builder's is about the
  *build*.
- `scripts/mk-card.sh` - the recovery direction: refuses a `TESTBED-...` image (lab credentials, never proven to
  boot), delegates the write to `write-image.sh` so there is one set of refusals and one read-back, records
  `out/card-<UTC>.txt` (device, image, digest, host, time; `--record-dir` to relocate) and prints the recovery
  checklist, each step with its source.
- `docs/write-and-recover.md` - Linux write/verify; the refusal table; the reader caveat (the lab's own writer
  watches a stalled `14cd:1212` transfer, this tool has no watchdog); **macOS: not documented, deliberately** - no
  host, no macOS line in the lab's records, and the checks are `/sys`/`/proc` based, so a `dd` recipe would be an
  unexecuted instruction; **boot order: no claim.** The lab's records have 0 hits for a boot-order statement; what
  they do say is that the BootROM boots from the card and the rootfs is `/dev/mmcblk0p4` on it. The no-boot steps,
  each from the lab's records: a stale address is not a dead board, boot_id, the `1d6b:0104` `ttyGS0` gadget,
  `screen /dev/ttyACM* 115200` (the node renumbers), the login prompt, sysrq `s`, `u`, `b` (never `b` first), and
  `1f3a:efe8` FEL with the card out (untested here).
- `tests/write-image-test.sh` - **11/11**, no hardware, 3.3 s, every target a loop device or a host path:
  `digest-corrupt` (`3`), `not-a-block-device` (`3`), `mounted-device` (`3`), `no-confirm` (`3`), `partition-refused`
  (`/dev/nvme2n1p2`, `3`), `host-disk-refused` (`/dev/nvme2n1`, `3`), `testbed-dry-run` (5 GiB backing file still `0
  KiB` used), `writes-and-verifies` (8 MiB loop device; the test compares the first MiB itself), `mk-card-refuses-testbed`
  (`3`), `mk-card-dry-run`, `mk-card-records-card` (8 MiB write; the `card-<UTC>.txt` names the image, its digest and
  the device). The positive write is quoted in the commit body.
- README gains the write/recovery section and the three non-claims (no real card, no macOS, no boot-order claim).
- Nothing flashed to a real card, no board access, no push.
