# Release notes

Versioning: `MAJOR.MINOR.PATCH-alpha` while nothing is tested on the real laptop. Current version is in `VERSION`.
Earlier work (the hand-built recovery stick and unattended ISO, Dec 6–8 2026) came before this repo and isn't tracked here.

## 0.5.0-alpha (in progress) – Icon-only boot picker
- **Secure Boot: the real first-start cause, and tools on the stick** (Jan 1, from Gamma's runs): on the first start
  with Secure Boot on, Ubuntu's secureboot-db.service applies a dbx update (76 -> 17,864 bytes) after PCR 7 measured
  the old dbx, so a seal made then never matched again. Now a small early service notes the PCR 7 variables before that
  update; the re-seal service runs after it and, when they changed during this start, seals nothing and restarts once
  (through the picker) to seal there. The signing tools (sbsigntool, mokutil, binutils) are on the offline stick;
  if they still won't install, Secure Boot just stays off and the install goes on. `tests/test-secureboot.sh`.
- **Brightness and volume keys, the touch screen** (Jan 1, gap analysis item 8): brightness keys change the panel
  (Windows with the Radeon: through WMI; otherwise the launcher's own backlight); volume keys from the extra-buttons
  device reach the guest; the touch screen is the guest's tablet pointer (one finger). `tests/test_handover.py`
  (real QEMU takes the events without a screen), `tests/test-hostdev.sh`. Still not built: battery level inside the
  guest (QEMU has no virtual battery), an external monitor beyond a mirror, mic mute.
- **Wi-Fi card and microphones to Windows; the laptop's own drivers** (Jan 1, gap analysis item 8, Beast's "everything
  handed to the guest as if it's the guest's own"): from the launcher, Windows gets the MediaTek Wi-Fi card itself
  (VFIO, only when alone in its IOMMU group) once it has the card's driver; the launcher's Wi-Fi stops and there is no
  virtual network then. The drivers: the stick builder exports this laptop's own (Wi-Fi, Radeon, fingerprint,
  cameras, audio) from its factory Windows, and Windows installs them during setup. With the Radeon, the AMD audio
  coprocessor (built-in microphones) goes along; the virtual sound card now records too. macOS keeps the virtual
  network (no driver for the card). `tests/test-hostdev.sh`. Not yet run on the laptop.
- **USB drives reach macOS during its install** (Jan 1, gap analysis item 9): the hand-over helper now runs during
  the macOS install and first-run setup too, where Migration Assistant offers the Time Machine restore. Every USB
  drive goes over, also one plugged in before; never the stick the installer is read from; one Ubuntu mounted goes
  once it is ejected (the log says so). Fixed on the way: a USB disk held by an open LUKS/LVM volume (the rehearsal
  drive the launcher runs from) counted as free and would have been handed to the guest. `tests/test_handover.py`.
  The Ubuntu-desktop cases wait on Beast's answer about keeping desktop VMs. A real restore needs his drive.
- **Lid, sleep and battery made safe** (Jan 1, gap analysis item 7): the guest is locked before it sleeps or pauses
  (Win+L, Ctrl+Cmd+Q through QEMU's keyboard), so opening the lid always shows a password. With the Radeon handed to
  Windows the laptop may not sleep yet, so closing the lid hibernates Windows and the laptop powers off instead of
  staying awake in a bag. While asleep the laptop wakes every 30 minutes (rtcwake) to check the battery and goes back
  to sleep; at 5% it wakes the guest and saves it. A warning inside Windows at 15%. `tests/test_handover.py`
  (stand-in QEMU and guest agent). Not yet run on the laptop: the rehearsal proves the one-minute lid checks.
- **Windows guest ready for the hand-over** (Jan 1, gap analysis item 10): the VirtIO guest tools come from
  DonkeyBox's own setup step (a one-time SYSTEM task at the first start), whatever the answer file says. Hibernation
  guard: every hibernation DonkeyBox starts notes the mode (Radeon, virtual screen, Ubuntu desktop); run-windows.sh
  wakes that Windows only in the same mode and otherwise says where to start it; the launcher picks the matching
  screen by itself. Hibernate left out of the Start menu (it would skip the note). Radeon and fingerprint drivers:
  Windows Update at the first start online, Lenovo's pack as the fallback. `tests/test-windows-watchdog.sh`,
  `tests/test-guest-tools.sh`.
- **Updating the launcher** (Jan 1, gap analysis item 5): `sudo donkeybox --update-launcher` builds a fresh
  Windows/macOS launcher (today's code, kernel and QEMU from Ubuntu's archive) into the spare slot, checks it (kernel,
  initrd, launcher script, VM scripts, QEMU runs), then swaps labels: the new one is `DBXLAUNCH`, the old one
  `DBXLAUNCH-OLD`, the way back (`sudo donkeybox --launcher-rollback`). The old label goes first, and the boot
  entries take `DBXLAUNCH-OLD` when `DBXLAUNCH` has no kernel, so a stop halfway still starts. A failed check changes
  nothing. `tests/test-launcher-update.sh` (label swaps with stand-ins, the GRUB lines through grub-script-check).
  Not yet run on a real install: a broken new slot booting the old one is next for the fake-stick run.
- **Rehearsal onto a USB drive** (Jan 1, gap analysis item 1): `donkeybox --rehearsal` (or `REHEARSAL=yes`) runs
  the real install on the real laptop onto a USB drive only; every internal disk is refused, whatever is typed. The
  firmware boot list is saved before partitioning and the boot order put back as found at the end (factory Windows
  starts again; F12 picks the USB drive); `donkeybox-bootlist restore FILE --drop-new` also removes the new entries.
  The Secure Boot service never reorders during a rehearsal; the battery charge limit is skipped.
  `tests/test-rehearsal.sh` (stand-in efibootmgr and disks). Not yet run on the laptop.
- **Disk layout: one pool, a sizing screen, an encrypted shared volume** (Jan 1, gap analysis item 4, Beast's Dec 31
  handoff). Ubuntu keeps its own LUKS2 partition (the most-tested install path) and takes the rest of the disk.
  Windows, macOS and a shared volume are logical volumes in one LVM pool partition (group `dbx_` + 8 hex digits,
  unique per disk), each LUKS2 on its own, so space can move between them later without a wipe; the staging space
  joins the pool at the end. Defaults 250 / 250 / 500 GiB (`SZ_WIN`, `SZ_MAC`, `SZ_SHARED`), shrunk to fit smaller
  disks (shared first). A sizing screen at install time: Up/Down 10 GiB, Left/Right another row, type a number,
  Enter; minimums checked with a one-line reason (Windows and macOS 64, shared 0 or 8, Ubuntu 100). The shared
  volume: LUKS2 with a key file, GPT + exFAT inside, at `/srv/shared` in Ubuntu (`donkeybox-shared.service`); its
  key is also on each guest's own encrypted volume, so the launcher opens it right after the guest's volume, with
  nothing typed, and hands it to the guest as a drive (Windows: VirtIO disk, macOS: SATA). From the Ubuntu desktop it
  stays with Ubuntu. Older installs (a partition per VM, an exchange partition) still start. Default time zone is
  Phoenix now. Tests: `tests/test-plan-sizes.sh` (every disk size, the screen driven by keys) and
  `tests/pool-vm/run.sh` (one standalone VM, 28 checks: real partitioning, LUKS2, LVM, exFAT, the launcher's and the
  Secure Boot re-seal's lookups, the hand-over rule, the pool growing). Not run: the Ubuntu installer keeping the
  pool partition (next fake-stick run), Windows and macOS mounting the shared drive (the laptop rehearsal).
- **Guests can't reach their own control port** (Jan 1, gap analysis item 6): the launcher's power-button QMP was a
  network port on 127.0.0.1 (4444 Windows, 4445 macOS), and a guest's user-mode network reaches the host's
  127.0.0.1 as 10.0.2.2. A real-QEMU test showed a guest getting QMP's greeting on the old code. It is a unix socket
  in the VM's state folder now (`qmp-power.sock`); the launcher talks to it with python3. The hardware check's
  Windows test VM has no network. `tests/test-qmp-isolation.sh`: a real guest reaches a test port on the host (so
  the route is real), can't reach 4444/4445, and the launcher's power-button code still shuts it down. Still open:
  from the Ubuntu desktop a guest can reach Ubuntu's own local-only services (Ollama, Open WebUI) the same way.
- **Hardware hand-over** (Dec 31, `docs/hardware-handover.md`): the Windows and macOS boot entries now hand the
  laptop's own hardware to the guest. Windows: the Radeon 860M and its audio (VFIO, vBIOS read from the firmware's
  VFCT table at each boot, optional AMD GOP ROM from Lenovo's BIOS via `scripts/vm/gop-rom.py`, a Windows restart
  becomes a GPU reset + fresh QEMU, automatic fallback to the virtual screen, "press any key for the virtual screen"
  for 3 seconds), fingerprint reader, cameras, Bluetooth. Both: the built-in keyboard and TrackPoint (QEMU
  input-linux), the touchpad as a mouse (tap, two-finger tap, two-finger scroll), every USB device plugged in
  outside (hot-plug, e.g. a Time Machine drive for Migration Assistant), the lid (Windows sleeps through its guest
  agent, macOS pauses, then the laptop sleeps), hibernation (Windows), low battery (Windows hibernates, macOS shuts
  down). From the Ubuntu desktop the GPU stays with Ubuntu, and USB drives plugged in while a VM runs go to it.
  Windows: hibernation on, Fast Startup off. Launcher image: python3/pciutils/usbutils, amdgpu held back at boot,
  logind leaves the lid alone. Tests: `tests/test-hostdev.sh`, `tests/test_handover.py` (also against a real QEMU),
  and `tests/nested/` (a VM with an emulated IOMMU hands a PCI device, a USB disk, keyboard, touchpad and lid to a
  VM inside it). The real-laptop check: `scripts/vm/handover-check.sh` from the stick. Not yet run on the laptop.
  Review fixes (Jan 1): a black screen with the Radeon is noticed (Windows is asked how many screens it drives; none
  -> shut down and started again on the virtual screen; the power button 3 times does the same by hand); after two
  failed Radeon starts the hand-over stays off until R at the start prompt or a clean Radeon run; launcher errors
  give the GPU and the console back first; built-in USB devices are picked by kind, the port flags only overrule
  when they say "outside port".
- **Secure Boot can go back on, and the signing is automatic** (Dec 31): install with Secure Boot off as before. DonkeyBox
  now makes its own signing key (`/etc/donkeybox/keys/secureboot`, on the encrypted Ubuntu partition, never on the stick
  or in git), signs rEFInd and its drivers, puts it behind Ubuntu's Microsoft-signed shim, and queues the key with
  mokutil. At the next start a blue key screen asks once: Enroll MOK, Continue, Yes, password `donkeybox`
  (`SB_MOK_PASSWORD`). The apt hook re-signs after updates. A start-up service (`donkeybox-secureboot.service`)
  re-seals the Windows/macOS TPM unlock to the new PCR 7 by itself and leaves a plain desktop note. The boot PIN is
  kept root-only next to the VM key files so this never asks (`SB_RESEAL_PIN=ask` asks once each time instead). The recovery passphrase slot is never touched, and with Secure Boot off everything still boots.
  `donkeybox --check` and the launcher's recovery prompt say what to do. Tested in a cloud VM with Microsoft-key OVMF
  and a software TPM (`tests/secureboot-vm/`, docs/secure-boot.md); not yet on the real ThinkPad. That rig caught two
  things that would have stopped the real laptop with Secure Boot on: rEFInd needs an SBAT section (now added before
  signing) and the key must not be marked kernel-modules-only (an older key is replaced; the blue screen asks once more).
  Also: the macOS start script no longer stops when the kvm module is missing (stand-in guests only).
  The Gamma practice run found one more: signing needs binutils (now installed), and without it the firmware skipped
  rEFInd and Ubuntu sealed the TPM to the wrong boot path. The service now re-seals only on a start that came through
  the picker, and otherwise restarts once through it by itself. Practice-run fixes from Gamma: stand-in guests report
  RESULT lines, `test-vm.ps1 -Remove` leaves the USB stick alone after a run from a disk image, 60 GB free is enough with
  stand-in guests.
- **Boot picker highlights the picked icon from the start** (Dec 31): rEFInd's touch mode hid the highlight until a key was
  pressed (seen in the cloud rig). Touch is off by default now; `BOOT_TOUCH=yes` brings it back.
- **A real stick can't carry practice settings** (Dec 31): building a real stick strips `donkeybox-test.pub` and refuses
  any `TEST_*` line (so `TEST_GUESTS=fake`, the busybox stand-ins, can never reach a real install), in both stick
  makers (Linux and Windows); the clone copy strips them too. `tests/test-real-stick-guard.sh`.
- **"Copy from old drive" desktop icon** (Dec 31): click it to copy your files off the old laptop's Windows drive
  (in a USB enclosure). It finds the NTFS partition that holds `Users/<you>/Downloads/claude_work/ssd_copy/copy-plan.json`,
  mounts it read-only (a writable mount from the file manager is closed and reopened read-only), asks where to copy
  (default `~/claude_work`), whether to take the plan's optional extras and whether to show the dashboard on the phone,
  then runs `scripts/ssd-copy/ssd_copy.py`: plain `rsync -rltH --partial` does the copy (one run for a whole folder tree, so
  hard links stay links), a dashboard window shows rsync's own progress, and a separate read-only check only
  reports: by default quick (every file is on the new disk with the same size; rsync already checksums each file in
  transit), `--check` for the full SHA-256 read of both sides (hours). Rerun to resume. In practice runs the icon only rehearses (`--rehearse`: lists the old drive and looks at each
  file's size and date, nothing read or written). `OLD_DRIVE_COPY=no` leaves the icon out; rsync joins the VM packages. Tested in
  `tests/test-ssd-copy.sh` (the launcher with mount stubbed; the copy with the real rsync where it's installed).
- Start-up splash: big new art for about 4 seconds at the start of the live session and of the installed Ubuntu
  stage: DONKEYBOX in big block letters over a girder stage (barrels, ladders, an oil drum, a runner), all original
  art; with `bigsad`, BIG SAD over a maze with a chomper and ghosts. It is 132 x 40, so the window grows its terminal
  to full height and shrinks the font until it fits (new `ui/splash` file, `splash_scale()`), centres it, then wipes
  it and puts the font and size back. A plain terminal shows it only when it's already big enough. `SPLASH=no` skips
  it; test mode doesn't pause. The art comes from `tools/make-splash.py` (rerun it after changes; a test checks).
  Tested in the real window under a virtual screen (docs/media/splash-*.png), not yet in a practice run.
- **Launcher log says how each VM volume was unlocked** (Dec 26, from practice run 32): `launcher.log` gets
  "Windows volume unlocked by: TPM + boot PIN (practice run: typed by the launcher)" or which PIN try, or why the
  recovery passphrase was needed. Also: a note on the one emergency-mode boot in run 32 (docs/known-issues.md).
- **`donkeybox --check`** (Dec 26, review idea 2): checks the laptop and the stick before the real install, one line
  per item (PASS / WARN / FAIL): UEFI, virtualization, Secure Boot, TPM, RAM, CPU threads, clock, the install disk
  and its TARGET_SERIAL pin, other DonkeyBox disks plugged in, the firmware key table against the stick's copy, the
  payload and the ROM. Nothing is mounted, written or downloaded; exit 1 on any FAIL. Tested in `tests/test-check.sh`.
- Dec 25, the owner's decisions and the last "latest" downloads (tested in `tests/test-payload-check.sh` and
  `tests/test-review-fixes-3.sh`):
  - **A boot PIN for Windows and macOS** (M4): the VM volumes' TPM key is sealed with a PIN you pick at setup (asked
    up front with the recovery passphrases) and type in the launcher at every Windows or macOS boot; three wrong
    tries fall back to the recovery passphrase. Practice runs use their test password and the launcher types it
    itself. `VM_PIN=no` keeps the old no-PIN unlock.
  - **A checksum mismatch stops the run** (S3): no more "Continue anyway" for the payload or the macOS installer
    partition, and practice runs check the payload too (they used to skip it).
  - **Every download is pinned now:** the WebView2 SDK (1.0.4402.50), FastFlowLM (1.0.17, now under ROCm on
    GitHub) and the Mac VM's MAME (0.286) and SDL3 (3.4.22), each with its SHA256.
- Review fixes, round three (Dec 25, what was still open and needed no decision; tested in the new
  `tests/test-review-fixes-3.sh` and `tests/test_payload.py`):
  - **Pinned downloads with a checked SHA256** (rest of M6): virtio-win is release 0.1.302 (no longer the moving
    "stable" link) in the stick builder and the online path; the Windows installer's embedded Python is checked
    against python.org's hash; Windows MAME is release 0.289 with its hash, in the installer and in the Windows VM
    (no more "latest" lookups). A file that doesn't match is deleted and the run stops. A newer release means
    changing the URL and the hash together (the test checks the copies agree).
  - **A half-made VM volume is made again** (D4): a stop between `luksFormat` and adding the key file, or before the
    volume's LVM and state part were there, no longer needs a hand fix. A volume that is finished, or whose key file
    fails while it has more than its recovery key, is never remade: the run stops and says why.
  - **The built Windows ISO goes as soon as Windows is in** (rest of L1): it holds the answer file with the Windows
    password, on the unencrypted staging part, so it is deleted and the freed blocks trimmed right after a good
    install instead of at cleanup.
- Re-review fixes (Dec 24, three findings from the second review of main 0059d0c; tested in
  `tests/test-payload-check.sh`, `tests/test_payload_verify.py`, `tests/test-review-fixes-2.sh` and the new
  `tests/test-debug-trace.sh`):
  - **The apt signature question goes by the checker's exit code** (N1): `payload-verify.py` exits 3 when the only
    problem is an index signature that doesn't verify (that source's packages are still checked against its own index
    and are not listed one by one), 1 for anything else. `payload.sh` no longer greps the text, which used to skip the
    question for a key that no longer verifies and, with over 64 KB of output, could ask it for a wrong hash.
  - **A failed Claude or AI step is remembered** (N3): it is kept in the state file, named on the run's last line
    ("DonkeyBox finished. Except: ..."), sent to the practice-run host as a SOFTFAIL line, and retried by the next
    `sudo donkeybox`, also after cleanup, as a soft step (Claude was a hard step there and could block the rest).
  - **`--debug` keeps secrets out of its trace** (N4): no typed password or passphrase reaches
    `/var/log/donkeybox.trace` (tracing pauses in `ask_secret` and on each line that holds one), the trace is
    root's only (mode 600), and cleanup shreds it (a new one holds only the steps after cleanup).
- Code review fixes, round two (Dec 23, the review's medium and low findings that were simple to fix, tested in
  `tests/test-review-fixes-2.sh`, `tests/test-payload-check.sh`, `tests/test-windows-watchdog.sh` and
  `windows/tests/stick-default.Tests.ps1`):
  - **Disk choice:** a DonkeyBox stick is never accepted as the install disk, also when /cdrom isn't mounted;
    `TARGET_SERIAL=` in donkeybox.conf (optional) refuses every other disk; the disk's current partitions are listed
    before ERASE (M2). Both stick makers default to a USB disk that already is a DonkeyBox stick, or to the only USB
    disk; with two and neither a stick there is no default (M3).
  - **Open WebUI listens on 127.0.0.1 only** (M5). **OSX-KVM is pinned to one commit**, not its master branch (M6).
  - **After the reboot the staged payload copy wins over a stick left in** (M7). **Both VM recovery passphrases are
    asked at the start of the installed stage**, so nothing stops the long unattended part later (M8).
  - **A failed Claude or AI step is a warning:** the VMs, the boot menu and cleanup still happen, and the next start
    retries the step (M9). The Windows VM's frozen-boot retry can no longer find its own lock held by swtpm (M10).
  - **Both stick makers read the stick back** against SHA256SUMS after writing the payload (`--no-verify` /
    `-NoVerify` skips it) (M11). **An apt signature that no longer verifies** (a stick stored for years, a wrong clock)
    asks Continue or Stop, shows the clock and gpgv's reason; a wrong hash still stops (M12). **A missing macOS
    recovery image stops the run before the wipe** instead of going to the network after it (M13).
  - Lows: the Ubuntu answer file (disk passphrase) lives in RAM, not on staging (L1); a whole-disk TRIM after ERASE on
    real hardware (L2); firmware strings in vm.conf are shell-quoted (L3); DonkeyBox becomes root before it does
    anything else (L4); no unused Claude Code binary in the payload (L5); an unformatted staging partition after a
    crash says to start over with `--fresh`.
  - **Fixed a PR 8 bug that stopped every install right after ERASE:** its partition lookups called lsblk with `-l`
    and `-r` together, which util-linux 2.39 refuses. Now `lsblk -rnpo`, and a test runs the real lsblk with every
    option set the scripts use. Found by practice run 30.
- Practice run 30 (Dec 23, VirtualBox, offline, normal mode, no nested virtualization): stick, disk choice (the
  disk's current partitions listed before ERASE), partitioning, unattended Windows ISO, click-free Ubuntu install,
  reboot, root on the first line, staged payload used, the Windows recovery passphrase asked up front, VM packages,
  Claude Code and the Windows VM volume; it stopped at the Windows install as expected for a VM without nested
  virtualization (AI workbench, launcher, boot picker and cleanup come after it and did not run).
- Code review fixes (Dec 22, the review's top five, each with a test in `tests/test-review-fixes.sh`):
  - **One disk only.** Partitions are found by name on the disk being installed (the installed system: the disk its
    /boot is on), never through /dev/disk/by-partlabel, which could point at an attached old DonkeyBox SSD. A fresh
    install stops before ERASE if another disk carries DonkeyBox partition names; a resume stops if two do. The
    launcher only unlocks the VM volume on the disk it booted from.
  - **msdm.bin is never lost in a stick rebuild.** Both stick makers keep it off the stick in a dated folder that is
    never deleted (Linux: /var/lib/donkeybox/stick-keep, Windows: %LOCALAPPDATA%\DonkeyBox\stick-keep), and use the
    newest kept copy when the stick has none. The Windows maker checks the copy it put back against the kept one,
    not against this PC's practice copy.
  - **Another machine's key table is decided before the wipe:** use this machine's own key for the Windows VM, or stop
    with nothing wiped. (It used to wipe and then stop for good at the Windows step.) No Windows VM: no question.
  - **Practice-run settings stay out of a rebuilt stick** (a conf written by test-vm.ps1 or with TEST_MODE=yes, and
    donkeybox-test.pub). test-vm.ps1 writes them again for each practice run.
  - **Flushed before done:** every step syncs before it is marked done; the payload copy on staging is synced and its
    size compared before `.staged`.
  - Also: the stick's live partition goes back to read-only after the MSDM copy; the bigsad desktop icon is Pac-Man
    only when MAME accepts your pacman.zip; two comments now say Claude goes on every OS.
- `bigsad` switch, first version (`donkeybox bigsad`, remembered for the run like the other switches): MAME is
  installed as usual but nothing is put in it (no Donkey Kong ROM, artwork or plugin, and no ROM needed on the stick),
  and the all-in-one window shows a big frown in the game's place, with the terminal kept up under it. Not run in
  the real window yet. The Pac-Man theme from the ideas backlog is still to come.
- `bigsad` switch, Pac-Man theme: `donkeybox bigsad` now swaps Donkey Kong for Pac-Man everywhere. MAME plays
  `pacman` from your own `pacman.zip` (and `puckman.zip` for a split set) in a cabinet in maze colors
  (artwork/pacman/default.lay; the panel plugin draws a dot lane and a chomper when `DONKEYBOX_THEME=pacman`).
  Banners get original Pac-Man-style art (scripts/lib/pacman.txt, your own in donkeybox/art/pacman.txt wins) and a
  "WAKA WAKA" line; the meters become a ghost chasing a chomper through dots to a cherry; the elevator counts levels;
  the phone dashboard turns navy with dots; jingles are our own chomps and sweeps (chiptune.py `pacman`, your own WAVs
  in donkeybox/sounds/pacman/); the installed desktop icon is Pac-Man. The ROM is optional: with no pacman.zip, or one
  this MAME rejects, the first version's frown stays. The Windows stage and make-stick.sh carry pacman.zip and
  puckman.zip to the stick when they sit next to dkong.zip. Tested here with stand-ins (no real MAME or window yet).
- Setup menu in the Windows stage too (windows/setup-menu.ps1): the same girder stage and choices as the live
  session's, in the PowerShell console, after the stick is picked and before anything is erased (Q stops with nothing
  changed). The choices go into the stick's donkeybox.conf as one marked block ending in `MENU=no`, so the live session
  doesn't ask again, and a rebuild shows the menu again with them. Switching a VM off also keeps it off the stick:
  no Windows ISO page, answer file, VirtIO or Windows ISO with Windows off, no macOS installer with macOS off
  (`payload.py --only`). `-NoMenu`, `-Yes`, `-LiveOnly`, `-Refresh`, `TEST_MODE=yes` or a hand-written `MENU=no` in the
  stick's conf skip it. Pester tests in windows/tests/setup-menu.Tests.ps1. Not yet run on Windows.
- Power-on shows just three icons on black (rEFInd): a penguin for Linux (`BOOT_LINUX_ICON=ubuntu` for the Ubuntu logo), a Windows logo and an apple. No text,
  no tools row, 5 seconds, Ubuntu by default, touch works where the firmware allows. Windows and macOS boot the
  launcher's kernel (copied to the EFI partition, so no extra drivers); Ubuntu goes through its own GRUB, which
  now boots straight through (hold Esc for GRUB's old menu, which keeps the Windows/macOS entries as a fallback).
  `BOOT_PICKER=grub` in donkeybox.conf keeps the plain GRUB menu. Runs as its own phase, also on finished installs.
- Practice run 4 (2026-12-11, recorded, hands-off): fixes from it. Windows/macOS from the picker now boot through
  shim + a small GRUB (like a plain Ubuntu boot) so the TPM unlock still matches PCR 7; picker background is black
  again, icons at the screen's own resolution, apple icon picked from what rEFInd ships. The OEM Windows key is no
  longer printed (only its last 5 characters), since screenshots and videos keep it. Launcher OS meter no longer
  counts /proc (showed 128 TiB). Test password removed from the installed conf at cleanup. Practice VM: stick lock
  retries while Windows scans the stick, helper paths quoted ("C:\Program Files"), black firmware logo.

- Practice run 5 (2026-12-11): picker boots all three, TPM unlock with no prompt. Fixes: icons at rEFInd's default
  size (256 didn't fit three across, so the apple was off screen), charcoal background instead of black (Tux's body
  vanished), a soft highlight behind the picked icon. DonkeyBox ships its own penguin, window and apple icons
  (scripts/refind-icons; Ubuntu's rEFInd has no apple and a see-through Tux). Practice VM: the stick helper never dies on a failed check.
- Wi-Fi in the launcher: Windows/macOS booted from the boot screen get internet on a Wi-Fi-only laptop. Ubuntu's
  saved Wi-Fi networks are copied (as iwd files) onto each VM's encrypted volume, again whenever they change
  (donkeybox-wifi-sync.path); the launcher joins them with iwd after it unlocks that volume. Nothing about Wi-Fi
  is stored on the launcher's own unencrypted partition. WPA-Enterprise networks are left out.
- Donkey Kong in one click on the installed Ubuntu: a desktop icon, a dock pin and an app-grid entry run
  `donkey-kong` (MAME, your ROM in /opt/donkeybox/roms, game only). Added at the end of the install, and on the next run of a finished one.
- Donkey Kong in the VMs too, via a read-only "DonkeyBox Extras" disc (DBXEXTRAS: your ROM + the Donkey Kong and
  Claude installers) that each VM gets on its encrypted state volume. The VMs never saw the exchange partition, so
  that's where the Claude installers live now. Windows: at each logon until it works, MAME (official build from
  GitHub) goes to %LOCALAPPDATA%\DonkeyBox\MAME and a "Donkey Kong" shortcut onto the desktop. macOS: double-click
  `install-donkey-kong-macos.command` (Homebrew MAME, "Donkey Kong" app in Applications and on the Desktop).
- Battery charge limit, the install's very last step (`BATTERY_LIMIT=60`, `no` to skip): Ubuntu stops charging at
  60%, kept across restarts (donkeybox-battery.service). A notification that stays until clicked, then a window with
  60% preselected explains why in plain words (a battery sitting full all day on the charger wears out fastest) and
  lets you pick another limit or **Charge to 100% once** for a trip. Later: Apps > Battery charge limit, or
  `sudo donkeybox-battery set N` / `full` / `status`. Skipped where the kernel offers no limit (VMs, desktops).
- macOS installs straight from the stick: new sticks get a third partition, DBXMACINST (exFAT, 24 GB,
  `-MacInstSizeGB`), holding the full installer and install.sh. The Mac VM reads it read-only from the stick, so the
  17 GB copy inside Ubuntu is gone, and nothing else on the stick (msdm.bin, the answer file) is visible to the Mac.
  It's checked against its own SHA256SUMS before anything is wiped. The stick stays in until macOS is installed
  (DonkeyBox waits for it). Typed line in Recovery unchanged: `bash /Volumes/DBXMACINST/install.sh`. Older sticks
  keep the copy path. `-Refresh` moves an installer already in the payload over.
- Practice VM: AC97 sound instead of HDA. VirtualBox's HDA chip damaged big copies inside the VM (21 of 25 18 GB
  copies), which is what broke the macOS installer; see [docs/known-issues.md](docs/known-issues.md) and
  [VirtualBox issue #1057](https://github.com/VirtualBox/virtualbox/issues/1057).
- Claude on every OS (`ENABLE_CLAUDE=yes`, `CLAUDE_DESKTOP=yes`). Ubuntu: new phase "claude" installs Claude Code
  and the Claude desktop app (beta) from Anthropic's apt repos (signing key checked against its fingerprint; Cowork's
  QEMU/virtiofsd/kvm/vhost_vsock bits too), then checks `claude --version` in a brand-new login shell. Windows VM:
  the ISO carries `donkeybox/install-claude.ps1`; setup puts it in the All Users Startup folder, and at each logon
  until it has worked it runs Anthropic's `install.ps1`, adds `%USERPROFILE%\.local\bin` to the user PATH (the
  step that had to be done by hand on the real laptop), installs the desktop app (winget `Anthropic.Claude`, else
  the official download) and checks `claude --version` with the PATH a new shell gets. macOS VM: Setup Assistant
  needs a person, so `install-claude-macos.command` on the DonkeyBox Extras disc does the same with a double-click
  (install.sh, `~/.zprofile`, Claude.app into /Applications, check). Finished installs get the phase on the next run.
- Hardware check: `donkeybox-hwcheck` (scripts/hwcheck) runs once at the end of the install and on the next run of a
  finished one, and saves a report in /var/log. Read-only: KVM, IOMMU, amdgpu + GTT size, Vulkan, NPU, built-in screen,
  Wi-Fi driver and link, Bluetooth, sound, camera, touch, fingerprint, s2idle, battery health and charge limit,
  Secure Boot, TPM, LUKS, NVMe SMART (temperatures in °F). `--sleep` adds a real 20 s sleep test; never stops DonkeyBox.
- Secure Boot groundwork: the Windows/macOS boot entries now use copies of Ubuntu's own shim and signed GRUB
  with a grub.cfg next to them (Ubuntu's signed GRUB reads it from its own folder), instead of an unsigned
  grub-mkstandalone GRUB. Passes Secure Boot in a VM test; the old GRUB was refused. An apt hook
  (donkeybox-bootcopy) keeps the copies in step with Ubuntu's updates. Secure Boot still has to be off for now
  (rEFInd isn't signed); see docs/secure-boot.md.

## 0.4.0-alpha (2026-12-10) – All-in-one window
- One window you never leave: Donkey Kong is the main view (MAME's own window is pulled in), a real terminal running
  DonkeyBox slides up only when it needs you to type (ERASE, passwords) and slides away again, and web pages
  (Microsoft's Windows ISO page, the unattend generator) swap in when a step needs them, downloads included.
  Donkey Kong pauses while the terminal or a page has you ("ANSWER IN THE TERMINAL" / "SEE THE PAGE") and
  comes back by itself when that's done. F1 game, F2 terminal, F3 web page.
- Opens by itself on a desktop (live session and installed Ubuntu); `-n` / `--no-window` or `WINDOW=no` keeps the
  plain terminal, and DonkeyBox falls back to it if the window can't start.
- Built with GTK 3, VTE (GNOME Terminal's terminal) and WebKitGTK; Donkey Kong runs under X11 (XWayland) so the
  window can hold it.
- Fixes from the first window test (VirtualBox, 2026-12-10): finds MAME by its real title ("... [dkong] - MAME"),
  moves it in hidden (unmap, wait a second, reparent, map), F1–F4 are global hotkeys (Keybinder) so they work
  while you play, the window stays on top of installer/welcome/update pop-ups (F4 toggles), no Welcome or
  Software Updater windows in installed Ubuntu, subiquity auto-confirm no longer mistakes WAITING for done and
  checks only disks the plan actually writes, Launcher OS build no longer stops on a busy /proc at unmount.
- Second window test (2026-12-10, ran hands-off to the boot menu): Donkey Kong now really pauses (MAME 0.264 has
  emu.pause, not machine:pause), installed Ubuntu logs in on X11 while DonkeyBox works (Wayland returns after
  cleanup) so the game and F-keys get the keyboard, the window fills the screen without "maximize" so stay-on-top
  holds, Welcome/Software Updater are switched off before the first login, F1 hands the keyboard back to the game.
  Security: the installer's answer file (disk passphrase) is shredded before the installer reboots, installer
  logs that could hold it are scrubbed, and the staging partition is discarded before it's deleted.
- Third window test (2026-12-10): window passes everything in the live session and installed Ubuntu (embeds,
  F-keys, coin/start, pause overlay, stays on top, X11 during the run and Wayland after). Fixes from it: the kit
  bundle now includes new files not yet committed (late-install.sh was missing), a VM window can't keep the
  keyboard (DonkeyBox takes it back so game keys never land in Windows setup), the test password never appears on
  an installer command line, the side panel strips terminal color codes, the game refits after the terminal slides.
  Practice VM: the stick is held by lock + dismount + online handles instead of mountvol /p (VirtualBox paused at
  the first stick write), HDA sound card, no VirtualBox splash, -Record for a video of the whole run.

## 0.3.0-alpha (2026-12-10) – Boot manager, hands-off runs
- First practice run (VirtualBox on the laptop, 2026-12-09) got through the stick, partitioning, downloads,
  Windows ISO build, Ubuntu install and AI stack, into the Windows VM install. Fixes from it: no BOM in the ps1,
  PS 5.1 stderr handling, removable stick handling, live session without curl/git, MAME via /usr/games,
  meters (apt percentages, no ERR trap in size checks), flexible Windows ISO name, MAME + ROM in the installed
  Ubuntu, swtpm AppArmor rule, autostart window stays open on errors. New `live` runner:
  `wget -qO- https://raw.githubusercontent.com/xegio/donkeybox/main/live | bash` (stick or installed system).
- Hands-off test runs: `TEST_MODE=yes` (VM only) answers every prompt from the stick's donkeybox.conf;
  test-vm.ps1 writes a random test password, forwards SSH on port 2222, keeps a 64 GB download cache disk
  between test VMs, and adds `-Snap` / `-Restore` / `-Snaps`.
- Windows installs offline (no OOBEZDP update error, no activation attempt) and never activates by itself unless
  `WIN_AUTO_ACTIVATE=yes`; activate later in Settings > System > Activation. Setup's network and online-account
  pages are hidden.
- Windows setup now installs the VirtIO drivers (network card included) into Windows itself; before, only setup's
  own boot environment had them and Windows asked for a network driver.
- macOS VM: sets KVM's `ignore_msrs` (as OSX-KVM's kvm_amd.conf does). Without it macOS stopped at the
  "no entry" circle on AMD.
- One switch for test runs, set once and remembered across reboots: `--test` (test mode with tiny stand-in
  guests: the host's kernel + busybox boot through the same LUKS volumes, VM configs, swtpm and QEMU windows, write
  to their VM disk and power off, so a whole run takes minutes; no Windows/macOS downloads), `--test-real` (test
  mode with the real installers), `--debug` (every command traced to /var/log/donkeybox.trace). Test mode makes up
  its own test password if the conf has none, and still refuses to run outside a VM. test-vm.ps1 now writes
  `TEST_GUESTS=fake` by default. Live runner: `wget -qO- .../live | bash -s -- --test`.
- Any capable laptop, not just the ThinkPad: target disk = biggest internal disk (not the stick); `SIZES=auto` works
  out Ubuntu/Windows/macOS sizes from the disk and the menu choices; VM CPUs/RAM and the iGPU's model memory follow
  the machine (`auto`); the AI stack follows the GPU (AMD: Vulkan + Lemonade/NPU, NVIDIA: proprietary driver/CUDA,
  Intel: Vulkan, none: CPU). Lenovo/AMD warnings replaced by minimum-spec checks. `MIN_DISK_GIB` is now 400.
- Setup menu: a Donkey Kong-style girder stage at the start of the live session. A climber walks to each choice
  (Windows VM, macOS VM and version, AI workbench and model set, cabinet side panel) and hops to flip it; the
  choices are saved as settings and follow into the installed Ubuntu. `MENU=no` or test mode skips it.
- Test mode needs nobody to type a password: test-vm.ps1 makes an SSH key (public half on the stick), and the
  installed test Ubuntu unlocks its disk with a key file, logs in automatically and runs sudo without a password.
  All of it only with TEST_MODE=yes, which refuses to run outside a VM.
- DonkeyBox blocks sleep, idle suspend and lid-close suspend while it runs (systemd-inhibit).
- macOS VM gets a plain USB mouse next to the tablet; in the nested practice run the tablet alone gave no pointer.
- Short switches and help: `-t` (`--test`), `-T` (`--test-real`), `-d` (`--debug`), `-f` (`--fresh`),
  `-l URL` (`--log URL`), `-h` (`--help`) lists them all. Unknown switches print the help and stop.
- Structured logs: every log line and step also goes to `<log>.jsonl` (one JSON object per line: time, level,
  stage, step, message, percent) and to the system journal (`journalctl -t donkeybox`). `-l http://host:3100`
  (or `LOG_SINK=` in donkeybox.conf) also ships them to a Grafana Loki log server in the background; if it's
  down, the install carries on. Labels: app, host, stage, level, run.
- `tools/logstack/`: Loki + Grafana in one `docker compose up -d`, with a ready DonkeyBox dashboard on port 3001
  (current progress, failures, steps, progress per step, full log, pick a run). First piece of the master dashboard.
- First hands-off practice run (`-t`, 2026-12-10, ~47 min, Claude driving VirtualBox by Remote Control) reached the end
  with stand-in guests. Fixes from it: final cleanup now stops Donkey Kong and anything else on staging before
  unmounting, edits the partition table of the disk Ubuntu runs from without a full reread, keeps its progress off
  staging and picks up again if it stops halfway; autostart after login works again (its Exec line was invalid);
  scripts run even without the exec bit; apt never stops to ask; no Windows downloads with stand-ins; the test conf
  is written with Linux line endings; `live` brings the test SSH key; stand-in Windows no longer clashes on boot
  order; inner VMs hide INVPCID/PCID when nested in VirtualBox (it crashed); test-vm.ps1 restarts a non-admin
  VirtualBox helper and moves a leftover VM folder aside.
- Boot menu: at power-on GRUB shows Ubuntu, Windows 11 and macOS for 5 seconds. Picking Windows or macOS boots
  Ubuntu, and right after login that VM opens full screen; when it shuts down, the laptop powers off. A stopgap
  until the sealed no-login launcher. An already finished DonkeyBox adds the menu on its next run.
- Ubuntu install needs no clicks: DonkeyBox places the answer file where the installer looks, restarts the
  installer, then presses "Install" itself through the installer's own service, but only if the plan touches
  exactly the disk DonkeyBox prepared (otherwise you click it). Found by driving the practice VM in run 3.
- Launcher OS (Beast: "literally like a boot manager"): the Windows 11 and macOS boot entries now boot their own
  partition (launcher A), a stripped-down read-only Ubuntu with no desktop and no login. It unlocks that VM's volume
  by TPM (enrolled from Ubuntu; recovery passphrase if there's no TPM), shows only the VM full screen (cage), and
  powers off when the VM shuts down. Ubuntu is never unlocked on that path. Replaces the stopgap that ran the VM on
  top of Ubuntu's desktop. test-vm.ps1 gives the practice VM a TPM 2.0.
- Run 3 (2026-12-10): click-free Ubuntu install and the new boot manager both worked in the practice VM; Windows and
  macOS entries unlocked by TPM and ran full screen from the launcher. Launcher fixes from it: HWE kernel plus
  noble-updates/security, writable tmpfs for logind on the read-only root, software rendering only when nested in
  another VM, power-off can't hang. Also: no "Welcome to Ubuntu" window, closing Donkey Kong no longer logs a FAIL.
- Still untested on real hardware, and the real Windows/macOS installs are untested in the hands-off runs.


## 0.2.0-alpha (2026-12-08) – DonkeyBox
- Renamed from Genesis to **DonkeyBox** (repo: `xegio/donkeybox`). Files, stick folder (`/cdrom/donkeybox`),
  partition labels (`donkeybox-*`), install paths (`/opt/donkeybox`, `/etc/donkeybox`, `/var/lib/donkeybox`) and one-liner URLs follow.
- Arcade cabinet: MAME opens straight into Donkey Kong with a DonkeyBox artwork view (girder frame) and a Lua plugin
  that draws the install progress in a side panel. `CABINET_PANEL=no` (or Tab > Video Options > Game Only) hides it.
  Prompts flag "waiting for you in the terminal" on the panel and the phone dashboard.
- Windows stage now starts Donkey Kong first: downloads the latest 64-bit MAME for Windows, checks the ROM
  (`-verifyroms`), opens the cabinet with the side panel, then downloads Ubuntu and writes the stick.
- Fixed: the Windows script called helper functions (Say, Human, Get-Download, Copy-Metered) that weren't defined.
  They're back, with resumable downloads and live meters (percent, sizes, rate, ETA) in the terminal and the panel.
## 0.1.0-alpha (2026-12-08)
- Repo created (private). Plan agreed: Windows Stage 0 only builds the stick and reboots; Ubuntu live session does everything else.
- Staging is a temporary partition, deleted at the end and replaced by the exFAT exchange partition.
- macOS VM in v1.
- Sample unattended XML from Beast's working file: product key removed (generator link set to Firmware edition), password replaced by a placeholder, VM-only warning added.
- `.gitignore` blocks MSDM tables, keys, ISOs and WIMs.
- First full draft of the scripts:
  - `windows/donkeybox.ps1`: download + verify Ubuntu, FAT32 stick, copy kit, one-time USB boot, reboot.
  - `scripts/donkeybox.sh` live phase: preflight, MSDM save, partition (typed ERASE), staging, Donkey Kong (mandatory),
    virtio-win + guided Windows ISO download, unattend generator with your options, macOS recovery fetch,
    unattended Windows ISO (split WIM, $WinPEDriver$, BIOS+UEFI), Ubuntu autoinstall into the prepared partitions.
  - Installed phase: LUKS2 > LVM volumes per VM (keyfile + recovery passphrase), Windows VM with MSDM + Lenovo SMBIOS +
    swtpm + Secure Boot OVMF, macOS VM via OSX-KVM, cleanup (staging → exFAT exchange).
  - Progress meter with EMA ETA and a phone dashboard on port 8080.
- Windows start: one-liner (`irm …/dist/donkeybox.ps1 | iex`) or the downloaded file; kit embedded by `tools/bundle.sh`. File chooser for `dkong.zip`; hard fail without it, in Windows and in the live session.
- `donkeybox.conf`: partition sizes, VM toggles, macOS version, AI stack and model list (overridable from the stick).
- AI workbench phase on first boot: Lemonade (PPA) + FastFlowLM NPU runtime, Ollama (Vulkan), Open WebUI (Docker, :3000),
  starter models (~80 GB), iGPU GTT raised to 48 GiB, IOMMU passthrough mode.
- README pitch: all-Linux triple-boot AI laptop.
- Donkey Kong theme for progress: girder bars with a rolling barrel, an ape banner per phase, and an elevator showing which floor (phase) you're on, mirrored on the phone dashboard. All original ASCII art.
- Original square-wave jingles (phase, done, fail) generated at runtime; your own WAVs in `donkeybox/sounds/` replace them.
- Practice run: `windows/test-vm.ps1` (VirtualBox, MSDM in VM firmware via CustomTable0, Lenovo DMI, nested virt, 4 TB sparse NVMe, raw stick, test donkeybox.conf on the stick). Windows/macOS VM CPU and RAM now in donkeybox.conf; the stick's donkeybox.conf follows into the installed Ubuntu.
- Linux stick maker (`install.sh` one-liner → `scripts/make-stick.sh`): build the next laptop's stick from a DonkeyBox laptop, any Ubuntu, or clone from the live stick. `--fresh` restarts the live install from a blank disk.
- Checked so far: shell lint clean, meter and XML tool run in a test container. donkeybox.ps1 has not been run or parse-checked.
- Everything else UNTESTED.
