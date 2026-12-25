# Roadmap and decisions

One place for the whole picture: where DonkeyBox stands, what was decided and why, what was learned in practice
runs, what is still open, and where it is going. Written for reviewers (people and AI) who read the repo cold.
Status as of 2026-12-23 (main after PR 8 and the second round of code review fixes). Version `0.5.0-alpha` in progress (see [RELEASE-NOTES.md](../RELEASE-NOTES.md)).

## Where to read what

| File | What it holds |
|---|---|
| [README.md](../README.md) | What DonkeyBox does, how to start it, layout of the repo |
| [RELEASE-NOTES.md](../RELEASE-NOTES.md) | Every change, per version, with the practice run that found it |
| [docs/launcher-vm-design.md](launcher-vm-design.md) | The original cold-boot launcher design (partition layout, TPM unlock, threat model) |
| [docs/secure-boot.md](secure-boot.md) | What works with Secure Boot on, what was tested, what is left |
| [docs/known-issues.md](known-issues.md) | VirtualBox's HD Audio chip corrupting big copies in practice VMs |
| [docs/IDEAS.md](IDEAS.md) | Running backlog of ideas, with status (idea / planned / done) |
| [docs/install-guide-manual.md](install-guide-manual.md) | The by-hand install that came before the script |
| [docs/PLAN.md](PLAN.md) | The first v0.1 plan (Dec 8). Kept for history; this file and the README supersede it |
| `tests/run-all.sh` | Every test that needs no VM, stick or root (shellcheck, Python, shell, Pester) |

## What DonkeyBox is (the fixed points)

- **One stick rebuilds the whole laptop**, so it is also the disaster-recovery kit. Ubuntu 24.04 (LUKS2) is the only
  OS on the metal. **Windows 11 and macOS are always VMs (QEMU/KVM), never bare metal.**
- **It should feel like multi-boot.** Power-on shows three icons (Linux, Windows, apple). Windows and macOS boot a
  small no-login, read-only "launcher" Linux that unlocks only that VM's volume and runs it full screen, then powers off.
  The same VMs also run from the Ubuntu desktop.
- **A local AI workbench** (Ollama, Open WebUI, Lemonade on AMD) and **Claude on every OS**.
- **Donkey Kong (MAME) runs during every long step**, in one all-in-one window with the terminal and web pages. Your own
  `dkong.zip` is required; no ROMs are shipped. The game is the fun part, not the headline.
- **Nothing is tied to one laptop.** First built for a ThinkPad P14s Gen 6 AMD (Ryzen AI 7 PRO 350, Radeon 860M, 64 GB,
  4 TB NVMe in the single M.2 slot); disk sizes, VM sizes and the AI stack follow the hardware.
- **Public repo**: never commit product keys, MSDM tables, passwords (test ones too), ROMs, personal art or serials.

## Key decisions (with the reason)

**Install flow**
- *Windows stage stays dumb* (Dec 8): it only builds the stick and reboots. Everything about the laptop (the firmware
  Windows key, disks) is decided in the Ubuntu live session, so one code path covers both Windows and Linux starts.
- *The OEM Windows key comes from the firmware's MSDM table* and goes to the VM with QEMU `-acpitable`. It is never
  typed, printed (only the last 5 characters, since screenshots and videos keep it) or stored in the repo.
  The answer file refuses to build if it contains a key. Practice VMs never activate Windows; only the real laptop does.
- *Staging is a temporary partition* at the end of the SSD (downloads, built ISOs); at the end it is deleted and
  replaced by an empty exFAT exchange partition. Nothing large is ever built on the stick.
- *Ready-to-go stick*: the stick carries a payload partition (DBXPAYLOAD: ISOs, apt repo, models, MAME) so the install
  can run offline. Its apt repo is signature-checked before use.
- *macOS installs straight from the stick* (Dec 17): a third stick partition, DBXMACINST (exFAT, read-only to the Mac
  VM), holds the full installer, so the 17 GB copy inside Ubuntu is gone. The stick stays in until macOS is installed.
