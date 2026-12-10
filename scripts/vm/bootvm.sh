#!/usr/bin/env bash
# Runs at login. When the boot menu picked Windows or macOS (donkeybox.boot=... on the kernel command line),
# start that VM full screen and power off when it shuts down, so it feels like booting that OS.
set -uo pipefail
vm=$(grep -o 'donkeybox\.boot=[a-z]*' /proc/cmdline | cut -d= -f2)
[[ $vm == windows || $vm == macos ]] || exit 0
fake=()
# shellcheck source=/dev/null
for c in /opt/donkeybox/donkeybox.conf /etc/donkeybox/donkeybox.conf; do [[ -f $c ]] && source <(tr -d '\r' <"$c"); done
[[ ${TEST_MODE:-no} == yes && ${TEST_GUESTS:-real} == fake ]] && fake=(--fake)
sleep 2   # let the desktop settle so the VM window comes up on top
sudo -n "/opt/donkeybox/scripts/vm/run-$vm.sh" --fullscreen "${fake[@]}"
systemctl poweroff
