#!/usr/bin/env bash
# The launcher's GPU decision (scripts/launcher/donkeybox-launch, gpu_try and the start block), cut out and run with
# stand-ins: the machine must always come up, with the Radeon handed to Windows or, if that fails, on the virtual screen.
#   bash tests/test-launcher-gpu.sh
# shellcheck disable=SC2034,SC2317  # variables and stubs are used by the cut-out launcher code
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
fails=0
check() { if eval "$2"; then echo "PASS $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; }
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
sed -n '/^gpu_try() {/,/^(( rc == 0 )) || fail/p' scripts/launcher/donkeybox-launch |
  sed 's|/var/lib/donkeybox/\$v/|$T/|g; s|/etc/donkeybox/launcher.conf|$T/launcher.conf|g' >"$t/block.sh"
scenario() { # scenario NAME: runs the block with the stand-ins; QEMU_RC = what Windows with the GPU returns
  local T=$t/$1; mkdir -p "$T"; : >"$T/calls"
  (
    T=$T vm=windows v=win fake=() v_hw=none GPU_PASSTHROUGH=${GPU_PASSTHROUGH:-auto} GPU_PCI="" VMDIR=$T LLOG=$T/launcher.log
    lsay() { echo "LOG $*" >>"$T/calls"; }
    fail() { echo "FAIL-POWEROFF $*" >>"$T/calls"; }
    hd_gpu_find() { [[ ${NO_GPU:-} ]] && return 1; printf '0000:c4:00.0\n0000:c4:00.1\n'; }
    hd_gpu_bind() { echo "bind $*" >>"$T/calls"; [[ -z ${BIND_FAIL:-} ]]; }
    hd_gpu_release() { echo "release $*" >>"$T/calls"; }
    modprobe() { echo "modprobe $*" >>"$T/calls"; }
    udevadm() { :; }
    cage() { echo "cage $*" >>"$T/calls"; }
    read() { [[ -n ${KEY:-} ]]; }   # "press any key" prompt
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
check "two unclean GPU runs in a row: virtual screen by itself, then re-armed" '[[ $calls == *"2 unclean runs"* && $calls == *cage* && $calls != *bind* && $tries == 0 ]]'
GPU_PASSTHROUGH=no scenario off
check "GPU_PASSTHROUGH=no: virtual screen" '[[ $calls == *cage* && $calls != *bind* ]]'
if (( fails == 0 )); then echo "All passed"; else echo "$fails failed"; exit 1; fi
