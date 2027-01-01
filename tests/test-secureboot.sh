#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2317  # stubs are called indirectly
# donkeybox-secureboot without a laptop: a fake EFI partition in a temp folder, real openssl + sbsign + sbverify
# (package sbsigntool; the test is skipped without it), stubbed mokutil and TPM. No root, no disk.
#   bash tests/test-secureboot.sh
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
command -v sbsign >/dev/null && command -v sbverify >/dev/null || { echo "SKIP (no sbsigntool installed)"; exit 0; }
fails=0
# pipefail off inside a check: "... | grep -q" ends the pipe early, and the writer's SIGPIPE must not count as a
# failure (it did, now and then, on a busy machine)
check() { set +o pipefail; if eval "$2"; then echo "PASS $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; set -o pipefail; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
SB=$PWD/scripts/boot/donkeybox-secureboot
# An unsigned EFI program to stand in for rEFInd and shim: the stand-in guests' trick, any PE file works for sbsign.
EFI=$(find /usr/share/refind /usr/lib/shim /usr/lib/grub -name '*.efi*' 2>/dev/null | head -1)
[[ -n $EFI ]] || { echo "SKIP (no EFI program on this machine to sign)"; exit 0; }
mkdir -p "$T/esp/EFI/ubuntu" "$T/esp/EFI/refind/drivers_x64" "$T/src" "$T/bin" "$T/pcr"
cp "$EFI" "$T/esp/EFI/ubuntu/shimx64.efi"; cp "$EFI" "$T/esp/EFI/ubuntu/mmx64.efi"
sbattach --remove "$T/esp/EFI/ubuntu/shimx64.efi" 2>/dev/null; true
cp "$T/esp/EFI/ubuntu/shimx64.efi" "$T/src/refind_x64.efi"; sbattach --remove "$T/src/refind_x64.efi" 2>/dev/null
cp "$T/src/refind_x64.efi" "$T/esp/EFI/refind/refind_x64.efi"; cp "$T/src/refind_x64.efi" "$T/esp/EFI/refind/drivers_x64/ext4_x64.efi"
echo "timeout 5" >"$T/esp/EFI/refind/refind.conf"
# mokutil stub: STUB_MOK = enrolled | pending | no; --import records its arguments
cat >"$T/bin/mokutil" <<'M'
#!/bin/bash
case $1 in
  --test-key) case ${STUB_MOK:-no} in enrolled) echo "$2 is already enrolled" ;; pending) echo "$2 is already in the enrollment request" ;; *) echo "$2 is not enrolled" ;; esac ;;
  --generate-hash=*) echo "\$6\$hash-of-${1#--generate-hash=}" ;;
  --import) echo "import $*" >>"$STUB_LOG" ;;
esac
M
chmod 755 "$T/bin/mokutil"
export PATH="$T/bin:$PATH" STUB_LOG=$T/mok.log DBX_ESP=$T/esp DBX_KEYS=$T/keys DBX_SB_STATE=$T/state DBX_SB_LOG=$T/sb.log \
  DBX_REFIND_SRC=$T/src DBX_SB_VAR=$T/sbvar DBX_PCR_DIR=$T/pcr
sb() { bash "$SB" "$@"; }
sb_in() { sed -n "/^$1() {/,/^}/p" "$SB"; }
verified() { sbverify --cert "$T/keys/secureboot/mok.crt" "$1" >/dev/null 2>&1; }

# ---- sign ----
sb sign --no-nvram >"$T/out" 2>&1; rc=$?
check "sign: works (exit 0)" '(( rc == 0 ))'
check "sign: a private key of its own, only root can read it" '[[ -f $T/keys/secureboot/mok.key && $(stat -c %a "$T/keys/secureboot/mok.key") == 600 && $(stat -c %a "$T/keys/secureboot") == 700 ]]'
check "sign: the certificate is for code signing and not a CA (like Ubuntu's own MOK)" \
  'openssl x509 -in "$T/keys/secureboot/mok.crt" -noout -text | grep -q "Code Signing" && openssl x509 -in "$T/keys/secureboot/mok.crt" -noout -text | grep -q "CA:FALSE"'
check "sign: the key is NOT marked kernel-modules-only (shim refuses rEFInd signed with such a key)" \
  '! openssl x509 -in "$T/keys/secureboot/mok.crt" -noout -text | grep -q "1.3.6.1.4.1.2312.16.1.2"'
