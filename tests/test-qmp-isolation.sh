#!/usr/bin/env bash
# shellcheck disable=SC2034  # variables are read inside the check strings and the eval'd launcher function
# Gap analysis item 6: software inside Windows or macOS must not reach its own VM's control port (QMP). The guest's
# user-mode network reaches the host's 127.0.0.1 as 10.0.2.2, so the power-button QMP used to be a trap door:
# tcp:127.0.0.1:4444 (Windows) / 4445 (macOS) on the launcher. It is a unix socket now.
#   Part 1 (always): run-windows.sh --fullscreen with the stand-in QEMU: no network QMP, the launcher uses the socket.
#   Part 2 (when QEMU, busybox and an Ubuntu kernel are here, as for tests/nested): a real QEMU with run-windows.sh's
#   own network and QMP options and a tiny guest. The guest reaches a test port on the host's 127.0.0.1 (so the route
#   is real), can't reach 4444/4445, and the launcher's power-button code still shuts it down through the socket.
#   bash tests/test-qmp-isolation.sh          (RIG=~/rig: vmlinuz from an unpacked Ubuntu kernel, see tests/nested)
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
fails=0
# pipefail off inside a check: "... | grep -q" ends the pipe early, and the writer's SIGPIPE must not count as a
# failure (it did, now and then, on a busy machine)
check() { set +o pipefail; if eval "$2"; then echo "PASS $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; set -o pipefail; }
t=$(mktemp -d); trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$t"' EXIT

# Part 1: the runner's QEMU line (stand-in QEMU logs it)
mkdir -p "$t/win"; : >"$t/win/OVMF_VARS.fd"
cat >"$t/win/vm.conf" <<CONF
VCPUS=4 MEM=8G OVMF_CODE=$t/OVMF_CODE.fd DISK=$t/disk.img
BIOS_VENDOR=LENOVO BIOS_VERSION=1 BIOS_DATE=01/01/2026 SYS_VENDOR=LENOVO SYS_PRODUCT=P SYS_VERSION=1 SYS_SERIAL=S
SYS_UUID=00000000-0000-0000-0000-000000000000 SYS_SKU=K SYS_FAMILY=F
CONF
: >"$t/qemu.log"
STUB_SECONDS=1 STUB_MODE=ok STUB_LOG=$t/qemu.log DONKEYBOX_WIN_STATE=$t/win USB_HOTPLUG=no PATH=$PWD/tests/stubs:$PATH \
  timeout 60 bash scripts/vm/run-windows.sh --fullscreen >"$t/out" 2>&1
line=$(head -1 "$t/qemu.log")
check "Windows, full screen: no QMP on a network port" '[[ -n $line && $line != *"tcp:"* ]]'
check "  power-button QMP on a unix socket in the VM's state folder" '[[ $line == *"-qmp unix:$t/win/qmp-power.sock,server=on,wait=off"* ]]'
check "  the guest still gets its user-mode network" '[[ $line == *"-nic user,"* ]]'
check "macOS runner: no QMP on a network port" '! grep -nE -- "-qmp[^#]*tcp:" scripts/vm/run-macos.sh && grep -q "unix:\$PQMP" scripts/vm/run-macos.sh'
check "launcher: power button through the socket, no /dev/tcp" \
  'grep -q "qmp_sock=/var/lib/donkeybox/\$v/qmp-power.sock" scripts/launcher/donkeybox-launch && ! grep -q /dev/tcp scripts/launcher/donkeybox-launch'
check "hardware check's Windows test VM: no network at all" 'grep -q -- "-nic none" scripts/vm/handover-check.sh && ! grep -q "tcp:127" scripts/vm/handover-check.sh'

# Part 2: a real guest tries the ports
RIG=${RIG:-$HOME/rig}
kern=$(ls "$RIG"/vmlinuz "$RIG"/k/boot/vmlinuz-* 2>/dev/null | head -1)
if ! command -v qemu-system-x86_64 >/dev/null || ! command -v busybox >/dev/null || ! command -v cpio >/dev/null || [[ -z $kern ]]; then
  echo "SKIP real-guest part (needs qemu-system-x86_64, busybox, cpio and an Ubuntu kernel in \$RIG: see tests/nested/README.md)"
else
  g=$t/guest; mkdir -p "$g"/{bin,dev,proc,sys,tmp}
  cp "$(command -v busybox)" "$g/bin/"; for b in sh mount ip nc sleep echo hexdump poweroff cat; do ln -s busybox "$g/bin/$b"; done
  cat >"$g/init" <<'INIT'
#!/bin/sh
mount -t proc proc /proc; mount -t sysfs sys /sys; mount -t devtmpfs dev /dev
ip link set lo up; ip link set eth0 up; ip addr add 10.0.2.15/24 dev eth0; ip route add default via 10.0.2.2
ctl=$(sed -n 's/.*dbx_ctl=\([0-9]*\).*/\1/p' /proc/cmdline)
try() { if echo | nc -w 3 10.0.2.2 "$1" >/tmp/o 2>/dev/null; then echo "GUEST port $1 OPEN $(cat /tmp/o)"; else echo "GUEST port $1 closed"; fi; }
try "$ctl"; try 4444; try 4445
for e in /sys/class/input/event*; do
  [ "$(cat $e/device/name)" = "Power Button" ] && { echo "GUEST waiting for the power button"; hexdump -n 24 /dev/input/${e##*/} >/dev/null; echo "GUEST power button pressed"; poweroff -f; }
done
echo "GUEST no power button device"; sleep 600
INIT
  chmod +x "$g/init"; (cd "$g" && find . | cpio -o -H newc --quiet | gzip -1) >"$t/initrd.gz"
  # A host service on 127.0.0.1, like Ollama or any local-only port: the guest reaching it proves the route exists.
  ctl=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
  python3 -I -c '
import socket, sys
s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); s.bind(("127.0.0.1", int(sys.argv[1]))); s.listen(4)
while True:
    c, _ = s.accept(); c.sendall(b"hello-from-host\n"); c.close()' "$ctl" &
  # run-windows.sh's own -nic and -qmp options, from the line it built in part 1 (sockets moved into $t)
  read -ra a <<<"$line"; opts=()
  for i in "${!a[@]}"; do case ${a[$i]} in -nic|-qmp) opts+=("${a[$i]}" "${a[$((i + 1))]}") ;; esac; done
  accel=tcg; [[ -w /dev/kvm ]] && accel=kvm
  rm -f "$t/win/qmp-power.sock"
  timeout 180 qemu-system-x86_64 -machine "q35,accel=$accel" -m 256 -display none -no-reboot -serial "file:$t/serial" \
    -kernel "$kern" -initrd "$t/initrd.gz" -append "console=ttyS0 quiet dbx_ctl=$ctl" "${opts[@]}" &
  qpid=$!
  for _ in $(seq 120); do
    grep -q "waiting for the power button\|no power button" "$t/serial" 2>/dev/null && break; kill -0 "$qpid" 2>/dev/null || break; sleep 1
  done
  check "real guest: reaches a test port on the host's 127.0.0.1 (the route is real)" 'grep -q "GUEST port $ctl OPEN hello-from-host" "$t/serial"'
  check "  can't reach 127.0.0.1:4444 (old Windows power-button port)" 'grep -q "GUEST port 4444 closed" "$t/serial"'
  check "  can't reach 127.0.0.1:4445 (old macOS power-button port)" 'grep -q "GUEST port 4445 closed" "$t/serial"'
  # The launcher's own power-button code, pointed at this VM's socket
  eval "$(sed -n '/^qmp_send() {/,/^}/p' scripts/launcher/donkeybox-launch)"
  qmp_sock=$t/win/qmp-power.sock
  ans=$(qmp_send system_powerdown)
  check "launcher's qmp_send: QEMU answers over the socket" '[[ $ans == *"\"return\""* ]]'
  for _ in $(seq 30); do kill -0 "$qpid" 2>/dev/null || break; sleep 1; done
  check "  the guest saw the power button and shut down" 'grep -q "GUEST power button pressed" "$t/serial" && ! kill -0 "$qpid" 2>/dev/null'
  [[ $fails == 0 ]] || { echo "--- guest serial ---"; cat "$t/serial"; }
fi
if (( fails == 0 )); then echo "All passed"; else echo "$fails failed"; exit 1; fi
