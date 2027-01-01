#!/usr/bin/env bash
# shellcheck disable=SC2034  # ENABLE_*, SIZES and out are read by plan_sizes and the check strings
# The disk plan (plan_sizes in scripts/donkeybox.sh) for real disk sizes and menu choices: it always adds up, minimums
# hold, a too-small disk stops with a clear message; the sizing screen driven by keys; and the Secure Boot reader.
#   bash tests/test-plan-sizes.sh
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
fails=0
# pipefail off inside a check: "... | grep -q" ends the pipe early, and the writer's SIGPIPE must not count as a
# failure (it did, now and then, on a busy machine)
check() { set +o pipefail; if eval "$2"; then echo "PASS $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; set -o pipefail; }
# shellcheck source=/dev/null
source donkeybox.conf
info() { :; }; die() { echo "DIE: $*"; return 1; }
eval "$(sed -n '/^MIN_WIN=/p; /^plan_fixed() {/p; /^plan_ubuntu() {/,/^}/p; /^sizes_check() {/,/^}/p; /^plan_sizes() {/,/^}/p; /^size_screen() {/,/^}/p; /^secure_boot_on() {/,/^}/p' scripts/donkeybox.sh)"
ok() { echo "OK $*"; }; C_BOLD="" C_0="" C_R=""
reset() { SZ_WIN=250 SZ_MAC=250 SZ_SHARED=500 SIZES=auto; }
plan() { reset; ENABLE_WINDOWS=$2 ENABLE_MACOS=$3; plan_sizes $(( $1 * 1024**3 )); }
fixed=$(plan_fixed)
# 4 TB P310 (3726 GiB), 2 TB, 1 TB, 512 GB, 400 GiB, with every VM choice
for gib in 3726 1863 931 476 400; do
  for w in yes no; do for m in yes no; do
    if out=$(plan "$gib" "$w" "$m"); then
      plan "$gib" "$w" "$m"
      used=$(( fixed + SZ_UBUNTU + SZ_WIN + SZ_MAC + SZ_SHARED ))
      check "$gib GiB, Windows $w, macOS $m: adds up (W $SZ_WIN M $SZ_MAC S $SZ_SHARED U $SZ_UBUNTU)" '(( used == gib && SZ_UBUNTU >= 100 && SZ_POOL == SZ_WIN + SZ_MAC + SZ_SHARED + 2 ))'
      [[ $w == no ]] && check "  Windows off: no Windows volume" '(( SZ_WIN == 0 ))'
      [[ $w == yes ]] && check "  Windows at least 64" '(( SZ_WIN >= 64 ))'
      [[ $m == yes ]] && check "  macOS at least 64" '(( SZ_MAC >= 64 ))'
      check "  shared 0 or at least 8" '(( SZ_SHARED == 0 || SZ_SHARED >= 8 ))'
    else
      check "$gib GiB, Windows $w, macOS $m: stops with a message" '[[ $out == *"too small"* ]]'
    fi
  done; done
done
plan 3726 yes yes
check "4 TB: Windows 250, macOS 250, shared 500, Ubuntu the rest (2588)" '(( SZ_WIN == 250 && SZ_MAC == 250 && SZ_SHARED == 500 && SZ_UBUNTU == 3726 - fixed - 1000 ))'
plan 931 yes yes
check "1 TB: the shared space gives way first, the guests keep 250" '(( SZ_WIN == 250 && SZ_MAC == 250 && SZ_SHARED < 500 && SZ_UBUNTU == 100 ))'
plan 476 yes yes
check "512 GB: no shared space, the guests shrink, Ubuntu keeps 100" '(( SZ_SHARED == 0 && SZ_WIN < 250 && SZ_WIN >= 64 && SZ_UBUNTU >= 100 ))'
reset; SIZES=manual ENABLE_WINDOWS=yes ENABLE_MACOS=yes; out=$(plan_sizes $(( 931 * 1024**3 )))
check "SIZES=manual: sizes that don't fit stop before anything is wiped" '[[ $out == *"too small"* ]]'
reset; SIZES=manual SZ_WIN=100; plan_sizes $(( 3726 * 1024**3 ))
check "SIZES=manual keeps donkeybox.conf's sizes" '(( SZ_WIN == 100 && SZ_SHARED == 500 ))'
reset; SZ_WIN=5; out=$(sizes_check 3726); check "5 GB for Windows is refused, with the reason" '[[ $out == *"Windows needs at least 64"* ]]'
reset; SZ_SHARED=4; out=$(sizes_check 3726); check "4 GB shared is refused (0 or at least 8)" '[[ $out == *"0 (none) or at least 8"* ]]'
reset; SZ_SHARED=4000; out=$(sizes_check 3726); check "too much leaves Ubuntu short: refused" '[[ $out == *"Ubuntu"*"at least 100"* ]]'

# The sizing screen, driven by keys on stdin
screen() { reset; ENABLE_WINDOWS=yes ENABLE_MACOS=yes; size_screen 3726 >"$T/screen" 2>&1; }
T=$(mktemp -d)
screen < <(printf '\n'); check "screen: Enter alone keeps the defaults" '(( SZ_WIN == 250 && SZ_MAC == 250 && SZ_SHARED == 500 ))'
screen < <(printf '\e[A\e[A\n'); check "screen: Up twice = Windows 270" '(( SZ_WIN == 270 && SZ_UBUNTU == 3726 - fixed - 1020 ))'
screen < <(printf '\e[C\e[B\n'); check "screen: Right then Down = macOS 240" '(( SZ_WIN == 250 && SZ_MAC == 240 ))'
screen < <(printf '\t\t300\n'); check "screen: Tab Tab, type 300 = shared 300" '(( SZ_SHARED == 300 ))'
screen < <(printf '5\n120\n'); check "screen: 5 for Windows refused (Enter ignored), 120 then taken" '(( SZ_WIN == 120 )) && grep -q "Windows needs at least 64" "$T/screen"'
screen < <(printf '\e[D0\n'); check "screen: Left wraps to shared, 0 = no shared volume" '(( SZ_SHARED == 0 ))'
screen < <(printf '\t\t9999\n\x7f\x7f\x7f\x7f\n'); check "screen: too big refused, Backspace to 0, then taken" '(( SZ_SHARED == 0 )) && grep -q "Make something smaller" "$T/screen"'
reset; ENABLE_WINDOWS=no ENABLE_MACOS=yes; SZ_WIN=0; size_screen 3726 >"$T/screen" 2>&1 < <(printf '\n')
check "screen: Windows off in the builder has no row" '! grep -qE "^  [> ] Windows" "$T/screen" && grep -qE "^  [> ] macOS" "$T/screen"'
rm -rf "$T"

t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
printf '\x06\x00\x00\x00\x01' >"$t/on"; printf '\x06\x00\x00\x00\x00' >"$t/off"
check "Secure Boot variable 1 = on" 'secure_boot_on "$t/on"'
check "Secure Boot variable 0 = off" '! secure_boot_on "$t/off"'
check "no variable (BIOS boot, VM) = off" '! secure_boot_on "$t/missing"'
if (( fails == 0 )); then echo "All passed"; else echo "$fails failed"; exit 1; fi
