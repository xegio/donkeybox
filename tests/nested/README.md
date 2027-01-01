# Nested hand-over rig

Proves DonkeyBox's hardware hand-over plumbing without the laptop: an outer VM (TCG, emulated Intel IOMMU) plays the
ThinkPad, and DonkeyBox's own `hostdev.sh`, `run-windows.sh --fullscreen --gpu` and `handover.py` hand its devices
to an inner VM (the stand-in Windows, `inner-init`), which reports what arrives.

| Laptop part | Stand-in in the rig |
|---|---|
| Radeon 860M (VFIO) | an emulated Intel e1000e NIC on its own root port (own IOMMU group, a driver to take it from) |
| Built-in keyboard | the outer VM's PS/2 keyboard ("AT Translated Set 2 keyboard", same name as the ThinkPad's) |
| Touchpad, lid switch | uinput devices named like the real ones (`fakeinput.py`) |
| USB drive plugged in | `device_add usb-storage` into the outer VM's xHCI while everything runs |
| Windows + guest agent | a busybox initramfs running `qemu-ga` |

Not covered (laptop only): the Radeon itself, its vBIOS/GOP ROM, the built-in screen, real laptop sleep (the outer
VM's root is a 9p share, which doesn't survive suspend, so the rig records the laptop-sleep command instead).

Run (about 25 minutes; two levels of software emulation):

    sudo apt-get install -y qemu-system-x86 qemu-utils busybox-static zstd qemu-guest-agent swtpm kmod cpio
    mkdir -p /home/user/rig/pkgs && cd /home/user/rig/pkgs && apt-get download linux-image-6.8.0-163-generic linux-modules-6.8.0-163-generic
    mkdir -p /home/user/rig/k && for d in *.deb; do dpkg-deb -x "$d" /home/user/rig/k; done
    sudo depmod -b /home/user/rig/k 6.8.0-163-generic
    sudo ln -sfn /home/user/rig/k/lib/modules /lib/modules; sudo mkdir -p /var/lib/donkeybox /mnt/out
    RIG=/home/user/rig bash tests/nested/run.sh

`bash tests/nested/guest-sleep.sh` (2 minutes, after the build above) proves the lid -> guest agent -> S3 -> wake
chain at one level, where it's fast enough.

The repo must be at `/home/user/donkeybox` and the rig files under `/home/user/rig` (not /root: the outer VM mounts a tmpfs
over /root, which hides them and its kernel modules) (the outer VM runs `outer.sh` from the shared root at that path).
