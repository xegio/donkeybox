#!/usr/bin/env bash
# The real-laptop test of the hardware hand-over, run from the DonkeyBox stick's live Ubuntu (docs/hardware-handover.md).
# It never touches the internal SSD.
#   sudo bash handover-check.sh            Step 1, read-only (2 minutes): IOMMU groups, the Radeon and its audio, the
#                                          vBIOS in the firmware, the USB devices and input devices each guest would get.
#   sudo bash handover-check.sh --gpu ISO  Step 2 (5-10 minutes): hand the Radeon to a throwaway VM that boots the
#                                          Windows 11 installer ISO. The laptop screen goes black, then it should show
#                                          the TianoCore logo and Windows Setup. Nothing is installed: close it with
#                                          the power button (short press) or hold it 10 s. Run over SSH from the Mac
#                                          so you can watch the log: the laptop has no screen of its own meanwhile.
#                                          Boot the stick with amdgpu held back first, exactly like the launcher boots:
#                                          at the stick's GRUB menu press e, add modprobe.blacklist=amdgpu to the linux
#                                          line, Ctrl+X. (Taking the GPU away from a running desktop can hang it.)
#   Options: --gop FILE  the AMD GOP ROM (gop-rom.py output) on the audio function, if step 2 stayed black.
# Results go to the screen and to ./handover-check-<time>.txt (copy it into the project).
# shellcheck disable=SC2054  # commas are QEMU option syntax
set -uo pipefail
HERE=$(dirname "$(readlink -f "$0")")
# shellcheck source=hostdev.sh
source "$HERE/hostdev.sh"
OUT=$PWD/handover-check-$(date +%Y%m%d-%H%M).txt
exec > >(tee -a "$OUT") 2>&1
row() { printf '%-6s %-22s %s\n' "$1" "$2" "$3"; }
[[ $EUID == 0 ]] || { echo "Run with sudo."; exit 1; }

echo "DonkeyBox hardware hand-over check, $(date), $(cat /sys/class/dmi/id/product_version 2>/dev/null) BIOS $(cat /sys/class/dmi/id/bios_version 2>/dev/null)"
if compgen -G '/sys/kernel/iommu_groups/*' >/dev/null; then row PASS IOMMU "$(find /sys/kernel/iommu_groups -mindepth 1 -maxdepth 1 | wc -l) groups"
else row FAIL IOMMU "no IOMMU groups: turn on AMD IOMMU / SVM in the BIOS (F1)"; fi
for g in /sys/kernel/iommu_groups/*; do
  for d in "$g"/devices/*; do echo "       group ${g##*/}: $(lspci -nns "${d##*/}" 2>/dev/null)"; done
done | grep -iE 'vga|display|audio|usb|network' || true
gpu=$(hd_gpu_find 2>&1); rc=$?
if (( rc == 0 )); then row PASS "Radeon + audio" "$(tr '\n' ' ' <<<"$gpu")(each alone in its IOMMU group, or with its own functions)"
else row FAIL "Radeon + audio" "$gpu"; fi
for d in $gpu; do [[ -e /sys/bus/pci/devices/$d ]] && echo "       $d reset methods: $(cat "/sys/bus/pci/devices/$d/reset_method" 2>/dev/null || echo none)"; done
if v=$(hd_vbios "/tmp/donkeybox-vbios.rom" 2>&1); then row PASS vBIOS "from the firmware's VFCT table: $(stat -c %s /tmp/donkeybox-vbios.rom) bytes ($(tail -1 <<<"$v"))"
else row FAIL vBIOS "$v"; fi
if w=$(hd_wifi_find 2>&1); then row PASS "Wi-Fi card" "$w $(lspci -nns "$w" 2>/dev/null | cut -d' ' -f2-) alone in its IOMMU group: can be Windows' own"
else row FAIL "Wi-Fi card" "$w (stays with the launcher)"; fi
for d in /sys/bus/pci/devices/*; do [[ $(cat "$d/class" 2>/dev/null) == 0x0480* ]] && row INFO "audio coprocessor" "${d##*/} (the built-in microphones), group $(basename "$(readlink -f "$d/iommu_group")")"; done
row INFO "USB to Windows" "$(hd_usb_internal windows | tr '\n\t' '; ' )"
row INFO "USB to macOS" "$(hd_usb_internal macos | tr '\n\t' '; ' )"
lsusb -t 2>/dev/null | sed 's/^/       /'
# The port flags hostdev.sh weighs (removable, port/connect_type): the real values, for docs/hardware-handover.md.
for d in /sys/bus/usb/devices/*; do
  [[ -f $d/idVendor && ${d##*/} != usb* ]] || continue
  row INFO "USB ${d##*/}" "$(cat "$d/idVendor"):$(cat "$d/idProduct") $(cat "$d/product" 2>/dev/null || echo '?'), removable=$(cat "$d/removable" 2>/dev/null || echo none), connect_type=$(cat "$d/port/connect_type" 2>/dev/null || echo none)"
