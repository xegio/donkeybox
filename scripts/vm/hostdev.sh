#!/usr/bin/env bash
# DonkeyBox hardware hand-over: the laptop's own devices to the Windows/macOS guest.
# Sourced by run-windows.sh, run-macos.sh and donkeybox-launch; also a small command line for the launcher and tests:
#   hostdev.sh gpu-find               the iGPU and the audio functions that go with it (PCI addresses, one per line)
#   hostdev.sh gpu-bind  ADDR...      hand them to vfio-pci (frees the boot framebuffer first)
#   hostdev.sh gpu-release ADDR...    give them back to the host (amdgpu), so a screen comes back
#   hostdev.sh gpu-reset ADDR...      remove + rescan (the AMD iGPU reset workaround), then bind to vfio-pci again
#   hostdev.sh usb-internal GUEST     the laptop's own USB devices that GUEST (windows|macos) gets, as vendor:product
#   hostdev.sh evdev                  the built-in keyboard, touchpad, lid switch (name<TAB>/dev/input/eventN)
# Everything reads $DBX_SYS (default /sys) and $DBX_DEV (default /dev), so the tests run it on a fake sysfs.
# Security (docs/launcher-vm-design.md): only what the guest needs. Never a disk controller, never the Wi-Fi card
# (the launcher and its virtual network need it), never the NVMe the Ubuntu partition is on.
DBX_SYS=${DBX_SYS:-/sys}
DBX_DEV=${DBX_DEV:-/dev}
hd_log() { echo "hostdev: $*" >&2; }
hd_rd() { local v; v=$(cat "$1" 2>/dev/null) || return 1; echo "$v"; }

# --- GPU ------------------------------------------------------------------------------------------------------------
# The AMD display function (class 0x03xxxx, vendor 0x1002), then every audio function (class 0x0403) in the same slot:
# the HDMI/DP audio (.1) and, on Strix Point, the HD Audio controller with the speakers and headphone jack. A function
# that shares an IOMMU group with anything else (other than PCI bridges) is left out; the GPU itself then fails.
hd_gpu_find() {
  local d g="" slot cls
  for d in "$DBX_SYS"/bus/pci/devices/*; do
    [[ $(hd_rd "$d/vendor") == 0x1002 ]] || continue
    cls=$(hd_rd "$d/class"); [[ $cls == 0x03* ]] || continue
    g=${d##*/}; break
  done
  [[ -n $g ]] || { hd_log "no AMD GPU found"; return 1; }
  hd_group_clean "$g" || { hd_log "GPU $g shares its IOMMU group with other devices: can't hand it over"; return 1; }
  echo "$g"
  slot=${g%.*}
  for d in "$DBX_SYS"/bus/pci/devices/"$slot".*; do
    [[ ${d##*/} == "$g" ]] && continue
    # 0x0403: HDMI audio and the HD Audio chip; 0x0480: AMD's audio coprocessor (ACP), the built-in microphones
    [[ $(hd_rd "$d/class") == 0x0403* || ( $(hd_rd "$d/class") == 0x0480* && $(hd_rd "$d/vendor") == 0x1022 ) ]] || continue
    if hd_group_clean "${d##*/}"; then echo "${d##*/}"; else hd_log "audio ${d##*/} shares its IOMMU group: left with the host"; fi
  done
}
# IOMMU group of ADDR holds only ADDR's own slot functions we pass, or bridges. No group at all = no IOMMU.
hd_group_clean() {
  local a=$1 grp m cls
  grp=$(readlink -f "$DBX_SYS/bus/pci/devices/$a/iommu_group" 2>/dev/null) || return 1
  [[ -d $grp/devices ]] || return 1
  for m in "$grp"/devices/*; do
    m=${m##*/}; [[ $m == "$a" ]] && continue
    cls=$(hd_rd "$DBX_SYS/bus/pci/devices/$m/class")
    [[ $cls == 0x0604* ]] && continue                                      # PCI bridge
    [[ ${m%.*} == "${a%.*}" && ( $cls == 0x03* || $cls == 0x0403* || $cls == 0x0480* ) ]] && continue   # the GPU's own display/audio/mics
    return 1
  done
}
hd_driver() { local l; l=$(readlink "$DBX_SYS/bus/pci/devices/$1/driver" 2>/dev/null) || return 0; echo "${l##*/}"; }

# Free the screen the firmware set up (simpledrm / efifb) so nothing on the host touches the GPU's memory any more.
# After this the launcher has no screen until the guest lights the panel (or gpu-release brings amdgpu back).
hd_fb_release() {
  local c d
  for c in "$DBX_SYS"/class/vtconsole/vtcon*; do
    [[ $(hd_rd "$c/name") == *"frame buffer"* ]] && echo 0 >"$c/bind" 2>/dev/null
  done
  for d in simple-framebuffer efi-framebuffer simpledrm; do
    for c in "$DBX_SYS"/bus/platform/drivers/"$d"/*; do
      [[ -L $c && ${c##*/} != module ]] && echo "${c##*/}" >"$DBX_SYS/bus/platform/drivers/$d/unbind" 2>/dev/null
    done
  done
  return 0
}

