#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2317  # variables read by the functions under test; stubs are called indirectly
# The top five of the Dec 22 code review, one check each (no disk, stick or root needed):
#   C1 partitions are found on the install disk only, and a second DonkeyBox disk stops the run before the wipe
#   H1 a stick rebuild keeps msdm.bin off the stick and finds the newest kept copy (make-stick.sh)
#   H2 a stick whose key table is another machine's is decided before the wipe
#   H3 practice-run settings are not carried into a rebuilt stick
#   H4 a step is marked done only after a sync
#   bash tests/test-review-fixes.sh
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
fails=0
# pipefail off inside a check: "... | grep -q" ends the pipe early, and the writer's SIGPIPE must not count as a
# failure (it did, now and then, on a busy machine)
check() { set +o pipefail; if eval "$2"; then echo "PASS $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; set -o pipefail; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
info() { :; }; ok() { echo "OK: $*" >>"$T/log"; }; warn() { echo "WARN: $*" >>"$T/log"; }
die() { echo "DIE: $*" >>"$T/log"; exit 1; }   # as in DonkeyBox: the run stops (tests call it in a subshell)
LOG_FILE=$T/donkeybox.log
fn() { sed -n "/^$1() {/,/^}/p" scripts/donkeybox.sh; }
eval "$(fn bylabel; fn dbx_disks; fn disk_desc; fn dbx_disk_find; fn mark; fn p_msdm; fn _msdm_ro; fn msdm_record)"

# ---- C1: two disks with the same partition names ----
# Stand-in lsblk: the new SSD (nvme0n1, being installed) and an old DonkeyBox SSD in a USB case (sda).
lsblk() {
  local rows='/dev/nvme0n1p1 donkeybox-esp /dev/nvme0n1
/dev/nvme0n1p5 donkeybox-ubuntu /dev/nvme0n1
/dev/nvme0n1p8 donkeybox-staging /dev/nvme0n1
/dev/sda1 donkeybox-esp /dev/sda
/dev/sda5 donkeybox-ubuntu /dev/sda
/dev/sdb1 DONKEYBOX /dev/sdb'
  case "$*" in
    "-rnpo NAME,PARTLABEL "*) awk -v d="${*: -1}" '$3 == d {print $1, $2}' <<<"$rows" ;;
    "-rnpo NAME,PARTLABEL") awk '{print $1, $2}' <<<"$rows" ;;
    "-rnpo PKNAME,PARTLABEL") awk '{print $3, $2}' <<<"$rows"; printf ' \n' ;;
    *) echo x ;;
  esac
}
DBX_DISK=/dev/nvme0n1
check "C1 bylabel finds Ubuntu on the install disk" '[[ $(bylabel donkeybox-ubuntu) == /dev/nvme0n1p5 ]]'
DBX_DISK=/dev/sda
check "C1 ...and on the old disk only when that is the one picked" '[[ $(bylabel donkeybox-ubuntu) == /dev/sda5 ]]'
DBX_DISK=/dev/sda
check "C1 a name missing on the picked disk gives a path that doesn't exist" '[[ ! -e $(bylabel donkeybox-staging) ]]'
DBX_DISK=""
check "C1 no disk picked: a name two disks carry counts as missing" '[[ ! -e $(bylabel donkeybox-ubuntu) && $(bylabel donkeybox-ubuntu) != /dev/sda5 ]]'
check "C1 no disk picked: a name only one disk carries is found" '[[ $(bylabel donkeybox-staging) == /dev/nvme0n1p8 ]]'
check "C1 both DonkeyBox disks are listed (the stick is not)" '[[ $(dbx_disks | tr "\n" " ") == "/dev/nvme0n1 /dev/sda " ]]'
: >"$T/log"; DBX_DISK=""
( dbx_disk_find ); rc=$?
check "C1 a resume with two DonkeyBox disks stops, nothing changed" '(( rc != 0 )) && grep -q "More than one disk" "$T/log"'
blk=$(find /dev -maxdepth 1 -type b 2>/dev/null | head -1)
if [[ -n $blk ]]; then
  dbx_disk_find "$blk"; check "C1 the installed system's own disk (a hint) wins over the others" '[[ $DBX_DISK == "$blk" ]]'
fi
check "C1 p_partition refuses another DonkeyBox disk before ERASE" \
  'sed -n "/^p_partition() {/,/^}/p" scripts/donkeybox.sh | awk "/dbx_disks/{a=NR} /ask_exact/{b=NR} END{exit !(a && b && a < b)}"'
check "C1 nothing looks partitions up by /dev/disk/by-partlabel any more" \
  '! grep -n "by-partlabel/donkeybox" scripts/donkeybox.sh scripts/launcher/donkeybox-launch | grep -v "^\S*:\s*#" | grep -v "not-on-"'
unset -f lsblk

