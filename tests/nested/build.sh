#!/usr/bin/env bash
# Builds the nested hand-over rig's two small boot images (tests/nested/README.md):
#   outer.img: busybox + the 9p modules; it mounts this machine's whole file system read-only and runs outer.sh in it.
#   inner.img: busybox + qemu-ga + USB/HID modules: the stand-in "Windows" that reports what it was handed.
# Needs: an Ubuntu kernel package unpacked in $RIG/k (see run.sh), busybox-static, zstd, qemu-guest-agent.
set -euo pipefail
RIG=${RIG:-$HOME/rig}; KV=$(ls "$RIG/k/lib/modules" | head -1); K=$RIG/k/lib/modules/$KV
HERE=$(cd "$(dirname "$0")" && pwd)
mods() { # mods DEST MODULE...: the modules with their dependencies, decompressed (busybox insmod can't read .zst)
  local dest=$1 m f; shift; : >"$dest/load"
  for m in "$@"; do
    for f in $(grep -E "/${m//_/[-_]}\.ko\.zst:" "$K/modules.dep" | sed 's/://' | tr ' ' '\n' | tac); do
      [[ -f $dest/$(basename "$f" .zst) ]] && continue
      zstd -q -d -f "$K/$f" -o "$dest/$(basename "$f" .zst)"; echo "$(basename "$f" .zst)" >>"$dest/load"
    done
  done
}
img() { (cd "$1" && find . | cpio -o -H newc --quiet | gzip -1) >"$2"; }

o=$(mktemp -d); mkdir -p "$o"/{bin,dev,proc,sys,newroot,mod}
cp /usr/bin/busybox "$o/bin/"; for b in sh mount insmod switch_root mkdir sleep cat echo; do ln -s busybox "$o/bin/$b"; done
mods "$o/mod" netfs 9pnet 9pnet_virtio 9p
cat >"$o/init" <<'INIT'
#!/bin/sh
mount -t proc proc /proc; mount -t sysfs sys /sys; mount -t devtmpfs dev /dev
for m in $(cat /mod/load); do insmod /mod/$m; done
mount -t 9p -o trans=virtio,version=9p2000.L,ro,msize=1048576 root /newroot || { echo "RIG: no 9p root"; sleep 5; exit 1; }
mount -t devtmpfs dev /newroot/dev; mount -t proc proc /newroot/proc; mount -t sysfs sys /newroot/sys
exec switch_root /newroot /bin/bash /home/user/donkeybox/tests/nested/outer.sh
INIT
chmod +x "$o/init"; img "$o" "$RIG/outer.img"; rm -rf "$o"

i=$(mktemp -d); mkdir -p "$i"/{bin,dev,proc,sys,mod,lib64,lib/x86_64-linux-gnu,tmp,run,var/run,etc}
cp /usr/bin/busybox "$i/bin/"; for b in sh mount insmod sleep cat echo ls hexdump timeout poweroff reboot grep head od dd date cut; do ln -s busybox "$i/bin/$b"; done
mods "$i/mod" xhci_pci usbhid hid_generic
cp /usr/sbin/qemu-ga "$i/bin/"
for l in $(ldd /usr/sbin/qemu-ga | grep -o '/[^ ]*'); do cp -L "$l" "$i$l" 2>/dev/null || { mkdir -p "$i$(dirname "$l")"; cp -L "$l" "$i$l"; }; done
cp "$HERE/inner-init" "$i/init"; chmod +x "$i/init"
img "$i" "$RIG/inner.img"; rm -rf "$i"
cp "$RIG/k/boot/vmlinuz-$KV" "$RIG/vmlinuz"
ls -la "$RIG"/outer.img "$RIG"/inner.img "$RIG/vmlinuz"