# The text console back on the screen, once amdgpu has it again (the launcher's messages, the recovery prompt).
hd_fb_restore() {
  local c
  [[ -n ${DBX_SYS_FAKE:-} ]] || for _ in $(seq 25); do compgen -G "$DBX_SYS/class/graphics/fb*" >/dev/null && break; sleep 0.2; done
  for c in "$DBX_SYS"/class/vtconsole/vtcon*; do
    [[ $(hd_rd "$c/name") == *"frame buffer"* ]] && echo 1 >"$c/bind" 2>/dev/null
  done
  [[ -n ${DBX_SYS_FAKE:-} ]] || chvt 1 2>/dev/null || true
  return 0
}

hd_gpu_bind() { [[ $# -gt 0 ]] || return 1; hd_fb_release; hd_pci_bind "$@"; }
hd_pci_bind() {   # hand PCI functions to vfio-pci (the GPU, the Wi-Fi card)
  local a cur
  [[ $# -gt 0 ]] || return 1
  [[ -n ${DBX_SYS_FAKE:-} ]] || modprobe vfio-pci 2>/dev/null || { hd_log "no vfio-pci module"; return 1; }
  for a in "$@"; do
    cur=$(hd_driver "$a")
    [[ $cur == vfio-pci ]] && continue
    echo vfio-pci >"$DBX_SYS/bus/pci/devices/$a/driver_override" || return 1
    [[ -n $cur ]] && { echo "$a" >"$DBX_SYS/bus/pci/devices/$a/driver/unbind" || return 1; }
    echo "$a" >"$DBX_SYS/bus/pci/drivers_probe" 2>/dev/null || true
    [[ -n ${DBX_SYS_FAKE:-} ]] && ln -sfn ../../drivers/vfio-pci "$DBX_SYS/bus/pci/devices/$a/driver"   # tests: the "kernel" binds
    [[ $(hd_driver "$a") == vfio-pci ]] || { hd_log "$a did not bind to vfio-pci (driver: $(hd_driver "$a"))"; return 1; }
    hd_log "$a handed to vfio-pci${cur:+ (was $cur)}"
  done
}

hd_gpu_release() {
  local a
  for a in "$@"; do
    [[ $(hd_driver "$a") == vfio-pci ]] && echo "$a" >"$DBX_SYS/bus/pci/drivers/vfio-pci/unbind" 2>/dev/null
    [[ -n ${DBX_SYS_FAKE:-} ]] && rm -f "$DBX_SYS/bus/pci/devices/$a/driver"
    echo >"$DBX_SYS/bus/pci/devices/$a/driver_override" 2>/dev/null
  done
  [[ -n ${DBX_SYS_FAKE:-} ]] || modprobe amdgpu 2>/dev/null || true   # blacklisted in the launcher: load it by hand
  for a in "$@"; do echo "$a" >"$DBX_SYS/bus/pci/drivers_probe" 2>/dev/null || true; done
  hd_fb_restore
  hd_log "GPU given back to the host: $*"
}

# AMD iGPUs don't reset cleanly for a second VM start (no FLR). Same trick as the 890M guides: drop the device from the
# PCI bus and rescan, so it comes back as fresh as the kernel can make it, then hand it to vfio-pci again.
hd_gpu_reset() {
  local a
  for a in "$@"; do echo 1 >"$DBX_SYS/bus/pci/devices/$a/remove" 2>/dev/null || true; done
  sleep "${DBX_RESET_WAIT:-1}"
  echo 1 >"$DBX_SYS/bus/pci/rescan" 2>/dev/null || true
  for _ in $(seq 20); do [[ -e $DBX_SYS/bus/pci/devices/$1 ]] && break; sleep 0.2; done
  hd_gpu_bind "$@"
}

# The vBIOS, from the firmware's own ACPI VFCT table (that's where the 890M guides take it from too). Fresh at every
# boot, so a BIOS update can never leave an old copy behind. Prints the ROM's path.
hd_vbios() {
  local out=${1:-/run/donkeybox/vbios.rom} t="$DBX_SYS/firmware/acpi/tables/VFCT"
  [[ -r $t ]] || { hd_log "no VFCT table (no vBIOS from the firmware)"; return 1; }
  mkdir -p "${out%/*}"
  python3 -I "$(dirname "${BASH_SOURCE[0]}")/vfct-extract.py" "$t" "$out" >&2 || return 1
  echo "$out"
}

# --- USB ------------------------------------------------------------------------------------------------------------
# The laptop's own USB devices, by KIND: the fingerprint reader (Goodix 27c6), cameras (incl. the IR face camera:
# a video interface, 0e) and Bluetooth (class e0). The firmware's port flags (removable, port/connect_type) only
# overrule the kind when they clearly say "outside port" (removable / hotplug): nobody has read them on this laptop
# yet (handover-check.sh step 1 records them), so flags that are missing or unknown leave it to the kind. Anything
# else plugged in goes through hot-plug (handover.py), whatever its flags say.
# Prints "VID:PID <tab> kind <tab> why"; GUEST windows = all kinds, macos = cameras only, all = every internal one
# (run-*.sh tell hot-plug to leave those alone). USB_INTERNAL in vm.conf overrides the list.
hd_usb_internal() {
  local guest=$1 d cls vid pid ifc want rem ct why
  for d in "$DBX_SYS"/bus/usb/devices/*; do
    [[ -f $d/idVendor && ${d##*/} != usb* ]] || continue
    vid=$(hd_rd "$d/idVendor"); pid=$(hd_rd "$d/idProduct"); cls=$(hd_rd "$d/bDeviceClass")
    [[ $cls == 09 ]] && continue                          # hubs stay
    ifc=$(cat "$d"/*:*/bInterfaceClass 2>/dev/null | sort -u | tr '\n' ' ')
    want=""
    if [[ $vid == 27c6 ]]; then want=fingerprint
    elif [[ " $ifc" == *" 0e "* ]]; then want=camera
    elif [[ $cls == e0 || " $ifc" == *" e0 "* ]]; then want=bluetooth
    fi
    [[ -n $want ]] || continue
    rem=$(hd_rd "$d/removable"); ct=$(hd_rd "$d/port/connect_type")
    if [[ $rem == fixed || $ct == hardwired ]]; then why="built in (removable=${rem:-none}, connect_type=${ct:-none})"
    elif [[ $rem == removable || $ct == hotplug ]]; then continue   # an outside port says so: hot-plug's job
    else why="built in by kind (removable=${rem:-none}, connect_type=${ct:-none})"; fi
    case $guest:$want in
      all:*|windows:fingerprint|windows:camera|windows:bluetooth|macos:camera) printf '%s:%s\t%s\t%s\n' "$vid" "$pid" "$want" "$why" ;;
    esac
  done
}

# --- Wi-Fi ----------------------------------------------------------------------------------------------------------
# The Wi-Fi card (PCI class 0x0280, the MediaTek MT7925 on this laptop), when it is alone in its IOMMU group. Beast
# (Dec 31): "Everything should be handed to the guest as if it's the guest's own." Windows only (macOS has no driver).
hd_wifi_find() {
  local d a
  for d in "$DBX_SYS"/bus/pci/devices/*; do
    [[ $(hd_rd "$d/class") == 0x0280* ]] || continue
    a=${d##*/}
    if hd_group_clean "$a"; then echo "$a"; return 0; fi
    hd_log "Wi-Fi $a shares its IOMMU group with other devices: stays with the launcher"
  done
  return 1
}

