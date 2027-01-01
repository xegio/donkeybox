#!/usr/bin/env bash
# Lid -> guest sleep -> laptop sleep -> lid open -> guest wakes, end to end at one level (fast, ~2 minutes): the real
# run-windows.sh --fullscreen and handover.py, a real QEMU, a real Linux guest with the real qemu-ga going into S3.
# The lid is a FIFO named like the ThinkPad's ("Lid Switch") on a fake sysfs. The nested rig (run.sh) covers the
# rest; there, two levels deep, this step is too slow for the guest agent.
#   bash tests/nested/guest-sleep.sh      (after build.sh; needs qemu-system-x86, qemu-guest-agent, swtpm)
set -uo pipefail
RIG=${RIG:-$HOME/rig}; R=$(cd "$(dirname "$0")/../.." && pwd)
t=$(mktemp -d); trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$t"' EXIT
fails=0; check() { if eval "$2"; then echo "PASS $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; }
mkdir -p "$t/win" "$t/bin" "$t/sys/class/input/event0/device" "$t/dev/input" /var/lib/donkeybox/fake
echo "Lid Switch" >"$t/sys/class/input/event0/device/name"; mkfifo "$t/dev/input/event0"
cp "$RIG/vmlinuz" /var/lib/donkeybox/fake/vmlinuz; cp "$RIG/inner.img" /var/lib/donkeybox/fake/initrd.gz
truncate -s 64M "$t/disk.img"; : >"$t/win/OVMF_VARS.fd"
printf 'VCPUS=1 MEM=512M OVMF_CODE=/dev/null DISK=%s\nBIOS_VENDOR=L BIOS_VERSION=1 BIOS_DATE=1 SYS_VENDOR=L SYS_PRODUCT=P SYS_VERSION=1 SYS_SERIAL=S SYS_UUID=00000000-0000-0000-0000-000000000001 SYS_SKU=K SYS_FAMILY=F\nLID_HOST_SUSPEND=yes\n' "$t/disk.img" >"$t/win/vm.conf"
ln -s "$R/tests/nested/qemu-tcg" "$t/bin/qemu-system-x86_64"
DBX_SYS=$t/sys DBX_DEV=$t/dev RIG_OUT=$t DONKEYBOX_WIN_STATE=$t/win PATH=$t/bin:$PATH DBX_QGA_TIMEOUT=30 \
  DBX_SUSPEND_CMD="echo slept >>$t/laptop-slept; sleep 3" timeout 600 bash "$R/scripts/vm/run-windows.sh" --fullscreen --fake >"$t/rw.log" 2>&1 &
for _ in $(seq 120); do grep -q "QGA running" "$t/inner.log" 2>/dev/null && break; sleep 2; done
check "guest up with its agent" 'grep -q "QGA running" "$t/inner.log"'
sleep 10; exec 7>"$t/dev/input/event0"
python3 -c 'import struct,sys; sys.stdout.buffer.write(struct.pack("llHHi",0,0,5,0,1)+struct.pack("llHHi",0,0,0,0,0))' >&7
for _ in $(seq 60); do grep -q "Windows is asleep" "$t/win/handover.log" 2>/dev/null && break; sleep 2; done
check "lid closed: guest went to sleep through its agent (S3)" 'grep -q "Windows is asleep (S3)" "$t/win/handover.log"'
for _ in $(seq 30); do [[ -s $t/laptop-slept ]] && break; sleep 1; done
check "  then the laptop sleep command ran" '[[ -s $t/laptop-slept ]]'
sleep 5
python3 -c 'import struct,sys; sys.stdout.buffer.write(struct.pack("llHHi",0,0,5,0,0)+struct.pack("llHHi",0,0,0,0,0))' >&7
for _ in $(seq 60); do grep -q "INNER RESUMED" "$t/inner.log" && break; sleep 2; done
check "lid opened: guest woken (system_wakeup) and carrying on after S3" 'grep -q "lid opened: waking the guest (ok)" "$t/win/handover.log" && grep -q "INNER RESUMED" "$t/inner.log"'
cat "$t/win/handover.log"
if (( fails == 0 )); then echo "All passed"; else echo "$fails failed"; tail -20 "$t/inner.log"; exit 1; fi