check "sign: Ubuntu's shim + MokManager copied in front of rEFInd" 'cmp -s "$T/esp/EFI/ubuntu/shimx64.efi" "$T/esp/EFI/refind/shimx64.efi" && [[ -f $T/esp/EFI/refind/mmx64.efi ]]'
check "sign: rEFInd as shim's grubx64.efi, signed with our key" 'verified "$T/esp/EFI/refind/grubx64.efi"'
check "sign: rEFInd's own file signed too" 'verified "$T/esp/EFI/refind/refind_x64.efi"'
check "sign: its drivers signed" 'verified "$T/esp/EFI/refind/drivers_x64/ext4_x64.efi"'
# Shim refuses a program without an SBAT section when Secure Boot is on (the cloud rig's "Security Violation").
# (A stand-in that already has one, like GRUB where rEFInd isn't installed, keeps its own: add_sbat leaves it as is.)
SRC_SBAT=no; objdump -h "$EFI" 2>/dev/null | awk '$2 == ".sbat" {f = 1} END {exit !f}' && SRC_SBAT=yes
sbat_ok() { objdump -h "$1" | awk '$2 == ".sbat" {f = 1} END {exit !f}' && { [[ $SRC_SBAT == yes ]] || objcopy -O binary --only-section=.sbat "$1" /dev/stdout | grep -q '^refind.donkeybox,1,'; }; }
check "sign: rEFInd gets an SBAT section (shim 15.3+ needs it)" 'sbat_ok "$T/esp/EFI/refind/grubx64.efi" && sbat_ok "$T/esp/EFI/refind/refind_x64.efi"'
check "sign: drivers get one too" 'sbat_ok "$T/esp/EFI/refind/drivers_x64/ext4_x64.efi"'
check "SBAT section sits after the others, page aligned" '[[ $(objdump -h "$T/esp/EFI/refind/grubx64.efi" | awk '"'"'$2 == ".sbat" {print $4}'"'"' | sed "s/^0*//; s/.*\(...\)$/\1/") == 000 ]]'
check "sign: shim itself left as Microsoft signed it (not re-signed)" '! verified "$T/esp/EFI/refind/shimx64.efi"'
check "sign: the key never lands on the EFI partition" '! grep -rlq "PRIVATE KEY" "$T/esp"'
m1=$(stat -c %Y "$T/esp/EFI/refind/grubx64.efi"); sleep 1
sb sign --no-nvram >/dev/null 2>&1
check "sign again: nothing to do, nothing rewritten" '[[ $(stat -c %Y "$T/esp/EFI/refind/grubx64.efi") == "$m1" ]]'
printf 'x' >>"$T/src/refind_x64.efi"   # apt brought a new rEFInd
sb sign --no-nvram >/dev/null 2>&1
check "a new rEFInd from apt: signed again (the apt hook's case)" '[[ $(stat -c %Y "$T/esp/EFI/refind/grubx64.efi") != "$m1" ]] && verified "$T/esp/EFI/refind/grubx64.efi"'
k1=$(sha256sum <"$T/keys/secureboot/mok.key")
sb sign --no-nvram >/dev/null 2>&1
check "the key is made once and kept" '[[ $(sha256sum <"$T/keys/secureboot/mok.key") == "$k1" ]]'
# A key from before the fix (modules-only mark): replaced, rEFInd signed again, the blue screen queued again.
K=$T/keys/secureboot; cp -a "$K" "$T/keys.good"
openssl req -new -x509 -newkey rsa:2048 -nodes -sha256 -days 30 -subj "/CN=old/" -addext "extendedKeyUsage=codeSigning,1.3.6.1.4.1.2312.16.1.2" \
  -keyout "$K/mok.key" -out "$K/mok.crt" 2>/dev/null && openssl x509 -in "$K/mok.crt" -outform DER -out "$K/mok.der"
sb sign --no-nvram >"$T/out" 2>&1; rc=$?
check "old modules-only key: a new key replaces it, kept aside, rEFInd signed again" \
  '(( rc == 0 )) && [[ -f $K/old-modules-only-mok.crt ]] && ! openssl x509 -in "$K/mok.crt" -noout -text | grep -q 2312.16.1.2 && verified "$T/esp/EFI/refind/grubx64.efi"'
check "old modules-only key: the blue key screen is asked for again, with a note" \
  '[[ -f $T/state/mok-wanted && ! -f $T/state/mok-tries ]] && grep -q "new Secure Boot key" "$T/state/news.txt"'
