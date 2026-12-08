# Genesis plan (draft for Beast's review)

Entry point is the factory Windows on a new laptop: run `genesis.ps1` (Stage 0), and it hands off to
`genesis.sh` in the Ubuntu live session, which wipes the SSD and does the rest. Every phase is resumable
(state file on the SSD), asks before anything destructive, and shows a live progress bar
(color, percent, GiB, EMA-smoothed ETA). Nothing large ever lands on the stick.

## Stage 0 – From factory Windows (`windows/genesis.ps1`, nothing destructive)
- Check the hardware, and save the MSDM table (via GetSystemFirmwareTable) and the OEM key to the stick's private folder. Two copies: this one and the Linux one in Phase 0.
- If BitLocker is on, show the recovery key so it can be saved (only matters if you keep the old disk).
- Use the existing Genesis stick, or build one: download Ubuntu with a progress bar and write the stick.
- Set a one-time boot into the stick and reboot (or tell you which key to press if firmware refuses).

## Phase 0 – Preflight (Ubuntu live)
- Confirm AMD P14s, internet, target disk = the 4 TB P310 (by model + serial, typed confirmation before wipe).
- Copy the MSDM table (`/sys/firmware/acpi/tables/MSDM`) to the stick's private folder and show the key once. Never committed.

## Phase 1 – Partition the SSD (DESTRUCTIVE, asks first)
- Create the final GPT layout from the design doc (ESP, /boot, launcher A/B, Ubuntu, Windows, macOS, exchange).
- **Staging = the future exchange partition**, formatted ext4 for now and mounted at `/mnt/staging`.
  At the end it is reformatted exFAT as the exchange partition, so nothing needs deleting or growing.
  (Alternative: a temporary partition at the end that gets deleted and Ubuntu grown. Your call.)

## Phase 2 – Downloads into staging (live progress)
- Latest Ubuntu 24.04.x ISO + SHA256 check; latest stable virtio-win.iso.
- Windows 11 ISO: opens Firefox on Microsoft's download page, waits for the file to appear in staging (links expire, so guided).
- Opens the unattended-XML generator from the link inside the sample XML (your options pre-selected, edition = Firmware, no key), so you can tweak and save a new XML.
- The script then re-inserts the VM disk layout, asks for the account password, and refuses any XML that contains a product key.
- Optional: macOS (last Intel-era version) via the OSX-KVM fetch.

## Phase 3 – Build the unattended Windows ISO (in staging)
- Split install.wim under 4 GB, autounattend.xml at root, virtio drivers in `$WinPEDriver$`, BIOS + UEFI boot (xorriso).
- XML is checked: refuses to build if it contains a product key.

## Phase 4 – Install Ubuntu to the SSD
- Ubuntu installer (autoinstall where possible) into the pre-made LUKS2 Ubuntu partition. Reboot.

## Phase 5 – After first boot (same script, resumes)
- Install QEMU/KVM, OVMF, swtpm. Create VM volumes (LUKS2 > LVM disk + state).
- Windows VM: `-acpitable file=MSDM`, Lenovo SMBIOS values, swtpm, OVMF; boots the built ISO unattended.
- Optional macOS VM.

## Phase 6 – Cleanup
- Copy finished ISOs you want to keep to the stick (or not), reformat staging as exFAT exchange.

## Open questions for you
1. Staging as the future exchange partition (recommended) or a temporary one that gets deleted?
2. Ubuntu install: fully automatic (autoinstall) or the normal installer with the script pre-filling choices?
3. macOS in v1, or later?
