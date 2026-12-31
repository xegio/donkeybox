#!/usr/bin/env bash
# Secure Boot practice rig, part 2: drive the VM. QEMU q35 + OVMF with Microsoft's keys + swtpm (a TPM 2.0), like the
# laptop: Secure Boot is switched on and off in the firmware's own variables, the keys stay (as on the ThinkPad).
#
#   rig.sh WORKDIR sync            copy this repo (with uncommitted files) to /opt/donkeybox in the VM disk (VM off)
#   rig.sh WORKDIR fresh-vars      new firmware variables: Microsoft keys enrolled, Secure Boot OFF; new empty TPM
#   rig.sh WORKDIR sb on|off       flip Secure Boot (VM off), keys and MOK list untouched
#   rig.sh WORKDIR start           power on (serial: WORKDIR/serial.log, screen: rig.sh shot)
#   rig.sh WORKDIR stop            power off now
#   rig.sh WORKDIR ssh CMD...      run a command in the VM as root
#   rig.sh WORKDIR wait-ssh [S]    wait until SSH answers (default 1200 s)
#   rig.sh WORKDIR shot NAME       screenshot -> WORKDIR/shots/NAME.png
#   rig.sh WORKDIR key KEY...      press keys (QEMU names: ret, down, spc, a, shift-a ...); type TEXT: rig.sh WORKDIR type TEXT
#   rig.sh WORKDIR full            the whole practice run, step by step, with a PASS/FAIL table (results.md)
set -uo pipefail
W=$(readlink -f "${1:?usage: rig.sh WORKDIR CMD}"); shift
REPO=$(cd "$(dirname "$0")/../.." && pwd)
CODE=/usr/share/OVMF/OVMF_CODE_4M.ms.fd
MON=$W/mon.sock
say() { printf '[%s] %s\n' "$(date +%T)" "$*" | tee -a "$W/rig.log"; }
mon() { printf '%s\n' "$*" | socat - "UNIX-CONNECT:$MON" >/dev/null 2>&1; }
running() { [[ -f $W/qemu.pid ]] && kill -0 "$(cat "$W/qemu.pid")" 2>/dev/null; }
SSH=(ssh -q -i "$W/ssh_key" -p 2222 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=10 root@127.0.0.1)

