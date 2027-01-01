#!/usr/bin/env bash
# Hardware hand-over on a fake sysfs (scripts/vm/hostdev.sh) and the QEMU arguments run-windows.sh / run-macos.sh build
# from it (stand-in QEMU in tests/stubs): GPU + audio to vfio-pci with the firmware's vBIOS, a shared IOMMU group
# refused, the laptop's own USB devices per guest, keyboard/TrackPoint/touchpad/lid found, the GPU reset loop capped.
#   bash tests/test-hostdev.sh
# shellcheck disable=SC2034  # rc and out are read inside the check strings
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
fails=0
# pipefail off inside a check: "... | grep -q" ends the pipe early, and the writer's SIGPIPE must not count as a
# failure (it did, now and then, on a busy machine)
check() { set +o pipefail; if eval "$2"; then echo "PASS $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; set -o pipefail; }
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
S=$t/sys
pci() { # pci ADDR VENDOR CLASS GROUP [DRIVER]
  local d=$S/bus/pci/devices/$1
  mkdir -p "$d" "$S/kernel/iommu_groups/$4/devices" "$S/bus/pci/drivers/vfio-pci"
  echo "$2" >"$d/vendor"; echo "$3" >"$d/class"; : >"$d/driver_override"; : >"$d/remove"
  ln -sfn "../../../../kernel/iommu_groups/$4" "$d/iommu_group"
  ln -sfn "../../../../bus/pci/devices/$1" "$S/kernel/iommu_groups/$4/devices/$1"
  if [[ -n ${5:-} ]]; then mkdir -p "$S/bus/pci/drivers/$5"; : >"$S/bus/pci/drivers/$5/unbind"; ln -sfn "../../drivers/$5" "$d/driver"; fi
}
mkdir -p "$S/bus/pci" && : >"$S/bus/pci/drivers_probe" && : >"$S/bus/pci/rescan"
pci 0000:c4:00.0 0x1002 0x030000 10 amdgpu          # Radeon 860M
pci 0000:c4:00.1 0x1002 0x040300 11 snd_hda_intel   # its HDMI/DP audio
pci 0000:c4:00.6 0x1022 0x040300 12 snd_hda_intel   # HD Audio (speakers, headphone jack)
pci 0000:c4:00.5 0x1022 0x048000 15 snd_pci_ps      # audio coprocessor (ACP): the built-in microphones
pci 0000:c4:00.2 0x1022 0x108000 13 ccp             # PSP: never handed over
pci 0000:00:08.1 0x1022 0x060400 10                 # a bridge in the GPU's group is fine
pci 0000:c3:00.0 0x14c3 0x028000 14 mt7925e         # Wi-Fi: only with WIFI_DRIVER=yes (run-windows.sh), never by gpu-*
mkdir -p "$S/devices/platform/simple-framebuffer.0" "$S/bus/platform/drivers/simple-framebuffer" && : >"$S/bus/platform/drivers/simple-framebuffer/unbind"
ln -s ../../../../devices/platform/simple-framebuffer.0 "$S/bus/platform/drivers/simple-framebuffer/simple-framebuffer.0"
mkdir -p "$S/class/vtconsole/vtcon1"; echo "(M) frame buffer device" >"$S/class/vtconsole/vtcon1/name"; echo 1 >"$S/class/vtconsole/vtcon1/bind"
export DBX_SYS=$S DBX_DEV=$t/dev DBX_SYS_FAKE=1 DBX_RESET_WAIT=0
hd() { bash scripts/vm/hostdev.sh "$@" 2>>"$t/hd.err"; }

out=$(hd gpu-find)
check "GPU found with its audio functions and the microphones' ACP, nothing else" '[[ $out == $'"'"'0000:c4:00.0\n0000:c4:00.1\n0000:c4:00.5\n0000:c4:00.6'"'"' ]]'
# shellcheck disable=SC2086
hd gpu-bind $out; rc=$?
check "bound to vfio-pci (driver_override set, old driver unbound)" '(( rc == 0 )) && [[ $(readlink $S/bus/pci/devices/0000:c4:00.0/driver) == */vfio-pci && $(cat $S/bus/pci/devices/0000:c4:00.0/driver_override) == vfio-pci && $(cat $S/bus/pci/drivers/amdgpu/unbind) == 0000:c4:00.0 ]]'
check "  the firmware's boot screen (simpledrm/efifb) let go first" 'grep -q simple-framebuffer.0 $S/bus/platform/drivers/simple-framebuffer/unbind'
check "  ...and the text console let go of it" '[[ $(cat $S/class/vtconsole/vtcon1/bind) == 0 ]]'
check "  the Wi-Fi card and the PSP are untouched" '[[ $(readlink $S/bus/pci/devices/0000:c3:00.0/driver) == */mt7925e && $(readlink $S/bus/pci/devices/0000:c4:00.2/driver) == */ccp ]]'
# shellcheck disable=SC2086
hd gpu-release $out
check "  the text console is back on the screen (launcher messages can be read)" '[[ $(cat $S/class/vtconsole/vtcon1/bind) == 1 ]]'
check "released: back to the host, override cleared" '[[ ! -e $S/bus/pci/devices/0000:c4:00.0/driver && -z $(tr -d "\n" <$S/bus/pci/devices/0000:c4:00.0/driver_override) ]]'
ln -sfn ../../../../bus/pci/devices/0000:c4:00.2 "$S/kernel/iommu_groups/10/devices/0000:c4:00.2"
out=$(hd gpu-find); rc=$?
check "GPU sharing its IOMMU group with another device is refused (fallback to the virtual screen)" '(( rc != 0 )) && grep -q "shares its IOMMU group" $t/hd.err'
rm "$S/kernel/iommu_groups/10/devices/0000:c4:00.2"
ln -sfn ../../../../bus/pci/devices/0000:c4:00.2 "$S/kernel/iommu_groups/12/devices/0000:c4:00.2"
out=$(hd gpu-find)
check "audio sharing its group with the PSP stays with the host; GPU, HDMI audio, mics still go" '[[ $out == $'"'"'0000:c4:00.0\n0000:c4:00.1\n0000:c4:00.5'"'"' ]]'
rm "$S/kernel/iommu_groups/12/devices/0000:c4:00.2"

usb() { # usb NAME VID PID REMOVABLE DEVCLASS IFCLASS
  local d=$S/bus/usb/devices/$1; mkdir -p "$d/$1:1.0"
  echo "$2" >"$d/idVendor"; echo "$3" >"$d/idProduct"; echo "$4" >"$d/removable"; echo "$5" >"$d/bDeviceClass"; echo "$6" >"$d/$1:1.0/bInterfaceClass"
}
usb 1-1 27c6 6594 fixed 00 ff    # Goodix fingerprint
usb 1-2 04f2 b7e1 fixed ef 0e    # camera (UVC)
usb 1-3 0e8d 0717 fixed e0 e0    # MediaTek Bluetooth
usb 1-4 0bda 5411 fixed 09 09    # internal hub
usb 3-1 0781 5583 removable 00 08   # a USB stick in an outside port: hot-plug's job, not this list
check "Windows gets fingerprint, camera, Bluetooth (not hubs, not outside ports)" '[[ $(hd usb-internal windows | cut -f1 | sort | tr "\n" " ") == "04f2:b7e1 0e8d:0717 27c6:6594 " ]]'
check "macOS gets the camera only" '[[ $(hd usb-internal macos | cut -f1) == 04f2:b7e1 ]]'
# The port flags, as nobody has read them on this laptop yet: the kind decides unless a flag says "outside port".
rm -rf "$S/bus/usb/devices"/*
usb 1-1 27c6 6594 unknown 00 ff                                   # fingerprint, flags silent
usb 1-2 04f2 b7e1 unknown ef 0e; mkdir -p "$S/bus/usb/devices/1-2/port"; echo hardwired >"$S/bus/usb/devices/1-2/port/connect_type"
usb 1-3 0e8d 0717 removable e0 e0                                  # Bluetooth the firmware calls removable
usb 3-2 046d 0825 unknown ef 0e; mkdir -p "$S/bus/usb/devices/3-2/port"; echo hotplug >"$S/bus/usb/devices/3-2/port/connect_type"
usb 3-1 0781 5583 fixed 00 08                                      # a USB stick on a port the firmware calls fixed
out=$(hd usb-internal windows)
check "flags silent: the fingerprint reader is built in by its kind" '[[ $out == *"27c6:6594	fingerprint	built in by kind"* ]]'
check "connect_type=hardwired alone is enough (camera)" '[[ $out == *"04f2:b7e1	camera	built in (removable=unknown, connect_type=hardwired)"* ]]'
check "a flag saying outside port overrules the kind (Bluetooth removable, webcam on a hotplug port)" '[[ $out != *0e8d:0717* && $out != *046d:0825* ]]'
check "a USB stick on a 'fixed' port is never built in (it isn't a built-in kind): hot-plug passes it" '[[ $out != *0781* ]]'
check "usb-internal all lists every built-in one for hot-plug to leave alone" '[[ $(hd usb-internal all | cut -f1 | sort | tr "\n" " ") == "04f2:b7e1 27c6:6594 " ]]'
rm -rf "$S/bus/usb/devices"/*   # back to the laptop as the rest of this test expects
usb 1-1 27c6 6594 fixed 00 ff; usb 1-2 04f2 b7e1 fixed ef 0e; usb 1-3 0e8d 0717 fixed e0 e0; usb 1-4 0bda 5411 fixed 09 09
usb 3-1 0781 5583 removable 00 08


ev() { mkdir -p "$S/class/input/$1/device"; echo "$2" >"$S/class/input/$1/device/name"; }
ev event0 "Lid Switch"; ev event1 "Power Button"; ev event3 "AT Translated Set 2 keyboard"
ev event7 "ELAN0678:00 04F3:3195 Touchpad"; ev event8 "TPPS/2 Elan TrackPoint"
ev event9 "ELAN901C:00 04F3:2C4E"; ev event20 "Video Bus"; ev event21 "ThinkPad Extra Buttons"
out=$(hd evdev)
check "touch screen, brightness keys (Video Bus) and the ThinkPad extra buttons found" '[[ $out == *"touchscreen	$t/dev/input/event9"* && $out == *"hotkeys	$t/dev/input/event20"* && $out == *"hotkeys	$t/dev/input/event21"* ]]'

check "keyboard, touchpad, TrackPoint and lid found (power button stays with the launcher)" '[[ $out == *"keyboard	$t/dev/input/event3"* && $out == *"touchpad	$t/dev/input/event7"* && $out == *"trackpoint	$t/dev/input/event8"* && $out == *"lid	$t/dev/input/event0"* && $out != *event1* ]]'

# A VFCT table with one small ROM (see tests/test_handover.py for the format).
mkdir -p "$S/firmware/acpi/tables"
python3 -I - "$S/firmware/acpi/tables/VFCT" <<'PY'
import struct, sys
rom = b"\x55\xaa" + bytes(1022)
hdr = struct.pack("<IIIHHHHII", 0xc4, 0, 0, 0x1002, 0x150e, 0, 0, 0, len(rom))
body = bytes(16) + struct.pack("<II", 76, 0) + bytes(16)
open(sys.argv[1], "wb").write(b"VFCT" + struct.pack("<I", 76 + len(hdr) + len(rom)) + bytes(28) + body + hdr + rom)
PY

# run-windows.sh with the stand-ins: what QEMU is asked for.
mkdir -p "$t/win/gpu"; : >"$t/win/OVMF_VARS.fd"; : >"$t/win/gpu/gop.rom"
cat >"$t/win/vm.conf" <<CONF
VCPUS=4 MEM=8G OVMF_CODE=$t/OVMF_CODE.fd DISK=$t/disk.img
BIOS_VENDOR=LENOVO BIOS_VERSION=1 BIOS_DATE=01/01/2026 SYS_VENDOR=LENOVO SYS_PRODUCT=P SYS_VERSION=1 SYS_SERIAL=S
SYS_UUID=00000000-0000-0000-0000-000000000000 SYS_SKU=K SYS_FAMILY=F
CONF
win() { : >"$t/qemu.log"
  DBX_RUN=$t/run STUB_MODE=ok STUB_LOG=$t/qemu.log DONKEYBOX_WIN_STATE=$t/win PATH=$PWD/tests/stubs:$PATH \
    timeout 120 bash scripts/vm/run-windows.sh "$@" >"$t/out" 2>&1; }
win --fullscreen --gpu 0000:c4:00.0,0000:c4:00.1,0000:c4:00.6; rc=$?; q=$(cat "$t/qemu.log"); cp "$t/out" "$t/out.gpu"
check "launcher + GPU: Radeon with the firmware's vBIOS, GOP on its audio, other audio alongside" '[[ $q == *"vfio-pci,host=0000:c4:00.0,bus=dbxgpurp,addr=0x0.0,multifunction=on,romfile=$t/run/vbios.rom"* && $q == *"vfio-pci,host=0000:c4:00.1,bus=dbxgpurp,addr=0x0.1,romfile=$t/win/gpu/gop.rom"* && $q == *"vfio-pci,host=0000:c4:00.6,bus=dbxgpurp,addr=0x0.2"* ]] && cmp -s <(head -c2 $t/run/vbios.rom) <(printf "\x55\xaa")'
check "  no virtual screen, -no-reboot (GPU reset workaround)" '[[ $q == *"-vga none -display none -no-reboot"* && $q != *virtio-vga* ]]'
check "  built-in keyboard and TrackPoint grabbed by QEMU (input-linux)" '[[ $q == *"input-linux,id=dbxkbd,evdev=$t/dev/input/event3,grab_all=on,repeat=on"* && $q == *"input-linux,id=dbxtp,evdev=$t/dev/input/event8"* ]]'
check "  fingerprint, camera and Bluetooth passed by vendor:product" '[[ $q == *"usb-host,bus=dbxxhci.0,vendorid=0x27c6,productid=0x6594"* && $q == *"vendorid=0x04f2,productid=0xb7e1"* && $q == *"vendorid=0x0e8d,productid=0x0717"* ]]'
check "  sleep/hibernate on (S3, S4) and the guest agent channel" '[[ $q == *"ICH9-LPC.disable_s3=0"* && $q == *"ICH9-LPC.disable_s4=0"* && $q == *"name=org.qemu.guest_agent.0"* ]]'
check "  QEMU's exit code comes back (0)" '(( rc == 0 ))'
out=$(hd wifi-find)
check "Wi-Fi card found (alone in its IOMMU group)" '[[ $out == 0000:c3:00.0 ]]'
win --fullscreen; q=$(cat "$t/qemu.log")
check "Windows without its Wi-Fi driver: the card stays with the launcher, virtual network" '[[ $q != *"host=0000:c3:00.0"* && $q == *"user,model=virtio-net-pci"* ]]'
echo "WIFI_DRIVER=yes" >>"$t/win/vm.conf"
win --fullscreen; q=$(cat "$t/qemu.log")
check "Windows with its Wi-Fi driver, from the launcher: the card is Windows' own, no virtual network" '[[ $q == *"vfio-pci,host=0000:c3:00.0"* && $q == *"-nic none"* && $q != *virtio-net-pci* && $(readlink $S/bus/pci/devices/0000:c3:00.0/driver) == */vfio-pci ]]'
win; q=$(cat "$t/qemu.log")
check "  from the Ubuntu desktop: never (Ubuntu keeps its Wi-Fi)" '[[ $q != *"host=0000:c3:00.0"* && $q == *virtio-net-pci* ]]'
echo "WIFI_PASSTHROUGH=no" >>"$t/win/vm.conf"; rm -f "$S/bus/pci/devices/0000:c3:00.0/driver"; ln -sfn ../../drivers/mt7925e "$S/bus/pci/devices/0000:c3:00.0/driver"
win --fullscreen; q=$(cat "$t/qemu.log")
check "  WIFI_PASSTHROUGH=no keeps it with the launcher" '[[ $q != *"host=0000:c3:00.0"* ]]'
sed -i '/^WIFI_/d' "$t/win/vm.conf"
ln -sfn ../../../../bus/pci/devices/0000:c4:00.2 "$S/kernel/iommu_groups/14/devices/0000:c4:00.2"
out=$(hd wifi-find); rc=$?
check "Wi-Fi sharing its IOMMU group (with the PSP) is never handed over" '(( rc != 0 ))'
rm "$S/kernel/iommu_groups/14/devices/0000:c4:00.2"
win --fullscreen; q=$(cat "$t/qemu.log")
check "launcher without GPU: virtual screen, input and USB still handed over" '[[ $q == *virtio-vga* && $q == *"full-screen=on"* && $q != *vfio-pci* && $q == *dbxkbd* && $q == *"vendorid=0x27c6"* ]]'
win; q=$(cat "$t/qemu.log")
check "Ubuntu desktop: window, no keyboard grab, no laptop devices, no GPU" '[[ $q == *virtio-vga* && $q != *input-linux* && $q != *usb-host* && $q != *vfio* ]]'
echo guest-reset >"$t/win/last-shutdown"   # the stand-in QEMU has no hand-over socket, so this stays: every run "restarts"
win --fullscreen --gpu 0000:c4:00.0,0000:c4:00.1; rc=$?
check "Windows restart with the GPU: GPU reset + fresh QEMU, at most 5 in a row" '[[ $(wc -l <"$t/qemu.log") == 6 ]] && grep -q "resetting the GPU and starting Windows again (restart 5)" "$t/out" && ! grep -q "restart 6" "$t/out"'
check "  the reset took the GPU off the bus and rescanned" '[[ $(cat $S/bus/pci/devices/0000:c4:00.0/remove) == 1 && $(cat $S/bus/pci/rescan) == 1 ]]'
rm -f "$t/win/last-shutdown"

