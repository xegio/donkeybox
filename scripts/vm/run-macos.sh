#!/usr/bin/env bash
# shellcheck disable=SC2054  # commas are QEMU option syntax
# Run the macOS VM (OSX-KVM style). UNTESTED: macOS on Zen 5 with an emulated Intel CPU is unknown.
# Usage: run-macos.sh [--install | --fake]
set -euo pipefail
# --fullscreen (boot menu): the VM fills the screen like a native OS.
FULL=""; [[ ${1:-} == --fullscreen ]] && { FULL=",full-screen=on"; shift; }
STATE=/var/lib/donkeybox/mac
# shellcheck source=/dev/null
source "$STATE/vm.conf"
exec 9>"$STATE/.lock"; flock -n 9 || { echo "macOS VM is already running." >&2; exit 1; }
K=$STATE/OSX-KVM
# macOS reads CPU registers (MSRs) that AMD's KVM doesn't emulate; without this it stops at the
# "no entry" circle. Same setting as OSX-KVM's kvm_amd.conf; made permanent for later boots.
# No KVM at all (only the stand-in guest in the cloud practice rig) means no such file: skip it there.
if [[ -w /sys/module/kvm/parameters/ignore_msrs ]]; then echo 1 >/sys/module/kvm/parameters/ignore_msrs; fi
[[ -f /etc/modprobe.d/donkeybox-kvm.conf ]] ||
  echo "options kvm ignore_msrs=1 report_ignored_msrs=0" >/etc/modprobe.d/donkeybox-kvm.conf

# Nested inside another VM (practice runs): VirtualBox crashes on INVPCID from an inner guest, so hide it (and PCID).
# Any hypervisor counts: VirtualBox with its KVM interface reports "kvm", not "oracle". Bare metal = "none".
NESTED_CPU=""; [[ $(systemd-detect-virt -v 2>/dev/null || true) =~ ^(none|)$ ]] || NESTED_CPU=",-invpcid,-pcid"
args=(
  -name macos,process=donkeybox-macos
  -machine q35,accel=kvm
  -cpu "$MAC_CPU$NESTED_CPU"
  -smp "$VCPUS" -m "$MEM"
  -device isa-applesmc,osk="ourhardworkbythesewordsguardedpleasedontsteal(c)AppleComputerInc"
  -smbios type=2
  -device ich9-ahci,id=sata
  -drive "id=MacHDD,if=none,file=$DISK,format=raw,cache=none,aio=native,discard=unmap"
  -device ide-hd,bus=sata.4,drive=MacHDD
  -netdev user,id=net0 -device virtio-net-pci,netdev=net0,id=net0,mac=52:54:00:c9:18:27
  -device qemu-xhci -device usb-kbd -device usb-tablet
  -device usb-mouse   # backup pointer: the tablet alone left macOS without a mouse two VMs deep
  -device vmware-svga -display "gtk,zoom-to-fit=on$FULL"
)
# Sound: QEMU runs as root, so point it at the desktop user's PipeWire (Pulse) socket. macOS has no driver for
# QEMU's HDA card (Windows uses that one), but it drives a USB audio device out of the box.
PULSE=$(ls /run/user/*/pulse/native 2>/dev/null | head -1 || true)
[[ -n $PULSE ]] && args+=(-audiodev "pa,id=snd0,server=unix:$PULSE" -device usb-audio,audiodev=snd0)
if [[ ${FAKE:-0} == 1 || ${1:-} == --fake ]]; then   # test run: stand-in guest, no OpenCore
  F=/var/lib/donkeybox/fake
  args=("${args[@]/ide-hd,bus=sata.4,drive=MacHDD/virtio-blk-pci,drive=MacHDD}")   # the stand-in's kernel has no SATA driver built in
  args+=(-drive "if=pflash,format=raw,readonly=on,file=$OVMF_CODE" -drive "if=pflash,format=raw,file=$STATE/OVMF_VARS.fd"
         -kernel "$F/vmlinuz" -initrd "$F/initrd.gz" -append "console=tty0 quiet dbx_name=macOS")
else
  args+=(-drive "if=pflash,format=raw,readonly=on,file=$K/OVMF_CODE_4M.fd"
         -drive "if=pflash,format=raw,file=$STATE/OVMF_VARS-1920x1080.fd"
         -drive "id=OpenCoreBoot,if=none,snapshot=on,format=qcow2,file=$K/OpenCore/OpenCore.qcow2"
         -device ide-hd,bus=sata.2,drive=OpenCoreBoot,bootindex=1)
fi
if [[ ${1:-} == --install ]]; then
  args+=(-drive "id=InstallMedia,if=none,file=$STATE/BaseSystem.img,format=raw" -device ide-hd,bus=sata.3,drive=InstallMedia)
  inst=""
  if [[ -n ${MAC_INST_LABEL:-} ]]; then   # the stick's DBXMACINST partition, read-only: no copy of the installer
    inst=$(blkid -L "$MAC_INST_LABEL" 2>/dev/null) || { echo "Plug in the DonkeyBox stick: the macOS installer is on it ($MAC_INST_LABEL)." >&2; exit 1; }
    # The desktop may have mounted it read-write. findmnt exits 1 when it isn't mounted: under pipefail that ended the script.
    { findmnt -rno TARGET -S "$inst" || true; } | while read -r t; do umount "$t"; done
    # snapshot=on, not readonly=on: QEMU refuses a read-only ide-hd ("Can't use a read-only drive"). snapshot opens the
    # stick read-only and sends macOS's own small writes (.fseventsd, Spotlight) to a throwaway overlay in /var/tmp.
    args+=(-drive "id=MacInst,if=none,file=$inst,format=raw,snapshot=on,cache=none" -device ide-hd,bus=sata.5,drive=MacInst)
  elif [[ -f $STATE/dbxmacinst.img ]]; then   # older stick: the installer was copied onto this disk image
    inst=$STATE/dbxmacinst.img
    args+=(-drive "id=MacInst,if=none,file=$inst,format=raw" -device ide-hd,bus=sata.5,drive=MacInst)
  fi
  if [[ -n $inst ]]; then   # offline install: no network (nothing to download)
    for i in "${!args[@]}"; do [[ ${args[$i]} == user,id=net0 ]] && args[$i]="user,id=net0,restrict=on"; done
  fi
fi
# DonkeyBox Extras disc (ROM + Donkey Kong/Claude installers), read-only; shows up in Finder as DBXEXTRAS.
if [[ ${1:-} != --install && ${FAKE:-0} != 1 && ${1:-} != --fake && -f $STATE/extras.iso ]]; then
  args+=(-drive "id=Extras,if=none,file=$STATE/extras.iso,media=cdrom,readonly=on" -device ide-cd,bus=sata.5,drive=Extras)
fi
[[ -n $FULL ]] && args+=(-qmp "tcp:127.0.0.1:4445,server=on,wait=off")   # launcher: the power button (donkeybox-launch)
# Stand-in guests only: no KVM (the cloud Secure Boot practice rig, tests/secureboot-vm) -> QEMU's own emulation.
# Slow but fine for the tiny stand-in; the real guests never get here (they need KVM).
if [[ ${FAKE:-0} == 1 || ${1:-} == --fake ]] && [[ ! -w /dev/kvm ]]; then
  for i in "${!args[@]}"; do
    case ${args[$i]} in *accel=kvm*) args[i]=${args[$i]/accel=kvm/accel=tcg} ;; esac
    [[ $i -gt 0 && ${args[$((i - 1))]} == -cpu ]] && args[i]=max
  done
fi
exec qemu-system-x86_64 "${args[@]}"
