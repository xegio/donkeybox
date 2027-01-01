# Secure Boot: automated

Status Dec 31, 2026. Install with Secure Boot **off** (as before). After the install, turning it **on** is automated:
you flip the switch in the BIOS and confirm DonkeyBox's key once on a blue screen. Everything else happens by itself.

## What you do (two things, once)

1. **Confirm the key (blue screen).** At the first restart after the install, shim's MokManager shows a blue screen:
   press any key (it waits 10 seconds), then **Enroll MOK → Continue → Yes**, type the password **donkeybox**
   (`SB_MOK_PASSWORD`), then **Reboot**. Missed it? It comes back at the next start (3 tries), or run
   `sudo donkeybox-secureboot enroll` and restart.
2. **Turn Secure Boot on.** F1 at power-on → Security → Secure Boot → **On**. On this ThinkPad also set
   **Allow Microsoft 3rd Party UEFI CA → On** (Ubuntu's shim is signed by that CA; Secured-core ThinkPads ship with it
   off). Save and restart.

Nothing else to type: the install keeps your boot PIN root-only on the encrypted Ubuntu partition, next to the VM key
files (which already open the VM volumes outright, so this adds no new way in). Whenever PCR 7 changes (the shim
DonkeyBox puts in front of rEFInd, Secure Boot on or off, a firmware update), the start-up service re-seals the
Windows/macOS TPM unlock with it by itself and leaves a desktop note. Rather not keep it? Set `SB_RESEAL_PIN=ask` in
`/etc/donkeybox/donkeybox.conf`: the kept PIN is removed at the next start, and after each such change the start screen
asks for it once (twice, to catch a typo; Enter skips, and Windows/macOS then ask for their recovery passphrase until
you type it at a later start or run `sudo donkeybox-secureboot reseal`). Practice runs type the PIN themselves.

## What DonkeyBox does (p_secureboot, after the boot picker)

| Piece | How |
|---|---|
| Signing key | `donkeybox-secureboot` makes this laptop's own key (RSA 2048, code signing; unlike Ubuntu's own MOK it is not marked "kernel modules only", which shim would refuse for rEFInd) in `/etc/donkeybox/keys/secureboot` on the **encrypted** Ubuntu partition, root only. Never on the EFI partition, the stick or in the repo |
| rEFInd | Ubuntu's shim (signed by Microsoft) and MokManager go into `/EFI/refind`; rEFInd is signed with the key and sits there as shim's `grubx64.efi`; its drivers are signed too. The firmware's boot entry "DonkeyBox" points at that shim; rEFInd's old direct entry is removed; Ubuntu's own entry stays right behind it as a fallback |
| Key enrollment | `mokutil --import` with a password hash (no typing), so shim trusts rEFInd once the blue screen is confirmed |
| Updates | the apt hook (`donkeybox-bootcopy`, after every apt run) keeps the shim copies in step with Ubuntu's and signs a new rEFInd from apt again |
| TPM re-seal | `donkeybox-secureboot.service` at every Ubuntu start, before the login screen: it works out the TPM policy from the PCRs as they are now and compares it with the one each VM volume is sealed to (no unseal, no PIN needed to check). Changed (Secure Boot on/off, a new key, a firmware update)? It re-seals the TPM slot with the key file and the kept boot PIN (`SB_RESEAL_PIN=ask`: asks for it once). Only the TPM slot is replaced; the key file and **recovery passphrase** slots are never touched |
| Only through the picker | The Windows/macOS entries start firmware → rEFInd's shim → rEFInd, so the service re-seals only on an Ubuntu start that came the same way (the firmware's BootCurrent is the DonkeyBox entry). An Ubuntu start that skipped the picker (rEFInd refused, F12, a changed BIOS boot order) measures a different PCR 7: the service then restarts once through the picker by itself, before the login screen, and seals there. Never twice in a row |
| Status | `donkeybox --check` on the installed system, or `sudo donkeybox-secureboot status` |