# --- evdev ----------------------------------------------------------------------------------------------------------
# Built-in keyboard (PS/2 through the embedded controller), touchpad + TrackPoint (I2C HID: not passable as a device,
# forwarded as events instead), lid switch.
hd_evdev() {
  local e n
  for e in "$DBX_SYS"/class/input/event*; do
    n=$(hd_rd "$e/device/name") || continue
    case $n in
      "AT Translated Set 2 keyboard") printf 'keyboard\t%s\n' "$DBX_DEV/input/${e##*/}" ;;
      *[Tt]ouchpad*)                  printf 'touchpad\t%s\n' "$DBX_DEV/input/${e##*/}" ;;
      *[Tt]ouch[Ss]creen*|*Wacom*Finger*|*ELAN9*) printf 'touchscreen\t%s\n' "$DBX_DEV/input/${e##*/}" ;;
      *TrackPoint*|*[Pp]ointing\ [Ss]tick*) printf 'trackpoint\t%s\n' "$DBX_DEV/input/${e##*/}" ;;
      "Lid Switch")                   printf 'lid\t%s\n' "$DBX_DEV/input/${e##*/}" ;;
      "ThinkPad Extra Buttons"|"Video Bus") printf 'hotkeys\t%s\n' "$DBX_DEV/input/${e##*/}" ;;
    esac
  done
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  set -uo pipefail
  cmd=${1:-}; shift || true
  case $cmd in
    gpu-find) hd_gpu_find ;;
    gpu-bind) hd_gpu_bind "$@" ;;
    gpu-release) hd_gpu_release "$@" ;;
    gpu-reset) hd_gpu_reset "$@" ;;
    wifi-find) hd_wifi_find ;;
    vbios) hd_vbios "$@" ;;
    usb-internal) hd_usb_internal "${1:-windows}" ;;
    evdev) hd_evdev ;;
    *) sed -n '3,9p' "$0"; exit 2 ;;
  esac
fi
