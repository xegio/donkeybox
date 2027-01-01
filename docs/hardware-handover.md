# Hardware hand-over: the laptop's own hardware to Windows and macOS

Goal (Beast): picking Windows or macOS at power-on hands the whole laptop to that OS, so the Linux underneath is
invisible. This note says what is handed over, how, what is proven, and what only the real ThinkPad can prove.

Status Dec 31, 2026: built. Proven in the cloud (fake hardware, real QEMU, and a nested VM rig with a virtual
IOMMU). **Not yet run on the ThinkPad.** The Radeon and the built-in screen can only be proven there (test below).

## What each guest gets

| Hardware | Windows (launcher) | macOS (launcher) | Ubuntu desktop VM window |
|---|---|---|---|
| Radeon 860M + built-in screen | **Handed over** (VFIO), vBIOS from the firmware, optional GOP ROM. Falls back to the virtual screen if it fails | No (macOS has no driver for it: software screen) | Stays with Ubuntu |
| GPU's HDMI audio + the HD Audio chip (speakers, headphone jack) | Handed over with the GPU (only functions alone in their IOMMU group) | Virtual sound card (USB audio, through ALSA) | Virtual sound through PipeWire |
| Built-in keyboard, TrackPoint | Grabbed by QEMU (input-linux): real keys, nothing reaches Linux | Same | Ubuntu keeps them |
| Touchpad (I2C, can't be handed over as a device) | Forwarded as a mouse: move, tap = click, two-finger tap = right click, two-finger scroll. No Windows gestures | Same. No Mac gestures | Ubuntu keeps it |
| Lid | Close: Windows is locked (Win+L), then sleeps (S3, through its guest agent) and the laptop sleeps, waking every 30 min to check the battery. **With the Radeon handed over** (laptop sleep not proven with it yet): Windows hibernates and the laptop powers off. Open: both wake, at the password prompt | Close: macOS is locked (Ctrl+Cmd+Q), VM paused, laptop sleeps (same timer). Open: carries on at the lock screen | Ubuntu's own |
| Power button | Short press: clean Windows shutdown, then power off. **3 presses within 5 s with the Radeon handed over: "I see nothing"**, Windows shuts down (stopped after 60 s) and starts again on the virtual screen. Long press: off | Short press: clean shutdown. Long press: off | Ubuntu's own |
| Sleep from the Start menu | Windows sleeps, the laptop follows, any key/lid wakes both; waking asks for the password | macOS sleep in a VM is unreliable: use the lid | n/a |
| Hibernation | DonkeyBox's own (lid with the Radeon, low battery); not in the Start menu. The laptop powers off; the next start resumes it, **only in the same mode** (Radeon, virtual screen, or Ubuntu desktop): started another way, run-windows.sh refuses with a message saying where to start it (exit 76) | No (shut down instead) | n/a |
| Battery low | 15%: a warning inside Windows (`BATTERY_WARN`). 5%: Windows hibernates (`BATTERY_HIBERNATE`), also when it happens while the laptop sleeps | 5%: clean shutdown (no warning inside macOS: it doesn't see the battery yet) | Ubuntu's own |
| Fingerprint reader (Goodix 27c6:6594) | Handed over (USB): Windows Hello | No driver | Ubuntu keeps it |
| Cameras (RGB, IR) | Handed over (USB): Hello face, calls | RGB camera handed over (USB) | Ubuntu keeps them |
| Bluetooth (MediaTek, USB) | Handed over | No driver | Ubuntu keeps it |
| USB devices plugged in outside | Every one, while plugged in (hot-plug). Never one Linux is using (mounted, or held by an open LUKS/LVM volume: the rehearsal drive) | Same (a Time Machine drive for Migration Assistant). **During the macOS install and first-run setup too**: every USB drive, also one plugged in first, never the stick the installer is read from; one Ubuntu mounted goes over once ejected in Files | **USB drives** plugged in while the VM runs go to it; mice etc. stay with Ubuntu |
| Shared volume (encrypted, exFAT) | Handed over as a drive (VirtIO disk), opened by the launcher with nothing typed | Same (SATA disk) | Stays with Ubuntu at /srv/shared |
| Wi-Fi card (MediaTek MT7925) | **Handed over** (VFIO) once Windows has its driver (this laptop's own drivers, exported from the factory Windows by the stick builder and installed in Windows' setup step: `WIFI_DRIVER=yes` in vm.conf). Windows sees the real networks and joins new ones itself; the launcher's Wi-Fi stops, no virtual network. `WIFI_PASSTHROUGH=no` keeps the card with the launcher | Stays with the launcher (macOS has no driver for it): macOS gets a wired virtual network through it, so a new Wi-Fi network is joined from Ubuntu first | Ubuntu |
| Microphones | With the Radeon: the audio coprocessor (ACP, the built-in mics) goes with the GPU's audio. Virtual screen / desktop: the virtual sound card records too (hda-duplex, from the host's input) | No microphone yet (QEMU's USB audio plays only) | |
| Battery level / AC in the guest | Not shown in the guest: QEMU has no virtual battery yet (patches posted upstream, not merged) | Same | |
| Brightness keys (ACPI Video Bus) | With the Radeon: Windows is asked to change the panel's brightness (WMI, through its guest agent). Virtual screen: the launcher sets the laptop's backlight itself (never fully dark) | The launcher sets the backlight | Ubuntu |
| Volume / mute keys, ThinkPad extra buttons | Volume and mute from the keyboard go straight in (grabbed); from the extra-buttons device they are sent as the same keys. Mic mute: nothing to send it to yet | Same | Ubuntu |
| Touch screen | Forwarded as the guest's tablet pointer: touch = click and drag, one finger (no pinch or swipe) | Same | Ubuntu |

Security (launcher-vm-design.md): only what the guest needs. Never the NVMe, the Wi-Fi card or the PSP. A USB drive
Linux has mounted is never handed over. The Ubuntu partition stays locked and unseen.

## How it works

- `scripts/vm/hostdev.sh`: finds and hands over devices. GPU: the AMD display function plus every audio function in
  its slot whose IOMMU group is clean; lets go of the firmware's boot screen (simpledrm/efifb); binds to vfio-pci;
  gives everything back (amdgpu) on failure. vBIOS read fresh from the ACPI VFCT table at each boot. USB: the
  laptop's own devices by KIND (fingerprint by vendor, cameras, Bluetooth). The firmware's port flags (`removable`,
  `port/connect_type`) only overrule the kind when they say "outside port"; nobody has read them on this laptop yet
  (handover-check step 1 records them). Everything else plugged in goes through hot-plug, whatever its port flags
  say. Input: keyboard, TrackPoint, touchpad, lid by name.
- `scripts/vm/handover.py`: runs next to QEMU. USB hot-plug (QMP `device_add usb-host`), touchpad to mouse, lid,
  sleep, wake, low battery, QMP event log, last shutdown reason. Black-screen check (Windows with the Radeon only):
  once Windows' guest agent answers, it is asked (PowerShell, `WmiMonitorBasicDisplayParams`) how many screens it
  drives. None for 3 minutes: Windows is shut down (stopped after 2 minutes if it doesn't go), `STATE/no-screen` is
  written and run-windows.sh exits 75. No answer at all never shuts Windows down (it may be installing updates before
  sign-in); the power button pressed 3 times is the way out then.
- `scripts/vm/run-windows.sh --fullscreen --gpu PCI,...` / `run-macos.sh --fullscreen`: build the QEMU line.
- `scripts/launcher/donkeybox-launch`: on the Windows entry tries the GPU (3-second "press any key for the virtual
  screen"), runs Windows without cage when the GPU is handed over, and falls back to the virtual screen (GPU reset,
  back to amdgpu, the same Windows started again) when QEMU refuses the GPU within a minute or when a black screen
  was noticed (exit 75: the check above or the power button 3 times). After two starts with the Radeon that didn't
  end cleanly, or one black screen, the hand-over stays OFF (`gpu-tries` in the VM's state) until R is pressed at
  the start prompt or a Radeon run ends cleanly. Any error the launcher shows first gives the GPU and the text
  console back, so the message can be read.
  The launcher image keeps amdgpu unloaded at boot (it's loaded by hand for the virtual screen) and lets the
  hand-over helper own the lid.
- GPU reset workaround: AMD iGPUs don't reset cleanly. With the GPU handed over QEMU runs with `-no-reboot`; a
  Windows restart ends QEMU, the GPU is taken off the PCI bus and rescanned, and Windows starts with a fresh QEMU
  (at most 5 in a row). A shutdown powers the laptop off, so every cold boot starts the GPU from scratch.
- Windows side (`DonkeyBox-Setup.cmd`, run by every answer file, Beast's own included): hibernation on but not in
  the power menu, Fast Startup off, password on wake. The VirtIO guest tools (the guest agent) are installed by
  DonkeyBox's own one-time task at the first start (`DonkeyBox-GuestTools.cmd`), whatever the answer file says; the
  hand-over log says "guest agent answered" at each start once it works.
- Drivers inside Windows (Wi-Fi, Radeon, fingerprint, cameras, audio): the stick builder runs on the laptop's factory
  Windows, which already has them all; it exports them (`pnputil /export-driver`, third-party drivers only) to
  `DBXPAYLOAD\private\windows-drivers` (`-NoDrivers` skips it), and Windows installs them in its setup step. Without
  them, Windows Update at the first start online. Rehearsal line: Device Manager shows no yellow mark.

Settings (in the VM's `vm.conf`, optional): `GPU_PASSTHROUGH=auto|no`, `LID_HOST_SUSPEND=auto|yes|no` (auto: the
laptop sleeps on lid close, except with the GPU handed over until the laptop test proves that), `USB_HOTPLUG=yes|no`,
`USB_INTERNAL=vid:pid,...` (replaces the automatic list), `BATTERY_HIBERNATE=5`, `BATTERY_WARN=15`,
`BATTERY_WAKE_MIN=30` (0: no timer wake-ups while asleep), `LID_NO_SLEEP=hibernate|none` (Radeon mode, lid closed). The GOP ROM goes in
`STATE/gpu/gop.rom` (see below).

## Proven in the cloud (Dec 31)

- `tests/test_handover.py`: USB hot-plug (late drive in, unplug out, mounted drive refused, refused device not
  retried), desktop mode (only drives plugged in after start), touchpad (move, tap, two-finger tap, scroll), lid
  (pause + laptop sleep + resume), guest sleeping by itself, low battery, shutdown reason; vBIOS extraction; GOP ROM
  building; and the same QMP commands against a real QEMU (which showed the touchpad must target QEMU's active
  mouse, switched to the USB one, since macOS has no PS/2 driver).
- `tests/test-hostdev.sh`: the QEMU lines on a fake ThinkPad sysfs (GPU + audio + vBIOS + GOP, IOMMU group refusal,
  USB per guest, input), the GPU reset loop, macOS.
- `tests/test-launcher-gpu.sh`: the launcher always comes up: GPU works, QEMU refuses it, binding fails, no Radeon,
  a key at the prompt, two unclean runs in a row, `GPU_PASSTHROUGH=no`.
- `tests/nested/run.sh`: an outer VM with an emulated IOMMU plays the laptop; DonkeyBox's own scripts hand a PCI
  device (through vfio-pci), a USB disk plugged in later, the keyboard, a touchpad and a lid to an inner VM, which
  sees all of them. Two levels of emulation make it slow (about 40 minutes), and the outer VM can't really sleep
  (its 9p root file system doesn't survive suspend), so laptop sleep is recorded there, not done.
  The Dec 31 run also restarted the inner guest with the device handed over: QEMU ended, the device was taken off
  the bus and rescanned, a fresh VM started and saw the device again (restart 1 of 5).
  Full run Dec 31, 21:28-22:34 UTC: all 21 checks passed in 66 minutes (`ALL PASSED in 3987 s`). Two levels deep the
  guest agent was too slow to put the guest into S3, so the lid used its fallback and paused the VM.
  Jan 1 run with the review fixes (01:01-01:49 UTC): all 25 checks passed in 48 minutes, including the black-screen
  step (first VM: a screen found, nothing done; after the restart: no screen, shut down, stopped, run-windows.sh
  exit 75), and this time the guest agent's real S3 sleep and resume worked two levels deep too.
- `tests/nested/guest-sleep.sh`: the lid chain end to end at one level, with a real Linux guest and the real guest
  agent: lid closed, guest into S3, laptop sleep command, lid opened, guest woken and carrying on.

## Needs the real laptop

1. Whether the Radeon 860M lights the **built-in screen** from Windows (the big unknown; it has only been shown over
   HDMI on mini PCs), with or without the GOP ROM.
2. Windows' AMD driver without Code 43; brightness keys; 2.8K at 120 Hz.
3. Windows restart with the GPU (the reset workaround).
4. Laptop sleep with the GPU handed over (then `LID_HOST_SUSPEND` can default to yes there too).
5. Fingerprint (Windows Hello), cameras, Bluetooth in Windows; the camera in macOS.
6. Touchpad feel (speed, scroll direction), the lid, the power button.
7. Speakers: whether passing the HD Audio function is enough or the AMD audio coprocessor is needed too.
8. The USB port flags (`removable`, `port/connect_type`) of the fingerprint reader, cameras and Bluetooth, and of the
   outside ports (step 1 records them), so the built-in list can be checked against them.
9. The black-screen check: Windows reports the built-in panel as an active monitor when it shows a picture, and none
   when it doesn't; and the power button 3 times gets back to the virtual screen.

### Test plan (from the stick; the internal SSD is never touched)

Step 1, read-only, 2 minutes: boot the DonkeyBox stick's live Ubuntu, open a terminal:
`sudo bash /path/to/donkeybox/scripts/vm/handover-check.sh`. It lists the IOMMU groups, whether the Radeon and its
audio can be handed over, the vBIOS, the USB and input devices each guest would get. Copy the result file into the
project.

Step 2, 10 minutes: reboot the stick with `modprobe.blacklist=amdgpu` (GRUB menu, `e`, add it to the linux line,
Ctrl+X), SSH in from the Mac, run `sudo bash handover-check.sh --gpu Win11.iso`. The screen goes black; within two
minutes the built-in screen should show the TianoCore logo and Windows Setup. That answers item 1.

- Black but QEMU runs: get the GOP driver. Download Lenovo's BIOS update for the P14s Gen 6 AMD, unpack its image,
  `UEFIExtract IMAGE all`, then `python3 scripts/vm/gop-rom.py --dump IMAGE.dump 1002 <device id> gop.rom`, and run
  step 2 again with `--gop gop.rom`. Still black: Windows can drive an external monitor only; Windows keeps the
  virtual screen on the laptop panel (`GPU_PASSTHROUGH=no`).
- QEMU refuses (IOMMU/DMA error in the log): passthrough is blocked on this hardware; same fallback.

Step 3 (if step 2 lit the screen): the real install's Windows entry, with the AMD driver from Windows Update; then
items 2-7 above. About an hour.

Fable's review (Dec 22) put it plainly: this one test decides whether the separate launcher earns its keep. If the
built-in screen doesn't light, the alternative is the Ubuntu kiosk mode (the Windows icon boots Ubuntu and shows
the VM full screen), which gets Wi-Fi, battery and sleep for free but unlocks Ubuntu while Windows runs.