rm -rf "$K" "$T/state/mok-wanted" "$T/state/news.txt"; mv "$T/keys.good" "$K"; sb sign --no-nvram >/dev/null 2>&1
mv "$T/esp/EFI/ubuntu/shimx64.efi" "$T/shim.away"; cp "$T/esp/EFI/refind/grubx64.efi" "$T/before"
sb sign --no-nvram >/dev/null 2>&1; rc=$?
check "no Ubuntu shim: says so, fails, and changes nothing (Secure Boot off still boots)" '(( rc != 0 )) && cmp -s "$T/before" "$T/esp/EFI/refind/grubx64.efi"'
mv "$T/shim.away" "$T/esp/EFI/ubuntu/shimx64.efi"
grep -q "Signed .* rEFInd file" "$T/sb.log"; check "sign: logged" '(( $? == 0 ))'

# ---- enroll ----
: >"$T/mok.log"; STUB_MOK=no sb enroll >/dev/null 2>&1
check "enroll: key queued with mokutil, with a password hash (no typing)" 'grep -q "import .*mok.der --hash-file" "$T/mok.log"'
check "enroll: the desktop note tells the blue-screen steps and the password" 'grep -q "Enroll MOK > Continue > Yes > type the password donkeybox" "$T/state/news.txt"'
: >"$T/mok.log"; STUB_MOK=pending sb enroll >/dev/null 2>&1
check "enroll: already queued -> not queued twice" '[[ ! -s $T/mok.log ]]'
: >"$T/mok.log"; STUB_MOK=enrolled sb enroll >/dev/null 2>&1
check "enroll: already enrolled -> nothing to do" '[[ ! -s $T/mok.log && ! -f $T/state/mok-wanted ]]'

# ---- status ----
printf '\0\0\0\0\1' >"$T/sbvar"
out=$(STUB_MOK=enrolled sb status)
check "status: Secure Boot on, rEFInd signed, key enrolled" 'grep -qx "secureboot on" <<<"$out" && grep -qx "refind signed" <<<"$out" && grep -qx "key enrolled" <<<"$out"'
printf '\0\0\0\0\0' >"$T/sbvar"
check "status: Secure Boot off" 'grep -qx "secureboot off" <<<"$(STUB_MOK=no sb status)"'

# ---- TPM seal check: worked out from the PCRs, no unseal, no PIN ----
eval "$(sb_in pcr_hex)"; eval "$(sb_in seal_matches)"; PCRDIR=$T/pcr
# A real token from the practice rig (systemd-cryptenroll --tpm2-pcrs=7 --tpm2-with-pin=yes, systemd 255) and its PCR 7.
TOKEN_PIN='{"type":"systemd-tpm2","keyslots":["2"],"tpm2-blob":"x","tpm2-pcrs":[7],"tpm2-pcr-bank":"sha256","tpm2-primary-alg":"ecc","tpm2-policy-hash":"6f57f7c3ae8f76380badc244d62f1f060b215a49404e5f94d894b7166442191b","tpm2-pin":true,"tpm2_pcrlock":false}'
PCR7_RIG=6DC5104732F08ECDD510C6F7F77F327D2A1D026360D53CC74E532120D0188956
echo "$PCR7_RIG" >"$T/pcr/7"
seal_matches "$TOKEN_PIN"; rc=$?
check "seal check: a real token (with PIN) matches its own PCR 7" '(( rc == 0 ))'
echo "0000000000000000000000000000000000000000000000000000000000000000" >"$T/pcr/7"
seal_matches "$TOKEN_PIN"; rc=$?
check "seal check: PCR 7 changed (Secure Boot turned on) -> re-seal" '(( rc == 1 ))'
seal_matches '{"type":"systemd-tpm2","tpm2-pcrs":[7],"tpm2-pcr-bank":"sha256","tpm2_pubkey_pcrs":[11],"tpm2-policy-hash":"aa"}'; rc=$?
check "seal check: a signed-policy token can't be judged here -> left alone" '(( rc == 2 ))'
rm -f "$T/pcr/7"; seal_matches "$TOKEN_PIN"; rc=$?
check "seal check: no PCR to read -> left alone" '(( rc == 2 ))'

