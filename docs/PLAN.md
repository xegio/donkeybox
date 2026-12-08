# DonkeyBox plan (v0.1 alpha)

Entry point is the factory Windows on a new laptop: run `donkeybox.ps1` (Stage 0), and it hands off to
`donkeybox.sh` in the Ubuntu live session, which wipes the SSD and does the rest. Every phase is resumable
(state file on the SSD), asks before anything destructive, and shows a live progress bar
(color, percent, GiB, EMA-smoothed ETA). Nothing large ever lands on the stick.

## Stage 0 – From factory Windows (`windows/donkeybox.ps1`, dumb on purpose)
- Download Ubuntu (progress bar) and write the DonkeyBox stick, or skip if you already have one.
- Set a one-time boot into the stick and reboot (or tell you which key to press if firmware refuses).
- That's it. The key, MSDM and everything else happen in the live session.

## Phase 0 – Preflight (Ubuntu live)
- Confirm AMD P14s, internet, target disk = the 4 TB P310 (by model + serial, typed confirmation before wipe).
- Read the MSDM table (`/sys/firmware/acpi/tables/MSDM`; it lives in firmware, so wiping the SSD doesn't touch it), save a copy to the stick's private folder, show the key once. Never committed.

## Phase 1 – Partition the SSD (DESTRUCTIVE, asks first)
- Create the final GPT layout from the design doc (ESP, /boot, launcher A/B, Ubuntu, Windows, macOS, exchange).
- **Staging** = a temporary ext4 partition in the last chunk of the disk, mounted at `/mnt/staging`.
  Holds downloads, the built Windows ISO, virtio-win and the macOS image (20–30 GB+). The VM installs
  attach their install media straight from it.

## Phase 2 – Downloads into staging (live progress, Donkey Kong mandatory)
- MAME starts Donkey Kong from `donkeybox/roms/dkong.zip` on the stick while everything downloads.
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

## Phase 5a – AI workbench (first boot)
- Lemonade (GPU + NPU), Ollama (Vulkan), Open WebUI on :3000, starter models from `donkeybox.conf`, iGPU GTT 48 GiB.

## Phase 5 – After first boot (same script, resumes)
- Install QEMU/KVM, OVMF, swtpm. Create VM volumes (LUKS2 > LVM disk + state).
- Windows VM: `-acpitable file=MSDM`, Lenovo SMBIOS values, swtpm, OVMF; boots the built ISO unattended.
- Optional macOS VM.

## Phase 6 – Cleanup
- After both VMs are installed: delete the staging partition and create a fresh, empty exFAT exchange
  partition in its place (exchange is empty at that point anyway, and exFAT can't be grown in place).

## Decisions (Beast, 2026-12-08)
1. Staging is a temporary partition, deleted at the end.
2. macOS VM is in v1.
3. AI stack: Lemonade + Ollama + Open WebUI, loaded with models (Beast: "load it up").
4. Ubuntu install: autoinstall, asking only for the disk passphrase, user and password (default, say if you want the normal installer).
5. First real run is a clean test from scratch, not reusing the current recovery stick.
