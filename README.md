<h1 align="center">DonkeyBox</h1>

<p align="center">
  <img alt="Ubuntu 24.04" src="https://img.shields.io/badge/Ubuntu-24.04_LTS-E95420?style=for-the-badge&logo=ubuntu&logoColor=white">
  <img alt="Windows 11 VM" src="https://img.shields.io/badge/Windows_11-VM-0078D4?style=for-the-badge&logo=data%3Aimage%2Fsvg%2Bxml%3Bbase64%2CPHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHZpZXdCb3g9IjAgMCA4OCA4OCI%2BPHBhdGggZmlsbD0iI2ZmZiIgZD0iTTAgMGg0MnY0Mkgwek00NiAwaDQydjQySDQ2ek0wIDQ2aDQydjQySDB6TTQ2IDQ2aDQydjQySDQ2eiIvPjwvc3ZnPg%3D%3D">
  <img alt="macOS VM" src="https://img.shields.io/badge/macOS-VM-000000?style=for-the-badge&logo=apple&logoColor=white">
  <img alt="Donkey Kong required" src="https://img.shields.io/badge/🦍_Donkey_Kong-REQUIRED-B22222?style=for-the-badge">
  <img alt="Runs on Pebble" src="https://img.shields.io/badge/⌚_runs_on-Pebble-FA5521?style=for-the-badge">
</p>
<p align="center">
  <img alt="QEMU/KVM" src="https://img.shields.io/badge/QEMU-KVM-FF6600?style=flat-square&logo=qemu&logoColor=white">
  <img alt="LUKS2" src="https://img.shields.io/badge/LUKS2-encrypted-2E7D32?style=flat-square">
  <img alt="ThinkPad P14s Gen 6 AMD" src="https://img.shields.io/badge/ThinkPad-P14s_Gen_6_AMD-E2231A?style=flat-square&logo=lenovo&logoColor=white">
  <img alt="Status alpha" src="https://img.shields.io/badge/status-0.4.0--alpha_(VM--tested)-yellow?style=flat-square">
</p>

<p align="center"><b>Turns a brand-new laptop into the best laptop ever, and lets you play Donkey Kong while it does.</b></p>

<p align="center">
  <img alt="The DonkeyBox window: Donkey Kong on the left, install progress and the live log on the right" src="docs/media/donkeybox-window.png" width="900">
</p>

> [!CAUTION]
> **DonkeyBox erases the entire disk it installs to.** Everything on it is gone, no undo.
> It's **alpha**: so far it has only run in VirtualBox practice runs, built for one laptop (ThinkPad P14s Gen 6 AMD).
> Don't run the one-liner on a computer whose data you want to keep. Try the [practice run](#practice-run) first.

<p align="center">
  <a href="#-the-main-feature-donkey-kong">Donkey Kong</a> ·
  <a href="#why-youd-want-this">Why</a> ·
  <a href="#how-it-works">How it works</a> ·
  <a href="#what-you-get">What you get</a> ·
  <a href="#start">Start</a> ·
  <a href="#practice-run">Practice run</a> ·
  <a href="#status">Status</a> ·
  <a href="#layout">Layout</a>
</p>

## 🦍 The main feature: Donkey Kong
Rebuilding a laptop means gigabytes of downloads and ISO builds, so DonkeyBox hands you something better to do.

