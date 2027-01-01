# Secure Boot practice runs

Two ways to rehearse "Secure Boot on" with DonkeyBox's own code, before the real ThinkPad:

| | Cloud rig (this folder, QEMU) | Gamma (VirtualBox, `windows/test-vm.ps1`) |
|---|---|---|
| Firmware | OVMF with Microsoft's keys, Secure Boot flipped in its variables | VirtualBox EFI, Microsoft keys enrolled by `-SecureBoot on` |
| TPM | swtpm (TPM 2.0) | VirtualBox's TPM 2.0 |
| Speed | no hardware speed-up: fine for the boot chain, far too slow for the stand-in installs | hardware speed-up: the whole run |
| Covers | volumes, launcher, boot picker, signing, blue key screen, Secure Boot on, TPM re-seal, Windows/macOS entries unlocking | everything: the stick, Ubuntu install, stand-in Windows + macOS installs, all of the left column, the desktop icon |

## Cloud rig

```
sudo bash tests/secureboot-vm/build-rig.sh /root/sbtest/w      # Ubuntu 24.04 cloud image + DonkeyBox partitions (once)
R="bash tests/secureboot-vm/rig.sh /root/sbtest/w"
$R sync; $R fresh-vars; $R start; $R wait-ssh                  # Secure Boot OFF, new TPM
$R ssh 'bash /opt/donkeybox/tests/secureboot-vm/guest-stage.sh install'   # DonkeyBox's own steps, practice mode
$R ssh reboot   # -> blue MokManager screen within 10 s: $R key ret; $R key down ret; $R key down ret; $R key down ret; $R type donkeybox; $R key ret; $R key ret
$R stop; $R sb on; $R start                                     # Secure Boot ON (keys and MOK list kept)
$R ssh 'bash /opt/donkeybox/tests/secureboot-vm/guest-stage.sh status'
```

## Gamma: the full fake-stick practice run (stand-in guests, Secure Boot, the copy icon)

Uses the PR branch until it's merged (`BR=claude/project-thread-nu5rla`), then `main`. Administrator PowerShell.

1. **Practice stick image** (never the real stick):
   `& ([scriptblock]::Create((irm https://raw.githubusercontent.com/xegio/donkeybox/$BR/dist/donkeybox.ps1))) -TargetImage $env:LOCALAPPDATA\DonkeyBox\test\sb-practice.vhd -Yes -NoReboot`
2. **Practice VM, stand-in guests, Secure Boot test on:**
   `& ([scriptblock]::Create((irm https://raw.githubusercontent.com/xegio/donkeybox/$BR/windows/test-vm.ps1))) -TargetImage $env:LOCALAPPDATA\DonkeyBox\test\sb-practice.vhd -Guests fake -SecureBootTest -SerialLog $env:LOCALAPPDATA\DonkeyBox\test\sb-serial.log`
   The conf on the image gets `TEST_MODE=yes`, `TEST_GUESTS=fake`, `SB_MOK=yes`; a blank 1 GB old-drive disk is attached.
3. **Wait for the install** (live session → Ubuntu → stand-in Windows → stand-in macOS → launcher → picker →
   "Secure Boot signing"). PASS: serial log has `RESULT windows PASS` and `RESULT macos PASS`; `donkeybox.log` has
   "rEFInd signed with this laptop's own key" and "Secure Boot key queued".
4. **Restart → blue key screen.** Within 10 seconds press a key (in the VirtualBox window, or
   `VBoxManage controlvm donkeybox-test keyboardputscancode 1c 9c`), then Enroll MOK → Continue → Yes → password
   `donkeybox` → Reboot. Screenshot it (`VBoxManage controlvm donkeybox-test screenshotpng mok.png`).
   PASS: rEFInd's icon picker comes up (screenshot), Ubuntu starts; `sudo donkeybox-secureboot status` says `key enrolled`.
5. **Windows and macOS entries, Secure Boot still off:** pick each icon. PASS: the stand-in runs and powers off;
   in Ubuntu, `sudo bash /opt/donkeybox/tests/secureboot-vm/guest-stage.sh status` shows
   "unlocked by: TPM + boot PIN (practice run: typed by the launcher)" for both.
6. **Secure Boot on:** `... test-vm.ps1 -SecureBoot on` (powers the VM off, enrolls Microsoft's keys once, switches it on,
   starts it). PASS: the picker comes up (screenshot), Ubuntu starts, `mokutil --sb-state` says enabled,
   `donkeybox-secureboot status` says `tpm-win matches` and `tpm-mac matches` (the re-seal ran by itself, practice PIN),
   `/var/log/donkeybox-secureboot.log` has "re-sealed to this start's PCR 7".
7. **Windows and macOS entries with Secure Boot on:** as in step 5. PASS: both unlock by "TPM + boot PIN".
   This is the line that proves the re-seal from Ubuntu fits the launcher's boot path.
8. **Copy from old drive:** in Ubuntu over SSH (`ssh -p 2222 beast@127.0.0.1`):
   `sudo bash /opt/donkeybox/tests/secureboot-vm/guest-stage.sh olddrive` (formats the blank 1 GB disk as NTFS with a test
   copy plan), then double-click **Copy from old drive** on the desktop in the VirtualBox window (or
   `DISPLAY=:0 gio launch ~/Desktop/donkeybox-ssd-copy.desktop`). Press Enter three times. PASS: the terminal says
   REHEARSAL, lists the plan's files with sizes and dates, ends with no errors, and nothing was written (`~/claude_work`
   absent or unchanged). Screenshot it.
9. **Back to off (optional):** `-SecureBoot off`: Ubuntu re-seals again at its next start; everything still boots.

Delete the practice VM afterwards with `-Remove` (standing permission for old test VMs). The real stick is never touched.
