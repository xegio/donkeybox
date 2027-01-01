#!/usr/bin/env bash
# shellcheck disable=SC2054  # commas are QEMU option syntax
# Run the Windows 11 VM. UNTESTED on the real ThinkPad.
# Usage: run-windows.sh [--fullscreen [--gpu PCI,PCI...]] [--install WIN.iso VIRTIO.iso | --fake]
# Config: /var/lib/donkeybox/win/vm.conf (written by donkeybox.sh). The Ubuntu desktop and the no-login launcher
# run this same definition.
# Hardware hand-over (hostdev.sh, handover.py):
#   launcher (--fullscreen): the built-in keyboard, TrackPoint and touchpad, the lid, the fingerprint reader, cameras
#     and Bluetooth, and every USB device plugged in outside. With --gpu (the launcher bound the Radeon to vfio-pci
#     first): the GPU and its audio functions too, so Windows drives the laptop's own screen and speakers.
#   Ubuntu desktop: USB drives plugged in while Windows runs. The GPU stays with Ubuntu.
set -euo pipefail
ARGS0=("$@")
# --fullscreen (boot menu): the VM fills the screen like a native OS.
FULL=""; [[ ${1:-} == --fullscreen ]] && { FULL=",full-screen=on"; shift; }
# The shared volume (Dec 31): open already when the launcher starts a guest (donkeybox-launch). Handed over as a plain
# drive only while no one else has it: from the Ubuntu desktop, Ubuntu has it mounted at /srv/shared and keeps it.
SHARED=${DONKEYBOX_SHARED_DEV:-/dev/mapper/donkeybox-shared}
shared_free() { [[ -b $SHARED && -z $(losetup -j "$SHARED" -n 2>/dev/null) ]] && ! findmnt -rn -S "$SHARED" >/dev/null 2>&1; }
GPU=""; [[ ${1:-} == --gpu ]] && { GPU=$2; shift 2; }
STATE=${DONKEYBOX_WIN_STATE:-/var/lib/donkeybox/win}   # overridable for tests (tests/test-windows-watchdog.sh)
HERE=$(dirname "$(readlink -f "$0")")
# shellcheck source=/dev/null
source "$STATE/vm.conf"
# shellcheck source=hostdev.sh
source "$HERE/hostdev.sh"
exec 9>"$STATE/.lock"; flock -n 9 || { echo "Windows VM is already running." >&2; exit 1; }
# Hibernation guard (gap list item 10): a Windows that DonkeyBox hibernated wakes only on the same virtual hardware.
# gpu = launcher with the Radeon, virtual = launcher on the virtual screen, desktop = the Ubuntu desktop (no shared
# drive, no built-in devices). Started another way it would find devices gone that it had open. Exit 76 = refused.
MODE=desktop; [[ -n $FULL ]] && MODE=virtual; [[ -n $GPU ]] && MODE=gpu
if [[ ${1:-} != --install && -f $STATE/hibernated ]]; then
  HMODE=$(head -c 20 "$STATE/hibernated" | tr -cd 'a-z')
  if [[ -n $HMODE && $HMODE != unknown && $HMODE != "$MODE" && ${DONKEYBOX_IGNORE_HIBERNATE:-} != yes ]]; then
    case $HMODE in
      desktop) where="from the Ubuntu desktop" ;; gpu) where="from the boot menu, with the laptop's screen handed over" ;;
      *) where="from the boot menu, on the virtual screen" ;; esac
    echo "Windows is hibernated: it was saved while running $where. Start it $where to pick up where it left off." >&2
    echo "(DONKEYBOX_IGNORE_HIBERNATE=yes starts it anyway: Windows may then lose what it had open on the devices that are gone.)" >&2
    exit 76
  fi
fi

mkdir -p "$STATE/tpm"; rm -f "$STATE/swtpm.sock"   # a stale socket from an earlier try blocks swtpm
# 9>&-: swtpm must not inherit the lock. It outlives QEMU for a moment, and the frozen-boot retry below re-runs this
# script at once: an swtpm still holding fd 9 made that retry fail with "already running" (review M10).
swtpm socket --tpm2 --tpmstate dir="$STATE/tpm" \
  --ctrl type=unixio,path="$STATE/swtpm.sock" --daemon --terminate 9>&-
