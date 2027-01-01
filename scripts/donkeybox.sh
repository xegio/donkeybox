#!/usr/bin/env bash
# DonkeyBox: turns a blank, capable x86 laptop into an all-Linux machine that feels like multi-boot
# (Ubuntu + Windows and macOS VMs + an AI workbench). First built on a ThinkPad P14s Gen 6 AMD. Run as root. Resumable: run it again and it continues where it stopped.
#
#   Ubuntu live session (from the DonkeyBox stick):  sudo ./donkeybox/scripts/donkeybox.sh   [--fresh = start over]
#   After the first boot of the installed Ubuntu:   it starts by itself (or: sudo donkeybox)
#
# STATUS: 0.1.0-alpha. NOTHING HERE HAS RUN ON THE REAL LAPTOP YET. Every phase is UNTESTED.
set -Eeuo pipefail

SELF=$(readlink -f "${BASH_SOURCE[0]}")
# Root before anything else runs (review L4: a plain start used to probe hardware and write /tmp first). --help needn't.
[[ $EUID -eq 0 || " $* " == *" -h "* || " $* " == *" --help "* ]] || exec sudo -E bash "$SELF" "$@"
export DEBIAN_FRONTEND=noninteractive   # apt never stops to ask (e.g. "keep your sshd_config?")
REPO=$(dirname "$(dirname "$SELF")")          # .../donkeybox
VERSION=$(cat "$REPO/VERSION" 2>/dev/null || echo unknown)
export LOG_FILE=/var/log/donkeybox.log
# shellcheck source=lib/ui.sh
source "$REPO/scripts/lib/ui.sh"
# shellcheck source=lib/menu.sh
source "$REPO/scripts/lib/menu.sh"
# shellcheck source=lib/payload.sh
source "$REPO/scripts/lib/payload.sh"   # ready-to-go stick: offline install from the DBXPAYLOAD partition
# shellcheck source=lib/check.sh
source "$REPO/scripts/lib/check.sh"     # donkeybox --check: is this laptop and stick ready? (changes nothing)
MENU_CONF=/tmp/donkeybox-menu.conf   # the setup menu's choices; moved onto the SSD once it's partitioned
export DONKEYBOX_ART=$REPO/art/ape.txt   # optional: your own banner art on the stick (donkeybox/art/ape.txt)
export DONKEYBOX_PAC_ART=$REPO/art/pacman.txt   # the same for the bigsad Pac-Man theme (donkeybox/art/pacman.txt)
trap 'die "line $LINENO: $BASH_COMMAND"' ERR
trap 'rc=$?; ((rc)) && [[ -z ${E2E_SENT:-} ]] && e2e_result "${E2E_GUEST:-linux}" FAIL "exit $rc (e.g. unbound variable): see /var/log/donkeybox.log"' EXIT   # failures the ERR trap misses still reach the host
sound_init "$REPO/sounds"   # put your own phase.wav / done.wav / fail.wav in donkeybox/sounds/ on the stick

# ---------------- settings: donkeybox.conf, overridable by a donkeybox.conf in the stick's root ----------------
# shellcheck source=../donkeybox.conf
source "$REPO/donkeybox.conf"
for _c in "$(dirname "$REPO")/donkeybox.conf" /etc/donkeybox/donkeybox.conf; do
  # shellcheck source=/dev/null
  # tr: a conf edited or written on Windows has CRLF line endings
  [[ -f $_c ]] && source <(tr -d '\r' < "$_c")
done
# a time zone name like Europe/Berlin, and one this system knows (else the log and the install fall back to Phoenix)
[[ ${TIMEZONE:-} =~ ^[A-Za-z0-9_+-]+(/[A-Za-z0-9_+-]+)*$ && -f /usr/share/zoneinfo/${TIMEZONE:-} ]] || TIMEZONE=America/Phoenix
# ---- Command-line switches (DonkeyBox's "#ifdef DEBUG"): set once, remembered for the whole run ----
usage() { cat <<'HELP'
DonkeyBox: one stick rebuilds the whole laptop (Ubuntu + Windows/macOS VMs + AI workbench).

Usage: donkeybox [options]          (from the web: wget -qO- .../live | bash -s -- [options])

  -t, --test        test run with tiny stand-in guests instead of Windows/macOS (minutes; VM only)
  -T, --test-real   test run with the real Windows/macOS installers (VM only)
  -d, --debug       trace every command to /var/log/donkeybox.trace
  -f, --fresh       start over (wipes the SSD again; you'll type ERASE)
  -l, --log URL     also send logs to a Grafana Loki server, e.g. -l http://pi.local:3100
  -n, --no-window   stay in this terminal (no all-in-one window with Donkey Kong, terminal and web pages)
      --update-launcher    build a fresh Windows/macOS launcher (current code, kernel and QEMU) into the spare slot;
                           the one in use stays as the way back
      --launcher-rollback  go back to the previous launcher
      --rehearsal   practice the real install on the real laptop onto a USB drive (never an internal disk); the
                    laptop's own drive and its boot list are left as found (docs/install-day.md)
  -c, --check       check this laptop and the stick (virtualization, RAM, disk, TPM, clock, key table...):
                    PASS / WARN / FAIL per item, nothing is changed or written
      bigsad        Pac-Man instead of Donkey Kong: game, banners, meters, sounds (your pacman.zip in donkeybox/roms/;
                    without it, a big frown fills the game's place)
  -h, --help        this help

Options are remembered for the rest of the run, across reboots. Settings: donkeybox.conf
(a donkeybox.conf in the stick's root overrides it).
HELP
}
FRESH=no CLI_CONF=""
_args=("$@")
for ((_i = 0; _i < ${#_args[@]}; _i++)); do
  case ${_args[$_i]} in
    -t|--test) TEST_MODE=yes; TEST_GUESTS=fake; CLI_CONF+=$'TEST_MODE=yes\nTEST_GUESTS=fake\n' ;;
    -T|--test-real) TEST_MODE=yes; TEST_GUESTS=real; CLI_CONF+=$'TEST_MODE=yes\nTEST_GUESTS=real\n' ;;
    -d|--debug) DEBUG=yes; CLI_CONF+=$'DEBUG=yes\n' ;;
    -f|--fresh) FRESH=yes ;;
    --rehearsal) REHEARSAL=yes; CLI_CONF+=$'REHEARSAL=yes\n' ;;
    --update-launcher) LAUNCHER_CMD=update; WINDOW=no ;;
    --launcher-rollback) LAUNCHER_CMD=rollback; WINDOW=no ;;
    -l|--log) _i=$((_i + 1)); LOG_SINK=${_args[$_i]:-}; [[ $LOG_SINK == http* ]] || { echo "--log needs a URL like http://host:3100" >&2; exit 2; }
              CLI_CONF+="LOG_SINK=$LOG_SINK"$'\n' ;;
    -n|--no-window) WINDOW=no ;;
    -c|--check) CHECK=yes; WINDOW=no ;;
    bigsad|--bigsad) BIGSAD=yes; CLI_CONF+=$'BIGSAD=yes\n' ;;
    -h|--help) usage; exit 0 ;;
    *) printf 'Unknown option: %s\n\n' "${_args[$_i]}" >&2; usage >&2; exit 2 ;;
  esac
done
export LOG_SINK=${LOG_SINK:-}
export BIGSAD=${BIGSAD:-no}   # bigsad: the Pac-Man theme (ui.sh dbx_theme); no pacman.zip: a frown in the game's place
# ---- Test mode (practice runs in a VM only): every question is answered from donkeybox.conf ----
TEST_MODE=${TEST_MODE:-no}
tm() { [[ $TEST_MODE == yes ]]; }
if tm; then
  [[ $(systemd-detect-virt 2>/dev/null || true) =~ ^(none|)$ ]] && die "TEST_MODE=yes only runs inside a VM. Remove it from donkeybox.conf."
  if [[ -z ${TEST_PASSWORD:-} ]]; then   # --test without a test-vm.ps1 conf: make one up and remember it for the run
    TEST_PASSWORD=$(tr -dc 'A-Za-z0-9' </dev/urandom | head -c 16 || true)
    CLI_CONF+="TEST_PASSWORD=$TEST_PASSWORD"$'\n'
  fi
  TEST_USER=${TEST_USER:-beast}
  # The VM's first serial port goes to a log file on the host (test-vm.ps1): every log line, through every reboot.
  [[ -c /dev/ttyS0 ]] && { stty -F /dev/ttyS0 115200 -onlcr 2>/dev/null || true; export DBX_SERIAL=/dev/ttyS0; }
fi
# Practice runs: a failure also says which guest it hit (linux / windows / macos) for the host's pass/fail table.
eval "_die_plain() $(declare -f die | tail -n +2)"
die() { [[ ${TEST_MODE:-no} == yes ]] && e2e_result "${E2E_GUEST:-linux}" FAIL "$*"; _die_plain "$@"; }

# ---- This machine: nothing is tied to one laptop model; "auto" settings follow the hardware ----
RAM_GIB=$(( $(awk '/MemTotal/{print $2}' /proc/meminfo) / 1024 / 1024 ))
THREADS=$(nproc)
GPU_VENDOR=none   # amd | nvidia | intel | none (the GPU that runs the AI models)
_gpus=$(lspci -nn 2>/dev/null | grep -Ei 'VGA|3D|Display' || true)
if grep -q '\[10de:' <<<"$_gpus"; then GPU_VENDOR=nvidia
elif grep -q '\[1002:' <<<"$_gpus"; then GPU_VENDOR=amd
elif grep -q '\[8086:' <<<"$_gpus"; then GPU_VENDOR=intel; fi
_auto() { [[ ${!1:-auto} == auto ]] && printf -v "$1" '%s' "$2"; return 0; }
_auto WIN_VCPUS $(( THREADS * 3 / 4 > 1 ? THREADS * 3 / 4 : 2 ))
_auto WIN_MEM "$(( RAM_GIB * 3 / 8 > 4 ? RAM_GIB * 3 / 8 : 4 ))G"
_auto MAC_VCPUS $(( THREADS / 2 > 1 ? THREADS / 2 : 2 ))
_auto MAC_MEM "$(( RAM_GIB / 4 > 4 ? RAM_GIB / 4 : 4 ))G"
_auto AI_GTT_GIB $(( RAM_GIB * 3 / 4 ))
[[ $GPU_VENDOR == amd ]] || ENABLE_LEMONADE=no   # Lemonade's GPU/NPU path is AMD-only

# TEST_GUESTS=fake (test mode only): tiny stand-in guests instead of Windows/macOS, so a whole run takes
# minutes. They go through the same steps (LUKS volume, VM config, swtpm, QEMU, Donkey Kong) and write to
# their VM disk, then power off. TEST_GUESTS=real tests the real installers.
fake() { tm && [[ ${TEST_GUESTS:-real} == fake ]]; }
# Test runs keep big downloads on an extra 64 GiB VM disk (DBXCACHE) so the next run skips them.
CACHE_DIR=""
cache_setup() {
  tm || return 0
  local dev d; dev=$(blkid -L DBXCACHE 2>/dev/null || true)
  if [[ -z $dev ]]; then   # first run: format the blank 64 GiB disk test-vm.ps1 attached
    for d in $(lsblk -dnpo NAME,TYPE | awk '$2=="disk"{print $1}'); do
      [[ $(lsblk -bdno SIZE "$d") == $((64 * 1024**3)) && -z $(lsblk -no FSTYPE "$d" | tr -d '[:space:]') ]] || continue
      mkfs.ext4 -q -F -L DBXCACHE "$d" && dev=$d && break
    done
  fi
  [[ -n $dev ]] || return 0
  mkdir -p /mnt/donkeybox-cache
  mountpoint -q /mnt/donkeybox-cache || mount "$dev" /mnt/donkeybox-cache
  CACHE_DIR=/mnt/donkeybox-cache; ok "Test download cache: $CACHE_DIR"
}
cache_put() { # cache_put FILE   (test runs only)
  [[ -n $CACHE_DIR && -f $1 ]] || return 0
  local c; c=$CACHE_DIR/$(basename "$1")
  [[ -f $c && $(stat -c %s "$c") == $(stat -c %s "$1") ]] && return 0
  run_metered "Save $(basename "$1") to the test cache" "$(stat -c %s "$1")" "stat -c %s '$c' 2>/dev/null || echo 0" -- cp "$1" "$c"
}
# Public SSH key test-vm.ps1 put in the stick's root (donkeybox-test.pub), if any.
test_pubkey() { local f; for f in "$(dirname "$REPO")/donkeybox-test.pub" /mnt/donkeybox-stick/donkeybox-test.pub; do
    [[ -f $f ]] && { head -n1 "$f" | tr -d '\r'; return 0; }; done; return 0; }
# Test runs: SSH into the live session too (VirtualBox forwards host port 2222).
test_ssh() {
  tm || return 0
  command -v sshd >/dev/null || run_apt "Install SSH (test mode)" install -y openssh-server
  trace_pause; printf '%s:%s\n' "$LIVE_USER" "$TEST_PASSWORD" | chpasswd; trace_resume
  local pub h; pub=$(test_pubkey); h=$(eval echo "~$LIVE_USER")
  if [[ -n $pub ]]; then   # key login from the laptop (test-vm.ps1 made the key)
    install -d -m 700 -o "$LIVE_USER" "$h/.ssh"; grep -qxF "$pub" "$h/.ssh/authorized_keys" 2>/dev/null ||
      echo "$pub" >>"$h/.ssh/authorized_keys"; chown "$LIVE_USER" "$h/.ssh/authorized_keys"; chmod 600 "$h/.ssh/authorized_keys"
  fi
  systemctl start ssh 2>/dev/null || true
}

# Partition numbers are fixed; everything is found by PARTLABEL afterwards.
P_ESP=1 P_BOOT=2 P_LA=3 P_LB=4 P_UBUNTU=5 P_POOL=6 P_STAGING=7
STAGING=/mnt/staging
STATE_DIR=$STAGING/donkeybox
STATE=$STATE_DIR/state
LIVE_USER=${SUDO_USER:-ubuntu}
ROMS=$REPO/roms                          # on the stick: donkeybox/roms/dkong.zip (never committed)
PRIVATE=$REPO/private                    # on the stick: MSDM copy (never committed)
VIRTIO_URL=https://fedorapeople.org/groups/virt/virtio-win/direct-downloads/archive-virtio/virtio-win-0.1.302-1/virtio-win-0.1.302.iso
VIRTIO_SHA256=303f7ae40dad495d6ae474fdc571df58958a4dbc5c37a522d80f9a203867949d   # pinned release (review M6); same as tools/payload.py
WIN_URL=https://www.microsoft.com/software-download/windows11
OSXKVM_URL=https://github.com/kholia/OSX-KVM
OSXKVM_COMMIT=4c378a4b5e0b219783683012bec680325eb40719   # pinned, not master (review M6); same as tools/payload.py

