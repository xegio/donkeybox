#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2317  # variables read by the functions under test; stubs are called indirectly
# Round three of the Dec 22 review: what was still open and needed no decision from the owner. One check each, no disk,
# stick or root: D4 (a half-made VM volume), L1 (the built Windows ISO with its password), M6 (pinned downloads).
#   bash tests/test-review-fixes-3.sh
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
fails=0
# pipefail off inside a check: "... | grep -q" ends the pipe early, and the writer's SIGPIPE must not count as a
# failure (it did, now and then, on a busy machine)
check() { set +o pipefail; if eval "$2"; then echo "PASS $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; set -o pipefail; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
info() { :; }; ok() { :; }; warn() { :; }
die() { echo "DIE: $*" >>"$T/log"; exit 1; }   # as in DonkeyBox: the run stops (tests call it in a subshell)
LOG_FILE=$T/donkeybox.log
fn() { sed -n "/^$1() {/,/^}/p" "${2:-scripts/donkeybox.sh}"; }

# ---- D4: a stop while the VM volume was being made is picked up, a real volume is never remade ----
eval "$(fn vol_half)"
KEYS=$T/keys; mkdir -p "$KEYS"; : >"$KEYS/win.key"
# Stubs: STUB_KEY_OK (key file opens it), STUB_SLOTS (key slots), STUB_PV (LVM inside), STUB_VG_OK, STUB_FS (state's type)
cryptsetup() {
  case $1 in
    open) [[ $2 == --test-passphrase ]] && { [[ $STUB_KEY_OK == yes ]]; return; }; echo open >>"$T/calls" ;;
    luksDump) printf 'Keyslots:\n'; for ((i = 0; i < STUB_SLOTS; i++)); do printf '  %d: luks2\n' "$i"; done ;;
    close) echo close >>"$T/calls" ;;
  esac
}
pvs() { [[ $STUB_PV == yes ]]; }
vgchange() { [[ $* == *-an* ]] && { echo deactivate >>"$T/calls"; return 0; }; [[ ${STUB_VG_OK:-yes} == yes ]]; }
blkid() { echo "${STUB_FS:-}"; }
half() { : >"$T/log"; : >"$T/calls"; ( vol_half win /dev/null ); }
STUB_KEY_OK=no STUB_SLOTS=1; half; rc=$?
check "D4 stopped before the key file was added (recovery slot only): made again" '(( rc == 0 ))'
STUB_KEY_OK=no STUB_SLOTS=2; half; rc=$?
check "D4 key file fails on a finished volume: the run stops, nothing is wiped" '(( rc != 0 )) && grep -q "Nothing was changed" "$T/log"'
STUB_KEY_OK=yes STUB_PV=no; half; rc=$?
check "D4 key added but no LVM inside yet: made again (closed first)" '(( rc == 0 )) && grep -q close "$T/calls"'
STUB_KEY_OK=yes STUB_PV=yes STUB_FS=""; half; rc=$?
check "D4 LVM there but no ext4 state part yet: made again (deactivated, closed)" \
  '(( rc == 0 )) && grep -q deactivate "$T/calls" && grep -q close "$T/calls"'
STUB_KEY_OK=yes STUB_PV=yes STUB_FS=ext4; half; rc=$?
check "D4 a finished volume is reused, left open" '(( rc == 1 )) && ! grep -q close "$T/calls"'
STUB_KEY_OK=yes STUB_PV=yes STUB_VG_OK=no; half; rc=$?
check "D4 an LVM group that won't start stops the run instead of a wipe" '(( rc != 0 )) && grep -q "won.t start" "$T/log"'
check "D4 make_volume asks vol_half before reusing a volume" 'fn make_volume | grep -q "if vol_half \"\$vm\" \"\$part\"; then"'
check "D4 a volume made again replaces its crypttab line (new UUID)" \
  'fn make_volume | grep -q "sed -i \"/^donkeybox-\$vm /d\" /etc/crypttab" && ! fn make_volume | grep -q "grep -q \"donkeybox-\$vm\" /etc/crypttab"'
unset -f cryptsetup pvs vgchange blkid

