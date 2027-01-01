<h1 align="center">DonkeyBox</h1>

<p align="center"><b>Set up a new laptop once: Ubuntu as the main system, Windows 11 and macOS as virtual machines,
and a USB stick that can rebuild the whole thing.</b></p>

<p align="center">
  <img alt="Ubuntu 24.04" src="https://img.shields.io/badge/Ubuntu-24.04_LTS-E95420?style=flat-square&logo=ubuntu&logoColor=white">
  <img alt="Windows 11 VM" src="https://img.shields.io/badge/Windows_11-VM-0078D4?style=flat-square">
  <img alt="macOS VM" src="https://img.shields.io/badge/macOS-VM-000000?style=flat-square&logo=apple&logoColor=white">
  <img alt="QEMU/KVM" src="https://img.shields.io/badge/QEMU-KVM-FF6600?style=flat-square&logo=qemu&logoColor=white">
  <img alt="LUKS2" src="https://img.shields.io/badge/LUKS2-encrypted-2E7D32?style=flat-square">
  <img alt="Status alpha" src="https://img.shields.io/badge/status-0.4.0--alpha_(VM--tested)-yellow?style=flat-square">
</p>

> [!CAUTION]
> **DonkeyBox erases the entire disk it installs to.** Everything on it is gone, no undo.
> It's **alpha**: so far it has only run in VirtualBox practice runs, and it was built around one laptop
> (ThinkPad P14s Gen 6 AMD). Don't run it on a computer whose data you want to keep. Try the
> [practice run](#practice-run) first.

<p align="center">
  <img alt="The DonkeyBox window: Donkey Kong on the left, install progress and the live log on the right" src="docs/media/donkeybox-window.png" width="900">
</p>
<p align="center"><sub>The DonkeyBox window during a practice run: Donkey Kong on the left, the current step, its
progress bar and the live log on the right. The real terminal slides up when DonkeyBox needs you to type.</sub></p>

## What it does
You run one command on a new laptop's factory Windows. DonkeyBox builds a USB stick, reboots into it, and from
there turns the laptop into:

- **Ubuntu 24.04** on an encrypted partition, as the everyday system.
- **Windows 11** in a VM, using the laptop's own Windows license (the OEM key read from the firmware).
- **macOS** in a VM (OSX-KVM).
- A **power-on picker** with three icons. Ubuntu boots normally; Windows and macOS boot a tiny read-only Linux
  launcher that unlocks that OS's encrypted volume with the TPM and runs it full-screen in a VM, so it feels like
  a multi-boot laptop. You can also run the same VMs in a window from the Ubuntu desktop.
- Extras you can switch off in `donkeybox.conf`: a local AI workbench (Ollama, Open WebUI, and Lemonade on AMD),
  Claude Code and the Claude desktop app on all three systems, and a battery charge limit.

The stick keeps everything the install needs (Ubuntu, the Windows ISO, the macOS installer, VirtIO drivers,
packages), checked against SHA256 sums, so the laptop itself can be set up with no network at all. Keep the
stick, and a lost, broken or replacement laptop can be rebuilt the same way. Your own files need their own backup;
the system doesn't.

## Why
Classic triple-boot is fragile: several bootloaders, Windows updates overwriting GRUB, BitLocker and Secure Boot
trouble, and partitions you're afraid to touch. And setting it up by hand takes days.

DonkeyBox keeps one Linux system underneath and runs Windows and macOS on top of it. One partition table it
owns, each OS on its own LUKS2 volume, Windows can't see Ubuntu's drive, and a shared exFAT partition moves files
between them. Everything is written down as a script, so it can be done again.

## And Donkey Kong
This started as a joke: an install that takes hours should at least let you play Donkey Kong. It stayed.
While DonkeyBox downloads and installs, it runs Donkey Kong (MAME) in an arcade-cabinet window with the install
progress beside it. The real terminal slides up only when you need to type something (like `ERASE` before the disk
is wiped) and slides away again, and web pages such as Microsoft's Windows download page swap in when a step needs
one. The game pauses while you're busy and comes back by itself. **F1** game, **F2** terminal, **F3** web page,
**F4** let other windows on top.

Progress meters in the terminal are girders with a rolling barrel, the step list is an elevator, and there's an
original 8-bit jingle per step. Details in [Donkey Kong, in more detail](#donkey-kong-in-more-detail).

**You need your own Donkey Kong ROM (`dkong.zip`).** None is shipped or linked here, and for now DonkeyBox won't
run without one. See [Getting a ROM](#getting-a-rom).

## Status
**0.4.0-alpha**, with 0.5.0 in progress (see [RELEASE-NOTES.md](RELEASE-NOTES.md)). Everything so far has been
tested in VirtualBox practice runs on the target laptop, not yet on the real hardware.

| Works in practice runs | Not yet proven |
|---|---|
| Windows one-liner builds the stick | Anything on real laptop hardware |
| Partitioning, click-free Ubuntu install | Windows activation in the VM |
| Unattended Windows 11 install in the VM, to the desktop | macOS install end to end without a person (Setup Assistant needs one) |
| Launcher OS, TPM unlock, icon boot picker, cleanup | Secure Boot (must be off for now) |
| All-in-one window and Donkey Kong cabinet | Laptops other than the ThinkPad P14s Gen 6 AMD |

Known issues: [docs/known-issues.md](docs/known-issues.md). Where it stands, decisions and plans: [docs/ROADMAP-AND-DECISIONS.md](docs/ROADMAP-AND-DECISIONS.md).

## Start
You need: the new laptop, a USB stick of 64 GB or more, internet on the machine that builds the stick, and your
`dkong.zip`. Before you boot the stick, go into the firmware setup (F1 at the Lenovo logo on a ThinkPad) and turn
**Secure Boot off** and **virtualization on**: the boot picker's Windows and macOS entries aren't signed yet, and
DonkeyBox stops before wiping anything if virtualization is off. **Theft:** the Ubuntu partition asks its passphrase at
every boot, and the Windows and macOS volumes unlock by TPM **plus a boot PIN** you pick at setup and type each time
you start Windows or macOS (`VM_PIN=yes`, the default). Without the PIN, Secure Boot being off would let anyone who
boots another Linux from USB get the TPM to unlock them; the TPM's own lockout stops PIN guessing. `VM_PIN=no` drops
the PIN (no-login launcher again), which is only safe once Secure Boot is done.

Open PowerShell **as Administrator** on the new laptop and paste:

```powershell
irm https://raw.githubusercontent.com/xegio/donkeybox/main/dist/donkeybox.ps1 | iex
```

**From Linux instead** (an existing DonkeyBox laptop making the next stick, any Ubuntu box, or the DonkeyBox
live session cloning its own stick):

```bash
curl -fsSL https://raw.githubusercontent.com/xegio/donkeybox/main/install.sh | bash
```

> [!WARNING]
> It wipes the laptop's SSD (after you type `ERASE`). The Windows answer file in here wipes disk 0 of whatever it
> boots on, and is meant only for the Windows VM DonkeyBox builds.

### What happens
1. **On the factory Windows:** a file chooser asks for your `dkong.zip`. DonkeyBox downloads everything the install
   needs onto the stick (the Windows 11 ISO through Microsoft's download page, guided), checks it, builds the stick
   and reboots into it.
2. **In the Ubuntu live session:** DonkeyBox starts by itself (if it doesn't, press Ctrl+Alt+T and run
   `sudo /cdrom/donkeybox/scripts/donkeybox.sh`). A short setup menu picks the VMs and extras. It saves the
   firmware key, wipes and partitions the SSD, copies the downloads to a temporary staging partition, builds the
   unattended Windows ISO and installs Ubuntu.
3. **After the reboot:** log in and DonkeyBox carries on: Windows and macOS VMs, launcher and boot picker, Claude,
   the AI workbench, then it deletes staging and creates the exchange partition. The last step is the battery
   charge limit window.

Run it again at any point and it resumes where it stopped. To start over from a blank disk, boot the stick and run
it with `--fresh`. Progress is on screen and on a phone dashboard at `http://<laptop-ip>:8080/`.

Before the real install, boot the stick and run `sudo ./donkeybox/scripts/donkeybox.sh --check`: it lists what is ready
and what isn't (virtualization, Secure Boot, TPM, the disk, the Windows key table, the ROM...) and changes nothing.

<a id="practice-run"></a>
### Practice run (recommended first)
`windows/test-vm.ps1` builds a VirtualBox VM that looks like the laptop (your real Windows key table in its
firmware, Lenovo identity, a large sparse NVMe disk, nested virtualization) and boots your stick in it with
test-sized settings. Build the stick, answer N at the reboot question, then in Administrator PowerShell:

```powershell
irm https://raw.githubusercontent.com/xegio/donkeybox/main/windows/test-vm.ps1 | iex
```

Remove it afterwards with
`& ([scriptblock]::Create((irm https://raw.githubusercontent.com/xegio/donkeybox/main/windows/test-vm.ps1))) -Remove`.

### Switches and logs
Add them after `--` in the Linux one-liner, e.g. `... | bash -s -- -t`: `-t` test run with tiny stand-in guests,
`-T` test run with the real Windows/macOS installers, `-d` trace every command, `-f` start over, `-l URL` send logs
to a Grafana Loki server, `-n` plain terminal instead of the window, `-h` list them all. Test switches only work
inside a VM.

Logs go to a JSON-lines file and the system journal (`journalctl -t donkeybox`). For a Grafana dashboard
(progress, failures, the live log),
`cd tools/logstack && docker compose up -d` on any box with Docker, open `http://<box>:3001`, and run DonkeyBox
with `-l http://<box>:3100`.

## How it works

```mermaid
flowchart LR
  A["Factory Windows<br/>one PowerShell line"] -->|"downloads everything,<br/>builds the stick, reboots"| B["Ubuntu live stick"]
  B -->|"saves firmware key,<br/>wipes + partitions SSD,<br/>installs Ubuntu"| C["Installed Ubuntu"]
  C -->|"Windows + macOS VMs,<br/>launcher, boot picker,<br/>extras, cleanup"| D["Done:<br/>pick an OS at power-on"]
```

```mermaid
flowchart TB
  BM["Boot picker (rEFInd)"] --> U["Ubuntu<br/>LUKS2, your desktop"]
  BM --> LW["Launcher OS<br/>read-only, no login"] --> W["Windows 11 VM<br/>OEM key from firmware, vTPM"]
  BM --> LM["Launcher OS<br/>read-only, no login"] --> M["macOS VM"]
  U -. "same VMs, in a window" .-> W
  U -.-> M
  X[("Shared volume<br/>encrypted, exFAT, all three")]
```

<p align="center"><img alt="Boot picker icons: penguin, Windows, apple" src="docs/media/boot-picker-icons.png" width="600"></p>
<p align="center"><sub>Power-on: three icons, 5 seconds, Ubuntu by default (rEFInd with DonkeyBox's own icons).
<code>BOOT_PICKER=grub</code> keeps a plain GRUB menu instead.</sub></p>

**Disk layout** (one SSD): EFI · /boot · launcher A · launcher B (spare) · Ubuntu (LUKS2, takes the rest) · one pool
(LVM) holding the Windows volume, the macOS volume and the shared volume, each LUKS2 on its own. The shared volume
(exFAT inside) is open whenever a guest starts from the boot picker, with nothing typed, and at /srv/shared in Ubuntu.
During the install a staging partition holds the downloads; at the end its space joins the pool as room to grow.
Defaults: Windows 250 GiB, macOS 250 GiB, shared 500 GiB; a small sizing screen at install time changes them.

## What you get
- **Ubuntu** on LUKS2 as the main desktop.
- **Windows 11 VM** with the laptop's OEM key from the firmware (MSDM table) and its real SMBIOS identity, a virtual
  TPM and Secure Boot firmware. It doesn't activate by itself unless `WIN_AUTO_ACTIVATE=yes`.
- **macOS VM** (Tahoe by default, Sequoia optional).
- **Wi-Fi in the launcher:** Ubuntu's saved Wi-Fi networks are copied onto each VM's encrypted volume, so Windows
  and macOS booted from the picker are online on a Wi-Fi-only laptop.
- **AI workbench** (`ENABLE_AI`): Open WebUI on `http://localhost:3000`, Ollama, and on AMD also Lemonade (GPU +
  NPU). It follows the GPU it finds, lets an AMD iGPU use part of the RAM for models, and pulls a starter model set
  from `donkeybox.conf` (about 80 GB by default).
- **Claude** (`ENABLE_CLAUDE`, `CLAUDE_DESKTOP`): Claude Code and the Claude desktop app on every OS: on Ubuntu from
  Anthropic's apt repo, in the Windows VM by itself at logon, and in the macOS VM with a double-click installer.
- **Battery charge limit** (`BATTERY_LIMIT=60`): stops charging at 60% for a mostly-plugged-in laptop, with a window
  that explains why and a one-click "Charge to 100% once".
- **Hardware check** (`donkeybox-hwcheck`): at the end of the install, a read-only report on what works on this
  laptop: virtualization, graphics driver and GPU memory, NPU, Wi-Fi link, Bluetooth, sound, camera, touch,
  fingerprint, sleep mode, battery health and charge limit, TPM, encryption and SSD health. Run it again any time;
  `sudo donkeybox-hwcheck --sleep` also tries a real 20-second sleep and checks that Wi-Fi comes back.
- **Donkey Kong in one click** after the install: on the Ubuntu desktop and dock, a desktop shortcut in the
  Windows VM, and a Donkey Kong app in the macOS VM (double-click installer on the DonkeyBox Extras disc).

Everything is set in [`donkeybox.conf`](donkeybox.conf): partition sizes, which VMs, VM CPUs and RAM, the extras,
and the model list. A `donkeybox.conf` on the stick's root overrides it and follows into the installed Ubuntu.

### Hardware
Built and sized for a ThinkPad P14s Gen 6 AMD (Ryzen AI 7 PRO 350, 64 GB RAM, of which about 56 GB is usable: the
graphics chip reserves the rest) with a 4 TB SSD. Disk sizes, VM CPUs
and RAM and the AI stack adapt to the machine, so other x86 laptops with KVM support and a disk of 400 GB or more
should work, but none has been tried.

## Donkey Kong, in more detail
On the new laptop the DonkeyBox window holds three things: Donkey Kong as the main view (MAME's own window is
pulled in), a real terminal running DonkeyBox, and a web view. In the cabinet view the game sits in a red girder
frame with a side panel showing the current step, a progress bar with a rolling barrel and the latest log lines.
If a question needs you, the panel says **WAITING FOR YOU IN THE TERMINAL**. Don't want the panel?
`CABINET_PANEL=no`, or switch views in-game (Tab > Video Options). Don't want the window? `WINDOW=no` or `-n`.

In the terminal, every long step is a girder with an ape at one end:

```
▀▄▀▄▀▄▀▄▀▄▀▄▀▄▀▄▀▄▀▄▀▄▀▄▀▄▀▄▀▄  BARRELS INCOMING: Downloads
   ╔═══╗  FLOOR 2 OF 5
   ║ ┃ ║ Install Ubuntu
   ║ ┃ ║ Unattended Windows ISO
   ║ ┃ ║ macOS recovery image
   ║▣▣▣║ Downloads  ◀ you are here
   ║ ┃ ║ ✓ Live-session tools
   ╚═══╝
Windows ISO 🦍════════════◑─────────────────🏁  43%  3.40 GiB / 7.89 GiB  61.2 MiB/s  ETA 0:01:15
```

Make it yours: put an `ape.txt` (your own banner art) and `phase.wav`, `done.wav`, `fail.wav` next to your
`dkong.zip`, and DonkeyBox carries them onto the stick and uses them instead of the defaults. The arcade music
itself comes from your ROM, because MAME plays it.

### Getting a ROM
No ROMs are shipped or linked here. The clean way is to dump your own from a Donkey Kong arcade board:
1. Get an EPROM reader such as the XGecu T48 (TL866II successor). Check it supports your board's color PROMs too.
2. Pull each chip (anti-static strap, note the notch direction), read it, put it back.
3. `mame -listroms dkong` shows the file names and checksums MAME wants. Rename the dumps to match,
   zip them as `dkong.zip` (no folders inside), and confirm with `mame -verifyroms dkong -rompath <folder>`.

Older board revisions may match a clone set (`dkongo`, `dkongj`) instead of `dkong`.

**Easter egg: `bigsad`.** Run DonkeyBox with `bigsad` (for example `wget -qO- .../live | bash -s -- bigsad`) and the whole
theme switches to Pac-Man: the game in the cabinet, banners, progress meters, sounds, phone dashboard and the desktop
icon. Same rule as Donkey Kong: bring your own `pacman.zip` (plus `puckman.zip` for a split set, check with
`mame -verifyroms pacman -rompath <folder>`) and put it next to your `dkong.zip` or in `donkeybox/roms/` on the stick.
Without one that works, you get MAME with nothing loaded and a big frown where the game would be.

## Layout
- `dist/donkeybox.ps1` – the one file Windows needs: Stage 0 with the whole kit embedded (built by `tools/bundle.sh` from `windows/donkeybox.ps1`)
- `install.sh`, `scripts/make-stick.sh` – the same stick builder for Linux (also clones a DonkeyBox stick)
- `windows/test-vm.ps1` – practice run in VirtualBox
- `scripts/donkeybox.sh` – everything else (live session, then installed Ubuntu)
- `scripts/lib/ui.sh` – progress meters and the phone dashboard; `scripts/lib/menu.sh` – the setup menu
- `scripts/window/donkeybox-window.py` – the all-in-one window (GTK: game, terminal, web view)
- `scripts/launcher/` – the launcher OS's start service (unlock, run one VM full-screen, power off)
- `scripts/vm/run-windows.sh`, `run-macos.sh` – the VM definitions
- `scripts/vm-extras/` – Donkey Kong and Claude installers for the VMs (DonkeyBox Extras disc and Windows logon)
- `scripts/battery/` – the charge limit service and window
- `scripts/subiquity-confirm.py` – presses Ubuntu's "Install" for you, only for the prepared disk
- `scripts/prep_xml.py` – checks the unattended XML: refuses product keys, adds the VM disk layout, fills the password
- `scripts/mame/` – the Donkey Kong cabinet artwork and the progress-panel plugin
- `scripts/refind-icons/` – the boot picker's icons
- `windows/autounattend.sample.xml` – **VM ONLY: wipes disk 0.** No key, no password
- `donkeybox.conf` – sizes, VMs, extras, models
- `tools/logstack/` – Loki + Grafana for the log dashboard
- `docs/` – plan, launcher design notes, known issues, and the older by-hand install guide

## Never committed
MSDM tables, product keys, ROMs, ISOs and WIMs are blocked by `.gitignore`. Keep it that way.
