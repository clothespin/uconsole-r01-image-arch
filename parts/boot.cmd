# The published u-boot script, compiled into p3/boot.scr by scripts/make-image.sh (mkimage -T script)
# and selected by the vendor u-boot's distro-boot stage:
#   boot_a_script=load ${devtype} ${devnum}:${distro_bootpart} ${scriptaddr} ${prefix}${script}; source ${scriptaddr}
# over prefixes "/" then "/boot/", after extlinux/extlinux.conf (which must be absent, or this file
# is never reached; verify-image.sh's row p3-only-contract-files fails an image that has one).
#
# What it does, and nothing else: pick the kernel filename and the dtb filename, load both,
# booti. No vendor fallback, no USE-* switches, no marker writes other than the rollback marker
# below. @KERNEL@ and @DTB@ are substituted at build time.
#
# The markers are files in the root of p2 because u-boot must write them and Linux must delete them,
# and this u-boot has no `rm`. Nothing here deletes anything: it only writes.
#
# fatwrite argument order in THIS u-boot is <interface> <dev[:part]> <addr> <filename> [<bytes>]
# — filename before bytes, the opposite of mainline's documented order. Getting it wrong is silent:
# the size token becomes the filename and the marker is a 0-byte file named "0x10".

setenv r01_kimg @KERNEL@
setenv r01_dtb @DTB@
setenv r01_good uconsole-r01-good.dtb

# Rollback: r01-ML-OK.txt on p2 means the previous boot reached userspace and was judged good,
# so the shipped dtb may be used. Absent, the last known-good dtb is loaded instead, once, and the
# rollback is recorded for the good-boot hook to act on. The first boot has no -good file and
# therefore nothing changes.
if test -e ${devtype} ${devnum}:${distro_bootpart} /${r01_good}; then
	if test -e ${devtype} ${devnum}:2 /r01-ML-OK.txt; then
		echo "r01: shipped dtb accepted, loading /${r01_dtb}"
	else
		echo "r01: no r01-ML-OK.txt, loading the known-good dtb /${r01_good}"
		setenv r01_dtb ${r01_good}
		fatwrite ${devtype} ${devnum}:2 ${scriptaddr} r01-dtb-ROLLED-BACK.txt 0x10
	fi
fi

echo "r01: dtb /${r01_dtb}, kernel /${r01_kimg}"
load ${devtype} ${devnum}:${distro_bootpart} ${fdt_addr_r} /${r01_dtb}
load ${devtype} ${devnum}:${distro_bootpart} ${kernel_addr_r} /${r01_kimg}
booti ${kernel_addr_r} - ${fdt_addr_r}