# ---- re-seal: the kept boot PIN (SB_RESEAL_PIN=keep, the default) means no prompt ----
reseal_run() { # reseal_run MODE ASKED_PIN: cmd_reseal with one volume that needs it; prints the PIN systemd-cryptenroll got
  ( say() { :; }; news() { :; }; eval "$(sb_in sb_on)"; eval "$(sb_in keep_pin)"; eval "$(sb_in cmd_reseal)"
    KEYS=$T/keys STATE=$T/state LOG=$T/sb.log SBVAR=$T/sbvar quiet=yes RESEAL_PIN=$1 DBX_PCR_DIR=$T/pcr
    touch "$T/keys/win.key"; n=0
    vol_dev() { [[ $1 == win ]] && echo /dev/fake-win; }
    tpm_token() { echo '{"tpm2-pin":true}'; }
    seal_matches() { ((n++ == 0)) && return 1; return 0; }   # changed at first, matches after the re-seal
    test_pin() { :; }
    ask_pin() { echo asked >>"$T/asked"; [[ -n $ASKED ]] && printf '%s' "$ASKED"; }
    systemd-cryptenroll() { printf '%s' "$NEWPIN" >"$T/newpin"; }
    shred() { rm -f "${@: -1}"; }
    ASKED=$2; rm -f "$T/newpin" "$T/asked"; cmd_reseal >/dev/null 2>&1
    cat "$T/newpin" 2>/dev/null )
}
rm -f "$T/keys/boot-pin"
got=$(reseal_run keep 4321)
check "re-seal, nothing kept yet: asks once, seals that PIN, keeps it root-only" \
  '[[ $got == 4321 && -f $T/asked && $(cat "$T/keys/boot-pin") == 4321 && $(stat -c %a "$T/keys/boot-pin") == 600 ]]'
got=$(reseal_run keep "")
check "re-seal with the PIN kept: no prompt at all, the kept PIN is sealed" '[[ $got == 4321 && ! -f $T/asked ]]'
got=$(reseal_run ask 9999)
check "SB_RESEAL_PIN=ask: the kept PIN is removed and it asks again" '[[ $got == 9999 && -f $T/asked && ! -e $T/keys/boot-pin ]]'
check "install keeps the PIN next to the VM key files unless SB_RESEAL_PIN=ask" \
  'grep -q "SB_RESEAL_PIN:-keep} == keep" scripts/donkeybox.sh && grep -q ">\"\$KEYS/boot-pin\"" scripts/donkeybox.sh'

# ---- re-seal only from a start that came through the picker (Gamma, Dec 31) ----
via_run() { # via_run BOOTCURRENT [at_boot]: cmd_reseal with one volume to re-seal; prints what happened
  ( for f in sb_on keep_pin cmd_reseal came_via_picker picker_entry restart_via_picker pcr7_vars vars_changed restart_after_vars; do eval "$(sb_in $f)"; done
    SNAP=$T/run/none
    say() { echo "$*"; }; news() { mkdir -p "$STATE"; echo "$*" >>"$STATE/news.txt"; echo "NOTE: $*"; }
    KEYS=$T/keys STATE=$T/state LOG=$T/sb.log SBVAR=$T/sbvar RF=$T/esp/EFI/refind quiet=yes RESEAL_PIN=keep DBX_PCR_DIR=$T/pcr
    at_boot=${2:-no}; n=0; export CUR=$1
    vol_dev() { [[ $1 == win ]] && echo /dev/fake-win; }
    tpm_token() { echo '{"tpm2-pin":true}'; }
    seal_matches() { ((n++ == 0)) && return 1; return 0; }
    test_pin() { echo 1234; }
    done_right() { return 0; }; mok_state() { echo enrolled; }
    efibootmgr() { if [[ $1 == -v ]]; then printf 'BootCurrent: %s\nBoot0007* Ubuntu\tHD(15)/File(\\EFI\\ubuntu\\shimx64.efi)\nBoot0009* DonkeyBox\tHD(15)/File(\\EFI\\refind\\shimx64.efi)\n' "$CUR"; else echo "efibootmgr $*" >>"$T/actions"; fi; }
    systemd-cryptenroll() { echo sealed >>"$T/actions"; }
    fake_reboot() { echo reboot >>"$T/actions"; }; DBX_REBOOT=fake_reboot
    cmd_reseal >>"$T/actions" 2>&1; true ) ; cat "$T/actions" 2>/dev/null; rm -f "$T/actions"
}
rm -f "$T/state/picker-restart"
out=$(via_run 0009 yes)
check "start through the picker: re-sealed as before" '[[ $out == *sealed* && $out != *reboot* ]]'
out=$(via_run 0007 yes)
check "start that skipped the picker: NOT sealed to it; BootNext = the picker entry, one restart" \
  '[[ $out != *sealed* && $out == *"efibootmgr -q -n 0009"* && $out == *reboot* && -f $T/state/picker-restart ]]'
