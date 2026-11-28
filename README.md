# uconsole-r01-image

The uConsole R-01 image: the partition table, `boot.scr` and its generation, `make image`, the card
writer and verifier, and the flash/recovery instructions. This is the repo where a user can brick a
card, and the only one that ships a `.img`. Created in WBS **R0** (`16-publish-wbs.md`) from the repo
topology design **`design-repos.md` §4.4** — that design is the source of every rule below.

**R4a state: the builder exists and an image was built and verified on the build host.**
`scripts/make-image.sh` turns three hash-pinned inputs — plus the console payload, which none of the
three carries — into a 4096 MiB sparse `.img` (159 MiB on
disk); `scripts/verify-image.sh` re-reads that file and prints one PASS/FAIL/SKIP row per contract
clause; `tests/run-tests.sh` proves the failure side — a missing or substituted input stops the
build with exit 3 and writes nothing. **Nothing here has been flashed or booted, and no CI job has
run** (§5.6: a green run means the assertion, never "it works").

**R4c state: the write side exists and refuses more than it writes.** `scripts/write-image.sh`
writes an image to a removable disk only after the digest matches a `SHA256SUMS` beside it and the
target is a whole, unmounted, non-system, removable disk; `scripts/mk-card.sh` is the recovery
direction; `docs/write-and-recover.md` is the operator's procedure; `tests/write-image-test.sh`
proves each refusal on a loop device (11/11). Still never a real card: every write quoted in this
repo went to a loop device. `scripts/qemu-boot.sh` and `ci/*.sh` remain unbuilt.

## What the build consumes — three inputs, each by sha256 (`parts/inputs.sh`)

| edge | input | pin (this build) |
|---|---|---|
| E2 | `linux-uconsole-r01-7.3.5.r01.4-2-riscv64.pkg.tar.zst`, CI's reproducible build | `eb1a68473c39925b49efcf2b4058a7cfbcbf29a72494af6415737b13aeb27e26` |
| E3 | `uconsole-r01-board`'s `files.sha256` (96 entries) | `20a087ba014c5da67ecf20cbe348ee37d0411a47ffb5805d2dd2d1a5cb765370` |
| D15 | the vendor boot region, `vendor/boot-region.bin.xz` in this repository | raw `2eb83d92e9fe14654dca7ae0ac3dd1d90a90c0d391ccf60e5b1ef877a100f44e` (33546240 B) |

Two honest notes on that table:

- **E3 is two things: the overlay, always, and a root filesystem tarball when one is given.**
  The overlay is the board files of `uconsole-r01-board`, pinned by the hash of its manifest.
  `--rootfs` takes the tarball `uconsole-r01-rootfs-arch` builds (first one: 2026-11-28); that is
  the release path. Without it `p4` is *kernel package + overlay and nothing else*. The builder pins the overlay repo's `files.sha256` by hash
  and re-verifies all 96 entries inside the image, so the pin is as strong as a tarball pin — but a
  userland-less p4 cannot boot to a shell, and this README must not pretend otherwise.
- **The boot region is embedded by default**, from `vendor/boot-region.bin.xz`, committed here since
  2026-11-28 (publish plan D15, D22): the vendor boot chain, byte for byte as ClockworkPi's stock
  image has it. `NOTICE.md` records what it is and that no licence over it is claimed; `TAKEDOWN.md`
  is how it goes if a rights holder asks. `--bootloader FILE` takes a region extracted from a
  ClockworkPi image with `scripts/extract_bootloader.sh` instead; `--no-bootloader` writes the
  zero-filled region.

## How to build, verify, test

```
scripts/make-image.sh                     # -> out/uconsole-r01-arch-<ver>.img + .build-manifest.txt + SHA256SUMS
scripts/verify-image.sh                   # re-reads the newest out/*.img; exit 0 iff FAIL=0
tests/run-tests.sh                        # the missing/substituted-input tests; needs no root
tests/write-image-test.sh                 # the writer's refusals + a loop-device write; needs sudo -n
scripts/make-image.sh --check-inputs      # print the input table and stop (what CI's e2e will do)
scripts/make-image.sh --rootfs <rootfs-arch-….tar.zst>   # the release path: a provisioned root filesystem in p4
tests/qemu-boot.py out/<img> --kernel-pkg <pkg> [--login root:<default password>]   # boot it in QEMU's virt machine
scripts/make-image.sh --testbed-base DIR  # TESTBED-… .img from a local rootfs tree — never a release
scripts/write-image.sh --target /dev/sdb --image out/<img> --show      # print what the target is, write nothing
scripts/write-image.sh --target /dev/sdb --image out/<img> --dry-run   # print the plan, write nothing
scripts/write-image.sh --target /dev/sdb --image out/<img> --expect-serial <its serial> --yes   # clear, write, re-read all of it
scripts/mk-card.sh --target /dev/sdb --image <known-good img> --expect-serial <its serial> --yes  # the recovery direction
```

