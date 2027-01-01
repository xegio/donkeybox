#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2317  # variables read by the code under test; stubs are called indirectly
# donkeybox --check (scripts/lib/check.sh) on a made-up machine: each item PASS / WARN / FAIL, exit 1 on any FAIL.
#   bash tests/test-check.sh
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
fails=0
# pipefail off inside a check: "... | grep -q" ends the pipe early, and the writer's SIGPIPE must not count as a
# failure (it did, now and then, on a busy machine)
check() { set +o pipefail; if eval "$2"; then echo "PASS $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; set -o pipefail; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export LOG_FILE=$T/log NO_COLOR=1
# shellcheck source=scripts/lib/ui.sh
source scripts/lib/ui.sh
fn() { sed -n "/^$1() {/,/^}/p" scripts/donkeybox.sh; }
eval "$(fn secure_boot_on)"
echo "flags : fpu svm" >"$T/cpuinfo"; mkdir -p "$T/efi" "$T/repo/roms" "$T/private"; : >"$T/kvm"; : >"$T/tpm"; echo 0.5 >"$T/repo/VERSION"; : >"$T/repo/roms/dkong.zip"
printf 'KEY1' >"$T/msdm"; printf 'KEY1' >"$T/private/msdm.bin"
good() { # a ready laptop
  CHECK_CPUINFO=$T/cpuinfo CHECK_EFI=$T/efi CHECK_KVM=$T/kvm CHECK_TPM=$T/tpm MSDM_FW=$T/msdm PRIVATE=$T/private REPO=$T/repo VERSION=test
  RAM_GIB=64 THREADS=16 MIN_DISK_GIB=400 TARGET_SERIAL=S123 VM_PIN=yes BIGSAD=no SB=off DISK=/dev/nvme0n1 OTHER=""
}
boot_dev() { echo sda; }; disk_guess() { echo "$DISK"; }; dbx_disks() { printf '%s\n' "$DISK" $OTHER; }
disk_desc() { echo "$1 (4T, Crucial P310)"; }
secure_boot_on() { [[ $SB == on ]]; }
lsblk() { case "$*" in *SERIAL*) echo S123 ;; *SIZE*) echo $((4000 * 1024 ** 3)) ;; esac; }
blkid() { [[ $* == "-L DBXPAYLOAD" ]] && echo /dev/sdb3; }
run() { ( source scripts/lib/check.sh; eval "$1"; dbx_check ) 2>&1; }

good; out=$(run :); rc=$?
check "a ready laptop: all PASS, exit 0" '(( rc == 0 )) && [[ $out == *"0 warnings, 0 failed"* && $out != *WARN* ]]'
check "  the boot PIN is named with the TPM" '[[ $out == *"TPM + your boot PIN"* ]]'
check "  the stick's key table MATCHES" '[[ $out == *"stick'"'"'s copy MATCHES"* ]]'
good; out=$(run 'SB=on'); rc=$?
check "Secure Boot on: FAIL, exit 1" '(( rc == 1 )) && grep -q "FAIL  Secure Boot" <<<"$out"'
good; out=$(run 'CHECK_KVM=$T/none'); rc=$?
check "virtualization off in the BIOS: FAIL" '(( rc == 1 )) && grep -q "FAIL  Virtualization .*off in the BIOS" <<<"$out"'
good; out=$(run 'CHECK_EFI=$T/none'); rc=$?
check "legacy BIOS boot: FAIL" '(( rc == 1 )) && grep -q "FAIL  UEFI boot" <<<"$out"'
good; out=$(run 'CHECK_TPM=$T/none'); rc=$?
check "no TPM: WARN only (recovery passphrase at each VM boot)" '(( rc == 0 )) && grep -q "WARN  TPM 2.0" <<<"$out"'
good; printf 'KEY2' >"$T/private/msdm.bin"; out=$(run :); rc=$?
check "the stick's key table is another machine's: FAIL" '(( rc == 1 )) && grep -q "FAIL  Windows key" <<<"$out"'
printf 'KEY1' >"$T/private/msdm.bin"
good; out=$(run 'TARGET_SERIAL=""'); rc=$?
check "no TARGET_SERIAL: WARN, with the serial to set" '(( rc == 0 )) && grep -q "WARN  Disk pin .*TARGET_SERIAL=S123" <<<"$out"'
good; out=$(run 'TARGET_SERIAL=OTHER'); rc=$?
check "TARGET_SERIAL names another disk: FAIL" '(( rc == 1 )) && grep -q "FAIL  Disk pin" <<<"$out"'
good; out=$(run 'MIN_DISK_GIB=8000'); rc=$?
check "disk too small: FAIL" '(( rc == 1 )) && grep -q "FAIL  Install disk" <<<"$out"'
good; out=$(run 'DISK=""'); rc=$?
check "no internal disk: FAIL" '(( rc == 1 )) && grep -q "FAIL  Install disk .*no fixed internal disk" <<<"$out"'
good; out=$(run 'OTHER=/dev/sdc'); rc=$?
check "an old DonkeyBox disk plugged in: WARN, named" '(( rc == 0 )) && grep -q "WARN  Other DonkeyBox disks.*/dev/sdc" <<<"$out"'
good; out=$(run 'RAM_GIB=16'); rc=$?
check "16 GiB RAM: WARN" '(( rc == 0 )) && grep -q "WARN  RAM" <<<"$out"'
good; rm "$T/repo/roms/dkong.zip"; out=$(run :); rc=$?
check "no Donkey Kong ROM: FAIL" '(( rc == 1 )) && grep -q "FAIL  Game ROM" <<<"$out"'
good; out=$(run 'BIGSAD=yes'); rc=$?
check "  ...but bigsad needs none" '(( rc == 0 ))'
: >"$T/repo/roms/dkong.zip"
good; out=$(run 'blkid() { return 1; }'); rc=$?
check "no payload partition: WARN (online install)" '(( rc == 0 )) && grep -q "WARN  Stick payload" <<<"$out"'
( source scripts/lib/check.sh
  b=$(date -d 2026-12-20 +%s)
  chk_clock "$(date -d 2026-12-25 +%s)" "$b" >"$T/c1"; chk_clock "$(date -d 2026-01-01 +%s)" "$b" >"$T/c2"
  chk_clock "$(date -d 2029-06-01 +%s)" "$b" >"$T/c3" )
check "clock: sane PASS, before the stick was built FAIL, years later WARN" \
  'grep -q PASS "$T/c1" && grep -q FAIL "$T/c2" && grep -q WARN "$T/c3"'
check "--check runs before the window, the lock and the log, and changes nothing" \
  'awk "/CHECK:-no} == yes/{a=NR} /^launch_window/{b=NR} /flock -n 8/{c=NR} /^touch \"\\\$LOG_FILE\"/{d=NR} END{exit !(a && a < b && a < c && a < d)}" scripts/donkeybox.sh'
check "check.sh mounts, writes and downloads nothing" \
  '! grep -vE "^ *#" scripts/lib/check.sh | sed "s|[0-9]*>/dev/null||g; s|>&2||g; s|(([^)]*))||g" | grep -nE "\b(mount|curl|wget|dd|mkfs|cryptsetup|rm|tee|touch)\b|[^-]>"'
check "--check is in the help" 'grep -q -- "-c, --check" scripts/donkeybox.sh'

echo; if ((fails)); then echo "$fails FAILED"; exit 1; else echo "All passed"; fi
