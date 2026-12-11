#!/usr/bin/env python3
"""Boot a built image in QEMU's `virt` machine and report what the system says about itself.

    tests/qemu-boot.py IMAGE --kernel-pkg PKG [--login USER:PASSWORD --new-password P]
                       [--timeout SECONDS] [--log FILE] [--set NAME=VALUE ...] [--display]
                       [--grow-extra-mb MB]

What this is: the image's own kernel (taken from the pinned package, the same file p3 carries) and
the image's own root filesystem, started on an emulated machine with a virtio disk and a serial
console. It proves that the kernel mounts p4 by its PARTUUID, that systemd reaches a login, and -
with --login - that the first login is made to change the expired default password and what the
system then reports: its state, failed units, host keys, the kernel pacman knows.

What it is not: the board. There is no panel, no AP6256, no modem, no AXP228 here, so nothing
about those is tested, and a unit that needs them may fail here and work there (or the reverse).

The image is opened with -snapshot: nothing this boot does is written to the file. --set adds
NAME=VALUE lines to uconsole.txt on p2 of a sparse copy of the image (mtools; the original is not
touched), as a user would with the card in a reader - `--set console=kmscon` boots the kmscon
option. --display gives the machine a virtio-gpu, the display kmscon needs; without one there is
only the serial console. With --grow-extra-mb the disk is a sparse copy of the image plus that
many MiB of empty space - a card larger than the image, which is what a card in a reader is - and
three more rows check that uconsole-grow-rootfs grew p4 and its filesystem to fill it and left
/root/.rootfs-grown. With --login, the row `tty1-owner` checks that the screen's login is the
one uconsole.txt asks for: kmsconvt@tty1 for console=kmscon, getty@tty1 otherwise.  kmscon runs
with no display too (measured 2026-12-02: active, a login under it, nothing drawn), so the display
decides only whether kmscon has something to draw on; with both, `kmscon-on-display` checks that
kmscon holds the DRM device.

Exit 0 when every row passes; rows that only inform are marked INFO.
"""
import argparse
import json
import os
import re
import subprocess
import sys
import tempfile
import time

import pexpect



