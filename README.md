# Genesis

**Turns a brand-new laptop into the best laptop ever.** One command on the factory Windows, and the machine
rebuilds itself into a multi-boot virtualization setup:

- **Ubuntu** on an encrypted partition (LUKS2) as the main desktop and build bench.
- **Windows 11** as a VM, activated with the laptop's own OEM key, read from the firmware (MSDM table) and handed
  to the VM along with the laptop's real SMBIOS identity, a virtual TPM and Secure Boot.
- **macOS** as a VM (OSX-KVM).
- Each VM on its own encrypted volume, plus a shared exFAT exchange partition.
- Live progress everywhere: colored bars, GiB, smoothed ETAs, and a dashboard you can watch from your phone.

The same command is the disaster-recovery plan: new laptop in, same setup out.

### Dependencies
- A ThinkPad P14s Gen 6 AMD with a 4 TB SSD (that's what it's built and sized for; other machines at your own risk).
- Internet, a USB stick (16 GB+), and a Windows 11 ISO download from Microsoft (guided).
- **A Donkey Kong ROM (`dkong.zip`).** Hard dependency. Genesis plays Donkey Kong (MAME) while it downloads,
  and refuses to run without it. Bring your own; no ROMs are shipped here.

### Start
Open PowerShell **as Administrator** on the new laptop and paste:

```powershell
irm https://raw.githubusercontent.com/xegio/genesis/main/dist/genesis.ps1 | iex
```

> ⚠️ **It wipes the laptop's SSD** (after you type `ERASE`), and the Windows answer file in here wipes
> disk 0 of whatever it boots on. It's meant only for the Windows VM it builds.

> **0.1.0-alpha: NOTHING HAS RUN ON THE REAL LAPTOP YET.** Untested: the Windows stick builder,
> booting the FAT32 stick, partitioning, the Ubuntu autoinstall, both VM installs, MSDM key
> injection, cleanup. The progress meter and the XML tool are the only parts exercised so far.

## What happens
1. **On the new laptop's factory Windows**, run the command above (or download `dist/genesis.ps1` and run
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
