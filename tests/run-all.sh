#!/usr/bin/env bash
# Runs every DonkeyBox test that needs no VM, no stick and no root:  bash tests/run-all.sh
# Covers: shellcheck over the shell scripts, the macOS install script with macOS's tools stubbed, the live setup menu driven
# by keystrokes, the payload builder, the Windows answer file, Wi-Fi for the launcher, the apt signature check, the Ubuntu installer's confirm guard, and the Windows setup menu's
# Pester tests when PowerShell 7 (pwsh) is installed.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
rc=0
step() { printf '\n== %s\n' "$1"; shift; "$@" || { echo "FAILED: $*"; rc=1; }; }
shfiles=$( (git ls-files '*.sh'; git ls-files | xargs file | grep -i 'shell script' | cut -d: -f1) | sort -u)
# shellcheck disable=SC2086  # one file name per word
step "shellcheck (errors and warnings)" shellcheck -x -S warning $shfiles
step "macOS install script" bash tests/test-macos-install.sh
step "disk partition plan" bash tests/test-plan-sizes.sh
step "stick checks before the wipe" bash tests/test-payload-check.sh
step "battery charge limit" bash tests/test-battery.sh
step "first-login setup and its undo" bash tests/test-late-install.sh
step "Copy from old drive (launcher + real rsync)" bash tests/test-ssd-copy.sh
step "Windows VM watchdog" bash tests/test-windows-watchdog.sh
step "Windows guest tools, lock on wake, Hibernate left to DonkeyBox" bash tests/test-guest-tools.sh
step "guest can't reach its own control port (item 6)" bash tests/test-qmp-isolation.sh
step "rehearsal: USB drive only, boot list put back (item 1)" bash tests/test-rehearsal.sh
step "launcher update: A/B slots, the way back (item 5)" bash tests/test-launcher-update.sh
step "hardware hand-over: devices and QEMU lines (fake ThinkPad)" bash tests/test-hostdev.sh
step "launcher: GPU to Windows or the virtual screen, never stuck" bash tests/test-launcher-gpu.sh
step "hardware hand-over helper: USB hot-plug, touchpad, lid, sleep, battery (+ real QEMU if installed)" python3 -I tests/test_handover.py
step "code review fixes (wrong disk, msdm.bin, test settings, flushed markers)" bash tests/test-review-fixes.sh
step "code review fixes, medium and low (disk pin, stick default, soft AI step, ...)" bash tests/test-review-fixes-2.sh
step "code review fixes, round three (half-made VM volume, pinned downloads, ISO with the password)" bash tests/test-review-fixes-3.sh
step "donkeybox --check" bash tests/test-check.sh
step "real stick: no practice settings, no stand-in guests" bash tests/test-real-stick-guard.sh
step "Secure Boot: signing, key, TPM re-seal" bash tests/test-secureboot.sh
step "--debug trace keeps secrets out" bash tests/test-debug-trace.sh
step "bigsad switch" python3 -I tests/test_bigsad.py
step "start-up splash" python3 -I tests/test_splash.py
step "live setup menu" python3 -I tests/test-menu.py
step "payload builder" python3 -I tests/test_payload.py
step "Windows answer file" python3 -I tests/test_prep_xml.py
step "Wi-Fi for the launcher" python3 -I tests/test_wifi_sync.py
step "apt signature check" python3 -I tests/test_payload_verify.py
step "Ubuntu installer confirm" python3 -I tests/test_subiquity_confirm.py
if command -v pwsh >/dev/null; then
  step "Windows setup menu (Pester)" pwsh -NoProfile -Command \
    'if (-not (Get-Module -ListAvailable Pester | Where-Object { $_.Version -ge [version]"5.0" })) { Write-Host "Pester 5 missing: Install-Module Pester -MinimumVersion 5 -Scope CurrentUser"; exit 1 }; $r = Invoke-Pester ./windows/tests -Output Detailed -PassThru; exit $r.FailedCount'
else
  printf '\n== Windows setup menu (Pester): skipped, no pwsh here\n'
fi
echo; if ((rc)); then echo "Some tests FAILED"; else echo "All tests passed"; fi
exit $rc