out=$(via_run 0007 yes)
check "skipped the picker twice in a row: no second restart (no loop), only a note" \
  '[[ $out != *sealed* && $out != *reboot* ]] && grep -q "twice in a row" "$T/state/news.txt"'
out=$(via_run 0009 yes)
check "back through the picker: sealed, the one-restart guard is cleared" '[[ $out == *sealed* && ! -f $T/state/picker-restart ]]'
out=$(via_run 0007 no)
check "sudo donkeybox-secureboot reseal by hand never restarts the laptop" '[[ $out != *reboot* && $out != *sealed* ]]'
rm -f "$T/state/picker-restart"

# ---- Ubuntu updates dbx during a start (Gamma, Jan 1: the real first-start cause) ----
mkdir -p "$T/efivars"
ev() { printf '%s' "$2" >"$T/efivars/$1"; }
ev SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c on; ev dbx-d719b2cb-3d3a-4596-a3bc-dad00e67656f "old dbx, 76 bytes"
ev db-d719b2cb-3d3a-4596-a3bc-dad00e67656f db; ev MokListRT-605dab50-e046-4300-abb6-3dd810dd8b23 mok
rb() { grep -qx reboot <<<"$out"; }   # the stand-in reboot's own line ("secureboot" has "reboot" in it)
vars_run() { # vars_run [at_boot]: cmd_reseal at 0009 (through the picker), one volume whose seal matches now
  ( for f in sb_on keep_pin cmd_reseal came_via_picker picker_entry restart_via_picker pcr7_vars cmd_snapshot vars_changed restart_after_vars; do eval "$(sb_in $f)"; done
    say() { echo "$*"; }; news() { mkdir -p "$STATE"; echo "$*" >>"$STATE/news.txt"; echo "NOTE: $*"; }
    KEYS=$T/keys STATE=$T/state LOG=$T/sb.log SBVAR=$T/sbvar RF=$T/esp/EFI/refind quiet=yes RESEAL_PIN=keep DBX_PCR_DIR=$T/pcr
    EFIVARS=$T/efivars SNAP=$T/run/pcr7-vars at_boot=${1:-no}; export CUR=0009
    vol_dev() { [[ $1 == win ]] && echo /dev/fake-win; }
    tpm_token() { echo '{"tpm2-pin":true}'; }
    seal_matches() { [[ -f $T/mismatch ]] && return 1; return 0; }
    test_pin() { echo 1234; }
    done_right() { return 0; }; mok_state() { echo enrolled; }
    efibootmgr() { if [[ $1 == -v ]]; then printf 'BootCurrent: %s\nBoot0009* DonkeyBox\tHD(15)/File(\\EFI\\refind\\shimx64.efi)\n' "$CUR"; else echo "efibootmgr $*" >>"$T/actions"; fi; }
    systemd-cryptenroll() { echo sealed >>"$T/actions"; }
    fake_reboot() { echo reboot >>"$T/actions"; }; DBX_REBOOT=fake_reboot
    [[ ${SNAPSHOT:-} == yes ]] && cmd_snapshot
    cmd_reseal >>"$T/actions" 2>&1; true ) ; cat "$T/actions" 2>/dev/null; rm -f "$T/actions"
}
rm -f "$T/state/vars-restart" "$T/state/picker-restart"; : >"$T/mismatch"
SNAPSHOT=yes vars_run yes >/dev/null   # start 1 as it began: the snapshot is taken before sbkeysync runs
rm -f "$T/actions"; : >"$T/mismatch"
out=$(SNAPSHOT=yes vars_run yes)
check "snapshot taken early, nothing changed: the seal is made as before" '[[ $out == *sealed* ]] && ! rb'
ev dbx-d719b2cb-3d3a-4596-a3bc-dad00e67656f "new dbx, 17,864 bytes"    # secureboot-db.service applied dbxupdate_x64.bin
out=$(vars_run yes)
check "dbx changed during this start: NOT sealed, one restart through the picker" \
  '[[ $out != *sealed* && $out == *"efibootmgr -q -n 0009"* && $out == *"dbx"* && -f $T/state/vars-restart ]] && rb'
