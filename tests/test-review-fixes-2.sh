#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2317  # variables read by the functions under test; stubs are called indirectly
# The Dec 22 code review's medium and low findings fixed after the top five, one check each (no disk, stick or root).
# M10 (Windows retry lock), M12 (apt signature) and M13 (macOS recovery image) are in test-windows-watchdog.sh and
# test-payload-check.sh, next to the code they test.
#   bash tests/test-review-fixes-2.sh
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
fails=0
# pipefail off inside a check: "... | grep -q" ends the pipe early, and the writer's SIGPIPE must not count as a
# failure (it did, now and then, on a busy machine)
check() { set +o pipefail; if eval "$2"; then echo "PASS $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; set -o pipefail; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
info() { :; }; ok() { echo "OK: $*" >>"$T/log"; }; warn() { echo "WARN: $*" >>"$T/log"; }
die() { echo "DIE: $*" >>"$T/log"; exit 1; }   # as in DonkeyBox: the run stops (tests call it in a subshell)
_die_plain() { die "$@"; }
LOG_FILE=$T/donkeybox.log
fn() { sed -n "/^$1() {/,/^}/p" "${2:-scripts/donkeybox.sh}"; }

# ---- M2: the stick is never a target, and an optional serial pins the disk ----
eval "$(fn pick_disk)"; eval "$(fn disk_guess)"; eval "$(sed -n '/^boot_dev() {/p' scripts/donkeybox.sh)"
plan_sizes() { :; }; findmnt() { return 1; }; tm() { return 0; }   # tm: no question, TEST_DISK is the answer
eval "$(declare -f pick_disk | sed 's/\[\[ -b \$d \]\]/[[ -e $d ]]/')"   # /dev/null stands in for a disk
lsblk() {
  case "$*" in
    *"LABEL "*) printf '%s\n' "${STUB_LABELS:-}" ;;
    *"SERIAL "*) echo "${STUB_SERIAL:-S1}" ;;
    *"SIZE "*) echo $((1000 * 1024 ** 3)) ;;
    *) echo "" ;;
  esac
}
blkid() { return 1; }; MIN_DISK_GIB=400; TEST_DISK=/dev/null
: >"$T/log"; ( STUB_LABELS=$'DONKEYBOX\nDBXPAYLOAD'; pick_disk >/dev/null ); rc=$?
check "M2 a DonkeyBox stick is refused as the target (also when /cdrom isn't mounted)" '(( rc != 0 )) && grep -q "is a DonkeyBox stick" "$T/log"'
: >"$T/log"; ( TARGET_SERIAL=S9; pick_disk >/dev/null ); rc=$?
check "M2 TARGET_SERIAL set: another disk is refused" '(( rc != 0 )) && grep -q "not TARGET_SERIAL=S9" "$T/log"'
: >"$T/log"; ( TARGET_SERIAL=S1; pick_disk >/dev/null ); rc=$?
check "M2 TARGET_SERIAL set: the pinned disk is taken" '(( rc == 0 )) && grep -q "serial matches" "$T/log"'
: >"$T/log"; ( pick_disk >/dev/null ); rc=$?
check "M2 no TARGET_SERIAL: any disk as before" '(( rc == 0 ))'
check "M2 the disk's partitions are shown before ERASE" \
  'fn p_partition | awk "/lsblk -no NAME,SIZE,FSTYPE,LABEL,PARTLABEL/{a=NR} /ERASES EVERYTHING/{b=NR} END{exit !(a && b && a < b)}"'
unset -f lsblk blkid findmnt tm

