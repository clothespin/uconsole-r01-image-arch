# uconsole-r01-image-arch

The Arch Linux image for the uConsole R-01: partition table, `boot.scr` and how to generate it,
`make image`, the card writer and verifier, and the instructions for flashing a card and for
recovery. This is the repo where a user can brick their card, and the one that builds the Arch
`.img`. Arch is the first image; images of other distributions get repositories of their own,
named the same way. (Until 2026-11-28 this repository was `uconsole-r01-image`.)

**Download:** The image this repository builds is published by `uconsole-r01-rootfs-arch`
(`uconsole-r01-arch.img.xz` and `SHA256SUMS`): every night, from every repository's main branch, as
a *pre-release* (verified and booted in QEMU), and as a *release* once a nightly has passed the
acceptance tests on a uConsole - the newest of those is
https://github.com/clothespin/uconsole-r01-rootfs-arch/releases/latest. The install guide is in
`uconsole-r01-docs` (`content/user/install.md`).

**The kernel pin.** `scripts/pin-kernel.sh <package>` rewrites the kernel package's pin in
`parts/inputs.sh` (version, pkgver, pkgrel and sha256, all read from the package) and the comment
saying what was pinned and when. The nightly's rebase onto a new kernel release runs it.

**The builder.** `scripts/make-image.sh` assembles the image (a 4096 MiB sparse `.img`) from three
inputs, each pinned to a sha256 (`parts/inputs.sh`). `scripts/verify-image.sh` re-reads the built file and prints one PASS/FAIL/SKIP line
for each clause in the contract. `tests/run-tests.sh` verifies the failure side of the contract -
that a missing or substituted input will stop the build with exit code 3 without writing anything.
Images built with a provisioned root filesystem booted on the lab board on 2026-11-28 and passed the
lab's acceptance tests (below). Every nightly image is verified and booted in QEMU
(`tests/qemu-boot.py`). A green run means only its assertion, not "it works."

**The write side refuses more than it writes.** `scripts/write-image.sh` writes an image to a
removable disk, but only if the image's sha256 matches a `SHA256SUMS` file beside the image and the
target device is a whole disk and not mounted or used as swap and not the system disk this host is
running from and is at least as large as the image. `scripts/mk-card.sh` is the same but for writing
a known-good image to a recovery card. `docs/write-and-recover.md` contains the operator's procedure
for writing images to cards and for getting a board that does not boot back. `tests/write-image-test.sh` demonstrates
each refusal and a successful write to a loop device (11/11). It wrote the card that passed the
lab's acceptance tests on 2026-11-28.

## What the build consumes - three inputs, each by sha256 (`parts/inputs.sh`)

| label | input | pin (this build) |
|---|---|---|
| E2 | `linux-uconsole-r01-7.3.5.r01.5-1-riscv64.pkg.tar.zst` (the reproducible build of `uconsole-r01-kernel-arch` 03ab033) | `899b645ab7a8e3c74dda171a13b2d6c4cca3cc08ca3e2c307000c97d6ca6d52c` |
| E3 | `uconsole-r01-board`'s `files.sha256` (104 entries) | `044c5fffb6477030054bf227f9ed986eafa106991659e7ccf839f9f514b328e3` |
| - | the vendor boot region (`vendor/boot-region.bin.xz` in this repository) | raw `2eb83d92e9fe14654dca7ae0ac3dd1d90a90c0d391ccf60e5b1ef877a100f44e` (33546240 B) |

Two honest notes about that table:

- **E3 is two things: the overlay (always), and a root filesystem tarball (when given).** The overlay is
  the board files of `uconsole-r01-board`, pinned by the hash of its manifest. `--rootfs` takes the tarball
  `uconsole-r01-rootfs-arch` builds (first one: 2026-11-28); that is the release path. Without it `p4` is
  *kernel package + overlay and nothing else*. The builder pins the overlay repository's `files.sha256` by
  hash and verifies all 99 entries within the image so this is as good as a tarball pin - but p4 without
  userland cannot boot to a shell and this README will not pretend otherwise.