# ---- L1: the built Windows ISO (answer file with the password) goes as soon as Windows is in ----
check "L1 the unattended ISO is deleted and trimmed right after a good Windows install" \
  'fn p_win_install | awk "/rm -f \"\\\$mk\"/{a=NR} /rm -f \"\\\$STAGING\/downloads\/Win11_donkeybox_autounattend.iso\"; fstrim/{b=NR} END{exit !(a && b > a)}"'

# ---- M6: downloads that ran unpinned are pinned to one release, with a SHA256 checked ----
v1=$(sed -n 's/^VIRTIO_SHA256 = "\([0-9a-f]\{64\}\)"$/\1/p' tools/payload.py)
v2=$(sed -n 's/^VIRTIO_SHA256=\([0-9a-f]\{64\}\) .*/\1/p' scripts/donkeybox.sh)
u1=$(python3 -I -c 'import ast,sys; t=ast.parse(open("tools/payload.py").read()); print(next(ast.literal_eval(n.value) for n in t.body if isinstance(n, ast.Assign) and getattr(n.targets[0], "id", "") == "VIRTIO_URL"))')
u2=$(sed -n 's/^VIRTIO_URL=//p' scripts/donkeybox.sh)
check "M6 virtio-win: one release, the same URL and SHA256 in the payload and the online path" \
  '[[ -n $v1 && $v1 == "$v2" && $u1 == "$u2" && $u1 == */archive-virtio/* ]]'
check "M6 virtio-win: the online path checks the hash and deletes a bad file" \
  'fn p_downloads | grep -q "sha256_is \"\$STAGING/downloads/virtio-win.iso\" \"\$VIRTIO_SHA256\" ||"'
eval "$(sed -n '/^sha256_is()/p' scripts/lib/ui.sh)"
printf 'abc' >"$T/f"
check "M6 sha256_is: a match and a mismatch" \
  'sha256_is "$T/f" ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad && ! sha256_is "$T/f" 00'
# The .ps1 files are checked out with CRLF (.gitattributes): compare LF copies, or the line-end anchors never match.
for f in windows/donkeybox.ps1 scripts/vm-extras/install-donkey-kong.ps1 dist/donkeybox.ps1; do
  mkdir -p "$T/lf/$(dirname "$f")"; tr -d '\r' <"$f" >"$T/lf/$f"
done
m1=$(sed -n "s/^\$MameUrl *= '\(.*\)'$/\1/p" $T/lf/windows/donkeybox.ps1); s1=$(sed -n "s/^\$MameSha256 *= '\([0-9a-f]\{64\}\)'$/\1/p" $T/lf/windows/donkeybox.ps1)
m2=$(sed -n "s/^ *\$url = '\(.*\)'$/\1/p" $T/lf/scripts/vm-extras/install-donkey-kong.ps1); s2=$(sed -n "s/^ *\$sha = '\([0-9a-f]\{64\}\)'$/\1/p" $T/lf/scripts/vm-extras/install-donkey-kong.ps1)
check "M6 Windows MAME: one release, the same URL and SHA256 in the installer and the Windows VM" \
  '[[ -n $s1 && $s1 == "$s2" && $m1 == "$m2" && $m1 == */releases/download/mame0*/mame0*b_x64.exe ]]'
check "M6 Windows MAME: no more \"latest\" release lookups" '! grep -q "mamedev/mame/releases/latest" $T/lf/windows/donkeybox.ps1 $T/lf/scripts/vm-extras/install-donkey-kong.ps1'
check "M6 Windows MAME and the embedded Python are downloaded with their hash" \
  'grep -q "Get-Download \$MameUrl \$sfx \$MameSha256" $T/lf/windows/donkeybox.ps1 && grep -q "Get-Download \$PyEmbed \"\$Work\\\\python-embed.zip\" \$PyEmbedSha256" $T/lf/windows/donkeybox.ps1 && grep -q "^\$PyEmbedSha256 = .[0-9a-f]\{64\}.$" $T/lf/windows/donkeybox.ps1'