- *Copies are not re-verified after copying* (Dec 16, owner's call). On a real machine the stick's contents are
  checked once, before anything is wiped, and a checksum mismatch asks Continue or Stop (Stop is the default). Test
  runs skip that check. The copy onto staging gets no checksum pass, but it is flushed and its total size compared
  before it counts as done (Dec 22, from the code review: a hard reset could otherwise leave it short).
- *Resumable*: a state file on the SSD; run DonkeyBox again and it continues. `--fresh` starts over. Every step is
  flushed to disk before it is marked done. Two narrow crash windows still need `--fresh` or a hand fix (a crash
  between partitioning and formatting staging, which now says to use `--fresh`; one between formatting a VM volume
  and adding its key file).
- *Questions first* (Dec 23, code review M8): both VM recovery passphrases are asked at the start of the installed
  stage and held in memory, so nothing waits for you in the long unattended part. A failed Claude or AI step is a
  warning (the VMs, boot menu and cleanup still happen). It is kept in the state file: the run's last line names it,
  a practice run reports it to the host, and the next `sudo donkeybox` retries it, after cleanup too (Dec 24, N3).
- *One disk only* (Dec 22, code review): DonkeyBox finds its partitions by name on the disk it is installing to, never
  on another attached disk, and stops before the wipe if another disk carries DonkeyBox partition names.
- *A stick with another machine's key table* (Dec 22): decided before the wipe. You either use this machine's own
  firmware key for the Windows VM or stop with nothing wiped. msdm.bin copies kept during a stick rebuild stay on the
  PC in dated folders (never deleted), and practice-run settings are left out of a rebuilt stick.
- *Setup menu* (live stage and Windows stage): Windows/macOS on or off, macOS version, AI on or off plus model set,
  side panel. It only writes `donkeybox.conf`, so a conf on the stick can skip it. A model list of your own is kept as
  "custom".
- *One password per run*: after login the window's terminal starts the run once without asking again (a one-time sudo
  rule for exactly that starter, deleted when it runs or after 2 minutes).