- **The boot region is embedded by default**, from `vendor/boot-region.bin.xz`, committed here since
  2026-11-28: the vendor boot chain, byte-for-byte as ClockworkPi's stock image has it. `NOTICE.md` records
  what it is and that no license over it is claimed; `TAKEDOWN.md` is the procedure if a rights holder asks.
  `--bootloader FILE` takes a region extracted from a ClockworkPi image with
  `scripts/extract_bootloader.sh`; `--no-bootloader` writes the zero-filled region.

## How to build, verify, test

```
scripts/make-image.sh                     # -> out/uconsole-r01-arch-<ver>.img + .build-manifest.txt + SHA256SUMS
scripts/verify-image.sh                   # re-reads the newest out/*.img; exit 0 iff FAIL=0
tests/run-tests.sh                        # the missing/substituted input tests; no root needed
tests/write-image-test.sh                 # the writer's refusal cases + a write to a loop device; sudo -n needed
scripts/make-image.sh --check-inputs      # print the input table and stop (this is what CI's e2e job will do)
scripts/make-image.sh --rootfs <rootfs-arch-....tar.zst>   # the release path: a provisioned root filesystem in p4
tests/qemu-boot.py out/<img> --kernel-pkg <pkg> [--login root:<default password>]   # boot the image in QEMU's virt machine
scripts/make-image.sh --testbed-base DIR  # TESTBED-... .img from a local rootfs tree - never a release
scripts/write-image.sh --target /dev/sdb --image out/<img> --show      # print what the target is; write nothing
scripts/write-image.sh --target /dev/sdb --image out/<img> --dry-run   # print the plan; write nothing
scripts/write-image.sh --target /dev/sdb --image out/<img> --expect-serial <its serial> --yes   # clear old signatures, write, re-read all of it
scripts/mk-card.sh --target /dev/sdb --image <known-good img> --expect-serial <its serial> --yes  # the recovery direction
```

Options mirror each other (`--kernel-pkg`, `--overlay-repo`, `--bootloader` /
`--no-bootloader`,
`--dtb-variant board|bt`, `--scratch`). Heavy scratch goes to
`${XDG_CACHE_HOME:-$HOME/.cache}/uconsole-r01-image-arch`, never `/tmp`; a failed build leaves its work
directory and prints where.

## Reproducible: the same inputs give the same image

```
scripts/make-image-in-container.sh [make-image.sh options]   # the build in the pinned container
```

Since 2026-11-28, `make-image.sh` fills p3 and p4 as staging directories and builds each of them
with `mke2fs -d` (in user space: no loop device, no mount), with the filesystem UUIDs and hash
seeds pinned in `parts/layout.sh`; p2 is built with `mkfs.fat --invariant` and its one file is
copied in with `mcopy -m`, dated to the source date. Every timestamp is from
`SOURCE_DATE_EPOCH` - unless set, the time of the last commit that changed `scripts/ parts/
firmware/ vendor/`. `make-image-in-container.sh` runs it in the container image and on the day of
the Arch Linux Archive that `parts/build-env` pins (the same pins as the kernel's), so `mke2fs`,
`mkfs.fat`, `mkimage` and `dtc` and the defaults they read do not depend on the build host. Measured
twice on the build host, twice in the container, and a host build against a container build, from
the same inputs: each pair identical, and that image passed `verify-image.sh` (45/0) and the QEMU
boot test. And
across machines: the pipeline on GitHub's runner and a build on the build host, from the same
commits at the same time, gave the same kernel package (`eb1a6847…`), the same root filesystem
tarball (`5e51a539…`) and the same image (`334e28a9…`, `--no-bootloader`).

One thing in the image is made different on purpose: `/var/log/journal` is shipped without its two
ACLs. `mke2fs` stores an entry's extended attributes in the order they appear in the staging
filesystem, so an entry with two is not reproducible; systemd-tmpfiles sets both at every boot, and
the QEMU test's `journal-acls-at-boot` row checks that they are back. Any other entry with more than
one attribute stops the build.

## The image

The partition table is from `parts/layout.sh` (the stock ClockworkPi geometry the vendor u-boot is
built around), the disk id is `0x52303141`, and sector 1 is empty so that bytes 0-8191 of the card
remain the loader's.

| slot | start | sectors | type | notes |
|---|---|---|---|---|
| 2 | 69632 | 249856 | `0c` | FAT, label `R01_EFI`: `uconsole.txt` (the settings file, every setting commented out; board repository README) and the boot loader's marker files |
| 3 | 319488 | 1001472 | `83`, bootable | `boot.scr`, `vmlinuz-<ver>`, `uconsole-r01.dtb` |
| 4 | 1320960 | 7065600 | `83` | the kernel package's `/usr/lib/modules/<ver>` tree, the overlay, the units |

The rules for the boot script (all asserted by `verify-image.sh`):

- **Device tree:** by default the board variant `sun20i-d1-clockworkpi-uconsole.dtb` from the kernel
  package; `--dtb-variant bt` selects the `-bt` tree (the BT-equipped board revision), a *build-time*
  choice recorded in the manifest, never a runtime guess.
- **Cmdline:** the single line in `parts/cmdline`, patched into the dtb's `/chosen/bootargs` (the
  kernel package ships no cmdline of its own). `boot.scr` loads the kernel + dtb to the contract's
  addresses and passes the dtb. It does not embed a second copy of the cmdline so that there is only
  one spelling of it.