# The Windows ISO you download in Firefox: any finished *.iso over 4 GB in Downloads, whatever Microsoft names it.
win_iso() { local f d=${dl:-$(eval echo "~$LIVE_USER")/Downloads}; for f in ${PAYLOAD:+"$PAYLOAD"/windows/*.[iI][sS][oO]} "$d"/*.[iI][sS][oO] ${CACHE_DIR:+"$CACHE_DIR"/*.[iI][sS][oO]}; do
    [[ -f $f && ! -e $f.part && $(stat -c %s "$f") -gt 4000000000 ]] && { echo "$f"; return 0; }
  done; return 1; }
# find_roms [GAME]: the folder with GAME.zip (dkong by default; pacman for bigsad), next to the kit (stick or
# /opt/donkeybox), or on a plugged-in DonkeyBox stick.
find_roms() { local d dev z=${1:-dkong}.zip
  # A DonkeyBox stick that's plugged in but not opened yet: mount it read-only ourselves.
  dev=$(blkid -L DONKEYBOX 2>/dev/null || true)
  if [[ -n $dev ]] && ! findmnt -rn -S "$dev" >/dev/null; then
    mkdir -p /mnt/donkeybox-stick && mount -o ro "$dev" /mnt/donkeybox-stick 2>/dev/null || true
  fi
  for d in "$REPO/roms" /mnt/donkeybox-stick/donkeybox/roms /media/*/DONKEYBOX/donkeybox/roms /cdrom/donkeybox/roms; do
    [[ -f $d/$z ]] && { echo "$d"; return 0; }; done; return 1; }
# DonkeyBox's partitions are found by name (PARTLABEL) on ONE disk: the one being installed (DBX_DISK). Never by
# /dev/disk/by-partlabel, which points at whichever disk udev saw last: with an old DonkeyBox SSD attached (say in a
# USB case during a recovery), Ubuntu or a VM volume could otherwise land on the old disk (review C1).
DBX_DISK=""
bylabel() { # bylabel PARTLABEL -> that partition on $DBX_DISK, or a path that doesn't exist
  local p=""
  if [[ -n $DBX_DISK ]]; then
    p=$(lsblk -rnpo NAME,PARTLABEL "$DBX_DISK" 2>/dev/null | awk -v n="$1" '$2 == n && !f {print $1; f = 1}')
  else   # no disk picked yet: only a name exactly one partition carries counts
    p=$(lsblk -rnpo NAME,PARTLABEL 2>/dev/null | awk -v n="$1" '$2 == n {print $1}')
    [[ $(grep -c . <<<"$p") == 1 ]] || p=""
  fi
  echo "${p:-/dev/disk/by-partlabel/$1.not-on-${DBX_DISK##*/}}"
}
dbx_disks() { # every disk that carries a donkeybox-* partition name, one per line
  lsblk -rnpo PKNAME,PARTLABEL 2>/dev/null | awk '$1 != "" && $2 ~ /^donkeybox-/ {print $1}' | sort -u
}
disk_desc() { echo "$1 ($(lsblk -dno SIZE "$1" 2>/dev/null | tr -d ' '), $(lsblk -dno MODEL "$1" 2>/dev/null | sed 's/ *$//') $(lsblk -dno SERIAL "$1" 2>/dev/null))"; }
dbx_disk_find() { # dbx_disk_find [HINT_DISK]: sets DBX_DISK for a resume or the installed system
  local disks=() d
  if [[ -n ${1:-} && -b $1 ]]; then DBX_DISK=$1; return 0; fi
  mapfile -t disks < <(dbx_disks)
  if ((${#disks[@]} > 1)); then
    for d in "${disks[@]}"; do warn "DonkeyBox partitions on $(disk_desc "$d")"; done
    die "More than one disk carries DonkeyBox partitions. Unplug every one except the disk you're installing to, then run DonkeyBox again. Nothing was changed."
  fi
  DBX_DISK=${disks[0]:-}
}
# The installed system's own disk: the one /boot is on (plain ext4 on donkeybox-boot, never encrypted).
installed_disk() { local p; p=$(findmnt -no SOURCE /boot 2>/dev/null) || return 0; [[ -b $p ]] && echo "/dev/$(lsblk -no PKNAME "$p" | head -1)"; return 0; }
done_phase() { [[ -f $STATE ]] && grep -qx "$1" "$STATE"; }
# sync: a step only counts as done once what it wrote is on the disk (Gamma resets instantly; review H4).
mark() { sync; echo "$1" >>"$STATE"; sync -f "$STATE" 2>/dev/null || sync; }
FLOORS=()   # phase titles of the current run, for the elevator
phase() { # phase NAME "Title" function
  if done_phase "$1"; then printf '%s✓ %s (already done)%s\n' "$C_DIM" "$2" "$C_0"; return; fi
  local i idx=0; for i in "${!FLOORS[@]}"; do [[ ${FLOORS[$i]} == "$2" ]] && idx=$i; done
  LOG_PHASE=$1; export LOG_PHASE; banner "$2"; ((${#FLOORS[@]})) && elevator "$idx" "${FLOORS[@]}"
  _ship PHASE "start: $2"; "$3"; mark "$1"; _ship PHASE "done: $2"
}
# Like phase, but a failure is a warning, not the end of the run (review M9): the Claude and AI steps are extras, and
# one of them failing (an apt hiccup, run 12) must not keep the VMs, the boot menu and cleanup from happening. The
# step runs in a subshell with DonkeyBox's own error handling; it isn't marked done, so the next start tries it again.
# A failure is also kept in the state file ("softfail NAME Title", review N3): the run's last line names it, a practice
# run reports it to the host, and a later start (also after cleanup) retries it, as a soft step again.
soft_phase() { # soft_phase NAME "Title" function
  done_phase "$1" && { soft_clear "$1"; phase "$@"; return; }
  local rc=0
  trap - ERR; set +e
  ( trap 'die "line $LINENO: $BASH_COMMAND"' ERR; set -e
    die() { _die_plain "$@"; }   # no FAIL line for the practice-run host: the run goes on
    phase "$@" ); rc=$?
  set -e; trap 'die "line $LINENO: $BASH_COMMAND"' ERR
  if ((rc == 0)); then soft_clear "$1"; return 0; fi
  soft_clear "$1"; echo "softfail $1 $2" >>"$STATE"; sync -f "$STATE" 2>/dev/null || sync
  warn "$2 failed (above; log: $LOG_FILE). The rest of the install goes on; run sudo donkeybox again later (with a network) to retry this step."
  e2e_result "${E2E_GUEST:-linux}" SOFTFAIL "$2 failed, the run went on (see /var/log/donkeybox.log)"
  return 0
}
soft_clear() { [[ -f $STATE ]] && grep -q "^softfail $1 " "$STATE" && sed -i "/^softfail $1 /d" "$STATE"; return 0; }
soft_failed() { [[ -f $STATE ]] && sed -n 's/^softfail [^ ]* //p' "$STATE" | paste -sd ';' | sed 's/;/; /g'; return 0; }
finished() { # finished "message": the run's last line, naming any soft step that failed
  local f; f=$(soft_failed)
  if [[ -n $f ]]; then warn "$1 Except: $f (failed). Run sudo donkeybox again (with a network) to retry."
  else ok "$1"; fi
}
# Web pages: inside the all-in-one window they swap in there (the game pauses); otherwise Firefox opens.
open_page() {
  if [[ -n ${DONKEYBOX_UI_DIR:-} && -f $DONKEYBOX_UI_DIR/active ]]; then echo "$1" >"$DONKEYBOX_UI_DIR/web"
  else as_user firefox "$1" >>"$LOG_FILE" 2>&1 & fi
}
close_page() { [[ -n ${DONKEYBOX_UI_DIR:-} ]] && rm -f "$DONKEYBOX_UI_DIR/web"; return 0; }

WIN_START=/run/donkeybox-window-start-$$ WIN_RULE=/etc/sudoers.d/zz-donkeybox-window-$$ WIN_BASH=bash
window_handover() { # UI_DIR ARGS...: one password-free start of this run in the window's terminal (see launch_window)
  local ui=$1 f; shift
  command -v visudo >/dev/null || return 1
  for f in /etc/sudoers.d/zz-donkeybox-window-*; do   # left over from a power cut: its starter in /run is gone
    [[ -e $f && ! -e /run/donkeybox-window-start-${f##*-} ]] && rm -f "$f"
  done
  { printf '#!/bin/bash\n# One-time start of DonkeyBox in its window (deletes its own sudo rule first).\n'
    printf 'rm -f %q %q\n' "$WIN_RULE" "$WIN_START"
    printf 'exec env DONKEYBOX_WINDOW=1 DONKEYBOX_UI_DIR=%q bash %q' "$ui" "$SELF"; (($#)) && printf ' %q' "$@"; printf '\n'
  } > "$WIN_START.tmp" && chmod 700 "$WIN_START.tmp" && mv -f "$WIN_START.tmp" "$WIN_START" || return 1
  # The rule covers exactly "bash <this starter>", nothing else (bash: /run is mounted noexec, so the starter can't
  # be run directly; practice run 29). zz-: read last, so it wins over the usual password rule.
  WIN_BASH=$(command -v bash)
  printf '%s ALL=(root) NOPASSWD: %s %s\n' "$LIVE_USER" "$WIN_BASH" "$WIN_START" > "$WIN_RULE.tmp"
  if ! visudo -cqf "$WIN_RULE.tmp" >/dev/null 2>&1; then rm -f "$WIN_RULE.tmp" "$WIN_START"; return 1; fi
  chmod 440 "$WIN_RULE.tmp"; mv -f "$WIN_RULE.tmp" "$WIN_RULE"
  { sleep 120; rm -f "$WIN_RULE" "$WIN_START"; } 8>&- >/dev/null 2>&1 &   # the window never started: take it back
  disown
}

# The all-in-one window: Donkey Kong, a real terminal running DonkeyBox, and web pages, in one window.
# Opens on a desktop unless WINDOW=no / --no-window; DonkeyBox then carries on inside it (this terminal can close).
launch_window() {
  [[ ${WINDOW:-yes} == yes && -z ${DONKEYBOX_WINDOW:-} && -t 0 ]] || return 1
  local uid ui=/tmp/donkeybox-ui need=() pid
  uid=$(id -u "$LIVE_USER" 2>/dev/null) || return 1
  [[ -S /run/user/$uid/bus ]] || return 1   # nobody logged in to a desktop
  # One window only: a second start (autostart after a reboot, a hand-started copy) must not open another
  # window and wipe the running one's ui folder (run 21 ended with five stacked windows).
  local win='scripts/window/donkeybox-window\.py'
  if ! flock -n /run/donkeybox.lock true 2>/dev/null || { pgrep -f "$win" >/dev/null && ! pgrep -O 30 -f "$win" >/dev/null; }; then
    ok "DonkeyBox is already running in its window. Nothing more to start here."; return 0
  fi
  # A window with no DonkeyBox run behind it is left over from a run that stopped ("Close this window when you're
  # done"): close it and open a fresh one, or "run DonkeyBox again" would do nothing (run 26).
  if pgrep -f "$win" >/dev/null; then info "Closing the window of the run that stopped"; pkill -f "$win"; sleep 2; fi
  /usr/bin/python3 -c 'import gi; gi.require_version("Vte", "2.91"); gi.require_version("WebKit2", "4.1")' 2>/dev/null ||
    need+=(python3-gi gir1.2-gtk-3.0 gir1.2-vte-2.91 gir1.2-webkit2-4.1)
  /usr/bin/python3 -c 'import gi; gi.require_version("Keybinder", "3.0")' 2>/dev/null || need+=(gir1.2-keybinder-3.0)
  command -v xdotool >/dev/null || need+=(xdotool)
  if ((${#need[@]})); then
    info "Getting the parts for DonkeyBox's window (${need[*]})"
    payload_find   # ready-to-go stick: the window parts come from its apt repo, checked first (no network)
    if [[ $OFFLINE == yes ]]; then
      { (cd "$PAYLOAD" && grep '  apt/' SHA256SUMS | sha256sum --quiet --strict -c -) &&
        python3 -I "$REPO/scripts/payload-verify.py" "$PAYLOAD" "$CLAUDE_FPR"; } >>"$LOG_FILE" 2>&1 ||
        { warn "No all-in-one window (the stick's apt repo failed its check): carrying on here."; return 1; }
      payload_apt
    else apt-get update -qq >>"$LOG_FILE" 2>&1 || true; fi
    run_apt "Window parts" install -y "${need[@]}" || { warn "No all-in-one window (packages missing): carrying on here."; return 1; }
  fi
  rm -rf "$ui"; install -d -o "$LIVE_USER" -m 755 "$ui"
  # The window's terminal is a new tty, and sudo remembers a password per tty: it asked a second time right after
  # login (practice run 28). You already typed it for this run, so the window's terminal may start exactly this one
  # command once, without a password: a root-only starter in /run, and a sudo rule for it that the starter deletes
  # when it runs (or after 2 minutes, if the window never starts).
  local cmd=(sudo env DONKEYBOX_WINDOW=1 DONKEYBOX_UI_DIR="$ui" bash "$SELF" "$@")
  if window_handover "$ui" "$@"; then cmd=(sudo "$WIN_BASH" "$WIN_START"); fi
  as_user env GDK_BACKEND=x11 DONKEYBOX_UI_DIR="$ui" DONKEYBOX_BIGSAD="$BIGSAD" /usr/bin/python3 -I "$REPO/scripts/window/donkeybox-window.py" -- \
    "${cmd[@]}" >>/tmp/donkeybox-window.log 2>&1 &
  pid=$!; disown
  sleep 3; kill -0 "$pid" 2>/dev/null || { warn "The window didn't start (see /tmp/donkeybox-window.log): carrying on here."; return 1; }
  ok "DonkeyBox carries on in its own window: Donkey Kong, the terminal and web pages in one. You can close this one."
}

# The desktop's X display and its key (Xauthority), for windows opened from root. Not always :0: after a login by
# hand (no auto-login) GDM puts the session on :1, and the X server lets nobody in without the key (practice run 28:
# "xhost failed", then QEMU "gtk initialization failed" and no Windows install). Read them from the session itself.
user_x_env() { # user_x_env USER -> sets X_DISPLAY and X_AUTH
  local u=$1 uid pid e
  uid=$(id -u "$u" 2>/dev/null) || uid=""
  X_DISPLAY=${DISPLAY:-} X_AUTH=${XAUTHORITY:-}
  if [[ -z $X_DISPLAY || -z $X_AUTH ]] && [[ -n $uid ]]; then
    for pid in $(pgrep -u "$uid" -x gnome-shell) $(pgrep -u "$uid" -x gnome-session-b) $(pgrep -u "$uid" -x Xwayland); do   # -x sees 15 characters
      e=$(tr '\0' '\n' <"/proc/$pid/environ" 2>/dev/null) || continue
      [[ -z $X_DISPLAY ]] && X_DISPLAY=$(sed -n 's/^DISPLAY=//p' <<<"$e" | head -1)
      [[ -z $X_AUTH ]] && X_AUTH=$(sed -n 's/^XAUTHORITY=//p' <<<"$e" | head -1)
      [[ -n $X_DISPLAY && -n $X_AUTH ]] && break
    done
  fi
  [[ -z $X_AUTH && -n $uid && -f /run/user/$uid/gdm/Xauthority ]] && X_AUTH=/run/user/$uid/gdm/Xauthority
  X_DISPLAY=${X_DISPLAY:-:0}
  return 0
}

as_user() { # run a GUI program as the desktop user
  local uid wl=() xa=(); uid=$(id -u "$LIVE_USER")
  # Wayland only if the desktop really runs it (VMs without 3D often get an X11 session).
  [[ -S /run/user/$uid/${WAYLAND_DISPLAY:-wayland-0} ]] && wl=(WAYLAND_DISPLAY="${WAYLAND_DISPLAY:-wayland-0}")
  user_x_env "$LIVE_USER"; [[ -n $X_AUTH ]] && xa=(XAUTHORITY="$X_AUTH")
  sudo -u "$LIVE_USER" env XDG_RUNTIME_DIR="/run/user/$uid" "${wl[@]}" "${xa[@]}" \
    DISPLAY="$X_DISPLAY" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" "$@"
}
is_live() { [[ -d /cdrom/casper || -d /run/live || $(findmnt -no FSTYPE /) == overlay ]]; }

# ============================== LIVE SESSION ==============================

boot_dev() { lsblk -no PKNAME "$(findmnt -no SOURCE /cdrom 2>/dev/null || echo /dev/null)" 2>/dev/null || true; }
disk_guess() { # disk_guess BOOT_DEV: the biggest fixed internal disk that isn't the stick or the test cache
  lsblk -dnbpo NAME,SIZE,RM,TYPE,TRAN | awk -v b="/dev/$1" \
    '$4=="disk" && $3==0 && $1!=b && $5!="usb" {print $2, $1}' | sort -rn | while read -r _ d; do
      [[ $(blkid -s LABEL -o value "$d" 2>/dev/null) == DBXCACHE ]] && continue; echo "$d"; break; done
}
# Rehearsal (gap analysis item 1, --rehearsal or REHEARSAL=yes): the real install on the real laptop, onto a drive in
# a USB enclosure. The target must be a USB disk; every internal disk is refused, whatever is typed.
rehearsal() { [[ ${REHEARSAL:-no} == yes ]]; }
usb_guess() { # usb_guess BOOT_DEV: the biggest USB disk that isn't the stick
  lsblk -dnbpo NAME,SIZE,TYPE,TRAN | awk -v b="/dev/$1" '$3=="disk" && $1!=b && $4=="usb" {print $2, $1}' | sort -rn | awk 'NR==1 {print $2}'
}
pick_disk() {
  local boot_dev; boot_dev=$(boot_dev)
  info "Disks found:"
  lsblk -dno NAME,SIZE,MODEL,SERIAL,TRAN | grep -v '^loop' | sed 's/^/    /'
  local guess; guess=$(disk_guess "$boot_dev")
  if rehearsal; then
    guess=$(usb_guess "$boot_dev")
    warn "REHEARSAL: installing onto a USB drive. The laptop's own drive is never touched; its boot list is put back at the end."
    [[ -n $guess ]] || die "Rehearsal: no USB drive found besides the stick. Plug in the drive (in its enclosure) and start again."
  fi
  local d
  if tm; then d=${TEST_DISK:-${guess:-/dev/nvme0n1}}; info "Test mode: target disk $d"
  else _waiting; read -r -p "Target disk [${guess:-/dev/nvme0n1}]: " d; d=${d:-${guess:-/dev/nvme0n1}}; _resumed; fi
  [[ -b $d ]] || die "$d is not a disk"
  [[ $(basename "$d") != "$boot_dev" ]] || die "$d is the stick we booted from"
  if rehearsal && [[ $(lsblk -dno TRAN "$d" 2>/dev/null | tr -d ' ') != usb ]] && ! tm; then
    die "Rehearsal: $d is not a USB drive. A rehearsal never installs onto an internal disk. Nothing was changed."
  fi
  # The stick, also when /cdrom isn't mounted (web one-liner, toram) and the test above can't tell (review M2).
  # A here-string, not a pipe: with pipefail, grep -q quitting early could SIGPIPE lsblk and hide a match (SC2337).
  ! grep -qxE 'DONKEYBOX|DBXPAYLOAD|DBXMACINST' <<<"$(lsblk -no LABEL "$d" 2>/dev/null)" || die "$d is a DonkeyBox stick, not a disk to install to"
  # Optional pin (donkeybox.conf TARGET_SERIAL=...): any other disk is refused, whatever was typed or guessed.
  if [[ -n ${TARGET_SERIAL:-} ]]; then
    local ser; ser=$(lsblk -dno SERIAL "$d" 2>/dev/null | tr -d ' ')
    [[ $ser == "$TARGET_SERIAL" ]] || die "$d has serial '${ser:-none}', not TARGET_SERIAL=$TARGET_SERIAL from donkeybox.conf. Nothing was changed."
    ok "Target disk serial matches TARGET_SERIAL ($TARGET_SERIAL)"
  fi
  local size; size=$(lsblk -bdno SIZE "$d")
  (( size > MIN_DISK_GIB * 1024**3 )) || die "$d is $(human "$size"); DonkeyBox expects at least $MIN_DISK_GIB GiB (MIN_DISK_GIB)"
  TARGET=$d
  plan_sizes "$size"
  if ! tm && [[ ${SIZE_SCREEN:-yes} == yes ]]; then _waiting; size_screen $(( size / 1024**3 )); _resumed; fi
}
# Disk layout (Beast, Dec 31): ESP, boot, launcher A/B, Ubuntu (LUKS2, its own partition as before), then ONE pool
# partition (LVM) holding Windows, macOS and the shared volume as logical volumes, each encrypted on its own, then
# staging (deleted at the end, its space joins the pool as room to grow). Ubuntu takes the rest of the disk.
# Sizes (GiB) come from donkeybox.conf (SZ_WIN=250 SZ_MAC=250 SZ_SHARED=500 by default) and are shown on the sizing
# screen at install time, where they can be changed. SIZES=auto: shrunk to fit a smaller disk (shared first, then the
# two guests down to their minimum). SIZES=manual: exactly as set, or stop.
MIN_WIN=64 MIN_MAC=64 MIN_SHARED=8 MIN_UBUNTU=100 POOL_SLACK=2
plan_fixed() { echo $(( SZ_ESP + SZ_BOOT + 2 * SZ_LAUNCHER + SZ_STAGING + POOL_SLACK )); }
plan_ubuntu() { # plan_ubuntu TOTAL_GIB: what is left for Ubuntu with the current SZ_WIN/SZ_MAC/SZ_SHARED
  echo $(( $1 - $(plan_fixed) - SZ_WIN - SZ_MAC - SZ_SHARED ))
}
sizes_check() { # sizes_check TOTAL_GIB: empty if the split works, else one line saying why not
  local u; u=$(plan_ubuntu "$1")
  if [[ $ENABLE_WINDOWS == yes ]] && (( SZ_WIN < MIN_WIN )); then echo "Windows needs at least $MIN_WIN GiB (Windows 11 itself takes about 30)."
  elif [[ $ENABLE_MACOS == yes ]] && (( SZ_MAC < MIN_MAC )); then echo "macOS needs at least $MIN_MAC GiB (the system and one update)."
  elif (( SZ_SHARED > 0 && SZ_SHARED < MIN_SHARED )); then echo "Shared space: 0 (none) or at least $MIN_SHARED GiB."
  elif (( u < MIN_UBUNTU )); then echo "That leaves Ubuntu $u GiB: it needs at least $MIN_UBUNTU. Make something smaller."
  fi
}
plan_sizes() { # plan_sizes DISK_BYTES: sets SZ_WIN SZ_MAC SZ_SHARED SZ_UBUNTU SZ_POOL
  local total=$(( $1 / 1024**3 )) over r
  [[ $ENABLE_WINDOWS == yes ]] || SZ_WIN=0
  [[ $ENABLE_MACOS == yes ]] || SZ_MAC=0
  if [[ ${SIZES:-auto} == auto ]]; then
    over=$(( MIN_UBUNTU - $(plan_ubuntu "$total") ))
    if (( over > 0 )); then   # a smaller disk: the shared space gives way first...
      SZ_SHARED=$(( SZ_SHARED > over ? SZ_SHARED - over : 0 )); (( SZ_SHARED < MIN_SHARED )) && SZ_SHARED=0
      over=$(( MIN_UBUNTU - $(plan_ubuntu "$total") ))
    fi
    if (( over > 0 )); then   # ...then the two guests, shared out by size, never under their minimum
      local g=$(( SZ_WIN + SZ_MAC ))
      if (( g > 0 )); then
        (( SZ_WIN > 0 )) && { SZ_WIN=$(( SZ_WIN - (over * SZ_WIN + g - 1) / g )); (( SZ_WIN < MIN_WIN )) && SZ_WIN=$MIN_WIN; }
        (( SZ_MAC > 0 )) && { SZ_MAC=$(( SZ_MAC - (over * SZ_MAC + g - 1) / g )); (( SZ_MAC < MIN_MAC )) && SZ_MAC=$MIN_MAC; }
      fi
    fi
  fi
  r=$(sizes_check "$total")
  [[ -z $r ]] || die "The disk is too small for these choices ($total GiB): $r Switch a VM off in the menu, or use a bigger disk."
  SZ_UBUNTU=$(plan_ubuntu "$total"); SZ_POOL=$(( SZ_WIN + SZ_MAC + SZ_SHARED + POOL_SLACK ))
  info "Plan for $total GiB: Windows $SZ_WIN, macOS $SZ_MAC, shared $SZ_SHARED, Ubuntu $SZ_UBUNTU (+ $SZ_STAGING GiB room to grow after the install)"
}
# The sizing screen (Design C, Beast Dec 31): one small screen, not a partition manager. A row per guest and the shared
# space; Ubuntu takes the rest, so the total always adds up. Up/Down: 10 GiB more/less. Left/Right or Tab: another row.
# Digits: type a size. Enter: done (refused, with the reason, if a size is below its minimum). Reads keys from stdin.
size_screen() { # size_screen TOTAL_GIB
  local total=$1 rows=() i=0 n k k2 typed="" r v
  [[ $ENABLE_WINDOWS == yes ]] && rows+=(WIN)
  [[ $ENABLE_MACOS == yes ]] && rows+=(MAC)
  rows+=(SHARED)
  local -A label=([WIN]="Windows" [MAC]="macOS" [SHARED]="Shared (all three)")
  while true; do
    r=$(sizes_check "$total")
    [[ -t 1 ]] && printf '\e[H\e[J'   # redraw in place on a terminal
    printf '\n%s  Disk: %s GiB (a %s TB drive). Ubuntu gets whatever the others leave.%s\n\n' "$C_BOLD" "$total" "$(awk -v g="$total" 'BEGIN {printf "%.1f", g * 1.073741824 / 1000}')" "$C_0"
    for n in "${!rows[@]}"; do
      v=SZ_${rows[$n]}; local mark="  "; (( n == i )) && mark="> "
      printf '  %s%-20s %6s GiB%s\n' "$mark" "${label[${rows[$n]}]}" "${!v}" "$( (( n == i )) && [[ -n $typed ]] && echo "   (typing $typed)")"
    done
    printf '    %-20s %6s GiB\n\n' "Ubuntu (the rest)" "$(plan_ubuntu "$total")"
    if [[ -n $r ]]; then printf '  %s%s%s\n' "$C_R" "$r" "$C_0"; else printf '  %s\n' "Looks good."; fi
    printf '  Up/Down: 10 GiB more/less. Left/Right: another row. Type a number to set it. Enter: done.\n'
    IFS= read -rsn1 k || return 0
    if [[ $k == $'\e' ]]; then read -rsn2 -t 0.1 k2 || true; k+=$k2; fi
    v=SZ_${rows[$i]}
    case $k in
      [0-9]) typed+=$k; printf -v "$v" '%d' "$((10#$typed))" ;;
      $'\x7f'|$'\b') typed=${typed%?}; printf -v "$v" '%d' "$((10#${typed:-0}))" ;;
      $'\e[A') typed=""; printf -v "$v" '%d' $(( ${!v} + 10 )) ;;
      $'\e[B') typed=""; printf -v "$v" '%d' $(( ${!v} >= 10 ? ${!v} - 10 : 0 )) ;;
      $'\e[C'|$'\t') typed=""; i=$(( (i + 1) % ${#rows[@]} )) ;;
      $'\e[D') typed=""; i=$(( (i + ${#rows[@]} - 1) % ${#rows[@]} )) ;;
      '') [[ -z $r ]] && break; typed="" ;;   # Enter
    esac
    (( ${!v} < 0 )) && printf -v "$v" '%d' 0
  done
  SZ_UBUNTU=$(plan_ubuntu "$total"); SZ_POOL=$(( SZ_WIN + SZ_MAC + SZ_SHARED + POOL_SLACK ))
  ok "Sizes: Windows $SZ_WIN, macOS $SZ_MAC, shared $SZ_SHARED, Ubuntu $SZ_UBUNTU GiB"
}

# shellcheck disable=SC2120  # the optional path argument is only for the tests
secure_boot_on() { # the firmware's own SecureBoot variable: 4 attribute bytes, then 1 = on
  local v=${1:-/sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c}
  [[ -r $v ]] && [[ $(od -An -tu1 -j4 -N1 "$v" 2>/dev/null | tr -d ' ') == 1 ]]
}

p_preflight() {
  info "Machine: $(cat /sys/class/dmi/id/sys_vendor 2>/dev/null) $(cat /sys/class/dmi/id/product_version 2>/dev/null)"
  info "CPU:$(grep -m1 'model name' /proc/cpuinfo | cut -d: -f2) ($THREADS threads)  RAM: $RAM_GIB GiB  AI GPU: $GPU_VENDOR"
  grep -qE '\b(svm|vmx)\b' /proc/cpuinfo || warn "This CPU shows no virtualization support (SVM/VT-x): the VMs won't run."
  (( RAM_GIB >= 15 )) || warn "Only $RAM_GIB GiB RAM: Windows + macOS VMs want 16 GiB or more."
  (( THREADS >= 4 )) || warn "Only $THREADS CPU threads: the VMs will be slow."
  [[ -e /dev/kvm ]] || warn "/dev/kvm missing: turn on SVM/virtualization in the BIOS before the VM phases."
  # Install with Secure Boot off: rEFInd is only signed (with this laptop's own key) near the end, and that key needs one
  # confirmation at a restart. Turning it on afterwards is automated (p_secureboot, donkeybox-secureboot).
  if secure_boot_on; then
    warn "Secure Boot is ON. Please install with it OFF (F1 at power-on > Security > Secure Boot). DonkeyBox signs everything for it, and you can turn it back on once it's done."
  fi
  if [[ $OFFLINE == yes ]]; then ok "Preflight passed (offline: everything comes from the stick's payload)"; return 0; fi
  local u net=no   # any one answering is enough (some sites refuse wget's quick checks)
  for u in https://github.com https://releases.ubuntu.com https://www.google.com; do
    wget -q --timeout=10 -O /dev/null "$u" && { net=yes; break; }
  done
  [[ $net == yes ]] || die "No internet. Connect Wi-Fi and run again."
  if ! command -v curl >/dev/null; then   # the Ubuntu live session ships wget but not curl
    run_apt "Package lists" update
    run_apt "Install curl" install -y curl
  fi
  ok "Preflight passed"
}

MSDM_FW=/sys/firmware/acpi/tables/MSDM   # the firmware's Windows key table (a test points it elsewhere)
MSDM_RECORD_FW=no   # yes: the stick's key table is another machine's and you chose this machine's own (p_msdm)
p_msdm() {
  local t=$MSDM_FW mnt="" rw=no
  mnt=$(findmnt -no TARGET -T "$REPO" 2>/dev/null || true)
  if [[ ! -w $REPO ]]; then
    if mount -o remount,rw "$mnt" 2>>"$LOG_FILE"; then rw=yes; else warn "Stick is read-only; MSDM copy not saved."; fi
  fi
  if [[ ! -r $t ]]; then warn "No MSDM table in firmware: Windows will need a key later."; _msdm_ro "$rw" "$mnt"; return 0; fi
  mkdir -p "$PRIVATE" 2>/dev/null || true   # a read-only stick: warned above, no copy, carry on
  if [[ -f $PRIVATE/msdm.bin ]]; then   # the stick's copy survives every rebuild: never overwritten, only compared
    if cmp -s "$t" "$PRIVATE/msdm.bin"; then ok "Stick's msdm.bin vs firmware MSDM: SHA256 MATCH"
    elif [[ ${ENABLE_WINDOWS:-yes} != yes ]]; then warn "Stick's msdm.bin is another machine's key table (no Windows VM: doesn't matter)"
    else
      # Decided here, BEFORE the wipe: it used to warn, wipe, and then stop for good at the Windows step (review H2).
      warn "Stick's msdm.bin vs firmware MSDM: SHA256 MISMATCH. The stick's key table is from another machine."
      info "Both copies are kept. The Windows VM always uses the key in THIS machine's firmware."
      if tm || ask_yes "Use this machine's own Windows key for the Windows VM? (n stops here, nothing wiped)" n; then
        MSDM_RECORD_FW=yes; ok "The Windows VM gets this machine's key table (the stick's copy stays as it is)"
      else _msdm_ro "$rw" "$mnt"
        die "Stopped. Nothing was wiped. Use the stick made for this machine, say yes next time, or switch the Windows VM off in the menu."
      fi
    fi
  else
    if cp "$t" "$PRIVATE/msdm.bin" 2>>"$LOG_FILE" && sync; then ok "Saved firmware MSDM table to the stick (private/, never committed)"
    else warn "Couldn't save the MSDM copy to the stick (carrying on: the Windows VM reads the firmware itself)."; fi
  fi
  _msdm_ro "$rw" "$mnt"
  ok "OEM Windows key found in the firmware (never shown: screenshots and logs would keep it)"
}
# The stick's live partition back to read-only once the copy is saved: a hard reset mid-run must not catch the
# partition the live system runs from open for writing (review L7).
_msdm_ro() { [[ $1 == yes && -n $2 ]] && { sync; mount -o remount,ro "$2" 2>>"$LOG_FILE" || true; }; return 0; }
# The stick's MSDM copy is remembered by its hash only (on staging), so the Windows steps can check that the
# firmware they hand to the VM is still the one saved at the start. Contents are never printed or logged.
msdm_record() {
  [[ -d $STATE_DIR && ! -f $STATE_DIR/msdm.sha256 ]] || return 0   # recorded once, at the start (a resume keeps it)
  local src=$PRIVATE/msdm.bin; [[ $MSDM_RECORD_FW == yes ]] && src=$MSDM_FW
  [[ -r $src ]] || return 0
  sha256sum "$src" | cut -d' ' -f1 >"$STATE_DIR/msdm.sha256"; chmod 600 "$STATE_DIR/msdm.sha256"
}
msdm_verify() {
  local t=$MSDM_FW rec=$STATE_DIR/msdm.sha256
  [[ -f $rec ]] || rec=/var/lib/donkeybox/msdm.sha256
  if [[ ! -r $t ]]; then warn "No MSDM table in this firmware: Windows will need a key later."; return 0; fi
  if [[ ! -f $rec ]]; then warn "No saved MSDM hash from the live session: can't compare (carrying on)."; return 0; fi
  if [[ $(sha256sum "$t" | cut -d' ' -f1) == "$(cat "$rec")" ]]; then ok "msdm.bin vs firmware MSDM: SHA256 MATCH"
  else die "msdm.bin vs firmware MSDM: SHA256 MISMATCH. The stick's key table is not this machine's. Stopped before the Windows step."; fi
}

# Nothing may still use the disk we're about to wipe, or sfdisk refuses it: an earlier try's staging or half-done
# Ubuntu install, swap, or an old Linux's LVM volumes that the live session switched on by itself.
release_disk() { # release_disk /dev/DISK
  local p t
  umount -R /target 2>/dev/null || true
  while read -r p t; do   # innermost first
    swapoff "$p" 2>/dev/null || true
    if findmnt -rn -S "$p" >/dev/null; then fuser -km "$p" >/dev/null 2>&1 || true; sleep 1; umount -A "$p" 2>>"$LOG_FILE" || true; fi
    case $t in lvm|crypt) dmsetup remove --retry "$p" >>"$LOG_FILE" 2>&1 || true ;; esac
  done < <(lsblk -lnpo NAME,TYPE "$1" | tac)
}

p_partition() {
  pick_disk
  # Another attached disk with DonkeyBox's partition names (an old DonkeyBox SSD): stop before anything is wiped.
  local other others=()
  while read -r other; do [[ -n $other && $other != "$TARGET" ]] && others+=("$other"); done < <(dbx_disks)
  if ((${#others[@]})); then
    for other in "${others[@]}"; do warn "Another DonkeyBox disk is attached: $(disk_desc "$other")"; done
    die "Unplug the other DonkeyBox disk before installing (its partitions have the same names). Nothing was changed."
  fi
  DBX_DISK=$TARGET
  info "What is on $TARGET now (all of it goes):"
  lsblk -no NAME,SIZE,FSTYPE,LABEL,PARTLABEL "$TARGET" 2>/dev/null | sed 's/^/    /'
  printf '\n%sThis ERASES EVERYTHING on %s (%s %s).%s\n' "$C_BOLD$C_R" "$TARGET" \
    "$(lsblk -dno MODEL "$TARGET")" "$(lsblk -dno SERIAL "$TARGET")" "$C_0"
  tm || ask_exact "Last chance." ERASE || die "Stopped. Nothing was changed."
  release_disk "$TARGET"
  wipefs -a "$TARGET" >>"$LOG_FILE"
  # The old data goes for real, not just its partition table (review L2): one TRIM of the whole disk. Real hardware
  # only: a practice VM's virtual disk can hang for minutes on a big discard (Dec 21). Not supported: carries on.
  if [[ $(systemd-detect-virt 2>/dev/null || true) =~ ^(none|)$ ]]; then
    timeout 300 blkdiscard -f "$TARGET" >>"$LOG_FILE" 2>&1 && ok "Old data discarded (TRIM of the whole disk)" ||
      info "Disk discard not supported or took too long: carrying on (the old data stays readable in the free gaps)"
  fi
  sfdisk --wipe always --wipe-partitions always "$TARGET" >>"$LOG_FILE" <<EOF
label: gpt
size=${SZ_ESP}GiB,      type=U, name=donkeybox-esp
size=${SZ_BOOT}GiB,     type=L, name=donkeybox-boot
size=${SZ_LAUNCHER}GiB, type=L, name=donkeybox-launcher-a
size=${SZ_LAUNCHER}GiB, type=L, name=donkeybox-launcher-b
size=${SZ_UBUNTU}GiB,   type=L, name=donkeybox-ubuntu
size=${SZ_POOL}GiB,     type=L, name=donkeybox-pool
size=${SZ_STAGING}GiB,  type=L, name=donkeybox-staging
EOF
  partprobe "$TARGET"; udevadm settle
  mkfs.ext4 -q -F -L DBOX-STAGE "$(bylabel donkeybox-staging)"
  ok "Partitioned $TARGET (Windows, macOS and the shared volume share the pool partition; staging joins it at the end)"
  lsblk -o NAME,SIZE,PARTLABEL "$TARGET" | sed 's/^/    /'
}

mount_staging() {
  mkdir -p "$STAGING"
  # A stop between partitioning and formatting staging leaves it unformatted: say how out (crash table, review).
  mountpoint -q "$STAGING" || mount "$(bylabel donkeybox-staging)" "$STAGING" 2>>"$LOG_FILE" ||
    die "The staging partition can't be mounted (DonkeyBox likely stopped right after partitioning). Start over: donkeybox --fresh"
  mkdir -p "$STATE_DIR" "$STAGING/downloads"
  touch "$STATE"
  # Move the log onto the SSD so it survives the reboot.
  [[ -f $STATE_DIR/donkeybox.log ]] || cp -f "$LOG_FILE" "$STATE_DIR/donkeybox.log" 2>/dev/null || true
  LOG_FILE=$STATE_DIR/donkeybox.log
}

p_deps_live() {
  if [[ $OFFLINE != yes ]]; then
    run_metered "Enable universe" 0 "echo 0" -- add-apt-repository -y -n universe
    run_apt "Package lists" update
  fi
  run_apt "Install build tools + MAME" install -y wimtools xorriso curl git python3 mame qemu-utils parted 7zip exfatprogs dmg2img
}

p_donkey_kong() {
  # Mandatory. Beast's orders. Donkey Kong is the main event; the install progress
  # rides along in a side panel of the arcade cabinet (CABINET_PANEL=no for the game alone).
  # bigsad: Pac-Man instead, same cabinet in maze colors. Its ROM is optional: without pacman.zip (or if it doesn't
  # match this MAME) MAME is still installed, nothing is loaded and a big frown takes the game's place.
  local view="DonkeyBox Cabinet" sysplug=/usr/share/games/mame/plugins mame game=dkong title="Donkey Kong" z
  pgrep -x mame >/dev/null && return 0   # already up (started early in the window)
  if [[ ${BIGSAD:-no} == yes ]]; then
    game=pacman title=Pac-Man
    PATH=$PATH:/usr/games command -v mame >/dev/null || run_apt "Install MAME" install -y mame
    ROMS=$(find_roms pacman) || { _no_game "no pacman.zip (put yours in donkeybox/roms/ on the stick for Pac-Man)"; return 0; }
  else
    ROMS=$(find_roms) || die "No dkong.zip found (kit, or a plugged-in DonkeyBox stick). No ROM, no DonkeyBox."
  fi
  if [[ $ROMS != "$REPO/roms" && -w $REPO ]]; then   # keep a copy with the kit so the game stays after the stick is gone
    mkdir -p "$REPO/roms" && cp -f "$ROMS/$game.zip" "$REPO/roms/"
    # Pac-Man's MAME set is a clone of puckman: a split set needs that parent zip next to it.
    [[ $game == pacman && -f $ROMS/puckman.zip ]] && cp -f "$ROMS/puckman.zip" "$REPO/roms/"
    ROMS=$REPO/roms
  fi
  PATH=$PATH:/usr/games command -v mame >/dev/null || run_apt "Install MAME" install -y mame
  # Ubuntu puts MAME in /usr/games, which sudo leaves off PATH: always use the full path.
  mame=$(PATH=$PATH:/usr/games:/usr/local/games command -v mame) || die "MAME isn't installed (apt install mame)."
  [[ ${CABINET_PANEL:-yes} == yes ]] || view="Game Only"
  [[ -d $sysplug ]] || sysplug=/usr/share/mame/plugins
  [[ -n $DASH_DIR ]] && _dash_write "" 0 ""
  # Arcade ROM sets must match what this MAME version expects; check before launching.
  if ! "$mame" -verifyroms "$game" -rompath "$ROMS" >>"$LOG_FILE" 2>&1; then
    "$mame" -verifyroms "$game" -rompath "$ROMS" 2>&1 | tail -n 8
    z="$ROMS/$game.zip doesn't match this MAME ($("$mame" -version 2>/dev/null | cut -d' ' -f1))"
    [[ $game == pacman ]] && { _no_game "$z (a split set also needs puckman.zip)"; return 0; }
    die "$z. Get a dkong set for that version."
  fi
  local win_env=()   # inside the all-in-one window: X11 (so the window can pull the game in) + pause requests
  [[ -n ${DONKEYBOX_UI_DIR:-} ]] && win_env=(SDL_VIDEODRIVER=x11 DONKEYBOX_PAUSE="$DONKEYBOX_UI_DIR/pause")
  # Inside a VM (practice runs) the guest's audio clock drifts and small buffers crackle: give MAME and the
  # sound server more slack there. Real hardware keeps the low-latency defaults.
  local snd=()
  if [[ $(systemd-detect-virt 2>/dev/null || true) != none ]]; then
    win_env+=(PULSE_LATENCY_MSEC=120 PIPEWIRE_LATENCY=4096/48000 SDL_AUDIO_SAMPLES=4096)
    snd=(-samplerate 48000 -audio_latency 4)
  fi
  # By name alone MAME picked the slanted face of this font: give it the upright file.
  local font=/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf; [[ -f $font ]] || font="DejaVu Sans Mono"
  # 8>&- on the whole background job: the game outlives a failed run, and the shell waiting on it must not keep
  # DonkeyBox's run lock (fd 8), or a rerun says "already running in its window" (practice run 28).
  { as_user env DONKEYBOX_STATUS=/tmp/donkeybox-status.txt DONKEYBOX_PANEL="${CABINET_PANEL:-yes}" DONKEYBOX_THEME="$(dbx_theme)" "${win_env[@]}" \
      "$mame" "$game" -rompath "$ROMS" -artpath "$REPO/scripts/mame/artwork" \
      -pluginspath "$sysplug;$REPO/scripts/mame/plugins" -plugin donkeybox \
      -view "$view" -uifont "$font" -window -skip_gameinfo "${snd[@]}" >>"$LOG_FILE" 2>&1 || true; } 8>&- &   # || true: closing MAME isn't a DonkeyBox failure
  ok "$title is up. Play while the downloads run; progress is in the cabinet's side panel, here, and on the dashboard."
}
# bigsad without a working Pac-Man: MAME stays installed, nothing is loaded, and the window shows a big frown.
_no_game() {
  [[ -n ${DONKEYBOX_UI_DIR:-} ]] && touch "$DONKEYBOX_UI_DIR/nogame"
  info "bigsad: $1. MAME is installed, no game loaded. A big frown takes its place."
}

p_downloads() {
  if fake || [[ $ENABLE_WINDOWS != yes ]]; then   # stand-in guests (or no Windows VM): no Windows downloads
    ok "No Windows downloads needed ($(fake && echo 'stand-in guests' || echo 'Windows VM off'))."
    return 0
  fi
  if [[ $OFFLINE == yes ]]; then   # ready-to-go stick: checked against SHA256SUMS before anything was wiped
    local v; v=$(pl virtio/virtio-win.iso); [[ -f $STAGING/payload/virtio/virtio-win.iso ]] && v=$STAGING/payload/virtio/virtio-win.iso
    run_metered "virtio-win.iso (from the stick)" "$(stat -c %s "$v")" "stat -c %s '$STAGING/downloads/virtio-win.iso' 2>/dev/null || echo 0" -- \
      cp "$v" "$STAGING/downloads/virtio-win.iso"
    WIN_ISO=$(pl_glob 'windows/*.[iI][sS][oO]') || die "No Windows ISO in the payload."
    ok "Windows ISO from the stick: $(basename "$WIN_ISO") $(human "$(stat -c %s "$WIN_ISO")") (SHA256 checked with the payload)"
    [[ -f $(pl windows/autounattend.xml) ]] && ok "Unattended XML from the stick: your answer file (no key, no password)"
    return 0
  fi
  download "$VIRTIO_URL" "$STAGING/downloads/virtio-win.iso" "virtio-win.iso"
  sha256_is "$STAGING/downloads/virtio-win.iso" "$VIRTIO_SHA256" ||
    { rm -f "$STAGING/downloads/virtio-win.iso"; die "virtio-win.iso: SHA256 MISMATCH with the pinned release (deleted). Run DonkeyBox again to download it again."; }
  ok "virtio-win.iso: SHA256 MATCH (pinned release)"
  # Windows ISO: Microsoft's links expire, so you click through it in Firefox.
  # Downloads goes straight to the SSD (bind mount), never to RAM or the stick.
  local dl; dl=$(eval echo "~$LIVE_USER")/Downloads
  mkdir -p "$dl" "$STAGING/downloads/firefox"; chown "$LIVE_USER" "$STAGING/downloads/firefox"
  mountpoint -q "$dl" || mount --bind "$STAGING/downloads/firefox" "$dl"
  if ! WIN_ISO=$(win_iso); then
    info "Opening Microsoft's Windows 11 page. Choose: Download Windows 11 Disk Image (ISO) for x64 devices, English (United States), 64-bit Download."
    open_page "$WIN_URL"
    export dl; export -f win_iso
    run_metered "Windows 11 ISO (download page)" 0 \
      "ls -1 '$dl' | grep -i '\\.iso' | while read -r f; do stat -c %s '$dl'/\"\$f\"; done | sort -n | tail -1" -- \
      bash -c 'until win_iso >/dev/null; do sleep 3; done'
    WIN_ISO=$(win_iso); close_page
  fi
  ok "Windows ISO: $(basename "$WIN_ISO") $(human "$(stat -c %s "$WIN_ISO")")"
  cache_put "$WIN_ISO"
  info "SHA256 (compare with Microsoft's list on the download page):"; sha256sum "$WIN_ISO" | tee -a "$LOG_FILE"

  # Unattended XML: open the generator with your saved options so you can tweak them.
  local url; url=$(sed -n 's/.*<!--\(https:\/\/schneegans\.de\/windows\/unattend-generator\/?[^<]*\)-->.*/\1/p' \
    "$REPO/windows/autounattend.sample.xml" | head -1)
  info "Opening the unattend generator with your options pre-selected (edition = Firmware, no key)."
  info "Change anything you like, then Download the XML. Or just close it to use the sample."
  open_page "$url"
  tm || { _waiting; read -r -p "Press Enter when done. " _; _resumed; }
  close_page
}

p_macos_fetch() {
  local k=$STAGING/downloads/OSX-KVM
  if [[ $OFFLINE == yes && -f $(pl macos/OSX-KVM.tar.gz) && -f $(pl macos/BaseSystem.dmg) ]]; then   # from the stick
    mkdir -p "$k"; tar -xzf "$(pl macos/OSX-KVM.tar.gz)" -C "$k" --strip-components=1
    run_metered "Convert macOS recovery image (from the stick)" "$(stat -c %s "$(pl macos/BaseSystem.dmg)")" \
      "stat -c %s '$STAGING/downloads/BaseSystem.img' 2>/dev/null || echo 0" -- \
      qemu-img convert "$(pl macos/BaseSystem.dmg)" -O raw "$STAGING/downloads/BaseSystem.img"
    return 0
  fi
  [[ $OFFLINE == yes ]] && warn "No macOS recovery image on the stick: fetching it (needs network)."
  command -v git >/dev/null || run_apt "Install git" install -y git   # not in the live session by default
  [[ -f $k/fetch-macOS-v2.py ]] || rm -rf "$k"   # a half-finished clone from an earlier try
  [[ -f $k/fetch-macOS-v2.py ]] || run_metered "Clone OSX-KVM" 0 "du -sb '$k' 2>/dev/null | cut -f1" -- \
    bash -c 'git init -q "$1" && git -C "$1" fetch -q --depth 1 "$2" "$3" && git -C "$1" checkout -q FETCH_HEAD' _ "$k" "$OSXKVM_URL" "$OSXKVM_COMMIT"
  local v=$MACOS_VERSION
  echo "$v" >"$STATE_DIR/macos-version"
  if [[ -n $CACHE_DIR && -f $CACHE_DIR/BaseSystem.dmg ]]; then
    cp "$CACHE_DIR"/BaseSystem.* "$k"/; ok "macOS recovery image from the test cache"
  else
    # fetch-macOS-v2.py draws its own progress bar.
    (cd "$k" && python3 fetch-macOS-v2.py -s "$v") | tee -a "$LOG_FILE"
  fi
  local dmg; dmg=$(ls "$k"/com.apple.recovery.boot/*.dmg 2>/dev/null | head -1 || true)
  [[ -n $dmg ]] || dmg=$(ls "$k"/*.dmg | head -1)
  cache_put "$dmg"; [[ -f ${dmg%.dmg}.chunklist ]] && cache_put "${dmg%.dmg}.chunklist"
  run_metered "Convert macOS recovery image" "$(stat -c %s "$dmg")" \
    "stat -c %s '$STAGING/downloads/BaseSystem.img' 2>/dev/null || echo 0" -- \
    qemu-img convert "$dmg" -O raw "$STAGING/downloads/BaseSystem.img"
}

p_winiso() {
  local dl tree=$STAGING/build/win src=/mnt/donkeybox-winsrc vio=/mnt/donkeybox-virtio out=$STAGING/downloads/Win11_donkeybox_autounattend.iso
  dl=$(eval echo "~$LIVE_USER")/Downloads
  msdm_verify   # the Windows step: the key table must still be this machine's
  WIN_ISO=$(win_iso) || die "No Windows ISO (over 4 GB) in $dl. Download it again and rerun."
  rm -rf "$tree"; mkdir -p "$tree" "$src" "$vio"
  mount -o loop,ro "$WIN_ISO" "$src"
  run_metered "Copy Windows ISO contents" "$(du -sb "$src" | cut -f1)" "du -sb '$tree' | cut -f1" -- cp -a "$src/." "$tree/"
  umount "$src"; chmod -R u+w "$tree"

  local wim=$tree/sources/install.wim
  if [[ -f $wim ]] && (( $(stat -c %s "$wim") > 4000 * 1024**2 )); then
    run_metered "Split install.wim under 4 GB" "$(stat -c %s "$wim")" \
      "stat -c %s '$tree'/sources/install*.swm 2>/dev/null | awk '{s+=\$1} END{print s+0}'" -- \
      wimlib-imagex split "$wim" "$tree/sources/install.swm" 3800
    rm -f "$wim"
  fi

  mount -o loop,ro "$STAGING/downloads/virtio-win.iso" "$vio"
  local d; for d in viostor vioscsi NetKVM; do
    mkdir -p "$tree/\$WinPEDriver\$/$d"; cp -a "$vio/$d/w11/amd64/." "$tree/\$WinPEDriver\$/$d/"
  done
  umount "$vio"; ok "VirtIO disk + network drivers added to \$WinPEDriver\$"

  # Started at each logon (All Users Startup): Donkey Kong from the Extras disc, Claude (see prep_xml.py).
  mkdir -p "$tree/donkeybox"; cp "$REPO"/scripts/vm-extras/DonkeyBox-{Logon,Setup,GuestTools}.cmd "$tree/donkeybox/"
  # This laptop's own drivers (Wi-Fi, Radeon, fingerprint, audio), exported from its factory Windows when the stick was
  # built (donkeybox.ps1 Export-LaptopDrivers): Windows installs them in its setup step, so the Wi-Fi card works the
  # moment it is handed over (it is the only network Windows has then).
  local drv; drv=$(pl private/windows-drivers)
  if [[ -d $drv ]] && compgen -G "$drv/*/*.inf" >/dev/null; then
    cp -a "$drv" "$tree/donkeybox/drivers"
    : >"$STAGING/downloads/win-laptop-drivers"   # p_win_install notes it in vm.conf (the Wi-Fi hand-over needs it)
    ok "This laptop's Windows drivers added ($(find "$drv" -name '*.inf' | wc -l) drivers, $(du -sh "$drv" | cut -f1))"
  else
    rm -f "$STAGING/downloads/win-laptop-drivers"
    warn "No drivers from this laptop's factory Windows on the stick: Windows gets Wi-Fi, Radeon and fingerprint drivers from Windows Update only (the Wi-Fi card stays with the launcher until it has one)"
  fi
  if [[ ${ENABLE_CLAUDE:-yes} == yes ]]; then
    cp "$REPO/scripts/vm-extras/install-claude.ps1" "$tree/donkeybox/"
    [[ ${CLAUDE_DESKTOP:-yes} == yes ]] || : >"$tree/donkeybox/claude-nodesktop"
  fi
  # Your answer file on the stick wins; then the newest XML you downloaded from the generator; otherwise the sample.
  local xml; xml=$(ls -t "$dl"/autounattend*.xml 2>/dev/null | head -1 || true)
  [[ $OFFLINE == yes && -f $(pl windows/autounattend.xml) ]] && xml=$(pl windows/autounattend.xml)
  if [[ -n $xml ]]; then info "Using your XML: $(basename "$xml")"; else xml=$REPO/windows/autounattend.sample.xml; info "Using the sample XML"; fi
  if grep -q '@@DONKEYBOX_PASSWORD_B64@@' "$xml"; then
    local pw; trace_pause; if tm; then pw=$TEST_PASSWORD; else ask_secret pw "Windows account password"; fi
    export DONKEYBOX_WIN_PASSWORD=$pw; unset pw; trace_resume
  fi
  DONKEYBOX_WIN_SHUTDOWN=yes \
  DONKEYBOX_WIN_AUTO_ACTIVATE=${WIN_AUTO_ACTIVATE:-no} python3 -I "$REPO/scripts/prep_xml.py" "$xml" "$tree/autounattend.xml" "$REPO/windows/disk-layout.fragment.xml" | tee -a "$LOG_FILE"
  unset DONKEYBOX_WIN_PASSWORD

  local efi=efi/microsoft/boot/efisys_noprompt.bin; [[ -f $tree/$efi ]] || efi=efi/microsoft/boot/efisys.bin
  run_metered "Build unattended Windows ISO (BIOS + UEFI)" "$(du -sb "$tree" | cut -f1)" \
    "stat -c %s '$out' 2>/dev/null || echo 0" -- \
    xorriso -as mkisofs -iso-level 3 -J -joliet-long -R -V WIN11_DONKEYBOX \
      -b boot/etfsboot.com -no-emul-boot -boot-load-size 8 \
      -eltorito-alt-boot -e "$efi" -no-emul-boot -o "$out" "$tree"
  rm -rf "$tree"
  ok "Built $(basename "$out") (VM ONLY: wipes the VM's disk 0)"
}

p_ubuntu_install() {
  # The stick was left in and booted again after Ubuntu went on: never install over it (--fresh wipes this marker).
  if [[ -f $STATE_DIR/ubuntu-installed ]]; then ok "Ubuntu is already installed on this disk: leaving it alone"; return 0; fi
  # Copy the kit onto the SSD so the installed system can pick it up after the reboot.
  rm -rf "$STATE_DIR/repo"; mkdir -p "$STATE_DIR/repo"
  # Your ROM comes along (it's yours, on your own disk) so Donkey Kong plays during the VM builds too.
  tar -C "$REPO" --exclude=private --exclude=.git -cf - . | tar -C "$STATE_DIR/repo" -xf -
  # Settings from the stick's own donkeybox.conf follow you into the installed Ubuntu.
  local over; over="$(dirname "$REPO")/donkeybox.conf"
  [[ -f $over ]] && { printf '\n# ---- from the stick ----\n'; cat "$over"; } >>"$STATE_DIR/repo/donkeybox.conf"
  [[ -f $STATE_DIR/menu.conf ]] && { printf '\n# ---- from the setup menu ----\n'; cat "$STATE_DIR/menu.conf"; } >>"$STATE_DIR/repo/donkeybox.conf"

  local user pw pass hash disk
  if tm; then user=$TEST_USER; trace_pause; pw=$TEST_PASSWORD pass=$TEST_PASSWORD; trace_resume
  else
    # Ubuntu takes only small letters, digits, - and _ here; anything else would stop its installer after the wipe.
    while :; do
      _waiting; read -r -p "Ubuntu user name [beast]: " user; user=${user:-beast}; user=${user,,}
      if [[ ! $user =~ ^[a-z_][a-z0-9_-]{0,31}$ ]]; then warn "Use small letters, digits, - or _ (starting with a letter, 32 at most)."
      elif [[ $user != "$LIVE_USER" ]] && { getent passwd "$user" || getent group "$user"; } >/dev/null; then warn "Ubuntu uses the name $user itself: pick another."
      else break; fi
    done
    ask_secret pw "Ubuntu login password for $user"
    ask_secret pass "Ubuntu disk encryption passphrase (LUKS, asked at every boot)"
  fi
  trace_pause; hash=$(openssl passwd -6 -stdin <<<"$pw"); unset pw; trace_resume
  disk=$(lsblk -no PKNAME "$(bylabel donkeybox-ubuntu)"); disk=/dev/$disk
  psize() { lsblk -bno SIZE "$(bylabel "$1")"; }
  # The answer file holds the disk passphrase: in RAM (/run), never on the unencrypted staging partition, where a
  # crash used to leave it until the next run (review L1). Nothing reads it after the reboot.
  local ai=/run/donkeybox-autoinstall; mkdir -p "$ai"; chmod 700 "$ai"
  local SSH_PKG="" TEST_YAML="" TEST_LATE=""
  if tm; then   # test VMs need nobody to type a password: SSH key, self-unlocking disk, auto login
    SSH_PKG="openssh-server, "
    local pub; pub=$(test_pubkey)
    TEST_YAML="  ssh: {install-server: true, allow-pw: true${pub:+, authorized-keys: ['$pub']}}"
    local kf=/etc/cryptsetup-keys.d/donkeybox-root.key
    # The installer logs every late-command in full: hand it the test password in a file, never on the command line.
    trace_pause; ( umask 077; printf %s "$TEST_PASSWORD" >"$ai/test-pass" ); trace_resume
    TEST_LATE="    - mkdir -p /target/etc/cryptsetup-keys.d && dd if=/dev/urandom of=/target$kf bs=64 count=1 status=none && chmod 400 /target$kf
    - cryptsetup luksAddKey --key-file=$ai/test-pass $(bylabel donkeybox-ubuntu) /target$kf
    - shred -u $ai/test-pass
    - sed -i -E 's|^(\\S+\\s+\\S+)\\s+none|\\1 $kf|' /target/etc/crypttab
    - echo 'KEYFILE_PATTERN=\"/etc/cryptsetup-keys.d/*.key\"' >>/target/etc/cryptsetup-initramfs/conf-hook
    - echo UMASK=0077 >>/target/etc/initramfs-tools/initramfs.conf
    - curtin in-target -- update-initramfs -u -k all
    - printf '[daemon]\\nAutomaticLoginEnable=true\\nAutomaticLogin=$user\\n' >/target/etc/gdm3/custom.conf
    - echo '$user ALL=(ALL) NOPASSWD:ALL' >/target/etc/sudoers.d/donkeybox-test && chmod 440 /target/etc/sudoers.d/donkeybox-test
    - printf 'GRUB_CMDLINE_LINUX_DEFAULT=\"\$GRUB_CMDLINE_LINUX_DEFAULT bgrt_disable\"\\n' >/target/etc/default/grub.d/donkeybox-test.cfg && curtin in-target -- update-grub
"
  fi
  local q; trace_pause; q=${pass//\'/\'\'}; unset pass; trace_resume
  # Offline (ready-to-go stick): the installer has only the ISO, so no extra packages and no SSH server here;
  # installed_main installs them from the payload after the reboot. Test runs get the SSH key now.
  # No Ubuntu updates during the install (the installer runs unattended-upgrades whenever it has a network: ~15 min):
  # its sources get only the release suite, and late-commands put the full list back (late-commands run after that step).
  local NOUPD="disable_suites: [updates, security, backports]"
  local SOURCES_BACK="    - cp /target/opt/donkeybox/scripts/ubuntu.sources /target/etc/apt/sources.list.d/ubuntu.sources
"
  local PKG_YAML="  packages: [${SSH_PKG}mame, qemu-system-x86, qemu-utils, ovmf, swtpm, swtpm-tools, cryptsetup, lvm2, exfatprogs, dmidecode, git, curl, python3]
  apt: {$NOUPD}"
  if [[ $OFFLINE == yes ]]; then
    PKG_YAML="  apt: {geoip: false, fallback: offline-install, $NOUPD}"
    TEST_YAML=""
    local pub; pub=$(test_pubkey)
    if tm && [[ -n $pub ]]; then
      TEST_LATE+="    - install -d -m 700 /target/home/$user/.ssh && echo '$pub' >/target/home/$user/.ssh/authorized_keys && chmod 600 /target/home/$user/.ssh/authorized_keys && curtin in-target -- chown -R $user:$user /home/$user/.ssh
"
    fi
  fi
  cat >"$ai/autoinstall.yaml" <<EOF
autoinstall:
  version: 1
  interactive-sections: []
  locale: en_US.UTF-8
  keyboard: {layout: us}
  timezone: ${TIMEZONE:-America/Phoenix}
  identity: {hostname: donkeybox, realname: '$user', username: '$user', password: '$hash'}
  storage:
    config:
    - {type: disk, id: disk0, path: $disk, ptable: gpt, preserve: true}
    - {type: partition, id: p1, device: disk0, number: $P_ESP, size: $(psize donkeybox-esp), preserve: true, flag: boot, grub_device: true}
    - {type: partition, id: p2, device: disk0, number: $P_BOOT, size: $(psize donkeybox-boot), preserve: true}
    - {type: partition, id: p3, device: disk0, number: $P_LA, size: $(psize donkeybox-launcher-a), preserve: true}
    - {type: partition, id: p4, device: disk0, number: $P_LB, size: $(psize donkeybox-launcher-b), preserve: true}
    - {type: partition, id: p5, device: disk0, number: $P_UBUNTU, size: $(psize donkeybox-ubuntu), preserve: true}
    - {type: partition, id: p6, device: disk0, number: $P_POOL, size: $(psize donkeybox-pool), preserve: true}
    - {type: partition, id: p7, device: disk0, number: $P_STAGING, size: $(psize donkeybox-staging), preserve: true}
    - {type: format, id: f1, volume: p1, fstype: fat32}
    - {type: format, id: f2, volume: p2, fstype: ext4}
    - {type: dm_crypt, id: c5, dm_name: donkeybox-ubuntu, volume: p5, key: '$q'}
    - {type: format, id: f5, volume: c5, fstype: ext4}
    - {type: mount, id: m5, device: f5, path: /}
    - {type: mount, id: m2, device: f2, path: /boot}
    - {type: mount, id: m1, device: f1, path: /boot/efi}
${TEST_YAML}
${PKG_YAML}
  late-commands:
    - cp -a $STATE_DIR/repo /target/opt/donkeybox
    - ln -sf /opt/donkeybox/scripts/donkeybox.sh /target/usr/local/sbin/donkeybox
    - cp /target/opt/donkeybox/scripts/donkeybox-autostart.desktop /target/etc/xdg/autostart/donkeybox.desktop
    - sed -i 's/^Prompt=.*/Prompt=never/' /target/etc/update-manager/release-upgrades
${SOURCES_BACK}${TEST_LATE}    - sed -i -E '/^[^#]/ s/(\sluks)(\s|\$)/\1,discard\2/' /target/etc/crypttab && curtin in-target -- update-initramfs -u -k all
    - bash /target/opt/donkeybox/scripts/late-install.sh /target $user
    - shred -u $ai/autoinstall.yaml /autoinstall.yaml || true
    - sync; touch $STATE_DIR/ubuntu-installed; sync
EOF
  unset q pass
  chmod 600 "$ai/autoinstall.yaml"
  ( cd "$ai" && exec python3 -m http.server 8081 --bind 127.0.0.1 >/dev/null 2>&1 ) & local srv=$!
  # Hands-off: Ubuntu's installer looks for /autoinstall.yaml in the live system when it starts and then runs
  # without questions. The URL below is the fallback if it shows its screens anyway.
  install -m 600 -o "$LIVE_USER" "$ai/autoinstall.yaml" /autoinstall.yaml   # the installer window runs as the live user and reads it too
  # Ubuntu already started its installer (and the installer's background service) at login, before this file
  # existed: close both so the fresh start reads it.
  pkill -f 'ubuntu-desktop-(bootstrap|installer)' 2>/dev/null || true
  local u; for u in $(systemctl list-units --all --plain --no-legend 'snap.ubuntu-desktop-*' 2>/dev/null | awk '{print $1}'); do
    systemctl restart "$u" >>"$LOG_FILE" 2>&1 || true
  done
  sleep 3
  info "Starting the Ubuntu installer. It should run by itself; if it asks, pick:"
  secret "   Automated installation  →  URL: http://127.0.0.1:8081/autoinstall.yaml"
  info "It installs into the prepared partitions and never touches the VM or staging partitions."
  if command -v ubuntu-desktop-bootstrap >/dev/null; then as_user ubuntu-desktop-bootstrap >>"$LOG_FILE" 2>&1 || true & disown   # it exits non-zero when the install reboots: not a failure
  elif command -v ubuntu-desktop-installer >/dev/null; then as_user ubuntu-desktop-installer >>"$LOG_FILE" 2>&1 || true & disown
  else info "Click 'Install Ubuntu' on the desktop."; fi
  # Press "Install" for you once the installer shows a plan for exactly the prepared disk (else: click it yourself).
  ( if python3 -I "$REPO/scripts/subiquity-confirm.py" "$disk" 1800 >>"$LOG_FILE" 2>&1; then
      ok "Ubuntu installer confirmed automatically: installing"
      # Its window would sit on "Ready to install" from now on (we pressed Install behind its back), and that page
      # lists the answer file, passphrase included. The install itself runs in the installer's service: close the window.
      pkill -f '/snap/ubuntu-desktop-(bootstrap|installer)/.*/bin/ubuntu_(bootstrap|desktop_installer)$' 2>/dev/null || true
    else warn "Ubuntu installer not confirmed automatically: click Install"
      tm && e2e_result linux FAIL "Ubuntu installer never reached its confirmation (see /var/log/installer)"; fi ) &
  ubuntu_install_watch & local watch=$!
  run_metered "Ubuntu install (watching disk writes)" 0 "dev_written $(bylabel donkeybox-ubuntu)" -- \
    bash -c "until [[ -f $STATE_DIR/ubuntu-installed ]]; do sleep 3; done"
  kill "$watch" 2>/dev/null || true
  kill "$srv" 2>/dev/null || true
  shred -u "$ai/autoinstall.yaml" "$ai/test-pass" /autoinstall.yaml 2>/dev/null || true; rmdir "$ai" 2>/dev/null || true
  ok "Ubuntu installed. The installer file with your passphrase is shredded."
}

# What Ubuntu's installer is doing right now, one line per step (its own event log), so the install never looks frozen.
ubuntu_install_watch() {
  local sock=/run/subiquity/socket st id last="" lastst="" t0=$SECONDS
  while sleep 5; do
    st=$(curl -s --max-time 3 --unix-socket "$sock" http://a/meta/status 2>/dev/null) || continue
    id=$(sed -n 's/.*"event_syslog_id": *"\([^"]*\)".*/\1/p' <<<"$st"); st=$(sed -n 's/.*"state": *"\([^"]*\)".*/\1/p' <<<"$st")
    if [[ $st != "$lastst" ]]; then
      case $st in
        RUNNING) info "Ubuntu installer: installing ($(fmt_t $((SECONDS - t0))) so far)" ;;
        UU_RUNNING) info "Ubuntu installer: its own update check (the suites are off, so this is short)" ;;
        LATE_COMMANDS) info "Ubuntu installer: DonkeyBox's finishing steps (late-commands)" ;;
        DONE|ERROR) info "Ubuntu installer: $st" ;;
      esac; lastst=$st
    fi
    [[ -n $id ]] || continue
    local ev; ev=$(journalctl -q -t "$id" -n 20 -o cat 2>/dev/null | sed -n 's/^start: \([^ ]*\): \(.\+\)$/\2/p' | tail -1)
    [[ -n $ev && $ev != "$last" ]] && { info "Ubuntu installer: $ev  ($(fmt_t $((SECONDS - t0))))"; last=$ev; }
  done
}

live_main() {
  splash
  banner "DonkeyBox $VERSION (live session)"
  [[ $BIGSAD == yes || -f $ROMS/dkong.zip ]] || die "No $ROMS/dkong.zip. DonkeyBox refuses to run without Donkey Kong."   # bigsad: no game
  warn "ALPHA: none of this has run on the real laptop yet."
  # Ubuntu opens its own "Welcome to Ubuntu: Install or Try" window at login: close it (p_ubuntu_install starts the installer itself).
  pkill -f 'ubuntu-desktop-(bootstrap|installer)' 2>/dev/null || true
  tm && warn "TEST MODE$(fake && echo ' (stand-in guests)'): every question answers itself. VM only."
  if [[ $FRESH == yes ]]; then warn "--fresh: starting over. The SSD gets wiped again (you'll type ERASE)."; fi
  payload_find    # ready-to-go stick (DBXPAYLOAD partition): offline install
  [[ $FRESH == yes ]] || dbx_disk_find   # a resume: the one disk with DonkeyBox's partitions (two: stops, nothing changed)
  if [[ $FRESH != yes && -e $(bylabel donkeybox-staging) ]]; then mount_staging; info "Resuming from $STATE on $(disk_desc "$DBX_DISK") (start over with --fresh)"
    # shellcheck source=/dev/null
    trace_pause; [[ ! -f $STATE_DIR/menu.conf ]] || source "$STATE_DIR/menu.conf"; trace_resume   # can hold TEST_PASSWORD
  else
    rm -f "$MENU_CONF"; setup_menu "$MENU_CONF"
    trace_pause; [[ -z $CLI_CONF ]] || printf '# from the command line\n%s' "$CLI_CONF" >>"$MENU_CONF"; trace_resume
    p_preflight
    [[ -n ${DONKEYBOX_UI_DIR:-} ]] && { payload_apt; p_donkey_kong; }   # in the window, the game from here on (its apt/ was checked when the window started; sudo dropped APT_CONFIG)
    payload_check   # ready-to-go stick: every file checked against SHA256SUMS; stops here, BEFORE any wipe
    rehearsal && bootlist_save /tmp/donkeybox-bootlist.before
    p_msdm; banner "Partition the SSD"; p_partition; mount_staging; sizes_save
    [[ -f /tmp/donkeybox-bootlist.before ]] && cp /tmp/donkeybox-bootlist.before "$STATE_DIR/bootlist.before"
    [[ -f $MENU_CONF ]] && mv -f "$MENU_CONF" "$STATE_DIR/menu.conf"
    mark preflight; mark msdm; mark partition
  fi
  msdm_record     # hash only: the Windows steps compare it with the firmware table
  dash_start "$STAGING/dash" 8080
  payload_apt     # apt reads only the stick's checked repo from here on
  payload_stage   # what the installed Ubuntu needs (the stick may be gone after the reboot)
  test_ssh; cache_setup
  E2E_GUEST=linux
  FLOORS=("Live-session tools" "Downloads")
  fake && info "Test run with stand-in guests: no Windows or macOS downloads."
  [[ $ENABLE_MACOS == yes ]] && ! fake && FLOORS+=("macOS recovery image")
  [[ $ENABLE_WINDOWS == yes ]] && ! fake && FLOORS+=("Unattended Windows ISO")
  FLOORS+=("Install Ubuntu")
  phase deps_live   "Live-session tools"           p_deps_live
  p_donkey_kong   # every run, not just the first: it's mandatory
  phase downloads   "Downloads"                    p_downloads
  if ! fake; then
    [[ $ENABLE_MACOS == yes ]] && phase macos_fetch "macOS recovery image" p_macos_fetch
    [[ $ENABLE_WINDOWS == yes ]] && phase winiso "Unattended Windows ISO" p_winiso
  fi
  phase ubuntu      "Install Ubuntu"               p_ubuntu_install
  banner "Reboot"
  play "done"
  info "Remove the stick and reboot. After you log in, DonkeyBox opens by itself to build the VMs."
}

# ============================ INSTALLED UBUNTU ============================

VM_DIR=/var/lib/donkeybox
KEYS=/etc/donkeybox/keys

p_deps_host() {
  run_apt "Install VM packages" install -y mame qemu-system-x86 qemu-system-gui qemu-utils ovmf swtpm swtpm-tools cryptsetup lvm2 exfatprogs dmidecode xorriso curl rsync   # rsync: the "Copy from old drive" icon; xorriso: the Extras disc (extras_iso); curl: an offline install has none (autoinstall packages need the network)
}

# Recovery passphrases for the VM volumes, asked once at the start of the installed stage and held in memory only,
# so nothing stops the long unattended stretch later (review M8: the macOS one came after the hour-long Windows install).
declare -A VM_RECOVERY=()
vm_recovery_ask() { # vm_recovery_ask win|mac: ask unless asked already
  [[ -n ${VM_RECOVERY[$1]:-} ]] && return 0
  local rp; ask_secret rp "RECOVERY passphrase for the $1 volume (write it down)"; trace_pause; VM_RECOVERY[$1]=$rp; trace_resume
}
# The boot PIN for the Windows and macOS volumes (review M4): one PIN for both, sealed in the TPM with the key in
# p_launcher. Asked up front with the recovery passphrases. A practice run uses its TEST_PASSWORD, which the
# launcher types for itself (TEST_PIN in its launcher.conf, practice VMs only; test passwords are letters and digits).
VM_PIN_VALUE=""
vm_pin_wanted() { [[ ${VM_PIN:-yes} == yes && -e /dev/tpmrm0 ]] && { [[ $ENABLE_WINDOWS == yes ]] || [[ $ENABLE_MACOS == yes ]]; }; }
vm_pin_ask() {
  [[ -n $VM_PIN_VALUE ]] && return 0
  if tm; then trace_pause; VM_PIN_VALUE=$TEST_PASSWORD; trace_resume; return 0; fi
  local p
  while :; do
    ask_secret p "Boot PIN for Windows and macOS (typed at every VM boot, 4 characters or more)"
    (( ${#p} >= 4 )) && break
    warn "At least 4 characters."
  done
  trace_pause; VM_PIN_VALUE=$p; unset p; trace_resume
}
vm_recovery_ask_all() { # before the first long step: every VM volume this run still has to create
  if vm_pin_wanted && ! done_phase launcher; then vm_pin_ask; fi
  tm && return 0
  local vm
  for vm in win mac; do
    [[ $vm == win && $ENABLE_WINDOWS != yes || $vm == mac && $ENABLE_MACOS != yes ]] && continue
    done_phase "${vm}_prep" && continue
    [[ -f $KEYS/$vm.key ]] && cryptsetup isLuks "$(vmvol "$vm")" 2>/dev/null && continue
    vm_recovery_ask "$vm"
  done
}
# ---- The pool (Beast, Dec 31): one LVM group on the donkeybox-pool partition; Windows, macOS and the shared space are
# logical volumes in it, each a LUKS2 volume of its own (inside: the same state + disk LVM as before). Its name is
# dbx_ + 8 random hex digits, so an old DonkeyBox disk plugged in later can never clash with this one (review C1).
# Room to change your mind later: lvextend/lvreduce, or drop a guest and give its space to another; the staging
# space joins the pool at the end as free room. Older installs (a partition per VM) still work: vmvol falls back.
pool_vg() { # the pool's LVM group on this disk, or nothing (return 1)
  local p vg; p=$(bylabel donkeybox-pool); [[ -b $p ]] || return 1
  vg=$(pvs --noheadings -o vg_name "$p" 2>/dev/null | tr -d ' '); [[ -n $vg ]] || return 1; echo "$vg"
}
vmvol() { # vmvol win|mac|shared: the volume's block device (a logical volume in the pool; older layout: its partition)
  local vg
  if vg=$(pool_vg); then
    lvs "$vg/$1" >/dev/null 2>&1 || { echo "/dev/$vg/$1.missing"; return 0; }
    [[ -e /dev/$vg/$1 ]] || lvchange -q -ay "$vg/$1" >/dev/null 2>&1 || true
    echo "/dev/$vg/$1"
  else bylabel "donkeybox-$1"; fi
}
sizes_save() { printf 'SZ_WIN=%d\nSZ_MAC=%d\nSZ_SHARED=%d\n' "$SZ_WIN" "$SZ_MAC" "$SZ_SHARED" >"$STATE_DIR/sizes.conf"; }
sizes_load() { # the sizes picked in the live session (numbers only: nothing in the file is run)
  local k v
  [[ -f $STATE_DIR/sizes.conf ]] || return 0
  while IFS='=' read -r k v; do
    [[ $k =~ ^SZ_(WIN|MAC|SHARED)$ && $v =~ ^[0-9]+$ ]] && printf -v "$k" '%d' "$v"
  done <"$STATE_DIR/sizes.conf"
}
p_pool() {
  local p vg lv sz; p=$(bylabel donkeybox-pool)
  [[ -b $p ]] || die "No pool partition (donkeybox-pool) on $(disk_desc "$DBX_DISK"). Start over with donkeybox --fresh."
  if ! vg=$(pool_vg); then
    vg=dbx_$(od -An -tx1 -N4 /dev/urandom | tr -d ' \n')
    pvcreate -q -y "$p" >>"$LOG_FILE" 2>&1 && vgcreate -q "$vg" "$p" >>"$LOG_FILE" 2>&1 || die "Couldn't make the pool on $p. See $LOG_FILE"
  fi
  [[ $ENABLE_WINDOWS == yes ]] || SZ_WIN=0
  [[ $ENABLE_MACOS == yes ]] || SZ_MAC=0
  for lv in "win:$SZ_WIN" "mac:$SZ_MAC" "shared:$SZ_SHARED"; do
    sz=${lv#*:}; lv=${lv%%:*}; (( sz > 0 )) || continue
    lvs "$vg/$lv" >/dev/null 2>&1 || lvcreate -q -y -W y -L "${sz}G" -n "$lv" "$vg" >>"$LOG_FILE" 2>&1 ||
      die "Couldn't make the $lv volume ($sz GiB) in the pool $vg. See $LOG_FILE"
  done
  ok "Pool $vg: $(lvs --noheadings -o lv_name,lv_size --units g "$vg" | awk '{printf "%s %s, ", $1, $2}')free $(vgs --noheadings -o vg_free --units g "$vg" | tr -d ' ')"
}
# The shared volume (Beast, Dec 31): encrypted, and already open whenever Windows or macOS starts, with nothing typed.
# Its key file is kept in Ubuntu's key folder and copied onto each guest's own encrypted volume, so the launcher can
# open it only after that guest's volume is open. Inside: a GPT with one exFAT partition (label SHARED), which
# Windows, macOS and Ubuntu all read and write. Only one system has it open at a time: Ubuntu isn't running while
# the launcher runs a guest, and from the Ubuntu desktop it stays with Ubuntu.
SHARED_PART_TYPE=EBD0A0A2-B9E5-4433-87C0-68B6B72699C7   # "Microsoft basic data": Windows and macOS mount it as is
p_shared() {
  (( SZ_SHARED > 0 )) || { info "No shared volume (size 0 on the sizing screen)"; return 0; }
  local dev map=/dev/mapper/donkeybox-shared lo; dev=$(vmvol shared)
  [[ -b $dev ]] || die "No shared volume in the pool ($dev)."
  mkdir -p "$KEYS"; chmod 700 "$KEYS"
  [[ -f $KEYS/shared.key ]] || { dd if=/dev/urandom of="$KEYS/shared.key" bs=512 count=8 status=none; chmod 400 "$KEYS/shared.key"; }
  if ! cryptsetup open --test-passphrase --key-file "$KEYS/shared.key" "$dev" 2>/dev/null; then
    cryptsetup luksFormat --type luks2 --batch-mode --key-file "$KEYS/shared.key" "$dev" >>"$LOG_FILE" 2>&1 ||
      die "Couldn't encrypt the shared volume. See $LOG_FILE"
  fi
  [[ -e $map ]] || cryptsetup open --key-file "$KEYS/shared.key" "$dev" donkeybox-shared
  if [[ -z $(blkid -p -s PTTYPE -o value "$map" 2>/dev/null) ]]; then
    echo "label: gpt
type=$SHARED_PART_TYPE, name=DonkeyBox-Shared" | sfdisk -q "$map" >>"$LOG_FILE" 2>&1 || die "Couldn't partition the shared volume."
  fi
  lo=$(losetup -P -f --show "$map"); udevadm settle 2>/dev/null || true
  [[ $(blkid -s TYPE -o value "${lo}p1" 2>/dev/null) == exfat ]] || mkfs.exfat -L SHARED "${lo}p1" >>"$LOG_FILE" 2>&1 ||
    { losetup -d "$lo"; die "Couldn't format the shared volume."; }
  losetup -d "$lo"
  sed -i '/^donkeybox-shared /d' /etc/crypttab 2>/dev/null
  echo "donkeybox-shared UUID=$(blkid -s UUID -o value "$dev") $KEYS/shared.key luks,discard" >>/etc/crypttab
  install -D -m 755 "$REPO/scripts/systemd/donkeybox-shared-mount" /usr/local/sbin/donkeybox-shared-mount
  install -D -m 644 "$REPO/scripts/systemd/donkeybox-shared.service" /etc/systemd/system/donkeybox-shared.service
  mkdir -p /etc/donkeybox; echo "SHARED_USER=$LIVE_USER" >/etc/donkeybox/shared.conf
  systemctl daemon-reload; systemctl enable donkeybox-shared.service >>"$LOG_FILE" 2>&1 || true
  # Ubuntu reads exFAT with the kernel's exfat module, which lives in linux-modules-extra (the desktop install has
  # it; a trimmed kernel may not: the cloud rig's didn't, Jan 1).
  if ! modprobe exfat 2>/dev/null; then
    run_apt "exFAT support for this kernel" install -y "linux-modules-extra-$(uname -r)" || true
    modprobe exfat 2>/dev/null || warn "This kernel has no exFAT module: the shared volume won't open in Ubuntu until linux-modules-extra-$(uname -r) is installed (Windows and macOS are fine)."
  fi
  systemctl start donkeybox-shared.service >>"$LOG_FILE" 2>&1 || warn "The shared volume didn't mount yet (it does at the next start). See: journalctl -u donkeybox-shared"
  local v; for v in win mac; do shared_key_to "$v"; done
  ok "Shared volume: $(human "$(blockdev --getsize64 "$dev")"), encrypted, exFAT, at /srv/shared (Windows and macOS see it as a drive)"
}
shared_key_to() { # shared_key_to win|mac: a copy of the shared volume's key on that guest's own encrypted volume
  [[ -f $KEYS/shared.key ]] && mountpoint -q "$VM_DIR/$1" 2>/dev/null || return 0
  install -m 400 "$KEYS/shared.key" "$VM_DIR/$1/shared.key"
}
# vol_half win|mac PART: did an earlier run stop while making this volume (review D4)? Then nothing is in it yet and it
# is made again. The two stops: after luksFormat, before the key file was added (only the recovery slot exists), and
# after that, before its ext4 state part was made. Anything else that looks wrong stops the run rather than wipe it.
vol_half() {
  local vm=$1 part=$2 map; map=/dev/mapper/donkeybox-$vm
  if ! cryptsetup open --test-passphrase --key-file "$KEYS/$vm.key" "$part" 2>/dev/null; then
    (( $(cryptsetup luksDump "$part" | grep -c -E '^ +[0-9]+: luks2') == 1 )) && return 0
    die "The $vm volume doesn't open with $KEYS/$vm.key, and it has more than its recovery key. Nothing was changed. Open it with its recovery passphrase, or start over with --fresh."
  fi
  [[ -e $map ]] || cryptsetup open --key-file "$KEYS/$vm.key" "$part" "donkeybox-$vm"
  if pvs "$map" >/dev/null 2>&1; then
    vgchange -q -ay "vg_$vm" >/dev/null || die "The $vm volume's LVM group (vg_$vm) won't start. Nothing was changed. See $LOG_FILE"
    [[ $(blkid -s TYPE -o value "/dev/vg_$vm/state" 2>/dev/null) == ext4 ]] && return 1
    vgchange -q -an "vg_$vm" >/dev/null
  fi
  cryptsetup close "donkeybox-$vm" || die "The half-made $vm volume is still in use and can't be made again. See $LOG_FILE"
}
make_volume() { # make_volume win|mac STATE_GIB
  local vm=$1 sgib=$2 part; part=$(vmvol "$vm")
  [[ -e $part ]] || die "No $vm volume in the pool ($part). Run donkeybox --fresh to start over."
  if [[ -f $KEYS/$vm.key ]] && cryptsetup isLuks "$part" 2>/dev/null; then
    if vol_half "$vm" "$part"; then
      warn "The $vm volume was only half made when the last run stopped: making it again (nothing was in it yet)"
    else
      # A resumed run: the volume exists already (vol_half opened it). Reuse it, and grow the state part if it is too
      # small (this runs before the VM install, so the disk part holds nothing yet and can be remade).
      mkdir -p "$VM_DIR/$vm"; mountpoint -q "$VM_DIR/$vm" || mount "$VM_DIR/$vm"
      local have; have=$(lvs --noheadings --units b --nosuffix -o lv_size "vg_$vm/state" | tr -d ' ')
      if (( have < sgib * 1024**3 )); then
        lvremove -q -y "vg_$vm/disk"; lvextend -q -r -L "${sgib}G" "vg_$vm/state"; lvcreate -q -y -l 100%FREE -n disk "vg_$vm"
      fi
      shared_key_to "$vm"; ok "$vm volume reused (state at least $(human $((sgib * 1024**3))), disk = the rest)"; return 0
    fi
  fi
  mkdir -p "$KEYS"; chmod 700 "$KEYS"
  [[ -f $KEYS/$vm.key ]] || { dd if=/dev/urandom of="$KEYS/$vm.key" bs=512 count=8 status=none; chmod 400 "$KEYS/$vm.key"; }
  local rp; tm || vm_recovery_ask "$vm"
  trace_pause; if tm; then rp=$TEST_PASSWORD; else rp=${VM_RECOVERY[$vm]}; fi
  printf '%s' "$rp" | cryptsetup luksFormat --type luks2 --batch-mode --key-file=- "$part"
  printf '%s' "$rp" | cryptsetup luksAddKey --key-file=- "$part" "$KEYS/$vm.key"; unset rp; trace_resume
  cryptsetup open --key-file "$KEYS/$vm.key" "$part" "donkeybox-$vm"
  sed -i "/^donkeybox-$vm /d" /etc/crypttab 2>/dev/null   # a volume made again has a new UUID
  echo "donkeybox-$vm UUID=$(blkid -s UUID -o value "$part") $KEYS/$vm.key luks,discard" >>/etc/crypttab
  pvcreate -q "/dev/mapper/donkeybox-$vm"; vgcreate -q "vg_$vm" "/dev/mapper/donkeybox-$vm"
  lvcreate -q -L "${sgib}G" -n state "vg_$vm"; lvcreate -q -l 100%FREE -n disk "vg_$vm"
  mkfs.ext4 -q -L "donkeybox-$vm-state" "/dev/vg_$vm/state"
  mkdir -p "$VM_DIR/$vm"
  grep -q "vg_$vm/state" /etc/fstab || echo "/dev/vg_$vm/state $VM_DIR/$vm ext4 defaults,nofail 0 2" >>/etc/fstab
  mount "$VM_DIR/$vm"; chmod 700 "$VM_DIR/$vm"; shared_key_to "$vm"
  ok "$vm volume: LUKS2 → LVM (state $(human $((sgib * 1024**3))), disk = the rest)"
}

dmi() { dmidecode -s "$1" 2>/dev/null | head -1 | tr -d ',' ; }

# Stand-in guest: the host's own kernel + a busybox initramfs that "installs" (writes to the VM disk), then powers off.
fake_guest() {
  local d=$VM_DIR/fake
  [[ -f $d/initrd.gz ]] && return 0
  command -v busybox >/dev/null && grep -q static <<<"$(file -L "$(command -v busybox)")" ||
    run_apt "busybox (stand-in guests)" install -y busybox-static
  rm -rf "${d:?}/root"; mkdir -p "$d/root"/{bin,dev,proc,sys}
  cp "$(command -v busybox)" "$d/root/bin/busybox"
  cat >"$d/root/init" <<'INIT'
#!/bin/busybox sh
/bin/busybox --install -s /bin
mount -t proc proc /proc; mount -t sysfs sys /sys; mount -t devtmpfs dev /dev
name=$(sed -n 's/.*dbx_name=\([^ ]*\).*/\1/p' /proc/cmdline)
disk=""; for d in /dev/vda /dev/sda; do [ -b "$d" ] && { disk=$d; break; }; done
clear; echo; echo "  ===  DonkeyBox stand-in for $name  ===  (test run)"; echo "  VM disk: ${disk:-none found}"; echo
i=1; while [ $i -le 20 ]; do
  echo "  installing $name ... $((i * 5))%"
  [ -n "$disk" ] && dd if=/dev/urandom of="$disk" bs=1M count=32 seek=$((i * 32)) conv=fsync 2>/dev/null
  i=$((i + 1)); sleep 1
done
[ -n "$disk" ] && echo "DONKEYBOX-STANDIN $name $(date)" | dd of="$disk" conv=fsync 2>/dev/null
echo; echo "  $name stand-in done. Powering off."; sleep 2; poweroff -f
INIT
  chmod 755 "$d/root/init"
  (cd "$d/root" && find . | cpio -o -H newc 2>/dev/null | gzip -9) >"$d/initrd.gz"
  cp "$(readlink -f /boot/vmlinuz)" "$d/vmlinuz"
  ok "Stand-in guest ready (host kernel + busybox, $(human "$(stat -c %s "$d/initrd.gz")"))"
}
p_win_prep() {
  msdm_verify   # before the Windows step: the firmware key table must be the one saved on the stick
  make_volume win 2
  local s=$VM_DIR/win
  if [[ -r /sys/firmware/acpi/tables/MSDM ]]; then
    install -m 600 /sys/firmware/acpi/tables/MSDM "$s/msdm.bin"; ok "Firmware MSDM table attached to the Windows VM"
  else warn "No MSDM table: Windows will ask for activation."; fi
  local code=/usr/share/OVMF/OVMF_CODE_4M.ms.fd vars=/usr/share/OVMF/OVMF_VARS_4M.ms.fd
  fake && { code=/usr/share/OVMF/OVMF_CODE_4M.fd; vars=/usr/share/OVMF/OVMF_VARS_4M.fd; }   # stand-in kernel isn't Secure Boot signed for MS keys
  cp "$vars" "$s/OVMF_VARS.fd"
  cat >"$s/vm.conf" <<EOF
# Windows VM definition. Back this folder up: TPM state + UUID keep the digital license.
VCPUS=$WIN_VCPUS
MEM=$WIN_MEM
DISK=/dev/vg_win/disk
OVMF_CODE=$code
EOF
  # Firmware strings are sourced as root later (run-windows.sh): %q-quoted, so a " or $ in one can't break or run.
  local k f
  for k in BIOS_VENDOR:bios-vendor BIOS_VERSION:bios-version BIOS_DATE:bios-release-date SYS_VENDOR:system-manufacturer \
           SYS_PRODUCT:system-product-name SYS_VERSION:system-version SYS_SERIAL:system-serial-number SYS_UUID:system-uuid \
           SYS_SKU:system-sku-number SYS_FAMILY:system-family; do
    f=$(dmi "${k#*:}"); printf '%s=%q\n' "${k%%:*}" "$f" >>"$s/vm.conf"   # review L3
  done
  chmod 600 "$s/vm.conf"; ok "Windows VM defined with the laptop's own Lenovo SMBIOS values"
}

allow_root_display() { # QEMU runs as root (raw LVs) but shows its window on your desktop
  local u=${SUDO_USER:-}; [[ -n $u ]] || return 0
  user_x_env "$u"
  sudo -u "$u" env DISPLAY="$X_DISPLAY" ${X_AUTH:+XAUTHORITY="$X_AUTH"} xhost +SI:localuser:root >/dev/null 2>&1 ||
    warn "xhost failed on display $X_DISPLAY; the VM window may not appear"
  export DISPLAY=$X_DISPLAY
  [[ -n $X_AUTH ]] && export XAUTHORITY=$X_AUTH
}

# Ubuntu's AppArmor profile for swtpm only allows libvirt's folders: let it use ours too.
swtpm_apparmor() {
  local f=/etc/apparmor.d/local/usr.bin.swtpm
  [[ -f /etc/apparmor.d/usr.bin.swtpm ]] || return 0
  grep -q donkeybox "$f" 2>/dev/null && return 0
  mkdir -p "$(dirname "$f")"
  printf '# DonkeyBox VM TPM state\n%s/** rwk,\n' "$VM_DIR" >>"$f"
  apparmor_parser -r /etc/apparmor.d/usr.bin.swtpm >>"$LOG_FILE" 2>&1 || warn "Couldn't reload the swtpm AppArmor profile."
}

need_kvm() { # NAME: stop before anything is wiped when the processor's virtualization is off (opening the device is the real test)
  [[ -c /dev/kvm ]] && ( : </dev/kvm ) 2>/dev/null && return 0
  die "$1 needs the processor's virtualization, and it is off. Restart, open the BIOS (F1 on a ThinkPad), turn on Virtualization (AMD-V, SVM or VT-x), save, and start Ubuntu: DonkeyBox carries on here."
}
p_win_install() {
  allow_root_display
  swtpm_apparmor
  info "Windows installs by itself in the window that opens (wipes only the VM's own disk)."
  info "It shuts itself down half a minute after its first desktop, and DonkeyBox continues. Nothing to do here."
  if fake; then
    fake_guest
    run_metered "Windows stand-in (GiB written to VM disk)" 0 "dev_written /dev/vg_win/disk" -- "$REPO/scripts/vm/run-windows.sh" --fake
    # The host's practice-run check waits for this line, as for the real guest (Gamma, Dec 31: it never came).
    e2e_result windows PASS "stand-in ran and powered off"
    return 0
  fi
  need_kvm Windows
  # An install cut short (power cut, crash, closed window) starts over on an empty disk: Windows can't be trusted to carry
  # on. In run 27 the PC reset during Windows' last setup steps, and Windows then sat at "Why did my PC restart?"
  # waiting for a click, behind the game. Only an unfinished install has this marker, so nobody's files are in there.
  local mk=$VM_DIR/win/installing
  if [[ -f $mk ]]; then
    warn "The last Windows install was cut short: starting it over on an empty disk"
    blkdiscard -f /dev/vg_win/disk >>"$LOG_FILE" 2>&1 || true
    wipefs -a -f /dev/vg_win/disk >>"$LOG_FILE" 2>&1 || true
    dd if=/dev/zero of=/dev/vg_win/disk bs=1M count=1024 conv=fsync status=none   # boot partition gone for sure: the install disc starts
    # shellcheck source=/dev/null
    ( . "$VM_DIR/win/vm.conf"; cp "${OVMF_CODE/OVMF_CODE/OVMF_VARS}" "$VM_DIR/win/OVMF_VARS.fd" )   # firmware settings as new too
  fi
  touch "$mk"; sync "$mk"
  local w0 rc=0; w0=$(dev_written /dev/vg_win/disk)
  run_metered_ok "Windows install (GiB written to VM disk)" 0 "dev_written /dev/vg_win/disk" -- \
    "$REPO/scripts/vm/run-windows.sh" --install "$STAGING/downloads/Win11_donkeybox_autounattend.iso" "$STAGING/downloads/virtio-win.iso" || rc=$?
  [[ -f $VM_DIR/win/bootloop ]] && die "Windows boot loop: crashed 3 times, stop code $(cat "$VM_DIR/win/bootloop"). Crashes: $VM_DIR/win/crash.log"
  (( rc == 0 )) || die "Windows install (GiB written to VM disk) failed (exit $rc). See $LOG_FILE"
  # The answer file powers Windows off after its first logon. A VM closed before that wrote far less.
  local w=$(( $(dev_written /dev/vg_win/disk) - w0 ))
  (( w > 10 * 1024**3 )) || die "Windows VM stopped after writing only $(human "$w") (an install writes over 10 GiB). Run DonkeyBox again: it starts Windows over."
  rm -f "$mk"
  # Windows has this laptop's Wi-Fi driver: the launcher may hand the card over (run-windows.sh, WIFI_PASSTHROUGH=auto).
  if [[ -f $STAGING/downloads/win-laptop-drivers ]] && ! grep -q '^WIFI_DRIVER=' "$VM_DIR/win/vm.conf"; then
    echo "WIFI_DRIVER=yes" >>"$VM_DIR/win/vm.conf"
  fi
  # The built ISO holds the answer file with the Windows password, on the unencrypted staging part (review L1): gone as
  # soon as Windows is in, not at cleanup. fstrim discards the freed blocks on the SSD, the answer file's included.
  rm -f "$STAGING/downloads/Win11_donkeybox_autounattend.iso"; fstrim "$STAGING" >>"$LOG_FILE" 2>&1 || true
  if tm; then e2e_result windows PASS "installed, first logon ran, powered off ($(human "$w") written)"; fi
}

macinst_ok() { # the stick's DBXMACINST partition is here and holds the full installer + install.sh
  local dev m=/mnt/donkeybox-macinst-check r=1; dev=$(blkid -L DBXMACINST 2>/dev/null) || return 1
  mkdir -p "$m"; mount -o ro "$dev" "$m" 2>>"$LOG_FILE" || return 1
  compgen -G "$m/InstallAssistant*.pkg" >/dev/null && [[ -f $m/install.sh ]] && r=0
  umount "$m"; return $r
}

p_mac_prep() {
  # Offline, the Mac VM reads the full installer straight from the stick's DBXMACINST partition (read-only, no copy).
  # Older sticks keep it in the payload: then it goes onto an install disk image in the state part (sized to fit).
  local pkg="" inst=""
  if [[ $OFFLINE == yes ]] && ! fake; then
    pkg=$(pl_glob 'macos/InstallAssistant*.pkg' || true)
    if [[ -z $pkg ]]; then
      until macinst_ok; do
        pause_for_owner "Plug the DonkeyBox stick back in.|The Mac VM installs macOS straight from it (its DBXMACINST partition), so it stays in until macOS is installed."
      done
      inst=DBXMACINST; ok "macOS full installer: read straight from the stick (DBXMACINST), no copy"
    fi
  fi
  local sgib=8; [[ -n $pkg ]] && sgib=$(( 8 + $(stat -c %s "$pkg") / 1024**3 + 2 ))
  make_volume mac "$sgib"
  local s=$VM_DIR/mac
  rm -f "$s/install-writes"   # a new Mac disk: the install's write count starts over (mac_install_checked)
  if fake; then
    cp /usr/share/OVMF/OVMF_VARS_4M.fd "$s/OVMF_VARS.fd"
    printf 'VCPUS=%s\nMEM=%s\nDISK=/dev/vg_mac/disk\nMAC_CPU=host\nOVMF_CODE=/usr/share/OVMF/OVMF_CODE_4M.fd\nFAKE=1\n' \
      "$MAC_VCPUS" "$MAC_MEM" >"$s/vm.conf"
    ok "macOS stand-in VM defined (test run)"; return 0
  fi
  run_metered "Copy OSX-KVM + recovery image" \
    "$(( $(du -sb "$STAGING/downloads/OSX-KVM" | cut -f1) + $(stat -c %s "$STAGING/downloads/BaseSystem.img") ))" \
    "du -sb '$s' | cut -f1" -- \
    bash -c "cp -a '$STAGING/downloads/OSX-KVM' '$s/' && cp '$STAGING/downloads/BaseSystem.img' '$s/'"
  cp "$s/OSX-KVM/OVMF_VARS-1920x1080.fd" "$s/"
  rm -f "$s/dbxmacinst.img"   # a leftover from an older run would win over the stick
  if [[ -n $pkg ]]; then   # older stick: the full installer copied onto an exFAT disk the Recovery can read (no download)
    local img=$s/dbxmacinst.img m=/mnt/donkeybox-macinst
    rm -f "$img"; fallocate -l $(( $(stat -c %s "$pkg") + 1024**3 )) "$img"   # reserved up front: no room fails here, not later in the copy
    mkfs.exfat -L DBXMACINST "$img" >>"$LOG_FILE"; mkdir -p "$m"; mount -o loop "$img" "$m"
    # Copy, then read the copy back. Run 24's copy had 8 bytes changed (same size), and macOS only said "the
    # installer is damaged" at 85% of its install, almost 2 hours in. On the test PC about half the 18 GB copies
    # came out damaged at random (a few bytes, 32 bytes into a 4 KB page), so try up to 3 times.
    local try good=no
    for try in 1 2 3; do
      run_metered "macOS full installer onto its install disk$( ((try > 1)) && echo " (try $try)")" "$(stat -c %s "$pkg")" \
        "du -sb '$m' | cut -f1" -- cp "$pkg" "$m/InstallAssistant.pkg"
      sync; echo 3 >/proc/sys/vm/drop_caches
      if cmp -s "$pkg" "$m/InstallAssistant.pkg"; then good=yes; break; fi
      warn "The installer copy doesn't match the stick (try $try of 3)"
    done
    [[ $good == yes ]] || die "The macOS installer copy came out different 3 times: this PC's memory or disk may be faulty"
    ok "macOS installer copy checked against the stick (identical)"
    cp "$REPO/scripts/macos/install.sh" "$m/install.sh"
    sync; umount "$m"
    ok "macOS full installer ready for the VM ($(basename "$pkg"), no download)"
  fi
  cat >"$s/vm.conf" <<EOF
# macOS VM definition (OSX-KVM). CPU line from OSX-KVM for Sequoia/Tahoe. UNTESTED on Zen 5.
VCPUS=$MAC_VCPUS
MEM=$MAC_MEM
DISK=/dev/vg_mac/disk
MAC_CPU="Skylake-Client,-hle,-rtm,kvm=on,vendor=GenuineIntel,+invtsc,vmware-cpuid-freq=on,+ssse3,+sse4.2,+popcnt,+avx,+aes,+xsave,+xsaveopt,check"
MAC_INST_LABEL=$inst
EOF
}

p_mac_install() {
  allow_root_display
  if fake; then
    fake_guest
    run_metered "macOS stand-in (GiB written to VM disk)" 0 "dev_written /dev/vg_mac/disk" -- "$REPO/scripts/vm/run-macos.sh" --fake
    # The host's practice-run check waits for this line, as for the real guest (Gamma, Dec 31: it never came).
    e2e_result macos PASS "stand-in ran and powered off"
    return 0
  fi
  need_kvm macOS
  if [[ -f $VM_DIR/mac/dbxmacinst.img ]] || grep -q '^MAC_INST_LABEL=.' "$VM_DIR/mac/vm.conf" 2>/dev/null; then   # offline: full installer from the stick, network off
    info "macOS installs from the stick's full installer (no network) in the window that opens:"
    info "  1. Pick macOS Base System in the OpenCore menu, then English."
    info "  2. Disk Utility → the big QEMU HARDDISK → Erase as APFS, name \"Macintosh HD\" → quit Disk Utility."
    info "  3. Menu Utilities → Terminal, type:  bash /Volumes/DBXMACINST/install.sh   and press Return."
    info "  4. It restarts several times: pick macOS Installer, then Macintosh HD in OpenCore each time."
    info "  5. Setup Assistant: create your account. At the macOS desktop, shut macOS down."
    # A restart after the prep step (a crash, a power cut) can find the stick out again: ask for it, don't fail.
    if grep -q '^MAC_INST_LABEL=.' "$VM_DIR/mac/vm.conf" 2>/dev/null; then
      until macinst_ok; do
        pause_for_owner "Plug the DonkeyBox stick back in.|The Mac VM installs macOS straight from it (its DBXMACINST partition), so it stays in until macOS is installed."
      done
    fi
    mac_install_checked
    return 0
  fi
  info "macOS installs by hand in the window that opens:"
  info "  1. Pick the macOS installer (macOS Base System) in the OpenCore menu."
  info "     If you get a circle with a line through it: Reset, pick EFI first, then Base System (worked in the practice run)."
  info "  2. Disk Utility → the big QEMU HARDDISK → Erase as APFS → quit Disk Utility."
  info "  3. Reinstall macOS onto it. It reboots several times: pick the disk in OpenCore each time."
  info "  4. When you reach the macOS desktop, shut macOS down."
  mac_install_checked
}

# Run the install VM, then make sure macOS really went onto the disk. In run 24 the VM was shut down after the
# installer failed ("installer is damaged") and the step still counted as done. A finished macOS install
# writes well over 10 GiB to its disk; less than that means it didn't install.
# The count is kept in the Mac state volume across restarts: in run 25 the PC reset during the install, and after
# the resume this session alone saw only 5 GiB written although macOS was installed (false "doesn't look installed").
# A sampler notes "boot session-start bytes-now" every 30 s, so even a session cut short by a crash still counts.
mac_install_checked() {
  local f=$VM_DIR/mac/install-writes boot before after total sampler
  boot=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null || echo boot)
  before=$(dev_written /dev/vg_mac/disk)
  ( trap - ERR EXIT; set +e   # a plain note-taker: never DonkeyBox's error handling
    while sleep 30; do printf '%s %s %s\n' "$boot" "$before" "$(dev_written /dev/vg_mac/disk)" >>"$f"; done ) &
  sampler=$!
  _ui_state vmhands   # the DonkeyBox window steps aside: the macOS window needs the keyboard and mouse
  local rc=0
  run_metered_ok "macOS install (GiB written to VM disk)" 0 "dev_written /dev/vg_mac/disk" -- \
    "$REPO/scripts/vm/run-macos.sh" --install || rc=$?
  kill "$sampler" 2>/dev/null; wait "$sampler" 2>/dev/null || true   # stopped before any die: no orphan left writing
  _ui_state working
  ((rc == 0)) || die "The macOS VM stopped with an error (exit $rc). See $LOG_FILE, then run DonkeyBox again."
  after=$(dev_written /dev/vg_mac/disk)
  printf '%s %s %s\n' "$boot" "$before" "$after" >>"$f"
  # Per session (boot + its start count) the newest sample wins; the sessions add up.
  total=$(awk '{d[$1" "$2]=$3-$2} END{s=0; for(k in d) s+=d[k]; printf "%d", s}' "$f")
  (( total >= 10 * 1024**3 )) || \
    die "macOS doesn't look installed: the VM wrote only $(human "$total") to its disk. Run DonkeyBox again to retry the macOS install."
}

# ------------------------------ AI workbench ------------------------------
CLAUDE_FPR=31DDDE24DDFAB679F42D7BD2BAA929FF1A7ECACE   # Anthropic's apt signing key (code.claude.com/docs)
claude_key() { # URL FILE: fetch a signing key, refuse it unless the fingerprint matches
  local tmp; tmp=$(mktemp)
  curl -fsSL "$1" -o "$tmp" || { rm -f "$tmp"; return 1; }
  if ! grep -q "^fpr:::::::::$CLAUDE_FPR:" <<<"$(gpg --show-keys --with-colons "$tmp" 2>/dev/null)"; then
    rm -f "$tmp"; warn "Signing key from $1 has the wrong fingerprint: not trusting it"; return 1
  fi
  install -D -m 644 "$tmp" "$2"; rm -f "$tmp"
}

claude_code_source() {
  echo "deb [signed-by=/etc/apt/keyrings/claude-code.asc] https://downloads.claude.ai/claude-code/apt/stable stable main" \
    >/etc/apt/sources.list.d/claude-code.list
}

p_claude() {
  # Claude Code (claude on PATH for everyone: /usr/bin/claude) and the Claude desktop app, from Anthropic's apt repos.
  local u=$LIVE_USER
  if [[ $OFFLINE == yes ]]; then   # from the payload's apt repo (traced to Anthropic's signature in payload_check)
    local cpk=(claude-code); [[ ${CLAUDE_DESKTOP:-yes} == yes ]] && cpk+=(claude-desktop qemu-system-x86 ovmf virtiofsd)
    run_apt "Claude Code + desktop app (from the stick)" install -y "${cpk[@]}"
    if [[ ${CLAUDE_DESKTOP:-yes} == yes ]]; then
      usermod -aG kvm "$u"; echo vhost_vsock >/etc/modules-load.d/donkeybox-claude.conf; modprobe vhost_vsock 2>/dev/null || true
    fi
    # Updates later, once online: the desktop app's package adds its own apt source, claude-code's doesn't.
    if claude_key "file://$(pl apt/keys/claude-code.asc)" /etc/apt/keyrings/claude-code.asc; then claude_code_source
    else warn "Claude Code won't update by itself (no trusted signing key on the stick)."; fi
    claude_check; return 0
  fi
  claude_key https://downloads.claude.ai/keys/claude-code.asc /etc/apt/keyrings/claude-code.asc \
    || die "Couldn't get Anthropic's Claude Code signing key. Check the network and rerun: it picks up here."
  claude_code_source
  local cpk=(claude-code)
  if [[ ${CLAUDE_DESKTOP:-yes} == yes ]]; then
    if claude_key https://downloads.claude.ai/claude-desktop/key.asc /usr/share/keyrings/claude-desktop-archive-keyring.asc; then
      echo "deb [arch=amd64,arm64 signed-by=/usr/share/keyrings/claude-desktop-archive-keyring.asc] https://downloads.claude.ai/claude-desktop/apt/stable stable main" \
        >/etc/apt/sources.list.d/claude-desktop.list
      # Cowork in the desktop app runs a small VM: QEMU, OVMF, virtiofsd, /dev/kvm and vhost_vsock.
      cpk+=(claude-desktop qemu-system-x86 ovmf virtiofsd)
    else warn "Skipping the Claude desktop app (no trusted key)"; fi
  fi
  run_apt "Claude package lists" update
  run_apt "Claude Code + desktop app" install -y "${cpk[@]}"
  if [[ ${CLAUDE_DESKTOP:-yes} == yes ]]; then
    usermod -aG kvm "$u"
    echo vhost_vsock >/etc/modules-load.d/donkeybox-claude.conf; modprobe vhost_vsock 2>/dev/null || true
  fi
  claude_check
}

p_battery() { # last step: battery charge limit (default 60%), with a window that says why and lets you change it
  local lim=${BATTERY_LIMIT:-60} b=$REPO/scripts/battery choice
  install -m 755 "$b/donkeybox-battery" /usr/local/sbin/donkeybox-battery
  install -m 755 "$b/donkeybox-battery-dialog" /usr/local/bin/donkeybox-battery-dialog
  install -m 644 "$b/donkeybox-battery.service" /etc/systemd/system/donkeybox-battery.service
  printf '[Desktop Entry]\nType=Application\nName=Battery charge limit\nComment=Stop charging at 60%% (or what you pick); charge to 100%% once for a trip\nExec=/usr/local/bin/donkeybox-battery-dialog\nIcon=battery-good-charging\nCategories=Settings;\nTerminal=false\n' \
    >/usr/share/applications/donkeybox-battery.desktop
  if [[ $lim == no || $lim == 0 ]]; then info "Battery charge limit: off (BATTERY_LIMIT=no)"; return 0; fi
  if ! donkeybox-battery supported; then info "No battery charge limit on this machine (no battery, or the driver has none): skipped"; return 0; fi
  systemctl enable donkeybox-battery.service >>"$LOG_FILE" 2>&1 || true
  donkeybox-battery set "$lim" | tee -a "$LOG_FILE"
  if tm; then ok "Battery stops charging at $lim% (test run: no window)"; return 0; fi
  # A notification that stays until clicked, then the window with the limit preselected (it waits for you).
  as_user notify-send -u critical -i battery-good-charging "Battery: charging stops at $lim%" \
    "DonkeyBox set this to make your battery last longer. A window explains why and lets you change it." 2>/dev/null || true
  _ui_state vmhands   # the DonkeyBox window steps aside so this one is on top
  choice=$(as_user /usr/local/bin/donkeybox-battery-dialog --print 2>>"$LOG_FILE") || choice=$lim
  _ui_state working
  case $choice in
    full) donkeybox-battery full | tee -a "$LOG_FILE" ;;
    ''|"$lim") ok "Battery stops charging at $lim%" ;;
    *) donkeybox-battery set "$choice" | tee -a "$LOG_FILE" ;;
  esac
}

hwcheck() { # install the read-only hardware check and run it once (report in /var/log; it never stops DonkeyBox)
  install -m 755 "$REPO/scripts/hwcheck/donkeybox-hwcheck" /usr/local/bin/donkeybox-hwcheck 2>>"$LOG_FILE" || return 0
  tm && return 0   # a practice VM has no real hardware to check
  info "Hardware check (Wi-Fi, graphics, sleep, battery): donkeybox-hwcheck"
  donkeybox-hwcheck --no-net 2>&1 | tee -a "$LOG_FILE" || warn "Some hardware checks failed: see the list above (run donkeybox-hwcheck again any time)"
}

dk_shortcut() { # Donkey Kong in one click: desktop icon, app grid, dock (Beast: "that's all this is about")
  # bigsad: Pac-Man gets the icon instead (same places), when your pacman.zip came along.
  local app=donkey-kong name="Donkey Kong"
  # Only a pacman.zip that this MAME accepts: one it rejected (the frown) would give an icon that does nothing (review L11).
  local mame=/usr/games/mame; [[ -x $mame ]] || mame=$(command -v mame || echo mame)
  [[ ${BIGSAD:-no} == yes && -f $REPO/roms/pacman.zip ]] &&
    "$mame" -verifyroms pacman -rompath "$REPO/roms" >>"$LOG_FILE" 2>&1 && app=pac-man name=Pac-Man
  install -m 755 "$REPO/scripts/$app" "/usr/local/bin/$app"
  local d=/usr/share/applications/$app.desktop home; home=$(eval echo "~$LIVE_USER")
  printf '[Desktop Entry]\nType=Application\nName=%s\nComment=Play %s (MAME)\nExec=/usr/local/bin/%s\nIcon=applications-games\nCategories=Game;ArcadeGame;\nTerminal=false\n' \
    "$name" "$name" "$app" >"$d"
  install -d -o "$LIVE_USER" -g "$LIVE_USER" "$home/Desktop"
  install -m 755 -o "$LIVE_USER" -g "$LIVE_USER" "$d" "$home/Desktop/$app.desktop"
  # GNOME only launches desktop icons it trusts; pin it to the dock too. Both need the user's session (skip if none).
  as_user gio set "$home/Desktop/$app.desktop" metadata::trusted true 2>/dev/null || true
  local fav; fav=$(as_user gsettings get org.gnome.shell favorite-apps 2>/dev/null || true)
  if [[ $fav == \[* && $fav != *"$app.desktop"* ]]; then
    as_user gsettings set org.gnome.shell favorite-apps "${fav%]}${fav:+, }'$app.desktop']" 2>/dev/null || true
  fi
  ok "$name is one click away: desktop icon, dock and app grid"
}

ssd_copy_shortcut() { # "Copy from old drive" desktop icon: rsync the old laptop's files off its old drive (OLD_DRIVE_COPY)
  # Clicked, it finds the old Windows drive (USB enclosure), mounts it read-only and runs the copy plan stored on it.
  local d=/usr/share/applications/donkeybox-ssd-copy.desktop home; home=$(eval echo "~$LIVE_USER")
  [[ ${OLD_DRIVE_COPY:-yes} == yes ]] || { rm -f "$d" "$home/Desktop/donkeybox-ssd-copy.desktop"; return 0; }
  chmod 755 "$REPO/scripts/ssd-copy/ssd-copy"
  local how=""; tm && how=" --rehearse"   # practice runs: the icon only rehearses (lists, looks at size + date, writes nothing)
  printf '[Desktop Entry]\nType=Application\nName=Copy from old drive\nComment=Copy your files off the old laptop drive with rsync (the old drive is only read)\nExec=gnome-terminal --title="Copy from old drive" --geometry=110x30 -- bash %s\nIcon=drive-harddisk-usb\nCategories=Utility;\nTerminal=false\n' \
    "$REPO/scripts/ssd-copy/ssd-copy$how" >"$d"
  install -d -o "$LIVE_USER" -g "$LIVE_USER" "$home/Desktop"
  install -m 755 -o "$LIVE_USER" -g "$LIVE_USER" "$d" "$home/Desktop/donkeybox-ssd-copy.desktop"
  as_user gio set "$home/Desktop/donkeybox-ssd-copy.desktop" metadata::trusted true 2>/dev/null || true
  command -v rsync >/dev/null || apt-get install -y -q rsync >>"$LOG_FILE" 2>&1 || warn "rsync isn't installed: the copy icon installs it when clicked (needs the network)"
  ok "Copy from old drive: desktop icon ready"
}

extras_iso() { # "DonkeyBox Extras" disc for the VMs: your ROM + the Donkey Kong and Claude installers.
  # A read-only CD on each VM's encrypted state volume (the launcher sees it too); never shared writable.
  local tree v
  # Installs from before xorriso was in "VM packages": add it now (payload or network), or say why there's no disc.
  command -v xorriso >/dev/null || apt-get install -y -q xorriso >>"$LOG_FILE" 2>&1 ||
    { warn "No DonkeyBox Extras disc for the VMs: xorriso isn't installed and couldn't be (see $LOG_FILE)"; return 0; }
  tree=$(mktemp -d)
  [[ -f $REPO/roms/dkong.zip ]] && install -D -m 644 "$REPO/roms/dkong.zip" "$tree/roms/dkong.zip"
  cp "$REPO"/scripts/vm-extras/install-donkey-kong{.ps1,-macos.command} "$tree/"
  [[ ${ENABLE_CLAUDE:-yes} == yes ]] && cp "$REPO"/scripts/vm-extras/install-claude{.ps1,-macos.command} "$tree/"
  printf 'DonkeyBox Extras\r\nWindows: runs by itself at logon.\r\nmacOS: double-click install-donkey-kong-macos.command%s.\r\n' \
    "$([[ ${ENABLE_CLAUDE:-yes} == yes ]] && echo ' and install-claude-macos.command')" >"$tree/DBXEXTRAS.txt"
  chmod 755 "$tree"/*.command
  for v in win mac; do
    mountpoint -q "/var/lib/donkeybox/$v" || [[ -f /var/lib/donkeybox/$v/vm.conf ]] || continue
    xorriso -as mkisofs -quiet -R -J -joliet-long -V DBXEXTRAS -o "/var/lib/donkeybox/$v/extras.iso" "$tree" >>"$LOG_FILE" 2>&1 \
      && ok "DonkeyBox Extras disc for the $v VM (Donkey Kong$([[ ${ENABLE_CLAUDE:-yes} == yes ]] && echo ', Claude'))" \
      || warn "Couldn't make the DonkeyBox Extras disc for the $v VM (see $LOG_FILE)"
  done
  rm -rf "$tree"
}

claude_check() { # the check step: a brand-new login shell of the desktop user must find claude
  local v
  if v=$(sudo -u "$LIVE_USER" -i bash -lc 'command -v claude >/dev/null && claude --version' 2>>"$LOG_FILE"); then
    ok "Claude Code works in a fresh shell: $v ($(sudo -u "$LIVE_USER" -i bash -lc 'command -v claude'))"
  else
    die "claude --version failed in a fresh login shell for $LIVE_USER (see $LOG_FILE)"
  fi
  if [[ ${CLAUDE_DESKTOP:-yes} == yes ]]; then
    if grep -q '^install ok installed' <<<"$(dpkg-query -W -f='${Status} ${Version}\n' claude-desktop 2>/dev/null)"; then
      ok "Claude desktop app installed: $(dpkg-query -W -f='${Version}' claude-desktop) (Applications > Claude; sign in on first start)"
    else warn "Claude desktop app is not installed (Linux build is a beta)"; fi
  fi
}

p_ai_offline() {   # ready-to-go stick: Ollama + models from the payload; the rest needs the network later
  local a t; a=$(pl ai)
  # Ollama's Linux build is a .tar.zst now; sticks made before that carry the old .tgz.
  for t in "$a/ollama-linux-amd64.tar.zst" "$a/ollama-linux-amd64.tgz" ""; do [[ -f $t ]] && break; done
  if [[ -z $t ]]; then   # checked first: a payload without --ai has no Vulkan/Docker packages either
    warn "No AI stack on the stick (payload built without --ai): Ollama and models come later, online (sudo donkeybox)."; return 0
  fi
  local pk=(mesa-vulkan-drivers vulkan-tools docker.io); [[ $t == *.zst ]] && pk+=(zstd)
  run_apt "Vulkan + Docker packages (from the stick)" install -y "${pk[@]}"
  run_metered "Ollama (from the stick)" "$(stat -c %s "$t")" "du -sb /usr/local/lib/ollama 2>/dev/null | cut -f1" -- \
    tar -C /usr/local -xaf "$t"
  id ollama >/dev/null 2>&1 || useradd -r -s /bin/false -U -m -d /usr/share/ollama ollama
  cat >/etc/systemd/system/ollama.service <<'UNIT'
[Unit]
Description=Ollama (DonkeyBox)
After=network-online.target
[Service]
ExecStart=/usr/local/bin/ollama serve
User=ollama
Group=ollama
Restart=always
Environment=OLLAMA_HOST=127.0.0.1:11434
[Install]
WantedBy=multi-user.target
UNIT
  if [[ $GPU_VENDOR == amd || $GPU_VENDOR == intel ]]; then   # same as online: Vulkan on the Radeon/Intel iGPU
    mkdir -p /etc/systemd/system/ollama.service.d
    printf '[Service]\nEnvironment=OLLAMA_VULKAN=1\n' >/etc/systemd/system/ollama.service.d/donkeybox.conf
  fi
  local mdir=/usr/share/ollama/.ollama/models
  if [[ -d $a/ollama-models ]]; then
    mkdir -p "$mdir"
    run_metered "Models (from the stick)" "$(du -sb "$a/ollama-models" | cut -f1)" "du -sb $mdir | cut -f1" -- cp -r "$a/ollama-models/." "$mdir/"
    chown -R ollama:ollama /usr/share/ollama
  fi
  systemctl daemon-reload; systemctl enable --now ollama >>"$LOG_FILE" 2>&1 || warn "Ollama didn't start (see $LOG_FILE)"
  ok "Ollama on http://localhost:11434 with the stick's models. Open WebUI and Lemonade need the network: run sudo donkeybox online later."
}

ai_gpu_memory() { # GPU memory + IOMMU settings for the models: no network needed, so offline installs get them too
  mkdir -p /etc/default/grub.d
  if [[ $GPU_VENDOR == amd ]]; then
    # iGPU memory: let the Radeon map up to AI_GTT_GIB of system RAM for models (active after a reboot).
    local pages=$(( AI_GTT_GIB * 1024 * 1024 / 4 ))
    printf 'options ttm pages_limit=%d page_pool_size=%d\n' "$pages" "$pages" >/etc/modprobe.d/donkeybox-ttm.conf
    # IOMMU in passthrough mode: needed by the NPU driver and later for GPU passthrough.
    echo 'GRUB_CMDLINE_LINUX_DEFAULT="$GRUB_CMDLINE_LINUX_DEFAULT amd_iommu=on iommu=pt"' >/etc/default/grub.d/donkeybox.cfg
  else
    echo 'GRUB_CMDLINE_LINUX_DEFAULT="$GRUB_CMDLINE_LINUX_DEFAULT iommu=pt"' >/etc/default/grub.d/donkeybox.cfg
  fi
  update-grub >>"$LOG_FILE" 2>&1
  if [[ $GPU_VENDOR == amd ]]; then ok "iGPU may use ${AI_GTT_GIB} GiB for models after the next reboot"; fi
}

p_ai() {
  info "AI stack for this machine's GPU: $GPU_VENDOR"
  ai_gpu_memory
  if [[ $OFFLINE == yes ]]; then p_ai_offline; mark ai_offline; return 0; fi   # ai_offline: p_ai_later adds the rest
  run_apt "Vulkan + Docker packages" install -y mesa-vulkan-drivers vulkan-tools docker.io curl jq zstd   # zstd: Ollama's installer needs it
  if [[ $GPU_VENDOR == nvidia ]]; then   # proprietary driver for CUDA; Ollama finds it by itself
    run_apt "NVIDIA driver tools" install -y ubuntu-drivers-common
    run_metered "NVIDIA driver" 0 "du -sb /usr/lib/x86_64-linux-gnu 2>/dev/null | cut -f1" -- ubuntu-drivers install
  fi

  if [[ $ENABLE_LEMONADE == yes ]]; then
    info "Installing Lemonade from ppa:lemonade-team/stable (apt shows its own progress)"
    { add-apt-repository -y ppa:lemonade-team/stable && apt-get update && apt-get install -y lemonade-server; } 2>&1 | tee -a "$LOG_FILE" \
      || warn "Lemonade install failed (PPA may not cover 24.04 yet). Ollama still works."
    # FastFlowLM = the NPU runtime; not in the PPA. One pinned release for Ubuntu 24.04 (now under ROCm on GitHub),
    # checked by the SHA256 GitHub lists for it. A newer one: change both lines.
    local deb=https://github.com/ROCm/FastFlowLM/releases/download/v1.0.17/fastflowlm_1.0.17_ubuntu24.04_amd64.deb
    local deb_sha=a31c0063a43cdc62d3044a486b79558c79da27071bc5bc0ea802a22d9f74904b
    if download "$deb" /tmp/fastflowlm.deb "FastFlowLM (NPU runtime)" && sha256_is /tmp/fastflowlm.deb "$deb_sha"; then
      apt-get install -y /tmp/fastflowlm.deb >>"$LOG_FILE" 2>&1 && ok "NPU runtime installed" || warn "FastFlowLM install failed: Lemonade runs on the GPU only."
    else
      warn "FastFlowLM download failed or doesn't match its pinned SHA256: Lemonade runs on the GPU only for now."
    fi
    rm -f /tmp/fastflowlm.deb
    if ! grep -q '^lemonade' <<<"$(systemctl list-unit-files)"; then
      cat >/etc/systemd/system/lemonade.service <<'UNIT'
[Unit]
Description=Lemonade LLM server (DonkeyBox)
After=network-online.target
[Service]
ExecStart=/usr/bin/lemonade-server serve --no-tray --host 127.0.0.1 --port 8000
Restart=on-failure
[Install]
WantedBy=multi-user.target
UNIT
    fi
    systemctl daemon-reload; systemctl enable --now "$(systemctl list-unit-files | awk '/^lemonade/{print $1; exit}')" >>"$LOG_FILE" 2>&1 \
      && ok "Lemonade on http://localhost:8000" || warn "Lemonade did not start; see $LOG_FILE"
  fi

  if [[ $ENABLE_OLLAMA == yes ]]; then
    run_metered "Ollama" 0 "du -sb /usr/local/lib/ollama 2>/dev/null | cut -f1" -- \
      bash -c 'curl -fsSL https://ollama.com/install.sh | sh'
    mkdir -p /etc/systemd/system/ollama.service.d
    local vk=""; [[ $GPU_VENDOR == amd || $GPU_VENDOR == intel ]] && vk='Environment=OLLAMA_VULKAN=1\n'
    printf "[Service]\n${vk}Environment=OLLAMA_HOST=127.0.0.1:11434\n" >/etc/systemd/system/ollama.service.d/donkeybox.conf
    systemctl daemon-reload; systemctl restart ollama
    for _ in $(seq 30); do curl -fs http://127.0.0.1:11434/api/version >/dev/null && break; sleep 1; done
    local m mdir=/usr/share/ollama/.ollama/models
    for m in $OLLAMA_MODELS; do
      run_metered "Model $m" 0 "du -sb $mdir 2>/dev/null | cut -f1" -- ollama pull "$m"
    done
  fi

  if [[ $ENABLE_OPENWEBUI == yes ]]; then
    systemctl enable --now docker >>"$LOG_FILE" 2>&1
    run_metered "Open WebUI image" 0 "du -sb /var/lib/docker 2>/dev/null | cut -f1" -- \
      docker pull ghcr.io/open-webui/open-webui:main
    docker rm -f open-webui >/dev/null 2>&1 || true
    # HOST=127.0.0.1: this laptop only. With host networking it would otherwise listen on every network, and the
    # first account anyone signs up becomes the admin (review M5).
    docker run -d --name open-webui --restart always --network host \
      -e HOST=127.0.0.1 -e PORT=3000 -e OLLAMA_BASE_URL=http://127.0.0.1:11434 \
      -e OPENAI_API_BASE_URL=http://127.0.0.1:8000/api/v1 -e OPENAI_API_KEY=lemonade \
      -v open-webui:/app/backend/data ghcr.io/open-webui/open-webui:main >>"$LOG_FILE"
    cat >/usr/share/applications/donkeybox-ai.desktop <<'DESK'
[Desktop Entry]
Type=Application
Name=AI Workbench
Comment=Open WebUI (Ollama + Lemonade)
Exec=xdg-open http://localhost:3000
Icon=applications-science
DESK
    ok "Open WebUI on http://localhost:3000 (app menu: AI Workbench). First account you create is the admin."
  fi
}

p_ai_later() { # after an offline install: "sudo donkeybox" with a network adds what the stick couldn't carry
  [[ $ENABLE_AI == yes ]] && done_phase ai_offline && ! done_phase ai_online || return 0
  if ! curl -fsI --max-time 15 https://ollama.com >/dev/null 2>&1; then
    warn "The rest of the AI workbench (Open WebUI, Lemonade, more models) needs the network: connect, then run sudo donkeybox again."; return 0
  fi
  soft_phase ai_online "AI workbench: the parts that need the network" p_ai
}

pool_grow() { # pool_grow DISK: the freed staging space (plus anything left at the end) joins the pool as room to grow
  local disk=$1 n vg; vg=$(pool_vg) || die "The pool's LVM group isn't there. See $LOG_FILE"
  if [[ ! -e $(bylabel donkeybox-pool2) ]]; then
    echo ",,L" | sfdisk --no-reread --force --append "$disk" >>"$LOG_FILE" 2>&1
    n=$(sfdisk -d "$disk" | grep -c '^/dev/')
    sfdisk --no-reread --force --part-label "$disk" "$n" donkeybox-pool2 >>"$LOG_FILE" 2>&1
    partx -a --nr "$n" "$disk" 2>>"$LOG_FILE" || partx -u --nr "$n" "$disk" 2>>"$LOG_FILE" || true
    udevadm settle
    [[ -e $(bylabel donkeybox-pool2) ]] || die "The freed staging space didn't show up as a partition. Reboot and run donkeybox again: it picks up here."
  fi
  if ! pvs "$(bylabel donkeybox-pool2)" >/dev/null 2>&1; then
    pvcreate -q -y "$(bylabel donkeybox-pool2)" >>"$LOG_FILE" 2>&1 && vgextend -q "$vg" "$(bylabel donkeybox-pool2)" >>"$LOG_FILE" 2>&1 ||
      warn "The freed staging space couldn't join the pool (see $LOG_FILE): it stays unused, nothing else changes."
  fi
}
# The firmware's boot list (NVRAM), saved before a rehearsal touches anything and put back at its end: the boot
# order as found comes first again, so the laptop starts its own drive (factory Windows) as before. DonkeyBox's and
# Ubuntu's new entries stay at the end of the list (F12 picks them while the USB drive is plugged in);
# donkeybox-bootlist restore FILE --drop-new takes them out too, once the rehearsal is over.
bootlist_save() { # bootlist_save FILE
  command -v efibootmgr >/dev/null && [[ -d /sys/firmware/efi ]] || { warn "No UEFI boot list to save (efibootmgr or UEFI missing)."; return 0; }
  efibootmgr >"$1" 2>>"$LOG_FILE" && ok "Boot list saved: $(sed -n 's/^BootOrder: //p' "$1")" || warn "Couldn't read the boot list."
}
p_bootlist_restore() {
  local f=/var/lib/donkeybox/bootlist.before
  [[ -f $f ]] || { warn "No saved boot list: leaving the firmware's boot order as it is."; return 0; }
  "$REPO/scripts/boot/donkeybox-bootlist" restore "$f" >>"$LOG_FILE" 2>&1 || { warn "Couldn't put the boot order back (see $LOG_FILE)."; return 0; }
  install -D -m 755 "$REPO/scripts/boot/donkeybox-bootlist" /usr/local/sbin/donkeybox-bootlist
  ok "Boot order as found: the laptop starts its own drive again. F12 > DonkeyBox starts this USB drive. When the rehearsal is over: sudo donkeybox-bootlist restore $f --drop-new"
}
p_cleanup() {
  tm || ask_yes "Both VMs installed and working? Staging (ISOs, downloads) gets deleted now." n || die "Stopped before cleanup. Run donkeybox again when ready."
  local disk n
  # Progress and log move off staging first, so a run that stops halfway can still resume.
  mkdir -p /var/lib/donkeybox
  if [[ -e $(bylabel donkeybox-staging) ]]; then
    disk=/dev/$(lsblk -no PKNAME "$(bylabel donkeybox-staging)")
    cp "$STATE" /var/lib/donkeybox/state 2>/dev/null || true; STATE=/var/lib/donkeybox/state
    cp "$LOG_FILE" /var/log/donkeybox.log; LOG_FILE=/var/log/donkeybox.log
    # Everything holding files on staging has to let go: dashboard, Donkey Kong (ignores a polite stop), leftovers.
    cd /
    [[ -n ${DASH_PID:-} ]] && kill "$DASH_PID" 2>/dev/null || true
    DASH_DIR=""   # the dashboard lived on staging: stop writing status files there
    pkill -x mame 2>/dev/null || true; sleep 2; pkill -KILL -x mame 2>/dev/null || true
    if mountpoint -q "$STAGING"; then
      fuser -vm "$STAGING" >>"$LOG_FILE" 2>&1 || true
      fuser -km "$STAGING" 2>/dev/null || true; sleep 1
      umount "$STAGING" || die "Staging is still busy (see fuser output in $LOG_FILE). Close what uses $STAGING and run donkeybox again."
    fi
    # Deleting the partition leaves its data readable: discard it (the SSD forgets it) before it goes.
    blkdiscard -f "$(bylabel donkeybox-staging)" >>"$LOG_FILE" 2>&1 \
      || dd if=/dev/zero of="$(bylabel donkeybox-staging)" bs=1M count=64 status=none 2>>"$LOG_FILE" || true
    # Ubuntu runs from this disk, so the kernel can't reread the whole table: change it, then tell the kernel per partition.
    sfdisk --no-reread --force --delete "$disk" "$P_STAGING" >>"$LOG_FILE" 2>&1
    partx -d --nr "$P_STAGING" "$disk" 2>>"$LOG_FILE" || true
  else
    disk=/dev/$(lsblk -no PKNAME "$(bylabel donkeybox-ubuntu)")   # staging already gone: an earlier try stopped after deleting it
    STATE=/var/lib/donkeybox/state; LOG_FILE=/var/log/donkeybox.log
  fi
  if [[ -e $(bylabel donkeybox-pool) ]]; then
    pool_grow "$disk"
  elif [[ ! -e $(bylabel donkeybox-exchange) ]]; then
    # Older layout: a new exchange partition fills the freed staging space plus the rest of the disk.
    echo ",,L" | sfdisk --no-reread --force --append "$disk" >>"$LOG_FILE" 2>&1
    n=$(sfdisk -d "$disk" | grep -c '^/dev/')
    sfdisk --no-reread --force --part-label "$disk" "$n" donkeybox-exchange >>"$LOG_FILE" 2>&1
    partx -a --nr "$n" "$disk" 2>>"$LOG_FILE" || partx -u --nr "$n" "$disk" 2>>"$LOG_FILE" || true
    udevadm settle
    [[ -e $(bylabel donkeybox-exchange) ]] || die "The new exchange partition didn't show up. Reboot and run donkeybox again: it picks up here."
    mkfs.exfat -L EXCHANGE "$(bylabel donkeybox-exchange)" >>"$LOG_FILE"
  fi
  if [[ -e $(bylabel donkeybox-exchange) ]]; then
  mkdir -p /srv/exchange
  # exFAT has no owners: the mount gives every file to the desktop user (not always uid 1000)
  grep -q donkeybox-exchange /etc/fstab || echo "PARTLABEL=donkeybox-exchange /srv/exchange exfat nosuid,nodev,noexec,uid=$(id -u "$LIVE_USER"),gid=$(id -g "$LIVE_USER"),nofail 0 0" >>/etc/fstab
  mountpoint -q /srv/exchange || mount /srv/exchange
  fi
  grep -q donkeybox-staging /etc/fstab && sed -i '/donkeybox-staging/d' /etc/fstab
  dk_shortcut; ssd_copy_shortcut; extras_iso
  rm -f /etc/xdg/autostart/donkeybox.desktop
  # Test runs: the test password stays nowhere once the install is done.
  # (|| true: a real install has no such line, and "nothing found" must not count as a failure)
  { grep -rlZ '^TEST_PASSWORD=' /opt/donkeybox /var/lib/donkeybox /etc/donkeybox 2>/dev/null || true; } | xargs -0r sed -i '/^TEST_PASSWORD=/d'
  trace_shred   # --debug: the trace of the install so far goes too (review N4)
  # Back to Ubuntu's normal Wayland desktop from the next login.
  [[ -f /etc/gdm3/custom.conf ]] && sed -i '/^# DonkeyBox: X11 while installing/{N;d}' /etc/gdm3/custom.conf
  touch /var/lib/donkeybox/cleanup-done
  if [[ -e $(bylabel donkeybox-exchange) ]]; then
    ok "Staging deleted; exchange partition ($(human "$(lsblk -bno SIZE "$(bylabel donkeybox-exchange)")"), exFAT) mounted at /srv/exchange"
  else ok "Staging deleted; the pool has $(vgs --noheadings -o vg_free --units g "$(pool_vg)" | tr -d ' ') free to grow into later"; fi
}

launcher_build() { # launcher_build PARTITION LABEL: the launcher OS, built fresh onto that partition
  local part=$1 fslabel=$2 r=/mnt/donkeybox-launcher
  command -v mmdebstrap >/dev/null || run_apt "Install mmdebstrap" install -y mmdebstrap
  mountpoint -q "$r" && umount -R "$r"
  mkfs.ext4 -q -F -L "$fslabel" "$part"; mkdir -p "$r"; mount "$part" "$r"
  local pkgs="linux-image-generic-hwe-24.04,linux-firmware,initramfs-tools,systemd-sysv,systemd-resolved,udev,kmod"
  pkgs+=",cryptsetup,lvm2,qemu-system-x86,qemu-system-gui,ovmf,swtpm,swtpm-tools,cage,dbus,libpam-systemd,tpm2-tools,fonts-dejavu-core"
  pkgs+=",iwd,wireless-regdb"   # Wi-Fi (the laptop has no Ethernet port); networks come from the unlocked VM volume
  pkgs+=",python3,pciutils,usbutils"   # hardware hand-over helper (scripts/vm/handover.py); lspci/lsusb for the test plan
  local mirrors=("deb http://archive.ubuntu.com/ubuntu noble main restricted universe"
                 "deb http://archive.ubuntu.com/ubuntu noble-updates main restricted universe"
                 "deb http://security.ubuntu.com/ubuntu noble-security main restricted universe")
  # The stick's repo (checked in payload_check). copy:, not file: mmdebstrap's chroot can't see the stick's path (run 24).
  [[ $OFFLINE == yes ]] && mirrors=("deb [trusted=yes] copy:$(pl apt) ./")
  run_metered "Launcher OS (stripped-down Ubuntu)" $((2600 * 1024**2)) "du -sbx $r | cut -f1" -- \
    mmdebstrap --variant=apt --components=main,restricted,universe --include="$pkgs" \
      --customize-hook='chroot "$1" systemctl enable systemd-networkd systemd-resolved' \
      --customize-hook='cd "$1/boot" && ln -sf "$(ls vmlinuz-* | sort -V | tail -1)" vmlinuz && ln -sf "$(ls initrd.img-* | sort -V | tail -1)" initrd.img' \
      --customize-hook='printf "%s\n" "# DonkeyBox: the launcher may hand the Radeon to Windows; donkeybox-launch loads amdgpu itself otherwise" "blacklist amdgpu" "softdep amdgpu pre: vfio-pci" >"$1/etc/modprobe.d/donkeybox-gpu.conf"' \
      --customize-hook='printf "%s\n" vfio vfio_iommu_type1 vfio_pci >>"$1/etc/initramfs-tools/modules"' \
      --customize-hook='chroot "$1" update-initramfs -u -k all' \
      noble "$r" "${mirrors[@]}"
  cat >"$r/etc/fstab" <<'FSTAB'
LABEL=DBXLAUNCH / ext4 ro,noatime 0 1
tmpfs /tmp tmpfs nosuid,nodev 0 0
tmpfs /var/tmp tmpfs nosuid,nodev 0 0
tmpfs /var/lib/systemd tmpfs mode=0755 0 0
tmpfs /var/lib/iwd tmpfs mode=0700 0 0
FSTAB
  echo donkeybox-launcher >"$r/etc/hostname"; : >"$r/etc/machine-id"
  mkdir -p "$r/etc/systemd/journald.conf.d" "$r/etc/systemd/network" "$r/var/lib/donkeybox/win" "$r/var/lib/donkeybox/mac" "$r/etc/donkeybox"
  printf '[Journal]\nStorage=volatile\n' >"$r/etc/systemd/journald.conf.d/volatile.conf"
  # Power button: a short press goes to the running VM (donkeybox-launch); a long press still powers off.
  mkdir -p "$r/etc/systemd/logind.conf.d"
  # Lid: the hand-over helper (handover.py) puts the VM to sleep first, then the laptop. logind must not do it alone.
  printf '[Login]\nHandlePowerKey=ignore\nHandlePowerKeyLongPress=poweroff\nHandleLidSwitch=ignore\nHandleLidSwitchExternalPower=ignore\nHandleLidSwitchDocked=ignore\n' >"$r/etc/systemd/logind.conf.d/donkeybox.conf"
  printf '[Match]\nType=ether\n\n[Network]\nDHCP=yes\n' >"$r/etc/systemd/network/20-wired.network"
  printf '[Match]\nType=wlan\n\n[Network]\nDHCP=yes\nIgnoreCarrierLoss=3s\n' >"$r/etc/systemd/network/25-wireless.network"
  mkdir -p "$r/etc/iwd" "$r/var/lib/iwd"
  printf '[General]\nEnableNetworkConfiguration=false\n\n[Network]\nNameResolvingService=systemd\n' >"$r/etc/iwd/main.conf"
  echo "options kvm ignore_msrs=1 report_ignored_msrs=0" >"$r/etc/modprobe.d/donkeybox-kvm.conf"
  mkdir -p "$r/opt/donkeybox/scripts"; cp -R "$REPO/scripts/vm" "$r/opt/donkeybox/scripts/"
  install -m 755 "$REPO/scripts/launcher/donkeybox-launch" "$r/usr/local/sbin/donkeybox-launch"
  install -m 644 "$REPO/scripts/launcher/donkeybox-launch.service" "$r/etc/systemd/system/"
  chroot "$r" systemctl enable donkeybox-launch.service >>"$LOG_FILE" 2>&1
  chroot "$r" systemctl set-default multi-user.target >>"$LOG_FILE" 2>&1
  if fake; then echo FAKE=1 >"$r/etc/donkeybox/launcher.conf"; cp -R "$VM_DIR/fake" "$r/var/lib/donkeybox/"; fi
  if tm && vm_pin_wanted; then   # practice VM only: the launcher types the boot PIN itself, so runs stay hands-off
    vm_pin_ask; trace_pause; echo "TEST_PIN=$VM_PIN_VALUE" >>"$r/etc/donkeybox/launcher.conf"; trace_resume
  fi
  local used; used=$(du -sbx "$r" 2>/dev/null | cut -f1) || true
  # mmdebstrap's hooks can leave /proc (etc.) mounted inside: take everything down, lazily if something holds on.
  umount -R "$r" 2>/dev/null || umount -lR "$r"
  ok "Launcher OS on $(basename "$part"): $(human "$used"), read-only, no desktop, no login"
}
p_launcher() {
  # The boot manager's Windows and macOS entries boot this: a stripped-down Ubuntu on its own partition
  # (launcher A) with no desktop and no login. It unlocks that VM's volume, runs the VM full screen and powers off.
  # It holds no keys: the VM volumes unlock by TPM (enrolled below) or their recovery passphrase.
  local part v
  part=$(bylabel donkeybox-launcher-a); [[ -e $part ]] || die "No launcher partition (donkeybox-launcher-a)."
  launcher_build "$part" DBXLAUNCH
  # Wi-Fi for the launcher: Ubuntu's saved networks, copied onto each VM's encrypted volume (now and on every change).
  install -m 644 "$REPO/scripts/systemd/donkeybox-wifi-sync.service" "$REPO/scripts/systemd/donkeybox-wifi-sync.path" /etc/systemd/system/
  systemctl daemon-reload; systemctl enable --now donkeybox-wifi-sync.path >>"$LOG_FILE" 2>&1 || true
  python3 -I "$REPO/scripts/wifi-sync.py" >>"$LOG_FILE" 2>&1 && ok "Saved Wi-Fi networks copied to the VM volumes (the launcher joins them)" ||
    warn "Couldn't copy the Wi-Fi networks for the launcher (see $LOG_FILE)."
  # TPM unlock for each VM volume, so the launcher never needs a key on disk (else it asks the recovery passphrase).
  # With VM_PIN=yes the TPM also wants the boot PIN (review M4): without it, anyone who boots another Linux on the
  # laptop gets the same PCR 7 and so the key. systemd-cryptenroll reads the new PIN from $NEWPIN.
  if [[ -e /dev/tpmrm0 ]]; then
    local pin=() how="by TPM"
    if vm_pin_wanted; then vm_pin_ask; pin=(--tpm2-with-pin=yes); how="by TPM + boot PIN"
      # SB_RESEAL_PIN=keep (default): kept root-only next to the VM key files, so the TPM re-seal after a Secure Boot or
      # firmware change (donkeybox-secureboot) never has to ask for it. ask: nothing stored, it asks once each time.
      if [[ ${SB_RESEAL_PIN:-keep} == keep ]]; then
        trace_pause; ( umask 077; printf '%s' "$VM_PIN_VALUE" >"$KEYS/boot-pin" ); trace_resume
      fi
    fi
    for v in win mac; do
      [[ -e $(vmvol "$v") && -f $KEYS/$v.key ]] || continue
      trace_pause
      NEWPIN=$VM_PIN_VALUE systemd-cryptenroll --wipe-slot=tpm2 --unlock-key-file="$KEYS/$v.key" --tpm2-device=auto \
        --tpm2-pcrs=7 "${pin[@]}" "$(vmvol "$v")" >>"$LOG_FILE" 2>&1 && ok "$v volume unlocks $how in the launcher" ||
        warn "TPM enrolment for the $v volume failed: the launcher will ask for its recovery passphrase."
      trace_resume
    done
  else
    warn "No TPM: the launcher asks for the VM volume's recovery passphrase each time."
  fi
}

# Launcher A/B (gap analysis item 5): the launcher in use is the one labelled DBXLAUNCH. `donkeybox --update-launcher`
# builds a fresh one (current code, current kernel and QEMU from Ubuntu's archive) into the other slot, checks it,
# then swaps the labels: the new one becomes DBXLAUNCH, the old one DBXLAUNCH-OLD and stays as the way back
# (`donkeybox --launcher-rollback` swaps them again). Nothing on the VM volumes changes. The boot entries look for
# DBXLAUNCH and fall back to DBXLAUNCH-OLD when its kernel isn't there (a half-made or broken new slot).
launcher_grub_pick() { # GRUB lines: root = the launcher in use, or the previous one if that has no kernel
  cat <<'PICK'
set dbxl=DBXLAUNCH-OLD
if search --no-floppy --label --set=root DBXLAUNCH; then
  if [ -f /boot/vmlinuz ]; then set dbxl=DBXLAUNCH; fi
fi
if [ "$dbxl" = DBXLAUNCH-OLD ]; then search --no-floppy --label --set=root DBXLAUNCH-OLD; fi
PICK
}
launcher_slot_label() { blkid -s LABEL -o value "$1" 2>/dev/null; }
launcher_check() { # launcher_check PARTITION: the pieces a start needs are there (read-only look)
  local m=/mnt/donkeybox-launcher-check rc=0 f; mkdir -p "$m"; mount -o ro "$1" "$m" || return 1
  for f in boot/vmlinuz boot/initrd.img usr/local/sbin/donkeybox-launch etc/systemd/system/donkeybox-launch.service \
           opt/donkeybox/scripts/vm/run-windows.sh opt/donkeybox/scripts/vm/run-macos.sh usr/bin/qemu-system-x86_64 usr/bin/cage; do
    [[ -e $m/$f ]] || { warn "New launcher: $f missing"; rc=1; }
  done
  ((rc == 0)) && { chroot "$m" /usr/bin/qemu-system-x86_64 --version >/dev/null 2>&1 || { warn "New launcher: its QEMU doesn't run"; rc=1; }; }
  umount "$m"; return $rc
}
update_launcher() {
  local a b act new; a=$(bylabel donkeybox-launcher-a); b=$(bylabel donkeybox-launcher-b)
  [[ -e $a && -e $b ]] || die "This install has no second launcher slot (donkeybox-launcher-b)."
  if [[ $(launcher_slot_label "$a") == DBXLAUNCH ]]; then act=$a new=$b
  elif [[ $(launcher_slot_label "$b") == DBXLAUNCH ]]; then act=$b new=$a
  else die "No launcher labelled DBXLAUNCH on $(disk_desc "$DBX_DISK"). Nothing was changed."; fi
  info "Launcher in use: $(basename "$act"). Building a fresh one on $(basename "$new") (the one in use isn't touched)."
  OFFLINE=no launcher_build "$new" DBXLNEW
  launcher_check "$new" || { e2label "$new" DBXLBAD 2>/dev/null; die "The new launcher failed its check: the one in use stays as it is. See $LOG_FILE"; }
  # Old one first: if this stops in between, no DBXLAUNCH exists and the boot entries take DBXLAUNCH-OLD.
  e2label "$act" DBXLAUNCH-OLD && e2label "$new" DBXLAUNCH || die "Couldn't swap the launcher labels. See $LOG_FILE"
  ok "Launcher updated: $(basename "$new") is in use now; $(basename "$act") is the way back (donkeybox --launcher-rollback)"
}
launcher_rollback() {
  local a b cur old p; a=$(bylabel donkeybox-launcher-a); b=$(bylabel donkeybox-launcher-b)
  for p in "$a" "$b"; do
    case $(launcher_slot_label "$p") in DBXLAUNCH) cur=$p ;; DBXLAUNCH-OLD) old=$p ;; esac
  done
  [[ -n ${old:-} ]] || die "There is no previous launcher (DBXLAUNCH-OLD) to go back to. Nothing was changed."
  [[ -n ${cur:-} ]] && e2label "$cur" DBXLAUNCH-OLD
  e2label "$old" DBXLAUNCH || die "Couldn't relabel $(basename "$old"). See $LOG_FILE"
  ok "Back to the previous launcher ($(basename "$old"))${cur:+; $(basename "$cur") is now the way back}"
}
p_bootmenu() {
  # Boot manager: Ubuntu, Windows 11, macOS. Windows/macOS boot the launcher partition, not Ubuntu.
  local e id name on f=/etc/grub.d/42_donkeybox
  { echo '#!/bin/sh'
    for e in "windows:Windows 11:${ENABLE_WINDOWS}" "macos:macOS:${ENABLE_MACOS}"; do
      IFS=: read -r id name on <<<"$e"; [[ $on == yes ]] || continue
      echo "cat <<MENU"
      echo "menuentry '$name' --class $id {"
      launcher_grub_pick | sed 's/^/  /; s/\$/\\$/g'   # $dbxl: GRUB's, not update-grub's shell
      echo "  linux /boot/vmlinuz root=LABEL=\\\$dbxl ro quiet \${GRUB_CMDLINE_LINUX} donkeybox.vm=$id $(grep -o 'amd_iommu=on\|iommu=pt' /etc/default/grub.d/donkeybox.cfg 2>/dev/null | tr '\n' ' ' || true)"
      echo "  initrd /boot/initrd.img"
      echo "}"
      echo "MENU"
    done; } >"$f"
  chmod 755 "$f"
  printf 'GRUB_TIMEOUT_STYLE=menu\nGRUB_TIMEOUT=5\n' >/etc/default/grub.d/donkeybox-menu.cfg
  quiet_desktop
  # The earlier stopgap (VM full screen on top of Ubuntu's desktop) is gone.
  rm -f /etc/sudoers.d/donkeybox-vms /etc/xdg/autostart/donkeybox-bootvm.desktop
  update-grub >>"$LOG_FILE" 2>&1
  ok "Boot menu: Ubuntu$([[ $ENABLE_WINDOWS == yes ]] && echo ', Windows 11')$([[ $ENABLE_MACOS == yes ]] && echo ', macOS') (5 seconds to pick at power-on)"
}

signed_grub() { # FILE: a GRUB with a Secure Boot signature (Ubuntu's signed GRUB also reads grub.cfg from its own folder)
  python3 -I - "$1" <<'PE' 2>/dev/null
import struct, sys
d = open(sys.argv[1], "rb").read()
pe = struct.unpack_from("<I", d, 0x3c)[0]; opt = pe + 24
dirs = opt + (112 if struct.unpack_from("<H", d, opt)[0] == 0x20b else 96)   # PE32+ or PE32
off, size = struct.unpack_from("<II", d, dirs + 4 * 8)                       # data directory 4: certificate table
sys.exit(0 if size > 0 and b"fw_path" in d else 1)
PE
}

# No "Welcome to Ubuntu" window and no Software Updater pop-up over Donkey Kong (now and on later logins).
# Icon-only boot picker (rEFInd): a penguin (or the Ubuntu logo), an apple and a Windows logo on black, nothing else.
# GRUB stays installed underneath and boots Ubuntu straight through (hold Esc at power-on for its menu).
p_bootpicker() {
  if [[ ${BOOT_PICKER:-refind} != refind ]]; then ok "Boot picker: GRUB's menu (BOOT_PICKER=${BOOT_PICKER})"; return 0; fi
  echo "refind refind/install_to_esp boolean false" | debconf-set-selections   # we run refind-install ourselves
  command -v refind-install >/dev/null || run_apt "Install rEFInd" install -y refind
  refind-install --yes >>"$LOG_FILE" 2>&1 || die "refind-install failed (see $LOG_FILE)."
  local esp=/boot/efi/EFI/refind src=/usr/share/refind/refind
  [[ -f $esp/refind_x64.efi ]] || die "rEFInd isn't on the EFI partition ($esp)."
  [[ -d $esp/icons ]] || cp -R "$src/icons" "$esp/"
  # Background: dark charcoal, not black (Tux's black body vanished on black, run 5). Selection: a soft light
  # rounded square behind the picked icon, so it's clear what Enter boots.
  python3 -I - "$esp" <<'PY'
import os, struct, sys, zlib
def png(path, w, h, px):   # px(x, y) -> (r, g, b, a)
    def chunk(t, d): return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xffffffff)
    raw = b"".join(b"\0" + b"".join(bytes(px(x, y)) for x in range(w)) for y in range(h))
    open(path, "wb").write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 6, 0, 0, 0))
                           + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b""))
d = sys.argv[1]
png(os.path.join(d, "donkeybox-bg.png"), 16, 16, lambda x, y: (0x2b, 0x2d, 0x30, 255))
S, R = 288, 40   # selection square for the big icons, rounded corners
def sel(x, y):
    cx = min(max(x, R), S - 1 - R); cy = min(max(y, R), S - 1 - R)
    inside = (x - cx) ** 2 + (y - cy) ** 2 <= R * R
    return (0xff, 0xff, 0xff, 70 if inside else 0)
png(os.path.join(d, "donkeybox-selection.png"), S, S, sel)
PY
  # Every entry goes through shim + GRUB, exactly like a plain Ubuntu boot. That matters: the VM volumes unlock
  # with the TPM sealed to PCR 7, and shim adds its SBAT entry to PCR 7. A path that skips shim (rEFInd straight
  # to the launcher kernel) changes PCR 7 and the TPM refuses (practice run 4).
  # Windows/macOS: copies of Ubuntu's own shim and SIGNED GRUB, with a grub.cfg next to them that boots the launcher.
  # Ubuntu's signed GRUB reads grub.cfg from its own folder first (fw_path), so no GRUB of our own is needed and
  # these entries also pass Secure Boot (checked Dec 22 in a Secure Boot VM: Ubuntu's signed GRUB read the
  # grub.cfg next to it; a grub-mkstandalone GRUB was refused with "Security Violation").
  # donkeybox-bootcopy (apt hook) refreshes the copies whenever Ubuntu updates shim or GRUB, so an old copy is never
  # left behind for a Secure Boot revocation (SBAT) to block. No signed GRUB: fall back to grub-mkstandalone.
  local ul=/EFI/ubuntu/shimx64.efi; [[ -f /boot/efi$ul ]] || ul=/EFI/ubuntu/grubx64.efi
  local cmd extra id t cfg loaders=()
  cmd=$(. /etc/default/grub 2>/dev/null; echo "${GRUB_CMDLINE_LINUX:-}")
  extra=$(grep -o 'amd_iommu=on\|iommu=pt' /etc/default/grub.d/donkeybox.cfg 2>/dev/null | tr '\n' ' ' || true)
  [[ -d /usr/lib/grub/x86_64-efi ]] || run_apt "Install GRUB EFI modules" install -y grub-efi-amd64-bin
  rm -rf /boot/efi/EFI/donkeybox   # the older ESP kernel copy (0.5.0 first try)
  for id in windows macos; do
    t=/boot/efi/EFI/donkeybox-$id; rm -rf "$t"
    [[ $id == windows && $ENABLE_WINDOWS != yes ]] && continue
    [[ $id == macos && $ENABLE_MACOS != yes ]] && continue
    install -d "$t"; cfg=$(mktemp)
    cat >"$cfg" <<GRUBCFG
set timeout=0
$(launcher_grub_pick)
linux /boot/vmlinuz root=LABEL=\$dbxl ro quiet $cmd donkeybox.vm=$id $extra
initrd /boot/initrd.img
boot
GRUBCFG
    if [[ -f /boot/efi/EFI/ubuntu/shimx64.efi && -f /boot/efi/EFI/ubuntu/grubx64.efi ]] && signed_grub /boot/efi/EFI/ubuntu/grubx64.efi; then
      cp /boot/efi/EFI/ubuntu/grubx64.efi "$t/grubx64.efi"; install -m 644 "$cfg" "$t/grub.cfg"
      [[ -f /boot/efi/EFI/ubuntu/mmx64.efi ]] && cp /boot/efi/EFI/ubuntu/mmx64.efi "$t/"   # shim's key manager, if it needs it
    else
      grub-mkstandalone -O x86_64-efi -o "$t/grubx64.efi" --modules="part_gpt part_msdos ext2 search search_label linux normal gzio test" \
        "boot/grub/grub.cfg=$cfg" >>"$LOG_FILE" 2>&1 || die "Couldn't build the $id boot loader (grub-mkstandalone, see $LOG_FILE)."
      warn "Ubuntu's signed GRUB not found: the $id entry uses an unsigned GRUB and needs Secure Boot off."
    fi
    rm -f "$cfg"
    if [[ -f /boot/efi/EFI/ubuntu/shimx64.efi ]]; then
      cp /boot/efi/EFI/ubuntu/shimx64.efi "$t/shimx64.efi"; loaders+=("$id=/EFI/donkeybox-$id/shimx64.efi")
    else loaders+=("$id=/EFI/donkeybox-$id/grubx64.efi"); fi
  done
  install -m 755 "$REPO/scripts/boot/donkeybox-bootcopy" /usr/local/sbin/donkeybox-bootcopy
  printf '// DonkeyBox: keep the Windows/macOS boot entries'"'"' copies of shim and GRUB in step with Ubuntu'"'"'s\nDPkg::Post-Invoke { "[ -x /usr/local/sbin/donkeybox-bootcopy ] && /usr/local/sbin/donkeybox-bootcopy --quiet || true"; };\n' \
    >/etc/apt/apt.conf.d/99donkeybox-bootcopy
  loader_for() { local l; for l in "${loaders[@]}"; do [[ ${l%%=*} == "$1" ]] && { echo "${l#*=}"; return; }; done; return 0; }   # no loader (VM switched off): empty, not an error
  # Our own icons (Ubuntu's rEFInd 0.13 has no apple: os_mac.png is an X; its Tux has a see-through belly).
  install -d "$esp/donkeybox-icons"; cp "$REPO/scripts/refind-icons/"*.png "$esp/donkeybox-icons/"
  icon() {   # first icon of the list that exists (ours first, then what this rEFInd version ships)
    local i; for i in "$@"; do
      [[ -f $esp/donkeybox-icons/$i ]] && { echo "/EFI/refind/donkeybox-icons/$i"; return; }
      [[ -f $esp/icons/$i ]] && { echo "/EFI/refind/icons/$i"; return; }
    done
    warn "rEFInd has none of these icons: $*"; echo "/EFI/refind/icons/$1"
  }
  vm_entry() {   # $1 title  $2 vm id  $3... icons to try
    local l; l=$(loader_for "$2"); [[ -n $l ]] || return 0
    printf 'menuentry "%s" {\n    icon %s\n    loader %s\n    graphics on\n}\n' "$1" "$(icon "${@:3}")" "$l"
  }
  local linux_icon; [[ ${BOOT_LINUX_ICON:-penguin} == ubuntu ]] && linux_icon=$(icon os_ubuntu.png penguin.png) || linux_icon=$(icon penguin.png os_linux.png)
  { cat <<CONF
# Written by DonkeyBox (p_bootpicker). Icons only: Ubuntu, Windows, macOS.
timeout 5
default_selection Ubuntu
hideui label,hints,arrows,badges,editor,singleuser,safemode,hwtest
showtools
banner donkeybox-bg.png
banner_scale fillscreen
selection_big donkeybox-selection.png
$([[ ${BOOT_TOUCH:-no} == yes ]] && echo enable_touch || true)
scanfor manual
use_nvram false

menuentry Ubuntu {
    icon $linux_icon
    loader $ul
    graphics on
}
CONF
    vm_entry "Windows 11" windows windows.png os_win.png
    vm_entry macOS macos apple.png os_mac.png
    true; } >"$esp/refind.conf"
  printf 'GRUB_TIMEOUT_STYLE=hidden\nGRUB_TIMEOUT=0\n' >/etc/default/grub.d/donkeybox-menu.cfg   # GRUB's menu stays one Esc away
  update-grub >>"$LOG_FILE" 2>&1
  ok "Boot picker: rEFInd, icons only ($(grep -c '^menuentry' "$esp/refind.conf") entries, 5 seconds, Ubuntu by default)"
}

# Secure Boot, automated (Beast, Dec 31): everything but the BIOS switch and one blue confirmation screen.
# donkeybox-secureboot makes this laptop's own signing key (kept in $KEYS/secureboot on the encrypted Ubuntu partition),
# puts Ubuntu's shim in front of rEFInd, signs rEFInd and its drivers, and queues the key for shim (mokutil: a blue
# MokManager screen at the next start asks to confirm it, password SB_MOK_PASSWORD). Its service, at every Ubuntu start,
# re-seals the Windows/macOS TPM unlock when PCR 7 changed (Secure Boot turned on, a firmware update), asking for the
# boot PIN once. donkeybox-bootcopy (apt hook) re-signs a new rEFInd. The Windows/macOS entries and both kernels are
# Ubuntu's own signed shim, GRUB and kernel, so they need no key of ours. With Secure Boot off all of this boots as before.
p_secureboot() {
  install -m 755 "$REPO/scripts/boot/donkeybox-secureboot" /usr/local/sbin/donkeybox-secureboot
  install -m 644 "$REPO/scripts/systemd/donkeybox-secureboot.service" "$REPO/scripts/systemd/donkeybox-pcr7-snapshot.service" /etc/systemd/system/
  install -D -m 644 "$REPO/scripts/boot/donkeybox-secureboot-note.desktop" /etc/xdg/autostart/donkeybox-secureboot-note.desktop
  systemctl daemon-reload; systemctl enable donkeybox-secureboot.service donkeybox-pcr7-snapshot.service >>"$LOG_FILE" 2>&1 || warn "Couldn't enable the Secure Boot service."
  if [[ ${BOOT_PICKER:-refind} != refind || ! -f /boot/efi/EFI/refind/refind.conf ]]; then
    ok "Secure Boot: nothing to sign (no rEFInd; Ubuntu's own signed boot files); the TPM re-seal service is on"; return 0
  fi
  # binutils: objcopy adds rEFInd's SBAT section (Gamma, Dec 31). Tools that won't install only leave Secure Boot
  # off (everything boots as before): never a reason to stop the install.
  if ! { command -v sbsign >/dev/null && command -v mokutil >/dev/null && command -v objcopy >/dev/null; }; then
    if ! run_apt "Secure Boot tools" install -y sbsigntool mokutil binutils; then
      warn "Couldn't install the Secure Boot tools (sbsigntool, mokutil, binutils): keep Secure Boot off. Everything boots as before; sudo donkeybox-secureboot sign once they're in."
      return 0
    fi
  fi
  if ! DBX_KEYS=$KEYS donkeybox-secureboot sign >>"$LOG_FILE" 2>&1; then
    warn "Couldn't sign rEFInd (see /var/log/donkeybox-secureboot.log): keep Secure Boot off. Everything boots as before."; return 0
  fi
  ok "Secure Boot: rEFInd signed with this laptop's own key, behind Ubuntu's shim"
  # Practice runs leave the blue screen out (it would wait at every reboot), unless SB_MOK=yes asks for it.
  local mok=${SB_MOK:-auto}; [[ $mok == auto ]] && { if tm; then mok=no; else mok=yes; fi }
  if [[ $mok == yes ]]; then
    if DBX_KEYS=$KEYS donkeybox-secureboot enroll >>"$LOG_FILE" 2>&1; then
      ok "Secure Boot key queued: at the next restart a blue screen asks to add it (Enroll MOK > Continue > Yes > password ${SB_MOK_PASSWORD:-donkeybox} > Reboot)"
    else warn "Couldn't queue the Secure Boot key (mokutil): run sudo donkeybox-secureboot enroll later. Secure Boot off still works."; fi
  fi
}

# The disk passphrase was in the installer's answer file: make sure no copy of it survives anywhere (older versions
# kept the answer file on staging).
scrub_secrets() {
  local f
  for f in /var/log/installer/autoinstall-user-data /var/log/installer/curtin-install/*partitioning*.conf \
           /var/log/installer/curtin-install.log /var/log/installer/subiquity-curtin-install.conf \
           ${STAGING:+$STAGING/autoinstall/autoinstall.yaml}; do
    [[ -f $f ]] && grep -qE "dm_crypt|key:|autoinstall" "$f" 2>/dev/null && shred -u "$f"
  done
  rmdir "${STAGING:-/nonexistent}/autoinstall" 2>/dev/null || true
}

quiet_desktop() {
  local u h; u=$(getent passwd 1000 | cut -d: -f1); h=$(getent passwd 1000 | cut -d: -f6)
  [[ -n $u && -d $h ]] || return 0
  install -d -o "$u" -g "$u" "$h/.config" "$h/.config/autostart"
  echo yes >"$h/.config/gnome-initial-setup-done"
  printf '[Desktop Entry]\nType=Application\nName=Software Updater\nExec=update-notifier\nHidden=true\n' \
    >"$h/.config/autostart/update-notifier.desktop"
  chown "$u:" "$h/.config/gnome-initial-setup-done" "$h/.config/autostart/update-notifier.desktop"
  pkill -u "$u" -f gnome-initial-setup 2>/dev/null || true   # -x matches only 15 characters of a name
  pkill -u "$u" -x update-notifier 2>/dev/null || true
  pkill -u "$u" -f update-manager 2>/dev/null || true
}

installed_main() {
  export LOG_STAGE=installed
  splash
  banner "DonkeyBox $VERSION (installed Ubuntu)"
  quiet_desktop
  dbx_disk_find "$(installed_disk)"   # this system's own disk only, whatever else is plugged in
  if [[ -e $(bylabel donkeybox-exchange) || -f /var/lib/donkeybox/cleanup-done ]]; then
    STATE=/var/lib/donkeybox/state; LOG_FILE=/var/log/donkeybox.log; touch "$STATE"
    # Finished before Claude was part of DonkeyBox, or its step failed (soft): add it now, still as a soft step (N3).
    if [[ ${ENABLE_CLAUDE:-yes} == yes ]]; then soft_phase claude "Claude Code + desktop app" p_claude; else soft_clear claude; fi
    dk_shortcut; ssd_copy_shortcut; extras_iso
    phase battery "Battery charge limit" p_battery
    hwcheck
    # Finished before the boot menu existed: add it now.
    if [[ $ENABLE_WINDOWS == yes || $ENABLE_MACOS == yes ]]; then
      phase launcher  "Launcher OS"  p_launcher
      phase bootmenu2 "Boot menu"    p_bootmenu
      phase bootpicker "Boot picker" p_bootpicker
      phase secureboot "Secure Boot signing" p_secureboot
    fi
    # The AI step failed (soft) before cleanup: retry it, online now (the stick's copy on staging is gone).
    if [[ $ENABLE_AI == yes ]]; then
      done_phase ai || soft_phase ai "AI workbench (Lemonade, Ollama, Open WebUI, models)" p_ai
    else soft_clear ai; soft_clear ai_online; fi
    p_ai_later
    finished "DonkeyBox already finished. Pick Windows or macOS in the boot menu, or run /opt/donkeybox/scripts/vm/run-*.sh"; exit 0
  fi
  if [[ ! -e $(bylabel donkeybox-staging) && -f /var/lib/donkeybox/state ]]; then   # stopped halfway through cleanup
    STATE=/var/lib/donkeybox/state; LOG_FILE=/var/log/donkeybox.log
    phase cleanup "Delete staging, free space to the pool" p_cleanup
    phase battery "Battery charge limit" p_battery
    banner "Done"; play "done"; finished "DonkeyBox finished."; exit 0
  fi
  mount_staging; sizes_load
  if rehearsal; then mkdir -p /etc/donkeybox; : >/etc/donkeybox/rehearsal   # donkeybox-secureboot then never puts itself first
    [[ -f $STATE_DIR/bootlist.before ]] && install -D -m 644 "$STATE_DIR/bootlist.before" /var/lib/donkeybox/bootlist.before; fi
  scrub_secrets
  payload_find staged; payload_apt   # the payload copy on staging (stick checked before the wipe): still offline
  [[ -f $STATE_DIR/msdm.sha256 ]] && install -D -m 600 "$STATE_DIR/msdm.sha256" /var/lib/donkeybox/msdm.sha256
  if tm && ! done_phase e2e_linux; then e2e_result linux PASS "Ubuntu installed and booted; DonkeyBox resumed"; mark e2e_linux; fi
  dash_start "$STAGING/dash" 8080
  FLOORS=("VM packages")
  [[ ${ENABLE_CLAUDE:-yes} == yes ]] && FLOORS+=("Claude Code + desktop app")
  [[ -e $(bylabel donkeybox-pool) ]] && FLOORS+=("Pool: Windows, macOS and shared volumes" "Shared volume (encrypted)")
  [[ $ENABLE_WINDOWS == yes ]] && FLOORS+=("Windows VM volume + config" "Install Windows (unattended)")
  [[ $ENABLE_MACOS == yes ]] && FLOORS+=("macOS VM volume + config" "Install macOS")
  [[ $ENABLE_AI == yes ]] && FLOORS+=("AI workbench (Lemonade, Ollama, Open WebUI, models)")
  [[ $ENABLE_WINDOWS == yes || $ENABLE_MACOS == yes ]] && FLOORS+=("Launcher OS" "Boot menu" "Boot picker" "Secure Boot signing")
  FLOORS+=("Delete staging, free space to the pool")
  if rehearsal; then FLOORS+=("Put the laptop's boot list back"); else FLOORS+=("Battery charge limit"); fi
  vm_recovery_ask_all   # every question up front, then the long part runs by itself
  phase deps_host    "VM packages"                p_deps_host
  p_donkey_kong   # mandatory here too: the VM installs are the long part
  [[ ${ENABLE_CLAUDE:-yes} == yes ]] && soft_phase claude "Claude Code + desktop app" p_claude
  if [[ -e $(bylabel donkeybox-pool) ]]; then   # older installs had a partition per VM and no pool
    phase pool   "Pool: Windows, macOS and shared volumes" p_pool
    phase shared "Shared volume (encrypted)"               p_shared
  fi
  if [[ $ENABLE_WINDOWS == yes ]]; then
    E2E_GUEST=windows
    phase win_prep     "Windows VM volume + config"   p_win_prep
    phase win_install  "Install Windows (unattended)" p_win_install
  fi
  if [[ $ENABLE_MACOS == yes ]]; then
    E2E_GUEST=macos
    phase mac_prep     "macOS VM volume + config"   p_mac_prep
    phase mac_install  "Install macOS"              p_mac_install
  fi
  E2E_GUEST=linux
  # Beast (Dec 15): the AI workbench goes last, after the Windows and macOS VMs (big model downloads wait).
  [[ $ENABLE_AI == yes ]] && soft_phase ai     "AI workbench (Lemonade, Ollama, Open WebUI, models)" p_ai
  if [[ $ENABLE_WINDOWS == yes || $ENABLE_MACOS == yes ]]; then
    phase launcher  "Launcher OS"  p_launcher
    phase bootmenu2 "Boot menu"    p_bootmenu
    phase bootpicker "Boot picker" p_bootpicker
    phase secureboot "Secure Boot signing" p_secureboot
  fi
  phase cleanup      "Delete staging, free space to the pool" p_cleanup
  rehearsal && phase bootlist "Put the laptop's boot list back" p_bootlist_restore
  # The charge limit lives in the laptop's own firmware (it holds for factory Windows too): a rehearsal leaves it alone.
  if rehearsal; then info "Rehearsal: the battery charge limit is left as it is (it would change the laptop itself)."
  else phase battery      "Battery charge limit"           p_battery; fi   # the very last step: its window waits for you
  hwcheck
  banner "Done"; play "done"
  local vms=""   # only the VMs this install set up
  [[ $ENABLE_WINDOWS == yes ]] && vms+="  Windows: /opt/donkeybox/scripts/vm/run-windows.sh"
  [[ $ENABLE_MACOS == yes ]] && vms+="  macOS: /opt/donkeybox/scripts/vm/run-macos.sh"
  finished "DonkeyBox finished.$vms"
}

# --debug (review N4): the trace is root's only (it shows every command), and cleanup shreds it: a new one then holds
# only the steps after cleanup. Secrets never reach it in the first place (trace_pause, ask_secret).
TRACE_FILE=/var/log/donkeybox.trace
trace_open() {
  ( umask 077; : >>"$TRACE_FILE" ); chmod 600 "$TRACE_FILE"   # an older trace from before this fix was 644
  exec 9>>"$TRACE_FILE"; BASH_XTRACEFD=9
  PS4='+ $(date +%T) ${BASH_SOURCE[0]##*/}:$LINENO: '; set -x
}
trace_shred() {
  [[ ${DEBUG:-no} == yes && -f $TRACE_FILE ]] || return 0
  set +x; exec 9>&-; shred -u "$TRACE_FILE" 2>>"$LOG_FILE" || rm -f "$TRACE_FILE"
  trace_open; info "Debug trace up to cleanup shredded; the rest goes to a new $TRACE_FILE"
}

# Library mode (the Secure Boot practice rig, tests): every function defined, nothing run.
[[ ${DONKEYBOX_LIB:-} == 1 ]] && return 0 2>/dev/null
if [[ -n ${LAUNCHER_CMD:-} ]]; then   # installed Ubuntu only; changes only the launcher slots
  is_live && { echo "Run this from the installed Ubuntu, not the stick." >&2; exit 2; }
  [[ $EUID -eq 0 ]] || { echo "Run it with sudo." >&2; exit 2; }
  LOG_FILE=/var/log/donkeybox.log; dbx_disk_find "$(installed_disk)"
  if [[ $LAUNCHER_CMD == update ]]; then update_launcher; else launcher_rollback; fi
  E2E_SENT=1; exit 0
fi
if [[ ${CHECK:-no} == yes ]]; then   # before the window, the lock and the log: it changes nothing
  _rc=0; dbx_check || _rc=$?; E2E_SENT=1; exit $_rc   # E2E_SENT: a FAIL here is no failed run for the EXIT trap to log
fi
launch_window "$@" && exit 0
# No sleep, suspend or idle action while DonkeyBox runs (a suspend would freeze a VM install).
if [[ -z ${DONKEYBOX_INHIBITED:-} ]] && command -v systemd-inhibit >/dev/null; then
  DONKEYBOX_INHIBITED=1 exec systemd-inhibit --what=sleep:idle:handle-lid-switch --who=DonkeyBox \
    --why="Installing" bash "$SELF" "$@"   # bash: a fresh download may not be executable
fi
# One DonkeyBox at a time (the autostart entry and a hand-started copy must not race on the same disk).
exec 8>/run/donkeybox.lock
flock -n 8 || { echo "DonkeyBox is already running (another window). This one stops; nothing was changed." >&2; exit 1; }
touch "$LOG_FILE"
if [[ ${DEBUG:-no} == yes ]]; then   # every command, timestamped, in its own file (the normal log stays readable)
  trace_open; info "Debug trace: $TRACE_FILE (root only)"
fi
if is_live; then live_main; else installed_main; fi
