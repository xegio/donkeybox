#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2317  # stubs are called indirectly
# A real stick never carries practice settings (Beast, Dec 31): no stand-in guests, no test mode, no test password,
# no SSH test key. Checks make-stick.sh's guard (and that windows/donkeybox.ps1 has the same one). No disk, no root.
#   bash tests/test-real-stick-guard.sh
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
fails=0
# pipefail off inside a check: "... | grep -q" ends the pipe early, and the writer's SIGPIPE must not count as a
# failure (it did, now and then, on a busy machine)
check() { set +o pipefail; if eval "$2"; then echo "PASS $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; set -o pipefail; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
warn() { echo "WARN $*" >>"$T/log"; }
die() { echo "DIE: $*" >>"$T/log"; exit 1; }
fn() { sed -n "/^$1() {/,/^}/p" scripts/make-stick.sh; }
eval "$(fn is_test_conf)"; eval "$(fn real_stick_guard)"
stick() { rm -rf "$T/s"; mkdir -p "$T/s/donkeybox"; : >"$T/log"; }
guard() { ( real_stick_guard "$T/s" ); }

stick; printf 'ENABLE_MACOS=yes\nVM_PIN=yes\n# TEST_MODE=yes is for practice runs\n' >"$T/s/donkeybox.conf"; guard; rc=$?
check "own settings (a TEST_ word only in a comment): the build goes on" '(( rc == 0 ))'
stick; printf 'ENABLE_MACOS=yes\nTEST_GUESTS=fake\n' >"$T/s/donkeybox.conf"; guard; rc=$?
check "TEST_GUESTS=fake (stand-in guests) without TEST_MODE: refused" '(( rc != 0 )) && grep -q "stand-in guests" "$T/log"'
stick; printf 'TEST_MODE=yes\n' >"$T/s/donkeybox.conf"; guard; rc=$?
check "TEST_MODE=yes: refused" '(( rc != 0 ))'
stick; printf 'export TEST_PASSWORD=abc\n' >"$T/s/donkeybox.conf"; guard; rc=$?
check "an exported TEST_PASSWORD: refused" '(( rc != 0 ))'
stick; printf '  TEST_USER=beast\r\n' >"$T/s/donkeybox.conf"; guard; rc=$?
check "an indented TEST_ line with Windows line endings: refused" '(( rc != 0 ))'
stick; printf 'TEST_GUESTS=fake\n' >"$T/s/donkeybox/donkeybox.conf"; guard; rc=$?
check "TEST_ line in the kit's own donkeybox.conf: refused" '(( rc != 0 )) && grep -q "donkeybox/donkeybox.conf" "$T/log"'
stick; echo "ssh-ed25519 AAAA test" >"$T/s/donkeybox-test.pub"; guard; rc=$?
check "SSH test key: removed, the build goes on" '(( rc == 0 )) && [[ ! -e $T/s/donkeybox-test.pub ]]'
stick; printf '# Written by test-vm.ps1\nENABLE_MACOS=yes\n' >"$T/c"
check "a conf written by test-vm.ps1 counts as practice settings (left out of a rebuild)" 'is_test_conf "$T/c"'
check "the repo's own donkeybox.conf has no TEST_ lines" '! is_test_conf donkeybox.conf'
# The clone path copies your settings without TEST_ lines; the Windows builder has the same guard before "Stick ready".
check "make-stick.sh: the guard runs on the finished stick" 'grep -q "^real_stick_guard \"\$M1\"" scripts/make-stick.sh'
check "make-stick.sh: a clone's settings lose their TEST_ lines" 'grep -q "grep -vE .*TEST_" scripts/make-stick.sh'
check "donkeybox.ps1: Assert-DbxRealStick runs before Stick ready" \
  'grep -q "^Assert-DbxRealStick \$dst" windows/donkeybox.ps1 && grep -q "(export\[ \\\\t\]+)?TEST_\[A-Z_\]\*=" windows/donkeybox.ps1'
check "dist/donkeybox.ps1 rebuilt with the guard" 'grep -q "Assert-DbxRealStick" dist/donkeybox.ps1'
# At install time too: test mode refuses to run outside a VM, and stand-in guests need test mode.
check "donkeybox.sh: TEST_MODE only inside a VM" 'grep -q "TEST_MODE=yes only runs inside a VM" scripts/donkeybox.sh'
check "donkeybox.sh: stand-in guests only in test mode" 'grep -q "^fake() { tm && " scripts/donkeybox.sh'
((fails == 0)) && echo "all passed" || { echo "$fails failed"; exit 1; }