# ---- M3: the stick maker's default is a DonkeyBox stick or the only USB disk ----
eval "$(fn stick_guess scripts/make-stick.sh)"
lsblk() {
  case "$*" in
    "-dpno NAME,TRAN") printf '%s\n' "${STUB_DISKS[@]}" ;;
    "-lno LABEL "*) [[ ${*: -1} == "${STUB_STICK:-none}" ]] && printf 'DONKEYBOX\nDBXPAYLOAD\n' || echo BACKUP ;;
  esac
}
STUB_DISKS=("/dev/sda usb" "/dev/sdb usb" "/dev/nvme0n1 nvme"); STUB_STICK=/dev/sdb
check "M3 two USB disks, one is a DonkeyBox stick: that one" '[[ $(stick_guess sdz) == /dev/sdb ]]'
STUB_STICK=none
check "M3 two USB disks, neither a DonkeyBox stick: no default" '[[ -z $(stick_guess sdz) ]]'
STUB_DISKS=("/dev/sda usb" "/dev/nvme0n1 nvme")
check "M3 one USB disk: that one" '[[ $(stick_guess sdz) == /dev/sda ]]'
check "M3 ...but never the disk this system runs from" '[[ -z $(stick_guess sda) ]]'
check "M3 no default: the maker stops instead of guessing" 'grep -q "none is a DonkeyBox stick" scripts/make-stick.sh'
check "M3 the Windows stick maker does the same (Get-StickDefault)" \
  'grep -q "^function Get-StickDefault" windows/donkeybox.ps1 && grep -q "\$default = Get-StickDefault \$usb" windows/donkeybox.ps1 && ! grep -q "\$default = \$usb\[0\].Number" windows/donkeybox.ps1'
unset -f lsblk

# ---- M5: Open WebUI on this laptop only ----
check "M5 Open WebUI listens on 127.0.0.1 only" 'fn p_ai | grep -q "docker run .*--network host" && fn p_ai | grep -q -- "-e HOST=127.0.0.1"'

# ---- M6: OSX-KVM pinned to one commit, the same in both places ----
c1=$(sed -n 's/^OSXKVM_COMMIT = "\([0-9a-f]\{40\}\)"$/\1/p' tools/payload.py)
c2=$(sed -n 's/^OSXKVM_COMMIT=\([0-9a-f]\{40\}\) .*/\1/p' scripts/donkeybox.sh)
check "M6 OSX-KVM is pinned to a commit (payload and online path agree)" '[[ -n $c1 && $c1 == "$c2" ]] && ! grep -q "heads/master" tools/payload.py'

# ---- M7: installed Ubuntu uses the staged payload, not a stick left in ----
eval "$(fn payload_find scripts/lib/payload.sh)"
blkid() { echo /dev/sdz3; }; mountpoint() { return 0; }; mount() { return 0; }
STAGING=$T/st; mkdir -p "$STAGING/payload"; : >"$STAGING/payload/SHA256SUMS"; PAYLOAD_MNT=$T/mnt
PAYLOAD=""; OFFLINE=no; payload_find; live=$PAYLOAD
check "M7 the live session uses the stick" '[[ $live == "$PAYLOAD_MNT" ]]'
PAYLOAD=""; OFFLINE=no; payload_find staged
check "M7 installed Ubuntu, not staged yet: still the stick" '[[ $PAYLOAD == "$PAYLOAD_MNT" ]]'
touch "$STAGING/payload/.staged"; PAYLOAD=""; OFFLINE=no; payload_find staged
check "M7 installed Ubuntu with the staged copy: the copy, even with the stick in" '[[ $PAYLOAD == "$STAGING/payload" && $OFFLINE == yes ]]'
check "M7 the installed stage asks for the staged copy" 'grep -q "^  payload_find staged; payload_apt" scripts/donkeybox.sh'
unset -f blkid mountpoint mount

# ---- M8: both recovery passphrases asked before the long part ----
eval "$(fn vm_recovery_ask; fn vm_recovery_ask_all; fn done_phase; fn bylabel)"
trace_pause() { :; }; trace_resume() { :; }   # ui.sh's (the --debug trace): nothing to pause here
declare -A VM_RECOVERY=()
asked=""; ask_secret() { asked+="$2|"; printf -v "$1" '%s' "pw-$RANDOM"; }
tm() { return 1; }; cryptsetup() { return 1; }; lsblk() { :; }; DBX_DISK=/dev/null
KEYS=$T/keys; STATE=$T/state2; : >"$STATE"; ENABLE_WINDOWS=yes ENABLE_MACOS=yes
vm_recovery_ask_all
check "M8 both VM volumes' passphrases are asked up front" '[[ $asked == *"win volume"* && $asked == *"mac volume"* ]]'
n=$asked; vm_recovery_ask mac
check "M8 the macOS step later doesn't ask again" '[[ $asked == "$n" && -n ${VM_RECOVERY[mac]} ]]'
VM_RECOVERY=(); asked=""; echo win_prep >"$STATE"; ENABLE_MACOS=no
vm_recovery_ask_all
check "M8 a resume asks only for volumes still to make (and not for a VM switched off)" '[[ -z $asked ]]'
check "M8 make_volume uses the passphrase asked up front" 'fn make_volume | grep -q "tm || vm_recovery_ask \"\$vm\"" && fn make_volume | grep -q "rp=\${VM_RECOVERY\[\$vm\]}"'
check "M8 asked before the first long step" 'fn installed_main | awk "/vm_recovery_ask_all/{a=NR} /phase deps_host/{b=NR} END{exit !(a && b && a < b)}"'
unset -f ask_secret tm cryptsetup lsblk