# ---- H4: sync before a step counts as done ----
STATE=$T/state; : >"$STATE"; calls=""
sync() { calls+="sync "; }
mark win_install; mark mac_install
check "H4 mark syncs before and after writing the step" '[[ $calls == "sync sync sync sync " ]] && grep -qx win_install "$STATE"'
check "H4 the staged payload is flushed and size-checked before .staged" \
  'sed -n "/^payload_stage() {/,/^}/p" scripts/lib/payload.sh | awk "/^  sync/{s=NR} /want == /{w=NR} /touch .*\.staged/{t=NR} END{exit !(s && w && t && s < w && w < t)}"'
unset -f sync

# ---- H2: another machine's key table is decided before the wipe ----
REPO=$T/kit; PRIVATE=$REPO/private; mkdir -p "$PRIVATE"; STATE_DIR=$T/staging; mkdir -p "$STATE_DIR"
printf 'machine-A' >"$PRIVATE/msdm.bin"; printf 'machine-B' >"$T/fw"; MSDM_FW=$T/fw
findmnt() { echo /; }; mount() { return 0; }; tm() { return 1; }
ENABLE_WINDOWS=yes
ask_yes() { return 1; }; : >"$T/log"; MSDM_RECORD_FW=no
( p_msdm ); rc=$?
check "H2 mismatch + no: stops before the wipe" '(( rc != 0 )) && grep -q "Nothing was wiped" "$T/log"'
ask_yes() { return 0; }; : >"$T/log"; MSDM_RECORD_FW=no
p_msdm; rc=$?   # not a subshell: MSDM_RECORD_FW is read below
check "H2 mismatch + yes: carries on with this machine's key" '(( rc == 0 )) && [[ $MSDM_RECORD_FW == yes ]]'
check "H2 the stick's copy is left as it was" '[[ $(cat "$PRIVATE/msdm.bin") == machine-A ]]'
rm -f "$STATE_DIR/msdm.sha256"; msdm_record
check "H2 the Windows step then checks against this machine's table" '[[ $(cat "$STATE_DIR/msdm.sha256") == "$(sha256sum "$T/fw" | cut -d" " -f1)" ]]'
printf 'other' >"$T/fw"; msdm_record
check "H2 a resume keeps the hash recorded at the start" '[[ $(cat "$STATE_DIR/msdm.sha256") != "$(sha256sum "$T/fw" | cut -d" " -f1)" ]]'
ENABLE_WINDOWS=no; ask_yes() { return 1; }; : >"$T/log"
p_msdm; rc=$?
check "H2 no Windows VM: a foreign key table doesn't matter" '(( rc == 0 ))'
unset -f findmnt mount ask_yes

# ---- H1 + H3: make-stick.sh keeps msdm.bin off the stick, drops practice-run settings ----
eval "$(sed -n '/^is_test_conf() {/,/^}/p' scripts/make-stick.sh)"
printf '# Written by test-vm.ps1: practice run inside VirtualBox\nTEST_MODE=yes\n' >"$T/test.conf"
printf 'BOOT_LINUX_ICON=ubuntu\n' >"$T/real.conf"
printf '# mine\nWIN_MEM=24G\nTEST_MODE=yes\n' >"$T/hand.conf"
check "H3 a test-vm.ps1 conf counts as practice settings" 'is_test_conf "$T/test.conf"'
check "H3 a conf with TEST_MODE=yes counts too" 'is_test_conf "$T/hand.conf"'
check "H3 a real conf is kept" '! is_test_conf "$T/real.conf"'
check "H1 the keep folder is off the stick and not deleted at exit" \
  'grep -q "^KEEP_ROOT=.*/var/lib/donkeybox/stick-keep" scripts/make-stick.sh && ! grep -n "rm -rf \"\$KEEP\"" scripts/make-stick.sh'
mkdir -p "$T/keep/20261201-1/private" "$T/keep/20261220-1/private"
printf old >"$T/keep/20261201-1/private/msdm.bin"; touch -d 2026-12-01 "$T/keep/20261201-1/private/msdm.bin"
printf new >"$T/keep/20261220-1/private/msdm.bin"
newest=$(find "$T/keep" -mindepth 3 -maxdepth 3 -path '*/private/msdm.bin' -printf '%T@ %p\n' | sort -n | tail -1 | cut -d' ' -f2-)
check "H1 the newest kept copy is the one found" '[[ $(cat "$newest") == new ]] && grep -q -- "-path .\*/private/msdm.bin. -printf" scripts/make-stick.sh'
check "H1/H3 the Windows stick maker keeps dated copies and drops test settings" \
  'grep -q "Test-DbxTestConf" windows/donkeybox.ps1 && ! grep -q "Remove-Item \$Keep -Recurse" windows/donkeybox.ps1'

if (( fails == 0 )); then echo "All passed"; else echo "$fails failed"; exit 1; fi
