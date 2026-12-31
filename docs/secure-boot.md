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

At the next Ubuntu start, the start screen asks for your **boot PIN once** (twice, to catch a typo). That re-seals the
Windows/macOS unlock to the TPM for Secure Boot on. Press Enter to skip: Windows/macOS then ask for their recovery
passphrase until you type the PIN at a later Ubuntu start (or `sudo donkeybox-secureboot reseal`). A desktop note says
what happened. Practice runs type the PIN themselves.

## What DonkeyBox does (p_secureboot, after the boot picker)

| Piece | How |
|---|---|
| Signing key | `donkeybox-secureboot` makes this laptop's own key (RSA 2048, code signing; unlike Ubuntu's own MOK it is not marked "kernel modules only", which shim would refuse for rEFInd) in `/etc/donkeybox/keys/secureboot` on the **encrypted** Ubuntu partition, root only. Never on the EFI partition, the stick or in the repo |
| rEFInd | Ubuntu's shim (signed by Microsoft) and MokManager go into `/EFI/refind`; rEFInd is signed with the key and sits there as shim's `grubx64.efi`; its drivers are signed too. The firmware's boot entry "DonkeyBox" points at that shim; rEFInd's old direct entry is removed; Ubuntu's own entry stays right behind it as a fallback |
| Key enrollment | `mokutil --import` with a password hash (no typing), so shim trusts rEFInd once the blue screen is confirmed |
| Updates | the apt hook (`donkeybox-bootcopy`, after every apt run) keeps the shim copies in step with Ubuntu's and signs a new rEFInd from apt again |
| TPM re-seal | `donkeybox-secureboot.service` at every Ubuntu start, before the login screen: it works out the TPM policy from the PCRs as they are now and compares it with the one each VM volume is sealed to (no unseal, no PIN needed to check). Changed (Secure Boot on/off, a new key, a firmware update)? It re-seals the TPM slot with the key file, asking for the boot PIN once. Only the TPM slot is replaced; the key file and **recovery passphrase** slots are never touched |
| Status | `donkeybox --check` on the installed system, or `sudo donkeybox-secureboot status` |

The Windows/macOS entries and both kernels (Ubuntu's and the launcher's) are Ubuntu's own signed shim, GRUB and kernel:
they need no key of ours. So the key only ever signs rEFInd.

## Safe if anything fails

- With Secure Boot **off** nothing changes: shim loads rEFInd unchecked, everything starts as before.
- Signing fails, or the key isn't confirmed: rEFInd stays as it was; keep Secure Boot off. With Secure Boot on and
  rEFInd refused, the firmware falls through to Ubuntu's own entry (or pick Ubuntu in the F12 menu).
- TPM re-seal skipped or failed: Windows/macOS ask for their recovery passphrase. Nothing is lost.
- Settings: `SB_MOK=auto` (yes on a real install, no in practice runs) | `yes` | `no`; `SB_MOK_PASSWORD`.

## Tested

@@RESULTS@@

## Still open

- The real ThinkPad's firmware (Lenovo's Secure Boot screens, the 3rd Party UEFI CA switch, how it orders boot entries).
- A self-built VirtualBox (the HDA patch test) needs its kernel modules signed under Secure Boot: DKMS can use the same
  MOK route (it asks for its own one-time password).
