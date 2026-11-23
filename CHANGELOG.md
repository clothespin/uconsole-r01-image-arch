# Changelog — uconsole-r01-image

Format: one section per git tag, newest first. The tag is the release (`v7.3.5-r01.2`, §3.4); the
section names the kernel package (E2) and rootfs tarball (E3) it was built from, by sha256.

## Unreleased

### R4a — the builder, a built image, and its verifier

Built on the build host from the pinned inputs: kernel package
`86c2283370f0313c740f435a1e695e01b10ea94380b1774cbaf303b56403fc97`, overlay manifest
`66bfdd0fa9ba4d0724f22dcf104808ee958f69fab46d2af9ac612c0c94cf2528`, boot region (raw)
`2eb83d92e9fe14654dca7ae0ac3dd1d90a90c0d391ccf60e5b1ef877a100f44e`.

- **image** `out/uconsole-r01-arch-7.3.5-r01.1.img` — 4294967296 B logical (4096 MiB sparse, 159 MiB
  on disk), sha256 `a57beea8496ea1c38020ed5ef4c80fb29779551f3b31adf7daf0d0f4b585a4d1`. Not committed
  (`.gitignore`: `*.img`, `out/`); it is reproducible from the three pins above.
- `scripts/make-image.sh` — verify inputs → `boot.scr` → dtb + cmdline → MBR → boot region →
  p2/p3/p4 → manifest. Exit 3, before touching the disk, when an input is missing or has the wrong
  bytes. `--check-inputs` prints the input table and stops.
- `scripts/verify-image.sh` — re-reads the built file: 22 rows PASS, 0 FAIL, 2 SKIP (the SKIPs are
  the base-rootfs questions this image has no answer to), `VERDICT: PASS`. Kernel package files
  compared 282/282 byte-identical plus an aggregate hash; overlay 94/94 re-verified by sha256, size
  and mode inside p4; boot region and `eGON.BT0` magic read back off the image; `boot.scr`'s
  type/arch/os from `mkimage -l`; the dtb's `/chosen/bootargs` compared with `parts/cmdline`.
- `parts/layout.sh` gains `layout_p3_unexpected()` — the "p3 carries the boot path and nothing else"
  rule (DS3 §2) in one place, so the verifier and its test cannot drift from each other.
- `tests/run-tests.sh` (8/8): input table resolves; kernel package missing; kernel package
  substituted; overlay missing; bootloader missing; bootloader substituted — each exit 3 with no
  image written; `out/` untouched after the failures; the p3 stray rule.
- `tests/p3-stray-test.sh`: a fabricated p3 with `extlinux.conf` and `vmlinuz-stock-raw` is reported
  as exactly those two strays, and the contract's own set is not.
- README states what is proven and what is not: never flashed, never booted, no CI job run, no base
  rootfs yet (E3's tarball is unpublished, so p4 is kernel package + overlay only), and
  `uconsole-r01-good.dtb`'s fallback path has nothing to fall back to until the marker exists.
- `.github/workflows/ci.yml` untouched: `lint` still the only job with a body, the other four still
  `if: ${{ false }}`. R4a did not enable them.

### R4b — testbed mode: the chain, provable without claiming a release

The release path is unchanged: `p4` still gets the kernel package and the overlay and no base rootfs,
because E3's tarball has no published source. `--testbed-base <dir>` is an opt-in mode that lays a
rootfs *tree* into `p4` before both, so the boot chain can be tried on hardware in the meantime.

- **never a release, said four times** — a banner on stdout, the artefact name `TESTBED-uconsole-r01-arch-<ver>.img`,
  `/TESTBED-IMAGE` written into the image (reason, UTC build time, base tree, kernel version), and
  `verify-image.sh` reading that marker back and failing a name/marker mismatch in either direction.
  The base rootfs is a capture off a lab card — not ours to redistribute, and carrying that card's
  root/cpi password hashes, `/root/.ssh` and two `iwd` profiles — hence: never published, never shipped.
- **refuses a vendor image** — exit 3 with the reason, before a byte is written, unless the tree has
  `ID=arch`, no `etc/apt`/`etc/init.d`/`etc/NetworkManager`/`etc/ModemManager`, and an executable
  `usr/bin/pacman`. Also refuses the combination with `--rootfs`, and refuses a tree that fills more
  than 95% of `p4` (naming the `--size-mb` it needs) instead of failing at the end of the build.
- `scripts/verify-image.sh` gains the rows only a base rootfs can answer: `sbin-init` (resolved
  *inside* the tree, so an absolute link cannot be judged against this host), `etc-shadow`,
  `etc-hostname`, `base-units` (DS3 §4: sshd, iwd, systemd-networkd, systemd-timesyncd), `unit-set`
  (the units `parts/units.sh` names, enabled set == its enabled list) and `testbed-marker`.
  `etc-shadow` and `base-rootfs` are no longer SKIP when p4 holds a tree: they are judged.
- two verifier defects found by the testbed image and fixed: `overlay-installed` and `secrets` read
  p4 as an unprivileged user, so a `0750` `etc/sudoers.d` reported a manifest entry as missing and a
  `0700` `/root` reported a captured root password as absent — both now probe with `$SUDO`; and the
  `secrets` row printed root's password hash verbatim, which is a leak into exactly the commit
  messages the row exists to prevent (it now prints the length and the `$y$` prefix only).
- testbed image (build host, from `uconsole-r01-arch/export/`): `out/TESTBED-uconsole-r01-arch-7.3.5-r01.1.img`,
  4294967296 B (4096 MiB sparse, 2.2 GiB on disk), sha256
  `0d410c5f0f34bb955fb2ad9fdd46d767ff008570b76500547c0ebf2f760c9e2f`, 53518 entries laid into p4.
  Verifier: **26 PASS, 2 FAIL, 0 SKIP** (release path: 22 PASS, 0 FAIL, 2 SKIP, unchanged). The two
  FAILs are the capture's own credentials — `etc-shadow` (root field is a password hash, not `!`/`*`)
  and `secrets` (`/root/.ssh`, 2 `iwd` profiles, `cpi` user) — which is the mode working: an image
  with those in it cannot be a release.
- `tests/run-tests.sh` (9/9): the vendor-image refusal added as a case; still no image written by any
  of the six failing builds.
- Nothing flashed, nothing booted, no board access, no push.
