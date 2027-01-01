#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2317  # variables read by the functions under test; stubs are called indirectly
# --debug's trace (review N4): every command goes to /var/log/donkeybox.trace, but no typed password or passphrase may.
# Runs the real functions that hold secrets with a bash trace on (stubbed disk tools), then greps the trace for them.
#   bash tests/test-debug-trace.sh
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
fails=0
# pipefail off inside a check: "... | grep -q" ends the pipe early, and the writer's SIGPIPE must not count as a
# failure (it did, now and then, on a busy machine)
check() { set +o pipefail; if eval "$2"; then echo "PASS $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; set -o pipefail; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fn() { sed -n "/^$1() {/,/^}/p" "${2:-scripts/donkeybox.sh}"; }
export LOG_FILE=$T/log
# shellcheck source=scripts/lib/ui.sh
source scripts/lib/ui.sh
info() { :; }; ok() { :; }; warn() { :; }; _waiting() { :; }; _resumed() { :; }
SECRET='Sekr3t-Pass-Phrase'
printf '%s\n' "$SECRET" "$SECRET" >"$T/typed"   # what the keyboard gives (twice: asked, then again)

# ask_secret, with tracing on: the typed value must not show
exec 9>"$T/trace1"; BASH_XTRACEFD=9; set -x
ask_secret got "Passphrase" <"$T/typed" 2>/dev/null
traced_after=${-//[^x]/}
set +x; exec 9>&-
check "ask_secret: the typed passphrase is not in the trace" '! grep -qF "$SECRET" "$T/trace1"'
check "  ...and it still returns it" '[[ $got == "$SECRET" ]]'
check "  ...and tracing is back on afterwards" '[[ $traced_after == x ]]'

# vm_recovery_ask + make_volume (a new LUKS volume), stubs for the disk tools
eval "$(fn vm_recovery_ask; fn make_volume)"
declare -A VM_RECOVERY=()
tm() { return 1; }; bylabel() { echo /dev/null; }; vmvol() { echo /dev/null; }; shared_key_to() { :; }; cryptsetup() { cat >/dev/null; return 0; }
dd() { :; }; pvcreate() { :; }; vgcreate() { :; }; lvcreate() { :; }; mkfs.ext4() { :; }; mount() { :; }; blkid() { echo U; }
grep() { command grep "$@" 2>/dev/null; }
KEYS=$T/keys VM_DIR=$T/vms
eval "$(fn make_volume | sed -e 's|/etc/crypttab|$T/crypttab|g' -e 's|/etc/fstab|$T/fstab|g')"
exec 9>"$T/trace2"; BASH_XTRACEFD=9; set -x
make_volume win 4 <"$T/typed" >/dev/null 2>&1   # the real ask_secret reads what was typed
set +x; exec 9>&-
check "make_volume: the recovery passphrase is not in the trace" '! command grep -qF "$SECRET" "$T/trace2"'
check "  ...but the steps around it are" 'command grep -q "pvcreate" "$T/trace2"'
check "  ...and it reached the LUKS steps" '[[ ${VM_RECOVERY[win]} == "$SECRET" ]]'
unset -f grep

# test_ssh (practice runs set the live user's password to the test password)
eval "$(fn test_ssh)"
tm() { return 0; }; chpasswd() { cat >/dev/null; }; test_pubkey() { :; }; systemctl() { :; }; sshd() { :; }
TEST_PASSWORD=$SECRET LIVE_USER=nobody
exec 9>"$T/trace3"; BASH_XTRACEFD=9; set -x
test_ssh >/dev/null 2>&1
set +x; exec 9>&-
check "test_ssh: the test password is not in the trace" '! grep -qF "$SECRET" "$T/trace3"'

# The other lines that hold a secret (inside long functions with no stub-friendly shape): paused on the line itself.
for pat in 'pw=$TEST_PASSWORD pass=$TEST_PASSWORD' 'hash=$(openssl passwd' 'printf %s "$TEST_PASSWORD" >"$ai/test-pass"' \
           'q=${pass//' 'source "$STATE_DIR/menu.conf"' "printf '# from the command line"; do
  check "paused around: $pat" 'grep -F -- "$pat" scripts/donkeybox.sh | grep -q "trace_pause"'
done

check "paused around: export DONKEYBOX_WIN_PASSWORD (the line before pauses)" \
  'grep -B1 -F "export DONKEYBOX_WIN_PASSWORD=\$pw" scripts/donkeybox.sh | head -1 | grep -q trace_pause && grep -F "export DONKEYBOX_WIN_PASSWORD=\$pw" scripts/donkeybox.sh | grep -q trace_resume'

# The trace file: root's only, shredded at cleanup
check "the trace is created mode 600" 'fn trace_open | grep -q "umask 077" && fn trace_open | grep -q "chmod 600"'
check "cleanup shreds the trace" 'fn p_cleanup | grep -q "trace_shred" && fn trace_shred | grep -q "shred -u"'
check "--debug opens the trace through trace_open (no plain exec 9>>)" \
  '! grep -q "exec 9>>/var/log/donkeybox.trace" scripts/donkeybox.sh && grep -A1 "DEBUG:-no} == yes ]]; then" scripts/donkeybox.sh | grep -q trace_open'
if (( fails == 0 )); then echo "All passed"; else echo "$fails failed"; exit 1; fi
