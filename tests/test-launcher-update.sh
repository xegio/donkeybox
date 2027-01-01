#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2317  # variables read by the functions under test; stubs are called indirectly
# Launcher A/B (gap analysis item 5): --update-launcher builds into the slot not in use, checks it, then swaps the
# labels (old first, so a stop in between falls back to the old one); a failed check changes nothing; rollback swaps
# back; the boot entries fall back to DBXLAUNCH-OLD when DBXLAUNCH has no kernel (grub-script-check when installed).
#   bash tests/test-launcher-update.sh
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
fails=0
# pipefail off inside a check: "... | grep -q" ends the pipe early, and the writer's SIGPIPE must not count as a
# failure (it did, now and then, on a busy machine)
check() { set +o pipefail; if eval "$2"; then echo "PASS $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; set -o pipefail; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fn() { sed -n "/^$1() {/,/^}/p" scripts/donkeybox.sh; }
eval "$(fn launcher_grub_pick; fn launcher_slot_label; fn update_launcher; fn launcher_rollback)"
die() { echo "DIE: $*"; exit 1; }; info() { :; }; warn() { echo "WARN: $*"; }; ok() { echo "OK: $*"; }
disk_desc() { echo disk; }; LOG_FILE=/dev/null
bylabel() { case $1 in donkeybox-launcher-a) echo "$T/p3" ;; donkeybox-launcher-b) echo "$T/p4" ;; esac; }
# labels live in files; e2label and blkid read/write them; a log keeps the order of changes
lab() { cat "$T/label${1##*/}" 2>/dev/null; }; : >"$T/p3"; : >"$T/p4"
blkid() { lab "${*: -1}"; }
e2label() { echo "$2" >"$T/label${1##*/}"; echo "$1=$2" >>"$T/order"; }
launcher_build() { echo "build $1 $2" >>"$T/order"; e2label "$1" "$2"; }
launcher_check() { [[ ${CHECK_OK:-yes} == yes ]]; }
state() { echo "p3=$(lab p3) p4=$(lab p4)"; }
run() { : >"$T/order"; ( "$@" ) >"$T/out" 2>&1; }

echo DBXLAUNCH >"$T/labelp3"; : >"$T/labelp4"   # as installed: A in use, B never used
run update_launcher
check "update: builds into B (the slot not in use), B in use, A the way back" '[[ $(state) == "p3=DBXLAUNCH-OLD p4=DBXLAUNCH" ]] && grep -qx "build $T/p4 DBXLNEW" "$T/order"'
check "  the old one is relabelled first (a stop in between leaves DBXLAUNCH-OLD to boot)" \
  '[[ $(sed -n 2p "$T/order") == "$T/p4=DBXLNEW" && $(sed -n 3p "$T/order") == "$T/p3=DBXLAUNCH-OLD" && $(sed -n 4p "$T/order") == "$T/p4=DBXLAUNCH" ]]'
check "  OFFLINE=no: the build takes today's kernel and QEMU from Ubuntu's archive" 'fn update_launcher | grep -q "OFFLINE=no launcher_build"'
run update_launcher
check "update again: builds into A now, B the way back" '[[ $(state) == "p3=DBXLAUNCH p4=DBXLAUNCH-OLD" ]]'
CHECK_OK=no run update_launcher; rc=$?
check "a new launcher that fails its check: the one in use stays" '(( rc != 0 )) && [[ $(state) == "p3=DBXLAUNCH p4=DBXLBAD" ]] && grep -q "stays as it is" "$T/out"'
echo DBXLAUNCH-OLD >"$T/labelp4"
run launcher_rollback
check "rollback: the previous one is in use again" '[[ $(state) == "p3=DBXLAUNCH-OLD p4=DBXLAUNCH" ]]'
: >"$T/labelp3"; run launcher_rollback; rc=$?
check "rollback with no previous launcher: refused, nothing changed" '(( rc != 0 )) && [[ $(state) == "p3= p4=DBXLAUNCH" ]]'
: >"$T/labelp3"; : >"$T/labelp4"; run update_launcher; rc=$?
check "update with no launcher in use: refused" '(( rc != 0 )) && [[ -z $(cat "$T/order") ]]'

# the boot entries
check "the Windows/macOS boot entries both use the fallback pick" \
  '[[ $(grep -c "launcher_grub_pick" scripts/donkeybox.sh) -ge 3 ]] && grep -q "root=LABEL=\\\\\$dbxl" scripts/donkeybox.sh'
if command -v grub-script-check >/dev/null; then
  { echo "set timeout=0"; launcher_grub_pick; echo 'linux /boot/vmlinuz root=LABEL=$dbxl ro quiet donkeybox.vm=windows'; echo "initrd /boot/initrd.img"; echo boot; } >"$T/grub.cfg"
  check "  the ESP grub.cfg is valid GRUB script (grub-script-check)" 'grub-script-check "$T/grub.cfg"'
else echo "SKIP grub-script-check not installed"; fi
check "  standalone GRUB has the test module for [ -f ]" 'grep -q "gzio test\"" scripts/donkeybox.sh'
check "--update-launcher and --launcher-rollback are command-line switches" \
  'grep -q -- "--update-launcher) LAUNCHER_CMD=update" scripts/donkeybox.sh && grep -q -- "--launcher-rollback) LAUNCHER_CMD=rollback" scripts/donkeybox.sh'
if (( fails == 0 )); then echo "All passed"; else echo "$fails failed"; exit 1; fi