for _ in $(seq 20); do [[ -S $STATE/swtpm.sock ]] && break; sleep 0.2; done

# Nested inside another VM (practice runs): VirtualBox crashes on INVPCID from an inner guest, so hide it (and PCID).
# Any hypervisor counts: VirtualBox with its KVM interface reports "kvm", not "oracle". Bare metal = "none".
# Nested, Windows also gets no VT-x/AMD-V: its own hypervisor (VBS) three levels deep hung the whole Gamma host twice,
# both times mid Windows install (2026-12-15 21:32, 2026-12-16 06:33: hard freeze, no bug check).
NESTED_CPU=""; [[ $(systemd-detect-virt -v 2>/dev/null || true) =~ ^(none|)$ ]] || NESTED_CPU=",-invpcid,-pcid,-vmx,-svm"
# Hyper-V enlightenments (faster Windows). Second try after a stalled DVD boot (DONKEYBOX_WIN_TRY=2): without them.
HV=",hv_relaxed,hv_vapic,hv_spinlocks=0x1fff,hv_time,hv_vpindex,hv_synic,hv_stimer,hv_frequencies,hv_crash"
TRY=${DONKEYBOX_WIN_TRY:-1}
(( TRY >= 2 )) && HV=""
args=(
  -name windows,process=donkeybox-windows
  -machine q35,accel=kvm,smm=on
  -global driver=cfi.pflash01,property=secure,value=on
  -cpu "host$HV$NESTED_CPU"
  -smp "$VCPUS" -m "$MEM"
  -drive "if=pflash,format=raw,unit=0,readonly=on,file=$OVMF_CODE"
  -drive "if=pflash,format=raw,unit=1,file=$STATE/OVMF_VARS.fd"
  -chardev "socket,id=chrtpm,path=$STATE/swtpm.sock" -tpmdev emulator,id=tpm0,chardev=chrtpm -device tpm-tis,tpmdev=tpm0
  -drive "file=$DISK,if=none,id=d0,format=raw,cache=none,aio=native,discard=unmap"
  -device virtio-blk-pci,drive=d0,bootindex=0
  -device qemu-xhci,id=dbxxhci -device usb-tablet,id=dbxtablet
  -device usb-mouse,id=dbxmouse   # the touchpad's movements land here (handover.py)
  # Sleep and hibernation inside Windows (S3, S4), and its guest agent: the launcher asks Windows to sleep when the
  # lid closes and to hibernate when the battery is nearly empty.
  -global ICH9-LPC.disable_s3=0 -global ICH9-LPC.disable_s4=0
  -device virtio-serial-pci -chardev "socket,id=qga0,path=$STATE/qga.sock,server=on,wait=off"
  -device virtserialport,chardev=qga0,name=org.qemu.guest_agent.0
  -smbios "type=0,vendor=$BIOS_VENDOR,version=$BIOS_VERSION,date=$BIOS_DATE"
  -smbios "type=1,manufacturer=$SYS_VENDOR,product=$SYS_PRODUCT,version=$SYS_VERSION,serial=$SYS_SERIAL,uuid=$SYS_UUID,sku=$SYS_SKU,family=$SYS_FAMILY"
)
# Screen: the Radeon itself (launcher, --gpu), else QEMU's virtual one in a window.
if [[ -n $GPU ]]; then
  IFS=, read -r -a gpu_fns <<<"$GPU"
  vbios=$(hd_vbios "${DBX_RUN:-/run/donkeybox}/vbios.rom") || vbios=""   # from the firmware, fresh each boot
  args+=(-vga none -display none -no-reboot   # -no-reboot: a Windows restart comes back here (GPU reset, below)
         -device pcie-root-port,id=dbxgpurp,chassis=8,slot=8)
  for i in "${!gpu_fns[@]}"; do
    f=${gpu_fns[$i]} rom="" mf=""
    if (( i == 0 )); then mf=",multifunction=on"; [[ -n $vbios ]] && rom=",romfile=$vbios"
    elif (( i == 1 )) && [[ -f $STATE/gpu/gop.rom ]]; then rom=",romfile=$STATE/gpu/gop.rom"   # AMD GOP: the boot screen
    fi
    args+=(-device "vfio-pci,host=$f,bus=dbxgpurp,addr=0x0.$i$mf$rom")
  done