check "M6 the Windows VM's MAME is checked by hash, not by size" 'grep -q "Get-FileHash -Algorithm SHA256 \$sfx).Hash -ne \$sha" $T/lf/scripts/vm-extras/install-donkey-kong.ps1'
check "M6 the bundled installer is up to date (tools/bundle.sh was run)" 'grep -q "^\$MameSha256 *= .$s1." $T/lf/dist/donkeybox.ps1'

# ---- The downloads still on "latest" after round three, pinned the same way (Dec 25) ----
check "pinned: WebView2 SDK is one NuGet release with its SHA256 (no index lookup)" \
  'grep -q "^\$WebView2Ver *= .[0-9.]*.$" $T/lf/windows/donkeybox.ps1 && grep -q "nupkg\" \$pkg \$WebView2Sha256$" $T/lf/windows/donkeybox.ps1 && ! grep -q "webview2/index.json" $T/lf/windows/donkeybox.ps1'
check "pinned: FastFlowLM is one release, checked by SHA256, no latest lookup" \
  'fn p_ai | grep -q "releases/download/v[0-9.]*/fastflowlm_[0-9.]*_ubuntu24.04_amd64.deb" && fn p_ai | grep -q "sha256_is /tmp/fastflowlm.deb \"\$deb_sha\"" && ! grep -q "FastFlowLM/releases/latest" scripts/donkeybox.sh'
mac=scripts/vm-extras/install-donkey-kong-macos.command
check "pinned: the Mac VM's MAME and SDL3 are fixed builds checked by SHA256" \
  '[[ $(grep -c "sha_is \"\$tmp/[a-z]*\.[a-z]*\" [0-9a-f]\{64\} ||" $mac) == 2 ]] && ! grep -q "releases/latest\|grep -oE .stable/mame" $mac'
eval "$(sed -n '/^sha_is()/p' $mac | sed 's/shasum -a 256/sha256sum/')"
check "  sha_is: a match and a mismatch" 'sha_is "$T/f" ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad && ! sha_is "$T/f" 00'

# ---- M4 (owner's call, Dec 25): a boot PIN for the VM volumes, typed by the launcher itself in practice runs ----
eval "$(sed -n '/^VM_PIN_VALUE=""$/,/^}$/p' scripts/donkeybox.sh)"   # vm_pin_wanted + vm_pin_ask
trace_pause() { :; }; trace_resume() { :; }
tm() { [[ ${STUB_TM:-no} == yes ]]; }; TEST_PASSWORD=Pr4ct1ce
ask_secret() { printf -v "$1" '%s' "${STUB_PINS[0]}"; STUB_PINS=("${STUB_PINS[@]:1}"); }
VM_PIN_VALUE=""; STUB_TM=yes; vm_pin_ask
check "M4 a practice run's PIN is its test password (no question)" '[[ $VM_PIN_VALUE == Pr4ct1ce ]]'
VM_PIN_VALUE=""; STUB_TM=no; STUB_PINS=(123 2468); vm_pin_ask
check "M4 a PIN under 4 characters is asked again" '[[ $VM_PIN_VALUE == 2468 ]]'
check "M4 the PIN is asked up front with the recovery passphrases" \
  'fn vm_recovery_ask_all | grep -q "if vm_pin_wanted && ! done_phase launcher; then vm_pin_ask; fi"'
check "M4 enrolment seals the key with the PIN (VM_PIN=yes), handed over in NEWPIN" \
  'fn p_launcher | grep -q "pin=(--tpm2-with-pin=yes)" && fn p_launcher | grep -q "NEWPIN=\$VM_PIN_VALUE systemd-cryptenroll"'
check "M4 VM_PIN=yes is the default in donkeybox.conf" 'grep -q "^VM_PIN=yes " donkeybox.conf'
check "M4 only a practice run writes TEST_PIN into the launcher, before it is unmounted" \
  'fn launcher_build | awk "/if tm && vm_pin_wanted; then/{a=NR} /TEST_PIN=/{b=NR} /umount -R/{c=NR} END{exit !(a && b > a && c > b)}"'
