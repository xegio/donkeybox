#!/usr/bin/env bash
# The launcher's GPU decision (scripts/launcher/donkeybox-launch, gpu_try and the start block), cut out and run with
# stand-ins: the machine must always come up, with the Radeon handed to Windows or, if that fails, on the virtual screen.
#   bash tests/test-launcher-gpu.sh
# shellcheck disable=SC2034,SC2317  # variables and stubs are used by the cut-out launcher code
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
fails=0
# pipefail off inside a check: "... | grep -q" ends the pipe early, and the writer's SIGPIPE must not count as a
# failure (it did, now and then, on a busy machine)
check() { set +o pipefail; if eval "$2"; then echo "PASS $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; set -o pipefail; }
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
sed -n '/^gpu_giveback() {/,/^(( rc == 0 )) || fail/p' scripts/launcher/donkeybox-launch |
  sed 's|/var/lib/donkeybox/\$v/|$T/|g; s|/etc/donkeybox/launcher.conf|$T/launcher.conf|g' >"$t/block.sh"
scenario() { # scenario NAME: runs the block with the stand-ins; QEMU_RC = what Windows with the GPU returns
  local T=$t/$1; mkdir -p "$T"; : >"$T/calls"
  (
    T=$T GPU_FLAG=$T/gpu-handed vm=windows v=win fake=() v_hw=none GPU_PASSTHROUGH=${GPU_PASSTHROUGH:-auto} GPU_PCI="" VMDIR=$T LLOG=$T/launcher.log
    lsay() { echo "LOG $*" >>"$T/calls"; }
    fail() { echo "FAIL-POWEROFF $*" >>"$T/calls"; }
    hd_gpu_find() { [[ ${NO_GPU:-} ]] && return 1; printf '0000:c4:00.0\n0000:c4:00.1\n'; }
    hd_gpu_bind() { echo "bind $*" >>"$T/calls"; [[ -z ${BIND_FAIL:-} ]]; }
    hd_gpu_release() { echo "release $*" >>"$T/calls"; }
    hd_gpu_reset() { echo "reset $*" >>"$T/calls"; }
    modprobe() { echo "modprobe $*" >>"$T/calls"; }
    udevadm() { :; }
    cage() { echo "cage $*" >>"$T/calls"; }
    read() { [[ -n ${KEY:-} ]] || return 1; k=$KEY; }   # the start prompt (k: gpu_try's own variable)
    printf '#!/bin/sh\necho "run-windows $*" >>"%s/calls"\nexit %s\n' "$T" "${QEMU_RC:-0}" >"$T/run-windows.sh"; chmod +x "$T/run-windows.sh"
    # shellcheck source=/dev/null
    source "$t/block.sh"
  ) >/dev/null 2>&1
  calls=$(cat "$T/calls"); tries=$(cat "$T/gpu-tries" 2>/dev/null || echo none)
}
scenario ok
check "GPU works: Windows gets --gpu with both functions, no cage, no fallback" '[[ $calls == *"run-windows --fullscreen --gpu 0000:c4:00.0,0000:c4:00.1"* && $calls != *cage* && $calls != *release* ]]'
check "  a clean end re-arms it (gpu-tries 0)" '[[ $tries == 0 ]]'
QEMU_RC=1 scenario refused
check "QEMU refuses the GPU: GPU given back, amdgpu loaded, Windows on the virtual screen (cage)" '[[ $calls == *"release 0000:c4:00.0 0000:c4:00.1"* && $calls == *"modprobe amdgpu"* && $calls == *"cage -s -- $t/refused/run-windows.sh --fullscreen"* && $calls != *FAIL-POWEROFF* ]]'
BIND_FAIL=1 scenario nobind
check "binding fails: released, virtual screen" '[[ $calls == *release* && $calls == *cage* && $calls != *"--gpu"* ]]'
NO_GPU=1 scenario nogpu
check "no Radeon that can be handed over: virtual screen" '[[ $calls == *cage* && $calls != *bind* ]]'
KEY=1 scenario key
check "a key at the prompt: virtual screen this time" '[[ $calls == *"key pressed"* && $calls == *cage* && $calls != *bind* ]]'
mkdir -p "$t/twice"; echo 2 >"$t/twice/gpu-tries"; scenario twice
check "two unclean GPU runs in a row: virtual screen, and it STAYS off (no re-arm by itself)" '[[ $calls == *"2 unclean runs"* && $calls == *cage* && $calls != *bind* && $tries == 2 ]]'
scenario twice
check "  ...next start too" '[[ $calls == *"2 unclean runs"* && $calls != *bind* && $tries == 2 ]]'
KEY=x scenario twice
check "  ...any other key doesn't re-arm it" '[[ $calls != *bind* && $tries == 2 ]]'
KEY=R scenario twice
check "  ...R at the prompt re-arms it: the Radeon goes to Windows, a clean end sets gpu-tries 0" '[[ $calls == *"re-armed"* && $calls == *"--gpu"* && $tries == 0 ]]'
QEMU_RC=75 scenario black
check "black screen (run-windows exit 75): GPU reset + given back, virtual screen, hand-over off at once" '[[ $calls == *"reset 0000:c4:00.0 0000:c4:00.1"* && $calls == *"release 0000:c4:00.0"* && $calls == *cage* && $calls != *FAIL-POWEROFF* && $tries == 2 ]]'
check "  the GPU flag for the power button is set while Windows has the Radeon, gone after" '[[ ! -e $t/black/gpu-handed ]]'
# fail() while Windows still has the Radeon: the GPU and the console come back before the message.
fcode=$(grep -E '^fail\(\) \{' scripts/launcher/donkeybox-launch)
out=$( GPU_FNS=0000:c4:00.0,0000:c4:00.1
  gpu_giveback() { echo "GIVEBACK $GPU_FNS" >"$t/giveback"; GPU_FNS=""; }; sleep() { :; }
  off() { echo OFF; }; echo() { [[ -e $t/giveback ]] && builtin echo "$@"; }   # echo before the give-back: lost
  eval "$fcode"; fail "test error" )
check "fail() with the Radeon handed over gives it back first, then shows the message" '[[ $(cat "$t/giveback") == "GIVEBACK 0000:c4:00.0,0000:c4:00.1" && $out == *"DonkeyBox launcher: test error"* && $out == *OFF* ]]'
out=$( GPU_FNS=""; gpu_giveback() { echo GIVEBACK; }; sleep() { :; }; off() { :; }; eval "$fcode"; fail "x" )
check "  ...and leaves the GPU alone when it isn't handed over" '[[ $out != *GIVEBACK* ]]'
# The power button 3 times within 5 s with the Radeon handed over: no-screen for run-windows.sh, VM stopped after 60 s.
pcode=$(sed -n '/^power_press() {/,/^}/p' scripts/launcher/donkeybox-launch)
T=$t/pb; mkdir -p "$T/win"
out=$( v=win; GPU_FLAG=$T/flag; : >"$GPU_FLAG"; presses=()
  qmp_powerdown() { echo PD; }; qmp_send() { echo "QMP $1" >>"$T/qmp"; }; lsay() { echo "LOG $*"; }
  sleep() { :; }
  pcode=${pcode//\/var\/lib\/donkeybox\//$T/}; eval "$pcode"
  power_press; power_press; [[ -e $T/win/no-screen ]] && echo EARLY; power_press; wait )
check "power button x3 with the Radeon: each press asks Windows to shut down, the third marks no-screen" '[[ $(grep -c PD <<<"$out") == 3 && $out != *EARLY* && -e $T/win/no-screen && $out == *"switching to the virtual screen"* ]]'
check "  ...and stops the VM when it doesn't shut down" '[[ $(cat "$T/qmp" 2>/dev/null) == "QMP quit" ]]'
T=$t/pb2; mkdir -p "$T/win"
out=$( v=win; GPU_FLAG=$T/flag; presses=(); qmp_powerdown() { echo PD; }; qmp_send() { :; }; lsay() { :; }
  pcode=${pcode//\/var\/lib\/donkeybox\//$T/}; eval "$pcode"; power_press; power_press; power_press )
check "  ...without the Radeon handed over, 3 presses are just 3 shutdown requests" '[[ ! -e $T/win/no-screen ]]'
GPU_PASSTHROUGH=no scenario off
check "GPU_PASSTHROUGH=no: virtual screen" '[[ $calls == *cage* && $calls != *bind* ]]'
if (( fails == 0 )); then echo "All passed"; else echo "$fails failed"; exit 1; fi