else
  args+=(-device virtio-vga -display "gtk,zoom-to-fit=on$FULL")
fi
# The laptop's own keyboard, TrackPoint and touchpad, straight to Windows (launcher only: on the desktop Ubuntu keeps
# them). Keyboard and TrackPoint: QEMU reads them itself (input-linux, grab: the host sees nothing). Touchpad:
# handover.py. Scroll Lock (Fn+K) hands the keyboard back to the host and again, a no-op here.
TOUCHPAD="" LID="" HOTKEYS="" TOUCHSCREEN=""
if [[ -n $FULL ]]; then
  while IFS=$'\t' read -r kind dev; do
    case $kind in
      keyboard) args+=(-object "input-linux,id=dbxkbd,evdev=$dev,grab_all=on,repeat=on,grab-toggle=scrolllock") ;;
      trackpoint) args+=(-object "input-linux,id=dbxtp,evdev=$dev") ;;
      touchpad) TOUCHPAD=$dev ;; lid) LID=$dev ;; hotkeys) HOTKEYS+=${HOTKEYS:+,}$dev ;; touchscreen) TOUCHSCREEN=$dev ;;
    esac
  done < <(hd_evdev)
  # The laptop's own USB devices: fingerprint reader (Windows Hello), cameras (incl. the IR face camera), Bluetooth.
  INTERNAL=${USB_INTERNAL:-$(hd_usb_internal windows | cut -f1 | sort -u | tr '\n' ',')}
  IFS=, read -r -a ids <<<"$INTERNAL"
  # Hot-plug leaves every built-in one alone (given here, or kept by the host), whatever the port flags say.
  SKIP_USB=${USB_INTERNAL:-$(hd_usb_internal all | cut -f1 | sort -u | tr '\n' ',')}
  for id in "${ids[@]}"; do [[ $id == *:* ]] && args+=(-device "usb-host,bus=dbxxhci.0,vendorid=0x${id%%:*},productid=0x${id##*:}"); done
fi
# The Wi-Fi card itself (Beast, Dec 31: everything handed over as the guest's own): Windows sees the real networks,
# joins new ones itself, and is the only one online (the launcher's own Wi-Fi stops; it needs none). Only from the
# launcher, only once Windows has the card's driver (WIFI_DRIVER=yes: this laptop's drivers went in at install), and
# never for an install or a stand-in. WIFI_PASSTHROUGH=no in vm.conf keeps the card with the launcher (virtual network).
WIFI=""
if [[ -n $FULL && ${1:-} != --install && ${1:-} != --fake && ${WIFI_PASSTHROUGH:-auto} != no ]] &&
   [[ ${WIFI_PASSTHROUGH:-auto} == yes || ${WIFI_DRIVER:-no} == yes ]]; then
  if WIFI=$(hd_wifi_find); then
    [[ -n ${DBX_SYS_FAKE:-} ]] || systemctl stop iwd 2>/dev/null || true   # the launcher's own Wi-Fi lets go
    if hd_pci_bind "$WIFI"; then args+=(-device "vfio-pci,host=$WIFI"); echo "Wi-Fi card $WIFI handed to Windows"
    else hd_gpu_release "$WIFI" >/dev/null 2>&1 || true; [[ -n ${DBX_SYS_FAKE:-} ]] || systemctl start iwd 2>/dev/null || true; WIFI=""
      echo "Wi-Fi card couldn't be handed over: Windows uses the virtual network"; fi
  else WIFI=""; fi
