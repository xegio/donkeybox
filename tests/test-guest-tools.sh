#!/usr/bin/env bash
# Gap list item 10, the Windows side (static checks: the real install is in the rehearsal): the VirtIO guest tools
# come from DonkeyBox's own setup step whatever the answer file says, sleep asks for the password, and Hibernate is
# left to DonkeyBox (so the hibernation guard always knows how Windows was running).
#   bash tests/test-guest-tools.sh
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
fails=0
# pipefail off inside a check: "... | grep -q" ends the pipe early, and the writer's SIGPIPE must not count as a
# failure (it did, now and then, on a busy machine)
check() { set +o pipefail; if eval "$2"; then echo "PASS $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; set -o pipefail; }
# shellcheck disable=SC2034  # S and G are read inside the check strings
S=$(tr -d '\r' <scripts/vm-extras/DonkeyBox-Setup.cmd)
# shellcheck disable=SC2034
G=$(tr -d '\r' <scripts/vm-extras/DonkeyBox-GuestTools.cmd)
check "setup copies the guest tools from the VirtIO disc" '[[ $S == *'"'"'exist "%%d:\virtio-win-guest-tools.exe"'"'"'* ]]'
check "setup makes a one-time SYSTEM task for them" '[[ $S == *"schtasks /create /f /ru SYSTEM /sc onstart"*DonkeyBox-GuestTools.cmd* ]]'
check "the task installs quietly, skips when the agent is in, removes itself" '[[ $G == *"/install /quiet /norestart"* && $G == *"sc query QEMU-GA"* && $G == *"schtasks /delete"* ]]'
check "waking from sleep asks for the password (AC and battery)" '[[ $S == *"setacvalueindex SCHEME_CURRENT SUB_NONE CONSOLELOCK 1"* && $S == *"setdcvalueindex SCHEME_CURRENT SUB_NONE CONSOLELOCK 1"* ]]'
check "Hibernate is not in the Start menu" '[[ $S == *"ShowHibernateOption /t REG_DWORD /d 0"* ]]'
check "hibernation itself stays on (DonkeyBox uses it)" '[[ $S == *"powercfg /hibernate on"* ]]'
check "the install disc carries the task script" 'grep -q "DonkeyBox-{Logon,Setup,GuestTools}.cmd" scripts/donkeybox.sh'
check "the specialize step is added to every answer file" 'grep -q "if \"DonkeyBox-Setup.cmd\" not in s" scripts/prep_xml.py'
check "line endings: the .cmd files are CRLF in checkouts" 'grep -q "^\*.cmd text eol=crlf" .gitattributes'
if (( fails == 0 )); then echo "All passed"; else echo "$fails failed"; exit 1; fi