# ---- M9: a failed Claude or AI step is a warning; the run goes on ----
eval "$(fn soft_phase; fn phase; fn mark)"   # mark: the real one (syncs)
banner() { :; }; elevator() { :; }; _ship() { :; }; FLOORS=()
cat >"$T/m9.sh" <<EOF
set -Eeuo pipefail
T=$T
$(declare -f info ok warn soft_phase phase mark done_phase banner elevator _ship)
$(grep -E '^(soft_clear|soft_failed)\(\)' scripts/donkeybox.sh)
$(fn finished)
e2e_result() { echo "RESULT \$*" >>"\$T/log"; }   # as payload.sh's: the practice-run host's serial line
_die_plain() { echo "DIE: \$*" >>"\$T/log"; exit 1; }   # as ui.sh's die
die() { echo "E2E FAIL" >>"\$T/log"; _die_plain "\$@"; }  # as donkeybox.sh's: tells the practice-run host
trap 'die "line \$LINENO: \$BASH_COMMAND"' ERR
LOG_FILE=$T/m9.log STATE=$T/m9.state; : >"\$STATE"; FLOORS=(); C_DIM="" C_0=""
p_bad() { false; echo after-false; }
p_good() { :; }
soft_phase ai "AI workbench" p_bad
echo "reached the next step"
soft_phase claude "Claude Code" p_good
finished "DonkeyBox finished."
EOF
: >"$T/log"; out=$(bash "$T/m9.sh" 2>&1); rc=$?
check "M9 a failed step doesn't end the run" '(( rc == 0 )) && [[ $out == *"reached the next step"* ]]'
check "  ...it stops at its own first error (not carried on past it)" '[[ $out != *after-false* ]]'
check "  ...says so, and isn't marked done (the next start tries again)" 'grep -q "AI workbench failed" "$T/log" && ! grep -qx ai "$T/m9.state"'
check "  a step that works is marked done" 'grep -qx claude "$T/m9.state"'
check "  no FAIL line for the practice-run host (the run went on)" '! grep -q "E2E FAIL" "$T/log"'
check "N3 the failure is kept in the state file" 'grep -qx "softfail ai AI workbench" "$T/m9.state"'
check "N3 ...the run's last line names it (not a plain finished)" '[[ $(tail -n 1 "$T/log") == "WARN: DonkeyBox finished. Except: AI workbench (failed)."* ]]'
check "N3 ...the practice-run host gets a result line for it" 'grep -q "^RESULT linux SOFTFAIL AI workbench failed" "$T/log"'
sed -i -e 's/^soft_phase ai "AI workbench" p_bad$/soft_phase ai "AI workbench" p_good/' \
  -e 's/; : >"\$STATE"; FLOORS=()/; FLOORS=()/' "$T/m9.sh"   # the next start: the same state file, the step works now
: >"$T/log"; out=$(bash "$T/m9.sh" 2>&1); rc=$?
check "N3 the next start retries it: done, off the list, a plain finished line" \
  '(( rc == 0 )) && [[ $out == *"Claude Code (already done)"* ]] && grep -qx ai "$T/m9.state" && ! grep -q "^softfail" "$T/m9.state" && [[ $(tail -n 1 "$T/log") == "OK: DonkeyBox finished." ]]'
already=$(fn installed_main | sed -n '/cleanup-done ]]; then/,/exit 0$/p')
check "N3 after cleanup (already finished) Claude and AI are retried as soft steps, never hard" \
  '[[ $already == *"soft_phase claude"* && $already == *"soft_phase ai "* && $already != *" phase claude"* ]] && fn p_ai_later | grep -q "soft_phase ai_online"'