fi
# OEM key: pass the laptop's own MSDM table. Windows reads the key from it.
[[ -f $STATE/msdm.bin ]] && args+=(-acpitable "file=$STATE/msdm.bin")
# Sound: QEMU runs as root, so point it at the desktop user's PipeWire (Pulse) socket; Windows has a built-in HDA driver.
# hda-duplex: speakers and a microphone (the host's default input). With --gpu the real chips (mics included) are Windows'.
# Launcher: no PipeWire there, so straight to the sound card (ALSA). With --gpu, Windows has the sound chip itself.
PULSE=$(ls /run/user/*/pulse/native 2>/dev/null | head -1 || true)
if [[ -n $PULSE ]]; then args+=(-audiodev "pa,id=snd0,server=unix:$PULSE" -device ich9-intel-hda -device hda-duplex,audiodev=snd0)
elif [[ -n $FULL && -z $GPU && -e /dev/snd/controlC0 ]]; then args+=(-audiodev alsa,id=snd0 -device ich9-intel-hda -device hda-duplex,audiodev=snd0)
fi

# Disk boots first: empty on the first boot so the installer CD runs; once Windows is on the
# disk it wins, so the no-prompt installer can never start a second wipe-and-install loop.
# The install gets a network (an Intel e1000e NIC, driver built into Windows: with no NIC at all OOBE asked
# for Wi-Fi and stalled in run 19); the answer file keeps Windows Update off until the first logon.
# Normal runs get the VirtIO network.
if [[ ${1:-} == --fake ]]; then   # test run: stand-in guest (see fake_guest in donkeybox.sh)
  F=/var/lib/donkeybox/fake
  args=("${args[@]/,bootindex=0/}")   # -kernel already takes the first boot slot
  args+=(-nic none -kernel "$F/vmlinuz" -initrd "$F/initrd.gz" -append "console=tty0 quiet dbx_name=Windows")
elif [[ ${1:-} == --install ]]; then
  args+=(-nic user,model=e1000e   # Windows has this NIC's driver built in; updates are held off by the answer file
         -drive "file=$2,media=cdrom,if=none,id=cd0,readonly=on" -device ide-cd,drive=cd0,bus=ide.0,bootindex=1
         -drive "file=$3,media=cdrom,if=none,id=cd1,readonly=on" -device ide-cd,drive=cd1,bus=ide.1)
else
  if [[ -n $WIFI ]]; then args+=(-nic none)   # the card is Windows' own network; the launcher has none to share
  else args+=(-nic user,model=virtio-net-pci); fi
  # DonkeyBox Extras disc (ROM + Donkey Kong/Claude installers), read-only.
  [[ -f $STATE/extras.iso ]] && args+=(-drive "file=$STATE/extras.iso,media=cdrom,if=none,id=cdx,readonly=on" -device ide-cd,drive=cdx,bus=ide.2)
  if shared_free; then   # Windows has the VirtIO disk driver (installed with the guest tools)
    args+=(-drive "file=$SHARED,if=none,id=sh0,format=raw,cache=none,aio=native,discard=unmap" -device virtio-blk-pci,drive=sh0)
    say "Windows VM: the shared volume goes in as a drive"
  fi
fi
# Crash counter: hv_crash makes Windows report each real crash (blue screen) to QEMU with its stop code;
# planned restarts during setup report nothing, so they don't count. 3 crashes in one run = boot loop: stop.
CRASHLOG=$STATE/crash.log; rm -f "$CRASHLOG" "$STATE/bootloop"
args+=(-action panic=none -d guest_errors -D "$CRASHLOG")   # panic=none: Windows restarts itself after a crash
say() { echo "$*" >&2; [[ -n ${DBX_SERIAL:-} ]] && printf 'DBX %s INFO %s\n' "$(date +%T)" "$*" >"$DBX_SERIAL" 2>/dev/null || true; }   # log + test serial line
# Hardware speed-up: without KVM (or, nested, without the outer VM passing VT-x/AMD-V through) Windows crawls.
if [[ -r /dev/kvm && -w /dev/kvm ]]; then
  nest=$(cat /sys/module/kvm_intel/parameters/nested /sys/module/kvm_amd/parameters/nested 2>/dev/null | head -1 || true)
  say "Windows VM: KVM hardware speed-up on (kvm module nested=${nest:-n/a}, host: $(systemd-detect-virt 2>/dev/null || echo none))"
else
  say "Windows VM: NO KVM (/dev/kvm missing): no hardware speed-up, Windows will not install in reasonable time."
fi
QMP=$STATE/qmp.sock; rm -f "$QMP"; args+=(-qmp "unix:$QMP,server=on,wait=off")
HQMP=$STATE/qmp-handover.sock; rm -f "$HQMP" "$STATE/qga.sock"; args+=(-qmp "unix:$HQMP,server=on,wait=off")   # handover.py's own
# Launcher: the power button (donkeybox-launch). A file-style (unix) socket, never a network port: the guest's user-mode
# network reaches the host's 127.0.0.1 as 10.0.2.2, so a port there would let software in Windows drive its own VM
# (gap analysis item 6). tests/test-qmp-isolation.sh checks it.
PQMP=$STATE/qmp-power.sock; rm -f "$PQMP"; [[ -n $FULL ]] && args+=(-qmp "unix:$PQMP,server=on,wait=off")
# Stand-in guests only: no KVM (the cloud Secure Boot practice rig, tests/secureboot-vm) -> QEMU's own emulation.
# Slow but fine for the tiny stand-in; the real guests never get here (they need KVM).
if [[ ${1:-} == --fake ]] && [[ ! -w /dev/kvm ]]; then
  for i in "${!args[@]}"; do
    case ${args[$i]} in *accel=kvm*) args[i]=${args[$i]/accel=kvm/accel=tcg} ;; esac
    [[ $i -gt 0 && ${args[$((i - 1))]} == -cpu ]] && args[i]=max
  done
fi
qemu-system-x86_64 "${args[@]}" & QPID=$!
# The hand-over helper (USB hot-plug, touchpad, lid/sleep, low battery). Not during the install. Laptop sleep with the
# GPU handed over is off until the real-laptop test proves it (LID_HOST_SUSPEND=yes in vm.conf turns it on).
HPID=""; rm -f "$STATE/no-screen"
if [[ ${1:-} != --install ]]; then
  if [[ -n $FULL ]]; then usb=all; hs=yes; [[ -n $GPU ]] && hs=no; else usb=drives; hs=no; fi
  [[ ${LID_HOST_SUSPEND:-auto} =~ ^(yes|no)$ ]] && hs=$LID_HOST_SUSPEND
  [[ ${USB_HOTPLUG:-yes} == no ]] && usb=none
  # Lid closed where the laptop may not sleep (the Radeon handed over): Windows hibernates and the laptop powers off.
  lo=none; [[ -n $GPU && $hs == no ]] && lo=${LID_NO_SLEEP:-hibernate}
  python3 -I "$HERE/handover.py" --qmp "$HQMP" --state "$STATE" --guest windows --qga "$STATE/qga.sock" --usb "$usb" \
    --touchpad "$TOUCHPAD" --lid "$LID" --host-suspend "$hs" --battery-hibernate "${BATTERY_HIBERNATE:-5}" \
    --battery-warn "${BATTERY_WARN:-15}" --battery-wake "${BATTERY_WAKE_MIN:-30}" --lid-off "$lo" --mode "$MODE" \
    --hotkeys "$HOTKEYS" --touchscreen "$TOUCHSCREEN" --panel "$([[ -n $GPU ]] && echo guest || echo host)" \
    --internal "${SKIP_USB:-}" --screen-check "$([[ -n $GPU ]] && echo yes || echo no)" 2>>"$STATE/handover.log" & HPID=$!
fi
trap 'kill "$QPID" ${HPID:+"$HPID"} 2>/dev/null || true' EXIT INT TERM
seen=0; tick=0
# Every minute: what the VM has read and written (DVD and disk), so a slow boot shows as progress, not a freeze.
blockstats() {
  python3 -I - "$QMP" <<'PY' 2>/dev/null || true
import json, socket, sys
s = socket.socket(socket.AF_UNIX); s.settimeout(5); s.connect(sys.argv[1]); f = s.makefile("rw")
def cmd(c):
    f.write(json.dumps({"execute": c}) + "\n"); f.flush()
    while True:
        r = json.loads(f.readline())
        if "return" in r or "error" in r: return r.get("return")
f.readline(); cmd("qmp_capabilities")
out = []
for b in cmd("query-blockstats") or []:
    n, st = b.get("device") or b.get("qdev", "?"), b.get("stats", {})
    if st.get("rd_bytes") or st.get("wr_bytes"):
        out.append(f"{n} read {st['rd_bytes'] >> 20} MB, wrote {st['wr_bytes'] >> 20} MB")
print("; ".join(out) or "no disk activity yet")
PY
}
while kill -0 "$QPID" 2>/dev/null; do
  sleep 5; tick=$((tick + 1))
  if (( tick % 12 == 0 )); then
    act=$(blockstats); say "Windows VM activity (try $TRY): $act"
    # Install boot frozen: nothing new read from the DVD and nothing written to the disk for 15 minutes before
    # setup ever wrote a byte (run 22: the boot loader read 594 MB of WinPE in the first minute, then Windows hung
    # at the logo for 24 minutes; run 22 reached Windows Setup after 3.5 minutes with no new reads, since WinPE
    # runs from memory: so wait long). Restart the VM once with plainer CPU settings instead of waiting forever.
    rd=$(grep -o 'cd0 read [0-9]*' <<<"$act" | grep -o '[0-9]*$' || echo 0); rd=${rd:-0}
    wr=$(grep -oE '(^|; )d0 read [0-9]+ MB, wrote [0-9]+' <<<"$act" | grep -oE '[0-9]+$' || echo 0); wr=${wr:-0}
    if [[ $rd == "${last_rd:-x}" && $wr == 0 ]]; then still=$((${still:-0} + 1)); else still=0; fi; last_rd=$rd
    if [[ ${1:-} == --install ]] && (( still >= 15 && TRY < 2 )); then
      say "Windows VM: the install boot froze (DVD stuck at $rd MB read, nothing written to the disk for 15 minutes). Restarting it without the Hyper-V enlightenments."
      kill "$QPID" ${HPID:+"$HPID"} 2>/dev/null; wait "$QPID" 2>/dev/null || true; trap - EXIT INT TERM
      # swtpm ends when QEMU lets go of it: give it up to 10 s, or the new swtpm can't take the TPM state folder.
      for _ in $(seq 50); do pgrep -f "tpmstate dir=$STATE/tpm" >/dev/null || break; sleep 0.2; done
      DONKEYBOX_WIN_TRY=2 exec "$0" "$@"
    fi
  fi
  n=$(grep -c 'HV crash parameters' "$CRASHLOG" 2>/dev/null || true); n=${n:-0}
  while (( seen < n )); do
    seen=$((seen + 1)); code=$(grep 'HV crash parameters' "$CRASHLOG" | sed -n "${seen}p" | grep -o '0x[0-9a-fA-F]*' | head -1)
    echo "Windows crashed ($seen of 3), stop code ${code:-unknown}" >&2
  done
  if (( seen >= 3 )); then
    echo "${code:-unknown}" >"$STATE/bootloop"
    echo "Windows boot loop: crashed 3 times, last stop code ${code:-unknown}. Stopping the Windows VM." >&2
    kill "$QPID"; wait "$QPID" 2>/dev/null || true; exit 3
  fi
done
rc=0; wait "$QPID" || rc=$?
[[ -n $HPID ]] && { sleep 1; kill "$HPID" 2>/dev/null || true; }
# Black screen with the Radeon handed over (handover.py's check, or the power button pressed 3 times: the launcher):
# exit 75, and the launcher gives the GPU back and starts Windows on the virtual screen.
if [[ -n $GPU && -f $STATE/no-screen ]]; then
  say "Windows had no screen with the Radeon ($(head -1 "$STATE/no-screen")): back to the launcher for the virtual screen"
  exit 75
fi
# GPU reset workaround: with the Radeon handed over, a restart inside Windows ends QEMU (-no-reboot) instead of
# resetting the GPU in place, which AMD iGPUs don't survive. Take the GPU off the PCI bus and back (hostdev.sh
# gpu-reset), then start Windows again with a fresh QEMU: the vBIOS runs again like at power-on. At most 5 in a row.
if [[ -n $GPU && $(cat "$STATE/last-shutdown" 2>/dev/null) == guest-reset ]]; then
  n=$(( ${DONKEYBOX_GPU_RESTARTS:-0} + 1 ))
  if (( n <= 5 )); then
    say "Windows restarted: resetting the GPU and starting Windows again (restart $n)"
    trap - EXIT INT TERM
    for _ in $(seq 50); do pgrep -f "tpmstate dir=$STATE/tpm" >/dev/null || break; sleep 0.2; done
    hd_gpu_reset "${gpu_fns[@]}" >&2 || { say "GPU reset failed: Windows can't get the screen back. Powering off."; exit 4; }
    DONKEYBOX_GPU_RESTARTS=$n exec "$0" "${ARGS0[@]}"
  fi
fi
exit "$rc"