- **No `extlinux.conf`, no `uEnv.txt`, no `grub.cfg`, no `.dtb` soup on p3:** the rule is
  `parts/layout.sh`'s `layout_p3_unexpected()` and `tests/p3-stray-test.sh` proves it names a stray.

First boot state: `uconsole-grow-rootfs.service` enabled in `sysinit.target.wants` (it grows p4 to
the card at the first boot, unless `/etc/uconsole-r01/no-grow-rootfs` exists, and must run
before switch-root), `uconsole-firstboot.service` enabled in `multi-user.target.wants`,
`ssh-host-keys.service` in both `multi-user.target.wants` and `sshd.service.requires`; the thirteen
4G/GNSS/battery/selftest units are installed but **off** (there is no enablement symlink anywhere -
`units-quiescent` row). There is no `clatd` any more: the modem's RNDIS firmware does IPv4 NAT by
itself, so the image ships no CLAT. Credentials: no host keys, no `authorized_keys`, no
`/root/.ssh`, no shell history, no `*.psk`, no populated `machine-id`, and `root` and `cpi` carry
only the public default passwords, marked expired so that the first login sets new ones - all
checked as rows.

## The first image from a provisioned root filesystem (2026-11-28)

```
scripts/make-image.sh --rootfs ../uconsole-r01-rootfs-arch/out/rootfs-arch-20261128.tar.zst
scripts/verify-image.sh
tests/qemu-boot.py out/uconsole-r01-arch-7.3.5-r01.4.img --kernel-pkg <the pinned package> --login root:<default>
```

`uconsole-r01-arch-7.3.5-r01.4.img`, sha256 `ae467d97…ec17`: `verify-image.sh` 45 PASS, 0 FAIL. In
QEMU's `virt` machine with the image's own kernel: a login prompt 27 s after power-on, the first
login as root was made to set a new password, `systemctl is-system-running` is `running` with no
failed unit, four SSH host keys and a machine-id were made on that boot, `uconsole-4g.target` is
disabled. `CHANGELOG.md` has what was changed to get there.

**It has not run on a board.** QEMU has no panel, no Wi-Fi chip, no modem and no USB gadget; the
sections below about what a run proves still apply to this image.

## Testbed mode (`--testbed-base`): proving the chain before E3 exists

> The sections from here until "Writing a card" describe the testbed images of 2026-11-22/24, which
> laid the kernel and the overlay on top of a rootfs tree captured off a lab card. They are kept as
> the record of that work. Two of the things in them are no longer true of an image built today:
> kmscon ran on tty1 (today the kernel console does, and kmscon is installed but only runs with
> `console=kmscon` in `uconsole.txt`), and the base is a provisioned root filesystem tarball, not a
> capture.

E3's base rootfs tarball has no published source yet, so the release build's `p4` has the kernel
package and the overlay and nothing that can boot to a shell. `--testbed-base <dir>` is the way to
test the chain on hardware anyway: it lays a **rootfs tree** into `p4` *before* the kernel package
and the overlay, so that both are laid on top of it exactly as they will be on E3's tarball.