rm -f "$T/mismatch" "$T/state/vars-restart"
out=$(vars_run yes)
check "  even when the seal still matches this start (it would fail at the next one)" 'rb && [[ -f $T/state/vars-restart ]]'
out=$(SNAPSHOT=yes vars_run yes <<<"")
: >"$T/mismatch"; out=$(SNAPSHOT=yes vars_run yes)
check "the start after it (new dbx measured): sealed, the one-restart guard cleared" '[[ $out == *sealed* && ! -f $T/state/vars-restart ]] && ! rb'
SNAPSHOT=yes vars_run yes >/dev/null; ev dbx-d719b2cb-3d3a-4596-a3bc-dad00e67656f "dbx again"; out=$(vars_run no)
check "by hand (sudo donkeybox-secureboot reseal): says to restart, never restarts, never seals" '[[ $out != *sealed* && $out == *"Restart, then"* ]] && ! rb'
: >"$T/state/vars-restart"; out=$(vars_run yes)
check "changed again right after such a restart: no second restart (no loop), a note" '! rb && grep -q "changed again" "$T/state/news.txt"'
rm -f "$T/state/vars-restart" "$T/mismatch"
check "services: the snapshot runs before Ubuntu's dbx update; the re-seal after it" \
  'grep -q "^Before=secureboot-db.service donkeybox-secureboot.service" scripts/systemd/donkeybox-pcr7-snapshot.service && grep -q "^After=.*secureboot-db.service donkeybox-pcr7-snapshot.service" scripts/systemd/donkeybox-secureboot.service && grep -q "donkeybox-pcr7-snapshot.service" scripts/donkeybox.sh'
check "the offline stick carries the signing tools (binutils for objcopy)" 'grep -q "sbsigntool mokutil binutils\").split()" tools/payload.py'
check "tools that won't install leave Secure Boot off, the install goes on" \
  'sed -n "/^p_secureboot() {/,/^}/p" scripts/donkeybox.sh | grep -A2 "run_apt \"Secure Boot tools\"" | grep -q "return 0"'

# ---- the pieces DonkeyBox wires up ----
check "service: runs before the login screen (the PIN prompt shows on the start screen)" \
  'grep -q "^Before=display-manager.service" scripts/systemd/donkeybox-secureboot.service && grep -q "donkeybox-secureboot boot" scripts/systemd/donkeybox-secureboot.service'
check "apt hook: donkeybox-bootcopy re-signs rEFInd and refreshes its shim copy" \
  'grep -q "donkeybox-secureboot sign --quiet --no-nvram" scripts/boot/donkeybox-bootcopy && grep -q "esp/refind/\$f" scripts/boot/donkeybox-bootcopy'
check "bootcopy never copies GRUB over rEFInd (rEFInd's grubx64.efi IS rEFInd)" \
  '! sed -n "/rEFInd.s folder/,/^fi/p" scripts/boot/donkeybox-bootcopy | grep -v "^ *#" | grep -q grubx64'
check "re-seal: only the TPM slot is replaced, by the key file (recovery passphrase kept)" \
  'grep -q -- "--wipe-slot=tpm2 --unlock-key-file" "$SB" && ! grep -q -- "--wipe-slot=all\|--wipe-slot=password\|luksKillSlot" "$SB"'
check "re-seal: the PIN is typed twice before it is sealed" 'grep -q "The same boot PIN again" "$SB"'
check "donkeybox.sh: Secure Boot phase after the boot picker, on new and finished installs" \
  '(( $(grep -c "phase secureboot \"Secure Boot signing\" p_secureboot" scripts/donkeybox.sh) == 2 ))'
check "donkeybox.sh: practice runs skip the blue screen unless SB_MOK=yes" 'grep -q "if tm; then mok=no; else mok=yes; fi" scripts/donkeybox.sh'
check "picker: touch mode (which hides the highlight on the picked icon) only with BOOT_TOUCH=yes" \
  'grep -qx "\$(\[\[ \${BOOT_TOUCH:-no} == yes \]\] && echo enable_touch || true)" scripts/donkeybox.sh && ! grep -qx "enable_touch" scripts/donkeybox.sh'
check "Secure Boot step installs binutils (objcopy adds the SBAT section; Gamma found it missing)" 'grep -q "install -y sbsigntool mokutil binutils" scripts/donkeybox.sh'
check "stand-in guests report RESULT windows/macos PASS like the real ones" \
  'grep -q "e2e_result windows PASS \"stand-in ran" scripts/donkeybox.sh && grep -q "e2e_result macos PASS \"stand-in ran" scripts/donkeybox.sh'
check "launcher: after a Secure Boot change it says Ubuntu re-seals" 'grep -q "Start Ubuntu once: it re-seals" scripts/launcher/donkeybox-launch'
((fails == 0)) && echo "all passed" || { echo "$fails failed"; exit 1; }