done
row INFO "input" "$(hd_evdev | cut -f1 | tr '\n' ' ')"
for e in /sys/class/input/event*; do echo "       ${e##*/}: $(cat "$e/device/name")"; done
row INFO "sleep" "$(cat /sys/power/mem_sleep 2>/dev/null)"
row INFO "touchscreen" "$(grep -il touch /sys/class/input/event*/device/name 2>/dev/null | xargs -r cat | tr '\n' ';')"

[[ ${1:-} == --gpu ]] || { echo; echo "Saved: $OUT"; exit 0; }
iso=${2:?"--gpu needs the Windows 11 ISO"}; gop=""; [[ ${3:-} == --gop ]] && gop=${4:?}
[[ $rc == 0 ]] || { echo "No Radeon that can be handed over: step 2 can't run."; exit 1; }
read -r -a fns <<<"$(tr '\n' ' ' <<<"$gpu")"
if [[ $(hd_driver "${fns[0]}") == amdgpu ]]; then
  echo "The Radeon is in use by Ubuntu (amdgpu). Reboot the stick with modprobe.blacklist=amdgpu (see the top of this file)."
  exit 1
fi
systemctl stop gdm3 gdm 2>/dev/null || true   # nothing on the host may hold the screen
echo; echo "Step 2: the laptop screen goes BLACK now. Watch it for the TianoCore logo, then Windows Setup (up to 2 minutes)."
sleep 5
hd_gpu_bind "${fns[@]}" || { echo "Binding to vfio-pci failed."; hd_gpu_release "${fns[@]}"; exit 1; }
vars=$(mktemp); cp /usr/share/OVMF/OVMF_VARS_4M.fd "$vars"
args=(-machine q35,accel=kvm -cpu host -smp 4 -m 8G -vga none -display none -no-reboot
      -drive if=pflash,format=raw,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.fd -drive "if=pflash,format=raw,file=$vars"
      -drive "file=$iso,media=cdrom,readonly=on" -device pcie-root-port,id=rp,chassis=8,slot=8
      -device qemu-xhci -device usb-kbd -device usb-tablet -nic none)   # no network: nothing in the guest reaches the stick
for i in "${!fns[@]}"; do
  extra=""; (( i == 0 )) && extra=",multifunction=on,romfile=/tmp/donkeybox-vbios.rom"
  (( i == 1 )) && [[ -n $gop ]] && extra=",romfile=$gop"
  args+=(-device "vfio-pci,host=${fns[$i]},bus=rp,addr=0x0.$i$extra")
done
# The built-in keyboard, so Windows Setup can be driven from the laptop itself.
kbd=$(hd_evdev | awk -F'\t' '$1 == "keyboard" {print $2}'); [[ -n $kbd ]] && args+=(-object "input-linux,id=k,evdev=$kbd,grab_all=on,repeat=on")
echo "QEMU: ${args[*]}"
t0=$SECONDS; qemu-system-x86_64 "${args[@]}"; qrc=$?
echo "QEMU ended after $((SECONDS - t0)) s (rc $qrc). Giving the Radeon back to Ubuntu (the screen comes back)."
hd_gpu_release "${fns[@]}"; rm -f "$vars"
dmesg | grep -iE 'vfio|amdgpu|AMD-Vi|DMAR' | tail -30
echo; echo "Saved: $OUT. Tell Claude what the screen showed: black / TianoCore logo / Windows Setup."
