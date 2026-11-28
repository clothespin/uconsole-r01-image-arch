# Writing a card, verifying it, and getting a board back

The contract this file serves is the lab's `uconsole-r01-arch/docs/design-image.md` (write/verify and
recovery sections); the image it writes is built by `scripts/make-image.sh` and judged by
`scripts/verify-image.sh`. This file is the operator's side: two scripts, one digest rule, and the
recovery steps — each line either executed here (with the output quoted) or cited from the lab tree
by path, because a claim without output is the failure mode this whole project was built around.

**Nothing here has been written to a real card.** Every write quoted below went to a loop device over
a file, and no board was touched: this repo has no board access. Where a step was not executed here,
the line says which file in `uconsole-r01-arch/` it comes from.

## 1. The rule the scripts enforce

The image is trusted because a `SHA256SUMS` **next to it** names its digest and the digest matches —
not because of its name. `out/SHA256SUMS` lists
`0d410c5f0f34bb955fb2ad9fdd46d767ff008570b76500547c0ebf2f760c9e2f` for
`TESTBED-uconsole-r01-arch-7.3.5-r01.1.img`; a release image gets its own line the same way. A name
that `SHA256SUMS` does not list is refused by the digest check, so a release and a testbed image go
through the same tool, and a renamed file cannot slip past it.

## 2. Before you write

1. Know which card you are about to destroy. `lsblk -o NAME,SIZE,MODEL` (or `blockdev --report`) and
   match the size/model against the card in your hand. The tool refuses a fixed disk, but it cannot
   tell two identical cards apart.
2. The target must be at least as large as the image. `scripts/make-image.sh` writes a 4096 MiB
   image (`out/*.build-manifest.txt`, `image bytes`); any card of 4 GB or more is big enough.
3. A reader, not a partition. The device is `/dev/sdb`, never `/dev/sdb1`.
4. The image and its `SHA256SUMS` in the same directory (`out/`).
5. On the build host, `sudo -n` must work — the tool re-reads the target with `blockdev`/`dd`, which
   needs root.

## 3. Writing on Linux

```
scripts/write-image.sh --target /dev/sdb --image out/TESTBED-uconsole-r01-arch-7.3.5-r01.1.img --dry-run
scripts/write-image.sh --target /dev/sdb --image out/TESTBED-uconsole-r01-arch-7.3.5-r01.1.img --expect-serial <its serial> --yes
```

`--dry-run` prints every command and runs none of them; `--yes` is what authorises the write. Real
output on the build host, dry run against the testbed image with a 5120 MiB loop device as the target:

```
!! TESTBED IMAGE — TESTBED-uconsole-r01-arch-7.3.5-r01.1.img carries lab credentials (captured root password hash,
!! /root/.ssh, two iwd profiles). It must never be published, shared, or handed to anyone, and this
!! card must not leave the lab. Lab operation only.
write-image: hashing out/TESTBED-uconsole-r01-arch-7.3.5-r01.1.img (4096 MiB) — read-only, and the check that decides
write-image: digest  0d410c5f0f34bb955fb2ad9fdd46d767ff008570b76500547c0ebf2f760c9e2f  matches out/SHA256SUMS
write-image: target /dev/loop1  whole disk loop1, removable=1, model=a loop device (a file, not a disk), 5120 MiB
write-image: will write TESTBED-uconsole-r01-arch-7.3.5-r01.1.img -> /dev/loop1, destroying whatever is on /dev/loop1
+ sudo -n dd if=out/TESTBED-uconsole-r01-arch-7.3.5-r01.1.img of=/dev/loop1 bs=4M conv=fsync status=progress
+ sudo -n blockdev --flushbufs /dev/loop1
+ sudo -n dd if=/dev/loop1 of=$HOME/projects/.scratch/write-image-20261122-235635-I6pD/target-head bs=1M count=1 iflag=direct status=none
+ head -c 1048576 out/TESTBED-uconsole-r01-arch-7.3.5-r01.1.img > $HOME/projects/.scratch/write-image-20261122-235635-I6pD/image-head
+ sudo -n sfdisk -d /dev/loop1 > $HOME/projects/.scratch/write-image-20261122-235635-I6pD/target.table
+ sfdisk -d out/TESTBED-uconsole-r01-arch-7.3.5-r01.1.img > $HOME/projects/.scratch/write-image-20261122-235635-I6pD/image.table
write-image: dry run — nothing written, nothing read back; /dev/loop1 untouched
```

