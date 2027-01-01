#!/usr/bin/env bash
# The ready-to-go stick checks that run before anything is wiped (payload_check in scripts/lib/payload.sh), on a
# made-up payload folder: good stick, damaged file (always stops, practice runs too), missing pieces, test runs, a bad apt repo,
# an apt signature that no longer verifies (stop or carry on);
# and payload_stage (what gets copied to staging for each VM choice).
#   bash tests/test-payload-check.sh
# shellcheck disable=SC2034  # settings below are read by the sourced library
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
fails=0
# pipefail off inside a check: "... | grep -q" ends the pipe early, and the writer's SIGPIPE must not count as a
# failure (it did, now and then, on a busy machine)
check() { set +o pipefail; if eval "$2"; then echo "PASS $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; set -o pipefail; }
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
export LOG_FILE=$t/log
# shellcheck source=scripts/lib/ui.sh
source scripts/lib/ui.sh
# shellcheck source=scripts/lib/payload.sh
source scripts/lib/payload.sh
play() { :; }; dash_status() { :; }; dash_progress() { :; }; girder() { :; }; girder_bounce() { :; }; _ship() { :; }
blkid() { return 1; }                      # no DBXMACINST partition on this "stick"
tm() { [[ $TEST_MODE == yes ]]; }; fake() { tm && [[ $TEST_GUESTS == fake ]]; }
ask_yes() { echo "ASKED: $1"; [[ $ANSWER == y ]]; }
# payload_recheck drops the page cache (root only, whole machine): point it at a file here instead
eval "$(declare -f payload_recheck | sed "s|/proc/sys/vm/drop_caches|$t/drop_caches|")"
mkdir -p "$t/repo/scripts"
cat >"$t/repo/scripts/payload-verify.py" <<'PY'
import sys, os
a = sys.argv[1] + "/apt/"
big = os.path.exists(a + "BIG")   # over 64 KB of output: the old text check flipped through a pipe (review N1)
if os.path.exists(a + "BAD"):
    print("FAIL apt/Packages: no signature")
    for i in range(3000 if big else 0): print(f"FAIL package not from a signed index: pkg{i}-with-a-long-name-to-fill-the-pipe")
    print("FAIL apt repo: 3 packages, not all traced to signed indexes"); sys.exit(1)
if os.path.exists(a + "EXPIRED"):
    print("FAIL ubuntu-noble: no index signature verifies (InRelease): gpgv: key expired")
    for i in range(3000 if big else 0): print(f"OK padding line {i} to fill the pipe past 64 KB, nothing failed here")
    print("NOTE ubuntu-noble: 3 package(s) match its index, whose signature doesn't verify")
    print("SIGNATURE apt repo: 3 packages match their indexes, but 1 index signature(s) don't verify"); sys.exit(3)
print("OK apt repo: repo traces back to Ubuntu and Anthropic")
PY
REPO=$t/repo CLAUDE_FPR=X ROMS=$t/roms

make_payload() { # a small stick: apt repo, ROM, Windows ISO, VirtIO, macOS recovery, claude, ai
  rm -rf "$t/p"; mkdir -p "$t/p"/{apt,roms,windows,virtio,macos,claude,ai}
  echo pkgs >"$t/p/apt/Packages"; echo rom >"$t/p/roms/dkong.zip"; echo iso >"$t/p/windows/Win11_25H2.iso"
  echo xml >"$t/p/windows/autounattend.xml"; echo drv >"$t/p/virtio/virtio-win.iso"; echo dmg >"$t/p/macos/BaseSystem.dmg"
  echo deb >"$t/p/claude/claude.deb"; echo gguf >"$t/p/ai/model.gguf"
  (cd "$t/p" && find . -type f ! -name SHA256SUMS -printf '%P\n' | sort | xargs sha256sum >SHA256SUMS)
  PAYLOAD=$t/p OFFLINE=yes
}
run() { (BIGSAD=${BS:-no} TEST_MODE=${TM:-no} TEST_GUESTS=${TG:-real} ENABLE_WINDOWS=${WIN:-yes} ENABLE_MACOS=${MAC:-yes} ANSWER=${ANS:-n}; payload_check) 2>&1; }

make_payload; out=$(run); rc=$?
check "good stick passes" '(( rc == 0 )) && [[ $out == *"all 8 files MATCH"* && $out == *"Payload complete"* ]]'
check "  apt repo signature line shown" '[[ $out == *"repo traces back"* ]]'
echo damaged >"$t/p/ai/model.gguf"
out=$(ANS=y run); rc=$?
check "damaged file: stops, nothing wiped, even with a yes to hand (S3: no carrying on)" \
  '(( rc != 0 )) && [[ $out == *"ai/model.gguf: FAILED"* && $out == *"Nothing was wiped"* && $out != *ASKED* ]]'
check "  re-reads the failed file before stopping" '[[ $out == *"Re-reading 1 file(s)"* ]]'
check "  only the failed file is re-read" '[[ $(grep -c FAILED <<<"$out") -le 3 ]]'
out=$(TM=yes run); rc=$?
check "practice run: checksums checked too, a damaged file stops it (S3)" \
  '(( rc != 0 )) && [[ $out == *"ai/model.gguf: FAILED"* && $out != *"checksums skipped"* ]]'
make_payload; out=$(TM=yes run); rc=$?
check "  practice run, good stick: passes with every file checked" '(( rc == 0 )) && [[ $out == *"all 8 files MATCH"* ]]'
make_payload; rm "$t/p/virtio/virtio-win.iso"; (cd "$t/p" && grep -v virtio SHA256SUMS >S && mv S SHA256SUMS)
out=$(run); rc=$?
check "Windows on, VirtIO missing: stops and names it" '(( rc != 0 )) && [[ $out == *"missing: virtio/virtio-win.iso"* ]]'
out=$(WIN=no run); rc=$?
check "Windows off: VirtIO not needed" '(( rc == 0 ))'
out=$(TM=yes TG=fake run); rc=$?
check "fake guests: Windows pieces not needed" '(( rc == 0 ))'
make_payload; rm "$t/p/macos/BaseSystem.dmg"; (cd "$t/p" && grep -v macos SHA256SUMS >S && mv S SHA256SUMS)
out=$(run); rc=$?
check "no macOS recovery image: stops before the wipe and names it (M13)" '(( rc != 0 )) && [[ $out == *"missing: macos/BaseSystem.dmg"* && $out == *"Nothing was wiped"* ]]'
out=$(MAC=no run); rc=$?
check "  macOS off: no recovery image needed" '(( rc == 0 ))'
make_payload; rm "$t/p/roms/dkong.zip"; (cd "$t/p" && grep -v roms SHA256SUMS >S && mv S SHA256SUMS)
out=$(run); rc=$?
check "no Donkey Kong ROM: stops and names it" '(( rc != 0 )) && [[ $out == *"missing: roms/dkong.zip"* ]]'
out=$(BS=yes run); rc=$?
check "bigsad: no ROM needed" '(( rc == 0 ))'
make_payload; rm "$t/p/SHA256SUMS"; out=$(run); rc=$?
check "no SHA256SUMS: stops" '(( rc != 0 )) && [[ $out == *"has no SHA256SUMS"* ]]'
make_payload; touch "$t/p/apt/BAD"; out=$(run); rc=$?
check "apt repo not signed: stops before the wipe" '(( rc != 0 )) && [[ $out == *"doesn'"'"'t trace back"* && $out == *"no signature"* ]]'
make_payload; touch "$t/p/apt/EXPIRED"; out=$(ANS=n run); rc=$?
check "apt signature doesn't verify (old stick, wrong clock), answer no: stops (M12)" '(( rc != 0 )) && [[ $out == *"ASKED: The apt repo"* && $out == *"clock says"* && $out == *"key expired"* ]]'
out=$(ANS=y run); rc=$?
check "  answer yes: carries on and says so" '(( rc == 0 )) && [[ $out == *"signature failure kept"* && $out == *"Payload complete"* ]]'
touch "$t/p/apt/BAD"; out=$(ANS=y run); rc=$?
check "  a wrong hash as well: stops without asking" '(( rc != 0 )) && [[ $out != *"ASKED: The apt repo"* ]]'
make_payload; touch "$t/p/apt/BAD" "$t/p/apt/BIG"; out=$(ANS=y run); rc=$?
check "  a wrong hash with over 64 KB of output: still stops without asking (N1)" '(( rc != 0 )) && [[ $out != *"ASKED: The apt repo"* && $out == *"doesn'"'"'t trace back"* ]]'
make_payload; touch "$t/p/apt/EXPIRED" "$t/p/apt/BIG"; out=$(ANS=y run); rc=$?
check "  a signature failure with over 64 KB of output: still asks (N1)" '(( rc == 0 )) && [[ $out == *"ASKED: The apt repo"* ]]'
check "  payload.sh decides by the exit code, not by grepping the text" '! grep -q "no index signature verifies" scripts/lib/payload.sh && grep -q "vrc == 3" scripts/lib/payload.sh'

# The real checker (scripts/payload-verify.py) on a real signed apt folder made by its own test's helper (N1).
if command -v gpg >/dev/null && command -v gpgv >/dev/null; then
  real() { # real good|othersig|othersig-changed: payload_check with the real checker
    make_payload; local f h; read -r f h < <(python3 -I tests/test_payload_verify.py --build "$t/p" "$1")
    (cd "$t/p" && find . -type f ! -name SHA256SUMS -printf '%P\n' | sort | xargs sha256sum >SHA256SUMS)
    out=$( (export GNUPGHOME=$h; REPO=$PWD CLAUDE_FPR=$f; BIGSAD=no TEST_MODE=no TEST_GUESTS=real ENABLE_WINDOWS=yes ENABLE_MACOS=yes ANSWER=${ANS:-n}; payload_check) 2>&1); rc=$?
    GNUPGHOME=$h gpgconf --kill all 2>/dev/null; rm -rf "$h"
  }
  real good
  check "real checker, signed repo: passes" '(( rc == 0 )) && [[ $out == *"2 packages traced to signed indexes"* ]]'
  ANS=n real othersig
  check "real checker, signature doesn't verify (a key replaced or expired): asks, answer no stops (N1)" '(( rc != 0 )) && [[ $out == *"ASKED: The apt repo"* && $out == *"Nothing was wiped"* ]]'
  ANS=y real othersig
  check "  answer yes: carries on" '(( rc == 0 )) && [[ $out == *"signature failure kept"* ]]'
  ANS=y real othersig-changed
  check "  and a package changed as well: stops without asking" '(( rc != 0 )) && [[ $out != *"ASKED: The apt repo"* && $out == *"not from a signed index: claude-code"* ]]'
else
  echo "SKIP real apt checker cases (no gpg/gpgv)"
fi
make_payload; out=$( (OFFLINE=no; payload_check; echo "done") 2>&1)
check "no stick (online install): nothing checked" '[[ $out == done ]]'

stage() { (ENABLE_WINDOWS=$1 ENABLE_MACOS=$2 PAYLOAD_MNT=$t/p STAGING=$t/s$1$2; payload_stage; cd "$t/s$1$2/payload" && find . -type f -printf '%P\n' | sort | tr '\n' ' ') 2>/dev/null; }
make_payload
got=$(stage yes yes)
check "staging, both VMs: apt, claude, ai, answer file, VirtIO, macOS" '[[ $got == *apt/Packages* && $got == *claude/claude.deb* && $got == *ai/model.gguf* && $got == *windows/autounattend.xml* && $got == *virtio/virtio-win.iso* && $got == *macos/BaseSystem.dmg* && $got == *SHA256SUMS* ]]'
check "  the Windows ISO stays on the stick" '[[ $got != *Win11* ]]'
got=$(stage no no)
check "staging, no VMs: no Windows or macOS files" '[[ $got == *apt/Packages* && $got != *windows/* && $got != *virtio/* && $got != *macos/* ]]'
out=$( (ENABLE_WINDOWS=no ENABLE_MACOS=no PAYLOAD_MNT=$t/p STAGING=$t/snono; payload_stage) 2>&1)
check "  second run sees it is already staged" '[[ $out == *"already on staging"* ]]'
if (( fails == 0 )); then echo "All passed"; else echo "$fails failed"; exit 1; fi