**A testbed image is never a release and must never be published, redistributed or shipped.** The
base rootfs in it is a capture taken off a card in the lab, not something built from a published
source. It is not ours to redistribute, and it carries that card's own state - its root and `cpi`
password hashes, its `/root/.ssh`, its two `iwd` profiles. The mode says this in four places so that
the statement travels with the bytes and does not depend on someone remembering the command line:

1. a banner on stdout before anything is built, naming the tree it is about to lay in;
2. the artifact's name: `out/TESTBED-uconsole-r01-arch-<ver>.img`, never `uconsole-r01-arch-...`;
3. `/TESTBED-IMAGE` inside the image - reason, build time (UTC), base tree, kernel version;
4. `scripts/verify-image.sh` reads the marker back and prints it (`testbed-marker`) and refuses a
   name/marker mismatch in either direction.

It also refuses to start on a tree that is not an Arch root filesystem (exit code 3, before a byte
is written): `ID=arch` in `etc/os-release`, no `etc/apt`/`etc/init.d`/`etc/NetworkManager`/`etc/ModemManager`,
and an executable `usr/bin/pacman`. A vendor image's root filesystem is Ubuntu and laying one in
would produce an image that is not this project's work at all. `tests/run-tests.sh` has that refusal
as a case.

Built twice on the build host from the card rootfs captured in the lab (the artifact is git-ignored
(`*.img`) and its sha256 is recorded here so that a later build can be distinguished from an earlier
one). The first build is kept in `out/prev-20261122-2328/`; the current one:

| field | value |
|---|---|
| artifact | `out/TESTBED-uconsole-r01-arch-7.3.5-r01.1.img` |
| size | 4294967296 B logical (4096 MiB sparse, 2.2 GiB on disk) |
| sha256 | `34a28a3570899d8c2742922cf4c89056e108514a8af4b889f17dfa447c1c3673` |
| base tree | the captured card rootfs (~2.0 GiB, 54146 entries, 207 pacman packages - kmscon and the CommitMono font were added to it, below) |
| marker | `/TESTBED-IMAGE`, built `2026-11-23T08:33:52Z` |
| verifier | 33 rows PASS, 2 FAIL, **0 SKIP** - the SKIPs that the release path cannot answer (`etc-shadow`, `base-rootfs`) are judged here |
| superseded | `0d410c5f0f34bb955fb2ad9fdd46d767ff008570b76500547c0ebf2f760c9e2f` (26 PASS / 2 FAIL: the p4 that image carried had no `usr/bin/kmscon` and no Powerline font; the defect the console step below fixed) |

The two FAILs are the point and not a defect to hide: `etc-shadow` finds that root's field is a
73-char password hash rather than the `!`/`*` that the image contract requires, and `secrets` names
`/root/.ssh`, the two `iwd` profiles and the `cpi` user. A design that has those in it cannot be
released, which is exactly why the output of this mode never leaves the lab. Nothing here has been
flashed or booted: a testbed image proves the chain up to the flash and the board is the only place
the rest gets proved.

### The base tree's console packages (one-time, 2026-11-23)

`--testbed-base` lays in whatever the captured tree has and the capture predates the console the
card runs today: no `usr/bin/kmscon`, no kmscon unit, and an `etc/vconsole.conf` that names
`ter-u20b`. This repository is not allowed to fix that (a build must not know what a package split
is, parts/inputs.sh) so the tree was brought forward once, in the tree itself, with `pacman` from
the mirror its own `etc/pacman.d/mirrorlist` names. No `-Sy`: the packages resolve from the tree's
sync databases so that nothing already installed gets upgraded.

```sh
EXP=<the captured tree>                        # a root filesystem copied off a lab card; not in git
cp /etc/resolv.conf "$EXP/etc/resolv.conf"    # the tree's is the stub-resolv.conf symlink, dangling here
mkdir -p ~/projects/.scratch/pacman-pkg
sudo mount --bind ~/projects/.scratch/pacman-pkg "$EXP/var/cache/pacman/pkg"   # must be a mount point
for d in proc sys dev; do sudo mount --bind /$d "$EXP/$d"; done
sed 's/^CheckSpace/#CheckSpace/' "$EXP/etc/pacman.conf" > "$EXP/tmp/pacman-nospace.conf"
sudo chroot "$EXP" /bin/bash -c \
  'pacman --config /tmp/pacman-nospace.conf -S --noconfirm --needed kmscon otf-commit-mono-nerd'
```