(The 5 GiB target's backing file reported `0` KiB used afterwards — the measurable statement that a
dry run writes nothing: `du -k five.img`.)

And the write path, on an 8 MiB loop device, with a fabricated 8 MiB image (this is
`tests/write-image-test.sh`'s `writes-and-verifies` case, trimmed):

```
+ sudo -n dd if=.../known-good.img of=/dev/loop1 bs=4M conv=fsync status=progress
2+0 records in
2+0 records out
+ sudo -n blockdev --flushbufs /dev/loop1
...
write-image: compared the first 1048576 B of the target with the image (dd iflag=direct, so these bytes came from the device)
  image  first 1048576 B  520cdb5de2a0c42a21aee93a4e4e078015ec980aca073baaa7b2fc8c17eadc53
  target first 1048576 B  520cdb5de2a0c42a21aee93a4e4e078015ec980aca073baaa7b2fc8c17eadc53
  -> equal
write-image: compared the partition table (sfdisk -d, device names stripped to slot numbers)
  target  image
  label: dos                                                 label: dos
  label-id: 0x52303141                                       label-id: 0x52303141
  ...
  slot1 : start= 2048, size= 4096, type=83                   slot1 : start= 2048, size= 4096, type=83
  -> identical
write-image: WROTE and VERIFIED /dev/loop1 <- known-good.img (8 MiB)
```

Both comparisons are what the tool prints: `sfdisk -d` is normalised to slot numbers (so the target's
`/dev/sdb2` and the image's `...img2` compare equal) and the first MiB is read with `iflag=direct`,
so it is the device answering, not the page cache. Exit codes: `0` wrote and verified, `3` refused
before anything was written, `2` the tool could not run, `1` written but the read-back did not match.

### What the refusals mean

Each one is proven by `tests/write-image-test.sh` (11/11 on the build host, no hardware); the quoted
text is that run's output.

| refusal | trigger, and what to do |
|---|---|
| `sums-mismatch` | the file's digest is not what `SHA256SUMS` says — rebuild or re-download; never `--yes` past this. |
| `sums-missing`, `sums-no-entry` | no `SHA256SUMS` beside the image, or no line for this file name. |
| `image-missing` | no such file. |
| `target-not-block` | a regular or character file (`/dev/null` is refused too). |
| `target-partition` | `/dev/sdb1`-shaped: write the whole disk (`/dev/sdb`). |
| `target-mounted` | the disk or one of its partitions is mounted (or is swap): unmount or `swapoff` first. |
| `target-system-disk` | it is the disk this host boots from. **No override** — use another machine or another reader. |
| `target-too-small` | the card cannot hold the image; the write would silently truncate. |
| `target-not-removable` | `/sys/block/<dev>/removable` says not removable; only removable media is written, no exceptions. |
| `no-confirm` | `--yes` was not given. |

Refusal text, quoted (host disk — this host's root disk, `/dev/nvme2n1`):

```
write-image: REFUSED target-system-disk: /dev/nvme2n1 is the disk this host is running from (it carries / /boot /usr /var); there is no override for this one
```

### One reader caveat, from the lab

The lab's card/reader pair (`14cd:1212` Super Top, 128 GB card) accepts the first few megabytes and
then stops making progress for minutes, with no I/O error and no USB reset — so the lab's writer
watches `/sys/block/<dev>/stat` and kills/retries a stalled transfer
(`uconsole-r01-arch/scripts/flash.sh:5-9`, `STALL_AFTER` at `:14`). `scripts/write-image.sh` has no
watchdog: on that specific reader, use the lab script (`uconsole-r01-arch/scripts/flash.sh /dev/sdb
<image>`), whose read-back hash is at `:79` and `:98`. On any other reader `write-image.sh` is the
one to use, because it is the one that refuses the cases above.

## 4. macOS — not documented, because it was not executed

This is a deliberate non-claim rather than an omission. There is no macOS host in this lab, the lab
tree contains no macOS procedure (`grep -rniE 'diskutil|hdiutil|/dev/rdisk|macOS'` over
`uconsole-r01-arch` returns nothing), and `scripts/write-image.sh` is Linux-specific by construction:
it decides "removable", "mounted" and "this host's disk" from `/sys/block`, `/proc/self/mountinfo`,
`/proc/swaps` and `findmnt`, none of which exist on macOS. A macOS `dd` recipe would therefore be
instructions nobody here has run, with every safety check above absent — exactly the kind of
instruction this project has paid for before.

What a macOS user should do instead: write the card from a Linux host (the build host is one), or
from the board itself if it still boots. If a macOS write is ever needed, it belongs in this file
with the output of an actual run, and the script should gain a macOS target-qualification path (its
own `diskutil`-based checks) rather than being pointed at `/dev/rdisk` by hand.

## 5. Verifying what you wrote

Three levels, strongest last:

1. **The writer's own read-back** — first MiB + partition table, against the image (§3). Catches a
   truncated or misdirected write, which is the realistic failure.
2. **`scripts/verify-image.sh`** re-reads the built file: 22 PASS / 0 FAIL / 2 SKIP on the release
   image, 26 PASS / 2 FAIL on the testbed image (the two FAILs are the capture's own credentials,
   which is the testbed mode working). It proves the *image file* holds the partitions, the kernel
   package (282/282 files), the overlay (94/94 by sha256), the boot region and `boot.scr`'s
   type/arch — re-run it after a rebuild, not after a write.
3. **A boot.** Nothing in this repo can do that. `boot.scr`'s payload checks, the vendor u-boot's
   distro-boot path, `grow-rootfs` on first boot and the panel are all unproven here (README, "What
   this run proves"). A card that verifies at level 1 and 2 is a card worth trying, not a working
   board.

## 6. Boot order: what the lab docs actually say

The claim to check was "the uConsole boots from SD before eMMC". **It is not in the lab tree, so this
file does not assert it.** What a search of `uconsole-r01-arch` (as of 2026-11-23, `*.md`, excluding
`build/`) finds:

- `grep -rniE 'boot order|boot-order|boot priority|boot sequence|boot device|SD card first'` → **0**
  hits.
- `grep -rni emmc` → 12 hits, all of them the same two sentences: the device description
  "1 GiB DDR3, 8 GiB eMMC (+ microSD slot)" (`uconsole-r01-arch/rootfs/root/README-UCONSOLE-R01.md:11`
  and its copies) and "eMMC install" inside a list of things that were never done
  (`uconsole-r01-arch/docs/archive/README-device.md:206`).

What *is* established, and is enough to write a card against:

- The BootROM boots **from the card**: "The D1 boot ROM loads only boot0 from the card, which chains
  OpenSBI and the vendor u-boot from bytes 8192–32 MiB"
  (`uconsole-r01-arch/docs/design-image.md:85-86`); u-boot then distro-boots over mmc
  (`:88-92`).
- The running system's root filesystem is on the **card's** fourth partition, and `parts/cmdline` in
  this repo names it `root=PARTUUID=52303141-04` (the pinned MBR disk id, `parts/layout.sh`) — the
  image is built to boot from that partition.  Not from a device name: the kernel calls the card
  `mmcblk0` or `mmcblk1` depending on which MMC controller probes first (`mmcblk1p4` on 2026-11-20,
  `mmcblk0p4` on 2026-11-24), so `root=/dev/mmcblk0p4` boots only when it wins that race.
- eMMC has never been installed to in this project — it appears only as an untested line item
  (`uconsole-r01-arch/docs/archive/README-device.md:206`, `:147`).

So: the card is what boots, and this image is built for the card. Whether the BootROM would prefer SD
over a populated eMMC (or how a boot-select pin would change that) is a hardware question nobody here
has measured; do not repeat a boot-order claim in this repo's docs until someone does.

## 7. When the board does not boot

In order — cheapest and least invasive first. None of these was executed in this repo's task; each
cites the lab file it comes from.

1. **Unreachable is not dead.** A stale address looks exactly like a dead board: 100 % packet loss, no
   ARP entry, and a USB console that no longer logs you in
   (`uconsole-r01-arch/docs/07-traps.md:1948`, trap #38). Resolve the name first
   (`getent hosts uconsole-r01.lan`), then try the static alias.
2. **Did it actually reboot?** Compare `/proc/sys/kernel/random/boot_id` before and after; a closed
   SSH port for minutes is not a wedged board (`uconsole-r01-arch/docs/07-traps.md:62-66`).
3. **Watch the console.** The USB gadget brings the SoC's `/dev/ttyGS0` out as a host ACM device
   (`1d6b:0104`, product "uConsole R-01", `uconsole-r01-arch/docs/09-mainline-bringup.md:113-115`):
   `screen /dev/ttyACM0 115200` (`uconsole-r01-arch/docs/06-access.md:7`). The node **renumbers**
   after a re-enumeration (`/dev/ttyACM1`), so resolve it — `ls /dev/ttyACM* | head -1` — rather than
   hard-coding `ttyACM0` (`uconsole-r01-arch/docs/06-access.md:106-112`). Silence here with the
   gadget *enumerated* means the kernel tried and stopped; silence with no gadget at all means the
   BootROM never got to a kernel.
4. **Log in.** Root, with the device root password — not recorded in any repo; the lab takes it from
   `R01_PASS`. An interactive login over `/dev/ttyACM0` reaching `[root@archlinux ~]#` is the
   observed-good state (`uconsole-r01-arch/docs/07-traps.md:1650`).
5. **Reboot a wedged-but-powered board** with `/root/r01-hardreboot.sh` on the board: it raises the
   sysrq mask to 176 and does `s`, `u`, `b` in that order — never `b` first, which is a power cut
   with extra steps (`uconsole-r01-arch/diag/r01-hardreboot.sh`; listed as the first recovery path in
   `uconsole-r01-arch/docs/00-status.md:16`).
6. **Re-flash the card** — that is `scripts/mk-card.sh` (§8). This is the step that needs a reader and
   a known-good image, so it is last, not first.
7. **Last resort, and not ours:** with the card removed the D1 enumerates on USB as `1f3a:efe8`
   (Allwinner FEL), so a BootROM DRAM load is possible without a card
   (`uconsole-r01-arch/docs/09-mainline-bringup.md:187`). Nobody in this repo has run it; it is
   recorded so the option exists.

If the card itself is suspect: a card that has been power-yanked is a real failure mode in this
project's history (`uconsole-r01-arch/diag/r01-hardreboot.sh:4-6`, "risking the SD card, which has
corrupted before"), and the fix is a rewrite, not a repair.

## 8. The recovery card

```
scripts/mk-card.sh --target /dev/sdb --image <the image that last worked> --expect-serial <its serial> --yes
```

`mk-card.sh` is a wrapper, not a second writer: every refusal in §3 applies unchanged. It adds the
two things "known-good" means:

- it **refuses a `TESTBED-…` image** — that image carries lab credentials (captured root password
  hash, `/root/.ssh`, two iwd profiles) and has never been proven to boot, so it cannot be the card
  you recover with. Writing one deliberately is `write-image.sh`, which prints the credential warning
  instead of pretending;
- on a successful write it records the card in `out/card-<UTC>.txt` (device, image name, digest, host,
  time; `--record-dir` puts it elsewhere) and prints the checklist of §7 with its citations. The
  record-writing path is the one part of `mk-card.sh` with state beyond the write, so
  `tests/write-image-test.sh`'s `mk-card-records-card` case checks it on a loop device.

Then put the card in, power on, and go to §7 step 3: the console is where a boot either happens or
stops.

## 9. What is still unproven

- **Nothing has been written to a real card or booted** — every write above went to a loop device.
- **macOS is unsupported** (§4) — no host, no lab citation, no procedure.
- **The boot-order claim is not established** (§6); what is established is that the BootROM boots from
  the card.
- **`write-image.sh` has no stall watchdog** — for the lab's `14cd:1212` reader use the lab script
  (§3).
- **`grow-rootfs` on first boot, the panel, and `boot.scr`'s payload checks** are still only provable
  on hardware.

## Since 2026-11-28

- A real write needs `--expect-serial` (since 2026-11-24): the target's own serial, which
  `--show` prints. `mk-card.sh` passes it on; before 2026-11-28 it could not, so every real write
  of a recovery card between those two dates was refused by the writer. The commands above
  include it now.
- The writer clears the target's old partition-table and filesystem signatures before the
  write (`wipefs -a`, on each partition and on the disk). A reused card that held a GPT keeps the
  backup header in its last sector otherwise, far past the 4 GiB the image covers.
- The read-back covers the whole image, not only its first MiB, and no longer uses `O_DIRECT`:
  the host's cached copy of the target is dropped with `blockdev --flushbufs` and the target is
  read plainly. The `dd` of Ubuntu 26.04 (uutils) fails direct reads of a loop device, which made
  a correct write report a failed read-back on GitHub's runner. The transcripts above are from
  before that change and still show `iflag=direct`.

