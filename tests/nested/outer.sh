#!/bin/bash
# Runs inside the rig's outer VM as its first process (PID 1). The outer VM plays the ThinkPad: an emulated Intel
# NIC stands in for the Radeon (same VFIO path: own IOMMU group, a driver to take it from), uinput makes a "Lid
# Switch" and a touchpad, QEMU's PS/2 keyboard is the built-in one, USB disks get plugged into its xHCI from outside.
# DonkeyBox's own scripts then hand all of it to the inner VM (the stand-in Windows). Steps are driven by run.sh
# through files in /mnt/out; results go to /mnt/out/outer.log and the inner VM's console to /mnt/out/inner.log.
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
R=/home/user/donkeybox
mkdir -p /mnt/out /run /tmp
mount -t 9p -o trans=virtio,version=9p2000.L out /mnt/out
exec >>/mnt/out/outer.log 2>&1
for d in /tmp /run /var/lib/donkeybox /var/tmp /root; do mount -t tmpfs tmpfs "$d"; done
mkdir -p /dev/pts /dev/shm; mount -t devpts devpts /dev/pts; mount -t tmpfs tmpfs /dev/shm
ln -sf /proc/self/fd /dev/fd   # bash process substitution (systemd sets this up on the laptop)
step() { echo "OUTER $(date +%T) $*"; }
waitfor() { local f=/mnt/out/$1 n=0; while [[ ! -e $f ]] && (( n < ${2:-900} )); do sleep 1; n=$((n + 1)); done; [[ -e $f ]]; }
step "booted: $(uname -r), $(ls /sys/class/iommu 2>/dev/null | wc -l) IOMMU(s), $(ls /sys/kernel/iommu_groups | wc -l) IOMMU groups"
for m in xhci_pci usb_storage e1000e vfio-pci vfio_iommu_type1 usbhid hid_generic; do modprobe "$m" || step "modprobe $m failed"; done
mkfifo /run/fakeinput; python3 -I $R/tests/nested/fakeinput.py /run/fakeinput & sleep 2
exec 7>/run/fakeinput   # keep the FIFO open
udevadm --version >/dev/null 2>&1 || true
step "input devices: $(for e in /sys/class/input/event*; do printf '%s=%s; ' "${e##*/}" "$(cat "$e/device/name")"; done)"

# The VM definition, as donkeybox.sh writes it (stand-in kernel instead of Windows; see qemu-tcg).
S=/var/lib/donkeybox/win; mkdir -p "$S" /var/lib/donkeybox/fake
cp /home/user/rig/vmlinuz /var/lib/donkeybox/fake/vmlinuz; cp /home/user/rig/inner.img /var/lib/donkeybox/fake/initrd.gz
truncate -s 64M /var/lib/donkeybox/win-disk.img; : >"$S/OVMF_VARS.fd"
cat >"$S/vm.conf" <<CONF
VCPUS=1 MEM=512M OVMF_CODE=/dev/null DISK=/var/lib/donkeybox/win-disk.img
BIOS_VENDOR=LENOVO BIOS_VERSION=1 BIOS_DATE=01/01/2026 SYS_VENDOR=LENOVO SYS_PRODUCT=21QL SYS_VERSION=1 SYS_SERIAL=RIG
SYS_UUID=00000000-0000-0000-0000-000000000001 SYS_SKU=K SYS_FAMILY=ThinkPad
CONF
mkdir -p /run/rigbin; ln -sf $R/tests/nested/qemu-tcg /run/rigbin/qemu-system-x86_64; export PATH=/run/rigbin:$PATH
# The "laptop" can't really sleep here: this VM's root file system is a 9p share, and 9p doesn't survive suspend
# (tested: S3 and s2idle both resume, then the first 9p read hangs). So the rig records the laptop-sleep command and
# waits 10 s instead. The real laptop's sleep with the GPU handed over is a laptop test (docs/hardware-handover.md).
export DBX_SUSPEND_CMD="echo RIGSLEEP >/mnt/out/outer-sleep-request; sleep 10"
export DBX_QGA_TIMEOUT=120 DBX_SLEEP_WAIT=600   # two levels of emulation: the guest agent answers slowly
export LID_HOST_SUSPEND=yes   # the rig proves laptop sleep with the "GPU" handed over; the real default waits for the laptop test

source $R/scripts/vm/hostdev.sh
# Stand-in GPU: the Intel NIC (8086:10d3), found the way the launcher finds the Radeon, by class + IOMMU group.
GPU=""; for d in /sys/bus/pci/devices/*; do [[ $(cat "$d/vendor"):$(cat "$d/device") == 0x8086:0x10d3 ]] && GPU=${d##*/}; done
step "stand-in GPU $GPU, driver $(hd_driver "$GPU"), IOMMU group $(basename "$(readlink -f /sys/bus/pci/devices/$GPU/iommu_group)") clean: $(hd_group_clean "$GPU" && echo yes || echo no)"
if hd_gpu_bind "$GPU"; then step "BOUND $GPU to $(hd_driver "$GPU")"; else step "BIND FAILED"; fi