cmd_sync() {
  running && { echo "VM is running"; return 1; }
  local loop s n r=$W/root; s=$(sgdisk -i 1 "$W/disk.raw" | awk '/First sector/{print $3}'); n=$(sgdisk -i 1 "$W/disk.raw" | awk '/Partition size/{print $3}')
  loop=$(losetup -f --show -o $((s * 512)) --sizelimit $((n * 512)) "$W/disk.raw"); mkdir -p "$r"; mount "$loop" "$r"
  rsync -a --delete --exclude .git --exclude '__pycache__' "$REPO/" "$r/opt/donkeybox/"
  umount "$r"; losetup -d "$loop"; say "repo synced into the VM disk (/opt/donkeybox)"
}
cmd_fresh_vars() {
  cp "${CODE/CODE/VARS}" "$W/vars.fd"; virt-fw-vars -i "$W/vars.fd" -o "$W/vars.fd" --set-false SecureBootEnable >/dev/null 2>&1
  rm -rf "$W/tpm"; mkdir -p "$W/tpm"; say "firmware variables: Microsoft keys, Secure Boot OFF; TPM: new"
}
cmd_sb() {
  running && { echo "VM is running"; return 1; }
  if [[ $1 == on ]]; then virt-fw-vars -i "$W/vars.fd" -o "$W/vars.fd" --set-true SecureBootEnable >/dev/null 2>&1
  else virt-fw-vars -i "$W/vars.fd" -o "$W/vars.fd" --set-false SecureBootEnable >/dev/null 2>&1; fi
  say "Secure Boot switched $1 in the firmware (like F1 > Security > Secure Boot)"
}
cmd_start() {
  running && { echo "already running"; return 0; }
  pgrep -f "swtpm socket.*$W/tpm" >/dev/null || swtpm socket --tpm2 --tpmstate dir="$W/tpm" --ctrl type=unixio,path="$W/tpm.sock" --daemon
  for _ in $(seq 20); do [[ -S $W/tpm.sock ]] && break; sleep 0.2; done
  [[ -f $W/old.qcow2 ]] || qemu-img create -q -f qcow2 "$W/old.qcow2" 1G
  qemu-system-x86_64 -name dbx-rig -machine q35,smm=on -accel tcg,thread=multi -cpu max,-svm,-vmx -smp 4 -m 6G \
    -global driver=cfi.pflash01,property=secure,value=on -global ICH9-LPC.disable_s3=1 \
    -drive "if=pflash,format=raw,unit=0,readonly=on,file=$CODE" -drive "if=pflash,format=raw,unit=1,file=$W/vars.fd" \
    -chardev "socket,id=chrtpm,path=$W/tpm.sock" -tpmdev emulator,id=tpm0,chardev=chrtpm -device tpm-tis,tpmdev=tpm0 \
    -drive "file=$W/disk.raw,format=raw,if=virtio,cache=unsafe" -drive "file=$W/old.qcow2,format=qcow2,if=virtio" \
    -netdev user,id=n0,hostfwd=tcp:127.0.0.1:2222-:22 -device virtio-net-pci,netdev=n0 \
    -vga std -display none -monitor "unix:$MON,server,nowait" -serial "file:$W/serial.log" \
    -smbios "type=0,vendor=LENOVO,version=R2XET99W (1.99 ),date=11/20/2025" \
    -smbios "type=1,manufacturer=LENOVO,product=21QLRIG001,version=ThinkPad P14s Gen 6 AMD (practice rig),serial=RIGTEST01,uuid=$(cat "$W/uuid" 2>/dev/null || tee "$W/uuid" </proc/sys/kernel/random/uuid),sku=LENOVO_MT_21QL,family=ThinkPad P14s Gen 6 AMD" \
    -device qemu-xhci -device usb-tablet -daemonize -pidfile "$W/qemu.pid"
  say "VM powered on"
}
cmd_stop() { running && { mon quit; sleep 2; }; rm -f "$W/qemu.pid"; pkill -f "swtpm socket.*$W/tpm" 2>/dev/null; say "VM off"; }
cmd_wait_off() { local t=${1:-1800} i; for ((i = 0; i < t; i += 5)); do running || { rm -f "$W/qemu.pid"; return 0; }; sleep 5; done; return 1; }
cmd_wait_ssh() { local t=${1:-1200} i; for ((i = 0; i < t; i += 10)); do "${SSH[@]}" true 2>/dev/null && return 0; sleep 10; done; return 1; }
cmd_shot() { mkdir -p "$W/shots"; mon "screendump $W/shots/$1.ppm"; sleep 1; convert "$W/shots/$1.ppm" "$W/shots/$1.png" 2>/dev/null && rm -f "$W/shots/$1.ppm"; echo "$W/shots/$1.png"; }
cmd_key() { local k; for k in "$@"; do mon "sendkey $k"; sleep 0.4; done; }
cmd_type() { local s=$1 i c; for ((i = 0; i < ${#s}; i++)); do c=${s:i:1}
    case $c in [A-Z]) mon "sendkey shift-${c,,}" ;; ' ') mon "sendkey spc" ;; *) mon "sendkey $c" ;; esac; sleep 0.25; done; }

case ${1:-} in
  sync) cmd_sync ;; fresh-vars) cmd_fresh_vars ;; sb) cmd_sb "$2" ;; start) cmd_start ;; stop) cmd_stop ;;
  wait-off) cmd_wait_off "${2:-1800}" ;; wait-ssh) cmd_wait_ssh "${2:-1200}" ;;
  ssh) shift; "${SSH[@]}" "$@" ;; shot) cmd_shot "$2" ;; key) shift; cmd_key "$@" ;; type) cmd_type "$2" ;;
  *) sed -n '2,16s/^# \{0,1\}//p' "$0"; exit 2 ;;
esac