`CheckSpace` is off for that one run because the check looks for a mount point named `/` in
`/proc/self/mounts` and inside a chroot `/proc` is the host's, where `/` is not a mount point of the
tree. The cachedir bind mount is what lets the download check pass; it also keeps the 5.89 MiB of
packages in `~/.scratch/pacman-pkg/` for a re-run.

The transaction installed eight packages (199 -> 207) from `$HOME/projects/.scratch/pacman-pkg/`:
kmscon 10.1.0-1, kmscon-terminfo 10.1.0-1, libdrm 2.4.134-1, libpciaccess 0.19-1, libtsm 4.8.0-1,
libxkbcommon 1.13.2-1, xkeyboard-config 2.49-1, otf-commit-mono-nerd 3.5.1-2. The package archives
that pin them (`sha256` of the two that were named on the command line, from the same mirror the
lab's provisioning script installs them from by name): `kmscon-10.1.0-1-riscv64.pkg.tar.zst`
`986574ee4c39052b4aa1d610f16b929b4322d95aafda4cec4a6f568269e9c98d` and
`otf-commit-mono-nerd-3.5.1-2-any.pkg.tar.zst`
`62d6fa2a3d3caf7319eadff3d81dbaf8947b0c0319a3a26888313e15a196e1b6`. After the run `ldd /usr/bin/kmscon` inside the tree reported no unresolved library, and `usr/bin/kmscon` is `ELF 64-bit LSB pie executable, UCB RISC-V … dynamically linked`.

Undo: `pacman -R kmscon otf-commit-mono-nerd` inside the same chroot, then restore
`etc/resolv.conf` as the `../run/systemd/resolve/stub-resolv.conf` symlink and unmount. What the run
leaves behind besides the packages: entries in `var/lib/pacman/local` and `var/log/pacman.log`.

## Writing a card, and recovering one

`scripts/write-image.sh` is the only writer. It decides three things before `dd`, and every refusal
prints the value it judged:

- **the image is the one a `SHA256SUMS` file beside it names**, and its digest matches - the file
  *name* is not a rule, which is how a release image and a `TESTBED-…` image go through one tool;
- **the target is a whole disk**, not a partition, not mounted, not swap, not the disk this host is
  running from (no override), at least as large as the image and removable per
  `/sys/block/<dev>/removable`;
- **`--yes` was given** - `--dry-run` prints every command it would run and runs none.

After writing it drops the host's cached copy of the target (`blockdev --flushbufs`) and then
re-reads the target's first MiB and since 2026-11-24 the whole image (the device, not the page
cache; `O_DIRECT` reads were used until 2026-11-28 and fail with the `dd` of Ubuntu 26.04), and its partition table with
`sfdisk -d`, printing both sides of each comparison. Real output of the dry run against the
testbed image, target a 5120 MiB loop device:

```
!! TESTBED IMAGE — TESTBED-uconsole-r01-arch-7.3.5-r01.1.img carries lab credentials (captured root password hash,
!! /root/.ssh, two iwd profiles). It must never be published, shared, or handed to
!! anyone, and this card must not leave the lab. Lab operation only.
write-image: digest  0d410c5f0f34bb955fb2ad9fdd46d767ff008570b76500547c0ebf2f760c9e2f  matches out/SHA256SUMS
write-image: target /dev/loop1  whole disk loop1, removable=1, model=a loop device (a file, not a disk), 5120 MiB
+ sudo -n dd if=out/TESTBED-uconsole-r01-arch-7.3.5-r01.1.img of=/dev/loop1 bs=4M conv=fsync status=progress
+ sudo -n blockdev --flushbufs /dev/loop1
+ sudo -n dd if=/dev/loop1 of=…/target-head bs=1M count=1 iflag=direct status=none
+ head -c 1048576 out/TESTBED-uconsole-r01-arch-7.3.5-r01.1.img > …/image-head
+ sudo -n sfdisk -d /dev/loop1 > …/target.table
+ sfdisk -d out/TESTBED-uconsole-r01-arch-7.3.5-r01.1.img > …/image.table
write-image: dry run — nothing written, nothing read back; /dev/loop1 untouched
```

