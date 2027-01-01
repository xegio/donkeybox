# Install day: the plan, and the way back

Gap analysis item 11 (Dec 31). One page for the day the 4 TB drive goes in. Written Jan 1, 2027. Nothing here has
been done yet: it is the plan. The rehearsal (item 1) follows the same page, with a USB drive as the target.

## Before the day (at the laptop, about 30 minutes)

1. **BitLocker recovery key off the laptop.** Factory Windows very likely has BitLocker (device encryption) on, and
   changing Secure Boot or other firmware settings can make it ask for the recovery key. In Windows:
   `manage-bde -protectors -get C:` (admin), or account.microsoft.com/devices/recoverykey. Write the 48 digits down
   or save them on the Mac. Without it, a firmware change can lock the old Windows out.
2. **Laptop odometer report** saved (already done Dec 20, serial PF5V43NH).
3. **Bare-metal CPU stress test** (Beast's hard rule: the very last step before the swap). Where it runs, which
   tool, how long and what counts as a pass are still to be written down: do that before the day.
4. **Vector load stopped so it resumes.** Every session on the real laptop shuts Windows down. Stop the load at a
   checkpoint, note the chunk count, and check it says "resumes" (never restart). Beast's word needed to pause it.
5. **Stick rebuilt from main**, after copying the stick's key table (`msdm.bin`) off it. Stick settings
   (`donkeybox.conf` in the stick's root): `TIMEZONE=America/Phoenix`, `TARGET_SERIAL=<the 4 TB drive's serial>`.
   Read-back against the checksums passes.
6. **Old drive fully shut down** before it is pulled: Windows Start > Power > Shut down while holding Shift (a full
   shutdown, not Fast Startup's hibernation), so the "Copy from old drive" step can open it cleanly.

## Firmware settings (F1 at the Lenovo logo)

| Setting | For the install | Why |
|---|---|---|
| Boot mode | UEFI only | DonkeyBox needs UEFI |
| Virtualization (AMD-V / SVM) | On | the VMs |
| IOMMU / Kernel DMA protection | On (check the name on this BIOS) | handing the Radeon and USB devices to Windows |
| Secure Boot | **Off** | DonkeyBox signs its boot files near the end; turn it on afterwards (the key is confirmed once on a blue screen, password `donkeybox`) |
| TPM (Security Chip) | On, TPM 2.0 | automatic unlock of the Windows and macOS volumes with the boot PIN |
| Boot order | leave as found | DonkeyBox adds its own entry; the F12 menu picks the stick |

Write down every setting changed, with its old value, so it can be put back.

## The day

1. Laptop off, charger in. Old drive out (keep it safe and **unplugged for the whole install**). 4 TB drive in.
2. Stick in, F12, pick the stick. `sudo donkeybox --check` first: every line PASS or an understood WARN.
3. Run the install. Sizes screen (item 4, being built): Windows 250 GB, macOS 250 GB, shared 500 GB, Ubuntu the rest (change if wanted).
4. macOS needs Beast for five steps; everything else runs alone. Time it against the 2-hour target.
5. After the install: boot PIN at the Windows and macOS icons, internet in both, the hardware check.
6. Secure Boot on (F1), confirm the key on the blue screen, check all three icons still start.
7. Old drive in the NVMe enclosure, plug it in, click "Copy from old drive". It opens the old drive read-only.
8. Resume the vector load (once the ported scripts are in, item 15).

## The way back

If anything goes wrong at any point: power off, take the 4 TB drive out, put the old drive back in. The laptop
starts exactly as it does today, because nothing was written to the old drive (it was unplugged, and the copy only
reads it). If BitLocker asks for its key after a firmware change, type the recovery key from step 1 and put the
changed firmware settings back to their written-down old values.

## The rehearsal (item 1): the same day, onto a USB drive first

Start the stick with `donkeybox --rehearsal` (or `REHEARSAL=yes` in the stick's `donkeybox.conf`). The target must
be a USB drive: the new 4 TB drive in its enclosure, or any spare one. An internal disk is refused, whatever is
typed. The old drive stays inside, untouched. Before partitioning, DonkeyBox saves the firmware's boot list; at the
end it puts the boot order back as found, so the laptop starts factory Windows again, and F12 > DonkeyBox starts
the USB drive. The battery charge limit is skipped (it lives in the laptop's firmware). When the rehearsal is over,
`sudo donkeybox-bootlist restore /var/lib/donkeybox/bootlist.before --drop-new` (from the rehearsal drive's Ubuntu)
also deletes its boot entries. Two things stay in the firmware: a Secure Boot key confirmed on the blue screen
(harmless; `mokutil --delete` takes it out with one more blue screen), and the TPM's standard storage key, which
Windows shares. Pass: the checks under "The day", and factory Windows starts normally afterwards.

## What this page can't promise

That the Radeon lights the built-in screen, that Windows activates, or how long macOS takes. The rehearsal
(item 1) finds those out first, on a USB drive, with the old drive still inside and untouched.