check "N3 every way a run ends names a failed soft step" '[[ $(fn installed_main | grep -c "finished \"DonkeyBox") == 3 ]] && ! fn installed_main | grep -q "ok \"DonkeyBox"'
check "M9 the Claude and AI steps are soft, the VMs and boot menu are not" \
  'fn installed_main | grep -q "soft_phase claude" && fn installed_main | grep -q "soft_phase ai " && fn installed_main | grep -q "phase win_install"'

# ---- M11: both stick makers read the stick back ----
check "M11 make-stick.sh verifies the payload after writing it (past the page cache)" \
  'grep -q "payload.py\" verify" scripts/make-stick.sh && grep -q "drop_caches" scripts/make-stick.sh && grep -q -- "--no-verify) VERIFY=no" scripts/make-stick.sh'
check "M11 donkeybox.ps1 verifies too (-NoVerify skips it)" 'grep -q "Invoke-Payload @(.verify., \$r)" windows/donkeybox.ps1 && grep -q "\[switch\]\$NoVerify" windows/donkeybox.ps1'

# ---- Lows ----
check "L1 the answer file (disk passphrase) is in RAM, not on staging" 'grep -q "local ai=/run/donkeybox-autoinstall" scripts/donkeybox.sh && ! grep -q "local ai=\$STAGING" scripts/donkeybox.sh'
check "L2 the whole disk is discarded after ERASE, on real hardware only" \
  'fn p_partition | awk "/blkdiscard/{a=NR} /systemd-detect-virt/{v=NR} /^  sfdisk/{s=NR} END{exit !(a && v && v < a && a < s)}"'
eval "$(fn dmi)"
dmidecode() { case $2 in system-product-name) echo 'Think"Pad $(touch '"$T"'/pwned) `id`' ;; *) echo plain ;; esac; }
s=$T/win; mkdir -p "$s"; : >"$s/vm.conf"
eval "$(fn p_win_prep | sed -n '/local k f/,/^  done/p' | sed 's/^  local k f$/k= f=/')"
( . "$s/vm.conf"; [[ $SYS_PRODUCT == 'Think"Pad $(touch '"$T"'/pwned) `id`' && $BIOS_VENDOR == plain ]] ); rc=$?
check "L3 a firmware string with \" \$ and backquotes reads back as itself, and nothing runs" '(( rc == 0 )) && [[ ! -e $T/pwned ]]'
r=$(grep -n 'exec sudo -E bash "$SELF"' scripts/donkeybox.sh | cut -d: -f1); f=$(grep -n '^sound_init' scripts/donkeybox.sh | cut -d: -f1)
check "L4 root before anything else runs" '[[ $(wc -l <<<"$r") == 1 && -n $r && -n $f ]] && (( r < f ))'
check "L5 no Claude Code binary in the payload any more" '! grep -q "claude/linux/claude" tools/payload.py'
check "crash table: an unformatted staging partition says to start over with --fresh" 'fn mount_staging | grep -q -- "--fresh"'

# ---- every lsblk option set the scripts use is one lsblk accepts (practice run 30: PR 8's -lnrpo, list and raw
# together, is refused by util-linux 2.39 and broke every partition lookup; the stand-in lsblk above can't see that) ----
check "lsblk: no call asks for list (-l) and raw (-r) output together" \
  '! grep -rnE "lsblk +-[a-zA-Z]*(l[a-zA-Z]*r|r[a-zA-Z]*l)" scripts install.sh live'
if command -v lsblk >/dev/null && lsblk >/dev/null 2>&1; then
  bad=""
  while read -r o; do lsblk $o >/dev/null 2>&1 || bad+="[$o] "; done < <(grep -rhoE "lsblk +-[a-zA-Z]+( +[A-Z][A-Z,:-]*)?" scripts install.sh live | sed 's/^lsblk *//' | sort -u)
  check "lsblk: this system's lsblk accepts every option set the scripts use ${bad:+(refused: $bad)}" '[[ -z $bad ]]'
else
  echo "SKIP lsblk option check: no lsblk here"
fi

if (( fails == 0 )); then echo "All passed"; else echo "$fails failed"; exit 1; fi