unset -f tm ask_secret
# The launcher's unlock, lifted out with its calls stubbed: STUB_OK_PIN opens the TPM key, PIN_ON says one is sealed.
{ echo 'fail() { echo "FAIL: $*"; exit 1; }'
  sed -n '/^# TPM unlock\./,/^fi$/p' scripts/launcher/donkeybox-launch |
    sed "s|/usr/lib/systemd/systemd-cryptsetup attach|stub_attach|; s|/etc/donkeybox/launcher.conf|$T/launcher.conf|g"; } >"$T/unlock.sh"
stub_attach() { [[ ${PIN:-} == "${STUB_OK_PIN:-}" ]] && : >"$T/mapped"; [[ -e $T/mapped ]]; }
cryptsetup() {
  case $1 in
    luksDump) [[ $PIN_ON == yes ]] && echo '{"tokens":{"0":{"type":"systemd-tpm2", "tpm2-pin": true}}}' || echo '{"tokens":{}}' ;;
    open) echo "RECOVERY ASKED"; : >"$T/mapped" ;;
  esac
}
unlock() { rm -f "$T/mapped"; ( v=win vm=windows dev=/dev/null; eval "$(sed "s|/dev/mapper/donkeybox-\$v|$T/mapped|g" "$T/unlock.sh")"; echo "${how:-}" >"$T/how" ) 2>&1; }  # how: set by the lifted code
how() { cat "$T/how"; }
: >"$T/launcher.conf"
out=$(PIN_ON=no STUB_OK_PIN="" unlock </dev/null)
check "M4 launcher: no PIN sealed, the TPM opens it without a question" '[[ $out != *"Boot PIN"* && $out != *RECOVERY* ]]'
check "  ...and launcher.log says: TPM (no PIN)" '[[ $(how) == "TPM (no PIN)" ]]'
out=$(PIN_ON=yes STUB_OK_PIN=2468 unlock <<<"2468")
check "M4 launcher: the right PIN opens it" '[[ $out != *RECOVERY* && $out != *Wrong* ]]'
out=$(PIN_ON=yes STUB_OK_PIN=2468 unlock <<<$'1111\n2468')
check "M4 launcher: a wrong PIN, then the right one" '[[ $out == *"Wrong PIN (1 of 3)"* && $out != *RECOVERY* ]]'
check "  ...and launcher.log says which try opened it" '[[ $(how) == "TPM + boot PIN (try 2 of 3)" ]]'
out=$(PIN_ON=yes STUB_OK_PIN=2468 unlock <<<$'1\n2\n3')
check "M4 launcher: three wrong PINs, then the recovery passphrase" '[[ $out == *"Wrong PIN (3 of 3)"* && $out == *RECOVERY* ]]'
check "  ...and launcher.log says why" '[[ $(how) == "recovery passphrase (3 wrong boot PINs)" ]]'
echo "TEST_PIN=Pr4ct1ce" >"$T/launcher.conf"
out=$(PIN_ON=yes STUB_OK_PIN=Pr4ct1ce unlock </dev/null)
check "M4 launcher: a practice VM types its PIN itself (hands-off)" '[[ $out == *"typing the boot PIN"* && $out != *Wrong* && $out != *RECOVERY* ]]'
check "  ...and launcher.log says the launcher typed it" '[[ $(how) == "TPM + boot PIN (practice run: typed by the launcher)" ]]'
out=$(PIN_ON=yes STUB_OK_PIN=other unlock </dev/null)
check "M4 launcher: a refused practice PIN falls back to recovery, and the log says so" \
  '[[ $out == *RECOVERY* && $(how) == "recovery passphrase (practice boot PIN refused)" ]]'
out=$(PIN_ON=no STUB_OK_PIN=never unlock </dev/null)
check "M4 launcher: no TPM key at all, straight to the recovery passphrase" '[[ $out != *"PIN"* && $out == *RECOVERY* ]]'
check "  ...and launcher.log says: no TPM key with a PIN" '[[ $(how) == "recovery passphrase (no TPM key with a PIN)" ]]'
check "M4 launcher.log gets the unlock line once the volume is mounted" \
  'grep -q "^lsay \"\${vm^} volume unlocked by: \$how\"" scripts/launcher/donkeybox-launch'
unset -f cryptsetup

echo; if ((fails)); then echo "$fails FAILED"; exit 1; else echo "All review round-three checks passed"; fi