step "starting the inner VM with run-windows.sh --fullscreen --gpu $GPU --fake"
RIG_OUT=/mnt/out DONKEYBOX_WIN_STATE=$S bash $R/scripts/vm/run-windows.sh --fullscreen --gpu "$GPU" --fake >>/mnt/out/run-windows.log 2>&1 &
RW=$!
( sleep 5; tail -n +1 -F "$S/handover.log" 2>/dev/null | sed -u 's/^/HANDOVER /' ) &
( while sleep 60; do   # what the inner VM is doing, once a minute
    echo "OUTER $(date +%T) load $(cut -d' ' -f1-3 /proc/loadavg); qemu: $(ps -eo stat,time,comm | grep -iE 'qemu|donkeybox' | tr -s ' ' | tr '\n' ';')"
  done ) &
waitfor go-input 1800 && { echo swipe >&7; sleep 2; echo tap >&7; step "touchpad swipe + tap sent"; }
waitfor go-lid 1800 && { echo "lid 1" >&7; step "lid closed"; }
waitfor go-lidopen 1800 && { echo "lid 0" >&7; step "lid opened"; }
waitfor go-reboot 1800 && {
  python3 -I - "$S/qga.sock" <<'PY'
import json, socket, sys
s = socket.socket(socket.AF_UNIX); s.settimeout(900); s.connect(sys.argv[1]); f = s.makefile("rw")
f.write(json.dumps({"execute": "guest-sync", "arguments": {"id": 7}}) + "\n"); f.flush(); print("qga sync:", f.readline().strip())
f.write(json.dumps({"execute": "guest-exec", "arguments": {"path": "/bin/sh", "arg": ["-c", "echo INNER asked to restart >/dev/ttyS0; reboot -f"]}}) + "\n"); f.flush()
print("qga exec:", f.readline().strip())
PY
  step "inner restart requested through its guest agent"; }
waitfor go-off 3600 && {
  for _ in $(seq 120); do [[ -S $S/qga.sock ]] && break; sleep 5; done
  python3 -I - "$S/qga.sock" <<'PY'
import json, socket, sys
s = socket.socket(socket.AF_UNIX); s.settimeout(900); s.connect(sys.argv[1]); f = s.makefile("rw")
f.write(json.dumps({"execute": "guest-sync", "arguments": {"id": 8}}) + "\n"); f.flush(); f.readline()
f.write(json.dumps({"execute": "guest-exec", "arguments": {"path": "/bin/sh", "arg": ["-c", "poweroff -f"]}}) + "\n"); f.flush(); f.readline()
PY
  step "inner power-off requested"; }
wait "$RW"; step "run-windows.sh ended: rc $?, GPU driver now $(hd_driver "$GPU")"
step "handover.log:"; cat "$S/handover.log"
# Fallback: QEMU refusing a device (here: an address that isn't there) ends fast with an error, so the launcher can
# give the GPU back and use the virtual screen.
t0=$SECONDS; RIG_OUT=/mnt/out DONKEYBOX_WIN_STATE=$S timeout 300 bash $R/scripts/vm/run-windows.sh --fullscreen --gpu 0000:00:1f.7 --fake >>/mnt/out/run-windows.log 2>&1
step "FALLBACK check: bad GPU address -> rc $? after $((SECONDS - t0)) s"
hd_gpu_release "$GPU"; step "released: driver now $(hd_driver "$GPU")"
step "DONE"; sync; echo o >/proc/sysrq-trigger; sleep 5; poweroff -f