Options mirror each other (`--kernel-pkg`, `--overlay-repo`, `--bootloader` /
`--no-bootloader`,
`--dtb-variant board|bt`, `--scratch`). Heavy scratch goes to `$HOME/projects/.scratch/r4a`, never
`/tmp`; a failed build keeps its work directory and prints where.

## Reproducible: the same inputs give the same image

```
scripts/make-image-in-container.sh [make-image.sh options]   # the build in the pinned container
```

Since 2026-11-28 `make-image.sh` fills p3 and p4 as staging directories and builds each with
`mke2fs -d` (in userspace: no loop device, no mount), with the filesystem UUIDs and hash seeds
pinned in `parts/layout.sh`, p2 with `mkfs.fat --invariant`, and every timestamp from
`SOURCE_DATE_EPOCH` - unless set, the time of the last commit that changed `scripts/ parts/
firmware/ vendor/`. `make-image-in-container.sh` runs it in the image and on the day of the Arch
Linux Archive that `parts/build-env` pins (the same pins as the kernel's), so `mke2fs`, `mkfs.fat`,
`mkimage`, `dtc` and the defaults they read do not depend on the machine. Measured: two host
builds, two container builds, and a host build against a container build from the same inputs,
each pair identical; that image passed `verify-image.sh` (45/0) and the QEMU boot. And across
machines: the pipeline on GitHub's runner and a build on the build host, from the same commits at
the same time, gave the same kernel package (`eb1a6847…`), the same root filesystem tar
(`5e51a539…`) and the same image (`334e28a9…`, `--no-bootloader`).

One thing in the image is made different on purpose: `/var/log/journal` ships without its two
ACLs. `mke2fs` stores an entry's extended attributes in the order the staging filesystem lists
them, so an entry with two is not reproducible; systemd-tmpfiles sets both at every boot, and the
QEMU test's `journal-acls-at-boot` row checks they are back. Any other entry with more than one
attribute stops the build.

## The image

Partition table from `parts/layout.sh` (DS3 §1, the stock ClockworkPi geometry the vendor u-boot is
built around), disk id `0x52303141`, sector 1 empty so bytes 0–8191 stay the loader's:

| slot | start | sectors | type | notes |
|---|---|---|---|---|
| 2 | 69632 | 249856 | `0c` | FAT, label `UCONSOLE`, empty — the marker channel |
| 3 | 319488 | 1001472 | `83`, bootable | `boot.scr`, `vmlinuz-<ver>`, `uconsole-r01.dtb` |
| 4 | 1320960 | 7065600 | `83` | the kernel package's `/usr/lib/modules/<ver>` tree, the overlay, the units |

Boot-script rules (DS3 §3, all asserted by `verify-image.sh`):

- **Device tree:** the board variant `sun20i-d1-clockworkpi-uconsole.dtb` from the kernel package by
  default; `--dtb-variant bt` selects the `-bt` tree (the BT-equipped board revision) and is
  therefore a *build-time* choice recorded in the manifest, never a runtime guess.
- **Cmdline:** the single line in `parts/cmdline`, patched into the dtb's `/chosen/bootargs` (the
  kernel package ships no cmdline of its own). `boot.scr` loads kernel + dtb to the contract's
  addresses and passes the dtb; it embeds no second copy of the cmdline, so there is one spelling.
- **No `extlinux.conf`, no `uEnv.txt`, no `grub.cfg`, no `.dtb` soup on p3:** `parts/layout.sh`'s
  `layout_p3_unexpected()` is the rule, and `tests/p3-stray-test.sh` proves it names a stray.

