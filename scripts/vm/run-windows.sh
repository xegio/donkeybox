#!/usr/bin/env bash
# shellcheck disable=SC2054  # commas are QEMU option syntax
# Run the Windows 11 VM. UNTESTED on the real ThinkPad.
# Usage: run-windows.sh [--install WIN.iso VIRTIO.iso | --fake]
# Config: /var/lib/donkeybox/win/vm.conf (written by donkeybox.sh). Same definition is meant
# to be used later by the no-login launcher.
set -euo pipefail
# --fullscreen (boot menu): the VM fills the screen like a native OS.
FULL=""; [[ ${1:-} == --fullscreen ]] && { FULL=",full-screen=on"; shift; }
STATE=${DONKEYBOX_WIN_STATE:-/var/lib/donkeybox/win}   # overridable for tests (tests/test-windows-watchdog.sh)
# shellcheck source=/dev/null
source "$STATE/vm.conf"
exec 9>"$STATE/.lock"; flock -n 9 || { echo "Windows VM is already running." >&2; exit 1; }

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
  -device virtio-vga -display "gtk,zoom-to-fit=on$FULL"
  -device qemu-xhci -device usb-tablet
  -smbios "type=0,vendor=$BIOS_VENDOR,version=$BIOS_VERSION,date=$BIOS_DATE"
  -smbios "type=1,manufacturer=$SYS_VENDOR,product=$SYS_PRODUCT,version=$SYS_VERSION,serial=$SYS_SERIAL,uuid=$SYS_UUID,sku=$SYS_SKU,family=$SYS_FAMILY"
)
# OEM key: pass the laptop's own MSDM table. Windows reads the key from it.
[[ -f $STATE/msdm.bin ]] && args+=(-acpitable "file=$STATE/msdm.bin")
# Sound: QEMU runs as root, so point it at the desktop user's PipeWire (Pulse) socket; Windows has a built-in HDA driver.
PULSE=$(ls /run/user/*/pulse/native 2>/dev/null | head -1 || true)
[[ -n $PULSE ]] && args+=(-audiodev "pa,id=snd0,server=unix:$PULSE" -device ich9-intel-hda -device hda-output,audiodev=snd0)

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
  args+=(-nic user,model=virtio-net-pci)
  # DonkeyBox Extras disc (ROM + Donkey Kong/Claude installers), read-only.
  [[ -f $STATE/extras.iso ]] && args+=(-drive "file=$STATE/extras.iso,media=cdrom,if=none,id=cdx,readonly=on" -device ide-cd,drive=cdx,bus=ide.2)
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
[[ -n $FULL ]] && args+=(-qmp "tcp:127.0.0.1:4444,server=on,wait=off")   # launcher: the power button (donkeybox-launch)
# Stand-in guests only: no KVM (the cloud Secure Boot practice rig, tests/secureboot-vm) -> QEMU's own emulation.
# Slow but fine for the tiny stand-in; the real guests never get here (they need KVM).
if [[ ${1:-} == --fake ]] && [[ ! -w /dev/kvm ]]; then
  for i in "${!args[@]}"; do
    case ${args[$i]} in *accel=kvm*) args[i]=${args[$i]/accel=kvm/accel=tcg} ;; esac
    [[ $i -gt 0 && ${args[$((i - 1))]} == -cpu ]] && args[i]=max
  done
fi
qemu-system-x86_64 "${args[@]}" & QPID=$!
trap 'kill "$QPID" 2>/dev/null || true' EXIT INT TERM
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
      kill "$QPID"; wait "$QPID" 2>/dev/null || true; trap - EXIT INT TERM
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
wait "$QPID"
