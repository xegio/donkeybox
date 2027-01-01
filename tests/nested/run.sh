#!/usr/bin/env bash
# Nested hand-over rig: proves the VFIO / USB / input / lid-sleep plumbing in the cloud, where there's no laptop.
#   outer VM (TCG, emulated Intel IOMMU)  = the ThinkPad      -> DonkeyBox's hostdev.sh, run-windows.sh, handover.py
#   inner VM (TCG inside TCG)             = the Windows guest -> tests/nested/inner-init reports what it got
# What it can't prove: the Radeon itself, its vBIOS/GOP, the eDP panel (docs/hardware-handover.md, laptop test).
# Usage: bash tests/nested/run.sh     (about 20-40 minutes; needs qemu-system-x86, busybox-static, zstd, qemu-guest-agent,
#        swtpm, kmod, an unpacked Ubuntu kernel in $RIG/k: see README.md)
set -uo pipefail
RIG=${RIG:-$HOME/rig}; OUT=$RIG/out; HERE=$(cd "$(dirname "$0")" && pwd)
rm -rf "$OUT"; mkdir -p "$OUT"; chmod 777 "$OUT"
bash "$HERE/build.sh" >/dev/null || { echo "build failed"; exit 1; }
qemu-system-x86_64 -machine q35,accel=tcg -cpu max -smp 3 -m 3072 -nodefaults -display none \
  -device intel-iommu,intremap=on,caching-mode=on \
  -kernel "$RIG/vmlinuz" -initrd "$RIG/outer.img" -append "console=ttyS0 intel_iommu=on iommu=pt quiet loglevel=4" \
  -virtfs local,path=/,mount_tag=root,security_model=none,readonly=on,multidevs=remap \
  -virtfs "local,path=$OUT,mount_tag=out,security_model=none" \
  -device pcie-root-port,id=rp1,chassis=1,slot=1 -device e1000e,bus=rp1,netdev=n0 -netdev user,id=n0 \
  -device qemu-xhci,id=oxhci \
  -drive "if=none,id=usbdisk,format=raw,file=$RIG/usbdisk.img" \
  -qmp "unix:$RIG/outer.sock,server=on,wait=off" -serial "file:$OUT/outer-console.log" &
QPID=$!
truncate -s 32M "$RIG/usbdisk.img" 2>/dev/null
python3 -I "$HERE/drive.py" "$RIG/outer.sock" "$OUT"; rc=$?
kill "$QPID" 2>/dev/null; wait "$QPID" 2>/dev/null
exit $rc