First-boot state (DS3 §4, D20): `uconsole-grow-rootfs.service` enabled in `sysinit.target.wants`
(it must run before the switch-root), `uconsole-firstboot.service` in `multi-user.target.wants`,
`ssh-host-keys.service` in both `multi-user.target.wants` and `sshd.service.requires`; the twelve
4G/GNSS/battery/selftest units
are installed and **off** (no enablement symlink anywhere — `units-quiescent` row). There is no
clatd any more: the modem's RNDIS firmware NATs IPv4 itself, so the image ships no CLAT. Credentials:
no host keys, no `authorized_keys`, no `/root/.ssh`, no shell history, no `*.psk`, no populated
`machine-id`, and root's `shadow` field must stay locked — all checked as rows.

## The first image from a provisioned root filesystem (2026-11-28)

```
scripts/make-image.sh --rootfs ../uconsole-r01-rootfs-arch/out/rootfs-arch-20261128.tar.zst
scripts/verify-image.sh
tests/qemu-boot.py out/uconsole-r01-arch-7.3.5-r01.4.img --kernel-pkg <the pinned package> --login root:<default>
```

`uconsole-r01-arch-7.3.5-r01.4.img`, sha256 `ae467d97…ec17`: `verify-image.sh` 45 PASS, 0 FAIL.
In QEMU's `virt` machine, with the image's own kernel: a login prompt 27 s after power-on, the
first login as root made to set a new password, `systemctl is-system-running` = `running` with no
failed unit, four SSH host keys and a machine-id made on that boot, `uconsole-4g.target` disabled.
`CHANGELOG.md` has what changed to get there.

**It has not run on a board.** QEMU has no panel, no Wi-Fi chip, no modem and no USB gadget; the
sections below about what a run proves still apply to this image.

## Testbed mode (`--testbed-base`): proving the chain before E3 exists

