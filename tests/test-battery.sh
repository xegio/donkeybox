#!/usr/bin/env bash
# shellcheck disable=SC2034  # out and rc are read inside the check strings
# The battery charge limit (scripts/battery/donkeybox-battery) on a made-up ThinkPad battery folder: set, full, apply,
# status, bad input, a laptop with no limit, and the start threshold staying below the end one.
#   bash tests/test-battery.sh
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
fails=0
# pipefail off inside a check: "... | grep -q" ends the pipe early, and the writer's SIGPIPE must not count as a
# failure (it did, now and then, on a busy machine)
check() { set +o pipefail; if eval "$2"; then echo "PASS $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; set -o pipefail; }
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
B=$t/sys/class/power_supply/BAT0
mkdir -p "$B"; echo 100 >"$B/charge_control_end_threshold"; echo 0 >"$B/charge_control_start_threshold"; echo 57 >"$B/capacity"
export DONKEYBOX_SYSFS=$t/sys DONKEYBOX_BATTERY_CONF=$t/etc/battery.conf
bat() { bash scripts/battery/donkeybox-battery "$@" 2>&1; }
end() { cat "$B/charge_control_end_threshold"; }; start() { cat "$B/charge_control_start_threshold"; }

check "a ThinkPad battery is supported" 'bat supported'
out=$(bat status); check "status before any setting: saved limit is the 60% default" '[[ $out == *"stops charging at 100% (now 57%)"* && $out == *"Saved limit: 60%"* ]]'
out=$(bat set 80); check "set 80: end 80, start 75, saved" '[[ $(end) == 80 && $(start) == 75 && $out == *"at 80%"* ]] && grep -qx CHARGE_LIMIT=80 "$DONKEYBOX_BATTERY_CONF"'
out=$(bat full); check "full: charges to 100% this time, start 0" '[[ $(end) == 100 && $(start) == 0 && $out == *"80% limit comes back"* ]]'
check "  the saved limit is untouched" 'grep -qx CHARGE_LIMIT=80 "$DONKEYBOX_BATTERY_CONF"'
bat apply >/dev/null; check "apply at boot puts the saved 80% back" '[[ $(end) == 80 && $(start) == 75 ]]'
bat set 50 >/dev/null; check "set 50: lowest allowed, start 45" '[[ $(end) == 50 && $(start) == 45 ]]'
for n in 49 101 abc ""; do
  bat set "$n" >/dev/null; rc=$?
  check "set '$n' refused with a usage line, nothing changed" '(( rc == 2 )) && [[ $(end) == 50 ]]'
done
rm "$B/charge_control_start_threshold"; bat set 70 >/dev/null
check "battery with only an end threshold: set still works" '[[ $(end) == 70 ]]'
out=$(bat help); rc=$?
check "unknown command prints the help lines only" '(( rc == 2 )) && [[ $out == *"supported     exit 0"* && $out != *pipefail* ]]'
rm -rf "${t:?}/sys"; mkdir -p "$t/sys/class/power_supply/AC"
check "no battery limit (desktop, VM): not supported" '! bat supported'
out=$(bat status); rc=$?; check "  status says so and exits 0" '(( rc == 0 )) && [[ $out == "No battery charge limit on this machine." ]]'
out=$(bat set 80); rc=$?; check "  set fails with a plain message" '(( rc == 1 )) && [[ $out == *"No battery charge limit"* ]]'
bat apply; rc=$?; check "  apply at boot is quiet and never fails the service" '(( rc == 0 ))'
if (( fails == 0 )); then echo "All passed"; else echo "$fails failed"; exit 1; fi
