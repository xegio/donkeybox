#!/usr/bin/env bash
# shellcheck disable=SC2054  # commas are QEMU option syntax
# Run the macOS VM (OSX-KVM style). UNTESTED: macOS on Zen 5 with an emulated Intel CPU is unknown.
# Usage: run-macos.sh [--fullscreen] [--install | --fake]
# Hardware hand-over (hostdev.sh, handover.py): launcher (--fullscreen): the built-in keyboard, TrackPoint and
# touchpad, the lid, the camera and every USB device plugged in outside (a Time Machine drive for Migration
# Assistant, say). Ubuntu desktop: USB drives plugged in while macOS runs. macOS has no driver for the Radeon 860M,
# so its screen is always QEMU's software one; no fingerprint (Touch ID is Apple-only), no Bluetooth driver.
set -euo pipefail
# --fullscreen (boot menu): the VM fills the screen like a native OS.
FULL=""; [[ ${1:-} == --fullscreen ]] && { FULL=",full-screen=on"; shift; }
# The shared volume (Dec 31): open already when the launcher starts a guest (donkeybox-launch). Handed over as a plain
# drive only while no one else has it: from the Ubuntu desktop, Ubuntu has it mounted at /srv/shared and keeps it.
SHARED=${DONKEYBOX_SHARED_DEV:-/dev/mapper/donkeybox-shared}
shared_free() { [[ -b $SHARED && -z $(losetup -j "$SHARED" -n 2>/dev/null) ]] && ! findmnt -rn -S "$SHARED" >/dev/null 2>&1; }
STATE=${DONKEYBOX_MAC_STATE:-/var/lib/donkeybox/mac}
HERE=$(dirname "$(readlink -f "$0")")
# shellcheck source=/dev/null
source "$STATE/vm.conf"
# shellcheck source=hostdev.sh
source "$HERE/hostdev.sh"
exec 9>"$STATE/.lock"; flock -n 9 || { echo "macOS VM is already running." >&2; exit 1; }
K=$STATE/OSX-KVM
# macOS reads CPU registers (MSRs) that AMD's KVM doesn't emulate; without this it stops at the
# "no entry" circle. Same setting as OSX-KVM's kvm_amd.conf; made permanent for later boots.
# No KVM at all (only the stand-in guest in the cloud practice rig): nothing to set there.
if [[ -w /dev/kvm ]]; then echo 1 >/sys/module/kvm/parameters/ignore_msrs; fi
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
  -device qemu-xhci,id=dbxxhci -device usb-kbd -device usb-tablet,id=dbxtablet
  -device usb-mouse,id=dbxmouse   # backup pointer (the tablet alone left macOS mouseless two VMs deep); the touchpad's too
  -device vmware-svga -display "gtk,zoom-to-fit=on$FULL"
)
# Sound: QEMU runs as root, so point it at the desktop user's PipeWire (Pulse) socket. macOS has no driver for
# QEMU's HDA card (Windows uses that one), but it drives a USB audio device out of the box.
PULSE=$(ls /run/user/*/pulse/native 2>/dev/null | head -1 || true)
[[ -n $PULSE ]] && args+=(-audiodev "pa,id=snd0,server=unix:$PULSE" -device usb-audio,audiodev=snd0)
# Launcher: the laptop's own keyboard, TrackPoint, touchpad, lid and camera (see run-windows.sh for how).
TOUCHPAD="" LID="" HOTKEYS="" TOUCHSCREEN="" INTERNAL=""
if [[ -n $FULL ]]; then
  while IFS=$'\t' read -r kind dev; do
    case $kind in
      keyboard) args+=(-object "input-linux,id=dbxkbd,evdev=$dev,grab_all=on,repeat=on,grab-toggle=scrolllock") ;;
      trackpoint) args+=(-object "input-linux,id=dbxtp,evdev=$dev") ;;
      touchpad) TOUCHPAD=$dev ;; lid) LID=$dev ;; hotkeys) HOTKEYS+=${HOTKEYS:+,}$dev ;; touchscreen) TOUCHSCREEN=$dev ;;
    esac
  done < <(hd_evdev)
  INTERNAL=${USB_INTERNAL:-$(hd_usb_internal macos | cut -f1 | sort -u | tr '\n' ',')}
  IFS=, read -r -a ids <<<"$INTERNAL"
  # Hot-plug leaves every built-in one alone (given here, or kept by the host), whatever the port flags say.
  SKIP_USB=${USB_INTERNAL:-$(hd_usb_internal all | cut -f1 | sort -u | tr '\n' ',')}
  for id in "${ids[@]}"; do [[ $id == *:* ]] && args+=(-device "usb-host,bus=dbxxhci.0,vendorid=0x${id%%:*},productid=0x${id##*:}"); done
  # No PipeWire in the launcher: sound straight to the sound card.
  [[ -z $PULSE && -e /dev/snd/controlC0 ]] && args+=(-audiodev alsa,id=snd0 -device usb-audio,audiodev=snd0)
fi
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
if [[ ${1:-} != --install ]] && shared_free; then   # macOS mounts the exFAT partition on it by itself
  args+=(-drive "id=Shared,if=none,file=$SHARED,format=raw,cache=none,aio=native,discard=unmap" -device ide-hd,bus=sata.1,drive=Shared)
fi
# Launcher: the power button (donkeybox-launch), on a unix socket, never a network port (see run-windows.sh).
PQMP=$STATE/qmp-power.sock; rm -f "$PQMP"; [[ -n $FULL ]] && args+=(-qmp "unix:$PQMP,server=on,wait=off")
# Stand-in guests only: no KVM (the cloud Secure Boot practice rig, tests/secureboot-vm) -> QEMU's own emulation.
# Slow but fine for the tiny stand-in; the real guests never get here (they need KVM).
if [[ ${FAKE:-0} == 1 || ${1:-} == --fake ]] && [[ ! -w /dev/kvm ]]; then
  for i in "${!args[@]}"; do
    case ${args[$i]} in *accel=kvm*) args[i]=${args[$i]/accel=kvm/accel=tcg} ;; esac
    [[ $i -gt 0 && ${args[$((i - 1))]} == -cpu ]] && args[i]=max
  done
fi
HQMP=$STATE/qmp-handover.sock; rm -f "$HQMP"; args+=(-qmp "unix:$HQMP,server=on,wait=off")   # handover.py's own
if [[ ${1:-} == --install ]]; then
  # During the install and first-run setup too (gap list item 9: that is where Migration Assistant offers the Time
  # Machine restore): every USB drive Ubuntu isn't using goes to macOS, also one plugged in before. Never the stick
  # the installer is read from. A drive Ubuntu mounted by itself goes over once it is ejected in Files.
  skip=""; [[ -n ${inst:-} && -b $inst ]] && skip=$(lsblk -no PKNAME "$inst" 2>/dev/null | head -1)
  qemu-system-x86_64 "${args[@]}" & QPID=$!
  HPID=""
  if [[ ${USB_HOTPLUG:-yes} != no ]]; then
    python3 -I "$HERE/handover.py" --qmp "$HQMP" --state "$STATE" --guest macos --usb install --host-suspend no \
      --battery-hibernate 0 --skip-disk "$skip" 2>>"$STATE/handover.log" & HPID=$!
  fi
  trap 'kill "$QPID" ${HPID:+"$HPID"} 2>/dev/null || true' EXIT INT TERM
  rc=0; wait "$QPID" || rc=$?
  [[ -n $HPID ]] && { sleep 1; kill "$HPID" 2>/dev/null || true; }
  exit "$rc"
fi
qemu-system-x86_64 "${args[@]}" & QPID=$!
# Hand-over helper: USB hot-plug, touchpad, lid (macOS has no guest agent: the lid pauses the VM, then the laptop
# sleeps; opening it carries on), low battery (clean shutdown).
if [[ -n $FULL ]]; then usb=all; hs=yes; else usb=drives; hs=no; fi
[[ ${LID_HOST_SUSPEND:-auto} =~ ^(yes|no)$ ]] && hs=$LID_HOST_SUSPEND
[[ ${USB_HOTPLUG:-yes} == no ]] && usb=none
python3 -I "$HERE/handover.py" --qmp "$HQMP" --state "$STATE" --guest macos --usb "$usb" --touchpad "$TOUCHPAD" \
  --lid "$LID" --host-suspend "$hs" --battery-hibernate "${BATTERY_HIBERNATE:-5}" --internal "${SKIP_USB:-}" \
  --battery-warn "${BATTERY_WARN:-15}" --battery-wake "${BATTERY_WAKE_MIN:-30}" \
  --hotkeys "$HOTKEYS" --touchscreen "$TOUCHSCREEN" --panel host \
  2>>"$STATE/handover.log" & HPID=$!
trap 'kill "$QPID" "$HPID" 2>/dev/null || true' EXIT INT TERM
rc=0; wait "$QPID" || rc=$?
sleep 1; kill "$HPID" 2>/dev/null || true
exit "$rc"