> Sections from here to "Writing a card" describe the testbed images of 2026-11-22/24, which
> laid the kernel and the overlay over a tree captured off a lab card. They are kept as the
> record of that work. Two things in them are no longer true of an image built today: kmscon is
> not part of the image (the panel console is the kernel's), and the base is a provisioned
> tarball, not a capture.

E3's base rootfs tarball has no published source yet, so the release build's `p4` holds the kernel
package and the overlay and nothing that can boot to a shell. `--testbed-base <dir>` is the way to
try the chain on hardware anyway: it lays a **rootfs tree** into `p4` *before* the kernel package and
the overlay, so both land on top of it exactly as they will on E3's tarball.

**A testbed image is never a release and must never be published, redistributed or shipped.** The
base rootfs in it is a capture taken off a card in the lab, not something built from a published
source; it is not ours to redistribute, and it carries that card's own state — its root and `cpi`
password hashes, its `/root/.ssh`, its two `iwd` profiles. The mode says so in four places, so the
statement travels with the bytes and does not depend on anyone remembering the command line:

1. a banner on stdout before anything is built, naming the tree it is about to lay in;
2. the artefact's name: `out/TESTBED-uconsole-r01-arch-<ver>.img`, never `uconsole-r01-arch-…`;
3. `/TESTBED-IMAGE` inside the image — reason, build time (UTC), base tree, kernel version;
4. `scripts/verify-image.sh` reads the marker back and prints it (`testbed-marker`), and refuses a
   name/marker mismatch in either direction.

It also refuses to start on a tree that is not an Arch rootfs (exit 3, before a byte is written):
`ID=arch` in `etc/os-release`, no `etc/apt`/`etc/init.d`/`etc/NetworkManager`/`etc/ModemManager`,
and an executable `usr/bin/pacman`. A vendor image's rootfs is Ubuntu, and laying one in would produce
an image that is not this project's work at all. `tests/run-tests.sh` holds that refusal as a case.

Built twice, on the build host, from the captured card rootfs in the lab tree — the artefact is
git-ignored (`*.img`) and its sha256 is recorded here so a later build can be told apart from an
earlier one. The first build is kept in `out/prev-20261122-2328/`; the current one:

| field | value |
|---|---|
| artefact | `out/TESTBED-uconsole-r01-arch-7.3.5-r01.1.img` |
| size | 4294967296 B logical (4096 MiB sparse, 2.2 GiB on disk) |
| sha256 | `34a28a3570899d8c2742922cf4c89056e108514a8af4b889f17dfa447c1c3673` |
| base tree | `uconsole-r01-arch/export/` (the captured card rootfs, ~2.0 GiB, 54146 entries, 207
  pacman packages — kmscon and the CommitMono font were added to it, below) |
| marker | `/TESTBED-IMAGE`, built `2026-11-23T08:33:52Z` |
| verifier | 33 rows PASS, 2 FAIL, **0 SKIP** — the SKIPs the release path cannot answer (`etc-shadow`,
  `base-rootfs`) are judged here |
| superseded | `0d410c5f0f34bb955fb2ad9fdd46d767ff008570b76500547c0ebf2f760c9e2f` (26 PASS / 2 FAIL: the
  p4 that image carried had no `usr/bin/kmscon` and no Powerline font, the defect the console step below fixed) |

The two FAILs are the point, not a defect to hide: `etc-shadow` finds root's field is a 73-char
password hash rather than the `!`/`*` DS3 §7 requires, and `secrets` names `/root/.ssh`, the two
`iwd` profiles and the `cpi` user. A design with those in it cannot be released, which is exactly why
this mode's output never leaves the lab. Nothing here has been flashed or booted: a testbed image
proves the chain up to the flash, and the board is the only place the rest gets proved.

### The base tree's console packages (one-time, 2026-11-23)

`--testbed-base` lays in whatever the capture holds, and the capture predates the console the card
runs today: no `usr/bin/kmscon`, no kmscon unit, and an `etc/vconsole.conf` naming `ter-u20b`. This
repo is not allowed to fix that (a build must not know what a package split is, parts/inputs.sh), so
the tree was brought forward once, in the tree itself, with `pacman` from the mirror its own
`etc/pacman.d/mirrorlist` names. No `-Sy`: the packages resolve from the tree's sync databases, so
nothing already installed gets upgraded.

```sh
EXP=~/projects/uconsole-r01-arch/export      # export/ is git-ignored: the change is in the tree, not in git
cp /etc/resolv.conf "$EXP/etc/resolv.conf"    # the tree's is the stub-resolv.conf symlink, dangling here
mkdir -p ~/projects/.scratch/pacman-pkg
sudo mount --bind ~/projects/.scratch/pacman-pkg "$EXP/var/cache/pacman/pkg"   # must be a mount point
for d in proc sys dev; do sudo mount --bind /$d "$EXP/$d"; done
sed 's/^CheckSpace/#CheckSpace/' "$EXP/etc/pacman.conf" > "$EXP/tmp/pacman-nospace.conf"
sudo chroot "$EXP" /bin/bash -c \
  'pacman --config /tmp/pacman-nospace.conf -S --noconfirm --needed kmscon otf-commit-mono-nerd'
```

`CheckSpace` is off for that one run because the check looks for a mount point named `/` in
`/proc/self/mounts`, and inside a chroot `/proc` is the host's — where `/` is not a mount point of
the tree. The cachedir bind-mount is what lets the download check pass, and it also keeps the 5.89
MiB of packages in `~/.scratch/pacman-pkg/` for a re-run.

The transaction installed eight packages (199 -> 207) from `$HOME/projects/.scratch/pacman-pkg/`:
kmscon 10.1.0-1, kmscon-terminfo 10.1.0-1, libdrm 2.4.134-1, libpciaccess 0.19-1, libtsm 4.8.0-1,
libxkbcommon 1.13.2-1, xkeyboard-config 2.49-1, otf-commit-mono-nerd 3.5.1-2. The package archives
that pin them (`sha256` of the two named on the command line, from the same mirror the arch repo's
`scripts/provision.sh` installs them by name):
`kmscon-10.1.0-1-riscv64.pkg.tar.zst`
`986574ee4c39052b4aa1d610f16b929b4322d95aafda4cec4a6f568269e9c98d` and
`otf-commit-mono-nerd-3.5.1-2-any.pkg.tar.zst`
`62d6fa2a3d3caf7319eadff3d81dbaf8947b0c0319a3a26888313e15a196e1b6`. After the run
`ldd /usr/bin/kmscon` inside the tree reported no unresolved library, and `usr/bin/kmscon` is
`ELF 64-bit LSB pie executable, UCB RISC-V … dynamically linked`.

Undo: `pacman -R kmscon otf-commit-mono-nerd` inside the same chroot, then restore
`etc/resolv.conf` as the `../run/systemd/resolve/stub-resolv.conf` symlink and unmount. What the run
leaves behind besides the packages: `var/lib/pacman/local` and `var/log/pacman.log` entries.

## Writing a card, and recovering one (R4c)

`scripts/write-image.sh` is the only writer. It decides three things before `dd`, and every refusal
prints the value it judged:

- **the image is the one a `SHA256SUMS` beside it names**, and the digest matches — the file
  *name* is not a rule, which is how a release image and a `TESTBED-…` image go through one tool;
- **the target is a whole disk**, not a partition, not mounted, not swap, not the disk this host
  is running from (no override), at least as large as the image, and removable per
  `/sys/block/<dev>/removable`;
- **`--yes` was given** — `--dry-run` prints every command it would run and runs none.

After writing it drops the host's cached copy of the target (`blockdev --flushbufs`), then re-reads the target's first MiB and, since 2026-11-24, the whole image (the device, not the page cache; `O_DIRECT` reads were used until 2026-11-28 and fail with the `dd` of Ubuntu 26.04)
and its partition table with `sfdisk -d`, printing both sides of each comparison. Real output of the
dry run against the testbed image, target a 5120 MiB loop device:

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

`tests/write-image-test.sh` is **11/11** on the build host, no hardware, in 3 s: `digest-corrupt`,
`not-a-block-device`, `mounted-device`, `no-confirm`, `partition-refused` (`/dev/nvme2n1p2`),
`host-disk-refused` (`/dev/nvme2n1`, the disk this host boots from), `testbed-dry-run` (5 GiB target
backing file still `0 KiB` used), `writes-and-verifies` (an 8 MiB loop device written and read back,
first MiB compared by the test itself, not by the tool), `mk-card-refuses-testbed`, `mk-card-dry-run`,
`mk-card-records-card` (an 8 MiB write whose `card-<UTC>.txt` record names the image, its digest and
the device).

`scripts/mk-card.sh` is the recovery direction: it refuses a `TESTBED-…` image (lab credentials,
never proven to boot), delegates the write to `write-image.sh` so there is one set of refusals,
records the card in `out/card-<UTC>.txt` (`--record-dir` to put it elsewhere), and prints the recovery
checklist with the lab file behind each step. The procedure itself is
`docs/write-and-recover.md`.

What this section does **not** claim:

- **No real card was written, and no board booted.** Every write above went to a loop device.
- **macOS is not documented.** No macOS host here, no macOS line in the lab tree, and the tool's
  checks read `/sys` and `/proc`; `docs/write-and-recover.md` §4 says so instead of inventing a `dd`
  recipe nobody has run.
- **No boot-order claim.** "SD before eMMC" is not in the lab tree (0 grep hits); what *is* there is
  that the BootROM boots from the card (`uconsole-r01-arch/docs/design-image.md:85-86`) and that the
  root filesystem is `/dev/mmcblk0p4` on it (`uconsole-r01-arch/docs/00-status.md:12`).
- **No stall watchdog.** The lab's `14cd:1212` reader stalls for minutes mid-transfer; the lab's
  `uconsole-r01-arch/scripts/flash.sh:5-14` watches and retries, and is the right script for it.

## What this run proves — and what it does not

`scripts/verify-image.sh` on `out/uconsole-r01-arch-7.3.5-r01.1.img`
(4294967296 B logical, 159 MiB on disk, sha256
`a57beea8496ea1c38020ed5ef4c80fb29779551f3b31adf7daf0d0f4b585a4d1`), **rows: PASS=22 FAIL=0
SKIP=2, VERDICT: PASS**. The load-bearing rows, quoted:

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

`tests/run-tests.sh`: **8/8** — `inputs-resolve`, `kernel-package-missing`,
`kernel-package-substituted`, `overlay-missing`, `bootloader-missing`, `bootloader-substituted`
(each exit 3, no image written), `nothing-written`, `p3-stray-rule`.

What that does **not** prove, and what nobody should read into it:

- **Never flashed, never booted.** `boot.scr`'s own syntax, its payload checks, the vendor u-boot's
  distro-boot path, grow-rootfs on first boot and the panel are unproven here.
- **CI builds and boots the card image.** Since 2026-11-28 the repository is on
  GitHub (private): `lint` and `tests` (units, the p3 rule, the card writer on loop devices) run
  green on every push, and `pipeline.yml`, started by hand, builds the whole chain from the
  repositories' `main` - the kernel package, the Arch root filesystem, the image - then runs
  `verify-image.sh` and boots the image in QEMU, reading the other repositories with read-only
  deploy keys. Its first green run, 2026-11-28, took 44 minutes: verify 44 PASS, 0 FAIL; in QEMU a
  login prompt at 44 s, a new password demanded, `running` with no failed unit. Since the boot
  region is in this repository it builds the card image itself; it keeps the run's records, not
  the 4 GiB file. A card built here from CI's kernel package, with the boot region, passed the
  lab's acceptance on the board on 2026-11-28. The
  placeholder jobs in `ci.yml` (`e2e`, `assert-layout`, `qemu-boot`, `write-verify`) stay
  `if: ${{ false }}`.
- **No base rootfs**, therefore no userspace: two rows SKIP rather than guess, and the image cannot
  reach a login prompt yet.
- `/usr/bin/uconsole-selftest` ships from the overlay but is not built by its repo yet, so the unit
  is installed-and-off and DS3 §5's hooks are untested.
- **The known-good dtb fallback has nothing to fall back to:** `parts/boot.cmd` loads
  `uconsole-r01-good.dtb` when p3 carries no `r01-ML-OK.txt` marker, and this image ships neither.
  A real boot therefore depends on the marker path, which is a boot-time fact this repo cannot
  assert — it is listed here so the first flash does not discover it.

## What this repo owns (§2.4)

| path | what it is |
|---|---|
| `parts/layout.sh` | the partition table, the boot-region offset and the p3 name rule — the single place the sizes live; `verify-image.sh` and `tests/` read it, not a copy |
| `parts/inputs.sh` | the three inputs and their sha256 pins; `--check-inputs` prints it |
| `parts/boot.cmd`, `parts/boot.scr.in`, `parts/cmdline` | the u-boot script, its `mkimage` template, the one cmdline |
| `parts/units.sh` | which units the image enables, and which must stay off (D20) |
| `scripts/make-image.sh` | `make image`: verify inputs → boot.scr → dtb → table → region → filesystems → p3/p4 → manifest |
| `scripts/verify-image.sh` | the verifier: rows over the built file, `out/verify-*.txt` |
| `scripts/write-image.sh` | the writer: digest, whole-disk, unmounted, non-system, removable — then dd, then re-read the first MiB and the table |
| `scripts/mk-card.sh` | the recovery writer: refuses a TESTBED image, records the card, prints the recovery checklist |
| `tests/run-tests.sh`, `tests/p3-stray-test.sh`, `tests/write-image-test.sh` | the failure-side tests |
| `docs/write-and-recover.md` | writing on Linux, verifying, boot order (what is and is not established), boot failure steps — R4c |
| `docs/flash.md`, `docs/recovery.md`, `docs/boot-chain.md` | not written: R4c put the flash/recovery procedure in `docs/write-and-recover.md`; the four boot-chain invariants are still unclaimed |
| `--distro` switch | stub only (X2): shaped for, not built |

## What this repo must never contain (§2.4, enforced by `lint`)

- Patch text, kernel config symbols, userspace package choices, firmware blobs.
- **A raw card dump** (`backup.bin*`: the stock image's first 32 MiB as copied off a card):
  `.gitignore` covers it and `lint` fails on it. The boot region itself is committed as a reviewed
  extract, `vendor/boot-region.bin.xz` (D22, `NOTICE.md`).
- Anything on the cross-cutting forbidden list (§2.6), identical in all five repos — which is what
  makes `backup.bin*`, `extlinux.conf` and `grub.cfg` a lint failure here rather than a review
  comment.

## Version (§3.4)

`v7.3.5-r01.2` normally; `v7.3.5-r01.2.img.2` when only the rootfs/image side changed. It reuses the
kernel string on purpose: the release is named after the one number a user can compare with upstream.

## CI: what it proves today

`ci.yml` runs `lint` (any tracked path matching §2.6, which includes raw card dumps and
`extlinux.conf`) and `tests` on every push; `pipeline.yml`, started by hand, builds the kernel, the
root filesystem and the card image, verifies the image and boots it in QEMU (see "What this run
proves"). The placeholder jobs in `ci.yml` stay disabled.

## Licence

`LICENSE`: MIT, for this repository's own files (publish plan D23). The one piece of third-party
material committed here, the vendor boot region, and the terms each part of an image carries:
`NOTICE.md`. No licence over the boot region is claimed.