# macOS: same input and USB, no GPU ever.
mkdir -p "$t/mac/OSX-KVM/OpenCore"
printf 'VCPUS=4 MEM=8G DISK=%s MAC_CPU=Haswell-noTSX OVMF_CODE=x\n' "$t/mac.img" >"$t/mac/vm.conf"
mkdir -p "$t/stubs2"; printf '#!/bin/sh\necho "$@" >>"%s"\nsleep 0.3\n' "$t/qemu.log" >"$t/stubs2/qemu-system-x86_64"; chmod +x "$t/stubs2/qemu-system-x86_64"
: >"$t/qemu.log"; sed "s|^echo 1 >/sys/module/kvm/parameters/ignore_msrs|: |; s|/etc/modprobe.d/donkeybox-kvm.conf|$t/kvm.conf|g" scripts/vm/run-macos.sh >scripts/vm/.run-macos-test.sh
DONKEYBOX_MAC_STATE=$t/mac PATH=$t/stubs2:$PATH timeout 60 bash scripts/vm/.run-macos-test.sh --fullscreen >"$t/out" 2>&1; rc=$?
rm -f scripts/vm/.run-macos-test.sh; q=$(cat "$t/qemu.log")
check "macOS launcher: keyboard/TrackPoint grabbed, camera passed, no fingerprint, no GPU" '(( rc == 0 )) && [[ $q == *dbxkbd* && $q == *"vendorid=0x04f2,productid=0xb7e1"* && $q != *0x27c6* && $q != *vfio* && $q == *"qemu-xhci,id=dbxxhci"* ]]'

if (( fails == 0 )); then echo "All passed"; else echo "$fails failed"; cat "$t/hd.err"; tail -5 "$t/out.gpu"; exit 1; fi
