#!/usr/bin/env python3
"""Boot a built image in QEMU's `virt` machine and report what the system says about itself.

    tests/qemu-boot.py IMAGE --kernel-pkg PKG [--login USER:PASSWORD --new-password P]
                       [--timeout SECONDS] [--log FILE]

What this is: the image's own kernel (taken from the pinned package, the same file p3 carries) and
the image's own root filesystem, started on an emulated machine with a virtio disk and a serial
console. It proves that the kernel mounts p4 by its PARTUUID, that systemd reaches a login, and -
with --login - that the first login is made to change the expired default password and what the
system then reports: its state, failed units, host keys, the kernel pacman knows.

What it is not: the board. There is no panel, no AP6256, no modem, no AXP228 here, so nothing
about those is tested, and a unit that needs them may fail here and work there (or the reverse).

The image is opened with -snapshot: nothing this boot does is written to the file.

Exit 0 when every row passes; rows that only inform are marked INFO.
"""
import argparse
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
    a = ap.parse_args()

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

    cmdline = f"root=PARTUUID={a.partuuid} rootwait rw console=ttyS0 earlycon=sbi loglevel=4 net.ifnames=0"
    args = ["-M", "virt", "-m", "1024", "-smp", "1", "-nographic", "-no-reboot", "-snapshot",
            "-kernel", kernel, "-append", cmdline,
            "-drive", f"if=none,id=hd0,format=raw,file={a.image}", "-device", "virtio-blk-device,drive=hd0",
            "-netdev", "user,id=n0", "-device", "virtio-net-device,netdev=n0"]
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
            os.remove(kernel); os.rmdir(work)
        except OSError:
            pass
    sys.exit(0 if results and all(results) else 1)


if __name__ == "__main__":
    main()