**One window, never leave it.** On the new laptop everything happens in a single DonkeyBox window: Donkey Kong is
the main view, a real terminal slides up only when DonkeyBox needs you to type and slides away again, and web pages
(like Microsoft's Windows download page) swap in when a step needs one. The game pauses while you're busy and comes
back by itself. **F1** game · **F2** terminal · **F3** web page · **F4** let other windows on top.

Before the first big download, even on Windows, it opens straight into **Donkey Kong** (via MAME) in an arcade cabinet on the new machine:
the game in the main window inside a red girder frame, and the laptop build in a side panel next to it
(elevator floor, current step, a girder progress bar with a rolling barrel, and the latest log lines).
If a question needs your answer, the panel says **WAITING FOR YOU IN THE TERMINAL**.
Don't want the panel? Set `CABINET_PANEL=no` in `donkeybox.conf`, or switch views in-game (Tab > Video Options).
Progress also keeps updating in the terminal and on your phone, so you always know how long until Mario has to stop.

This is not optional. No `dkong.zip`, no DonkeyBox.

The theme goes all the way down. Every long step is a girder with an ape at one end, and a rolling barrel marks the progress:

```
          _,.-------.,_
        ,'   _______   `.
       /   ,'(o) (o)`.   \
      |   (  _______  )   |
      |    \( () () )/    |
       \    `-.___.-'    /
     ,-'`-.___________.-'`-.
    /  ,'   |  ||  |   `.  \
   (__/  ___|__||__|___  \__)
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

The elevator climbs one floor per phase. The phone dashboard has the same rolling barrel and the floor number.

Make it yours: put an `ape.txt` (your own banner art) and `phase.wav`, `done.wav`, `fail.wav` in the same folder as your `dkong.zip`, and DonkeyBox carries them onto the stick and uses them instead of the defaults.

There's sound too: an original 8-bit jingle on every new floor, a fanfare when it's done, and a sad slide when something fails. Want different sounds? Put your own `phase.wav`, `done.wav` and `fail.wav` in `donkeybox/sounds/` on the stick. The real arcade music comes from your ROM, because MAME plays it while you play.

## Why you'd want this
You're building a Linux AI laptop and you're done with Windows and macOS as your main OS, but you still need them
now and then. Classic triple-boot is a mess: three bootloaders fighting, Windows updates breaking GRUB, BitLocker
and Secure Boot drama, and partitions you're scared to touch.

DonkeyBox does it differently: **it's all Linux underneath, and it still feels like multi-boot.**

- **Pick Ubuntu, Windows or macOS at power-on.** The Windows and macOS entries boot a tiny, read-only Linux
  launcher (no desktop, no login) that unlocks that OS's encrypted volume with the laptop's TPM and runs it
  full-screen in a VM. Power the VM off and the laptop powers off. To you it's a boot menu; under the hood it's one
  clean system.
- **Or run them from the Ubuntu desktop.** Same VM definition, same disk, same Windows license, just in a window.
- **Nothing fights.** One bootloader, one partition table DonkeyBox owns, each OS on its own encrypted volume
  (LUKS2). Windows can't see Ubuntu, Ubuntu's drive stays locked from the VMs, and a shared exFAT partition moves files between them.
- **Your Windows license comes along.** The OEM key is read from the laptop's firmware and given to the VM, along
  with the laptop's own hardware identity.
- **Rebuildable in one command.** Lost, stolen or new laptop: run the same command and get the same machine back.
  Your data needs its own backup; the system doesn't.
- **AI laptop from minute one.** On first real boot DonkeyBox sets up a local LLM workbench: **Lemonade** (AMD's
  server, Radeon GPU + Ryzen AI NPU), **Ollama** (Vulkan on the Radeon), and **Open WebUI** wired to both, then
  pulls a big starter set of models (gpt-oss, Qwen3, Qwen3-Coder, Gemma 3, Llama 3.1). It also lets the iGPU
  use 48 GB of the 64 GB RAM, so 30B-class models fit.
- **Configurable.** `donkeybox.conf` sets partition sizes, which VMs to build, the macOS version, the AI stack and
  the model list. Drop your own `donkeybox.conf` next to the kit to override it.

## How it works

```mermaid
flowchart LR
  A["Factory Windows<br/>one PowerShell line"] -->|"builds the stick,<br/>reboots"| B["Ubuntu live stick<br/>🦍 Donkey Kong starts"]
  B -->|"saves firmware key,<br/>wipes + partitions SSD,<br/>downloads, installs Ubuntu"| C["Installed Ubuntu<br/>🦍 still playing"]
  C -->|"Windows + macOS VMs,<br/>AI workbench,<br/>launcher, boot menu"| D["Done:<br/>pick an OS at power-on"]
```

```mermaid
flowchart TB
  BM["Boot menu (GRUB)"] --> U["🐧 Ubuntu<br/>LUKS2, your desktop + AI workbench"]
  BM --> LW["Launcher OS<br/>read-only, no login"] --> W["🪟 Windows 11 VM<br/>OEM key from firmware, vTPM"]
  BM --> LM["Launcher OS<br/>read-only, no login"] --> M["🍎 macOS VM"]
  U -. "same VMs, in a window" .-> W
  U -.-> M
  X[("exFAT exchange partition<br/>shared by all three")]
```

<p align="center"><img alt="Boot picker icons: penguin, Windows, apple" src="docs/media/boot-picker-icons.png" width="600"></p>
<p align="center"><sub>Power-on: three icons on charcoal, 5 seconds, Ubuntu by default (rEFInd, our own icons).</sub></p>

**Disk layout** (one SSD, one partition table DonkeyBox owns): EFI · /boot · launcher A · launcher B (spare) ·
Ubuntu (LUKS2) · Windows VM volume (LUKS2) · macOS VM volume (LUKS2) · exchange (exFAT). During the install a
staging partition holds the downloads; at the end it's wiped and turned into the exchange partition.

## What you get
One command on the factory Windows, and the machine rebuilds itself into:
- **Ubuntu** on an encrypted partition (LUKS2) as the main desktop and build bench.
- **Windows 11** as a VM, activated with the laptop's own OEM key, read from the firmware (MSDM table) and handed
  to the VM along with the laptop's real SMBIOS identity, a virtual TPM and Secure Boot.
- **macOS** as a VM (OSX-KVM).
- Each VM on its own encrypted volume, plus a shared exFAT exchange partition.
- A local AI workbench at `http://localhost:3000` (Open WebUI + Ollama + Lemonade) with models preloaded.
- **Battery that lasts:** charging stops at 60% (best when it's mostly plugged in), with a window that explains why and a
  one-click "Charge to 100% once" for trips. Change it any time in Apps > Battery charge limit.
- **Donkey Kong in one click** after the install: desktop icon, dock and app grid on Ubuntu; a desktop shortcut in the
  Windows VM (set up by itself at logon) and a Donkey Kong app in the macOS VM (double-click `install-donkey-kong-macos.command` on the DonkeyBox Extras disc).
- **Claude** everywhere: Claude Code (`claude` works in any new terminal) and the Claude desktop app on Ubuntu
  (Anthropic's apt repos), in the Windows VM (installed at first logon, PATH set, retried until it works) and in the
  macOS VM (double-click `install-claude-macos.command` on the DonkeyBox Extras disc). Each one checks `claude --version` in a fresh shell.
  `ENABLE_CLAUDE=no` or `CLAUDE_DESKTOP=no` in donkeybox.conf to skip.
- Live progress everywhere: colored bars, GiB, smoothed ETAs, and a dashboard you can watch from your phone.

### Dependencies
- Built and sized for a ThinkPad P14s Gen 6 AMD (Ryzen AI 7 PRO 350, 64 GB) with a 4 TB SSD. Other x86 laptops
  with KVM and a big SSD should work after a pass over `donkeybox.conf` (untested).
- Internet, a USB stick (16 GB+), and a Windows 11 ISO download from Microsoft (guided).
- **A Donkey Kong ROM (`dkong.zip`).** Hard dependency. DonkeyBox plays Donkey Kong (MAME) while it downloads,
  and refuses to run without it. Bring your own; no ROMs are shipped here. See [Getting a ROM](#getting-a-rom).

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

### Start
Open PowerShell **as Administrator** on the new laptop and paste:

```powershell
irm https://raw.githubusercontent.com/xegio/donkeybox/main/dist/donkeybox.ps1 | iex
```

**From Linux instead** (your current DonkeyBox laptop making the next one, any Ubuntu box, or the DonkeyBox
live session cloning its own stick, Tails-style):

```bash
curl -fsSL https://raw.githubusercontent.com/xegio/donkeybox/main/install.sh | bash
```

> ⚠️ **It wipes the laptop's SSD** (after you type `ERASE`), and the Windows answer file in here wipes
> disk 0 of whatever it boots on. It's meant only for the Windows VM it builds.


**Switches** (after `--` in the one-liner, e.g. `... | bash -s -- -t`): `-t` test run with tiny stand-in guests,
`-T` test run with the real Windows/macOS installers, `-d` trace every command, `-f` start over, `-l URL` send logs to a
Grafana Loki server, `-h` list them all. Test switches only work inside a VM.

**Log server and dashboard:** `cd tools/logstack && docker compose up -d` on any box with Docker starts Loki and
Grafana; open `http://<box>:3001` for the DonkeyBox dashboard, and run DonkeyBox with `-l http://<box>:3100`.

## What happens
1. **On the new laptop's factory Windows**, run the command above (or download `dist/donkeybox.ps1` and run
   `powershell -ExecutionPolicy Bypass -File .\donkeybox.ps1`).
   A file chooser asks for your `dkong.zip`; no ROM, no DonkeyBox. It downloads Ubuntu 24.04.x (checksum
   verified), builds a blank stick (16 GB+) into the live stick with the kit and ROM on it, and reboots into it.
2. **In the Ubuntu live session:** Ubuntu's installer opens at its language screen: leave it. Press Ctrl+Alt+T and run `sudo /cdrom/donkeybox/scripts/donkeybox.sh` (or `wget -qO- https://raw.githubusercontent.com/xegio/donkeybox/main/live | bash` for the newest version).
   It saves the firmware key, wipes the SSD (asks you to type ERASE), downloads everything to a
   staging partition on the SSD while you play Donkey Kong, builds the unattended Windows ISO and installs Ubuntu.
3. **After the reboot:** log in and DonkeyBox reopens by itself: it installs Claude, sets up the AI workbench and pulls the models,
   builds the Windows and macOS VMs, then deletes staging and creates the exchange partition.

<a id="practice-run"></a>**Practice run first (recommended):** `windows/test-vm.ps1` builds a VirtualBox VM that looks like the laptop
(your real Windows key table in its firmware, Lenovo identity, 4 TB sparse NVMe disk, nested virtualization) and
boots your real stick in it, with test-sized settings. Build the stick, answer N at reboot, then in Administrator PowerShell:
`irm https://raw.githubusercontent.com/xegio/donkeybox/main/windows/test-vm.ps1 | iex`

Live progress is on screen and on a phone dashboard at `http://<laptop-ip>:8080/`.
Run it again at any point and it resumes where it stopped. To start over from a blank disk, boot the stick and run it with `--fresh`.

## Status
**0.4.0-alpha** (see [RELEASE-NOTES.md](RELEASE-NOTES.md)). Practice runs in VirtualBox on the target laptop go
hands-off from the Windows one-liner to the finished boot menu in about 26 minutes, with small stand-in guests in place of
the real Windows and macOS installs.

| Works in practice runs | Not yet proven |
|---|---|
| Windows one-liner builds the stick | Anything on real laptop hardware |
| Partitioning, downloads, click-free Ubuntu install | Full Windows + macOS installs in one run |
| Donkey Kong cabinet + all-in-one window | Windows activation in the VM |
| Launcher OS, TPM unlock, icon boot picker, cleanup | Secure Boot, Wi-Fi in the launcher |

## Known issues
See [docs/known-issues.md](docs/known-issues.md): VirtualBox's HD Audio chip corrupting big copies in practice runs ([VirtualBox #1057](https://github.com/VirtualBox/virtualbox/issues/1057)).

## Layout
- `dist/donkeybox.ps1` – the one file Windows needs: Stage 0 with the whole kit embedded (built by `tools/bundle.sh` from `windows/donkeybox.ps1`, so the stick gets the exact kit that version shipped with)
- `install.sh`, `scripts/make-stick.sh` – the same stick builder for Linux (also clones a DonkeyBox stick)
- `windows/test-vm.ps1` – practice run in VirtualBox. Remove it afterwards with
  `& ([scriptblock]::Create((irm https://raw.githubusercontent.com/xegio/donkeybox/main/windows/test-vm.ps1))) -Remove`
- `scripts/donkeybox.sh` – everything else (live session, then installed Ubuntu)
- `scripts/lib/ui.sh` – progress meter (bar, %, GiB, EMA-smoothed ETA) and phone dashboard
- `scripts/window/donkeybox-window.py` – the all-in-one window (GTK: game, terminal, web view)
- `scripts/launcher/` – the launcher OS's start service (unlock, run one VM full-screen, power off)
- `scripts/subiquity-confirm.py` – presses Ubuntu's "Install" for you, only for the prepared disk
- `scripts/mame/` – the Donkey Kong cabinet: artwork view (`artwork/dkong/default.lay`) and the progress-panel plugin (`plugins/donkeybox`)
- `scripts/vm-extras/` – what the VMs get on the read-only DonkeyBox Extras disc and at Windows logon: Donkey Kong and Claude installers (`.ps1` for Windows, `.command` for macOS)
- `scripts/prep_xml.py` – checks the unattended XML: refuses product keys, adds the VM disk layout, fills the password
- `scripts/vm/run-windows.sh`, `run-macos.sh` – the VM definitions (also meant for the launcher later)
- `windows/autounattend.sample.xml` – **VM ONLY: wipes disk 0.** No key, no password; its top comment is the generator link with your options
- `windows/disk-layout.fragment.xml` – the disk-0 layout re-inserted into any regenerated XML
- `donkeybox.conf` – sizes, VMs, AI stack, models
- `docs/PLAN.md`, `RELEASE-NOTES.md`, `VERSION`
- `docs/launcher-vm-design.md` – the original launcher design notes
- `tools/logstack/` – Loki + Grafana for the log dashboard
- `docs/install-guide-manual.md` – the older by-hand install guide (Ubuntu + VMs), kept as a fallback

## Never committed
MSDM tables, product keys, ROMs, ISOs and WIMs are blocked by `.gitignore`. Keep it that way.
