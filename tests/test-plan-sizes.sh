#!/usr/bin/env bash
# shellcheck disable=SC2034  # ENABLE_*, SIZES and out are read by plan_sizes and the check strings
# The partition plan (plan_sizes in scripts/donkeybox.sh) for real disk sizes and menu choices: everything fits, the
# exchange partition never goes negative, a too-small disk stops with a clear message; and the Secure Boot reader.
#   bash tests/test-plan-sizes.sh
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
fails=0
check() { if eval "$2"; then echo "PASS $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; }
# shellcheck source=/dev/null
source donkeybox.conf
info() { :; }; die() { echo "DIE: $*"; return 1; }
eval "$(sed -n '/^plan_sizes() {/,/^}/p; /^secure_boot_on() {/,/^}/p' scripts/donkeybox.sh)"
plan() { ENABLE_WINDOWS=$2 ENABLE_MACOS=$3; SIZES=auto; plan_sizes $(( $1 * 1024**3 )); }
fixed=$(( SZ_ESP + SZ_BOOT + 2 * SZ_LAUNCHER + SZ_STAGING ))
# 4 TB P310 (3726 GiB), 2 TB, 1 TB, 512 GB, with every VM choice
for gib in 3726 1863 931 476; do
  for w in yes no; do for m in yes no; do
    if out=$(plan "$gib" "$w" "$m"); then
      plan "$gib" "$w" "$m"
      used=$(( fixed + SZ_UBUNTU + SZ_WIN + SZ_MAC )); exch=$(( gib - used + SZ_STAGING ))
      check "$gib GiB, Windows $w, macOS $m: fits ($used of $gib GiB, exchange $exch GiB)" '(( used <= gib && SZ_UBUNTU >= 100 && exch >= SZ_STAGING ))'
      [[ $w == no ]] && check "  Windows off keeps a 1 GiB placeholder" '(( SZ_WIN == 1 ))'
      [[ $m == yes ]] && check "  macOS gets 80 to 512 GiB" '(( SZ_MAC >= 80 && SZ_MAC <= 512 ))'
    else
      check "$gib GiB, Windows $w, macOS $m: stops with a message" '[[ $out == *"too small"* ]]'
    fi
  done; done
done
plan 3726 yes yes
check "4 TB: Windows capped at 1 TiB, macOS at 512 GiB" '(( SZ_WIN == 1024 && SZ_MAC == 512 ))'
out=$(plan 400 yes yes); check "400 GiB with both VMs stops before anything is wiped" '[[ $out == *"too small"* ]]'
plan 400 no no; check "400 GiB with no VMs fits" '(( SZ_UBUNTU >= 100 ))'
SIZES=fixed SZ_UBUNTU=1229; plan_sizes $(( 3726 * 1024**3 )); check "SIZES other than auto keeps donkeybox.conf's sizes" '(( SZ_UBUNTU == 1229 ))'

t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
printf '\x06\x00\x00\x00\x01' >"$t/on"; printf '\x06\x00\x00\x00\x00' >"$t/off"
check "Secure Boot variable 1 = on" 'secure_boot_on "$t/on"'
check "Secure Boot variable 0 = off" '! secure_boot_on "$t/off"'
check "no variable (BIOS boot, VM) = off" '! secure_boot_on "$t/missing"'
if (( fails == 0 )); then echo "All passed"; else echo "$fails failed"; exit 1; fi
