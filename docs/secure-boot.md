# Secure Boot: what works, what's left

Status Dec 22, 2026. DonkeyBox still asks for Secure Boot **off** (the preflight warns). This note says how close it
is to working with Secure Boot **on**, what was tested, and what's left.

## Tested in a Secure Boot VM (QEMU + OVMF with Microsoft's keys, Secure Boot enabled)

| Boot chain | Result |
|---|---|
| Ubuntu's shim → Ubuntu's **signed** GRUB, in a folder other than `/EFI/ubuntu`, with a `grub.cfg` next to it | Works. The signed GRUB reads the `grub.cfg` in its own folder first (`fw_path`), before `/EFI/ubuntu/grub.cfg` |
| ...that `grub.cfg` booting Ubuntu's signed kernel from a `DBXLAUNCH` partition | Works: `secureboot: Secure boot enabled`, kernel lockdown on |
| Ubuntu's shim → a `grub-mkstandalone` GRUB (what DonkeyBox built until now) | **Refused**: `Verification failed: (0x1A) Security Violation` |
| rEFInd signed with our own test key (key added to the firmware's allowed list) → the Windows entry: shim → signed GRUB → kernel | Works end to end: rEFInd's menu, then `Starting shimx64.efi`, the entry's `grub.cfg`, `Secure boot enabled` |

Versions: shim-signed 1.58 (shim 15.8), grub-efi-amd64-signed 1.202.5+2.12-1ubuntu7.3, linux-image 6.8.0-163-generic.

## Changed (this branch)

- The Windows and macOS boot entries (`/EFI/donkeybox-windows`, `/EFI/donkeybox-macos`) now hold copies of Ubuntu's
  shim, signed GRUB and MokManager, plus a plain `grub.cfg`. No GRUB of our own. The fallback (no signed GRUB on the
  machine) is the old `grub-mkstandalone` GRUB, with a warning.
- `donkeybox-bootcopy` runs after every apt run (`/etc/apt/apt.conf.d/99donkeybox-bootcopy`) and refreshes those
  copies when Ubuntu updates its shim or GRUB. Without it, a Secure Boot revocation (SBAT/dbx update) could block an
  old copy and leave Windows and macOS unbootable while Ubuntu still boots. That risk existed before too: the shim
  copy was never refreshed.

With Secure Boot off this behaves as before (same loaders, just signed).

## Still in the way of Secure Boot on

1. **rEFInd (the icon picker)** is not signed by Microsoft or Canonical. Two ways:
   - Sign it with our own key: `refind-install --shim /boot/efi/EFI/ubuntu/shimx64.efi --localkeys`, then enroll
     the key once with `mokutil --import` (a blue MokManager screen at the next boot asks for a one-time password:
     a hands-on step).
     The VM test above shows a signed rEFInd hands off to the entries fine. It put the key in the firmware's own
     list instead of MOK; on the laptop the MOK route is the normal one (shim loads rEFInd, shim trusts the MOK key).
   - Or, with Secure Boot on, use GRUB's menu instead (`BOOT_PICKER=grub`): no key to enroll, but no icons.
2. **TPM unlock (PCR 7).** PCR 7 records the Secure Boot state and which keys approved each loader. Turning Secure
   Boot on changes it, so the VM volumes must be re-sealed to the TPM afterwards (the passphrase still works).
   A MOK-signed rEFInd adds its own key to PCR 7 as well. Re-sealing should happen from the same boot path that
   later unlocks (the launcher).
3. **Kernel lockdown** in the launcher and in Ubuntu: unsigned kernel modules don't load. The launcher uses only
   Ubuntu's own modules, so QEMU/KVM is fine. A self-built VirtualBox (the HDA patch test) would need its modules
   signed with a MOK key (DKMS sets this up and asks for a one-time password).

## Not tested yet

- The real laptop's firmware (ThinkPad) with these entries.
- rEFInd with `--localkeys` and a real MOK enrollment under Secure Boot (the hand-off itself is tested).
- Re-sealing the TPM after turning Secure Boot on.
