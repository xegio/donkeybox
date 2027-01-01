#!/usr/bin/env bash
# The Windows VM's watchdog (scripts/vm/run-windows.sh) with a stand-in QEMU (tests/stubs): a frozen install boot is
# restarted once without the Hyper-V settings, and 3 blue screens in one run stop the VM as a boot loop.
# Sleeps are cut to 0.02 s, so the 15-minute freeze takes a few seconds here.
#   bash tests/test-windows-watchdog.sh
# shellcheck disable=SC2034  # rc is read inside the check strings
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
fails=0
# pipefail off inside a check: "... | grep -q" ends the pipe early, and the writer's SIGPIPE must not count as a
# failure (it did, now and then, on a busy machine)
check() { set +o pipefail; if eval "$2"; then echo "PASS $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; set -o pipefail; }
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
mkdir -p "$t/win"; : >"$t/win/OVMF_VARS.fd"
cat >"$t/win/vm.conf" <<CONF
VCPUS=4 MEM=8G OVMF_CODE=$t/OVMF_CODE.fd DISK=$t/disk.img
BIOS_VENDOR=LENOVO BIOS_VERSION=1 BIOS_DATE=01/01/2026 SYS_VENDOR=LENOVO SYS_PRODUCT=P SYS_VERSION=1 SYS_SERIAL=S
SYS_UUID=00000000-0000-0000-0000-000000000000 SYS_SKU=K SYS_FAMILY=F
CONF
win() { # win MODE ARGS...: run the VM runner with the stand-ins; output and qemu's arguments in $t
  local mode=$1; shift; : >"$t/qemu.log"
  STUB_SECONDS=${STUB_SECONDS:-120} STUB_MODE=$mode STUB_LOG=$t/qemu.log DONKEYBOX_WIN_STATE=$t/win PATH=$PWD/tests/stubs:$PATH \
    timeout 120 bash scripts/vm/run-windows.sh "$@" >"$t/out" 2>&1
}
win frozen --install "$t/win.iso" "$t/virtio.iso"; rc=$?
check "frozen install boot: restarted, then finishes" '(( rc == 0 )) && [[ $(wc -l <"$t/qemu.log") == 2 ]]'
check "  says why it restarted" 'grep -q "install boot froze (DVD stuck at 594 MB read" "$t/out"'
check "  first try has the Hyper-V settings" '[[ $(sed -n 1p "$t/qemu.log") == *hv_relaxed* ]]'
check "  second try runs without them" '[[ $(sed -n 2p "$t/qemu.log") != *hv_relaxed* ]]'
check "  shows disk activity every minute" 'grep -q "Windows VM activity (try 1): cd0 read 594 MB, wrote 0 MB" "$t/out"'
STUB_SWTPM_LINGER=1 win frozen --install "$t/win.iso" "$t/virtio.iso"; rc=$?
check "  retry works while the last swtpm is still running (M10)" '(( rc == 0 )) && [[ $(wc -l <"$t/qemu.log") == 2 ]] && ! grep -q "already running" "$t/out"'
STUB_SECONDS=15 win frozen; rc=$?
check "normal boot (not an install) is never restarted" '(( rc == 0 )) && [[ $(wc -l <"$t/qemu.log") == 1 ]] && ! grep -q froze "$t/out" && (( $(grep -c "VM activity" "$t/out") > 15 ))'
win crash3; rc=$?
check "3 blue screens: stops as a boot loop (exit 3)" '(( rc == 3 )) && grep -q "crashed 3 times, last stop code 0xd1" "$t/out"'
check "  each crash counted with its stop code" 'grep -q "crashed (1 of 3), stop code 0x7e" "$t/out" && grep -q "crashed (2 of 3), stop code 0x50" "$t/out"'
check "  bootloop file has the last stop code" '[[ $(cat "$t/win/bootloop") == 0xd1 ]]'
win ok; rc=$?
check "clean shutdown: exit 0, no bootloop file" '(( rc == 0 )) && [[ ! -e $t/win/bootloop ]]'
win ok --install "$t/win.iso" "$t/virtio.iso"
check "install gets the e1000e network and both DVDs" '[[ $(cat "$t/qemu.log") == *"user,model=e1000e"* && $(cat "$t/qemu.log") == *"file=$t/virtio.iso"* ]]'
win ok --fullscreen
check "full screen (launcher) opens the power-button socket, not a network port" '[[ $(cat "$t/qemu.log") == *"full-screen=on"* && $(cat "$t/qemu.log") == *"unix:$t/win/qmp-power.sock"* && $(cat "$t/qemu.log") != *"tcp:"* ]]'
# Hibernation guard (gap list item 10): a Windows hibernated in one mode starts only in that mode.
echo gpu >"$t/win/hibernated"; win ok; rc=$?
check "hibernated with the Radeon, started from the desktop: refused (exit 76), QEMU not started" '(( rc == 76 )) && [[ ! -s $t/qemu.log ]] && grep -q "Start it from the boot menu, with the laptop.s screen handed over" "$t/out"'
win ok --fullscreen; rc=$?
check "  from the launcher on the virtual screen: refused too" '(( rc == 76 ))'
DONKEYBOX_IGNORE_HIBERNATE=yes win ok; rc=$?
check "  DONKEYBOX_IGNORE_HIBERNATE=yes starts it anyway" '(( rc == 0 )) && [[ -s $t/qemu.log ]]'
echo desktop >"$t/win/hibernated"; win ok; rc=$?
check "hibernated from the desktop, started from the desktop: runs" '(( rc == 0 )) && [[ -s $t/qemu.log ]]'
win ok --install "$t/win.iso" "$t/virtio.iso"; rc=$?
check "  the install is never held back by it" '(( rc == 0 ))'
rm -f "$t/win/hibernated"
if (( fails == 0 )); then echo "All passed"; else echo "$fails failed"; exit 1; fi
