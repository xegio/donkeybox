# Genesis

Laptop bootstrap for the multi-boot virtualization architecture.

Takes a ThinkPad P14s Gen 6 AMD with a blank 4 TB Crucial P310 to: Ubuntu (LUKS2), a Windows 11 VM
(OEM key from the laptop's firmware) and a macOS VM, each on its own encrypted volume, plus a shared
exFAT exchange partition. The same kit is the disaster-recovery path.

> **0.1.0-alpha: NOTHING HAS RUN ON THE REAL LAPTOP YET.** Untested: the Windows stick builder,
> booting the FAT32 stick, partitioning, the Ubuntu autoinstall, both VM installs, MSDM key
> injection, cleanup. The progress meter and the XML tool are the only parts exercised so far.

## How to run
1. **On the new laptop's factory Windows**, open PowerShell as Administrator and paste:
   `irm https://raw.githubusercontent.com/xegio/genesis/main/dist/genesis.ps1 | iex`
   (works only while the repo is public; otherwise download `dist/genesis.ps1` and run it with
   `powershell -ExecutionPolicy Bypass -File .\genesis.ps1`).
   A file chooser asks for your `dkong.zip`; no ROM, no Genesis. It downloads Ubuntu 24.04.x (checksum
   verified), builds a blank stick (16 GB+) into the live stick with the kit and ROM on it, and reboots into it.
2. **In the Ubuntu live session:** open a terminal and run `sudo /cdrom/genesis/scripts/genesis.sh`.
   It saves the firmware key, wipes the SSD (asks you to type ERASE), downloads everything to a
   staging partition on the SSD while you play Donkey Kong, builds the unattended Windows ISO and installs Ubuntu.
3. **After the reboot:** log in and Genesis reopens by itself to build the Windows and macOS VMs,
   then deletes staging and creates the exchange partition.

Live progress is on screen and on a phone dashboard at `http://<laptop-ip>:8080/`.
Run it again at any point and it resumes where it stopped.

## Layout
- `dist/genesis.ps1` – the one file Windows needs: Stage 0 with the whole kit embedded (built by `tools/bundle.sh` from `windows/genesis.ps1`; the repo is private, so nothing is downloaded from GitHub)
- `scripts/genesis.sh` – everything else (live session, then installed Ubuntu)
- `scripts/lib/ui.sh` – progress meter (bar, %, GiB, EMA-smoothed ETA) and phone dashboard
- `scripts/prep_xml.py` – checks the unattended XML: refuses product keys, adds the VM disk layout, fills the password
- `scripts/vm/run-windows.sh`, `run-macos.sh` – the VM definitions (also meant for the launcher later)
- `windows/autounattend.sample.xml` – **VM ONLY: wipes disk 0.** No key, no password; its top comment is the generator link with your options
- `windows/disk-layout.fragment.xml` – the disk-0 layout re-inserted into any regenerated XML
- `docs/PLAN.md`, `RELEASE-NOTES.md`, `VERSION`

## Never committed
MSDM tables, product keys, ROMs, ISOs and WIMs are blocked by `.gitignore`. Keep it that way.
