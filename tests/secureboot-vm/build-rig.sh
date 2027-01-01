#!/usr/bin/env bash
# Secure Boot practice rig, part 1: a disk image that looks like an installed DonkeyBox laptop, for QEMU + OVMF
# (Microsoft's keys) + swtpm. Runs on any Ubuntu 24.04 host as root, no KVM needed (slow but fine).
#
#   sudo bash tests/secureboot-vm/build-rig.sh WORKDIR
#
# What it makes (WORKDIR/disk.raw, 40 GiB sparse):
#   - Ubuntu 24.04 (the official cloud image: shim, signed GRUB, signed kernel, /boot on its own partition, like
#     DonkeyBox's donkeybox-boot) standing in for the installed Ubuntu, with the packages DonkeyBox's later steps use.
#   - Empty donkeybox-launcher-a/-b and donkeybox-pool partitions (the Dec 31 layout: Windows, macOS and the shared
#     volume in one LVM pool): the real DonkeyBox code fills them in the VM (guest-stage.sh), with the tiny stand-in
#     guests (TEST_GUESTS=fake). RIG_LAYOUT=slices makes the older donkeybox-win/-mac partitions instead.
#   - This repo copied to /opt/donkeybox, root SSH by key on host port 2222, serial console on ttyS0.
# Nothing here is used by a real install: it only builds a VM disk in WORKDIR.
set -Eeuo pipefail
W=${1:?usage: build-rig.sh WORKDIR}; mkdir -p "$W"; W=$(readlink -f "$W")
REPO=$(cd "$(dirname "$0")/../.." && pwd)
IMG_URL=https://cloud-images.ubuntu.com/noble/current/noble-server-cloudimg-amd64.img
say() { printf '\n[%s] %s\n' "$(date +%T)" "$*"; }

[[ -f $W/cloud.img ]] || { say "Downloading the Ubuntu 24.04 cloud image"; curl -fL --progress-bar -o "$W/cloud.img.part" "$IMG_URL"; mv "$W/cloud.img.part" "$W/cloud.img"; }
say "Disk image: 40 GiB, root grown to 14 GiB, DonkeyBox partitions added"
rm -f "$W/disk.raw"; qemu-img convert -p -O raw "$W/cloud.img" "$W/disk.raw"; truncate -s 40G "$W/disk.raw"
sgdisk -e "$W/disk.raw" >/dev/null
start=$(sgdisk -i 1 "$W/disk.raw" | awk '/First sector/{print $3}')
if [[ ${RIG_LAYOUT:-pool} == slices ]]; then
  sgdisk -d 1 -n "1:$start:+14G" -t 1:8300 -c 1:cloudimg-rootfs \
         -n 2:0:+4G -c 2:donkeybox-launcher-a -n 3:0:+3G -c 3:donkeybox-win -n 4:0:+10G -c 4:donkeybox-mac "$W/disk.raw" >/dev/null
else   # pool: Windows 3 + macOS 9 + shared 1 GiB + slack (guest-stage.sh's sizes)
  sgdisk -d 1 -n "1:$start:+14G" -t 1:8300 -c 1:cloudimg-rootfs \
         -n 2:0:+4G -c 2:donkeybox-launcher-a -n 3:0:+4G -c 3:donkeybox-launcher-b -n 4:0:+15G -c 4:donkeybox-pool "$W/disk.raw" >/dev/null
fi
sgdisk -p "$W/disk.raw"

LOOP=$(losetup -fP --show "$W/disk.raw"); R=$W/root; LOOPS=("$LOOP")
cleanup() { set +e; for m in dev/pts dev proc sys boot ""; do mountpoint -q "$R/$m" && umount -l "$R/$m"; done; for l in "${LOOPS[@]}"; do losetup -d "$l"; done; }
trap cleanup EXIT
# losetup -P makes the partition nodes when the kernel allows it; else map them by offset.
part() { if [[ -b ${LOOP}p$1 ]]; then echo "${LOOP}p$1"; else
  local s n; s=$(sgdisk -i "$1" "$W/disk.raw" | awk '/First sector/{print $3}'); n=$(sgdisk -i "$1" "$W/disk.raw" | awk '/Partition size/{print $3}')
  losetup -f --show -o $((s * 512)) --sizelimit $((n * 512)) "$W/disk.raw"; fi; }