def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("image")
    ap.add_argument("--kernel-pkg", required=True)
    ap.add_argument("--login")
    ap.add_argument("--new-password", default="qemu-boot-Test-1")
    ap.add_argument("--timeout", type=int, default=900)
    ap.add_argument("--log")
    ap.add_argument("--partuuid", default="52303141-04")
    ap.add_argument("--set", action="append", default=[], metavar="NAME=VALUE",
                    help="add a line to uconsole.txt on p2 (of a copy of the image)")
    ap.add_argument("--display", action="store_true", help="add a virtio-gpu display")
    ap.add_argument("--grow-extra-mb", type=int, default=0, metavar="MB",
                    help="boot on a sparse copy of the image plus MB MiB of empty space, and check "
                         "that the root partition and filesystem grew to fill the disk")
    a = ap.parse_args()
    for kv in a.set:
        if not re.fullmatch(r"[A-Za-z0-9_-]+=[^\n]*", kv):
            sys.exit(f"qemu-boot: --set {kv!r} is not NAME=VALUE")
    settings = {kv.split("=", 1)[0].lower(): kv.split("=", 1)[1] for kv in a.set}

    results = []

    def row(kind, label, detail):
        if kind != "INFO":
            results.append(kind == "PASS")
        print(f"{kind:4s}  {label:26s} {detail}", flush=True)

    work = tempfile.mkdtemp(prefix="qemu-boot.", dir=os.environ.get("UC_R01_SCRATCH"))
    kernel = os.path.join(work, "Image")
    names = subprocess.run(["tar", "--zstd", "-tf", a.kernel_pkg], capture_output=True, text=True).stdout.splitlines()
    vm = [n for n in names if re.fullmatch(r"usr/lib/modules/[^/]+/vmlinuz", n)]
    if len(vm) != 1:
        sys.exit(f"qemu-boot: {a.kernel_pkg} does not hold exactly one usr/lib/modules/<release>/vmlinuz")
    with open(kernel, "wb") as f:
        subprocess.run(["tar", "--zstd", "-xOf", a.kernel_pkg, vm[0]], stdout=f, check=True)
    release = vm[0].split("/")[3]

    image = a.image
    copies = []
    if a.set:
        # A sparse copy with the lines appended to p2's uconsole.txt; p2's offset from the image's
        # own partition table.
        image = os.path.join(work, "image.img")
        subprocess.run(["cp", "--sparse=always", a.image, image], check=True)
        copies.append(image)
        table = json.loads(subprocess.run(["sfdisk", "-J", image], capture_output=True, text=True, check=True).stdout)
        p2 = [p for p in table["partitiontable"]["partitions"] if re.search(r"[^0-9]2$", p["node"])]
        if len(p2) != 1:
            sys.exit("qemu-boot: no partition 2 in the image's table")
        fat = f"{image}@@{p2[0]['start'] * 512}"
        env = dict(os.environ, MTOOLS_SKIP_CHECK="1")
        old = subprocess.run(["mtype", "-i", fat, "::/uconsole.txt"], capture_output=True, text=True, env=env).stdout
        txt = os.path.join(work, "uconsole.txt")
        with open(txt, "w") as f:
            f.write(old + ("" if old.endswith("\n") or not old else "\n") + "".join(kv + "\n" for kv in a.set))
        subprocess.run(["mcopy", "-o", "-i", fat, txt, "::/uconsole.txt"], check=True, env=env)
        os.remove(txt)
        row("INFO", "uconsole-txt", "added to p2 of a copy: " + ", ".join(a.set))

    if a.grow_extra_mb:
        if a.grow_extra_mb <= 0:
            sys.exit("qemu-boot: --grow-extra-mb must be positive")
        # The image plus empty space: the guest sees a disk larger than the image, which is what a
        # card in a reader is. -snapshot keeps every write off the file.
        grown = os.path.join(work, "grow.img")
        subprocess.run(["cp", "--sparse=always", image, grown], check=True)
        subprocess.run(["truncate", "-s", f"+{a.grow_extra_mb}M", grown], check=True)
        image = grown
        copies.append(grown)
        row("INFO", "grow-disk", f"the virtio disk is the image plus {a.grow_extra_mb} MiB (sparse); -snapshot writes nothing to it")

    cmdline = f"root=PARTUUID={a.partuuid} rootwait rw console=ttyS0 earlycon=sbi loglevel=4 net.ifnames=0"
    args = ["-M", "virt", "-m", "1024", "-smp", "1", "-nographic", "-no-reboot", "-snapshot",
            "-kernel", kernel, "-append", cmdline,
            "-drive", f"if=none,id=hd0,format=raw,file={image}", "-device", "virtio-blk-device,drive=hd0",
            "-netdev", "user,id=n0", "-device", "virtio-net-device,netdev=n0"]
    if a.display:
        # virt's virtio-mmio transports are legacy unless told otherwise, and Linux's virtio-gpu
        # binds only to a virtio 1.0 device: with the default the module loaded and bound nothing,
        # silently, and there was no /dev/dri (2026-12-02).
        args += ["-global", "virtio-mmio.force-legacy=false", "-device", "virtio-gpu-device"]
    log = open(a.log, "w") if a.log else None
    t0 = time.time()
    child = pexpect.spawn("qemu-system-riscv64", args, timeout=a.timeout, encoding="utf-8", codec_errors="replace")
    child.logfile_read = log

    esc = re.compile(r"\x1b(\[[0-?]*[ -/]*[@-~]|\][^\x07\x1b]*(\x07|\x1b\\)|P[^\x1b]*\x1b\\|[78=>])")

    def run(cmd, timeout=120):
        """Run one command in the guest's shell and return what it printed.

        The output is taken from between two markers the command line itself prints, not from
        between prompts: the shell wraps every prompt and command in terminal control sequences
        (systemd's session markers, bracketed paste), and a prompt string typed as part of a
        command comes back in its echo. The markers are written so that the echo of this line
        cannot match them: there they are followed by a quote, here by a newline.
        """
        child.sendline(f"printf '\\n@@B@@\\n'; {cmd}; printf '\\n@@E@@\\n'")
        # the serial console ends a line with CR CR LF, so the number of CRs is left open
        child.expect(r"@@B@@\r*\n(.*?)\r*\n@@E@@\r*\n", timeout=timeout)
        return esc.sub("", child.match.group(1)).replace("\r", "").strip()

    try:
        i = child.expect([r"login: ", r"Kernel panic", r"emergency mode", pexpect.TIMEOUT, pexpect.EOF])
        if i != 0:
            row("FAIL", "reaches-login", ["", "kernel panic", "systemd dropped to emergency mode", f"no login prompt in {a.timeout} s", "QEMU exited"][i])
            raise SystemExit
        row("PASS", "reaches-login", f"login prompt on the serial console {time.time() - t0:.0f} s after power-on (kernel {release}, root=PARTUUID={a.partuuid})")
        if a.login:
            user, password = a.login.split(":", 1)
            child.sendline(user)
            child.expect("Password: ", timeout=60)
            child.sendline(password)
            i = child.expect([r"[Cc]urrent [Pp]assword: ", r"New password: ", r"Login incorrect", r"[#$] $"], timeout=120)
            if i == 2:
                row("FAIL", "default-password", f"the default password for {user} was refused")
                raise SystemExit
            if i == 3:
                row("FAIL", "password-must-change", f"{user} was logged in with the default password and not asked to change it")
            else:
                if i == 0:
                    child.sendline(password)
                    child.expect(r"New password: ", timeout=60)
                child.sendline(a.new_password)
                child.expect(r"Retype new password: ", timeout=60)
                child.sendline(a.new_password)
                row("PASS", "password-must-change", f"the first login as {user} demanded a new password before anything else")
            child.expect(r"[#$] ", timeout=180)
            child.sendline("stty -echo cols 250")
            run("true", timeout=60)
            state = run("systemctl is-system-running --wait", timeout=600).split("\n")[-1].strip()
            failed = run("systemctl --failed --no-legend --plain | awk '{print $1}' | tr '\\n' ' '")
            row("PASS" if state == "running" else "FAIL", "system-state", f"{state}" + (f"; failed units: {failed}" if failed else "; no failed unit"))
            row("INFO", "kernel", run("uname -r") + " running; pacman knows " + (run("pacman -Q linux-uconsole-r01 2>&1") or "nothing"))
            root_src = run("findmnt -no SOURCE,FSTYPE,OPTIONS / | cut -c1-60")
            row("INFO", "root", root_src)
            # The grow unit runs at every boot now (its condition only skips a disabled or grown
            # card): report what it did, on every boot, not just the --grow-extra-mb ones.
            grow_state = run("systemctl is-active uconsole-grow-rootfs.service; test -e /root/.rootfs-grown && echo marker-present || echo marker-absent; tail -1 /var/lib/uconsole-r01/grow-rootfs.log 2>/dev/null").replace("\n", "; ")
            row("INFO", "grow-unit", grow_state or "the grow unit left no trace")
            if a.grow_extra_mb:
                gflag = run("test -e /root/.rootfs-grown && echo 1 || echo 0")
                row("PASS" if gflag == "1" else "FAIL", "grow-flag",
                    "the grow unit ran to completion on an oversized disk" if gflag == "1"
                    else "no /root/.rootfs-grown: uconsole-grow-rootfs did not complete")
                want_mb = os.path.getsize(a.image) // 1048576 + a.grow_extra_mb
                gsz = run("df --output=size -m / | tail -1 | tr -d ' '")
                gok = gsz.isdigit() and int(gsz) * 10 >= want_mb * 7
                row("PASS" if gok else "FAIL", "grow-size",
                    f"/ is {gsz} MiB on a {want_mb} MiB disk" + ("" if gok else f" (want at least {want_mb * 7 // 10} MiB)"))
                row("INFO", "grow-log", (run("tail -2 /var/lib/uconsole-r01/grow-rootfs.log 2>/dev/null").replace("\n", "; ")) or "no grow log")
            keys = run("ls /etc/ssh/ssh_host_*_key.pub 2>/dev/null | wc -l")
            row("PASS" if keys.isdigit() and int(keys) > 0 else "FAIL", "host-keys-made-here", f"{keys} host public keys exist after the first boot (the image ships none)")
            mid = run("test -s /etc/machine-id && echo set || echo empty")
            row("PASS" if mid == "set" else "FAIL", "machine-id-made-here", f"/etc/machine-id is {mid} after the first boot (the image ships it empty)")
            active = run("for u in sshd iwd systemd-networkd systemd-resolved systemd-timesyncd bluetooth; do printf '%s=%s ' $u $(systemctl is-active $u); done")
            row("INFO", "services", active)
            first = run("systemctl is-active uconsole-firstboot.service; test -e /root/.firstboot-done && echo marker-present || echo marker-absent").replace("\n", ", ")
            row("INFO", "first-boot-unit", first)
            off = run("systemctl is-enabled uconsole-4g.target 2>&1; ip -br link | awk '{print $1}' | tr '\\n' ' '").replace("\n", "; interfaces: ")
            row("INFO", "4g-and-links", off)
            row("INFO", "accounts", run("id cpi | cut -c1-80; sudo -n -l -U cpi 2>/dev/null | tail -1 | sed 's/^ *//'").replace("\n", "; sudo: "))
            caps = run("getcap /usr/bin/newuidmap /usr/bin/newgidmap 2>/dev/null | tr '\\n' ';'")
            row("INFO", "file-capabilities", caps or "none on newuidmap/newgidmap")
            # The image ships /var/log/journal without its ACLs (make-image.sh step 10: two
            # attributes on one entry are not reproducible); systemd-tmpfiles sets them at boot.
            acls = run("python3 -c \"import os; print(' '.join(sorted(os.listxattr('/var/log/journal'))) or 'none')\"")
            row("PASS" if "system.posix_acl_access" in acls and "system.posix_acl_default" in acls else "FAIL",
                "journal-acls-at-boot", f"/var/log/journal after boot: {acls}")
            # pacman's download sandbox needs Landlock (nightly-20261202: `pacman -Sy` failed on the board).
            lsm = run("cat /sys/kernel/security/lsm")
            row("PASS" if "landlock" in lsm.split(",") else "FAIL", "landlock-active", f"/sys/kernel/security/lsm: {lsm}")
            # The screen's login, as uconsole.txt asks (the board's uconsole-console-generator).
            want = "kmsconvt@tty1" if settings.get("console") == "kmscon" else "getty@tty1"
            owners = run("for u in getty@tty1 kmsconvt@tty1; do printf '%s=%s ' $u $(systemctl is-active $u.service); done").strip()
            active_owners = [w.split("=")[0] for w in owners.split() if w.endswith("=active")]
            row("PASS" if active_owners == [want] else "FAIL", "tty1-owner",
                f"{owners} (want {want} alone: console={settings.get('console', 'kernel (default)')}, {'a' if a.display else 'no'} display)")
            gen = run("{ dmesg; journalctl -b -o cat; } 2>/dev/null | grep -m2 'uconsole-console-generator' | tr '\\n' ';'")
            row("INFO", "console-generator", gen or "no line in dmesg or the journal")
            row("INFO", "generator-output", run("ls /run/systemd/generator/getty.target.wants/ 2>&1 | tr '\\n' ' '"))
            if a.display:
                row("INFO", "display", run("ls /dev/dri/ 2>&1 | tr '\\n' ' '; echo; for d in /sys/bus/virtio/devices/*; do printf '%s:%s:%s ' ${d##*/} $(cat $d/device) $(basename $(readlink -f $d/driver 2>/dev/null) 2>/dev/null); done; echo; lsmod | grep -i -E '^virtio_gpu|^drm_shmem' | cut -c1-40 | tr '\\n' ' '; echo; dmesg | grep -i -m4 -E 'virtio.?gpu|\\[drm\\]|modeset' | cut -c1-120").replace("\n", " | "))
            if settings.get("console") == "kmscon" and a.display:
                # kmscon starts before virtio-gpu has probed (28 s in, measured) and takes the display
                # when it appears: driving it means holding the DRM device open.
                dri = run("for p in $(pidof kmscon); do ls -l /proc/$p/fd 2>/dev/null; done | grep -c ' -> /dev/dri/' || true")
                row("PASS" if dri.isdigit() and int(dri) > 0 else "FAIL", "kmscon-on-display",
                    f"kmscon holds {dri} open file(s) on /dev/dri (the virtio-gpu display)")
                # Without its font libraries kmscon falls back to unifont and says so only in this line.
                eng = run("journalctl -b -u kmsconvt@tty1 -o cat --no-pager | grep -o 'font engine \\[[a-z0-9]*\\]' | tail -1")
                row("PASS" if eng == "font engine [freetype]" else "FAIL", "kmscon-font-engine", eng or "kmscon logged no font engine")
            if settings.get("console") == "kmscon":
                row("INFO", "kmscon", run("systemctl status --no-pager -n 4 kmsconvt@tty1.service 2>&1 | tail -6 | cut -c1-140 | tr '\\n' ';'"))
            row("INFO", "time-to-here", f"{time.time() - t0:.0f} s since power-on")
            child.sendline("poweroff")
            child.expect(pexpect.EOF, timeout=180)
        else:
            child.sendcontrol("a"); child.send("x")
    except SystemExit:
        pass
    except (pexpect.TIMEOUT, pexpect.EOF) as e:
        row("FAIL", "conversation", f"{type(e).__name__} while waiting; last output: {child.before[-160:].strip()!r}" if isinstance(child.before, str) else type(e).__name__)
    finally:
        if child.isalive():
            child.terminate(force=True)
        try:
            for c in copies:
                os.remove(c)
            os.remove(kernel); os.rmdir(work)
        except OSError:
            pass
    sys.exit(0 if results and all(results) else 1)


if __name__ == "__main__":
    main()