**Boot and security**
- *Boot picker is rEFInd, icons only* (Dec 10): penguin, Windows logo, apple on charcoal, 5 seconds, Ubuntu default.
  DonkeyBox ships its own icons. `BOOT_PICKER=grub` keeps a plain GRUB menu. `BOOT_LINUX_ICON=ubuntu` shows the Ubuntu
  logo instead of the penguin (the owner's choice for the real laptop; penguin for test runs and videos).
- *Windows/macOS entries boot through Ubuntu's shim and signed GRUB* (copies in `/EFI/donkeybox-<vm>` with a `grub.cfg`
  next to them), not rEFInd straight into the kernel: booting the kernel directly broke the TPM unlock (PCR 7 lacked
  shim's measurement). An apt hook refreshes the copies when Ubuntu updates shim or GRUB.
- *VM volumes*: LUKS2 → LVM (disk + state). Unlocked by a keyfile inside encrypted Ubuntu, by TPM (PCR 7) in the
  launcher, or by a recovery passphrase. The launcher partition holds no secrets (Wi-Fi settings are copied onto each
  VM's encrypted volume, not the launcher).
- *Secure Boot must be off for now* (the preflight warns). See [secure-boot.md](secure-boot.md) for what is left.
- *VMs never see the exchange partition*; they get a read-only "DonkeyBox Extras" disc (ROM + Donkey Kong and Claude
  installers) instead.

**Window and game**
- *All-in-one window* (Dec 9-10): GTK 3 + VTE terminal + WebKitGTK; MAME's own X11 window is pulled in. The terminal
  slides up only when it needs you; web pages swap in (e.g. Microsoft's Windows ISO page) and the game pauses; F1-F4
  switch views. Installed Ubuntu runs X11 during the install (Wayland broke the game's keyboard) and goes back after.
- *Donkey Kong in one click* on the installed Ubuntu and in both VMs (desktop icon, dock, app grid). Owner: "that's
  the whole point; everything else is bells and whistles".
- *bigsad* (Easter egg): `bigsad` on the command line swaps the whole theme to Pac-Man (game, cabinet, banners, meters,
  sounds, dashboard, desktop icon). Without a working `pacman.zip`: MAME with nothing loaded and a big frown.

**After the install**
- *Battery charge limit 60%* is the very last step (a battery that sits full on the charger wears fastest), with a
  plain-language window to pick another limit or charge to 100% once.
- *`donkeybox-hwcheck`* runs once after that: read-only PASS/WARN/FAIL for KVM, IOMMU, GPU/Vulkan/NPU, Wi-Fi, sleep,
  battery, Secure Boot, TPM, LUKS, SSD health (temperatures in °F). `--sleep` does a real suspend test.
- *Claude Code + desktop app on every OS*, with `claude` on PATH in a new shell and a check step. macOS needs one
  double-click after Setup Assistant.

**Process**
- Versioning: `VERSION` + `RELEASE-NOTES.md` per iteration, no git tags. `tools/bundle.sh` rebuilds `dist/donkeybox.ps1`
  after every change (ASCII only: a byte-order mark breaks `irm | iex`). raw.githubusercontent.com caches about 5
  minutes: use commit-SHA URLs right after a push.
- Every long step shows a live meter (percent, size, rate, ETA). Nothing runs silently.
- Every change is rehearsed in a VirtualBox practice VM (`windows/test-vm.ps1`) before the real laptop, hands-off
  where possible (`TEST_MODE=yes`, SSH on port 2222, a cache disk, snapshots). Destructive steps on real data always
  ask first.

## Lessons from practice runs (things that bit once)

- Option sets that the stub tests accept can still be refused by the real tool: lsblk 2.39 refuses `-l` with `-r`.
  A test now runs the real lsblk with every option set the scripts use.
- VirtualBox's HD Audio chip silently corrupted big copies inside the guest (21 of 25 18 GB copies); practice VMs use
  AC97. Reported upstream as VirtualBox #1057. Real hardware is not affected.
- Nested in VirtualBox, the inner QEMU needs `-cpu ...,-invpcid,-pcid`, and cage needs `WLR_RENDERER=pixman`.
- Long nested Windows installs reset the Windows host several times (7 of 17); plain-VM installs did not. The real
  laptop runs QEMU directly (no nesting), so this is a practice-rig problem, still being looked at separately.
- Windows Setup can sit about 8 minutes before its first disk write: not a freeze. Older 25H2 ISOs truly froze.
- OpenCore needs EFI first, then Base System; the macOS mouse needs a USB mouse device two VMs deep.
- `$WinPEDriver$` does not reach installed Windows: the network driver is added with pnputil in specialize.
- MAME 0.264 Lua pause is `emu.pause()`/`emu.unpause()`; `pkill -x` matches only 15 characters; GNOME ignores
  keep-above on maximized windows; `/run` is mounted noexec.
- The installer logs late-commands in full: secrets go through files that are shredded, never on a command line.
- A second DonkeyBox start must never open a second window (run 21 ended with five); a stopped run's window is
  closed so a rerun works.

## Before the first real install (readiness list)

Code: `bash tests/run-all.sh` passes on main (shellcheck, Python and shell tests, 21 Pester tests). From the Dec 22
code review, the top five (wrong-disk install, msdm.bin loss on a failed rebuild, key-table mismatch after the wipe,
test settings on the real stick, unflushed step markers) are fixed with a test each (`tests/test-review-fixes.sh`,
PR 8), and so are eleven of the twelve open medium findings and five lows (`tests/test-review-fixes-2.sh` and the
tests next to the code; Dec 23). What is still open is listed under "Open findings" below. A side-by-side list of
every finding with the review's own words is in the project files (`donkeybox-review-findings-2026-12-23.pdf`).

1. Done Dec 23: practice run 30 from the fixed branch got from the stick through the installed stage to the Windows
   step (no nested virtualization, so it stops there by design). It found one PR 8 bug (lsblk options, every install
   stopped after ERASE), fixed with a test. Still not through a practice run: a full nested Windows and macOS install
   with these fixes, and PR 4's signed-GRUB entries booting.
2. Before rebuilding the real stick: copy msdm.bin from the stick (`donkeybox/private/`) to a safe place off the stick.
3. Rebuild the real stick from current main (new partitions: DBXMACINST), with `BOOT_LINUX_ICON=ubuntu` in its conf.
   Check that its `donkeybox.conf` has no practice-run lines (TEST_MODE, TEST_PASSWORD, small VM sizes) and that
   `donkeybox-test.pub` is gone. The stick makers now leave them out, but look once.
4. Unplug every other disk that was ever a DonkeyBox target (the old SSD in its enclosure) during the install.
5. Secure Boot off in the firmware setup.
6. Last, right before the SSD swap: a bare-metal CPU stress test of the laptop, to rule out hardware for the host resets.
7. After the install: run `donkeybox-hwcheck` (and `--sleep`).

Proven in practice runs: the Windows one-liner builds the stick; partitioning; click-free Ubuntu install; launcher OS
with TPM unlock; the icon picker booting all three; the window; cleanup. Plain (non-nested) VM installs of Windows
and macOS. **Not proven yet:** anything on the real laptop hardware; full Windows + macOS installs inside one nested
run; Windows activation in a VM with the firmware key; the Windows desktop app's silent install; Wi-Fi in the
launcher on real Wi-Fi.

## Open findings from the Dec 22 code review

Fixed on Dec 23 (round two): M2 disk pin and stick refusal, M3 stick maker defaults, M5 Open WebUI on 127.0.0.1, M6
OSX-KVM pinned to a commit, M7 staged payload first after the reboot, M8 recovery passphrases asked up front, M9 a
failed Claude or AI step is a warning, M10 the Windows retry lock, M11 sticks read back after building, M12 apt
signature Continue/Stop, M13 the macOS recovery image checked before the wipe; lows L1-L5.
Fixed on Dec 25 (round three): the rest of M6 (virtio-win, the embedded Python and Windows MAME pinned with a SHA256),
D4 (a half-made VM volume is made again) and the built Windows ISO deleted right after the install (L1).

Still open, in rough order of value:
- **M4, theft (documented, not fixed):** with Secure Boot off, the TPM unlock (PCR 7, no PIN) opens the Windows and
  macOS volumes for anyone who boots another Linux on the laptop. Only the Ubuntu partition (passphrase) is really
  protected until Secure Boot is done (the README says so now). A TPM PIN would fix it but ends the no-login launcher:
  the owner's call.
- **S3, checksums in test runs:** practice runs still skip the payload checksums. The review suggests checking and
  warning there too (it would catch a copy regression); that undoes an earlier decision, so it waits for the owner.
- **L1, the rest:** the exchange partition is unencrypted exFAT by design (the VMs and Ubuntu share it).
- **L8-L10:** a few steps go online by design even after an offline install (the Windows VM's first-logon Claude
  install, Open WebUI and the full model list). L9: in an install that already finished, a Claude or Extras step
  that runs late (a retried soft step, or one turned on afterwards) downloads from the network, not from the stick.
- **Downloads still on "latest"** (low): the WebView2 package for the Windows installer's window (NuGet, signed by
  Microsoft), FastFlowLM's .deb and the macOS VM's SDL for MAME. They were not part of M6's list.
- M8's other questions: cleanup yes/no and the battery window still come at the end (they are the end).

## Open questions

- Windows activation in a VM with the firmware key (MSDM): unproven. Fallback is phone/support activation.
- Secure Boot on: sign rEFInd with an own key (one-time MokManager enrollment) or use GRUB's menu; re-seal the TPM
  (PCR 7) after turning it on, from the launcher's boot path.
- Radeon 860M passthrough to Windows on the launcher path: untested.
- Launcher B (A/B images for safe launcher updates): reserved, not built.
- Where the log server (Loki + Grafana, `tools/logstack`) lives long term.
- Leaderboard: a pre-filled GitHub issue + an Action (no token in the public installer), or skip it.
- ROM for other users: keep Donkey Kong a hard requirement, or offer a fallback game.

## Future directions

- **Modular laptop setter-upper** (future release, idea): a core (partitioning, boot loader, recovery), OS modules
  (Windows 11 Pro and the latest Intel macOS first, others pluggable) and package profiles picked from a menu (dev
  tools, media, gaming). Goal: spare people the tedious multi-boot work. The arcade theme stays optional fun.
- **Choice of host Linux** (Ubuntu, Fedora, openSUSE): each needs its own unattended installer and package names.
- **AI plays Donkey Kong**: reinforcement learning through MAME's Lua interface, partly from recorded human games,
  shipped as an "attract mode" during installs that you can take over any time.
- **High-score leaderboard and install counter** on GitHub.
- **Polish**: all-in-one window finish, ASCII-art splash, a sound in the boot menu, new default ape art.
- **VirtualBox HDA fix**: a two-line patch for #1057 exists; it gets a real in-VM test on the installed laptop.
- Full list with dates and status: [docs/IDEAS.md](IDEAS.md).

## Not in this repo (on purpose)

- Private files that ride on the stick only: the firmware MSDM copy (`donkeybox/private`), the ROMs
  (`donkeybox/roms`), personal banner art.
- The owner's practice-rig scripts (starting numbered practice runs, refreshing the test stick image, watching for
  host freezes, stress tests). They drive one particular test PC and nothing on the stick uses them.