P1=$(part 1); P16=$(part 16); [[ $P1 == "${LOOP}p1" ]] || LOOPS+=("$P1" "$P16")
e2fsck -fy "$P1" >/dev/null || true; resize2fs "$P1" >/dev/null
mkdir -p "$R"; mount "$P1" "$R"; mount "$P16" "$R/boot"   # the ESP stays unmounted here (this host may lack vfat); the VM mounts it itself
for m in dev dev/pts proc sys; do mount --bind "/$m" "$R/$m"; done
# Name lookups in the chroot: this host's resolv.conf for now (the image's is a link into systemd-resolved).
rlink=$(readlink "$R/etc/resolv.conf" || true); rm -f "$R/etc/resolv.conf"; cp /etc/resolv.conf "$R/etc/resolv.conf"

say "Packages DonkeyBox's later steps need (installed from this host, through its proxy)"
cp -p "$R/boot/grub/grub.cfg" "$W/grub.cfg.orig"   # update-grub in a chroot can't see the VM's disk: it would write a menu with no Ubuntu
printf '#!/bin/sh\nexit 101\n' >"$R/usr/sbin/policy-rc.d"; chmod 755 "$R/usr/sbin/policy-rc.d"
echo "refind refind/install_to_esp boolean false" | chroot "$R" debconf-set-selections
chroot "$R" env DEBIAN_FRONTEND=noninteractive \
  bash -c 'apt-get -q update && apt-get -q -y install cryptsetup lvm2 mmdebstrap refind sbsigntool mokutil tpm2-tools efibootmgr \
    ovmf qemu-system-x86 qemu-utils swtpm swtpm-tools busybox-static dmidecode exfatprogs python3 file cpio ntfs-3g rsync \
    ubuntu-desktop-minimal xdotool imagemagick' | tail -3
rm -f "$R/usr/sbin/policy-rc.d"; cp -p "$W/grub.cfg.orig" "$R/boot/grub/grub.cfg"

say "Login, console, proxy for the VM"
[[ -f $W/ssh_key ]] || ssh-keygen -q -t ed25519 -N '' -f "$W/ssh_key"
install -d -m 700 "$R/root/.ssh"; cp "$W/ssh_key.pub" "$R/root/.ssh/authorized_keys"; chmod 600 "$R/root/.ssh/authorized_keys"
printf 'PermitRootLogin prohibit-password\n' >"$R/etc/ssh/sshd_config.d/10-rig.conf"
mkdir -p "$R/var/lib/cloud/seed/nocloud"
printf 'instance-id: dbx-rig\nlocal-hostname: dbx-rig\n' >"$R/var/lib/cloud/seed/nocloud/meta-data"
printf '#cloud-config\ngrowpart: {mode: off}\nresize_rootfs: false\nssh_pwauth: false\ndisable_root: false\n' >"$R/var/lib/cloud/seed/nocloud/user-data"
echo 'datasource_list: [ NoCloud, None ]' >"$R/etc/cloud/cloud.cfg.d/90-rig.cfg"
# The VM reaches this host's proxy at 10.0.2.2 (QEMU user networking maps it to the host's 127.0.0.1).
pport=$(sed -n 's|.*:\([0-9]*\)/*$|\1|p' <<<"${HTTPS_PROXY:-}")
if [[ -n $pport ]]; then
  # Plain http (Ubuntu's mirrors) goes straight out; only https needs the proxy.
  printf 'Acquire::https::Proxy "http://10.0.2.2:%s";\n' "$pport" >"$R/etc/apt/apt.conf.d/90rig-proxy"
  printf 'https_proxy=http://10.0.2.2:%s\n' "$pport" >>"$R/etc/environment"
  echo LP_NATIVE_VECTOR_WIDTH=128 >>"$R/etc/environment"   # llvmpipe (GNOME without a GPU) crashed on emulated AVX-512
fi
[[ -n $rlink ]] && ln -sf "$rlink" "$R/etc/resolv.conf"

say "This repo -> /opt/donkeybox"
rm -rf "$R/opt/donkeybox"; mkdir -p "$R/opt/donkeybox"
(cd "$REPO" && git ls-files -z | xargs -0 cp --parents -t "$R/opt/donkeybox")
cp -R "$REPO/tests/secureboot-vm" "$R/opt/donkeybox/tests/"   # the rig's own scripts, also uncommitted ones
# Desktop (for the "Copy from old drive" icon): GDM logs "beast" in by itself, on Xorg so xdotool can click.
chroot "$R" id beast >/dev/null 2>&1 || chroot "$R" useradd -m -s /bin/bash -G sudo beast
printf '[daemon]\nAutomaticLoginEnable=true\nAutomaticLogin=beast\nWaylandEnable=false\n' >"$R/etc/gdm3/custom.conf"
chroot "$R" systemctl set-default graphical.target >/dev/null 2>&1 || true
sync
say "Rig disk ready: $W/disk.raw  (next: run-rig.sh $W)"
