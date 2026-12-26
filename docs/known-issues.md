# Known issues and testing notes

## VirtualBox's HD Audio sound chip corrupts big copies inside the practice VM

**Status:** worked around in `windows/test-vm.ps1` (1023bca, DonkeyBox issue #1). Reported upstream as
[VirtualBox issue #1057](https://github.com/VirtualBox/virtualbox/issues/1057). Only practice runs in VirtualBox are
affected: the real laptop has real sound hardware.

**Symptom.** In the practice VM (Ubuntu 24.04 desktop guest, VirtualBox 7.2.22 on Windows 11), large file copies
inside the guest came out silently damaged: the same size, but 1 to 3 bytes changed, always at byte 32 to 35 of a
4 KiB page. The macOS full installer (about 17 GB) was hit again and again; Apple's installer then stopped late in the
install with "the installer is damaged".

**Cause.** VirtualBox's emulated Intel HD Audio (HDA) controller, while the guest's desktop keeps a sound stream open.

| Practice VM setting (18 GB copy, compared byte for byte) | Damaged copies |
|---|---|
| HDA, desktop running | 21 of 25 |
| HDA, desktop stopped | 0 of 10 |
| Audio off | 0 of 5 |
| AC97, desktop running | 0 of 5 |

The host's RAM and disk were fine (the same copy on Windows was identical twice), reads of the source matched every
time, and the video driver, headless mode, nested paging, large pages and guest hugepages made no difference.

**Why the macOS installer and not the Windows ISO.** The Windows VM read its ISO straight from the stick. The macOS
installer was *copied* inside Ubuntu (stick to staging, then into an install disk image), and the copy is where a
page held in memory got hit. DonkeyBox's own checksums caught it every time; from run 21 a mismatch could be waved
through (Continue anyway), so the damaged copy then failed in Apple's installer instead. Since Dec 25 a mismatch
stops the run again, practice runs included.

**Fixes.**
- Practice VM uses AC97 sound (`--audio-controller ac97`).
- The macOS installer copy is read back and retried until identical (64ee2b8).
- New sticks keep the macOS installer on its own partition (DBXMACINST) that the Mac VM reads straight from the
  stick, read-only: no 17 GB copy at all.

## One Ubuntu boot stopped in emergency mode after two hard resets (practice run 32)

**Status:** seen once, not reproduced, not a blocker. Dec 26, practice VM on Gamma (VirtualBox, nested).

**What happened.** After the practice VM had been hard-reset twice, one boot of the installed Ubuntu stopped in
emergency mode: systemd waited for the `/boot` partition and udev never reported it, although the partition itself
was intact. The next boot was normal. The VM was deleted afterwards, so its journal is gone.

**What we know.** `/boot` is plain ext4 on `donkeybox-boot`, mounted by UUID from the fstab the Ubuntu installer
writes; DonkeyBox never changes that partition after the install. The only later partition-table change is the
cleanup step (staging out, exchange in), which ends with the new partition checked, and it ran long before the resets.
A disk that shows up late or not at all after a hard reset of a nested VM fits VirtualBox, not DonkeyBox, but that is
a guess.

**If it happens again** (practice VM or the real laptop), before rebooting, from the emergency shell:

    journalctl -b -o short-monotonic | grep -iE 'boot.mount|dev-disk|timed out|nvme|ata|ahci' > /root/emergency.txt
    lsblk -o NAME,PARTLABEL,UUID,FSTYPE; blkid; cat /etc/fstab

Then `reboot`. If `/boot` is listed by `lsblk` but has no UUID in `blkid`, it is the disk; if it has another UUID than
the fstab line, it is DonkeyBox.
