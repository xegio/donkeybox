#!/usr/bin/env bash
# shellcheck disable=SC2054  # commas are QEMU option syntax
# Run the macOS VM (OSX-KVM style). UNTESTED: macOS on Zen 5 with an emulated Intel CPU is unknown.
# Usage: run-macos.sh [--install]
set -euo pipefail
STATE=/var/lib/donkeybox/mac
# shellcheck source=/dev/null
source "$STATE/vm.conf"
exec 9>"$STATE/.lock"; flock -n 9 || { echo "macOS VM is already running." >&2; exit 1; }
K=$STATE/OSX-KVM

args=(
  -name macos,process=donkeybox-macos
  -machine q35,accel=kvm
  -cpu "$MAC_CPU"
  -smp "$VCPUS" -m "$MEM"
  -device isa-applesmc,osk="ourhardworkbythesewordsguardedpleasedontsteal(c)AppleComputerInc"
  -smbios type=2
  -drive "if=pflash,format=raw,readonly=on,file=$K/OVMF_CODE_4M.fd"
  -drive "if=pflash,format=raw,file=$STATE/OVMF_VARS-1920x1080.fd"
  -device ich9-ahci,id=sata
  -drive "id=OpenCoreBoot,if=none,snapshot=on,format=qcow2,file=$K/OpenCore/OpenCore.qcow2"
  -device ide-hd,bus=sata.2,drive=OpenCoreBoot,bootindex=1
  -drive "id=MacHDD,if=none,file=$DISK,format=raw,cache=none,aio=native,discard=unmap"
  -device ide-hd,bus=sata.4,drive=MacHDD
  -netdev user,id=net0 -device virtio-net-pci,netdev=net0,id=net0,mac=52:54:00:c9:18:27
  -device qemu-xhci -device usb-kbd -device usb-tablet
  -device vmware-svga -display gtk,zoom-to-fit=on
)
if [[ ${1:-} == --install ]]; then
  args+=(-drive "id=InstallMedia,if=none,file=$STATE/BaseSystem.img,format=raw" -device ide-hd,bus=sata.3,drive=InstallMedia)
fi
exec qemu-system-x86_64 "${args[@]}"