`tests/write-image-test.sh` is **11/11** on the build host, no hardware, in 3 seconds:
`digest-corrupt`, `not-a-block-device`, `mounted-device`, `no-confirm`, `partition-refused`
(`/dev/nvme2n1p2`), `host-disk-refused` (`/dev/nvme2n1`, the disk this host boots from),
`testbed-dry-run` (5 GiB target backing file still `0 KiB` used), `writes-and-verifies` (an 8 MiB loop
device written and read back, first MiB compared by the test itself not the tool),
`mk-card-refuses-testbed`, `mk-card-dry-run`, `mk-card-records-card` (an 8 MiB write whose
`card-<UTC>.txt` record names the image, its digest and the device).

`scripts/mk-card.sh` is the recovery direction: it refuses a `TESTBED-…` image (lab credentials,
never proven to boot), delegates the write to `write-image.sh` so that there is one set of
refusals, records the card in `out/card-<UTC>.txt` (`--record-dir` to put it elsewhere), and prints
the recovery checklist. The procedure itself is `docs/write-and-recover.md`.

What this section does **not** claim:

- **No real card was written, and no board booted.** Every write above went to a loop device.
- **macOS is not documented.** No macOS host here, no macOS procedure in the lab's records, and the
  tool's checks read `/sys` and `/proc`; `docs/write-and-recover.md` section 4 says so instead of
  inventing a `dd` recipe nobody has run.
- **No boot-order claim.** "SD before eMMC" is not in the lab's records (0 grep hits); what they do
  establish is that the BootROM boots from the card and that the root filesystem is
  `/dev/mmcblk0p4` on it.
- **No stall watchdog.** The lab's `14cd:1212` reader stalls for minutes mid-transfer; the lab's own
  flashing script watches and retries, and is the right script for it.

## What this run proves - and what it does not

`scripts/verify-image.sh` on `out/uconsole-r01-arch-7.3.5-r01.1.img` (4294967296 B logical, 159 MiB
on disk, sha256 `a57beea8496ea1c38020ed5ef4c80fb29779551f3b31adf7daf0d0f4b585a4d1`), **rows:
PASS=22 FAIL=0 SKIP=2, VERDICT: PASS**. The load-bearing rows, quoted:

```
PASS layout           3 slots == parts/layout.sh: 2 69632 249856 c 0; 3 319488 1001472 83 1; 4 1320960 7065600 83 0
PASS boot-region      2eb83d92e9fe14654dca7ae0ac3dd1d90a90c0d391ccf60e5b1ef877a100f44e
PASS boot-region-magic eGON.BT0
PASS p3-dtb-cmdline   earlycon=sbi console=tty0 clk_ignore_unused loglevel=4 fbcon=rotate:1 cma=8M net.ifnames=0 root=/dev/mmcblk0p4 rootwait rootfstype=ext4 rw panic=-1 systemd.crash_action=freeze
PASS p3-only-contract-files boot.scr, vmlinuz-7.3.5-r01.1, uconsole-r01.dtb
PASS kernel-installed 282/282 files byte-identical to linux-uconsole-r01-7.3.5.r01.1-1-riscv64.pkg.tar.zst; aggregate sha256 141a51e7c653f1fd830a7c86c00473cd5c549969b4ca7d0c3dc012aa47c481b6
PASS overlay-installed 94/94 manifest entries verified in p4 (sha256, size, mode)
PASS units-quiescent  13 installed-and-off units (4G/GNSS/battery/selftest) have no enablement symlink
SKIP base-rootfs      no base rootfs in this image: sshd/iwd/networkd enablement, /etc/hostname, /etc/shadow cannot be judged
```

`tests/run-tests.sh`: **8/8** - `inputs-resolve`, `kernel-package-missing`, `kernel-package-substituted`, `overlay-missing`, `bootloader-missing`, `bootloader-substituted` (each exit code 3, no image written), `nothing-written`, `p3-stray-rule`.

What that does **not** prove and what nobody should read into it:

- **On the board.** Images built by this repository from a provisioned root filesystem booted on the
  lab board from a fresh card on 2026-11-28 and passed the lab's acceptance tests, once with a
  build-host kernel and once with CI's. Not yet tried: the hardened grow step on hardware (2026-12-11:
  `tests/qemu-boot.py --grow-extra-mb` covers it in QEMU on a disk larger than the image), and
  logging in on the panel of such a card (both runs were driven over the USB cable).