The Windows/macOS entries and both kernels (Ubuntu's and the launcher's) are Ubuntu's own signed shim, GRUB and kernel:
they need no key of ours. So the key only ever signs rEFInd.

## Safe if anything fails

- With Secure Boot **off** nothing changes: shim loads rEFInd unchecked, everything starts as before.
- Signing fails, or the key isn't confirmed: rEFInd stays as it was; keep Secure Boot off. With Secure Boot on and
  rEFInd refused, the firmware falls through to Ubuntu's own entry (or pick Ubuntu in the F12 menu).
- TPM re-seal skipped or failed: Windows/macOS ask for their recovery passphrase. Nothing is lost.
- Settings: `SB_MOK=auto` (yes on a real install, no in practice runs) | `yes` | `no`; `SB_MOK_PASSWORD`; `SB_RESEAL_PIN=keep` | `ask`.

## Tested

Cloud practice rig, Dec 31 2026 (`tests/secureboot-vm/`): QEMU with Microsoft-key OVMF (like a real laptop's
firmware) and a software TPM, running DonkeyBox's own install steps with busybox stand-ins for Windows and macOS.
Screenshots in [media/secureboot](media/secureboot/).

| What | Where | Result |
|---|---|---|
| Install steps: VM volumes (LUKS2 + LVM, TPM + boot PIN), launcher, boot menu, rEFInd picker, signing, desktop icon | cloud rig | PASS |
| Blue key screen (MokManager): Enroll MOK, Continue, Yes, password, Reboot | cloud rig | PASS (`mok-*.png`) |
| Secure Boot off: picker, Ubuntu, Windows and macOS entries; launcher unlocks each volume by TPM + boot PIN | cloud rig | PASS |
| First start after the install re-seals the TPM unlock by itself (shim in front of rEFInd changes PCR 7 even with Secure Boot off) | cloud rig | PASS |
| Secure Boot **on**: shim refused rEFInd ("Verification failed: (0x1A) Security Violation") | cloud rig | FOUND, FIXED: rEFInd had no SBAT section, and the key was marked kernel-modules-only. Signing now adds the section and makes a proper key; an older key is replaced and the blue screen asks once more (`before-sbat-fix-refused.png`) |
| Secure Boot on after the fix: picker, Ubuntu, service re-seals both volumes, status all "matches" | cloud rig | PASS (`picker-sb-on.png`) |
| Gamma practice run (VirtualBox, PR 16 + 15): all steps passed except the first start after Secure Boot went on: Windows asked for its recovery passphrase | Gamma | FOUND, FIXED: signing had failed (no objcopy, binutils now installed), so the firmware skipped rEFInd and Ubuntu sealed to its own boot path. Now the service seals only from a start through the picker and otherwise restarts once through it; checked in the cloud rig by starting Ubuntu past the picker on purpose (restart, then seal matches). Gamma re-test pending |
| Secure Boot on: Windows and macOS entries; launcher unlocks by TPM + boot PIN with the seal Ubuntu made | cloud rig | PASS (`windows-entry-sb-on.png`) |
| Stand-in Windows install inside the launcher | cloud rig | PASS (slow: no KVM in the cloud); macOS stand-in started, not waited out |
| Full practice stick in VirtualBox: stand-ins installed by the real install, Secure Boot on, then the "Copy from old drive" icon click (rehearsal) | Gamma | PASS (Dec 31) apart from the first-start issue above |
| The real ThinkPad | laptop | NOT RUN YET |

Seen on the way and fixed: the picked icon had no highlight at start-up. rEFInd's touch mode (`enable_touch`) hides it until a
key is pressed; touch is now off by default (`BOOT_TOUCH=yes` brings it back).

## Still open

- The real ThinkPad's firmware (Lenovo's Secure Boot screens, the 3rd Party UEFI CA switch, how it orders boot entries).
- A self-built VirtualBox (the HDA patch test) needs its kernel modules signed under Secure Boot: DKMS can use the same
  MOK route (it asks for its own one-time password).