- **CI.** `lint` and `tests` (units, the p3 rule, the card writer on loop devices) run on every
  push. The whole chain - the kernel package, the Arch root filesystem, the card image,
  `verify-image.sh` and a boot in QEMU - runs every night in `uconsole-r01-rootfs-arch`, whose
  nightly workflow reads this repository and publishes the image as a release there. The
  placeholder jobs in `ci.yml` (`e2e`, `assert-layout`, `qemu-boot`, `write-verify`) stay
  `if: ${{ false }}`.
- `/usr/bin/uconsole-selftest` ships from the overlay but is not built by its repo yet, so the unit
  is installed-and-off and the selftest hooks are untested.
- **The known-good dtb fallback has nothing to fall back to:** `parts/boot.cmd` loads
  `uconsole-r01-good.dtb` when p3 carries no `r01-ML-OK.txt` marker, and this image ships neither. A
  real boot therefore depends on the marker path, which is a boot-time fact this repo cannot
  assert; it is listed here so the first flash does not discover it.

## What this repo owns

| path | what it is |
|---|---|
| `parts/layout.sh` | the partition table, the boot region offset, and the p3 name rule - the single place where the sizes live; `verify-image.sh` and `tests/` read it, not a copy |
| `parts/inputs.sh` | the three inputs and their sha256 pins; `--check-inputs` prints it |
| `parts/boot.cmd`, `parts/boot.scr.in`, `parts/cmdline` | the u-boot script, its `mkimage` template, the one cmdline |
| `parts/units.sh` | which units the image enables and which must be off (4G stays off by default) |
| `scripts/make-image.sh` | `make image`: verify inputs -> boot.scr -> dtb -> table -> region -> filesystems -> p3/p4 -> manifest |
| `scripts/verify-image.sh` | the verifier: rows over the built file, `out/verify-*.txt` |
| `scripts/write-image.sh` | the writer: digest, whole-disk, unmounted, non-system, removable - then dd, then re-read the first MiB and the table |
| `scripts/mk-card.sh` | the recovery writer: refuses a TESTBED image, records the card, prints the recovery checklist |
| `tests/run-tests.sh`, `tests/p3-stray-test.sh`, `tests/write-image-test.sh` | the failure-side tests |
| `docs/write-and-recover.md` | writing on Linux, verifying, boot order (what is and is not established), boot failure steps |
| `docs/flash.md`, `docs/recovery.md`, `docs/boot-chain.md` | not written: the flash/recovery procedure went into `docs/write-and-recover.md`; the four boot chain invariants are still unclaimed |
| `--distro` switch | not built: the builder makes Arch images only |

## What this repo must never contain (enforced by `lint`)

- Patch text, kernel config symbols, userspace package choices, firmware blobs.
- **A raw card dump** (`backup.bin*`: the stock image's first 32 MiB as copied off a card):
  `.gitignore` covers it and `lint` fails on it. The boot region itself is committed as a reviewed
  extract: `vendor/boot-region.bin.xz` (`NOTICE.md`).
- Anything on the cross-cutting list of paths that no repository may track, identical in all five
  repos - which is what makes `backup.bin*`, `extlinux.conf` and `grub.cfg` a lint failure here
  rather than a review comment.

## Version

`v7.3.5-r01.2` normally, `v7.3.5-r01.2.img.2` if only the rootfs/image side has changed. It reuses
the kernel version string on purpose: the release is named after the one number a user can compare
with upstream.

## CI: what it proves today

`ci.yml` runs `lint` (any tracked path on the forbidden list above, which includes raw card dumps
and `extlinux.conf`) and `tests` on every push. The end-to-end build - kernel, root filesystem, card
image, verification, a QEMU boot - and the publishing of each night's image are the nightly workflow
of `uconsole-r01-rootfs-arch`. The placeholder jobs in `ci.yml` stay disabled.

## License

`LICENSE`: MIT, for this repository's own files. The one piece of third-party material committed
here, the vendor boot region, and the terms each part of an image carries: `NOTICE.md`. No license
over the boot region is claimed.
